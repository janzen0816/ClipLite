import AppKit
import Carbon
import Foundation
import ServiceManagement

public final class PreferencesWindowController: NSWindowController, NSTextFieldDelegate, NSWindowDelegate {
    private let settings: AppSettings
    private let historyStore: HistoryStore
    private let imageStore: ImageStore

    // Section 1: General & Hotkey
    private let shortcutRecorder: ShortcutRecorderView
    private let hotKeySubtitleLabel = NSTextField(labelWithString: "点击右侧输入框即可录制任意组合键")
    private let positionSegmented = NSSegmentedControl(
        labels: ["跟随光标", "屏幕居中", "菜单栏下"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let capacityField = NSTextField()
    private let capacityStepper = NSStepper()

    // Section 2: Behavior & Permissions
    private let saveImagesSwitch = NSSwitch()
    private let showPreviewSwitch = NSSwitch()
    private let autoPasteSwitch = NSSwitch()
    private let pasteWithoutFormattingSwitch = NSSwitch()
    private let showMenuBarIconSwitch = NSSwitch()
    private let launchAtLoginSwitch = NSSwitch()
    private let accessSubtitleLabel = NSTextField(labelWithString: "")

    // Section 3: Memory & Storage metrics
    private let ramValueLabel = NSTextField(labelWithString: "--")
    private let countValueLabel = NSTextField(labelWithString: "--")
    private let diskValueLabel = NSTextField(labelWithString: "--")
    private let statsQueue = DispatchQueue(label: "dev.cliplite.preferences.stats", qos: .utility)
    private var statsGeneration: UInt64 = 0

    // Footer: Version & manual update check
    private let versionLabel = NSTextField(labelWithString: "")
    private let updateStatusLabel = NSTextField(labelWithString: "")
    private var checkUpdateButton: NSButton!
    private var isCheckingUpdate = false
    private var updateCheckGeneration: UInt64 = 0

    public var isHotKeyConflictedProvider: (() -> Bool)?
    public var onHotKeyChanged: ((UInt32, UInt32) -> Bool)?
    public var onHotKeyCleared: (() -> Void)?
    public var onHotKeyRecordingChanged: ((Bool) -> Void)?
    public var onMenuBarIconVisibilityChanged: ((Bool) -> Void)?
    public var onBeforeDestructiveClear: (() -> Void)?
    public var onHistoryPruned: (() -> Void)?
    public var onWindowClosed: (() -> Void)?

    private let contentWidth: CGFloat = 492

    public init(settings: AppSettings, historyStore: HistoryStore, imageStore: ImageStore) {
        self.settings = settings
        self.historyStore = historyStore
        self.imageStore = imageStore
        self.shortcutRecorder = ShortcutRecorderView(
            keyCode: settings.hotKeyCode,
            modifiers: settings.hotKeyModifiers,
            hasShortcut: settings.hotKeyEnabled
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 536, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ClipLite 设置"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor

        super.init(window: window)
        window.delegate = self

        buildUI()
        syncFromSettings()
        refreshStats()

        if let contentView = window.contentView {
            contentView.layoutSubtreeIfNeeded()
            let fit = contentView.fittingSize
            window.setContentSize(NSSize(width: contentWidth + 44, height: ceil(fit.height)))
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showAndRefresh() {
        shortcutRecorder.stopRecording()
        resetUpdateStatusIfIdle()
        syncFromSettings()
        refreshStats()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        // Avoid highlighting the numeric text field with an intrusive blue focus ring on open.
        window?.makeFirstResponder(nil)
    }

    public func refreshIfVisible() {
        guard window?.isVisible == true else { return }
        syncFromSettings()
        refreshStats()
    }

    public func windowWillClose(_ notification: Notification) {
        shortcutRecorder.stopRecording()
        statsGeneration &+= 1
        updateCheckGeneration &+= 1
        isCheckingUpdate = false
        checkUpdateButton?.isEnabled = true
        checkUpdateButton?.title = "检查更新"
        updateStatusLabel.stringValue = ""
        onWindowClosed?()
    }

    private func resetUpdateStatusIfIdle() {
        guard !isCheckingUpdate else { return }
        updateStatusLabel.stringValue = ""
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 18
        root.edgeInsets = NSEdgeInsets(top: 14, left: 22, bottom: 16, right: 22)
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: contentWidth + 44)
        ])

        // ── Section 1: 常规与快捷键 ─────────────────────────────
        let generalHeader = makeSectionHeader("常规与快捷键")
        root.addArrangedSubview(generalHeader)
        root.setCustomSpacing(8, after: generalHeader)

        shortcutRecorder.onShortcutChanged = { [weak self] code, mods in
            guard let self else { return false }
            let ok: Bool
            if let handler = self.onHotKeyChanged {
                ok = handler(code, mods)
            } else {
                self.settings.hotKeyEnabled = true
                self.settings.hotKeyCode = code
                self.settings.hotKeyModifiers = mods
                ok = true
            }
            self.syncHotKeyConflictState()
            return ok
        }

        shortcutRecorder.onShortcutCleared = { [weak self] in
            guard let self else { return }
            if let handler = self.onHotKeyCleared {
                handler()
            } else {
                self.settings.hotKeyEnabled = false
            }
            self.syncHotKeyConflictState()
        }

        shortcutRecorder.onRecordingStateChanged = { [weak self] isRecording in
            guard let self else { return }
            self.onHotKeyRecordingChanged?(isRecording)
            if !isRecording {
                self.syncHotKeyConflictState()
            }
        }

        positionSegmented.target = self
        positionSegmented.action = #selector(positionChanged)
        positionSegmented.segmentStyle = .rounded
        positionSegmented.translatesAutoresizingMaskIntoConstraints = false
        positionSegmented.widthAnchor.constraint(equalToConstant: 196).isActive = true

        let numFormatter = NumberFormatter()
        numFormatter.numberStyle = .none
        numFormatter.minimum = 10
        numFormatter.maximum = 5000
        numFormatter.allowsFloats = false

        capacityField.formatter = numFormatter
        capacityField.alignment = .right
        capacityField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        capacityField.bezelStyle = .roundedBezel
        capacityField.delegate = self
        capacityField.target = self
        capacityField.action = #selector(capacityFieldCommitted)
        capacityField.translatesAutoresizingMaskIntoConstraints = false
        capacityField.widthAnchor.constraint(equalToConstant: 72).isActive = true

        capacityStepper.minValue = 10
        capacityStepper.maxValue = 5000
        capacityStepper.increment = 10
        capacityStepper.valueWraps = false
        capacityStepper.target = self
        capacityStepper.action = #selector(capacityStepperChanged)
        capacityStepper.translatesAutoresizingMaskIntoConstraints = false

        let capacityUnit = NSTextField(labelWithString: "条")
        capacityUnit.font = .systemFont(ofSize: 12.5)
        capacityUnit.textColor = .secondaryLabelColor
        capacityUnit.translatesAutoresizingMaskIntoConstraints = false

        let capacityControlGroup = NSStackView(views: [capacityField, capacityStepper, capacityUnit])
        capacityControlGroup.translatesAutoresizingMaskIntoConstraints = false
        capacityControlGroup.orientation = .horizontal
        capacityControlGroup.alignment = .centerY
        capacityControlGroup.spacing = 6

        let generalCard = makeCard(rows: [
            makeCardRow(
                title: "呼出剪贴板",
                subtitleLabel: hotKeySubtitleLabel,
                trailingView: shortcutRecorder
            ),
            makeCardRow(
                title: "弹窗出现位置",
                subtitle: nil,
                trailingView: positionSegmented
            ),
            makeCardRow(
                title: "历史保留上限",
                subtitle: "支持 10–5000 条（收藏条目不受限制）",
                trailingView: capacityControlGroup
            )
        ])
        root.addArrangedSubview(generalCard)

        // ── Section 2: 行为与权限 ───────────────────────────────
        let behaviorHeader = makeSectionHeader("行为与权限")
        root.addArrangedSubview(behaviorHeader)
        root.setCustomSpacing(8, after: behaviorHeader)

        for sw in [saveImagesSwitch, showPreviewSwitch, autoPasteSwitch, pasteWithoutFormattingSwitch, showMenuBarIconSwitch] {
            sw.target = self
            sw.action = #selector(switchChanged)
            sw.controlSize = .small
            sw.translatesAutoresizingMaskIntoConstraints = false
        }
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(launchAtLoginChanged)
        launchAtLoginSwitch.controlSize = .small
        launchAtLoginSwitch.translatesAutoresizingMaskIntoConstraints = false

        let openAccessBtn = NSButton(title: "前往系统设置", target: self, action: #selector(openAccessibilityClicked))
        openAccessBtn.bezelStyle = .rounded
        openAccessBtn.controlSize = .regular
        openAccessBtn.translatesAutoresizingMaskIntoConstraints = false
        openAccessBtn.widthAnchor.constraint(equalToConstant: 108).isActive = true

        let behaviorCard = makeCard(rows: [
            makeCardRow(
                title: "保存截图与图片",
                subtitle: "图片保存在本地磁盘，关闭弹窗后自动释放预览缓存",
                trailingView: saveImagesSwitch
            ),
            makeCardRow(
                title: "侧边预览窗",
                subtitle: "悬停或选中条目时在旁侧展示文本、图片或访达项目预览",
                trailingView: showPreviewSwitch
            ),
            makeCardRow(
                title: "选中后自动粘贴",
                subtitle: "单击或按回车直接粘贴到当前活跃应用",
                trailingView: autoPasteSwitch
            ),
            makeCardRow(
                title: "默认无格式粘贴",
                subtitle: "统一粘贴为纯文本；按 ⌥Enter 可单次反向切换",
                trailingView: pasteWithoutFormattingSwitch
            ),
            makeCardRow(
                title: "在菜单栏显示图标",
                subtitle: "隐藏后仍可用快捷键呼出，或在弹窗底部进入设置",
                trailingView: showMenuBarIconSwitch
            ),
            makeCardRow(
                title: "登录 macOS 时自动启动",
                subtitle: nil,
                trailingView: launchAtLoginSwitch
            ),
            makeCardRow(
                title: "辅助功能权限",
                subtitleLabel: accessSubtitleLabel,
                trailingView: openAccessBtn
            )
        ])
        root.addArrangedSubview(behaviorCard)

        // ── Section 3: 内存与存储 ───────────────────────────────
        let storageHeader = makeSectionHeader("内存与存储")
        root.addArrangedSubview(storageHeader)
        root.setCustomSpacing(8, after: storageHeader)

        let metricsRow = NSStackView(views: [
            makeMetricTile(title: "当前进程内存", valueLabel: ramValueLabel),
            makeVerticalHairline(),
            makeMetricTile(title: "历史记录条数", valueLabel: countValueLabel),
            makeVerticalHairline(),
            makeMetricTile(title: "数据磁盘占用", valueLabel: diskValueLabel)
        ])
        metricsRow.translatesAutoresizingMaskIntoConstraints = false
        metricsRow.orientation = .horizontal
        metricsRow.alignment = .centerY
        metricsRow.distribution = .fill
        metricsRow.spacing = 0

        let tiles = metricsRow.arrangedSubviews.filter { !($0 is NSBox) }
        if tiles.count == 3 {
            tiles[1].widthAnchor.constraint(equalTo: tiles[0].widthAnchor).isActive = true
            tiles[2].widthAnchor.constraint(equalTo: tiles[0].widthAnchor).isActive = true
        }

        let refreshBtn = makeUniformButton(title: "刷新状态", action: #selector(refreshStatsClicked))
        let purgeBtn = makeUniformButton(title: "释放缓存", action: #selector(purgeCacheClicked))
        let clearAllBtn = makeUniformButton(title: "清空历史", action: #selector(clearAllClicked))
        let quitBtn = makeUniformButton(title: "立即退出", action: #selector(quitAppClicked), isDestructive: true)

        let buttonRow = NSStackView(views: [refreshBtn, purgeBtn, clearAllBtn, quitBtn])
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 10

        let storageCard = makeCard(rows: [metricsRow, buttonRow], verticalPadding: 12)
        root.addArrangedSubview(storageCard)
        root.setCustomSpacing(14, after: storageCard)

        // ── Footer: 版本与更新 ──────────────────────────────────
        versionLabel.stringValue = "ClipLite v\(UpdateChecker.currentVersion)"
        versionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        updateStatusLabel.stringValue = ""
        updateStatusLabel.font = .systemFont(ofSize: 11.5)
        updateStatusLabel.textColor = .tertiaryLabelColor
        updateStatusLabel.lineBreakMode = .byTruncatingTail
        updateStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        updateStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        let versionGroup = NSStackView(views: [versionLabel, updateStatusLabel])
        versionGroup.orientation = .horizontal
        versionGroup.alignment = .centerY
        versionGroup.spacing = 8
        versionGroup.translatesAutoresizingMaskIntoConstraints = false

        let releasesBtn = NSButton(title: "GitHub", target: self, action: #selector(openReleasesPageClicked))
        releasesBtn.bezelStyle = .rounded
        releasesBtn.controlSize = .small
        releasesBtn.translatesAutoresizingMaskIntoConstraints = false

        let checkBtn = NSButton(title: "检查更新", target: self, action: #selector(checkForUpdatesClicked))
        checkBtn.bezelStyle = .rounded
        checkBtn.controlSize = .small
        checkBtn.translatesAutoresizingMaskIntoConstraints = false
        self.checkUpdateButton = checkBtn

        let footerActions = NSStackView(views: [releasesBtn, checkBtn])
        footerActions.orientation = .horizontal
        footerActions.alignment = .centerY
        footerActions.spacing = 8
        footerActions.translatesAutoresizingMaskIntoConstraints = false

        let footerBar = NSView()
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        footerBar.addSubview(versionGroup)
        footerBar.addSubview(footerActions)

        NSLayoutConstraint.activate([
            versionGroup.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 4),
            versionGroup.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            versionGroup.topAnchor.constraint(greaterThanOrEqualTo: footerBar.topAnchor),
            versionGroup.bottomAnchor.constraint(lessThanOrEqualTo: footerBar.bottomAnchor),

            footerActions.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -2),
            footerActions.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            footerActions.topAnchor.constraint(greaterThanOrEqualTo: footerBar.topAnchor),
            footerActions.bottomAnchor.constraint(lessThanOrEqualTo: footerBar.bottomAnchor),
            footerActions.leadingAnchor.constraint(greaterThanOrEqualTo: versionGroup.trailingAnchor, constant: 12),

            footerBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])

        root.addArrangedSubview(footerBar)
    }

    // MARK: - Layout Builders

    private func makeSectionHeader(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor)
        ])
        return wrapper
    }

    private func makeCard(rows: [NSView], verticalPadding: CGFloat = 11) -> NSView {
        let card = NSBox()
        card.boxType = .custom
        card.isTransparent = false
        card.cornerRadius = 10
        // Subtle macOS Sonoma/Sequoia System Settings card tint with ultra-delicate hairline border.
        card.fillColor = NSColor.labelColor.withAlphaComponent(0.032)
        card.borderWidth = 0.5
        card.borderColor = NSColor.labelColor.withAlphaComponent(0.075)
        card.contentViewMargins = .zero
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        guard let cardContent = card.contentView else { return card }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        cardContent.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cardContent.topAnchor),
            stack.leadingAnchor.constraint(equalTo: cardContent.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cardContent.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: cardContent.bottomAnchor)
        ])

        for (index, row) in rows.enumerated() {
            let wrapper = NSView()
            wrapper.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(row)

            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: verticalPadding),
                row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -verticalPadding),
                row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16)
            ])

            stack.addArrangedSubview(wrapper)
            wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            if index < rows.count - 1 {
                let divider = NSBox()
                divider.boxType = .custom
                divider.borderWidth = 0
                divider.fillColor = NSColor.labelColor.withAlphaComponent(0.065)
                divider.translatesAutoresizingMaskIntoConstraints = false

                let dividerContainer = NSView()
                dividerContainer.translatesAutoresizingMaskIntoConstraints = false
                dividerContainer.addSubview(divider)
                NSLayoutConstraint.activate([
                    divider.topAnchor.constraint(equalTo: dividerContainer.topAnchor),
                    divider.bottomAnchor.constraint(equalTo: dividerContainer.bottomAnchor),
                    divider.leadingAnchor.constraint(equalTo: dividerContainer.leadingAnchor, constant: 16),
                    divider.trailingAnchor.constraint(equalTo: dividerContainer.trailingAnchor, constant: -16),
                    divider.heightAnchor.constraint(equalToConstant: 0.5)
                ])
                stack.addArrangedSubview(dividerContainer)
                dividerContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }

        return card
    }

    private func makeCardRow(title: String, subtitle: String?, trailingView: NSView) -> NSView {
        let subtitleLabel: NSTextField?
        if let subtitle {
            let label = NSTextField(labelWithString: subtitle)
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = .secondaryLabelColor
            subtitleLabel = label
        } else {
            subtitleLabel = nil
        }
        return makeCardRow(title: title, subtitleLabel: subtitleLabel, trailingView: trailingView)
    }

    private func makeCardRow(title: String, subtitleLabel: NSTextField?, trailingView: NSView) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let leftView: NSView
        if let subtitleLabel {
            subtitleLabel.font = .systemFont(ofSize: 11.5)
            subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
            let vStack = NSStackView(views: [titleLabel, subtitleLabel])
            vStack.orientation = .vertical
            vStack.alignment = .leading
            vStack.spacing = 3
            vStack.translatesAutoresizingMaskIntoConstraints = false
            leftView = vStack
        } else {
            leftView = titleLabel
        }

        trailingView.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(leftView)
        container.addSubview(trailingView)

        NSLayoutConstraint.activate([
            leftView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            leftView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            leftView.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
            leftView.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),

            trailingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            trailingView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            trailingView.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
            trailingView.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
            trailingView.leadingAnchor.constraint(greaterThanOrEqualTo: leftView.trailingAnchor, constant: 14),

            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])

        return container
    }

    private func makeMetricTile(title: String, valueLabel: NSTextField) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11.5)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .center
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeVerticalHairline() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        box.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return box
    }

    private func makeUniformButton(title: String, action: Selector, isDestructive: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.translatesAutoresizingMaskIntoConstraints = false
        if isDestructive {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.systemRed,
                .paragraphStyle: paragraph
            ])
        }
        return button
    }

    // MARK: - State Sync

    private func syncHotKeyConflictState() {
        let conflicted = settings.hotKeyEnabled && (isHotKeyConflictedProvider?() == true)
        shortcutRecorder.hasConflict = conflicted
        if conflicted {
            hotKeySubtitleLabel.stringValue = "当前快捷键已被其他应用占用，请点击右侧重新录制"
            hotKeySubtitleLabel.textColor = .systemOrange
        } else {
            hotKeySubtitleLabel.stringValue = "点击右侧输入框即可录制任意组合键"
            hotKeySubtitleLabel.textColor = .secondaryLabelColor
        }
    }

    private func syncFromSettings() {
        shortcutRecorder.keyCode = settings.hotKeyCode
        shortcutRecorder.modifiers = settings.hotKeyModifiers
        shortcutRecorder.hasShortcut = settings.hotKeyEnabled
        syncHotKeyConflictState()

        if let idx = PopupPosition.allCases.firstIndex(of: settings.popupPosition) {
            positionSegmented.selectedSegment = idx
        }

        let currentCap = settings.maxHistoryCount
        capacityField.integerValue = currentCap
        capacityStepper.integerValue = currentCap

        saveImagesSwitch.state = settings.saveImages ? .on : .off
        showPreviewSwitch.state = settings.showPreview ? .on : .off
        autoPasteSwitch.state = settings.autoPaste ? .on : .off
        pasteWithoutFormattingSwitch.state = settings.pasteWithoutFormatting ? .on : .off
        showMenuBarIconSwitch.state = settings.showMenuBarIcon ? .on : .off
        launchAtLoginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off

        let trusted = PasteService.isAccessibilityTrusted(prompt: false)
        accessSubtitleLabel.stringValue = trusted ? "已授权，选中条目将自动粘贴" : "未授权，当前仅复制到剪贴板"
        accessSubtitleLabel.textColor = trusted ? .systemGreen : .systemOrange
    }

    private func refreshStats() {
        ramValueLabel.stringValue = MemoryMetrics.formattedFootprint()
        countValueLabel.stringValue = "\(historyStore.totalCount()) 条"

        statsGeneration &+= 1
        let expectedGen = statsGeneration
        let imageStore = self.imageStore
        let historyStore = self.historyStore
        statsQueue.async { [weak self] in
            let totalDiskBytes = imageStore.diskUsageBytes() + historyStore.databaseDiskUsageBytes()
            let formatted = ByteCountFormatter.string(fromByteCount: totalDiskBytes, countStyle: .file)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.statsGeneration == expectedGen else { return }
                self.diskValueLabel.stringValue = formatted
            }
        }
    }

    // MARK: - Actions

    @objc private func positionChanged() {
        let idx = positionSegmented.selectedSegment
        guard idx >= 0, idx < PopupPosition.allCases.count else { return }
        settings.popupPosition = PopupPosition.allCases[idx]
    }

    @objc private func capacityFieldCommitted() {
        applyCapacity(capacityField.integerValue)
        window?.makeFirstResponder(nil)
    }

    @objc private func capacityStepperChanged() {
        applyCapacity(capacityStepper.integerValue)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === capacityField {
            applyCapacity(capacityField.integerValue)
        }
    }

    private func applyCapacity(_ rawValue: Int) {
        let clamped = max(10, min(rawValue, 5000))
        settings.maxHistoryCount = clamped
        capacityField.integerValue = clamped
        capacityStepper.integerValue = clamped

        let pruned = historyStore.pruneOverflow(maxUnpinned: clamped)
        for media in pruned {
            imageStore.deleteFiles(imageFilename: media.imageFilename, thumbnailFilename: media.thumbnailFilename)
        }
        refreshStats()
        onHistoryPruned?()
    }

    @objc private func switchChanged() {
        settings.saveImages = (saveImagesSwitch.state == .on)
        settings.showPreview = (showPreviewSwitch.state == .on)
        settings.autoPaste = (autoPasteSwitch.state == .on)
        settings.pasteWithoutFormatting = (pasteWithoutFormattingSwitch.state == .on)
        let showIcon = (showMenuBarIconSwitch.state == .on)
        if settings.showMenuBarIcon != showIcon {
            settings.showMenuBarIcon = showIcon
            onMenuBarIconVisibilityChanged?(showIcon)
        }
    }

    @objc private func launchAtLoginChanged() {
        do {
            if launchAtLoginSwitch.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
    }

    @objc private func openAccessibilityClicked() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        PasteService.openAccessibilitySettings()
    }

    @objc private func refreshStatsClicked() {
        syncFromSettings()
        refreshStats()
    }

    @objc private func purgeCacheClicked() {
        imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
        refreshStats()
    }

    @objc private func clearAllClicked() {
        let total = historyStore.totalCount()
        guard total > 0 else {
            imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
            refreshStats()
            return
        }

        let pinned = historyStore.pinnedCount()
        let alert = NSAlert()
        alert.alertStyle = .warning

        if pinned > 0 {
            alert.messageText = "清空剪贴板历史"
            alert.informativeText = "当前共有 \(total) 条记录（其中 \(pinned) 条已收藏）。请选择要清空的范围："
            alert.addButton(withTitle: "仅清空未收藏")
            alert.addButton(withTitle: "全部清空（含收藏）")
            alert.addButton(withTitle: "取消")
        } else {
            alert.messageText = "确认清空全部 \(total) 条历史记录？"
            alert.informativeText = "此操作不可撤销，已保存的本地图片缓存也会一并删除。"
            alert.addButton(withTitle: "清空历史")
            alert.addButton(withTitle: "取消")
        }

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if pinned > 0 {
                if response == .alertFirstButtonReturn {
                    self.performClear(includePinned: false)
                } else if response == .alertSecondButtonReturn {
                    self.performClear(includePinned: true)
                }
            } else {
                if response == .alertFirstButtonReturn {
                    self.performClear(includePinned: true)
                }
            }
        }

        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: handleResponse)
        } else {
            handleResponse(alert.runModal())
        }
    }

    private func performClear(includePinned: Bool) {
        onBeforeDestructiveClear?()
        if includePinned {
            let result = historyStore.clearAllWithStatus()
            if result.succeeded {
                imageStore.deleteAllFiles()
            } else {
                for media in result.deletedMedia {
                    imageStore.deleteFiles(imageFilename: media.imageFilename, thumbnailFilename: media.thumbnailFilename)
                }
            }
        } else {
            let deleted = historyStore.clearUnpinned()
            for media in deleted {
                imageStore.deleteFiles(imageFilename: media.imageFilename, thumbnailFilename: media.thumbnailFilename)
            }
        }
        imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
        refreshStats()
        onHistoryPruned?()
    }

    @objc private func openReleasesPageClicked() {
        NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
    }

    @objc private func checkForUpdatesClicked() {
        guard !isCheckingUpdate else { return }
        updateCheckGeneration &+= 1
        let expectedGen = updateCheckGeneration
        isCheckingUpdate = true
        checkUpdateButton.isEnabled = false
        checkUpdateButton.title = "检查中…"
        updateStatusLabel.textColor = .secondaryLabelColor
        updateStatusLabel.stringValue = "正在连接 GitHub…"

        UpdateChecker.checkForUpdates { [weak self] result in
            guard let self, self.updateCheckGeneration == expectedGen else { return }
            self.isCheckingUpdate = false
            self.checkUpdateButton.isEnabled = true
            self.checkUpdateButton.title = "检查更新"

            switch result {
            case .upToDate:
                self.updateStatusLabel.textColor = .systemGreen
                self.updateStatusLabel.stringValue = "已是最新版本"

            case let .updateAvailable(latestVersion, releaseURL, releaseNotes):
                self.updateStatusLabel.textColor = .controlAccentColor
                self.updateStatusLabel.stringValue = "发现新版本 v\(latestVersion)"

                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = "发现新版本 ClipLite v\(latestVersion)"
                var info = "当前版本为 v\(UpdateChecker.currentVersion)。"
                if !releaseNotes.isEmpty {
                    info += "\n\n\(releaseNotes)"
                }
                alert.informativeText = info
                alert.addButton(withTitle: "前往下载")
                alert.addButton(withTitle: "稍后再说")

                let handleChoice: (NSApplication.ModalResponse) -> Void = { response in
                    if response == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(releaseURL)
                    }
                }
                if let win = self.window, win.isVisible {
                    alert.beginSheetModal(for: win, completionHandler: handleChoice)
                } else {
                    handleChoice(alert.runModal())
                }

            case let .failed(message):
                self.updateStatusLabel.textColor = .systemOrange
                self.updateStatusLabel.stringValue = "检查失败"

                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "检查更新失败"
                alert.informativeText = message
                alert.addButton(withTitle: "打开 GitHub 发布页")
                alert.addButton(withTitle: "关闭")

                let handleChoice: (NSApplication.ModalResponse) -> Void = { response in
                    if response == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
                    }
                }
                if let win = self.window, win.isVisible {
                    alert.beginSheetModal(for: win, completionHandler: handleChoice)
                } else {
                    handleChoice(alert.runModal())
                }
            }
        }
    }

    @objc private func quitAppClicked() {
        NSApp.terminate(nil)
    }
}
