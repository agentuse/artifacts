import Foundation
import UIKit

/// Talks to the Artifacts viewer on the user's Mac, over Tailscale, exactly as
/// the browser does. Tailscale is the login: there is no token. Writes carry the
/// headers the viewer's request gate expects from its own page (an `Origin` of
/// the viewer itself, `x-artifacts-share`, a JSON body), because that gate keeps
/// out other websites, not other devices on the tailnet.
struct APIClient {
    let base: URL
    let session: URLSession

    init(base: URL, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    enum Failure: LocalizedError {
        case unreachable(String)
        case entryNotFound
        case server(Int, String)

        var errorDescription: String? {
            switch self {
            case .unreachable(let host):
                "Can't reach \(host). Tailscale may be off on this device, or the Mac is asleep."
            case .entryNotFound:
                "Artifact or revision not found."
            case .server(let code, let message):
                message.isEmpty ? "The Mac answered \(code)." : message
            }
        }
    }

    /// Accepts what a person types: "artifacts-m5.example.ts.net", a full URL,
    /// or "127.0.0.1:7878" in a simulator. Plain hosts get https; loopback gets http.
    static func baseURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let loopback = text.hasPrefix("127.") || text.hasPrefix("localhost")
            text = (loopback ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return nil }
        // Only the origin: a pasted inbox or artifact link still connects.
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    var hostLabel: String { base.host() ?? base.absoluteString }

    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: base)!.absoluteURL
    }

    /// Returns nil when the server says nothing changed since `etag`.
    func handbacks(etag: String?) async throws -> (handbacks: [Handback], etag: String?)? {
        var request = URLRequest(url: url("/api/handbacks?all=1"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await send(request)
        if response.statusCode == 304 { return nil }
        let list = try JSONDecoder.api.decode(HandbackList.self, from: data)
        return (list.handbacks, response.value(forHTTPHeaderField: "Etag"))
    }

    /// Returns nil when the server says nothing changed since `etag`.
    func feed(project: String?, tag: String?, etag: String?) async throws -> (page: FeedPage, etag: String?)? {
        var parts = URLComponents(url: url("/api/feed"), resolvingAgainstBaseURL: true)!
        parts.queryItems = [URLQueryItem(name: "limit", value: "60")]
            + [project.map { URLQueryItem(name: "project", value: $0) }, tag.map { URLQueryItem(name: "tag", value: $0) }].compactMap { $0 }
        var request = URLRequest(url: parts.url!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await send(request)
        if response.statusCode == 304 { return nil }
        return (try JSONDecoder.api.decode(FeedPage.self, from: data), response.value(forHTTPHeaderField: "Etag"))
    }

    /// The artifact a viewer link names (see AppLink).
    func entry(at apiPath: String) async throws -> FeedEntry {
        guard let found = try await entry(at: apiPath, etag: nil) else { throw Failure.server(304, "") }
        return found.entry
    }

    /// Returns nil when the server says nothing changed since `etag`.
    func entry(at apiPath: String, etag: String?) async throws -> (entry: FeedEntry, pinned: Bool, etag: String?)? {
        var request = URLRequest(url: url(apiPath))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch Failure.server(404, _) {
            throw Failure.entryNotFound
        }
        if response.statusCode == 304 { return nil }
        struct Detail: Decodable { let entry: FeedEntry; let pinned: Bool }
        let detail = try JSONDecoder.api.decode(Detail.self, from: data)
        return (detail.entry, detail.pinned, response.value(forHTTPHeaderField: "Etag"))
    }

    /// The route that always answers with the artifact's newest revision.
    func latestPath(_ entry: FeedEntry) -> String {
        "/api/latest/\(AppLink.pathSegment(entry.projectId))/\(AppLink.pathSegment(entry.slug))"
    }

    /// Every answer at once, so the agent is woken a single time.
    func reply(to handback: Handback, answers: [[String: Any]]) async throws {
        _ = try await write("/api/handbacks/\(handback.id)/replies", ["answers": answers])
    }

    /// A comment on the revision being viewed, with what the user drew on it.
    func comment(on entry: FeedEntry, body: String, sketch: String?) async throws {
        var payload: [String: Any] = ["body": body]
        if let sketch { payload["sketch"] = sketch }
        _ = try await write("/api/entry/\(entry.id)/comments", payload)
    }

    /// Keeps the artifact above the feed through its later revisions, or lets it go.
    func setPinned(_ entry: FeedEntry, _ pinned: Bool) async throws {
        _ = try await write("/api/entry/\(entry.id)/pin", ["pinned": pinned])
    }

    /// Puts a waiting handback aside, or brings it back. The agent isn't told.
    func setDismissed(_ handback: Handback, _ dismissed: Bool) async throws {
        var request = URLRequest(url: url("/api/handbacks/\(handback.id)/dismiss"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["dismissed": dismissed])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-artifacts-share")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        _ = try await send(request)
    }

    /// Deletes a handback for good, with its replies, files and attached report.
    func deleteHandback(_ handback: Handback) async throws {
        var request = URLRequest(url: url("/api/handbacks/\(handback.id)"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-artifacts-share")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        _ = try await send(request)
    }

    /// Tells the Mac where to push. Returns whether the Mac has its APNs key.
    func registerDevice(token: String) async throws -> Bool {
        #if DEBUG
        let environment = "development" // debug builds get sandbox tokens
        #else
        let environment = "production"
        #endif
        var body: [String: Any] = ["token": token, "environment": environment, "name": UIDevice.current.name]
        if Platform.isMac { body["platform"] = "mac" }
        let data = try await write("/api/devices", body)
        struct Reply: Decodable { let pushConfigured: Bool }
        return try JSONDecoder.api.decode(Reply.self, from: data).pushConfigured
    }

    func unregisterDevice(token: String) async throws {
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        _ = try await write("/api/devices/remove", ["token": token, "environment": environment])
    }

    private func write(_ path: String, _ body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-artifacts-share")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        return try await send(request).0
    }

    func text(of entry: FeedEntry, reload: Bool = false) async throws -> String {
        var request = URLRequest(url: storeURL(entry))
        if reload { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let (data, _) = try await send(request)
        return String(decoding: data, as: UTF8.self)
    }

    /// The handback's card visual as a sandboxed page with the built-in styles.
    func cardURL(_ handback: Handback) -> URL { url("/api/handbacks/\(handback.id)/card") }

    /// One attached screenshot or recording, streamed with byte ranges.
    func mediaURL(_ handback: Handback, _ index: Int) -> URL { url("/api/handbacks/\(handback.id)/media/\(index)") }

    /// A drawing sent with a comment or a reply.
    func sketchURL(_ name: String) -> URL { url("/api/sketches/\(AppLink.pathSegment(name))") }

    /// The stored file itself, sanitized by the viewer for HTML.
    func storeURL(_ entry: FeedEntry) -> URL { url("/api/store/\(entry.id)/") }
    /// A canvas is drawn by the viewer's own page; its entry file is only the layout.
    func canvasURL(_ entry: FeedEntry) -> URL { url("/c/\(entry.id)") }
    func canvasPreviewURL(_ entry: FeedEntry) -> URL { url("/c/\(entry.id)?preview") }

    /// The viewer's own page for this artifact: what Share hands out.
    func permalink(_ entry: FeedEntry) -> URL {
        let project = entry.projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.projectId
        let slug = entry.slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.slug
        return url("/p/\(project)/\(slug)")
    }

    private var origin: String {
        var parts = URLComponents()
        parts.scheme = base.scheme
        parts.host = base.host()
        parts.port = base.port
        return parts.string ?? base.absoluteString
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 15
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw Failure.unreachable(hostLabel)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreachable(hostLabel) }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            throw Failure.server(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return (data, http)
    }
}
