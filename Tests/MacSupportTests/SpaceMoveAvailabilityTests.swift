import XCTest
@testable import MacSupport

final class SpaceMoveAvailabilityTests: XCTestCase {
    func testExclusionIsLimitedToMacOS273() {
        func allowed(_ major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
            PrivateSymbols.allowsBridgedMove(on: .init(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        XCTAssertTrue(allowed(26, 3))
        XCTAssertTrue(allowed(27, 2))
        XCTAssertFalse(allowed(27, 3))
        XCTAssertFalse(allowed(27, 3, 1))
        XCTAssertTrue(allowed(27, 4))
    }

    func testSystemDoesNotOfferUnresponsiveMoveOnMacOS273() throws {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        try XCTSkipUnless(os.majorVersion == 27 && os.minorVersion == 3)
        XCTAssertNil(PrivateSymbols.bridgedSpaceMove)
        XCTAssertNil(SpaceControl.systemDirectPath(raise: { _, _, _ in .refused }).move)
    }
}
