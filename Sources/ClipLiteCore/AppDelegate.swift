import AppKit
import Foundation

public final class ClipLiteAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var imageStore: ImageStore!
    private var historyStore: HistoryStore!
    private var monitor: ClipboardMonitor!
    private var pasteService: PasteService!
    private var hotKeyManager: HotKeyManager!
    private var popupController: PopupPanelController!
    private var preferencesController: PreferencesWindowController?

    private var hasShownAccessibilityHint = false
    private var hotKeyRegisteredSuccessfully = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        do {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let baseDir = appSupport.appendingPathComponent("ClipLite", isDirectory: true)
            let dbURL = baseDir.appendingPathComponent("history.sqlite")

            imageStore = try ImageStore(baseDirectory: baseDir)
            historyStore = try HistoryStore(databaseURL: dbURL)
        } catch {
            let alert = NSAlert()
            alert.messageText = "ClipLite 初始化存储失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        let settings = AppSettings.shared

        monitor = ClipboardMonitor(historyStore: historyStore, imageStore: imageStore, settings: settings)
        pasteService = PasteService(
            imageStore: imageStore,
            historyStore: historyStore,
            monitor: monitor,
            settings: settings
        )

        popupController = PopupPanelController(
            historyStore: historyStore,
            imageStore: imageStore,
            pasteService: pasteService,
            settings: settings
        )

        monitor.onHistoryChanged = { [weak self] in
            self?.popupController.refreshIfVisible()
        }

        popupController.onOpenPreferences = { [weak self] in
            self?.openPreferencesWindow()
        }

        popupController.onQuitRequested = {
            NSApp.terminate(nil)
        }

        popupController.onAccessibilityPermissionNeeded = { [weak self] in
            self?.promptAccessibilityOnceIfNeeded()
        }

        popupController.onClearUnpinnedRequested = { [weak self] in
            self?.confirmAndClearUnpinned()
        }

        popupController.onPasteFailed = { [weak self] item in
            self?.showPasteFailedAlert(for: item)
        }

        hotKeyManager = HotKeyManager { [weak self] in
            self?.togglePopupFromHotKey()
        }
        if settings.hotKeyEnabled {
            hotKeyRegisteredSuccessfully = hotKeyManager.register(
                keyCode: settings.hotKeyCode,
                modifiers: settings.hotKeyModifiers
            )
        } else {
            hotKeyRegisteredSuccessfully = false
        }

        applyMenuBarIconVisibility(settings.showMenuBarIcon)
        monitor.start()
    }

    private func openPreferencesWindow() {
        getOrCreatePreferencesController().showAndRefresh()
    }

    private func getOrCreatePreferencesController() -> PreferencesWindowController {
        if let existing = preferencesController {
            return existing
        }
        let settings = AppSettings.shared
        let prefs = PreferencesWindowController(
            settings: settings,
            historyStore: historyStore,
            imageStore: imageStore
        )

        prefs.isHotKeyConflictedProvider = { [weak self] in
            guard let self else { return false }
            return AppSettings.shared.hotKeyEnabled && !self.hotKeyRegisteredSuccessfully
        }

        prefs.onHotKeyChanged = { [weak self] keyCode, modifiers in
            guard let self else { return false }
            let ok = self.hotKeyManager.register(keyCode: keyCode, modifiers: modifiers)
            if ok {
                settings.hotKeyEnabled = true
                settings.hotKeyCode = keyCode
                settings.hotKeyModifiers = modifiers
                self.hotKeyRegisteredSuccessfully = true
                self.updateStatusItemTooltip()
                return true
            } else {
                // Restore previously working hotkey if new combo conflicted with another app.
                if settings.hotKeyEnabled {
                    let restored = self.hotKeyManager.register(
                        keyCode: settings.hotKeyCode,
                        modifiers: settings.hotKeyModifiers
                    )
                    self.hotKeyRegisteredSuccessfully = restored
                } else {
                    self.hotKeyManager.unregister()
                    self.hotKeyRegisteredSuccessfully = false
                }
                self.updateStatusItemTooltip()
                return false
            }
        }

        prefs.onHotKeyCleared = { [weak self] in
            guard let self else { return }
            settings.hotKeyEnabled = false
            self.hotKeyManager.unregister()
            self.hotKeyRegisteredSuccessfully = false
            self.updateStatusItemTooltip()
        }

        prefs.onHotKeyRecordingChanged = { [weak self] isRecording in
            guard let self else { return }
            if isRecording {
                self.hotKeyManager.unregister()
            } else {
                let settings = AppSettings.shared
                if settings.hotKeyEnabled {
                    self.hotKeyRegisteredSuccessfully = self.hotKeyManager.register(
                        keyCode: settings.hotKeyCode,
                        modifiers: settings.hotKeyModifiers
                    )
                } else {
                    self.hotKeyManager.unregister()
                    self.hotKeyRegisteredSuccessfully = false
                }
                self.updateStatusItemTooltip()
            }
        }

        prefs.onMenuBarIconVisibilityChanged = { [weak self] visible in
            self?.applyMenuBarIconVisibility(visible)
        }

        prefs.onBeforeDestructiveClear = { [weak self] in
            self?.monitor.drainCaptureQueueSync()
            self?.monitor.skipCurrentPasteboardChangeCount()
        }

        prefs.onHistoryPruned = { [weak self] in
            self?.popupController.refreshIfVisible()
        }

        prefs.onWindowClosed = { [weak self, weak prefs] in
            // Defer release to the next runloop turn so NSWindow finishes its close teardown safely.
            DispatchQueue.main.async {
                guard let self, let prefs, self.preferencesController === prefs else { return }
                guard prefs.window?.isVisible != true else { return }
                prefs.window?.delegate = nil
                self.preferencesController = nil
            }
        }

        preferencesController = prefs
        return prefs
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // When the menu bar icon is hidden (or if the user forgot their hotkey), reopening ClipLite.app
        // from Applications or Spotlight opens Settings so the user can never be locked out.
        openPreferencesWindow()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
        hotKeyManager?.unregister()
        imageStore?.purgeTransientCaches(purgeThumbnailsImmediately: true)
    }

    // MARK: - Main Menu (Standard Edit Shortcuts for Text Fields)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // AppKit requires index 0 to be the application menu container.
        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = NSMenu(title: "ClipLite")
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Status Bar

    private func applyMenuBarIconVisibility(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                setupStatusItem()
            } else {
                updateStatusItemTooltip()
            }
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipLite")
            icon?.isTemplate = true
            button.image = icon
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusItemTooltip()
    }

    private func updateStatusItemTooltip() {
        guard let button = statusItem?.button else { return }
        if !AppSettings.shared.hotKeyEnabled {
            button.toolTip = "ClipLite（未设置快捷键）"
            return
        }
        let shortcut = HotKeyManager.formatShortcut(
            keyCode: AppSettings.shared.hotKeyCode,
            modifiers: AppSettings.shared.hotKeyModifiers
        )
        if hotKeyRegisteredSuccessfully {
            button.toolTip = "ClipLite（快捷键：\(shortcut)）"
        } else {
            button.toolTip = "ClipLite（快捷键 \(shortcut) 已被占用，请在设置中修改）"
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopupFromStatusItem()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            togglePopupFromStatusItem()
        }
    }

    private func togglePopupFromStatusItem() {
        let frame = statusItem?.button?.window?.frame
        popupController.toggle(statusItemFrame: frame)
    }

    private func togglePopupFromHotKey() {
        let frame = statusItem?.button?.window?.frame
        popupController.toggle(statusItemFrame: frame)
    }

    private func showStatusMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let openTitle: String
        if !AppSettings.shared.hotKeyEnabled {
            openTitle = "打开剪贴板（未设置快捷键）"
        } else {
            let shortcut = HotKeyManager.formatShortcut(
                keyCode: AppSettings.shared.hotKeyCode,
                modifiers: AppSettings.shared.hotKeyModifiers
            )
            openTitle = hotKeyRegisteredSuccessfully
                ? "打开剪贴板（\(shortcut)）"
                : "打开剪贴板（快捷键 \(shortcut) 冲突）"
        }
        let openItem = NSMenuItem(title: openTitle, action: #selector(menuOpenPopup), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let prefsItem = NSMenuItem(title: "偏好设置…", action: #selector(menuOpenPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let hideIconItem = NSMenuItem(title: "隐藏菜单栏图标", action: #selector(menuHideStatusItem), keyEquivalent: "")
        hideIconItem.target = self
        menu.addItem(hideIconItem)

        menu.addItem(.separator())

        let clearItem = NSMenuItem(title: "清空历史记录（保留收藏）", action: #selector(menuClearUnpinned), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ClipLite", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuOpenPopup() {
        togglePopupFromStatusItem()
    }

    @objc private func menuOpenPreferences() {
        openPreferencesWindow()
    }

    @objc private func menuHideStatusItem() {
        AppSettings.shared.showMenuBarIcon = false
        preferencesController?.refreshIfVisible()
        // Defer removal to the next runloop turn so the currently active status menu finishes closing cleanly.
        DispatchQueue.main.async { [weak self] in
            self?.applyMenuBarIconVisibility(false)
        }
    }

    @objc private func menuClearUnpinned() {
        confirmAndClearUnpinned()
    }

    private func confirmAndClearUnpinned() {
        let total = historyStore.totalCount()
        let pinned = historyStore.pinnedCount()
        let unpinned = max(0, total - pinned)
        guard unpinned > 0 else {
            imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "确认清空 \(unpinned) 条历史记录？"
            if pinned > 0 {
                alert.informativeText = "已收藏的 \(pinned) 条记录将会保留，其余未收藏条目及对应本地图片缓存将被永久删除，此操作不可撤销。"
            } else {
                alert.informativeText = "全部历史记录及已保存的本地图片缓存将被永久删除，此操作不可撤销。"
            }
            let clearBtn = alert.addButton(withTitle: "清空历史")
            clearBtn.hasDestructiveAction = true
            clearBtn.keyEquivalent = ""
            let cancelBtn = alert.addButton(withTitle: "取消")
            cancelBtn.keyEquivalent = "\u{1b}"

            if alert.runModal() == .alertFirstButtonReturn {
                self.monitor.drainCaptureQueueSync()
                self.monitor.skipCurrentPasteboardChangeCount()
                let deleted = self.historyStore.clearUnpinned()
                for media in deleted {
                    self.imageStore.deleteFiles(imageFilename: media.imageFilename, thumbnailFilename: media.thumbnailFilename)
                }
                self.imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
                self.popupController.refreshIfVisible()
                self.preferencesController?.refreshIfVisible()
            }
        }
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func showPasteFailedAlert(for item: ClipItem) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "无法写入所选剪贴板条目"
            switch item.kind {
            case .image:
                alert.informativeText = "该图片的本地缓存文件已丢失，当前系统剪贴板内容未被改动。"
            case .file:
                alert.informativeText = "原文件已被移动或删除，当前系统剪贴板内容未被改动。"
            case .text:
                alert.informativeText = "无法读取该条目的文本内容，当前系统剪贴板内容未被改动。"
            }
            alert.addButton(withTitle: "好的")
            alert.runModal()
        }
    }

    private func promptAccessibilityOnceIfNeeded() {
        guard !hasShownAccessibilityHint else { return }
        hasShownAccessibilityHint = true

        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "需要辅助功能权限以自动粘贴"
            alert.informativeText = "所选内容已复制到剪贴板。如需在选中历史记录后自动粘贴到当前应用，请前往 系统设置 → 隐私与安全性 → 辅助功能 并勾选 ClipLite。"
            alert.addButton(withTitle: "前往系统设置")
            alert.addButton(withTitle: "暂不开启")
            if alert.runModal() == .alertFirstButtonReturn {
                _ = PasteService.isAccessibilityTrusted(prompt: true)
                PasteService.openAccessibilitySettings()
            }
        }
    }
}
