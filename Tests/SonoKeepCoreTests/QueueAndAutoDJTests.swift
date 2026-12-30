import XCTest
@testable import SonoKeepCore

final class QueueAndAutoDJTests: XCTestCase {

    // MARK: - PlayQueueManager Tests

    /// The playing song can be taken out of the queue while it plays on. The queue then goes on with the song after it.
    func testQueueGoesOnWhenThePlayingSongIsTakenOut() {
        let (a, b, c) = (UUID(), UUID(), UUID())

        // Repeat One: not back to the song before, but on to the next one, and that one repeats.
        let one = PlayQueueManager(queue: [a, b, c], currentIndex: 1, repeatMode: .one)
        XCTAssertEqual(one.trackIDWhenSongEnds, b)
        one.remove(at: 1)
        XCTAssertNil(one.playingIndex)
        XCTAssertEqual(one.trackIDWhenSongEnds, c)
        XCTAssertEqual(one.nextTrack(), c)
        XCTAssertEqual(one.playingIndex, 1)
        XCTAssertEqual(one.nextTrack(), c)

        // Repeat All at the end of the queue starts again at the top.
        let all = PlayQueueManager(queue: [a, b, c], currentIndex: 2, repeatMode: .all)
        all.remove(at: 2)
        XCTAssertEqual(all.trackIDWhenSongEnds, a)
        XCTAssertEqual(all.nextTrack(), a)

        // The first song leaves, then the one before the gap leaves or moves.
        let first = PlayQueueManager(queue: [a, b, c], currentIndex: 0)
        first.remove(at: 0)
        XCTAssertNil(first.playingIndex)
        XCTAssertEqual(first.trackIDWhenSongEnds, b)
        XCTAssertEqual(first.nextTrack(), b)

        let twice = PlayQueueManager(queue: [a, b, c], currentIndex: 1, repeatMode: .one)
        twice.remove(at: 1)
        twice.remove(at: 0)
        XCTAssertNil(twice.playingIndex)
        XCTAssertEqual(twice.nextTrack(), c)

        // Previous plays the song that stood before the one that left.
        let back = PlayQueueManager(queue: [a, b, c], currentIndex: 2)
        back.remove(at: 2)
        XCTAssertEqual(back.previousTrack(), b)
        XCTAssertEqual(back.playingIndex, 1)
        XCTAssertEqual(back.previousTrack(), a)

        // Taking out another song changes nothing for the playing one.
        let other = PlayQueueManager(queue: [a, b, c], currentIndex: 1, repeatMode: .one)
        other.remove(at: 0)
        XCTAssertEqual(other.playingIndex, 0)
        XCTAssertEqual(other.nextTrack(), b)
    }

    /// The queue was cleared while a song played, songs were added and shuffle was switched on. The first of them counted as
    /// the playing one and never came.
    func testNothingIsSkippedWhenAClearedQueueIsFilledAndShuffled() {
        for mode in [ShuffleMode.tracks, .albums] {
            let added = (0..<5).map { _ in UUID() }
            let queue = PlayQueueManager(queue: [UUID(), UUID()], currentIndex: 0)
            queue.clear()
            queue.append(added)
            queue.setShuffleMode(mode, seed: 7)
            XCTAssertNil(queue.playingIndex)
            var heard: [UUID] = []
            while let next = queue.nextTrack() { heard.append(next) }
            XCTAssertEqual(Set(heard), Set(added), "\(mode)")
            XCTAssertEqual(heard.count, added.count)
        }
    }

    /// Undo and the sessions keep the queue as a snapshot. It has to know that the playing song is not in it any more.
    func testASnapshotKnowsThatThePlayingSongWasTakenOut() throws {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let queue = PlayQueueManager(queue: [a, b, c], currentIndex: 1, repeatMode: .one)
        XCTAssertNil(queue.snapshot().currentLeftQueue)
        queue.remove(at: 1)
        let stored = try JSONEncoder().encode(queue.snapshot())
        queue.replaceQueue([b], startAt: 0)
        XCTAssertEqual(queue.playingIndex, 0)
        queue.restore(from: try JSONDecoder().decode(PlayQueueSnapshot.self, from: stored))
        XCTAssertNil(queue.playingIndex)
        XCTAssertEqual(queue.nextTrack(), c)
    }

    /// B plays and is not in the queue any more. A, heard before it, was dragged to the end to come again: C and D were
    /// skipped. And with a heard song dragged to the top, the first one came a second time.
    func testMovingAHeardSongSkipsNothingWhenThePlayingOneWasTakenOut() {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        let queue = PlayQueueManager(queue: [a, b, c, d], currentIndex: 1)
        queue.remove(at: 1)
        queue.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertNil(queue.playingIndex)
        XCTAssertEqual((0..<4).map { _ in queue.nextTrack() }, [c, d, a, nil])

        let other = PlayQueueManager(queue: [a, c, b, d], currentIndex: 2)
        other.remove(at: 2)
        other.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(other.queue, [c, a, d])
        XCTAssertEqual(other.trackIDWhenSongEnds, d)
        // Put down where it was.
        other.move(fromOffsets: IndexSet(integer: 1), toOffset: 2)
        XCTAssertEqual(other.trackIDWhenSongEnds, d)
        other.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertNil(other.trackIDWhenSongEnds, "It was put before the songs that were heard")
        // With Repeat All, Up Next goes on at the top of the queue. From there to its first row.
        let third = PlayQueueManager(queue: [a, b, c, d], currentIndex: 2, repeatMode: .all)
        third.remove(at: 2)
        third.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(third.trackIDWhenSongEnds, a)
    }

    func testPlayNextReorderRemoveRepeatAndStopAfterCurrent() {
        let manager = PlayQueueManager()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), x = UUID()

        manager.replaceQueue([a, b, c], startAt: 0)
        XCTAssertEqual(manager.currentTrackID, a)
        XCTAssertEqual(manager.upcomingTrackIDs, [b, c])

        // playNext inserts right after currentIndex
        manager.playNext([x])
        XCTAssertEqual(manager.queue, [a, x, b, c])
        XCTAssertEqual(manager.currentIndex, 0)

        // append adds to end
        manager.append([d])
        XCTAssertEqual(manager.queue, [a, x, b, c, d])

        // Advance to x (index 1)
        XCTAssertEqual(manager.nextTrack(), x)
        XCTAssertEqual(manager.currentIndex, 1)

        // Reorder: move d (index 4) before currentIndex (to offset 0) -> currentIndex shifts from 1 to 2!
        manager.move(fromOffsets: IndexSet(integer: 4), toOffset: 0)
        XCTAssertEqual(manager.queue, [d, a, x, b, c])
        XCTAssertEqual(manager.currentTrackID, x)
        XCTAssertEqual(manager.currentIndex, 2)

        // Move currently playing track x (index 2) to end (offset 5)
        manager.move(fromOffsets: IndexSet(integer: 2), toOffset: 5)
        XCTAssertEqual(manager.queue, [d, a, b, c, x])
        XCTAssertEqual(manager.currentTrackID, x)
        XCTAssertEqual(manager.currentIndex, 4)

        // Remove track before currentIndex (index 0 = d) -> currentIndex shifts from 4 to 3
        manager.remove(at: 0)
        XCTAssertEqual(manager.queue, [a, b, c, x])
        XCTAssertEqual(manager.currentTrackID, x)
        XCTAssertEqual(manager.currentIndex, 3)

        // Repeat off at end -> nextTrack returns nil
        manager.repeatMode = .off
        XCTAssertNil(manager.nextTrack())

        // Repeat all at end -> wraps to 0 (a), previous wraps to 3 (x)
        manager.repeatMode = .all
        XCTAssertEqual(manager.nextTrack(), a)
        XCTAssertEqual(manager.previousTrack(), x)

        // Repeat one -> stays on x
        manager.repeatMode = .one
        XCTAssertEqual(manager.nextTrack(), x)
        XCTAssertEqual(manager.previousTrack(), x)

        // Stop after current -> returns nil once and disarms
        manager.repeatMode = .all
        manager.stopAfterCurrent = true
        XCTAssertNil(manager.nextTrack())
        XCTAssertFalse(manager.stopAfterCurrent)
        XCTAssertEqual(manager.nextTrack(), a)

        // History & Save as Playlist
        let sampleTrack = Track(id: a, filePath: "/m/a.flac", title: "Track A", artists: ["Artist A"], album: "Album A")
        manager.recordPlay(track: sampleTrack, durationPlayedSeconds: 200, completed: true)
        XCTAssertEqual(manager.history.count, 1)
        XCTAssertEqual(manager.history[0].trackID, a)

        let folderID = UUID()
        let saved = manager.saveQueueAsPlaylist(name: "My Queue", folderID: folderID)
        XCTAssertEqual(saved.name, "My Queue")
        XCTAssertEqual(saved.folderID, folderID)
        XCTAssertEqual(saved.trackIDs, manager.queue)

        // Snapshot & restore round-trip
        let snap = manager.snapshot()
        let restored = PlayQueueManager()
        restored.restore(from: snap)
        XCTAssertEqual(restored.queue, manager.queue)
        XCTAssertEqual(restored.currentIndex, manager.currentIndex)
        XCTAssertEqual(restored.history.count, 1)

        manager.clear()
        XCTAssertTrue(manager.queue.isEmpty)
        XCTAssertNil(manager.currentIndex)
    }

    func testAlbumShuffleKeepsAlbumsContiguousAndRestoresOriginalOrder() {
        var tracks: [Track] = []
        for albumIdx in 1...5 {
            for trackNum in 1...4 {
                tracks.append(Track(
                    filePath: "/m/a\(albumIdx)/t\(trackNum).flac",
                    title: "A\(albumIdx)-T\(trackNum)",
                    artists: ["Artist \(albumIdx)"],
                    album: "Album \(albumIdx)",
                    albumArtists: ["Artist \(albumIdx)"],
                    trackNumber: trackNum,
                    discNumber: 1
                ))
            }
        }

        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let originalIDs = tracks.map(\.id)

        let manager = PlayQueueManager()
        manager.replaceQueue(originalIDs, startAt: 0, tracksByID: tracksByID)
        let activeID = manager.currentTrackID!

        // Switch to album shuffle
        manager.setShuffleMode(.albums, tracksByID: tracksByID, seed: 42)
        XCTAssertEqual(manager.queue.count, 20)
        XCTAssertEqual(manager.currentTrackID, activeID)

        // Verify every album's 4 tracks are strictly contiguous and in track order!
        var seenAlbums = Set<String>()
        var idx = 0
        while idx < manager.queue.count {
            let firstTrack = tracksByID[manager.queue[idx]]!
            let album = firstTrack.album
            XCTAssertFalse(seenAlbums.contains(album), "Album '\(album)' was split across non-contiguous positions!")
            seenAlbums.insert(album)

            let slice = manager.queue[idx..<(idx + 4)].map { tracksByID[$0]! }
            XCTAssertEqual(slice.map(\.album), Array(repeating: album, count: 4))
            XCTAssertEqual(slice.compactMap(\.trackNumber), [1, 2, 3, 4])
            idx += 4
        }
        XCTAssertEqual(seenAlbums.count, 5)

        // Switch back to .off -> original order restored and current track remains active
        manager.setShuffleMode(.off)
        XCTAssertEqual(manager.queue, originalIDs)
        XCTAssertEqual(manager.currentTrackID, activeID)
    }

    // MARK: - AutoDJEngine Tests

    func testAllAutoDJSeeds() {
        let engine = AutoDJEngine()
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let seedJazz = Track(
            filePath: "/m/miles1.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true,
            title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"],
            genres: ["Jazz", "Modal"], year: 1959, recordLabel: "Columbia", bpm: 136, musicalKey: "Dm",
            moods: ["Cool", "Nocturnal"], styles: ["Modal Jazz"], rating: 100, playCount: 25,
            lastPlayed: now.addingTimeInterval(-180 * 86400)
        )
        let similarJazz1 = Track(
            filePath: "/m/evans1.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true,
            title: "Waltz for Debby", artists: ["Bill Evans"], album: "Waltz for Debby", albumArtists: ["Bill Evans"],
            genres: ["Jazz", "Modal"], year: 1961, recordLabel: "Riverside", bpm: 132, musicalKey: "F",
            moods: ["Cool", "Nocturnal"], styles: ["Modal Jazz"], rating: 90, playCount: 12,
            lastPlayed: now.addingTimeInterval(-200 * 86400)
        )
        let similarJazz2 = Track(
            filePath: "/m/coltrane1.flac", format: .dsf, sampleRate: 2822400, bitDepth: 1, isLossless: true, isHiRes: true,
            title: "Naima", artists: ["John Coltrane"], album: "Giant Steps", albumArtists: ["John Coltrane"],
            genres: ["Jazz"], year: 1960, recordLabel: "Atlantic", bpm: 68, musicalKey: "Am",
            moods: ["Nocturnal"], styles: ["Hard Bop"], rating: 95, playCount: 0, lastPlayed: nil
        )
        let milesTrack2 = Track(
            filePath: "/m/miles2.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true,
            title: "Freddie Freeloader", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"],
            genres: ["Jazz", "Modal"], year: 1959, recordLabel: "Columbia", bpm: 128, musicalKey: "Bb",
            moods: ["Cool"], styles: ["Modal Jazz"], rating: 85, playCount: 10,
            lastPlayed: now.addingTimeInterval(-1 * 86400)
        )
        let metalTrack = Track(
            filePath: "/m/metal.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, bitrateKbps: 192, isLossless: false,
            title: "Speed Riff", artists: ["Thrash Band"], album: "Metal Fury", albumArtists: ["Thrash Band"],
            genres: ["Heavy Metal"], year: 2022, bpm: 195, musicalKey: "F#m",
            moods: ["Aggressive"], styles: ["Thrash"], rating: 40, playCount: 0, lastPlayed: nil
        )
        let offlineHiRes = Track(
            filePath: "/m/offline.flac", isOffline: true, format: .flac, sampleRate: 192000, bitDepth: 24, isLossless: true,
            title: "Offline Master", artists: ["Bill Evans"], album: "Offline", genres: ["Jazz"],
            year: 1961, rating: 100, playCount: 0
        )

        let library = [seedJazz, similarJazz1, similarJazz2, milesTrack2, metalTrack, offlineHiRes]

        // 1. .track seed: excludes seed itself, offline tracks, and recent history; ranks jazz above metal
        let trackMix = engine.generateMix(
            seed: .track(seedJazz.id),
            library: library,
            count: 3,
            recentHistoryTrackIDs: [milesTrack2.id],
            excludeOffline: true,
            referenceDate: now,
            randomSeed: 7
        )
        XCTAssertFalse(trackMix.contains(where: { $0.id == seedJazz.id }))
        XCTAssertFalse(trackMix.contains(where: { $0.id == offlineHiRes.id }))
        XCTAssertFalse(trackMix.contains(where: { $0.id == milesTrack2.id }))
        XCTAssertEqual(trackMix.first?.id, similarJazz1.id)

        // 2. .artist seed: mixes Miles Davis + related jazz artists
        let artistMix = engine.generateMix(seed: .artist("Miles Davis"), library: library, count: 4, randomSeed: 7)
        XCTAssertTrue(artistMix.contains(where: { $0.artists.contains("Miles Davis") }))
        XCTAssertTrue(artistMix.contains(where: { $0.artists.contains("Bill Evans") || $0.artists.contains("John Coltrane") }))

        // 3. .album seed: mixes Kind of Blue tracks + sonically adjacent jazz albums
        let albumMix = engine.generateMix(seed: .album(album: "Kind of Blue", albumArtist: "Miles Davis"), library: library, count: 4, randomSeed: 7)
        XCTAssertTrue(albumMix.contains(where: { $0.album == "Kind of Blue" }))
        XCTAssertTrue(albumMix.contains(where: { $0.album != "Kind of Blue" && $0.genres.contains("Jazz") }))

        // 4. .neverPlayed seed: only playCount == 0 and online
        let neverPlayed = engine.generateMix(seed: .neverPlayed, library: library, count: 10, randomSeed: 7)
        XCTAssertTrue(neverPlayed.allSatisfy { $0.playCount == 0 && !$0.isOffline })
        XCTAssertEqual(Set(neverPlayed.map(\.id)), Set([similarJazz2.id, metalTrack.id]))

        // 5. .forgottenFavorites seed: prioritizes high rating/playCount with long staleness over yesterday's play
        let forgotten = engine.generateMix(seed: .forgottenFavorites, library: library, count: 4, referenceDate: now, randomSeed: 7)
        XCTAssertFalse(forgotten.contains(where: { $0.id == metalTrack.id }))
        XCTAssertTrue([seedJazz.id, similarJazz1.id, similarJazz2.id].contains(forgotten.first?.id))
        XCTAssertNotEqual(forgotten.first?.id, milesTrack2.id)

        // 6. .hiResDiscovery seed: excludes lossy MP3 and offline track; surfaces DSD/hi-res tracks first
        let hiRes = engine.generateMix(seed: .hiResDiscovery, library: library, count: 5, randomSeed: 7)
        XCTAssertFalse(hiRes.contains(where: { $0.id == metalTrack.id }))
        XCTAssertFalse(hiRes.contains(where: { $0.id == offlineHiRes.id }))
        XCTAssertEqual(hiRes.first?.id, similarJazz2.id) // Unplayed DSD64 track scores highest!
    }
}
