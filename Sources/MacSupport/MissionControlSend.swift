import AppKit

/// The visible, user-initiated send on macOS 27.3. Never invoked by automatic placement.
struct MissionControlSend {
    struct Thumbnails: Equatable {
        var window: CGRect
        var desktop: CGRect
    }

    var screen: () -> CGRect?
    var buttonsUp: () -> Bool
    var isOpen: () -> Bool?
    var toggle: () -> Bool
    var owns: (CGWindowID, pid_t) -> Bool
    var read: (CGWindowID, UInt64, Int, [SpaceObserver.Space]) -> Thumbnails?

    static let system = MissionControlSend(
        screen: {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success, count == 1 else { return nil }
            return CGDisplayBounds(CGMainDisplayID())
        },
        buttonsUp: {
            [CGMouseButton.left, .right, .center].allSatisfy { !CGEventSource.buttonState(.combinedSessionState, button: $0) }
        },
        isOpen: { displays().map { !$0.isEmpty } },
        toggle: { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app")) },
        owns: { WindowList.record($0)?.pid == $1 },
        read: thumbnails)

    private static func displays() -> [AXElement]? {
        guard let manager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first else { return nil }
        let app = AXElement.application(pid: manager.processIdentifier)
        app.setMessagingTimeout(0.2)
        guard let children = try? app.children().get() else { return nil }
        return children.filter { $0.string(kAXIdentifierAttribute) == "mc.display" }
    }

    private static func thumbnails(_ wid: CGWindowID, source: UInt64, index: Int, order: [SpaceObserver.Space]) -> Thumbnails? {
        guard let displays = displays(), displays.count == 1,
              let children = try? displays[0].children().get() else { return nil }
        // WindowManager owns the buttons. Its wid attribute identifies the original window,
        // unlike AXWindow or the title (which may be empty, duplicated or changing).
        let windows = children.filter { $0.string(kAXIdentifierAttribute)?.hasSuffix(".space.\(source)") == true }
        let matches = windows.filter { child in
            guard child.string(kAXRoleAttribute) == kAXButtonRole,
                  let value = try? child.copyAttribute("wid").get() as? NSNumber else { return false }
            return value == NSNumber(value: wid)
        }
        guard matches.count == 1, let window = try? matches[0].frame().get(),
              let bar = children.first(where: { $0.string(kAXIdentifierAttribute) == "mc.spaces" }),
              let list = try? bar.children().get().first(where: { $0.string(kAXIdentifierAttribute) == "mc.spaces.list" }),
              let buttons = try? list.children().get(), buttons.count == order.count, buttons.indices.contains(index),
              buttons[index].string(kAXRoleAttribute) == kAXButtonRole,
              let title = buttons[index].string(kAXTitleAttribute),
              let desktop = try? buttons[index].frame().get() else { return nil }
        // Require the ordered slot and the displayed desktop number to agree. Full-screen
        // Spaces have slots but don't consume numbers. Never match 1 by a suffix of 11.
        let number = order[...index].filter { $0.type == 0 }.count
        guard title.filter(\.isNumber) == String(number) else { return nil }
        // On 27.3 the global AX hit test also finds thumbnails from hidden Spaces.
        // Hit-test only this source Space, and refuse overlapping or unreadable previews.
        let frames = windows.compactMap { try? $0.frame().get() }
        guard frames.count == windows.count, uniqueGrab(window, in: frames) else { return nil }
        return Thumbnails(window: window, desktop: desktop)
    }

    static func uniqueGrab(_ window: CGRect, in frames: [CGRect]) -> Bool {
        let point = CGPoint(x: window.midX, y: window.midY)
        return frames.filter { $0.contains(point) } == [window]
    }

    enum Outcome { case refused, interrupted, dropped }

    func perform(_ wid: CGWindowID, owner: pid_t, source: UInt64, target: UInt64, spaces: SpaceObserving,
                 allowed: () -> Bool, postingAvailable: () -> Bool, sleep: (TimeInterval) -> Void, cursor: () -> CGPoint,
                 warp: (CGPoint) -> Void, post: (CGEventType, CGPoint) -> Bool) -> Outcome {
        let layout = spaces.managedDisplays()
        guard layout.count == 1, let display = layout.first, display.currentSpace == source,
              display.records.allSatisfy({ $0.type != nil }), Set(display.spaces).count == display.records.count,
              display.records.contains(where: { $0.id == source && $0.type == 0 }),
              let index = display.records.firstIndex(where: { $0.id == target && $0.type == 0 }),
              let bounds = screen(), isOpen() == false else { return .refused }
        func current() -> Bool {
            screen() == bounds && spaces.managedDisplays() == layout && owns(wid, owner)
                && spaces.spaces(for: wid) == [source] && spaces.activeSpace() == source && allowed()
        }
        func snapshot() -> Thumbnails? {
            guard let pair = read(wid, source, index, display.records),
                  pair.window.width > 16, pair.window.height > 16, bounds.contains(pair.window),
                  bounds.contains(pair.desktop), pair.desktop.width >= 90, pair.desktop.height >= 65,
                  pair.desktop.minY > 0, pair.desktop.maxY < bounds.midY, current() else { return nil }
            return pair
        }

        let original = cursor()
        guard buttonsUp(), current(), toggle() else { return .refused }
        var expected = original
        func pointerQuiet() -> Bool {
            let point = cursor()
            return abs(point.x - expected.x) <= 2 && abs(point.y - expected.y) <= 2
        }
        sleep(0.75)
        defer {
            // Only close the overview we opened, and never toggle a closed or unreadable one.
            if isOpen() == true, spaces.activeSpace() == source, pointerQuiet(), allowed(), toggle() { sleep(0.55) }
            if spaces.activeSpace() == source, pointerQuiet(), allowed() { warp(original) }
        }
        for _ in 0..<8 { if isOpen() == true { break }; sleep(0.08) }
        let expand = CGPoint(x: bounds.midX, y: bounds.minY + 4)
        guard isOpen() == true, current(), pointerQuiet(), post(.mouseMoved, expand) else { return .refused }
        expected = expand
        sleep(0.65)
        guard let pair = snapshot() else { return .refused }
        let grab = CGPoint(x: pair.window.midX, y: pair.window.midY)
        guard grab.y > pair.desktop.maxY, pointerQuiet(), post(.mouseMoved, grab) else { return .refused }
        expected = grab
        sleep(0.25)
        guard snapshot() == pair, buttonsUp(), pointerQuiet(), allowed(), post(.leftMouseDown, grab) else { return .refused }
        var held = true
        // A mouse-up over the strip commits a move even after cancellation. Clear the
        // hover at the original preview before releasing. Never drop at the user's cursor.
        defer {
            if held {
                if spaces.activeSpace() == source, isOpen() == true, postingAvailable() {
                    _ = post(.leftMouseDragged, grab)
                    sleep(0.08)
                }
                _ = post(.leftMouseUp, grab)
            }
        }
        sleep(0.12)

        // Enter from below. The lower part of the AX rectangle can be a new full-screen
        // Space drop zone. Aim inside the image and reject any shift before release.
        let drop = CGPoint(x: pair.desktop.midX - 20, y: pair.desktop.minY + 22)
        let approach = CGPoint(x: drop.x, y: pair.desktop.maxY + 34)
        func drag(from start: CGPoint, to end: CGPoint, steps: Int) -> Bool {
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                guard spaces.activeSpace() == source, pointerQuiet(), allowed(), post(.leftMouseDragged, point) else { return false }
                expected = point
                sleep(0.022)
            }
            return true
        }
        guard drag(from: grab, to: approach, steps: 35) else { return .interrupted }
        sleep(0.45)
        guard snapshot()?.desktop == pair.desktop,
              drag(from: approach, to: drop, steps: 8) else { return .interrupted }
        sleep(0.25)
        guard snapshot()?.desktop == pair.desktop, pointerQuiet(), allowed(), post(.leftMouseUp, drop) else { return .interrupted }
        held = false
        sleep(0.55)
        return .dropped
    }
}
