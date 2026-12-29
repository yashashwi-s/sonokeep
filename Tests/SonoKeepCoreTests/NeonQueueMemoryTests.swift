import XCTest
@testable import SonoKeepCore

final class NeonQueueMemoryTests: XCTestCase {
    private func makeTrack(
        title: String,
        artist: String = "Artist",
        album: String = "Album",
        discNumber: Int = 1,
        trackNumber: Int = 1,
        isSkippedInAutomation: Bool = false
    ) -> Track {
        Track(
            filePath: "/music/\(album)/\(discNumber)-\(trackNumber)-\(title).flac",
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            trackNumber: trackNumber,
            discNumber: discNumber,
            isSkippedInAutomation: isSkippedInAutomation
        )
    }

    /// Fault #18 regression: play several albums, replace with another song, Undo (`restore(from:)`),
    /// then enable Shuffle Albums with empty `tracksByID` (virtualized large-library mode).
    /// Every album's tracks must remain strictly contiguous and ordered.
    func testReplaceRestoreThenShuffleAlbumsKeepsAlbumsContiguous() {
        var albumTracks: [Track] = []
        for albumIdx in 1...5 {
            for trackNum in 1...4 {
                albumTracks.append(makeTrack(
                    title: "A\(albumIdx)-T\(trackNum)",
                    artist: "Artist \(albumIdx)",
                    album: "Album \(albumIdx)",
                    trackNumber: trackNum
                ))
            }
        }
        let albumByID = Dictionary(uniqueKeysWithValues: albumTracks.map { ($0.id, $0) })
        let otherTrack = makeTrack(title: "Single", artist: "Other", album: "Other Album", trackNumber: 1)

        let manager = PlayQueueManager()
        manager.replaceQueue(albumTracks.map(\.id), startAt: 0, tracksByID: albumByID)
        let savedQueue = manager.snapshot()

        // Replace with another song, then clear — below the retention cap, metadata stays intact for Undo.
        manager.replaceQueue([otherTrack.id], startAt: 0, tracksByID: [otherTrack.id: otherTrack])
        manager.clear()

        // Undo restores the previous queue, then user turns on Shuffle Albums without hydrated `tracksByID`.
        manager.restore(from: savedQueue)
        manager.setShuffleMode(.albums, tracksByID: [:], seed: 42)

        XCTAssertEqual(manager.queue.count, 20)
        var seenAlbums: Set<String> = []
        var idx = 0
        while idx < manager.queue.count {
            let first = albumByID[manager.queue[idx]]!
            XCTAssertFalse(seenAlbums.contains(first.album), "Album '\(first.album)' split after Undo + Shuffle Albums")
            seenAlbums.insert(first.album)

            let slice = manager.queue[idx..<(idx + 4)].map { albumByID[$0]! }
            XCTAssertEqual(slice.map(\.album), Array(repeating: first.album, count: 4))
            XCTAssertEqual(slice.compactMap(\.trackNumber), [1, 2, 3, 4])
            idx += 4
        }
        XCTAssertEqual(seenAlbums.count, 5)
    }

    func testAlbumMetaCappedAboveRetentionLimitAndClearedOnClearMetadata() {
        let cap = PlayQueueManager.maxRetainedAlbumMetaCount
        let total = cap + 2_500
        var library: [Track] = []
        library.reserveCapacity(total)
        for i in 0..<total {
            library.append(makeTrack(
                title: "Track \(i)",
                artist: "Artist \(i / 10)",
                album: "Album \(i / 10)",
                trackNumber: (i % 10) + 1,
                isSkippedInAutomation: i % 500 == 0
            ))
        }

        let manager = PlayQueueManager()

        // 1. Feeding >cap tracks via updateTrackMetadata caps _albumMeta at maxRetainedAlbumMetaCount,
        //    while still recording _skippedInAutomationIDs for tracks beyond the cap.
        manager.updateTrackMetadata(library)
        XCTAssertEqual(manager.albumMetaCountForTesting, cap)

        // 2. Replacing with a >cap hydrated queue ingests active queue metadata,
        //    and subsequently replacing with a small queue prunes back to the small queue size.
        let largeByID = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        manager.replaceQueue(library.map(\.id), startAt: 0, tracksByID: largeByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, total)

        let smallBatch = Array(library[100..<120])
        let smallByID = Dictionary(uniqueKeysWithValues: smallBatch.map { ($0.id, $0) })
        manager.replaceQueue(smallBatch.map(\.id), startAt: 0, tracksByID: smallByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 20, "Stale >cap metadata must be pruned on replaceQueue")

        // 3. Below cap, clear() retains metadata for Undo; clearMetadata() ALWAYS clears to 0 (library switch).
        manager.clear()
        XCTAssertEqual(manager.albumMetaCountForTesting, 20, "clear() retains metadata below cap for Undo")

        manager.clearMetadata()
        XCTAssertEqual(manager.albumMetaCountForTesting, 0, "clearMetadata() must always empty _albumMeta")

        // 4. Skipped-in-automation ID recorded beyond cap (index cap + 500) survives clear() + clearMetadata().
        let skippedBeyondCap = library[cap + 500]
        XCTAssertTrue(skippedBeyondCap.isSkippedInAutomation)
        let normalA = library[cap + 501]
        let normalB = library[cap + 502]
        let testTracks = [normalA, skippedBeyondCap, normalB]
        let testByID = Dictionary(uniqueKeysWithValues: testTracks.map { ($0.id, $0) })

        manager.replaceQueue(testTracks.map(\.id), startAt: 0, tracksByID: testByID)
        manager.setShuffleMode(.tracks, tracksByID: testByID, seed: 7)
        XCTAssertFalse(
            manager.upcomingTrackIDs.contains(skippedBeyondCap.id),
            "Skipped-in-automation IDs beyond cap must survive clear() and clearMetadata()"
        )
    }

    func testAlbumShuffleRemainsContiguousAfterCapPruning() {
        let cap = PlayQueueManager.maxRetainedAlbumMetaCount
        var oldTracks: [Track] = []
        oldTracks.reserveCapacity(cap + 200)
        for i in 0..<(cap + 200) {
            oldTracks.append(makeTrack(title: "Old \(i)", artist: "Old Artist", album: "Old Album \(i / 5)", trackNumber: (i % 5) + 1))
        }
        var newTracks: [Track] = []
        for albumIdx in 1...4 {
            for trackNum in 1...4 {
                newTracks.append(makeTrack(
                    title: "New A\(albumIdx)-T\(trackNum)",
                    artist: "Artist \(albumIdx)",
                    album: "New Album \(albumIdx)",
                    trackNumber: trackNum,
                    isSkippedInAutomation: (albumIdx == 2 && trackNum == 3)
                ))
            }
        }

        let oldByID = Dictionary(uniqueKeysWithValues: oldTracks.map { ($0.id, $0) })
        let newByID = Dictionary(uniqueKeysWithValues: newTracks.map { ($0.id, $0) })

        let manager = PlayQueueManager()
        manager.replaceQueue(oldTracks.map(\.id), startAt: 0, tracksByID: oldByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, cap + 200)

        manager.replaceQueue(newTracks.map(\.id), startAt: 0, tracksByID: newByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 16, "Overflow metadata above cap must be pruned on replaceQueue")

        manager.setShuffleMode(.albums, tracksByID: newByID, seed: 42)
        XCTAssertEqual(manager.queue.count, 15)
        XCTAssertFalse(manager.queue.contains(newTracks[6].id))

        var seenAlbums: Set<String> = []
        var previousAlbum: String?
        var previousTrackNum = 0
        for id in manager.queue {
            let track = newByID[id]!
            if track.album != previousAlbum {
                XCTAssertFalse(seenAlbums.contains(track.album), "Album \(track.album) must stay contiguous")
                seenAlbums.insert(track.album)
                previousAlbum = track.album
                previousTrackNum = 0
            }
            let num = track.trackNumber ?? 0
            XCTAssertGreaterThan(num, previousTrackNum, "Tracks inside each shuffled album must stay ordered")
            previousTrackNum = num
        }
        XCTAssertEqual(seenAlbums.count, 4)
    }
}
