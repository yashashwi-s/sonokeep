import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// TDD regression suite for Phase 1 Bugs #1 and #2 on a real 10,001-track virtualized library
/// (using the production default `virtualizationThreshold = 10_000`).
@MainActor
final class VirtualizedOrderAndQueueTests: XCTestCase {

    private func waitUntil(timeoutSeconds: Double = 5.0, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private func makeSilentWAV(at url: URL) throws -> Int64 {
        var wavData = Data()
        let sampleRate: UInt32 = 44_100
        let frameCount = 44_100 * 60 // 60s silent PCM WAV so playback never auto-advances during test
        let dataBytes = UInt32(frameCount * 4)
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        wavData.append(contentsOf: "RIFF".utf8)
        wavData.append(contentsOf: le32(36 + dataBytes))
        wavData.append(contentsOf: "WAVEfmt ".utf8)
        wavData.append(contentsOf: le32(16))
        wavData.append(contentsOf: le16(1))
        wavData.append(contentsOf: le16(2))
        wavData.append(contentsOf: le32(sampleRate))
        wavData.append(contentsOf: le32(sampleRate * 4))
        wavData.append(contentsOf: le16(4))
        wavData.append(contentsOf: le16(16))
        wavData.append(contentsOf: "data".utf8)
        wavData.append(contentsOf: le32(dataBytes))
        wavData.append(Data(count: Int(dataBytes)))
        try wavData.write(to: url)
        return Int64(wavData.count)
    }

    /// Seeds a real 10,001-track virtualized library with scrambled insertion order so rowid order,
    /// Set hash order, and active SQLite sort order are guaranteed to differ.
    private func seedVirtualized10001Library() async throws -> (dir: URL, appState: AppState, sourceA: LibrarySource, sourceB: LibrarySource) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepVirt10001-\(UUID().uuidString)", isDirectory: true)
        let secondaryDir = dir.appendingPathComponent("Secondary", isDirectory: true)
        try FileManager.default.createDirectory(at: secondaryDir, withIntermediateDirectories: true)

        let wavURL = dir.appendingPathComponent("shared_test_tone.wav")
        let wavSize = try makeSilentWAV(at: wavURL)

        let appState = AppState(
            appDataDirectory: dir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await appState.bootstrap()
        XCTAssertEqual(appState.virtualizationThreshold, 10_000, "Tests must exercise production 10,000-track virtualization threshold.")

        let sourceA = LibrarySource(name: "Main Archive", rootPath: dir.path)
        let sourceB = LibrarySource(name: "Secondary Archive", rootPath: secondaryDir.path)
        try await appState.database.upsertSource(sourceA)
        try await appState.database.upsertSource(sourceB)

        let totalTracks = 10_001
        var tracks: [Track] = []
        tracks.reserveCapacity(totalTracks)

        // Permute indices deterministically via coprime multiplier so SQLite rowid order != title/album sort order
        let stride = 3_989 // coprime with 10,001 (10,001 = 73 * 137)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for step in 0..<totalTracks {
            let logicalIndex = (step * stride) % totalTracks
            let albumIdx = logicalIndex / 20
            let trackNum = (logicalIndex % 20) + 1
            let isSourceB = (logicalIndex >= 9_000)
            let genre = (logicalIndex % 4 == 0) ? "Jazz" : ((logicalIndex % 4 == 1) ? "Classical" : ((logicalIndex % 4 == 2) ? "Ambient" : "Rock"))

            tracks.append(Track(
                id: UUID(),
                sourceID: isSourceB ? sourceB.id : sourceA.id,
                filePath: wavURL.path,
                fileSize: wavSize,
                dateAdded: baseDate.addingTimeInterval(Double(logicalIndex)),
                dateModified: baseDate.addingTimeInterval(Double(logicalIndex)),
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 180.0 + Double(logicalIndex % 120),
                isLossless: true,
                title: String(format: "Song %05d", logicalIndex),
                artists: [String(format: "Artist %03d", logicalIndex % 150)],
                album: String(format: "Album %04d", albumIdx),
                albumArtists: [String(format: "Artist %03d", albumIdx % 100)],
                genres: [genre],
                trackNumber: trackNum,
                discNumber: 1,
                year: 1960 + (logicalIndex % 65)
            ))
        }

        try await appState.database.upsertTracks(tracks)
        appState.sources = try await appState.database.fetchSources()
        appState.destination = .allTracks
        appState.sortSpec = TrackSortSpec(field: "title", ascending: true)
        await appState.reloadTracksFromDatabase()
        await waitUntil { appState.virtualizedRowCount == totalTracks }

        XCTAssertTrue(appState.isVirtualizedLibraryMode, "10,001-track library must enter virtualized mode.")
        XCTAssertTrue(appState.tracksByID.isEmpty, "Fresh-launch virtualized library must keep tracksByID empty.")
        XCTAssertTrue(appState.allTracks.isEmpty, "Fresh-launch virtualized library must keep allTracks empty.")
        XCTAssertEqual(appState.virtualizedRowCount, totalTracks)

        return (dir, appState, sourceA, sourceB)
    }

    // MARK: - Bug 1: 12 tracks AND 600 uncached tracks in a 10,001-track virtualized library

    func testBug1_12And600SelectedTracksPreserveScreenOrderAcrossPlayQueuePlaylistAndResolvedSelection() async throws {
        let env = try await seedVirtualized10001Library()
        defer {
            env.appState.playbackEngine.stop()
            try? FileManager.default.removeItem(at: env.dir)
        }
        let appState = env.appState

        // Test with descending album sort (different from rowid and title order)
        let sort = TrackSortSpec(field: "album", ascending: false)
        appState.sortSpec = sort
        await waitUntil { appState.virtualizedRowCount == 10_001 }

        // 12-track selection (rows 100..<112) and 600-track selection spanning 3+ pages (rows 4_200..<4_800)
        let screen12 = try await appState.virtualizedTrackStore.fetchPage(offset: 100, limit: 12, sort: sort)
        let expected12 = screen12.map(\.id)
        XCTAssertEqual(expected12.count, 12)

        let screen600 = try await appState.virtualizedTrackStore.fetchPage(offset: 4_200, limit: 600, sort: sort)
        let expected600 = screen600.map(\.id)
        XCTAssertEqual(expected600.count, 600)

        // Anchor track for Play Next / Add to Queue verification
        let anchorRows = try await appState.virtualizedTrackStore.fetchPage(offset: 0, limit: 2, sort: sort)
        let anchorTracks = await appState.resolveFullTracks(ids: anchorRows.map(\.id))
        XCTAssertEqual(anchorTracks.count, 2)

        // Create existing manual playlist targets
        await appState.createManualPlaylist(name: "Existing 12 Target")
        await appState.createManualPlaylist(name: "Existing 600 Target")
        guard let existingPl12 = appState.manualPlaylists.first(where: { $0.name == "Existing 12 Target" }),
              let existingPl600 = appState.manualPlaylists.first(where: { $0.name == "Existing 600 Target" }) else {
            return XCTFail("Failed to create target manual playlists")
        }

        // --- Verify ALL actions for 12 tracks (with page cache evicted first!) ---
        appState.virtualizedTrackStore.invalidate()
        XCTAssertEqual(appState.virtualizedTrackStore.residentRowCount, 0)

        // 1a. resolvedSelectedTracks / selectedTracks
        appState.selectedTrackIDs = Set(expected12)
        await waitUntil { appState.resolvedSelectedTracks.count == 12 }
        XCTAssertEqual(appState.resolvedSelectedTracks.map(\.id), expected12, "12 tracks: resolvedSelectedTracks must match exact screen order.")
        XCTAssertEqual(appState.selectedTracks.map(\.id), expected12, "12 tracks: selectedTracks must match exact screen order.")

        // 1b. Play
        appState.virtualizedTrackStore.invalidate()
        await appState.playSelectedTrackIDs(Set(expected12), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(appState.queueTrackIDs, expected12, "12 tracks: Play must preserve exact screen order.")
        XCTAssertEqual(appState.currentTrack?.id, expected12[0])

        // 1c. Play Next (inserted immediately after anchorTracks[0], before anchorTracks[1])
        await appState.playTracks(anchorTracks, startAt: 0)
        appState.virtualizedTrackStore.invalidate()
        await appState.playNextSelectedTrackIDs(Set(expected12), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(
            appState.queueTrackIDs,
            [anchorTracks[0].id] + expected12 + [anchorTracks[1].id],
            "12 tracks: Play Next must insert tracks in exact screen order."
        )

        // 1d. Add to Queue
        await appState.playTracks(anchorTracks, startAt: 0)
        appState.virtualizedTrackStore.invalidate()
        await appState.appendSelectedTrackIDsToQueue(Set(expected12), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(
            appState.queueTrackIDs,
            anchorTracks.map(\.id) + expected12,
            "12 tracks: Add to Queue must append tracks in exact screen order."
        )

        // 1e. Add to existing Manual Playlist
        appState.virtualizedTrackStore.invalidate()
        await appState.addSelectedTrackIDs(Set(expected12), toManualPlaylist: existingPl12.id, sort: sort, query: "", sourceID: nil)
        let updatedPl12 = appState.manualPlaylists.first(where: { $0.id == existingPl12.id })
        XCTAssertEqual(updatedPl12?.trackIDs, expected12, "12 tracks: Add to Playlist must preserve exact screen order.")

        // 1f. New Manual Playlist sheet from selection
        appState.virtualizedTrackStore.invalidate()
        await appState.createManualPlaylistFromSelection(name: "Sheet Playlist 12", includeSelection: true)
        let sheetPl12 = appState.manualPlaylists.first(where: { $0.name == "Sheet Playlist 12" })
        XCTAssertEqual(sheetPl12?.trackIDs, expected12, "12 tracks: New Manual Playlist sheet must preserve exact screen order.")

        // --- Verify ALL actions for 600 uncached tracks (exercises SQLite temp-table chunking > 500!) ---
        appState.virtualizedTrackStore.invalidate()
        XCTAssertEqual(appState.virtualizedTrackStore.residentRowCount, 0)

        // 2a. resolvedSelectedTracks / selectedTracks
        appState.selectedTrackIDs = Set(expected600)
        await waitUntil { appState.resolvedSelectedTracks.count == 600 }
        XCTAssertEqual(appState.resolvedSelectedTracks.map(\.id), expected600, "600 uncached tracks: resolvedSelectedTracks must match exact screen order.")
        XCTAssertEqual(appState.selectedTracks.map(\.id), expected600, "600 uncached tracks: selectedTracks must match exact screen order.")

        // 2b. Play
        appState.virtualizedTrackStore.invalidate()
        await appState.playSelectedTrackIDs(Set(expected600), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(appState.queueTrackIDs, expected600, "600 uncached tracks: Play must preserve exact screen order.")
        XCTAssertEqual(appState.currentTrack?.id, expected600[0])

        // 2c. Play Next
        await appState.playTracks(anchorTracks, startAt: 0)
        appState.virtualizedTrackStore.invalidate()
        await appState.playNextSelectedTrackIDs(Set(expected600), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(
            appState.queueTrackIDs,
            [anchorTracks[0].id] + expected600 + [anchorTracks[1].id],
            "600 uncached tracks: Play Next must insert tracks in exact screen order."
        )

        // 2d. Add to Queue
        await appState.playTracks(anchorTracks, startAt: 0)
        appState.virtualizedTrackStore.invalidate()
        await appState.appendSelectedTrackIDsToQueue(Set(expected600), sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(
            appState.queueTrackIDs,
            anchorTracks.map(\.id) + expected600,
            "600 uncached tracks: Add to Queue must append tracks in exact screen order."
        )

        // 2e. Add to existing Manual Playlist
        appState.virtualizedTrackStore.invalidate()
        await appState.addSelectedTrackIDs(Set(expected600), toManualPlaylist: existingPl600.id, sort: sort, query: "", sourceID: nil)
        let updatedPl600 = appState.manualPlaylists.first(where: { $0.id == existingPl600.id })
        XCTAssertEqual(updatedPl600?.trackIDs, expected600, "600 uncached tracks: Add to Playlist must preserve exact screen order.")

        // 2f. New Manual Playlist sheet from selection
        appState.virtualizedTrackStore.invalidate()
        await appState.createManualPlaylistFromSelection(name: "Sheet Playlist 600", includeSelection: true)
        let sheetPl600 = appState.manualPlaylists.first(where: { $0.name == "Sheet Playlist 600" })
        XCTAssertEqual(sheetPl600?.trackIDs, expected600, "600 uncached tracks: New Manual Playlist sheet must preserve exact screen order.")

        // --- Verify sourceID + searchQuery + recentlyAdded screen-order resolution ---
        appState.destination = .source(env.sourceB.id)
        appState.sortSpec = TrackSortSpec(field: "title", ascending: false)
        await waitUntil { appState.virtualizedRowCount == 1_001 }
        let sourceBScreen = try await appState.virtualizedTrackStore.fetchPage(
            offset: 20,
            limit: 25,
            sort: appState.virtualizedActiveSortSpec,
            query: "",
            sourceID: env.sourceB.id
        )
        let expectedSourceB = sourceBScreen.map(\.id)
        XCTAssertEqual(expectedSourceB.count, 25)
        appState.virtualizedTrackStore.invalidate()
        let resolvedSourceB = await appState.resolveOrderedTrackIDs(matching: Set(expectedSourceB))
        XCTAssertEqual(resolvedSourceB, expectedSourceB, "Source-scoped selection must match exact source screen order.")

        // Search query (pure SQL filter `year:>=2010`) + sort
        appState.destination = .allTracks
        appState.sortSpec = TrackSortSpec(field: "year", ascending: false)
        appState.searchQuery = "year:>=2010"
        await waitUntil { appState.virtualizedRowCount > 0 && appState.virtualizedRowCount < 10_001 }
        let searchScreen = try await appState.virtualizedTrackStore.fetchPage(
            offset: 10,
            limit: 30,
            sort: appState.virtualizedActiveSortSpec,
            query: "year:>=2010",
            sourceID: nil
        )
        let expectedSearch = searchScreen.map(\.id)
        XCTAssertEqual(expectedSearch.count, 30)
        appState.virtualizedTrackStore.invalidate()
        let resolvedSearch = await appState.resolveOrderedTrackIDs(matching: Set(expectedSearch))
        XCTAssertEqual(resolvedSearch, expectedSearch, "Filtered selection must match exact on-screen query & sort order.")

        // Recently Added destination uses virtualizedActiveSortSpec (dateAdded DESC)
        appState.searchQuery = ""
        appState.destination = .recentlyAdded
        await waitUntil { appState.virtualizedRowCount == 10_001 }
        let recentScreen = try await appState.virtualizedTrackStore.fetchPage(
            offset: 5,
            limit: 15,
            sort: appState.virtualizedActiveSortSpec,
            query: "",
            sourceID: nil
        )
        let expectedRecent = recentScreen.map(\.id)
        appState.virtualizedTrackStore.invalidate()
        let resolvedRecent = await appState.resolveOrderedTrackIDs(matching: Set(expectedRecent))
        XCTAssertEqual(resolvedRecent, expectedRecent, "Recently Added selection must follow dateAdded DESC screen order.")

        await appState.database.close()
    }

    // MARK: - Bug 2: Gallery Up Next slicing, jumpToQueueIndex queue preservation, and 10,001-track fresh-launch queue hydration

    func testBug2_GalleryUpNextSlicingJumpPreservationAndFreshLaunch10001QueueDisplay() async throws {
        let env = try await seedVirtualized10001Library()
        defer {
            env.appState.playbackEngine.stop()
            try? FileManager.default.removeItem(at: env.dir)
        }
        let appState = env.appState
        let sort = TrackSortSpec(field: "title", ascending: true)

        // Fresh launch 10,001-track virtualized library: tracksByID & allTracks MUST be empty
        XCTAssertTrue(appState.isVirtualizedLibraryMode)
        XCTAssertTrue(appState.tracksByID.isEmpty)
        XCTAssertTrue(appState.allTracks.isEmpty)

        let first30 = try await appState.virtualizedTrackStore.fetchPage(offset: 0, limit: 30, sort: sort)
        XCTAssertEqual(first30.count, 30)

        // Play row 0 from virtualized table -> queues all 10,001 tracks while tracksByID stays empty!
        await appState.playTrackFromVirtualizedTable(
            id: first30[0].id,
            sort: sort,
            query: "",
            sourceID: nil
        )
        XCTAssertTrue(appState.tracksByID.isEmpty, "Virtualized playback must not hydrate full tracksByID.")
        XCTAssertEqual(appState.queueTrackIDs.count, 10_001)
        XCTAssertEqual(appState.queueCurrentIndex, 0)

        // Wait for background queue track hydration (or trigger explicitly)
        await waitUntil { appState.upcomingQueueItems(limit: 12).count == 12 }

        // (a) Gallery Up Next MUST slice strictly AFTER queueCurrentIndex (index 1...12, NOT 0...11!)
        let upcomingFrom0 = appState.upcomingQueueItems(limit: 12)
        XCTAssertEqual(upcomingFrom0.count, 12)
        XCTAssertEqual(upcomingFrom0.map(\.queueIndex), Array(1...12))
        XCTAssertEqual(upcomingFrom0.map(\.track.id), Array(first30[1...12].map(\.id)))
        XCTAssertEqual(upcomingFrom0[0].track.title, first30[1].title)
        XCTAssertFalse(upcomingFrom0[0].track.artistDisplay.isEmpty)
        XCTAssertGreaterThan(upcomingFrom0[0].track.effectiveDurationSeconds, 0)

        // (c) Focus Mode queue resolves track titles, artists, and durations even while tracksByID is empty!
        for i in 0..<30 {
            let resolved = appState.queuedTrack(for: appState.queueTrackIDs[i])
            XCTAssertNotNil(resolved, "Focus Mode track at index \(i) must resolve even when tracksByID is empty.")
            XCTAssertEqual(resolved?.title, first30[i].title)
            XCTAssertEqual(resolved?.artistDisplay, first30[i].artist)
            XCTAssertEqual(resolved?.effectiveDurationSeconds ?? 0, first30[i].duration, accuracy: 0.01)
        }

        // (b) Clicking an upcoming row calls jumpToQueueIndex(actualQueueIndex) -> preserves FULL queue order & length!
        let originalQueueSnapshot = appState.queueTrackIDs
        let targetEntry = upcomingFrom0[4] // actual queue index 5
        XCTAssertEqual(targetEntry.queueIndex, 5)

        await appState.jumpToQueueIndex(targetEntry.queueIndex)
        XCTAssertEqual(appState.queueTrackIDs, originalQueueSnapshot, "jumpToQueueIndex must preserve exact full queue order & length.")
        XCTAssertEqual(appState.queueTrackIDs.count, 10_001)
        XCTAssertEqual(appState.queueCurrentIndex, 5)
        XCTAssertEqual(appState.currentTrack?.id, first30[5].id)

        // After jumping to index 5, Gallery Up Next MUST slice strictly AFTER index 5 (indices 6...17)!
        let upcomingFrom5 = appState.upcomingQueueItems(limit: 12)
        XCTAssertEqual(upcomingFrom5.count, 12)
        XCTAssertEqual(upcomingFrom5.map(\.queueIndex), Array(6...17))
        XCTAssertEqual(upcomingFrom5.map(\.track.id), Array(first30[6...17].map(\.id)))

        // Jump deep into the 10,001-track queue (index 5_500) -> hydrates window around 5_500 for Gallery & Focus!
        await appState.jumpToQueueIndex(5_500)
        await appState.ensureQueueTracksHydrated()
        XCTAssertEqual(appState.queueTrackIDs, originalQueueSnapshot, "Deep jump must preserve full 10,001-track queue.")
        XCTAssertEqual(appState.queueCurrentIndex, 5_500)
        XCTAssertTrue(appState.tracksByID.isEmpty)

        let upcomingFrom5500 = appState.upcomingQueueItems(limit: 12)
        XCTAssertEqual(upcomingFrom5500.count, 12)
        XCTAssertEqual(upcomingFrom5500.map(\.queueIndex), Array(5_501...5_512))
        XCTAssertEqual(upcomingFrom5500.map(\.track.id), Array(originalQueueSnapshot[5_501...5_512]))
        XCTAssertNotNil(appState.queuedTrack(for: originalQueueSnapshot[5_500]))

        // Reloading DB while in virtualized mode keeps tracksByID empty AND re-hydrates queue tracks cleanly
        await appState.reloadTracksFromDatabase()
        XCTAssertTrue(appState.tracksByID.isEmpty)
        await waitUntil { appState.upcomingQueueItems(limit: 12).count == 12 }
        XCTAssertEqual(appState.upcomingQueueItems(limit: 12).map(\.queueIndex), Array(5_501...5_512))

        // At the very last track in the queue (index 10_000), Gallery Up Next must be empty when repeatMode == .off
        appState.repeatMode = .off
        await appState.jumpToQueueIndex(10_000)
        XCTAssertEqual(appState.queueCurrentIndex, 10_000)
        XCTAssertTrue(appState.upcomingQueueItems(limit: 12).isEmpty, "Gallery Up Next at final queue track must be empty when repeat is off.")

        // When repeatMode == .all, Gallery Up Next wraps around to the start of the queue instead of showing empty!
        appState.repeatMode = .all
        let wrappedAtEnd = appState.upcomingQueueItems(limit: 12)
        XCTAssertEqual(wrappedAtEnd.map(\.queueIndex), Array(0...11), "repeatMode == .all at end of queue must wrap around to index 0...11.")
        await appState.jumpToQueueIndex(9_995)
        await appState.ensureQueueTracksHydrated()
        let wrappedNearEnd = appState.upcomingQueueItems(limit: 12)
        XCTAssertEqual(
            wrappedNearEnd.map(\.queueIndex),
            [9_996, 9_997, 9_998, 9_999, 10_000, 0, 1, 2, 3, 4, 5, 6],
            "repeatMode == .all near end of queue must include tail indices then wrap to head indices."
        )
        appState.repeatMode = .off

        // Bug #8: Deep-queue Focus hydration deduplicates 20 simultaneous placeholder onAppear calls into 1 DB fetch
        // and never discards results when another queue hydration triggers concurrently.
        let fetchCountBefore = appState.queueHydrationDBFetchCount
        await withTaskGroup(of: Void.self) { group in
            for offset in 0..<20 {
                group.addTask { @MainActor in
                    await appState.ensureQueueTracksHydrated(around: 7_500 + offset)
                }
            }
        }
        XCTAssertEqual(
            appState.queueHydrationDBFetchCount - fetchCountBefore,
            1,
            "20 simultaneous deep-queue placeholder onAppear calls in the same block must execute only 1 DB fetch."
        )
        for offset in 0..<20 {
            XCTAssertNotNil(
                appState.queuedTrack(for: originalQueueSnapshot[7_500 + offset]),
                "Deep-queue row \(7_500 + offset) must be hydrated."
            )
        }

        // Concurrent jumpToQueueIndex must NOT discard an in-flight deep-queue hydration for rows still in the queue!
        async let deepHydration: Void = appState.ensureQueueTracksHydrated(around: 8_200)
        await appState.jumpToQueueIndex(5_200)
        await deepHydration
        XCTAssertNotNil(
            appState.queuedTrack(for: originalQueueSnapshot[8_200]),
            "Deep-queue hydration must not be discarded by concurrent queue index changes."
        )

        await appState.database.close()
    }

    // MARK: - Phase 1 Audit Regressions: Bugs #1, #2, #4

    func testAuditBugs1_2_4_PendingSelectionRaceOutsideFilterSelectionAndSearchQueueOrder() async throws {
        let env = try await seedVirtualized10001Library()
        defer {
            env.appState.playbackEngine.stop()
            try? FileManager.default.removeItem(at: env.dir)
        }
        let appState = env.appState
        let sort = TrackSortSpec(field: "title", ascending: false)
        appState.sortSpec = sort
        await waitUntil { appState.virtualizedRowCount == 10_001 }

        // Bug #1a: Context menu target resolution from tableView.selectedRowIndexes works even while appState.selectedTrackIDs is stale
        let shiftRows = IndexSet(integersIn: 3_000..<3_050)
        let targetRows = TrackTableView.virtualizedContextMenuTargetRowIndexes(
            clickedRow: 3_010,
            selectedRowIndexes: shiftRows
        )
        XCTAssertEqual(targetRows, shiftRows)
        let outsideClickRows = TrackTableView.virtualizedContextMenuTargetRowIndexes(
            clickedRow: 10,
            selectedRowIndexes: shiftRows
        )
        XCTAssertEqual(outsideClickRows, IndexSet(integer: 10))

        let expected50 = try await appState.virtualizedTrackStore.fetchPage(offset: 3_000, limit: 50, sort: sort).map(\.id)
        appState.virtualizedTrackStore.invalidate()
        let resolvedFromMenu = try await appState.virtualizedTrackStore.trackIDs(atRowIndexes: targetRows, sort: sort)
        XCTAssertEqual(resolvedFromMenu, expected50)

        // Bug #1b: Menu-bar Rate/Love awaits pending Shift-click selection resolution instead of acting on stale selectedTrackIDs
        let staleTrack = expected50[0]
        appState.selectedTrackIDs = [staleTrack]
        appState.beginPendingSelectionResolution { [weak appState] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            appState?.selectedTrackIDs = Set(expected50)
        }
        XCTAssertTrue(appState.hasPendingSelectionResolution)
        // Fire menu-bar Rate immediately while pending selection resolution is still in-flight!
        await appState.rateCurrentSelection(100)
        XCTAssertFalse(appState.hasPendingSelectionResolution)
        let ratedTracks = try await appState.database.fetchTracks(ids: expected50)
        XCTAssertEqual(ratedTracks.count, 50)
        XCTAssertTrue(ratedTracks.allSatisfy { $0.rating == 100 }, "Menu-bar Rate must await pending Shift-click resolution and rate all 50 tracks.")

        // Also verify menu-bar Toggle Love awaits pending resolution
        appState.selectedTrackIDs = [staleTrack]
        appState.beginPendingSelectionResolution { [weak appState] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            appState?.selectedTrackIDs = Set(expected50)
        }
        await appState.toggleLoveCurrentSelection()
        let lovedTracks = try await appState.database.fetchTracks(ids: expected50)
        XCTAssertTrue(lovedTracks.allSatisfy(\.isLoved), "Menu-bar Love must await pending Shift-click resolution and love all 50 tracks.")

        // Bug #2: Selected tracks outside active search/source filter are appended in plain sort order instead of dropped!
        appState.destination = .allTracks
        appState.searchQuery = "year:>=2020"
        await waitUntil { appState.virtualizedRowCount > 0 && appState.virtualizedRowCount < 10_001 }

        // Find tracks strictly OUTSIDE active search (`year:<1970`) and tracks INSIDE active search (`year:>=2020`)
        let inFilterIDs = try await appState.virtualizedTrackStore.fetchPage(
            offset: 0,
            limit: 5,
            sort: sort,
            query: "year:>=2020"
        ).map(\.id)
        let outOfFilterIDs = try await appState.virtualizedTrackStore.fetchPage(
            offset: 0,
            limit: 5,
            sort: sort,
            query: "year:<1970"
        ).map(\.id)
        XCTAssertEqual(inFilterIDs.count, 5)
        XCTAssertEqual(outOfFilterIDs.count, 5)

        // (a) Single out-of-filter track (like Transport "Inspect current track" -> Cmd+1 Rate during active search)
        let singleOutsideResolved = await appState.resolveOrderedTrackIDs(matching: [outOfFilterIDs[0]])
        XCTAssertEqual(singleOutsideResolved, [outOfFilterIDs[0]], "Selected track outside active search must NOT be silently dropped.")

        // (b) Mixed selection (in-filter + out-of-filter): in-filter first in screen order, leftover appended in plain sort order
        let mixedResolved = await appState.resolveOrderedTrackIDs(matching: Set(inFilterIDs + outOfFilterIDs))
        XCTAssertEqual(mixedResolved, inFilterIDs + outOfFilterIDs, "Mixed selection must keep in-filter tracks first and append out-of-filter leftovers in sort order.")

        // Cleanup: `selectedTracks` fallback is deterministic when `resolvedSelectedTracks` is pending
        let fallbackSet = Set(outOfFilterIDs)
        let fallbackTracks = await appState.resolveFullTracks(ids: outOfFilterIDs)
        XCTAssertEqual(fallbackTracks.count, 5)
        appState.selectedTrackIDs = fallbackSet
        let firstRead = appState.selectedTracks.map(\.id)
        let secondRead = appState.selectedTracks.map(\.id)
        XCTAssertEqual(firstRead, secondRead, "selectedTracks fallback order must be deterministic.")

        // Bug #4: Double-click / Return during a broad FTS search ("Jazz") builds queue in EXACT same order as screen!
        appState.searchQuery = "Jazz"
        await waitUntil { appState.virtualizedRowCount > 1_000 && appState.virtualizedRowCount < 10_001 }
        let jazzScreenPage = try await appState.virtualizedTrackStore.fetchPage(
            offset: 0,
            limit: 250,
            sort: sort,
            query: "Jazz"
        )
        XCTAssertEqual(jazzScreenPage.count, 250)
        await appState.playTrackFromVirtualizedTable(
            id: jazzScreenPage[3].id,
            sort: sort,
            query: "Jazz",
            sourceID: nil
        )
        XCTAssertEqual(appState.queueCurrentIndex, 3)
        XCTAssertEqual(
            Array(appState.queueTrackIDs.prefix(250)),
            jazzScreenPage.map(\.id),
            "Double-click / Return during broad FTS search must build playback queue in exact on-screen order."
        )

        await appState.database.close()
    }
}
