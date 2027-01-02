import AppKit
import ApplicationServices
import Carbon
import Foundation

public enum PasteOutcome: Equatable {
    case pastedAutomatically
    case copiedOnlyNeedsAccessibility
    case copiedOnlyBySetting
    case copiedOnlyNoTarget
    case failed
}

public protocol PasteboardWriting: AnyObject {
    var changeCount: Int { get }
    @discardableResult func clearContents() -> Int
    @discardableResult func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
    @discardableResult func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: PasteboardWriting {}

public final class PasteService {
    private let imageStore: ImageStore
    private let historyStore: HistoryStore
    private let monitor: ClipboardMonitor
    private let settings: AppSettings
    private let pasteboardProvider: () -> PasteboardWriting
    private let frontmostPIDProvider: () -> pid_t?
    private let accessibilityChecker: () -> Bool
    private let commandVSender: () -> Void

    private var currentOperationID: UInt64 = 0

    public init(
        imageStore: ImageStore,
        historyStore: HistoryStore,
        monitor: ClipboardMonitor,
        settings: AppSettings = .shared,
        pasteboardProvider: @escaping () -> PasteboardWriting = { NSPasteboard.general },
        frontmostPIDProvider: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        accessibilityChecker: @escaping () -> Bool = { PasteService.isAccessibilityTrusted(prompt: false) },
        commandVSender: (() -> Void)? = nil
    ) {
        self.imageStore = imageStore
        self.historyStore = historyStore
        self.monitor = monitor
        self.settings = settings
        self.pasteboardProvider = pasteboardProvider
        self.frontmostPIDProvider = frontmostPIDProvider
        self.accessibilityChecker = accessibilityChecker
        self.commandVSender = commandVSender ?? { PasteService.sendCommandV() }
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Writes the selected item back to NSPasteboard without decoding full bitmaps into RAM,
    /// bumps its recency timestamp, and optionally triggers Cmd+V once the previous app regains focus.
    @discardableResult
    public func selectAndPaste(
        item: ClipItem,
        restoreApp: NSRunningApplication?,
        forceCopyOnly: Bool = false,
        overridePlainText: Bool? = nil
    ) -> PasteOutcome {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let validTargetPID: pid_t?
        if let restoreApp,
           !restoreApp.isTerminated,
           restoreApp.processIdentifier != selfPID {
            validTargetPID = restoreApp.processIdentifier
        } else {
            validTargetPID = nil
        }

        return selectAndPaste(
            item: item,
            targetPID: validTargetPID,
            activateTarget: {
                if let restoreApp, !restoreApp.isTerminated, restoreApp.processIdentifier != selfPID {
                    return restoreApp.activate(options: [])
                } else {
                    NSApp.hide(nil)
                    return false
                }
            },
            forceCopyOnly: forceCopyOnly,
            overridePlainText: overridePlainText
        )
    }

    /// Testable core paste entry point with explicit target PID and activation closure.
    @discardableResult
    public func selectAndPaste(
        item: ClipItem,
        targetPID: pid_t?,
        activateTarget: () -> Bool,
        forceCopyOnly: Bool = false,
        overridePlainText: Bool? = nil
    ) -> PasteOutcome {
        // Invalidate any previously queued auto-paste immediately.
        currentOperationID &+= 1
        let opID = currentOperationID

        // Hydrate full content from SQLite on demand when list holds lightweight summary items.
        let fullItem: ClipItem
        if item.kind == .text && item.textContent == nil && item.htmlContent == nil && item.rtfData == nil {
            fullItem = historyStore.fetchFullItem(id: item.id) ?? item
        } else {
            fullItem = item
        }

        let pasteboard = pasteboardProvider()
        let stripFormatting = overridePlainText ?? settings.pasteWithoutFormatting
        let wrote = Self.writeItem(fullItem, to: pasteboard, imageStore: imageStore, stripFormatting: stripFormatting)
        guard wrote else { return .failed }

        let writtenChangeCount = pasteboard.changeCount
        monitor.markInternalWrite(changeCount: writtenChangeCount)
        historyStore.bumpItem(id: fullItem.id)

        // Restore focus to the previous app right after our popup closes.
        let activated = activateTarget()

        if forceCopyOnly || !settings.autoPaste {
            return .copiedOnlyBySetting
        }

        guard accessibilityChecker() else {
            return .copiedOnlyNeedsAccessibility
        }

        guard let targetPID, activated else {
            return .copiedOnlyNoTarget
        }

        // Wait until the target app is actually frontmost (polling every 15ms up to 260ms).
        // Never blindly fire Cmd+V on timeout, target change, clipboard change, or superseded operation.
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + 260_000_000
        sendCommandVWhenReady(
            targetPID: targetPID,
            writtenChangeCount: writtenChangeCount,
            operationID: opID,
            deadlineUptimeNs: deadlineNs
        )
        return .pastedAutomatically
    }

    private func sendCommandVWhenReady(
        targetPID: pid_t,
        writtenChangeCount: Int,
        operationID: UInt64,
        deadlineUptimeNs: UInt64
    ) {
        guard operationID == currentOperationID else { return }
        guard pasteboardProvider().changeCount == writtenChangeCount else { return }
        guard DispatchTime.now().uptimeNanoseconds < deadlineUptimeNs else { return }

        if frontmostPIDProvider() == targetPID {
            // Brief settle pause after window activation before synthesizing Cmd+V,
            // followed by a final verification of monotonic deadline, frontmost app, clipboard, and operation ID.
            let settleHardCapNs = deadlineUptimeNs + 40_000_000
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                guard let self else { return }
                guard DispatchTime.now().uptimeNanoseconds <= settleHardCapNs else { return }
                guard operationID == self.currentOperationID else { return }
                guard self.pasteboardProvider().changeCount == writtenChangeCount else { return }
                guard self.frontmostPIDProvider() == targetPID else { return }
                self.commandVSender()
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            self?.sendCommandVWhenReady(
                targetPID: targetPID,
                writtenChangeCount: writtenChangeCount,
                operationID: operationID,
                deadlineUptimeNs: deadlineUptimeNs
            )
        }
    }

    /// Builds a single NSPasteboardItem carrying all desired text flavors (`public.html`, `public.rtf`,
    /// `public.utf8-plain-text`) so browsers and rich editors (e.g., WeChat Official Account editor)
    /// reliably receive UTF-8 HTML markup alongside plain-text fallback.
    public static func buildTextPasteboardItem(for item: ClipItem, stripFormatting: Bool) -> NSPasteboardItem? {
        guard item.kind == .text else { return nil }
        let pbItem = NSPasteboardItem()
        var wroteAny = false

        if !stripFormatting {
            if let html = item.htmlContent {
                let normalizedHTML = ensureUTF8Charset(in: html)
                if let htmlData = normalizedHTML.data(using: .utf8) {
                    pbItem.setData(htmlData, forType: .html)
                    wroteAny = true
                }
            }
            if let rtf = item.rtfData, !rtf.isEmpty {
                pbItem.setData(rtf, forType: .rtf)
                wroteAny = true
            }
        }

        if let text = item.textContent {
            pbItem.setString(text, forType: .string)
            wroteAny = true
        }

        return wroteAny ? pbItem : nil
    }

    /// Checks which paths in a Finder file item still exist on disk before batch pasting.
    public static func inspectFileAvailability(for item: ClipItem) -> (existing: [String], missing: [String]) {
        guard item.kind == .file else { return ([], []) }
        var existing: [String] = []
        var missing: [String] = []
        let fm = FileManager.default
        for path in item.filePaths {
            if fm.fileExists(atPath: path) {
                existing.append(path)
            } else {
                missing.append(path)
            }
        }
        return (existing, missing)
    }

    @discardableResult
    public static func writeItem(
        _ item: ClipItem,
        to pasteboard: PasteboardWriting,
        imageStore: ImageStore,
        stripFormatting: Bool
    ) -> Bool {
        // Prepare and validate payload completely BEFORE clearing the existing pasteboard,
        // so missing image files or empty items never wipe the user's current clipboard.
        switch item.kind {
        case .text:
            guard let pbItem = buildTextPasteboardItem(for: item, stripFormatting: stripFormatting) else {
                return false
            }
            pasteboard.clearContents()
            return pasteboard.writeObjects([pbItem])

        case .image:
            guard let filename = item.imageFilename else { return false }
            return autoreleasepool {
                guard let loaded = imageStore.loadOriginalImageData(imageFilename: filename),
                      !loaded.data.isEmpty else {
                    return false
                }
                pasteboard.clearContents()
                return pasteboard.setData(loaded.data, forType: loaded.pasteboardType)
            }

        case .file:
            let existingURLs = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) as NSURL }
            guard !existingURLs.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(existingURLs)
        }
    }

    public static func ensureUTF8Charset(in html: String) -> String {
        let scanPrefix = String(html.prefix(4096))
        if scanPrefix.lowercased().contains("charset=") {
            return html
        }
        let metaTag = "<meta charset=\"utf-8\">"
        if let headMatch = scanPrefix.range(of: "<head\\b[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: metaTag, at: headMatch.upperBound)
            return copy
        }
        if let htmlMatch = scanPrefix.range(of: "<html\\b[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "<head>\(metaTag)</head>", at: htmlMatch.upperBound)
            return copy
        }
        if let doctypeMatch = scanPrefix.range(of: "<!doctype\\b[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: metaTag, at: doctypeMatch.upperBound)
            return copy
        }
        return metaTag + html
    }

    private static func sendCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
