import AppKit
import Foundation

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
    private let textScrollView: NSScrollView
    private let textView: NSTextView
    private let metaLabel: NSTextField

    private let imageStore: ImageStore
    private let historyStore: HistoryStore
    private var currentItemID: UUID?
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
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        meta.translatesAutoresizingMaskIntoConstraints = false
        self.metaLabel = meta

        effect.addSubview(imgView)
        effect.addSubview(scroll)
        effect.addSubview(metaDivider)
        effect.addSubview(meta)
        effect.addSubview(borderBox)

        NSLayoutConstraint.activate([
            borderBox.topAnchor.constraint(equalTo: effect.topAnchor),
            borderBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            borderBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            borderBox.bottomAnchor.constraint(equalTo: effect.bottomAnchor),

            imgView.topAnchor.constraint(equalTo: effect.topAnchor, constant: 10),
            imgView.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            imgView.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            imgView.bottomAnchor.constraint(equalTo: metaDivider.topAnchor, constant: -8),

            scroll.topAnchor.constraint(equalTo: effect.topAnchor, constant: 8),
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
        currentItemID = item.id

        switch item.kind {
        case .image:
            guard let filename = item.imageFilename else {
                hideAndRelease()
                return
            }
            textScrollView.isHidden = true
            imageView.isHidden = false
            imageView.image = nil

            let targetSize = computeImagePanelSize(
                width: item.imageWidth,
                height: item.imageHeight,
                maxHeight: anchorFrame.height
            )
            positionPanel(size: targetSize, beside: anchorFrame, matchAnchorHeight: false)
            metaLabel.stringValue = "\(item.formattedImageMeta) · \(Self.relativeTimeString(from: item.lastUsedAt))"
            panel.orderFront(nil)

            let expectedID = item.id
            previewLoadQueue.async { [weak self] in
                guard let self else { return }
                let loaded = self.imageStore.loadPreviewImage(imageFilename: filename, maxPixelSize: 1120)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                    self.imageView.image = loaded
                }
            }

        case .text:
            // Show scrollable full-height text preview for rich text or longer text entries.
            let shouldPreview = item.hasRichFormatting || item.textLength > 40 || item.title.count > 40
            guard shouldPreview else {
                hideAndRelease()
                return
            }

            imageView.image = nil
            imageView.isHidden = true
            textScrollView.isHidden = false

            let panelSize = NSSize(width: 360, height: anchorFrame.height)
            positionPanel(size: panelSize, beside: anchorFrame, matchAnchorHeight: true)

            let formatTag: String
            if item.hasHTML {
                formatTag = "HTML 富文本 · "
            } else if item.hasRTF {
                formatTag = "RTF 富文本 · "
            } else {
                formatTag = ""
            }
            metaLabel.stringValue = "\(formatTag)\(item.textLength) 字符 · \(Self.relativeTimeString(from: item.lastUsedAt)) · 可滚轮浏览全文"

            let expectedID = item.id
            if let inlineText = item.textContent {
                applyPreviewText(inlineText)
                panel.orderFront(nil)
            } else {
                textView.string = ""
                panel.orderFront(nil)
                previewLoadQueue.async { [weak self] in
                    guard let self else { return }
                    let fullItem = self.historyStore.fetchFullItem(id: expectedID)
                    let fullText = fullItem?.textContent ?? item.title
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                        self.applyPreviewText(fullText)
                        let charCount = fullText.count
                        self.metaLabel.stringValue = "\(formatTag)\(charCount) 字符 · \(Self.relativeTimeString(from: item.lastUsedAt)) · 可滚轮浏览全文"
                    }
                }
            }

        case .file:
            imageView.image = nil
            imageView.isHidden = true
            textScrollView.isHidden = false

            let panelSize = NSSize(width: 360, height: anchorFrame.height)
            positionPanel(size: panelSize, beside: anchorFrame, matchAnchorHeight: true)

            let expectedID = item.id
            let paths = item.filePaths
            let relativeCopied = Self.relativeTimeString(from: item.lastUsedAt)
            metaLabel.stringValue = "\(paths.count) 个文件 · \(relativeCopied)"
            applyPreviewText(paths.joined(separator: "\n"))
            panel.orderFront(nil)

            previewLoadQueue.async { [weak self] in
                guard let self else { return }
                let summary = Self.buildFilePreview(paths: paths, copiedRelativeTime: relativeCopied)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentItemID == expectedID, self.panel.isVisible else { return }
                    self.applyAttributedPreview(summary.attributedBody)
                    self.metaLabel.stringValue = summary.metaLine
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
        currentItemID = nil
        imageView.image = nil
        textView.string = ""
        metaLabel.stringValue = ""
        panel.orderOut(nil)
    }

    // MARK: - Helpers

    private func applyPreviewText(_ text: String) {
        // Show full text cleanly (safe upper guard at 100,000 chars for NSTextView layout speed).
        let maxDisplayChars = 100_000
        let displayText: String
        if text.count > maxDisplayChars {
            displayText = String(text.prefix(maxDisplayChars)) + "\n\n……（全文过长，预览仅展示前 100,000 字，粘贴时仍保留完整内容）"
        } else {
            displayText = text
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor
        ]
        applyAttributedPreview(NSAttributedString(string: displayText, attributes: attrs))
    }

    private func applyAttributedPreview(_ attributed: NSAttributedString) {
        textView.textStorage?.setAttributedString(attributed)
        textView.scrollToBeginningOfDocument(nil)
        textScrollView.contentView.scroll(to: .zero)
        textScrollView.reflectScrolledClipView(textScrollView.contentView)
    }

    private static let modificationDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    /// Builds lightweight metadata preview (type, file size, modification time, and path)
    /// using fast stat-only resource values without reading file contents or traversing folders.
    public static func buildFilePreview(
        paths: [String],
        copiedRelativeTime: String
    ) -> (attributedBody: NSAttributedString, metaLine: String) {
        let fm = FileManager.default
        let result = NSMutableAttributedString()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let missingAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.systemOrange
        ]
        let pathAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]

        if paths.count == 1, let path = paths.first {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            result.append(NSAttributedString(string: "\(name)\n\n", attributes: titleAttrs))

            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path) {
                let fileType = attrs[.type] as? FileAttributeType
                let isDir = (fileType == .typeDirectory)
                let typeDesc = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription)
                    ?? (isDir ? "文件夹" : (url.pathExtension.isEmpty ? "文件" : "\(url.pathExtension.uppercased()) 文件"))
                let modDate = attrs[.modificationDate] as? Date
                let modStr = modDate.map { modificationDateFormatter.string(from: $0) }
                let byteSize = (attrs[.size] as? NSNumber)?.int64Value

                var lines: [String] = ["类型：\(typeDesc)"]
                var sizePart: String?
                if !isDir, let byteSize {
                    let formattedSize = ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
                    lines.append("大小：\(formattedSize)")
                    sizePart = formattedSize
                }
                if let modStr {
                    lines.append("修改时间：\(modStr)")
                }
                result.append(NSAttributedString(string: lines.joined(separator: "\n") + "\n\n", attributes: metaAttrs))
                result.append(NSAttributedString(string: path, attributes: pathAttrs))

                var footerParts: [String] = []
                if let sizePart {
                    footerParts.append(sizePart)
                } else if isDir {
                    footerParts.append("文件夹")
                }
                if let modStr {
                    footerParts.append("修改于 \(modStr)")
                } else {
                    footerParts.append(copiedRelativeTime)
                }
                return (result, footerParts.joined(separator: " · "))
            } else {
                result.append(NSAttributedString(string: "状态：原文件已被移动或删除\n\n", attributes: missingAttrs))
                result.append(NSAttributedString(string: path, attributes: pathAttrs))
                return (result, "原文件已不存在 · \(copiedRelativeTime)")
            }
        }

        // Multiple files: inspect up to 100 entries to stay instantaneous.
        let maxDisplay = 100
        var totalRegularBytes: Int64 = 0
        var regularFileCount = 0
        var missingCount = 0

        for (index, path) in paths.prefix(maxDisplay).enumerated() {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            if index > 0 {
                result.append(NSAttributedString(string: "\n\n", attributes: metaAttrs))
            }
            result.append(NSAttributedString(string: "\(index + 1). \(name)\n", attributes: titleAttrs))

            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path) {
                let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
                var detailParts: [String] = []
                if isDir {
                    detailParts.append("文件夹")
                } else if let byteSize = (attrs[.size] as? NSNumber)?.int64Value {
                    totalRegularBytes += byteSize
                    regularFileCount += 1
                    detailParts.append(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))
                }
                if let mod = attrs[.modificationDate] as? Date {
                    detailParts.append("修改于 \(modificationDateFormatter.string(from: mod))")
                }
                if !detailParts.isEmpty {
                    result.append(NSAttributedString(string: detailParts.joined(separator: " · ") + "\n", attributes: metaAttrs))
                }
            } else {
                missingCount += 1
                result.append(NSAttributedString(string: "原文件已不存在\n", attributes: missingAttrs))
            }
            result.append(NSAttributedString(string: path, attributes: pathAttrs))
        }

        if paths.count > maxDisplay {
            result.append(NSAttributedString(string: "\n\n……其余 \(paths.count - maxDisplay) 个文件未展开", attributes: metaAttrs))
        }

        var footerParts: [String] = ["\(paths.count) 个文件"]
        if regularFileCount > 0 {
            let totalStr = ByteCountFormatter.string(fromByteCount: totalRegularBytes, countStyle: .file)
            footerParts.append("共 \(totalStr)")
        }
        if missingCount > 0 {
            footerParts.append("\(missingCount) 个已失效")
        }
        footerParts.append(copiedRelativeTime)
        return (result, footerParts.joined(separator: " · "))
    }

    private func computeImagePanelSize(width: Int, height: Int, maxHeight: CGFloat) -> NSSize {
        let maxW: CGFloat = 560
        let maxH: CGFloat = max(420, maxHeight)
        let minW: CGFloat = 200
        let minH: CGFloat = 140

        guard width > 0 && height > 0 else {
            return NSSize(width: 360, height: 240)
        }

        // Convert physical pixels to logical Retina points, then scale down proportionally within max bounds.
        var drawW = CGFloat(width) / 2.0
        var drawH = CGFloat(height) / 2.0
        let scale = min(1.0, min(maxW / drawW, maxH / drawH))
        drawW *= scale
        drawH *= scale

        let boxW = max(minW, min(maxW, ceil(drawW)))
        let boxH = max(minH, min(maxH, ceil(drawH)))
        return NSSize(width: boxW + 20, height: boxH + 42)
    }

    private func positionPanel(size: NSSize, beside anchorFrame: NSRect, matchAnchorHeight: Bool) {
        let anchorCenter = NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var frame = Self.computeNonOverlappingFrame(
            desiredSize: size,
            beside: anchorFrame,
            in: visible,
            preserveHeight: matchAnchorHeight
        )
        if matchAnchorHeight {
            frame.origin.y = anchorFrame.origin.y
            frame.size.height = anchorFrame.size.height
        }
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
