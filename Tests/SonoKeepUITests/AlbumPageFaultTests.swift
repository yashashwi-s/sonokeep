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
