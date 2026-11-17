import Foundation

/// A link to the Mac's viewer that iOS handed the app instead of Safari. The
/// viewer's /.well-known/apple-app-site-association says which pages the app
/// takes: an artifact (`/p/:project/:slug`, `/a/:entryId`) and a handback.
enum AppLink: Equatable {
    case handback(String)
    /// The API route that answers `{ entry }` for the page.
    case artifact(apiPath: String)

    init?(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        switch (parts.first, parts.count) {
        case ("inbox", 2): self = .handback(parts[1])
        case ("a", 2): self = .artifact(apiPath: "/api/entry/\(Self.encode(parts[1]))")
        case ("p", 3): self = .artifact(apiPath: "/api/latest/\(Self.encode(parts[1]))/\(Self.encode(parts[2]))")
        default: return nil
        }
    }

    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private static func encode(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }
}
