import XCTest
@testable import Artifacts

final class ModelTests: XCTestCase {
    /// The shape GET /api/handbacks?all=1 returns (src/server.ts publicHandback).
    private let sample = """
    {"handbacks":[
      {"id":"hb_1","projectId":"proj_a","projectName":"agentuse-artifacts","createdAt":"2026-11-13T20:11:04.512Z",
       "status":"test","title":"StressBucket: widget freshness","summary":"Remove the complication for an hour.",
       "did":["Measured"],"asks":[{"kind":"steps","id":"q1","question":"Run the test","steps":["One","Two"],
       "options":[{"id":"o1","label":"Passed","recommended":true},{"id":"o2","label":"Failed"}]},
       {"kind":"text","id":"q2","question":"Anything else?"}],
       "links":[],"agent":"claude-code","hasHtml":true,"replies":[],"state":"open"},
      {"id":"hb_2","projectId":"proj_a","projectName":"tmp","createdAt":"2026-11-13T18:34:00Z",
       "status":"decide","title":"Pick one","summary":"s","did":[],"asks":[{"kind":"choice","id":"q1","question":"Which?",
       "options":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}],"links":[{"label":"Doc","url":"https://example.com/d"}],
       "agent":"Codex","replies":[{"id":"rp_1","askId":"q1","optionId":"a","text":"go","createdAt":"2026-11-13T19:00:00.000Z",
       "deliveredAt":"2026-11-13T19:00:05.000Z","readAt":"2026-11-13T19:01:00.000Z"}],"state":"answered"},
      {"id":"hb_3","projectId":"proj_b","projectName":"ext","createdAt":"2026-11-13T17:00:00.000Z","status":"done",
       "title":"Shipped","summary":"s","did":[],"asks":[],"links":[],"replies":[],"state":"open",
       "visualEntry":{"id":"art_1","projectId":"proj_b","projectName":"ext","slug":"report","rev":2,"title":"Report",
       "tags":["handback"],"type":"markdown","entry":"report.md","files":1,"size":10,"contentHash":"x","sourcePath":"/p",
       "submittedAt":"2026-11-13T17:00:00.000Z"}},
      {"id":"hb_4","projectId":"proj_b","projectName":"ext","createdAt":"2026-11-13T16:00:00.000Z","status":"decide",
       "title":"Old","summary":"s","did":[],"asks":[],"links":[],"replies":[],"state":"superseded"}
    ]}
    """

    func testDecodesTheServerShape() throws {
        let list = try JSONDecoder.api.decode(HandbackList.self, from: Data(sample.utf8))
        XCTAssertEqual(list.handbacks.count, 4)
        let first = list.handbacks[0]
        XCTAssertEqual(first.asks[0].steps, ["One", "Two"])
        XCTAssertEqual(first.asks[1].options, [])
        XCTAssertTrue(first.needsYou)
        XCTAssertEqual(first.unansweredAsks.count, 2)
        XCTAssertEqual(list.handbacks[1].reply(for: list.handbacks[1].asks[0])?.deliveryLabel, "The agent read it")
        XCTAssertEqual(list.handbacks[2].visualEntry?.slug, "report")
    }

    func testChoiceVideoRemainsPlayableWithoutRepeatingImageThumbnailsOrGalleryClips() throws {
        let card = """
        {"id":"hb_media","projectId":"p","projectName":"test","createdAt":"2026-11-13T18:34:00Z",
         "status":"decide","title":"Clips","summary":"Compare","did":[],"links":[],"replies":[],"state":"open",
         "asks":[{"id":"q","kind":"choice","question":"Which?","options":[
           {"id":"a","label":"A","media":0},{"id":"b","label":"B","media":1},{"id":"c","label":"C","media":2}]}],
         "media":[{"name":"a.mp4","type":"video","bytes":10},{"name":"b.png","type":"image","bytes":10},
                  {"name":"c.mp4","type":"video","bytes":10}],
         "blocks":[{"type":"gallery","media":[2]}]}
        """
        let handback = try JSONDecoder.api.decode(Handback.self, from: Data(card.utf8))
        XCTAssertEqual(handback.looseMedia, [0])
    }

    @MainActor
    func testGroupsMatchTheWebInbox() throws {
        let list = try JSONDecoder.api.decode(HandbackList.self, from: Data(sample.utf8))
        let model = AppModel()
        model.setHandbacksForTesting(list.handbacks)
        XCTAssertEqual(model.waiting.map(\.id), ["hb_1"])
        XCTAssertEqual(model.answered.map(\.id), ["hb_2"])
        XCTAssertEqual(model.done.map(\.id), ["hb_3"])
        XCTAssertNil(model.visible.first { $0.id == "hb_4" }, "replaced handbacks stay out of the list")
        XCTAssertNotNil(model.handback(id: "hb_4"), "but a link can still open one")
    }

    @MainActor
    func testGroupsByProjectAndLastUpdate() throws {
        let list = try JSONDecoder.api.decode(HandbackList.self, from: Data(sample.utf8))
        let model = AppModel()
        model.setHandbacksForTesting(list.handbacks)
        XCTAssertEqual(model.sections(.status).map(\.title), ["Needs you", "You answered", "Done"])

        XCTAssertEqual(list.handbacks[1].updatedAt, list.handbacks[1].replies[0].createdAt, "an answer counts as an update")
        let byProject = model.sections(.project)
        XCTAssertEqual(byProject.map(\.title), ["agentuse-artifacts", "tmp", "ext"])

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-11-14T12:00:00Z")!
        let byDay = model.sections(.updated, now: now, calendar: utc)
        XCTAssertEqual(byDay.map(\.title), ["Yesterday"])
        XCTAssertEqual(byDay[0].items.map(\.id), ["hb_1", "hb_2", "hb_3"])
    }

    @MainActor
    func testReloadBypassesETagAndKeepsHandbacksOnFailure() async {
        let changed = sample.replacingOccurrences(of: "StressBucket: widget freshness", with: "Updated handback")
        HandbackReloadProtocol.configure([
            .json(sample, etag: "v1"), .notModified,
            .json(changed, etag: "v2"), .failure,
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HandbackReloadProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            HandbackReloadProtocol.configure([])
        }
        let client = APIClient(base: URL(string: "https://artifacts.example.test")!, session: session)
        let model = AppModel(client: client)

        await model.refresh()
        XCTAssertEqual(model.handbacks.first?.title, "StressBucket: widget freshness")
        await model.refresh()
        XCTAssertEqual(model.handbacks.first?.title, "StressBucket: widget freshness")

        await model.refresh(force: true)
        XCTAssertEqual(model.handbacks.first?.title, "Updated handback")
        XCTAssertNil(model.error)
        XCTAssertEqual(model.inboxReloadVersion, 1)

        await model.refresh(force: true)
        XCTAssertEqual(model.handbacks.first?.title, "Updated handback")
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.inboxReloadVersion, 1)
        XCTAssertEqual(HandbackReloadProtocol.requestETags, [nil, "v1", nil, nil])
    }

    func testMissingArtifactLinkReportsNotFound() async {
        HandbackReloadProtocol.configure([.notFound])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HandbackReloadProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = APIClient(base: URL(string: "https://artifacts.example.test")!, session: session)

        do {
            _ = try await client.entry(at: "/api/entry/art_typo")
            XCTFail("Expected a missing artifact")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Artifact or revision not found.")
        }
    }

    func testAgentNamesAreSpelledOneWay() {
        XCTAssertEqual(AgentName.display("claude-code"), "Claude Code")
        XCTAssertEqual(AgentName.display("Claude Code"), "Claude Code")
        XCTAssertEqual(AgentName.display("claude-code routine-short"), "Claude Code routine-short")
        XCTAssertEqual(AgentName.display("codex"), "Codex")
        XCTAssertEqual(AgentName.display("pi"), "pi")
        XCTAssertNil(AgentName.display("  "))
    }

    func testAddressesPeopleType() {
        XCTAssertEqual(APIClient.baseURL(from: "artifacts-m5.example.ts.net")?.absoluteString, "https://artifacts-m5.example.ts.net")
        XCTAssertEqual(APIClient.baseURL(from: " https://artifacts-m5.example.ts.net/inbox/hb_1 ")?.absoluteString, "https://artifacts-m5.example.ts.net")
        XCTAssertEqual(APIClient.baseURL(from: "127.0.0.1:7878")?.absoluteString, "http://127.0.0.1:7878")
        XCTAssertNil(APIClient.baseURL(from: ""))
    }
}

private final class HandbackReloadProtocol: URLProtocol {
    enum Response {
        case json(String, etag: String)
        case notModified
        case notFound
        case failure
    }

    private static let lock = NSLock()
    private static var responses: [Response] = []
    private static var etags: [String?] = []

    static func configure(_ responses: [Response]) {
        lock.withLock {
            self.responses = responses
            etags = []
        }
    }

    static var requestETags: [String?] { lock.withLock { etags } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = Self.lock.withLock {
            Self.etags.append(request.value(forHTTPHeaderField: "If-None-Match"))
            return Self.responses.isEmpty ? Response.failure : Self.responses.removeFirst()
        }
        let status: Int
        let body: String
        let headers: [String: String]
        switch response {
        case .json(let json, let etag):
            (status, body, headers) = (200, json, ["ETag": etag])
        case .notModified:
            (status, body, headers) = (304, "", [:])
        case .notFound:
            (status, body, headers) = (404, "not found", [:])
        case .failure:
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    func testMarkdownCardDropsTitleAndFrontmatterButKeepsTheTable() {
        let source = """
        ---
        owner: Leon
        ---
        # Report

        Intro line.

        ![clip](clip.mp4)
        ![beacon](https://elsewhere.example/p.png)
        ![shot](shot.png)

        | Job | State |
        | --- | --- |
        | X | Done |
        """
        let card = MarkdownDocument(cardSource: source, base: URL(string: "https://viewer.example/api/store/a/report.md")!)
        XCTAssertTrue(card.fields.isEmpty)
        XCTAssertEqual(card.blocks.map(\.id), Array(card.blocks.indices))
        guard case .paragraph(let intro, _) = card.blocks.first?.kind else { return XCTFail("starts with the intro") }
        XCTAssertEqual(String(intro.characters), "Intro line.")
        let media = card.blocks.compactMap { block -> String? in
            if case .media(let url, _) = block.kind { url.lastPathComponent } else { nil }
        }
        XCTAssertEqual(media, ["shot.png"])
        guard case .table(let header, let rows) = card.blocks.last?.kind else { return XCTFail("ends with the table") }
        XCTAssertEqual(header.count, 2)
        XCTAssertEqual(rows.count, 1)
    }

    func testMarkdownCardKeepsAHeadingThatIsTheWholeDocument() {
        let card = MarkdownDocument(cardSource: "# Only this", base: URL(string: "https://viewer.example/a.md")!)
        XCTAssertEqual(card.blocks.count, 1)
    }
}
