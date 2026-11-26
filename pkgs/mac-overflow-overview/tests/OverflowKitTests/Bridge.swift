import XCTest
@testable import OverflowKit
import OverflowSelfTests

final class SelfTestBridge: XCTestCase {
    func testBuiltInSelfTestSuitePasses() {
        let failures = SelfTest.run()
        XCTAssertEqual(failures, 0, "built-in self-test suite reported \(failures) failure(s)")
    }
}
