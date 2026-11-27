import Foundation

/// A link to the Mac's viewer that iOS handed the app instead of Safari. The
/// viewer's /.well-known/apple-app-site-association says which pages the app
/// takes: an artifact (`/p/:project/:slug`, `/a/:entryId`) and a handback.
/// The same paths come as `artifacts://inbox/:id` from the web's Open in app.
enum AppLink: Equatable {
    case handback(String)
    /// The API route that answers `{ entry }` for the page.
    case artifact(apiPath: String)
    /// `/p/:projectId` with no artifact: that project's artifacts.
    case project(String)

    init?(_ url: URL) {
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.scheme == Self.scheme, let host = url.host() { parts.insert(host, at: 0) }
        switch (parts.first, parts.count) {
        case ("inbox", 2): self = .handback(parts[1])
        case ("a", 2): self = .artifact(apiPath: "/api/entry/\(Self.pathSegment(parts[1]))")
        case ("p", 2): self = .project(parts[1])
        case ("p", 3): self = .artifact(apiPath: "/api/latest/\(Self.pathSegment(parts[1]))/\(Self.pathSegment(parts[2]))")
        default: return nil
        }
    }

    static let scheme = "artifacts"

    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    static func pathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }
}
