import AppKit
import Foundation

private final class NoticeBorderBox: NSBox {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Non-activating floating summary banner shown after partial batch file pastes.
/// Dismisses immediately when the user clicks the confirm button or clicks anywhere outside.
public final class PasteNoticePanelController {
    private let panel: NSPanel
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    public init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 112),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = panel

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = PopupPanelController.makeRoundedMaskImage(cornerRadius: 12)

        let borderBox = NoticeBorderBox()
        borderBox.boxType = .custom
        borderBox.fillColor = .clear
        borderBox.cornerRadius = 12
        borderBox.borderWidth = 0.75
        borderBox.borderColor = NSColor.labelColor.withAlphaComponent(0.14)
        borderBox.contentViewMargins = .zero
        borderBox.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "提醒")?
            .withSymbolConfiguration(symbolConfig)
        iconView.image = symbol
        iconView.contentTintColor = .systemOrange
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false
        self.titleLabel = title

        let headerRow = NSStackView(views: [iconView, title])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 7
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let detail = NSTextField(wrappingLabelWithString: "")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = NSColor.labelColor.withAlphaComponent(0.78)
        detail.maximumNumberOfLines = 3
        detail.lineBreakMode = .byTruncatingTail
        detail.preferredMaxLayoutWidth = 312
        detail.translatesAutoresizingMaskIntoConstraints = false
        self.detailLabel = detail

        let hint = NSTextField(labelWithString: "点击空白处或确认关闭")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = NSColor.labelColor.withAlphaComponent(0.50)
        hint.translatesAutoresizingMaskIntoConstraints = false

        let confirmBtn = NSButton(title: "确认", target: nil, action: nil)
        confirmBtn.bezelStyle = .rounded
        confirmBtn.controlSize = .small
        confirmBtn.translatesAutoresizingMaskIntoConstraints = false

        let footerRow = NSView()
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(hint)
        footerRow.addSubview(confirmBtn)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor),
            hint.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
            confirmBtn.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            confirmBtn.topAnchor.constraint(equalTo: footerRow.topAnchor),
            confirmBtn.bottomAnchor.constraint(equalTo: footerRow.bottomAnchor),
            confirmBtn.leadingAnchor.constraint(greaterThanOrEqualTo: hint.trailingAnchor, constant: 8)
        ])

        let stack = NSStackView(views: [headerRow, detail, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(stack)
        effect.addSubview(borderBox)

        NSLayoutConstraint.activate([
            borderBox.topAnchor.constraint(equalTo: effect.topAnchor),
            borderBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            borderBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            borderBox.bottomAnchor.constraint(equalTo: effect.bottomAnchor),

            stack.topAnchor.constraint(equalTo: effect.topAnchor, constant: 13),
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -15),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -12),

            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        panel.contentView = effect

        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
    }

    public func showPartialFileNotice(
        totalCount: Int,
        pastedCount: Int,
        missingPaths: [String],
        copiedOnly: Bool,
        near referenceFrame: NSRect
    ) {
        let verb = copiedOnly ? "已复制" : "已粘贴"
        let missingCount = missingPaths.count
        titleLabel.stringValue = "\(verb) \(pastedCount) 项，跳过 \(missingCount) 项失效文件"

        let missingNames = missingPaths.prefix(2).map { URL(fileURLWithPath: $0).lastPathComponent }
        let missingSummary: String
        if missingNames.isEmpty {
            missingSummary = "原批量记录共 \(totalCount) 项，其中 \(missingCount) 项已移动或删除。"
        } else if missingCount > missingNames.count {
            missingSummary = "原记录共 \(totalCount) 项，已移动或删除：\(missingNames.joined(separator: "、")) 等 \(missingCount) 项。"
        } else {
            missingSummary = "原记录共 \(totalCount) 项，已移动或删除：\(missingNames.joined(separator: "、"))。"
        }
        detailLabel.stringValue = missingSummary

        let width: CGFloat = 344
        if let contentView = panel.contentView {
            contentView.layoutSubtreeIfNeeded()
            let fitHeight = ceil(contentView.fittingSize.height)
            let size = NSSize(width: width, height: max(96, min(160, fitHeight)))
            positionNotice(size: size, near: referenceFrame)
        }

        panel.orderFront(nil)
        installDismissMonitors()
    }

    public func hide() {
        removeDismissMonitors()
        panel.orderOut(nil)
    }

    @objc private func confirmClicked() {
        hide()
    }

    private func positionNotice(size: NSSize, near referenceFrame: NSRect) {
        let refCenter = NSPoint(x: referenceFrame.midX, y: referenceFrame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(refCenter) })
            ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let originX = round(visible.midX - size.width / 2.0)
        let originY = round(visible.maxY - size.height - 28.0)
        let frame = NSRect(x: originX, y: originY, width: size.width, height: size.height)
        panel.minSize = frame.size
        panel.maxSize = frame.size
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { // Esc
                    self.hide()
                    return nil
                }
                return event
            }
            if event.window !== self.panel {
                self.hide()
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            localClickMonitor = nil
        }
    }
}
