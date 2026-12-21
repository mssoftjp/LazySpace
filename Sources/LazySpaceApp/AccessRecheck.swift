import Foundation
import MacSupport

/// A reset can leave every in-process preflight positive without sending a notification.
/// Use a fresh copy of this executable, before it starts AppKit or reads any user state.
struct AccessRecheck {
    static let argument = "--check-window-access"
    private enum Answer: Int32 { case all = 40, limited, none }

    static func exitCode(for scope: AXTrust.Scope) -> Int32 {
        switch scope {
        case .all: Answer.all.rawValue
        case .limited: Answer.limited.rawValue
        case .none: Answer.none.rawValue
        }
    }

    /// Called only on a utility queue. No prompt, window inspection or credentials.
    static func read() -> AXTrust.Scope? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let child = Process()
        child.executableURL = executable
        child.arguments = [argument]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        do { try child.run() } catch { return nil }
        guard done.wait(timeout: .now() + 2) == .success else {
            if child.isRunning { child.terminate() }
            return nil
        }
        guard child.terminationReason == .exit, let answer = Answer(rawValue: child.terminationStatus) else { return nil }
        switch answer {
        case .all: return .all
        case .limited: return .limited
        case .none: return AXTrust.Scope.none
        }
    }

    // Only the operations queue touches scheduling and retry state.
    private var running = false
    private var next: TimeInterval = 0
    private var retrying = false

    mutating func begin(now: TimeInterval, urgent: Bool, observing: Bool = true) -> Bool {
        if urgent { next = 0 }
        // A stopped app only follows up notifications and failed checks, never the timer.
        guard !running, now >= next, observing || next == 0 else { return false }
        running = true
        next = now + 10
        return true
    }

    mutating func finish(_ answer: AXTrust.Scope?) -> AXTrust.Scope? {
        running = false
        if let answer {
            retrying = false
            return answer
        }
        // A failed launch is not a denial. Retry once on the next tick, then fail closed.
        if retrying {
            retrying = false
            return AXTrust.Scope.none
        }
        retrying = true
        next = 0
        return nil
    }
}
