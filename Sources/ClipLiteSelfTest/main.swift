import AppKit
import Carbon
import ClipLiteCore
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func makeSyntheticPNG(width: Int, height: Int) -> Data {
    return autoreleasepool {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fatalError("Failed to create CGContext")
        }
        ctx.setFillColor(red: 0.16, green: 0.42, blue: 0.78, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1.0)
        ctx.fill(CGRect(x: 200, y: 200, width: width - 400, height: height - 400))

        guard let cgImage = ctx.makeImage() else {
            fatalError("Failed to create CGImage")
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            fatalError("Failed to finalize PNG")
        }
        return data as Data
    }
}

let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("ClipLiteSelfTest-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

// 1. Test HistoryStore
let store = try HistoryStore(databaseURL: tempDir.appendingPathComponent("test.sqlite"))
let item1 = ClipItem(kind: .text, title: "Hello World", textContent: "Hello World", contentHash: "h1")
let item2 = ClipItem(kind: .text, title: "Swift Clipboard", textContent: "Swift Clipboard", contentHash: "h2")
let item3 = ClipItem(
    kind: .image,
    title: "图片 3840×2160",
    imageFilename: "img3.png",
    thumbnailFilename: "img3.jpg",
    imageWidth: 3840,
    imageHeight: 2160,
    imageByteSize: 1024,
    contentHash: "h3"
)

_ = store.upsert(item1, maxUnpinned: 10)
_ = store.upsert(item2, maxUnpinned: 10)
_ = store.upsert(item3, maxUnpinned: 10)
check(store.totalCount() == 3, "Expected 3 items")

let dupResult = store.upsert(
    ClipItem(kind: .text, title: "Hello World", textContent: "Hello World", contentHash: "h1"),
    maxUnpinned: 10
)
check(!dupResult.inserted && dupResult.bumpedExisting && store.totalCount() == 3, "Duplicate hash should bump existing item")

check(store.togglePin(id: item2.id), "Favorite toggle should succeed")
check(store.fetchItems(filter: .all).first?.contentHash == "h1", "All filter should remain chronological (favorites do not crowd top)")
let favOnly = store.fetchItems(filter: .favorites)
check(favOnly.count == 1 && favOnly.first?.id == item2.id, "Favorites filter should return only favorited items")
let imgOnly = store.fetchItems(filter: .image)
check(imgOnly.count == 1 && imgOnly.first?.contentHash == "h3", "Image filter should return only images")
let txtOnly = store.fetchItems(filter: .text)
check(txtOnly.count == 2, "Text filter should return only text items")

let filtered = store.fetchItems(searchQuery: "Hello")
check(filtered.count == 1 && filtered.first?.contentHash == "h1", "Search filter should match")

let pruned = store.pruneOverflow(maxUnpinned: 1)
check(store.totalCount() == 2, "Overflow prune should keep 1 favorite + 1 regular")
check(pruned.count == 1 && pruned.first?.imageFilename == "img3.png", "Prune should return evicted image ref")

_ = store.clearUnpinned()
check(store.totalCount() == 1 && store.fetchItems(filter: .favorites).first?.id == item2.id, "Clear regular should keep favorites")
print("PASS: HistoryStore (upsert, dedup, favorites, kind filters, search, overflow prune, clear)")

// 2. Test ImageStore with 15 x 4K screenshots
let imageStore = try ImageStore(baseDirectory: tempDir)
let sample4KPNG = makeSyntheticPNG(width: 3840, height: 2160)
let baselineMB = Double(MemoryMetrics.currentPhysicalFootprintBytes()) / (1024 * 1024)

var savedList: [SavedImageInfo] = []
for _ in 0..<15 {
    let id = UUID()
    guard let saved = imageStore.saveImage(data: sample4KPNG, id: id) else {
        check(false, "saveImage failed")
        exit(1)
    }
    check(saved.width == 3840 && saved.height == 2160, "Original 4K dimensions preserved")
    savedList.append(saved)
}

for saved in savedList {
    guard let thumb = imageStore.loadThumbnail(
        thumbnailFilename: saved.thumbnailFilename,
        fallbackImageFilename: saved.imageFilename
    ) else {
        check(false, "loadThumbnail failed")
        exit(1)
    }
    check(max(thumb.size.width, thumb.size.height) <= 65, "Thumbnail must be downsampled")

    guard let preview = imageStore.loadPreviewImage(imageFilename: saved.imageFilename, maxPixelSize: 960) else {
        check(false, "loadPreviewImage failed")
        exit(1)
    }
    check(max(preview.size.width, preview.size.height) <= 480, "Preview logical size must be downsampled to <= 480pt (960px @2x)")
}

let peakMB = Double(MemoryMetrics.currentPhysicalFootprintBytes()) / (1024 * 1024)

guard let rawPaste = imageStore.loadOriginalImageData(imageFilename: savedList[0].imageFilename) else {
    check(false, "loadOriginalImageData failed")
    exit(1)
}
check(rawPaste.data.count == sample4KPNG.count && rawPaste.pasteboardType == .png, "Original PNG bytes preserved losslessly")

imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
check(imageStore.cachedPreviewCount == 0 && imageStore.cachedThumbnailCount == 0, "Transient caches must purge to 0")

let afterPurgeMB = Double(MemoryMetrics.currentPhysicalFootprintBytes()) / (1024 * 1024)
print(String(
    format: "PASS: ImageStore 15x4K test | baseline=%.1f MB | peak=%.1f MB | after-purge=%.1f MB",
    baselineMB, peakMB, afterPurgeMB
))
check(afterPurgeMB < 100.0, "Memory after purge should stay well under 100 MB (got \(afterPurgeMB) MB)")

imageStore.deleteAllFiles()
check(imageStore.diskUsageBytes() == 0, "Disk usage should be 0 after deleteAllFiles")

// 3. Test non-overlapping preview placement on left, center, and right edge
let screenRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
let desired = NSSize(width: 400, height: 320)
for anchorX in [CGFloat(8), 300, 535, 900, 1062] {
    let anchor = NSRect(x: anchorX, y: 240, width: 370, height: 420)
    let previewRect = PreviewPanelController.computeNonOverlappingFrame(
        desiredSize: desired,
        beside: anchor,
        in: screenRect
    )
    check(!previewRect.intersects(anchor), "Preview \(previewRect) must never overlap popup \(anchor)")
    check(screenRect.contains(previewRect), "Preview \(previewRect) must stay inside screen \(screenRect)")
}
print("PASS: PreviewPanel non-overlapping geometry across all screen positions")

// 4. Test HTML rich-text persistence + NSPasteboardItem round-trip (isolated unique pasteboard)
let wechatHTML = """
<section id="wechat-content" style="font-size: 15px; color: #2f2a26;">
  <p style="font-size: 19px; font-weight: 700; color: #4a2416;">写给牵挂子女的父母：过年聊几句安心的话</p>
</section>
"""
let wechatPlain = "写给牵挂子女的父母：过年聊几句安心的话"
let richItem = ClipItem(
    kind: .text,
    title: wechatPlain,
    textContent: wechatPlain,
    htmlContent: wechatHTML,
    contentHash: "rich_wechat_1"
)
_ = store.upsert(richItem, maxUnpinned: 10)
let fetchedRichSummary = store.fetchItems(searchQuery: "过年聊几句").first
check(fetchedRichSummary != nil, "Rich HTML item should be stored and searchable")
check(fetchedRichSummary?.hasHTML == true, "Summary row must carry hasHTML flag")
check(fetchedRichSummary?.htmlContent == nil, "Summary row must NOT hydrate full HTML blob in list fetch")

let fetchedRich = store.fetchFullItem(id: fetchedRichSummary!.id)
check(fetchedRich != nil, "fetchFullItem should hydrate full rich item on demand")
check(fetchedRich?.htmlContent == wechatHTML, "Stored HTML markup must match exactly")

guard let richPBItem = PasteService.buildTextPasteboardItem(for: fetchedRich!, stripFormatting: false) else {
    check(false, "Building rich HTML NSPasteboardItem should succeed")
    exit(1)
}
let restoredHTMLData = richPBItem.data(forType: .html)
let restoredHTML = restoredHTMLData.flatMap { String(data: $0, encoding: .utf8) }
let restoredPlain = richPBItem.string(forType: .string)
check(richPBItem.types.first == .html, "public.html should be declared first on NSPasteboardItem")
check(restoredHTML != nil && restoredHTML!.contains("charset=\"utf-8\""), "Restored HTML must include UTF-8 charset")
check(restoredHTML!.contains("color: #4a2416"), "Restored HTML must keep inline styles")
check(restoredHTML!.contains("写给牵挂子女的父母"), "Restored HTML must preserve Chinese text")
check(restoredPlain == wechatPlain, "Restored plain text fallback must match")

guard let plainPBItem = PasteService.buildTextPasteboardItem(for: fetchedRich!, stripFormatting: true) else {
    check(false, "Building plain-only NSPasteboardItem should succeed")
    exit(1)
}
check(plainPBItem.data(forType: .html) == nil, "Plain-text mode must strip public.html")
check(plainPBItem.string(forType: .string) == wechatPlain, "Plain-text mode must preserve text")
print("PASS: HTML rich-text persistence, UTF-8 NSPasteboardItem flavors, and stripFormatting toggle")

// 5. Verify >30 pinned items never crowd out new unpinned items in fetchItems
let pinStore = try HistoryStore(databaseURL: tempDir.appendingPathComponent("pin-test.sqlite"))
for i in 0..<35 {
    let p = ClipItem(kind: .text, title: "Pinned \(i)", textContent: "Pinned \(i)", contentHash: "p\(i)", isPinned: true)
    _ = pinStore.upsert(p, maxUnpinned: 10)
}
let fresh = ClipItem(kind: .text, title: "Brand New Unpinned", textContent: "Brand New Unpinned", contentHash: "fresh1", isPinned: false)
_ = pinStore.upsert(fresh, maxUnpinned: 10)
let allVisible = pinStore.fetchItems(unpinnedLimit: 10)
check(allVisible.count == 36, "Expected all 35 pinned + 1 unpinned (got \(allVisible.count))")
check(allVisible.contains(where: { $0.contentHash == "fresh1" }), "New unpinned item must remain visible even with 35 pinned items")
print("PASS: Pinned overflow visibility (>30 pinned items still shows new unpinned items)")

// 6. Test PasteService: failure must never clobber existing pasteboard, and Cmd+V guards must block stale/mismatched sends
final class MockPasteboard: PasteboardWriting {
    var changeCount: Int = 10
    var lastText: String? = "Original Clipboard Text"
    var lastData: Data?

    @discardableResult
    func clearContents() -> Int {
        changeCount += 1
        lastText = nil
        lastData = nil
        return changeCount
    }

    @discardableResult
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        if let pbItem = objects.first as? NSPasteboardItem {
            lastText = pbItem.string(forType: .string)
            return true
        }
        if !objects.isEmpty {
            return true
        }
        return false
    }

    @discardableResult
    func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        lastData = data
        return data != nil
    }
}

let testDefaults = UserDefaults(suiteName: "dev.cliplite.selftest.\(UUID().uuidString)")!
let testSettings = AppSettings(defaults: testDefaults)
testSettings.autoPaste = true
let mockPB = MockPasteboard()
var mockFrontPID: pid_t? = 4242
var cmdVCount = 0

let pasteTestStore = try HistoryStore(databaseURL: tempDir.appendingPathComponent("paste-test.sqlite"))
let pasteTestImageStore = try ImageStore(baseDirectory: tempDir.appendingPathComponent("paste-img", isDirectory: true))
let pasteMonitor = ClipboardMonitor(historyStore: pasteTestStore, imageStore: pasteTestImageStore, settings: testSettings)
let pasteService = PasteService(
    imageStore: pasteTestImageStore,
    historyStore: pasteTestStore,
    monitor: pasteMonitor,
    settings: testSettings,
    pasteboardProvider: { mockPB },
    frontmostPIDProvider: { mockFrontPID },
    accessibilityChecker: { true },
    commandVSender: { cmdVCount += 1 }
)

// 6a. Missing image file must fail WITHOUT clearing existing clipboard or sending Cmd+V
let missingImg = ClipItem(
    kind: .image,
    title: "Missing Image",
    imageFilename: "does-not-exist.png",
    thumbnailFilename: "does-not-exist.jpg",
    contentHash: "missing_img"
)
let missingOutcome = pasteService.selectAndPaste(item: missingImg, targetPID: 4242, activateTarget: { true })
check(missingOutcome == .failed, "Missing image should return .failed")
check(mockPB.lastText == "Original Clipboard Text", "Failed paste must NOT clear existing clipboard text")
check(mockPB.changeCount == 10, "Failed paste must NOT bump pasteboard changeCount")

// 6b. Empty file list must fail WITHOUT clearing clipboard
let emptyFileItem = ClipItem(kind: .file, title: "Empty", filePaths: [], contentHash: "empty_file")
check(pasteService.selectAndPaste(item: emptyFileItem, targetPID: 4242, activateTarget: { true }) == .failed, "Empty files must fail")
check(mockPB.lastText == "Original Clipboard Text" && mockPB.changeCount == 10, "Empty file failure must preserve clipboard")

// 6c. Nil target PID must copy without sending Cmd+V
let goodItem = ClipItem(kind: .text, title: "Valid Item", textContent: "Valid Item", contentHash: "valid_1")
_ = pasteTestStore.upsert(goodItem, maxUnpinned: 10)
let noTargetOutcome = pasteService.selectAndPaste(item: goodItem, targetPID: nil, activateTarget: { false })
check(noTargetOutcome == .copiedOnlyNoTarget, "Nil target must return .copiedOnlyNoTarget")
check(mockPB.lastText == "Valid Item", "Clipboard should receive valid item")

// 6d. Frontmost app switches away before settle delay completes -> must NOT send Cmd+V
mockFrontPID = 4242
let switchOutcome = pasteService.selectAndPaste(item: goodItem, targetPID: 4242, activateTarget: { true })
check(switchOutcome == .pastedAutomatically, "Should schedule paste")
mockFrontPID = 9999 // User switched to another app during 25ms settle!
RunLoop.main.run(until: Date().addingTimeInterval(0.06))
check(cmdVCount == 0, "Must NOT send Cmd+V if frontmost app changed during settle (got \(cmdVCount))")

// 6e. External clipboard write during settle delay -> must NOT send Cmd+V
mockFrontPID = 4242
_ = pasteService.selectAndPaste(item: goodItem, targetPID: 4242, activateTarget: { true })
mockPB.changeCount += 1 // External copy happened before Cmd+V!
RunLoop.main.run(until: Date().addingTimeInterval(0.06))
check(cmdVCount == 0, "Must NOT send Cmd+V if clipboard changed during settle (got \(cmdVCount))")

// 6f. Two rapid selections -> superseded operation must cancel, Cmd+V sent exactly once
mockFrontPID = 4242
let goodItem2 = ClipItem(kind: .text, title: "Second Item", textContent: "Second Item", contentHash: "valid_2")
_ = pasteTestStore.upsert(goodItem2, maxUnpinned: 10)
_ = pasteService.selectAndPaste(item: goodItem, targetPID: 4242, activateTarget: { true })
_ = pasteService.selectAndPaste(item: goodItem2, targetPID: 4242, activateTarget: { true })
RunLoop.main.run(until: Date().addingTimeInterval(0.06))
check(cmdVCount == 1 && mockPB.lastText == "Second Item", "Rapid double selection should send Cmd+V once for latest item (got \(cmdVCount))")
print("PASS: PasteService safety (failure preserves clipboard, frontmost/changeCount/supersede guards)")

// 7. Test SQLite transaction & lock safety (locked DB must never return media refs to delete)
let lockDBURL = tempDir.appendingPathComponent("lock-test.sqlite")
let lockStore = try HistoryStore(databaseURL: lockDBURL)
let lockedImgItem = ClipItem(
    kind: .image,
    title: "Locked Img",
    imageFilename: "locked.png",
    thumbnailFilename: "locked.jpg",
    contentHash: "locked_h1"
)
let insRes = lockStore.upsert(lockedImgItem, maxUnpinned: 10)
check(insRes.inserted && lockStore.totalCount() == 1, "Initial locked-test insert must succeed")

var blockerDB: OpaquePointer?
check(sqlite3_open_v2(lockDBURL.path, &blockerDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "Open second SQLite connection")
check(sqlite3_exec(blockerDB, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK, "Acquire write lock on second connection")

let blockedClear = lockStore.clearAll()
check(blockedClear.isEmpty, "Locked clearAll must return NO media refs to delete")
check(lockStore.totalCount() == 1, "Locked clearAll must leave DB row intact")

let blockedInsert = lockStore.upsert(
    ClipItem(kind: .image, title: "Blocked Insert", imageFilename: "new.png", contentHash: "locked_h2"),
    maxUnpinned: 10
)
check(!blockedInsert.inserted && !blockedInsert.bumpedExisting, "Locked insert must report inserted=false")

check(sqlite3_exec(blockerDB, "ROLLBACK;", nil, nil, nil) == SQLITE_OK, "Release write lock")
sqlite3_close(blockerDB)

let realClear = lockStore.clearAll()
check(realClear.count == 1 && realClear.first?.imageFilename == "locked.png", "Unlocked clearAll must return committed media ref")
check(lockStore.totalCount() == 0, "Unlocked clearAll must delete DB row")
print("PASS: SQLite transaction & lock safety (no premature image deletion on DB write failure)")

// 8. Test unpin immediate prune + embedded NUL byte round-trip
let edgeStore = try HistoryStore(databaseURL: tempDir.appendingPathComponent("edge-test.sqlite"))
let pinnedItem = ClipItem(
    kind: .text,
    title: "Pinned Old",
    textContent: "Pinned Old",
    contentHash: "edge_pin",
    isPinned: true,
    createdAt: Date(timeIntervalSince1970: 100),
    lastUsedAt: Date(timeIntervalSince1970: 100)
)
_ = edgeStore.upsert(pinnedItem, maxUnpinned: 10)
for i in 0..<10 {
    let u = ClipItem(
        kind: .text,
        title: "Unpinned \(i)",
        textContent: "Unpinned \(i)",
        contentHash: "edge_u_\(i)",
        isPinned: false,
        createdAt: Date(timeIntervalSince1970: 200 + Double(i)),
        lastUsedAt: Date(timeIntervalSince1970: 200 + Double(i))
    )
    _ = edgeStore.upsert(u, maxUnpinned: 10)
}
check(edgeStore.totalCount() == 11, "Expected 1 pinned + 10 unpinned")
let unpinResult = edgeStore.togglePin(id: pinnedItem.id, maxUnpinned: 10)
check(unpinResult.succeeded && edgeStore.totalCount() == 10, "Unpinning must immediately prune overflow back to 10 (got \(edgeStore.totalCount()))")
check(edgeStore.fetchItems(searchQuery: "Pinned Old").isEmpty, "Evicted oldest unpinned item must not linger in search")

let nulText = "abc\0def"
let nulItem = ClipItem(kind: .text, title: "NUL Test", textContent: nulText, contentHash: "nul_1")
_ = edgeStore.upsert(nulItem, maxUnpinned: 20)
let nulLoaded = edgeStore.fetchFullItem(id: nulItem.id)
check(nulLoaded?.textContent == nulText && nulLoaded?.textContent?.utf8.count == 7, "Embedded NUL byte text must survive round-trip intact")
print("PASS: Unpin immediate prune & embedded NUL-byte UTF-8 round-trip")

// 9. Test HTML-only full plain text, RTF-only capture, and 4.8 MB title performance
let longChinese = String(repeating: "剪贴板测试文字内容，", count: 50) // 500 Chinese chars
let htmlOnlyData = "<p>\(longChinese)</p><div>第二段 &amp; &lt;tag&gt;</div>".data(using: .utf8)!
guard let htmlPrepared = ClipboardMonitor.prepareTextCapture(rawText: nil, htmlData: htmlOnlyData, rtfData: nil) else {
    check(false, "HTML-only capture must succeed")
    exit(1)
}
check(htmlPrepared.text.contains(longChinese), "HTML-only textContent must preserve full 500 chars without truncation")
check(htmlPrepared.text.contains("第二段 & <tag>"), "HTML-only textContent must preserve line & decode entities")
check(!htmlPrepared.text.hasSuffix("…"), "Ellipsis must only appear in previewTitle, not textContent")
check(htmlPrepared.previewTitle.hasSuffix("…") && htmlPrepared.previewTitle.count == 121, "previewTitle must be truncated to 120 chars + ellipsis")

let rtfSource = NSAttributedString(string: "仅包含RTF格式的正文\n保留第二行内容")
let rtfBytes = try rtfSource.data(
    from: NSRange(location: 0, length: rtfSource.length),
    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
)
guard let rtfPrepared = ClipboardMonitor.prepareTextCapture(rawText: nil, htmlData: nil, rtfData: rtfBytes) else {
    check(false, "RTF-only capture must succeed")
    exit(1)
}
check(rtfPrepared.text.contains("仅包含RTF格式的正文") && rtfPrepared.text.contains("保留第二行内容"), "RTF-only capture must extract full text")
check(rtfPrepared.rtfData == rtfBytes, "RTF-only capture must preserve original RTF data")

let huge4_8MB = String(repeating: "Hello   world\tfrom   ClipLite\n", count: 160_000) // ~4.8 MB
let t0 = CFAbsoluteTimeGetCurrent()
let hugeTitle = ClipboardMonitor.makeTitle(from: huge4_8MB)
let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
check(hugeTitle.hasPrefix("Hello world from ClipLite") && hugeTitle.hasSuffix("…"), "Huge text title must collapse whitespace and truncate cleanly")
check(elapsedMs < 20.0, "4.8 MB makeTitle must finish in <20ms (got \(elapsedMs) ms)")
print(String(format: "PASS: Rich-text-only capture (HTML/RTF) & 4.8 MB title speed (%.3f ms)", elapsedMs))

// 10. Test consistent preview side (never jumping left/right between text and wide image at the same anchor)
let mbpScreen = NSRect(x: 0, y: 0, width: 1512, height: 950)
let slightlyRightAnchor = NSRect(x: 710, y: 260, width: 370, height: 340)
let textPreviewFrame = PreviewPanelController.computeNonOverlappingFrame(
    desiredSize: NSSize(width: 360, height: 340),
    beside: slightlyRightAnchor,
    in: mbpScreen,
    preserveHeight: true
)
let wideImgPreviewFrame = PreviewPanelController.computeNonOverlappingFrame(
    desiredSize: NSSize(width: 580, height: 430),
    beside: slightlyRightAnchor,
    in: mbpScreen,
    preserveHeight: false
)
let textOnRight = textPreviewFrame.minX >= slightlyRightAnchor.maxX
let wideOnRight = wideImgPreviewFrame.minX >= slightlyRightAnchor.maxX
check(textOnRight == wideOnRight, "Text and wide image previews must stay on the SAME side for a given popup position")
check(!textPreviewFrame.intersects(slightlyRightAnchor) && !wideImgPreviewFrame.intersects(slightlyRightAnchor), "Previews must not overlap popup")

let centeredAnchor = NSRect(x: 571, y: 260, width: 370, height: 340)
let centeredText = PreviewPanelController.computeNonOverlappingFrame(
    desiredSize: NSSize(width: 360, height: 340),
    beside: centeredAnchor,
    in: mbpScreen,
    preserveHeight: true
)
let centeredWide = PreviewPanelController.computeNonOverlappingFrame(
    desiredSize: NSSize(width: 580, height: 430),
    beside: centeredAnchor,
    in: mbpScreen,
    preserveHeight: false
)
check(centeredText.minX >= centeredAnchor.maxX && centeredWide.minX >= centeredAnchor.maxX, "Centered popup should consistently place both previews on the right")

// 11. Test Universal Clipboard ephemeral image detection & deleted-file paste protection
let universalJPEG = URL(fileURLWithPath: "/Users/Apple/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/items/36585F6E/IMG_4207.jpeg")
let universalPNG = URL(fileURLWithPath: "/Users/Apple/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/items/36585F6E/IMG_4206.png")
let universalHEIC = URL(fileURLWithPath: "/Users/Apple/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/items/36585F6E/IMG_4208.heic")
let universalPDF = URL(fileURLWithPath: "/Users/Apple/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/items/36585F6E/doc.pdf")
let normalFinderJPEG = URL(fileURLWithPath: "/Users/Apple/Desktop/IMG_4207.jpeg")

check(ClipboardMonitor.isEphemeralImageFileURL(universalJPEG), "Universal Clipboard JPEG must be detected as ephemeral image")
check(ClipboardMonitor.isEphemeralImageFileURL(universalPNG), "Universal Clipboard PNG must be detected as ephemeral image")
check(ClipboardMonitor.isEphemeralImageFileURL(universalHEIC), "Universal Clipboard HEIC must be detected as ephemeral image")
check(!ClipboardMonitor.isEphemeralImageFileURL(universalPDF), "Non-image Universal Clipboard file must remain a file")
check(!ClipboardMonitor.isEphemeralImageFileURL(normalFinderJPEG), "Regular Finder image file must remain a file")

let deadFileItem = ClipItem(kind: .file, title: "IMG_4207.jpeg", filePaths: [universalJPEG.path], contentHash: "dead_uc_file")
let prevChangeCount = mockPB.changeCount
let prevPBText = mockPB.lastText
check(pasteService.selectAndPaste(item: deadFileItem, targetPID: 4242, activateTarget: { true }) == .failed, "Deleted file path must return .failed")
check(mockPB.changeCount == prevChangeCount && mockPB.lastText == prevPBText, "Deleted file failure must preserve current clipboard")
print("PASS: Consistent preview side & Universal Clipboard ephemeral image handling")

// 12. Test shortcut modifier guard & type-first primary image classification
check(!ShortcutRecorderView.isValidShortcutModifiers([]), "Bare key without modifiers must be rejected")
check(!ShortcutRecorderView.isValidShortcutModifiers(.shift), "Shift-only shortcut must be rejected")
check(ShortcutRecorderView.isValidShortcutModifiers(.control), "Control shortcut must be accepted")
check(ShortcutRecorderView.isValidShortcutModifiers([.command, .shift]), "Cmd+Shift shortcut must be accepted")

check(
    !ClipboardMonitor.shouldCaptureAsPrimaryImage(
        declaredTypes: [.rtf, .string, .tiff],
        rawText: "Word/Excel cells",
        saveImages: true
    ),
    "RTF + plain text + promised TIFF must NOT be classified as primary image"
)
check(
    ClipboardMonitor.shouldCaptureAsPrimaryImage(
        declaredTypes: [.png, .tiff],
        rawText: nil,
        saveImages: true
    ),
    "Pure screenshot PNG/TIFF must be classified as primary image"
)
check(
    ClipboardMonitor.shouldCaptureAsPrimaryImage(
        declaredTypes: [.png, .string],
        rawText: "https://example.com/photo.png",
        saveImages: true
    ),
    "Browser Copy Image (PNG + image URL) must be classified as primary image"
)
check(
    !ClipboardMonitor.shouldCaptureAsPrimaryImage(
        declaredTypes: [.png],
        rawText: nil,
        saveImages: false
    ),
    "Image capture must respect saveImages=false"
)
print("PASS: Shortcut modifier guard & metadata-first pasteboard image classification")

// 13. Test unified Finder preview metadata (creation date, folder size, .app package size, multi-item size, missing file) & image filter inclusion
let sampleFileURL = tempDir.appendingPathComponent("sample-clip.txt")
try Data(repeating: 0x41, count: 2048).write(to: sampleFileURL)
let singleFilePreview = PreviewPanelController.buildFilePreview(
    paths: [sampleFileURL.path],
    copiedRelativeTime: "刚刚"
)
let singleBody = singleFilePreview.attributedBody.string
check(singleBody.contains("sample-clip.txt") && singleBody.contains("创建于 "), "File preview body must show filename and creation date")
check(singleFilePreview.metaLine.hasPrefix("访达 · ") && singleFilePreview.metaLine.contains("刚刚"), "File preview footer must follow unified Finder format")

let sampleFolderURL = tempDir.appendingPathComponent("sample-folder", isDirectory: true)
try FileManager.default.createDirectory(at: sampleFolderURL, withIntermediateDirectories: true)
try Data(repeating: 0x42, count: 4096).write(to: sampleFolderURL.appendingPathComponent("inside.txt"))
try Data("hidden".utf8).write(to: sampleFolderURL.appendingPathComponent(".DS_Store"))
let folderPreview = PreviewPanelController.buildFilePreview(paths: [sampleFolderURL.path], copiedRelativeTime: "刚刚")
check(folderPreview.metaLine.hasPrefix("访达 · 含 1 项 · ") && folderPreview.metaLine.contains("KB"), "Folder preview footer must show visible item count and total size")

let sampleAppURL = tempDir.appendingPathComponent("Demo.app", isDirectory: true)
let sampleAppContents = sampleAppURL.appendingPathComponent("Contents", isDirectory: true)
try FileManager.default.createDirectory(at: sampleAppContents, withIntermediateDirectories: true)
try Data(repeating: 0x43, count: 8192).write(to: sampleAppContents.appendingPathComponent("DemoBin"))
let appPreview = PreviewPanelController.buildFilePreview(paths: [sampleAppURL.path], copiedRelativeTime: "刚刚")
check(appPreview.metaLine.hasPrefix("访达 · ") && appPreview.metaLine.contains("KB") && !appPreview.metaLine.contains("含 1 项"), ".app package footer must show total byte size without folder child count")

let multiPreview = PreviewPanelController.buildFilePreview(paths: [sampleFileURL.path, sampleFolderURL.path], copiedRelativeTime: "刚刚")
check(multiPreview.metaLine.hasPrefix("访达 · 共 2 项 · ") && multiPreview.metaLine.contains("KB"), "Multi-item preview footer must include summed size")

let sampleFinderPNG = tempDir.appendingPathComponent("poster.png")
try makeSyntheticPNG(width: 640, height: 360).write(to: sampleFinderPNG)
let finderImgPreview = PreviewPanelController.buildFilePreview(paths: [sampleFinderPNG.path], copiedRelativeTime: "刚刚")
check(finderImgPreview.metaLine.contains("访达 · 640×360 · "), "Finder single image footer must show dimensions")
check(ImageStore.loadStandaloneCoverImage(at: sampleFinderPNG, maxPixelSize: 320) != nil, "Standalone Finder image cover must load in memory")

let finderFilterStore = try HistoryStore(databaseURL: tempDir.appendingPathComponent("finder-filter.sqlite"))
let finderImgItem = ClipItem(kind: .file, title: "poster.png", textContent: sampleFinderPNG.path, filePaths: [sampleFinderPNG.path], imageWidth: 640, imageHeight: 360, contentHash: "fimg1")
let finderVidItem = ClipItem(kind: .file, title: "demo.mp4", textContent: "/tmp/demo.mp4", filePaths: ["/tmp/demo.mp4"], contentHash: "fvid1")
_ = finderFilterStore.upsert(finderImgItem, maxUnpinned: 10)
_ = finderFilterStore.upsert(finderVidItem, maxUnpinned: 10)
check(finderFilterStore.fetchItems(filter: .image).map(\.id) == [finderImgItem.id], "Image filter must include single Finder image files and exclude videos")
check(finderFilterStore.fetchItems(filter: .file).count == 2, "Finder filter must include all Finder items")

let missingPreview = PreviewPanelController.buildFilePreview(
    paths: [tempDir.appendingPathComponent("missing-file.mp4").path],
    copiedRelativeTime: "刚刚"
)
check(missingPreview.attributedBody.string.contains("已被移动或删除"), "Missing file preview must indicate deleted/moved status")
check(missingPreview.metaLine == "访达 · 已失效 · 刚刚", "Missing file footer must follow unified Finder format")
print("PASS: Unified Finder preview metadata, folder count, standalone image cover & filter inclusion")

// 14. Test custom filter order normalization & persistence (`.all` pinned at index 0)
let filterOrderSuiteName = "dev.cliplite.selftest.filterorder.\(UUID().uuidString)"
let filterOrderDefaults = UserDefaults(suiteName: filterOrderSuiteName)!
defer { filterOrderDefaults.removePersistentDomain(forName: filterOrderSuiteName) }
let filterOrderSettings = AppSettings(defaults: filterOrderDefaults)
check(filterOrderSettings.filterOrder == [.all, .text, .image, .file, .favorites], "Default filter order must place favorites at far right")

filterOrderSettings.filterOrder = [.favorites, .image, .all, .file, .text, .favorites]
check(filterOrderSettings.filterOrder == [.all, .favorites, .image, .file, .text], "Normalized filter order must pin .all first and deduplicate")

filterOrderDefaults.set(["image", "unknown_key"], forKey: "filterOrder_v1")
check(filterOrderSettings.filterOrder == [.all, .image, .text, .file, .favorites], "Corrupt/partial persisted filter order must recover missing filters cleanly")
print("PASS: Custom filter tab order normalization & persistence")

// 15. Test EXIF orientation preservation on TIFF/HEIC transcoding, empty-HTML+RTF fallback, and monotonic paste deadline
let orientCtx = CGContext(
    data: nil,
    width: 96,
    height: 48,
    bitsPerComponent: 8,
    bytesPerRow: 96 * 4,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
orientCtx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
orientCtx.fill(CGRect(x: 0, y: 0, width: 96, height: 48))
let orientCG = orientCtx.makeImage()!
let tiffData = NSMutableData()
let tiffDest = CGImageDestinationCreateWithData(tiffData, UTType.tiff.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(tiffDest, orientCG, [kCGImagePropertyOrientation: 6] as CFDictionary)
check(CGImageDestinationFinalize(tiffDest), "Synthetic orientation-6 TIFF creation should succeed")

if let savedPortrait = imageStore.saveImage(data: tiffData as Data, id: UUID()) {
    check(savedPortrait.width == 48 && savedPortrait.height == 96, "Orientation-6 TIFF must report upright 48x96 dimensions")
    let portraitThumb = imageStore.loadThumbnail(thumbnailFilename: savedPortrait.thumbnailFilename, fallbackImageFilename: nil)
    let portraitPreview = imageStore.loadPreviewImage(imageFilename: savedPortrait.imageFilename)
    check(portraitThumb != nil && portraitThumb!.size.height > portraitThumb!.size.width, "Orientation-6 thumbnail must be portrait")
    check(portraitPreview != nil && portraitPreview!.size.height > portraitPreview!.size.width, "Orientation-6 transcoded preview must be portrait")
} else {
    check(false, "saveImage failed for orientation-6 TIFF")
}

let validRTF = Data(#"{\rtf1\ansi ValidRTFFallback}"#.utf8)
let emptyHTMLWithRTF = ClipboardMonitor.prepareTextCapture(
    rawText: nil,
    htmlData: Data("<p><br></p>".utf8),
    rtfData: validRTF
)
check(
    emptyHTMLWithRTF != nil && emptyHTMLWithRTF!.text.contains("ValidRTFFallback") && emptyHTMLWithRTF!.htmlContent == nil,
    "Empty HTML alongside valid RTF must fall back to RTF without retaining empty HTML"
)

// Monotonic deadline guard under main-thread stall
let prevPasteSentCount = cmdVCount
let stallItem = ClipItem(kind: .text, title: "StallTest", textContent: "StallTest", contentHash: "stall_1")
_ = pasteTestStore.upsert(stallItem, maxUnpinned: 10)
let stallOutcome = pasteService.selectAndPaste(item: stallItem, targetPID: 4242, activateTarget: { true })
check(stallOutcome == .pastedAutomatically, "Stall test should schedule paste")
Thread.sleep(forTimeInterval: 0.35)
RunLoop.main.run(until: Date().addingTimeInterval(0.06))
check(cmdVCount == prevPasteSentCount, "Stalled main thread past deadline must NOT fire Cmd+V")
print("PASS: EXIF orientation preservation, empty-HTML+RTF fallback, and monotonic paste deadline")

// 16. Test UpdateChecker semver comparison & partial missing file inspection
check(UpdateChecker.isVersion("v1.2.1", newerThan: "1.2.0"), "v1.2.1 must be newer than 1.2.0")
check(UpdateChecker.isVersion("1.10.0", newerThan: "1.2.9"), "1.10.0 must be newer than 1.2.9")
check(!UpdateChecker.isVersion("v1.2.0", newerThan: "1.2"), "v1.2.0 must equal 1.2")
check(!UpdateChecker.isVersion("1.1.9", newerThan: "1.2.0"), "1.1.9 must not be newer than 1.2.0")

let partialBatchItem = ClipItem(
    kind: .file,
    title: "poster.png 等 2 项",
    textContent: "\(sampleFinderPNG.path)\n\(tempDir.appendingPathComponent("missing-batch-item.txt").path)",
    filePaths: [sampleFinderPNG.path, tempDir.appendingPathComponent("missing-batch-item.txt").path],
    contentHash: "partial_batch_1"
)
let batchStatus = PasteService.inspectFileAvailability(for: partialBatchItem)
check(batchStatus.existing.count == 1 && batchStatus.missing.count == 1, "inspectFileAvailability must detect 1 existing and 1 missing file")
print("PASS: UpdateChecker semver comparison & batch file availability inspection")

// 17. Test extended hotkey names, single-pass HTML entities, <head> charset injection,
//     1x/2x backingScale preview sizing, multi-keyword search, and SQLite VACUUM space reclamation
check(
    HotKeyManager.formatShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(controlKey)) == "⌃1",
    "Digit hotkey must format cleanly instead of #code"
)
check(
    HotKeyManager.formatShortcut(keyCode: UInt32(kVK_ANSI_Semicolon), modifiers: UInt32(optionKey | cmdKey)) == "⌥⌘;",
    "Punctuation hotkey must format cleanly"
)
check(
    HotKeyManager.formatShortcut(keyCode: UInt32(kVK_F5), modifiers: UInt32(shiftKey)) == "⇧F5",
    "Function key hotkey must format cleanly"
)
check(
    HotKeyManager.formatShortcut(keyCode: UInt32(kVK_UpArrow), modifiers: UInt32(controlKey | optionKey)) == "⌃⌥↑",
    "Arrow key hotkey must format cleanly"
)

check(
    ClipboardMonitor.decodeBasicHTMLEntities("&#38;lt;div&amp;gt; &amp;amp; &#x3C;") == "&lt;div&gt; &amp; <",
    "HTML entity decoder must run in a single pass without double-decoding &#38;lt; or &amp;amp;"
)

let fullDocHTML = "<!DOCTYPE html><html><head><title>Doc</title></head><body><p>Hello</p></body></html>"
let injectedFullDoc = PasteService.ensureUTF8Charset(in: fullDocHTML)
check(
    injectedFullDoc.hasPrefix("<!DOCTYPE html><html><head><meta charset=\"utf-8\">"),
    "ensureUTF8Charset must inject inside <head> rather than before <!DOCTYPE html>"
)
check(
    PasteService.ensureUTF8Charset(in: "<p>Fragment</p>") == "<meta charset=\"utf-8\"><p>Fragment</p>",
    "ensureUTF8Charset must prepend meta tag for head-less HTML fragments"
)

let sampleVisible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
let sampleAnchor = NSRect(x: 600, y: 300, width: 370, height: 550)
let size2x = PreviewPanelController.computeImagePanelSize(
    width: 800,
    height: 600,
    anchorFrame: sampleAnchor,
    visibleFrame: sampleVisible,
    backingScale: 2.0
)
let size1x = PreviewPanelController.computeImagePanelSize(
    width: 800,
    height: 600,
    anchorFrame: sampleAnchor,
    visibleFrame: sampleVisible,
    backingScale: 1.0
)
check(size2x == NSSize(width: 420, height: 342), "800x600 on 2x Retina must render as 400x300 + chrome")
check(size1x == NSSize(width: 580, height: 462), "800x600 on 1x external display must scale to 560x420 + chrome without shrinking by half")

let searchVacStore = try HistoryStore(databaseURL: tempDir.appendingPathComponent("search-vacuum.sqlite"))
let codeSnippet = ClipItem(
    kind: .text,
    title: "func fetchLatestRelease()",
    textContent: "func fetchLatestRelease() {\n    let config = URLSessionConfiguration.ephemeral\n    config.timeoutIntervalForRequest = 10\n}",
    contentHash: "multi_kw_1"
)
_ = searchVacStore.upsert(codeSnippet, maxUnpinned: 20)
check(
    searchVacStore.fetchItems(searchQuery: "URLSession 10").count == 1,
    "Multi-keyword search must match non-adjacent tokens across lines"
)
check(
    searchVacStore.fetchItems(searchQuery: "timeout fetchLatest").count == 1,
    "Out-of-order multi-keyword search across title and body must match"
)
check(
    searchVacStore.fetchItems(searchQuery: "URLSession missingkeyword").isEmpty,
    "Multi-keyword intersection must reject partial misses"
)

let bulkyChunk = String(repeating: "ClipLiteVacuumPayload0123456789\n", count: 12_000)
for idx in 0..<4 {
    _ = searchVacStore.upsert(
        ClipItem(kind: .text, title: "Bulk \(idx)", textContent: "\(bulkyChunk)-\(idx)", contentHash: "bulk_\(idx)"),
        maxUnpinned: 20
    )
}
let bloatedDBBytes = searchVacStore.databaseDiskUsageBytes()
check(bloatedDBBytes > 800_000, "Database with bulky texts should exceed 800 KB before clear (got \(bloatedDBBytes))")
let clearStatus = searchVacStore.clearAllWithStatus()
let reclaimedDBBytes = searchVacStore.databaseDiskUsageBytes()
check(
    clearStatus.succeeded && searchVacStore.totalCount() == 0 && reclaimedDBBytes < 100_000,
    "clearAllWithStatus must truncate WAL and VACUUM database down below 100 KB (got \(reclaimedDBBytes))"
)

if let cacheTestSaved = imageStore.saveImage(data: makeSyntheticPNG(width: 400, height: 400), id: UUID()) {
    imageStore.purgeTransientCaches(purgeThumbnailsImmediately: true)
    check(
        imageStore.cachedThumbnail(thumbnailFilename: cacheTestSaved.thumbnailFilename, fallbackImageFilename: cacheTestSaved.imageFilename) == nil,
        "cachedThumbnail must return nil without disk I/O after cache purge"
    )
    _ = imageStore.loadThumbnail(thumbnailFilename: cacheTestSaved.thumbnailFilename, fallbackImageFilename: cacheTestSaved.imageFilename)
    check(
        imageStore.cachedThumbnail(thumbnailFilename: cacheTestSaved.thumbnailFilename, fallbackImageFilename: cacheTestSaved.imageFilename) != nil,
        "cachedThumbnail must hit in memory after loadThumbnail"
    )
} else {
    check(false, "saveImage failed for cachedThumbnail test")
}
print("PASS: Extended hotkeys, single-pass HTML entities, <head> charset, 1x/2x scaling, multi-keyword search & VACUUM")
print("ALL SELF-TESTS PASSED!")
