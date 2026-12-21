import CoreGraphics
import Foundation

/// Decides what the pass-through tap does for posted hotkeys (macOS "Switch to Desktop N" and "Move left/right a Space"; `SpaceControl.sendHotkey`).
/// Both the tap callback and the operations queue touch it, so it is lock-protected.
///
/// Keys WindowServer consumes as hotkeys never reach an annotated-session tap; keys it does not consume (pass-through) do.
/// - Tag (`eventSourceUserData`): bits 48-63 are `marker` (an attempt tag; `SpaceControl.isSynthetic` accepts it and InputMonitor does not count it as user input),
///   bits 16-47 the owner (process pid, all 32 bits), and the low 16 bits a process-wide attempt number (cycling 2...0xFFFF).
///   It never collides with stepping's older tag (`syntheticTag`, bits 48-63 zero).
/// - Owner: LazySpace and lzprobe (different pids) running together never swallow or count each other's attempts. The pid is not truncated,
///   so owners cannot collide. SpaceControls in one process share attempt numbers, so a tag is not reused until the counter wraps.
///   After a wrap (65534 attempts), an extremely late old event with the same number and key could be mistaken for evidence of the current attempt.
///   Swallowing depends only on the owner, so nothing leaks. Events seconds late after 65534 switches are not expected, but this is not a guarantee.
/// - Swallowing: every event with this owner's attempt tag, of any type, is swallowed, even after the attempt ends (for as long as the tap exists),
///   so late events never leak. Other events (user input, stepping's own `syntheticTag`, other owners' attempts) pass through.
/// - Evidence: only the main keyDown of the attempt in progress counts. Modifier flagsChanged appear even when registered, so they do not count. Ended attempts' events do not count.
/// - Damaged attempt: if the system disables the tap during an attempt, that attempt stays damaged (swallowing may have had a gap).
public final class PassThroughFilter {
    public struct Attempt: Hashable {
        public let tag: Int64
        public let mainKey: UInt16
        public init(tag: Int64, mainKey: UInt16) { self.tag = tag; self.mainKey = mainKey }
    }

    /// Attempt tag marker (bits 48-63): "LZ".
    public static let marker: Int64 = 0x4C5A
    /// Owner of this tap (process pid).
    public let owner: Int64
    private let lock = NSLock()
    private let now: () -> Date
    private var active: Attempt?
    private var mainKeyDown = false
    private var compromised = false
    private var lastActivity: Date?

    private static let counterLock = NSLock()
    private static var counter: Int64 = 1

    /// Process-wide attempt number (cycling 2...0xFFFF); SpaceControls in one process never overlap.
    public static func nextAttempt() -> Int64 {
        counterLock.lock(); defer { counterLock.unlock() }
        counter = counter >= 0xFFFF ? 2 : counter + 1
        return counter
    }

    public init(owner: Int64 = Int64(ProcessInfo.processInfo.processIdentifier), now: @escaping () -> Date = Date.init) {
        self.owner = owner & 0xFFFF_FFFF
        self.now = now
    }

    /// This owner's attempt tag (attempt numbers 2...0xFFFF).
    public func tag(attempt: Int64) -> Int64 {
        (Self.marker << 48) | (owner << 16) | (attempt & 0xFFFF)
    }

    /// Whether this is this owner's attempt tag.
    public func owns(_ userData: Int64) -> Bool {
        (userData >> 48) & 0xFFFF == Self.marker && (userData >> 16) & 0xFFFF_FFFF == owner && userData & 0xFFFF >= 2
    }

    /// Starts an attempt; evidence and damage from the previous one do not carry over.
    public func begin(_ attempt: Attempt) {
        lock.lock(); active = attempt; mainKeyDown = false; compromised = false; lock.unlock()
    }

    /// Ends an attempt. Its events are still swallowed but no longer count as evidence.
    public func retire(_ attempt: Attempt) {
        lock.lock(); if active == attempt { active = nil; mainKeyDown = false; compromised = false }; lock.unlock()
    }

    /// Called from the tap callback; true to swallow.
    public func intercept(type: CGEventType, userData: Int64, keyCode: Int64) -> Bool {
        guard owns(userData) else { return false }
        lock.lock(); defer { lock.unlock() }
        lastActivity = now()
        if let active, active.tag == userData, !compromised, type == .keyDown, keyCode == Int64(active.mainKey) { mainKeyDown = true }
        return true
    }

    /// The system disabled the tap (timeout or user input). An attempt in progress is damaged.
    public func noteTapDisabled() {
        lock.lock(); if active != nil { compromised = true }; lock.unlock()
    }

    /// The tier-0 attempt's events were posted.
    public func notePosted() {
        lock.lock(); lastActivity = now(); lock.unlock()
    }

    /// The main keyDown of the attempt in progress reached the tap (WindowServer did not consume it as a hotkey).
    public func mainKeyDownObserved(_ attempt: Attempt) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active == attempt && mainKeyDown
    }

    public func isCompromised(_ attempt: Attempt) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active == attempt && compromised
    }

    /// Last post or attempt-event arrival (for the wait before finishing).
    public var lastActivityAt: Date? { lock.lock(); defer { lock.unlock() }; return lastActivity }
}

public enum PassThroughTapState: Equatable { case idle, starting, ready, failed }

/// The pass-through tap. One per SpaceControl (`SpaceControl.passThroughTap`, works without `direct`), created on demand while access is granted.
public protocol PassThroughTap: AnyObject {
    var filter: PassThroughFilter { get }
    var state: PassThroughTapState { get }
    /// Starts creating it (only from `idle` or `failed`; safe to call repeatedly). `state` becomes `ready` when done.
    func start()
    func stop()
    /// Whether the tap is enabled (not disabled by WindowServer).
    var isEnabled: Bool { get }
}

/// Each start owns a dedicated thread. A stopped thread cannot publish or re-enable
/// a tap, even if a new operation has already started a replacement.
public final class SystemPassThroughTap: PassThroughTap {
    public let filter = PassThroughFilter()
    private let lock = NSLock()
    private let permitted: () -> Bool
    private var current: PassThroughTapState = .idle
    private var worker: Thread?
    private var port: CFMachPort?
    private var loop: CFRunLoop?

    public init(permitted: @escaping () -> Bool = AXTrust.isTrusted) {
        self.permitted = permitted
    }

    public var state: PassThroughTapState { lock.lock(); defer { lock.unlock() }; return current }

    public var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        guard current == .ready, let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    public func start() {
        lock.lock()
        guard current == .idle || current == .failed else { lock.unlock(); return }
        let thread = Thread { [self] in run() }
        thread.name = "LazySpace.PassThroughTap"
        current = .starting
        worker = thread
        lock.unlock()
        thread.start()
    }

    public func stop() {
        lock.lock()
        let oldPort = port
        let oldLoop = loop
        worker = nil
        current = .idle
        port = nil
        loop = nil
        filter.noteTapDisabled()
        lock.unlock()
        if let oldPort { CFMachPortInvalidate(oldPort) }
        if let oldLoop { CFRunLoopStop(oldLoop) }
    }

    private func run() {
        defer {
            lock.lock()
            if worker === Thread.current {
                worker = nil
                port = nil
                loop = nil
                current = .failed
            }
            lock.unlock()
        }
        guard permitted() else { return }
        lock.lock()
        let active = worker === Thread.current
        lock.unlock()
        guard active else { return }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        // The thread retains self until its callback source has been invalidated.
        guard let created = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<SystemPassThroughTap>.fromOpaque(info).takeUnretainedValue()
            return owner.intercept(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        defer { CFMachPortInvalidate(created) }
        guard permitted(), let source = CFMachPortCreateRunLoopSource(nil, created, 0) else { return }
        let runLoop = CFRunLoopGetCurrent()
        lock.lock()
        guard worker === Thread.current else { lock.unlock(); return }
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        loop = runLoop
        port = created
        current = .ready
        lock.unlock()
        CFRunLoopRun()
    }

    private func intercept(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        let canRestore = disabled && permitted()
        lock.lock(); defer { lock.unlock() }
        guard worker === Thread.current, let port else { return false }
        if disabled {
            filter.noteTapDisabled()
            if canRestore { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let tag = event.getIntegerValueField(.eventSourceUserData)
        guard filter.owns(tag) else { return false }
        return filter.intercept(type: type, userData: tag, keyCode: event.getIntegerValueField(.keyboardEventKeycode))
    }
}
