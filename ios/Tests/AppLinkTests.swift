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

    func testOtherPagesStayInSafari() {
        XCTAssertNil(link("/"))
        XCTAssertNil(link("/inbox"))
        XCTAssertNil(link("/api/feed"))
    }
}
