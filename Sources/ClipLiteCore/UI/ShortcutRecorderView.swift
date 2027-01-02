import AppKit
import Carbon
import Foundation

/// Sleek inline macOS shortcut recorder inspired by Bob / System Settings.
/// Shows modifier glyphs (⌃ ⌥ ⇧ ⌘) with active ones highlighted in accent color,
/// the bound key, a reset button, and a floating recording popover when active.
public final class ShortcutRecorderView: NSView {
    public var keyCode: UInt32 {
        didSet { updateDisplay() }
    }
    public var modifiers: UInt32 {
        didSet { updateDisplay() }
    }
    public var hasShortcut: Bool {
        didSet { updateDisplay() }
    }
    public var hasConflict: Bool = false {
        didSet {
            updateAppearance()
            updateDisplay()
        }
    }
    /// Return true if hotkey registration succeeded; return false if conflicted with another app.
    public var onShortcutChanged: ((UInt32, UInt32) -> Bool)?
    /// Called when the user clicks the clear (⊗) button to delete the shortcut.
    public var onShortcutCleared: (() -> Void)?
    /// Called with true when recording starts (to pause global hotkey) and false when recording ends.
    public var onRecordingStateChanged: ((Bool) -> Void)?

    private let backgroundBox = NSBox()
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let clearButton = NSButton()
    private var hintPopover: NSPopover?

    private var isRecording = false
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var flagsMonitor: Any?

    public init(keyCode: UInt32, modifiers: UInt32, hasShortcut: Bool = true) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.hasShortcut = hasShortcut
        super.init(frame: NSRect(x: 0, y: 0, width: 196, height: 28))
        setupUI()
        updateDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopRecording()
    }

    /// Rejects bare keys and Shift-only combinations so recording a hotkey cannot hijack normal typing.
    public static func isValidShortcutModifiers(_ flags: NSEvent.ModifierFlags) -> Bool {
        !flags.intersection([.command, .option, .control]).isEmpty
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 196, height: 28)
    }

    private func setupUI() {
        translatesAutoresizingMaskIntoConstraints = false

        backgroundBox.boxType = .custom
        backgroundBox.isTransparent = false
        backgroundBox.cornerRadius = 6
        backgroundBox.fillColor = .controlBackgroundColor
        backgroundBox.borderWidth = 0.75
        backgroundBox.borderColor = NSColor.labelColor.withAlphaComponent(0.14)
        backgroundBox.contentViewMargins = .zero
        backgroundBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundBox)

        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.alignment = .left
        shortcutLabel.lineBreakMode = .byTruncatingTail
        shortcutLabel.isSelectable = false

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isBordered = false
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清除快捷键")
        clearButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.toolTip = "清除快捷键"
        clearButton.target = self
        clearButton.action = #selector(clearShortcut)

        if let boxContent = backgroundBox.contentView {
            boxContent.addSubview(shortcutLabel)
            boxContent.addSubview(clearButton)

            NSLayoutConstraint.activate([
                shortcutLabel.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor, constant: 10),
                shortcutLabel.centerYAnchor.constraint(equalTo: boxContent.centerYAnchor),
                shortcutLabel.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.leadingAnchor, constant: -6),

                clearButton.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor, constant: -7),
                clearButton.centerYAnchor.constraint(equalTo: boxContent.centerYAnchor),
                clearButton.widthAnchor.constraint(equalToConstant: 16),
                clearButton.heightAnchor.constraint(equalToConstant: 16)
            ])
        }

        NSLayoutConstraint.activate([
            backgroundBox.topAnchor.constraint(equalTo: topAnchor),
            backgroundBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundBox.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 196),
            heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    public override func mouseDown(with event: NSEvent) {
        if !clearButton.isHidden {
            let ptInClear = clearButton.convert(event.locationInWindow, from: nil)
            if clearButton.bounds.insetBy(dx: -4, dy: -4).contains(ptInClear) {
                super.mouseDown(with: event)
                return
            }
        }
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func stopRecording(notifyResume: Bool = true) {
        guard isRecording else { return }
        isRecording = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        hintPopover?.close()
        hintPopover = nil
        updateAppearance()
        updateDisplay()
        if notifyResume {
            onRecordingStateChanged?(false)
        }
    }

    private func startRecording() {
        isRecording = true
        onRecordingStateChanged?(true)
        window?.makeFirstResponder(nil)
        updateAppearance()
        updateDisplay(liveModifiers: 0)
        showHintPopover(message: "按下要设置的快捷键组合（Esc 取消）")

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, self.isRecording else { return event }
            let mods = HotKeyManager.carbonModifiers(from: event.modifierFlags.intersection([.command, .option, .control, .shift]))
            self.updateDisplay(liveModifiers: mods)
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.stopRecording(notifyResume: true)
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard Self.isValidShortcutModifiers(flags) else {
                if flags == .shift {
                    self.showHintPopover(message: "快捷键需包含 ⌘、⌃ 或 ⌥，不能仅使用 ⇧")
                }
                return nil
            }

            let prevCode = self.keyCode
            let prevMods = self.modifiers
            let prevHasShortcut = self.hasShortcut
            let newCode = UInt32(event.keyCode)
            let newMods = HotKeyManager.carbonModifiers(from: flags)

            self.stopRecording(notifyResume: false)
            let accepted = self.onShortcutChanged?(newCode, newMods) ?? true
            if accepted {
                self.keyCode = newCode
                self.modifiers = newMods
                self.hasShortcut = true
            } else {
                self.keyCode = prevCode
                self.modifiers = prevMods
                self.hasShortcut = prevHasShortcut
                self.showHintPopover(message: "该快捷键已被其他应用占用，请换一个组合", autoDismissAfter: 2.5)
            }
            return nil
        }

        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isRecording else { return event }
            let pt = self.convert(event.locationInWindow, from: nil)
            if !self.bounds.contains(pt) {
                self.stopRecording(notifyResume: true)
            }
            return event
        }
    }

    @objc private func clearShortcut() {
        stopRecording(notifyResume: false)
        hasShortcut = false
        onShortcutCleared?()
    }

    private func updateAppearance() {
        if isRecording {
            backgroundBox.borderWidth = 2.0
            backgroundBox.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85)
        } else if hasConflict && hasShortcut {
            backgroundBox.borderWidth = 1.25
            backgroundBox.borderColor = NSColor.systemOrange.withAlphaComponent(0.80)
        } else {
            backgroundBox.borderWidth = 0.75
            backgroundBox.borderColor = NSColor.labelColor.withAlphaComponent(0.14)
        }
    }

    private func updateDisplay(liveModifiers: UInt32? = nil) {
        let activeMods = liveModifiers ?? (hasShortcut ? modifiers : 0)
        let activeColor = (hasConflict && hasShortcut && !isRecording) ? NSColor.systemOrange : NSColor.controlAccentColor
        let inactiveColor = NSColor.tertiaryLabelColor.withAlphaComponent(0.45)

        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let keyFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let attr = NSMutableAttributedString()

        let modDefs: [(String, UInt32)] = [
            ("⌃", UInt32(controlKey)),
            ("⌥", UInt32(optionKey)),
            ("⇧", UInt32(shiftKey)),
            ("⌘", UInt32(cmdKey))
        ]

        for (idx, (glyph, mask)) in modDefs.enumerated() {
            let isOn = (activeMods & mask) != 0
            attr.append(NSAttributedString(string: glyph, attributes: [
                .font: font,
                .foregroundColor: isOn ? activeColor : inactiveColor
            ]))
            if idx < modDefs.count - 1 {
                attr.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
        }

        if liveModifiers == nil && hasShortcut {
            let keyOnly = HotKeyManager.formatShortcut(keyCode: keyCode, modifiers: 0)
            attr.append(NSAttributedString(string: "  \(keyOnly)", attributes: [
                .font: keyFont,
                .foregroundColor: activeColor
            ]))
        }

        shortcutLabel.attributedStringValue = attr
        clearButton.isHidden = isRecording || !hasShortcut
    }

    private func showHintPopover(message: String, autoDismissAfter: TimeInterval? = nil) {
        hintPopover?.close()
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = true

        let vc = NSViewController()
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12)
        ])
        vc.view = container
        popover.contentViewController = vc
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        hintPopover = popover

        if let delay = autoDismissAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak popover] in
                guard let popover else { return }
                popover.close()
                if self?.hintPopover === popover {
                    self?.hintPopover = nil
                }
            }
        }
    }
}
