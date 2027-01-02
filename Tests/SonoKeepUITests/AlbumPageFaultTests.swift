import AppKit
import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The Albums page in a large library does what it does in a small one.
@MainActor
final class AlbumPageFaultTests: XCTestCase {
    private func song(_ number: Int, album: String, artist: String, year: Int? = nil, format: AudioFormat = .flac, isOffline: Bool = false) -> Track {
        var song = Track(filePath: "/Music/\(number).\(format.rawValue)", format: format, isLossless: format == .flac, title: "Song \(number)",
                         artists: [artist], album: album, albumArtists: [artist], trackNumber: number, year: year)
        song.isOffline = isOffline
        return song
    }

    private func library(_ songs: [Track], threshold: Int = 2) async throws -> AppState {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.virtualizationThreshold = threshold
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        return state
    }

    func testSearchFindsAccentsSongTitlesWordsAndFields() async throws {
        var titled = song(4, album: "Other", artist: "Someone", year: 1977)
        titled.title = "Heroes"
        let state = try await library([
            song(1, album: "Début", artist: "Björk", year: 1993), song(2, album: "Kind of Blue", artist: "Miles Davis", year: 1959),
            song(3, album: "Blue", artist: "Joni Mitchell", year: 1971), titled
        ])
        let model = AlbumGridViewModel()
        for (search, expected) in [
            ("bjork", ["Début"]), ("BJÖRK", ["Début"]), ("debut", ["Début"]), ("miles blue", ["Kind of Blue"]),
            ("heroes", ["Other"]), ("year:1971", ["Blue"]), ("100%", [])
        ] {
            let query = AlbumGridQueryState(sortOption: .title, searchQuery: search)
            await model.loadNow(appState: state, query: query)
            XCTAssertTrue(model.isUsingSQLiteBacking)
            XCTAssertEqual(model.albums.map(\.album), expected, search)
            let page = await model.fetchPage(appState: state, query: query, offset: 0, limit: 96)
            XCTAssertEqual(page.map(\.album), expected, "\(search), albums with songs")
        }
        await model.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .title, searchQuery: "blue"))
        XCTAssertEqual(model.albums.map(\.album), ["Blue", "Kind of Blue"])
        let second = await model.fetchPage(appState: state, query: AlbumGridQueryState(sortOption: .title, searchQuery: "blue"), offset: 1, limit: 5)
        XCTAssertEqual(second.map(\.album), ["Kind of Blue"])
        let beyond = await model.fetchPage(appState: state, query: AlbumGridQueryState(sortOption: .title, searchQuery: "blue"), offset: 9, limit: 5)
        XCTAssertTrue(beyond.isEmpty)
    }

    func testAlbumsOfManySongsAreFoundInOneGo() async throws {
        let songs = (0..<5_200).map { song($0, album: " Album \($0 / 100)", artist: "Ärtist") }
        let state = try await library(songs, threshold: 100)
        let ids = Set(songs.dropFirst(100).map(\.id))
        let many = try await state.database.albumIDs(ofTracks: ids)
        let few = try await state.database.albumIDs(ofTracks: Set(songs.prefix(700).map(\.id)))
        let rows = try await state.database.fetchAlbumSummaries()
        XCTAssertEqual(rows.count, 52)
        XCTAssertEqual(rows.filter { many.contains($0.id) }.count, 51)
        XCTAssertEqual(rows.filter { few.contains($0.id) }.count, 7)
    }

    /// Whoever waits for the new albums, such as "Go to Album", looked at the old ones before.
    func testTheAlbumsAreThereWhenTheirArrivalIsAnnounced() async throws {
        for threshold in [2, 10_000] {
            let state = try await library((1...4).map { song($0, album: "Album \($0)", artist: "Artist") }, threshold: threshold)
            let model = AlbumGridViewModel()
            var counts: [Int] = []
            let watching = model.$loadGeneration.dropFirst().sink { _ in counts.append(model.albums.count) }
            await model.loadNow(appState: state, query: AlbumGridQueryState())
            watching.cancel()
            XCTAssertEqual(counts, [4], "threshold \(threshold)")
        }
    }

    /// Each part of a scan made the albums of a library of more than 5,000 songs twice: when it came, and when the song list was sorted.
    func testAlbumsFromTheDatabaseDoNotFollowTheSongList() async throws {
        let state = try await library((1...4).map { song($0, album: "Album \($0)", artist: "Artist") }, threshold: 10_000)
        XCTAssertFalse(state.shouldUseSQLiteAlbumSummaries)
        let small = AlbumGridView.songListRevision(for: state)
        state.recomputeDisplayedTracks()
        XCTAssertNotEqual(AlbumGridView.songListRevision(for: state), small, "a small library makes its albums from the song list")

        state.libraryStats.totalTracks = 6_000
        XCTAssertTrue(state.shouldUseSQLiteAlbumSummaries)
        let large = AlbumGridView.songListRevision(for: state)
        let list = state.displayedTracksRevision
        state.recomputeDisplayedTracks()
        XCTAssertNotEqual(state.displayedTracksRevision, list)
        XCTAssertEqual(AlbumGridView.songListRevision(for: state), large)
    }

    /// The open album kept its old stars when something else had noticed the change first, or a second refresh came.
    func testTheOpenAlbumShowsANewRating() async throws {
        for threshold in [2, 10_000] {
            let songs = [song(1, album: "One", artist: "Artist"), song(2, album: "One", artist: "Artist"), song(3, album: "Two", artist: "Artist")]
            let state = try await library(songs, threshold: threshold)
            let model = AlbumGridViewModel()
            await model.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .title))
            await model.expandAlbum(model.albums[0], appState: state)
            XCTAssertEqual(model.expandedAlbumTracks.map(\.rating), [0, 0])

            var shown: [Int] = []
            let watching = model.$expandedAlbumTracks.dropFirst().sink { shown.append($0.count) }
            await state.setTrackRating(trackID: songs[0].id, rating: 80)
            _ = await model.loadTracks(for: model.albums[1], appState: state)
            await model.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .title))
            watching.cancel()
            XCTAssertEqual(model.expandedAlbumTracks.map(\.rating), [80, 0], "threshold \(threshold)")
            XCTAssertFalse(shown.contains(0), "the songs do not disappear while they are read again")
        }
    }

    /// An album opened during a search kept only the found song afterwards: Play Album played that one alone.
    func testAnAlbumHasAllItsSongsAgainAfterASearch() async throws {
        var songs = (1...3).map { song($0, album: "One", artist: "Artist") }
        songs[1].title = "Heroes"
        let state = try await library(songs, threshold: 10_000)
        let model = AlbumGridViewModel()

        func show(_ search: String) async {
            state.searchQuery = search
            await state.finishSearching()
            await model.loadNow(appState: state, query: AlbumGridQueryState(searchQuery: search))
        }
        await show("heroes")
        XCTAssertEqual(model.albums.map(\.trackCount), [1])
        await model.expandAlbum(try XCTUnwrap(model.albums.first), appState: state)
        XCTAssertEqual(model.expandedAlbumTracks.map(\.id), [songs[1].id])

        await show("")
        XCTAssertEqual(model.albums.map(\.trackCount), [3])
        XCTAssertEqual(model.expandedAlbumTracks.map(\.id), songs.map(\.id))
        let all = await model.loadTracks(for: try XCTUnwrap(model.albums.first), appState: state)
        XCTAssertEqual(all.map(\.id), songs.map(\.id))

        await show("heroes")
        XCTAssertEqual(model.expandedAlbumTracks.map(\.id), [songs[1].id])
    }

    /// The column browser shows "Rock" and "rock" as one genre, but choosing it left the songs of the second one out.
    func testAGenreInTheColumnBrowserHasTheSongsOfAllItsSpellings() async throws {
        var songs = (1...3).map { song($0, album: "Album \($0)", artist: "Artist \($0)") }
        songs[0].genres = ["Indie Rock"]
        songs[1].genres = ["indie rock", "Folk"]
        songs[2].genres = ["Jazz"]
        let shown = ColumnBrowserView.computeCascadingPanes(
            tracks: songs, keys: ["genre", "album"], panes: [.genre, .album], selections: [.genre: ["Indie Rock"]], extraSelections: [:],
            destination: .allTracks, sourceNames: [:], virtualTags: [], includeArtwork: false
        ).items
        XCTAssertEqual(shown, [["Folk", "Indie Rock", "Jazz"], ["Album 1", "Album 2"]])
        let selected = AppState.spellings(of: ["Indie Rock"], in: .genre)
        let chosen = songs.filter { AppState.columnSelection(selected, of: .genre, matches: $0.genres) }
        XCTAssertEqual(chosen.map(\.album), shown[1])
        // Other columns keep the spellings apart, and so does choosing one there.
        XCTAssertFalse(AppState.columnSelection(["ABBA"], of: .artist, matches: ["Abba"]))
    }

    /// The songs of an album without the tag for the work joined their recording at its end: the Kyrie was played last.
    func testSongsWithoutAWorkStandInTheirPlaceInTheRecording() {
        let songs = (1...4).map { number in
            var song = song(number, album: "Requiem", artist: "Choir")
            song.composers = ["Mozart"]
            song.work = number == 1 || number == 3 ? nil : "Requiem"
            return song
        }
        let (_, works) = ClassicalBrowserView.buildClassicalIndex(
            baseWorks: LibraryDatabase.buildClassicalWorks(from: songs), displayedTracks: songs,
            tracksByID: Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        )
        XCTAssertEqual(works["Mozart"]?.flatMap(\.recordings).flatMap(\.summary.trackIDs), songs.map(\.id))
    }

    /// "Weiss" and "Weiß" stand in the list as two names, but a click on the second one opened the first.
    func testAChosenNameIsTheOneThatWasClicked() {
        let names = ["Strassenmusik", "Straßenmusik", "Weiss", "Weiß"]
        for name in names { XCTAssertEqual(listed(name, in: names, by: \.self), name) }
        XCTAssertEqual(listed("WEISS", in: names, by: \.self), "Weiss", "Another spelling after the songs were sorted another way")
        XCTAssertNil(listed("Schwarz", in: names, by: \.self))
    }

    /// On This Day and Go to Album opened the album of the same name by somebody else, while a filter hid the right one.
    func testAHiddenAlbumIsNotTakenForItsNamesake() {
        let queen = AlbumSummaryCardModel(album: "Greatest Hits", albumArtist: "Queen")
        let abba = AlbumSummaryCardModel(album: "Greatest Hits", albumArtist: "ABBA")
        let wanted = PendingAlbumSelection(album: "greatest hits", albumArtist: "ABBA")
        XCTAssertNil(AlbumGridView.album(for: wanted, shown: [queen], all: [queen], isWholeLibrary: false))
        XCTAssertEqual(AlbumGridView.album(for: wanted, shown: [queen, abba], all: [queen, abba], isWholeLibrary: true)?.id, abba.id)
        // An edition that is folded into another one is in the second list only.
        XCTAssertEqual(AlbumGridView.album(for: wanted, shown: [queen], all: [queen, abba], isWholeLibrary: false)?.id, abba.id)
        // With all albums there the name alone still finds one, as for an artist written in another way.
        XCTAssertEqual(AlbumGridView.album(for: wanted, shown: [queen], all: [queen], isWholeLibrary: true)?.id, queen.id)
        let disc = AlbumSummaryCardModel(album: "The Wall (Disc 1)", albumArtist: "Pink Floyd")
        let wall = PendingAlbumSelection(album: "The Wall", albumArtist: "Pink Floyd")
        XCTAssertEqual(AlbumGridView.album(for: wall, shown: [disc], all: [disc], isWholeLibrary: true)?.id, disc.id)
    }

    /// A cover that cannot be read is looked for after every heart. The wall was laid anew each time and left the place
    /// somebody had scrolled to.
    func testTheSleeveWallStandsStillWhenACoverCannotBeRead() {
        let albums = ["One", "Two", "Three"].map { AlbumSummaryCardModel(album: $0, albumArtist: "Artist", artworkHash: $0) }
        let missing = ["Two": ArtworkArchiveSignature.missingArtwork(artworkHash: "Two")]
        let shown = ArchiveOrder.sorted(albums, by: missing)
        XCTAssertTrue(ArchiveOrder.sorted(albums.reversed(), by: missing).hasPlaces(of: shown))
        XCTAssertFalse(ArchiveOrder.sorted(albums, by: [:]).hasPlaces(of: shown), "Forgotten, the cover would leave Missing Artwork")
        XCTAssertFalse(ArchiveOrder.sorted(Array(albums.prefix(2)), by: missing).hasPlaces(of: shown))
    }

    /// Two recordings of one work, tagged with other capital letters, were two works here and one in the count beside them.
    func testClassicalWorksAreCountedAsTheyAreShown() {
        func movement(_ number: Int, album: String, work: String?, composer: String = "J.S. Bach") -> Track {
            var movement = song(number, album: album, artist: "Pianist")
            movement.composers = [composer]
            movement.work = work
            return movement
        }
        let songs = [
            movement(1, album: "A", work: "Goldberg Variations"), movement(1, album: "B", work: "Goldberg variations", composer: "J.S. BACH"),
            movement(1, album: "Requiem", work: "Requiem", composer: "Mozart"), movement(2, album: "Requiem", work: nil, composer: "Mozart")
        ]
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let (composers, works) = ClassicalBrowserView.buildClassicalIndex(
            baseWorks: LibraryDatabase.buildClassicalWorks(from: songs), displayedTracks: songs, tracksByID: byID
        )
        XCTAssertEqual(composers.map(\.workCount), [1, 1])
        XCTAssertEqual(composers.map { works[$0.name]?.count }, [1, 1])
        XCTAssertEqual(composers.map(\.movementCount), [2, 2])
        let requiem = works["Mozart"]?.first?.recordings
        XCTAssertEqual(requiem?.count, 1)
        XCTAssertEqual(requiem?.first?.summary.trackIDs, [songs[2].id, songs[3].id])
    }

    private func openWindow(_ songs: [Track]) async throws -> MacRobot {
        try await MacRobot(tracks: songs) { state in
            state.virtualizationThreshold = 2
            await state.reloadTracksFromDatabase()
            state.destination = .allTracks
        }
    }

    /// The page's own filter hid the album, and "Go to Album" did nothing.
    func testGoToAlbumOpensAnAlbumTheFilterHides() async throws {
        let key = "albumGrid.qualityFilter"
        let before = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(AlbumGridQualityFilter.lossless.rawValue, forKey: key)
        let songs = [song(1, album: "Clear", artist: "Artist"), song(2, album: "Small", artist: "Artist", format: .mp3),
                     song(3, album: "Third", artist: "Artist")]
        let robot = try await openWindow(songs)
        defer { robot.close() }
        robot.state.goToAlbum(for: songs[1])
        let isOpen = await eventually { await robot.settle(0.05); return robot.state.pendingAlbumSelection == nil }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), AlbumGridQualityFilter.all.rawValue)
    }

    /// An album that is not in the library: every filter chosen afterwards jumped back to All.
    func testAnAlbumThatIsNotThereLeavesTheFilterAlone() async throws {
        let key = "albumGrid.qualityFilter"
        let before = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(AlbumGridQualityFilter.all.rawValue, forKey: key)
        let songs = [song(1, album: "One", artist: "Artist"), song(2, album: "Two (Disc 1)", artist: "Artist")]
        let robot = try await openWindow(songs)
        defer { robot.close() }
        robot.state.destination = .albums
        await robot.settle(1)
        robot.state.pendingAlbumSelection = PendingAlbumSelection(album: "Nowhere", albumArtist: "Artist")
        await robot.settle(0.5)
        // The first choice may be taken back, for the album's sake. The second one stays.
        for _ in 0..<2 {
            UserDefaults.standard.set(AlbumGridQualityFilter.lossless.rawValue, forKey: key)
            await robot.settle(1)
        }
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), AlbumGridQualityFilter.lossless.rawValue)

        // Insights leaves "(Disc 1)" out of the name.
        robot.state.pendingAlbumSelection = PendingAlbumSelection(album: "Two", albumArtist: "Artist")
        let isOpen = await eventually { await robot.settle(0.05); return robot.state.pendingAlbumSelection == nil }
        XCTAssertTrue(isOpen)
    }

    /// Building the Albums page for 4,000 songs must run off the main thread so clicks never stall, while keeping exact album order and types.
    func testAlbumGridBuildRunsOffMainThreadAndMatchesReference() async throws {
        let songs = (0..<4_200).map { i in
            let albumIdx = i / 12
            let artistIdx = albumIdx / 5
            let suffix = (albumIdx % 7 == 0) ? " (Live)" : (albumIdx % 11 == 0 ? " (Deluxe Edition)" : "")
            return song(
                (i % 12) + 1,
                album: String(format: "Album %04d%@", albumIdx, suffix),
                artist: String(format: "Artist %03d", artistIdx),
                year: 1980 + (albumIdx % 40)
            )
        }
        let state = try await library(songs, threshold: 10_000)
        await state.finishMakingLists()
        XCTAssertFalse(state.shouldUseSQLiteAlbumSummaries)

        let model = AlbumGridViewModel()
        model.setCollapseEditions(true)
        let lock = NSLock()
        var running = true
        var maxStallMs = 0.0
        let doneSem = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer { doneSem.signal() }
            while lock.withLock({ running }) {
                let t0 = CFAbsoluteTimeGetCurrent()
                let ping = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { ping.signal() }
                ping.wait()
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1_000.0
                lock.withLock { maxStallMs = max(maxStallMs, ms) }
                usleep(2_000)
            }
        }
        await model.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .artist))
        lock.withLock { running = false }
        _ = doneSem.wait(timeout: .now() + .seconds(2))

        XCTAssertEqual(model.albums.count, 350)
        XCTAssertEqual(model.albums.map(\.album), LibraryDatabase.buildAlbums(from: state.displayedTracks).map(\.album))
        XCTAssertTrue(model.presentTypeCounts.contains { $0.type == .live && $0.count > 0 })
        XCTAssertLessThan(maxStallMs, 250.0, "AlbumGridViewModel.loadNow stalled main thread for \(maxStallMs) ms")
    }

    /// Above 5,000 songs, albums on a drive that is away were missing, and with all music there the page said "No Albums".
    func testGoToAlbumFindsAnAlbumOnADriveThatIsAway() async throws {
        let songs = [song(1, album: "Here", artist: "Artist"), song(2, album: "Away", artist: "Artist", isOffline: true),
                     song(3, album: "Third", artist: "Artist")]
        let robot = try await openWindow(songs)
        defer { robot.close() }
        XCTAssertEqual(robot.state.libraryStats.offlineTrackCount, 1)
        robot.state.goToAlbum(for: songs[1])
        let isOpen = await eventually { await robot.settle(0.05); return robot.state.pendingAlbumSelection == nil }
        XCTAssertTrue(isOpen)
    }
}
