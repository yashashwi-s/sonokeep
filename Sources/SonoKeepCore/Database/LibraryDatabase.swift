import Foundation
import os
import SQLite3

let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Represents a cached artwork image stored in `artwork_cache`.
public struct CachedArtwork: Codable, Sendable, Hashable {
    public var hash: String
    public var mimeType: String
    public var width: Int
    public var height: Int
    public var data: Data

    public init(hash: String, mimeType: String, width: Int, height: Int, data: Data) {
        self.hash = hash
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.data = data
    }
}

/// Only for the plain letters and digits of ASCII.
private func isLetterOrDigit(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"): true
    default: false
    }
}

/// Custom C-compatible SQLite collation delegating to Foundation's `localizedStandardCompare` (see `NameOrder`)
/// for native Unicode/ICU sorting of Japanese, Chinese, Korean, Cyrillic, accented Latin, and natural numbers.
private func macLocalizedCollationCallback(
    _: UnsafeMutableRawPointer?,
    len1: Int32,
    ptr1: UnsafeRawPointer?,
    len2: Int32,
    ptr2: UnsafeRawPointer?
) -> Int32 {
    if len1 == len2 {
        if len1 == 0 { return 0 }
        if let ptr1, let ptr2, memcmp(ptr1, ptr2, Int(len1)) == 0 {
            return 0
        }
    }
    // Nothing comes before every letter and digit. Queries for songs that have an album ask this once for each song.
    if len1 == 0, let ptr2, isLetterOrDigit(ptr2.load(as: UInt8.self)) { return -1 }
    if len2 == 0, let ptr1, isLetterOrDigit(ptr1.load(as: UInt8.self)) { return 1 }

    if let ptr1, let ptr2, let order = NameOrder.plainOrder(
        UnsafeBufferPointer(start: ptr1.assumingMemoryBound(to: UInt8.self), count: Int(len1)),
        UnsafeBufferPointer(start: ptr2.assumingMemoryBound(to: UInt8.self), count: Int(len2))
    ) { return order }

    let s1: String
    if let ptr1, len1 > 0 {
        let buf = UnsafeBufferPointer(start: ptr1.assumingMemoryBound(to: UInt8.self), count: Int(len1))
        s1 = String(decoding: buf, as: UTF8.self)
    } else {
        s1 = ""
    }

    let s2: String
    if let ptr2, len2 > 0 {
        let buf = UnsafeBufferPointer(start: ptr2.assumingMemoryBound(to: UInt8.self), count: Int(len2))
        s2 = String(decoding: buf, as: UTF8.self)
    } else {
        s2 = ""
    }

    switch NameOrder.compare(s1, s2) {
    case .orderedAscending: return -1
    case .orderedSame: return 0
    case .orderedDescending: return 1
    }
}

/// Pure C SQLite3 portable library database actor designed for 200,000+ tracks with WAL mode,
/// FTS5 instant search, multi-value indexing, ICU/Foundation `MAC_LOCALIZED` collation,
/// online WAL backups, integrity checks, and CSV/JSON export.
public actor LibraryDatabase {
    private struct SendableSQLiteHandle: @unchecked Sendable {
        let pointer: OpaquePointer
    }

    private struct SQLiteHandleBox: @unchecked Sendable {
        var handle: SendableSQLiteHandle?
        /// Dedicated read-only WAL connection so UI clicks never queue behind scan writes.
        var readHandle: SendableSQLiteHandle?
        /// File of the scratch database that holds removed songs until the library is closed (see `removeTracksKeepingRecord`).
        var removalStore: URL?

        /// Hands the connections and scratch file over to be closed and deleted.
        mutating func takeForClosing() -> (handle: SendableSQLiteHandle, readHandle: SendableSQLiteHandle?, removalStore: URL?)? {
            guard let handle else { return nil }
            defer {
                self.handle = nil
                self.readHandle = nil
                removalStore = nil
            }
            return (handle, readHandle, removalStore)
        }
    }

    private nonisolated let handleLock = OSAllocatedUnfairLock(initialState: SQLiteHandleBox(handle: nil, readHandle: nil))
    /// Everything the actor does runs on this queue, so `closeSynchronously()` can wait for the job in progress.
    private nonisolated let queue = DispatchSerialQueue(label: "audio.sonokeep.library-database")
    /// Dedicated serial queue for the read-only WAL connection so reads run concurrently with writes.
    private nonisolated let readQueue = DispatchSerialQueue(label: "audio.sonokeep.library-database.read")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    public nonisolated let databaseURL: URL?
    internal nonisolated let isInMemory: Bool
    private var transactionDepth: Int = 0
    /// A change failed although the indexes by name had been taken away for it: the file is really damaged.
    private var isMalformed = false
    /// Row lists of the last searches in large libraries (lock-protected so WAL reads share it safely).
    internal nonisolated let rowCacheLock = OSAllocatedUnfairLock(initialState: TrackRowCache())
    internal var rowCache: TrackRowCache {
        get { rowCacheLock.withLock { $0 } }
        set { rowCacheLock.withLock { $0 = newValue } }
    }
    /// Numbers the removals that can be undone; 0 until the scratch database for them is attached.
    internal var removalCount = 0

    public static let currentSchemaVersion: Int = 8

    /// Canonical sibling path for the verified pre-migration SQLite backup created before upgrading an on-disk database.
    public static func preMigrationBackupURL(for dbURL: URL, targetVersion: Int) -> URL {
        let parent = dbURL.deletingLastPathComponent()
        let baseName = dbURL.deletingPathExtension().lastPathComponent
        let stem = baseName.isEmpty ? dbURL.lastPathComponent : baseName
        return parent.appendingPathComponent("\(stem).pre-v\(targetVersion)-backup.sqlite")
    }

    /// Opens or creates a portable SQLite database at `url`. When only something in the file is wrong that does not keep its rows
    /// from being read, they go into a new file.
    public init(url: URL) throws {
        self.databaseURL = url
        self.isInMemory = false
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let opened: SendableSQLiteHandle, began = Date()
        do {
            opened = try Self.open(url)
        } catch where !Self.concernsWholeFile(error) {
            guard Self.carryOver(url, began: began) else { throw error }
            opened = try Self.open(url)
        }
        let reader: SendableSQLiteHandle? = Self.isWALMode(opened.pointer) ? Self.openReadOnly(url) : nil
        handleLock.withLock {
            $0.handle = opened
            $0.readHandle = reader
        }
    }

    private static func isWALMode(_ handle: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
        return columnString(stmt, 0).lowercased() == "wal"
    }

    private static func openReadOnly(_ url: URL) -> SendableSQLiteHandle? {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }
        do {
            try registerMacLocalizedCollation(on: opened)
            for pragma in [
                "PRAGMA query_only = ON;",
                "PRAGMA busy_timeout = 5000;",
                "PRAGMA temp_store = MEMORY;",
                "PRAGMA mmap_size = 268435456;",
                "PRAGMA cache_size = -16384;"
            ] {
                try executeRaw(opened, sql: pragma)
            }
            return SendableSQLiteHandle(pointer: opened)
        } catch {
            sqlite3_close_v2(opened)
            return nil
        }
    }

    private static func open(_ url: URL) throws -> SendableSQLiteHandle {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database at \(url.path)"
            if let handle { sqlite3_close_v2(handle) }
            throw SonoKeepError.databaseError(msg)
        }
        do {
            try configureConnection(opened, isInMemory: false)
            try createSchemaAndSeed(opened, databaseURL: url)
        } catch {
            sqlite3_close_v2(opened)
            throw error
        }
        return SendableSQLiteHandle(pointer: opened)
    }

    /// Opens an in-memory SQLite database (`:memory:`), ideal for fast isolated unit tests.
    public init(inMemory: Bool = true) throws {
        guard inMemory else {
            throw SonoKeepError.databaseError("Use init(url:) for file-backed databases")
        }
        self.databaseURL = nil
        self.isInMemory = true

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(":memory:", &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open in-memory database"
            if let handle { sqlite3_close_v2(handle) }
            throw SonoKeepError.databaseError(msg)
        }
        let wrappedOpened = SendableSQLiteHandle(pointer: opened)
        handleLock.withLock { $0.handle = wrappedOpened }
        do {
            try Self.configureConnection(opened, isInMemory: true)
            try Self.createSchemaAndSeed(opened, databaseURL: nil)
        } catch {
            handleLock.withLock { $0.handle = nil }
            sqlite3_close_v2(opened)
            throw error
        }
    }

    public static func inMemory() throws -> LibraryDatabase {
        try LibraryDatabase(inMemory: true)
    }

    deinit {
        guard let open = handleLock.withLock({ $0.takeForClosing() }) else { return }
        if let reader = open.readHandle { sqlite3_close_v2(reader.pointer) }
        sqlite3_close_v2(open.handle.pointer)
        if let file = open.removalStore { try? FileManager.default.removeItem(at: file) }
    }

    /// Waits for the work this database has already been given, then checkpoints WAL (for file-backed DBs) and closes
    /// the SQLite connection, without awaiting actor isolation. Anything asked of the database later throws.
    /// For `applicationWillTerminate`, which cannot await. Never call it from the actor itself: use `close()` there.
    public nonisolated func closeSynchronously() {
        // Closing under a write that is still running frees the connection it uses and crashes the app.
        queue.sync { closeConnection() }
    }

    /// Returns when the work given to this database before has run.
    public func waitForEarlierWork() {}

    /// The same for the moment before iOS puts the app to sleep, which does not wait for a task: iOS ends an app that sleeps
    /// in the middle of a change to a file it shares with its widgets. Blocks the caller, but not longer than `seconds`.
    /// - Returns: whether the work had ended by then.
    @discardableResult
    public nonisolated func finishRunningChange(within seconds: Double) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        return done.wait(timeout: .now() + seconds) == .success
    }

    /// Cleanly checkpoints WAL (for file-backed DBs) and closes the SQLite connection.
    public func close() {
        closeConnection()
    }

    /// Only on `queue`: nothing else may be using the connection.
    private nonisolated func closeConnection() {
        // Drain any in-flight concurrent WAL read and close the reader handle BEFORE checkpointing WAL.
        readQueue.sync {
            if let reader = handleLock.withLock({ box -> SendableSQLiteHandle? in
                let r = box.readHandle
                box.readHandle = nil
                return r
            }) {
                sqlite3_close_v2(reader.pointer)
            }
        }
        guard let open = handleLock.withLock({ $0.takeForClosing() }) else { return }
        if let reader = open.readHandle { sqlite3_close_v2(reader.pointer) }
        if !isInMemory {
            sqlite3_wal_checkpoint_v2(open.handle.pointer, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        }
        sqlite3_close_v2(open.handle.pointer)
        if let file = open.removalStore { try? FileManager.default.removeItem(at: file) }
    }

    /// Runs a pure read-only SQLite operation on the dedicated WAL read connection without queuing behind actor writes.
    /// Returns `nil` for in-memory or non-WAL databases so the caller falls back to the actor's writer connection.
    internal nonisolated func performConcurrentRead<T: Sendable>(
        _ work: @Sendable @escaping (OpaquePointer) throws -> T
    ) async throws -> T? {
        guard !isInMemory, handleLock.withLock({ $0.readHandle != nil }) else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async { [self] in
                guard let reader = handleLock.withLock({ $0.readHandle }) else {
                    continuation.resume(throwing: SonoKeepError.databaseError("Database connection is closed"))
                    return
                }
                do {
                    continuation.resume(returning: try work(reader.pointer))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Remembers the scratch file so that closing the library deletes it.
    internal nonisolated func keepRemovalStore(at url: URL) {
        handleLock.withLock { $0.removalStore = url }
    }

    /// Optimizes the FTS5 search index (merging all segments into a single B-tree)
    /// and refreshes SQLite query planner statistics.
    public func optimizeSearchIndex() throws {
        try execute("""
        INSERT INTO tracks_fts(tracks_fts) VALUES('optimize');
        ANALYZE;
        """)
    }

    // MARK: - Connection Configuration & Schema Creation

    internal static func registerMacLocalizedCollation(on handle: OpaquePointer) throws {
        let rc = sqlite3_create_collation_v2(
            handle,
            "MAC_LOCALIZED",
            SQLITE_UTF8,
            nil,
            macLocalizedCollationCallback,
            nil
        )
        guard rc == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to register MAC_LOCALIZED collation: \(errorMessage(handle))")
        }
    }

    /// How much of the log gathers, in pages of 4 KB, before it is written into the library file.
    internal static let pagesBeforeCheckpoint: Int32 = 2_000

    private static func configureConnection(_ handle: OpaquePointer, isInMemory: Bool) throws {
        try registerMacLocalizedCollation(on: handle)

        // First of all: the next line already asks for the file, and a copy of the app that is just quitting may still have it.
        var pragmas = ["PRAGMA busy_timeout = 5000;"]
        if !isInMemory {
            pragmas.append("PRAGMA journal_mode = WAL;")
            pragmas.append("PRAGMA journal_size_limit = 67108864;")
            pragmas.append("PRAGMA wal_autocheckpoint = \(pagesBeforeCheckpoint);")
        }
        pragmas.append(contentsOf: [
            "PRAGMA synchronous = NORMAL;",
            "PRAGMA foreign_keys = ON;",
            "PRAGMA temp_store = MEMORY;",
            "PRAGMA mmap_size = 268435456;",
            "PRAGMA cache_size = -32768;"
        ])

        for pragma in pragmas {
            try executeRaw(handle, sql: pragma)
        }
    }

    private static func isAlreadyAtCurrentSchemaVersion(_ handle: OpaquePointer) -> Bool {
        var verStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil) == SQLITE_OK,
              let vs = verStmt else {
            return false
        }
        defer { sqlite3_finalize(vs) }
        guard sqlite3_step(vs) == SQLITE_ROW, columnInt(vs, 0) >= currentSchemaVersion else {
            return false
        }

        var statsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT initialized FROM library_stats_totals WHERE singleton = 1;", -1, &statsStmt, nil) == SQLITE_OK,
              let ss = statsStmt else {
            return false
        }
        defer { sqlite3_finalize(ss) }
        return sqlite3_step(ss) == SQLITE_ROW && columnInt(ss, 0) == 1
    }

    internal static func storedSchemaVersion(_ handle: OpaquePointer) -> Int? {
        var verStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil) == SQLITE_OK,
              let vs = verStmt else {
            return nil
        }
        defer { sqlite3_finalize(vs) }
        guard sqlite3_step(vs) == SQLITE_ROW,
              sqlite3_column_type(vs, 0) != SQLITE_NULL else {
            return nil
        }
        return columnInt(vs, 0)
    }

    internal static func tableExists(_ handle: OpaquePointer, name: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
              let prepared = stmt else {
            return false
        }
        defer { sqlite3_finalize(prepared) }
        bindText(prepared, 1, name)
        return sqlite3_step(prepared) == SQLITE_ROW
    }

    /// Reads all the user has from the tables themselves. What the library makes anew from the songs does not count.
    private static func everyRowCanBeRead(_ handle: OpaquePointer) -> Bool {
        let tables = loadSchemaCatalog(handle).tables.filter(isOwnTable)
        return tables.contains("tracks") && tables.allSatisfy { table in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT * FROM \"\(table)\" NOT INDEXED;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            while true {
                switch sqlite3_step(stmt) {
                // Long texts and pictures lie in pages of their own, which are read only now.
                case SQLITE_ROW: for column in 0..<sqlite3_column_count(stmt) { _ = sqlite3_column_blob(stmt, column) }
                case SQLITE_DONE: return true
                default: return false
                }
            }
        }
    }

    internal static func deleteUnfinishedCopy(_ file: URL) {
        for ending in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + ending) }
    }

    /// Hidden copies as large as the library, left behind when the app ended in the middle of `createPreMigrationBackupIfNeeded`.
    /// Whatever changed within the last hour may still be at work.
    private static func deleteAbandonedCopies(of dbURL: URL) {
        let folder = dbURL.deletingLastPathComponent()
        let start = ".\(dbURL.deletingPathExtension().lastPathComponent).pre-v"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(start) && name.contains("-backup.sqlite.tmp-") {
            let file = folder.appendingPathComponent(name)
            guard let date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date,
                  abs(date.timeIntervalSinceNow) > 3_600 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Moves a file to its final name in the same folder. A file of that name gives way in the same step, so one of the two
    /// is there at every moment, also when an earlier attempt was cut short.
    internal static func putInPlace(_ file: URL, at target: URL) throws {
        guard rename(file.path, target.path) == 0 else {
            throw SonoKeepError.databaseError(String(cString: strerror(errno)))
        }
    }

    /// Checkpoints WAL and writes an integrity-verified online SQLite backup to `preMigrationBackupURL(for:targetVersion:)`
    /// before running any schema upgrade on an existing on-disk database.
    private static func createPreMigrationBackupIfNeeded(
        _ handle: OpaquePointer,
        databaseURL: URL?
    ) throws -> (existingVersion: Int?, hadTracksTable: Bool) {
        let existingVersion = storedSchemaVersion(handle)
        let hadTracksTable = tableExists(handle, name: "tracks")
        let needsUpgrade = (existingVersion != nil && existingVersion! < currentSchemaVersion)
            || (existingVersion == nil && hadTracksTable)

        guard needsUpgrade, let dbURL = databaseURL else {
            return (existingVersion, hadTracksTable)
        }

        // Flush WAL frames into the main DB file cleanly before taking the snapshot.
        _ = sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)

        let backupURL = preMigrationBackupURL(for: dbURL, targetVersion: currentSchemaVersion)
        let parentDir = backupURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(backupURL.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { deleteUnfinishedCopy(tempURL) }

        var destHandle: OpaquePointer?
        let openRC = sqlite3_open_v2(
            tempURL.path,
            &destHandle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard openRC == SQLITE_OK, let dest = destHandle else {
            let msg = destHandle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open pre-migration backup destination"
            if let destHandle { sqlite3_close_v2(destHandle) }
            throw SonoKeepError.databaseError("Pre-migration backup open failed: \(msg)")
        }

        var backupError: Error?, isIntact = false
        do {
            try registerMacLocalizedCollation(on: dest)
            guard let backup = sqlite3_backup_init(dest, "main", handle, "main") else {
                throw SonoKeepError.databaseError("Pre-migration sqlite3_backup_init failed: \(errorMessage(dest))")
            }

            var stepRC: Int32 = SQLITE_OK
            repeat {
                stepRC = sqlite3_backup_step(backup, 256)
                if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
                    sqlite3_sleep(10)
                }
            } while stepRC == SQLITE_OK || stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED

            let finishRC = sqlite3_backup_finish(backup)
            if stepRC == SQLITE_CORRUPT || stepRC == SQLITE_NOTADB { throw LibraryFileDamagedError() }
            if stepRC != SQLITE_DONE {
                throw SonoKeepError.databaseError("Pre-migration sqlite3_backup_step failed (code \(stepRC)): \(errorMessage(dest))")
            }
            if finishRC != SQLITE_OK {
                throw SonoKeepError.databaseError("Pre-migration sqlite3_backup_finish failed (code \(finishRC)): \(errorMessage(dest))")
            }

            // Convert the standalone backup snapshot out of WAL mode so it is a clean single-file
            // SQLite database readable even in read-only mode without -wal/-shm sidecar files.
            try executeRaw(dest, sql: "PRAGMA journal_mode = DELETE;")

            // Verify backup integrity before promoting the temp file.
            var checkStmt: OpaquePointer?
            guard sqlite3_prepare_v2(dest, "PRAGMA quick_check;", -1, &checkStmt, nil) == SQLITE_OK,
                  let cs = checkStmt else {
                throw SonoKeepError.databaseError("Pre-migration backup verification prepare failed: \(errorMessage(dest))")
            }
            defer { sqlite3_finalize(cs) }
            var checkRows: [String] = []
            while sqlite3_step(cs) == SQLITE_ROW {
                checkRows.append(columnString(cs, 0))
            }
            // Damage in an index or in the search costs no song, and version 1.0 opened such a library every day.
            isIntact = checkRows == ["ok"]
            guard isIntact || everyRowCanBeRead(dest) else { throw LibraryFileDamagedError() }
        } catch {
            backupError = error
        }

        sqlite3_close_v2(dest)
        if let backupError {
            throw backupError
        }

        let fm = FileManager.default
        try putInPlace(tempURL, at: backupURL)
        // Changes would fail and lists end too early. So the rows go into a new file, see `carryOver`.
        guard isIntact else { throw SonoKeepError.databaseError(String(cString: sqlite3_errstr(SQLITE_CORRUPT))) }

        // When upgrading straight from pre-v5 (Build 4) across v5 -> v6, also preserve a sibling
        // pre-v5 backup snapshot for backward compatibility with v5 recovery tools.
        let crossingV5 = (existingVersion != nil && existingVersion! < 5)
            || (existingVersion == nil && hadTracksTable)
        if crossingV5 && currentSchemaVersion > 5 {
            let v5BackupURL = preMigrationBackupURL(for: dbURL, targetVersion: 5)
            if v5BackupURL != backupURL {
                let v5TempURL = parentDir.appendingPathComponent(".\(v5BackupURL.lastPathComponent).tmp-\(UUID().uuidString)")
                defer { deleteUnfinishedCopy(v5TempURL) }
                // The same file once more. The update does not depend on it, so a disk without room for it is no reason to stop.
                if (try? fm.copyItem(at: backupURL, to: v5TempURL)) != nil { try? putInPlace(v5TempURL, at: v5BackupURL) }
            }
        }

        return (existingVersion, hadTracksTable)
    }

    internal struct SchemaCatalog {
        var tables: Set<String> = []
        var indexes: Set<String> = []
        var triggers: Set<String> = []

        func hasTable(_ name: String) -> Bool { tables.contains(name) }
        func hasIndex(_ name: String) -> Bool { indexes.contains(name) }
        func hasTrigger(_ name: String) -> Bool { triggers.contains(name) }
    }

    internal static func loadSchemaCatalog(_ handle: OpaquePointer) -> SchemaCatalog {
        var catalog = SchemaCatalog()
        var stmt: OpaquePointer?
        let sql = "SELECT type, name FROM sqlite_master WHERE type IN ('table', 'index', 'trigger');"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let prepared = stmt else {
            return catalog
        }
        defer { sqlite3_finalize(prepared) }
        while sqlite3_step(prepared) == SQLITE_ROW {
            let type = columnString(prepared, 0)
            let name = columnString(prepared, 1)
            switch type {
            case "table": catalog.tables.insert(name)
            case "index": catalog.indexes.insert(name)
            case "trigger": catalog.triggers.insert(name)
            default: break
            }
        }
        return catalog
    }

    /// Every song that is saved or removed has to change each index. These hold nothing another index does not hold too, or
    /// nothing any query asks for. The two for bitrate and track answer a click on those columns without sorting the library.
    /// The totals of a music folder for the status bar come from the third alone. It is in the order the songs were added, so
    /// new songs go to its end, and reading a folder's songs along it does not jump about in the file.
    static let leanIndexes = """
        DROP INDEX IF EXISTS idx_tracks_hires_lossless;
        DROP INDEX IF EXISTS idx_tracks_source_totals;
        DROP INDEX IF EXISTS idx_tracks_file_hash;
        DROP INDEX IF EXISTS idx_tracks_genre_display;
        DROP INDEX IF EXISTS idx_change_log_seq;
        DROP INDEX IF EXISTS idx_play_events_track_id;
        CREATE INDEX IF NOT EXISTS idx_tracks_bitrate ON tracks(bitrate_kbps);
        CREATE INDEX IF NOT EXISTS idx_tracks_source_added ON tracks(source_id, date_added, duration_seconds, file_size);
        CREATE INDEX IF NOT EXISTS idx_tracks_track_number ON tracks(COALESCE(disc_number, 1), COALESCE(track_number, 999999));
        """

    /// The indexes in the order of names. If that order contradicts itself (see `NameOrder`), SQLite looks for an entry in the wrong
    /// place and calls the file malformed.
    static let nameIndexes = """
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_album ON tracks(effective_sort_album COLLATE MAC_LOCALIZED, disc_number, track_number);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_album_artist ON tracks(effective_sort_album_artist COLLATE MAC_LOCALIZED, effective_sort_album COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_title ON tracks(effective_sort_title COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_artist ON tracks(effective_sort_artist COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_composer ON tracks(effective_sort_composer COLLATE MAC_LOCALIZED, work COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_work ON tracks(work COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tmv_field_value ON track_multi_values(field, value COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tcf_key_value ON track_custom_fields(key, value COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_genre_localized ON tracks(genre_display COLLATE MAC_LOCALIZED);
        """

    static let practiceLoopsSchema = """
        CREATE TABLE IF NOT EXISTS track_practice_loops (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            track_path TEXT NOT NULL,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            name TEXT NOT NULL,
            start_seconds REAL NOT NULL,
            end_seconds REAL NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_track_practice_loops_track_id ON track_practice_loops(track_id);
        CREATE INDEX IF NOT EXISTS idx_track_practice_loops_path ON track_practice_loops(track_path);
        """

    private static var markOfThisSystem: Int {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(Locale.current.identifier)|\(Locale.current.collatorIdentifier ?? "")|\(version.majorVersion).\(version.minorVersion)|\(NameOrder.version)"
        return Int(system.utf8.reduce(5381 as UInt32) { $0 &* 33 ^ UInt32($1) } >> 1)
    }

    /// Whether opening this library takes longer than usual: it is from version 1.0, or the system was updated since.
    /// Reads four bytes at the start of the file (`user_version`). Not for a library that is open: closing the file here
    /// would take the locks of that connection with it.
    public static func needsPreparation(at url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: 64), start.count == 64 else { return false }
        return start.suffix(4).reduce(0) { $0 << 8 | Int($1) } != markOfThisSystem
    }

    /// Reads along an index: an entry that comes before the one in front of it is out of order. The second column says which
    /// entries stand in one row at all, the third is the next name in the index, for entries with the same first one. Asking SQL
    /// for this took most of a second for each index of a large library.
    private static func isIndexOutOfOrder(_ handle: OpaquePointer, sql: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        func bytes(_ column: Int32) -> UnsafeRawBufferPointer {
            UnsafeRawBufferPointer(start: sqlite3_column_text(stmt, column), count: Int(sqlite3_column_bytes(stmt, column)))
        }
        func isAfter(_ front: [UInt8], _ entry: UnsafeRawBufferPointer) -> Int32 {
            front.withUnsafeBytes {
                macLocalizedCollationCallback(nil, len1: Int32($0.count), ptr1: $0.baseAddress, len2: Int32(entry.count), ptr2: entry.baseAddress)
            }
        }
        var front: [UInt8] = [], frontPart: [UInt8] = [], frontNext: [UInt8] = [], hasFront = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            let hasEntry = sqlite3_column_type(stmt, 0) != SQLITE_NULL
            let entry = bytes(0), part = bytes(1), next = bytes(2)
            let isSamePart = part.elementsEqual(frontPart)
            if hasEntry, hasFront, isSamePart {
                let order = isAfter(front, entry)
                if order > 0 || order == 0 && isAfter(frontNext, next) > 0 { return true }
            }
            frontNext.removeAll(keepingCapacity: true)
            frontNext.append(contentsOf: next)
            front.removeAll(keepingCapacity: true)
            front.append(contentsOf: entry)
            if !isSamePart {
                frontPart.removeAll(keepingCapacity: true)
                frontPart.append(contentsOf: part)
            }
            hasFront = hasEntry
        }
        return false
    }

    /// The order of `MAC_LOCALIZED` changes with the language, the region and the version of the system. An index that was
    /// written in another order no longer finds its songs, and every change to them fails as if the file were damaged.
    /// `user_version` tells for which system the indexes were looked at last, so this costs nothing at a usual start.
    private static func sortIndexesForThisSystem(_ handle: OpaquePointer) {
        func firstNumber(_ sql: String) -> Int? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? columnInt(stmt, 0) : nil
        }
        let mark = markOfThisSystem
        guard firstNumber("PRAGMA user_version;") != mark else { return }
        let columns = [
            ("tracks", "idx_tracks_sort_title", "effective_sort_title", "1", "1"),
            ("tracks", "idx_tracks_sort_artist", "effective_sort_artist", "1", "1"),
            ("tracks", "idx_tracks_sort_album", "effective_sort_album", "1", "1"),
            ("tracks", "idx_tracks_sort_album_artist", "effective_sort_album_artist", "1", "effective_sort_album"),
            ("tracks", "idx_tracks_sort_composer", "effective_sort_composer", "1", "work"),
            ("tracks", "idx_tracks_work", "work", "1", "1"),
            ("tracks", "idx_tracks_genre_localized", "genre_display", "1", "1"),
            ("track_multi_values", "idx_tmv_field_value", "value", "field", "1"),
            ("track_custom_fields", "idx_tcf_key_value", "value", "key", "1"),
        ]
        let isOutOfOrder = columns.contains { table, index, column, part, next in
            isIndexOutOfOrder(handle, sql: "SELECT \(column), \(part), \(next) FROM \(table) INDEXED BY \(index);")
        }
        if isOutOfOrder, (try? executeRaw(handle, sql: "REINDEX MAC_LOCALIZED;")) == nil { return }
        try? executeRaw(handle, sql: "PRAGMA user_version = \(mark);")
    }

    /// Whether SQLite calls the file malformed. It is not damaged for sure: see `nameIndexes`.
    internal static func saysMalformed(_ error: Error) -> Bool {
        guard case SonoKeepError.databaseError(let message) = error else { return false }
        return message.contains(String(cString: sqlite3_errstr(SQLITE_CORRUPT)))
    }

    /// One transaction. When SQLite calls the file malformed, all of it is done once more without the indexes by name, which are
    /// made anew from the songs after that. When that does not help either, the other indexes are made anew too.
    internal static func inTransaction<T>(_ handle: OpaquePointer, mayRepeat: Bool = true, _ work: () throws -> T) throws -> T {
        try executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            let result = try work()
            try executeRaw(handle, sql: "COMMIT;")
            return result
        } catch {
            try? executeRaw(handle, sql: "ROLLBACK;")
            guard mayRepeat, saysMalformed(error) else { throw error }
        }
        func repeated(reindexing: Bool) throws -> T {
            try inTransaction(handle, mayRepeat: false) {
                for name in loadSchemaCatalog(handle).indexes where nameIndexes.contains(" \(name) ") {
                    try executeRaw(handle, sql: "DROP INDEX \(name);")
                }
                if reindexing { try executeRaw(handle, sql: "REINDEX;") }
                let result = try work()
                try executeRaw(handle, sql: nameIndexes)
                return result
            }
        }
        do { return try repeated(reindexing: false) } catch where saysMalformed(error) { return try repeated(reindexing: true) }
    }

    /// A part of the update that only makes anew what the songs say, or what the user can do without. The library opens without it.
    private static func optionalStep(_ handle: OpaquePointer, _ name: String, _ work: () throws -> Void) throws {
        try executeRaw(handle, sql: "SAVEPOINT optional_step;")
        do {
            try work()
            try executeRaw(handle, sql: "RELEASE optional_step;")
        } catch {
            // The indexes by name are still there: `inTransaction` does it all once more without them.
            if saysMalformed(error), loadSchemaCatalog(handle).hasIndex("idx_tracks_sort_title") { throw error }
            // On a full disk all of the update waits for the next start. A step left out now would never be made up for.
            if case SonoKeepError.databaseError = error, concernsWholeFile(error) { throw error }
            try executeRaw(handle, sql: "ROLLBACK TO optional_step; RELEASE optional_step;")
            logOpening(error, without: name)
        }
    }

    internal static func logOpening(_ error: Error, without name: String) {
        Logger(subsystem: "audio.sonokeep", category: "library").error("Opening went on without \(name, privacy: .public): \(String(describing: error), privacy: .public)")
    }

    internal static let madeByNewerVersion =
        "This library was made by a newer version of SonoKeep. Update SonoKeep to open it. Nothing in it was changed."

    internal static func createSchemaAndSeed(_ handle: OpaquePointer, databaseURL: URL?) throws {
        // An older app doesn't know what a newer one keeps in there and could damage it.
        if let stored = storedSchemaVersion(handle), stored > currentSchemaVersion {
            throw SonoKeepError.databaseError(madeByNewerVersion)
        }
        if let databaseURL { deleteAbandonedCopies(of: databaseURL) }
        // Fast-path cold open for databases already migrated to currentSchemaVersion:
        // loads all tables/indexes/triggers from sqlite_master in ONE query to avoid ~31 per-object probes on startup.
        if isAlreadyAtCurrentSchemaVersion(handle) {
            sortIndexesForThisSystem(handle)
            let catalog = loadSchemaCatalog(handle)
            if !catalog.hasTable("artwork_archive_signatures") {
                try executeRaw(handle, sql: artworkArchiveSchema)
            }
            if !catalog.hasTable("track_practice_loops") {
                try executeRaw(handle, sql: practiceLoopsSchema)
            }
            // Wave L side tables: each table is checked individually so upgraded v7 users get them.
            if !catalog.hasTable("track_harmonic_analysis")
                || !catalog.hasTable("album_sessions")
                || !catalog.hasTable("physical_editions")
                || !catalog.hasTable("physical_edition_links") {
                try executeRaw(handle, sql: waveLSchema)
            }
            // Wave M side tables & indexes: checked individually so existing v7 databases and partial repairs upgrade idempotently.
            let hadCreditOccurrence = catalog.hasTable("credit_occurrence")
            if !catalog.hasTable("map_measurements")
                || !hadCreditOccurrence
                || !catalog.hasTable("credit_dirty")
                || !catalog.hasIndex("idx_map_measurements_version")
                || !catalog.hasIndex("idx_credit_occurrence_unique")
                || !catalog.hasIndex("idx_credit_occurrence_track")
                || !catalog.hasIndex("idx_credit_occurrence_release")
                || !catalog.hasTrigger("trg_tracks_credit_dirty_insert_v2")
                || !catalog.hasTrigger("trg_tracks_credit_dirty_update_v2")
                || !catalog.hasTrigger("trg_tracks_credit_dirty_delete_v2") {
                try executeRaw(handle, sql: waveMSchema)
                if !hadCreditOccurrence {
                    try executeRaw(handle, sql: "DELETE FROM app_preferences WHERE key = 'wave_m_credit_index_cursor';")
                }
            }
            if !catalog.hasTable("listening_flight_receipts")
                || !catalog.hasIndex("idx_listening_flight_receipts_source") {
                try executeRaw(handle, sql: listeningFlightSchema)
            }
            // Wave N side tables & indexes: idempotently ensured on reopened v7 databases using the shared catalog.
            try ensureWaveNSchemaLocked(handle, catalog: catalog)
            if !catalog.hasIndex("idx_tracks_bitrate") || !catalog.hasIndex("idx_tracks_track_number")
                || !catalog.hasIndex("idx_tracks_source_added") {
                // Without them the library is slower, not broken: it opens all the same, on a full disk for example.
                if (try? executeRaw(handle, sql: "BEGIN IMMEDIATE; \(leanIndexes) COMMIT;")) == nil {
                    try? executeRaw(handle, sql: "ROLLBACK;")
                }
            }
            if !catalog.hasIndex("idx_tracks_missing_rg_v2")
                || !catalog.hasIndex("idx_tracks_pending_play_delta") {
                try executeRaw(handle, sql: """
                DROP INDEX IF EXISTS idx_tracks_missing_replaygain;
                CREATE INDEX IF NOT EXISTS idx_tracks_missing_rg_v2 ON tracks(is_offline, is_corrupt, date_added DESC)
                    WHERE replaygain_track_db IS NULL;
                CREATE INDEX IF NOT EXISTS idx_tracks_pending_play_delta ON tracks(id)
                    WHERE play_count > play_count_synced_baseline;
                """)
            }
            return
        }

        // Create a verified pre-migration backup on disk BEFORE running any DDL or migration statements.
        let preState = try createPreMigrationBackupIfNeeded(handle, databaseURL: databaseURL)
        if preState.hadTracksTable { sortIndexesForThisSystem(handle) }
        let isUpgradingFromPreV5 = (preState.existingVersion != nil && preState.existingVersion! < 5)
            || (preState.existingVersion == nil && preState.hadTracksTable)

        try executeRaw(handle, sql: """
        BEGIN IMMEDIATE;

        CREATE TABLE IF NOT EXISTS schema_version (
            version INTEGER PRIMARY KEY,
            applied_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            root_path TEXT NOT NULL UNIQUE,
            volume_uuid TEXT,
            volume_name TEXT,
            is_external INTEGER NOT NULL DEFAULT 0,
            is_network INTEGER NOT NULL DEFAULT 0,
            is_online INTEGER NOT NULL DEFAULT 1,
            management_mode TEXT NOT NULL,
            managed_pattern TEXT NOT NULL,
            filter_json TEXT NOT NULL,
            watch_enabled INTEGER NOT NULL DEFAULT 1,
            is_inbox INTEGER NOT NULL DEFAULT 0,
            last_scan_date REAL,
            bookmark_data BLOB
        );

        CREATE TABLE IF NOT EXISTS tracks (
            id TEXT PRIMARY KEY,
            source_id TEXT REFERENCES sources(id) ON DELETE SET NULL,
            file_path TEXT NOT NULL,
            volume_uuid TEXT,
            relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            file_hash TEXT,
            audio_fingerprint TEXT,
            date_added REAL NOT NULL,
            date_modified REAL NOT NULL,
            is_corrupt INTEGER NOT NULL DEFAULT 0,
            corruption_reason TEXT,
            format TEXT NOT NULL,
            tag_types_json TEXT NOT NULL,
            codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100,
            bit_depth INTEGER NOT NULL DEFAULT 16,
            channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0,
            is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            cue_start_seconds REAL,
            cue_end_seconds REAL,
            replaygain_track_db REAL,
            replaygain_track_peak REAL,
            replaygain_album_db REAL,
            replaygain_album_peak REAL,
            dynamic_range_dr INTEGER,
            peak_to_loudness_ratio REAL,
            waveform_blob BLOB,
            artwork_hash TEXT,
            artwork_width INTEGER NOT NULL DEFAULT 0,
            artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0,
            has_back_cover INTEGER NOT NULL DEFAULT 0,
            has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT,
            lyrics_synced_lrc TEXT,
            title TEXT NOT NULL COLLATE MAC_LOCALIZED,
            artists_json TEXT NOT NULL,
            album TEXT NOT NULL COLLATE MAC_LOCALIZED,
            album_artists_json TEXT NOT NULL,
            genres_json TEXT NOT NULL,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            year INTEGER,
            original_year INTEGER,
            release_date TEXT,
            comment TEXT,
            grouping TEXT,
            copyright TEXT,
            isrc TEXT,
            barcode TEXT,
            catalog_number TEXT,
            record_label TEXT COLLATE MAC_LOCALIZED,
            bpm INTEGER,
            musical_key TEXT,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT COLLATE MAC_LOCALIZED,
            sort_artist TEXT COLLATE MAC_LOCALIZED,
            sort_album TEXT COLLATE MAC_LOCALIZED,
            sort_album_artist TEXT COLLATE MAC_LOCALIZED,
            sort_composer TEXT COLLATE MAC_LOCALIZED,
            composers_json TEXT NOT NULL,
            work TEXT COLLATE MAC_LOCALIZED,
            movement TEXT COLLATE MAC_LOCALIZED,
            movement_number INTEGER,
            movement_total INTEGER,
            conductors_json TEXT NOT NULL,
            performers_json TEXT NOT NULL,
            orchestra TEXT,
            moods_json TEXT NOT NULL,
            styles_json TEXT NOT NULL,
            custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT,
            mb_recording_id TEXT,
            mb_release_id TEXT,
            mb_artist_id TEXT,
            discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            album_artist_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            genre_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            composer_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_title TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_album TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_artist TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_album_artist TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_composer TEXT NOT NULL COLLATE MAC_LOCALIZED,
            spectral_verdict TEXT,
            effective_cutoff_hz REAL,
            resume_position_seconds REAL,
            album_type TEXT,
            user_edited_fields TEXT NOT NULL DEFAULT '',
            legacy_metadata_guard INTEGER NOT NULL DEFAULT 0,
            content_sha256 TEXT,
            album_release_type TEXT NOT NULL DEFAULT 'album',
            rating_updated_at REAL,
            loved_updated_at REAL,
            tags_updated_at REAL,
            play_count_synced_baseline INTEGER NOT NULL DEFAULT 0,
            is_skipped_in_automation INTEGER NOT NULL DEFAULT 0
        );

        CREATE INDEX IF NOT EXISTS idx_tracks_file_path ON tracks(file_path);
        CREATE INDEX IF NOT EXISTS idx_tracks_year ON tracks(year);
        CREATE INDEX IF NOT EXISTS idx_tracks_rating ON tracks(rating);
        CREATE INDEX IF NOT EXISTS idx_tracks_play_count ON tracks(play_count);
        CREATE INDEX IF NOT EXISTS idx_tracks_date_added ON tracks(date_added);
        CREATE INDEX IF NOT EXISTS idx_tracks_last_played ON tracks(last_played);
        CREATE INDEX IF NOT EXISTS idx_tracks_format ON tracks(format);
        CREATE INDEX IF NOT EXISTS idx_tracks_offline ON tracks(is_offline);

        CREATE TABLE IF NOT EXISTS track_multi_values (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            field TEXT NOT NULL,
            value TEXT NOT NULL COLLATE MAC_LOCALIZED
        );
        CREATE INDEX IF NOT EXISTS idx_tmv_track_id ON track_multi_values(track_id);

        CREATE TABLE IF NOT EXISTS track_custom_fields (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            key TEXT NOT NULL,
            value TEXT NOT NULL COLLATE MAC_LOCALIZED
        );
        CREATE INDEX IF NOT EXISTS idx_tcf_track_id ON track_custom_fields(track_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
            track_id UNINDEXED,
            title,
            artists,
            album,
            album_artists,
            genres,
            composers,
            work,
            movement,
            conductors,
            performers,
            comment,
            record_label,
            moods,
            styles,
            file_path,
            custom_values,
            orchestra,
            grouping,
            tokenize='unicode61 remove_diacritics 2',
            prefix='2 3'
        );

        CREATE TABLE IF NOT EXISTS playlist_folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            parent_folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            sort_order INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS manual_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL,
            description TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS manual_playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES manual_playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            track_id TEXT NOT NULL,
            PRIMARY KEY (playlist_id, position)
        );
        CREATE INDEX IF NOT EXISTS idx_mpt_track_id ON manual_playlist_tracks(track_id);

        CREATE TABLE IF NOT EXISTS smart_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            definition_json TEXT NOT NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS virtual_tags (
            id TEXT PRIMARY KEY,
            key TEXT NOT NULL UNIQUE,
            display_name TEXT NOT NULL,
            expression TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0,
            description TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS tag_transactions (
            id TEXT PRIMARY KEY,
            operation_name TEXT NOT NULL,
            created_at REAL NOT NULL,
            file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0,
            write_policy_at_commit TEXT NOT NULL DEFAULT 'canWriteTags',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_tag_tx_created ON tag_transactions(created_at DESC);

        CREATE TABLE IF NOT EXISTS tag_snapshots (
            id TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            created_at REAL NOT NULL,
            operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL,
            raw_tag_backup_path TEXT,
            updated_track_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_tag_snap_tx ON tag_snapshots(transaction_id);
        CREATE INDEX IF NOT EXISTS idx_tag_snap_track ON tag_snapshots(track_id);

        CREATE TABLE IF NOT EXISTS scrobble_queue (
            id TEXT PRIMARY KEY,
            service TEXT NOT NULL,
            track_id TEXT,
            artist TEXT NOT NULL,
            title TEXT NOT NULL,
            album TEXT,
            album_artist TEXT,
            duration_seconds REAL NOT NULL,
            played_at REAL NOT NULL,
            musicbrainz_recording_id TEXT,
            retry_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_scrobble_played_at ON scrobble_queue(played_at);

        CREATE TABLE IF NOT EXISTS play_history (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            track_title TEXT NOT NULL,
            artist_display TEXT NOT NULL,
            album TEXT NOT NULL,
            played_at REAL NOT NULL,
            duration_played_seconds REAL NOT NULL,
            completed INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_play_history_played_at ON play_history(played_at DESC);
        CREATE INDEX IF NOT EXISTS idx_play_history_track ON play_history(track_id);

        CREATE TABLE IF NOT EXISTS play_stat_changes (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            file_hash TEXT,
            rating INTEGER NOT NULL,
            play_count_delta INTEGER NOT NULL DEFAULT 0,
            skip_count_delta INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            recorded_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_psc_recorded_at ON play_stat_changes(recorded_at);

        \(artworkArchiveSchema)

        CREATE TABLE IF NOT EXISTS artwork_cache (
            hash TEXT PRIMARY KEY,
            mime_type TEXT NOT NULL,
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0,
            data BLOB NOT NULL,
            cached_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS saved_layouts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            layout_json TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0,
            sort_order INTEGER NOT NULL DEFAULT 100,
            built_in_kind TEXT
        );

        CREATE TABLE IF NOT EXISTS app_preferences (
            key TEXT PRIMARY KEY,
            value_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS tag_action_groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_stats_totals (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            total_tracks INTEGER NOT NULL DEFAULT 0,
            total_albums INTEGER NOT NULL DEFAULT 0,
            total_artists INTEGER NOT NULL DEFAULT 0,
            total_genres INTEGER NOT NULL DEFAULT 0,
            total_duration_seconds REAL NOT NULL DEFAULT 0,
            total_bytes INTEGER NOT NULL DEFAULT 0,
            hires_track_count INTEGER NOT NULL DEFAULT 0,
            lossless_track_count INTEGER NOT NULL DEFAULT 0,
            offline_track_count INTEGER NOT NULL DEFAULT 0,
            corrupt_track_count INTEGER NOT NULL DEFAULT 0,
            initialized INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS library_stats_distinct (
            kind TEXT NOT NULL,
            key TEXT NOT NULL,
            ref_count INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, key)
        ) WITHOUT ROWID;

        CREATE TABLE IF NOT EXISTS play_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            track_id TEXT NOT NULL,
            played_at REAL NOT NULL,
            duration_seconds REAL NOT NULL,
            completed INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_play_events_played_at ON play_events(played_at);
        CREATE INDEX IF NOT EXISTS idx_play_events_track_played ON play_events(track_id, played_at);

        CREATE TABLE IF NOT EXISTS sonic_features (
            track_id TEXT PRIMARY KEY,
            vector BLOB NOT NULL,
            bpm REAL,
            energy REAL,
            brightness REAL,
            analyzed_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS inbox_items (
            id TEXT PRIMARY KEY,
            file_path TEXT NOT NULL UNIQUE,
            folder_path TEXT NOT NULL,
            detected_at REAL NOT NULL,
            status TEXT NOT NULL,
            suggested_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_inbox_items_status_detected ON inbox_items(status, detected_at DESC);

        CREATE TABLE IF NOT EXISTS change_log (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            op TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            origin_device_id TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_change_log_entity ON change_log(entity_type, entity_id);

        CREATE TABLE IF NOT EXISTS sync_peers (
            peer_id TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            device_model TEXT NOT NULL DEFAULT '',
            last_in_seq INTEGER NOT NULL DEFAULT 0,
            last_out_seq INTEGER NOT NULL DEFAULT 0,
            applied_batch_ids_json TEXT NOT NULL DEFAULT '[]',
            scope_json TEXT NOT NULL DEFAULT '{}',
            paired_at REAL NOT NULL,
            last_sync_at REAL
        );

        CREATE TABLE IF NOT EXISTS saved_queues (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            track_ids_json TEXT NOT NULL,
            current_index INTEGER NOT NULL DEFAULT 0,
            current_position_seconds REAL NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_saved_queues_updated ON saved_queues(updated_at DESC);

        CREATE TABLE IF NOT EXISTS track_bookmarks (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            track_path TEXT NOT NULL,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            position_seconds REAL NOT NULL,
            name TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_track_bookmarks_track_id ON track_bookmarks(track_id);
        CREATE INDEX IF NOT EXISTS idx_track_bookmarks_path ON track_bookmarks(track_path);

        \(practiceLoopsSchema)

        \(waveLSchema)

        \(waveMSchema)

        \(listeningFlightSchema)

        \(waveNSchema)

        CREATE VIRTUAL TABLE IF NOT EXISTS tracks_lyrics_fts USING fts5(
            track_id UNINDEXED,
            lyrics_text,
            tokenize='unicode61 remove_diacritics 2',
            prefix='2 3'
        );

        COMMIT;
        """)

        // Upgrade FTS5 table if needed (runs in its own transaction when required)
        try runFTSMigrations(handle)

        // Apply idempotent column migrations, v4 -> v5 backfill/legacy-guard, indexes, and version stamp atomically
        try inTransaction(handle) {
            try runColumnMigrations(handle)
            try ensureWaveNSchemaLocked(handle)

            if isUpgradingFromPreV5 {
                try backfillV5UserEditedFieldsAndLegacyGuard(handle)
            }
            try optionalStep(handle, "the layouts") {
                try migrateSavedLayoutsToUnifiedV5(handle, isUpgradingFromPreV5: isUpgradingFromPreV5)
            }
            if preState.hadTracksTable, preState.existingVersion ?? 0 < 8 {
                try optionalStep(handle, "the album artists") { try refileSongsWithoutAlbumArtist(handle) }
                try optionalStep(handle, "the sound analysis") { try forgetHighRateAnalysis(handle) }
            }
            try optionalStep(handle, "the search in lyrics") { try populateLyricsFTSIfNeeded(handle) }

            if isUpgradingFromPreV5 {
                try executeRaw(handle, sql: "INSERT OR IGNORE INTO schema_version(version, applied_at) VALUES (5, strftime('%s','now'));")
            }

            try executeRaw(handle, sql: """
            CREATE INDEX IF NOT EXISTS idx_tracks_dynamic_range ON tracks(dynamic_range_dr);
            CREATE INDEX IF NOT EXISTS idx_tracks_source_offline ON tracks(source_id, is_offline);
            CREATE INDEX IF NOT EXISTS idx_tracks_source_path ON tracks(source_id, file_path);
            DROP INDEX IF EXISTS idx_tracks_source_id;
            \(nameIndexes)
            CREATE INDEX IF NOT EXISTS idx_tracks_duration ON tracks(duration_seconds);
            CREATE INDEX IF NOT EXISTS idx_tracks_album_type ON tracks(album_type);
            CREATE INDEX IF NOT EXISTS idx_tracks_spectral_verdict ON tracks(spectral_verdict);
            CREATE INDEX IF NOT EXISTS idx_tracks_resume_position ON tracks(resume_position_seconds) WHERE resume_position_seconds IS NOT NULL;
            CREATE INDEX IF NOT EXISTS idx_tracks_v4_effective_hires ON tracks(is_hires = is_hires)
                WHERE (is_hires = 1 OR format IN ('dsf','dff') OR ((is_lossless = 1 OR format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff')) AND (sample_rate > 48000 OR bit_depth > 16)));
            CREATE INDEX IF NOT EXISTS idx_tracks_loved ON tracks(is_loved);
            CREATE INDEX IF NOT EXISTS idx_tracks_skipped_automation ON tracks(is_skipped_in_automation);
            CREATE INDEX IF NOT EXISTS idx_tracks_artwork_hash ON tracks(artwork_hash);
            CREATE INDEX IF NOT EXISTS idx_tracks_content_sha256 ON tracks(content_sha256);
            DROP INDEX IF EXISTS idx_tracks_album_group;
            CREATE INDEX IF NOT EXISTS idx_tracks_album_group_nocase ON tracks(is_offline, album COLLATE NOCASE, album_artist_display COLLATE NOCASE);
            DROP INDEX IF EXISTS idx_tracks_missing_replaygain;
            CREATE INDEX IF NOT EXISTS idx_tracks_missing_rg_v2 ON tracks(is_offline, is_corrupt, date_added DESC)
                WHERE replaygain_track_db IS NULL;
            CREATE INDEX IF NOT EXISTS idx_tracks_pending_play_delta ON tracks(id)
                WHERE play_count > play_count_synced_baseline;
            CREATE INDEX IF NOT EXISTS idx_scrobble_service_played ON scrobble_queue(service, played_at);
            \(leanIndexes)
            INSERT OR IGNORE INTO schema_version(version, applied_at) VALUES (\(currentSchemaVersion), strftime('%s','now'));
            """)
        }

        // Seed built-in virtual tags, layouts, and tag action groups without overwriting user customizations
        try inTransaction(handle) {
            try optionalStep(handle, "the built-in tags and layouts") { try seedBuiltIns(handle) }
        }

        // Ensure transactional library stats cache is initialized (rebuilding once if migrating a populated v1 DB).
        // This comes last: a database with these numbers counts as finished, so what follows would never be made up for
        // if the app was killed here.
        do { try ensureLibraryStatsInitialized(handle) } catch { logOpening(error, without: "the totals") }
    }

    private static func existingColumnNames(_ handle: OpaquePointer, table: String) throws -> Set<String> {
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(table));"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(prepared) }
        var cols = Set<String>()
        while sqlite3_step(prepared) == SQLITE_ROW {
            cols.insert(columnString(prepared, 1).lowercased())
        }
        return cols
    }

    private static func runColumnMigrations(_ handle: OpaquePointer) throws {
        let trackCols = try existingColumnNames(handle, table: "tracks")
        if !trackCols.contains("dynamic_range_dr") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN dynamic_range_dr INTEGER;")
        }
        if !trackCols.contains("peak_to_loudness_ratio") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN peak_to_loudness_ratio REAL;")
        }
        if !trackCols.contains("spectral_verdict") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN spectral_verdict TEXT;")
        }
        if !trackCols.contains("effective_cutoff_hz") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN effective_cutoff_hz REAL;")
        }
        if !trackCols.contains("resume_position_seconds") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN resume_position_seconds REAL;")
        }
        if !trackCols.contains("album_type") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN album_type TEXT;")
        }
        if !trackCols.contains("user_edited_fields") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN user_edited_fields TEXT NOT NULL DEFAULT '';")
        }
        if !trackCols.contains("legacy_metadata_guard") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN legacy_metadata_guard INTEGER NOT NULL DEFAULT 0;")
        }
        if !trackCols.contains("content_sha256") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN content_sha256 TEXT;")
        }
        if !trackCols.contains("album_release_type") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN album_release_type TEXT NOT NULL DEFAULT 'album';")
        }
        if !trackCols.contains("rating_updated_at") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN rating_updated_at REAL;")
        }
        if !trackCols.contains("loved_updated_at") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN loved_updated_at REAL;")
        }
        if !trackCols.contains("tags_updated_at") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN tags_updated_at REAL;")
        }
        if !trackCols.contains("play_count_synced_baseline") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN play_count_synced_baseline INTEGER NOT NULL DEFAULT 0;")
        }
        if !trackCols.contains("is_skipped_in_automation") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN is_skipped_in_automation INTEGER NOT NULL DEFAULT 0;")
        }

        let sourceCols = try existingColumnNames(handle, table: "sources")
        if !sourceCols.contains("is_inbox") {
            try executeRaw(handle, sql: "ALTER TABLE sources ADD COLUMN is_inbox INTEGER NOT NULL DEFAULT 0;")
        }
        if !sourceCols.contains("bookmark_data") {
            try executeRaw(handle, sql: "ALTER TABLE sources ADD COLUMN bookmark_data BLOB;")
        }

        let txCols = try existingColumnNames(handle, table: "tag_transactions")
        if !txCols.contains("write_policy_at_commit") {
            try executeRaw(handle, sql: "ALTER TABLE tag_transactions ADD COLUMN write_policy_at_commit TEXT NOT NULL DEFAULT 'canWriteTags';")
        }
        if !txCols.contains("modified_files_on_disk") {
            try executeRaw(handle, sql: "ALTER TABLE tag_transactions ADD COLUMN modified_files_on_disk INTEGER NOT NULL DEFAULT 1;")
        }

        let snapCols = try existingColumnNames(handle, table: "tag_snapshots")
        if !snapCols.contains("updated_track_json") {
            try executeRaw(handle, sql: "ALTER TABLE tag_snapshots ADD COLUMN updated_track_json TEXT;")
        }

        let layoutCols = try existingColumnNames(handle, table: "saved_layouts")
        if !layoutCols.contains("sort_order") {
            try executeRaw(handle, sql: "ALTER TABLE saved_layouts ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 100;")
        }
        if !layoutCols.contains("built_in_kind") {
            try executeRaw(handle, sql: "ALTER TABLE saved_layouts ADD COLUMN built_in_kind TEXT;")
        }
    }

    /// Schema 8: songs without an album artist tag are filed under "Various Artists" (compilations) or the artist
    /// without guests. Before, "A feat. B" became an album of its own. Also has the album count made again.
    private static func refileSongsWithoutAlbumArtist(_ handle: OpaquePointer) throws {
        func prepared(_ sql: String) throws -> OpaquePointer {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            return stmt
        }
        var changes: [(row: Int64, artist: String)] = []
        let select = try prepared("""
        SELECT rowid, is_compilation, artist_display, album_artist_display FROM tracks
        WHERE album_artists_json IN ('[]', '')
          AND (is_compilation = 1 OR artist_display LIKE '% f%' OR artist_display LIKE '%(f%' OR artist_display LIKE '%[f%');
        """)
        while sqlite3_step(select) == SQLITE_ROW {
            let artist = columnBool(select, 1) ? "Various Artists" : AlbumGrouper.withoutGuests(columnString(select, 2))
            if artist != columnString(select, 3) { changes.append((columnInt64(select, 0), artist)) }
        }
        sqlite3_finalize(select)

        let update = try prepared("""
        UPDATE tracks SET album_artist_display = ?1,
            effective_sort_album_artist = CASE WHEN COALESCE(sort_album_artist, '') = '' THEN ?1 ELSE effective_sort_album_artist END
        WHERE rowid = ?2;
        """)
        defer { sqlite3_finalize(update) }
        for change in changes {
            sqlite3_reset(update)
            bindText(update, 1, change.artist)
            sqlite3_bind_int64(update, 2, change.row)
            guard sqlite3_step(update) == SQLITE_DONE else { throw SonoKeepError.databaseError(errorMessage(handle)) }
        }
        try executeRaw(handle, sql: "UPDATE library_stats_totals SET initialized = 0;")
    }

    /// Schema 8: the sound of files above 48 kHz used to be measured on another scale than the rest of the library, so
    /// a hi-res album never matched its CD version. Those files are analyzed again.
    private static func forgetHighRateAnalysis(_ handle: OpaquePointer) throws {
        for table in ["sonic_features", "map_measurements"] {
            try executeRaw(handle, sql: "DELETE FROM \(table) WHERE track_id IN (SELECT id FROM tracks WHERE sample_rate > 50000);")
        }
    }

    private static func populateLyricsFTSIfNeeded(_ handle: OpaquePointer) throws {
        var cntStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM tracks_lyrics_fts;", -1, &cntStmt, nil) == SQLITE_OK,
              let cs = cntStmt else {
            return
        }
        var existingLyricsCount = 0
        if sqlite3_step(cs) == SQLITE_ROW {
            existingLyricsCount = columnInt(cs, 0)
        }
        sqlite3_finalize(cs)
        guard existingLyricsCount == 0 else { return }

        var selStmt: OpaquePointer?
        let selSQL = """
        SELECT rowid, id, lyrics_plain, lyrics_synced_lrc
        FROM tracks
        WHERE (lyrics_plain IS NOT NULL AND TRIM(lyrics_plain) != '')
           OR (lyrics_synced_lrc IS NOT NULL AND TRIM(lyrics_synced_lrc) != '');
        """
        guard sqlite3_prepare_v2(handle, selSQL, -1, &selStmt, nil) == SQLITE_OK,
              let sel = selStmt else {
            return
        }
        defer { sqlite3_finalize(sel) }

        var insStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "INSERT INTO tracks_lyrics_fts (rowid, track_id, lyrics_text) VALUES (?, ?, ?);", -1, &insStmt, nil) == SQLITE_OK,
              let ins = insStmt else {
            return
        }
        defer { sqlite3_finalize(ins) }

        while sqlite3_step(sel) == SQLITE_ROW {
            let rowID = columnInt64(sel, 0)
            let idStr = columnString(sel, 1)
            let plain = columnOptionalString(sel, 2) ?? ""
            let synced = columnOptionalString(sel, 3) ?? ""
            let combined = plain.isEmpty ? synced : (synced.isEmpty ? plain : "\(plain)\n\(synced)")
            guard !combined.isEmpty else { continue }
            sqlite3_reset(ins)
            sqlite3_clear_bindings(ins)
            sqlite3_bind_int64(ins, 1, rowID)
            bindText(ins, 2, idStr)
            bindText(ins, 3, combined)
            guard sqlite3_step(ins) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }
    }

    /// Schema v4 -> v5 old-library upgrade protection:
    /// 1. Marks pre-existing tracks with `legacy_metadata_guard = 1` ONLY when the upgraded Build 4
    ///    library was in read-only mode (`tagWritePolicy == .neverModifyFiles`) or preferences are absent/unreadable
    ///    (plus CUE tracks which are always library-only).
    /// 2. Backfills `user_edited_fields` for any track that has non-undone/non-restored library-only
    ///    `tag_snapshots` (`tx.modified_files_on_disk = 0`) by diffing `previous_track_json` against
    ///    `updated_track_json` (or the track's current DB row).
    private static func backfillV5UserEditedFieldsAndLegacyGuard(_ handle: OpaquePointer) throws {
        // H1: Apply `legacy_metadata_guard = 1` only when upgrading from a Build 4 read-only library
        // (or when `app_preferences` is missing/unreadable so we cannot tell read-only edits from scanned tags).
        var shouldGuardAllTracks = true
        if tableExists(handle, name: "app_preferences") {
            var pStmt: OpaquePointer?
            if sqlite3_prepare_v2(
                handle,
                "SELECT value_json FROM app_preferences WHERE key = 'app_preferences' LIMIT 1;",
                -1,
                &pStmt,
                nil
            ) == SQLITE_OK, let ps = pStmt {
                defer { sqlite3_finalize(ps) }
                if sqlite3_step(ps) == SQLITE_ROW {
                    let json = columnString(ps, 0)
                    if let data = json.data(using: .utf8) {
                        shouldGuardAllTracks = decodePreferencesResiliently(from: data).tagWritePolicy == .neverModifyFiles
                    }
                }
            }
        }
        if shouldGuardAllTracks {
            try executeRaw(handle, sql: "UPDATE tracks SET legacy_metadata_guard = 1;")
        } else {
            // CUE sub-tracks are always library-only even under Safe Tag Writing
            try executeRaw(handle, sql: "UPDATE tracks SET legacy_metadata_guard = 1 WHERE cue_sheet_path IS NOT NULL;")
        }

        guard tableExists(handle, name: "tag_snapshots"),
              tableExists(handle, name: "tag_transactions") else {
            return
        }

        let txCols = try existingColumnNames(handle, table: "tag_transactions")
        let snapCols = try existingColumnNames(handle, table: "tag_snapshots")

        var whereClauses: [String] = []
        if txCols.contains("is_restored") {
            whereClauses.append("tx.is_restored = 0")
        }
        if txCols.contains("is_undone") {
            whereClauses.append("tx.is_undone = 0")
        }
        // M2: Only backfill library-only edits; edits already written to disk via Safe Tag Writing must NOT pin `user_edited_fields`.
        if txCols.contains("modified_files_on_disk") {
            whereClauses.append("tx.modified_files_on_disk = 0")
        }
        let whereSQL = whereClauses.isEmpty ? "" : "WHERE " + whereClauses.joined(separator: " AND ")
        let updatedColSQL = snapCols.contains("updated_track_json") ? "s.updated_track_json" : "NULL"

        let snapSQL = """
        SELECT s.track_id, s.previous_track_json, \(updatedColSQL)
        FROM tag_snapshots s
        INNER JOIN tag_transactions tx ON tx.id = s.transaction_id
        \(whereSQL)
        ORDER BY s.created_at ASC;
        """

        var snapStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, snapSQL, -1, &snapStmt, nil) == SQLITE_OK,
              let ss = snapStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ss) }

        var snapshotsByTrackID: [String: [(prevJSON: String, updatedJSON: String?)]] = [:]
        while sqlite3_step(ss) == SQLITE_ROW {
            let trackID = columnString(ss, 0)
            let prevJSON = columnString(ss, 1)
            let updatedJSON = columnOptionalString(ss, 2)
            guard !trackID.isEmpty, !prevJSON.isEmpty else { continue }
            snapshotsByTrackID[trackID, default: []].append((prevJSON, updatedJSON))
        }

        guard !snapshotsByTrackID.isEmpty else { return }

        let fetchSQL = "SELECT \(trackSelectColumnsSQL) FROM tracks t WHERE t.id = ? LIMIT 1;"
        var fetchStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, fetchSQL, -1, &fetchStmt, nil) == SQLITE_OK,
              let fs = fetchStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(fs) }

        let updSQL = "UPDATE tracks SET user_edited_fields = ? WHERE id = ?;"
        var updStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, updSQL, -1, &updStmt, nil) == SQLITE_OK,
              let us = updStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(us) }

        let decoder = JSONDecoder()
        for (trackID, entries) in snapshotsByTrackID {
            sqlite3_reset(fs)
            sqlite3_clear_bindings(fs)
            bindText(fs, 1, trackID)
            guard sqlite3_step(fs) == SQLITE_ROW else { continue }
            let currentTrack = readTrack(from: fs, hasOmittedBlobs: false)

            var editedFields = currentTrack.userEditedFields
            for entry in entries {
                guard let prevData = entry.prevJSON.data(using: .utf8),
                      let prevTrack = try? decoder.decodeStored(Track.self, from: prevData) else {
                    continue
                }
                let comparisonTarget: Track
                if let updatedJSON = entry.updatedJSON,
                   !updatedJSON.isEmpty,
                   let updData = updatedJSON.data(using: .utf8),
                   let decodedUpdated = try? decoder.decodeStored(Track.self, from: updData) {
                    comparisonTarget = decodedUpdated
                } else {
                    comparisonTarget = currentTrack
                }
                editedFields.formUnion(Track.diffEditableFields(from: prevTrack, to: comparisonTarget))
            }

            guard !editedFields.isEmpty else { continue }
            sqlite3_reset(us)
            sqlite3_clear_bindings(us)
            bindText(us, 1, encodeEditedFields(editedFields))
            bindText(us, 2, trackID)
            guard sqlite3_step(us) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }
    }

    /// Zero-loss v4 -> v5 migration for `saved_layouts` and `app_preferences` into the unified `WorkspaceLayout` schema.
    /// Safe to run idempotently on both pre-v5 databases and v5 databases seeded with legacy 1.0.x built-ins.
    private static func migrateSavedLayoutsToUnifiedV5(
        _ handle: OpaquePointer,
        isUpgradingFromPreV5: Bool
    ) throws {
        guard tableExists(handle, name: "saved_layouts") else { return }

        struct RawLayoutRow {
            let id: String
            let name: String
            let json: String
            let isBuiltIn: Bool
            let sortOrder: Int
            let builtInKind: String?
        }

        var rows: [RawLayoutRow] = []
        do {
            var stmt: OpaquePointer?
            let sql = "SELECT id, name, layout_json, is_built_in, sort_order, built_in_kind FROM saved_layouts;"
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            defer { sqlite3_finalize(s) }
            while sqlite3_step(s) == SQLITE_ROW {
                rows.append(RawLayoutRow(
                    id: columnString(s, 0),
                    name: columnString(s, 1),
                    json: columnString(s, 2),
                    isBuiltIn: columnInt(s, 3) != 0,
                    sortOrder: columnInt(s, 4),
                    builtInKind: columnOptionalString(s, 5)
                ))
            }
        }

        // Brand-new database: seedBuiltIns will insert the 4 canonical WorkspaceLayouts.
        guard !rows.isEmpty else { return }

        let validBuiltInKinds = Set(BuiltInLayoutKind.allCases.map(\.rawValue))
        let hasLegacyBuiltInRow = rows.contains { row in
            if row.isBuiltIn {
                guard let kind = row.builtInKind, validBuiltInKinds.contains(kind) else {
                    return true
                }
            }
            if row.isBuiltIn && (
                row.id.caseInsensitiveCompare(WorkspaceLayout.legacyClassicalCollectorID.uuidString) == .orderedSame ||
                row.id.caseInsensitiveCompare(WorkspaceLayout.legacyTagWorkbenchID.uuidString) == .orderedSame
            ) {
                return true
            }
            return false
        }

        guard isUpgradingFromPreV5 || hasLegacyBuiltInRow else { return }

        // Read existing app_preferences if present so we preserve active legacy layouts and reconcile presets.
        var existingPrefsData: Data?
        if tableExists(handle, name: "app_preferences") {
            var pStmt: OpaquePointer?
            if sqlite3_prepare_v2(handle, "SELECT value_json FROM app_preferences WHERE key = 'app_preferences' LIMIT 1;", -1, &pStmt, nil) == SQLITE_OK,
               let ps = pStmt {
                defer { sqlite3_finalize(ps) }
                if sqlite3_step(ps) == SQLITE_ROW {
                    existingPrefsData = columnString(ps, 0).data(using: .utf8)
                }
            }
        }

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        // The same careful reading as at every start: one value that can't be read must not cost all the others.
        let storedPrefs = existingPrefsData.flatMap { data in
            (try? JSONSerialization.jsonObject(with: data)) is [String: Any] ? decodePreferencesResiliently(from: data) : nil
        }
        let activeIDBeforeMigration = storedPrefs?.activeLayoutID

        var updStmt: OpaquePointer?
        let updSQL = """
        UPDATE saved_layouts
        SET name = ?, layout_json = ?, is_built_in = ?, sort_order = ?, built_in_kind = ?
        WHERE id = ?;
        """
        guard sqlite3_prepare_v2(handle, updSQL, -1, &updStmt, nil) == SQLITE_OK, let us = updStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(us) }

        var delStmt: OpaquePointer?
        let delSQL = "DELETE FROM saved_layouts WHERE id = ?;"
        guard sqlite3_prepare_v2(handle, delSQL, -1, &delStmt, nil) == SQLITE_OK, let ds = delStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ds) }

        var survivingNonNowPlayingIDs = Set<UUID>()
        var survivingByID: [UUID: WorkspaceLayout] = [:]

        func persistUpdatedRow(_ layout: WorkspaceLayout) throws {
            let json = String(data: try encoder.encode(layout), encoding: .utf8) ?? "{}"
            sqlite3_reset(us)
            sqlite3_clear_bindings(us)
            bindText(us, 1, layout.name)
            bindText(us, 2, json)
            sqlite3_bind_int(us, 3, layout.isBuiltIn ? 1 : 0)
            sqlite3_bind_int(us, 4, Int32(clamping: layout.sortOrder))
            bindOptionalText(us, 5, layout.builtInKind?.rawValue)
            bindText(us, 6, layout.id.uuidString)
            guard sqlite3_step(us) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }

        for row in rows {
            guard let data = row.json.data(using: .utf8),
                  var layout = try? decoder.decodeStored(WorkspaceLayout.self, from: data) else {
                continue
            }

            if layout.id == WorkspaceLayout.songsID {
                layout.builtInKind = .songs
                layout.name = "Songs"
                layout.sortOrder = BuiltInLayoutKind.songs.defaultSortOrder
                layout.presentationMode = .standard
                layout.showSidebar = true
                if layout.primaryDestination == .preserveCurrent {
                    layout.primaryDestination = .allTracks
                }
                try persistUpdatedRow(layout)
                survivingNonNowPlayingIDs.insert(layout.id)
                survivingByID[layout.id] = layout
            } else if layout.id == WorkspaceLayout.albumsID {
                layout.builtInKind = .albums
                layout.name = "Albums"
                layout.sortOrder = BuiltInLayoutKind.albums.defaultSortOrder
                layout.presentationMode = .gallery
                layout.primaryDestination = .albums
                layout.showSidebar = true
                // Upgrade unmodified legacy Album Gallery (which had showInspector == false) to default Queue right panel
                if layout.rightPanel == .none {
                    layout.rightPanel = .queue
                }
                try persistUpdatedRow(layout)
                survivingNonNowPlayingIDs.insert(layout.id)
                survivingByID[layout.id] = layout
            } else if layout.id == WorkspaceLayout.legacyClassicalCollectorID ||
                      layout.id == WorkspaceLayout.legacyTagWorkbenchID {
                if row.isBuiltIn {
                    let wasActive = (activeIDBeforeMigration == layout.id)
                    let wasModified = layout.isModifiedFromLegacyBuiltInDefault()
                    if wasActive || wasModified {
                        // Zero-loss conversion to user-owned layout (now renameable & deletable)
                        layout.builtInKind = nil
                        layout.sortOrder = max(100, row.sortOrder)
                        layout.presentationMode = .standard
                        layout.showSidebar = true
                        try persistUpdatedRow(layout)
                        survivingNonNowPlayingIDs.insert(layout.id)
                        survivingByID[layout.id] = layout
                    } else {
                        sqlite3_reset(ds)
                        sqlite3_clear_bindings(ds)
                        bindText(ds, 1, row.id)
                        guard sqlite3_step(ds) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(errorMessage(handle))
                        }
                    }
                } else {
                    layout.builtInKind = nil
                    layout.sortOrder = max(100, row.sortOrder)
                    layout.showSidebar = true
                    try persistUpdatedRow(layout)
                    survivingNonNowPlayingIDs.insert(layout.id)
                    survivingByID[layout.id] = layout
                }
            } else if layout.id == WorkspaceLayout.classicID {
                layout.builtInKind = .classic
                layout.name = "Classic"
                layout.sortOrder = BuiltInLayoutKind.classic.defaultSortOrder
                layout.presentationMode = .standard
                layout.showSidebar = true
                try persistUpdatedRow(layout)
                survivingNonNowPlayingIDs.insert(layout.id)
                survivingByID[layout.id] = layout
            } else if layout.id == WorkspaceLayout.nowPlayingID {
                layout.builtInKind = .nowPlaying
                layout.name = "Now Playing"
                layout.sortOrder = BuiltInLayoutKind.nowPlaying.defaultSortOrder
                layout.presentationMode = .nowPlaying
                layout.showSidebar = false
                try persistUpdatedRow(layout)
                survivingByID[layout.id] = layout
            } else {
                // User-created layout: preserve 100% of fields and upgrade JSON schema in place
                layout.builtInKind = nil
                layout.sortOrder = max(100, row.sortOrder)
                layout.showSidebar = (layout.presentationMode != .nowPlaying)
                try persistUpdatedRow(layout)
                if layout.presentationMode != .nowPlaying {
                    survivingNonNowPlayingIDs.insert(layout.id)
                }
                survivingByID[layout.id] = layout
            }
        }

        // Classic is new and Albums was rarely used under its old name, so both would come without the user's columns.
        let songList = isUpgradingFromPreV5 ? survivingByID[WorkspaceLayout.songsID] : nil
        if let songList, let albums = survivingByID[WorkspaceLayout.albumsID] {
            let next = albums.takingSongList(of: songList)
            if next != albums {
                try persistUpdatedRow(next)
                survivingByID[next.id] = next
            }
        }

        // Seed any missing canonical built-ins inside the same transaction
        var insStmt: OpaquePointer?
        let insSQL = """
        INSERT OR IGNORE INTO saved_layouts (id, name, layout_json, is_built_in, sort_order, built_in_kind)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, insSQL, -1, &insStmt, nil) == SQLITE_OK, let isStmt = insStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(isStmt) }

        for canonical in WorkspaceLayout.builtIns {
            let builtIn = canonical.builtInKind == .nowPlaying ? canonical : songList.map(canonical.takingSongList) ?? canonical
            let json = String(data: try encoder.encode(builtIn), encoding: .utf8) ?? "{}"
            sqlite3_reset(isStmt)
            sqlite3_clear_bindings(isStmt)
            bindText(isStmt, 1, builtIn.id.uuidString)
            bindText(isStmt, 2, builtIn.name)
            bindText(isStmt, 3, json)
            sqlite3_bind_int(isStmt, 4, 1)
            sqlite3_bind_int(isStmt, 5, Int32(clamping: builtIn.sortOrder))
            bindOptionalText(isStmt, 6, builtIn.builtInKind?.rawValue)
            guard sqlite3_step(isStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            if builtIn.builtInKind != .nowPlaying {
                survivingNonNowPlayingIDs.insert(builtIn.id)
            }
            if survivingByID[builtIn.id] == nil {
                survivingByID[builtIn.id] = builtIn
            }
        }

        // Reconcile AppPreferences activeLayoutID & activeLayoutPreset
        if var prefs = storedPrefs {
            var prefsChanged = false
            if prefs.activeLayoutPreset == .focus || prefs.activeLayoutID == WorkspaceLayout.nowPlayingID {
                // Never reopen trapped on an empty Now Playing screen when upgrading from Build 4
                let targetID = (prefs.activeLayoutID != WorkspaceLayout.nowPlayingID && survivingNonNowPlayingIDs.contains(prefs.activeLayoutID))
                    ? prefs.activeLayoutID
                    : WorkspaceLayout.songsID
                prefs.activeLayoutID = targetID
                if let resolved = survivingByID[targetID], let kind = resolved.builtInKind {
                    prefs.activeLayoutPreset = kind.legacyPreset
                } else {
                    prefs.activeLayoutPreset = .browser
                }
                prefsChanged = true
            } else if prefs.activeLayoutPreset == .gallery && prefs.activeLayoutID == WorkspaceLayout.songsID {
                prefs.activeLayoutID = WorkspaceLayout.albumsID
                prefsChanged = true
            } else if prefs.activeLayoutPreset == .classic && prefs.activeLayoutID == WorkspaceLayout.songsID {
                prefs.activeLayoutID = WorkspaceLayout.classicID
                prefsChanged = true
            } else if !survivingNonNowPlayingIDs.contains(prefs.activeLayoutID) {
                prefs.activeLayoutID = WorkspaceLayout.songsID
                prefs.activeLayoutPreset = .browser
                prefsChanged = true
            }

            if prefsChanged || isUpgradingFromPreV5 {
                let encodedPrefs = String(data: try encoder.encode(prefs), encoding: .utf8) ?? "{}"
                var savePrefsStmt: OpaquePointer?
                let savePrefsSQL = """
                INSERT INTO app_preferences (key, value_json, updated_at)
                VALUES ('app_preferences', ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    value_json = excluded.value_json,
                    updated_at = excluded.updated_at;
                """
                guard sqlite3_prepare_v2(handle, savePrefsSQL, -1, &savePrefsStmt, nil) == SQLITE_OK,
                      let sp = savePrefsStmt else {
                    throw SonoKeepError.databaseError(errorMessage(handle))
                }
                defer { sqlite3_finalize(sp) }
                bindText(sp, 1, encodedPrefs)
                sqlite3_bind_double(sp, 2, Date().timeIntervalSince1970)
                guard sqlite3_step(sp) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(errorMessage(handle))
                }
            }
        }
    }

    /// Canonical FTS5 schema. Columns are appended (never reordered) so `INSERT` column lists stay explicit.
    internal static let tracksFTSCreateSQL = """
    CREATE VIRTUAL TABLE tracks_fts USING fts5(
        track_id UNINDEXED,
        title,
        artists,
        album,
        album_artists,
        genres,
        composers,
        work,
        movement,
        conductors,
        performers,
        comment,
        record_label,
        moods,
        styles,
        file_path,
        custom_values,
        orchestra,
        grouping,
        tokenize='unicode61 remove_diacritics 2',
        prefix='2 3'
    );
    """

    /// Shared FTS5 `INSERT` used by upserts, migrations and full rebuilds.
    internal static let tracksFTSInsertSQL = """
    INSERT INTO tracks_fts (
        rowid, track_id, title, artists, album, album_artists, genres, composers,
        work, movement, conductors, performers, comment, record_label, moods, styles,
        file_path, custom_values, orchestra, grouping
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    """

    private static func runFTSMigrations(_ handle: OpaquePointer) throws {
        var checkStmt: OpaquePointer?
        let checkSQL = "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'tracks_fts';"
        guard sqlite3_prepare_v2(handle, checkSQL, -1, &checkStmt, nil) == SQLITE_OK, let prepared = checkStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        var existingSQL: String?
        if sqlite3_step(prepared) == SQLITE_ROW {
            existingSQL = columnOptionalString(prepared, 0)
        }
        sqlite3_finalize(prepared)

        guard let sql = existingSQL else { return }
        let normalized = sql.lowercased()
        let hasPrefixIndex = normalized.contains("prefix='2 3'") ||
            normalized.contains("prefix=\"2 3\"") ||
            sql.range(of: #"prefix\s*=\s*['"]2\s+3['"]"#, options: [.regularExpression, .caseInsensitive]) != nil
        let hasOrchestraAndGrouping = sql.range(of: #"\borchestra\b"#, options: [.regularExpression, .caseInsensitive]) != nil &&
            sql.range(of: #"\bgrouping\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if hasPrefixIndex && hasOrchestraAndGrouping {
            return
        }

        try executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            try recreateAndRepopulateFTS(handle)
            try executeRaw(handle, sql: """
            INSERT INTO tracks_fts(tracks_fts) VALUES('optimize');
            ANALYZE;
            COMMIT;
            """)
        } catch {
            try? executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    /// Drops `tracks_fts`, recreates it with the canonical schema, and repopulates every row from `tracks`
    /// using the CURRENT `tracks.rowid` values. Must be called inside an open transaction.
    internal static func recreateAndRepopulateFTS(_ handle: OpaquePointer) throws {
        try executeRaw(handle, sql: "DROP TABLE IF EXISTS tracks_fts;")
        try executeRaw(handle, sql: tracksFTSCreateSQL)

        var selStmt: OpaquePointer?
        let selSQL = """
        SELECT rowid, id, title, artist_display, album, album_artists_json,
               genre_display, composer_display, work, movement, conductors_json,
               performers_json, comment, record_label, moods_json, styles_json,
               file_path, custom_fields_json, orchestra, grouping
        FROM tracks;
        """
        guard sqlite3_prepare_v2(handle, selSQL, -1, &selStmt, nil) == SQLITE_OK,
              let sel = selStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(sel) }

        var insStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, tracksFTSInsertSQL, -1, &insStmt, nil) == SQLITE_OK,
              let ins = insStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ins) }

        while true {
            let rc = sqlite3_step(sel)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw SonoKeepError.databaseError("FTS5 rebuild scan failed: \(errorMessage(handle))")
            }
            let rowID = columnInt64(sel, 0)
            let idStr = columnString(sel, 1)
            let rawTitle = columnString(sel, 2)
            let artistDisplay = columnString(sel, 3)
            let album = columnString(sel, 4)
            let albumArtists = decodeStringArray(columnString(sel, 5)).joined(separator: "; ")
            let genreDisplay = columnString(sel, 6)
            let composerDisplay = columnString(sel, 7)
            let work = columnOptionalString(sel, 8) ?? ""
            let movement = columnOptionalString(sel, 9) ?? ""
            let conductors = decodeStringArray(columnString(sel, 10)).joined(separator: "; ")
            let performers = decodeStringArray(columnString(sel, 11)).joined(separator: "; ")
            let comment = columnOptionalString(sel, 12) ?? ""
            let recordLabel = columnOptionalString(sel, 13) ?? ""
            let moods = decodeStringArray(columnString(sel, 14)).joined(separator: "; ")
            let styles = decodeStringArray(columnString(sel, 15)).joined(separator: "; ")
            let filePath = columnString(sel, 16)
            let customFields = decodeCustomFields(columnString(sel, 17))
            let orchestra = columnOptionalString(sel, 18) ?? ""
            let grouping = columnOptionalString(sel, 19) ?? ""

            let titleForFTS = rawTitle.isEmpty
                ? URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
                : rawTitle

            let customValuesJoined: String
            if customFields.isEmpty {
                customValuesJoined = ""
            } else {
                var parts: [String] = []
                for (_, vals) in customFields {
                    parts.append(contentsOf: vals)
                }
                customValuesJoined = parts.joined(separator: " ")
            }

            sqlite3_reset(ins)
            sqlite3_clear_bindings(ins)
            sqlite3_bind_int64(ins, 1, rowID)
            bindText(ins, 2, idStr)
            bindText(ins, 3, titleForFTS)
            bindText(ins, 4, artistDisplay)
            bindText(ins, 5, album)
            bindText(ins, 6, albumArtists)
            bindText(ins, 7, genreDisplay)
            bindText(ins, 8, composerDisplay)
            bindText(ins, 9, work)
            bindText(ins, 10, movement)
            bindText(ins, 11, conductors)
            bindText(ins, 12, performers)
            bindText(ins, 13, comment)
            bindText(ins, 14, recordLabel)
            bindText(ins, 15, moods)
            bindText(ins, 16, styles)
            bindText(ins, 17, filePath)
            bindText(ins, 18, customValuesJoined)
            bindText(ins, 19, orchestra)
            bindText(ins, 20, grouping)

            guard sqlite3_step(ins) == SQLITE_DONE else {
                throw SonoKeepError.databaseError("FTS5 repopulate failed: \(errorMessage(handle))")
            }
        }
    }

    private static func seedBuiltIns(_ handle: OpaquePointer) throws {
        var vtStmt: OpaquePointer?
        let vtSQL = """
        INSERT OR IGNORE INTO virtual_tags (id, key, display_name, expression, is_built_in, description)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, vtSQL, -1, &vtStmt, nil) == SQLITE_OK, let vt = vtStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(vt) }

        for tag in VirtualTagDefinition.builtIns {
            sqlite3_reset(vt)
            sqlite3_clear_bindings(vt)
            bindText(vt, 1, tag.id.uuidString)
            bindText(vt, 2, tag.key)
            bindText(vt, 3, tag.displayName)
            bindText(vt, 4, tag.expression)
            sqlite3_bind_int(vt, 5, tag.isBuiltIn ? 1 : 0)
            bindText(vt, 6, tag.description)
            guard sqlite3_step(vt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }

        // Migrate legacy built-in classical_work_key separator to middle dot if unmodified
        if let classicalTag = VirtualTagDefinition.builtIns.first(where: { $0.key == "classical_work_key" }) {
            var updStmt: OpaquePointer?
            let updSQL = "UPDATE virtual_tags SET expression = ? WHERE id = ? AND is_built_in = 1 AND expression LIKE '% \u{2014} %';"
            if sqlite3_prepare_v2(handle, updSQL, -1, &updStmt, nil) == SQLITE_OK, let upd = updStmt {
                defer { sqlite3_finalize(upd) }
                bindText(upd, 1, classicalTag.expression)
                bindText(upd, 2, classicalTag.id.uuidString)
                _ = sqlite3_step(upd)
            }
        }

        var layoutStmt: OpaquePointer?
        let layoutSQL = """
        INSERT OR IGNORE INTO saved_layouts (id, name, layout_json, is_built_in, sort_order, built_in_kind)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, layoutSQL, -1, &layoutStmt, nil) == SQLITE_OK, let ls = layoutStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ls) }

        let encoder = JSONEncoder()
        for layout in WorkspaceLayout.builtIns {
            sqlite3_reset(ls)
            sqlite3_clear_bindings(ls)
            let json = String(data: try encoder.encode(layout), encoding: .utf8) ?? "{}"
            bindText(ls, 1, layout.id.uuidString)
            bindText(ls, 2, layout.name)
            bindText(ls, 3, json)
            sqlite3_bind_int(ls, 4, layout.isBuiltIn ? 1 : 0)
            sqlite3_bind_int(ls, 5, Int32(clamping: layout.sortOrder))
            bindOptionalText(ls, 6, layout.builtInKind?.rawValue)
            guard sqlite3_step(ls) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }

        try seedTagActionGroupsIfEmpty(handle)
    }

    internal static func seedTagActionGroupsIfEmpty(_ handle: OpaquePointer) throws {
        var countStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM tag_action_groups;", -1, &countStmt, nil) == SQLITE_OK,
              let cs = countStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(cs) }
        var existingCount = 0
        if sqlite3_step(cs) == SQLITE_ROW {
            existingCount = columnInt(cs, 0)
        }
        guard existingCount == 0 else { return }

        var tagStmt: OpaquePointer?
        let tagSQL = """
        INSERT OR IGNORE INTO tag_action_groups (id, name, payload_json)
        VALUES (?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, tagSQL, -1, &tagStmt, nil) == SQLITE_OK, let ts = tagStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ts) }

        let encoder = JSONEncoder()
        for group in TagActionGroup.builtIns {
            sqlite3_reset(ts)
            sqlite3_clear_bindings(ts)
            let json = String(data: try encoder.encode(group), encoding: .utf8) ?? "{}"
            bindText(ts, 1, group.id.uuidString)
            bindText(ts, 2, group.name)
            bindText(ts, 3, json)
            guard sqlite3_step(ts) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }
    }

    // MARK: - Internal SQLite Helpers

    internal func requireHandle() throws -> OpaquePointer {
        guard let handle = handleLock.withLock({ $0.handle }) else {
            throw SonoKeepError.databaseError("Database connection is closed")
        }
        return handle.pointer
    }

    internal static func errorMessage(_ handle: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(handle))
    }

    internal func errorMessage() -> String {
        guard let handle = handleLock.withLock({ $0.handle }) else { return "Database closed" }
        return Self.errorMessage(handle.pointer)
    }

    internal static func executeRaw(_ handle: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? errorMessage(handle)
            if let errMsg { sqlite3_free(errMsg) }
            throw SonoKeepError.databaseError(message)
        }
    }

    internal func execute(_ sql: String) throws {
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: sql)
    }

    internal nonisolated static func prepare(_ handle: OpaquePointer, sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw SonoKeepError.databaseError("SQLite prepare failed: \(Self.errorMessage(handle)) [SQL: \(sql)]")
        }
        return prepared
    }

    internal func prepare(_ sql: String) throws -> OpaquePointer {
        try Self.prepare(try requireHandle(), sql: sql)
    }

    /// Inside another transaction this can be undone alone, which copies every page it changes. `joins` spares that when
    /// a failure undoes the outer one anyway.
    internal func withTransaction<T>(joins: Bool = false, _ body: () throws -> T) throws -> T {
        if joins, transactionDepth > 0 { return try body() }
        let handle = try requireHandle()
        if transactionDepth == 0 {
            defer { transactionDepth = 0 }
            do {
                return try Self.inTransaction(handle, mayRepeat: !isMalformed) {
                    transactionDepth = 1
                    return try body()
                }
            } catch {
                // It was not the order of names. Each try takes seconds in a large library, so there is no other one.
                if Self.saysMalformed(error) { isMalformed = true }
                throw error
            }
        } else {
            let savepoint = "sk_sp_\(transactionDepth)"
            try Self.executeRaw(handle, sql: "SAVEPOINT \(savepoint);")
            transactionDepth += 1
            do {
                let result = try body()
                try Self.executeRaw(handle, sql: "RELEASE SAVEPOINT \(savepoint);")
                transactionDepth -= 1
                return result
            } catch {
                try? Self.executeRaw(handle, sql: "ROLLBACK TO SAVEPOINT \(savepoint);")
                try? Self.executeRaw(handle, sql: "RELEASE SAVEPOINT \(savepoint);")
                transactionDepth -= 1
                throw error
            }
        }
    }

    // MARK: - Statement Bind & Column Helpers

    internal static func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    internal static func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalDate(_ stmt: OpaquePointer, _ index: Int32, _ value: Date?) {
        if let value {
            sqlite3_bind_double(stmt, index, value.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ data: Data?) {
        guard let data, !data.isEmpty else {
            sqlite3_bind_null(stmt, index)
            return
        }
        _ = data.withUnsafeBytes { rawBuf in
            sqlite3_bind_blob(stmt, index, rawBuf.baseAddress, Int32(data.count), SQLITE_TRANSIENT_DESTRUCTOR)
        }
    }

    internal static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    internal static func columnOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    /// Same answer as `UUID(uuidString:)` for the text of a column.
    internal static func columnUUID(_ stmt: OpaquePointer, _ index: Int32) -> UUID? {
        guard let text = sqlite3_column_text(stmt, index) else { return nil }
        return plainUUID(text) ?? UUID(uuidString: String(cString: text))
    }

    /// Reads an identifier in the usual form. Nil means that Foundation has to look at the text.
    internal static func plainUUID(_ text: UnsafePointer<UInt8>) -> UUID? {
        var high: UInt64 = 0, low: UInt64 = 0
        for index in 0..<36 {
            let byte = text[index]
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == UInt8(ascii: "-") else { return nil }
                continue
            }
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            default: return nil
            }
            high = high << 4 | low >> 60
            low = low << 4 | UInt64(digit)
        }
        guard text[36] == 0 else { return nil }
        var bytes = (high.bigEndian, low.bigEndian)
        return withUnsafeBytes(of: &bytes) { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    internal static func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    internal static func columnInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    internal static func columnOptionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    internal static func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    internal static func columnOptionalDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    internal static func columnBool(_ stmt: OpaquePointer, _ index: Int32) -> Bool {
        sqlite3_column_int(stmt, index) != 0
    }

    internal static func columnDate(_ stmt: OpaquePointer, _ index: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    internal static func columnOptionalDate(_ stmt: OpaquePointer, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    internal static func columnData(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    // MARK: - Fast Compact Codecs for High-Scale Track Inserts/Reads

    internal static func encodeEditedFields(_ fields: Set<String>) -> String {
        guard !fields.isEmpty else { return "" }
        return fields.sorted().joined(separator: ",")
    }

    internal static func decodeEditedFields(_ raw: String) -> Set<String> {
        guard !raw.isEmpty else { return [] }
        var out: Set<String> = []
        for part in raw.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                out.insert(trimmed)
            }
        }
        return out
    }

    internal static func encodeStringArray(_ array: [String]) -> String {
        guard !array.isEmpty else { return "[]" }
        var out = "["
        for (idx, item) in array.enumerated() {
            if idx > 0 { out.append(",") }
            appendJSONEscapedString(item, to: &out)
        }
        out.append("]")
        return out
    }

    internal static func decodeStringArray(_ json: String) -> [String] {
        var json = json
        return json.withUTF8(decodeStringArray)
    }

    /// The list in a column, read without making a text of the whole column first.
    internal static func columnStringArray(_ stmt: OpaquePointer, _ index: Int32) -> [String] {
        guard let text = sqlite3_column_text(stmt, index) else { return [] }
        return decodeStringArray(UnsafeBufferPointer(start: text, count: strlen(UnsafeRawPointer(text).assumingMemoryBound(to: CChar.self))))
    }

    private static func decodeStringArray(_ bytes: UnsafeBufferPointer<UInt8>) -> [String] {
        var i = 0
        let n = bytes.count
        if n == 0 || n == 2 && bytes[0] == 0x5B && bytes[1] == 0x5D { return [] }
        /// Only for rare signs and damaged text.
        func fallback() -> [String] { fallbackDecodeStringArray(String(decoding: bytes, as: UTF8.self)) }
        while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
        guard i < n && bytes[i] == 0x5B else { // '['
            return fallback()
        }
        i += 1
        var result: [String] = []
        var buffer: [UInt8] = []
        while i < n {
            while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
            guard i < n else { return fallback() }
            if bytes[i] == 0x5D { // ']'
                return result
            }
            guard bytes[i] == 0x22 else { // '"'
                return fallback()
            }
            i += 1
            let start = i
            var hasEscape = false
            while i < n {
                let b = bytes[i]
                if b == 0x22 { // '"'
                    break
                } else if b == 0x5C { // '\'
                    hasEscape = true
                    i += 1
                    guard i < n else { return fallback() }
                    if bytes[i] == 0x75 { // '\u' -> delegate to JSONSerialization for full surrogate support
                        return fallback()
                    }
                    i += 1
                } else {
                    i += 1
                }
            }
            guard i < n && bytes[i] == 0x22 else { return fallback() }
            if !hasEscape {
                result.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self))
            } else {
                buffer.removeAll(keepingCapacity: true)
                var j = start
                while j < i {
                    let b = bytes[j]
                    if b == 0x5C, j + 1 < i {
                        j += 1
                        switch bytes[j] {
                        case 0x22: buffer.append(0x22) // \"
                        case 0x5C: buffer.append(0x5C) // \\
                        case 0x2F: buffer.append(0x2F) // \/
                        case 0x62: buffer.append(0x08) // \b
                        case 0x66: buffer.append(0x0C) // \f
                        case 0x6E: buffer.append(0x0A) // \n
                        case 0x72: buffer.append(0x0D) // \r
                        case 0x74: buffer.append(0x09) // \t
                        default: return fallback()
                        }
                    } else {
                        buffer.append(b)
                    }
                    j += 1
                }
                result.append(String(decoding: buffer, as: UTF8.self))
            }
            i += 1 // consume closing '"'
            while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
            guard i < n else { return fallback() }
            if bytes[i] == 0x2C { // ','
                i += 1
            } else if bytes[i] == 0x5D { // ']'
                return result
            } else {
                return fallback()
            }
        }
        return fallback()
    }

    private static func fallbackDecodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return decoded
    }

    internal static func encodeCustomFields(_ dict: [String: [String]]) -> String {
        guard !dict.isEmpty else { return "{}" }
        var out = "{"
        var first = true
        for (key, vals) in dict {
            if !first { out.append(",") }
            first = false
            appendJSONEscapedString(key, to: &out)
            out.append(":")
            out.append(encodeStringArray(vals))
        }
        out.append("}")
        return out
    }

    internal static func decodeCustomFields(_ json: String) -> [String: [String]] {
        if json.isEmpty || json == "{}" { return [:] }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: [String]] else {
            return [:]
        }
        return decoded
    }

    public static func encodeWaveform(_ peaks: [Float]) -> Data? {
        guard !peaks.isEmpty else { return nil }
        var data = Data(capacity: peaks.count * MemoryLayout<UInt32>.size)
        for peak in peaks {
            var bits = peak.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func decodeWaveform(_ data: Data?) -> [Float] {
        guard let data, data.count >= 4 else { return [] }
        let count = data.count / 4
        var result: [Float] = []
        result.reserveCapacity(count)
        data.withUnsafeBytes { rawBuf in
            for i in 0..<count {
                let offset = i * 4
                let b0 = UInt32(rawBuf[offset])
                let b1 = UInt32(rawBuf[offset + 1]) << 8
                let b2 = UInt32(rawBuf[offset + 2]) << 16
                let b3 = UInt32(rawBuf[offset + 3]) << 24
                result.append(Float(bitPattern: b0 | b1 | b2 | b3))
            }
        }
        return result
    }

    private static func appendJSONEscapedString(_ str: String, to out: inout String) {
        out.append("\"")
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00...0x1F:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}
