import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct DeletedMediaRef: Sendable {
    public let imageFilename: String?
    public let thumbnailFilename: String?
}

public enum HistoryStoreError: Error {
    case openDatabase(String)
    case execute(String)
}

/// Lightweight SQLite-backed store keeping ONLY metadata and text in SQLite.
/// Image binaries are never stored inline in SQLite.
public final class HistoryStore {
    public let databaseURL: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "dev.cliplite.historystore", qos: .userInitiated)

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            if let handle { sqlite3_close(handle) }
            throw HistoryStoreError.openDatabase(message)
        }
        self.db = handle

        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA temp_store = MEMORY;")
        try execute("PRAGMA busy_timeout = 1500;")

        try execute("""
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                kind INTEGER NOT NULL,
                title TEXT NOT NULL,
                text_content TEXT,
                html_content TEXT,
                rtf_data BLOB,
                file_paths TEXT,
                image_filename TEXT,
                thumbnail_filename TEXT,
                image_width INTEGER NOT NULL DEFAULT 0,
                image_height INTEGER NOT NULL DEFAULT 0,
                image_byte_size INTEGER NOT NULL DEFAULT 0,
                content_hash TEXT NOT NULL,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                last_used_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_items_order ON items(is_pinned DESC, last_used_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_last_used ON items(last_used_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_kind_last_used ON items(kind, last_used_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_hash ON items(content_hash);
        """)

        try migrateRichTextColumnsIfNeeded()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    /// Inserts a new item or bumps an existing duplicate (matched by content_hash) to the top.
    /// Returns whether insert succeeded, whether an existing duplicate was bumped, and any pruned
    /// media file references that were committed for deletion.
    public func upsert(
        _ item: ClipItem,
        maxUnpinned: Int
    ) -> (inserted: Bool, bumpedExisting: Bool, prunedMedia: [DeletedMediaRef]) {
        return queue.sync {
            let result: (Bool, Bool, [DeletedMediaRef])? = withImmediateTransactionLocked {
                let now = Date().timeIntervalSince1970

                if let existingId = findItemId(byHash: item.contentHash) {
                    guard bumpTimestamp(id: existingId, timestamp: now) else { return nil }
                    return (false, true, [])
                }

                let sql = """
                    INSERT INTO items (
                        id, kind, title, text_content, html_content, rtf_data, file_paths,
                        image_filename, thumbnail_filename,
                        image_width, image_height, image_byte_size,
                        content_hash, is_pinned, created_at, last_used_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """

                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    return nil
                }
                defer { sqlite3_finalize(stmt) }

                let filePathsJSON = encodeFilePaths(item.filePaths)

                bindText(stmt, index: 1, value: item.id.uuidString)
                sqlite3_bind_int(stmt, 2, Int32(item.kind.rawValue))
                bindText(stmt, index: 3, value: item.title)
                bindOptionalText(stmt, index: 4, value: item.textContent)
                bindOptionalText(stmt, index: 5, value: item.htmlContent)
                bindOptionalBlob(stmt, index: 6, value: item.rtfData)
                bindOptionalText(stmt, index: 7, value: filePathsJSON)
                bindOptionalText(stmt, index: 8, value: item.imageFilename)
                bindOptionalText(stmt, index: 9, value: item.thumbnailFilename)
                sqlite3_bind_int(stmt, 10, Int32(item.imageWidth))
                sqlite3_bind_int(stmt, 11, Int32(item.imageHeight))
                sqlite3_bind_int(stmt, 12, Int32(item.imageByteSize))
                bindText(stmt, index: 13, value: item.contentHash)
                sqlite3_bind_int(stmt, 14, item.isPinned ? 1 : 0)
                sqlite3_bind_double(stmt, 15, item.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 16, item.lastUsedAt.timeIntervalSince1970)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    return nil
                }

                guard let pruned = pruneOverflowLocked(maxUnpinned: maxUnpinned) else {
                    return nil
                }
                return (true, false, pruned)
            }
            return result ?? (false, false, [])
        }
    }

    public func hasHash(_ hash: String) -> Bool {
        return queue.sync {
            findItemId(byHash: hash) != nil
        }
    }

    public func bumpByHash(_ hash: String) {
        queue.sync {
            if let existingId = findItemId(byHash: hash) {
                bumpTimestamp(id: existingId, timestamp: Date().timeIntervalSince1970)
            }
        }
    }

    public func bumpItem(id: UUID) {
        queue.sync {
            _ = bumpTimestamp(id: id.uuidString, timestamp: Date().timeIntervalSince1970)
        }
    }

    /// Fetches lightweight list metadata ONLY (without hydrating large text_content / html_content / rtf_data blobs).
    /// Always ordered chronologically by `last_used_at DESC` so favorited items stay in their natural position
    /// (never crowding the top of the home list) while remaining protected from pruning and accessible under `.favorites`.
    public func fetchItems(
        searchQuery: String = "",
        filter: HistoryFilter = .all,
        unpinnedLimit: Int = 200
    ) -> [ClipItem] {
        return queue.sync {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let pinnedCount = countPinnedLocked()
            let totalLimit: Int
            if filter == .favorites {
                totalLimit = max(1, pinnedCount)
            } else {
                totalLimit = max(1, pinnedCount + max(1, unpinnedLimit))
            }

            var clauses: [String] = []
            switch filter {
            case .all:
                break
            case .favorites:
                clauses.append("is_pinned = 1")
            case .text:
                clauses.append("kind = \(ClipItemKind.text.rawValue)")
            case .image:
                let extClauses = ClipItem.imageFileExtensions
                    .sorted()
                    .map { "LOWER(COALESCE(text_content, '')) LIKE '%.\($0)'" }
                    .joined(separator: " OR ")
                clauses.append(
                    "(kind = \(ClipItemKind.image.rawValue) OR (kind = \(ClipItemKind.file.rawValue) AND INSTR(COALESCE(text_content, ''), CHAR(10)) = 0 AND (\(extClauses))))"
                )
            case .file:
                clauses.append("kind = \(ClipItemKind.file.rawValue)")
            }

            let searchTokens = trimmed
                .split(whereSeparator: { $0.isWhitespace })
                .prefix(6)
                .map(String.init)
            for _ in searchTokens {
                clauses.append("(title LIKE ? ESCAPE '\\' OR text_content LIKE ? ESCAPE '\\')")
            }

            let whereClause = clauses.isEmpty ? "" : "WHERE \(clauses.joined(separator: " AND "))"
            let sql = """
                SELECT id, kind, title,
                       LENGTH(COALESCE(text_content, '')) AS text_len,
                       (html_content IS NOT NULL) AS has_html,
                       (rtf_data IS NOT NULL) AS has_rtf,
                       file_paths,
                       image_filename, thumbnail_filename,
                       image_width, image_height, image_byte_size,
                       content_hash, is_pinned, created_at, last_used_at
                FROM items
                \(whereClause)
                ORDER BY last_used_at DESC
                LIMIT ?;
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return []
            }
            defer { sqlite3_finalize(stmt) }

            var bindIndex: Int32 = 1
            for token in searchTokens {
                let escaped = token
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                let pattern = "%\(escaped)%"
                bindText(stmt, index: bindIndex, value: pattern)
                bindText(stmt, index: bindIndex + 1, value: pattern)
                bindIndex += 2
            }
            sqlite3_bind_int(stmt, bindIndex, Int32(totalLimit))

            var results: [ClipItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = readSummaryRow(stmt) {
                    results.append(item)
                }
            }
            return results
        }
    }

    /// Loads full payload (including text_content, html_content, rtf_data) on demand for preview or pasting.
    public func fetchFullItem(id: UUID) -> ClipItem? {
        return queue.sync {
            let sql = """
                SELECT id, kind, title, text_content, html_content, rtf_data, file_paths,
                       image_filename, thumbnail_filename,
                       image_width, image_height, image_byte_size,
                       content_hash, is_pinned, created_at, last_used_at
                FROM items
                WHERE id = ?
                LIMIT 1;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return nil
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readFullRow(stmt)
            }
            return nil
        }
    }

    public func togglePin(id: UUID) -> Bool {
        return togglePin(id: id, maxUnpinned: nil).succeeded
    }

    /// Toggles pin state inside a transaction. When unpinning and `maxUnpinned` is provided,
    /// immediately prunes overflow unpinned entries and returns their committed media refs.
    public func togglePin(id: UUID, maxUnpinned: Int?) -> (succeeded: Bool, prunedMedia: [DeletedMediaRef]) {
        return queue.sync {
            let result: [DeletedMediaRef]? = withImmediateTransactionLocked {
                let selectSQL = "SELECT is_pinned FROM items WHERE id = ? LIMIT 1;"
                var selectStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
                    return nil
                }
                bindText(selectStmt, index: 1, value: id.uuidString)
                let wasPinned: Bool
                if sqlite3_step(selectStmt) == SQLITE_ROW {
                    wasPinned = sqlite3_column_int(selectStmt, 0) == 1
                } else {
                    sqlite3_finalize(selectStmt)
                    return nil
                }
                sqlite3_finalize(selectStmt)

                let newPinned: Int32 = wasPinned ? 0 : 1
                let updateSQL = "UPDATE items SET is_pinned = ? WHERE id = ?;"
                var updateStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK, let updateStmt else {
                    return nil
                }
                sqlite3_bind_int(updateStmt, 1, newPinned)
                bindText(updateStmt, index: 2, value: id.uuidString)
                let stepped = sqlite3_step(updateStmt)
                sqlite3_finalize(updateStmt)
                guard stepped == SQLITE_DONE, sqlite3_changes(db) > 0 else {
                    return nil
                }

                if wasPinned, let maxUnpinned {
                    guard let pruned = pruneOverflowLocked(maxUnpinned: maxUnpinned) else {
                        return nil
                    }
                    return pruned
                }
                return []
            }
            if let pruned = result {
                return (true, pruned)
            }
            return (false, [])
        }
    }

    public func deleteItem(id: UUID) -> DeletedMediaRef? {
        return queue.sync {
            let deleted: DeletedMediaRef?? = withImmediateTransactionLocked {
                var media: DeletedMediaRef?
                let selectSQL = "SELECT image_filename, thumbnail_filename FROM items WHERE id = ?;"
                var selectStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
                    return nil
                }
                bindText(selectStmt, index: 1, value: id.uuidString)
                if sqlite3_step(selectStmt) == SQLITE_ROW {
                    let img = columnText(selectStmt, index: 0)
                    let thumb = columnText(selectStmt, index: 1)
                    if img != nil || thumb != nil {
                        media = DeletedMediaRef(imageFilename: img, thumbnailFilename: thumb)
                    }
                }
                sqlite3_finalize(selectStmt)

                let deleteSQL = "DELETE FROM items WHERE id = ?;"
                var deleteStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, deleteSQL, -1, &deleteStmt, nil) == SQLITE_OK, let deleteStmt else {
                    return nil
                }
                bindText(deleteStmt, index: 1, value: id.uuidString)
                let stepped = sqlite3_step(deleteStmt)
                sqlite3_finalize(deleteStmt)
                guard stepped == SQLITE_DONE else {
                    return nil
                }
                return sqlite3_changes(db) > 0 ? media : nil
            }
            return deleted ?? nil
        }
    }

    public func clearUnpinned() -> [DeletedMediaRef] {
        return queue.sync {
            let result: [DeletedMediaRef]? = withImmediateTransactionLocked {
                var media: [DeletedMediaRef] = []
                let selectSQL = "SELECT image_filename, thumbnail_filename FROM items WHERE is_pinned = 0 AND (image_filename IS NOT NULL OR thumbnail_filename IS NOT NULL);"
                var selectStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
                    return nil
                }
                while sqlite3_step(selectStmt) == SQLITE_ROW {
                    media.append(DeletedMediaRef(
                        imageFilename: columnText(selectStmt, index: 0),
                        thumbnailFilename: columnText(selectStmt, index: 1)
                    ))
                }
                sqlite3_finalize(selectStmt)

                guard (try? execute("DELETE FROM items WHERE is_pinned = 0;")) != nil else {
                    return nil
                }
                return sqlite3_changes(db) > 0 ? media : []
            }
            if result != nil {
                reclaimDatabaseSpaceLocked()
            }
            return result ?? []
        }
    }

    public func clearAll() -> [DeletedMediaRef] {
        return clearAllWithStatus().deletedMedia
    }

    public func clearAllWithStatus() -> (succeeded: Bool, deletedMedia: [DeletedMediaRef]) {
        return queue.sync {
            let result: [DeletedMediaRef]? = withImmediateTransactionLocked {
                var media: [DeletedMediaRef] = []
                let selectSQL = "SELECT image_filename, thumbnail_filename FROM items WHERE image_filename IS NOT NULL OR thumbnail_filename IS NOT NULL;"
                var selectStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
                    return nil
                }
                while sqlite3_step(selectStmt) == SQLITE_ROW {
                    media.append(DeletedMediaRef(
                        imageFilename: columnText(selectStmt, index: 0),
                        thumbnailFilename: columnText(selectStmt, index: 1)
                    ))
                }
                sqlite3_finalize(selectStmt)

                guard (try? execute("DELETE FROM items;")) != nil else {
                    return nil
                }
                return sqlite3_changes(db) > 0 ? media : []
            }
            if let deleted = result {
                reclaimDatabaseSpaceLocked()
                return (true, deleted)
            }
            return (false, [])
        }
    }

    /// Returns total on-disk bytes occupied by `history.sqlite` plus any active `-wal` / `-shm` sidecar files.
    public func databaseDiskUsageBytes() -> Int64 {
        let basePath = databaseURL.path
        let candidatePaths = [basePath, basePath + "-wal", basePath + "-shm"]
        var total: Int64 = 0
        let fm = FileManager.default
        for path in candidatePaths {
            if let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value {
                total += size
            }
        }
        return total
    }

    private func reclaimDatabaseSpaceLocked() {
        _ = try? execute("VACUUM;")
        _ = try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    public func pruneOverflow(maxUnpinned: Int) -> [DeletedMediaRef] {
        return queue.sync {
            let result: [DeletedMediaRef]? = withImmediateTransactionLocked {
                pruneOverflowLocked(maxUnpinned: maxUnpinned)
            }
            return result ?? []
        }
    }

    public func pinnedCount() -> Int {
        return queue.sync {
            countPinnedLocked()
        }
    }

    public func totalCount() -> Int {
        return queue.sync {
            let sql = "SELECT COUNT(*) FROM items;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Private Helpers

    private func withImmediateTransactionLocked<T>(_ body: () -> T?) -> T? {
        guard (try? execute("BEGIN IMMEDIATE;")) != nil else {
            return nil
        }
        guard let result = body() else {
            try? execute("ROLLBACK;")
            return nil
        }
        guard (try? execute("COMMIT;")) != nil else {
            try? execute("ROLLBACK;")
            return nil
        }
        return result
    }

    private func pruneOverflowLocked(maxUnpinned: Int) -> [DeletedMediaRef]? {
        let selectSQL = """
            SELECT id, image_filename, thumbnail_filename
            FROM items
            WHERE is_pinned = 0
            ORDER BY last_used_at DESC
            LIMIT -1 OFFSET ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }

        sqlite3_bind_int(stmt, 1, Int32(max(1, maxUnpinned)))
        var rowsToDelete: [(id: String, media: DeletedMediaRef?)] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = columnText(stmt, index: 0) {
                let img = columnText(stmt, index: 1)
                let thumb = columnText(stmt, index: 2)
                let media = (img != nil || thumb != nil)
                    ? DeletedMediaRef(imageFilename: img, thumbnailFilename: thumb)
                    : nil
                rowsToDelete.append((id, media))
            }
        }
        sqlite3_finalize(stmt)

        guard !rowsToDelete.isEmpty else { return [] }

        let deleteSQL = "DELETE FROM items WHERE id = ?;"
        var delStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK, let delStmt else {
            return nil
        }
        defer { sqlite3_finalize(delStmt) }

        var deletedMedia: [DeletedMediaRef] = []
        for row in rowsToDelete {
            sqlite3_reset(delStmt)
            bindText(delStmt, index: 1, value: row.id)
            guard sqlite3_step(delStmt) == SQLITE_DONE else {
                return nil
            }
            if sqlite3_changes(db) > 0, let media = row.media {
                deletedMedia.append(media)
            }
        }

        return deletedMedia
    }

    private func findItemId(byHash hash: String) -> String? {
        let sql = "SELECT id FROM items WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: hash)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return columnText(stmt, index: 0)
        }
        return nil
    }

    @discardableResult
    private func bumpTimestamp(id: String, timestamp: Double) -> Bool {
        let sql = "UPDATE items SET last_used_at = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, timestamp)
        bindText(stmt, index: 2, value: id)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQLite exec failed"
            if let errMsg { sqlite3_free(errMsg) }
            throw HistoryStoreError.execute(message)
        }
    }

    private func migrateRichTextColumnsIfNeeded() throws {
        var existingColumns = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(items);", -1, &stmt, nil) == SQLITE_OK, let stmt {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let name = columnText(stmt, index: 1) {
                    existingColumns.insert(name)
                }
            }
            sqlite3_finalize(stmt)
        }
        if !existingColumns.contains("html_content") {
            try execute("ALTER TABLE items ADD COLUMN html_content TEXT;")
        }
        if !existingColumns.contains("rtf_data") {
            try execute("ALTER TABLE items ADD COLUMN rtf_data BLOB;")
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        let utf8 = Array(value.utf8)
        if utf8.isEmpty {
            sqlite3_bind_text(stmt, index, "", 0, SQLITE_TRANSIENT)
        } else {
            utf8.withUnsafeBytes { rawBuffer in
                let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self)
                sqlite3_bind_text(stmt, index, ptr, Int32(utf8.count), SQLITE_TRANSIENT)
            }
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalBlob(_ stmt: OpaquePointer, index: Int32, value: Data?) {
        if let value, !value.isEmpty {
            _ = value.withUnsafeBytes { rawBuffer in
                sqlite3_bind_blob(stmt, index, rawBuffer.baseAddress, Int32(value.count), SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        if count == 0 { return "" }
        guard let cPtr = sqlite3_column_text(stmt, index) else { return nil }
        let data = Data(bytes: cPtr, count: count)
        return String(data: data, encoding: .utf8) ?? String(cString: cPtr)
    }

    private func columnBlob(_ stmt: OpaquePointer, index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func countPinnedLocked() -> Int {
        let sql = "SELECT COUNT(*) FROM items WHERE is_pinned = 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    private func readSummaryRow(_ stmt: OpaquePointer) -> ClipItem? {
        guard let idStr = columnText(stmt, index: 0),
              let id = UUID(uuidString: idStr),
              let kind = ClipItemKind(rawValue: Int(sqlite3_column_int(stmt, 1))),
              let title = columnText(stmt, index: 2),
              let contentHash = columnText(stmt, index: 12) else {
            return nil
        }

        let textLen = Int(sqlite3_column_int(stmt, 3))
        let hasHTML = sqlite3_column_int(stmt, 4) == 1
        let hasRTF = sqlite3_column_int(stmt, 5) == 1
        let filePathsRaw = columnText(stmt, index: 6)
        let filePaths = decodeFilePaths(filePathsRaw)
        let imageFilename = columnText(stmt, index: 7)
        let thumbnailFilename = columnText(stmt, index: 8)
        let imageWidth = Int(sqlite3_column_int(stmt, 9))
        let imageHeight = Int(sqlite3_column_int(stmt, 10))
        let imageByteSize = Int(sqlite3_column_int(stmt, 11))
        let isPinned = sqlite3_column_int(stmt, 13) == 1
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        let lastUsedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))

        return ClipItem(
            id: id,
            kind: kind,
            title: title,
            textContent: nil,
            htmlContent: nil,
            rtfData: nil,
            hasHTML: hasHTML,
            hasRTF: hasRTF,
            textLength: textLen,
            filePaths: filePaths,
            imageFilename: imageFilename,
            thumbnailFilename: thumbnailFilename,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            imageByteSize: imageByteSize,
            contentHash: contentHash,
            isPinned: isPinned,
            createdAt: createdAt,
            lastUsedAt: lastUsedAt
        )
    }

    private func readFullRow(_ stmt: OpaquePointer) -> ClipItem? {
        guard let idStr = columnText(stmt, index: 0),
              let id = UUID(uuidString: idStr),
              let kind = ClipItemKind(rawValue: Int(sqlite3_column_int(stmt, 1))),
              let title = columnText(stmt, index: 2),
              let contentHash = columnText(stmt, index: 12) else {
            return nil
        }

        let textContent = columnText(stmt, index: 3)
        let htmlContent = columnText(stmt, index: 4)
        let rtfData = columnBlob(stmt, index: 5)
        let filePathsRaw = columnText(stmt, index: 6)
        let filePaths = decodeFilePaths(filePathsRaw)
        let imageFilename = columnText(stmt, index: 7)
        let thumbnailFilename = columnText(stmt, index: 8)
        let imageWidth = Int(sqlite3_column_int(stmt, 9))
        let imageHeight = Int(sqlite3_column_int(stmt, 10))
        let imageByteSize = Int(sqlite3_column_int(stmt, 11))
        let isPinned = sqlite3_column_int(stmt, 13) == 1
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        let lastUsedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))

        return ClipItem(
            id: id,
            kind: kind,
            title: title,
            textContent: textContent,
            htmlContent: htmlContent,
            rtfData: rtfData,
            filePaths: filePaths,
            imageFilename: imageFilename,
            thumbnailFilename: thumbnailFilename,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            imageByteSize: imageByteSize,
            contentHash: contentHash,
            isPinned: isPinned,
            createdAt: createdAt,
            lastUsedAt: lastUsedAt
        )
    }

    private func encodeFilePaths(_ paths: [String]) -> String? {
        guard !paths.isEmpty,
              let data = try? JSONEncoder().encode(paths) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeFilePaths(_ raw: String?) -> [String] {
        guard let raw,
              let data = raw.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths
    }
}
