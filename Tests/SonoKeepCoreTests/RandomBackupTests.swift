import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// Backs up, damages, moves and exports random libraries in repeatable order, and compares what comes back.
///
/// `SONOKEEP_BACKUP_ROUNDS` runs more rounds, `SONOKEEP_BACKUP_START` starts from another round.
final class RandomBackupTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 7 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func text(_ limit: Int = 6) -> String {
            (0..<(1 + below(limit))).map { _ in RandomBackupTests.pieces[below(RandomBackupTests.pieces.count)] }.joined()
        }
        mutating func texts(_ limit: Int = 3) -> [String] { (0..<below(limit + 1)).map { _ in text(3) } }
    }

    /// Among them what breaks files of tables: quotation marks, line breaks of every kind, and signs that melt together.
    private static let pieces = [
        "a", "Zoë", "e\u{301}", " ", ",", ";", "; ", "\"", "\"\"", "\"\u{301}", ",\u{301}", "\n", "\r", "\r\n", "\n\n", "\t", "\u{1}", "\u{1F}",
        "\u{2028}", "\u{85}", "\u{FEFF}", "👩‍👩‍👧", "🇩🇪", "日本", "=1+1", "'", "\\", "\\n", "%", "}", "\u{0}", "-", "@", "العربية",
    ]

    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("random-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func rounds(_ usual: Int, _ check: (Int) async throws -> Void) async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_BACKUP_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + (environment["SONOKEEP_BACKUP_ROUNDS"].flatMap(Int.init) ?? usual)) {
            try await check(round)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    private func song(_ n: Int, _ random: inout Random, root: String = "/Music") -> Track {
        var t = Track(filePath: "\(root)/Album \(n % 3)/\(n).flac", format: random.chance(80) ? .flac : .mp3,
                      durationSeconds: Double(random.below(4000)) / 7, title: random.text(), artists: random.texts(), album: random.text())
        t.albumArtists = random.texts()
        t.genres = random.texts()
        t.composers = random.texts()
        t.comment = random.chance(60) ? random.text(12) : nil
        t.grouping = random.chance(30) ? random.text() : nil
        t.work = random.chance(30) ? random.text() : nil
        t.recordLabel = random.chance(30) ? random.text() : nil
        t.lyricsPlain = random.chance(50) ? random.text(20) : nil
        t.lyricsSyncedLRC = random.chance(20) ? "[00:01.00]" + random.text() : nil
        if random.chance(40) { t.customFields = [random.text(): random.texts(), "MOOD": [random.text()]] }
        t.rating = random.below(101)
        t.playCount = random.below(1000)
        t.skipCount = random.below(10)
        t.isLoved = random.chance(30)
        t.lastPlayed = random.chance(50) ? Date(timeIntervalSince1970: Double(random.below(2_000_000_000)) / 3) : nil
        t.dateAdded = Date(timeIntervalSince1970: Double(random.below(2_000_000_000)) / 3)
        t.fileSize = Int64(random.below(1 << 40))
        t.trackNumber = random.chance(80) ? random.below(99) : nil
        t.year = random.chance(80) ? 1900 + random.below(130) : nil
        t.waveformPeaks = random.chance(30) ? [0.5, Float(random.below(100)) / 100] : []
        return t
    }

    /// Something in every kind of list the library keeps.
    @discardableResult
    private func fill(_ db: LibraryDatabase, _ random: inout Random, songs count: Int) async throws -> [Track] {
        let source = LibrarySource(name: random.text(), rootPath: "/Music", watchEnabled: false)
        try await db.upsertSource(source)
        let songs = (0..<count).map { n -> Track in
            var track = song(n, &random)
            track.sourceID = source.id
            return track
        }
        try await db.upsertTracks(songs)
        for _ in 0..<3 {
            let ids = (0..<random.below(20)).map { _ in songs[random.below(count)].id }
            try await db.upsertManualPlaylist(ManualPlaylist(name: random.text(), trackIDs: ids))
            try await db.upsertSavedQueue(SavedQueue(name: random.text(), trackIDs: ids))
            try await db.upsertSmartPlaylist(SmartPlaylist(name: random.text()))
            let track = songs[random.below(count)]
            try await db.upsertBookmark(TrackBookmark(trackID: track.id, trackPath: track.filePath, positionSeconds: 1.25, name: random.text()))
            try await db.upsertPracticeLoop(TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, name: random.text(), startSeconds: 1, endSeconds: 3))
            try await db.upsertTrackMarginalia(TrackMarginalia(trackID: track.id, timestampSeconds: 2, note: random.text(20)))
            try await db.recordPlay(trackID: track.id, playedAt: Date(timeIntervalSince1970: Double(random.below(2_000_000_000))))
            try await db.upsertPhysicalEdition(PhysicalEdition(artist: random.text(), title: random.text(), format: .other, notes: random.text()))
        }
        return songs
    }

    // MARK: - Backups

    func testABackupHoldsEverythingAndOpensAgain() async throws {
        try await rounds(6) { round in
            var random = Random(round)
            let url = folder.appendingPathComponent("\(round)/library.sqlite")
            let db = try LibraryDatabase(url: url)
            try await fill(db, &random, songs: 20 + random.below(60))
            let before = try await db.everything()
            let quick = folder.appendingPathComponent("\(round)/quick.sqlite"), own = folder.appendingPathComponent("\(round)/own.sqlite")
            try LibraryDatabase.copyLibraryFile(at: url, to: quick)
            try await db.createBackup(to: own)
            for file in [quick, own] {
                XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: file))
                let copy = try LibraryDatabase(url: file)
                let after = try await copy.everything()
                XCTAssertEqual(before.count, after.count)
                for (a, b) in zip(before, after) where a != b { XCTFail("round \(round): \(a.prefix(200)) became \(b.prefix(200))"); break }
                await copy.close()
            }
            await db.close()
        }
    }

    /// Every change adds a song and puts it on the list in one go, so a list of another length than the library is a torn copy.
    func testBackupsMadeWhileTheLibraryIsWrittenHoldOneMoment() async throws {
        try await rounds(3) { round in
            var random = Random(round)
            let url = folder.appendingPathComponent("busy-\(round)/library.sqlite")
            let db = try LibraryDatabase(url: url)
            let songs = (0..<150).map { song($0, &random) }
            let list = ManualPlaylist(name: "All")
            try await db.upsertManualPlaylist(list)
            let writer = Task {
                for (n, track) in songs.enumerated() {
                    try await db.addToList(track, list: list, all: Array(songs.prefix(n + 1)).map(\.id))
                }
            }
            for n in 0..<12 {
                let file = folder.appendingPathComponent("busy-\(round)/\(n).sqlite")
                if n % 2 == 0 { try LibraryDatabase.copyLibraryFile(at: url, to: file) } else { try await db.createBackup(to: file) }
                let copy = try LibraryDatabase(url: file)
                let tracks = try await copy.fetchAllTracks().map(\.id), listed = try await copy.fetchManualPlaylist(id: list.id)?.trackIDs ?? []
                XCTAssertEqual(Set(tracks), Set(listed), "round \(round), backup \(n)")
                XCTAssertEqual(tracks, tracks.filter(Set(songs.prefix(tracks.count).map(\.id)).contains))
                await copy.close()
            }
            try await writer.value
            await db.close()
        }
    }

    // MARK: - A folder in a new place

    /// Whatever belongs to a song follows it when its folder moves, and nothing of it goes to the next song in the old place.
    func testAMovedFolderKeepsEverythingWithItsOwnSong() async throws {
        try await rounds(15) { round in
            var random = Random(round)
            let db = try LibraryDatabase.inMemory()
            let names = ["/Volumes/Disk/Music", "/Volumes/Disk/Music 2", "/Volumes/Disk/Music0", "/Volumes/Zoe\u{308}/100%_Musik", "/Volumes/Zoë/a"]
            var sources = names.prefix(3).map { LibrarySource(name: "Folder", rootPath: $0, watchEnabled: false) }
            for source in sources { try await db.upsertSource(source) }
            var songs: [UUID: Track] = [:], marks: [UUID: UUID] = [:], loops: [UUID: UUID] = [:]
            for n in 0..<24 {
                let source = sources[random.below(3)]
                var track = song(n, &random, root: source.rootPath)
                track.sourceID = source.id
                if random.chance(25) {
                    track.cueSheetPath = "\(source.rootPath)/Album \(n % 3)/\(n).cue"
                    track.cueTrackNumber = 1 + random.below(3)
                }
                songs[track.id] = track
                let mark = TrackBookmark(trackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath,
                                         cueTrackNumber: track.cueTrackNumber, positionSeconds: 5, name: "Mark \(n)")
                let loop = TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath,
                                             cueTrackNumber: track.cueTrackNumber, name: "Loop \(n)", startSeconds: 1, endSeconds: 4)
                try await db.upsertBookmark(mark)
                try await db.upsertPracticeLoop(loop)
                (marks[track.id], loops[track.id]) = (mark.id, loop.id)
            }
            try await db.upsertTracks(Array(songs.values))
            let playlist = ManualPlaylist(name: "All", trackIDs: songs.values.sorted { $0.filePath < $1.filePath }.map(\.id).shuffled(using: &random))
            try await db.upsertManualPlaylist(playlist)

            let index = random.below(3), old = sources[index].rootPath, new = names[3 + random.below(2)]
            let mine = songs.values.filter { $0.sourceID == sources[index].id }.sorted { $0.filePath < $1.filePath }
            // Songs taken out before the move still come back to where the folder is now.
            let away = Array(mine.map(\.id).prefix(random.below(3)))
            let removal = try await db.removeTracksKeepingRecord(ids: away)
            sources[index].rootPath = new
            try await db.relocateSource(sources[index], from: old)
            if let removal { try await db.restoreRemovedTracks(removal) }
            for track in mine {
                songs[track.id]?.filePath = new + track.filePath.dropFirst(old.count)
                songs[track.id]?.cueSheetPath = track.cueSheetPath.map { new + $0.dropFirst(old.count) }
            }
            // Another song is put where one of them was, and a scan has made some of the moved ones anew.
            if let first = mine.first {
                var stranger = song(99, &random)
                (stranger.filePath, stranger.cueSheetPath, stranger.cueTrackNumber) = (first.filePath, first.cueSheetPath, first.cueTrackNumber)
                try await db.upsertTracks([stranger])
                let found = try await db.fetchBookmarks(forTrackID: stranger.id, trackPath: stranger.filePath, cueSheetPath: stranger.cueSheetPath, cueTrackNumber: stranger.cueTrackNumber)
                XCTAssertEqual(found.map(\.name), [], "round \(round): the bookmark of another song")
                let foundLoops = try await db.fetchPracticeLoops(forTrackID: stranger.id, trackPath: stranger.filePath, cueSheetPath: stranger.cueSheetPath, cueTrackNumber: stranger.cueTrackNumber)
                XCTAssertEqual(foundLoops.map(\.name), [], "round \(round): the loop of another song")
                try await db.deleteTracks(ids: [stranger.id])
            }
            var replaced: [UUID: UUID] = [:]
            for track in mine where random.chance(30) {
                guard var again = songs.removeValue(forKey: track.id) else { continue }
                again.id = UUID()
                try await db.upsertTracks([again])
                songs[again.id] = again
                replaced[track.id] = again.id
                (marks[again.id], loops[again.id]) = (marks[track.id], loops[track.id])
            }
            try await db.replaceTracks(replaced)

            let stored = try await db.fetchTracks(ids: Array(songs.keys), includeBlobs: true)
            XCTAssertEqual(stored.count, songs.count, "round \(round)")
            let total = try await db.fetchAllTracks().count
            XCTAssertEqual(total, songs.count, "round \(round)")
            for track in stored {
                let expected = songs[track.id]
                XCTAssertEqual(track.filePath, expected?.filePath, "round \(round)")
                XCTAssertEqual(track.cueSheetPath, expected?.cueSheetPath, "round \(round)")
                XCTAssertEqual(track.rating, expected?.rating, "round \(round)")
                XCTAssertEqual(track.sourceID, expected?.sourceID, "round \(round)")
                let found = try await db.fetchBookmarks(forTrackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath, cueTrackNumber: track.cueTrackNumber)
                XCTAssertEqual(found.map(\.id), marks[track.id].map { [$0] }, "round \(round): bookmarks")
                let foundLoops = try await db.fetchPracticeLoops(forTrackID: track.id)
                XCTAssertEqual(foundLoops.map(\.id), loops[track.id].map { [$0] }, "round \(round): loops, as the rehearsal page asks for them")
            }
            let order = try await db.fetchManualPlaylist(id: playlist.id)?.trackIDs
            XCTAssertEqual(order, playlist.trackIDs.map { replaced[$0] ?? $0 }, "round \(round)")
            let paths = try await db.searchedPaths()
            XCTAssertEqual(paths, Dictionary(uniqueKeysWithValues: songs.values.map { ($0.id.uuidString, $0.filePath) }), "round \(round): search index")
        }
    }

    // MARK: - Damage

    /// Quitting the app in the middle of a backup leaves a hidden copy, which may be large.
    func testTheNextBackupClearsAwayTheOneThatWasCutOff() async throws {
        let url = folder.appendingPathComponent("library.sqlite"), backups = folder.appendingPathComponent("Backups")
        let db = try LibraryDatabase(url: url)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        for (name, age) in [("old", 7_200.0), ("running", 0)] {
            let file = backups.appendingPathComponent(".unfinished-backup-\(name).sqlite")
            try Data("half a library".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        }
        try LibraryDatabase.copyLibraryFile(at: url, to: backups.appendingPathComponent("new.sqlite"))
        let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        XCTAssertEqual(Set(names), [".unfinished-backup-running.sqlite", "new.sqlite"])
        await db.close()
    }

    /// A backup that is taken as good must give back every song, answer a search and take changes.
    func testDamagedBackupsAreRefusedOrWork() async throws {
        var random = Random(1)
        let good = folder.appendingPathComponent("good.sqlite")
        let db = try LibraryDatabase(url: good)
        try await fill(db, &random, songs: 150)
        let count = 150
        await db.close()
        let bytes = try Data(contentsOf: good)
        var tried = 0, refused = 0
        try await rounds(25) { round in
            tried += 1
            var random = Random(round)
            var data = bytes
            switch random.below(4) {
            case 0: data = data.prefix(random.below(data.count))
            case 1:
                let start = random.below(data.count), length = min(data.count - start, 1 + random.below(9_000))
                data.replaceSubrange(start..<(start + length), with: Data(repeating: random.chance(50) ? 0 : 0xA5, count: length))
            case 2: for _ in 0..<(1 + random.below(40)) { data[random.below(data.count)] = UInt8(random.below(256)) }
            default:
                // One page in the place of another, as after a write that went astray.
                let from = random.below(data.count / 4096) * 4096, to = random.below(data.count / 4096) * 4096
                data.replaceSubrange(to..<(to + 4096), with: bytes[from..<(from + 4096)])
            }
            let file = folder.appendingPathComponent("damaged-\(round).sqlite")
            defer { for ending in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + ending) } }
            try data.write(to: file)
            guard (try? LibraryDatabase.prepareRestoredLibrary(at: file)) != nil, let copy = try? LibraryDatabase(url: file) else {
                refused += 1
                return
            }
            do {
                let tracks = try await copy.fetchAllTracks()
                XCTAssertEqual(tracks.count, count, "round \(round): songs are missing")
                let again = try await copy.fetchTracks(ids: tracks.map(\.id), includeBlobs: true)
                _ = try await copy.searchTracks(query: "a", limit: 500)
                try await copy.upsertTracks(again)
            } catch {
                // Single changed letters, as in the name of a column or the ID of a folder, nothing can tell from right ones.
                if "\(error)".contains("malformed") { XCTFail("round \(round): \(error)") }
            }
            await copy.close()
        }
        // With every backup refused, or every one taken, the rounds would say nothing.
        print("damaged backups: \(refused) of \(tried) refused")
        if tried >= 25 {
            XCTAssertGreaterThan(refused, 0)
            XCTAssertLessThan(refused, tried)
        }
        // The one without damage must never be refused.
        let whole = folder.appendingPathComponent("whole.sqlite")
        try bytes.write(to: whole)
        try LibraryDatabase.prepareRestoredLibrary(at: whole)
        let copy = try LibraryDatabase(url: whole)
        let songs = try await copy.fetchAllTracks()
        XCTAssertEqual(songs.count, count)
        await copy.close()
    }

    /// "Save Library Backup" may be pointed at the backup of last month, or at the library itself.
    func testSavingABackupNeverCostsTheOneBeforeOrTheLibrary() async throws {
        var random = Random(2)
        let url = folder.appendingPathComponent("library.sqlite"), backup = folder.appendingPathComponent("backup.sqlite")
        var db = try LibraryDatabase(url: url)
        try await fill(db, &random, songs: 400)
        try await db.createBackup(to: backup)
        await db.close()

        var data = try Data(contentsOf: url)
        let pages = data.count / 4096
        for page in stride(from: pages / 4, to: pages, by: 3) {
            data.replaceSubrange(page * 4096..<(page + 1) * 4096, with: Data(repeating: 0xA5, count: 4096))
        }
        let damaged = folder.appendingPathComponent("damaged.sqlite")
        try data.write(to: damaged)
        // Where the tables lie differs from run to run. Damage in the wrong place already keeps the library from opening.
        if let broken = try? LibraryDatabase(url: damaged) {
            do {
                try await broken.createBackup(to: backup)
                XCTFail("A damaged library was saved as a backup")
            } catch {}
            await broken.close()
        }
        XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: backup), "The backup of before is gone")

        db = try LibraryDatabase(url: url)
        try? await db.createBackup(to: url)
        let late = song(999, &random)
        try await db.upsertTracks([late])
        await db.close()
        db = try LibraryDatabase(url: url)
        let found = try await db.fetchTrack(id: late.id)
        XCTAssertNotNil(found, "A song added after the backup is gone at the next start")
        await db.close()
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(left, [], "No unfinished copies stay behind")
    }
}

extension LibraryDatabase {
    fileprivate func addToList(_ track: Track, list: ManualPlaylist, all: [UUID]) throws {
        try withTransaction {
            try upsertTracks([track])
            var list = list
            list.trackIDs = all
            try upsertManualPlaylist(list)
        }
    }

    fileprivate func searchedPaths() throws -> [String: String] {
        let lines = try rows("SELECT f.track_id || '|' || f.file_path FROM tracks t JOIN tracks_fts f ON f.rowid = t.rowid;", onlyValues: true)
        return Dictionary(lines.map { (String($0.prefix(36)), String($0.dropFirst(37))) }, uniquingKeysWith: { $1 })
    }

    /// Every row of every table, as it is stored.
    fileprivate func everything() throws -> [String] {
        try rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name;", onlyValues: true).flatMap { table in
            try rows("SELECT * FROM \"\(table)\";", onlyValues: false).map { "\(table): \($0)" }
        }
    }

    private func rows(_ sql: String, onlyValues: Bool) throws -> [String] {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(stmt)).map { column in
                if onlyValues { return Self.columnString(stmt, column) }
                let type = sqlite3_column_type(stmt, column)
                if type == SQLITE_BLOB || type == SQLITE_TEXT, let bytes = sqlite3_column_blob(stmt, column) {
                    return "\(type) " + Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column))).base64EncodedString()
                }
                return "\(type) \(Self.columnString(stmt, column))"
            }.joined(separator: " | "))
        }
        return rows
    }
}
