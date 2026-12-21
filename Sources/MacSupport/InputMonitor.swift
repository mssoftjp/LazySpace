import AppKit
import CoreGraphics
import Foundation

/// Observes user input. Counts only; never keeps key codes, characters, or coordinates.
/// Runs a listen-only CGEventTap on its own thread's run loop, independent of the UI thread and the CLI.
public final class InputMonitor {
    public enum Mode: String, Codable {
        case mouseAndKeyboard
        case mouseOnly
        case unavailable
    }

    private let lock = NSLock()
    private var _count: UInt64 = 0
    private var _mouseDown: UInt64 = 0
    /// The press count when the last drag ended, so a press after it can be told apart even if both happen between observations.
    private var _completedDragPresses: UInt64 = 0
    private var _drag: UInt64 = 0
    private var _key: UInt64 = 0
    private var _scroll: UInt64 = 0
    private var _leftMouseDown = false
    private var leftDragInProgress = false
    private var _completedMouseDrags: UInt64 = 0
    /// Where and when the left button was released at the end of the last drag (global coordinates, top-left origin).
    /// An unobserved gap forgets the point: it may have hidden a press or another drag.
    private var _completedDragRelease: (point: CGPoint, at: Date)?
    private var tap: CFMachPort?
    private var thread: Thread?
    /// Signaled when the tap thread leaves its run loop; stop waits for it.
    private var finished: DispatchSemaphore?
    private var runLoop: CFRunLoop?
    private var commandKeys: Set<CommandKey> = []
    /// Presses of LazySpace's own shortcuts. They are not input to automatic arrangement (`count`), but they do end a wait for the shortcut list.
    private var _commandKeyDowns: UInt64 = 0
    private var _onFlags: ((CGEventFlags, UInt64) -> Void)?
    private var _onLeftMouseUp: (() -> Void)?
    private var _mode: Mode = .unavailable
    public var mode: Mode { lock.lock(); defer { lock.unlock() }; return _mode }
    /// Serializes start and stop. Separate from `lock`, which the tap callback uses.
    private let lifecycle = NSLock()

    /// How the monitor reaches macOS for its tap. Tests replace it.
    struct TapControl {
        var isEnabled: (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }
        var enable: (CFMachPort) -> Void = { CGEvent.tapEnable(tap: $0, enable: true) }
        var disable: (CFMachPort) -> Void = { CGEvent.tapEnable(tap: $0, enable: false) }
        var leftButtonDown: () -> Bool = { CGEventSource.buttonState(.combinedSessionState, button: .left) }
        var tapList: () -> [CGEventTapInformation]? = InputMonitor.readTapList
    }
    var tapControl = TapControl()

    /// Passed to the tap callback. Holds the monitor weakly, so it never dangles if the monitor is freed first.
    private final class TapContext {
        weak var monitor: InputMonitor?
        init(_ monitor: InputMonitor) { self.monitor = monitor }
    }

    /// Modifier changes. Not counted as input; used to show the key list.
    /// Called on main with the new modifiers and `guideInputCount` read with them, so later input can be told apart from it.
    public var onFlagsChanged: ((CGEventFlags, UInt64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onFlags }
        set { lock.lock(); _onFlags = newValue; lock.unlock() }
    }

    /// The user released the left button. Called on the tap thread; never for synthetic input.
    public var onLeftMouseUp: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onLeftMouseUp }
        set { lock.lock(); _onLeftMouseUp = newValue; lock.unlock() }
    }

    /// A shortcut registered as a command to this app. Pressing it does not count as user input.
    public struct CommandKey: Hashable {
        public let keyCode: Int64
        public let flags: UInt64
        static let modifierMask: UInt64 = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskControl.rawValue | CGEventFlags.maskShift.rawValue

        /// From Carbon modifiers (cmdKey / shiftKey / optionKey / controlKey).
        public init(keyCode: UInt32, carbonModifiers: UInt32) {
            var f: UInt64 = 0
            if carbonModifiers & 0x0100 != 0 { f |= CGEventFlags.maskCommand.rawValue }
            if carbonModifiers & 0x0200 != 0 { f |= CGEventFlags.maskShift.rawValue }
            if carbonModifiers & 0x0800 != 0 { f |= CGEventFlags.maskAlternate.rawValue }
            if carbonModifiers & 0x1000 != 0 { f |= CGEventFlags.maskControl.rawValue }
            self.keyCode = Int64(keyCode)
            flags = f
        }

        /// From a keyDown seen by the tap. Incidental flags such as Caps Lock, fn, and the keypad are ignored.
        public init(event: CGEvent) {
            keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            flags = event.flags.rawValue & CommandKey.modifierMask
        }

        /// For comparison; drops Fn / NumericPad and anything else outside `modifierMask`.
        fileprivate init(keyCode: Int64, modifierFlags: UInt64) {
            self.keyCode = keyCode
            flags = modifierFlags & CommandKey.modifierMask
        }
    }

    private let access: WindowAccess?
    private var acceptsInput: Bool { access?.acceptsInput ?? true }

    public init(access: WindowAccess? = nil) { self.access = access }

    public var count: UInt64 { lock.lock(); defer { lock.unlock() }; return _count }
    /// `count` plus presses of LazySpace's own shortcuts: any key, click, drag, or scroll, and any unobserved gap, advances it.
    public var guideInputCount: UInt64 { lock.lock(); defer { lock.unlock() }; return _count &+ _commandKeyDowns }
    public var leftMouseDown: Bool { lock.lock(); defer { lock.unlock() }; return _leftMouseDown }
    /// Lets a drag that started and ended between observations be picked up once afterward.
    public var completedMouseDrags: UInt64 { lock.lock(); defer { lock.unlock() }; return _completedMouseDrags }
    /// Mouse-down count when the last drag ended; less than the current count once anything was pressed after it.
    public var completedDragPresses: UInt64 { lock.lock(); defer { lock.unlock() }; return _completedDragPresses }
    /// The last completed drag: its count, the press count when it ended, and where and when the button was released, read together.
    public var completedDrag: (count: UInt64, presses: UInt64, release: CGPoint?, releasedAt: Date?) {
        lock.lock(); defer { lock.unlock() }
        return (_completedMouseDrags, _completedDragPresses, _completedDragRelease?.point, _completedDragRelease?.at)
    }
    public var breakdown: (mouseDown: UInt64, drag: UInt64, key: UInt64, scroll: UInt64) {
        lock.lock(); defer { lock.unlock() }
        return (_mouseDown, _drag, _key, _scroll)
    }

    /// Replaces the registered shortcuts (on every settings change and mode switch).
    public func setCommandKeys(_ keys: Set<CommandKey>) {
        lock.lock(); commandKeys = keys; lock.unlock()
    }

    /// Whether this is a registered command key. The synthetic tag cannot stop Carbon hotkey reentry, so check this before posting.
    /// `CommandKey` ignores Fn and NumericPad.
    public func matchesCommand(keyCode: Int64, flags: CGEventFlags) -> Bool {
        let key = CommandKey(keyCode: keyCode, modifierFlags: flags.rawValue)
        lock.lock(); defer { lock.unlock() }
        return commandKeys.contains(key)
    }

    func record(_ type: CGEventType, event: CGEvent) {
        guard acceptsInput else { return }
        // Input this app synthesized (Space switches and moves) is not user input.
        if SpaceControl.isSynthetic(event.getIntegerValueField(.eventSourceUserData)) { return }
        if type == .flagsChanged {
            lock.lock()
            let callback = _onFlags
            let count = _count &+ _commandKeyDowns
            lock.unlock()
            if let callback {
                let flags = event.flags
                DispatchQueue.main.async { [weak self] in
                    guard self?.acceptsInput == true else { return }
                    callback(flags, count)
                }
            }
            return
        }
        lock.lock()
        if type == .keyDown, commandKeys.contains(CommandKey(event: event)) { _commandKeyDowns &+= 1; lock.unlock(); return }
        let released = type == .leftMouseUp ? _onLeftMouseUp : nil
        _count += 1
        switch type {
        case .leftMouseDown:
            _leftMouseDown = true
            leftDragInProgress = false
            _mouseDown += 1
        case .rightMouseDown, .otherMouseDown: _mouseDown += 1
        case .leftMouseUp:
            _leftMouseDown = false
            if leftDragInProgress { _completedMouseDrags &+= 1; _completedDragPresses = _mouseDown; _completedDragRelease = (event.location, Date()) }
            leftDragInProgress = false
        case .leftMouseDragged:
            leftDragInProgress = true
            _drag += 1
        case .rightMouseDragged, .otherMouseDragged: _drag += 1
        case .keyDown: _key += 1
        case .scrollWheel: _scroll += 1
        default: break
        }
        lock.unlock()
        if let released, acceptsInput { released() }
    }

    /// Starts. If a tap including key input cannot be created, retries with the mouse only. Keys count as observed only once macOS
    /// reports them in the tap's effective mask (`keysDelivered`); until then, and when it does not, the mode is `mouseOnly`.
    public func start() -> Mode {
        lifecycle.lock(); defer { lifecycle.unlock() }
        guard acceptsInput else { return .unavailable }
        if currentTap() != nil { return mode }
        let fullMask: CGEventMask = mask([.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .keyDown, .flagsChanged, .scrollWheel])
        let mouse: CGEventMask = mask([.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel])
        // The callback gets the context, retained until the tap thread leaves its run loop.
        let info = Unmanaged.passRetained(TapContext(self)).toOpaque()
        let created: CFMachPort
        let full: Bool
        if let t = createTap(fullMask, info: info) { created = t; full = true }
        else if let t = createTap(mouse, info: info) { created = t; full = false }
        else {
            Unmanaged<TapContext>.fromOpaque(info).release()
            lock.lock(); _mode = .unavailable; lock.unlock()
            return .unavailable
        }
        let ready = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            let source = CFMachPortCreateRunLoopSource(nil, created, 0)
            let rl = CFRunLoopGetCurrent()
            if let self { self.lock.lock(); self.runLoop = rl; self.lock.unlock() }
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: self?.acceptsInput == true)
            ready.signal()
            CFRunLoopRun()
            // The run loop has exited, so no more callbacks for this tap.
            Unmanaged<TapContext>.fromOpaque(info).release()
            done.signal()
        }
        t.name = "LazySpace.InputMonitor"
        lock.lock(); tap = created; thread = t; finished = done; _mode = .mouseOnly; lock.unlock()
        t.start()
        _ = ready.wait(timeout: .now() + 2)
        guard full, Self.keysDelivered(in: tapControl.tapList(), pid: getpid()) else { return .mouseOnly }
        lock.lock(); defer { lock.unlock() }
        if tap === created { _mode = .mouseAndKeyboard }
        return _mode
    }

    /// Replaces the running tap with a new one, for when macOS may deliver keys now. The moment without a tap counts as input.
    /// It drops a drag in progress, so the coordinator replaces only while no mouse button is held.
    @discardableResult
    public func replace() -> Mode {
        stop()
        let started = start()
        noteObservationGap(sampling: tapControl.leftButtonDown)
        return started
    }

    /// Whether macOS delivers keys to this process's listen-only session tap, from the tap list. The pass-through tap is active and on the
    /// annotated-session point, so it never matches. Only exactly one matching record that includes keyDown counts; an unreadable list,
    /// no match, or several matches count as no keys.
    static func keysDelivered(in taps: [CGEventTapInformation]?, pid: pid_t) -> Bool {
        let ours = (taps ?? []).filter { $0.tappingProcess == pid && $0.options == .listenOnly && $0.tapPoint == .cgSessionEventTap }
        guard ours.count == 1 else { return false }
        return ours[0].eventsOfInterest & (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)) != 0
    }

    /// Every event tap in the session with its effective mask; nil when macOS does not answer.
    static func readTapList() -> [CGEventTapInformation]? {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success else { return nil }
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 4)
        var filled: UInt32 = 0
        guard CGGetEventTapList(UInt32(list.count), &list, &filled) == .success else { return nil }
        return Array(list.prefix(Int(filled)))
    }

    /// Re-enables the tap if it stayed disabled (the disable notice never reached the callback). If that fails, stops and reports unobservable.
    /// Returns whether input is observable. Does nothing if no tap was created.
    @discardableResult
    public func reviveIfDisabled() -> Bool {
        guard acceptsInput else { return false }
        guard let tap = currentTap() else { return mode != .unavailable }
        if tapControl.isEnabled(tap) { return true }
        if recoverDisabled(tap) { return true }
        // Replaced meanwhile: the new tap is not this one's failure.
        guard currentTap() === tap else { return mode != .unavailable }
        stop()
        return false
    }

    /// Brings a disabled tap back. Under the lock that recording takes, and only while `tap` is still the current tap and still disabled,
    /// the unobserved gap counts as input and the left button is matched to its state now; the tap is enabled only after that. So a release
    /// delivered once the tap is enabled is never overwritten by this sample, a recovery the other path already finished changes nothing,
    /// and two recoveries at once count twice at most. Returns whether the tap is enabled afterward; false for a tap that is no longer current.
    func recoverDisabled(_ tap: CFMachPort) -> Bool {
        lock.lock()
        guard self.tap === tap, acceptsInput else { lock.unlock(); return false }
        if tapControl.isEnabled(tap) { lock.unlock(); return true }
        _count += 1
        _leftMouseDown = tapControl.leftButtonDown()
        leftDragInProgress = false
        _completedDragRelease = nil
        lock.unlock()
        guard acceptsInput else { return false }
        tapControl.enable(tap)
        return tapControl.isEnabled(tap)
    }

    /// The tap callback's work: a disable notice recovers the tap; anything else is recorded.
    func handleTapEvent(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = currentTap() { _ = recoverDisabled(tap) }
        } else {
            record(type, event: event)
        }
    }

    func installForTesting(_ tap: CFMachPort, mode: Mode) {
        lock.lock(); self.tap = tap; _mode = mode; lock.unlock()
    }

    /// Input during the unobserved gap is unknown: count it as input, match the left button to its current state, and drop any drag in progress.
    /// The button is sampled under the recording lock, so a release recorded after the sample is never overwritten by it.
    func noteObservationGap(sampling leftButtonDown: () -> Bool) {
        guard acceptsInput else { return }
        lock.lock()
        _count += 1
        _leftMouseDown = leftButtonDown()
        leftDragInProgress = false
        _completedDragRelease = nil
        lock.unlock()
    }

    /// Stops: disables the tap, stops the run loop, and waits for the thread to exit.
    /// The callback holds the monitor only weakly through the context, so even if the wait times out it never touches a freed monitor.
    public func stop() {
        lifecycle.lock(); defer { lifecycle.unlock() }
        lock.lock()
        let oldTap = tap
        let oldLoop = runLoop
        let oldDone = finished
        let oldThread = thread
        tap = nil
        runLoop = nil
        finished = nil
        thread = nil
        _mode = .unavailable
        // A release while stopped is invisible, so do not leave the button marked as down.
        _leftMouseDown = false
        leftDragInProgress = false
        lock.unlock()
        if let oldTap {
            tapControl.disable(oldTap)
            CFMachPortInvalidate(oldTap)
        }
        if let oldLoop { CFRunLoopStop(oldLoop) }
        if let oldDone, Thread.current !== oldThread { _ = oldDone.wait(timeout: .now() + 2) }
    }

    deinit { stop() }

    private func currentTap() -> CFMachPort? {
        lock.lock(); defer { lock.unlock() }
        return tap
    }

    private func mask(_ types: [CGEventType]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }

    private func createTap(_ eventMask: CGEventMask, info: UnsafeMutableRawPointer) -> CFMachPort? {
        CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { _, type, event, info in
                guard let info,
                      let monitor = Unmanaged<TapContext>.fromOpaque(info).takeUnretainedValue().monitor
                else { return Unmanaged.passUnretained(event) }
                monitor.handleTapEvent(type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: info)
    }
}
