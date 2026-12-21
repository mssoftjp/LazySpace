import AppKit
import Copy
import Settings

/// What opens at launch with access, or when access is first granted on a first launch. Settings › General opens apart from
/// this while access is missing.
enum LaunchWindow: Equatable {
    case none, windowList, introduction

    /// The introduction, once, whenever automatic arrangement can start (Pause and a Space's own switch do not stop it);
    /// otherwise the window list on a first launch or while manual arrangement is unavailable, as before. `--ready` always
    /// opens the window list.
    static func decide(trusted: Bool, manualAvailable: Bool, autoAvailable: Bool, firstLaunchDone: Bool,
                       introductionSeen: Bool, readyRequested: Bool) -> LaunchWindow {
        if readyRequested { return .windowList }
        guard trusted else { return .none }
        if !manualAvailable { return .windowList }
        if !introductionSeen, autoAvailable { return .introduction }
        if !firstLaunchDone { return .windowList }
        return .none
    }
}

/// One slide of the introduction: one operation, a picture, a heading, and a sentence or two.
struct IntroductionSlide: Equatable {
    enum Kind: CaseIterable { case arrange, resize, swap, shortcuts, menuBar, checkWindows }
    var kind: Kind
    var heading: String
    var body: String
    /// The modifier keys the shortcut slide names and draws, as symbols ("⌥").
    var modifiers: String? = nil
}

enum IntroductionSlides {
    /// The slides for this configuration, fixed when the introduction opens. The shortcut slide is there only while the
    /// shortcut list is enabled and the app can detect a main shortcut’s held modifiers.
    static func make(config: Config, monitorsModifiers: Bool = true) -> [IntroductionSlide] {
        var arrange = L(.introductionArrangeBody)
        if AccessPane.supportsAppSelection { arrange += Copy.sentenceSeparator + L(.introductionAppAccess) }
        var slides = [
            IntroductionSlide(kind: .arrange, heading: L(.introductionArrangeHeading), body: arrange),
            IntroductionSlide(kind: .resize, heading: L(.introductionResizeHeading), body: L(.introductionResizeBody)),
            IntroductionSlide(kind: .swap, heading: L(.introductionSwapHeading), body: L(.introductionSwapBody)),
        ]
        if monitorsModifiers, config.showShortcutGuide, let modifiers = heldModifiers(config) {
            slides.append(IntroductionSlide(kind: .shortcuts, heading: L(.introductionShortcutsHeading(modifiers)),
                                            body: L(.introductionShortcutsBody(modifiers)), modifiers: modifiers))
        }
        let menuTitle = L(.windowListMenuTitle)
        slides.append(IntroductionSlide(kind: .menuBar, heading: L(.introductionMenuBarHeading), body: L(.introductionMenuBarBody)))
        slides.append(IntroductionSlide(kind: .checkWindows, heading: L(.introductionCheckWindowsHeading(menuTitle)),
                                        body: L(.introductionCheckWindowsBody(menuTitle))))
        return slides
    }

    /// The modifier set most main shortcuts use, as symbols. Holding any set a main shortcut uses opens the list
    /// (`CheatsheetHold`), so this one does. nil when no main shortcut has modifiers.
    static func heldModifiers(_ config: Config) -> String? {
        var counts: [String: Int] = [:]
        for key in config.keys.values where !key.modifiers.isEmpty {
            counts[Config.Key(modifiers: key.modifiers, key: "").display, default: 0] += 1
        }
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }
}

/// Whether the introduction was seen, kept in the app's preferences apart from the saved state's `firstLaunchDone`: the
/// state falls back to empty when it cannot be decoded, so a new field there could wipe the layouts.
enum IntroductionRecord {
    static let seenKey = "IntroductionSeen"

    static func seen(in preferences: UserDefaults) -> Bool { preferences.bool(forKey: seenKey) }

    /// A preview from Settings records the introduction as seen without dismissing first-launch setup.
    static func window(config: Config, monitorsModifiers: Bool, preferences: UserDefaults, reduceMotion: Bool,
                       atLaunch: Bool, markFirstLaunchDone: @escaping () -> Void, onClose: @escaping () -> Void) -> IntroductionWindowController {
        let controller = IntroductionWindowController(slides: IntroductionSlides.make(config: config, monitorsModifiers: monitorsModifiers),
                                                      reduceMotion: reduceMotion) {
            preferences.set(true, forKey: seenKey)
            onClose()
        }
        controller.markFirstLaunchDone = markFirstLaunchDone
        if atLaunch { controller.adoptForLaunch() }
        return controller
    }
}

/// Pages with Back and Next (Done on the last), ← and →, Return, Esc, and ⌘W. One size for every language and slide. Closing
/// it opens nothing else.
final class IntroductionWindowController: NSWindowController, NSWindowDelegate {
    static let contentSize = NSSize(width: 480, height: 404)
    static let stepInterval: TimeInterval = 1.6

    let slides: [IntroductionSlide]
    private(set) var page = 0
    let contentView = IntroductionContentView()
    let picture = IntroductionPicture()
    let backButton = NSButton(title: "", target: nil, action: nil)
    let nextButton = NSButton(title: "", target: nil, action: nil)
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let bodyText = NSTextField(wrappingLabelWithString: "")
    private let reduceMotion: Bool
    private let onClose: () -> Void
    fileprivate var markFirstLaunchDone: (() -> Void)?
    private var completesFirstLaunch = false

    /// Permission can arrive while the Settings preview is still open.
    func adoptForLaunch() { completesFirstLaunch = true }
    private var timer: Timer?

    var headingText: String { heading.stringValue }

    init(slides: [IntroductionSlide], reduceMotion: Bool, onClose: @escaping () -> Void) {
        self.slides = slides
        self.reduceMotion = reduceMotion
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = L(.introductionWindowTitle)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        contentView.controller = self
        window.contentView = contentView
        build()
        show(page: 0)
        window.initialFirstResponder = contentView
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        bodyText.font = .systemFont(ofSize: 13)
        bodyText.textColor = .secondaryLabelColor
        for label in [heading, bodyText] {
            label.maximumNumberOfLines = 0
            label.isSelectable = false
        }
        picture.setAccessibilityElement(false)
        backButton.title = L(.introductionBack)
        backButton.bezelStyle = .rounded
        backButton.target = self
        backButton.action = #selector(goBack)
        nextButton.bezelStyle = .rounded
        nextButton.keyEquivalent = "\r"
        nextButton.target = self
        nextButton.action = #selector(goNext)
        let headingFont = heading.font ?? .systemFont(ofSize: 17)
        let bodyFont = bodyText.font ?? .systemFont(ofSize: 13)
        let lines = NSLayoutManager()
        for view in [picture, heading, bodyText, backButton, nextButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            picture.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            picture.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            picture.heightAnchor.constraint(equalToConstant: 176),
            heading.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 18),
            heading.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
            heading.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
            heading.heightAnchor.constraint(equalToConstant: ceil(lines.defaultLineHeight(for: headingFont) * 2)),
            bodyText.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
            bodyText.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            bodyText.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            bodyText.heightAnchor.constraint(equalToConstant: ceil(lines.defaultLineHeight(for: bodyFont) * 4)),
            nextButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            nextButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            nextButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
            backButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -12),
            backButton.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),
            backButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
        ])
    }

    /// Shows a slide; its picture starts at the first step, or stays on the second with Reduce Motion.
    func show(page index: Int) {
        guard slides.indices.contains(index) else { return }
        page = index
        let slide = slides[index]
        heading.stringValue = slide.heading
        bodyText.stringValue = slide.body
        picture.kind = slide.kind
        picture.modifiers = slide.modifiers ?? ""
        picture.step = reduceMotion ? 1 : 0
        backButton.isEnabled = index > 0
        nextButton.title = index == slides.count - 1 ? L(.introductionDone) : L(.introductionNext)
    }

    @objc func goNext() {
        if page == slides.count - 1 { close() } else { show(page: page + 1) }
    }

    @objc func goBack() { show(page: page - 1) }

    /// The picture's next step; with Reduce Motion it stays.
    func advancePicture() {
        guard !reduceMotion else { return }
        picture.step = 1 - picture.step
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard !reduceMotion, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.stepInterval, repeats: true) { [weak self] _ in self?.advancePicture() }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        if completesFirstLaunch { markFirstLaunchDone?() }
        onClose()
    }
}

/// Takes ← and → for paging, and Esc and ⌘W for closing, also when a focused button passes the key up.
final class IntroductionContentView: NSView {
    weak var controller: IntroductionWindowController?

    override var acceptsFirstResponder: Bool { true }

    private static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    override func keyDown(with event: NSEvent) {
        guard let controller, event.modifierFlags.intersection(Self.shortcutModifiers).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 124: if controller.page < controller.slides.count - 1 { controller.goNext() }
        case 123: controller.goBack()
        case 53: controller.close()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(Self.shortcutModifiers) == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            controller?.close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A slide's picture, drawn from its kind and step alone: windows on a desktop, a keycap, or the menu bar. No words, so it
/// needs no translation.
final class IntroductionPicture: NSView {
    var kind: IntroductionSlide.Kind = .arrange { didSet { needsDisplay = true } }
    var step = 0 { didSet { needsDisplay = true } }
    var modifiers = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let desktop = bounds.insetBy(dx: 1, dy: 1)
        fill(desktop, NSColor.secondaryLabelColor.withAlphaComponent(0.12), radius: 12)
        let area = desktop.insetBy(dx: 12, dy: 12)
        switch kind {
        case .arrange: arrange(area)
        case .resize: resize(area)
        case .swap: swap(area)
        case .shortcuts: shortcuts(area)
        case .menuBar: menuBar(desktop)
        case .checkWindows: checkWindows(area)
        }
    }

    private var accent: NSColor { .controlAccentColor }

    private func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func stroke(_ rect: NSRect, _ color: NSColor, radius: CGFloat, width: CGFloat = 1) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
        path.lineWidth = width
        path.stroke()
    }

    /// A window: a body, a title bar with three buttons, and an outline. `highlighted` marks the window the slide is about.
    private func window(_ rect: NSRect, highlighted: Bool = false) {
        fill(rect, .textBackgroundColor, radius: 6)
        let bar = NSRect(x: rect.minX, y: rect.maxY - 14, width: rect.width, height: 14)
        fill(bar, highlighted ? accent.withAlphaComponent(0.35) : NSColor.secondaryLabelColor.withAlphaComponent(0.18), radius: 6)
        for index in 0..<3 {
            let dot = NSRect(x: rect.minX + 6 + CGFloat(index) * 8, y: bar.midY - 2.5, width: 5, height: 5)
            NSColor.secondaryLabelColor.withAlphaComponent(0.5).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        stroke(rect, highlighted ? accent : .separatorColor, radius: 6, width: highlighted ? 2 : 1)
    }

    /// Side-by-side tiles over `area`, with gaps, split at `fractions` (each the start of a tile after the first).
    private func tiles(_ area: NSRect, splits: [CGFloat]) -> [NSRect] {
        let edges = [0] + splits + [1]
        return zip(edges, edges.dropFirst()).map { start, end in
            NSRect(x: area.minX + area.width * start + 3, y: area.minY, width: area.width * (end - start) - 6, height: area.height)
        }
    }

    private func pointer(at point: NSPoint) {
        let path = NSBezierPath()
        path.move(to: point)
        path.line(to: NSPoint(x: point.x, y: point.y - 16))
        path.line(to: NSPoint(x: point.x + 4, y: point.y - 12))
        path.line(to: NSPoint(x: point.x + 7, y: point.y - 18))
        path.line(to: NSPoint(x: point.x + 9, y: point.y - 17))
        path.line(to: NSPoint(x: point.x + 6, y: point.y - 11))
        path.line(to: NSPoint(x: point.x + 11, y: point.y - 11))
        path.close()
        NSColor.black.setFill()
        path.fill()
        NSColor.white.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func arrange(_ area: NSRect) {
        let rects = step == 0 ? tiles(area, splits: [0.5]) : tiles(area, splits: [1.0 / 3, 2.0 / 3])
        for (index, rect) in rects.enumerated() { window(rect, highlighted: step == 1 && index == 2) }
    }

    private func resize(_ area: NSRect) {
        let split: CGFloat = step == 0 ? 0.5 : 0.64
        for rect in tiles(area, splits: [split]) { window(rect) }
        let x = area.minX + area.width * split
        accent.setFill()
        NSRect(x: x - 1.5, y: area.minY + 8, width: 3, height: area.height - 16).fill()
        pointer(at: NSPoint(x: x + 1, y: area.midY + 8))
    }

    private func swap(_ area: NSRect) {
        let slots = tiles(area, splits: [0.5])
        if step == 0 {
            stroke(slots[0], .separatorColor, radius: 6)
            window(slots[1])
            let lifted = slots[0].offsetBy(dx: area.width * 0.42, dy: 8)
            window(lifted, highlighted: true)
            pointer(at: NSPoint(x: lifted.midX, y: lifted.maxY - 4))
        } else {
            window(slots[0])
            window(slots[1], highlighted: true)
        }
    }

    private func key(_ rect: NSRect, _ text: String, pressed: Bool, size: CGFloat) {
        fill(rect, pressed ? accent.withAlphaComponent(0.3) : .textBackgroundColor, radius: 8)
        stroke(rect, pressed ? accent : .separatorColor, radius: 8, width: pressed ? 2 : 1)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor]
        let label = NSAttributedString(string: text, attributes: attributes)
        let measured = label.size()
        label.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
    }

    private func shortcuts(_ area: NSRect) {
        let cap = NSRect(x: area.minX + 24, y: area.midY - 34, width: 68, height: 68)
        key(cap, modifiers, pressed: step == 1, size: 26)
        guard step == 1 else { return }
        let card = NSRect(x: cap.maxX + 28, y: area.minY + 6, width: area.maxX - cap.maxX - 40, height: area.height - 12)
        fill(card, .textBackgroundColor, radius: 10)
        stroke(card, .separatorColor, radius: 10)
        for row in 0..<4 {
            let y = card.maxY - 24 - CGFloat(row) * 30
            key(NSRect(x: card.minX + 12, y: y - 9, width: 44, height: 20), modifiers, pressed: false, size: 11)
            fill(NSRect(x: card.minX + 66, y: y - 3, width: card.width * (row % 2 == 0 ? 0.5 : 0.38), height: 7),
                 NSColor.secondaryLabelColor.withAlphaComponent(0.35), radius: 3.5)
        }
    }

    /// Where the menu bar slide draws the status icon, in a picture's bounds.
    static func menuBarIconRect(in bounds: NSRect) -> NSRect {
        let desktop = bounds.insetBy(dx: 1, dy: 1)
        return NSRect(x: desktop.maxX - 92, y: desktop.maxY - 24 + 3, width: 18, height: 18)
    }

    /// The status icon's template in the label color, resolved when drawn, so it follows the appearance like the real one.
    private static let labelIcon = NSImage(size: StatusItemIcon.image.size, flipped: false) { rect in
        StatusItemIcon.image.draw(in: rect)
        NSColor.labelColor.set()
        rect.fill(using: .sourceAtop)
        return true
    }

    private func menuBar(_ desktop: NSRect) {
        let bar = NSRect(x: desktop.minX, y: desktop.maxY - 24, width: desktop.width, height: 24)
        fill(bar, NSColor.secondaryLabelColor.withAlphaComponent(0.18), radius: 12)
        let icon = Self.menuBarIconRect(in: bounds)
        if step == 1 { fill(NSRect(x: icon.minX - 5, y: bar.minY + 3, width: 40, height: bar.height - 6), accent.withAlphaComponent(0.3), radius: 5) }
        Self.labelIcon.draw(in: icon)
        let number = NSAttributedString(string: "3", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
        number.draw(at: NSPoint(x: icon.maxX + 3, y: bar.midY - number.size().height / 2))
        guard step == 1 else { return }
        let menu = NSRect(x: icon.minX - 120, y: bar.minY - 116, width: 170, height: 110)
        fill(menu, .textBackgroundColor, radius: 8)
        stroke(menu, .separatorColor, radius: 8)
        for row in 0..<4 {
            let y = menu.maxY - 20 - CGFloat(row) * 24
            if row == 1 {
                let check = NSBezierPath()
                check.move(to: NSPoint(x: menu.minX + 10, y: y))
                check.line(to: NSPoint(x: menu.minX + 14, y: y - 4))
                check.line(to: NSPoint(x: menu.minX + 21, y: y + 5))
                check.lineWidth = 2
                NSColor.labelColor.setStroke()
                check.stroke()
            }
            fill(NSRect(x: menu.minX + 28, y: y - 3, width: menu.width * (row == 0 ? 0.55 : 0.68), height: 7),
                 NSColor.secondaryLabelColor.withAlphaComponent(0.4), radius: 3.5)
        }
    }

    private func checkWindows(_ area: NSRect) {
        let list = area.insetBy(dx: area.width * 0.16, dy: 2)
        window(list)
        let colors: [NSColor] = [accent, accent, .systemOrange, accent]
        for (row, color) in colors.enumerated() {
            let y = list.maxY - 34 - CGFloat(row) * 28
            let isReason = row == 2
            if isReason, step == 1 { fill(NSRect(x: list.minX + 6, y: y - 11, width: list.width - 12, height: 22), NSColor.systemOrange.withAlphaComponent(0.18), radius: 4) }
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: list.minX + 14, y: y - 4, width: 8, height: 8)).fill()
            fill(NSRect(x: list.minX + 30, y: y - 3, width: list.width * 0.3, height: 7), NSColor.secondaryLabelColor.withAlphaComponent(0.35), radius: 3.5)
            let reason = isReason && step == 1 ? 0.42 : 0.2
            fill(NSRect(x: list.midX + 6, y: y - 3, width: list.width * reason, height: 7),
                 isReason ? NSColor.systemOrange.withAlphaComponent(0.6) : NSColor.secondaryLabelColor.withAlphaComponent(0.25), radius: 3.5)
        }
    }
}
