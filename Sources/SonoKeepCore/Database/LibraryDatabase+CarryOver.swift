import Foundation
import SQLite3

/// The last way to open a library: all rows of the user go into a new file.
extension LibraryDatabase {
    /// No other way to read the same file helps against these. A new file would need the room or the rights too.
    internal static func concernsWholeFile(_ error: Error) -> Bool {
        guard case SonoKeepError.databaseError(let message) = error, message != madeByNewerVersion else { return true }
        return [
            SQLITE_FULL, SQLITE_IOERR, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_READONLY, SQLITE_CANTOPEN, SQLITE_NOMEM, SQLITE_NOTADB,
            SQLITE_PROTOCOL, SQLITE_PERM, SQLITE_AUTH,
        ].contains { message.contains(String(cString: sqlite3_errstr($0))) }
    }

    /// Takes the place of a library that does not open although each of its rows can be read, for example because an index is
    /// damaged. The songs, playlists, plays and notes come along as they are. What the library can make from the songs is made
    /// anew. The old file stays beside it. False, and nothing changed, when a row can't be read or the new file does not open.
    /// `began` is when opening it began.
    internal static func carryOver(_ library: URL, began: Date) -> Bool {
        carryingOver.lock()
        defer { carryingOver.unlock() }
        let folder = library.deletingLastPathComponent(), copy = preMigrationBackupURL(for: library, targetVersion: currentSchemaVersion)
        // Named like the unfinished copy of an update, so the next start clears them away if the app ends here.
        let fresh = folder.appendingPathComponent(".\(copy.lastPathComponent).tmp-\(UUID().uuidString)")
        let old = folder.appendingPathComponent(".\(copy.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { for file in [fresh, old] { deleteUnfinishedCopy(file) } }
        func attribute<T>(_ key: FileAttributeKey, of file: URL) -> T? {
            (try? FileManager.default.attributesOfItem(atPath: file.path))?[key] as? T
        }
        let number: NSNumber? = attribute(.systemFileNumber, of: library)
        do {
            guard let version = try fillNewLibrary(fresh, from: library) else { return false }
            // Somebody else has put a new file here meanwhile, and may be using it.
            guard number == attribute(.systemFileNumber, of: library) else { return true }
            // The old file with everything it had stays, and so does each one kept before. The update may have copied it just now.
            let copied: Date? = attribute(.modificationDate, of: copy)
            if copied.map({ $0 < began.addingTimeInterval(-2) }) ?? true || version >= currentSchemaVersion {
                var target = copy, count = 1
                while version >= currentSchemaVersion && count == 1 || FileManager.default.fileExists(atPath: target.path) {
                    let name = library.deletingPathExtension().lastPathComponent
                    target = folder.appendingPathComponent("\(name).before-repair\(count == 1 ? "" : "-\(count)").sqlite")
                    count += 1
                }
                try FileManager.default.copyItem(at: library, to: old)
                try putInPlace(old, at: target)
            }
            try putInPlace(fresh, at: library)
            return true
        } catch {
            logOpening(error, without: "a new file")
            return false
        }
    }

    /// Two at once would each replace the file of the other.
    private static let carryingOver = NSLock()

    /// The version of the old library, or nil when the new file can't take its place.
    private static func fillNewLibrary(_ fresh: URL, from library: URL) throws -> Int? {
        var opened: OpaquePointer?
        guard sqlite3_open_v2(fresh.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle = opened else {
            if let opened { sqlite3_close_v2(opened) }
            return nil
        }
        defer { sqlite3_close_v2(handle) }
        try registerMacLocalizedCollation(on: handle)
        try createSchemaAndSeed(handle, databaseURL: nil)

        let old = "'" + library.path.replacingOccurrences(of: "'", with: "''") + "'"
        try executeRaw(handle, sql: "PRAGMA busy_timeout = 5000; PRAGMA foreign_keys = OFF; ATTACH DATABASE \(old) AS old;")
        // This writes the log beside the file into it and works only when nobody else has the library open. Another connection
        // would go on in the old file, and take the log of the new one away when it closes.
        var mode: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA old.journal_mode = DELETE;", -1, &mode, nil) == SQLITE_OK, let mode else { return nil }
        let isAlone = sqlite3_step(mode) == SQLITE_ROW && columnString(mode, 0) == "delete"
        sqlite3_finalize(mode)
        guard isAlone else { return nil }

        var tables: [(name: String, sql: String)] = []
        var list: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT name, sql FROM old.sqlite_master WHERE type = 'table';", -1, &list, nil) == SQLITE_OK,
              let list else { return nil }
        var result = sqlite3_step(list)
        while result == SQLITE_ROW {
            tables.append((columnString(list, 0), columnString(list, 1)))
            result = sqlite3_step(list)
        }
        sqlite3_finalize(list)
        guard result == SQLITE_DONE, tables.contains(where: { $0.name == "tracks" }) else { return nil }

        try executeRaw(handle, sql: "BEGIN EXCLUSIVE;")
        for name in loadSchemaCatalog(handle).indexes where nameIndexes.contains(" \(name) ") {
            try executeRaw(handle, sql: "DROP INDEX main.\(name);")
        }
        var leftOut = 0
        for table in tables where isOwnTable(table.name) {
            if !loadSchemaCatalog(handle).hasTable(table.name) { try executeRaw(handle, sql: table.sql) }
            guard let refused = try copyRows(of: table.name, handle) else { return nil }
            leftOut += refused
        }
        try? executeRaw(handle, sql: """
        DELETE FROM main.sqlite_sequence WHERE name IN (SELECT name FROM old.sqlite_sequence);
        INSERT INTO main.sqlite_sequence SELECT name, seq FROM old.sqlite_sequence;
        """)
        try executeRaw(handle, sql: """
        DELETE FROM main.library_stats_totals;
        DELETE FROM main.app_preferences WHERE key = 'wave_m_credit_index_cursor';
        """)
        let version = storedSchemaVersion(handle) ?? 0
        guard version <= currentSchemaVersion else { return nil }
        try recreateAndRepopulateFTS(handle)
        try executeRaw(handle, sql: "COMMIT; DETACH DATABASE old; PRAGMA foreign_keys = ON;")
        // The rows are those of the old version now, so the rest of the update follows.
        try createSchemaAndSeed(handle, databaseURL: nil)
        if leftOut > 0 {
            logOpening(SonoKeepError.databaseError("\(leftOut) rows are only in the old file"), without: "rows that fit no table")
        }
        return version
    }

    /// Everything but what is made from the songs, like the search and the totals.
    internal static func isOwnTable(_ name: String) -> Bool {
        !["tracks_fts", "tracks_lyrics_fts", "library_stats", "credit_", "sqlite_"].contains { name.hasPrefix($0) }
    }

    /// How many rows the new table refused, or nil when the old one can't be read to its end.
    private static func copyRows(of table: String, _ handle: OpaquePointer) throws -> Int? {
        func columns(_ schema: String) -> [String] {
            var info: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA \(schema).table_info(\"\(table)\");", -1, &info, nil) == SQLITE_OK, let info else { return [] }
            defer { sqlite3_finalize(info) }
            var names: [String] = []
            while sqlite3_step(info) == SQLITE_ROW { names.append(columnString(info, 1)) }
            return names
        }
        func prepared(_ sql: String) -> OpaquePointer? {
            var stmt: OpaquePointer?
            return sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK ? stmt : nil
        }
        let known = Set(columns("main").map { $0.lowercased() })
        let names = columns("old").filter { known.contains($0.lowercased()) }.map { "\"\($0)\"" }
        let numbered = ["rowid"] + names
        // A table without row numbers does not know the word.
        guard !names.isEmpty, let (read, all) = prepared("SELECT \(numbered.joined(separator: ", ")) FROM old.\"\(table)\" NOT INDEXED;").map({ ($0, numbered) })
            ?? prepared("SELECT \(names.joined(separator: ", ")) FROM old.\"\(table)\" NOT INDEXED;").map({ ($0, names) }) else { return nil }
        defer { sqlite3_finalize(read) }
        // The built-in layouts and tags of the new file give way to those of the user.
        try executeRaw(handle, sql: "DELETE FROM main.\"\(table)\";")
        let places = Array(repeating: "?", count: all.count).joined(separator: ", ")
        guard let write = prepared("INSERT INTO main.\"\(table)\" (\(all.joined(separator: ", "))) VALUES (\(places));") else { return nil }
        defer { sqlite3_finalize(write) }
        var refused = 0
        while true {
            switch sqlite3_step(read) {
            case SQLITE_ROW:
                sqlite3_reset(write)
                for index in 0..<Int32(all.count) { sqlite3_bind_value(write, index + 1, sqlite3_column_value(read, index)) }
                let result = sqlite3_step(write)
                guard result != SQLITE_DONE else { continue }
                guard result == SQLITE_CONSTRAINT else { throw SonoKeepError.databaseError(errorMessage(handle)) }
                refused += 1
            case SQLITE_DONE: return refused
            default: return nil
            }
        }
    }
}
