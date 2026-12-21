import AppKit
import Copy
import MacSupport

enum AccessStep: CaseIterable {
    case configuration, access, limited, restart, input, start, complete

    static func resolve(scope: AXTrust.Scope, fullAtLaunch: Bool, listening: Bool, started: Bool) -> Self {
        switch scope {
        case .none: return .access
        case .limited: return .limited
        case .all:
            if started { return .complete }
            if listening { return .start }
            return fullAtLaunch ? .input : .restart
        }
    }
}

/// Each page has one action. Only the Start page can complete setup.
final class AccessSetupController: NSWindowController, NSWindowDelegate {
    private let step: () -> AccessStep
    private let action: (AccessStep) -> Void
    private let onClose: () -> Void
    private var displayed: AccessStep?

    init(step: @escaping () -> AccessStep, action: @escaping (AccessStep) -> Void, onClose: @escaping () -> Void) {
        self.step = step
        self.action = action
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 526, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "LazySpace"
        super.init(window: window)
        window.delegate = self
        refresh()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func cancelOperation(_ sender: Any?) { close() }
    func windowWillClose(_ notification: Notification) { onClose() }

    @objc private func advance() {
        guard let displayed, step() == displayed else { refresh(); return }
        action(displayed)
    }

    func refresh() {
        let next = step()
        guard let window, displayed != next else { return }
        if next == .complete { close(); return }
        displayed = next
        let heading: String
        let explanation: String
        let title: String
        var rows: [String] = []
        var note: String?
        switch next {
        case .configuration:
            heading = SettingsCopy.configBannerMessage
            explanation = L(.accessSetupRepair)
            title = L(.windowListOpenSettings)
        case .access:
            heading = L(.accessSetupWelcome)
            if AccessPane.supportsAppSelection {
                explanation = L(.accessSetupInstructions)
                rows = [L(.accessSetupSelect), L(.accessSetupOverride), L(.accessSetupConfirm), L(.accessSetupAuthenticate)]
                note = L(.accessSetupPrivacy)
            } else {
                explanation = SettingsCopy.accessHelp
            }
            title = SettingsCopy.accessButton
        case .limited:
            heading = L(.accessSetupLimited)
            explanation = L(.accessSetupChange)
            note = L(.accessSetupPrivacy)
            title = SettingsCopy.accessButton
        case .restart:
            heading = L(.accessSetupRestart)
            explanation = L(.accessSetupRestartHelp)
            title = L(.accessSetupRestart)
        case .input:
            heading = L(.accessSetupInput)
            explanation = L(.accessSetupInputSteps(MacItem.inputMonitoring))
            title = L(.windowListOpenAppSettings(MacItem.inputMonitoring))
        case .start:
            heading = L(.accessSetupReady)
            explanation = L(.accessSetupStartHelp)
            title = L(.accessSetupStart)
        case .complete: return
        }

        let width: CGFloat = 470
        func text(_ string: String, width: CGFloat, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: string)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.preferredMaxLayoutWidth = width
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            let bounds = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            if let cell = field.cell {
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: ceil(cell.cellSize(forBounds: bounds).height)).isActive = true
            }
            return field
        }
        func stack(_ views: [NSView], horizontal: Bool = false, spacing: CGFloat = 8) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = horizontal ? .horizontal : .vertical
            stack.alignment = horizontal ? .centerY : .leading
            stack.spacing = spacing
            stack.setHuggingPriority(.required, for: .vertical)
            return stack
        }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let header = stack([text(heading, width: width - 70, size: 20, weight: .bold)], spacing: 5)
        if !rows.isEmpty { header.addArrangedSubview(text(explanation, width: width - 70)) }
        let content = stack([stack([icon, header], horizontal: true, spacing: 14)], spacing: 18)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 28, bottom: 24, right: 28)
        if !rows.isEmpty {
            let list = stack([], spacing: 10)
            list.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
            list.wantsLayer = true
            list.layer?.cornerRadius = 12
            list.layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.10).cgColor
            for (index, row) in rows.enumerated() {
                if index > 0 {
                    let line = NSBox()
                    line.boxType = .separator
                    line.widthAnchor.constraint(equalToConstant: width - 28).isActive = true
                    list.addArrangedSubview(line)
                }
                let badge = NSImageView(image: NSImage(systemSymbolName: "\(index + 1).circle.fill", accessibilityDescription: String(index + 1))!)
                badge.symbolConfiguration = .init(pointSize: 19, weight: .medium)
                badge.contentTintColor = .controlAccentColor
                badge.widthAnchor.constraint(equalToConstant: 24).isActive = true
                let label = text(row, width: width - 62, size: 14, weight: index == 2 ? .semibold : .regular)
                list.addArrangedSubview(stack([badge, label], horizontal: true, spacing: 10))
            }
            content.addArrangedSubview(list)
        }
        if rows.isEmpty { content.addArrangedSubview(text(explanation, width: width, size: 14)) }
        if let note {
            let detail = text(note, width: width, size: 12)
            detail.textColor = .secondaryLabelColor
            content.addArrangedSubview(detail)
        }
        let button = NSButton(title: title, target: self, action: #selector(advance))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        let footer = stack([NSView(), button], horizontal: true)
        footer.widthAnchor.constraint(equalToConstant: width).isActive = true
        content.addArrangedSubview(footer)
        window.contentView = nil
        window.setContentSize(content.fittingSize)
        window.contentView = content
        window.defaultButtonCell = button.cell as? NSButtonCell
    }
}
