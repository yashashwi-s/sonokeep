import Foundation
import SQLite3
import SonoKeepCore

public struct SwinsianImportResult: Codable, Sendable, Hashable {
    public var tracks: [Track]
    public var manualPlaylists: [ManualPlaylist]
    public var warnings: [String]

    public init(
        tracks: [Track] = [],
        manualPlaylists: [ManualPlaylist] = [],
        warnings: [String] = []
    ) {
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.warnings = warnings
    }
}

public enum SwinsianImporter {

    /// Default macOS location of Swinsian 3's SQLite library database.
    public static var defaultLibraryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Swinsian", isDirectory: true)
            .appendingPathComponent("Library.sqlite")
    }

    /// Reads tracks (paths, ratings 0...5 -> 0...100, play counts, loved/favorites, date added, metadata)
    /// and playlists + playlist tracks from a Swinsian 3 `Library.sqlite` database in strict read-only mode.
    public static func importLibrary(
        from sqliteURL: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> SwinsianImportResult {
        guard FileManager.default.fileExists(atPath: sqliteURL.path) else {
            throw SonoKeepError.fileNotFound(sqliteURL.path)
        }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(sqliteURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openRC == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(openRC)"
            if let db { sqlite3_close(db) }
            throw SonoKeepError.tagParseFailure("Unable to open Swinsian Library.sqlite read-only: \(msg)")
        }
        defer { sqlite3_close(db) }

        let tables = fetchTableNames(db: db)
        guard let trackTable = findTable(named: ["track", "tracks"], in: tables) else {
            throw SonoKeepError.tagParseFailure("Swinsian Library.sqlite does not contain a 'track' table")
        }

        let trackCols = fetchColumnNames(db: db, table: trackTable)
        let idCol = firstColumn(["track_id", "id", "rowid"], in: trackCols) ?? "rowid"
        let pathCol = firstColumn(["path", "filepath", "location"], in: trackCols)
        guard let pathCol else {
            throw SonoKeepError.tagParseFailure("Swinsian '\(trackTable)' table is missing a path column")
        }

        let titleCol = firstColumn(["title", "name"], in: trackCols)
        let artistCol = firstColumn(["artist"], in: trackCols)
        let albumCol = firstColumn(["album"], in: trackCols)
        let albumArtistCol = firstColumn(["albumartist", "album_artist"], in: trackCols)
        let genreCol = firstColumn(["genre"], in: trackCols)
        let composerCol = firstColumn(["composer"], in: trackCols)
        let groupingCol = firstColumn(["grouping"], in: trackCols)
        let commentCol = firstColumn(["comment", "comments"], in: trackCols)
        let yearCol = firstColumn(["year"], in: trackCols)
        let trackNumCol = firstColumn(["tracknumber", "track_number"], in: trackCols)
        let discNumCol = firstColumn(["discnumber", "disc_number"], in: trackCols)
        let durationCol = firstColumn(["length", "duration"], in: trackCols)
        let bitrateCol = firstColumn(["bitrate"], in: trackCols)
        let sampleRateCol = firstColumn(["samplerate", "sample_rate"], in: trackCols)
        let bitDepthCol = firstColumn(["bitdepth", "bit_depth"], in: trackCols)
        let fileSizeCol = firstColumn(["filesize", "file_size"], in: trackCols)
        let bpmCol = firstColumn(["bpm"], in: trackCols)
        let ratingCol = firstColumn(["rating"], in: trackCols)
        let playCountCol = firstColumn(["playcount", "play_count"], in: trackCols)
        let skipCountCol = firstColumn(["skipcount", "skip_count"], in: trackCols)
        let favoriteCol = firstColumn(["favorite", "loved", "is_favorite", "is_loved"], in: trackCols)
        let dateAddedCol = firstColumn(["dateadded", "date_added"], in: trackCols)
        let lastPlayedCol = firstColumn(["lastplayed", "last_played"], in: trackCols)

        let selectCols: [String] = [
            idCol,
            pathCol,
            titleCol ?? "NULL",
            artistCol ?? "NULL",
            albumCol ?? "NULL",
            albumArtistCol ?? "NULL",
            genreCol ?? "NULL",
            composerCol ?? "NULL",
            groupingCol ?? "NULL",
            commentCol ?? "NULL",
            yearCol ?? "NULL",
            trackNumCol ?? "NULL",
            discNumCol ?? "NULL",
            durationCol ?? "NULL",
            bitrateCol ?? "NULL",
            sampleRateCol ?? "NULL",
            bitDepthCol ?? "NULL",
            fileSizeCol ?? "NULL",
            bpmCol ?? "NULL",
            ratingCol ?? "NULL",
            playCountCol ?? "NULL",
            skipCountCol ?? "NULL",
            favoriteCol ?? "NULL",
            dateAddedCol ?? "NULL",
            lastPlayedCol ?? "NULL"
        ]

        var result = SwinsianImportResult()
        var trackIDMap: [Int64: UUID] = [:]

        let trackSQL = "SELECT \(selectCols.joined(separator: ", ")) FROM \(trackTable) ORDER BY \(idCol) ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, trackSQL, -1, &stmt, nil) == SQLITE_OK, let trackStmt = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw SonoKeepError.tagParseFailure("Failed to query Swinsian tracks: \(msg)")
        }
        defer { sqlite3_finalize(trackStmt) }

        var step = sqlite3_step(trackStmt)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(trackStmt) }
            let swinsianID = sqlite3_column_int64(trackStmt, 0)
            guard let rawPath = readString(trackStmt, 1), !rawPath.isEmpty else { continue }

            var filePath = rawPath.precomposedStringWithCanonicalMapping
            if !pathRemappings.isEmpty {
                filePath = ImporterPathRemapper.remap(filePath, pathRemappings: pathRemappings).path
                guard !filePath.isEmpty else { continue }
            }

            let ext = URL(fileURLWithPath: filePath).pathExtension.lowercased()
            let format = AudioFormat.from(fileExtension: ext)
            let sampleRate = readInt(trackStmt, 15) ?? 44100
            let bitDepth = readInt(trackStmt, 16) ?? 16
            let bitrate = readInt(trackStmt, 14) ?? 0
            let fileSize = readInt64(trackStmt, 17) ?? 0
            let duration = readDouble(trackStmt, 13) ?? 0.0

            // Swinsian stores ratings as 0...5 stars -> convert to SonoKeep 0...100 scale
            let rawRating = readInt(trackStmt, 19) ?? 0
            let normalizedRating: Int
            if rawRating <= 0 {
                normalizedRating = 0
            } else if rawRating <= 5 {
                normalizedRating = rawRating * 20
            } else {
                normalizedRating = min(100, rawRating)
            }

            let playCount = max(0, readInt(trackStmt, 20) ?? 0)
            let skipCount = max(0, readInt(trackStmt, 21) ?? 0)
            let isLoved = (readInt(trackStmt, 22) ?? 0) != 0
            let dateAdded = readSwinsianDate(trackStmt, 23) ?? Date()
            let lastPlayed = readSwinsianDate(trackStmt, 24)

            let title = readString(trackStmt, 2) ?? ""
            let artists = readString(trackStmt, 3).map { TagParseHelpers.splitMultiValues($0) } ?? []
            let album = readString(trackStmt, 4) ?? ""
            let albumArtists = readString(trackStmt, 5).map { TagParseHelpers.splitMultiValues($0) } ?? []
            let genres = readString(trackStmt, 6).map { TagParseHelpers.splitMultiValues($0) } ?? []
            let composers = readString(trackStmt, 7).map { TagParseHelpers.splitMultiValues($0) } ?? []

            let track = Track(
                sourceID: sourceID,
                filePath: filePath,
                fileSize: fileSize,
                dateAdded: dateAdded,
                format: format,
                codecName: format.displayName,
                sampleRate: sampleRate > 0 ? sampleRate : 44100,
                bitDepth: bitDepth > 0 ? bitDepth : 16,
                channels: 2,
                bitrateKbps: max(0, bitrate),
                durationSeconds: max(0.0, duration),
                isLossless: format.isLossless,
                isHiRes: format.isLossless && (sampleRate > 48000 || bitDepth > 16),
                title: title,
                artists: artists,
                album: album,
                albumArtists: albumArtists,
                genres: genres,
                trackNumber: readInt(trackStmt, 11).flatMap { $0 > 0 ? $0 : nil },
                discNumber: readInt(trackStmt, 12).flatMap { $0 > 0 ? $0 : nil },
                year: readInt(trackStmt, 10).flatMap { (1000...2999).contains($0) ? $0 : nil },
                comment: readString(trackStmt, 9),
                grouping: readString(trackStmt, 8),
                bpm: readInt(trackStmt, 18).flatMap { $0 > 0 ? $0 : nil },
                composers: composers,
                rating: normalizedRating,
                playCount: playCount,
                skipCount: skipCount,
                lastPlayed: lastPlayed,
                isLoved: isLoved
            )
            trackIDMap[swinsianID] = track.id
            result.tracks.append(track)
        }
        // Half a library must not pass for a whole one.
        guard step == SQLITE_DONE else {
            throw SonoKeepError.tagParseFailure("Failed to query Swinsian tracks: \(String(cString: sqlite3_errmsg(db)))")
        }

        // Read manual playlists & playlist tracks if present
        if let playlistTable = findTable(named: ["playlist", "playlists"], in: tables) {
            let plCols = fetchColumnNames(db: db, table: playlistTable)
            let plIDCol = firstColumn(["playlist_id", "id", "rowid"], in: plCols) ?? "rowid"
            let plNameCol = firstColumn(["name", "title"], in: plCols)
            let plFolderCol = firstColumn(["folder", "is_folder"], in: plCols)
            let plSmartCol = firstColumn(["smart", "is_smart"], in: plCols)

            if let plNameCol {
                var playlistRows: [(id: Int64, name: String)] = []
                var leftOutCount = 0
                let plSQL = "SELECT \(plIDCol), \(plNameCol), \(plFolderCol ?? "0"), \(plSmartCol ?? "0") FROM \(playlistTable) ORDER BY \(plIDCol) ASC"
                var plStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, plSQL, -1, &plStmt, nil) == SQLITE_OK, let plStmt {
                    defer { sqlite3_finalize(plStmt) }
                    while sqlite3_step(plStmt) == SQLITE_ROW {
                        let pid = sqlite3_column_int64(plStmt, 0)
                        let name = (readString(plStmt, 1) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let isFolder = (readInt(plStmt, 2) ?? 0) != 0
                        let isSmart = (readInt(plStmt, 3) ?? 0) != 0
                        if isFolder || isSmart {
                            leftOutCount += 1
                        } else if !name.isEmpty {
                            playlistRows.append((pid, name))
                        }
                    }
                }

                if leftOutCount > 0 {
                    result.warnings.append(String(localized: "Smart playlists and playlist folders can’t be read from Swinsian and were left out (\(leftOutCount))."))
                }

                var tracksByPlaylistID: [Int64: [UUID]] = [:]
                if let ptTable = findTable(named: ["playlisttrack", "playlist_track", "playlisttracks"], in: tables) {
                    let ptCols = fetchColumnNames(db: db, table: ptTable)
                    if let ptPlaylistCol = firstColumn(["playlist_id", "playlist"], in: ptCols),
                       let ptTrackCol = firstColumn(["track_id", "track"], in: ptCols) {
                        let orderCol = firstColumn(["tindex", "position", "sort_order", "rowid"], in: ptCols) ?? "rowid"
                        let ptSQL = "SELECT \(ptPlaylistCol), \(ptTrackCol) FROM \(ptTable) ORDER BY \(ptPlaylistCol) ASC, \(orderCol) ASC"
                        var ptStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, ptSQL, -1, &ptStmt, nil) == SQLITE_OK, let ptStmt {
                            defer { sqlite3_finalize(ptStmt) }
                            while sqlite3_step(ptStmt) == SQLITE_ROW {
                                let pid = sqlite3_column_int64(ptStmt, 0)
                                let tid = sqlite3_column_int64(ptStmt, 1)
                                if let uuid = trackIDMap[tid] {
                                    tracksByPlaylistID[pid, default: []].append(uuid)
                                }
                            }
                        }
                    }
                }

                for pl in playlistRows {
                    let memberIDs = tracksByPlaylistID[pl.id] ?? []
                    result.manualPlaylists.append(ManualPlaylist(
                        name: pl.name,
                        trackIDs: memberIDs
                    ))
                }
            }
        }

        return result
    }

    // MARK: - SQLite Inspection & Column Readers

    private static func fetchTableNames(db: OpaquePointer) -> [String] {
        var names: [String] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table'", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let s = readString(stmt, 0) {
                    names.append(s)
                }
            }
        }
        return names
    }

    private static func findTable(named candidates: [String], in tables: [String]) -> String? {
        for cand in candidates {
            if let match = tables.first(where: { $0.lowercased() == cand.lowercased() }) {
                return match
            }
        }
        return nil
    }

    private static func fetchColumnNames(db: OpaquePointer, table: String) -> [String] {
        var cols: [String] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let name = readString(stmt, 1) {
                    cols.append(name)
                }
            }
        }
        return cols
    }

    private static func firstColumn(_ candidates: [String], in columns: [String]) -> String? {
        for cand in candidates {
            if let match = columns.first(where: { $0.lowercased() == cand.lowercased() }) {
                return match
            }
        }
        return nil
    }

    private static func readString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private static func readInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    private static func readInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, index)
    }

    private static func readDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    private static func readSwinsianDate(_ stmt: OpaquePointer, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let raw = sqlite3_column_double(stmt, index)
        guard raw > 0 else { return nil }
        // Swinsian stores CoreData/NSDate seconds since 2001-01-01 (~7.5e8 in 2024);
        // Unix timestamps for modern music files are >= 1_000_000_000 (Sep 2001+).
        if raw >= 1_000_000_000 {
            return Date(timeIntervalSince1970: raw)
        }
        return Date(timeIntervalSinceReferenceDate: raw)
    }
}
