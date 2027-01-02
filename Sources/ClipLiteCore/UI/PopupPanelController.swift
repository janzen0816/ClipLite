import AppKit
import Carbon
import Foundation
import UniformTypeIdentifiers

private final class FloatingClipPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PassThroughBorderBox: NSBox {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ClipRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let insetRect = bounds.insetBy(dx: 7, dy: 1.5)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: 7, yRadius: 7)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
    }
}

private final class AspectFitThumbnailView: NSView {
    private let imageLayer = CALayer()
    private var aspectRatio: CGFloat = 1.0

    var image: NSImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                imageLayer.contents = cg
                imageLayer.isHidden = false
                if cg.height > 0 {
                    aspectRatio = CGFloat(cg.width) / CGFloat(cg.height)
                } else {
                    aspectRatio = 1.0
                }
            } else {
                imageLayer.contents = nil
                imageLayer.isHidden = true
                aspectRatio = 1.0
            }
            layoutImageLayer()
            CATransaction.commit()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.masksToBounds = true
        imageLayer.cornerRadius = 3
        imageLayer.borderWidth = 0.5
        imageLayer.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        imageLayer.isHidden = true
        layer?.addSublayer(imageLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutImageLayer()
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        imageLayer.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
    }

    private func layoutImageLayer() {
        let maxW = bounds.width
        let maxH = bounds.height
        guard maxW > 0, maxH > 0, aspectRatio > 0 else { return }

        var fitW: CGFloat
        var fitH: CGFloat
        if aspectRatio >= 1.0 {
            fitW = maxW
            fitH = max(6, maxW / aspectRatio)
        } else {
            fitH = maxH
            fitW = max(6, maxH * aspectRatio)
        }
        fitW = min(maxW, fitW)
        fitH = min(maxH, fitH)

        // Snap to 0.5pt grid for crisp Retina rendering.
        let snappedW = (fitW * 2).rounded() / 2
        let snappedH = (fitH * 2).rounded() / 2
        let x = ((maxW - snappedW) / 2 * 2).rounded() / 2
        let y = ((maxH - snappedH) / 2 * 2).rounded() / 2

        imageLayer.frame = CGRect(x: x, y: y, width: snappedW, height: snappedH)
        imageLayer.cornerRadius = min(3.5, min(snappedW, snappedH) * 0.22)
    }
}

private final class ClipItemCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ClipItemCellView")

    private let iconSlot = NSView()
    private let badgeBox = NSBox()
    private let symbolImageView = NSImageView()
    private let thumbnailView = AspectFitThumbnailView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pinImageView = NSImageView()
    private let shortcutLabel = NSTextField(labelWithString: "")
    private var representedItemID: UUID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailView.image = nil
        symbolImageView.image = nil
        titleLabel.stringValue = ""
        shortcutLabel.stringValue = ""
        pinImageView.isHidden = true
    }

    private func setupViews() {
        iconSlot.translatesAutoresizingMaskIntoConstraints = false

        badgeBox.boxType = .custom
        badgeBox.isTransparent = false
        badgeBox.cornerRadius = 5
        badgeBox.borderWidth = 0
        badgeBox.contentViewMargins = .zero
        badgeBox.translatesAutoresizingMaskIntoConstraints = false

        symbolImageView.translatesAutoresizingMaskIntoConstraints = false
        symbolImageView.imageScaling = .scaleProportionallyDown
        symbolImageView.imageAlignment = .alignCenter

        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.isHidden = true

        iconSlot.addSubview(badgeBox)
        iconSlot.addSubview(symbolImageView)
        iconSlot.addSubview(thumbnailView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pinImageView.translatesAutoresizingMaskIntoConstraints = false
        pinImageView.image = NSImage(systemSymbolName: "star.fill", accessibilityDescription: "已收藏")
        pinImageView.contentTintColor = .systemOrange
        pinImageView.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        pinImageView.isHidden = true

        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        shortcutLabel.textColor = .tertiaryLabelColor
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconSlot)
        addSubview(titleLabel)
        addSubview(pinImageView)
        addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            // Uniform 24x24 icon slot for every item kind (text, HTML, file, image)
            iconSlot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconSlot.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconSlot.widthAnchor.constraint(equalToConstant: 24),
            iconSlot.heightAnchor.constraint(equalToConstant: 24),

            badgeBox.topAnchor.constraint(equalTo: iconSlot.topAnchor),
            badgeBox.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
            badgeBox.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),
            badgeBox.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),

            symbolImageView.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor),
            symbolImageView.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor),
            symbolImageView.widthAnchor.constraint(equalToConstant: 16),
            symbolImageView.heightAnchor.constraint(equalToConstant: 16),

            thumbnailView.topAnchor.constraint(equalTo: iconSlot.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconSlot.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: pinImageView.leadingAnchor, constant: -6),

            pinImageView.trailingAnchor.constraint(equalTo: shortcutLabel.leadingAnchor, constant: -6),
            pinImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            pinImageView.widthAnchor.constraint(equalToConstant: 12),
            pinImageView.heightAnchor.constraint(equalToConstant: 12),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcutLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 22)
        ])
    }

    func configure(
        item: ClipItem,
        rowIndex: Int,
        imageStore: ImageStore,
        fileIconCache: NSCache<NSString, NSImage>,
        ioQueue: DispatchQueue
    ) {
        let expectedID = item.id
        representedItemID = expectedID

        let displayTitle: String
        switch item.kind {
        case .image:
            if let dims = item.formattedImageDimensions {
                displayTitle = "\(item.imageFormatLabel) · \(dims)"
            } else {
                displayTitle = item.imageFormatLabel
            }
        case .file:
            if item.isSingleImageFile, let dims = item.formattedImageDimensions {
                let filename = URL(fileURLWithPath: item.filePaths[0]).lastPathComponent
                displayTitle = "\(filename) · \(dims)"
            } else {
                displayTitle = Self.normalizeDisplayTitle(item.title)
            }
        case .text:
            displayTitle = Self.normalizeDisplayTitle(item.title)
        }
        titleLabel.stringValue = displayTitle
        pinImageView.isHidden = !item.isPinned
        shortcutLabel.stringValue = rowIndex < 9 ? "⌘\(rowIndex + 1)" : ""

        switch item.kind {
        case .image:
            badgeBox.isHidden = true
            symbolImageView.isHidden = true
            thumbnailView.isHidden = false
            if let cached = imageStore.cachedThumbnail(
                thumbnailFilename: item.thumbnailFilename,
                fallbackImageFilename: item.imageFilename
            ) {
                thumbnailView.image = cached
            } else {
                thumbnailView.image = nil
                let thumbName = item.thumbnailFilename
                let imgName = item.imageFilename
                ioQueue.async { [weak self, weak imageStore] in
                    let loaded = imageStore?.loadThumbnail(
                        thumbnailFilename: thumbName,
                        fallbackImageFilename: imgName
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.representedItemID == expectedID else { return }
                        self.thumbnailView.image = loaded
                    }
                }
            }

        case .file:
            thumbnailView.isHidden = true
            thumbnailView.image = nil
            badgeBox.isHidden = false
            badgeBox.fillColor = NSColor.labelColor.withAlphaComponent(0.06)
            symbolImageView.isHidden = false

            if let firstPath = item.filePaths.first {
                if let cachedIcon = fileIconCache.object(forKey: firstPath as NSString) {
                    symbolImageView.image = cachedIcon
                    symbolImageView.contentTintColor = nil
                } else {
                    // Instant zero-disk-I/O placeholder by filename extension so unmounted NAS / sleeping
                    // USB drives can never stall popup rendering on the main thread.
                    applyPlaceholderFileIcon(forPath: firstPath)
                    ioQueue.async { [weak self, weak fileIconCache] in
                        guard FileManager.default.fileExists(atPath: firstPath) else {
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.representedItemID == expectedID else { return }
                                self.applyFallbackDocSymbol()
                            }
                            return
                        }
                        let realIcon = NSWorkspace.shared.icon(forFile: firstPath)
                        realIcon.size = NSSize(width: 16, height: 16)
                        fileIconCache?.setObject(realIcon, forKey: firstPath as NSString)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.representedItemID == expectedID else { return }
                            self.symbolImageView.image = realIcon
                            self.symbolImageView.contentTintColor = nil
                        }
                    }
                }
            } else {
                applyFallbackDocSymbol()
            }

        case .text:
            thumbnailView.isHidden = true
            thumbnailView.image = nil
            badgeBox.isHidden = false
            symbolImageView.isHidden = false
            symbolImageView.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
            if item.hasRichFormatting {
                badgeBox.fillColor = NSColor.systemBlue.withAlphaComponent(0.13)
                symbolImageView.image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: "富文本")
                symbolImageView.contentTintColor = .systemBlue
            } else {
                badgeBox.fillColor = NSColor.labelColor.withAlphaComponent(0.06)
                symbolImageView.image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil)
                symbolImageView.contentTintColor = .secondaryLabelColor
            }
        }
    }

    private func applyPlaceholderFileIcon(forPath path: String) {
        let ext = URL(fileURLWithPath: path).pathExtension
        if !ext.isEmpty, let contentType = UTType(filenameExtension: ext) {
            let typeIcon = NSWorkspace.shared.icon(for: contentType)
            typeIcon.size = NSSize(width: 16, height: 16)
            symbolImageView.image = typeIcon
            symbolImageView.contentTintColor = nil
        } else {
            applyFallbackDocSymbol()
        }
    }

    private func applyFallbackDocSymbol() {
        symbolImageView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        symbolImageView.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        symbolImageView.contentTintColor = .secondaryLabelColor
    }

    func releaseImage() {
        representedItemID = nil
        thumbnailView.image = nil
    }

    private static func normalizeDisplayTitle(_ raw: String) -> String {
        let collapsed = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class HoverClipTableView: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    var onSingleClickRow: ((Int) -> Void)?
    var onRightClickRow: ((Int, NSEvent) -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var lastMousePoint: NSPoint = .zero

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - lastMousePoint.x, point.y - lastMousePoint.y) >= 1.5 else {
            return
        }
        lastMousePoint = point
        let row = self.row(at: point)
        if row >= 0 {
            onHoverRow?(row)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            onSingleClickRow?(row)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            onRightClickRow?(row, event)
        }
    }
}

private final class FilterPillButton: NSButton {
    let filter: HistoryFilter
    var onHoverEntered: ((HistoryFilter) -> Void)?
    var onHoverExited: ((HistoryFilter) -> Void)?
    var onMouseDown: ((FilterPillButton, NSEvent) -> Void)?
    private var isHovered = false
    private var trackingRef: NSTrackingArea?

    var isSelectedPill: Bool = false {
        didSet { updateStyle() }
    }

    var isDraggingPill: Bool = false {
        didSet { updateStyle() }
    }

    func resetHoverState() {
        let needsUpdate = isHovered || isDraggingPill
        isHovered = false
        isDraggingPill = false
        if needsUpdate {
            updateStyle()
        }
    }

    init(filter: HistoryFilter) {
        self.filter = filter
        super.init(frame: .zero)
        self.title = filter.title
        self.isBordered = false
        self.bezelStyle = .inline
        self.setButtonType(.momentaryChange)
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.layer?.masksToBounds = true
        updateStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingRef {
            removeTrackingArea(trackingRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(self, event)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateStyle()
        onHoverEntered?(filter)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateStyle()
        onHoverExited?(filter)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        if isDraggingPill {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            layer?.borderWidth = 0.75
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            attributedTitle = NSAttributedString(string: filter.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.controlAccentColor,
                .paragraphStyle: paragraph
            ])
        } else if isSelectedPill {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
            attributedTitle = NSAttributedString(string: filter.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.controlAccentColor,
                .paragraphStyle: paragraph
            ])
        } else {
            layer?.backgroundColor = isHovered
                ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
                : NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
            attributedTitle = NSAttributedString(string: filter.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                .foregroundColor: isHovered ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ])
        }
    }
}

/// Top filter bar where `.all` stays pinned at index 0 and the remaining 4 tabs
/// support smooth horizontal drag-to-reorder without conflicting with 0-delay hover switching.
private final class FilterBarView: NSView {
    private let spacing: CGFloat = 4
    private var buttons: [FilterPillButton] = []
    private weak var draggingButton: FilterPillButton?
    private var selectedFilter: HistoryFilter = .all

    var onSelectFilter: ((HistoryFilter) -> Void)?
    var onHoverFilter: ((HistoryFilter) -> Void)?
    var onOrderChanged: (([HistoryFilter]) -> Void)?

    var currentOrder: [HistoryFilter] {
        buttons.map(\.filter)
    }

    init(initialOrder: [HistoryFilter]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        rebuildButtons(order: initialOrder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func syncOrder(_ order: [HistoryFilter]) {
        let normalized = HistoryFilter.normalizedOrder(order)
        if currentOrder == normalized { return }
        rebuildButtons(order: normalized)
        needsLayout = true
    }

    func setSelectedFilter(_ filter: HistoryFilter) {
        selectedFilter = filter
        for btn in buttons {
            btn.isSelectedPill = (btn.filter == filter)
        }
    }

    func resetTransientStates() {
        draggingButton = nil
        for btn in buttons {
            btn.resetHoverState()
        }
        needsLayout = true
    }

    private func rebuildButtons(order: [HistoryFilter]) {
        for btn in buttons {
            btn.removeFromSuperview()
        }
        buttons = HistoryFilter.normalizedOrder(order).map { filter in
            let btn = FilterPillButton(filter: filter)
            btn.isSelectedPill = (filter == selectedFilter)
            btn.onHoverEntered = { [weak self] enteredFilter in
                guard let self, self.draggingButton == nil else { return }
                self.onHoverFilter?(enteredFilter)
            }
            btn.onMouseDown = { [weak self] pressedBtn, event in
                self?.handleMouseDown(on: pressedBtn, event: event)
            }
            addSubview(btn)
            return btn
        }
    }

    private func slotFrame(for index: Int) -> NSRect {
        guard !buttons.isEmpty, bounds.width > 0 else { return .zero }
        let count = CGFloat(buttons.count)
        let totalSpacing = spacing * max(0, count - 1)
        let itemWidth = (bounds.width - totalSpacing) / count
        let x = CGFloat(index) * (itemWidth + spacing)
        return NSRect(x: x, y: 0, width: itemWidth, height: bounds.height)
    }

    override func layout() {
        super.layout()
        for (idx, btn) in buttons.enumerated() where btn !== draggingButton {
            btn.frame = slotFrame(for: idx)
        }
    }

    private func handleMouseDown(on button: FilterPillButton, event: NSEvent) {
        // Slot 0 (`.all`) is always pinned on the far left.
        guard button.filter != .all,
              var currentIndex = buttons.firstIndex(where: { $0 === button }),
              currentIndex > 0,
              let window else {
            onSelectFilter?(button.filter)
            return
        }

        let startPoint = convert(event.locationInWindow, from: nil)
        let initialOriginX = button.frame.origin.x
        let minX = slotFrame(for: 1).minX
        let maxX = slotFrame(for: buttons.count - 1).minX
        let stepWidth = max(1, slotFrame(for: 1).width + spacing)
        var didDrag = false

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self] trackedEvent, stop in
            guard let self, let trackedEvent else {
                stop.pointee = true
                return
            }

            switch trackedEvent.type {
            case .leftMouseDragged:
                let currentPoint = self.convert(trackedEvent.locationInWindow, from: nil)
                let dx = currentPoint.x - startPoint.x
                if !didDrag && abs(dx) >= 4 {
                    didDrag = true
                    self.draggingButton = button
                    for other in self.buttons where other !== button {
                        other.resetHoverState()
                    }
                    button.isDraggingPill = true
                    self.addSubview(button, positioned: .above, relativeTo: nil)
                }

                if didDrag {
                    let clampedX = min(maxX, max(minX, initialOriginX + dx))
                    button.frame.origin.x = clampedX

                    let relativeCenter = button.frame.midX - minX
                    let targetIndex = min(self.buttons.count - 1, max(1, 1 + Int(floor(relativeCenter / stepWidth))))
                    if targetIndex != currentIndex {
                        self.buttons.remove(at: currentIndex)
                        self.buttons.insert(button, at: targetIndex)
                        currentIndex = targetIndex

                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.14
                            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            for (idx, other) in self.buttons.enumerated() where other !== button {
                                other.animator().frame = self.slotFrame(for: idx)
                            }
                        }
                    }
                }

            case .leftMouseUp:
                stop.pointee = true

            default:
                break
            }
        }

        if didDrag {
            let finalFrame = slotFrame(for: currentIndex)
            draggingButton = nil
            button.isDraggingPill = false
            for other in buttons where other !== button {
                other.resetHoverState()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                button.animator().frame = finalFrame
            }
            onOrderChanged?(currentOrder)
        } else {
            onSelectFilter?(button.filter)
        }
    }
}

/// Maccy-style floating clipboard popup:
/// - Top compact filter pills (全部 / 文本 / 图片 / 文件 / 收藏)
/// - Compact search bar at the bottom (auto-focused on open for instant typing)
/// - Mouse hover highlights row; single click or Enter immediately pastes
/// - Purges preview & transient image caches the moment it closes
public final class PopupPanelController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    public static let maxPopupHeight: CGFloat = 550

    private let historyStore: HistoryStore
    private let imageStore: ImageStore
    private let pasteService: PasteService
    private let settings: AppSettings
    private let previewController: PreviewPanelController
    private let noticeController = PasteNoticePanelController()
    private var pendingNoticeWorkItem: DispatchWorkItem?

    private let panel: FloatingClipPanel
    private let searchField: NSTextField
    private let tableView: HoverClipTableView
    private let scrollView: NSScrollView
    private let emptyLabel: NSTextField
    private let filterBarView: FilterBarView

    private var items: [ClipItem] = []
    private var currentFilter: HistoryFilter = .all
    private var previousApp: NSRunningApplication?
    private var localKeyMonitor: Any?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var previewDebounceWorkItem: DispatchWorkItem?
    private var searchDebounceWorkItem: DispatchWorkItem?
    private var searchGeneration: Int = 0
    private var displayedSearchQuery: String = ""
    private var displayedFilter: HistoryFilter = .all
    private let searchQueue = DispatchQueue(label: "dev.cliplite.popup.search", qos: .userInteractive)
    private let cellIOQueue = DispatchQueue(label: "dev.cliplite.popup.cellio", qos: .userInitiated)
    private let fileIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private var contextMenuItemID: UUID?

    public var onOpenPreferences: (() -> Void)?
    public var onQuitRequested: (() -> Void)?
    public var onAccessibilityPermissionNeeded: (() -> Void)?
    public var onClearUnpinnedRequested: (() -> Void)?
    public var onPasteFailed: ((ClipItem) -> Void)?

    public var isVisible: Bool {
        panel.isVisible
    }

    public init(
        historyStore: HistoryStore,
        imageStore: ImageStore,
        pasteService: PasteService,
        settings: AppSettings = .shared
    ) {
        self.historyStore = historyStore
        self.imageStore = imageStore
        self.pasteService = pasteService
        self.settings = settings
        self.previewController = PreviewPanelController(imageStore: imageStore, historyStore: historyStore)

        let panel = FloatingClipPanel(
            contentRect: NSRect(x: 0, y: 0, width: 370, height: Self.maxPopupHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = panel

        let search = NSTextField()
        search.placeholderString = "搜索…"
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 12)
        search.translatesAutoresizingMaskIntoConstraints = false
        self.searchField = search

        let table = HoverClipTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MainColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.style = .plain
        self.tableView = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        self.scrollView = scroll

        let empty = NSTextField(labelWithString: "暂无剪贴板记录")
        empty.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.isHidden = true
        self.emptyLabel = empty
        self.filterBarView = FilterBarView(initialOrder: settings.filterOrder)

        super.init()

        searchField.delegate = self
        tableView.dataSource = self
        tableView.delegate = self

        tableView.onHoverRow = { [weak self] row in
            guard let self, row >= 0, row < self.items.count else { return }
            if self.tableView.selectedRow != row {
                self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.schedulePreview(forRow: row)
            }
        }

        tableView.onSingleClickRow = { [weak self] row in
            self?.pasteItem(at: row, forceCopyOnly: false)
        }

        tableView.onRightClickRow = { [weak self] row, event in
            self?.showContextMenu(forRow: row, event: event)
        }

        buildUI()
    }

    public static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    private func buildUI() {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.makeRoundedMaskImage(cornerRadius: 12)

        // Subtle rounded border matching the exact mask contour (zero square corner artifacts)
        let borderBox = PassThroughBorderBox()
        borderBox.boxType = .custom
        borderBox.fillColor = .clear
        borderBox.cornerRadius = 12
        borderBox.borderWidth = 0.75
        borderBox.borderColor = NSColor.labelColor.withAlphaComponent(0.12)
        borderBox.contentViewMargins = .zero
        borderBox.translatesAutoresizingMaskIntoConstraints = false

        // Top filter bar: 全部 (pinned left) + 文本 / 图片 / 文件 / 收藏 (drag to reorder)
        filterBarView.setSelectedFilter(currentFilter)
        filterBarView.onHoverFilter = { [weak self] enteredFilter in
            guard let self, self.panel.isVisible else { return }
            self.selectFilter(enteredFilter)
        }
        filterBarView.onSelectFilter = { [weak self] clickedFilter in
            guard let self, self.panel.isVisible else { return }
            self.selectFilter(clickedFilter)
        }
        filterBarView.onOrderChanged = { [weak self] newOrder in
            guard let self else { return }
            self.settings.filterOrder = newOrder
            self.panel.makeFirstResponder(self.searchField)
        }

        let topDivider = makeDivider()
        let bottomDivider = makeDivider()

        // Compact bottom bar: small auto-focused search pill on the left + action buttons on the right
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let searchPill = NSBox()
        searchPill.boxType = .custom
        searchPill.isTransparent = false
        searchPill.cornerRadius = 6
        searchPill.fillColor = NSColor.labelColor.withAlphaComponent(0.055)
        searchPill.borderWidth = 0.5
        searchPill.borderColor = NSColor.labelColor.withAlphaComponent(0.08)
        searchPill.contentViewMargins = .zero
        searchPill.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索")
        searchIcon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        if let pillContent = searchPill.contentView {
            pillContent.addSubview(searchIcon)
            pillContent.addSubview(searchField)
            NSLayoutConstraint.activate([
                searchIcon.leadingAnchor.constraint(equalTo: pillContent.leadingAnchor, constant: 7),
                searchIcon.centerYAnchor.constraint(equalTo: pillContent.centerYAnchor),
                searchIcon.widthAnchor.constraint(equalToConstant: 12),
                searchIcon.heightAnchor.constraint(equalToConstant: 12),

                searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 5),
                searchField.trailingAnchor.constraint(equalTo: pillContent.trailingAnchor, constant: -6),
                searchField.centerYAnchor.constraint(equalTo: pillContent.centerYAnchor)
            ])
        }

        let clearButton = makeFooterButton(title: "清空", action: #selector(clearUnpinnedClicked))
        let prefsButton = makeFooterButton(title: "设置", action: #selector(preferencesClicked))
        let quitButton = makeFooterButton(title: "退出", action: #selector(quitClicked))

        let actionStack = NSStackView(views: [clearButton, prefsButton, quitButton])
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 10
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.setContentHuggingPriority(.required, for: .horizontal)
        actionStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        footer.addSubview(searchPill)
        footer.addSubview(actionStack)

        effect.addSubview(filterBarView)
        effect.addSubview(topDivider)
        effect.addSubview(scrollView)
        effect.addSubview(emptyLabel)
        effect.addSubview(bottomDivider)
        effect.addSubview(footer)
        effect.addSubview(borderBox)

        NSLayoutConstraint.activate([
            borderBox.topAnchor.constraint(equalTo: effect.topAnchor),
            borderBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            borderBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            borderBox.bottomAnchor.constraint(equalTo: effect.bottomAnchor),

            filterBarView.topAnchor.constraint(equalTo: effect.topAnchor, constant: 7),
            filterBarView.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            filterBarView.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            filterBarView.heightAnchor.constraint(equalToConstant: 24),

            topDivider.topAnchor.constraint(equalTo: filterBarView.bottomAnchor, constant: 6),
            topDivider.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 0.5),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 3),
            scrollView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -3),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footer.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 0.5),

            footer.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -6),
            footer.heightAnchor.constraint(equalToConstant: 28),

            searchPill.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            searchPill.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            searchPill.heightAnchor.constraint(equalToConstant: 22),
            searchPill.trailingAnchor.constraint(equalTo: actionStack.leadingAnchor, constant: -12),

            actionStack.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            actionStack.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        panel.contentView = effect
    }

    private func makeDivider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    private func makeFooterButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 11.5)
        button.contentTintColor = .secondaryLabelColor
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    // MARK: - Show / Hide Lifecycle

    public func toggle(statusItemFrame: NSRect? = nil) {
        if panel.isVisible {
            hide()
        } else {
            show(statusItemFrame: statusItemFrame)
        }
    }

    public func show(statusItemFrame: NSRect? = nil) {
        pendingNoticeWorkItem?.cancel()
        pendingNoticeWorkItem = nil
        noticeController.hide()
        imageStore.cancelDelayedThumbnailPurge()

        // Always refresh the target app on every open; clear it when ClipLite itself is frontmost
        // so we never paste back into a stale app from an earlier session.
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        } else {
            previousApp = nil
        }

        filterBarView.syncOrder(settings.filterOrder)
        currentFilter = .all
        updateFilterButtonStates()
        searchField.stringValue = ""
        reloadItems(searchQuery: "", filter: .all)

        let panelHeight = computeDesiredPanelHeight()
        positionPanel(size: NSSize(width: 370, height: panelHeight), statusItemFrame: statusItemFrame)

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)

        installMonitors()

        if !items.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
            schedulePreview(forRow: 0)
        }
    }

    public func hide() {
        previewDebounceWorkItem?.cancel()
        previewDebounceWorkItem = nil
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        filterBarView.resetTransientStates()
        searchGeneration += 1
        previousApp = nil
        contextMenuItemID = nil
        displayedSearchQuery = ""
        displayedFilter = .all
        previewController.hideAndRelease()

        removeMonitors()
        panel.orderOut(nil)

        // Release all cell thumbnail references right away so nothing pins decoded images.
        for row in 0..<tableView.numberOfRows {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ClipItemCellView {
                cell.releaseImage()
            }
        }
        items.removeAll()
        tableView.reloadData()
        fileIconCache.removeAllObjects()

        // Immediately dump preview cache and schedule thumbnail cache purge after 2s idle.
        imageStore.purgeTransientCaches(purgeThumbnailsImmediately: false)
    }

    public func refreshIfVisible() {
        guard panel.isVisible else { return }
        reloadItems(searchQuery: searchField.stringValue, filter: currentFilter)
    }

    private func updateFilterButtonStates() {
        filterBarView.setSelectedFilter(currentFilter)
    }

    private func selectFilter(_ filter: HistoryFilter) {
        guard currentFilter != filter else {
            panel.makeFirstResponder(searchField)
            return
        }
        currentFilter = filter
        updateFilterButtonStates()
        reloadItems(searchQuery: searchField.stringValue, filter: filter)
        if !items.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
            schedulePreview(forRow: 0)
        }
        panel.makeFirstResponder(searchField)
    }

    private func reloadItems(searchQuery: String, filter: HistoryFilter? = nil) {
        let activeFilter = filter ?? currentFilter
        let preserveSelectedID: UUID? = (displayedSearchQuery == searchQuery && displayedFilter == activeFilter
            && tableView.selectedRow >= 0 && tableView.selectedRow < items.count)
            ? items[tableView.selectedRow].id
            : nil
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        searchGeneration += 1
        items = historyStore.fetchItems(
            searchQuery: searchQuery,
            filter: activeFilter,
            unpinnedLimit: settings.maxHistoryCount
        )
        displayedSearchQuery = searchQuery
        displayedFilter = activeFilter
        applyLoadedItems(items, preferredSelectionID: preserveSelectedID)
    }

    private func ensureSearchResultsUpToDate() {
        let currentQuery = searchField.stringValue
        if displayedSearchQuery != currentQuery || displayedFilter != currentFilter {
            reloadItems(searchQuery: currentQuery, filter: currentFilter)
        }
    }

    private func scheduleAsyncSearch(query: String) {
        searchDebounceWorkItem?.cancel()
        searchGeneration += 1
        let expectedGen = searchGeneration
        let activeFilter = currentFilter
        let unpinnedLimit = settings.maxHistoryCount

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searchQueue.async { [weak self] in
                guard let self else { return }
                let fetched = self.historyStore.fetchItems(
                    searchQuery: query,
                    filter: activeFilter,
                    unpinnedLimit: unpinnedLimit
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.panel.isVisible, self.searchGeneration == expectedGen else { return }
                    self.items = fetched
                    self.displayedSearchQuery = query
                    self.displayedFilter = activeFilter
                    self.applyLoadedItems(fetched)
                }
            }
        }
        searchDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func applyLoadedItems(_ loaded: [ClipItem], preferredSelectionID: UUID? = nil) {
        let previousRow = tableView.selectedRow
        tableView.reloadData()
        emptyLabel.isHidden = !loaded.isEmpty
        if loaded.isEmpty {
            if !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyLabel.stringValue = "没有匹配的剪贴板记录"
            } else {
                switch currentFilter {
                case .all: emptyLabel.stringValue = "暂无剪贴板记录"
                case .favorites: emptyLabel.stringValue = "暂无收藏条目（按 ⌥S 收藏）"
                case .text: emptyLabel.stringValue = "暂无文本记录"
                case .image: emptyLabel.stringValue = "暂无图片记录"
                case .file: emptyLabel.stringValue = "暂无访达记录"
                }
            }
        }

        if !loaded.isEmpty {
            let targetRow: Int
            if let preferredSelectionID,
               let preservedRow = loaded.firstIndex(where: { $0.id == preferredSelectionID }) {
                targetRow = preservedRow
            } else {
                targetRow = max(0, min(previousRow, loaded.count - 1))
            }
            tableView.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
            schedulePreview(forRow: targetRow)
        } else {
            previewDebounceWorkItem?.cancel()
            previewDebounceWorkItem = nil
            previewController.hideAndRelease()
        }
    }

    private func computeDesiredPanelHeight() -> CGFloat {
        let chromeHeight: CGFloat = 78
        let rowPitch: CGFloat = 37
        let rows = max(3, items.count)
        return min(Self.maxPopupHeight, chromeHeight + CGFloat(rows) * rowPitch)
    }

    private func positionPanel(size: NSSize, statusItemFrame: NSRect?) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let clampedSize = NSSize(
            width: size.width,
            height: min(size.height, max(240, visible.height - 24))
        )

        var origin: NSPoint
        switch settings.popupPosition {
        case .cursor:
            origin = NSPoint(x: mouse.x - 24, y: mouse.y - clampedSize.height + 12)
        case .center:
            origin = NSPoint(
                x: visible.midX - clampedSize.width / 2.0,
                y: visible.midY - clampedSize.height / 2.0 + 40
            )
        case .menuBar:
            if let statusItemFrame, statusItemFrame.width > 0 {
                origin = NSPoint(
                    x: statusItemFrame.midX - clampedSize.width / 2.0,
                    y: statusItemFrame.minY - clampedSize.height - 6
                )
            } else {
                origin = NSPoint(
                    x: visible.maxX - clampedSize.width - 16,
                    y: visible.maxY - clampedSize.height - 8
                )
            }
        }

        origin.x = max(visible.minX + 8, min(origin.x, visible.maxX - clampedSize.width - 8))
        origin.y = max(visible.minY + 8, min(origin.y, visible.maxY - clampedSize.height - 8))

        panel.setFrame(NSRect(origin: origin, size: clampedSize), display: true)
        panel.invalidateShadow()
    }

    // MARK: - Event Monitors (Keyboard & Click Outside)

    private func installMonitors() {
        removeMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            return self.handleKeyDown(event) ? nil : event
        }

        // Dismiss popup when clicking another window inside ClipLite itself (e.g. Preferences window),
        // while still allowing clicks inside the popup, its side preview panel, or the status bar button
        // (so clicking the status bar icon cleanly toggles instead of hiding on mouseDown and reopening on mouseUp).
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let win = event.window
            let isStatusBarWindow = win.map { String(describing: type(of: $0)).contains("StatusBar") } ?? false
            if win !== self.panel && !self.previewController.ownsWindow(win) && !isStatusBarWindow {
                self.hide()
            }
            return event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            self.hide()
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            self.hide()
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
    }

    deinit {
        removeMonitors()
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // Respect active IME composition (e.g., Chinese Pinyin input) so Enter / Esc / Arrows work naturally.
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() {
            return false
        }

        // Filter only primary shortcut modifiers so Caps Lock never breaks Cmd+1..9 or Option shortcuts.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Escape closes popup
        if event.keyCode == UInt16(kVK_Escape) {
            hide()
            return true
        }

        // Tab / Shift+Tab cycles top filter tabs in the current visual order while keeping search input focused
        if event.keyCode == UInt16(kVK_Tab) && (flags.isEmpty || flags == .shift) {
            let allFilters = filterBarView.currentOrder
            if let idx = allFilters.firstIndex(of: currentFilter) {
                let delta = flags == .shift ? -1 : 1
                let nextIdx = (idx + delta + allFilters.count) % allFilters.count
                selectFilter(allFilters[nextIdx])
            }
            return true
        }

        // Down arrow
        if event.keyCode == UInt16(kVK_DownArrow) {
            moveSelection(delta: 1)
            return true
        }

        // Up arrow
        if event.keyCode == UInt16(kVK_UpArrow) {
            moveSelection(delta: -1)
            return true
        }

        // Enter / Return pastes selected item
        // - Shift+Enter: copy only (no auto-paste)
        // - Option+Enter: toggle formatting for this paste (plain text <-> rich HTML/RTF)
        if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            ensureSearchResultsUpToDate()
            guard !items.isEmpty else { return true }
            let row = tableView.selectedRow >= 0 ? tableView.selectedRow : 0
            let overridePlain: Bool? = flags.contains(.option) ? !settings.pasteWithoutFormatting : nil
            pasteItem(at: row, forceCopyOnly: flags.contains(.shift), overridePlainText: overridePlain)
            return true
        }

        // Cmd + 1..9 quick paste
        if flags == .command, let chars = event.charactersIgnoringModifiers, let digit = Int(chars), (1...9).contains(digit) {
            ensureSearchResultsUpToDate()
            pasteItem(at: digit - 1, forceCopyOnly: false)
            return true
        }

        // Option + S (or Option + P) toggles favorite
        if flags == .option && (event.keyCode == UInt16(kVK_ANSI_S) || event.keyCode == UInt16(kVK_ANSI_P)) {
            ensureSearchResultsUpToDate()
            togglePinSelected()
            return true
        }

        // Option + Delete deletes selected item only when search field is empty,
        // preserving macOS standard "delete previous word" editing while searching.
        // Key auto-repeat is consumed so holding ⌥⌫ to clear search text can never cascade-delete history/favorites.
        if flags == .option && (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) {
            if !searchField.stringValue.isEmpty {
                return false
            }
            guard !event.isARepeat else {
                return true
            }
            ensureSearchResultsUpToDate()
            deleteSelected()
            return true
        }

        return false
    }

    private func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        let current = tableView.selectedRow
        let next: Int
        if current < 0 {
            next = 0
        } else {
            next = max(0, min(items.count - 1, current + delta))
        }
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
        schedulePreview(forRow: next)
    }

    // MARK: - Actions

    private func pasteItem(at row: Int, forceCopyOnly: Bool, overridePlainText: Bool? = nil) {
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        let targetApp = previousApp
        let popupFrame = panel.frame

        let partialBatchInfo: (totalCount: Int, pastedCount: Int, missingPaths: [String])?
        if item.kind == .file && item.filePaths.count > 1 {
            let availability = PasteService.inspectFileAvailability(for: item)
            if !availability.existing.isEmpty && !availability.missing.isEmpty {
                partialBatchInfo = (item.filePaths.count, availability.existing.count, availability.missing)
            } else {
                partialBatchInfo = nil
            }
        } else {
            partialBatchInfo = nil
        }

        hide()

        let outcome = pasteService.selectAndPaste(
            item: item,
            restoreApp: targetApp,
            forceCopyOnly: forceCopyOnly,
            overridePlainText: overridePlainText
        )
        if outcome == .copiedOnlyNeedsAccessibility {
            onAccessibilityPermissionNeeded?()
        } else if outcome == .failed {
            NSSound.beep()
            onPasteFailed?(item)
        } else if let info = partialBatchInfo {
            let copiedOnly = (outcome != .pastedAutomatically)
            let delay: TimeInterval = copiedOnly ? 0.05 : 0.32
            pendingNoticeWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.noticeController.showPartialFileNotice(
                    totalCount: info.totalCount,
                    pastedCount: info.pastedCount,
                    missingPaths: info.missingPaths,
                    copiedOnly: copiedOnly,
                    near: popupFrame
                )
            }
            pendingNoticeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func togglePin(at row: Int) {
        guard row >= 0, row < items.count else { return }
        let id = items[row].id
        let (_, pruned) = historyStore.togglePin(id: id, maxUnpinned: settings.maxHistoryCount)
        for media in pruned {
            imageStore.deleteFiles(
                imageFilename: media.imageFilename,
                thumbnailFilename: media.thumbnailFilename
            )
        }
        reloadItems(searchQuery: searchField.stringValue)
    }

    private func togglePinSelected() {
        togglePin(at: tableView.selectedRow)
    }

    private func deleteItem(at row: Int) {
        guard row >= 0, row < items.count else { return }
        let id = items[row].id
        if let media = historyStore.deleteItem(id: id) {
            imageStore.deleteFiles(
                imageFilename: media.imageFilename,
                thumbnailFilename: media.thumbnailFilename
            )
        }
        reloadItems(searchQuery: searchField.stringValue)
    }

    private func deleteSelected() {
        deleteItem(at: tableView.selectedRow)
    }

    private func schedulePreview(forRow row: Int) {
        previewDebounceWorkItem?.cancel()
        guard settings.showPreview, row >= 0, row < items.count else {
            previewController.hideAndRelease()
            return
        }

        let item = items[row]
        let expectedID = item.id
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible else { return }
            let selected = self.tableView.selectedRow
            guard selected >= 0, selected < self.items.count, self.items[selected].id == expectedID else { return }
            self.previewController.showPreview(for: self.items[selected], beside: self.panel.frame)
        }
        previewDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func showContextMenu(forRow row: Int, event: NSEvent) {
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        contextMenuItemID = item.id

        let menu = NSMenu()
        menu.addItem(withTitle: "粘贴", action: #selector(contextPaste), keyEquivalent: "").target = self
        if item.hasRichFormatting {
            let altTitle = settings.pasteWithoutFormatting ? "保留格式粘贴 (⌥Enter)" : "粘贴为纯文本 (⌥Enter)"
            menu.addItem(withTitle: altTitle, action: #selector(contextPasteAlternateFormat), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "仅复制到剪贴板", action: #selector(contextCopyOnly), keyEquivalent: "").target = self
        if canOfferRevealInFolder(for: item) {
            menu.addItem(withTitle: "打开所在文件夹", action: #selector(contextRevealInFolder), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: item.isPinned ? "取消收藏 (⌥S)" : "收藏 (⌥S)", action: #selector(contextTogglePin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "删除 (⌥⌫)", action: #selector(contextDelete), keyEquivalent: "").target = self

        NSMenu.popUpContextMenu(menu, with: event, for: tableView)
    }

    private func canOfferRevealInFolder(for item: ClipItem) -> Bool {
        switch item.kind {
        case .file:
            guard !item.filePaths.isEmpty else { return false }
            // Avoid synchronous VFS stat on external /Volumes/... mounts during right-click menu popup.
            if item.filePaths.contains(where: { $0.hasPrefix("/Volumes/") }) {
                return true
            }
            return item.filePaths.contains { FileManager.default.fileExists(atPath: $0) }
        case .image:
            guard let filename = item.imageFilename else { return false }
            let url = imageStore.imagesDirectory.appendingPathComponent(filename)
            return FileManager.default.fileExists(atPath: url.path)
        case .text:
            return false
        }
    }

    private func revealableURLs(for item: ClipItem) -> [URL] {
        let fm = FileManager.default
        switch item.kind {
        case .file:
            return item.filePaths
                .filter { fm.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
        case .image:
            guard let filename = item.imageFilename else { return [] }
            let url = imageStore.imagesDirectory.appendingPathComponent(filename)
            return fm.fileExists(atPath: url.path) ? [url] : []
        case .text:
            return []
        }
    }

    private func currentRowForContextMenuItem() -> Int? {
        guard let id = contextMenuItemID else { return nil }
        return items.firstIndex(where: { $0.id == id })
    }

    @objc private func contextPaste() {
        guard let row = currentRowForContextMenuItem() else { return }
        pasteItem(at: row, forceCopyOnly: false)
    }

    @objc private func contextPasteAlternateFormat() {
        guard let row = currentRowForContextMenuItem() else { return }
        pasteItem(at: row, forceCopyOnly: false, overridePlainText: !settings.pasteWithoutFormatting)
    }

    @objc private func contextCopyOnly() {
        guard let row = currentRowForContextMenuItem() else { return }
        pasteItem(at: row, forceCopyOnly: true)
    }

    @objc private func contextRevealInFolder() {
        guard let row = currentRowForContextMenuItem() else { return }
        let targetItem = items[row]
        hide()
        cellIOQueue.async { [weak self] in
            guard let self else { return }
            let urls = self.revealableURLs(for: targetItem)
            DispatchQueue.main.async {
                guard !urls.isEmpty else {
                    NSSound.beep()
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        }
    }

    @objc private func contextTogglePin() {
        guard let row = currentRowForContextMenuItem() else { return }
        togglePin(at: row)
    }

    @objc private func contextDelete() {
        guard let row = currentRowForContextMenuItem() else { return }
        deleteItem(at: row)
    }

    @objc private func clearUnpinnedClicked() {
        hide()
        onClearUnpinnedRequested?()
    }

    @objc private func preferencesClicked() {
        hide()
        onOpenPreferences?()
    }

    @objc private func quitClicked() {
        hide()
        onQuitRequested?()
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidChange(_ obj: Notification) {
        scheduleAsyncSearch(query: searchField.stringValue)
    }

    // MARK: - NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipRowView()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < items.count else { return nil }
        let cell: ClipItemCellView
        if let reused = tableView.makeView(withIdentifier: ClipItemCellView.identifier, owner: self) as? ClipItemCellView {
            cell = reused
        } else {
            cell = ClipItemCellView()
            cell.identifier = ClipItemCellView.identifier
        }
        cell.configure(
            item: items[row],
            rowIndex: row,
            imageStore: imageStore,
            fileIconCache: fileIconCache,
            ioQueue: cellIOQueue
        )
        return cell
    }
}
