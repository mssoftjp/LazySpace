import AppKit
import MacSupport
import XCTest
@testable import LazySpaceApp

final class AccessSetupTests: XCTestCase {
    func testOnlyFullAccessAndExplicitStartReleaseWindows() {
        var scope = AXTrust.Scope.none
        let gate = WindowAccess(started: false, scope: { scope })
        XCTAssertFalse(gate.allowed)
        scope = .limited
        XCTAssertFalse(gate.start())
        XCTAssertFalse(gate.allowed)
        scope = .all
        XCTAssertFalse(gate.allowed)
        XCTAssertTrue(gate.start())
        XCTAssertTrue(gate.allowed)
        scope = .limited
        XCTAssertFalse(gate.allowed)
        gate.stop()
        scope = .all
        XCTAssertFalse(gate.allowed)
    }

    func testPendingAndRevokedAccessNeverReadWindowsOrDiscardPause() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StateStore(root: root)
        var state = PersistedState()
        state.paused = true
        store.save(state)
        var scope = AXTrust.Scope.all
        let system = MacWindowSystem(access: WindowAccess(started: true, scope: { scope }))
        let coordinator = Coordinator(system: system, store: store)
        XCTAssertTrue(coordinator.setupPending)
        XCTAssertFalse(system.axTrusted)
        XCTAssertNil(system.focusedWindowID())
        XCTAssertFalse(system.snapshot().trusted)
        state.arrangementStarted = true
        store.save(state)
        let restored = Coordinator(system: system, store: store)
        XCTAssertFalse(restored.setupPending)
        scope = .limited
        restored.tick()
        XCTAssertTrue(restored.setupPending)
        XCTAssertEqual(restored.setupStep, .limited)
        XCTAssertFalse(restored.completeSetup())
        XCTAssertTrue(store.load().paused)
        XCTAssertNil(store.load().arrangementStarted)
        scope = .all
        XCTAssertTrue(restored.setupPending)
    }

    @MainActor
    func testStaleButtonRefreshesWithoutStartingAndEscapeCloses() throws {
        _ = NSApplication.shared
        var step = AccessStep.access
        var closed = false
        let setup = AccessSetupController(step: { step }, action: { _ in XCTFail("Stale action") }, onClose: { closed = true })
        TestWindows.conceal(setup.window)
        let content = try XCTUnwrap(setup.window?.contentView)
        let button = try XCTUnwrap(TextFitTests.descendants(content).compactMap { $0 as? NSButton }.first)
        step = .start
        button.performClick(nil)
        XCTAssertFalse(setup.window?.contentView === content)
        setup.cancelOperation(nil)
        XCTAssertTrue(closed)
    }

    func testSetupSteps() {
        func step(_ scope: AXTrust.Scope, launched: Bool = false, listening: Bool = false, started: Bool = false) -> AccessStep {
            AccessStep.resolve(scope: scope, fullAtLaunch: launched, listening: listening, started: started)
        }
        XCTAssertEqual(step(.none, started: true), .access)
        XCTAssertEqual(step(.limited, listening: true, started: true), .limited)
        XCTAssertEqual(step(.all), .restart)
        XCTAssertEqual(step(.all, launched: true), .input)
        XCTAssertEqual(step(.all, listening: true), .start)
        XCTAssertEqual(step(.all, listening: true, started: true), .complete)
    }
}
