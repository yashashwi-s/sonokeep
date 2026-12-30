import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// During a first scan the window stood still again and again, because the lists were made anew every second, however long that took.
@MainActor
final class ScanPaceTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testThePauseGrowsWithTheWorkAndHasAnEnd() {
        let pace = ScanPace()
        XCTAssertFalse(pace.isDue(after: 0.8, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 0.9, shortest: 0.9))

        pace.finished(work: 0.01)
        XCTAssertTrue(pace.isDue(after: 0.9, shortest: 0.9), "a small library shows its songs as often as before")
        pace.finished(work: 0.25)
        XCTAssertFalse(pace.isDue(after: 1.9, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 2, shortest: 0.9))
        pace.finished(work: 60)
        XCTAssertFalse(pace.isDue(after: ScanPace.longestPause - 0.1, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: ScanPace.longestPause, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 0, shortest: 0), "without a pause every batch is shown")
    }

    func testTheNextSongsWaitUntilTheLastOnesAreOnScreen() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let pace = ScanPace()
        let (listIsMade, makeList) = AsyncStream.makeStream(of: Void.self)
        pace.show(in: state) { state.filterTask = Task { for await _ in listIsMade { return } } }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(pace.isDue(after: ScanPace.longestPause, shortest: 0.05), "the list was not there yet")
        XCTAssertTrue(pace.isDue(after: 60, shortest: 0.05), "but it does not wait for ever")
        makeList.yield()
        let isDue = await eventually { pace.isDue(after: ScanPace.longestPause, shortest: 0.05) }
        XCTAssertTrue(isDue)
    }

    /// Every time songs are shown the main thread is kept busy here, as a library of many thousand songs does it.
    func testASlowWindowIsMadeAnewLessOftenAndShowsEverySongInTheEnd() async throws {
        let count = 240
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        for number in 1...count {
            try TestFixtures.writeTaggedWAV(
                to: music.appendingPathComponent(String(format: "%03d.wav", number)), title: String(format: "Song %03d", (number * 77) % 241),
                artist: "Artist \(number % 9)", album: "Album \(number % 20)", year: 2_000, trackNumber: number % 12 + 1
            )
        }
        let state = AppState(appDataDirectory: folder.appendingPathComponent("App"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.destination = .allTracks
        let second = state.makeSecondaryBrowserState()
        let source = LibrarySource(name: "Music", rootPath: music.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]

        let work = 0.1
        var shown: [(songs: Int, at: Double)] = []
        var chosen: Set<UUID> = []
        let watching = state.$allTracks.dropFirst().sink { songs in
            guard state.isScanning, !songs.isEmpty else { return }
            shown.append((songs.count, CFAbsoluteTimeGetCurrent()))
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            while Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) < work * 1_000_000_000 {}
            if chosen.isEmpty {
                chosen = [songs[0].id, songs[1].id]
                state.selectedTrackIDs = chosen
                let loved = songs[1].id
                Task { await state.setTrackLoved(trackID: loved, isLoved: true) }
            }
        }
        defer { watching.cancel() }
        let config = ScanStreamingConfiguration(firstBatchSize: 5, subsequentBatchSize: 5, uiRefreshThrottleSeconds: 0.01)
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)

        // The first songs at once. After that the pauses, except before the last songs and the edit of a person.
        XCTAssertEqual(shown.first?.songs, 5)
        let growing = shown.enumerated().filter { $0.offset == 0 || $0.element.songs > shown[$0.offset - 1].songs }.map(\.element)
        for (before, after) in zip(growing, growing.dropFirst()).dropLast() {
            XCTAssertGreaterThanOrEqual(after.at - before.at, work * ScanPace.pausePerSecondOfWork * 0.8, "\(growing)")
        }
        let isMade = await eventually { state.displayedTracks.count == count && second.displayedTracks.count == count }
        XCTAssertTrue(isMade, "\(state.displayedTracks.count), \(second.displayedTracks.count)")

        // Exactly what the library holds, as after a start of the app.
        XCTAssertEqual(state.selectedTrackIDs, chosen)
        XCTAssertEqual(state.libraryStats.totalTracks, count)
        let songs = state.displayedTracks, others = second.displayedTracks
        let saved = try await state.database.fetchAllTracks()
        XCTAssertEqual(Set(songs.map(\.id)), Set(saved.map(\.id)))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0.isLoved) }), state.tracksByID.mapValues(\.isLoved))
        XCTAssertEqual(songs.filter(\.isLoved).count, 1)
        await state.reloadTracksFromDatabase()
        await state.finishMakingLists()
        XCTAssertEqual(state.displayedTracks.map(\.id), songs.map(\.id))
        XCTAssertEqual(others.map(\.id), songs.map(\.id))
    }

    /// The sidebar asks after every batch whether there is classical music. Only the new songs are looked at.
    func testTheClassicalPageComesWithTheFirstClassicalSongAndGoesWithTheLast() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        XCTAssertFalse(state.hasClassicalTracks)
        var songs = MacRobot.songs(6)
        for index in songs.indices { songs[index].composers = []; songs[index].work = nil; songs[index].genres = ["Rock"] }
        state.publishIncrementalScanBatch(Array(songs[..<3]), refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertFalse(state.hasClassicalTracks)
        songs[4].genres = ["Neo-Classical"]
        state.publishIncrementalScanBatch(Array(songs[3...]), refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertTrue(state.hasClassicalTracks)
        state.publishIncrementalScanBatch([songs[0]], refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertTrue(state.hasClassicalTracks)
        songs[4].genres = ["Rock"]
        state.applyUpsertedTracks([songs[4]])
        XCTAssertFalse(state.hasClassicalTracks)
        songs[0].composers = ["Bach"]
        state.applyUpsertedTracks([songs[0]])
        XCTAssertTrue(state.hasClassicalTracks)
        state.applyDeletedTrackIDs([songs[0].id])
        XCTAssertFalse(state.hasClassicalTracks)
    }
}
