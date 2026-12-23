import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore

final class CoreSafetyFixesTests: XCTestCase {

    func testVacuumRebuildsFTSIndexAndPreservesSearch() async throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SonoKeepVacuumTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        // Insert tracks, delete early ones so VACUUM compacts/reassigns tracks.rowid values
        let t1 = Track(filePath: "/music/01.flac", title: "Alpha Overture", artists: ["Composer Alpha"], album: "First Album")
        let t2 = Track(filePath: "/music/02.flac", title: "Beta Nocturne", artists: ["Composer Beta"], album: "Second Album")
        let t3 = Track(filePath: "/music/03.flac", title: "Gamma Finale", artists: ["Composer Gamma"], album: "Third Album")
        let t4 = Track(filePath: "/music/04.flac", title: "Delta Symphony", artists: ["Composer Delta"], album: "Fourth Album")
        try await db.upsertTracks([t1, t2, t3, t4])

        try await db.deleteTracks(ids: [t1.id, t2.id])
        try await db.vacuum()

        let gammaResults = try await db.searchTracks(query: "Gamma")
        XCTAssertEqual(gammaResults.map(\.id), [t3.id], "FTS5 search must find remaining tracks after VACUUM compacts rowids")

        let deltaResults = try await db.searchTracks(query: "Delta")
        XCTAssertEqual(deltaResults.map(\.id), [t4.id])

        let deletedResults = try await db.searchTracks(query: "Alpha")
        XCTAssertTrue(deletedResults.isEmpty)

        await db.close()
    }

    func testFetchTracksByFilePathReturnsAllCueTracks() async throws {
        let db = try LibraryDatabase.inMemory()
        let imagePath = "/music/Album/concert.flac"

        let cue1 = Track(
            filePath: imagePath,
            cueSheetPath: "/music/Album/concert.cue",
            cueTrackNumber: 1,
            cueStartSeconds: 0,
            cueEndSeconds: 180,
            title: "Movement I"
        )
        let cue2 = Track(
            filePath: imagePath,
            cueSheetPath: "/music/Album/concert.cue",
            cueTrackNumber: 2,
            cueStartSeconds: 180,
            cueEndSeconds: 400,
            title: "Movement II"
        )
        let other = Track(filePath: "/music/Other/song.flac", title: "Standalone")
        try await db.upsertTracks([cue2, cue1, other])

        let fetched = try await db.fetchTracks(filePath: imagePath)
        XCTAssertEqual(fetched.count, 2)
        XCTAssertEqual(fetched.map(\.cueTrackNumber), [1, 2])
        XCTAssertEqual(fetched.map(\.title), ["Movement I", "Movement II"])
    }

    func testUpdateWaveformOnlyModifiesWaveformBlob() async throws {
        let db = try LibraryDatabase.inMemory()
        let track = Track(
            filePath: "/music/track.flac",
            title: "Original Title",
            artists: ["Artist"],
            rating: 40,
            playCount: 3
        )
        try await db.upsertTrack(track)

        // Simulate user changing rating concurrently while a late waveform scan finishes
        try await db.setRating(trackID: track.id, rating: 100)
        try await db.recordPlay(trackID: track.id, completed: true, durationPlayed: 120)

        let expectedPeaks: [Float] = [0.1, 0.45, 0.9, 0.25]
        let peakBlob = try XCTUnwrap(LibraryDatabase.encodeWaveform(expectedPeaks))
        try await db.updateWaveform(trackID: track.id, peaks: peakBlob)

        let reloadedOpt = try await db.fetchTrack(id: track.id)
        let reloaded = try XCTUnwrap(reloadedOpt)
        XCTAssertEqual(reloaded.rating, 100, "updateWaveform must NOT overwrite user rating")
        XCTAssertEqual(reloaded.playCount, 4, "updateWaveform must NOT overwrite playCount")
        XCTAssertEqual(reloaded.title, "Original Title")
        XCTAssertEqual(reloaded.waveformPeaks.count, expectedPeaks.count)
        for (actual, expected) in zip(reloaded.waveformPeaks, expectedPeaks) {
            XCTAssertEqual(actual, expected, accuracy: 0.0001)
        }
    }

    func testDeleteTracksCleansUpManualPlaylistOrphans() async throws {
        let db = try LibraryDatabase.inMemory()
        let t1 = Track(filePath: "/music/a.flac", title: "Keep Me")
        let t2 = Track(filePath: "/music/b.flac", title: "Delete Me")
        try await db.upsertTracks([t1, t2])

        let playlist = ManualPlaylist(name: "Favorites", trackIDs: [t1.id, t2.id])
        try await db.upsertManualPlaylist(playlist)

        try await db.deleteTrack(id: t2.id)

        let reloadedOpt = try await db.fetchManualPlaylist(id: playlist.id)
        let reloaded = try XCTUnwrap(reloadedOpt)
        XCTAssertEqual(reloaded.trackIDs, [t1.id], "Deleted track IDs must be pruned from manual_playlist_tracks")
    }

    func testPlayQueueManagerRemovingCurrentItemDoesNotSkipNext() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()

        // Case 1: Removing middle current item (index 1 = B)
        let manager = PlayQueueManager()
        manager.replaceQueue([a, b, c, d], startAt: 1)
        XCTAssertEqual(manager.currentTrackID, b)

        manager.remove(at: 1)
        XCTAssertEqual(manager.queue, [a, c, d])
        XCTAssertEqual(manager.currentIndex, 0)
        XCTAssertEqual(manager.nextTrack(), c, "nextTrack() must advance to C instead of skipping to D")
        XCTAssertEqual(manager.nextTrack(), d)

        // Case 2: Removing index 0 current item (A) detaches currentIndex so nextTrack() starts at B
        let manager2 = PlayQueueManager()
        manager2.replaceQueue([a, b, c], startAt: 0)
        XCTAssertEqual(manager2.currentTrackID, a)

        manager2.remove(at: 0)
        XCTAssertEqual(manager2.queue, [b, c])
        XCTAssertNil(manager2.currentIndex)
        XCTAssertEqual(manager2.upcomingTrackIDs, [b, c])
        XCTAssertEqual(manager2.nextTrack(), b, "nextTrack() must play B after removing index 0")
        XCTAssertEqual(manager2.nextTrack(), c)

        // Case 3: Removing multiple indices including current item ([1, 2] = B, C while playing C)
        let manager3 = PlayQueueManager()
        manager3.replaceQueue([a, b, c, d], startAt: 2)
        manager3.remove(atOffsets: IndexSet([1, 2]))
        XCTAssertEqual(manager3.queue, [a, d])
        XCTAssertEqual(manager3.currentIndex, 0)
        XCTAssertEqual(manager3.nextTrack(), d)
    }

    /// Quitting while the library is being written used to free the connection under the running write.
    func testClosingWaitsForTheWriteInProgress() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepClose-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: url)
        let song = Track(filePath: "/music/last.flac", title: "Written while quitting")

        let hasStarted = DispatchSemaphore(value: 0)
        let writing = Task { try await db.writeSlowly(song, hasStarted: hasStarted) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                hasStarted.wait()
                db.closeSynchronously()
                done.resume()
            }
        }
        try await writing.value

        do {
            _ = try await db.fetchTrackCount()
            XCTFail("A closed library must say so")
        } catch {}
        let reopened = try LibraryDatabase(url: url)
        let titles = try await reopened.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles, [song.title])
        await reopened.close()
    }

    func testInvalidRegexSearchCachesFailureCleanly() {
        let invalidQuery = SearchQueryParser.parse("title:/[unclosed/")
        let sample = Track(filePath: "/music/test.flac", title: "Sample Track")
        for _ in 0..<100 {
            XCTAssertFalse(invalidQuery.matches(track: sample))
        }
    }

    func testReDoSCatastrophicBacktrackingPatternsRejectedInstantly() {
        let evilInput = String(repeating: "a", count: 100) + "!"
        let sample = Track(filePath: "/music/redos.flac", title: evilInput, artists: [evilInput])
        let maliciousPatterns = [
            "/(a+)+$/",
            "/([a-zA-Z]+)*$/",
            "/(a|aa)+$/",
            "/(a{1,5}){2,}$/",
            "/(a+)\\1+/"
        ]

        let start = CFAbsoluteTimeGetCurrent()
        for pat in maliciousPatterns {
            let parsed = SearchQueryParser.parse("title:\(pat)")
            XCTAssertFalse(parsed.matches(track: sample), "Malicious ReDoS pattern \(pat) must not match or hang")
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertLessThan(elapsedMs, timeLimit(50), "ReDoS guard took \(elapsedMs) ms (must complete instantly)")

        // Legitimate search regexes must continue to work cleanly.
        let safeQuery = SearchQueryParser.parse(#"title:/^(Blue|Kind)\s+\w+/i"#)
        let jazzTrack = Track(filePath: "/music/blue.flac", title: "Blue in Green")
        XCTAssertTrue(safeQuery.matches(track: jazzTrack))
    }

    func testIsBooleanPrefixAliases() {
        let hiRes = Track(filePath: "/music/hi.flac", isLossless: true, isHiRes: true, title: "Hi", isLoved: true)
        let redbook = Track(filePath: "/music/rb.flac", isLossless: true, isHiRes: false, title: "RB")
        XCTAssertTrue(SearchQueryParser.parse("is:hires").matches(track: hiRes))
        XCTAssertFalse(SearchQueryParser.parse("is:hires").matches(track: redbook))
        XCTAssertTrue(SearchQueryParser.parse("is:loved").matches(track: hiRes))
        XCTAssertFalse(SearchQueryParser.parse("is:loved").matches(track: redbook))
    }

    /// What people read must never be a code, a path or the system's own technical sentence.
    func testErrorTextsAreReadable() {
        func shown(_ error: Error, nearby: Bool = false) -> String {
            UserFacingErrorFormatter.format(error, fallback: "FALLBACK", nearbyDevice: nearby)
        }
        XCTAssertEqual(shown(NSError(domain: "com.apple.coreaudio.avfaudio", code: 2003334207)), "FALLBACK")
        enum Unnamed: Error { case one }
        XCTAssertEqual(shown(Unnamed.one), "FALLBACK")
        XCTAssertEqual(shown(NSError(domain: "x.y", code: 1, userInfo: [NSLocalizedDescriptionKey: "The song is empty."])), "The song is empty.")

        // Sentences written for people stay, fragments and system names go.
        let newer = "This library was made by a newer version of SonoKeep. Update SonoKeep to open it. Nothing in it was changed."
        XCTAssertEqual(shown(SonoKeepError.databaseError(newer)), newer)
        XCTAssertEqual(shown(SonoKeepError.databaseError("no such column: x")), "FALLBACK")
        XCTAssertFalse(shown(SonoKeepError.unsupportedFormat("DSF is not supported by CoreAudio ExtAudioFile.")).contains("CoreAudio"))
        XCTAssertFalse(shown(SonoKeepError.audioEngineError("AudioOutputUnitStart failed (OSStatus -50)")).contains("OSStatus"))

        // A refused key is not a missing internet connection.
        XCTAssertTrue(shown(SonoKeepError.networkError("Discogs search failed with HTTP 401")).contains("key"))
        XCTAssertTrue(shown(SonoKeepError.networkError("search failed with HTTP 429")).contains("busy"))
        XCTAssertTrue(shown(URLError(.cannotFindHost)).contains("internet"))
        XCTAssertTrue(shown(URLError(.cannotFindHost), nearby: true).contains("Wi-Fi"))
    }
}

private extension LibraryDatabase {
    /// Holds the connection long enough for a close to come in between, as a slow disk does.
    func writeSlowly(_ track: Track, hasStarted: DispatchSemaphore) throws {
        let handle = try requireHandle()
        hasStarted.signal()
        Thread.sleep(forTimeInterval: 0.2)
        try Self.executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        try Self.executeRaw(handle, sql: "COMMIT;")
        try upsertTracks([track])
    }
}
