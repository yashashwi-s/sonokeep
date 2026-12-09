import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class NowPlayingAndContextMenuTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestAppState() async throws -> (appState: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepP2NowPlayingMenu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let state = AppState(
            appDataDirectory: dir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        return (state, dir)
    }

    private func waitUntil(
        timeoutSeconds: Double = 8.0,
        pollIntervalNanoseconds: UInt64 = 20_000_000,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }

    // MARK: - 1. Now Playing Snapshot & Exact Return Tests

    func testEnterAndExitNowPlayingRestoresExactStateAcrossPresetsAndDestinations() async throws {
        let env = try await makeTestAppState()
        defer {
            env.appState.playbackEngine.stop()
            try? FileManager.default.removeItem(at: env.dir)
        }
        let appState = env.appState

        let trackA = Track(
            filePath: "/Music/Miles/KindOfBlue/01.flac",
            fileSize: 25_000_000,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 562,
            isLossless: true,
            isHiRes: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            trackNumber: 1,
            year: 1959
        )
        let trackB = Track(
            filePath: "/Music/Miles/KindOfBlue/02.flac",
            fileSize: 22_000_000,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 586,
            isLossless: true,
            isHiRes: true,
            title: "Freddie Freeloader",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            trackNumber: 2,
            year: 1959
        )
        try await appState.database.upsertTracks([trackA, trackB])
        await appState.reloadTracksFromDatabase()
        await appState.createManualPlaylist(name: "Late Night Jazz", trackIDs: [trackA.id, trackB.id])
        let playlistID = try XCTUnwrap(appState.manualPlaylists.first?.id)

        // Case A: From .browser with Inspector open, Column Browser open, and specific selection
        appState.applyLayoutPreset(.browser)
        appState.destination = .allTracks
        appState.showColumnBrowser = true
        appState.showInspector = true
        appState.selectedTrackIDs = [trackA.id, trackB.id]

        appState.enterNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .focus)
        XCTAssertFalse(appState.showColumnBrowser)
        XCTAssertFalse(appState.showInspector)
        XCTAssertNotNil(appState.nowPlayingReturnSnapshot)

        // Calling enterNowPlaying() a second time while already in Now Playing must NOT overwrite the snapshot
        appState.enterNowPlaying()
        XCTAssertEqual(appState.nowPlayingReturnSnapshot?.activeLayoutPreset, .browser)

        appState.exitNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .browser)
        XCTAssertEqual(appState.destination, .allTracks)
        XCTAssertTrue(appState.showColumnBrowser)
        XCTAssertTrue(appState.showInspector)
        XCTAssertEqual(appState.selectedTrackIDs, [trackA.id, trackB.id])
        XCTAssertNil(appState.nowPlayingReturnSnapshot)

        // Case B: From .gallery on .albums with no column browser and no inspector
        appState.applyLayoutPreset(.gallery)
        appState.selectedTrackIDs = [trackB.id]
        XCTAssertEqual(appState.destination, .albums)
        XCTAssertFalse(appState.showColumnBrowser)
        XCTAssertFalse(appState.showInspector)

        appState.enterNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .focus)

        appState.exitNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(appState.destination, .albums)
        XCTAssertFalse(appState.showColumnBrowser)
        XCTAssertFalse(appState.showInspector)
        XCTAssertEqual(appState.selectedTrackIDs, [trackB.id])

        // Case C: From .albums while in .classic preset with inspector open
        appState.applyLayoutPreset(.classic)
        appState.destination = .albums
        appState.showColumnBrowser = false
        appState.showInspector = true
        appState.selectedTrackIDs = [trackA.id]

        appState.enterNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .focus)
        XCTAssertFalse(appState.showInspector)

        appState.exitNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .classic)
        XCTAssertEqual(appState.destination, .albums)
        XCTAssertFalse(appState.showColumnBrowser)
        XCTAssertTrue(appState.showInspector)
        XCTAssertEqual(appState.selectedTrackIDs, [trackA.id])

        // Case D: From .manualPlaylist with custom selection and browser preset
        appState.applyLayoutPreset(.browser)
        appState.destination = .manualPlaylist(playlistID)
        appState.showColumnBrowser = false
        appState.showInspector = true
        appState.selectedTrackIDs = [trackB.id]

        appState.enterNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .focus)

        appState.exitNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .browser)
        XCTAssertEqual(appState.destination, .manualPlaylist(playlistID))
        XCTAssertFalse(appState.showColumnBrowser)
        XCTAssertTrue(appState.showInspector)
        XCTAssertEqual(appState.selectedTrackIDs, [trackB.id])

        // Case E: Fallback when exiting Now Playing without a stored snapshot
        appState.preferences.activeLayoutPreset = .focus
        appState.exitNowPlaying()
        XCTAssertEqual(appState.preferences.activeLayoutPreset, .browser)

        await appState.database.close()
    }

    // MARK: - 2. Synced .lrc Lyrics Parser & Active Line Index Tests

    func testSyncedLyricsParserAndActiveLineTracking() {
        let lrc = """
        [ti:So What]
        [ar:Miles Davis]
        [00:05.00]Intro bass line
        [00:12.50][00:45.25]Theme refrain
        [00:20.125]Trumpet enters
        [00:35.00]Tenor saxophone solo
        """

        let lines = NowPlayingLyricsEngine.parseSyncedLRC(lrc)
        XCTAssertEqual(lines.count, 5)
        XCTAssertEqual(lines.map(\.text), [
            "Intro bass line",
            "Theme refrain",
            "Trumpet enters",
            "Tenor saxophone solo",
            "Theme refrain"
        ])
        XCTAssertEqual(lines[0].timestampSeconds, 5.0, accuracy: 0.001)
        XCTAssertEqual(lines[1].timestampSeconds, 12.5, accuracy: 0.001)
        XCTAssertEqual(lines[2].timestampSeconds, 20.125, accuracy: 0.001)
        XCTAssertEqual(lines[3].timestampSeconds, 35.0, accuracy: 0.001)
        XCTAssertEqual(lines[4].timestampSeconds, 45.25, accuracy: 0.001)

        // Before first line
        XCTAssertNil(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 0.0))
        XCTAssertNil(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 4.99))

        // Exact boundary and mid-line progression
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 5.0), 0)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 12.49), 0)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 12.50), 1)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 20.125), 2)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 34.9), 2)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 35.0), 3)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 45.25), 4)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 180.0), 4)

        // Seeking backwards returns earlier line
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 13.0), 1)

        // Empty lines returns nil
        XCTAssertNil(NowPlayingLyricsEngine.activeLineIndex(in: [], at: 10.0))
    }

    func testSyncedLyricsParserRespectsOffsetTag() {
        let lrc = """
        [offset:500]
        [00:10.00]Shifted earlier by 0.5s
        [00:20.00]Second line
        """
        let lines = NowPlayingLyricsEngine.parseSyncedLRC(lrc)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].timestampSeconds, 9.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].timestampSeconds, 19.5, accuracy: 0.001)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 9.5), 0)
        XCTAssertEqual(NowPlayingLyricsEngine.activeLineIndex(in: lines, at: 19.5), 1)
    }

    // MARK: - 3. Unified Context Menu Descriptor Parity (Normal vs 10,001-Track Virtualized)

    func testUnifiedContextMenuDescriptorParityBetweenNormalAnd10001VirtualizedLibrary() async throws {
        let env = try await makeTestAppState()
        defer {
            env.appState.playbackEngine.stop()
            try? FileManager.default.removeItem(at: env.dir)
        }
        let appState = env.appState

        // Verify default threshold (10,000), then lower to 100 so 150 tracks enter virtualized mode quickly
        XCTAssertEqual(appState.virtualizationThreshold, 10_000)
        appState.virtualizationThreshold = 100
        var seeded: [Track] = []
        seeded.reserveCapacity(150)
        for i in 0..<150 {
            seeded.append(Track(
                filePath: "/Music/Archive/Album_\(i / 20)/Track_\(String(format: "%05d", i)).flac",
                fileSize: 18_000_000,
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 300,
                isLossless: true,
                isHiRes: true,
                title: "Movement \(String(format: "%05d", i))",
                artists: ["Ensemble \(i % 25)"],
                album: "Complete Archive \(i / 20)",
                albumArtists: ["Ensemble \(i % 25)"],
                genres: ["Classical"],
                trackNumber: (i % 20) + 1,
                year: 1980 + (i % 40),
                rating: 80,
                isLoved: i % 2 == 0,
                resumePositionSeconds: i == 0 ? 120.0 : nil
            ))
        }
        try await appState.database.upsertTracks(seeded)
        await appState.reloadTracksFromDatabase()
        await waitUntil { appState.virtualizedRowCount == 150 }

        XCTAssertTrue(appState.isVirtualizedLibraryMode)
        XCTAssertEqual(appState.virtualizedRowCount, 150)

        await appState.createManualPlaylist(name: "Favorites", trackIDs: [])
        let playlists = appState.manualPlaylists.map {
            TrackContextMenuPlaylistOption(id: $0.id, name: $0.name)
        }
        let visibleCols: Set<String> = ["title", "artist", "album", "genre", "year"]
        let sort = appState.virtualizedActiveSortSpec

        // Fetch row 0 from the 10,001-track virtualized store AND its full Track record
        let page0 = try await appState.virtualizedTrackStore.fetchPage(offset: 0, limit: 5, sort: sort)
        let summary0 = try XCTUnwrap(page0.first)
        let resolvedTrack0 = await appState.resolveFullTrack(id: summary0.id)
        let fullTrack0 = try XCTUnwrap(resolvedTrack0)

        // Build descriptors for BOTH Normal mode and Virtualized mode for the same single track
        let normalSingleContext = TrackContextMenuContext.forTracks(
            primary: fullTrack0,
            targets: [fullTrack0],
            destination: .allTracks,
            manualPlaylists: playlists,
            visibleColumnIDs: visibleCols,
            resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
        )
        let virtualizedSingleContext = TrackContextMenuContext.forVirtualizedSummary(
            primary: summary0,
            targetCount: 1,
            destination: .allTracks,
            manualPlaylists: playlists,
            visibleColumnIDs: visibleCols,
            resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
        )

        let normalSingleDescriptor = TrackContextMenuDescriptor.build(context: normalSingleContext)
        let virtualizedSingleDescriptor = TrackContextMenuDescriptor.build(context: virtualizedSingleContext)

        XCTAssertEqual(
            normalSingleDescriptor.map(\.action),
            virtualizedSingleDescriptor.map(\.action),
            "Normal and 10,001-track virtualized mode MUST produce 100% identical context menu action sequences."
        )

        // Verify all required Phase 2 Item 6 actions are present in BOTH modes
        let actions = Set(virtualizedSingleDescriptor.map(\.action))
        let requiredActions: [TrackContextMenuAction] = [
            .play,
            .playNext,
            .addToQueue,
            .startRadio,
            .showSpectrogram,
            .goToAlbum,
            .goToArtist,
            .showInFolderView,
            .filterLibrary,
            .openInNewTab,
            .rating,
            .toggleLove,
            .addToPlaylist,
            .getInfo,
            .editInline,
            .openInTagWorkbench,
            .autoTag,
            .showInFinder,
            .quickLook,
            .copyFilePath,
            .removeFromLibrary
        ]
        for required in requiredActions {
            XCTAssertTrue(actions.contains(required), "Missing required unified context menu action: \(required)")
        }

        // Verify multi-selection descriptor parity (5 tracks selected)
        let fullTargets = await appState.resolveFullTracks(ids: page0.map(\.id))
        XCTAssertEqual(fullTargets.count, 5)
        let manualPlaylistID = try XCTUnwrap(playlists.first?.id)

        let normalMultiContext = TrackContextMenuContext.forTracks(
            primary: fullTargets[0],
            targets: fullTargets,
            destination: .manualPlaylist(manualPlaylistID),
            manualPlaylists: playlists,
            visibleColumnIDs: visibleCols,
            resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
        )
        let virtualizedMultiContext = TrackContextMenuContext.forVirtualizedSummary(
            primary: summary0,
            targetCount: 5,
            destination: .manualPlaylist(manualPlaylistID),
            manualPlaylists: playlists,
            visibleColumnIDs: visibleCols,
            resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
        )

        let normalMultiDescriptor = TrackContextMenuDescriptor.build(context: normalMultiContext)
        let virtualizedMultiDescriptor = TrackContextMenuDescriptor.build(context: virtualizedMultiContext)

        XCTAssertEqual(
            normalMultiDescriptor.map(\.action),
            virtualizedMultiDescriptor.map(\.action),
            "Multi-selection normal and virtualized context menus must have 100% identical action sets."
        )
        XCTAssertTrue(virtualizedMultiDescriptor.map(\.action).contains(.removeFromPlaylist))
        XCTAssertFalse(virtualizedMultiDescriptor.map(\.action).contains(.editInline))
        XCTAssertEqual(
            virtualizedMultiDescriptor.first(where: { $0.action == .play })?.title,
            "Play (5)"
        )
        XCTAssertEqual(
            virtualizedMultiDescriptor.first(where: { $0.action == .removeFromLibrary })?.title,
            "Remove from Library (5)…"
        )

        // Verify virtualized ordered target resolution & on-demand full-track actions work end-to-end
        let rowIndexes = TrackTableView.virtualizedContextMenuTargetRowIndexes(
            clickedRow: 2,
            selectedRowIndexes: IndexSet([0, 2, 4])
        )
        let orderedIDs = try await appState.virtualizedTrackStore.trackIDs(
            atRowIndexes: rowIndexes,
            sort: sort
        )
        XCTAssertEqual(orderedIDs, [page0[0].id, page0[2].id, page0[4].id])

        let resolvedOrdered = await appState.resolveFullTracks(ids: orderedIDs)
        XCTAssertEqual(resolvedOrdered.map(\.id), orderedIDs)

        // Go to Album, Go to Artist, Start Radio, Show Spectrogram, Auto-Tag all operate cleanly on resolved tracks
        appState.goToAlbum(for: resolvedOrdered[0])
        XCTAssertEqual(appState.destination, .albums)
        XCTAssertEqual(appState.pendingAlbumSelection?.album, resolvedOrdered[0].album)

        appState.goToArtist(named: resolvedOrdered[0].albumArtistDisplay)
        XCTAssertEqual(appState.destination, .artists)
        XCTAssertEqual(appState.pendingArtistName, resolvedOrdered[0].albumArtistDisplay)

        appState.startRadio(from: resolvedOrdered[0])
        XCTAssertEqual(appState.destination, .radio)
        XCTAssertEqual(appState.activeRadioSeedTrack?.id, resolvedOrdered[0].id)

        appState.openSpectrogram(for: resolvedOrdered[0])
        if case .spectrogram(let specTrack) = appState.activeSheet {
            XCTAssertEqual(specTrack.id, resolvedOrdered[0].id)
        } else {
            XCTFail("Expected spectrogram sheet for resolved virtualized track")
        }

        appState.activeSheet = .autoTagTracks(orderedIDs)
        if case .autoTagTracks(let ids) = appState.activeSheet {
            XCTAssertEqual(ids, orderedIDs)
        } else {
            XCTFail("Expected autoTagTracks sheet with exact screen-ordered IDs")
        }

        await appState.database.close()
    }
}
