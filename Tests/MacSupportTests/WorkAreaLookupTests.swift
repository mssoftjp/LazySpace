import CoreGraphics
import XCTest
@testable import MacSupport

/// `MacWindowSystem.workArea(forSpace:)` reads SkyLight's display list only when more than one screen could show the Space.
final class WorkAreaLookupTests: XCTestCase {
    private let main = CGRect(x: 0, y: 25, width: 1512, height: 920)
    private let side = CGRect(x: 1512, y: 0, width: 1920, height: 1055)

    private func display(_ uuid: String, showing space: UInt64?) -> SpaceObserver.ManagedDisplay {
        .init(display: uuid, currentSpace: space, spaces: space.map { [$0] } ?? [], spaceTypes: [])
    }

    /// The lookup before this change: always the display list, then the matching screen or the menu-bar screen.
    private func reference(_ space: UInt64?, displays: [SpaceObserver.ManagedDisplay]?, area: (String?) -> CGRect, primary: CGRect) -> CGRect {
        guard let displays, let space else { return primary }
        return area(displays.first { $0.currentSpace == space }?.display)
    }

    private func lookup(_ space: UInt64?, screens: Int, displays list: [SpaceObserver.ManagedDisplay]?,
                        area: @escaping (String?) -> CGRect, primary: CGRect) -> (area: CGRect, reads: Int) {
        var reads = 0
        let displays: (() -> [SpaceObserver.ManagedDisplay])? = list.map { list in { reads += 1; return list } }
        let result = MacWindowSystem.workArea(forSpace: space, screenCount: screens, displays: displays,
                                              primary: { primary }, display: area)
        return (result, reads)
    }

    func testOneScreenAnswersWithoutTheDisplayList() {
        // With one screen every display identifier, matched or not, falls back to that screen.
        let only: (String?) -> CGRect = { _ in self.main }
        let lists: [[SpaceObserver.ManagedDisplay]] = [[display("A", showing: 7)], [display("A", showing: 8)], []]
        for list in lists {
            for space: UInt64? in [7, nil] {
                let got = lookup(space, screens: 1, displays: list, area: only, primary: main)
                XCTAssertEqual(got.reads, 0)
                XCTAssertEqual(got.area, reference(space, displays: list, area: only, primary: main))
            }
        }
        XCTAssertEqual(lookup(7, screens: 1, displays: nil, area: only, primary: main).area, main, "Spaces unobservable")
    }

    func testNoScreenAnswersZeroWithoutTheDisplayList() {
        let none: (String?) -> CGRect = { _ in .zero }
        let got = lookup(7, screens: 0, displays: [display("A", showing: 7)], area: none, primary: .zero)
        XCTAssertEqual(got.reads, 0)
        XCTAssertEqual(got.area, .zero)
    }

    func testSeveralScreensStillMatchTheDisplayShowingTheSpace() {
        let area: (String?) -> CGRect = { $0 == "B" ? self.side : self.main }
        let list = [display("A", showing: 7), display("B", showing: 9)]
        for (space, expected) in [(UInt64(9), side), (7, main), (42, main)] as [(UInt64, CGRect)] {
            let got = lookup(space, screens: 2, displays: list, area: area, primary: main)
            XCTAssertEqual(got.reads, 1, "space \(space)")
            XCTAssertEqual(got.area, expected, "space \(space)")
            XCTAssertEqual(got.area, reference(space, displays: list, area: area, primary: main))
        }
        let unknown = lookup(nil, screens: 2, displays: list, area: area, primary: main)
        XCTAssertEqual(unknown.reads, 0, "an unknown Space never needed the list")
        XCTAssertEqual(unknown.area, main)
    }

    func testTopLeftUsesTheMenuBarScreenHeight() {
        let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(Screens.topLeft(CGRect(x: 0, y: 0, width: 1512, height: 920), primaryFrame: primary),
                       CGRect(x: 0, y: 62, width: 1512, height: 920))
        XCTAssertEqual(Screens.topLeft(CGRect(x: 1512, y: -100, width: 1920, height: 1080), primaryFrame: primary),
                       CGRect(x: 1512, y: 2, width: 1920, height: 1080))
        let rect = CGRect(x: 1, y: 2, width: 3, height: 4)
        XCTAssertEqual(Screens.topLeft(rect, primaryFrame: nil), rect, "no screen leaves the rect as it is")
    }

    /// `limit-window-width` uses the whole height of the screen holding the work area, also for a display beside or above the main one.
    func testScreenHeightIsTheWholeScreenHoldingTheWorkArea() {
        let frames = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -458, width: 3440, height: 1440),
                      CGRect(x: -2560, y: 0, width: 2560, height: 1440)]
        XCTAssertEqual(Screens.height(containing: CGRect(x: 0, y: 33, width: 1512, height: 879), frames: frames), 982, "the Dock below is not taken off")
        XCTAssertEqual(Screens.height(containing: CGRect(x: 1512, y: -433, width: 3440, height: 1410), frames: frames), 1440)
        XCTAssertEqual(Screens.height(containing: CGRect(x: -2560, y: 25, width: 2560, height: 1415), frames: frames), 1440)
        XCTAssertEqual(Screens.height(containing: CGRect(x: 9000, y: 0, width: 100, height: 100), frames: frames), 0)
    }
}
