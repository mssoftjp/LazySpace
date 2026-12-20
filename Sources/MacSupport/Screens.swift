import AppKit
import Foundation

/// Display geometry in the top-left-origin logical coordinates used by AX and CGWindowList.
public enum Screens {
    public struct Info: Codable, Equatable {
        public var name: String
        public var frame: CGRect
        public var workArea: CGRect
        public var scale: CGFloat
        public var isMain: Bool

        public init(name: String, frame: CGRect, workArea: CGRect, scale: CGFloat, isMain: Bool) {
            self.name = name
            self.frame = frame
            self.workArea = workArea
            self.scale = scale
            self.isMain = isMain
        }
    }

    /// Converts a Cocoa (bottom-left origin) rect to top-left origin.
    public static func topLeft(_ rect: CGRect) -> CGRect {
        topLeft(rect, primaryFrame: NSScreen.screens.first?.frame)
    }

    /// Converts with the menu-bar screen's frame (nil without a screen leaves the rect as it is).
    static func topLeft(_ rect: CGRect, primaryFrame: CGRect?) -> CGRect {
        guard let primaryFrame else { return rect }
        let y = primaryFrame.height - rect.maxY
        return CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
    }

    public static func all() -> [Info] {
        NSScreen.screens.map { s in
            Info(name: s.localizedName, frame: topLeft(s.frame), workArea: topLeft(s.visibleFrame), scale: s.backingScaleFactor, isMain: s == NSScreen.main)
        }
    }

    /// Work area (without menu bar and Dock) of the display with the menu bar; the default when the display is unknown.
    /// Not `NSScreen.main`, which is the screen with the key window.
    public static func primaryWorkArea() -> CGRect { primaryWorkArea(in: NSScreen.screens) }

    /// The same from one read of the screen list.
    static func primaryWorkArea(in screens: [NSScreen]) -> CGRect {
        guard let s = screens.first else { return .zero }
        return topLeft(s.visibleFrame, primaryFrame: s.frame)
    }

    /// Work area of the display matching SkyLight's "Display Identifier" (the CGDisplay UUID string), or the main display.
    /// Coordinates share one top-left origin across displays, so Planner can use them directly.
    public static func workArea(displayUUID: String?) -> CGRect {
        guard let displayUUID, let s = NSScreen.screens.first(where: { uuid(of: $0) == displayUUID }) else { return primaryWorkArea() }
        return topLeft(s.visibleFrame)
    }

    /// Work area of the display with this UUID, or nil (never the main display instead).
    public static func knownWorkArea(displayUUID: String) -> CGRect? {
        guard let s = NSScreen.screens.first(where: { uuid(of: $0) == displayUUID }) else { return nil }
        return topLeft(s.visibleFrame)
    }

    /// Full height of the screen whose frame holds the work area's center (a work area always lies inside its screen), from one read of the
    /// screen list and without SkyLight, so it serves the current Space and a Space on another display alike. 0 when no screen holds it.
    public static func height(containing area: CGRect) -> Double {
        let screens = NSScreen.screens
        let primary = screens.first?.frame
        return height(containing: area, frames: screens.map { topLeft($0.frame, primaryFrame: primary) })
    }

    static func height(containing area: CGRect, frames: [CGRect]) -> Double {
        let center = CGPoint(x: area.midX, y: area.midY)
        return Double(frames.first { $0.contains(center) }?.height ?? 0)
    }

    public static func uuid(of screen: NSScreen) -> String? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(num.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String
    }
}
