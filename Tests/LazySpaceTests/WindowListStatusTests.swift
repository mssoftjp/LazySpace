import AppKit
import LayoutCore
import MacSupport
import Operations
import XCTest
@testable import LazySpaceApp

/// Counts the shortcut reads `status()` makes; the window list makes none without a shortcut record.
private final class CountingDesktopSource: DesktopShortcutSource {
    var reads = 0
    func desktopNumber(of target: UInt64) -> Int? { reads += 1; return nil }
    func ordinaryDesktopCount() -> Int? { reads += 1; return 1 }
    func desktopShortcut(_ desktop: Int) -> SpaceControl.DesktopShortcutRead { reads += 1; return .off }
    func arrowShortcut(right: Bool) -> SpaceControl.ArrowShortcutRead { reads += 1; return .off }
}

extension WindowInspectLive {
    /// For tests that show the list with a full status, such as `Coordinator.status()`.
    init(spaceID: UInt64?, trusted: Bool, spaceObservationAvailable: Bool, waiting: Set<WindowID>, status: AppStatus, firstLaunchDone: Bool) {
        self.init(spaceID: spaceID, trusted: trusted, spaceObservationAvailable: spaceObservationAvailable, waiting: waiting,
                  status: WindowListStatus(status), firstLaunchDone: firstLaunchDone)
    }
}

/// The window list's status reads skip the login item, shortcuts without a record, and Dock freshness; `status()` keeps them for the CLI, menu, and Settings.
final class WindowListStatusTests: XCTestCase {
    private var root: URL!
    private var system: CoordinatorSystem!
    private var coordinator: Coordinator!
    private var source: CountingDesktopSource!
    private var settingReads = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        system = CoordinatorSystem()
        coordinator = Coordinator(system: system, store: StateStore(root: root), configURL: root.appendingPathComponent("config.toml"),
                                  takeCensus: system.census, takeOverview: { nil })
        source = CountingDesktopSource()
        coordinator.desktopShortcutSourceOverride = source
        coordinator.screenCount = { [unowned self] in settingReads += 1; return 1 }
        coordinator.dockProcessID = { [unowned self] in settingReads += 1; return 7 }
        coordinator.reordersByRecentUse = { [unowned self] in settingReads += 1; return false }
        coordinator.dockShortcutFreshness = { [unowned self] in settingReads += 1; return .current }
    }

    override func tearDownWithError() throws {
        drain()
        try? FileManager.default.removeItem(at: root)
    }

    private func drain() {
        let done = expectation(description: "drained")
        coordinator.operationsQueue.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 10)
    }

    private func listController() -> ReadyWindowController {
        let gate = WindowInspectGate()
        let controller = ReadyWindowController(
            loadInspection: ReadyWindowController.loader(coordinator, gate: gate),
            readLive: { [unowned self] in ReadyWindowController.live(from: coordinator) }, markReady: {},
            openGeneralSettings: {}, openInputMonitoringSettings: {}, outline: { _ in }, scrollerStyle: .overlay, inspectGate: gate)
        TestWindows.conceal(controller.window)
        return controller
    }

    private var shortcutReads: Int { source.reads + settingReads }

    /// Opening, the 1 s check, and status changes read no shortcut or Dock setting; `status()` still does.
    func testTheListReadsNoShortcutOrDockSettings() {
        let controller = listController()
        defer { controller.close() }
        coordinator.onChange = { [weak controller] in controller?.statusChanged() }
        controller.showWindow(nil)
        drain()
        XCTAssertEqual(controller.visibleRows().count, 2)
        for _ in 0..<3 { controller.testingTimerFired(); controller.statusChanged() }
        controller.refreshTargets()
        drain()
        XCTAssertEqual(shortcutReads, 0, "the list")

        let status = coordinator.status()
        XCTAssertGreaterThan(source.reads, 0, "status() reads the shortcuts")
        XCTAssertGreaterThan(settingReads, 0, "status() reads the Dock settings")
        XCTAssertNotNil(status.desktopShortcuts)
        XCTAssertNotNil(status.leftShortcut)
        XCTAssertFalse(status.loginItem.isEmpty)
    }

    /// The list shows the same values `status()` reports, in every availability state.
    func testTheListStatusMatchesStatus() throws {
        func check(_ label: String) {
            XCTAssertEqual(coordinator.windowListStatus(), WindowListStatus(coordinator.status()), label)
        }
        check("available")
        system.stageManagerOn = true
        check("Stage Manager")
        system.stageManagerOn = false
        system.displaysShareOneSpace = true
        check("shared Spaces")
        system.displaysShareOneSpace = false
        system.inputMode = .unavailable
        check("input unavailable")
        system.inputMode = .mouseAndKeyboard
        try "not = [toml".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        XCTAssertNotNil(coordinator.configError)
        check("configuration error")
        try "".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        coordinator.pause()
        check("paused")
        system.spaceObservationAvailable = false
        check("no Space observation")
        system.trusted = false
        check("no permission")
    }

    /// Waits on the main thread, with a limit, until `done` holds.
    private func waitUntil(_ label: String, limit: TimeInterval = 5, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done(), label)
    }

    /// While shown, the list's refreshes keep the focused window current for the CLI's next `status`, through the throttled background read;
    /// closed, they read nothing.
    func testTheListKeepsTheFocusedWindowCurrentOnlyWhileShown() {
        let controller = listController()
        defer { controller.close() }
        coordinator.onChange = { [weak controller] in controller?.statusChanged() }
        controller.showWindow(nil)
        drain()
        // Focus moves to another window while the list is shown; the next 1 s check comes after the refresh's 0.5 s throttle.
        system.focused = WindowID(2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let before = system.focusReads
        controller.testingTimerFired()
        waitUntil("the list read the focused window") { system.focusReads > before }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05)) // the cache is written right after the read
        XCTAssertEqual(coordinator.status().focusedWindow, WindowID(2), "the first status after the move")

        controller.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6)) // past the refresh's 0.5 s throttle
        let reads = system.focusReads
        controller.testingTimerFired()
        controller.statusChanged()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(system.focusReads, reads, "closed")
    }

    /// Reopening and a permission change show the state as it is now.
    func testReopeningAndAPermissionChangeShowTheCurrentState() {
        let controller = listController()
        defer { controller.close() }
        coordinator.onChange = { [weak controller] in controller?.statusChanged() }
        controller.showWindow(nil)
        drain()
        XCTAssertEqual(controller.surface().reason, "")
        controller.close()

        system.trusted = false
        controller.showWindow(nil)
        drain()
        XCTAssertEqual(controller.surface().emptyMessage, ReadyWindowController.windowsUnavailableText)
        XCTAssertEqual(controller.surface().reason, ReadyWindowController.accessibilityShort)

        system.trusted = true
        controller.testingTimerFired()
        drain()
        XCTAssertEqual(controller.surface().reason, "")
        XCTAssertEqual(controller.visibleRows().count, 2)
        XCTAssertEqual(shortcutReads, 0)
    }
}
