import XCTest
import LayoutCore
@testable import LazySpaceApp

/// Automatic integration limits, undoing drops, per-Space offset correction, and observing unclassified windows.
final class RobustnessTests: XCTestCase {
    private func make(layouts: [String: Layout] = ["7": Planner.rowLayout([WindowID(1), WindowID(2)], rows: 1)]) -> (Coordinator, CoordinatorSystem, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = StateStore(root: root)
        var state = PersistedState()
        state.layouts = layouts
        store.save(state)
        let system = CoordinatorSystem()
        let coordinator = Coordinator(system: system, store: store, configURL: root.appendingPathComponent("config.toml"), takeCensus: system.census, takeOverview: { nil })
        coordinator.limits.settleDelay = 0
        return (coordinator, system, root)
    }

    private func drain(_ coordinator: Coordinator) {
        let done = expectation(description: "drained")
        coordinator.operationsQueue.async { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    func testLearnedMaximumBlocksSoloFill() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        s.frames = [WindowID(1): CGRect(x: 0, y: 0, width: 1000, height: 700)]
        c.knowledge.recordPullback(
            id: WindowID(1),
            requested: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            actual: CGRect(x: 0, y: 0, width: 1000, height: 700),
            spaceID: 7, workArea: s.area, tolerance: 1)
        for _ in 0..<6 {
            _ = c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7")
            drain(c)
        }
        XCTAssertEqual(s.frames[WindowID(1)]?.width, s.area.integralInset.width)
    }

    func testSoloProbeRelearnsGenuineMaximum() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 1000, height: 700)]
        s.fixed[id] = CGSize(width: 1000, height: 700)
        c.knowledge.recordPullback(
            id: id, requested: s.area, actual: s.frames[id]!, spaceID: 7, workArea: s.area, tolerance: 1)
        XCTAssertTrue(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"))
        drain(c)
        XCTAssertEqual(c.lastResult?.outcome, .complete)
        XCTAssertLessThanOrEqual(s.writes, 3)
        XCTAssertEqual(c.knowledge.maximums(for: [id], workArea: s.area)[id]?.width, 1000)
    }

    func testSoloProbeRunsOncePerLearnedMaximum() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        // Already where the plan puts a capped solo window: centered across, at the top.
        let area = s.area.integralInset
        s.frames = [id: CGRect(x: area.minX + floor((area.width - 1000) / 2), y: area.minY, width: 1000, height: 700)]
        s.fixed[id] = CGSize(width: 1000, height: 700)
        c.knowledge.recordPullback(
            id: id, requested: s.area, actual: s.frames[id]!, spaceID: 7, workArea: s.area, tolerance: 1)
        var starts = 0
        for _ in 0..<10 {
            if c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7") { starts += 1 }
            drain(c)
        }
        XCTAssertEqual(starts, 1)
    }

    /// A solo probe stopped before writing by a button pressed during its reads is not spent: after release it runs again and grows the window.
    func testSoloProbeStoppedByAButtonPressStaysAvailable() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        let area = s.area.integralInset
        s.frames = [id: CGRect(x: area.minX + floor((area.width - 1000) / 2), y: area.minY, width: 1000, height: 700)]
        c.knowledge.recordPullback(
            id: id, requested: s.area, actual: s.frames[id]!, spaceID: 7, workArea: s.area, tolerance: 1)
        s.onSnapshot = { [unowned s] in s.onSnapshot = nil; s.anyMouseButtonHeld = true }
        XCTAssertTrue(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"))
        drain(c)
        XCTAssertEqual(s.writes, 0)
        s.anyMouseButtonHeld = false
        XCTAssertTrue(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"), "the stopped probe is not spent")
        drain(c)
        XCTAssertGreaterThan(s.frames[id]?.width ?? 0, 1000)
    }

    /// A solo arrangement that learns the maximum already asked for the whole area, so the solo probe does not ask again.
    func testSoloArrangementThatLearnsTheMaximumNeedsNoProbe() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 1000, height: 700)]
        s.fixed[id] = CGSize(width: 1000, height: 700)
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange") }
        drain(c)
        XCTAssertEqual(c.lastResult?.outcome, .complete)
        XCTAssertEqual(c.knowledge.maximums(for: [id], workArea: s.area)[id]?.width, 1000)
        let area = s.area.integralInset
        XCTAssertEqual(s.frames[id], CGRect(x: area.minX + floor((area.width - 1000) / 2), y: area.minY, width: 1000, height: 700))
        let writes = s.writes
        for _ in 0..<5 {
            XCTAssertFalse(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"))
            drain(c)
        }
        XCTAssertEqual(s.writes, writes)
    }

    /// Learning only the height while an older width cap limits the request does not test that width cap, so the solo probe still widens the window.
    func testHeightLearnedUnderAnOlderWidthCapStillGetsTheSoloProbe() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        let area = s.area.integralInset
        c.knowledge.recordPullback(id: id, requested: CGRect(x: 0, y: 0, width: 960, height: area.height),
                                   actual: CGRect(x: 0, y: 0, width: 500, height: area.height), spaceID: 7, workArea: s.area, tolerance: 1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 500, height: 700)]
        s.maximumSizes[id] = CGSize(width: 0, height: 700)
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange") }
        drain(c)
        XCTAssertEqual(c.knowledge.maximums(for: [id], workArea: s.area)[id], CGSize(width: 500, height: 700))
        for _ in 0..<6 {
            _ = c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7")
            drain(c)
        }
        XCTAssertEqual(s.frames[id]?.width, area.width)
    }

    /// A maximum learned beside another window came from a narrower request, so the window still gets one solo probe once it is alone.
    func testMaximumLearnedBesideAnotherWindowStillGetsTheSoloProbe() {
        let (c, s, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 500, height: 700), WindowID(2): CGRect(x: 960, y: 0, width: 960, height: 1080)]
        s.fixed[id] = CGSize(width: 500, height: 700)
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange") }
        drain(c)
        XCTAssertEqual(c.knowledge.maximums(for: [id], workArea: s.area)[id]?.width, 500)
        s.frames[WindowID(2)] = nil
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange alone") }
        drain(c)
        XCTAssertEqual(c.state.layouts["7"]?.windowIDs, [id])
        var starts = 0
        for _ in 0..<10 {
            if c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7") { starts += 1 }
            drain(c)
        }
        XCTAssertEqual(starts, 1)
    }

    /// A solo probe done on one display does not cover another: there the maximum was learned beside another window, so the window gets one probe once alone.
    func testSoloProbeOnOneDisplayDoesNotCoverAnother() {
        let (c, s, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 500, height: 700)]
        s.fixed[id] = CGSize(width: 500, height: 700)
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange alone on the first display") }
        drain(c)
        XCTAssertFalse(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"), "learned alone from the whole area")

        // The Space now sits on a display below (another work area); the maximum is learned again beside another window.
        s.area = CGRect(x: 375, y: 1465, width: 1920, height: 1055)
        s.frames = [id: CGRect(x: 375, y: 1465, width: 500, height: 700), WindowID(2): CGRect(x: 1335, y: 1465, width: 960, height: 1055)]
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange beside another window") }
        drain(c)
        XCTAssertEqual(c.state.layouts["7"]?.windowIDs.count, 2)
        XCTAssertEqual(c.knowledge.maximums(for: [id], workArea: s.area)[id], CGSize(width: 500, height: 700))
        s.frames[WindowID(2)] = nil
        guard case .started = c.arrange(source: "test") else { return XCTFail("arrange alone on the second display") }
        drain(c)
        var starts = 0
        for _ in 0..<10 {
            if c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7") { starts += 1 }
            drain(c)
        }
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(s.frames[id], CGRect(x: 375 + 710, y: 1465, width: 500, height: 700))
    }

    /// Each new tiling area on the same display gets its own solo probe; the retry limit belongs to one tiling area.
    func testEveryNewTilingAreaGetsItsOwnSoloProbe() throws {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 740, height: 1080)]
        s.maximumSizes[id] = CGSize(width: 740, height: 0)
        for outerRight in [0, 50, 100, 150, 200] {
            try "[gaps]\nouter-right = \(outerRight)\n".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
            _ = c.reloadConfig(source: "test")
            drain(c)
            XCTAssertEqual(c.config.outerRight, Double(outerRight))
            let tilesWidth = s.area.width - CGFloat(outerRight)
            s.written.removeAll()
            for _ in 0..<8 {
                _ = c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7")
                drain(c)
            }
            XCTAssertTrue(s.written.contains { $0.1.width == tilesWidth }, "the whole tiling area was asked for with outer-right \(outerRight)")
            XCTAssertEqual(s.frames[id]?.minX, floor((tilesWidth - 740) / 2), "centered with outer-right \(outerRight)")
        }
    }

    /// A slow app applying a write after the deadline changes the frame, but that is not the user's doing, so the count is kept.
    func testLateWriteDoesNotResetTheRetryLimit() {
        let (c, s, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        s.frames[WindowID(3)] = CGRect(x: 200, y: 600, width: 520, height: 408)
        s.focused = WindowID(3)
        s.lateWrites = true
        var starts = 0
        for _ in 0..<10 {
            if c.operationsQueue.sync { c.placeMissing(current: s.census(7), spaceKey: "7") } { starts += 1 }
            drain(c)
        }
        XCTAssertLessThanOrEqual(starts, 2)
        XCTAssertTrue(c.waiting.contains(WindowID(3)))
        // Once the user moves it, integration can be tried again.
        s.inputActivityCount += 1
        s.frames[WindowID(3)] = CGRect(x: 300, y: 300, width: 600, height: 400)
        s.lateWrites = false
        XCTAssertTrue(c.operationsQueue.sync { c.placeMissing(current: s.census(7), spaceKey: "7") })
        drain(c)
    }

    /// Once a focus move is confirmed, status reports that window right away.
    func testStatusReportsTheFocusedWindowRightAfterFocusMoves() {
        let (c, s, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        s.focused = WindowID(2)
        _ = c.status()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(c.status().focusedWindow, WindowID(2))
        guard case .started = c.runFocus(WindowID(1), source: "cli") else { return XCTFail("focus should start") }
        drain(c)
        XCTAssertEqual(c.status().focusedWindow, WindowID(1))
    }

    func testSoloFillDoesNotRetryForGenuineCap() {
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(WindowID(1)))])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = WindowID(1)
        s.frames = [id: CGRect(x: 0, y: 0, width: 1000, height: 700)]
        s.fixed[id] = CGSize(width: 1000, height: 700)
        c.knowledge.recordPullback(
            id: id, requested: s.area, actual: s.frames[id]!, spaceID: 7, workArea: s.area, tolerance: 1)
        var starts = 0
        for index in 0..<10 {
            if c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7") { starts += 1 }
            drain(c)
            if index == 2 || index == 6 {
                _ = c.arrange(source: "test")
                drain(c)
            }
        }
        XCTAssertLessThanOrEqual(starts, 4)
    }

    func testWindowWidthLimitKeepsNeighborsAndInsertionAcrossRows() throws {
        let a = WindowID(1), b = WindowID(2), c = WindowID(3), d = WindowID(4), e = WindowID(5)
        let row = LayoutNode.split(.horizontal, children: [.leaf(a), .leaf(b), .leaf(c)], ratios: [1, 1, 1])
        let layout = Layout(root: .split(.vertical, children: [row, .leaf(d)], ratios: [1, 1])).normalized()
        let (coordinator, s, root) = make(layouts: ["7": layout])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
        coordinator.reloadConfig(source: "file")
        s.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        // A display 700 points high limits the full-width second row to 1400, clear of the first row's left window.
        s.fixedScreenHeight = 700
        s.frames[c] = s.frames[a]
        s.frames[d] = s.frames[b]
        _ = coordinator.arrange(source: "test")
        drain(coordinator)
        XCTAssertLessThan(try XCTUnwrap(s.frames[a]).maxX, try XCTUnwrap(s.frames[d]).minX)
        s.focused = a
        XCTAssertTrue(coordinator.canApplyEdit(.focus(.down), focused: a))
        XCTAssertTrue(coordinator.canApplyEdit(.swap(.down), focused: a))
        _ = coordinator.edit(.focus(.down), source: "test")
        drain(coordinator)
        XCTAssertEqual(s.focused, d)
        s.focused = a
        _ = coordinator.edit(.swap(.down), source: "test")
        drain(coordinator)
        let swapped = LayoutEdit.swap(a, d, in: layout)
        XCTAssertEqual(coordinator.state.layouts["7"], swapped)
        s.frames[e] = s.frames[a]
        _ = coordinator.integrateForeground([e], beside: a)
        drain(coordinator)
        XCTAssertEqual(coordinator.state.layouts["7"], swapped.inserting(e, beside: a))
    }

    func testWindowWidthLimitStopsKeyboardGrowthAtTheLimit() throws {
        let a = WindowID(1), b = WindowID(2)
        let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.7, 0.3]))
        let (c, s, root) = make(layouts: ["7": layout])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: c.configURL, atomically: true, encoding: .utf8)
        _ = c.reloadConfig(source: "file")
        s.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        _ = c.arrange(source: "test")
        drain(c)
        XCTAssertEqual(s.frames[a]?.width, 2830)
        s.focused = a
        _ = c.edit(.resize(.horizontal, 0.05), source: "test")
        drain(c)
        XCTAssertEqual(c.state.layouts["7"], layout)
        XCTAssertEqual(s.frames[b]?.width, 1536)
        _ = c.edit(.resize(.horizontal, -0.2), source: "test")
        drain(c)
        XCTAssertEqual(s.frames[a]?.width, 2560)
    }

    func testWindowWidthLimitPreservesSplitOnResume() throws {
        let a = WindowID(1), b = WindowID(2)
        let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.7, 0.3]))
        let (c, s, root) = make(layouts: ["7": layout])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: c.configURL, atomically: true, encoding: .utf8)
        _ = c.reloadConfig(source: "file")
        s.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        _ = c.arrange(source: "test")
        drain(c)
        XCTAssertEqual(s.frames[a]?.width, 2830)
        let original = try XCTUnwrap(s.frames[a])
        for frame in [original, original.offsetBy(dx: 50, dy: 0), original.insetBy(dx: 50, dy: 0)] {
            c.pause()
            drain(c)
            s.frames[a] = frame
            XCTAssertNil(c.resume())
            drain(c)
            XCTAssertEqual(c.state.layouts["7"], layout)
        }
        c.pause()
        drain(c)
        try "limit-window-width = false".write(to: c.configURL, atomically: true, encoding: .utf8)
        c.reloadConfig(source: "file")
        s.frames[a] = original
        XCTAssertNil(c.resume())
        drain(c)
        XCTAssertEqual(c.state.layouts["7"], layout, "the previous arrangement still has margins")
    }

    /// The spans recorded when the windows were placed are restored, never spans refit after a window closed or the work area changed.
    func testWindowWidthLimitResumeRestoresPlacedSpans() throws {
        let a = WindowID(1), b = WindowID(2), c = WindowID(3)
        func horizontalRatios(_ layout: Layout?) -> [Double]? {
            guard case .split(.horizontal, _, let ratios)? = layout?.root else { return nil }
            return ratios
        }
        let cases: [(ratios: [Double], change: (CoordinatorSystem) -> Void, expected: [Double])] = [
            ([0.6, 0.2, 0.2], { $0.frames[c] = nil }, [0.75, 0.25]),
            ([0.5, 0.25, 0.25], { $0.frames[c] = nil }, [2.0 / 3, 1.0 / 3]),
            ([0.6, 0.2, 0.2], { $0.area = CGRect(x: 0, y: 25, width: 3440, height: 1415) }, [0.6, 0.2, 0.2]),
        ]
        for (index, item) in cases.enumerated() {
            let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b), .leaf(c)], ratios: item.ratios))
            let (coordinator, s, root) = make(layouts: ["7": layout])
            defer { try? FileManager.default.removeItem(at: root) }
            try "limit-window-width = true".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
            _ = coordinator.reloadConfig(source: "file")
            s.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
            s.frames[c] = s.frames[a]
            _ = coordinator.arrange(source: "test")
            drain(coordinator)
            coordinator.pause()
            drain(coordinator)
            // Observations go on while paused; one after the change sees the new work area.
            coordinator.operationsQueue.sync { coordinator.tick() }
            item.change(s)
            coordinator.operationsQueue.sync { coordinator.tick() }
            XCTAssertNil(coordinator.resume(), "case \(index)")
            drain(coordinator)
            let ratios = try XCTUnwrap(horizontalRatios(coordinator.state.layouts["7"]), "case \(index)")
            XCTAssertEqual(ratios.count, item.expected.count, "case \(index)")
            for (actual, expected) in zip(ratios, item.expected) {
                XCTAssertEqual(actual, expected, accuracy: 0.005, "case \(index): \(ratios)")
            }
        }
    }

    /// Windows nobody moved while paused keep the saved proportions: their frames say how they were placed, not what the split means.
    func testResumeKeepsProportionsOfWindowsLeftWherePlaced() throws {
        let a = WindowID(1), b = WindowID(2), c = WindowID(3)
        func ratios(_ layout: Layout?) -> [Double]? {
            guard case .split(.horizontal, _, let ratios)? = layout?.root else { return nil }
            return ratios
        }
        let wide = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        for limit in [true, false] {
            // The middle window closes next to a window held at its minimum.
            do {
                let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b), .leaf(c)], ratios: [0.7, 0.15, 0.15]))
                let (coordinator, s, root) = make(layouts: ["7": layout])
                defer { try? FileManager.default.removeItem(at: root) }
                try "limit-window-width = \(limit)".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
                _ = coordinator.reloadConfig(source: "file")
                s.area = wide
                s.frames[c] = s.frames[a]
                s.minimums[c] = CGSize(width: 1400, height: 0)
                _ = coordinator.arrange(source: "test")
                drain(coordinator)
                XCTAssertEqual(s.frames[c]?.width ?? 0, 1400, accuracy: 1, "limit \(limit)")
                coordinator.pause()
                drain(coordinator)
                coordinator.operationsQueue.sync { coordinator.tick() }
                s.frames[b] = nil
                coordinator.operationsQueue.sync { coordinator.tick() }
                XCTAssertNil(coordinator.resume(), "limit \(limit)")
                drain(coordinator)
                let resumed = try XCTUnwrap(ratios(coordinator.state.layouts["7"]), "limit \(limit)")
                XCTAssertEqual(resumed.first ?? 0, 0.7 / 0.85, accuracy: 0.005, "closure, limit \(limit): \(resumed)")
                // The next arrangement places that intent instead of reading the gap back.
                _ = coordinator.arrange(source: "test")
                drain(coordinator)
                let arranged = try XCTUnwrap(ratios(coordinator.state.layouts["7"]), "limit \(limit)")
                XCTAssertEqual(arranged.first ?? 0, 0.7 / 0.85, accuracy: 0.005, "closure arranged, limit \(limit): \(arranged)")
                XCTAssertEqual(try XCTUnwrap(s.frames[c]).minX, 5120 - 1400, accuracy: 1, "limit \(limit)")
            }
            // Folded on a narrow display, then the display grows while paused.
            do {
                let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.7, 0.3]))
                let (coordinator, s, root) = make(layouts: ["7": layout])
                defer { try? FileManager.default.removeItem(at: root) }
                try "limit-window-width = \(limit)".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
                _ = coordinator.reloadConfig(source: "file")
                s.area = CGRect(x: 0, y: 25, width: 1200, height: 800)
                s.minimums[a] = CGSize(width: 800, height: 0)
                s.minimums[b] = CGSize(width: 800, height: 0)
                _ = coordinator.arrange(source: "test")
                drain(coordinator)
                _ = coordinator.arrange(source: "test")
                drain(coordinator)
                XCTAssertEqual(s.frames[a]?.width, s.frames[b]?.width, "folded, limit \(limit)")
                coordinator.pause()
                drain(coordinator)
                coordinator.operationsQueue.sync { coordinator.tick() }
                s.area = wide
                coordinator.operationsQueue.sync { coordinator.tick() }
                XCTAssertNil(coordinator.resume(), "limit \(limit)")
                drain(coordinator)
                let resumed = try XCTUnwrap(ratios(coordinator.state.layouts["7"]), "limit \(limit)")
                XCTAssertEqual(resumed.first ?? 0, 0.7, accuracy: 0.005, "fold, limit \(limit): \(resumed)")
                _ = coordinator.arrange(source: "test")
                drain(coordinator)
                let arranged = try XCTUnwrap(ratios(coordinator.state.layouts["7"]), "limit \(limit)")
                XCTAssertEqual(arranged.first ?? 0, 0.7, accuracy: 0.005, "fold arranged, limit \(limit): \(arranged)")
                XCTAssertEqual(try XCTUnwrap(s.frames[b]).minX, 5120 * 0.7, accuracy: 1, "limit \(limit)")
            }
        }
    }

    /// A window left at its capped width keeps its split across a paused relaunch.
    func testWindowWidthLimitResumeAfterRelaunchKeepsTheSplit() throws {
        let a = WindowID(1), b = WindowID(2)
        let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.7, 0.3]))
        let (first, s, root) = make(layouts: ["7": layout])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: first.configURL, atomically: true, encoding: .utf8)
        _ = first.reloadConfig(source: "file")
        s.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        _ = first.arrange(source: "test")
        drain(first)
        XCTAssertEqual(s.frames[a]?.width, 2830)
        let placed = s.frames
        let saved = first.state.layouts["7"]
        first.pause()
        drain(first)
        let second = Coordinator(system: s, store: StateStore(root: root), configURL: first.configURL, takeCensus: s.census, takeOverview: { nil })
        second.limits.settleDelay = 0
        _ = second.reloadConfig(source: "file")
        XCTAssertNil(second.resume())
        drain(second)
        XCTAssertEqual(second.state.layouts["7"], saved)
        XCTAssertEqual(s.frames, placed, "Resume writes no geometry")
    }

    func testResumeAfterRelaunchSeparatesHeightAndWidthEditsOnCappedTiles() throws {
        let a = WindowID(1), b = WindowID(2)
        let layout = Layout(root: .split(.horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.7, 0.3]))
        let (first, system, root) = make(layouts: ["7": layout])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: first.configURL, atomically: true, encoding: .utf8)
        first.reloadConfig(source: "file")
        system.area = CGRect(x: 0, y: 25, width: 5120, height: 1415)
        _ = first.arrange(source: "test")
        drain(first)
        XCTAssertEqual(system.frames[a]?.width, 2830)
        first.pause()
        drain(first)
        let placed = system.frames
        let store = StateStore(root: root)
        func resumeAfterRestart(withRecord: Bool = true) throws -> [Double] {
            var state = first.state
            if !withRecord { state.pausedWidths = nil }
            store.save(state)
            let next = Coordinator(system: system, store: store, configURL: first.configURL, takeCensus: system.census, takeOverview: { nil })
            next.reloadConfig(source: "file")
            let before = system.frames
            XCTAssertNil(next.resume())
            drain(next)
            XCTAssertNil(store.load().pausedWidths)
            XCTAssertEqual(system.frames, before)
            return try XCTUnwrap(next.state.layouts["7"]?.gridRows?.rowRatios.first)
        }
        for inset in [0, 80] {
            system.area = CGRect(x: inset, y: 25, width: 5120 - inset, height: 1415)
            for id in [a, b] {
                system.frames = placed
                system.frames[id]?.size.height -= 100
                XCTAssertEqual(try resumeAfterRestart(), [0.7, 0.3], "left inset: \(inset)")
                if inset == 0 { XCTAssertEqual(try resumeAfterRestart(withRecord: false), [0.7, 0.3]) }
            }
        }
        system.frames[a] = CGRect(x: 0, y: 25, width: 2560, height: 1415)
        system.frames[b] = CGRect(x: 2560, y: 25, width: 2560, height: 1415)
        XCTAssertEqual(try resumeAfterRestart(), [0.5, 0.5])
    }

    func testWindowWidthLimitDoesNotTriggerAnotherSoloFill() throws {
        let id = WindowID(1)
        let (c, s, root) = make(layouts: ["7": Layout(root: .leaf(id))])
        defer { try? FileManager.default.removeItem(at: root) }
        try "limit-window-width = true".write(to: c.configURL, atomically: true, encoding: .utf8)
        _ = c.reloadConfig(source: "file")
        s.area = CGRect(x: -3440, y: 25, width: 3440, height: 1415)
        s.frames = [id: CGRect(x: -2400, y: 80, width: 640, height: 440)]
        s.focused = id
        XCTAssertTrue(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"))
        drain(c)
        XCTAssertEqual(s.frames[id], CGRect(x: -3135, y: 25, width: 2830, height: 1415))
        XCTAssertFalse(c.fillSoloIfNeeded(current: s.census(7), spaceKey: "7"))
    }

    func testSoloWindowFillsTheWorkArea() {
        let (coordinator, system, root) = make(layouts: [
            "7": Layout(root: .leaf(WindowID(1)), leftoverHeights: [WindowID(1): 440])
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames = [WindowID(1): CGRect(x: 80, y: 60, width: 640, height: 440)]
        system.focused = WindowID(1)
        XCTAssertTrue(coordinator.fillSoloIfNeeded(current: system.census(7), spaceKey: "7"))
        drain(coordinator)
        let tile = system.area.integralInset
        XCTAssertEqual(system.frames[WindowID(1)]?.width, tile.width)
        XCTAssertEqual(system.frames[WindowID(1)]?.height, tile.height)
        XCTAssertEqual(system.frames[WindowID(1)]?.minX, tile.minX)
        XCTAssertEqual(system.frames[WindowID(1)]?.minY, tile.minY)
    }

    func testUntrustedStatusIsInjectable() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.trusted = false
        XCTAssertFalse(coordinator.status().trusted)
        XCTAssertFalse(coordinator.status().autoAvailable)
        system.trusted = true
        XCTAssertTrue(coordinator.status().autoAvailable)
        XCTAssertTrue(coordinator.notStartedMessage.contains("Arrange Now"))
    }

    func testIntegrateGivesUpAfterTwoIdenticalFailuresThenRecovers() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.timeOutWrites = true
        for _ in 0..<10 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertLessThanOrEqual(system.writes, 2, "two failures at the same frame stop automatic writes")
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
        system.timeOutWrites = false
        guard case .started = coordinator.integrateWaiting(source: "test") else { return XCTFail("integrate did not start") }
        drain(coordinator)
        XCTAssertFalse(coordinator.waiting.contains(WindowID(3)))
        XCTAssertTrue(coordinator.state.layouts["7"]?.windowIDs.contains(WindowID(3)) == true)
    }

    /// The window list's "Add This Window Now" clears that window's failed retries only: another window that gave up is not
    /// retried automatically afterwards.
    func testAddingOneWindowLeavesAnotherGivenUpWindowAlone() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.frames[WindowID(4)] = CGRect(x: 600, y: 200, width: 500, height: 400)
        system.timeOutWrites = true
        for _ in 0..<10 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertEqual(coordinator.waiting, [WindowID(3), WindowID(4)], "both gave up")
        system.timeOutWrites = false
        XCTAssertEqual(coordinator.requestIntegrate(window: WindowID(4), source: "window-list"), .started)
        drain(coordinator)
        XCTAssertTrue(coordinator.state.layouts["7"]?.windowIDs.contains(WindowID(4)) == true)
        let writesTo3 = system.written.filter { $0.0 == WindowID(3) }.count
        for _ in 0..<3 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertEqual(system.written.filter { $0.0 == WindowID(3) }.count, writesTo3, "not retried automatically")
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
    }

    /// A row request refused while another operation runs leaves the window's given-up state alone: no automatic retries.
    func testARefusedAddLeavesTheGivenUpWindowAlone() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.timeOutWrites = true
        for _ in 0..<10 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
        system.timeOutWrites = false
        coordinator.operationsQueue.suspend()
        _ = coordinator.runFocus(WindowID(2), source: "test")
        XCTAssertEqual(coordinator.requestIntegrate(window: WindowID(3), source: "window-list"), .notStarted)
        coordinator.operationsQueue.resume()
        drain(coordinator)
        let writesTo3 = system.written.filter { $0.0 == WindowID(3) }.count
        for _ in 0..<3 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertEqual(system.written.filter { $0.0 == WindowID(3) }.count, writesTo3, "not retried automatically")
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
    }

    /// When the trigger window stops being an arrangement target twice at the same frame, automatic retries stop and it waits.
    func testIntegrateGivesUpAfterNotPossible() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        var starts = 0
        for _ in 0..<10 {
            if coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") } { starts += 1 }
            drain(coordinator)
        }
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(system.writes, 0)
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
        XCTAssertFalse(coordinator.state.layouts["7"]?.windowIDs.contains(WindowID(3)) == true)
    }

    /// Once the sweep confirms a failed window closed, its failures no longer make every observation ask the front app for its focused window.
    func testAClosedWindowsFailuresDoNotKeepReadingFocus() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        for _ in 0..<10 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
            drain(coordinator)
        }
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)), "two failures: it waits")
        system.frames[WindowID(3)] = nil
        for _ in 0..<4 {
            coordinator.operationsQueue.sync { coordinator.tick() }
            drain(coordinator)
        }
        XCTAssertFalse(coordinator.waiting.contains(WindowID(3)), "the sweep confirmed the close")
        let reads = system.focusReads
        for _ in 0..<20 {
            _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
        }
        XCTAssertEqual(system.focusReads, reads, "nothing unknown is on screen and the front window did not change")
    }

    /// A window that gave up stays given up while the user visits another Space and comes back: only its close forgets it.
    func testAGivenUpWindowStaysGivenUpAcrossASpaceVisit() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        var starts = 0
        func look(_ space: UInt64) {
            system.space = space
            if coordinator.operationsQueue.sync(execute: { coordinator.placeMissing(current: system.census(space), spaceKey: String(space)) }) { starts += 1 }
            drain(coordinator)
        }
        for _ in 0..<10 { look(7) }
        XCTAssertEqual(starts, 2, "two failures: it gave up")
        system.spaceOf = [WindowID(1): 7, WindowID(2): 7, WindowID(3): 7]
        for _ in 0..<3 { look(8) }
        for _ in 0..<10 { look(7) }
        XCTAssertEqual(starts, 2, "back on its Space, it is not tried again")
    }

    /// Focus is not followed while a failed window is away; coming back focused, the window counts as focused anew and is tried again.
    func testAFailedWindowFocusedAgainAfterASpaceVisitIsTriedAgain() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.spaceOf = [WindowID(1): 7, WindowID(2): 7, WindowID(3): 7]
        system.frontWindow = WindowID(1)
        system.focused = WindowID(3)
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        var starts = 0
        func look(_ space: UInt64) {
            system.space = space
            if coordinator.operationsQueue.sync(execute: { coordinator.placeMissing(current: system.census(space), spaceKey: String(space)) }) { starts += 1 }
            drain(coordinator)
        }
        for _ in 0..<10 { look(7) }
        XCTAssertEqual(starts, 2, "two failures while focused: it gave up")
        system.focused = WindowID(9)
        for _ in 0..<3 { look(8) }
        system.focused = WindowID(3)
        look(7)
        XCTAssertEqual(starts, 3, "focused again on return: tried again, as when focus was followed while away")
    }

    /// A waiting window that failed once and closed leaves no failure behind for a later window with the same ID (the tracked sweep).
    func testAClosedWindowsSingleFailureIsForgotten() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.recordSweepInterval = .infinity
        let frame = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.frames[WindowID(3)] = frame
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        var starts = 0
        func look() {
            if coordinator.operationsQueue.sync(execute: { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }) { starts += 1 }
            drain(coordinator)
        }
        look()
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(coordinator.waiting.contains(WindowID(3)))
        system.frames[WindowID(3)] = nil
        for _ in 0..<4 {
            coordinator.operationsQueue.sync { coordinator.tick() }
            drain(coordinator)
        }
        system.frames[WindowID(3)] = frame
        for _ in 0..<10 { look() }
        XCTAssertEqual(starts, 3, "the window with the same ID gets its own two tries")
    }

    /// A failed window that left this Space stops waiting here but keeps its failure; when it closes there, the IDs-only sweep forgets
    /// the failure, so a later window with the same ID gets its own two tries.
    func testAFailedWindowThatClosedElsewhereIsForgottenByTheIDSweep() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.recordSweepInterval = 0
        let frame = CGRect(x: 300, y: 200, width: 500, height: 400)
        system.hiddenSpaces = true
        system.spaceOf = [WindowID(1): 7, WindowID(2): 7, WindowID(3): 7]
        system.frames[WindowID(3)] = frame
        var snapshots = 0
        system.onSnapshot = {
            snapshots += 1
            system.kind = snapshots % 2 == 1 ? .standard : .dialog
        }
        var starts = 0
        func look() {
            if coordinator.operationsQueue.sync(execute: { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }) { starts += 1 }
            drain(coordinator)
        }
        func ticks() {
            for _ in 0..<4 {
                coordinator.operationsQueue.sync { coordinator.tick() }
                drain(coordinator)
            }
        }
        look()
        XCTAssertEqual(starts, 1, "one failure")
        system.spaceOf[WindowID(3)] = 8
        ticks()
        XCTAssertFalse(coordinator.waiting.contains(WindowID(3)), "on one other Space: no longer waiting here")
        let reads = system.focusReads
        _ = coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") }
        XCTAssertEqual(system.focusReads, reads + 1, "its failure is kept while it is only away (and still reads focus, as before)")
        system.frames[WindowID(3)] = nil
        ticks()
        system.spaceOf[WindowID(3)] = 7
        system.frames[WindowID(3)] = frame
        for _ in 0..<10 { look() }
        XCTAssertEqual(starts, 3, "the window with the same ID gets its own two tries")
    }

    func testWindowListIsCopiedOnlyForTrackedWindowsThatAreNotVisible() {
        XCTAssertTrue(Coordinator.windowsNeedingListCheck(tracked: [], visible: [WindowID(1)]).isEmpty)
        // A floating window visible on the current Space needs no full window list.
        XCTAssertTrue(Coordinator.windowsNeedingListCheck(tracked: [WindowID(1)], visible: [WindowID(1), WindowID(2)]).isEmpty)
        XCTAssertEqual(Coordinator.windowsNeedingListCheck(tracked: [WindowID(1), WindowID(3)], visible: [WindowID(1)]), [WindowID(3)])
    }

    func testIntegrateFailureIgnoresInterruptions() {
        XCTAssertTrue(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .nothingToDo, stopReason: nil))
        XCTAssertTrue(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .notPossible, stopReason: nil))
        XCTAssertTrue(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .partial, stopReason: nil))
        XCTAssertTrue(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .partial, stopReason: .appUnresponsive))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .interrupted, stopReason: .paused))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .partial, stopReason: .userInput))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .partial, stopReason: .spaceChanged))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .notPossible, stopReason: .permissionLost))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .nothingToDo, stopReason: .targetsChanged))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .notPossible, stopReason: .cancelled))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "auto-integrate", outcome: .complete, stopReason: nil))
        XCTAssertFalse(Coordinator.countsAsIntegrateFailure(kind: "arrange", outcome: .nothingToDo, stopReason: nil))
    }

    func testMouseReturnWritesNothingWhenPaused() {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        guard case .started = coordinator.arrange(source: "test") else { return XCTFail("arrange") }
        drain(coordinator)
        guard let frame = system.frames[WindowID(1)] else { return XCTFail("missing frame") }
        system.frames[WindowID(1)] = frame.offsetBy(dx: 40, dy: 30)
        let before = system.writes
        coordinator.control.paused = true
        let layout = coordinator.state.layouts["7"]!
        XCTAssertTrue(coordinator.detectManualEdit(current: system.census(7), spaceKey: "7", layout: layout, managed: Set(layout.windowIDs)))
        drain(coordinator)
        XCTAssertEqual(system.writes, before, "Pause immediately after a drop must not write the original frame back")
    }

    func testReconcileLimitDoesNotStopAnotherSpace() {
        let row = Planner.rowLayout([WindowID(1), WindowID(2)], rows: 1)
        let (coordinator, system, root) = make(layouts: ["7": row, "8": row])
        defer { try? FileManager.default.removeItem(at: root) }
        guard case .started = coordinator.arrange(source: "test") else { return XCTFail("arrange 7") }
        drain(coordinator)
        system.space = 8
        guard case .started = coordinator.arrange(source: "test") else { return XCTFail("arrange 8") }
        drain(coordinator)
        system.frames[WindowID(1)] = (system.frames[WindowID(1)] ?? .zero).offsetBy(dx: 80, dy: 0)
        system.timeOutWrites = true
        system.space = 7
        let layout = coordinator.state.layouts["7"]!
        let managed = Set(layout.windowIDs)
        for _ in 0..<3 {
            XCTAssertTrue(coordinator.reconcileDrift(current: system.census(7), spaceKey: "7", layout: layout, managed: managed))
            drain(coordinator)
        }
        let stalled = system.writes
        XCTAssertFalse(coordinator.reconcileDrift(current: system.census(7), spaceKey: "7", layout: layout, managed: managed))
        XCTAssertEqual(system.writes, stalled)
        system.space = 8
        let other = coordinator.state.layouts["8"]!
        XCTAssertTrue(coordinator.reconcileDrift(current: system.census(8), spaceKey: "8", layout: other, managed: Set(other.windowIDs)))
        drain(coordinator)
        XCTAssertGreaterThan(system.writes, stalled)
    }

    func testUnclassifiedWindowDoesNotRepeatTheSnapshot() throws {
        let (coordinator, system, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        system.frames[WindowID(3)] = CGRect(x: 300, y: 200, width: 500, height: 400)
        try "[[rule]]\napp = \"test\"\naction = \"ignore\"\n".write(to: coordinator.configURL, atomically: true, encoding: .utf8)
        _ = coordinator.reloadConfig(source: "test")
        system.snapshotCount = 0
        for _ in 0..<10 {
            XCTAssertFalse(coordinator.operationsQueue.sync { coordinator.placeMissing(current: system.census(7), spaceKey: "7") })
        }
        XCTAssertEqual(system.snapshotCount, 1)
    }
}
