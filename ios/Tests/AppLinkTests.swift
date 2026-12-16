import XCTest
@testable import Artifacts

final class AppLinkTests: XCTestCase {
    private func link(_ path: String) -> AppLink? {
        AppLink(URL(string: "https://artifacts.example.ts.net\(path)")!)
    }

    func testHandback() {
        XCTAssertEqual(link("/inbox/hb_0123"), .handback("hb_0123"))
    }

    func testArtifactPermalinkKeepsEncoding() {
        XCTAssertEqual(link("/p/proj_abc/my%20report"), .artifact(apiPath: "/api/latest/proj_abc/my%20report"))
    }

    func testProjectFeed() {
        XCTAssertEqual(link("/p/proj_dd794816fd4f"), .project("proj_dd794816fd4f"))
    }

    func testRevision() {
        XCTAssertEqual(link("/a/art_1234?from=inbox"), .artifact(apiPath: "/api/entry/art_1234"))
    }

    func testOnlyTheInstallerMarkerIsAnInstallCheck() throws {
        let check = try XCTUnwrap(URL(string: "https://viewer.example/a/rev1?install-check"))
        let ordinary = try XCTUnwrap(URL(string: "https://viewer.example/a/rev1?from=inbox"))
        XCTAssertTrue(AppLink.isInstallCheck(check))
        XCTAssertFalse(AppLink.isInstallCheck(ordinary))
    }

    func testOtherPagesStayInSafari() {
        XCTAssertNil(link("/"))
        XCTAssertNil(link("/inbox"))
        XCTAssertNil(link("/api/feed"))
    }

    func testContentLinksUseTheConnectedServerAndANativeRoute() throws {
        let server = try XCTUnwrap(URL(string: "https://viewer.example:8443"))
        let cases: [(String, AppLink?)] = [
            ("https://VIEWER.example:8443/p/work/my%20notes", .artifact(apiPath: "/api/latest/work/my%20notes")),
            ("https://viewer.example:8443/a/rev1?from=inbox", .artifact(apiPath: "/api/entry/rev1")),
            ("https://viewer.example:8443/inbox/card1", .handback("card1")),
            ("https://viewer.example:8443/p/work", .project("work")),
            ("artifacts://inbox/card1", .handback("card1")),
            ("https://github.com/p/work/notes", nil),
            ("https://viewer.example.other.org:8443/a/rev1", nil),
            ("https://viewer.example:8443/api/feed", nil),
            ("https://viewer.example/a/rev1", nil),
            ("http://viewer.example:8443/a/rev1", nil),
            ("mailto:reader@example.org", nil),
        ]
        for (address, expected) in cases {
            XCTAssertEqual(AppLink(try XCTUnwrap(URL(string: address)), server: server), expected, address)
        }
        let local = try XCTUnwrap(URL(string: "http://localhost:7878"))
        let localCard = try XCTUnwrap(URL(string: "http://localhost:7878/inbox/card1"))
        XCTAssertEqual(AppLink(localCard, server: local), .handback("card1"))
        let https = try XCTUnwrap(URL(string: "https://viewer.example"))
        let defaultPort = try XCTUnwrap(URL(string: "https://viewer.example:443/inbox/card1"))
        XCTAssertEqual(AppLink(defaultPort, server: https), .handback("card1"))
    }
}
