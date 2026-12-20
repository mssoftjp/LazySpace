import Foundation
import LayoutCore
import Operations

/// Accepts a window-list read by the Space and permission generation it belongs to.
struct WindowInspectContext: Equatable {
    var spaceID: UInt64?
    var trusted: Bool
    var spaceObservationAvailable: Bool
}

enum WindowInspectFreshness {
    enum Decision: Equatable {
        /// Matches the current Space and permission: show it as the current list.
        case accept
        /// A newer read exists: drop this one.
        case ignore
        /// Does not match: clear the rows and read again for the current state.
        case rerequest
        /// Still does not match in the same state: stop retrying while the Space is unknown.
        case hold
    }

    /// `stableRetries`: retries already made while the requested and current states agree but the snapshot differs.
    static func decide(
        requestedGeneration: UInt64,
        latestGeneration: UInt64,
        requested: WindowInspectContext,
        snapshot: WindowInspectContext,
        current: WindowInspectContext,
        stableRetries: Int
    ) -> Decision {
        guard requestedGeneration == latestGeneration else { return .ignore }
        if requested != current { return .rerequest }
        if snapshot == current { return .accept }
        if stableRetries >= 1 { return .hold }
        return .rerequest
    }
}

/// Whether a window-list read queued on the operations queue is still the one the list wants. Set on the main thread, asked on the queue.
final class WindowInspectGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0

    /// A read starts: the ones started before it are no longer wanted.
    func start() { lock.withLock { latest &+= 1 } }

    /// The list closed, or was ordered out with a read pending: no read started so far is wanted.
    func close() { lock.withLock { latest &+= 1 } }

    /// The read started last, as a check made right before its snapshot.
    func latestRead() -> () -> Bool {
        let read = lock.withLock { latest }
        return { [self] in lock.withLock { latest == read } }
    }
}

/// What the window list shows of the coordinator's status (`Coordinator.windowListStatus()`). Not an `AppStatus`:
/// it reads no login item, Desktop count, or Dock setting, and cannot reach the CLI.
struct WindowListStatus: Equatable {
    var trusted: Bool
    var spaceObservation: Bool
    var inputObservation: String
    var manualAvailable: Bool
    var autoAvailable: Bool
    var autoReason: String
    var autoUnavailableCause: String?
    var configError: String?
    var lastResult: OperationResult?
    var acceptsCommands: Bool
    var waiting: [WindowID]
}

extension WindowListStatus {
    /// The same values taken from a full status.
    init(_ status: AppStatus) {
        self.init(trusted: status.trusted, spaceObservation: status.spaceObservation, inputObservation: status.inputObservation,
                  manualAvailable: status.manualAvailable, autoAvailable: status.autoAvailable, autoReason: status.autoReason,
                  autoUnavailableCause: status.autoUnavailableCause, configError: status.configError, lastResult: status.lastResult,
                  acceptsCommands: status.acceptsCommands, waiting: status.waiting)
    }
}

struct WindowInspectLive {
    var spaceID: UInt64?
    var trusted: Bool
    var spaceObservationAvailable: Bool
    var waiting: Set<WindowID>
    var status: WindowListStatus
    var firstLaunchDone: Bool

    var context: WindowInspectContext {
        WindowInspectContext(spaceID: spaceID, trusted: trusted, spaceObservationAvailable: spaceObservationAvailable)
    }
}
