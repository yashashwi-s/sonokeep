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

    func testAlbumMetaBoundedToActiveQueueAndClearedOnClearAndClearMetadata() {
        let manager = PlayQueueManager()

        // 1. Feeding library tracks while queue is empty must NOT grow _albumMeta,
        //    yet MUST still record _skippedInAutomationIDs.
        var library: [Track] = []
        library.reserveCapacity(500)
        for i in 0..<500 {
            library.append(makeTrack(
                title: "Track \(i)",
                artist: "Artist \(i / 10)",
                album: "Album \(i / 10)",
                trackNumber: (i % 10) + 1,
                isSkippedInAutomation: i % 50 == 0
            ))
        }
        manager.updateTrackMetadata(library)
        XCTAssertEqual(manager.albumMetaCountForTesting, 0, "Empty queue must keep _albumMeta empty")

        // 2. Replacing queue with 100 tracks populates _albumMeta for those 100 tracks only.
        let firstBatch = Array(library[0..<100])
        let firstByID = Dictionary(uniqueKeysWithValues: firstBatch.map { ($0.id, $0) })
        manager.replaceQueue(firstBatch.map(\.id), startAt: 0, tracksByID: firstByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 100)

        // Updating full library metadata while 100 tracks are queued must keep _albumMeta bounded to 100.
        manager.updateTrackMetadata(library)
        XCTAssertEqual(manager.albumMetaCountForTesting, 100)

        // 3. Replacing queue with 10 tracks prunes stale 90+ entries from _albumMeta.
        let secondBatch = Array(library[200..<210])
        let secondByID = Dictionary(uniqueKeysWithValues: secondBatch.map { ($0.id, $0) })
        manager.replaceQueue(secondBatch.map(\.id), startAt: 0, tracksByID: secondByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 10)

        // 4. clearMetadata() clears _albumMeta while keeping _skippedInAutomationIDs intact.
        manager.clearMetadata()
        XCTAssertEqual(manager.albumMetaCountForTesting, 0)

        // Verify skipped-in-automation IDs survived clearMetadata() AND clear().
        let skippedTrack = library[50] // index 50 -> isSkippedInAutomation == true
        let normalTracks = [library[51], library[52], library[53]]
        let testTracks = [normalTracks[0], skippedTrack, normalTracks[1], normalTracks[2]]
        let testByID = Dictionary(uniqueKeysWithValues: testTracks.map { ($0.id, $0) })

        manager.clear()
        XCTAssertEqual(manager.albumMetaCountForTesting, 0)

        manager.replaceQueue(testTracks.map(\.id), startAt: 0, tracksByID: testByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 4)
        manager.setShuffleMode(.tracks, tracksByID: testByID, seed: 7)
        XCTAssertFalse(
            manager.upcomingTrackIDs.contains(skippedTrack.id),
            "clear() and clearMetadata() must preserve _skippedInAutomationIDs"
        )
    }

    func testAlbumShuffleRemainsContiguousAfterQueueReplacementAndMetadataPruning() {
        var oldTracks: [Track] = []
        for i in 0..<40 {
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
        XCTAssertEqual(manager.albumMetaCountForTesting, 40)

        manager.replaceQueue(newTracks.map(\.id), startAt: 0, tracksByID: newByID)
        XCTAssertEqual(manager.albumMetaCountForTesting, 16, "Old queue metadata must be pruned on replaceQueue")

        manager.setShuffleMode(.albums, tracksByID: newByID, seed: 42)
        // 16 tracks minus 1 skipped track = 15 tracks
        XCTAssertEqual(manager.queue.count, 15)
        XCTAssertFalse(manager.queue.contains(newTracks[6].id)) // album 2, track 3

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
