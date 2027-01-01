import Carbon
import Foundation

public enum ClipItemKind: Int, Codable, Sendable {
    case text = 0
    case image = 1
    case file = 2
}

public enum HistoryFilter: Int, CaseIterable, Sendable {
    case all = 0
    case text = 1
    case image = 2
    case file = 3
    case favorites = 4

    public static let defaultOrder: [HistoryFilter] = [.all, .text, .image, .file, .favorites]
    public static let reorderableFilters: [HistoryFilter] = [.text, .image, .file, .favorites]

    public var title: String {
        switch self {
        case .all: return "全部"
        case .text: return "文本"
        case .image: return "图片"
        case .file: return "访达"
        case .favorites: return "收藏"
        }
    }

    public var storageKey: String {
        switch self {
        case .all: return "all"
        case .text: return "text"
        case .image: return "image"
        case .file: return "file"
        case .favorites: return "favorites"
        }
    }

    public init?(storageKey: String) {
        switch storageKey {
        case "all": self = .all
        case "text": self = .text
        case "image": self = .image
        case "file": self = .file
        case "favorites": self = .favorites
        default: return nil
        }
    }

    /// Always pins `.all` at index 0 and guarantees all 4 reorderable filters appear exactly once.
    public static func normalizedOrder(_ raw: [HistoryFilter]) -> [HistoryFilter] {
        var result: [HistoryFilter] = [.all]
        var seen: Set<HistoryFilter> = [.all]
        for filter in raw where !seen.contains(filter) {
            result.append(filter)
            seen.insert(filter)
        }
        for filter in reorderableFilters where !seen.contains(filter) {
            result.append(filter)
            seen.insert(filter)
        }
        return result
    }
}

public struct ClipItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipItemKind
    public let title: String
    public let textContent: String?
    public let htmlContent: String?
    public let rtfData: Data?
    public let hasHTML: Bool
    public let hasRTF: Bool
    public let textLength: Int
    public let filePaths: [String]
    public let imageFilename: String?
    public let thumbnailFilename: String?
    public let imageWidth: Int
    public let imageHeight: Int
    public let imageByteSize: Int
    public let contentHash: String
    public var isPinned: Bool
    public let createdAt: Date
    public var lastUsedAt: Date

    public init(
        id: UUID = UUID(),
        kind: ClipItemKind,
        title: String,
        textContent: String? = nil,
        htmlContent: String? = nil,
        rtfData: Data? = nil,
        hasHTML: Bool? = nil,
        hasRTF: Bool? = nil,
        textLength: Int? = nil,
        filePaths: [String] = [],
        imageFilename: String? = nil,
        thumbnailFilename: String? = nil,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        imageByteSize: Int = 0,
        contentHash: String,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.textContent = textContent
        self.htmlContent = htmlContent
        self.rtfData = rtfData
        self.hasHTML = hasHTML ?? (htmlContent != nil)
        self.hasRTF = hasRTF ?? (rtfData != nil)
        self.textLength = textLength ?? (textContent?.count ?? 0)
        self.filePaths = filePaths
        self.imageFilename = imageFilename
        self.thumbnailFilename = thumbnailFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageByteSize = imageByteSize
        self.contentHash = contentHash
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public var hasRichFormatting: Bool {
        hasHTML || hasRTF || htmlContent != nil || rtfData != nil
    }

    public static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "gif", "bmp"
    ]

    public static func isImageFilePath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return !ext.isEmpty && imageFileExtensions.contains(ext)
    }

    public var isSingleImageFile: Bool {
        kind == .file && filePaths.count == 1 && Self.isImageFilePath(filePaths[0])
    }

    public var formattedImageDimensions: String? {
        guard imageWidth > 0 && imageHeight > 0 else { return nil }
        return "\(imageWidth)×\(imageHeight)"
    }

    public var imageFormatLabel: String {
        guard let ext = imageFilename.map({ URL(fileURLWithPath: $0).pathExtension.lowercased() }), !ext.isEmpty else {
            return "图片"
        }
        switch ext {
        case "png": return "PNG 图片"
        case "jpg", "jpeg": return "JPG 图片"
        case "webp": return "WebP 图片"
        case "gif": return "GIF 图片"
        default: return "\(ext.uppercased()) 图片"
        }
    }

    public var formattedImageMeta: String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(imageByteSize), countStyle: .file)
        if let dims = formattedImageDimensions {
            return "\(dims) · \(sizeText)"
        }
        return sizeText
    }
}

public enum PopupPosition: String, CaseIterable {
    case cursor = "cursor"
    case center = "center"
    case menuBar = "menuBar"

    public var displayName: String {
        switch self {
        case .cursor: return "跟随鼠标光标"
        case .center: return "屏幕正中央"
        case .menuBar: return "菜单栏图标下方"
        }
    }
}

public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults: UserDefaults

    private enum Keys {
        static let maxHistoryCount = "maxHistoryCount"
        static let saveImages = "saveImages"
        static let autoPaste = "autoPaste"
        static let pasteWithoutFormatting = "pasteWithoutFormatting"
        static let showPreview = "showPreview"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let popupPosition = "popupPosition"
        static let hotKeyEnabled = "hotKeyEnabled"
        static let hotKeyCode = "hotKeyCode_v2"
        static let hotKeyModifiers = "hotKeyModifiers_v2"
        static let filterOrder = "filterOrder_v1"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var maxHistoryCount: Int {
        get {
            let value = defaults.integer(forKey: Keys.maxHistoryCount)
            return value > 0 ? value : 150
        }
        set {
            defaults.set(max(10, min(newValue, 5000)), forKey: Keys.maxHistoryCount)
        }
    }

    public var saveImages: Bool {
        get {
            if defaults.object(forKey: Keys.saveImages) == nil { return true }
            return defaults.bool(forKey: Keys.saveImages)
        }
        set {
            defaults.set(newValue, forKey: Keys.saveImages)
        }
    }

    public var autoPaste: Bool {
        get {
            if defaults.object(forKey: Keys.autoPaste) == nil { return true }
            return defaults.bool(forKey: Keys.autoPaste)
        }
        set {
            defaults.set(newValue, forKey: Keys.autoPaste)
        }
    }

    public var pasteWithoutFormatting: Bool {
        get {
            defaults.bool(forKey: Keys.pasteWithoutFormatting)
        }
        set {
            defaults.set(newValue, forKey: Keys.pasteWithoutFormatting)
        }
    }

    public var showPreview: Bool {
        get {
            if defaults.object(forKey: Keys.showPreview) == nil { return true }
            return defaults.bool(forKey: Keys.showPreview)
        }
        set {
            defaults.set(newValue, forKey: Keys.showPreview)
        }
    }

    public var showMenuBarIcon: Bool {
        get {
            if defaults.object(forKey: Keys.showMenuBarIcon) == nil { return true }
            return defaults.bool(forKey: Keys.showMenuBarIcon)
        }
        set {
            defaults.set(newValue, forKey: Keys.showMenuBarIcon)
        }
    }

    public var popupPosition: PopupPosition {
        get {
            guard let raw = defaults.string(forKey: Keys.popupPosition),
                  let pos = PopupPosition(rawValue: raw) else {
                return .cursor
            }
            return pos
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.popupPosition)
        }
    }

    public var hotKeyEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.hotKeyEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.hotKeyEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.hotKeyEnabled)
        }
    }

    /// Default hotkey: Control + V
    public var hotKeyCode: UInt32 {
        get {
            if defaults.object(forKey: Keys.hotKeyCode) == nil {
                return UInt32(kVK_ANSI_V)
            }
            return UInt32(defaults.integer(forKey: Keys.hotKeyCode))
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.hotKeyCode)
        }
    }

    public var hotKeyModifiers: UInt32 {
        get {
            if defaults.object(forKey: Keys.hotKeyModifiers) == nil {
                return UInt32(controlKey)
            }
            return UInt32(defaults.integer(forKey: Keys.hotKeyModifiers))
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.hotKeyModifiers)
        }
    }

    /// Order of top filter pills (`.all` is always pinned first; remaining 4 are user-reorderable).
    public var filterOrder: [HistoryFilter] {
        get {
            guard let keys = defaults.stringArray(forKey: Keys.filterOrder) else {
                return HistoryFilter.defaultOrder
            }
            let parsed = keys.compactMap(HistoryFilter.init(storageKey:))
            return HistoryFilter.normalizedOrder(parsed)
        }
        set {
            let normalized = HistoryFilter.normalizedOrder(newValue)
            defaults.set(normalized.map(\.storageKey), forKey: Keys.filterOrder)
        }
    }
}
