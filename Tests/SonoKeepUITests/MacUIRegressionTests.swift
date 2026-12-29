import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Covers the faults found in the Mac interface audit: covers and lyrics reaching the wrong file,
/// large selections freezing the window, and selections or filters changing on their own.
@MainActor
final class MacUIRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func makeState() async throws -> (state: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMacUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(
            appDataDirectory: dir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return (state, dir)
    }

    private func picture(_ kind: ArtworkKind, shade: UInt8) throws -> EmbeddedArtwork {
        EmbeddedArtwork(
            kind: kind,
            mimeType: "image/png",
            width: 8,
            height: 8,
            data: try TestFixtures.makeSolidPNG(width: 8, height: 8, r: shade, g: 40, b: 90)
        )
    }

    /// The pictures inside a file, by kind.
    private func pictures(in url: URL) throws -> [ArtworkKind: Data] {
        Dictionary(
            try MetadataIO.extractArtworks(from: url).map { ($0.kind, $0.data) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func makeTracks(_ count: Int) -> [Track] {
        (0..<count).map { index in
            Track(
                filePath: "/Records/Album \(index / 12)/\(index).flac",
                format: .flac,
                isLossless: true,
                title: String(format: "Track %05d", index),
                artists: ["Artist \(index % 40)"],
                album: "Album \(index / 12)",
                trackNumber: index % 12 + 1,
                rating: index % 2 == 0 ? 20 : 60
            )
        }
    }

    private func seconds(since start: Date) -> Double {
        Date().timeIntervalSince(start)
    }

    // MARK: - Artwork

    func testArtworkEditChangesOnlyTheNamedPicture() throws {
        let front = try picture(.frontCover, shade: 10)
        let back = try picture(.backCover, shade: 20)
        let page1 = try picture(.booklet, shade: 30)
        let page2 = try picture(.booklet, shade: 40)
        let all = [front, back, page1, page2]

        let newFront = try picture(.frontCover, shade: 50)
        XCTAssertEqual(EmbeddedArtworkEdit.replace(newFront).applied(to: all), [newFront, back, page1, page2])

        let newPage = try picture(.booklet, shade: 60)
        XCTAssertEqual(EmbeddedArtworkEdit.replace(newPage, page: 1).applied(to: all), [front, back, page1, newPage])
        XCTAssertEqual(EmbeddedArtworkEdit.add(newPage).applied(to: all), all + [newPage])
        XCTAssertEqual(EmbeddedArtworkEdit.remove(.booklet, page: 0).applied(to: all), [front, back, page2])
        XCTAssertEqual(EmbeddedArtworkEdit.remove(.booklet).applied(to: all), [front, back])

        // A new front cover goes first, because some players only read the first picture.
        XCTAssertEqual(EmbeddedArtworkEdit.replace(newFront).applied(to: [back]), [newFront, back])
        // Removing something the file does not have changes nothing.
        XCTAssertEqual(EmbeddedArtworkEdit.remove(.media).applied(to: all), all)
    }

    func testEmbeddingOnePictureAcrossAlbumsKeepsEachFilesOwnPictures() async throws {
        let (state, dir) = try await makeState()
        let first = dir.appendingPathComponent("A/01.wav")
        let second = dir.appendingPathComponent("B/01.wav")
        let frontA = try picture(.frontCover, shade: 10)
        let backA = try picture(.backCover, shade: 20)
        let frontB = try picture(.frontCover, shade: 110)
        let bookletB = try picture(.booklet, shade: 120)
        try TestFixtures.writeTaggedWAV(to: first, title: "One", album: "Album A", artworks: [frontA, backA])
        try TestFixtures.writeTaggedWAV(to: second, title: "Two", album: "Album B", artworks: [frontB, bookletB])

        let tracks = try [first, second].map { try MetadataIO.readTrack(at: $0).track }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        state.preferences.tagWritePolicy = .canWriteTags

        let newBack = try picture(.backCover, shade: 200)
        let edits = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, EmbeddedArtworkEdit.replace(newBack)) })
        let saved = await state.commitTagEdits(updatedTracks: tracks, operationName: "Embed Back Cover", artworkEdits: edits)
        XCTAssertTrue(saved)

        XCTAssertEqual(try pictures(in: first), [.frontCover: frontA.data, .backCover: newBack.data])
        XCTAssertEqual(
            try pictures(in: second),
            [.frontCover: frontB.data, .booklet: bookletB.data, .backCover: newBack.data],
            "The second album must keep its own front cover and booklet"
        )
    }

    func testReplacingFrontCoverKeepsBackCoverAndUpdatesTheLibrary() async throws {
        let (state, dir) = try await makeState()
        let url = dir.appendingPathComponent("A/01.wav")
        let back = try picture(.backCover, shade: 20)
        try TestFixtures.writeTaggedWAV(to: url, title: "One", artworks: [try picture(.frontCover, shade: 10), back])

        let track = try MetadataIO.readTrack(at: url).track
        try await state.database.upsertTracks([track])
        await state.reloadTracksFromDatabase()
        state.preferences.tagWritePolicy = .canWriteTags

        let newFront = try picture(.frontCover, shade: 230)
        let saved = await state.commitTagEdits(
            updatedTracks: [track],
            operationName: "Set Cover",
            artworkEdits: [track.id: .replace(newFront)]
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(try pictures(in: url), [.frontCover: newFront.data, .backCover: back.data])
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, ArtworkManager.inspectImage(newFront.data)?.sha256)
        XCTAssertEqual(state.tracksByID[track.id]?.hasBackCover, true)
    }

    func testNothingIsWrittenWhenOneFilesPicturesCannotBeRead() async throws {
        let (state, dir) = try await makeState()
        let good = dir.appendingPathComponent("A/01.wav")
        let missing = dir.appendingPathComponent("A/02.wav")
        for url in [good, missing] {
            try TestFixtures.writeTaggedWAV(to: url, title: url.lastPathComponent, artworks: [try picture(.frontCover, shade: 10)])
        }
        let tracks = try [good, missing].map { try MetadataIO.readTrack(at: $0).track }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        state.preferences.tagWritePolicy = .canWriteTags
        try FileManager.default.removeItem(at: missing)
        let before = try Data(contentsOf: good)

        let newBack = try picture(.backCover, shade: 200)
        let edits = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, EmbeddedArtworkEdit.replace(newBack)) })
        let saved = await state.commitTagEdits(updatedTracks: tracks, operationName: "Embed Back Cover", artworkEdits: edits)
        XCTAssertFalse(saved)
        XCTAssertEqual(try Data(contentsOf: good), before)
    }

    // MARK: - Lyrics

    func testLyricsNeverMoveToAnotherSong() {
        let songA = UUID()
        let songB = UUID()
        var editor = LyricsEditorSession()

        editor.show(songA)
        XCTAssertFalse(editor.isReady, "Nothing may be saved before the song's own lyrics have loaded")
        XCTAssertTrue(editor.applyLoaded(LyricsData(plainText: "A words", syncedLRC: "[00:01.00]A words"), for: songA))
        XCTAssertTrue(editor.isReady)

        // The song changes while A's online lookup is still running.
        editor.show(songB)
        XCTAssertFalse(editor.isReady)
        XCTAssertFalse(editor.applyLookup(LyricsData(plainText: "A online"), for: songA))
        XCTAssertFalse(editor.applyLoaded(LyricsData(plainText: "A late"), for: songA))
        XCTAssertFalse(editor.applyLookup(LyricsData(plainText: "B online"), for: songB), "B's saved lyrics must load first")

        XCTAssertTrue(editor.applyLoaded(LyricsData(plainText: "B words"), for: songB))
        XCTAssertEqual(editor.plainText, "B words")
        XCTAssertEqual(editor.syncedLRC, "", "A's synced lyrics must not stay behind")
        XCTAssertEqual(editor.textTrackID, songB)
    }

    func testLoadingAndLookupsKeepTypedAndSyncedLyrics() {
        let song = UUID()
        var editor = LyricsEditorSession()
        editor.show(song)
        editor.applyLoaded(LyricsData(syncedLRC: "[00:01.00]Timed"), for: song)

        // Plain text from the web must not erase timing that is already there.
        XCTAssertTrue(editor.applyLookup(LyricsData(plainText: "Plain"), for: song))
        XCTAssertEqual(editor.syncedLRC, "[00:01.00]Timed")
        XCTAssertEqual(editor.plainText, "Plain")

        editor.plainText = "Typed by hand"
        XCTAssertFalse(editor.applyLoaded(LyricsData(plainText: "From disk"), for: song))
        XCTAssertEqual(editor.plainText, "Typed by hand")
    }

    /// Text pasted into the editor for timed lyrics, which opens first, was saved where no page shows it.
    func testTextWithoutTimesInTheTimedEditorIsSavedAsPlainLyrics() {
        let song = UUID()
        var editor = LyricsEditorSession()
        editor.show(song)
        editor.applyLoaded(LyricsData(), for: song)
        editor.syncedLRC = "First line\nSecond line"
        XCTAssertEqual(editor.lyrics.plainText, "First line\nSecond line")
        XCTAssertNil(editor.lyrics.syncedLRC)

        editor.syncedLRC = "[00:01.00]First line"
        XCTAssertEqual(editor.lyrics.syncedLRC, "[00:01.00]First line")
        XCTAssertNil(editor.lyrics.plainText)
    }

    /// After an undo or a sync the inspector kept the old words, and the next save put them back.
    func testLyricsChangedInTheLibraryAreShownUnlessSomethingIsNotSaved() {
        let song = UUID()
        var editor = LyricsEditorSession()
        editor.show(song)
        editor.applyLoaded(LyricsData(plainText: "Old"), for: song)
        XCTAssertFalse(editor.applyChangeInLibrary(LyricsData(plainText: "Other song"), for: UUID()))
        XCTAssertTrue(editor.applyChangeInLibrary(LyricsData(plainText: "New"), for: song))
        XCTAssertEqual(editor.plainText, "New")
        XCTAssertTrue(editor.isReady)

        editor.plainText = "New and typed"
        XCTAssertFalse(editor.applyChangeInLibrary(LyricsData(plainText: "Synced"), for: song))
        XCTAssertEqual(editor.plainText, "New and typed")
        editor.markSaved()
        XCTAssertTrue(editor.applyChangeInLibrary(LyricsData(plainText: "New"), for: song), "Undo of what was saved here")
        XCTAssertEqual(editor.plainText, "New")
    }

    /// Ten of forty lines timed in the Sync Studio, then "Embed in Tag": the other thirty were gone.
    func testLinesWithoutATimeComeBackFromTheSyncStudio() {
        let song = UUID()
        var editor = LyricsEditorSession()
        editor.show(song)
        editor.applyLoaded(LyricsData(), for: song)
        editor.syncedLRC = "[00:01.00]One"
        XCTAssertTrue(editor.applyPlainText(savedByStudio: LyricsData(plainText: "One\nTwo", syncedLRC: "[00:01.00]One"), for: song))
        XCTAssertEqual(editor.lyrics.plainText, "One\nTwo")
        XCTAssertFalse(editor.applyPlainText(savedByStudio: LyricsData(plainText: "Other"), for: song), "Plain lyrics of the page stay")
        XCTAssertEqual(editor.plainText, "One\nTwo")
    }

    // MARK: - Large selections

    func testReplacingTracksIsOnePassOverTheLibrary() {
        let library = makeTracks(12_000)
        let changed = library.reversed().map { track -> Track in
            var copy = track
            copy.rating = 100
            return copy
        }
        let added = Track(filePath: "/Records/new.flac", format: .flac, title: "New")

        var result = library
        let start = Date()
        AppState.replaceTracks(in: &result, with: changed + [added], appendingMissing: true)
        XCTAssertLessThan(seconds(since: start), timeLimit(3), "Replacing tracks must not search the library once per track")

        XCTAssertEqual(result.count, library.count + 1)
        XCTAssertEqual(result.prefix(library.count).map(\.id), library.map(\.id), "Order must not change")
        XCTAssertTrue(result.prefix(library.count).allSatisfy { $0.rating == 100 })
        XCTAssertEqual(result.last?.id, added.id)

        var unchanged = library
        AppState.replaceTracks(in: &unchanged, with: [added], appendingMissing: false)
        XCTAssertEqual(unchanged.count, library.count)
    }

    func testRatingLovingAndRemovingTwelveThousandTracksStaysWithinBudget() async throws {
        let (state, _) = try await makeState()
        // Keep every track in memory, where copying the library once per track used to freeze the app.
        state.virtualizationThreshold = 50_000
        let library = makeTracks(12_000)
        let ids = library.map(\.id)
        try await state.database.upsertTracks(library)
        await state.reloadTracksFromDatabase()
        XCTAssertFalse(state.isVirtualizedLibraryMode)
        XCTAssertEqual(state.allTracks.count, library.count)

        var revision = state.libraryDataRevision
        var start = Date()
        await state.setTracksRating(trackIDs: ids, rating: 100)
        XCTAssertLessThan(seconds(since: start), timeLimit(15))
        XCTAssertTrue(state.allTracks.allSatisfy { $0.rating == 100 })
        XCTAssertEqual(state.tracksByID[ids[0]]?.rating, 100)
        XCTAssertEqual(state.libraryDataRevision, revision + 1, "One rating action must refresh the window once")

        revision = state.libraryDataRevision
        start = Date()
        await state.setTracksLoved(trackIDs: ids, isLoved: true)
        XCTAssertLessThan(seconds(since: start), timeLimit(15))
        XCTAssertTrue(state.allTracks.allSatisfy(\.isLoved))
        XCTAssertEqual(state.libraryDataRevision, revision + 1)

        // The steps an undo of the rating runs.
        start = Date()
        await state.applyIndividualRatings(
            library.map { ($0.id, $0.rating) },
            expectedLibraryGen: state.activeLibraryGeneration
        )
        XCTAssertLessThan(seconds(since: start), timeLimit(15))
        XCTAssertEqual(state.tracksByID[ids[0]]?.rating, 20)
        XCTAssertEqual(state.tracksByID[ids[1]]?.rating, 60)
        XCTAssertEqual(state.tracksByID[ids[1]]?.isLoved, true, "Undoing a rating must not undo Love")
        let stored = try await state.database.fetchTrack(id: ids[1])
        XCTAssertEqual(stored?.rating, 60)

        start = Date()
        await state.removeTracksFromLibrary(Set(ids.dropLast()))
        XCTAssertLessThan(seconds(since: start), timeLimit(15))
        XCTAssertEqual(state.allTracks.map(\.id), [ids[ids.count - 1]])
        XCTAssertEqual(state.tracksByID.count, 1)
    }

    func testRatingDuringAReloadStaysOnScreen() async throws {
        let (state, _) = try await makeState()
        state.virtualizationThreshold = 50_000
        let library = makeTracks(12_000)
        let ids = library.map(\.id)
        try await state.database.upsertTracks(library)
        await state.reloadTracksFromDatabase()

        // The reload has read the old ratings, or is about to, when the new ones are set.
        let reload = Task { await state.reloadTracksFromDatabase() }
        try await Task.sleep(nanoseconds: 20_000_000)
        await state.setTracksRating(trackIDs: ids, rating: 100)
        await reload.value
        XCTAssertTrue(state.allTracks.allSatisfy { $0.rating == 100 })
        XCTAssertEqual(state.tracksByID[ids[0]]?.rating, 100)
    }

    func testRatingWhileALargeLibraryLoadsStaysOnScreen() async throws {
        let (state, _) = try await makeState()
        state.virtualizationThreshold = 500
        let library = makeTracks(12_000)
        let ids = Array(library.map(\.id).prefix(50))
        try await state.database.upsertTracks(library)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        let load = Task { await state.ensureAllTracksHydratedIfNeeded() }
        try await Task.sleep(nanoseconds: 20_000_000)
        await state.setTracksRating(trackIDs: ids, rating: 100)
        await load.value
        XCTAssertEqual(state.allTracks.count, library.count)
        for id in ids { XCTAssertEqual(state.tracksByID[id]?.rating, 100) }
    }

    func testSelectAllInALargeLibraryResolvesEveryTrackInOrder() async throws {
        let (state, _) = try await makeState()
        state.virtualizationThreshold = 500
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        let library = makeTracks(3_000)
        try await state.database.upsertTracks(library.shuffled())
        await state.reloadTracksFromDatabase()
        await eventually { state.virtualizedRowCount == library.count }
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        state.selectedTrackIDs = Set(library.map(\.id))
        await eventually { state.resolvedSelectedTracks.count == library.count }
        XCTAssertEqual(state.resolvedSelectedTracks.map(\.id), library.map(\.id))
    }

    // MARK: - Playlists and selection

    func testRemovingOneCopyFromAPlaylistKeepsTheOther() async throws {
        let (state, _) = try await makeState()
        let tracks = makeTracks(3)
        let (a, b, c) = (tracks[0].id, tracks[1].id, tracks[2].id)
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Twice", trackIDs: [a, b, a, c])
        let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Twice" })

        await state.removeTracks([a: IndexSet(integer: 1)], fromManualPlaylist: playlist.id)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == playlist.id }?.trackIDs, [a, b, c])

        XCTAssertEqual(AppState.removing([a: IndexSet(integer: 0)], from: [a, b, a, c]), [b, a, c])
        XCTAssertEqual(AppState.removing([a: IndexSet([0, 1]), c: IndexSet(integer: 0)], from: [a, b, a, c]), [b])
    }

    func testPickedCopyStaysSelectedWhenTheTableRefreshes() async throws {
        let (state, _) = try await makeState()
        let tracks = makeTracks(3)
        let repeated = [tracks[0], tracks[1], tracks[0], tracks[2]]
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Twice", trackIDs: repeated.map(\.id))
        let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Twice" })
        state.destination = .manualPlaylist(playlist.id)

        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        table.allowsMultipleSelection = true
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table

        func refresh(_ tracks: [Track], revision: Int, selected: Set<UUID>) {
            coordinator.applyUpdate(
                tracks: tracks, displayedTracksRevision: revision,
                isUsingAppStateDisplayedTracks: true, isVirtualizedMode: false,
                virtualizedRowCount: 0, virtualizedQueryRevision: state.virtualizedQueryRevision,
                virtualizedQuery: "", virtualizedSourceID: nil, virtualizedSortSpec: state.sortSpec,
                columns: TableColumnConfig.defaults, sortSpec: state.sortSpec, groupByField: nil,
                destination: .manualPlaylist(playlist.id), selectedTrackIDs: selected, currentTrackID: nil,
                playbackStatus: .stopped, virtualTags: [], textSize: .standard,
                palette: SKTokens.palette(for: .studio), pendingRevealTrackID: nil, onRevealCompleted: nil
            )
        }

        refresh(repeated, revision: 1, selected: [])
        XCTAssertEqual(table.numberOfRows, 4)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        refresh(repeated, revision: 1, selected: [tracks[0].id])
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))

        // A rating change refreshes the rows without moving the selection to the other copy.
        let rated = repeated.map { track -> Track in
            var copy = track
            copy.rating = 100
            return copy
        }
        refresh(rated, revision: 2, selected: [tracks[0].id])
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))
        withExtendedLifetime(scroll) {}
    }

    func testRenamingAPlaylistInASecondWindowReachesTheFirst() async throws {
        let (state, _) = try await makeState()
        let tracks = makeTracks(2)
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Before", trackIDs: tracks.map(\.id))
        let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Before" })

        let secondWindow = state.makeSecondaryBrowserState()
        await secondWindow.renameManualPlaylist(id: playlist.id, to: "After")

        let renamed = try XCTUnwrap(state.manualPlaylists.first { $0.id == playlist.id })
        XCTAssertEqual(renamed.name, "After")
        XCTAssertEqual(renamed.trackIDs, tracks.map(\.id))
    }

    // MARK: - Tabs and filters

    func testCustomColumnFiltersStayInTheirOwnTab() async throws {
        let (state, _) = try await makeState()
        let firstTab = state.activeTabID
        state.extraFacetSelections = ["custom:edition": ["Remaster"]]

        state.openNewTab()
        let secondTab = state.activeTabID
        XCTAssertNotEqual(firstTab, secondTab)
        XCTAssertTrue(state.extraFacetSelections.isEmpty, "A new tab must start without the other tab's filter")

        state.selectTab(id: firstTab)
        XCTAssertEqual(state.extraFacetSelections, ["custom:edition": ["Remaster"]])
        state.selectTab(id: secondTab)
        XCTAssertTrue(state.extraFacetSelections.isEmpty)
    }

    func testSavedSmartPlaylistMatchesTheFilteredList() async throws {
        let (state, _) = try await makeState()
        func track(_ number: Int, artist: String, genre: String, year: Int, edition: String? = nil) -> Track {
            Track(
                filePath: "/Records/\(number).flac",
                format: .flac,
                isLossless: true,
                title: "Song \(number)",
                artists: [artist],
                album: "Album \(number)",
                genres: genre.isEmpty ? [] : [genre],
                year: year,
                customFields: edition.map { ["edition": [$0]] } ?? [:]
            )
        }
        let library = [
            track(1, artist: "Miles Davis", genre: "Jazz", year: 1959, edition: "Remaster"),
            track(2, artist: "Bill Evans", genre: "Jazz", year: 1961),
            track(3, artist: "Miles Davis", genre: "Rock", year: 1970),
            track(4, artist: "Dave Brubeck", genre: "Jazz", year: 1959),
            track(5, artist: "Bill Evans", genre: "", year: 1959)
        ]
        try await state.database.upsertTracks(library)
        await state.reloadTracksFromDatabase()
        state.destination = .allTracks
        state.showColumnBrowser = true

        func check(_ expected: [Int], line: UInt = #line) {
            state.recomputeDisplayedTracks()
            let expectedIDs = Set(expected.map { library[$0 - 1].id })
            XCTAssertEqual(Set(state.displayedTracks.map(\.id)), expectedIDs, "On screen", line: line)
            let saved = state.smartPlaylistEvaluator.evaluate(
                state.smartPlaylistForActiveFilters(name: "Saved"),
                tracks: state.allTracks,
                virtualTagDefinitions: state.virtualTags
            )
            XCTAssertEqual(Set(saved.map(\.id)), expectedIDs, "Saved playlist", line: line)
        }

        state.searchQuery = "miles OR bill"
        check([1, 2, 3, 5])
        state.columnBrowserSelections = [.genre: ["Jazz"]]
        check([1, 2])
        // These songs have no album artist, so the app shows and filters by the track artist.
        state.metadataPivotFilters = [MetadataPivotFilter(field: .albumArtist, value: "Bill Evans")]
        check([2])

        state.metadataPivotFilters = []
        state.columnBrowserSelections = [.genre: ["(No Genre)"]]
        check([5])
        state.columnBrowserSelections = [.decade: ["1950s"], .albumArtist: ["Miles Davis", "Dave Brubeck"]]
        state.searchQuery = ""
        check([1, 4])
        state.columnBrowserSelections = [:]
        state.extraFacetSelections = ["custom:edition": ["Remaster"]]
        check([1])
    }

    // MARK: - Album grid, drags, columns and keys

    func testAlbumOpensAtOnceAndOnlyClosingWaitsForADoubleClick() {
        func click(_ clicked: Int?, _ expanded: Int?) -> AlbumGridNavigator.ClickAction {
            AlbumGridNavigator.click(clickedIndex: clicked, expandedIndex: expanded, columnsCount: 4)
        }
        XCTAssertEqual(click(9, nil), .open(movesAlbum: false))
        XCTAssertEqual(click(9, 10), .open(movesAlbum: false), "Same row")
        XCTAssertEqual(click(1, 10), .open(movesAlbum: false), "The open panel is further down")
        XCTAssertEqual(click(9, 2), .open(movesAlbum: true), "Closing a panel above moves the clicked album")
        XCTAssertEqual(click(9, 9), .closeUnlessDoubleClicked, "Double-clicking an open album must not close it")
        XCTAssertEqual(click(nil, 2), .open(movesAlbum: false))
    }

    func testDoubleClickPlaysTheAlbumThatMovedAwayUnderThePointer() throws {
        func event(_ type: NSEvent.EventType, clicks: Int, window: Int = 7) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: 1, windowNumber: window,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            ))
        }
        let keeper = AlbumDoubleClickKeeper()
        defer { keeper.release() }
        var played = 0
        func openAlbum() throws {
            keeper.keep(after: try event(.leftMouseUp, clicks: 1)) { played += 1 }
        }

        try openAlbum()
        XCTAssertNil(keeper.handle(try event(.leftMouseDown, clicks: 2)), "The album now under the pointer gets nothing")
        XCTAssertNil(keeper.handle(try event(.leftMouseUp, clicks: 2)))
        XCTAssertEqual(played, 1)
        XCTAssertNil(keeper.handle(try event(.leftMouseDown, clicks: 3)))
        XCTAssertNil(keeper.handle(try event(.leftMouseUp, clicks: 3)))
        XCTAssertEqual(played, 1, "A third click plays nothing twice")

        XCTAssertNotNil(keeper.handle(try event(.leftMouseDown, clicks: 1)), "A new click goes where the pointer is")
        XCTAssertNotNil(keeper.handle(try event(.leftMouseUp, clicks: 1)))
        XCTAssertFalse(keeper.isWaiting)

        try openAlbum()
        XCTAssertNotNil(keeper.handle(try event(.leftMouseDown, clicks: 2, window: 8)), "Another window is not ours")
        XCTAssertFalse(keeper.isWaiting)

        keeper.keep(after: nil) { played += 1 }
        XCTAssertFalse(keeper.isWaiting, "VoiceOver and the keyboard have no second click")
        XCTAssertEqual(played, 1)
    }

    func testAlbumDragCarriesTheWholeAlbum() throws {
        let ids = [UUID(), UUID()]
        let small = AlbumDragPayload.text(title: "T", artist: "A", trackIDs: ids, representativeTrackID: ids[0])
        XCTAssertEqual(small.components(separatedBy: "\n"), ids.map(\.uuidString))
        XCTAssertNil(AlbumDragPayload.album(in: small))

        let title = "Line one\nLine \"two\""
        let large = AlbumDragPayload.text(title: title, artist: "Björk", trackIDs: [], representativeTrackID: ids[0])
        let album = try XCTUnwrap(AlbumDragPayload.album(in: large))
        XCTAssertEqual(album.title, title)
        XCTAssertEqual(album.artist, "Björk")
    }

    func testAutoFitStopsOnceAColumnIsSized() throws {
        XCTAssertFalse(TrackTableView.hasUserSizedColumns(TableColumnConfig.defaults))
        var columns = TableColumnConfig.defaults
        let title = try XCTUnwrap(columns.firstIndex { $0.id == "title" })
        columns[title].width += 40
        XCTAssertTrue(TrackTableView.hasUserSizedColumns(columns))
    }

    func testModifiedArrowKeysStayInTextFieldsWhileTyping() {
        func target(_ key: UInt16, _ flags: NSEvent.ModifierFlags, _ responder: NSResponder?) -> NSTextView? {
            SKGlobalKeyMonitorPolicy.textViewForArrowKey(keyCode: key, modifierFlags: flags, firstResponder: responder)
        }
        let leftArrow: UInt16 = 123
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        XCTAssertTrue(target(leftArrow, .command, textView) === textView)
        XCTAssertNil(target(leftArrow, [], textView), "Plain arrows already reach the text")
        XCTAssertNil(target(0, .command, textView), "Other shortcuts keep working")
        XCTAssertNil(target(leftArrow, .command, NSTableView()))
        textView.isEditable = false
        XCTAssertNil(target(leftArrow, .command, textView))
    }
}
