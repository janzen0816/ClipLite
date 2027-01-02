import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct SavedImageInfo: Sendable {
    public let imageFilename: String
    public let thumbnailFilename: String
    public let width: Int
    public let height: Int
    public let byteSize: Int
}

/// Manages out-of-line disk storage for screenshots and strictly bounded in-memory image caches.
/// All heavy image decoding uses ImageIO downsampling inside autoreleasepools so full-resolution
/// bitmaps never accumulate in RAM.
public final class ImageStore {
    public let imagesDirectory: URL
    public let thumbsDirectory: URL

    private let fileManager = FileManager.default
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()

    private let cacheQueue = DispatchQueue(label: "dev.cliplite.imagestore.cache", qos: .userInitiated)
    private var delayedThumbnailPurgeWorkItem: DispatchWorkItem?

    /// Counters and cache-purge generations so background decodes never repopulate purged caches.
    private let lock = NSLock()
    private var cachedPreviewKeys = Set<String>()
    private var cachedThumbnailKeys = Set<String>()
    private var previewCacheEpoch: UInt64 = 0
    private var thumbnailCacheEpoch: UInt64 = 0

    public init(baseDirectory: URL) throws {
        self.imagesDirectory = baseDirectory.appendingPathComponent("images", isDirectory: true)
        self.thumbsDirectory = baseDirectory.appendingPathComponent("thumbs", isDirectory: true)

        try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)

        // Strict upper bounds so even prolonged scrolling cannot bloat memory.
        thumbnailCache.countLimit = 40
        thumbnailCache.totalCostLimit = 6 * 1024 * 1024 // 6 MB max

        previewCache.countLimit = 3
        previewCache.totalCostLimit = 10 * 1024 * 1024 // 10 MB max
    }

    /// Maximum pixel dimension when transcoding non-native clipboard bitmaps (TIFF/HEIC/BMP) to PNG/JPEG,
    /// bounding peak uncompressed bitmap allocation during transcoding.
    public static let maxTranscodeDimension = 8192

    /// Saves raw image data (PNG/TIFF/JPEG) to disk and creates a tiny downsampled thumbnail on disk.
    /// Does NOT retain any decoded NSImage in RAM.
    public func saveImage(data: Data, id: UUID) -> SavedImageInfo? {
        guard data.count <= ClipboardMonitor.maxRawImageBytes else { return nil }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary) else {
                return nil
            }

            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let rawWidth = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let rawHeight = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
            guard rawWidth > 0 && rawHeight > 0 else { return nil }

            let orientation = (properties?[kCGImagePropertyOrientation] as? Int) ?? 1
            let swapsDimensions = (5...8).contains(orientation)
            var width = swapsDimensions ? rawHeight : rawWidth
            var height = swapsDimensions ? rawWidth : rawHeight
            let maxDimension = max(rawWidth, rawHeight)
            let cappedDimension = min(maxDimension, Self.maxTranscodeDimension)

            let sourceType = CGImageSourceGetType(source) as String?
            let imageFilename: String
            let finalBytes: Data

            if sourceType == UTType.png.identifier {
                imageFilename = "\(id.uuidString).png"
                finalBytes = data
            } else if sourceType == UTType.jpeg.identifier {
                imageFilename = "\(id.uuidString).jpg"
                finalBytes = data
            } else if sourceType == UTType.heic.identifier || sourceType == UTType.heif.identifier {
                // Convert iPhone HEIC/HEIF photos to widely compatible, compact upright JPEG.
                imageFilename = "\(id.uuidString).jpg"
                guard let cgImage = createUprightFullCGImage(
                    from: source,
                    rawMaxDimension: maxDimension,
                    targetMaxDimension: cappedDimension,
                    orientation: orientation
                ),
                      let jpegData = encodeCGImage(cgImage, type: UTType.jpeg.identifier as CFString, quality: 0.90) else {
                    return nil
                }
                width = cgImage.width
                height = cgImage.height
                finalBytes = jpegData
            } else {
                // Convert TIFF or other clipboard bitmap formats to compact upright PNG once.
                imageFilename = "\(id.uuidString).png"
                guard let cgImage = createUprightFullCGImage(
                    from: source,
                    rawMaxDimension: maxDimension,
                    targetMaxDimension: cappedDimension,
                    orientation: orientation
                ),
                      let pngData = encodeCGImage(cgImage, type: UTType.png.identifier as CFString, quality: nil) else {
                    return nil
                }
                width = cgImage.width
                height = cgImage.height
                finalBytes = pngData
            }

            let imageURL = imagesDirectory.appendingPathComponent(imageFilename)
            do {
                try finalBytes.write(to: imageURL, options: .atomic)
            } catch {
                return nil
            }

            // Generate tiny downsampled thumbnail directly via ImageIO (never decodes full 4K bitmap).
            let thumbFilename = "\(id.uuidString).jpg"
            let thumbURL = thumbsDirectory.appendingPathComponent(thumbFilename)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceShouldCache: false,
                kCGImageSourceThumbnailMaxPixelSize: 120
            ]

            if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
               let thumbData = encodeCGImage(thumbCG, type: UTType.jpeg.identifier as CFString, quality: 0.78) {
                try? thumbData.write(to: thumbURL, options: .atomic)
            }

            return SavedImageInfo(
                imageFilename: imageFilename,
                thumbnailFilename: thumbFilename,
                width: width,
                height: height,
                byteSize: finalBytes.count
            )
        }
    }

    /// Pure in-memory cache lookup for list cells (zero disk I/O).
    public func cachedThumbnail(thumbnailFilename: String?, fallbackImageFilename: String?) -> NSImage? {
        guard let key = thumbnailFilename ?? fallbackImageFilename else { return nil }
        return thumbnailCache.object(forKey: key as NSString)
    }

    /// Loads tiny thumbnail for table row display (cached with strict limit).
    public func loadThumbnail(thumbnailFilename: String?, fallbackImageFilename: String?) -> NSImage? {
        cancelDelayedThumbnailPurge()

        let key = thumbnailFilename ?? fallbackImageFilename
        guard let key else { return nil }

        if let cached = thumbnailCache.object(forKey: key as NSString) {
            return cached
        }
        let epoch = lock.withLock { thumbnailCacheEpoch }

        return autoreleasepool {
            let url: URL
            if let thumbnailFilename {
                let candidate = thumbsDirectory.appendingPathComponent(thumbnailFilename)
                if fileManager.fileExists(atPath: candidate.path) {
                    url = candidate
                } else if let fallbackImageFilename {
                    url = imagesDirectory.appendingPathComponent(fallbackImageFilename)
                } else {
                    return nil
                }
            } else if let fallbackImageFilename {
                url = imagesDirectory.appendingPathComponent(fallbackImageFilename)
            } else {
                return nil
            }

            guard let cgImage = downsampleImage(at: url, maxPixelSize: 120) else { return nil }
            let size = NSSize(width: CGFloat(cgImage.width) / 2.0, height: CGFloat(cgImage.height) / 2.0)
            let image = NSImage(cgImage: cgImage, size: size)
            let cost = cgImage.bytesPerRow * cgImage.height
            lock.withLock {
                guard thumbnailCacheEpoch == epoch else { return }
                thumbnailCache.setObject(image, forKey: key as NSString, cost: cost)
                cachedThumbnailKeys.insert(key)
            }
            return image
        }
    }

    /// Loads a bounded-resolution preview image on demand from disk, scaled accurately for the target screen's backingScaleFactor.
    /// Never decodes an entire 4K/6K screenshot into uncompressed RAM.
    public func loadPreviewImage(imageFilename: String, maxPixelSize: Int = 960, backingScale: CGFloat = 2.0) -> NSImage? {
        let scale = max(1.0, backingScale)
        let scaleTag = Int(round(scale * 100))
        let cacheKey = "\(imageFilename)@\(maxPixelSize)@\(scaleTag)"
        if let cached = previewCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        let epoch = lock.withLock { previewCacheEpoch }

        return autoreleasepool {
            let url = imagesDirectory.appendingPathComponent(imageFilename)
            guard let cgImage = downsampleImage(at: url, maxPixelSize: maxPixelSize) else {
                return nil
            }
            let image = NSImage(
                cgImage: cgImage,
                size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
            )
            let cost = cgImage.bytesPerRow * cgImage.height
            lock.withLock {
                guard previewCacheEpoch == epoch else { return }
                previewCache.setObject(image, forKey: cacheKey as NSString, cost: cost)
                cachedPreviewKeys.insert(cacheKey)
            }
            return image
        }
    }

    /// Reads raw original bytes directly from disk for pasting to NSPasteboard without bitmap decoding.
    public func loadOriginalImageData(imageFilename: String) -> (data: Data, pasteboardType: NSPasteboard.PasteboardType)? {
        let url = imagesDirectory.appendingPathComponent(imageFilename)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        if imageFilename.lowercased().hasSuffix(".jpg") || imageFilename.lowercased().hasSuffix(".jpeg") {
            return (data, NSPasteboard.PasteboardType(UTType.jpeg.identifier))
        }
        return (data, .png)
    }

    /// Called immediately when the popup hides: purges large preview cache right away,
    /// and schedules thumbnail cache purge after brief idle delay (2s).
    public func purgeTransientCaches(purgeThumbnailsImmediately: Bool = false) {
        lock.withLock {
            previewCacheEpoch &+= 1
            previewCache.removeAllObjects()
            cachedPreviewKeys.removeAll()
        }

        cancelDelayedThumbnailPurge()
        if purgeThumbnailsImmediately {
            lock.withLock {
                thumbnailCacheEpoch &+= 1
                thumbnailCache.removeAllObjects()
                cachedThumbnailKeys.removeAll()
            }
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    self.thumbnailCacheEpoch &+= 1
                    self.thumbnailCache.removeAllObjects()
                    self.cachedThumbnailKeys.removeAll()
                }
            }
            cacheQueue.async { [weak self] in
                self?.delayedThumbnailPurgeWorkItem = work
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
        }
    }

    public func cancelDelayedThumbnailPurge() {
        cacheQueue.sync {
            delayedThumbnailPurgeWorkItem?.cancel()
            delayedThumbnailPurgeWorkItem = nil
        }
    }

    public func deleteFiles(imageFilename: String?, thumbnailFilename: String?) {
        if let imageFilename {
            let url = imagesDirectory.appendingPathComponent(imageFilename)
            try? fileManager.removeItem(at: url)
        }
        if let thumbnailFilename {
            let url = thumbsDirectory.appendingPathComponent(thumbnailFilename)
            try? fileManager.removeItem(at: url)
            thumbnailCache.removeObject(forKey: thumbnailFilename as NSString)
        }
    }

    public func deleteAllFiles() {
        purgeTransientCaches(purgeThumbnailsImmediately: true)
        for dir in [imagesDirectory, thumbsDirectory] {
            if let urls = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in urls {
                    try? fileManager.removeItem(at: url)
                }
            }
        }
    }

    public func diskUsageBytes() -> Int64 {
        var total: Int64 = 0
        for dir in [imagesDirectory, thumbsDirectory] {
            if let urls = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in urls {
                    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
            }
        }
        return total
    }

    /// For unit test verification of cache eviction behavior.
    public var cachedPreviewCount: Int {
        lock.withLock { cachedPreviewKeys.count }
    }

    public var cachedThumbnailCount: Int {
        lock.withLock { cachedThumbnailKeys.count }
    }

    /// Reads upright pixel dimensions from an image file header without decoding pixels.
    public static func readUprightImageDimensions(at url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawW = props[kCGImagePropertyPixelWidth] as? Int,
              let rawH = props[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        if (5...8).contains(orientation) {
            return (rawH, rawW)
        }
        return (rawW, rawH)
    }

    /// Downsamples an external Finder image file strictly in memory for side-preview display
    /// without storing anything in ClipLite's resource library or caches.
    public static func loadStandaloneCoverImage(at url: URL, maxPixelSize: Int = 720, backingScale: CGFloat = 2.0) -> NSImage? {
        let scale = max(1.0, backingScale)
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary) else {
                return nil
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                return nil
            }
            return NSImage(
                cgImage: cgImage,
                size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
            )
        }
    }

    // MARK: - Private Helpers

    private func createUprightFullCGImage(
        from source: CGImageSource,
        rawMaxDimension: Int,
        targetMaxDimension: Int,
        orientation: Int
    ) -> CGImage? {
        if orientation == 1 && rawMaxDimension <= targetMaxDimension {
            return CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary)
        }
        // Applies EXIF orientation transform and/or hardware downsampling directly to pixel data.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxDimension
        ] as CFDictionary)
    }

    private func downsampleImage(at url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    private func encodeCGImage(_ image: CGImage, type: CFString, quality: CGFloat?) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, type, 1, nil) else {
            return nil
        }
        if let quality {
            let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(destination, image, props as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, image, nil)
        }
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }
}
