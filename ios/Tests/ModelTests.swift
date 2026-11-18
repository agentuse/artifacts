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
