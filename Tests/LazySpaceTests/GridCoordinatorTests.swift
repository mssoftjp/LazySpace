import XCTest
import LayoutCore
import Operations
import Settings
@testable import LazySpaceApp

/// `max-columns` in the Coordinator: which arrangements rebuild the grid or change it where windows come and go, and that saving the setting moves nothing.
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

    func testShownSpaceDoesNotResumeAfterOneMembershipFailure() {
        system.hiddenSpaces = true
        system.shownSpaces = [8]
        system.spaceOf = [a: 8, b: 8]
        let control = OperationControl()
        let other = OtherSpaceWindowSystem(base: system, control: control, space: 8, mode: .shown(display: "D1"), windows: [a, b])
        system.onHiddenWriteBetweenSetters = { [unowned self] id in
            system.onHiddenWriteBetweenSetters = nil
            system.spacesSequence[id] = [[8], []]
        }
        let op = ArrangeOperation(system: other, control: control, knowledge: ConstraintKnowledge(), limits: OperationLimits(settleDelay: 0))
        XCTAssertEqual(op.run().outcome, .interrupted)
        XCTAssertEqual(system.hiddenWrites.count, 1)
    }

    func testManualArrangementRemembersHiddenWindowsOmittedByAccessibility() throws {
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        let w = try freshGrid(2, saved: home)
        coordinator.setCurrentSpaceAutoPaused(true)
        system.hiddenPIDs = [1, 2]
        system.hiddenFromCensus = Set(w)
        system.omittedFromAX = Set(w)
        coordinator.arrange(source: "menu")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, [])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        system.omittedFromAX = []
        coordinator.setCurrentSpaceAutoPaused(false)
        _ = coordinator.integrateForeground(w, beside: nil)
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"], home)
    }

    func testManualArrangementRemembersAllHiddenWindows() throws {
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        let w = try freshGrid(2, saved: home)
        coordinator.setCurrentSpaceAutoPaused(true)
        system.kind = .hiddenApp
        coordinator.arrange(source: "menu")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, [])
        system.kind = .standard
        coordinator.setCurrentSpaceAutoPaused(false)
        _ = coordinator.integrateForeground(w, beside: nil)
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"], home)
    }

    func testMenuArrangementReturnsToMain() throws {
        _ = try freshGrid(2, config: "[mode.review]\nreturn-to-main = true\n[mode.review.keys]\nmode-main = \"esc\"\n")
        _ = coordinator.setMode("review", source: "test")
        XCTAssertEqual(coordinator.mode, "review")
        let delegate = AppDelegate(showReadyAtLaunch: false, coordinator: coordinator)
        _ = delegate.perform(NSSelectorFromString("arrangeAction"))
        drain()
        XCTAssertEqual(coordinator.mode, Config.mainModeName)
    }

    func testBatchWithFocusUsesScreenOrder() throws {
        let w = try freshGrid(2)
        let c = WindowID(3), d = WindowID(4)
        system.frames[c] = CGRect(x: 800, y: 20, width: 400, height: 300)
        system.frames[d] = CGRect(x: 10, y: 20, width: 400, height: 300)
        system.pids[c] = 3
        system.pids[d] = 4
        _ = coordinator.integrateForeground([c, d], beside: w[0])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [w, [d, c]])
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
                           frames: [WindowID: CGRect]? = nil, area: CGRect? = nil) throws -> [WindowID] {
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
        if let area { system.area = area }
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

    /// A new window goes to the end whatever has focus, and the grid is wrapped again: AB/CD with E is A/BC/DE, and with F AB/CD/EF.
    func testANewWindowJoinsAtTheEndWhateverHasFocus() throws {
        let w = try freshGrid(4)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        system.focused = w[0]
        let new = WindowID(5)
        system.frames[new] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[new] = 5
        coordinator.integrateProtected([new])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], new]])
        let top = try XCTUnwrap(system.frames[w[0]]), second = try XCTUnwrap(system.frames[w[1]])
        XCTAssertGreaterThan(top.width, second.width * 1.9, "the short row on top takes the whole width")
        system.focused = new
        let next = WindowID(6)
        system.frames[next] = CGRect(x: 120, y: 200, width: 420, height: 320)
        system.pids[next] = 6
        coordinator.integrateProtected([next])
        drain()
        let grid = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(grid.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]], [new, next]])
        XCTAssertTrue(grid.automaticShape)
    }

    /// `end` places a new window the same way: AB with C is A/BC.
    func testANewWindowGoesToTheEndWithEndPlacementToo() throws {
        let w = try freshGrid(2, config: "max-columns = 2\nnew-window-placement = \"end\"\n")
        system.focused = w[0]
        let new = WindowID(3)
        system.frames[new] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[new] = 3
        coordinator.integrateProtected([new])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], new]])
    }

    /// Floating a window from a row of two moves the window alone in its row into the slot; floating it back restores the home.
    func testFloatingAWindowMovesASingleWindowIntoItsSlotAndBack() throws {
        let w = try freshGrid(5)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        // The front app owns the focused window.
        system.focused = w[2]
        system.frontPID = 3
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[0]], [w[3], w[4]]])
        system.focused = w[2]
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, true)
    }

    /// Floating the last window wraps the rest again (AB/CD less D is A/BC); floating it back takes AB/CD back.
    func testFloatingTheLastWindowWrapsTheRestAndBack() throws {
        let w = try freshGrid(4)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        system.focused = w[3]
        system.frontPID = 4
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        system.focused = w[3]
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(w[3]) ?? false)
    }

    /// After launch, the display fit takes the column count that fits now: a saved 2 + 2 is one row of four with `max-columns = 4`.
    func testTheLaunchFitTakesTheCountThatFitsNow() throws {
        let w = (1...4).map { WindowID(UInt32($0)) }
        let saved = Planner.gridLayout(w, columns: 2)
        _ = try freshGrid(4, config: "max-columns = 4\n", saved: saved)
        arrive()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [w])
    }

    /// A window joining before the launch fit ran ends that fit, so it takes the count that fits now too: with `max-columns = 4`, the saved
    /// 2 + 2 and the new window at the end become 1 + 4.
    func testAnArrangementBeforeTheLaunchFitTakesTheCountThatFitsNow() throws {
        let w = (1...4).map { WindowID(UInt32($0)) }
        _ = try freshGrid(4, config: "max-columns = 4\n", saved: Planner.gridLayout(w, columns: 2))
        system.focused = w[0]
        let new = WindowID(5)
        system.frames[new] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[new] = 5
        coordinator.integrateProtected([new])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2], w[3], new]])
    }

    /// E/AB/CD: C leaves (E takes its slot, AB/ED), then D, now last, leaves (the rest wrapped again, A/BE); both come back together as
    /// E/AB/CD.
    func testWindowsThatLeftOneAfterAnotherComeBackTogether() throws {
        let w = try freshGrid(5)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        arrive()
        system.focused = w[1]
        system.hiddenPIDs = [4]
        system.hiddenFromCensus = [w[3]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]]])
        system.hiddenPIDs = [4, 5]
        system.hiddenFromCensus = [w[3], w[4]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1]], [w[2], w[0]]])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
    }

    /// The last window leaving wraps the rest again and takes its home back when it returns: AB/CD less D (hidden) is A/BC; a window that
    /// opens and closes meanwhile leaves A/BC as it was, and D back is AB/CD.
    func testTheLastWindowLeavingWrapsTheRestAndComesBackHome() throws {
        let w = try freshGrid(4)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        arrive()
        system.focused = w[0]
        system.hiddenPIDs = [4]
        system.hiddenFromCensus = [w[3]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        // E opens and closes again: A/BC with E is AB/CE, and without it A/BC again.
        let e = WindowID(5)
        system.frames[e] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[e] = 5
        coordinator.integrateProtected([e])
        drain()
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1]], [w[2], e]])
        system.frames[e] = nil
        system.pids[e] = nil
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
    }

    /// A window that goes to another Space leaves its row like a closed one: with `max-columns = 2`, E/AB/CD less C is AB/ED, and C coming
    /// back within the departure memory restores E/AB/CD.
    func testAWindowGoneToAnotherSpaceLetsASingleWindowTakeItsSlot() throws {
        let w = try freshGrid(5)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        arrive()
        system.focused = w[1]
        // On Space 9: off screen here, and SkyLight puts it on that Space only.
        system.hiddenSpaces = true
        system.spaceOf[w[3]] = 9
        system.hiddenFromCensus = [w[3]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]]])
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, true)
        system.spaceOf[w[3]] = 7
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
    }

    /// A window that turns out too wide once written is placed again by the same rule before anything floats: A/BC with D is AB/CD, and D,
    /// at least 1380 wide on 1400 × 1100, shares no row, while one column of four is too tall; with no count holding the grid wrapped again,
    /// the rows stay and D takes a row of its own at the bottom (A/BC/D), which holds every minimum.
    func testANewWindowFoundTooWideWhileWritingTakesTheNextPlaceInsteadOfFloating() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = try freshGrid(3, frames: [WindowID(1): CGRect(x: 0, y: 0, width: 1400, height: 550),
                                          WindowID(2): CGRect(x: 0, y: 550, width: 700, height: 550),
                                          WindowID(3): CGRect(x: 700, y: 550, width: 700, height: 550)], area: area)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        let known = [w[0]: CGSize(width: 900, height: 350), w[1]: CGSize(width: 300, height: 350), w[2]: CGSize(width: 300, height: 350)]
        for (id, size) in known {
            system.minimums[id] = size
            coordinator.knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                                 spaceID: 7, workArea: area, tolerance: 1)
        }
        let d = WindowID(4)
        system.frames[d] = CGRect(x: 0, y: 200, width: 1380, height: 400)
        system.pids[d] = 4
        system.minimums[d] = CGSize(width: 1380, height: 300)
        system.focused = w[0]
        coordinator.integrateProtected([d])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [d]])
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(d) ?? false)
        // Later automatic arrangements leave it so.
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [d]])
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(d) ?? false)
    }

    /// 1400 × 1100 with E/AB/CD, every window but E known at least 300 × 350.
    private func knownGridOfFive() throws -> [WindowID] {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = try freshGrid(5, area: area)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        for id in w {
            system.minimums[id] = CGSize(width: 300, height: 350)
            coordinator.knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50),
                                                 actual: CGRect(x: 0, y: 0, width: 300, height: 350), spaceID: 7, workArea: area, tolerance: 1)
        }
        return w
    }

    /// Floating the only window of a grid empties the layout; floating it back brings it back.
    func testFloatingTheOnlyWindowEmptiesTheGridAndBack() throws {
        let w = try freshGrid(1)
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, w)
        system.focused = w[0]
        system.frontPID = 1
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs ?? [], [])
        XCTAssertTrue(coordinator.state.floating["7"]?.contains(w[0]) ?? false)
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs, w)
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(w[0]) ?? false)
    }

    /// Floating C from E/AB/CD moves E into its slot (AB/ED); when E turns out at least 1380 wide while writing, the float still happens and
    /// E keeps its own row instead (E/AB/D).
    func testFloatingWhenTheMovedWindowTurnsOutTooWideKeepsItsRow() throws {
        let w = try knownGridOfFive()
        system.minimums[w[0]] = CGSize(width: 1380, height: 300)
        system.focused = w[3]
        system.frontPID = 4
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[4]]])
        XCTAssertTrue(coordinator.state.floating["7"]?.contains(w[3]) ?? false)
    }

    /// Floating C back into AB/ED takes E/AB/CD back; when C turns out at least 1380 wide while writing, its home has no room, and joining
    /// at the end no count holds the grid wrapped again on 1400 × 1100, so the rows stay and C takes a row of its own at the bottom
    /// (AB/ED/C): the float back still happens.
    func testFloatingBackWhenTheWindowTurnsOutTooWideGoesWhereThereIsRoom() throws {
        let w = try knownGridOfFive()
        system.focused = w[3]
        system.frontPID = 4
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]]])
        // While floating, C is made wider than it can now get narrow.
        system.minimums[w[3]] = CGSize(width: 1380, height: 300)
        system.frames[w[3]] = CGRect(x: 0, y: 0, width: 1380, height: 400)
        system.focused = w[3]
        _ = coordinator.edit(.toggleFloat, source: "test")
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]], [w[3]]])
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(w[3]) ?? false)
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]], [w[3]]])
        XCTAssertFalse(coordinator.state.floating["7"]?.contains(w[3]) ?? false)
    }

    /// Every window of the grid left, then they come back in one observation together with a new window: they take their home back first and
    /// the new window goes to the end (A/BX), not the other way round.
    func testWindowsBackToAnEmptiedGridComeBeforeANewWindow() throws {
        let w = try freshGrid(2, config: "max-columns = 2\nnew-window-placement = \"end\"\n")
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [w])
        arrive()
        system.hiddenPIDs = [1, 2]
        system.hiddenFromCensus = Set(w)
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs ?? [], [])
        let x = WindowID(3)
        system.frames[x] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[x] = 3
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], x]])
    }

    /// A custom layout keeps its own placement when it was emptied: with one per row and `end`, A/B left, then back in one observation with
    /// a new window C, takes A/B back and C at its true end (A/B/C), not a new row on top or beside the focused window.
    func testWindowsBackToAnEmptiedCustomLayoutTakeTheNewWindowAtTheEnd() throws {
        let custom = Layout(root: .split(.vertical, children: [.leaf(a), .leaf(b)], ratios: [0.3, 0.7]))
        let w = try freshGrid(2, config: "max-columns = 1\nnew-window-placement = \"end\"\n", saved: custom,
                              frames: [a: CGRect(x: 0, y: 0, width: 1920, height: 324), b: CGRect(x: 0, y: 324, width: 1920, height: 756)])
        arrive()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1]]])
        XCTAssertEqual(coordinator.state.layouts["7"]?.automaticShape, false)
        system.hiddenPIDs = [1, 2]
        system.hiddenFromCensus = Set(w)
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.windowIDs ?? [], [])
        let c = WindowID(3)
        system.frames[c] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[c] = 3
        system.focused = w[0]
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1]], [c]])
    }

    /// A window asked to join that is gone by the time the arrangement observes takes no place: A/BC with X and Y, X closed meanwhile, is
    /// AB/CY.
    func testAWindowGoneBeforeTheArrangementTakesNoPlace() throws {
        let w = try freshGrid(3)
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        let x = WindowID(4), y = WindowID(5)
        system.frames[y] = CGRect(x: 80, y: 200, width: 420, height: 320)
        system.pids[y] = 5
        system.focused = w[0]
        coordinator.integrateForeground([x, y], beside: w[0])
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0], w[1]], [w[2], y]])
    }

    /// C and D minimized together from E/AB/CD leave E/AB; coming back one at a time, each takes its own row back: E/AB/C, then E/AB/CD.
    func testWindowsThatLeftTogetherComeBackOneAtATimeToTheirRow() throws {
        let w = try freshGrid(5)
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        arrive()
        system.focused = w[1]
        system.hiddenPIDs = [4, 5]
        system.hiddenFromCensus = [w[3], w[4]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        system.hiddenPIDs = [5]
        system.hiddenFromCensus = [w[4]]
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        system.hiddenPIDs = []
        system.hiddenFromCensus = []
        ticks()
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
    }

    /// C goes to Space 8 while the user goes there too: Space 7, hidden, is redistributed to AB/ED. C joins 8, leaves it again for 7, and on 7
    /// takes its home back (E/AB/CD): the hidden redistribution remembered where C was on 7, and leaving 8 did not replace that.
    func testAWindowBackFromAnotherSpaceAfterAHiddenRedistributionTakesItsHomeBack() throws {
        let w = (1...5).map { WindowID(UInt32($0)) }, z = WindowID(6)
        drain()
        let fresh = root.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try "max-columns = 2\n".write(to: fresh.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        var state = PersistedState()
        state.layouts = ["7": Planner.gridLayout(w, columns: 2), "8": Planner.gridLayout([z], columns: 2)]
        StateStore(root: fresh).save(state)
        system = CoordinatorSystem()
        system.hiddenSpaces = true
        system.frames = Dictionary(uniqueKeysWithValues: (w + [z]).enumerated().map { ($1, CGRect(x: CGFloat($0) * 40, y: CGFloat($0) * 30, width: 600, height: 400)) })
        system.pids = Dictionary(uniqueKeysWithValues: (w + [z]).map { ($0, Int32($0.raw)) })
        system.spaceOf = Dictionary(uniqueKeysWithValues: w.map { ($0, UInt64(7)) } + [(z, UInt64(8))])
        coordinator = Coordinator(system: system, store: StateStore(root: fresh), configURL: fresh.appendingPathComponent("config.toml"),
                                  takeCensus: system.census, takeOverview: { nil })
        coordinator.limits.settleDelay = 0
        _ = coordinator.reloadConfig(source: "test")
        let home = try XCTUnwrap(coordinator.state.layouts["7"])
        XCTAssertEqual(home.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        system.focused = w[1]
        arrive()
        // C and the user go to Space 8.
        system.spaceOf[w[3]] = 8
        system.space = 8
        system.focused = w[3]
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        for _ in 0..<4 { ticks() }
        XCTAssertFalse(system.hiddenWrites.isEmpty, "Space 7 was redistributed while hidden")
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[2]], [w[0], w[4]]])
        XCTAssertEqual(Set(coordinator.state.layouts["8"]?.windowIDs ?? []), [z, w[3]])
        // C goes back to 7, leaving 8; then the user goes to 7.
        system.spaceOf[w[3]] = 7
        system.focused = z
        ticks()
        XCTAssertEqual(coordinator.state.layouts["8"]?.windowIDs, [z])
        system.space = 7
        system.focused = w[1]
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        for _ in 0..<3 { ticks() }
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, home.gridRows?.rows)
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
        XCTAssertEqual(grid.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], w[4]]])
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
        system.hiddenPIDs = [3]
        system.hiddenFromCensus = [w[2]]
        system.focused = w[0]
        for _ in 0..<2 { coordinator.operationsQueue.sync { coordinator.tick() }; drain() }
        // The window alone on top moves into the slot.
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[1], w[0]], [w[3], w[4]]])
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
        XCTAssertEqual(coordinator.state.layouts["7"]?.gridRows?.rows, [[w[0]], [w[1], w[2], w[3]]])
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
