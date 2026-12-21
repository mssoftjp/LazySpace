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

    func testRevocationOverridesStaleAllAppsAnswerUntilVerifiedAgain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StateStore(root: root)
        var state = PersistedState()
        state.paused = true
        state.arrangementStarted = true
        store.save(state)
        let access = WindowAccess(started: false, scope: { .all })
        let system = MacWindowSystem(access: access)
        var answers: [AXTrust.Scope] = [.none, .limited, .all]
        let coordinator = Coordinator(system: system, store: store, readFreshAccess: {
            guard !answers.isEmpty else { XCTFail("Unexpected verification"); return nil }
            return answers.removeFirst()
        })
        func verify(_ reason: String) {
            let changed = expectation(description: reason)
            coordinator.onTrustChange = { trusted in
                XCTAssertFalse(trusted)
                changed.fulfill()
            }
            coordinator.checkTrust()
            wait(for: [changed], timeout: 2)
        }
        XCTAssertTrue(system.axTrusted)
        verify("Revocation while paused")
        XCTAssertFalse(system.axTrusted)
        XCTAssertFalse(coordinator.fullAccessGranted)
        XCTAssertEqual(coordinator.setupStep, .access)
        XCTAssertFalse(coordinator.completeSetup())
        XCTAssertFalse(access.start())
        XCTAssertNil(store.load().arrangementStarted)
        XCTAssertTrue(store.load().paused)
        verify("Only limited access was granted")
        XCTAssertEqual(coordinator.setupStep, .limited)
        verify("Full access restored without starting")
        XCTAssertTrue(coordinator.fullAccessGranted)
        XCTAssertTrue(coordinator.setupPending)
        XCTAssertFalse(system.axTrusted)
        XCTAssertNil(store.load().arrangementStarted)
    }

    func testIndependentAnswerCannotOverrideLocalDenial() {
        var scope = AXTrust.Scope.limited
        let access = WindowAccess(started: false, scope: { scope })
        access.restrictToVerifiedScope(.all)
        XCTAssertFalse(access.start())
        scope = .none
        XCTAssertEqual(access.scope(), .none)
        XCTAssertFalse(access.start())
    }

    func testFreshCheckCoalescesRequestsAndBoundsStaleTrust() {
        var check = AccessRecheck()
        XCTAssertTrue(check.begin(now: 0, urgent: false))
        XCTAssertFalse(check.begin(now: 1, urgent: true))
        XCTAssertEqual(check.finish(.all), .all)
        XCTAssertTrue(check.begin(now: 1, urgent: false), "recheck a notification received while running")
        XCTAssertEqual(check.finish(.all), .all)
        XCTAssertFalse(check.begin(now: 10, urgent: false))
        XCTAssertTrue(check.begin(now: 11, urgent: false))
        XCTAssertNil(check.finish(nil), "retry a failed launch")
        XCTAssertTrue(check.begin(now: 12, urgent: false))
        XCTAssertEqual(check.finish(nil), AXTrust.Scope.none, "do not keep monitoring indefinitely")
        XCTAssertTrue(check.begin(now: 13, urgent: true))
        XCTAssertEqual(check.finish(.limited), .limited)
        XCTAssertFalse(check.begin(now: 30, urgent: false, observing: false))
        XCTAssertTrue(check.begin(now: 31, urgent: true, observing: false))
        XCTAssertFalse(check.begin(now: 32, urgent: true, observing: false))
        XCTAssertEqual(check.finish(.limited), .limited)
        XCTAssertTrue(check.begin(now: 32, urgent: false, observing: false))
    }

    func testInvalidLaunchConfigurationIsResolvedBeforeRequestingAccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.toml")
        let invalid = "follow-moved-window = false"
        try invalid.write(to: file, atomically: true, encoding: .utf8)
        let system = MacWindowSystem(access: WindowAccess(started: false, scope: { .none }))
        let store = StateStore(root: root)
        let coordinator = Coordinator(system: system, store: store, configURL: file)
        coordinator.reloadConfig(source: "launch")
        XCTAssertNotNil(coordinator.configError)
        XCTAssertEqual(coordinator.setupStep, .configuration)
        XCTAssertFalse(coordinator.completeSetup())
        XCTAssertNil(store.load().arrangementStarted)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), invalid)
        try "gap = 4".write(to: file, atomically: true, encoding: .utf8)
        coordinator.reloadConfig(source: "file")
        XCTAssertNil(coordinator.configError)
        XCTAssertEqual(coordinator.setupStep, .access)
    }

    func testStoppingDuringTapStartupDiscardsTheLateResult() {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = expectation(description: "permission check returned")
        let tap = SystemPassThroughTap(permitted: {
            entered.signal()
            _ = release.wait(timeout: .now() + 3)
            finished.fulfill()
            return false
        })
        tap.start()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        tap.stop()
        release.signal()
        wait(for: [finished], timeout: 3)
        XCTAssertEqual(tap.state, .idle)
        XCTAssertFalse(tap.isEnabled)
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
