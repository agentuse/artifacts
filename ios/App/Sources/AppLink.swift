import Foundation

/// Native destinations shared by links in content, universal links and the
/// viewer's “Open in app” action.
enum AppLink: Equatable {
    case handback(String)
    /// The API route that answers `{ entry }` for the page.
    case artifact(apiPath: String)
    /// `/p/:projectId` with no artifact: that project's artifacts.
    case project(String)

    init?(_ url: URL, server: URL) {
        guard url.scheme?.lowercased() == Self.scheme || Self.sameServer(url, server) else { return nil }
        self.init(url)
    }

    static func sameServer(_ url: URL, _ server: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              scheme == server.scheme?.lowercased(), let host = url.host(),
              host.lowercased() == server.host()?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (url.port ?? defaultPort) == (server.port ?? defaultPort)
    }

    init?(_ url: URL) {
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.scheme?.lowercased() == Self.scheme, let host = url.host() { parts.insert(host, at: 0) }
        switch (parts.first, parts.count) {
        case ("inbox", 2): self = .handback(parts[1])
        case ("a", 2): self = .artifact(apiPath: "/api/entry/\(Self.pathSegment(parts[1]))")
        case ("p", 2): self = .project(parts[1])
        case ("p", 3): self = .artifact(apiPath: "/api/latest/\(Self.pathSegment(parts[1]))/\(Self.pathSegment(parts[2]))")
        default: return nil
        }
    }

    static let scheme = "artifacts"

    /// The Mac installer opens links repeatedly to see that macOS hands them to
    /// this app. Receiving one is the whole test, so the app must not navigate.
    static func isInstallCheck(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "install-check" } ?? false
    }

    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    static func pathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }
}
