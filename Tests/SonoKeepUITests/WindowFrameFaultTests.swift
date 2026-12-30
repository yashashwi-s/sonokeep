import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The frame around the pages: what covers them makes room for the page that was asked for, and the lists of the filter bar and the
/// column browser follow the library.
@MainActor
final class WindowFrameFaultTests: XCTestCase {
    private func makeState(largeLibrary: Bool = false) async throws -> (state: AppState, songs: [Track]) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepFrame-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        if largeLibrary { state.virtualizationThreshold = 5 }
        let songs = (0..<12).map { number in
            Track(filePath: "/music/frame\(number).flac", format: .flac, title: "Song \(number)", album: "Album \(number)", genres: ["Jazz"])
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.isVirtualizedLibraryMode, largeLibrary)
        return (state, songs)
    }

    /// The menus offer these pages everywhere. Behind Now Playing and the theater nothing happened, and Back threw the choice away.
    func testAPageFromTheMenusIsNotOpenedBehindWhatCoversThePages() async throws {
        let (state, songs) = try await makeState()
        let commands: [(SidebarDestination, () -> Void)] = [
            (.eqAndDSP, { state.openDSPLab() }),
            (.eqAndDSP, { state.openABXComparator() }),
            (.eqAndDSP, { state.openNightContourAndClipping() }),
            (.eqAndDSP, { state.openToneConsoleAndEarMatch() }),
            (.radio, { state.openLiveInternetRadio() }),
            (.radio, { state.openDiscoveryLab() }),
            (.radio, { state.openWeightedMixer() }),
            (.radio, { state.startRadio(from: songs[0]) }),
            (.libraryHealth, { state.openAudioIntegrityVerifier() }),
            (.playQueue, { state.openListeningJournal() })
        ]
        for (number, (page, open)) in commands.enumerated() {
            state.destination = .albums
            state.enterNowPlaying()
            XCTAssertTrue(state.isInNowPlaying, "command \(number)")
            open()
            XCTAssertFalse(state.isInNowPlaying, "command \(number)")
            XCTAssertEqual(state.destination, page, "command \(number)")

            state.destination = .albums
            state.theaterPresented = true
            open()
            XCTAssertFalse(state.theaterPresented, "command \(number)")
            XCTAssertEqual(state.destination, page, "command \(number)")
        }
        state.destination = .albums
        state.enterNowPlaying()
        await state.handleOpenInbox()
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertEqual(state.destination, .inbox)
    }

    /// Leaving Now Playing brings the old selection back. The song whose raw tags were asked for has to win.
    func testRawTagsAskedForInNowPlayingShowThatSong() async throws {
        let (state, songs) = try await makeState()
        state.selectedTrackIDs = [songs[0].id]
        state.enterNowPlaying()
        state.openTrackInRawTagWorkbench(songs[3])
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertEqual(state.destination, .tagWorkbench)
        XCTAssertEqual(state.selectedTrackIDs, [songs[3].id])
    }

    /// A new tab from Now Playing opened unseen, and Back gave it the page of the old one.
    func testATabChosenInNowPlayingIsShown() async throws {
        let (state, _) = try await makeState()
        state.destination = .artists
        let first = state.activeTabID
        state.enterNowPlaying()
        state.openNewTab(destination: .albums)
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertEqual(state.destination, .albums)
        XCTAssertEqual(state.tabs.map(\.destination), [.artists, .albums])

        state.enterNowPlaying()
        state.cycleTab(delta: 1)
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertEqual(state.activeTabID, first)
        XCTAssertEqual(state.destination, .artists)
        XCTAssertEqual(state.tabs.map(\.destination), [.artists, .albums], "both tabs keep their page")

        state.enterNowPlaying()
        state.closeTab(id: first)
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertEqual(state.tabs.map(\.destination), [.albums])
        XCTAssertEqual(state.destination, .albums)

        state.theaterPresented = true
        state.openNewTab(destination: .genres)
        XCTAssertFalse(state.theaterPresented)
        XCTAssertEqual(state.destination, .genres)
    }

    /// New Tab in the menu, the button beside the tabs and ⌘K opened All Tracks. Its own key, ⌘T, opened the same page a second time.
    func testTheKeyForNewTabOpensWhatTheMenuOpens() async throws {
        let (state, _) = try await makeState()
        state.destination = .artists
        state.performCommand(.newWorkspaceTab)
        XCTAssertEqual(state.tabs.map(\.destination), [.artists, .allTracks])
        XCTAssertEqual(state.destination, .allTracks)
    }

    /// The outputs, bookmarks, speed, Customize and Get Info opened in the library, which the theater covers: grey, or not to be seen at all.
    func testWhatOpensInTheLibraryLeavesTheTheater() {
        let state = AppState(inMemory: true)
        state.destination = .allTracks
        let commands: [(String, () -> Void)] = [
            ("Output Devices", { state.performCommand(.openAudioOutput) }),
            ("Bookmarks", { state.performCommand(.showBookmarks) }),
            ("Auto-DJ Rules", { state.performCommand(.openAutoDJRules) }),
            ("Playback Speed Controls", { state.showPlaybackSpeedPopover = true }),
            ("Annotated Folio", { state.openAnnotatedFolio() }),
            ("Customize", { state.performCommand(.openCustomisationStudio) }),
            ("Get Info", { state.setStudioRightPanel(.artworkInspector) }),
            ("Hide Right Panel", { state.performCommand(.toggleRightPanel) })
        ]
        for (name, open) in commands {
            state.theaterPresented = true
            open()
            XCTAssertFalse(state.theaterPresented, name)
        }
        state.theaterPresented = true
        XCTAssertFalse(state.canToggleFilterBar)
        XCTAssertFalse(state.canToggleColumnBrowser)
        // Closing something there is no reason to leave it.
        state.studioPresented = false
        state.showBookmarksPopover = false
        XCTAssertTrue(state.theaterPresented)
    }

    /// In a library of over 10,000 songs the column browser kept its old genres and artists after a scan or an edit.
    func testTheColumnBrowserNoticesNewSongsInALargeLibrary() async throws {
        let (state, songs) = try await makeState(largeLibrary: true)
        state.destination = .allTracks
        let before = ColumnBrowserView.cacheKey(for: state)
        await state.setTrackRating(trackID: songs[0].id, rating: 80)
        XCTAssertEqual(ColumnBrowserView.cacheKey(for: state), before, "stars are no reason to read all genres again")

        try await state.database.upsertTracks([
            Track(filePath: "/music/new.flac", format: .flac, title: "New", album: "New", genres: ["Krautrock"])
        ])
        await state.reloadTracksFromDatabase()
        let after = ColumnBrowserView.cacheKey(for: state)
        XCTAssertNotEqual(after, before)
        XCTAssertFalse(ColumnBrowserView.isPresentationOnlyChange(from: before, to: after))
    }

    /// The Genre and Decade menus of the filter bar were only read again when the number of songs changed, and never when that
    /// happened on a page without the bar.
    func testTheMenusOfTheFilterBarFollowEditsAndPages() async throws {
        for largeLibrary in [false, true] {
            let (state, songs) = try await makeState(largeLibrary: largeLibrary)
            state.showFocusBar = true
            if !largeLibrary {
                state.destination = .home
                let onHome = MainWindowView.FilterMenusKey(state)
                state.destination = .allTracks
                XCTAssertNotEqual(onHome, MainWindowView.FilterMenusKey(state))
            }
            let before = MainWindowView.FilterMenusKey(state)

            var edited = songs[4]
            edited.genres = ["Krautrock"]
            try await state.database.upsertTracks([edited])
            state.applyUpsertedTracks([edited])
            let after = MainWindowView.FilterMenusKey(state)
            XCTAssertNotEqual(after, before, "large library: \(largeLibrary)")
            await state.setTrackRating(trackID: songs[0].id, rating: 80)
            XCTAssertEqual(MainWindowView.FilterMenusKey(state), after, "large library: \(largeLibrary)")

            let second = state.makeSecondaryBrowserState()
            second.destination = .allTracks
            second.showFocusBar = true
            let there = MainWindowView.FilterMenusKey(second)
            state.applyUpsertedTracks([songs[4]])
            XCTAssertNotEqual(MainWindowView.FilterMenusKey(second), there, "the second window, large library: \(largeLibrary)")
            let edits = MainWindowView.FilterMenusKey(second)
            await state.setTrackRating(trackID: songs[1].id, rating: 60)
            XCTAssertEqual(MainWindowView.FilterMenusKey(second), edits, "the second window, large library: \(largeLibrary)")
        }
    }

    /// The status bar said "virtual:decade · 1970s".
    func testAFilterIsNamedAsItsListIs() {
        let tag = VirtualTagDefinition(key: "mood", displayName: "Stimmung", expression: "")
        XCTAssertEqual(ActiveFilterRules.name(ofExtra: "virtual:mood", virtualTags: [tag]), "Stimmung")
        XCTAssertEqual(ActiveFilterRules.name(ofExtra: "custom:Occasion", virtualTags: [tag]), "Occasion")
        XCTAssertEqual(ActiveFilterRules.name(ofExtra: "virtual:gone", virtualTags: []), "gone")
    }

    /// In a library of over 10,000 songs every song stood below the commands that have its letters somewhere: "creep" and Return
    /// made a backup, because of "Create Database Backup".
    func testASongIsFoundBeforeACommandThatOnlyHasItsLetters() async throws {
        var songs = MacRobot.songs(40)
        songs[17].title = "Creep"
        let creep = songs[17].id
        let robot = try await MacRobot(tracks: songs) { state in
            state.virtualizationThreshold = 5
            await state.reloadTracksFromDatabase()
            state.destination = .allTracks
        }
        defer { robot.close() }
        XCTAssertTrue(robot.state.isVirtualizedLibraryMode)
        robot.state.isCommandPalettePresented = true
        await robot.settle(0.6)
        await robot.type("creep")
        await robot.settle(1)
        await robot.press("return")
        XCTAssertFalse(robot.state.isCommandPalettePresented)
        let plays = await eventually { robot.state.queueTrackIDs.contains(creep) }
        XCTAssertTrue(plays)
    }

    func testHowWellASongFitsTheWords() {
        let song = Track(filePath: "/music/creep.flac", format: .flac, title: "Creep", artists: ["Radiohead"], album: "Pablo Honey")
        XCTAssertEqual(CommandPaletteView.score(of: song, for: "creep", options: .caseInsensitive), 1100)
        XCTAssertEqual(CommandPaletteView.score(of: song, for: "head", options: .caseInsensitive), 680)
        XCTAssertEqual(CommandPaletteView.score(of: song, for: "pablo", options: .caseInsensitive), 880)
        XCTAssertEqual(CommandPaletteView.score(of: song, for: "stairs", options: .caseInsensitive), 0)
    }
}
