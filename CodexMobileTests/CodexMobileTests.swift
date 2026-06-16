@testable import CodexMobile
import XCTest

final class CodexMobileTests: XCTestCase {
    func testProjectDisplayNameUsesLastPathComponent() {
        XCTAssertEqual(
            ProjectPresentation.displayName(for: "/Users/phil/Developer/MobileCodex"),
            "MobileCodex"
        )
    }

    func testProjectParentPathKeepsRootReadable() {
        XCTAssertEqual(
            ProjectPresentation.parentPath(for: "/Users/phil/Developer/MobileCodex"),
            "/Users/phil/Developer"
        )
    }
}
