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

    /// Marks count a moment longer while a folder is scanned. Undo in that moment was shown, and then the scan showed the
    /// stars again that the library did not have any more.
    func testUndoOfStarsAndAHeartStaysWhileAScanShowsItsSongs() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("App", isDirectory: true), inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        let song = Track(filePath: tempDir.appendingPathComponent("song.wav").path, format: .wav, title: "Song")
        try await state.database.upsertTracks([song])
        await state.reloadTracksFromDatabase()
        let undo = UndoManager()
        state.undoManager = undo
        state.scanningSourceIDs = [UUID()]

        for mark in ["stars", "heart"] {
            func isMarked(_ track: Track?) -> Bool { mark == "stars" ? track?.rating == 80 : track?.isLoved == true }
            if mark == "stars" {
                await state.setTrackRating(trackID: song.id, rating: 80)
            } else {
                await state.setTrackLoved(trackID: song.id, isLoved: true)
            }
            XCTAssertTrue(isMarked(state.tracksByID[song.id]), mark)
            // Each in an event of its own, as by hand.
            try await Task.sleep(for: .milliseconds(50))
            undo.undo()
            var row: Track?
            for _ in 0..<200 {
                row = try await state.database.fetchTrack(id: song.id)
                if !isMarked(row), !isMarked(state.tracksByID[song.id]) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let saved = try XCTUnwrap(row)
            XCTAssertFalse(isMarked(saved), mark)
            state.publishIncrementalScanBatch([saved], refreshedStats: nil, isFirstPlayableBatch: false)
            XCTAssertFalse(isMarked(state.tracksByID[song.id]), mark)
        }
        state.scanningSourceIDs = []
    }

    private func writeMinimalWAV(
        to url: URL,
        title: String,
        artist: String,
        album: String,
        trackNumber: Int = 1,
        year: Int = 2021
    ) throws {
        try TestFixtures.writeTaggedWAV(
            to: url, title: title, artist: artist, album: album, year: year, trackNumber: trackNumber
        )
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

    /// One song the library refused ended the scan: the others of its part were missing, and so were all that came after.
    /// Here in a folder that is put in order by pattern, so every file is moved as well.
    func testASongTheLibraryRefusesDoesNotEndTheScan() async throws {
        let musicDir = tempDir.appendingPathComponent("Managed", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 55)
        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("DataRefused"), inMemory: true)
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.preferences.tagWritePolicy = .canWriteTags
        var source = LibrarySource(name: "Managed", rootPath: musicDir.path, isOnline: true)
        source.managementMode = .managed
        source.managedPattern = "%artist%/%album%/%title%"
        try await state.database.upsertSource(source)
        state.sources = [source]
        let gone = Track(sourceID: source.id, filePath: musicDir.appendingPathComponent("gone.wav").path, format: .wav, title: "Gone")
        try await state.database.upsertTracks([gone])
        try await state.database.execute("""
        CREATE TRIGGER refuse BEFORE INSERT ON tracks WHEN NEW.title = 'Stream Track 7' BEGIN SELECT RAISE(ABORT, 'no such song'); END;
        """)
        let config = ScanStreamingConfiguration(firstBatchSize: 20, subsequentBatchSize: 20, uiRefreshThrottleSeconds: 0.0)
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)

        let songs = try await state.database.fetchAllTracks()
        let scanned = songs.filter { $0.id != gone.id }
        XCTAssertEqual(Set(scanned.map(\.title)), Set((1...55).filter { $0 != 7 }.map { "Stream Track \($0)" }))
        for song in scanned {
            XCTAssertTrue(FileManager.default.fileExists(atPath: song.filePath), song.filePath)
            XCTAssertEqual(URL(fileURLWithPath: song.filePath).lastPathComponent, "\(song.title).wav")
        }
        // The scan went on to its end.
        XCTAssertEqual(songs.first { $0.id == gone.id }?.isOffline, true)
        XCTAssertNotNil(state.sources.first?.lastScanDate)
        XCTAssertFalse(state.isScanning)
        // No file is lost.
        let files = FileManager.default.enumerator(atPath: musicDir.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(files?.count, 55)
    }

    /// The first scan after the update from version 1.0 reads every song once more. In a folder that is put in order by pattern it
    /// moved them all, also those that had been left in their places for months.
    func testTheFirstScanAfterTheUpdateMovesNoKnownSongs() async throws {
        let musicDir = tempDir.appendingPathComponent("LeftAsIs", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 6)
        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("DataUpdated"), inMemory: true)
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.preferences.tagWritePolicy = .canWriteTags
        var source = LibrarySource(name: "LeftAsIs", rootPath: musicDir.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source, isMacAppStore: false)
        let before = Set(try await state.database.fetchAllTracks().map(\.filePath))
        XCTAssertEqual(before.count, 6)

        // As the update leaves them.
        try await state.database.execute("UPDATE tracks SET legacy_metadata_guard = 1;")
        source.managementMode = .managed
        source.managedPattern = "%artist%/%album%/%title%"
        try await state.database.upsertSource(source)
        state.sources = [source]
        try writeMinimalWAV(
            to: musicDir.appendingPathComponent("new.wav"), title: "New", artist: "A", album: "B", trackNumber: 1, year: 2020
        )
        await state.scanSource(source, isMacAppStore: false)

        let songs = try await state.database.fetchAllTracks()
        XCTAssertFalse(songs.contains(where: \.hasLegacyMetadataGuard))
        XCTAssertEqual(Set(songs.filter { $0.title != "New" }.map(\.filePath)), before)
        for path in before { XCTAssertTrue(FileManager.default.fileExists(atPath: path), path) }
        // A new song still goes to its place.
        XCTAssertEqual(songs.first { $0.title == "New" }.map { URL(fileURLWithPath: $0.filePath).pathComponents.suffix(3) }, ["A", "B", "New.wav"])
    }

    /// The scan saves songs that it read before they were rated. The list on screen has to show the rating all the same.
    func testRatingsGivenDuringAScanStayOnScreen() async throws {
        let musicDir = tempDir.appendingPathComponent("RatedMusic", isDirectory: true)
        try populateMusicFolder(at: musicDir, trackCount: 60)
        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("DataRated"), inMemory: true)
        await state.bootstrap()
        let source = LibrarySource(name: "RatedMusic", rootPath: musicDir.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]
        let config = ScanStreamingConfiguration(firstBatchSize: 20, subsequentBatchSize: 20, uiRefreshThrottleSeconds: 0.05)
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)
        let songs = state.allTracks.map(\.id)
        XCTAssertEqual(songs.count, 60)

        for number in 1...60 {
            let url = musicDir.appendingPathComponent(String(format: "%03d Track.wav", number))
            try writeMinimalWAV(to: url, title: "New Title \(number)", artist: "Artist", album: "Album")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        }
        let scan = Task { await state.scanSource(source, isMacAppStore: false, streamingConfig: config) }
        for (index, id) in songs.enumerated() {
            await state.setTracksRating(trackIDs: [id], rating: 20 + index % 5 * 20)
        }
        await scan.value

        let stored = Dictionary(uniqueKeysWithValues: try await state.database.fetchTracks(ids: songs).map { ($0.id, $0) })
        for (index, id) in songs.enumerated() {
            let shown = state.allTracks.first { $0.id == id }
            XCTAssertEqual(stored[id]?.rating, 20 + index % 5 * 20)
            XCTAssertEqual(shown?.rating, 20 + index % 5 * 20)
            XCTAssertEqual(shown?.title.hasPrefix("New Title"), true)
        }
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

    @MainActor
    func testReloadPreservingScrollOffsetRespectsHeaderContentInsetsAndNeverHidesRowOne() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 328))
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.contentInsets = NSEdgeInsets(top: 28, left: 0, bottom: 0, right: 0)

        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        tableView.rowHeight = 28
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        col.width = 400
        tableView.addTableColumn(col)

        final class MockDataSource: NSObject, NSTableViewDataSource {
            var ids: [UUID]
            init(count: Int) { self.ids = (0..<count).map { _ in UUID() } }
            func numberOfRows(in tableView: NSTableView) -> Int { ids.count }
        }

        let ds = MockDataSource(count: 4)
        tableView.dataSource = ds
        scrollView.documentView = tableView
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()

        // Start scrolled at the true top (-insets.top = -28) so Row 0 sits flush under the 28pt header.
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -28))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, -28, accuracy: 0.5)

        // 1) Remove row 1 (like deleting a track from a 4-track library).
        let oldIDs1 = ds.ids
        ds.ids.remove(at: 1)
        let map1 = Dictionary(uniqueKeysWithValues: ds.ids.enumerated().map { ($0.element, $0.offset) })
        TrackTableView.reloadPreservingScrollOffset(
            tableView: tableView,
            preserveScroll: true,
            previousTrackIDForRow: { oldIDs1.indices.contains($0) ? oldIDs1[$0] : nil },
            newRowIndexForTrackID: { map1[$0] }
        ) {
            tableView.reloadData()
        }
        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            -28,
            accuracy: 0.5,
            "Removing a track at top of table must keep origin.y at -insets.top (-28), never 0 (which hides Row 1 under the header)"
        )

        // 2) Remove row 0 itself (the anchor track disappears).
        let oldIDs2 = ds.ids
        ds.ids.remove(at: 0)
        let map2 = Dictionary(uniqueKeysWithValues: ds.ids.enumerated().map { ($0.element, $0.offset) })
        TrackTableView.reloadPreservingScrollOffset(
            tableView: tableView,
            preserveScroll: true,
            previousTrackIDForRow: { oldIDs2.indices.contains($0) ? oldIDs2[$0] : nil },
            newRowIndexForTrackID: { map2[$0] }
        ) {
            tableView.reloadData()
        }
        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            -28,
            accuracy: 0.5,
            "Deleting row 0 must still keep the new row 0 visible right below the column header"
        )

        // 2b) The first scan brings songs that belong above the first row: the list stays at its beginning.
        let oldIDsAbove = ds.ids
        ds.ids = (0..<30).map { _ in UUID() } + ds.ids
        let mapAbove = Dictionary(uniqueKeysWithValues: ds.ids.enumerated().map { ($0.element, $0.offset) })
        TrackTableView.reloadPreservingScrollOffset(
            tableView: tableView,
            preserveScroll: true,
            previousTrackIDForRow: { oldIDsAbove.indices.contains($0) ? oldIDsAbove[$0] : nil },
            newRowIndexForTrackID: { mapAbove[$0] }
        ) {
            tableView.reloadData()
        }
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, -28, accuracy: 0.5, "New songs above the first row must not push the list down")

        // 3) Grow to 100 rows, scroll down to y = 500, then filter down to 2 rows: must clamp back to -28.
        ds.ids = (0..<100).map { _ in UUID() }
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        let oldIDs3 = ds.ids
        ds.ids = Array(ds.ids.prefix(2))
        let map3 = Dictionary(uniqueKeysWithValues: ds.ids.enumerated().map { ($0.element, $0.offset) })
        TrackTableView.reloadPreservingScrollOffset(
            tableView: tableView,
            preserveScroll: true,
            previousTrackIDForRow: { oldIDs3.indices.contains($0) ? oldIDs3[$0] : nil },
            newRowIndexForTrackID: { map3[$0] }
        ) {
            tableView.reloadData()
        }
        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            -28,
            accuracy: 0.5,
            "Shrinking the filtered list from 100 rows to 2 rows must clamp scroll back to -28 instead of showing blank zebra stripes"
        )

        // 4) Switching destination / sort (preserveScroll: false) resets scrolled table cleanly to -28.
        ds.ids = (0..<100).map { _ in UUID() }
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 420))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        TrackTableView.reloadPreservingScrollOffset(tableView: tableView, preserveScroll: false) {
            tableView.reloadData()
        }
        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            -28,
            accuracy: 0.5,
            "Reloading with preserveScroll=false must reset scroll to -insets.top so row 1 is visible"
        )
    }

    func testAppPreferencesConfirmBeforeRemovingFromLibraryBackwardsCompatibleDecoding() throws {
        XCTAssertTrue(AppPreferences().confirmBeforeRemovingFromLibrary)

        let legacy = try JSONDecoder().decode(AppPreferences.self, from: #"{}"#.data(using: .utf8)!)
        XCTAssertTrue(legacy.confirmBeforeRemovingFromLibrary)

        var custom = AppPreferences()
        custom.confirmBeforeRemovingFromLibrary = false
        let roundTrip = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(custom))
        XCTAssertFalse(roundTrip.confirmBeforeRemovingFromLibrary)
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

        await session1.waitForPendingSavesForTesting()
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
