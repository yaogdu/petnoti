import Foundation
import SQLite3

public enum UsernotedAccessStatus: Equatable, Sendable {
    case authorized
    case needsFullDiskAccess
    case databaseNotFound
    case error(String)
}

public struct UsernotedSnapshot: Sendable {
    public let records: [RawNotificationRecord]
    public let observedStylesByApp: [String: Int]
    public let maxRecId: Int64
    public let maxDeliveredDate: Double
    public let hasMore: Bool
    public let didResetDatabase: Bool

    public init(
        records: [RawNotificationRecord],
        observedStylesByApp: [String: Int],
        maxRecId: Int64,
        maxDeliveredDate: Double = 0,
        hasMore: Bool = false,
        didResetDatabase: Bool = false
    ) {
        self.records = records
        self.observedStylesByApp = observedStylesByApp
        self.maxRecId = maxRecId
        self.maxDeliveredDate = maxDeliveredDate
        self.hasMore = hasMore
        self.didResetDatabase = didResetDatabase
    }
}

/// Safely reads the active macOS Notification Center SQLite database across macOS versions:
/// - macOS 15 Sequoia / 26 Tahoe / future: ~/Library/Group Containers/group.com.apple.usernoted/db2/db (or db3+)
/// - macOS 14 Sonoma & earlier: $(DARWIN_USER_DIR)/com.apple.notificationcenter/db2/db
/// Copies db + db-wal + db-shm into a private temp directory and opens read-only so it never locks usernoted.
public final class UsernotedDatabaseReader: @unchecked Sendable {
    public let dbPath: String

    public static var defaultDBPath: String {
        resolveBestDBPath()
    }

    public static func darwinUserDir() -> String? {
        let len = confstr(_CS_DARWIN_USER_DIR, nil, 0)
        guard len > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: len)
        guard confstr(_CS_DARWIN_USER_DIR, &buf, len) > 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Resolves the authoritative Notification Center DB for the current macOS version.
    /// On macOS 15+, NEVER falls back to legacy macOS 14 DB when TCC hides group.com.apple.usernoted.
    public static func resolveBestDBPath(candidates customCandidates: [String]? = nil) -> String {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates = customCandidates ?? []

        if candidates.isEmpty {
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15 {
                let groupBase = (home as NSString).appendingPathComponent("Library/Group Containers/group.com.apple.usernoted")
                candidates.append((groupBase as NSString).appendingPathComponent("db2/db"))

                // Forward-compat: if a future macOS bumps db2 -> db3/db4 inside group.com.apple.usernoted
                if let subdirs = try? fm.contentsOfDirectory(atPath: groupBase) {
                    for dir in subdirs where dir.hasPrefix("db") && dir != "db2" {
                        candidates.append((groupBase as NSString).appendingPathComponent("\(dir)/db"))
                    }
                }
            } else if let darwinDir = darwinUserDir() {
                candidates.append((darwinDir as NSString).appendingPathComponent("com.apple.notificationcenter/db2/db"))
            }
        }

        // Prefer existing path with the newest modification time (checking -wal if present)
        let existing = candidates.filter { fm.fileExists(atPath: $0) }
        guard !existing.isEmpty else {
            return candidates.first ?? ((home as NSString).appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db"))
        }

        return existing.max { a, b in
            let mtime: (String) -> Date = { p in
                let wal = p + "-wal"
                let d1 = (try? fm.attributesOfItem(atPath: wal)[.modificationDate] as? Date) ?? .distantPast
                let d2 = (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date) ?? .distantPast
                return max(d1, d2)
            }
            return mtime(a) < mtime(b)
        } ?? existing[0]
    }

    public init(dbPath: String = defaultDBPath) {
        self.dbPath = dbPath
    }

    public func checkAccess() -> UsernotedAccessStatus {
        let fd = open(dbPath, O_RDONLY)
        if fd >= 0 {
            var header = [UInt8](repeating: 0, count: 16)
            let readBytes = read(fd, &header, header.count)
            let readErr = errno
            close(fd)
            if readBytes >= 0 {
                return .authorized
            }
            if readErr == EPERM || readErr == EACCES {
                return .needsFullDiskAccess
            }
            return .error(String(cString: strerror(readErr)))
        }

        let openErr = errno
        if openErr == EPERM || openErr == EACCES {
            return .needsFullDiskAccess
        }
        if openErr == ENOENT {
            // Check whether TCC is hiding the parent directory inside group.com.apple.usernoted
            let parentDir = (dbPath as NSString).deletingLastPathComponent
            if access(parentDir, R_OK) != 0 && (errno == EPERM || errno == EACCES) {
                return .needsFullDiskAccess
            }
            let grandParent = (parentDir as NSString).deletingLastPathComponent
            if access(grandParent, R_OK) != 0 && (errno == EPERM || errno == EACCES) {
                return .needsFullDiskAccess
            }
            return .databaseNotFound
        }
        return .error(String(cString: strerror(openErr)))
    }

    public func fetchLatestSnapshot(
        afterRecId: Int64,
        afterDeliveredDate: Double = 0,
        databaseReplaced: Bool = false,
        limit: Int = 200
    ) -> Result<UsernotedSnapshot, Error> {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("petnoti-db-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }

            let dstBase = tempDir.appendingPathComponent("db")
            try fm.copyItem(atPath: dbPath, toPath: dstBase.path)

            // Copy -wal if present (do NOT copy live -shm; SQLite rebuilds -shm safely on the isolated temp copy).
            let walSrc = dbPath + "-wal"
            if fm.fileExists(atPath: walSrc) {
                do {
                    try fm.copyItem(atPath: walSrc, toPath: dstBase.path + "-wal")
                } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
                    // WAL was checkpointed & removed right between check and copy — safe to continue
                }
            }

            return .success(try queryDatabase(
                at: dstBase.path,
                afterRecId: afterRecId,
                afterDeliveredDate: afterDeliveredDate,
                databaseReplaced: databaseReplaced,
                limit: limit
            ))
        } catch {
            return .failure(error)
        }
    }

    private func queryDatabase(
        at path: String,
        afterRecId: Int64,
        afterDeliveredDate: Double,
        databaseReplaced: Bool,
        limit: Int
    ) throws -> UsernotedSnapshot {
        var db: OpaquePointer?
        // Open temp snapshot READWRITE so SQLite can cleanly recover WAL without live -shm
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open SQLite DB"
            if let db { sqlite3_close(db) }
            throw NSError(domain: "PetNotiSQLite", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }

        func sqliteError(_ code: Int32) -> NSError {
            let msg = String(cString: sqlite3_errmsg(db))
            return NSError(domain: "PetNotiSQLite", code: Int(code), userInfo: [NSLocalizedDescriptionKey: msg])
        }

        // 1. Load app_id -> identifier map
        var appMap: [Int64: String] = [:]
        var appStmt: OpaquePointer?
        let appPrep = sqlite3_prepare_v2(db, "SELECT app_id, identifier FROM app;", -1, &appStmt, nil)
        guard appPrep == SQLITE_OK else { throw sqliteError(appPrep) }
        defer { sqlite3_finalize(appStmt) }
        while true {
            let step = sqlite3_step(appStmt)
            if step == SQLITE_ROW {
                let appId = sqlite3_column_int64(appStmt, 0)
                if let cStr = sqlite3_column_text(appStmt, 1) {
                    appMap[appId] = String(cString: cStr)
                }
            } else if step == SQLITE_DONE {
                break
            } else {
                throw sqliteError(step)
            }
        }

        // 2. Check table-wide max rec_id & delivered_date (O(1) PK lookup) to detect DB reset/recreation
        var tableMaxRecId: Int64 = 0
        var tableMaxDeliveredDate: Double = 0
        var maxStmt: OpaquePointer?
        let maxSQL = "SELECT COALESCE(MAX(rec_id), 0), COALESCE(MAX(delivered_date), 0) FROM record WHERE delivered_date IS NOT NULL;"
        let maxPrep = sqlite3_prepare_v2(db, maxSQL, -1, &maxStmt, nil)
        guard maxPrep == SQLITE_OK else { throw sqliteError(maxPrep) }
        defer { sqlite3_finalize(maxStmt) }
        let maxStep = sqlite3_step(maxStmt)
        if maxStep == SQLITE_ROW {
            tableMaxRecId = sqlite3_column_int64(maxStmt, 0)
            tableMaxDeliveredDate = sqlite3_column_double(maxStmt, 1)
        } else if maxStep != SQLITE_DONE {
            throw sqliteError(maxStep)
        }

        // Check sqlite_sequence (if AUTOINCREMENT is used, as in real macOS usernoted) so dismissing
        // the latest notification in Notification Center NEVER triggers a false DB-reset replay.
        var sequenceValue: Int64? = nil
        var seqStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT seq FROM sqlite_sequence WHERE name = 'record';", -1, &seqStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(seqStmt) }
            if sqlite3_step(seqStmt) == SQLITE_ROW {
                sequenceValue = sqlite3_column_int64(seqStmt, 0)
            }
        }

        // Detect genuine DB recreation/reset (new inode with lower rec_id, or AUTOINCREMENT sequence reset below watermark)
        let sequenceReset = sequenceValue.map { $0 < afterRecId } ?? false
        let didResetDatabase = (afterRecId > 0) && (tableMaxRecId < afterRecId) && (databaseReplaced || sequenceReset)
        let effectiveAfterRecId: Int64 = didResetDatabase ? 0 : afterRecId
        let effectiveAfterDeliveredDate: Double = didResetDatabase ? 0 : afterDeliveredDate
        let isIncremental = (effectiveAfterRecId > 0) || (effectiveAfterDeliveredDate > 0)

        // For initial prime (afterRecId == 0 && !didResetDatabase), anchor watermark to current delivered max.
        // For incremental fetches (or DB reset recovery), advance ONLY to highest row actually scanned!
        var maxRecId: Int64 = isIncremental ? effectiveAfterRecId : (didResetDatabase ? 0 : tableMaxRecId)
        var maxDeliveredDate: Double = isIncremental ? effectiveAfterDeliveredDate : (didResetDatabase ? 0 : tableMaxDeliveredDate)

        // 3. Query ONLY actually-delivered rows (delivered_date IS NOT NULL) so scheduled future Calendar/Reminder
        // alerts never fire early, while in-place updates (delivered_date moving from NULL -> now) ARE caught!
        var records: [RawNotificationRecord] = []
        var observedStyles: [String: Int] = [:]
        var scannedRows = 0
        let sql: String
        if isIncremental {
            sql = """
                SELECT rec_id, app_id, data, delivered_date, style
                FROM record
                WHERE delivered_date IS NOT NULL
                  AND (rec_id > ? OR delivered_date > ?)
                ORDER BY delivered_date ASC, rec_id ASC
                LIMIT ?;
            """
        } else if didResetDatabase {
            sql = """
                SELECT rec_id, app_id, data, delivered_date, style
                FROM record
                WHERE delivered_date IS NOT NULL
                ORDER BY delivered_date ASC, rec_id ASC
                LIMIT ?;
            """
        } else {
            sql = """
                SELECT rec_id, app_id, data, delivered_date, style
                FROM (
                    SELECT rec_id, app_id, data, delivered_date, style
                    FROM record
                    WHERE delivered_date IS NOT NULL
                    ORDER BY delivered_date DESC, rec_id DESC
                    LIMIT ?
                )
                ORDER BY delivered_date ASC, rec_id ASC;
            """
        }

        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK else { throw sqliteError(prep) }
        defer { sqlite3_finalize(stmt) }

        if isIncremental {
            sqlite3_bind_int64(stmt, 1, effectiveAfterRecId)
            sqlite3_bind_double(stmt, 2, effectiveAfterDeliveredDate > 0 ? effectiveAfterDeliveredDate : Double.greatestFiniteMagnitude)
            sqlite3_bind_int(stmt, 3, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        }

        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE {
                break
            }
            guard step == SQLITE_ROW else {
                throw sqliteError(step)
            }

            scannedRows += 1
            let recId = sqlite3_column_int64(stmt, 0)
            if recId > maxRecId {
                maxRecId = recId
            }

            let delivered: Double? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 3)
            if let delivered, delivered > maxDeliveredDate {
                maxDeliveredDate = delivered
            }

            let appId = sqlite3_column_int64(stmt, 1)
            let ident = appMap[appId] ?? "unknown.\(appId)"

            let style: Int? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int(stmt, 4))
            if let style {
                observedStyles[ident.lowercased()] = style
            }

            guard let bytes = sqlite3_column_blob(stmt, 2) else { continue }
            let len = Int(sqlite3_column_bytes(stmt, 2))
            guard len > 0 else { continue }
            let blob = Data(bytes: bytes, count: len)

            if let parsed = NotificationParser.parseRecord(
                recId: recId,
                appIdentifier: ident,
                plistData: blob,
                deliveredDateCocoa: delivered,
                style: style
            ) {
                records.append(parsed)
            }
        }

        let hasMore = (isIncremental || didResetDatabase) && (scannedRows >= limit)
        return UsernotedSnapshot(
            records: records,
            observedStylesByApp: observedStyles,
            maxRecId: maxRecId,
            maxDeliveredDate: maxDeliveredDate,
            hasMore: hasMore,
            didResetDatabase: didResetDatabase
        )
    }
}

/// Real-time watcher using kqueue DispatchSource on the db2 directory + lightweight safety timer.
public final class UsernotedWatcher: @unchecked Sendable {
    private struct FileSignature: Equatable {
        let walMtime: TimeInterval
        let walSize: UInt64
        let dbMtime: TimeInterval
        let dbSize: UInt64
        let dbInode: UInt64
    }

    private let reader: UsernotedDatabaseReader
    private let queue = DispatchQueue(label: "com.toby.petnoti.watcher", qos: .utility)
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var lastWalSignature: FileSignature?
    private var lastDbInode: UInt64?
    private var highWaterRecId: Int64 = 0
    private var highWaterDeliveredDate: Double = 0
    private var seenDeliveredRecIds: Set<Int64> = []
    private var initializedWatermark = false

    public var onNewRecords: (@Sendable ([RawNotificationRecord], [String: Int]) -> Void)?
    public var onManualPreviewRecords: (@Sendable ([RawNotificationRecord], [String: Int]) -> Void)?
    /// Called once on initial watermark prime with already-delivered recent records so callers can seed
    /// request-identifier deduplication (preventing macOS Calendar all-day re-posts after launch/usernoted restart).
    public var onSeedBaselineRecords: (@Sendable ([RawNotificationRecord]) -> Void)?
    public var onAccessChange: (@Sendable (UsernotedAccessStatus) -> Void)?

    public init(reader: UsernotedDatabaseReader = UsernotedDatabaseReader()) {
        self.reader = reader
    }

    deinit {
        dirSource?.cancel()
        fallbackTimer?.cancel()
    }

    public func start(primeWithRecentCount: Int = 0) {
        queue.async { [weak self] in
            guard let self else { return }
            self.setupAndPoll(primeWithRecentCount: primeWithRecentCount)
            self.startDirectoryMonitor()
            self.startFallbackTimer()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            // Cancel handler owns closing the file descriptor (prevents double-close EBADF)
            self.dirSource?.cancel()
            self.dirSource = nil
            self.fallbackTimer?.cancel()
            self.fallbackTimer = nil
        }
    }

    public func triggerManualRefresh(pullRecentCount: Int = 0) {
        queue.async { [weak self] in
            guard let self else { return }
            let access = self.reader.checkAccess()
            self.onAccessChange?(access)
            guard access == .authorized else { return }

            if self.dirSource == nil {
                self.startDirectoryMonitor()
            }

            if pullRecentCount > 0 {
                // Capture signature BEFORE reading so concurrent writes during fetch are never masked (prevents TOCTOU stall)
                let sigBefore = self.currentWalSignature()
                // Pull latest N records without clobbering watermark state on transient failures
                switch self.reader.fetchLatestSnapshot(afterRecId: 0, limit: pullRecentCount) {
                case .success(let snap):
                    if snap.maxRecId > self.highWaterRecId {
                        self.highWaterRecId = snap.maxRecId
                    }
                    if snap.maxDeliveredDate > self.highWaterDeliveredDate {
                        self.highWaterDeliveredDate = snap.maxDeliveredDate
                    }
                    for rec in snap.records { self.seenDeliveredRecIds.insert(rec.recId) }
                    self.initializedWatermark = true
                    self.lastWalSignature = sigBefore
                    self.lastDbInode = sigBefore.dbInode
                    if let previewHandler = self.onManualPreviewRecords {
                        previewHandler(snap.records, snap.observedStylesByApp)
                    } else {
                        self.onNewRecords?(snap.records, snap.observedStylesByApp)
                    }
                case .failure:
                    break
                }
            } else {
                self.setupAndPoll(primeWithRecentCount: 0)
            }
        }
    }

    private func startDirectoryMonitor() {
        // Cancel handler of previous source closes its own FD safely
        dirSource?.cancel()
        dirSource = nil

        let dirPath = (reader.dbPath as NSString).deletingLastPathComponent
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self, weak src] in
            guard let self else { return }
            if let flags = src?.data, flags.contains(.delete) || flags.contains(.rename) {
                self.startDirectoryMonitor()
            }
            self.pollIfChanged(force: false)
        }
        src.setCancelHandler {
            close(fd)
        }
        dirSource = src
        src.resume()
    }

    private func startFallbackTimer() {
        fallbackTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.2, repeating: 1.2, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.pollIfChanged(force: false)
        }
        fallbackTimer = timer
        timer.resume()
    }

    private func currentWalSignature() -> FileSignature {
        let fm = FileManager.default
        let walPath = reader.dbPath + "-wal"
        let walAttrs = try? fm.attributesOfItem(atPath: walPath)
        let dbAttrs = try? fm.attributesOfItem(atPath: reader.dbPath)
        return FileSignature(
            walMtime: (walAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
            walSize: (walAttrs?[.size] as? NSNumber)?.uint64Value ?? 0,
            dbMtime: (dbAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
            dbSize: (dbAttrs?[.size] as? NSNumber)?.uint64Value ?? 0,
            dbInode: (dbAttrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        )
    }

    private func setupAndPoll(primeWithRecentCount: Int) {
        let access = reader.checkAccess()
        onAccessChange?(access)
        guard access == .authorized else { return }

        if dirSource == nil {
            startDirectoryMonitor()
        }

        if !initializedWatermark {
            // Initialize watermark to current delivered max and seed recent baseline request IDs (e.g. active Calendar all-day alerts)
            let sig = currentWalSignature()
            let limit = max(30, primeWithRecentCount)
            switch reader.fetchLatestSnapshot(afterRecId: 0, limit: limit) {
            case .success(let snap):
                highWaterRecId = snap.maxRecId
                highWaterDeliveredDate = snap.maxDeliveredDate
                for rec in snap.records { seenDeliveredRecIds.insert(rec.recId) }
                initializedWatermark = true
                lastWalSignature = sig
                lastDbInode = sig.dbInode
                if primeWithRecentCount > 0 {
                    onNewRecords?(Array(snap.records.suffix(primeWithRecentCount)), snap.observedStylesByApp)
                } else {
                    onSeedBaselineRecords?(snap.records)
                    onNewRecords?([], snap.observedStylesByApp)
                }
            case .failure:
                // Leave lastWalSignature untouched so fallback timer retries cleanly
                break
            }
            return
        }

        pollIfChanged(force: true)
    }

    private func pollIfChanged(force: Bool) {
        let sig = currentWalSignature()
        if !force && initializedWatermark && sig == lastWalSignature {
            return
        }

        let access = reader.checkAccess()
        onAccessChange?(access)
        guard access == .authorized else { return }

        if dirSource == nil {
            startDirectoryMonitor()
        }

        if !initializedWatermark {
            setupAndPoll(primeWithRecentCount: 0)
            return
        }

        // Drain all new delivered records in bounded batches so >200 bursts & DB resets never drop alerts
        var keepDraining = true
        var maxBatches = 10
        while keepDraining && maxBatches > 0 {
            maxBatches -= 1
            // Capture signature BEFORE reading so any notification written mid-fetch triggers the next poll cleanly
            let batchSig = currentWalSignature()
            let dbReplaced = (lastDbInode != nil) && (batchSig.dbInode != 0) && (batchSig.dbInode != lastDbInode)
            switch reader.fetchLatestSnapshot(
                afterRecId: highWaterRecId,
                afterDeliveredDate: highWaterDeliveredDate,
                databaseReplaced: dbReplaced,
                limit: 200
            ) {
            case .success(let snap):
                if batchSig.dbInode != 0 {
                    lastDbInode = batchSig.dbInode
                }
                if snap.didResetDatabase {
                    // usernoted recreated db2: reset watermarks cleanly so new rec_ids (1, 2, 3...) are delivered
                    highWaterRecId = snap.maxRecId
                    highWaterDeliveredDate = snap.maxDeliveredDate
                    seenDeliveredRecIds.removeAll()
                } else {
                    if snap.maxRecId > highWaterRecId {
                        highWaterRecId = snap.maxRecId
                    }
                    if snap.maxDeliveredDate > highWaterDeliveredDate {
                        highWaterDeliveredDate = snap.maxDeliveredDate
                    }
                }

                let freshRecords = snap.records.filter { !seenDeliveredRecIds.contains($0.recId) }
                for rec in freshRecords {
                    seenDeliveredRecIds.insert(rec.recId)
                }
                if seenDeliveredRecIds.count > 1000 {
                    // Keep the newest recIds so scheduled/recent dedupe stays bounded in memory
                    seenDeliveredRecIds = Set(seenDeliveredRecIds.sorted().suffix(500))
                }

                if !freshRecords.isEmpty {
                    onNewRecords?(freshRecords, snap.observedStylesByApp)
                }
                keepDraining = snap.hasMore
                if !snap.hasMore {
                    lastWalSignature = batchSig
                }
            case .failure:
                // Do NOT advance lastWalSignature on transient copy/SQLite error; next tick retries automatically
                keepDraining = false
            }
        }
    }
}
