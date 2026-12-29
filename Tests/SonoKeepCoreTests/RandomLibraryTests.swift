import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// Changes a library in random, repeatable order, and compares it after each step with a simple list of what it must hold.
///
/// `SONOKEEP_LIBRARY_ROUNDS` runs more rounds, `SONOKEEP_LIBRARY_START` starts from another round.
final class RandomLibraryTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 1 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    }

    /// What the owner of the library would miss.
    private struct Song: Equatable {
        var title: String, path: String, rating: Int, plays: Int, skips: Int, isLoved: Bool, lyrics: String?, source: UUID?, isOffline: Bool
        init(_ track: Track) {
            (title, path, rating, plays, skips) = (track.title, track.filePath, track.rating, track.playCount, track.skipCount)
            (isLoved, lyrics, source, isOffline) = (track.isLoved, track.lyricsPlain, track.sourceID, track.isOffline)
        }
    }

    func testAPlaySentAgainCountsOnce() async throws {
        let db = try LibraryDatabase.inMemory()
        let songs = (0..<2).map { Track(filePath: "/Music/\($0).flac", format: .flac, title: "\($0)") }
        try await db.upsertTracks(songs)
        let time = Date(timeIntervalSince1970: 1_700_000_000.123)
        for played in [time, time, time.addingTimeInterval(200)] {
            for song in songs { try await db.recordPlay(trackID: song.id, playedAt: played, onlyOnce: true) }
        }
        try await db.recordPlay(trackID: songs[0].id, playedAt: time)
        let counts = try await db.fetchTracks(ids: songs.map(\.id)).map(\.playCount)
        XCTAssertEqual(counts, [3, 2])
    }

    func testAnyOrderOfChangesKeepsTheLibraryWhole() async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_LIBRARY_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + (environment["SONOKEEP_LIBRARY_ROUNDS"].flatMap(Int.init) ?? 12)) {
            try await check(round: round)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    private func check(round: Int) async throws {
        var random = Random(round)
        let db = try LibraryDatabase.inMemory()
        var sources = (0..<3).map { LibrarySource(name: "Folder \($0)", rootPath: "/disk/\($0)", watchEnabled: false) }
        for source in sources { try await db.upsertSource(source) }
        var songs: [UUID: Song] = [:]
        var playlists = (0..<3).map { ManualPlaylist(name: "List \($0)") }
        var notes: [UUID: UUID] = [:]
        var queue = SavedQueue(name: "Later")
        var removed: [(record: RemovedTracksRecord, songs: [UUID: Song], playlists: [[UUID]])] = []
        var number = 0
        var steps: [String] = []
        for playlist in playlists { try await db.upsertManualPlaylist(playlist) }
        try await db.upsertSavedQueue(queue)

        func anySongs(_ limit: Int) -> [UUID] {
            Array(songs.keys.sorted { $0.uuidString < $1.uuidString }.shuffled(using: &random).prefix(1 + random.below(limit)))
        }
        func forget(_ ids: [UUID]) {
            for id in ids { songs[id] = nil }
            for index in playlists.indices { playlists[index].trackIDs.removeAll { songs[$0] == nil } }
        }
        func newSong() -> Track {
            number += 1
            let source = sources[random.below(3)]
            var track = Track(filePath: "\(source.rootPath)/Album \(random.below(4))/\(number).flac", format: random.chance(70) ? .flac : .mp3,
                              durationSeconds: Double(random.below(500)), title: "Song \(number)",
                              artists: ["Artist \(random.below(4))"], album: "Album \(random.below(4))")
            track.sourceID = source.id
            track.genres = ["Genre \(random.below(3))"]
            track.fileSize = Int64(random.below(1_000_000))
            track.sampleRate = random.chance(30) ? 96_000 : 44_100
            track.isLossless = track.format == .flac
            if random.chance(50) { track.lyricsPlain = "words of number \(number)" }
            return track
        }

        for step in 0..<60 {
            let kind = songs.isEmpty ? 0 : random.below(17)
            switch kind {
            case 0, 1, 2:
                let tracks = (0..<(1 + random.below(6))).map { _ in newSong() }
                steps.append("add \(tracks.map(\.title))")
                try await db.upsertTracks(tracks)
                for track in tracks { songs[track.id] = Song(track) }
            case 3, 4:
                steps.append("edit")
                var tracks = try await db.fetchTracks(ids: anySongs(3), includeBlobs: true)
                for index in tracks.indices {
                    tracks[index].title += "+"
                    tracks[index].album = "Album \(random.below(4))"
                    tracks[index].artists = ["Artist \(random.below(4))", "Guest"]
                    tracks[index].lyricsPlain = random.chance(50) ? nil : "words changed in step \(step)"
                    tracks[index].isCorrupt = random.chance(20)
                    songs[tracks[index].id] = Song(tracks[index])
                }
                try await db.upsertTracks(tracks)
            case 5:
                steps.append("rate")
                let ids = anySongs(4), rating = random.below(6) * 20
                try await db.setTracksRating(trackIDs: ids, rating: rating)
                for id in ids { songs[id]?.rating = rating }
            case 6:
                steps.append("love")
                let ids = anySongs(4), isLoved = random.chance(50)
                try await db.setTracksLoved(trackIDs: ids, isLoved: isLoved)
                for id in ids { songs[id]?.isLoved = isLoved }
            case 7:
                steps.append("play")
                let id = anySongs(1)[0], isWhole = random.chance(70)
                try await db.recordPlay(trackID: id, completed: isWhole)
                if isWhole { songs[id]?.plays += 1 } else { songs[id]?.skips += 1 }
            case 8, 9:
                let index = random.below(3)
                steps.append("playlist \(index)")
                playlists[index].trackIDs = anySongs(8) + (random.chance(30) ? anySongs(3) : [])
                try await db.upsertManualPlaylist(playlists[index])
            case 10, 11:
                let ids = anySongs(4)
                steps.append("remove \(ids.compactMap { songs[$0]?.title })")
                let before = (songs.filter { ids.contains($0.key) }, playlists.map(\.trackIDs))
                let taken = try await db.removeTracksKeepingRecord(ids: ids)
                if let record = taken { removed.append((record, before.0, before.1)) }
                forget(ids)
            case 12:
                guard let last = removed.popLast() else { continue }
                steps.append("undo the removal")
                try await db.restoreRemovedTracks(last.record)
                for (id, song) in last.songs {
                    songs[id] = song
                    // A folder that was removed meanwhile does not come back.
                    if !sources.contains(where: { $0.id == song.source }) { songs[id]?.source = nil }
                }
                // Where in a list that changed meanwhile the songs go is up to the app, that they are there is not.
                for index in playlists.indices {
                    let stored = try await db.fetchManualPlaylist(id: playlists[index].id)
                    let found = stored?.trackIDs ?? []
                    let missing = Set(last.playlists[index]).intersection(last.songs.keys).subtracting(found)
                    let lost = Set(playlists[index].trackIDs).subtracting(found)
                    if !missing.isEmpty || !lost.isEmpty { XCTFail("round \(round): playlist \(index) misses songs after \(steps.suffix(6))") }
                    playlists[index].trackIDs = found
                }
            case 13:
                let pair = anySongs(12)
                guard pair.count > 1 else { continue }
                steps.append("replace \(songs[pair[0]]?.title ?? "") by \(songs[pair[1]]?.title ?? "")")
                let note = TrackMarginalia(trackID: pair[0], timestampSeconds: 1, note: "a note")
                try await db.upsertTrackMarginalia(note)
                notes[note.id] = pair[1]
                for (id, song) in notes where song == pair[0] { notes[id] = pair[1] }
                queue.trackIDs = pair
                try await db.upsertSavedQueue(queue)
                try await db.replaceTracks([pair[0]: pair[1]])
                queue.trackIDs[0] = pair[1]
                for index in playlists.indices { playlists[index].trackIDs = playlists[index].trackIDs.map { $0 == pair[0] ? pair[1] : $0 } }
                forget([pair[0]])
                let stored = try await db.fetchAllTrackMarginalia()
                for note in stored where notes[note.id] != note.trackID { XCTFail("round \(round): a note was left behind") }
                let storedQueue = try await db.fetchSavedQueue(id: queue.id)
                XCTAssertEqual(storedQueue?.trackIDs, queue.trackIDs, "round \(round): saved queue")
            case 14:
                let index = random.below(3)
                steps.append("remove folder \(index)")
                let ids = songs.filter { $0.value.source == sources[index].id }.map(\.key)
                try await db.deleteSource(id: sources[index].id, deleteTracks: true)
                forget(ids)
                sources[index] = LibrarySource(name: "Folder \(index)", rootPath: "/disk/new \(step)", watchEnabled: false)
                try await db.upsertSource(sources[index])
            case 15:
                let index = random.below(3), old = sources[index].rootPath
                steps.append("move folder \(index)")
                sources[index].rootPath = "/other/\(step)"
                try await db.relocateSource(sources[index], from: old)
                for (id, song) in songs where song.source == sources[index].id && song.path.hasPrefix(old + "/") {
                    songs[id]?.path = sources[index].rootPath + song.path.dropFirst(old.count)
                }
                // Songs that wait for an undo move along.
                for n in removed.indices {
                    for (id, song) in removed[n].songs where song.source == sources[index].id && song.path.hasPrefix(old + "/") {
                        removed[n].songs[id]?.path = sources[index].rootPath + song.path.dropFirst(old.count)
                    }
                }
            default:
                let index = random.below(3), isOffline = random.chance(50)
                steps.append("folder \(index) offline: \(isOffline)")
                try await db.markSourceOffline(sourceID: sources[index].id, isOffline: isOffline)
                for (id, song) in songs where song.source == sources[index].id { songs[id]?.isOffline = isOffline }
            }

            // The library holds what it must.
            let label = "round \(round) step \(step) after \(steps.suffix(4))"
            let stored = Dictionary(uniqueKeysWithValues: try await db.fetchTracks(ids: Array(songs.keys), includeBlobs: true).map { ($0.id, Song($0)) })
            let count = try await db.fetchTrackCount()
            XCTAssertEqual(count, songs.count, label)
            for (id, song) in songs where stored[id] != song { XCTFail("\(label): \(song) became \(String(describing: stored[id]))") }
            for playlist in playlists {
                let found = try await db.fetchManualPlaylist(id: playlist.id)
                XCTAssertEqual(found?.trackIDs, playlist.trackIDs, "\(label): \(playlist.name)")
            }
            let strays = try await db.searchRowsWithoutTheirSong()
            XCTAssertEqual(strays, [], label)
            // The totals that are kept up to date are the ones a fresh count gives.
            let kept = try await db.fetchLibraryStats(), counted = try await db.rebuildLibraryStats()
            XCTAssertEqual(kept.totalDurationSeconds, counted.totalDurationSeconds, accuracy: 0.01, label)
            var rounded = kept
            rounded.totalDurationSeconds = counted.totalDurationSeconds
            XCTAssertEqual(rounded, counted, label)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        await db.close()
    }
}

private extension LibraryDatabase {
    /// Every song has one entry in the search index and, with lyrics, one in theirs. Nothing else is in there.
    func searchRowsWithoutTheirSong() throws -> [String] {
        try [
            "SELECT 'search ' || f.track_id FROM tracks_fts f LEFT JOIN tracks t ON t.rowid = f.rowid WHERE t.id IS NOT f.track_id",
            "SELECT 'lyrics ' || f.track_id FROM tracks_lyrics_fts f LEFT JOIN tracks t ON t.rowid = f.rowid WHERE t.id IS NOT f.track_id",
            "SELECT 'not in the search ' || t.title FROM tracks t WHERE t.rowid NOT IN (SELECT rowid FROM tracks_fts)",
            "SELECT 'old text ' || t.title FROM tracks t JOIN tracks_fts f ON f.rowid = t.rowid WHERE f.title <> t.title OR f.file_path <> t.file_path",
            "SELECT 'lyrics missing ' || t.title FROM tracks t WHERE COALESCE(t.lyrics_plain, '') <> '' AND t.rowid NOT IN (SELECT rowid FROM tracks_lyrics_fts)",
            "SELECT 'old lyrics ' || t.title FROM tracks t JOIN tracks_lyrics_fts f ON f.rowid = t.rowid WHERE f.lyrics_text <> COALESCE(t.lyrics_plain, '')",
            "SELECT 'values of ' || track_id FROM track_multi_values WHERE track_id NOT IN (SELECT id FROM tracks)"
        ].flatMap { sql in
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            var rows: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW { rows.append(Self.columnString(statement, 0)) }
            return rows
        }
    }
}
