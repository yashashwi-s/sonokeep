import AppKit
import Combine
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeepUI

@MainActor
final class PlayWhileScanningAndStartingViewPickerTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepStreamPickerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func writeMinimalWAV(
        to url: URL,
        title: String,
        artist: String,
        album: String,
        trackNumber: Int = 1,
        year: Int = 2021
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 4_410 // 0.1 s
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(Data(count: dataSize))

        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            durationSeconds: 0.1,
            isLossless: true,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Jazz"],
            trackNumber: trackNumber,
            discNumber: 1,
            year: year
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: []
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    private func populateMusicFolder(at dir: URL, trackCount: Int) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...trackCount {
            let albumIndex = ((i - 1) / 5) + 1
            let fileURL = dir.appendingPathComponent(String(format: "%03d Track.wav", i))
            try writeMinimalWAV(
                to: fileURL,
                title: "Stream Track \(i)",
                artist: "Artist \(albumIndex)",
                album: "Album \(albumIndex)",
                trackNumber: ((i - 1) % 5) + 1,
                year: 2010 + (albumIndex % 10)
            )
        }
    }

    // MARK: - Phase 2 Item 3: Play while it scans

    func testScanSourcePublishesFirstBatchProgressivelyAndClosesOnboardingBeforeCompletion() async throws {
        let musicDir = tempDir.appendingPathComponent("StreamMusic", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 55)

        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("Data1"), inMemory: true)
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.activeSheet = .onboarding

        var midScanTrackCounts: [Int] = []
        var onboardingClosedDuringScan = false

        let cancellable = state.$allTracks.sink { tracks in
            guard state.isScanning, !tracks.isEmpty else { return }
            midScanTrackCounts.append(tracks.count)
            if state.activeSheet != .onboarding {
                onboardingClosedDuringScan = true
            }
        }
        defer { cancellable.cancel() }

        let source = LibrarySource(name: "StreamMusic", rootPath: musicDir.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]

        let config = ScanStreamingConfiguration(
            firstBatchSize: 20,
            subsequentBatchSize: 20,
            uiRefreshThrottleSeconds: 0.0
        )
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)

        XCTAssertFalse(state.isScanning)
        XCTAssertEqual(state.allTracks.count, 55)
        XCTAssertTrue(
            midScanTrackCounts.contains(where: { $0 >= 20 && $0 < 55 }),
            "Expected progressive first batch (< 55 tracks) to publish while scan is still running; got counts: \(midScanTrackCounts)"
        )
        XCTAssertTrue(
            onboardingClosedDuringScan,
            "Expected .onboarding sheet to close automatically on the first playable batch while scanning continues"
        )
        XCTAssertNil(state.activeSheet)
        XCTAssertTrue(state.preferences.hasCompletedOnboarding)
    }

    func testIncrementalScanBatchRefreshesPreserveSelectionPlaybackAndQueue() async throws {
        let musicDir = tempDir.appendingPathComponent("SteadyMusic", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 50)

        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("Data2"), inMemory: true)
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.activeSheet = nil

        var pinnedSelection: Set<UUID> = []
        var pinnedCurrentTrackID: UUID?
        var pinnedQueueIDs: [UUID] = []
        var observedRefreshAfterPin = false
        var selectionWasClearedDuringScan = false
        var playbackWasInterruptedDuringScan = false
        var queueWasMutatedDuringScan = false

        let cancellable = state.$allTracks.sink { tracks in
            guard state.isScanning else { return }
            if pinnedSelection.isEmpty, tracks.count >= 20 {
                let first = tracks[0]
                let second = tracks[1]
                pinnedSelection = [first.id, second.id]
                pinnedCurrentTrackID = first.id
                pinnedQueueIDs = tracks.prefix(5).map(\.id)

                state.selectedTrackIDs = pinnedSelection
                state.currentTrack = first
                state.playbackStatus = .playing
                state.queueManager.replaceQueue(pinnedQueueIDs, startAt: 0, tracksByID: state.tracksByID)
                state.queueTrackIDs = pinnedQueueIDs
            } else if !pinnedSelection.isEmpty, tracks.count > 20 {
                observedRefreshAfterPin = true
                if state.selectedTrackIDs != pinnedSelection {
                    selectionWasClearedDuringScan = true
                }
                if state.currentTrack?.id != pinnedCurrentTrackID || state.playbackStatus != .playing {
                    playbackWasInterruptedDuringScan = true
                }
                if state.queueTrackIDs != pinnedQueueIDs {
                    queueWasMutatedDuringScan = true
                }
            }
        }
        defer { cancellable.cancel() }

        let source = LibrarySource(name: "SteadyMusic", rootPath: musicDir.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]

        let config = ScanStreamingConfiguration(
            firstBatchSize: 20,
            subsequentBatchSize: 15,
            uiRefreshThrottleSeconds: 0.0
        )
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)

        XCTAssertTrue(observedRefreshAfterPin, "Must observe at least one incremental refresh after pinning selection/playback")
        XCTAssertFalse(selectionWasClearedDuringScan, "selectedTrackIDs must never be cleared during live scan refreshes")
        XCTAssertFalse(playbackWasInterruptedDuringScan, "Active playback must never be interrupted during live scan refreshes")
        XCTAssertFalse(queueWasMutatedDuringScan, "queueTrackIDs must stay steady across live scan refreshes")

        XCTAssertEqual(state.allTracks.count, 50)
        XCTAssertEqual(state.selectedTrackIDs, pinnedSelection)
        XCTAssertEqual(state.currentTrack?.id, pinnedCurrentTrackID)
        XCTAssertEqual(state.playbackStatus, .playing)
        XCTAssertEqual(state.queueTrackIDs, pinnedQueueIDs)
    }

    func testTrackTableScrollOffsetPreservedDuringLiveScanReload() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 1200))
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        col.width = 400
        tableView.addTableColumn(col)

        final class MockDataSource: NSObject, NSTableViewDataSource {
            var rowCount: Int = 50
            func numberOfRows(in tableView: NSTableView) -> Int { rowCount }
        }
        let ds = MockDataSource()
        tableView.dataSource = ds
        scrollView.documentView = tableView
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()

        let targetOffset = NSPoint(x: 0, y: 288)
        scrollView.contentView.scroll(to: targetOffset)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 288, accuracy: 0.5)

        // Simulate a live scan batch doubling the table row count and reloading data.
        ds.rowCount = 120
        TrackTableView.reloadPreservingScrollOffset(tableView: tableView, preserveScroll: true) {
            // Even if reloadData resets scroll origin in AppKit, helper must restore it.
            tableView.reloadData()
            scrollView.contentView.scroll(to: .zero)
        }

        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            288,
            accuracy: 0.5,
            "NSTableView scroll offset must stay steady across live scan batch updates"
        )
    }

    // MARK: - Phase 2 Item 2: Albums or Songs starting-view picker

    func testAppPreferencesHasChosenStartingViewBackwardsCompatibleDecoding() throws {
        // Fresh default is false
        XCTAssertFalse(AppPreferences().hasChosenStartingView)

        // Legacy 1.0 user who already completed onboarding migrates to true (not re-prompted)
        let migratedJSON = #"{"hasCompletedOnboarding":true,"activeLayoutPreset":"browser"}"#.data(using: .utf8)!
        let migrated = try JSONDecoder().decode(AppPreferences.self, from: migratedJSON)
        XCTAssertTrue(migrated.hasCompletedOnboarding)
        XCTAssertTrue(migrated.hasChosenStartingView)

        // Fresh/un-onboarded JSON without key defaults to false
        let freshJSON = #"{}"#.data(using: .utf8)!
        let fresh = try JSONDecoder().decode(AppPreferences.self, from: freshJSON)
        XCTAssertFalse(fresh.hasChosenStartingView)

        // Explicit false overrides even when hasCompletedOnboarding is true
        let explicitFalseJSON = #"{"hasCompletedOnboarding":true,"hasChosenStartingView":false}"#.data(using: .utf8)!
        let explicitFalse = try JSONDecoder().decode(AppPreferences.self, from: explicitFalseJSON)
        XCTAssertFalse(explicitFalse.hasChosenStartingView)
    }

    func testStartingViewPreviewSnapshotUsesRealLoadedLibraryTracks() {
        let tracks: [Track] = [
            Track(
                filePath: "/music/miles/so_what.flac",
                format: .flac,
                durationSeconds: 562,
                isLossless: true,
                artworkHash: "hash-kob",
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                trackNumber: 1,
                year: 1959
            ),
            Track(
                filePath: "/music/coltrane/giant_steps.flac",
                format: .flac,
                durationSeconds: 286,
                isLossless: true,
                artworkHash: "hash-gs",
                title: "Giant Steps",
                artists: ["John Coltrane"],
                album: "Giant Steps",
                albumArtists: ["John Coltrane"],
                trackNumber: 1,
                year: 1960
            ),
            Track(
                filePath: "/music/noart/sketch.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: nil,
                title: "Unfinished Sketch",
                artists: ["Indie Trio"],
                album: "Demo Tape",
                albumArtists: ["Indie Trio"],
                trackNumber: 1,
                year: 2024
            )
        ]

        let snapshot = StartingViewPreviewSnapshot.build(from: tracks)

        XCTAssertEqual(snapshot.totalAlbumCount, 3)
        XCTAssertEqual(snapshot.totalTrackCount, 3)

        // Albums with real artwork are prioritized ahead of albums without cover art
        XCTAssertEqual(snapshot.albums.count, 3)
        XCTAssertNotNil(snapshot.albums[0].artworkHash)
        XCTAssertNotNil(snapshot.albums[1].artworkHash)
        XCTAssertNil(snapshot.albums[2].artworkHash)
        XCTAssertTrue(snapshot.albums.contains { $0.title == "Kind of Blue" && $0.artist == "Miles Davis" && $0.artworkHash == "hash-kob" })
        XCTAssertTrue(snapshot.albums.contains { $0.title == "Giant Steps" && $0.artist == "John Coltrane" && $0.artworkHash == "hash-gs" })

        // Songs preview uses real track titles, artists, albums, and durations
        XCTAssertEqual(snapshot.songs.count, 3)
        XCTAssertEqual(snapshot.songs[0].title, "So What")
        XCTAssertEqual(snapshot.songs[0].artist, "Miles Davis")
        XCTAssertEqual(snapshot.songs[0].album, "Kind of Blue")
        XCTAssertEqual(snapshot.songs[0].durationSeconds, 562, accuracy: 0.1)
    }

    func testStartingViewPickerTriggersOnceAppliesAlbumsAndPersistsAcrossRelaunch() async throws {
        let appDataDir = tempDir.appendingPathComponent("PickerAlbumsData", isDirectory: true)
        let musicDir = tempDir.appendingPathComponent("PickerAlbumsMusic", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 10)

        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await session1.bootstrap()
        XCTAssertEqual(session1.activeSheet, .onboarding)
        XCTAssertFalse(session1.preferences.hasChosenStartingView)

        // Scan music folder: onboarding closes, and picker triggers once music is loaded.
        await session1.addSource(url: musicDir)
        XCTAssertEqual(session1.activeSheet, .startingViewPicker)
        XCTAssertFalse(session1.preferences.hasChosenStartingView)

        // User chooses Albums -> switches to Gallery / Albums and persists choice
        session1.applyStartingViewChoice(.albums)
        XCTAssertEqual(session1.destination, .albums)
        XCTAssertEqual(session1.preferences.activeLayoutPreset, .gallery)
        XCTAssertTrue(session1.preferences.hasChosenStartingView)
        XCTAssertNil(session1.activeSheet)

        // Calling trigger again must NEVER ask twice
        XCTAssertFalse(session1.presentStartingViewPickerIfNeeded())
        XCTAssertNil(session1.activeSheet)

        // Allow async preference save to flush to SQLite before closing
        try await Task.sleep(nanoseconds: 150_000_000)
        session1.database.closeSynchronously()

        // Relaunch on same DB: must never ask twice!
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertTrue(session2.preferences.hasChosenStartingView)
        XCTAssertNil(session2.activeSheet)
        XCTAssertEqual(session2.destination, .albums)
        XCTAssertEqual(session2.preferences.activeLayoutPreset, .gallery)
    }

    func testStartingViewPickerAppliesSongsChoiceAndRespectsSuppressedMode() async throws {
        let musicDir = tempDir.appendingPathComponent("PickerSongsMusic", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 6)

        // Non-suppressed: triggers and applies Songs cleanly
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("PickerSongsData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await state.bootstrap()
        state.activeSheet = nil
        await state.addSource(url: musicDir)

        XCTAssertEqual(state.activeSheet, .startingViewPicker)
        state.applyStartingViewChoice(.songs)
        XCTAssertEqual(state.destination, .allTracks)
        XCTAssertEqual(state.preferences.activeLayoutPreset, .browser)
        XCTAssertTrue(state.preferences.hasChosenStartingView)
        XCTAssertNil(state.activeSheet)

        // Suppressed/automated mode: never presents the starting-view picker
        let suppressed = AppState(
            appDataDirectory: tempDir.appendingPathComponent("PickerSuppressedData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await suppressed.bootstrap()
        await suppressed.addSource(url: musicDir)
        XCTAssertNil(suppressed.activeSheet)
        XCTAssertFalse(suppressed.presentStartingViewPickerIfNeeded())
    }
}
