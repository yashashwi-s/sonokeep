import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// What the player, the tabs and the second window show is what the library holds, in a small and in a large one.
@MainActor
final class WindowsTabsAndPlayerAgreeTests: XCTestCase {
    private func makeState(largeLibrary: Bool = false) async throws -> (state: AppState, songs: [Track]) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAgree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        if largeLibrary { state.virtualizationThreshold = 5 }
        let songs = (0..<12).map { number -> Track in
            var song = Track(
                filePath: "/music/agree\(number).flac", format: .flac, durationSeconds: 100, title: "Song \(number)",
                album: String(format: "Album %02d", number), trackNumber: 1
            )
            song.dateAdded = Date(timeIntervalSince1970: 1_700_000_000 + Double(number) * 100)
            return song
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.isVirtualizedLibraryMode, largeLibrary)
        return (state, songs)
    }

    func testStarsAndHeartsStayWhenAnOlderRowArrivesWhileTheyAreSaved() async throws {
        for largeLibrary in [false, true] {
            let (state, songs) = try await makeState(largeLibrary: largeLibrary)
            let song = songs[0]
            state.currentTrack = song
            let rating = Task { await state.setTrackRating(trackID: song.id, rating: 80) }
            while state.currentTrack?.rating != 80 { await Task.yield() }
            // A watched folder reports the file, read before the stars were saved.
            state.applyUpsertedTracks([song])
            await rating.value
            XCTAssertEqual(state.currentTrack?.rating, 80, "large library: \(largeLibrary)")

            let heart = Task { await state.setTrackLoved(trackID: song.id, isLoved: true) }
            while state.currentTrack?.isLoved != true { await Task.yield() }
            state.applyUpsertedTracks([song])
            await heart.value
            XCTAssertEqual(state.currentTrack?.isLoved, true, "large library: \(largeLibrary)")
        }
    }

    func testTheSongInThePlayerFollowsTheLibrary() async throws {
        for largeLibrary in [false, true] {
            let (state, songs) = try await makeState(largeLibrary: largeLibrary)
            state.currentTrack = songs[0]
            // As after a sync with the phone or a moved folder.
            var row = songs[0]
            row.isLoved = true
            row.filePath = "/elsewhere/agree0.flac"
            try await state.database.upsertTracks([row])
            await state.reloadTracksFromDatabase()
            XCTAssertEqual(state.currentTrack?.isLoved, true, "large library: \(largeLibrary)")
            XCTAssertEqual(state.currentTrack?.filePath, row.filePath, "large library: \(largeLibrary)")
        }
    }

    func testATabBesideAPlaylistHasItsOwnOrder() async throws {
        let (state, songs) = try await makeState()
        await state.createManualPlaylist(name: "Evening", trackIDs: [songs[3].id, songs[1].id])
        let playlist = SidebarDestination.manualPlaylist(try XCTUnwrap(state.manualPlaylists.first?.id))
        state.destination = .allTracks
        let byAlbum = TrackSortSpec(field: "album", ascending: true)
        state.sortSpec = byAlbum
        let first = state.activeTabID

        state.openNewTab(destination: playlist)
        let second = state.activeTabID
        XCTAssertEqual(state.displayedTracks.map(\.id), [songs[3].id, songs[1].id], "A playlist opens in its own order")
        state.selectTab(id: first)
        XCTAssertEqual(state.sortSpec, byAlbum)

        let byTitle = TrackSortSpec(field: "title", ascending: true)
        state.selectTab(id: second)
        state.sortSpec = byTitle
        state.openNewTab(destination: .albums)
        state.selectTab(id: second)
        XCTAssertEqual(state.sortSpec, byTitle, "The order chosen in the playlist stays with its tab")
        state.selectTab(id: first)
        XCTAssertEqual(state.sortSpec, byAlbum, "and does not change the page in the other tab")
    }

    func testPlayBeginsWithTheTopSongOfTheWindowItWasPressedIn() async throws {
        let (first, songs) = try await makeState(largeLibrary: true)
        first.destination = .allTracks
        let second = first.makeSecondaryBrowserState()
        second.destination = .recentlyAdded
        await first.filterTask?.value
        await second.filterTask?.value
        XCTAssertEqual(second.virtualizedRowCount, songs.count)
        second.togglePlayPause()
        let hasBegun = await eventually { first.queueManager.currentTrackID != nil }
        XCTAssertTrue(hasBegun)
        XCTAssertEqual(first.queueManager.queue.first, songs.last?.id)
    }

    func testTheSecondWindowShowsTheSwitchesOfTheFirst() async throws {
        let (first, _) = try await makeState()
        let second = first.makeSecondaryBrowserState()
        let cursorBefore = first.cursorFollowsPlayback, playbackBefore = first.playbackFollowsCursor
        defer {
            first.setCursorFollowsPlayback(cursorBefore)
            first.setPlaybackFollowsCursor(playbackBefore)
        }
        for isOn in [true, false] {
            second.setCursorFollowsPlayback(isOn)
            second.setPlaybackFollowsCursor(isOn)
            XCTAssertEqual(second.cursorFollowsPlayback, isOn)
            XCTAssertEqual(second.playbackFollowsCursor, isOn)
        }
        first.databaseOpenError = "The disk is full."
        XCTAssertEqual(second.databaseOpenError, "The disk is full.")
        first.databaseOpenError = nil
        XCTAssertNil(second.databaseOpenError)
    }
}
