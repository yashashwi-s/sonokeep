import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Above 10,000 songs the library is not in memory. These tools read it from there and did nothing at all.
@MainActor
final class LargeLibraryToolsTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private var songs: [Track] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLargeTools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.volume = 0
        for (index, title) in ["Don’t Look: Back", "Night", "Don’t Look: Back (2014 Remaster)"].enumerated() {
            let url = folder.appendingPathComponent("\(index).wav")
            try TestFixtures.writeSilentWAV(to: url, durationSeconds: 1)
            songs.append(Track(
                filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
                durationSeconds: 1, isLossless: true, title: title, artists: ["Artist"],
                album: "Album \(index)", albumArtists: ["Artist"], trackNumber: 1
            ))
        }
        try await state.database.upsertTracks(songs)
        state.destination = .allTracks
        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty)
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func analyzed() async throws -> Set<UUID> {
        Set(try await state.database.fetchHarmonicAnalyses(trackIDs: songs.map(\.id)).keys)
    }

    /// Saving an edit of more than 500 songs or moving files reads the library again. The Tag Workbench, Genre Cleanup and
    /// the duplicates were taken down for it, and the patterns typed and copies chosen there were gone.
    func testAnOpenToolKeepsItsSongsWhileTheLibraryIsReadAgain() async throws {
        state.destination = .tagWorkbench
        await state.ensureAllTracksHydratedIfNeeded()
        XCTAssertEqual(state.allTracks.count, 3)
        var shown: [Int] = []
        let watch = state.$allTracks.dropFirst().sink { shown.append($0.count) }
        defer { watch.cancel() }

        var edited = songs[0]
        edited.title = "New"
        try await state.database.upsertTracks([edited])
        await state.reloadTracksFromDatabase()

        XCTAssertFalse(shown.contains(0), "The page was taken down")
        XCTAssertEqual(state.tracksByID[edited.id]?.title, "New")
        XCTAssertTrue(state.allTracks.contains { $0.title == "New" })

        // Pages that read the database themselves let the songs go, as before.
        state.destination = .allTracks
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.allTracks.isEmpty)
    }

    func testKeysAreFoundForTheQueueAndForTheLibrary() async throws {
        state.analyzeMissingHarmonicTracks(ids: [songs[1].id, songs[1].id])
        XCTAssertTrue(state.isAnalyzingHarmonicLibrary)
        await eventually { !self.state.isAnalyzingHarmonicLibrary }
        let first = try await analyzed()
        XCTAssertEqual(first, [songs[1].id], "Only the songs asked for")

        state.analyzeMissingHarmonicTracks()
        await eventually { !self.state.isAnalyzingHarmonicLibrary }
        let all = try await analyzed()
        XCTAssertEqual(all, Set(songs.map(\.id)))
    }

    func testTheKeyDialCountsTheWholeLibrary() async throws {
        let am = try XCTUnwrap(HarmonicKey.parse("8A")), cMajor = try XCTUnwrap(HarmonicKey.parse("8B"))
        var tagged = songs
        tagged[0].musicalKey = "8A"
        tagged[1].musicalKey = "Am"
        try await state.database.upsertTracks(tagged)
        func measured(_ song: Track, _ confidence: Double) -> TrackHarmonicAnalysis {
            TrackHarmonicAnalysis(
                trackID: song.id, fileSize: 1, modificationTime: 1, key: cMajor, confidence: confidence,
                secondKey: nil, tuningCents: 0, bpm: nil, bpmConfidence: 0
            )
        }
        // A sure measurement wins over the tag, an unsure one does not, and counts where there is no tag.
        try await state.database.upsertHarmonicAnalyses([measured(songs[0], 0.9), measured(songs[1], 0.1), measured(songs[2], 0.1)])
        let counts = await state.libraryHarmonicKeyCounts()
        XCTAssertEqual(counts, [am: 1, cMajor: 2])
    }

    func testAScriptGetsTheNumberOfSongsInASmartPlaylist() async throws {
        let all = SmartPlaylist(name: "All")
        state.smartPlaylists = [all]
        XCTAssertEqual(state.scriptCount(of: all), 3)
        XCTAssertEqual(state.scriptCount(of: all), 3)
        try await state.database.deleteTracks(ids: [songs[0].id])
        XCTAssertEqual(state.scriptCount(of: all), 2, "The count of before the change was kept")
    }

    func testOtherEditionsAreFound() async throws {
        let found = await state.editionCandidates(for: songs[0])
        XCTAssertEqual(found.map(\.track.id), [songs[2].id])
    }

    func testFilesAreCheckedForDamage() async throws {
        let checked = await state.runVaultIntegrityScan(limit: 10)
        XCTAssertEqual(Set(checked.map(\.trackID)), Set(songs.map(\.id)))
        XCTAssertFalse(state.isRunningVaultIntegrityScan)
    }

    /// ⌘K starts the check before the page has loaded the songs.
    func testTheHealthCheckLooksAtTheWholeLibrary() async throws {
        state.latestHealthReport = nil
        state.runHealthScan()
        await eventually { !self.state.isHealthScanning }
        XCTAssertEqual(state.latestHealthReport?.scannedTrackCount, songs.count)
    }

    func testNeedleDropFindsSongs() async throws {
        state.displayedTracks = []
        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertEqual(Set(state.queueManager.queue), Set(songs.map(\.id)))
        state.stopNeedleDrop()
    }

    /// Without key and tempo nobody knows whether two songs go together, so the queue must not call them "workable".
    func testUnknownKeysAreNotCalledWorkable() {
        func profile(_ bpm: Double?) -> HarmonicTrackProfile {
            HarmonicTrackProfile(trackID: UUID(), key: nil, keyConfidence: 0, tuningCents: 0, bpm: bpm, bpmConfidence: 0, energy: 0.5)
        }
        XCTAssertFalse(FlowStripView.isKnown(HarmonicFlowPlanner.transition(from: profile(nil), to: profile(120))))
        XCTAssertTrue(FlowStripView.isKnown(HarmonicFlowPlanner.transition(from: profile(120), to: profile(121))))
    }
}
