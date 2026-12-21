import ApplicationServices
import XCTest
@testable import MacSupport

final class AXTrustTests: XCTestCase {
    func testAllAppCheckRequiresBothConstants() {
        let key = "kAXTrustedCheckOptionTargetBundleIdentifier"
        let target = "kAXTrustedCheckTargetAllApplications"
        let values = [key: "target" as CFString, target: "all" as CFString]
        for missing in [key, target] {
            let options = AXTrust.allAppOptions { $0 == missing ? nil : values[$0] }
            XCTAssertNil(options)
        }
        let options = AXTrust.allAppOptions { values[$0] }
        XCTAssertEqual(options as? [String: String], ["target": "all"])
    }

    func testSystemExportsAllAppOptionsOnSupportedSystems() {
        if #available(macOS 27.3, *) {
            XCTAssertNotNil(AXTrust.systemAllAppOptions)
        }
    }
}
