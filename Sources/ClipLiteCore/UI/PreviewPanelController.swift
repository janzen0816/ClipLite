import AppKit
import Foundation
import QuickLookThumbnailing

private final class PreviewBorderBox: NSBox {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Floating non-activating side preview panel for images, full scrollable text, and file paths.
/// - Matches the history panel height for text previews with an overlay vertical scrollbar so full articles can be read cleanly.
/// - Explicitly clears NSImageView.image and text content on hide so zero decoded bitmaps remain referenced.
public final class PreviewPanelController {
    private let panel: NSPanel
    private let effectView: NSVisualEffectView
    private let imageView: NSImageView
    private let fileCoverContainer: NSBox
    private let fileCoverImageView: NSImageView
    private let textScrollView: NSScrollView
    private let textView: NSTextView
    private let metaLabel: NSTextField
    private let textTopToEffectConstraint: NSLayoutConstraint
    private let textTopToCoverConstraint: NSLayoutConstraint
    private let textFixedHeightConstraint: NSLayoutConstraint

    private let imageStore: ImageStore
    private let historyStore: HistoryStore
    private let stateLock = NSLock()
    private var currentItemID: UUID?
    private var currentAnchorFrame: NSRect = .zero
    private var previewGeneration: UInt64 = 0
    private var activeQLRequest: QLThumbnailGenerator.Request?
    private let previewLoadQueue = DispatchQueue(label: "dev.cliplite.preview.load", qos: .userInteractive)

    public init(imageStore: ImageStore, historyStore: HistoryStore) {
        self.imageStore = imageStore
        self.historyStore = historyStore

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Allow mouse wheel scrolling inside the preview panel without stealing focus from the main popup.
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = panel

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = PopupPanelController.makeRoundedMaskImage(cornerRadius: 12)
        self.effectView = effect

        let borderBox = PreviewBorderBox()
        borderBox.boxType = .custom
        borderBox.fillColor = .clear
        borderBox.cornerRadius = 12
        borderBox.borderWidth = 0.75
        borderBox.borderColor = NSColor.labelColor.withAlphaComponent(0.12)
        borderBox.contentViewMargins = .zero
        borderBox.translatesAutoresizingMaskIntoConstraints = false

        let imgView = NSImageView()
        imgView.imageScaling = .scaleProportionallyDown
        imgView.imageAlignment = .alignCenter
        imgView.translatesAutoresizingMaskIntoConstraints = false
        imgView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imgView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imgView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        imgView.setContentHuggingPriority(.defaultLow, for: .vertical)
        imgView.wantsLayer = true
        imgView.layer?.cornerRadius = 6
        imgView.layer?.masksToBounds = true
        self.imageView = imgView

        let coverBox = NSBox()
        coverBox.boxType = .custom
        coverBox.isTransparent = false
        coverBox.cornerRadius = 8
        coverBox.fillColor = NSColor.labelColor.withAlphaComponent(0.035)
        coverBox.borderWidth = 0.5
        coverBox.borderColor = NSColor.labelColor.withAlphaComponent(0.08)
        coverBox.contentViewMargins = .zero
        coverBox.translatesAutoresizingMaskIntoConstraints = false
        coverBox.isHidden = true
        self.fileCoverContainer = coverBox

        let coverImg = NSImageView()
        coverImg.imageScaling = .scaleProportionallyDown
        coverImg.imageAlignment = .alignCenter
        coverImg.translatesAutoresizingMaskIntoConstraints = false
        coverImg.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverImg.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        coverImg.setContentHuggingPriority(.defaultLow, for: .horizontal)
        coverImg.setContentHuggingPriority(.defaultLow, for: .vertical)
        coverImg.wantsLayer = true
        coverImg.layer?.cornerRadius = 5
        coverImg.layer?.masksToBounds = true
        self.fileCoverImageView = coverImg

        if let coverContent = coverBox.contentView {
            coverContent.addSubview(coverImg)
            NSLayoutConstraint.activate([
                coverImg.topAnchor.constraint(equalTo: coverContent.topAnchor, constant: 6),
                coverImg.leadingAnchor.constraint(equalTo: coverContent.leadingAnchor, constant: 6),
                coverImg.trailingAnchor.constraint(equalTo: coverContent.trailingAnchor, constant: -6),
                coverImg.bottomAnchor.constraint(equalTo: coverContent.bottomAnchor, constant: -6)
            ])
        }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        self.textScrollView = scroll

        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 13)
        tv.textColor = .labelColor
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = tv
        self.textView = tv

        let metaDivider = NSBox()
        metaDivider.boxType = .custom
        metaDivider.borderWidth = 0
        metaDivider.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
        metaDivider.translatesAutoresizingMaskIntoConstraints = false

        let meta = NSTextField(labelWithString: "")
        meta.font = .systemFont(ofSize: 11.5)
        meta.textColor = NSColor.labelColor.withAlphaComponent(0.82)
        meta.lineBreakMode = .byTruncatingTail
        meta.maximumNumberOfLines = 1
        meta.cell?.usesSingleLineMode = true
        meta.cell?.truncatesLastVisibleLine = true
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        meta.translatesAutoresizingMaskIntoConstraints = false
        self.metaLabel = meta

        effect.addSubview(imgView)
        effect.addSubview(coverBox)
        effect.addSubview(scroll)
        effect.addSubview(metaDivider)
        effect.addSubview(meta)
        effect.addSubview(borderBox)

        let topToEffect = scroll.topAnchor.constraint(equalTo: effect.topAnchor, constant: 8)
        let topToCover = scroll.topAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: 6)
        let textCompactHeight = scroll.heightAnchor.constraint(equalToConstant: 74)
        self.textTopToEffectConstraint = topToEffect
        self.textTopToCoverConstraint = topToCover
        self.textFixedHeightConstraint = textCompactHeight

        NSLayoutConstraint.activate([
            borderBox.topAnchor.constraint(equalTo: effect.topAnchor),
            borderBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            borderBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            borderBox.bottomAnchor.constraint(equalTo: effect.bottomAnchor),

            imgView.topAnchor.constraint(equalTo: effect.topAnchor, constant: 10),
            imgView.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            imgView.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            imgView.bottomAnchor.constraint(equalTo: metaDivider.topAnchor, constant: -8),

            coverBox.topAnchor.constraint(equalTo: effect.topAnchor, constant: 10),
            coverBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            coverBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),

            topToEffect,
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: metaDivider.topAnchor, constant: -6),

            metaDivider.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            metaDivider.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            metaDivider.bottomAnchor.constraint(equalTo: meta.topAnchor, constant: -6),
            metaDivider.heightAnchor.constraint(equalToConstant: 0.5),

            meta.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            meta.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
            meta.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -7),
            meta.heightAnchor.constraint(equalToConstant: 15)
        ])

        panel.contentView = effect
    }

    public func showPreview(for item: ClipItem, beside anchorFrame: NSRect) {
        cancelActiveQLRequest()
        currentItemID = item.id
        currentAnchorFrame = anchorFrame
        let expectedGen = bumpPreviewGeneration()
        fileCoverImageView.image = nil
        setFileCoverVisible(false)

        switch item.kind {
        case .image:
            guard let filename = item.imageFilename else {
                hideAndRelease()
                return
            }
            textScrollView.isHidden = true
            imageView.isHidden = false
            imageView.image = nil

            let targetScreen = Self.resolveScreen(for: anchorFrame)
            let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let backingScale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
            let maxPreviewPixels = Int(ceil(560.0 * backingScale))

            let targetSize = Self.computeImagePanelSize(
                width: item.imageWidth,
                height: item.imageHeight,
                anchorFrame: anchorFrame,
                visibleFrame: visible,
                backingScale: backingScale
            )
            metaLabel.stringValue = "\(item.imageFormatLabel) · \(item.formattedImageMeta) · \(Self.relativeTimeString(from: item.lastUsedAt))"
            positionPanel(size: targetSize, beside: anchorFrame, preserveHeightOnWidthClamp: false)
            panel.orderFront(nil)

            let expectedID = item.id
            previewLoadQueue.async { [weak self] in
                guard let self else { return }
                let loaded = self.imageStore.loadPreviewImage(
                    imageFilename: filename,
                    maxPixelSize: maxPreviewPixels,
                    backingScale: backingScale
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                    self.imageView.image = loaded
                }
            }

        case .text:
            imageView.image = nil
            imageView.isHidden = true
            textScrollView.isHidden = false

            let formatTag = item.hasRichFormatting ? "富文本" : "纯文本"
            let relativeTime = Self.relativeTimeString(from: item.lastUsedAt)
            metaLabel.stringValue = "\(formatTag) · \(item.textLength) 字符 · \(relativeTime)"

            let expectedID = item.id
            if let inlineText = item.textContent {
                let attributed = makePreviewAttributedText(inlineText)
                applyAttributedPreview(attributed)
                metaLabel.stringValue = "\(formatTag) · \(inlineText.count) 字符 · \(relativeTime)"
                let dynamicSize = computeTextPanelSize(for: attributed, anchorFrame: anchorFrame)
                positionPanel(size: dynamicSize, beside: anchorFrame, preserveHeightOnWidthClamp: true)
                panel.orderFront(nil)
            } else {
                textView.string = ""
                let initialSize = NSSize(width: 360, height: anchorFrame.height)
                positionPanel(size: initialSize, beside: anchorFrame, preserveHeightOnWidthClamp: true)
                panel.orderFront(nil)
                previewLoadQueue.async { [weak self] in
                    guard let self else { return }
                    let fullItem = self.historyStore.fetchFullItem(id: expectedID)
                    let fullText = fullItem?.textContent ?? item.title
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                        let attributed = self.makePreviewAttributedText(fullText)
                        self.applyAttributedPreview(attributed)
                        self.metaLabel.stringValue = "\(formatTag) · \(fullText.count) 字符 · \(relativeTime)"
                        let dynamicSize = self.computeTextPanelSize(for: attributed, anchorFrame: self.currentAnchorFrame)
                        self.positionPanel(size: dynamicSize, beside: self.currentAnchorFrame, preserveHeightOnWidthClamp: true)
                    }
                }
            }

        case .file:
            imageView.image = nil
            imageView.isHidden = true
            textScrollView.isHidden = false

            let expectedID = item.id
            let paths = item.filePaths
            let relativeCopied = Self.relativeTimeString(from: item.lastUsedAt)
            let targetScreen = Self.resolveScreen(for: anchorFrame)
            let backingScale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
            let maxPreviewPixels = Int(ceil(560.0 * backingScale))

            metaLabel.stringValue = paths.count == 1
                ? "访达 · \(relativeCopied)"
                : "访达 · 共 \(paths.count) 项 · \(relativeCopied)"
            textView.string = ""
            if item.isSingleImageFile, item.imageWidth > 0, item.imageHeight > 0 {
                let dynamicSize = computeFileCoverPanelSize(
                    logicalWidth: CGFloat(item.imageWidth) / backingScale,
                    logicalHeight: CGFloat(item.imageHeight) / backingScale,
                    anchorFrame: anchorFrame
                )
                positionPanel(size: dynamicSize, beside: anchorFrame, preserveHeightOnWidthClamp: false)
            } else {
                let panelSize = NSSize(width: 360, height: anchorFrame.height)
                positionPanel(size: panelSize, beside: anchorFrame, preserveHeightOnWidthClamp: true)
            }
            panel.orderFront(nil)

            let qlMaxHeight = max(PopupPanelController.maxPopupHeight, anchorFrame.height) - 42
            let qlTargetSize = CGSize(width: 560, height: max(240, qlMaxHeight))
            previewLoadQueue.async { [weak self] in
                guard let self else { return }
                let summary = Self.buildFilePreview(
                    paths: paths,
                    copiedRelativeTime: relativeCopied,
                    isCancelled: { [weak self] in
                        guard let self else { return true }
                        return !self.isPreviewGenerationCurrent(expectedGen)
                    }
                )
                guard self.isPreviewGenerationCurrent(expectedGen) else { return }
                var standaloneImageCover: NSImage?
                var standaloneImageDims: (width: Int, height: Int)?
                var shouldRequestQuickLook = false
                var singleFileURL: URL?

                if paths.count == 1, let path = paths.first {
                    let url = URL(fileURLWithPath: path)
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                        singleFileURL = url
                        if ClipItem.isImageFilePath(path) {
                            standaloneImageDims = ImageStore.readUprightImageDimensions(at: url)
                            standaloneImageCover = ImageStore.loadStandaloneCoverImage(
                                at: url,
                                maxPixelSize: maxPreviewPixels,
                                backingScale: backingScale
                            )
                        } else {
                            shouldRequestQuickLook = true
                        }
                    }
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                    self.applyAttributedPreview(summary.attributedBody)
                    self.metaLabel.stringValue = summary.metaLine

                    if let cover = standaloneImageCover {
                        let logicalW = standaloneImageDims.map { CGFloat($0.width) / backingScale } ?? cover.size.width
                        let logicalH = standaloneImageDims.map { CGFloat($0.height) / backingScale } ?? cover.size.height
                        let dynamicSize = self.computeFileCoverPanelSize(
                            logicalWidth: logicalW,
                            logicalHeight: logicalH,
                            anchorFrame: self.currentAnchorFrame
                        )
                        self.fileCoverImageView.image = cover
                        self.setFileCoverVisible(true)
                        self.positionPanel(size: dynamicSize, beside: self.currentAnchorFrame, preserveHeightOnWidthClamp: false)
                    } else if shouldRequestQuickLook, let url = singleFileURL {
                        let fallbackSize = self.computeTextPanelSize(for: summary.attributedBody, anchorFrame: self.currentAnchorFrame)
                        self.positionPanel(size: fallbackSize, beside: self.currentAnchorFrame, preserveHeightOnWidthClamp: true)
                        self.requestQuickLookCover(
                            for: url,
                            expectedID: expectedID,
                            targetSize: qlTargetSize,
                            scale: backingScale
                        )
                    } else {
                        let dynamicSize = self.computeTextPanelSize(for: summary.attributedBody, anchorFrame: self.currentAnchorFrame)
                        self.positionPanel(size: dynamicSize, beside: self.currentAnchorFrame, preserveHeightOnWidthClamp: true)
                    }
                }
            }
        }
    }

    /// Returns true if `window` is this preview panel (used so clicking/scrolling inside the preview
    /// does not dismiss the main clipboard popup).
    public func ownsWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window === panel
    }

    /// Immediately clears any held image reference and text buffer, and hides the panel.
    public func hideAndRelease() {
        cancelActiveQLRequest()
        _ = bumpPreviewGeneration()
        currentItemID = nil
        imageView.image = nil
        fileCoverImageView.image = nil
        setFileCoverVisible(false)
        textView.string = ""
        metaLabel.stringValue = ""
        panel.orderOut(nil)
    }

    // MARK: - Helpers

    private func bumpPreviewGeneration() -> UInt64 {
        stateLock.withLock {
            previewGeneration &+= 1
            return previewGeneration
        }
    }

    private func isPreviewGenerationCurrent(_ expected: UInt64) -> Bool {
        stateLock.withLock { previewGeneration == expected }
    }

    private func setFileCoverVisible(_ visible: Bool) {
        fileCoverContainer.isHidden = !visible
        if visible {
            textTopToEffectConstraint.isActive = false
            textFixedHeightConstraint.isActive = true
            textTopToCoverConstraint.isActive = true
        } else {
            textTopToCoverConstraint.isActive = false
            textFixedHeightConstraint.isActive = false
            textTopToEffectConstraint.isActive = true
        }
    }

    private func cancelActiveQLRequest() {
        if let req = activeQLRequest {
            QLThumbnailGenerator.shared.cancel(req)
            activeQLRequest = nil
        }
    }

    private func requestQuickLookCover(for url: URL, expectedID: UUID, targetSize: CGSize, scale: CGFloat) {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: targetSize,
            scale: scale,
            representationTypes: .thumbnail
        )
        activeQLRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            let coverImage = representation?.nsImage
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.activeQLRequest === request {
                    self.activeQLRequest = nil
                }
                guard self.currentItemID == expectedID, self.panel.isVisible, let coverImage else { return }
                let dynamicSize = self.computeFileCoverPanelSize(
                    logicalWidth: coverImage.size.width,
                    logicalHeight: coverImage.size.height,
                    anchorFrame: self.currentAnchorFrame
                )
                self.fileCoverImageView.image = coverImage
                self.setFileCoverVisible(true)
                self.positionPanel(size: dynamicSize, beside: self.currentAnchorFrame, preserveHeightOnWidthClamp: false)
            }
        }
    }

    private func makePreviewAttributedText(_ text: String) -> NSAttributedString {
        // Show full text cleanly (safe upper guard at 100,000 chars for NSTextView layout speed).
        let maxDisplayChars = 100_000
        let displayText: String
        if text.count > maxDisplayChars {
            displayText = String(text.prefix(maxDisplayChars)) + "\n\n……（全文过长，预览仅展示前 100,000 字，粘贴时仍保留完整内容）"
        } else {
            displayText = text
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        return NSAttributedString(string: displayText, attributes: attrs)
    }

    /// Computes dynamic panel height for text and non-cover Finder list previews so short history popups
    /// never squish multi-file or long-text previews, sharing the same maximum height ceiling as image previews.
    private func computeTextPanelSize(for attributed: NSAttributedString, anchorFrame: NSRect) -> NSSize {
        let panelWidth: CGFloat = 360
        let anchorCenter = NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxPanelHeight = min(visible.height - 24, max(PopupPanelController.maxPopupHeight, anchorFrame.height))
        let minPanelHeight = min(maxPanelHeight, max(160, anchorFrame.height))

        guard attributed.length > 0 else {
            return NSSize(width: panelWidth, height: minPanelHeight)
        }
        if attributed.length > 4000 {
            return NSSize(width: panelWidth, height: maxPanelHeight)
        }

        // Scroll width = 360 - 18 = 342; minus textContainerInset (8) and lineFragmentPadding (10) = 324.
        let measureWidth: CGFloat = 324
        let rect = attributed.boundingRect(
            with: NSSize(width: measureWidth, height: maxPanelHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let verticalChrome: CGFloat = 66
        let desiredHeight = min(maxPanelHeight, max(minPanelHeight, ceil(rect.height + verticalChrome)))
        return NSSize(width: panelWidth, height: desiredHeight)
    }

    private func applyAttributedPreview(_ attributed: NSAttributedString) {
        textView.textStorage?.setAttributedString(attributed)
        textView.scrollToBeginningOfDocument(nil)
        textScrollView.contentView.scroll(to: .zero)
        textScrollView.reflectScrolledClipView(textScrollView.contentView)
    }

    private static let sameYearDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    private static let fullDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    private static func formatDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
            return sameYearDateFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }

    private static func isPackageDirectory(url: URL) -> Bool {
        if let flag = try? url.resourceValues(forKeys: [.isPackageKey]).isPackage {
            return flag
        }
        let ext = url.pathExtension.lowercased()
        return ["app", "bundle", "framework", "pages", "numbers", "key", "rtfd", "playground", "xcodeproj"].contains(ext)
    }

    /// Computes total byte size inside a directory/package with strict entry count and wall-time caps
    /// so huge directories never stall preview loading or consume extra memory.
    public static func computeDirectorySize(
        at url: URL,
        maxEntries: Int = 3000,
        maxDurationMs: Int = 80,
        isCancelled: () -> Bool = { false }
    ) -> (bytes: Int64, truncated: Bool, visited: Int) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return (0, false, 0)
        }

        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, maxDurationMs)) * 1_000_000
        var totalBytes: Int64 = 0
        var visited = 0

        for case let fileURL as URL in enumerator {
            if isCancelled() {
                return (totalBytes, true, visited)
            }
            visited += 1
            if visited > maxEntries {
                return (totalBytes, true, visited)
            }
            if visited & 63 == 0 && DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                return (totalBytes, true, visited)
            }
            if let values = try? fileURL.resourceValues(forKeys: Set(keys)),
               values.isRegularFile == true,
               let size = values.fileSize {
                totalBytes += Int64(size)
            }
        }
        return (totalBytes, false, visited)
    }

    private static func formatByteSize(_ bytes: Int64, truncated: Bool) -> String {
        let text = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return truncated ? "> \(text)" : text
    }

    public static func abbreviateHomePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Builds concise, non-duplicated metadata preview for Finder path items:
    /// - Body: filename, specific type + creation date (or missing warning), and `~`-abbreviated path.
    /// - Footer: unified compact `访达 · <core spec & size> · <copied time>` that never overflows.
    public static func buildFilePreview(
        paths: [String],
        copiedRelativeTime: String,
        isCancelled: () -> Bool = { false }
    ) -> (attributedBody: NSAttributedString, metaLine: String) {
        let fm = FileManager.default
        let result = NSMutableAttributedString()
        let compactParagraph = NSMutableParagraphStyle()
        compactParagraph.lineSpacing = 2.5

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: compactParagraph
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.80),
            .paragraphStyle: compactParagraph
        ]
        let missingAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.systemOrange,
            .paragraphStyle: compactParagraph
        ]
        let pathAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.70),
            .paragraphStyle: compactParagraph
        ]

        if paths.count == 1, let path = paths.first {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let shortPath = abbreviateHomePath(path)
            result.append(NSAttributedString(string: "\(name)\n", attributes: titleAttrs))

            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path) {
                let fileType = attrs[.type] as? FileAttributeType
                let isDir = (fileType == .typeDirectory)
                let isPkg = isDir && isPackageDirectory(url: url)
                let defaultTypeName: String
                if isPkg {
                    defaultTypeName = url.pathExtension.lowercased() == "app" ? "应用程序" : "数据包"
                } else if isDir {
                    defaultTypeName = "文件夹"
                } else {
                    defaultTypeName = url.pathExtension.isEmpty ? "文件" : "\(url.pathExtension.uppercased()) 文件"
                }
                let typeDesc = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription)
                    ?? defaultTypeName
                let createdDate = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date)
                let createdStr = createdDate.map { formatDate($0) }
                let byteSize = (attrs[.size] as? NSNumber)?.int64Value

                var infoParts: [String] = [typeDesc]
                if let createdStr {
                    infoParts.append("创建于 \(createdStr)")
                }
                result.append(NSAttributedString(string: infoParts.joined(separator: " · ") + "\n", attributes: metaAttrs))
                result.append(NSAttributedString(string: shortPath, attributes: pathAttrs))

                var footerParts: [String] = ["访达"]
                if isPkg {
                    let dirSize = computeDirectorySize(at: url, isCancelled: isCancelled)
                    footerParts.append(formatByteSize(dirSize.bytes, truncated: dirSize.truncated))
                } else if isDir {
                    let visibleChildren = (try? fm.contentsOfDirectory(atPath: path))?.filter { !$0.hasPrefix(".") } ?? []
                    footerParts.append("含 \(visibleChildren.count) 项")
                    if visibleChildren.count > 0 {
                        let dirSize = computeDirectorySize(at: url, isCancelled: isCancelled)
                        footerParts.append(formatByteSize(dirSize.bytes, truncated: dirSize.truncated))
                    }
                } else {
                    if ClipItem.isImageFilePath(path), let dims = ImageStore.readUprightImageDimensions(at: url) {
                        footerParts.append("\(dims.width)×\(dims.height)")
                    }
                    if let byteSize {
                        footerParts.append(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))
                    }
                }
                footerParts.append(copiedRelativeTime)
                return (result, footerParts.joined(separator: " · "))
            } else {
                result.append(NSAttributedString(string: "原文件已被移动或删除，无法再次粘贴\n\n", attributes: missingAttrs))
                result.append(NSAttributedString(string: shortPath, attributes: pathAttrs))
                return (result, "访达 · 已失效 · \(copiedRelativeTime)")
            }
        }

        // Multiple Finder items: inspect up to 100 entries with a shared bounded directory-size budget.
        let maxDisplay = 100
        var missingCount = 0
        var totalBytes: Int64 = 0
        var hasSizedItem = false
        var sizeTruncated = false
        var remainingDirBudget = 3000

        for (index, path) in paths.prefix(maxDisplay).enumerated() {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let shortPath = abbreviateHomePath(path)
            if index > 0 {
                result.append(NSAttributedString(string: "\n\n", attributes: metaAttrs))
            }
            result.append(NSAttributedString(string: "\(index + 1). \(name)\n", attributes: titleAttrs))

            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path) {
                let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
                let isPkg = isDir && isPackageDirectory(url: url)
                var detailParts: [String] = []
                if isDir {
                    if !isPkg {
                        detailParts.append("文件夹")
                    } else {
                        detailParts.append(url.pathExtension.lowercased() == "app" ? "应用程序" : "数据包")
                    }
                    if remainingDirBudget > 0 {
                        let dirSize = computeDirectorySize(
                            at: url,
                            maxEntries: remainingDirBudget,
                            maxDurationMs: 50,
                            isCancelled: isCancelled
                        )
                        remainingDirBudget = max(0, remainingDirBudget - dirSize.visited)
                        totalBytes += dirSize.bytes
                        hasSizedItem = true
                        if dirSize.truncated { sizeTruncated = true }
                        if dirSize.bytes > 0 || dirSize.truncated {
                            detailParts.append(formatByteSize(dirSize.bytes, truncated: dirSize.truncated))
                        }
                    } else {
                        sizeTruncated = true
                    }
                } else if let byteSize = (attrs[.size] as? NSNumber)?.int64Value {
                    totalBytes += byteSize
                    hasSizedItem = true
                    detailParts.append(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))
                }
                if let created = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date) {
                    detailParts.append("创建于 \(formatDate(created))")
                }
                if !detailParts.isEmpty {
                    result.append(NSAttributedString(string: detailParts.joined(separator: " · ") + "\n", attributes: metaAttrs))
                }
            } else {
                missingCount += 1
                result.append(NSAttributedString(string: "原文件已失效\n", attributes: missingAttrs))
            }
            result.append(NSAttributedString(string: shortPath, attributes: pathAttrs))
        }

        if paths.count > maxDisplay {
            result.append(NSAttributedString(string: "\n\n……其余 \(paths.count - maxDisplay) 项未展开", attributes: metaAttrs))
            sizeTruncated = true
        }

        let countSegment = missingCount > 0
            ? "共 \(paths.count) 项（\(missingCount) 项失效）"
            : "共 \(paths.count) 项"
        var footerParts: [String] = ["访达", countSegment]
        if hasSizedItem && (totalBytes > 0 || sizeTruncated || missingCount < paths.count) {
            footerParts.append(formatByteSize(totalBytes, truncated: sizeTruncated))
        }
        footerParts.append(copiedRelativeTime)
        return (result, footerParts.joined(separator: " · "))
    }

    private static func resolveScreen(for anchorFrame: NSRect) -> NSScreen? {
        let anchorCenter = NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
    }

    public static func computeImagePanelSize(
        width: Int,
        height: Int,
        anchorFrame: NSRect,
        visibleFrame: NSRect,
        backingScale: CGFloat = 2.0
    ) -> NSSize {
        let verticalChrome: CGFloat = 42
        let scaleFactor = max(1.0, backingScale)
        let maxPanelH = min(visibleFrame.height - 24, max(PopupPanelController.maxPopupHeight, anchorFrame.height))
        let maxW: CGFloat = 560
        let maxH: CGFloat = max(240, maxPanelH - verticalChrome)
        let minW: CGFloat = 260
        let minH: CGFloat = 140

        guard width > 0 && height > 0 else {
            return NSSize(width: 360, height: 240)
        }

        // Convert physical pixels to logical points using the target monitor's real backingScaleFactor.
        var drawW = CGFloat(width) / scaleFactor
        var drawH = CGFloat(height) / scaleFactor
        let scale = min(1.0, min(maxW / drawW, maxH / drawH))
        drawW *= scale
        drawH *= scale

        let boxW = max(minW, min(maxW, ceil(drawW)))
        let boxH = max(minH, min(maxH, ceil(drawH)))
        return NSSize(width: boxW + 20, height: boxH + verticalChrome)
    }

    /// Computes dynamic panel size for Finder items with visual covers (images, videos, PDFs, docs)
    /// from logical point dimensions using the exact same image-area budget as clipboard images.
    private func computeFileCoverPanelSize(logicalWidth: CGFloat, logicalHeight: CGFloat, anchorFrame: NSRect) -> NSSize {
        let horizontalChrome: CGFloat = 32
        let verticalChrome: CGFloat = 137

        let visible = Self.resolveScreen(for: anchorFrame)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxW: CGFloat = 560
        let maxScreenCoverH = max(240, visible.height - verticalChrome - 24)
        let imageAreaBudget = max(240, max(PopupPanelController.maxPopupHeight, anchorFrame.height) - 42)
        let maxH: CGFloat = min(imageAreaBudget, maxScreenCoverH)
        let minPanelW: CGFloat = 340
        let minCoverH: CGFloat = 160

        guard logicalWidth > 0 && logicalHeight > 0 else {
            return NSSize(width: 420, height: max(anchorFrame.height, 360))
        }

        var drawW = logicalWidth
        var drawH = logicalHeight
        let scale = min(1.0, min(maxW / drawW, maxH / drawH))
        drawW *= scale
        drawH *= scale

        let coverW = min(maxW, ceil(drawW))
        let coverH = max(minCoverH, min(maxH, ceil(drawH)))
        let panelW = max(minPanelW, coverW + horizontalChrome)
        let panelH = min(visible.height - 24, coverH + verticalChrome)
        return NSSize(width: panelW, height: panelH)
    }

    private func positionPanel(size: NSSize, beside anchorFrame: NSRect, preserveHeightOnWidthClamp: Bool) {
        let anchorCenter = NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let frame = Self.computeNonOverlappingFrame(
            desiredSize: size,
            beside: anchorFrame,
            in: visible,
            preserveHeight: preserveHeightOnWidthClamp
        )
        panel.minSize = frame.size
        panel.maxSize = frame.size
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// Computes a preview frame strictly beside `anchorFrame` (never overlapping it) within `visible`.
    /// Side selection depends ONLY on `anchorFrame` vs `visible` (not per-item width) so moving between
    /// text and wide screenshots in the same popup never jumps between left and right.
    public static func computeNonOverlappingFrame(
        desiredSize: NSSize,
        beside anchorFrame: NSRect,
        in visible: NSRect,
        gap: CGFloat = 10,
        margin: CGFloat = 8,
        preserveHeight: Bool = false
    ) -> NSRect {
        let rightSpace = max(0, visible.maxX - margin - (anchorFrame.maxX + gap))
        let leftSpace = max(0, (anchorFrame.minX - gap) - (visible.minX + margin))

        // Prefer the right side when it can comfortably host wide previews (>= 480pt)
        // or has at least as much room as the left; otherwise stay consistently on the left.
        let comfortableRightWidth: CGFloat = 480
        let placeOnRight: Bool
        let availableWidth: CGFloat
        if rightSpace >= comfortableRightWidth || rightSpace >= leftSpace {
            placeOnRight = true
            availableWidth = rightSpace
        } else {
            placeOnRight = false
            availableWidth = leftSpace
        }

        let maxAllowedHeight = max(120, visible.height - margin * 2)
        var finalWidth = min(desiredSize.width, max(160, availableWidth))
        var finalHeight = min(desiredSize.height, maxAllowedHeight)

        // Preserve approximate aspect ratio for images when width had to shrink.
        if !preserveHeight && desiredSize.width > 0 && finalWidth < desiredSize.width {
            let ratio = finalWidth / desiredSize.width
            finalHeight = max(110, min(maxAllowedHeight, desiredSize.height * ratio))
        }

        let originX: CGFloat
        if placeOnRight {
            originX = anchorFrame.maxX + gap
            finalWidth = min(finalWidth, max(140, visible.maxX - margin - originX))
        } else {
            let maxX = anchorFrame.minX - gap
            finalWidth = min(finalWidth, max(140, maxX - (visible.minX + margin)))
            originX = maxX - finalWidth
        }

        var originY = anchorFrame.maxY - finalHeight
        if originY < visible.minY + margin {
            originY = visible.minY + margin
        }
        if originY + finalHeight > visible.maxY - margin {
            originY = visible.maxY - finalHeight - margin
        }

        return NSRect(x: round(originX), y: round(originY), width: round(finalWidth), height: round(finalHeight))
    }

    private static func relativeTimeString(from date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86400) 天前"
    }
}
