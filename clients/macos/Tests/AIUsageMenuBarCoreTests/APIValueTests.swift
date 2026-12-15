import XCTest
@testable import AIUsageMenuBarCore

final class APIValueTests: XCTestCase {
    func testAmountCoverageAndRounding() {
        func amount(_ nano: Int, _ priced: Int = 5, _ reference: Int = 0) -> String {
            ValueGroup(name: nil, tokens: 5, priced: priced, nano: nano, reference: reference,
                       providers: nil, models: nil).dollars
        }
        XCTAssertEqual(amount(1), "<$1")
        XCTAssertEqual(amount(0, 0), "—")
        XCTAssertEqual(amount(999_500_000_000), "$1,000")
        XCTAssertEqual(amount(2_499_000_000, 4, 3), "$2")
    }

    func testReferenceAndPartialCoverageStayInDetails() {
        let group = ValueGroup(name: "Google", tokens: 500, priced: 480, nano: 7_000_000_000,
                               reference: 200, providers: nil, models: nil)
        XCTAssertEqual(StatusDisplay.both.title(tokens: "500", value: group), "500 · $7")
        XCTAssertEqual(StatusDisplay.usd.title(tokens: "500", value: group), "$7")
        XCTAssertTrue(group.helpText.contains("20 Token"))
        XCTAssertTrue(group.helpText.contains("参考价"))
    }

    func testStatusModesRoundTripIndependentlyOfUsage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let row = ValueGroup(name: nil, tokens: 500, priced: 500, nano: 7_000_000_000,
                             reference: 0, providers: nil, models: nil)
        for (mode, text) in [(StatusDisplay.tokens, "500"), (.usd, "$7"), (.both, "500 · $7")] {
            try mode.save(root: root)
            XCTAssertEqual(StatusDisplay.load(root: root).title(tokens: "500", value: row), text)
        }
    }
}
