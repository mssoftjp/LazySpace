import XCTest
import LayoutCore
import Operations
import Settings
@testable import LazySpaceApp

/// `max-columns` in the Coordinator: which arrangements rebuild or wrap the grid, and that saving the setting moves nothing.
final class GridCoordinatorTests: XCTestCase {
    private var root: URL!
    private var system: CoordinatorSystem!
    private var coordinator: Coordinator!
    private let a = WindowID(1), b = WindowID(2)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = StateStore(root: root)
        var state = PersistedState()
        // A custom layout: the two windows stacked by an edit, saved without the mark.
        state.layouts["7"] = Layout(root: .split(.vertical, children: [.leaf(a), .leaf(b)], ratios: [0.3, 0.7]))
        store.save(state)
        system = CoordinatorSystem()
        system.frames = [a: CGRect(x: 0, y: 0, width: 1920, height: 324), b: CGRect(x: 0, y: 324, width: 1920, height: 756)]
        coordinator = Coordinator(system: system, store: store, configURL: root.appendingPathComponent("config.toml"), takeCensus: system.census, takeOverview: { nil })
        coordinator.limits.settleDelay = 0
    }

    override func tearDownWithError() throws {
        drain()
        try FileManager.default.removeItem(at: root)
    }

    private func drain() {
        let done = expectation(description: "Operations drained")
        coordinator.operationsQueue.async { done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    func testEachKindOfArrangementHasItsRule() {
        XCTAssertEqual(Coordinator.shapeRule(kind: "arrange"), .rebuild)
        for kind in ["auto-integrate", "auto-refit", "auto-start", "auto-reconcile", "auto-refit-hidden", "integrate-waiting", EditCommand.toggleFloat.kind] {
            XCTAssertEqual(Coordinator.shapeRule(kind: kind), .follow, kind)
        }
        for kind in [EditCommand.undo.kind, EditCommand.balance.kind, "mouse-swap", "mouse-resize", "edit:join"] {
            XCTAssertEqual(Coordinator.shapeRule(kind: kind), .keep, kind)
        }
    }

    /// Saving the setting moves nothing; the explicit arrangement then rebuilds the grid from the custom layout, and undo brings that layout back.
    func testTheExplicitArrangementRebuildsAndUndoRestoresTheCustomLayout() throws {
        try "max-columns = 2\n".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        XCTAssertNil(coordinator.configError)
        XCTAssertEqual(system.writes, 0, "saving the setting moves no window")
        let custom = coordinator.state.layouts["7"]
        coordinator.arrange(source: "test")
        drain()
        let grid = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(grid.gridRows?.rows, [[a, b]])
        XCTAssertEqual(grid.gridRows?.rowRatios, [[0.5, 0.5]])
        XCTAssertTrue(grid.automaticShape)
        XCTAssertEqual(system.frames[a]?.width, 960)
        _ = coordinator.edit(.undo, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"], custom)
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, false)
    }

    /// A grid closes up when a window's app is hidden, and the window comes back to its place in the order when the app is shown again.
    /// A fresh coordinator with no saved layout and `max-columns = 2`, over windows 1...count, after the explicit arrangement.
    private func freshGrid(_ count: Int, config: String = "max-columns = 2\n", saved: Layout? = nil,
                           frames: [WindowID: CGRect]? = nil) throws -> [WindowID] {
        let w = (1...count).map { WindowID(UInt32($0)) }
        drain()
        let fresh = root.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try config.write(to: fresh.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        if let saved {
            var state = PersistedState()
            state.layouts["7"] = saved
            StateStore(root: fresh).save(state)
        }
        system = CoordinatorSystem()
        system.frames = frames ?? Dictionary(uniqueKeysWithValues: w.enumerated().map { ($1, CGRect(x: CGFloat($0) * 40, y: CGFloat($0) * 30, width: 600, height: 400)) })
        system.pids = Dictionary(uniqueKeysWithValues: w.map { ($0, Int32($0.raw)) })
        coordinator = Coordinator(system: system, store: StateStore(root: fresh), configURL: fresh.appendingPathComponent("config.toml"),
                                  takeCensus: system.census, takeOverview: { nil })
        coordinator.limits.settleDelay = 0
        _ = coordinator.reloadConfig(source: "test")
        if saved == nil { coordinator.arrange(source: "test") }
        drain()
        return w
    }

    /// Lets the Coordinator settle on the Space as the app does: arrival, then ticks.
    private func arrive() {
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        ticks()
    }

    private func ticks() {
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
    }

    /// With `end`, a window back within the departure memory returns to its place in a custom layout too (here above the other window); only
    /// new windows go to the end.
    func testAReturningWindowKeepsItsPlaceInACustomLayoutWithEndPlacement() throws {
        let custom = Layout(root: .split(.vertical, children: [.leaf(a), .leaf(b)], ratios: [0.3, 0.7]))
        _ = try freshGrid(2, config: "max-columns = 2\nnew-window-placement = \"end\"\n", saved: custom,
                          frames: [a: CGRect(x: 0, y: 0, width: 1920, height: 324), b: CGRect(x: 0, y: 324, width: 1920, height: 756)])
        arrive()
        XCTAssertEqual(coordinator.state.layouts["7"], custom)
        system.hiddenPIDs = [1]
        system.hiddenFromCensus = [a]
        system.focused = b
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, [b])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        let back = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(back.windowIDs, [a, b])
        XCTAssertEqual(back.root?.box?.axis, .vertical, "above the other window again, not beside it")
        XCTAssertFalse(back.automaticShape)
    }

    /// Every window of a grid left, the count changed meanwhile, and they came back together: they return as the grid of the current count,
    /// not as the old one.
    func testWindowsReturningToAnEmptiedGridTakeTheCurrentCount() throws {
        let w = try freshGrid(2)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [w])
        arrive()
        system.hiddenPIDs = [1, 2]
        system.hiddenFromCensus = Set(w)
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs ?? [], [])
        try "max-columns = 1\n".write(to: root.appendingPathComponent("fresh/config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        let back = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(back.gridRows?.rows, [[w[0]], [w[1]]])
        XCTAssertTrue(back.automaticShape)
    }

    /// `beside-focused` places a new window right after the focused one in the order; the grid wraps again instead of stacking it.
    func testANewWindowGoesAfterTheFocusedWindowInTheOrder() throws {
        let w = try freshGrid(4)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        system.focused = w[0]
        let new = WindowID(5)
        system.frames[new] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[new] = 5
        coordinator.integrateProtected([new])
        drain()
        let grid = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(grid.gridRows?.rows, [[w[0], new], [w[1], w[2]], [w[3]]])
        XCTAssertTrue(grid.automaticShape)
        let first = try XCTUnwrap(system.frames[w[0]]), last = try XCTUnwrap(system.frames[w[3]])
        XCTAssertGreaterThan(last.width, first.width * 1.9, "the last row takes the whole width")
    }

    func testAHiddenWindowLeavesNoHoleAndComesBackToItsPlace() throws {
        try checkHiddenWindowComesBack(config: "max-columns = 2\n")
    }

    /// With `new-window-placement = "end"` too: a window back within the departure memory is not a new window for the end.
    func testAHiddenWindowComesBackToItsPlaceWithEndPlacement() throws {
        try checkHiddenWindowComesBack(config: "max-columns = 2\nnew-window-placement = \"end\"\n")
    }

    private func checkHiddenWindowComesBack(config: String) throws {
        let w = try freshGrid(5, config: config)
        let grid = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(grid.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]], [w[4]]])
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
        system.hiddenPIDs = [3]
        system.hiddenFromCensus = [w[2]]
        system.focused = w[0]
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1]], [w[3], w[4]]])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, grid.gridRows?.rows)
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, true)
    }

    /// Changing the setting while paused moves nothing, resuming moves nothing, and the next explicit arrangement uses the new count.
    func testASettingChangedWhilePausedWaitsForTheNextArrangement() throws {
        let w = try freshGrid(4)
        let grid = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(grid.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        coordinator.pause()
        try "max-columns = 3\n".write(to: root.appendingPathComponent("fresh/config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        XCTAssertNil(coordinator.configError)
        system.writes = 0
        XCTAssertNil(coordinator.resume())
        drain()
        XCTAssertEqual(system.writes, 0, "resuming moves nothing")
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, grid.gridRows?.rows)
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, true)
        coordinator.arrange(source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1], w[2]], [w[3]]])
    }

    /// A window floated from a custom layout and brought back after the explicit arrangement made the rest the grid joins the grid; the
    /// custom split from before it floated does not come back.
    func testAWindowFloatedFromACustomLayoutReturnsIntoTheGrid() throws {
        try "max-columns = 2\n".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        system.focused = b
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, [a])
        coordinator.arrange(source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, true)
        system.focused = b
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        let back = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(back.gridRows?.rows, [[a, b]])
        XCTAssertTrue(back.automaticShape)
    }
}
