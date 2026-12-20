import XCTest
import CoreGraphics
import LayoutCore
@testable import MacSupport
import Operations
@testable import LazySpaceApp

/// A census whose window list could not be read is no observation: nothing takes its empty window set for the Space's windows.
final class UnreadWindowListTests: XCTestCase {
    private var root: URL!
    private var system: CoordinatorSystem!
    private var coordinator: Coordinator!

    /// Every census fails while set.
    private var failCensus = false
    /// Census calls (counted from 1 after `censusCalls` is reset) that fail.
    private var failCalls: Set<Int> = []
    private var censusCalls = 0
    private var failures = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = StateStore(root: root)
        var state = PersistedState()
        state.layouts["7"] = Planner.rowLayout([WindowID(1), WindowID(2)], rows: 1)
        store.save(state)
        system = CoordinatorSystem()
        coordinator = Coordinator(system: system, store: store, configURL: root.appendingPathComponent("config.toml"),
                                  takeCensus: { [weak self] space in self?.census(space) ?? Census(windows: [:], frontmostPID: nil, spaceID: space) },
                                  takeOverview: { nil })
        coordinator.limits.settleDelay = 0
        _ = coordinator.arrange(source: "test")
        drain()
        tick(); tick(); tick()
        system.writes = 0
        system.focusCalls = 0
        censusCalls = 0
    }

    override func tearDownWithError() throws {
        drain()
        try? FileManager.default.removeItem(at: root)
    }

    private func census(_ space: UInt64?) -> Census {
        censusCalls += 1
        guard failCensus || failCalls.contains(censusCalls) else { return system.census(space) }
        failures += 1
        // As `WindowCensus.take` returns it when `CGWindowListCopyWindowInfo` gives nothing: the front app is still known.
        return Census(windows: [:], frontmostPID: system.frontPID, spaceID: space, windowListAvailable: false)
    }

    private func drain() {
        let done = expectation(description: "drained")
        coordinator.operationsQueue.async { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    private func tick() {
        coordinator.operationsQueue.sync { coordinator.tick() }
        drain()
    }

    /// Ticks once and returns the delay until the next tick.
    private func tickDelay() -> TimeInterval {
        let delay = coordinator.operationsQueue.sync { coordinator.tick(); return coordinator.testingNextTickDelay() }
        drain()
        return delay
    }

    private var layout: [WindowID] { coordinator.state.layouts["7"]?.windowIDs ?? [] }
    private var regularRetry: TimeInterval { coordinator.fastTickInterval + 0.1 }

    func testExcludingWindowsKeepsAnUnreadList() {
        let unread = Census(windows: [WindowID(1): 1], frontmostPID: 1, spaceID: 7, windowListAvailable: false)
        XCTAssertFalse(unread.excluding([WindowID(1)]).windowListAvailable)
    }

    /// One unread list, then several in a row: no decision, no write, and the retry waits for the regular interval.
    func testUnreadListsAreRetriedAtTheRegularIntervalWithoutDeciding() {
        failCensus = true
        for attempt in 1...5 {
            XCTAssertGreaterThan(tickDelay(), regularRetry, "attempt \(attempt) does not loop at the fast interval")
        }
        Thread.sleep(forTimeInterval: coordinator.removalHold + 0.05)
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 6)
        XCTAssertEqual(layout, [WindowID(1), WindowID(2)])
        XCTAssertEqual(system.writes, 0)
        XCTAssertEqual(system.focusCalls, 0)
        failCensus = false
        tick(); tick(); tick()
        XCTAssertEqual(layout, [WindowID(1), WindowID(2)], "recovery finds the same windows")
        XCTAssertEqual(system.writes, 0)
    }

    /// A one-window layout outlives an outage longer than the removal hold: the unread list never counts as the window gone.
    func testAOneWindowLayoutOutlivesALongOutage() {
        system.frames[WindowID(2)] = nil
        tick(); tick()
        drain()
        XCTAssertEqual(layout, [WindowID(1)])
        system.writes = 0
        failCensus = true
        tick(); tick()
        Thread.sleep(forTimeInterval: coordinator.removalHold + 0.05)
        tick(); tick()
        drain()
        XCTAssertEqual(layout, [WindowID(1)])
        XCTAssertEqual(system.writes, 0)
        failCensus = false
        tick(); tick(); tick()
        drain()
        XCTAssertEqual(layout, [WindowID(1)])
        XCTAssertEqual(system.writes, 0, "after the outage the window is where it was")
    }

    /// A window closed during the outage is still noticed once the list reads again.
    func testAWindowClosedDuringAnOutageIsRefitAfterRecovery() {
        failCensus = true
        tick()
        system.frames[WindowID(2)] = nil
        tick()
        XCTAssertEqual(layout, [WindowID(1), WindowID(2)])
        failCensus = false
        tick(); tick()
        drain()
        XCTAssertEqual(layout, [WindowID(1)])
        XCTAssertEqual(system.frames[WindowID(1)]?.width, 1920)
    }

    /// The arrival's element retention is not spent on the empty set of an unread list; the next readable tick retains the windows.
    func testArrivalRetentionWaitsForAReadableList() {
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.snapshotScopes = []
        failCensus = true
        tick()
        XCTAssertFalse(system.snapshotScopes.contains(Set<WindowID>()), "nothing was retained for an empty set")
        failCensus = false
        tick()
        XCTAssertTrue(system.snapshotScopes.contains([WindowID(1), WindowID(2)]), "the retention ran once the list was read")
        XCTAssertFalse(system.snapshotScopes.contains(Set<WindowID>()))
    }

    /// The read retaken after retention fails: the tick stops there and retries at the regular interval.
    func testAFailedRetakeAfterRetentionStopsTheTick() {
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.snapshotScopes = []
        censusCalls = 0
        failCalls = [2]
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 1)
        XCTAssertTrue(system.snapshotScopes.contains([WindowID(1), WindowID(2)]), "the first read succeeded and retained the windows")
        failCalls = []
        tick(); tick()
        XCTAssertEqual(layout, [WindowID(1), WindowID(2)])
        XCTAssertEqual(system.writes, 0)
    }

    /// Fails the listed census reads (counted from 1) made by focus-after-close, which runs in the refit's completion right after
    /// its result is recorded, and counts them. The returned expectation is fulfilled once that completion has returned.
    private func failFocusAfterCloseReads(_ calls: Set<Int>) -> XCTestExpectation {
        let done = expectation(description: "focus-after-close returned")
        coordinator.onTerminalResult = { [weak self] result in
            guard let self, result.kind == "auto-refit" else { return }
            coordinator.onTerminalResult = nil
            censusCalls = 0
            failCalls = calls
            let recordReads = system.windowRecordsCalls
            // The completion runs in the same block of the operations queue, so this runs right after it.
            coordinator.operationsQueue.async {
                self.focusAfterCloseReads = self.censusCalls
                self.focusAfterCloseRecordReads = self.system.windowRecordsCalls - recordReads
                self.failCalls = []
                done.fulfill()
            }
        }
        return done
    }
    private var focusAfterCloseReads = 0
    private var focusAfterCloseRecordReads = 0

    /// After a front window closes, the read that checks whether macOS already focused a window here fails: focus is not taken.
    /// Focus-after-close reads the census twice: before confirming the window gone, and after reading the focused window. Only the second fails.
    func testFocusAfterCloseTakesNoFocusWhenItsReadFails() {
        system.frontWindow = WindowID(1)
        system.focused = WindowID(2)
        let returned = failFocusAfterCloseReads([2])
        system.frames[WindowID(1)] = nil
        tick(); tick()
        wait(for: [returned], timeout: 5)
        drain() // a focus the completion started would run after it
        XCTAssertEqual(layout, [WindowID(2)], "the closed window was refit")
        XCTAssertEqual(focusAfterCloseReads, 2, "both reads were reached")
        XCTAssertGreaterThan(focusAfterCloseRecordReads, 0, "the closed window was confirmed gone in between")
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(system.focusCalls, 0)
    }

    /// The same with the first read failing: it stops there, before checking the vanished window or the focused one.
    func testFocusAfterCloseTakesNoFocusWhenItsFirstReadFails() {
        system.frontWindow = WindowID(1)
        system.focused = nil
        let returned = failFocusAfterCloseReads([1])
        system.frames[WindowID(1)] = nil
        tick(); tick()
        wait(for: [returned], timeout: 5)
        drain() // a focus the completion started would run after it
        XCTAssertEqual(layout, [WindowID(2)], "the closed window was refit")
        XCTAssertEqual(focusAfterCloseReads, 1, "nothing after the failed read")
        XCTAssertEqual(focusAfterCloseRecordReads, 0, "the closed window is not looked for")
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(system.focusCalls, 0)
    }

    /// Undo cannot tell which windows remain: it refuses without calling the history empty, and works once the list reads again.
    func testUndoRefusesWithoutAReadableListAndKeepsItsHistory() {
        let initial = coordinator.state.layouts["7"]
        _ = coordinator.edit(.swap(.right), source: "test")
        drain()
        let swapped = coordinator.state.layouts["7"]
        XCTAssertNotEqual(swapped, initial)
        failCensus = true
        XCTAssertEqual(coordinator.agentEdit(.undo, windowID: nil, expectedSpaceID: 7).refusalCode, .targetsChanged)
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"], swapped)
        failCensus = false
        guard case .started = coordinator.agentEdit(.undo, windowID: nil, expectedSpaceID: 7) else { return XCTFail("Undo not accepted") }
        drain()
        XCTAssertEqual(coordinator.state.layouts["7"], initial)
    }

    private func observe() -> ControlPort.Settlement? {
        let done = expectation(description: "Observed")
        var value: ControlPort.Settlement?
        coordinator.observeSettlement { value = $0; done.fulfill() }
        wait(for: [done], timeout: 3)
        return value
    }

    /// Two unread lists are not two equal observations of an empty Space.
    func testSettlementDoesNotCompareUnreadLists() {
        coordinator.pause()
        failCensus = true
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        let unread = observe()
        XCTAssertEqual(unread?.settled, false)
        XCTAssertEqual(unread?.blockers, [SettlementBlocker.observing.rawValue])
        failCensus = false
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(observe()?.settled, true)
    }

    /// A read failed in the tick the barrier runs first is no observation either, even when the barrier's own read succeeds.
    func testSettlementStartsOverWhenItsTickReadFails() {
        coordinator.pause()
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(observe()?.settled, true)
        censusCalls = 0
        failCalls = [1]
        let failed = observe()
        XCTAssertEqual(failures, 1, "only the tick's read failed")
        XCTAssertEqual(failed?.settled, false)
        XCTAssertEqual(failed?.blockers, [SettlementBlocker.observing.rawValue])
        failCalls = []
        XCTAssertEqual(observe()?.settled, false, "the stable time starts over")
    }

    /// A failed integration whose following read fails is not counted against the window (its frame is unknown) and takes no 50 ms
    /// follow-up tick; once that read works, two failures at the same frame end the automatic retries as usual.
    func testAFailedIntegrationFollowedByAnUnreadListRecordsNothing() {
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.timeOutWrites = true
        // Only the read after the operation fails: armed once it is accepted, disarmed when its result is recorded.
        coordinator.onOperationID = { [weak self] _ in self?.failCensus = true }
        coordinator.onTerminalResult = { [weak self] _ in self?.failCensus = false }
        func attempt() -> Bool {
            let before = system.writes
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain()
            return system.writes > before
        }
        XCTAssertTrue(attempt())
        XCTAssertGreaterThan(coordinator.operationsQueue.sync { coordinator.testingNextTickDelay() }, 0.1, "no 50 ms follow-up tick")
        XCTAssertTrue(attempt())
        XCTAssertTrue(attempt(), "unread failures spend no retries")
        XCTAssertEqual(failures, 3)
        coordinator.onOperationID = nil
        coordinator.onTerminalResult = nil
        XCTAssertTrue(attempt())
        XCTAssertLessThanOrEqual(coordinator.operationsQueue.sync { coordinator.testingNextTickDelay() }, 0.06, "a readable failure is looked at again soon")
        let more = (0..<4).filter { _ in attempt() }.count
        XCTAssertEqual(more, 1, "two readable failures at the same frame give up")
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
        XCTAssertEqual(failures, 3)
    }

    /// Without dialog-region members, directional focus walks the tiles as before when the list cannot be read.
    func testDirectionalFocusWithoutStripDialogsWorksWithAnUnreadList() {
        system.focused = WindowID(1)
        failCensus = true
        guard case .started = coordinator.agentEdit(.focus(.right), windowID: WindowID(1), expectedSpaceID: 7) else { return XCTFail("not accepted") }
        drain()
        XCTAssertEqual(system.focused, WindowID(2))
    }

    /// The arrival's retention whose own full window list could not be read is tried again on the next tick, and only until it is done.
    func testArrivalRetentionWhoseListFailsIsRetried() {
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.snapshotScopes = []
        system.scopedListUnreadable = true
        tick()
        system.scopedListUnreadable = false
        tick(); tick()
        XCTAssertEqual(system.snapshotScopes.filter { $0 == [WindowID(1), WindowID(2)] }.count, 2)
        XCTAssertEqual(failures, 0)
    }

    /// An AX hint had brought the next tick forward and the arrival's retention cannot read its list: the retry waits for the regular
    /// interval, which a later AX hint does not bring forward. The tick's own readable census keeps the border.
    func testAFailedArrivalRetentionAfterAnAXHintRetriesAtTheRegularInterval() {
        var frames: [CGRect?] = []
        coordinator.onFocusFrame = { frames.append($0) }
        try? "[focus-border]\nenabled = true\n".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        system.frontWindow = WindowID(1)
        tick()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.snapshotScopes = []
        system.scopedListUnreadable = true
        coordinator.testingWakeFromAX()
        drain()
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 0)
        XCTAssertTrue(system.snapshotScopes.contains([WindowID(1), WindowID(2)]), "the retention ran")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(frames.last ?? nil, "the border stays")
        coordinator.testingWakeFromAX()
        drain()
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry, "an AX hint does not bring the retry forward")
        system.scopedListUnreadable = false
        tick()
        XCTAssertEqual(system.snapshotScopes.filter { $0 == [WindowID(1), WindowID(2)] }.count, 2, "retried and spent")
    }

    /// A moving window had brought the next tick forward and the arrival's retention cannot read its list: the regular interval again.
    func testAFailedArrivalRetentionWhileAWindowMovesRetriesAtTheRegularInterval() {
        coordinator.pause()
        drain()
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.scopedListUnreadable = true
        system.frames[WindowID(2)]?.origin.x += 40
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(system.writes, 0)
    }

    /// An AX hint had brought the next tick forward; the tick's read fails: the retry still waits for the regular interval.
    func testAnUnreadListAfterAnAXHintRetriesAtTheRegularInterval() {
        coordinator.testingWakeFromAX()
        drain()
        failCensus = true
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 1)
    }

    /// A moving window had brought the next tick forward; the read retaken after the arrival's retention fails: the regular interval again.
    func testAFailedRetakeAfterAMoveRetriesAtTheRegularInterval() {
        coordinator.noteSpaceArrival(at: Date().addingTimeInterval(-2))
        system.frames[WindowID(2)]?.origin.x += 40
        censusCalls = 0
        failCalls = [2]
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        XCTAssertEqual(failures, 1)
    }

    /// A regular tick between two barriers fails and the next one reads again: the barrier's stable time still starts over.
    func testSettlementStartsOverAfterAnUnreadTickBetweenBarriers() {
        coordinator.pause()
        _ = observe()
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(observe()?.settled, true)
        censusCalls = 0
        failCalls = [1]
        tick()
        failCalls = []
        tick()
        XCTAssertEqual(failures, 1)
        let after = observe()
        XCTAssertEqual(after?.settled, false)
        XCTAssertEqual(after?.blockers, [SettlementBlocker.observing.rawValue])
    }

    /// The look at a new window cannot read the full window list: nothing is recorded, so the next look integrates it at once.
    func testAnUnreadLookAtANewWindowRecordsNoBackoff() {
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.scopedListUnreadable = true
        for _ in 0..<(ObservationBackoff.maxAttempts + 1) {
            XCTAssertFalse(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") })
        }
        drain()
        XCTAssertEqual(system.writes, 0)
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry, "the next look waits for the regular interval")
        system.scopedListUnreadable = false
        XCTAssertTrue(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") })
        drain()
        XCTAssertTrue(layout.contains(WindowID(3)))
    }

    /// A window missing from a readable look (its app did not answer) is still backed off.
    func testAWindowMissingFromAReadableLookIsBackedOff() {
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.pids[WindowID(3)] = 103
        system.unansweringPIDs = [103]
        XCTAssertFalse(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") })
        system.unansweringPIDs = []
        XCTAssertFalse(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }, "waits for its retry")
        drain()
        XCTAssertFalse(layout.contains(WindowID(3)))
    }

    /// A 50 ms tick was already booked (an AX hint) when a failed integration's following read fails: the next tick goes back to the regular interval.
    func testAnUnreadReadAfterAFailedIntegrationPutsBackAnEarlierTick() {
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.timeOutWrites = true
        coordinator.onOperationID = { [weak self] _ in self?.failCensus = true }
        coordinator.onTerminalResult = { [weak self] _ in self?.failCensus = false }
        coordinator.testingWakeFromAX()
        drain()
        _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
        drain()
        coordinator.onOperationID = nil
        coordinator.onTerminalResult = nil
        XCTAssertEqual(failures, 1)
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry)
        coordinator.testingWakeFromAX()
        drain()
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry, "an AX hint does not bring the retry forward")
    }

    /// Right after a tick's failed read, an AX hint does not bring the retry forward; after a readable tick it does again.
    func testAnAXHintAfterAnUnreadTickWaitsForTheRegularInterval() {
        failCensus = true
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        coordinator.testingWakeFromAX()
        drain()
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry)
        failCensus = false
        tick()
        coordinator.testingWakeFromAX()
        drain()
        XCTAssertLessThanOrEqual(coordinator.testingNextTickDelay(), 0.06)
    }

    /// A manual operation right after a tick's failed read still gets its 50 ms follow-up tick.
    func testAManualOperationAfterAnUnreadTickIsFollowedSoon() {
        failCensus = true
        XCTAssertGreaterThan(tickDelay(), regularRetry)
        failCensus = false
        _ = coordinator.edit(.swap(.right), source: "test")
        drain()
        XCTAssertGreaterThan(system.writes, 0)
        XCTAssertLessThanOrEqual(coordinator.testingNextTickDelay(), 0.06)
    }

    /// A failed look at a new window keeps a correct focus border; only the tick's own failed read hides it.
    func testAnUnreadLookAtANewWindowKeepsTheBorder() {
        var frames: [CGRect?] = []
        coordinator.onFocusFrame = { frames.append($0) }
        try? "[focus-border]\nenabled = true\n".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        drain()
        system.frontWindow = WindowID(1)
        tick(); tick()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(frames.last ?? nil, "the border is shown")
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.scopedListUnreadable = true
        XCTAssertFalse(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") })
        XCTAssertGreaterThan(coordinator.testingNextTickDelay(), regularRetry, "the look failed")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(frames.last ?? nil, "an auxiliary failure leaves the border")
    }

    /// A readable empty list is still an empty Space: the closed windows leave the layout.
    func testAReadableEmptyListStillEmptiesTheSpace() {
        system.frames = [:]
        tick(); tick()
        drain()
        XCTAssertEqual(layout, [])
        XCTAssertEqual(failures, 0)
    }

    /// A readable list that lacks a window still present keeps it for the removal hold, observed at the fast interval.
    func testAReadablePartialListKeepsTheRemovalHold() {
        system.hiddenFromCensus = [WindowID(1)]
        XCTAssertLessThanOrEqual(tickDelay(), coordinator.fastTickInterval + 0.01, "a change is looked at again soon")
        tick()
        XCTAssertEqual(layout, [WindowID(1), WindowID(2)])
        XCTAssertEqual(system.writes, 0)
    }
}

private extension Coordinator.EditAccept {
    var refusalCode: ResultCode? {
        if case .refused(_, let code) = self { return code }
        return nil
    }
}
