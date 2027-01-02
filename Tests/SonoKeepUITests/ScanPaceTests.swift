import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// During a first scan the window stood still again and again, because the lists were made anew every second, however long that took.
@MainActor
final class ScanPaceTests: XCTestCase {
    private var folder: URL!

    @MainActor private final class ListBeingMade {
        var isMade: CheckedContinuation<Void, Never>?
    }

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
        let list = ListBeingMade()
        pace.show(in: state) { state.filterTask = Task { await withCheckedContinuation { list.isMade = $0 } } }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(pace.isDue(after: ScanPace.longestPause, shortest: 0.05), "the list was not there yet")
        XCTAssertTrue(pace.isDue(after: 60, shortest: 0.05), "but it does not wait for ever")
        list.isMade?.resume()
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
        var shown: [Int] = []
        var chosen: Set<UUID> = []
        let watching = state.$allTracks.dropFirst().sink { songs in
            guard state.isScanning, !songs.isEmpty else { return }
            if songs.count > shown.last ?? 0 { shown.append(songs.count) }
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
        let start = CFAbsoluteTimeGetCurrent()
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)
        let took = CFAbsoluteTimeGetCurrent() - start

        // The first songs at once and the last ones at the end. In between only as often as the pauses let it.
        XCTAssertEqual(shown.first, 5)
        XCTAssertEqual(shown.last, count)
        XCTAssertLessThanOrEqual(Double(shown.count), took / (work * ScanPace.pausePerSecondOfWork) + 2, "\(shown) in \(took) s")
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

    /// Publishing a batch of new songs into a 10,000-song library appends directly without scanning all existing tracks,
    /// while updating an existing song still replaces it in place.
    func testPublishIncrementalScanBatchFastAppendAndInPlaceUpdate() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let initial = MacRobot.songs(10_000)
        state.applyUpsertedTracks(initial)
        await state.finishMakingLists()

        state.isScanning = true
        let added = (0..<500).map { i in
            Track(filePath: "/New/\(i).wav", format: .wav, title: "New \(i)", artists: ["New Artist"], album: "New Album")
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        state.publishIncrementalScanBatch(added, refreshedStats: nil, isFirstPlayableBatch: false)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1_000.0
        state.isScanning = false
        await state.finishMakingLists()

        XCTAssertEqual(state.allTracks.count, 10_500)
        XCTAssertEqual(state.tracksByID.count, 10_500)
        XCTAssertEqual(state.displayedTracks.count, 10_500)
        XCTAssertLessThan(elapsedMs, 50.0, "Appending 500 new scan tracks took \(elapsedMs) ms on main thread")

        // Mixed batch: update an existing track AND add a new one -> existing must be replaced in place (no duplicate).
        var updated = initial[42]
        updated.title = "Renamed Track 42"
        let extra = Track(filePath: "/Extra/1.wav", format: .wav, title: "Extra 1", artists: ["A"], album: "B")
        state.publishIncrementalScanBatch([updated, extra], refreshedStats: nil, isFirstPlayableBatch: false)
        await state.finishMakingLists()

        XCTAssertEqual(state.allTracks.count, 10_501)
        XCTAssertEqual(state.tracksByID[updated.id]?.title, "Renamed Track 42")
        XCTAssertEqual(state.allTracks.filter { $0.id == updated.id }.map(\.title), ["Renamed Track 42"])
        XCTAssertEqual(state.tracksByID[extra.id]?.title, "Extra 1")
    }

    /// Crossing `virtualizationThreshold` mid-scan enters virtualized mode immediately, keeps playing/queued/selected tracks intact,
    /// and yields the exact same ordered track list after scan completion, Cancel, and a second scan.
    func testScanCrossingVirtualizationThresholdPreservesPlaybackOrderCancelAndSecondScan() async throws {
        let count = 160
        let music = folder.appendingPathComponent("VirtMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        for number in 1...count {
            try TestFixtures.writeTaggedWAV(
                to: music.appendingPathComponent(String(format: "%03d.wav", number)),
                title: String(format: "Song %03d", (number * 37) % 161),
                artist: "Artist \(number % 8)",
                album: String(format: "Album %02d", number % 16),
                year: 2005,
                trackNumber: (number % 10) + 1
            )
        }

        let appDir = folder.appendingPathComponent("VirtApp", isDirectory: true)
        let state = AppState(appDataDirectory: appDir, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        defer { state.database.closeSynchronously() }
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.virtualizationThreshold = 60
        state.destination = .allTracks

        let source = LibrarySource(name: "VirtMusic", rootPath: music.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]

        var enteredVirtMidScan = false
        var playingTrackID: UUID?
        var selectedID: UUID?
        let watch = state.$libraryDataRevision.dropFirst().sink { _ in
            guard state.isScanning else { return }
            if playingTrackID == nil, let first = state.allTracks.first {
                playingTrackID = first.id
                selectedID = first.id
                state.currentTrack = first
                state.selectedTrackIDs = [first.id]
                state.queueManager.replaceQueue([first.id], startAt: 0, tracksByID: state.tracksByID)
                state.syncQueueSnapshot()
            }
            if state.isVirtualizedLibraryMode && state.allTracks.isEmpty {
                enteredVirtMidScan = true
            }
        }
        defer { watch.cancel() }

        let config = ScanStreamingConfiguration(firstBatchSize: 20, subsequentBatchSize: 20, uiRefreshThrottleSeconds: 0.0)
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)
        await state.finishMakingLists()

        XCTAssertTrue(enteredVirtMidScan, "Scan must switch to virtualized mode as soon as totalTracks crosses virtualizationThreshold")
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertEqual(state.libraryStats.totalTracks, count)
        XCTAssertEqual(state.virtualizedRowCount, count)
        // Playing song, queue, and selection survived the mid-scan virtualization switch intact.
        XCTAssertNotNil(playingTrackID)
        XCTAssertEqual(state.currentTrack?.id, playingTrackID)
        XCTAssertEqual(state.queueTrackIDs, playingTrackID.map { [$0] } ?? [])
        XCTAssertEqual(state.selectedTrackIDs, selectedID.map { [$0] } ?? [])
        if let pid = playingTrackID {
            XCTAssertNotNil(state.resolvedTrackCache[pid])
            XCTAssertNotNil(state.queueTracksByID[pid])
        }

        // Exact order in virtualized table matches database sort order.
        let orderedAfterScan1 = try await state.virtualizedTrackStore.orderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        let dbOrdered1 = try await state.database.fetchOrderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        XCTAssertEqual(orderedAfterScan1.count, count)
        XCTAssertEqual(orderedAfterScan1, dbOrdered1)

        // Second scan after adding 25 new songs: exact same order and count, zero duplicates.
        for number in (count + 1)...(count + 25) {
            try TestFixtures.writeTaggedWAV(
                to: music.appendingPathComponent(String(format: "%03d.wav", number)),
                title: String(format: "Song %03d", number),
                artist: "Artist \(number % 8)",
                album: String(format: "Album %02d", number % 16),
                year: 2005,
                trackNumber: (number % 10) + 1
            )
        }
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)
        await state.finishMakingLists()

        XCTAssertEqual(state.libraryStats.totalTracks, count + 25)
        XCTAssertEqual(state.virtualizedRowCount, count + 25)
        let orderedAfterScan2 = try await state.virtualizedTrackStore.orderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        let dbOrdered2 = try await state.database.fetchOrderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        XCTAssertEqual(orderedAfterScan2.count, count + 25)
        XCTAssertEqual(orderedAfterScan2, dbOrdered2)

        // Cancel mid-scan on a fresh folder: stops cleanly and visible rows match DB exactly.
        let cancelMusic = folder.appendingPathComponent("CancelMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: cancelMusic, withIntermediateDirectories: true)
        for number in 1...120 {
            try TestFixtures.writeTaggedWAV(
                to: cancelMusic.appendingPathComponent(String(format: "%03d.wav", number)),
                title: String(format: "CancelSong %03d", number),
                artist: "CancelArtist \(number % 5)",
                album: "CancelAlbum \(number % 6)",
                year: 2010,
                trackNumber: number
            )
        }
        let cancelSource = LibrarySource(name: "CancelMusic", rootPath: cancelMusic.path, isOnline: true)
        try await state.database.upsertSource(cancelSource)
        state.sources.append(cancelSource)
        let stopTask = Task { @MainActor in
            while !state.isScanning && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            try? await Task.sleep(for: .milliseconds(25))
            state.runningWork.stopAll()
        }
        await state.scanSource(cancelSource, isMacAppStore: false, streamingConfig: config)
        stopTask.cancel()
        await state.finishMakingLists()

        let statsAfterCancel = try await state.database.fetchLibraryStats()
        XCTAssertEqual(state.libraryStats.totalTracks, statsAfterCancel.totalTracks)
        XCTAssertEqual(state.virtualizedRowCount, statsAfterCancel.totalTracks)
        let orderedAfterCancel = try await state.virtualizedTrackStore.orderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        let dbOrderedCancel = try await state.database.fetchOrderedTrackIDs(
            query: "", sourceID: nil, sort: state.sortSpec, onlineOnly: false, virtualTags: state.virtualTags
        )
        XCTAssertEqual(orderedAfterCancel, dbOrderedCancel)
    }
}
