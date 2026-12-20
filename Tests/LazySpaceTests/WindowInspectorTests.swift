import AppKit
import XCTest
import Copy
import LayoutCore
import MacSupport
@testable import Operations
@testable import LazySpaceApp

final class WindowInspectorTests: XCTestCase {
    func testUnavailableListIsNotAnEmptySpace() {
        let snapshot = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: [], spaceObservationAvailable: true, windowListAvailable: false)
        let inspection = Inspection(snapshot: snapshot, targets: [], excluded: [], takenAt: Date())
        guard case .message(let text) = ReadyWindowController.presentation(inspection, waiting: [], waitingApplies: true, name: { $0 })
        else { return XCTFail("Expected a message") }
        XCTAssertNotEqual(text, ReadyWindowController.noWindowsText)
        XCTAssertEqual(CLI.windowsText(inspection), text)
        guard case .invocation(let invocation)? = CLI.parse(["list-windows", "--json"]) else { return XCTFail("parse") }
        let output = CLI.execute(invocation, send: { request, _ in
            if request.cmd == "inspect" { return ControlPort.Response(ok: true, message: "", operationID: "one") }
            return ControlPort.Response(ok: true, message: "", inspection: inspection)
        }, sleep: { _ in }, unavailable: "offline")
        XCTAssertEqual(output.exitCode, 1)
        XCTAssertTrue(output.stdout.contains("internal-error"))
        XCTAssertTrue(output.stdout.contains("windowListAvailable"))
    }

    func testRemediationIgnoresPauseAndLocalOff() {
        XCTAssertFalse(ReadyWindowController.showsRemediation(inspectorStatus()))
        XCTAssertNil(ReadyWindowController.remediationReason(inspectorStatus()))

        var paused = inspectorAppStatus(paused: true)
        paused.availability = .paused
        paused.availabilityReason = "Paused in all Spaces"
        XCTAssertFalse(ReadyWindowController.showsRemediation(WindowListStatus(paused)))
        XCTAssertNil(ReadyWindowController.remediationReason(WindowListStatus(paused)))
        XCTAssertNotEqual(StatusMenuCopy.availabilityTitle(paused), paused.manualReason)

        var off = inspectorAppStatus(currentSpaceAutoPaused: true)
        off.availability = .automatic
        XCTAssertFalse(ReadyWindowController.showsRemediation(WindowListStatus(off)))
        XCTAssertNil(ReadyWindowController.remediationReason(WindowListStatus(off)))

    }

    /// When the configuration file, Stage Manager, or the display setup stops automatic arrangement, the remediation sheet says why.
    func testRemediationExplainsTheOtherAutomaticArrangementReasons() {
        var off = inspectorStatus(autoAvailable: false)
        off.autoReason = "Automatic arrangement is off while Stage Manager is on. Turn off Stage Manager to use it."
        XCTAssertTrue(ReadyWindowController.showsRemediation(off))
        XCTAssertEqual(ReadyWindowController.remediationReason(off), off.autoReason)
        XCTAssertEqual(ReadyWindowController.remediationDetail(off), off.autoReason)
        XCTAssertEqual(ReadyWindowController.remediationChoices(off).map(\.kind), [.close])
        off.configError = "The configuration has errors"
        XCTAssertEqual(ReadyWindowController.remediationChoices(off).map(\.kind), [.close, .openGeneralSettings])
    }

    func testRemediationCoversPermissionAndCapability() {
        let missing = inspectorStatus(
            trusted: false, manualAvailable: false, autoAvailable: false,
            manualReason: "A long accessibility essay that must stay off the main line.")
        XCTAssertTrue(ReadyWindowController.showsRemediation(missing))
        XCTAssertEqual(ReadyWindowController.remediationReason(missing), "The \(AccessPane.name()) permission is required.")
        XCTAssertFalse(ReadyWindowController.remediationReason(missing)!.contains("essay"))
        XCTAssertEqual(ReadyWindowController.remediationChoices(missing).map(\.kind), [.close, .openGeneralSettings])
        XCTAssertFalse(ReadyWindowController.remediationDetail(missing).contains("can continue"))

        let space = inspectorStatus(
            manualAvailable: false, autoAvailable: false, spaceObservation: false,
            manualReason: "This version of macOS does not report which Space a window is on, and the paragraph keeps going.")
        XCTAssertEqual(ReadyWindowController.remediationReason(space), "The current Space can't be detected.")
        XCTAssertFalse(ReadyWindowController.remediationReason(space)!.contains("paragraph"))
        XCTAssertEqual(ReadyWindowController.remediationChoices(space).map(\.kind), [.close])

        // The cause is unknown: LazySpace keeps trying, and no setting is offered that could not help.
        let input = inspectorStatus(
            autoAvailable: false,
            inputObservation: "unavailable",
            autoReason: Coordinator.AutoGate.reason(for: .inputUnobservable))
        XCTAssertEqual(ReadyWindowController.remediationReason(input), "Input observation is unavailable.")
        XCTAssertFalse(ReadyWindowController.remediationReason(input)!.contains("could move"))
        XCTAssertEqual(ReadyWindowController.remediationChoices(input).map(\.kind), [.close])
        XCTAssertEqual(ReadyWindowController.remediationDetail(input),
                       "Automatic arrangement is off because input cannot be observed, so windows could move while you use them. LazySpace tries again every few seconds.")
        XCTAssertFalse(ReadyWindowController.remediationDetail(input).contains(AccessPane.name()))

        // Switched off in Input Monitoring: said in the reason and the detail, with the button that opens that pane.
        let off = inputMonitoringOffStatus()
        XCTAssertEqual(ReadyWindowController.remediationReason(off), "LazySpace is turned off in Input Monitoring.")
        XCTAssertEqual(ReadyWindowController.remediationChoices(off),
                       [DetailSheet.closeChoice, DetailSheet.Choice(kind: .openInputMonitoringSettings, title: "Open Input Monitoring Settings")])
        XCTAssertEqual(ReadyWindowController.remediationDetail(off),
                       "LazySpace is turned off in Input Monitoring, so it cannot tell when you use the mouse or keyboard, and automatic arrangement stays off. Turn on LazySpace in Privacy & Security › Input Monitoring.")
        XCTAssertEqual(off.autoReason,
                       "Automatic arrangement is off because LazySpace is turned off in Input Monitoring, so it cannot tell when you use the mouse or keyboard. Turn on LazySpace in Privacy & Security › Input Monitoring.")
    }

    /// The button opens Privacy & Security › Input Monitoring, not another pane.
    func testTheInputMonitoringButtonOpensThatPane() {
        var opened: [String] = []
        let live = WindowInspectLive(spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inputMonitoringOffStatus(), firstLaunchDone: true)
        let controller = TestWindows.inspector(
            loadInspection: { _ in }, readLive: { live }, markReady: {},
            openGeneralSettings: { opened.append("general") }, openInputMonitoringSettings: { opened.append("inputMonitoring") })
        defer { controller.close() }
        controller.performRemediation(.openInputMonitoringSettings)
        XCTAssertEqual(opened, ["inputMonitoring"])
        XCTAssertEqual(AXTrust.inputMonitoringSettingsURL.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    func testPreviousOperationIsRecentAndIncompleteOnly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(nil, now: now))
        XCTAssertTrue(ReadyWindowController.showsPreviousOperation(operation(outcome: .partial, kind: "arrange", finished: now), now: now))
        XCTAssertTrue(ReadyWindowController.showsPreviousOperation(operation(outcome: .interrupted, kind: "arrange", finished: now.addingTimeInterval(-1800)), now: now))
        XCTAssertTrue(ReadyWindowController.showsPreviousOperation(operation(outcome: .notPossible, kind: "edit:resize", finished: now.addingTimeInterval(-1799)), now: now))
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(operation(outcome: .partial, kind: "arrange", finished: now.addingTimeInterval(-1801)), now: now))
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(operation(outcome: .notPossible, kind: "arrange", finished: now.addingTimeInterval(1)), now: now))
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(operation(outcome: .complete, kind: "arrange", finished: now), now: now))
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(operation(outcome: .nothingToDo, kind: "arrange", finished: now), now: now))
        for kind in ["space", "move-to-space"] {
            XCTAssertFalse(ReadyWindowController.showsPreviousOperation(operation(outcome: .partial, kind: kind, finished: now), now: now), kind)
        }
        XCTAssertTrue(ReadyWindowController.showsPreviousOperation(operation(outcome: .partial, kind: "edit:move", finished: now), now: now))

        let stale = operation(outcome: .partial, kind: "arrange", finished: now.addingTimeInterval(-3 * 60 * 60))
        XCTAssertFalse(ReadyWindowController.showsPreviousOperation(stale, now: now))
        XCTAssertTrue(StatusMenuCopy.showsRecent(result: stale, managed: true, now: now))
    }

    func testPreviousOperationUsesRecordedFieldsOnly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let empty = operation(outcome: .partial, kind: "arrange", finished: now, spaceID: 99, message: "Stopped halfway")
        let text = ReadyWindowController.previousOperationText(empty, name: { _ in "Finder" }, time: { _ in "TIME" })
        XCTAssertTrue(text.contains("Finished: TIME"))
        XCTAssertTrue(text.contains("Recorded Space ID: 99"))
        XCTAssertFalse(text.contains("Desktop 1"))
        XCTAssertTrue(text.contains("Partially Applied"))
        XCTAssertTrue(text.contains("Stopped halfway"))
        XCTAssertTrue(text.contains("Targets: not recorded"))
        XCTAssertFalse(text.contains("Finder"))
        XCTAssertFalse(text.contains("complete history"))

        let missingSpace = operation(outcome: .interrupted, kind: "arrange", finished: now, spaceID: nil, message: "Interrupted")
        XCTAssertTrue(ReadyWindowController.previousOperationText(missingSpace, time: { _ in "TIME" }).contains("Recorded Space ID: not recorded"))

        let finder = TargetReport(id: WindowID(7), app: "com.apple.finder", before: .zero, planned: nil, after: nil, status: .unapplied, issued: 1, note: nil)
        let recorded = operation(outcome: .notPossible, kind: "arrange", finished: now, spaceID: 4, message: "Could not finish", targets: [finder])
        let named = ReadyWindowController.previousOperationText(recorded, name: { $0 == "com.apple.finder" ? "Finder" : $0 }, time: { _ in "TIME" })
        XCTAssertTrue(named.contains("Finder — Not Applied"))
        XCTAssertTrue(named.contains("Recorded targets"))
        XCTAssertFalse(named.contains("Targets: not recorded"))
        XCTAssertFalse(named.contains("Eligible"))
        XCTAssertFalse(named.contains("Secret"))
    }

    func testFreshnessDropsStaleResultsAndRefreshesTheLatestSpace() {
        let space1 = WindowInspectContext(spaceID: 1, trusted: true, spaceObservationAvailable: true)
        let space2 = WindowInspectContext(spaceID: 2, trusted: true, spaceObservationAvailable: true)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 2, requested: space1,
            snapshot: space1, current: space1, stableRetries: 0), .ignore)

        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 1, requested: space1,
            snapshot: space1, current: space2, stableRetries: 0), .rerequest)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 2, latestGeneration: 2, requested: space2,
            snapshot: space2, current: space2, stableRetries: 0), .accept)

        let untrusted = WindowInspectContext(spaceID: 2, trusted: false, spaceObservationAvailable: true)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 3, latestGeneration: 3, requested: space2,
            snapshot: space2, current: untrusted, stableRetries: 0), .rerequest)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 4, latestGeneration: 4, requested: untrusted,
            snapshot: untrusted, current: untrusted, stableRetries: 0), .accept)

        let unavailable = WindowInspectContext(spaceID: nil, trusted: true, spaceObservationAvailable: false)
        let recovered = WindowInspectContext(spaceID: 3, trusted: true, spaceObservationAvailable: true)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 5, latestGeneration: 5, requested: unavailable,
            snapshot: unavailable, current: recovered, stableRetries: 0), .rerequest)
        XCTAssertNotEqual(WindowInspectFreshness.decide(
            requestedGeneration: 6, latestGeneration: 6, requested: recovered,
            snapshot: unavailable, current: recovered, stableRetries: 0), .accept)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 7, latestGeneration: 7, requested: recovered,
            snapshot: recovered, current: recovered, stableRetries: 0), .accept)
    }

    func testFreshnessDoesNotSpinWhenSpaceIsUnknown() {
        let unknown = WindowInspectContext(spaceID: nil, trusted: true, spaceObservationAvailable: false)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 1, requested: unknown,
            snapshot: unknown, current: unknown, stableRetries: 0), .accept)
        let numbered = WindowInspectContext(spaceID: 7, trusted: true, spaceObservationAvailable: false)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 1, requested: unknown,
            snapshot: numbered, current: unknown, stableRetries: 0), .rerequest)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 1, requested: unknown,
            snapshot: numbered, current: unknown, stableRetries: 1), .hold)

        let stable = WindowInspectContext(spaceID: 5, trusted: true, spaceObservationAvailable: true)
        let other = WindowInspectContext(spaceID: 8, trusted: true, spaceObservationAvailable: true)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 1, latestGeneration: 1, requested: stable,
            snapshot: other, current: stable, stableRetries: 0), .rerequest)
        XCTAssertEqual(WindowInspectFreshness.decide(
            requestedGeneration: 2, latestGeneration: 2, requested: stable,
            snapshot: other, current: stable, stableRetries: 1), .hold)
    }

    func testRowsDistinguishEligibleWaitingDialogUnresponsiveAndEmpty() {
        let eligible = window(id: 1, app: "com.apple.finder", kind: .standard, title: "Secret Page")
        let waiting = window(id: 2, app: "com.apple.TextEdit", kind: .standard)
        let dialog = window(id: 3, app: "com.apple.finder", kind: .dialog)
        let otherDialog = window(id: 5, app: "com.apple.finder", kind: .dialog, membership: .other)
        let unknownDialog = window(id: 6, app: "com.apple.finder", kind: .dialog, membership: .unknown)
        let palette = window(id: 4, app: "com.apple.ActivityMonitor", kind: .palette)
        let stickyDialog = window(id: 7, app: "com.apple.finder", kind: .dialog, membership: .allSpaces)
        let snap = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: [], spaceObservationAvailable: true, unobservedApps: ["com.example.hung"])
        let inspection = Inspection(snapshot: snap, targets: [eligible, waiting], excluded: [
            Exclusion(window: dialog, reason: "Dialog", code: nil),
            Exclusion(window: otherDialog, reason: "On another Space", code: nil),
            Exclusion(window: unknownDialog, reason: "Space can't be determined", code: nil),
            Exclusion(window: palette, reason: "Tool palette or floating panel", code: nil),
            Exclusion(window: stickyDialog, reason: "Appears on all Spaces", code: nil),
        ], takenAt: Date())
        let rows = ReadyWindowController.listRows(inspection, waiting: [WindowID(2)], waitingApplies: true, name: { $0 })
        XCTAssertEqual(rows.map(\.eligibility), [
            "Eligible",
            "Waiting to Join",
            "Excluded: fixed-size window",
            "Excluded: On another Space",
            "Excluded: Space can't be determined",
            "Excluded: Tool palette or floating panel",
            "Excluded: on all Spaces",
            "No Response",
        ])
        XCTAssertFalse(rows.contains { $0.eligibility.contains("Appears on all Spaces") })
        XCTAssertEqual(rows.last?.toolTip, ReadyWindowController.noResponseVerdict)
        XCTAssertFalse(rows.contains { $0.app.contains("Secret") || $0.eligibility.contains("Secret") || $0.eligibility == "Applied" || $0.eligibility == "Included" })

        let ignoredWaiting = ReadyWindowController.listRows(inspection, waiting: [WindowID(1)], waitingApplies: false, name: { $0 })
        XCTAssertEqual(ignoredWaiting[0].eligibility, "Eligible")

        let empty = Inspection(snapshot: Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: [], spaceObservationAvailable: true), targets: [], excluded: [], takenAt: Date())
        XCTAssertEqual(ReadyWindowController.listRows(empty, waiting: [], waitingApplies: true, name: { $0 }), [])
        if case .message(let text) = ReadyWindowController.presentation(empty, waiting: [], waitingApplies: true, name: { $0 }) {
            XCTAssertEqual(text, ReadyWindowController.noWindowsText)
            XCTAssertFalse(text.contains("can't be determined"))
        } else { XCTFail("known empty Space") }

        let unknown = Inspection(snapshot: Snapshot(trusted: true, spaceID: nil, workArea: .zero, windows: [], spaceObservationAvailable: false), targets: [], excluded: [], takenAt: Date())
        if case .message(let text) = ReadyWindowController.presentation(unknown, waiting: [], waitingApplies: true, name: { $0 }) {
            XCTAssertEqual(text, ReadyWindowController.unknownSpaceText)
            XCTAssertFalse(text.contains("No windows"))
        } else { XCTFail("unknown Space") }

        let retained = window(id: 9, app: "com.apple.finder", kind: .standard)
        let blockedSnap = Snapshot(trusted: false, spaceID: 1, workArea: .zero, windows: [retained], spaceObservationAvailable: true)
        let blocked = Inspection(snapshot: blockedSnap, targets: [retained], excluded: [], takenAt: Date())
        XCTAssertEqual(ReadyWindowController.listRows(blocked, waiting: [], waitingApplies: true, name: { $0 }), [])
        if case .message(let text) = ReadyWindowController.presentation(blocked, waiting: [], waitingApplies: true, name: { $0 }) {
            XCTAssertEqual(text, ReadyWindowController.windowsUnavailableText)
            XCTAssertFalse(text.contains("Eligible"))
            XCTAssertFalse(text.contains("No windows"))
        } else { XCTFail("untrusted list") }
    }

    func testRowsUseJapaneseCopy() {
        Copy.language = .japanese
        defer { Copy.language = .english }
        XCTAssertEqual(ReadyWindowController.windowTitle, "LazySpace — ウインドウの確認")
        XCTAssertEqual(ReadyWindowController.menuTitle, "ウインドウを確認…")
        XCTAssertEqual(ReadyWindowController.eligibleVerdict, "整列対象")
        XCTAssertEqual(ReadyWindowController.fixTitle, "対処を確認…")
        XCTAssertEqual(ReadyWindowController.previousTitle, "前回の操作…")
        XCTAssertEqual(ReadyWindowController.updatedLabel(checking: true, date: Date()), "確認中…")
        let dialog = window(id: 1, app: "com.apple.finder", kind: .dialog)
        XCTAssertEqual(ReadyWindowController.exclusionText(Exclusion(window: dialog, reason: "大きさが固定のウインドウ", code: nil)), "対象外：大きさが固定のウインドウ")
        let elsewhere = window(id: 2, app: "com.apple.finder", kind: .dialog, membership: .other)
        XCTAssertEqual(ReadyWindowController.exclusionText(Exclusion(window: elsewhere, reason: "別の操作スペースにある", code: nil)), "対象外：別の操作スペースにある")
        let sticky = window(id: 3, app: "com.apple.finder", kind: .dialog, membership: .allSpaces)
        XCTAssertEqual(
            ReadyWindowController.exclusionText(Exclusion(window: sticky, reason: "すべての操作スペースに表示されるウインドウ", code: nil)),
            "対象外：すべての操作スペースに表示")
        XCTAssertEqual(ReadyWindowController.noResponseShort, "応答なし")
    }

    func testAllSpacesColumnFitsTheMinimumViewport() {
        let sticky = window(id: 1, app: "com.apple.finder", kind: .dialog, membership: .allSpaces)
        let ruled = window(id: 2, app: "com.example.rules", kind: .standard)
        let longReason = String(repeating: "A very long window rule ", count: 8)
        let snap = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: [], spaceObservationAvailable: true)
        let inspection = Inspection(snapshot: snap, targets: [], excluded: [
            Exclusion(window: sticky, reason: "Appears on all Spaces", code: nil),
            Exclusion(window: ruled, reason: longReason, code: nil),
        ], takenAt: Date())
        let live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        let controller = TestWindows.inspector(
            loadInspection: { $0(inspection) },
            readLive: { live },
            markReady: {},
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        controller.showWindow(nil)
        let fit = controller.testingFitAtMinimumContentWidth()
        XCTAssertGreaterThan(fit.clipWidth, 0)
        XCTAssertGreaterThan(fit.cellWidth, 0)
        XCTAssertLessThanOrEqual(fit.columnMaxX, fit.clipWidth + 0.5)
        XCTAssertLessThanOrEqual(fit.cellMaxX, fit.clipWidth + 0.5)
        XCTAssertEqual(fit.lineBreak, .byTruncatingTail)
        XCTAssertTrue(fit.texts.contains("Excluded: on all Spaces"))
        XCTAssertFalse(fit.texts.contains { $0.contains("Appears on all Spaces") })
        XCTAssertTrue(fit.texts.contains("Excluded: \(longReason)"))
        XCTAssertEqual(controller.surface().minWidth, 520)
    }

    func testWindowShowsTwoColumnsAndConditionalActions() {
        var live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var loads = 0
        var marks = 0
        let controller = TestWindows.inspector(
            loadInspection: { _ in loads += 1 },
            readLive: { live },
            markReady: { marks += 1 },
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        let surface = controller.surface()
        XCTAssertEqual(surface.title, "LazySpace — Windows")
        XCTAssertEqual(surface.header, "This Space")
        XCTAssertEqual(surface.refresh, "Refresh")
        XCTAssertEqual(surface.columnIdentifiers, ["app", "eligibility"])
        XCTAssertEqual(surface.columns, ["App", "Eligibility"])
        XCTAssertEqual(surface.contentWidth, 560)
        XCTAssertEqual(surface.contentHeight, 340)
        XCTAssertGreaterThanOrEqual(surface.minWidth, 520)
        let behavior = controller.window?.collectionBehavior ?? []
        XCTAssertTrue(behavior.contains(.moveToActiveSpace))
        XCTAssertFalse(behavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(surface.buttonTitles.contains("Arrange Now"))
        XCTAssertFalse(surface.buttonTitles.contains(StatusMenuCopy.globalPauseTitle(paused: false)))
        XCTAssertTrue(surface.previousHidden)
        XCTAssertTrue(surface.fixHidden)
        XCTAssertEqual(surface.reason, "")
        XCTAssertEqual(loads, 0)
        XCTAssertEqual(marks, 0)

        live.status = inspectorStatus(autoAvailable: false, inputObservation: "unavailable")
        controller.refreshLabels()
        XCTAssertFalse(controller.surface().fixHidden)
        XCTAssertEqual(controller.surface().reason, "Input observation is unavailable.")
        XCTAssertEqual(loads, 0, "A label refresh must not read windows when the Space is unchanged and none is displayed yet")

        live.status = inspectorStatus(lastResult: operation(outcome: .partial, kind: "arrange", finished: Date()))
        controller.refreshLabels()
        XCTAssertFalse(controller.surface().previousHidden)
    }

    func testControllerDropsOutOfOrderResultsAndRetriesAMovedSpace() {
        var live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [WindowID(1)],
            status: inspectorStatus(), firstLaunchDone: false)
        var completions: [((Inspection) -> Void)] = []
        var marks = 0
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0) },
            readLive: { live },
            markReady: { marks += 1; live.firstLaunchDone = true },
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        controller.refreshTargets()
        controller.refreshTargets()
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(controller.visibleRows().map(\.app), [])
        XCTAssertEqual(controller.surface().updated, "Checking…")

        completions[0](inspection(space: 1, trusted: true, apps: ["OldApp"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), [])

        completions[1](inspection(space: 1, trusted: true, apps: ["NewApp"], waitingID: 1))
        XCTAssertEqual(controller.visibleRows().map(\.eligibility), ["Waiting to Join"])
        XCTAssertEqual(controller.visibleRows().map(\.app), ["NewApp"])
        XCTAssertEqual(marks, 1)
        let cell = controller.testingCell(column: "eligibility", row: 0)
        XCTAssertEqual(cell?.textColor, .labelColor)
        XCTAssertEqual(cell?.stringValue, "Waiting to Join")

        controller.refreshTargets()
        XCTAssertEqual(completions.count, 3)
        completions[2](inspection(space: 1, trusted: true, apps: ["Again"]))
        XCTAssertEqual(marks, 1, "A later refresh must not save first-launch state again")

        live.spaceID = 2
        live.waiting = [WindowID(9)]
        controller.refreshTargets()
        XCTAssertEqual(completions.count, 4)
        completions[3](inspection(space: 1, trusted: true, apps: ["StaleSpace"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), [])
        XCTAssertEqual(completions.count, 5)
        completions[4](inspection(space: 2, trusted: true, apps: ["CurrentSpace"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["CurrentSpace"])
        XCTAssertEqual(controller.visibleRows().map(\.eligibility), ["Eligible"])
        XCTAssertFalse(controller.visibleRows().contains { $0.eligibility == "Waiting to Join" })
    }

    func testControllerHoldsAStableMismatchInsteadOfSpinning() {
        let live = WindowInspectLive(
            spaceID: nil, trusted: true, spaceObservationAvailable: false, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var completions: [((Inspection) -> Void)] = []
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0) },
            readLive: { live },
            markReady: {},
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        controller.refreshTargets()
        completions[0](inspection(space: 4, trusted: true, apps: ["Unexpected"]))
        XCTAssertEqual(completions.count, 2)
        completions[1](inspection(space: 4, trusted: true, apps: ["Unexpected"]))
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(controller.visibleRows().map(\.app), [])
        XCTAssertEqual(controller.surface().emptyMessage, ReadyWindowController.mismatchText)
        XCTAssertFalse(controller.surface().emptyMessage.contains("Unexpected"))
        controller.close()
    }

    func testShownLabelsReloadOnlyWhenSpaceOrTrustChanges() {
        var live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var loads = 0
        var access = 0
        var completions: [(Inspection) -> Void] = []
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0); loads += 1 },
            readLive: { live },
            markReady: {},
            openGeneralSettings: { access += 1 },
            openInputMonitoringSettings: {})
        defer { controller.close() }
        controller.testingTimerFired()
        XCTAssertEqual(loads, 0, "A hidden inspector must not read status on the timer")
        controller.showWindow(nil)
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(access, 0)
        completions[0](inspection(space: 1, trusted: true, apps: ["Finder"]))
        controller.refreshLabels()
        controller.testingSpaceChanged()
        XCTAssertEqual(loads, 1, "The same Space and permission must not start another read")
        live.spaceID = 8
        controller.refreshLabels()
        XCTAssertEqual(loads, 2)
        completions[1](inspection(space: 8, trusted: true, apps: ["Moved"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["Moved"])
        live.trusted = false
        live.status = inspectorStatus(trusted: false, manualAvailable: false, autoAvailable: false)
        controller.testingSpaceChanged()
        XCTAssertEqual(loads, 3)
        completions[2](inspection(space: 8, trusted: false, apps: ["HiddenEligible"]))
        XCTAssertTrue(controller.visibleRows().isEmpty)
        XCTAssertEqual(controller.surface().emptyMessage, ReadyWindowController.windowsUnavailableText)
        XCTAssertFalse(controller.surface().emptyMessage.contains("Eligible"))
        controller.refreshTargets()
        XCTAssertEqual(access, 0)
    }

    func testRecoveredSpaceObservationReplacesAnUnavailableResult() {
        var live = WindowInspectLive(
            spaceID: nil, trusted: true, spaceObservationAvailable: false, waiting: [],
            status: inspectorStatus(spaceObservation: false), firstLaunchDone: false)
        var completions: [(Inspection) -> Void] = []
        var marks = 0
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0) },
            readLive: { live },
            markReady: { marks += 1; live.firstLaunchDone = true },
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        controller.refreshTargets()
        completions[0](inspection(space: nil, trusted: true, apps: [], spaceObservation: false))
        XCTAssertEqual(marks, 0)
        XCTAssertEqual(controller.surface().emptyMessage, ReadyWindowController.unknownSpaceText)
        XCTAssertFalse(controller.surface().emptyMessage.contains("No windows"))

        controller.refreshTargets()
        live.spaceID = 3
        live.spaceObservationAvailable = true
        live.status = inspectorStatus()
        completions[1](inspection(space: nil, trusted: true, apps: ["Stale"], spaceObservation: false))
        XCTAssertTrue(controller.visibleRows().isEmpty)
        XCTAssertFalse(controller.visibleRows().contains { $0.eligibility == "Eligible" })
        XCTAssertEqual(completions.count, 3)
        completions[2](inspection(space: 3, trusted: true, apps: ["Now"], spaceObservation: true))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["Now"])
        XCTAssertEqual(marks, 1)
    }

    func testDetailSheetKeepsLongTextSelectableAndCloseIsDefault() {
        let failed = inputMonitoringOffStatus()
        let body = String(repeating: "Recorded target note.\n", count: 40)
        let sheet = DetailSheet.assemble(
            title: ReadyWindowController.remediationSheetTitle,
            body: body,
            choices: ReadyWindowController.remediationChoices(failed))
        XCTAssertEqual(sheet.alert.messageText, "Resolve Arrangement Issue")
        XCTAssertEqual(sheet.alert.buttons.first?.title, "Close")
        XCTAssertEqual(sheet.actions[.alertFirstButtonReturn], .close)
        XCTAssertEqual(sheet.actions[.alertSecondButtonReturn], .openInputMonitoringSettings)
        XCTAssertEqual(sheet.alert.buttons.first?.keyEquivalent, "\r")
        XCTAssertEqual(sheet.alert.buttons.dropFirst().first?.keyEquivalent, "")
        XCTAssertNotEqual(sheet.alert.buttons.first?.keyEquivalent, "\u{1b}")
        XCTAssertTrue(sheet.alert.window.defaultButtonCell === (sheet.alert.buttons.first?.cell as? NSButtonCell))
        guard let close = sheet.actions.first(where: { $0.value == .close })?.key else {
            XCTFail("missing Close response")
            return
        }
        let sheetWindow = sheet.alert.window
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        TestWindows.conceal(other)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        XCTAssertEqual(DetailSheet.escapeResponse(
            keyCode: 53, characters: "\u{1b}", modifiers: [], eventWindow: sheetWindow, keyWindow: other, sheet: sheetWindow, close: close), close)
        XCTAssertEqual(DetailSheet.escapeResponse(
            keyCode: 53, characters: "\u{1b}", modifiers: [], eventWindow: nil, keyWindow: sheetWindow, sheet: sheetWindow, close: close), close)
        XCTAssertNil(DetailSheet.escapeResponse(
            keyCode: 53, characters: "\u{1b}", modifiers: [], eventWindow: other, keyWindow: sheetWindow, sheet: sheetWindow, close: close))
        XCTAssertNil(DetailSheet.escapeResponse(
            keyCode: 53, characters: "\u{1b}", modifiers: [], eventWindow: nil, keyWindow: other, sheet: sheetWindow, close: close))
        XCTAssertNil(DetailSheet.escapeResponse(
            keyCode: 53, characters: "\u{1b}", modifiers: .command, eventWindow: sheetWindow, keyWindow: sheetWindow, sheet: sheetWindow, close: close))
        XCTAssertNil(DetailSheet.escapeResponse(
            keyCode: 0, characters: "a", modifiers: [], eventWindow: sheetWindow, keyWindow: sheetWindow, sheet: sheetWindow, close: close))
        let scroll = sheet.alert.accessoryView as? NSScrollView
        XCTAssertEqual(scroll?.frame.width, 480)
        XCTAssertEqual(scroll?.frame.height, 240)
        let text = scroll?.documentView as? NSTextView
        XCTAssertEqual(text?.string, body)
        XCTAssertEqual(text?.isSelectable, true)
        XCTAssertEqual(text?.isEditable, false)
        XCTAssertEqual(text?.font, .systemFont(ofSize: NSFont.systemFontSize))
        XCTAssertEqual(text?.textColor, .labelColor)
        XCTAssertTrue(text?.autoresizingMask.contains(.width) == true)
        XCTAssertEqual(text?.frame.width ?? -1, scroll?.contentSize.width ?? -2)
        XCTAssertFalse(ReadyWindowController.remediationChoices(failed).contains { $0.kind == .openGeneralSettings })
    }

    func testClosingDropsALateMismatchWithoutAnotherRead() {
        let live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var completions: [(Inspection) -> Void] = []
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0) },
            readLive: { live },
            markReady: {},
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        let window = controller.window
        controller.showWindow(nil)
        XCTAssertEqual(completions.count, 1)
        controller.close()
        completions[0](inspection(space: 9, trusted: true, apps: ["Late"]))
        XCTAssertEqual(completions.count, 1)
        XCTAssertTrue(controller.visibleRows().isEmpty)
        controller.showWindow(nil)
        XCTAssertTrue(controller.window === window)
        XCTAssertEqual(completions.count, 2)
        controller.close()
    }

    /// The 1 s check runs only while the window is shown: no timer before showing or after closing. Reopening starts exactly one and reads the list at once.
    func testPollTimerRunsOnlyBetweenShowAndClose() {
        let live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var loads = 0
        let controller = TestWindows.inspector(
            loadInspection: { _ in loads += 1 },
            readLive: { live },
            markReady: {},
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        XCTAssertNil(controller.testingPollTimer)
        controller.showWindow(nil)
        let first = controller.testingPollTimer
        XCTAssertEqual(first?.isValid, true)
        controller.showWindow(nil)
        XCTAssertTrue(controller.testingPollTimer === first, "showing again keeps the one timer")
        controller.close()
        XCTAssertNil(controller.testingPollTimer)
        XCTAssertEqual(first?.isValid, false)
        let before = loads
        controller.showWindow(nil)
        XCTAssertEqual(controller.testingPollTimer?.isValid, true)
        XCTAssertFalse(controller.testingPollTimer === first)
        XCTAssertEqual(loads, before + 1, "reopening reads the list at once, as on first show")
    }

    /// A list requested before closing is neither used nor re-read when it arrives after reopening; a list requested after reopening is used.
    func testAResultRequestedBeforeCloseIsDroppedAfterReopening() {
        let live = WindowInspectLive(
            spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
            status: inspectorStatus(), firstLaunchDone: true)
        var completions: [(Inspection) -> Void] = []
        let controller = TestWindows.inspector(
            loadInspection: { completions.append($0) },
            readLive: { live },
            markReady: {},
            openGeneralSettings: {},
            openInputMonitoringSettings: {})
        defer { controller.close() }
        controller.showWindow(nil)
        controller.close()
        controller.showWindow(nil)
        XCTAssertEqual(completions.count, 2)
        completions[0](inspection(space: 1, trusted: true, apps: ["Late"]))
        XCTAssertEqual(completions.count, 2)
        XCTAssertTrue(controller.visibleRows().isEmpty)
        completions[1](inspection(space: 1, trusted: true, apps: ["Current"]))
        XCTAssertEqual(completions.count, 2)
        XCTAssertFalse(controller.visibleRows().isEmpty)
    }
}

private func inputMonitoringOffStatus() -> WindowListStatus {
    var status = inspectorStatus(autoAvailable: false, inputObservation: "unavailable",
                                 autoReason: Coordinator.AutoGate.reason(for: .inputMonitoringOff))
    status.autoUnavailableCause = AutoUnavailableCause.inputMonitoring.rawValue
    return status
}

private func inspectorStatus(
    trusted: Bool = true,
    manualAvailable: Bool = true,
    autoAvailable: Bool = true,
    paused: Bool = false,
    spaceObservation: Bool? = nil,
    inputObservation: String = "mouseAndKeyboard",
    lastResult: OperationResult? = nil,
    manualReason: String = "Available",
    autoReason: String = "Available"
) -> WindowListStatus {
    WindowListStatus(inspectorAppStatus(
        trusted: trusted, manualAvailable: manualAvailable, autoAvailable: autoAvailable, paused: paused, spaceObservation: spaceObservation,
        inputObservation: inputObservation, lastResult: lastResult, manualReason: manualReason, autoReason: autoReason))
}

private func inspectorAppStatus(
    trusted: Bool = true,
    manualAvailable: Bool = true,
    autoAvailable: Bool = true,
    paused: Bool = false,
    currentSpaceAutoPaused: Bool = false,
    spaceObservation: Bool? = nil,
    inputObservation: String = "mouseAndKeyboard",
    lastResult: OperationResult? = nil,
    manualReason: String = "Available",
    autoReason: String = "Available"
) -> AppStatus {
    AppStatus(
        availability: autoAvailable ? .automatic : .manualOnly,
        availabilityReason: autoReason,
        manualAvailable: manualAvailable,
        manualReason: manualReason,
        autoAvailable: autoAvailable,
        autoReason: autoReason,
        currentSpaceManaged: false,
        trusted: trusted,
        spaceObservation: spaceObservation ?? manualAvailable,
        inputObservation: inputObservation,
        paused: paused,
        progress: .idle,
        progressText: "",
        waiting: [],
        floating: [],
        zoomed: nil,
        lastRefusal: nil,
        configPath: "/tmp/config.toml",
        configError: nil,
        focusedWindow: nil,
        lastResult: lastResult,
        version: "0.4.0",
        mode: "main",
        modes: ["main"],
        loginItem: "Off",
        loginItemEnabled: false,
        currentSpaceAutoPaused: currentSpaceAutoPaused)
}

private func operation(
    outcome: Outcome,
    kind: String,
    finished: Date,
    spaceID: UInt64? = 1,
    message: String = "Recorded",
    targets: [TargetReport] = []
) -> OperationResult {
    OperationResult(
        id: kind + outcomeTitle(outcome), kind: kind, startedAt: finished, finishedAt: finished,
        outcome: outcome, stopReason: nil, spaceID: spaceID, workArea: .zero,
        targets: targets, excluded: [], issued: targets.count, retries: 0, verified: false,
        maxWriteMs: 0, wallMs: 0, message: message, tolerance: 1, rows: 0, unobservedApps: [])
}

private func outcomeTitle(_ outcome: Outcome) -> String {
    switch outcome {
    case .complete: return "complete"
    case .partial: return "partial"
    case .interrupted: return "interrupted"
    case .notPossible: return "not-possible"
    case .nothingToDo: return "nothing"
    }
}

private func window(id: UInt32, app: String, kind: ObservedWindow.Kind, membership: ObservedWindow.Membership = .current, title: String = "") -> ObservedWindow {
    ObservedWindow(id: WindowID(id), pid: 1, app: app, frame: .zero, membership: membership, kind: kind, detail: "", title: title)
}

private func inspection(space: UInt64?, trusted: Bool, apps: [String], waitingID: UInt32? = nil, spaceObservation: Bool? = nil) -> Inspection {
    let targets = apps.enumerated().map { index, app in
        window(id: waitingID ?? UInt32(index + 1), app: app, kind: .standard)
    }
    let snap = Snapshot(
        trusted: trusted, spaceID: space, workArea: .zero, windows: targets,
        spaceObservationAvailable: spaceObservation ?? (space != nil))
    return Inspection(snapshot: snap, targets: targets, excluded: [], takenAt: Date())
}

/// Selecting a row outlines its window; nothing else does.
final class WindowListOutlineTests: XCTestCase {
    private func controller(outlined: @escaping (WindowID?) -> Void) -> (ReadyWindowController, () -> [((Inspection) -> Void)]) {
        let live = WindowInspectLive(spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inspectorStatus(), firstLaunchDone: true)
        var completions: [((Inspection) -> Void)] = []
        let controller = TestWindows.inspector(loadInspection: { completions.append($0) }, readLive: { live }, markReady: {},
                                               openGeneralSettings: {}, outline: outlined)
        return (controller, { completions })
    }

    private func listed(_ ids: [UInt32], unresponsive: [String] = []) -> Inspection {
        let targets = ids.map { window(id: $0, app: "com.example.app\($0)", kind: .standard) }
        let snap = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: targets, spaceObservationAvailable: true,
                            unobservedApps: unresponsive)
        return Inspection(snapshot: snap, targets: targets, excluded: [], takenAt: Date())
    }

    func testEachRowKnowsItsWindowAndAnUnresponsiveAppHasNone() {
        var listing = listed([4, 7], unresponsive: ["com.example.hung"])
        listing.excluded = [Exclusion(window: window(id: 9, app: "com.example.panel", kind: .palette), reason: "Panel", code: nil)]
        let rows = ReadyWindowController.listRows(listing, waiting: [], waitingApplies: true, name: { $0 })
        XCTAssertEqual(rows.map(\.window), [WindowID(4), WindowID(7), WindowID(9), nil], "targets, an excluded window, then the app that did not answer")
    }

    func testSelectingARowOutlinesItsWindowOnly() {
        var outlined: [WindowID?] = []
        let (controller, completions) = controller { outlined.append($0) }
        defer { controller.close() }
        controller.refreshTargets()
        completions()[0](listed([4, 7], unresponsive: ["com.example.hung"]))
        XCTAssertEqual(outlined, [], "a list arriving outlines nothing")

        controller.testingSelect(row: 1)
        XCTAssertEqual(outlined, [WindowID(7)])
        controller.testingSelect(row: 2)
        XCTAssertEqual(outlined, [WindowID(7), nil], "an app that did not answer has no window to outline")
        controller.testingSelect(row: nil)
        XCTAssertEqual(outlined, [WindowID(7), nil, nil])
    }

    /// A refresh empties and refills the table; the selected window keeps its row, and its outline is not shown again.
    func testARefreshKeepsTheSelectionWithoutOutliningAgain() {
        var outlined: [WindowID?] = []
        let (controller, completions) = controller { outlined.append($0) }
        defer { controller.close() }
        controller.refreshTargets()
        completions()[0](listed([4, 7]))
        controller.testingSelect(row: 1)
        XCTAssertEqual(outlined, [WindowID(7)])

        controller.refreshTargets()
        completions()[1](listed([2, 4, 7]))
        XCTAssertEqual(controller.testingSelectedRow, 2, "window 7 moved down a row")
        XCTAssertEqual(outlined, [WindowID(7)])

        controller.refreshTargets()
        completions()[2](listed([2, 4]))
        XCTAssertNil(controller.testingSelectedRow, "window 7 is gone")
        XCTAssertEqual(outlined, [WindowID(7)])
    }

    func testClosingTheListRemovesTheOutline() {
        var outlined: [WindowID?] = []
        let (controller, completions) = controller { outlined.append($0) }
        controller.refreshTargets()
        completions()[0](listed([4]))
        controller.testingSelect(row: 0)
        controller.close()
        XCTAssertEqual(outlined.last, .some(nil))
    }

    /// The outline joins every Space; a Space change removes it even when the list is no longer in view.
    func testASpaceChangeRemovesTheOutline() {
        var outlined: [WindowID?] = []
        let (controller, completions) = controller { outlined.append($0) }
        defer { controller.close() }
        controller.refreshTargets()
        completions()[0](listed([4]))
        controller.testingSelect(row: 0)
        XCTAssertEqual(outlined, [WindowID(4)])
        controller.testingSpaceChanged()
        XCTAssertEqual(outlined, [WindowID(4), nil])
    }

    /// The frame is read now: a window that is not on screen, or has no size, gets no outline.
    func testTheOutlineFrameIsTheWindowOnScreenNow() {
        let record = CGWindowRecord(id: 7, pid: 1, layer: 0, bounds: CGRect(x: 100, y: 50, width: 400, height: 300), alpha: 1, onScreen: true)
        XCTAssertEqual(WindowHighlight.frame(of: record, primaryHeight: 1000), CGRect(x: 100, y: 650, width: 400, height: 300),
                       "CGWindowList's top-left origin turned into the screen's bottom-left one")
        var hidden = record
        hidden.onScreen = false
        XCTAssertNil(WindowHighlight.frame(of: hidden, primaryHeight: 1000))
        var empty = record
        empty.bounds = .zero
        XCTAssertNil(WindowHighlight.frame(of: empty, primaryHeight: 1000))
        var fading = record
        fading.alpha = 0
        XCTAssertNil(WindowHighlight.frame(of: fading, primaryHeight: 1000), "still listed while it fades closed")
        fading.alpha = WindowCensus.vanishingAlpha
        XCTAssertNotNil(WindowHighlight.frame(of: fading, primaryHeight: 1000), "as visible as the census counts")
        XCTAssertNil(WindowHighlight.frame(of: nil, primaryHeight: 1000))
    }

    /// The outline's overlay is the window's own frame, so the line lies on the window's edge and stays visible where a tiled
    /// window meets the screen edge, the menu bar, or its neighbor. The focus border keeps its overlay just outside.
    func testTheOutlineIsDrawnInsideAndTheFocusBorderOutside() {
        let window = CGRect(x: 100, y: 650, width: 400, height: 300)
        XCTAssertEqual(BorderOverlay.outset(window, width: 3), CGRect(x: 97, y: 647, width: 406, height: 306))
        XCTAssertEqual(WindowHighlight.overlayFrame(window), window)
    }

    /// Both borders follow a window's 16-point corner: the stroke's center runs half its width inside it for the outline and
    /// outside it for the focus border, so the outline's outer edge and the focus border's inner edge lie on the corner.
    func testTheBordersCornerFollowsTheWindowsCorner() {
        XCTAssertEqual(BorderOverlay.windowCornerRadius, 16)
        XCTAssertEqual(BorderOverlay.cornerRadius(width: 3, outside: false), 14.5)
        XCTAssertEqual(BorderOverlay.cornerRadius(width: 3, outside: true), 17.5)
        XCTAssertEqual(BorderOverlay.cornerRadius(width: 1, outside: false), 15.5)
        XCTAssertEqual(BorderOverlay.cornerRadius(width: 12, outside: true), 22)
        let window = CGRect(x: 100, y: 650, width: 400, height: 300)
        let around = BorderOverlay.placement(window, width: 3, outside: true)
        XCTAssertEqual(around.frame, CGRect(x: 97, y: 647, width: 406, height: 306))
        XCTAssertEqual(around.cornerRadius, 17.5)
        let on = BorderOverlay.placement(window, width: 3, outside: false)
        XCTAssertEqual(on.frame, window)
        XCTAssertEqual(on.cornerRadius, 14.5)
    }

    /// The view takes its radius from its current width, so a width changed while the border is shown (a configuration
    /// reload, with the window not moving) redraws on the window's corner.
    func testTheBorderViewTakesItsRadiusFromItsCurrentWidth() {
        let view = BorderOverlay.BorderView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.outside = true
        view.width = 3
        XCTAssertEqual(view.cornerRadius, 17.5)
        view.width = 12
        XCTAssertEqual(view.cornerRadius, 22)
        view.outside = false
        view.width = 3
        XCTAssertEqual(view.cornerRadius, 14.5)
    }

    private func drawn(width: CGFloat, outside: Bool, size: CGSize) throws -> NSBitmapImageRep {
        let view = BorderOverlay.BorderView(frame: NSRect(origin: .zero, size: size))
        view.width = width
        view.outside = outside
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Whether the point at the center of (x, y), counted in points from the top left, is painted, at the bitmap's scale.
    private func painted(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let pixel = (x: Int((CGFloat(x) + 0.5) * scale), y: Int((CGFloat(y) + 0.5) * scale))
        return (rep.colorAt(x: pixel.x, y: pixel.y)?.alphaComponent ?? 0) > 0.5
    }

    /// The outline, on a 200 × 120 window: nothing pokes out past the window's corner, and the line runs along the corner's arc.
    func testTheOutlineStaysWithinTheWindowsCorner() throws {
        let rep = try drawn(width: 3, outside: false, size: CGSize(width: 200, height: 120))
        XCTAssertTrue(painted(rep, 100, 1), "the edge between the corners")
        XCTAssertTrue(painted(rep, 1, 60))
        for (x, y) in [(2, 2), (197, 2), (2, 117), (197, 117)] {
            XCTAssertFalse(painted(rep, x, y), "outside the window's corner at \(x), \(y)")
        }
        for (x, y) in [(5, 5), (194, 5), (5, 114), (194, 114)] {
            XCTAssertTrue(painted(rep, x, y), "on the corner's arc at \(x), \(y)")
        }
    }

    /// The focus border, around a 200 × 120 window (overlay 206 × 126): the corner of the gap between the window's rounded
    /// corner and a square corner is covered, and the window's own corner is not.
    func testTheFocusBorderHugsTheWindowsCorner() throws {
        let rep = try drawn(width: 3, outside: true, size: CGSize(width: 206, height: 126))
        XCTAssertTrue(painted(rep, 103, 1), "the edge between the corners")
        for (x, y) in [(6, 6), (199, 6), (6, 119), (199, 119)] {
            XCTAssertTrue(painted(rep, x, y), "the gap at the window's corner, \(x), \(y)")
        }
        for (x, y) in [(10, 10), (195, 10), (10, 115), (195, 115)] {
            XCTAssertFalse(painted(rep, x, y), "inside the window's corner at \(x), \(y)")
        }
    }
}

/// Right-clicking a row offers "Don't Arrange This App", and "Add This Window Now" on a window waiting to join.
final class WindowListRowMenuTests: XCTestCase {
    private var live = WindowInspectLive(spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [WindowID(7)],
                                         status: inspectorStatus(), firstLaunchDone: true)
    private var completions: [((Inspection) -> Void)] = []
    private var excludable: Set<String> = ["com.example.app4", "com.example.app7", "com.example.hung"]
    private var excluded: [String] = []
    private var added: [WindowID] = []
    private var addStarts = true

    private func controller() -> ReadyWindowController {
        let actions = ReadyWindowController.RowActions(
            canExclude: { [unowned self] in excludable.contains($0) },
            exclude: { [unowned self] in excluded.append($0) },
            add: { [unowned self] in added.append($0); return addStarts })
        return TestWindows.inspector(loadInspection: { [unowned self] in completions.append($0) }, readLive: { [unowned self] in live },
                                     markReady: {}, openGeneralSettings: {}, rowActions: actions)
    }

    private func listed(_ ids: [UInt32], unresponsive: [String] = []) -> Inspection {
        let targets = ids.map { window(id: $0, app: "com.example.app\($0)", kind: .standard) }
        let snap = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: targets, spaceObservationAvailable: true,
                            unobservedApps: unresponsive)
        return Inspection(snapshot: snap, targets: targets, excluded: [], takenAt: Date())
    }

    private func shown(_ items: [NSMenuItem]) -> [String] {
        items.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }
    }

    /// An app without a bundle identifier is listed by process ID, which names nothing once it quits: no rule is offered.
    func testAnAppWithoutABundleIdentifierGetsNoRule() {
        let unnamed = ObservedWindow.unidentifiedAppName(pid: 42)
        XCTAssertTrue(ObservedWindow.isUnidentifiedAppName(unnamed))
        XCTAssertFalse(ObservedWindow.isUnidentifiedAppName("com.example.pid42"))
        XCTAssertFalse(ObservedWindow.isUnidentifiedAppName("pid"))
        let target = window(id: 5, app: unnamed, kind: .standard)
        let snap = Snapshot(trusted: true, spaceID: 1, workArea: .zero, windows: [target], spaceObservationAvailable: true,
                            unobservedApps: [ObservedWindow.unidentifiedAppName(pid: 43)])
        let rows = ReadyWindowController.listRows(Inspection(snapshot: snap, targets: [target], excluded: [], takenAt: Date()),
                                                  waiting: [WindowID(5)], waitingApplies: true, name: { $0 })
        XCTAssertEqual(rows.map(\.appID), [nil, nil])
        XCTAssertEqual(rows.map(\.waiting), [true, false], "a waiting one can still be added")
    }

    func testEachRowKnowsItsAppAndWhetherItIsWaiting() {
        let listing = listed([4, 7], unresponsive: ["com.example.hung"])
        let rows = ReadyWindowController.listRows(listing, waiting: [WindowID(7)], waitingApplies: true, name: { _ in "Name" })
        XCTAssertEqual(rows.map(\.appID), ["com.example.app4", "com.example.app7", "com.example.hung"])
        XCTAssertEqual(rows.map(\.waiting), [false, true, false])
        let other = ReadyWindowController.listRows(listing, waiting: [WindowID(7)], waitingApplies: false, name: { _ in "Name" })
        XCTAssertEqual(other.map(\.waiting), [false, false, false], "the waiting set of another Space does not apply")
    }

    func testTheMenuOffersDontArrangeOnEveryRowAndAddOnlyOnAWaitingOne() {
        let controller = controller()
        defer { controller.close() }
        controller.refreshTargets()
        completions[0](listed([4, 7], unresponsive: ["com.example.hung"]))
        let dont = L(.windowListDontArrangeThisApp), add = L(.windowListAddThisWindowNow)
        XCTAssertFalse(controller.testingRowMenu.autoenablesItems, "an item turned off stays off")
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 0)), [dont])
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 1)), [dont, add])
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 2)), [dont], "an app that did not answer can still be left out")
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: nil)), [], "no row, no menu")

        live.waiting = []
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 1)), [dont], "the row is old: the window no longer waits")
        live.waiting = [WindowID(7)]
        excludable.remove("com.example.app7")
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 1)), ["\(dont) (off)", add], "a rule already matches the app")
        live.status = inspectorStatus(paused: true)
        XCTAssertEqual(shown(controller.testingOpenRowMenu(row: 1)), ["\(dont) (off)", "\(add) (off)"],
                       "off when the status menu's Add One Waiting Window is off")
    }

    /// The row is fixed when the menu opens: a list refilled while the menu is open changes nothing.
    func testTheMenuActsOnTheRowItOpenedOn() {
        let controller = controller()
        defer { controller.close() }
        controller.refreshTargets()
        completions[0](listed([4, 7]))
        let items = controller.testingOpenRowMenu(row: 1)
        controller.refreshTargets()
        completions[1](listed([7, 4]))
        guard items.count == 2 else { return XCTFail("the waiting row offers both items") }
        controller.testingChoose(items[1])
        XCTAssertEqual(added, [WindowID(7)])
        controller.testingChoose(items[0])
        XCTAssertEqual(excluded, ["com.example.app7"])
    }

    /// The rule is saved at once, so the list is read again at once and the row shows it.
    func testDontArrangeReadsTheListAgain() {
        let controller = controller()
        defer { controller.close() }
        controller.refreshTargets()
        completions[0](listed([4, 7]))
        controller.testingChoose(controller.testingOpenRowMenu(row: 0)[0])
        XCTAssertEqual(excluded, ["com.example.app4"])
        XCTAssertEqual(completions.count, 2)
    }

    /// When nothing started (busy, or the window is no longer waiting), the list is read again at once.
    func testAddThatDidNotStartReadsTheListAgainAtOnce() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        completions[0](listed([4, 7]))
        addStarts = false
        controller.testingChoose(controller.testingOpenRowMenu(row: 1)[1])
        XCTAssertEqual(completions.count, 2)
        live.waiting = []
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 2, "no watch is left behind")
    }

    /// Adding runs as an operation; the list is read again once the window has left the waiting set, and only once.
    func testAddReadsTheListAgainOnceTheWindowHasJoined() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        completions[0](listed([4, 7]))
        controller.testingChoose(controller.testingOpenRowMenu(row: 1)[1])
        XCTAssertEqual(added, [WindowID(7)])
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 1, "still waiting: the row is still right")
        live.waiting = []
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 2, "joined: read again")
        guard completions.count == 2 else { return }
        completions[1](listed([4, 7]))
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 2, "once")
    }
}

/// The window list reads status and windows only when they can still be shown.
final class WindowListReadCountTests: XCTestCase {
    private var live = WindowInspectLive(spaceID: 1, trusted: true, spaceObservationAvailable: true, waiting: [],
                                         status: inspectorStatus(), firstLaunchDone: true)
    private var reads = 0
    private var completions: [(Inspection) -> Void] = []

    private func controller() -> ReadyWindowController {
        TestWindows.inspector(loadInspection: { [unowned self] in completions.append($0) },
                              readLive: { [unowned self] in reads += 1; return live },
                              markReady: {}, openGeneralSettings: {})
    }

    /// Closed, a status change reads nothing; showing the list again shows the status as it is now.
    func testAStatusChangeReadsNothingWhileTheListIsClosed() {
        let controller = controller()
        defer { controller.close() }
        let created = reads
        controller.statusChanged()
        XCTAssertEqual(reads - created, 0, "never shown")
        controller.showWindow(nil)
        completions[0](inspection(space: 1, trusted: true, apps: ["Finder"]))
        controller.close()
        let closed = reads
        live.status = inspectorStatus(autoAvailable: false, inputObservation: "unavailable")
        for _ in 0..<3 { controller.statusChanged() }
        XCTAssertEqual(reads - closed, 0, "closed")
        XCTAssertEqual(completions.count, 1)
        controller.showWindow(nil)
        XCTAssertEqual(controller.surface().reason, "Input observation is unavailable.")
        XCTAssertFalse(controller.surface().fixHidden)
        XCTAssertEqual(completions.count, 2, "showing again reads the list at once")
        let shown = reads
        controller.statusChanged()
        XCTAssertEqual(reads - shown, 1, "shown: one cheap status read")
    }

    /// Ordered out without closing (as when LazySpace is hidden), a status change reads nothing; shown again, the 1 s check catches up.
    func testAHiddenListCatchesUpOnTheTimer() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        completions[0](inspection(space: 1, trusted: true, apps: ["Finder"]))
        controller.window?.orderOut(nil)
        let hidden = reads
        live.status = inspectorStatus(autoAvailable: false, inputObservation: "unavailable")
        controller.statusChanged()
        controller.testingTimerFired()
        XCTAssertEqual(reads - hidden, 0)
        controller.window?.orderFront(nil)
        controller.testingTimerFired()
        XCTAssertEqual(controller.surface().reason, "Input observation is unavailable.")
        XCTAssertEqual(completions.count, 1, "the same Space and permission: the list is not read again")
    }

    /// A result the list no longer wants (a newer read started, or the list closed) is dropped before status is read.
    func testALateResultReadsNoStatus() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        controller.refreshTargets()
        var before = reads
        completions[0](inspection(space: 1, trusted: true, apps: ["Old"]))
        XCTAssertEqual(reads - before, 0, "superseded")
        XCTAssertTrue(controller.visibleRows().isEmpty)
        controller.close()
        before = reads
        completions[1](inspection(space: 1, trusted: true, apps: ["Closed"]))
        XCTAssertEqual(reads - before, 0, "closed")
        XCTAssertEqual(completions.count, 2)
    }

    /// The result that is shown reads status once.
    func testAShownResultReadsStatusOnce() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        let before = reads
        completions[0](inspection(space: 1, trusted: true, apps: ["Current"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["Current"])
        XCTAssertEqual(reads - before, 1)
    }

    /// Ordered out while its read is pending, the list drops that read: its late result reads no status and asks for nothing, though
    /// the Space changed meanwhile. Shown again, it reads once; a list already read is not read again for the same Space and permission.
    func testHidingDropsAPendingReadAndShowingStartsItOnce() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        XCTAssertEqual(completions.count, 1)
        controller.window?.orderOut(nil)
        live.spaceID = 2
        let hidden = reads
        completions[0](inspection(space: 1, trusted: true, apps: ["Late"]))
        controller.statusChanged()
        controller.testingTimerFired()
        XCTAssertEqual(reads - hidden, 0, "hidden: no status read")
        XCTAssertEqual(completions.count, 1, "hidden: nothing read again")
        XCTAssertTrue(controller.visibleRows().isEmpty)
        controller.window?.orderFront(nil)
        XCTAssertEqual(completions.count, 2, "shown again: the dropped read starts")
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 2, "once")
        guard completions.count == 2 else { return }
        completions[1](inspection(space: 2, trusted: true, apps: ["Current"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["Current"])
        controller.window?.orderOut(nil)
        controller.window?.orderFront(nil)
        controller.testingTimerFired()
        XCTAssertEqual(completions.count, 2, "already read: not read again")
    }

    /// Another window over the list does not hide it: the pending read is shown.
    func testACoveredListKeepsItsRead() {
        let controller = controller()
        defer { controller.close() }
        controller.showWindow(nil)
        guard let window = controller.window else { return XCTFail("no window") }
        let cover = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        TestWindows.conceal(cover)
        cover.order(.above, relativeTo: window.windowNumber)
        defer { cover.orderOut(nil) }
        completions[0](inspection(space: 1, trusted: true, apps: ["Current"]))
        XCTAssertEqual(controller.visibleRows().map(\.app), ["Current"])
        XCTAssertEqual(completions.count, 1)
    }
}

/// Reads the window list asks for wait on the operations queue; only the latest one still wanted takes a snapshot.
final class WindowListQueuedReadTests: XCTestCase {
    private var root: URL!
    private var system: CoordinatorSystem!
    private var coordinator: Coordinator!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        system = CoordinatorSystem()
        coordinator = Coordinator(system: system, store: StateStore(root: root), configURL: root.appendingPathComponent("config.toml"),
                                  takeCensus: system.census, takeOverview: { nil })
    }

    override func tearDownWithError() throws {
        drain()
        try? FileManager.default.removeItem(at: root)
    }

    /// The longest a test waits on a semaphore; the queue lets go by itself after this, so a failure never hangs the run.
    private static let semaphoreLimit: DispatchTimeInterval = .seconds(3)

    /// Holds the operations queue, as a running operation does, until the returned release runs (also at teardown, and after the limit).
    private func hold(file: StaticString = #filePath, line: UInt = #line) -> () -> Void {
        let release = DispatchSemaphore(value: 0)
        let held = DispatchSemaphore(value: 0)
        coordinator.operationsQueue.async { held.signal(); _ = release.wait(timeout: .now() + Self.semaphoreLimit) }
        addTeardownBlock { release.signal() }
        if held.wait(timeout: .now() + Self.semaphoreLimit) == .timedOut { XCTFail("the operations queue was not held", file: file, line: line) }
        return { release.signal() }
    }

    /// Waits for the queue, then for the main-thread callbacks it sent.
    private func drain() {
        let done = expectation(description: "drained")
        coordinator.operationsQueue.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 10)
    }

    private func snapshots(_ body: () -> Void) -> Int {
        drain()
        let before = system.snapshotCount
        body()
        drain()
        return system.snapshotCount - before
    }

    func testOnlyTheLatestQueuedReadTakesASnapshot() {
        let gate = WindowInspectGate()
        var results = 0
        XCTAssertEqual(snapshots {
            let release = hold()
            for _ in 0..<3 { gate.start(); coordinator.inspect(wanted: gate.latestRead()) { _ in results += 1 } }
            release()
        }, 1)
        XCTAssertEqual(results, 1)

        results = 0
        XCTAssertEqual(snapshots {
            let release = hold()
            gate.start(); coordinator.inspect(wanted: gate.latestRead()) { _ in results += 1 }
            gate.close()
            release()
        }, 0, "closed before it ran")
        XCTAssertEqual(results, 0)

        // Without a check (as before), every queued read takes one.
        results = 0
        XCTAssertEqual(snapshots {
            let release = hold()
            for _ in 0..<3 { coordinator.inspect { _ in results += 1 } }
            release()
        }, 3)
        XCTAssertEqual(results, 3)
    }

    /// A read the list stops wanting after its snapshot calls back nothing and reports no status change.
    func testAReadNoLongerWantedAfterItsSnapshotCallsBackNothing() {
        let gate = WindowInspectGate()
        var results = 0, changes = 0
        coordinator.onChange = { changes += 1 }
        XCTAssertEqual(snapshots {
            gate.start(); coordinator.inspect(wanted: gate.latestRead()) { _ in results += 1 }
            coordinator.operationsQueue.sync {}
            gate.close()
        }, 1, "the snapshot was taken")
        XCTAssertEqual(results, 0)
        XCTAssertEqual(changes, 0)

        XCTAssertEqual(snapshots {
            gate.start(); coordinator.inspect(wanted: gate.latestRead()) { _ in results += 1 }
        }, 1)
        XCTAssertEqual(results, 1, "a read still wanted calls back")
        XCTAssertEqual(changes, 1)
    }

    private func listController(gate: WindowInspectGate, live: @escaping () -> WindowInspectLive) -> ReadyWindowController {
        let controller = ReadyWindowController(
            loadInspection: ReadyWindowController.loader(coordinator, gate: gate), readLive: live, markReady: {},
            openGeneralSettings: {}, openInputMonitoringSettings: {}, outline: { _ in }, scrollerStyle: .overlay, inspectGate: gate)
        TestWindows.conceal(controller.window)
        return controller
    }

    /// Repeated refreshes, closing, reopening, and a permission change while the queue is busy.
    func testTheListSkipsReadsItNoLongerWants() {
        var live = WindowInspectLive(spaceID: 7, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inspectorStatus(), firstLaunchDone: true)
        let controller = listController(gate: WindowInspectGate(), live: { live })
        defer { controller.close() }

        XCTAssertEqual(snapshots {
            let release = hold()
            controller.showWindow(nil)
            controller.refreshTargets()
            controller.refreshTargets()
            release()
        }, 1, "three requests, one read")
        XCTAssertEqual(controller.visibleRows().count, 2, "the read that ran is shown")

        XCTAssertEqual(snapshots {
            let release = hold()
            controller.refreshTargets()
            controller.close()
            release()
        }, 0, "closed before it ran")

        XCTAssertEqual(snapshots {
            let release = hold()
            controller.showWindow(nil)
            controller.close()
            controller.showWindow(nil)
            release()
        }, 1, "only the read after reopening")
        XCTAssertEqual(controller.visibleRows().count, 2)

        XCTAssertEqual(snapshots {
            let release = hold()
            controller.refreshTargets()
            system.trusted = false
            live.trusted = false
            live.status = inspectorStatus(trusted: false, manualAvailable: false, autoAvailable: false)
            controller.statusChanged()
            release()
        }, 1, "the permission changed while it waited: only the read for the new state")
        XCTAssertEqual(controller.surface().emptyMessage, ReadyWindowController.windowsUnavailableText)
    }

    /// A read already taking its snapshot is not interrupted; a newer read runs after it and only its result is shown.
    func testAReadUnderWayFinishesAndTheNewerOneIsShown() {
        let live = WindowInspectLive(spaceID: 7, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inspectorStatus(), firstLaunchDone: true)
        let controller = listController(gate: WindowInspectGate(), live: { live })
        defer { controller.close() }
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var first = true
        system.onSnapshot = { if first { first = false; entered.signal(); _ = release.wait(timeout: .now() + Self.semaphoreLimit) } }
        addTeardownBlock { [system] in release.signal(); system?.onSnapshot = nil }
        XCTAssertEqual(snapshots {
            controller.showWindow(nil)
            defer { release.signal() }
            guard entered.wait(timeout: .now() + Self.semaphoreLimit) == .success else { return XCTFail("the first read did not start") }
            system.frames[WindowID(3)] = CGRect(x: 0, y: 0, width: 400, height: 400)
            controller.refreshTargets()
        }, 2)
        XCTAssertEqual(controller.visibleRows().count, 3, "the newer read is shown")
    }

    /// Ordered out while its read waits on the queue: that read takes no snapshot. Shown again, one read runs and is shown.
    func testHidingSkipsAQueuedReadAndShowingRunsOne() {
        let live = WindowInspectLive(spaceID: 7, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inspectorStatus(), firstLaunchDone: true)
        let controller = listController(gate: WindowInspectGate(), live: { live })
        defer { controller.close() }
        XCTAssertEqual(snapshots {
            let release = hold()
            controller.showWindow(nil)
            controller.window?.orderOut(nil)
            release()
        }, 0, "hidden before it ran")
        XCTAssertTrue(controller.visibleRows().isEmpty)
        XCTAssertEqual(snapshots { controller.window?.orderFront(nil) }, 1)
        XCTAssertEqual(controller.visibleRows().count, 2)
    }

    /// In the app, each read that ran also reports a status change (`Coordinator.inspect`), which reads status while the list is shown.
    func testStatusReadsWithTheCoordinatorsChangeReport() {
        var reads = 0
        let live = WindowInspectLive(spaceID: 7, trusted: true, spaceObservationAvailable: true, waiting: [],
                                     status: inspectorStatus(), firstLaunchDone: true)
        let controller = listController(gate: WindowInspectGate(), live: { reads += 1; return live })
        defer { controller.close() }
        coordinator.onChange = { [weak controller] in controller?.statusChanged() }
        controller.showWindow(nil)
        drain()
        XCTAssertEqual(controller.visibleRows().count, 2)
        var before = reads
        controller.refreshTargets()
        drain()
        XCTAssertEqual(reads - before, 1 + 1 + 1, "start, the shown result, the change report")

        before = reads
        let release = hold()
        controller.refreshTargets()
        controller.close()
        release()
        drain()
        XCTAssertEqual(reads - before, 1, "only the start: the closed read took no snapshot and reported nothing")
    }
}
