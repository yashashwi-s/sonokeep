import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// Home, Settings, Search and what they ask the library for.
@MainActor
final class MobileHomeAndSettingsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "home-\(UUID().uuidString)"))
        return MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
    }

    private func song(_ title: String) -> Track {
        Track(filePath: "/Music/\(title).flac", format: .flac, title: title, artists: ["Tess Arden"], album: "Low Tide")
    }

    // MARK: - Home

    func testASongThatIsTwiceInAPlaylistHasTwoPlacesOnHome() {
        let a = song("One"), b = song("Two")
        let rows = HomeSongRow.rows(of: [a, b, a])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        XCTAssertEqual(rows.map(\.index), [0, 1, 2])
        XCTAssertEqual(rows.map(\.track.id), [a.id, b.id, a.id])
    }

    func testAPinnedPlaylistShowsItsFirstSongsAndCountsAllOnThisDevice() async throws {
        let songs = (1...30).map { song("Song \($0)") }
        let store = try await makeStore(songs)
        await store.reload()
        var ids = songs.map(\.id)
        ids.insert(UUID(), at: 2) // on the Mac only
        let playlist = try await store.createManualPlaylist(name: "Long", trackIDs: ids)

        let preview = store.homePreview(of: playlist)
        XCTAssertEqual(preview.count, 30)
        XCTAssertEqual(preview.songs.map(\.id), Array(store.tracks(for: playlist).prefix(16)).map(\.id),
                       "A tap plays the song at the same place of the whole playlist")

        try await store.addTracks([songs[0].id], toManualPlaylist: playlist.id, at: .top)
        let changed = try XCTUnwrap(store.manualPlaylist(by: playlist.id))
        XCTAssertEqual(store.homePreview(of: changed).count, 31)
    }

    // MARK: - Library

    func testAPageThatIsClosedDoesNotKeepTheLibraryFromLoading() async throws {
        let store = try await makeStore([song("One")])
        let page = Task { await store.reload() }
        page.cancel()
        await page.value
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.hasCompletedInitialLoad)
    }

    // MARK: - Settings

    func testTheLoudnessScanCountsOnlyTheSongsThatAreLeft() async throws {
        var measured = song("Measured")
        measured.replayGainTrackDb = -6
        let store = try await makeStore([measured, song("One"), song("Two")])
        let left = try await store.database.countTracksMissingReplayGain()
        let songsLeft = try await store.database.fetchTracksMissingReplayGain()
        XCTAssertEqual(left, 2)
        XCTAssertEqual(left, songsLeft.count)

        var neverScanned = MobileLoudnessScanStatus.idle
        neverScanned.unmeasured = left
        XCTAssertTrue(neverScanned.summaryText.contains("2"), neverScanned.summaryText)
        let finished = MobileLoudnessScanStatus(isScanning: false, scannedCount: 20, totalNeedingScan: 20)
        XCTAssertEqual(finished.summaryText, MobileLoudnessScanStatus.idle.summaryText, "Every song is measured")
        let stopped = MobileLoudnessScanStatus(isScanning: false, scannedCount: 5, totalNeedingScan: 20)
        XCTAssertTrue(stopped.summaryText.contains("15"), stopped.summaryText)
    }

    // MARK: - Song Info

    func testSongInfoShowsWhatIsKnownAndLeavesOutWhatIsNot() {
        var track = Track(
            filePath: "/Music/Low Tide/01 One.flac", fileSize: 30_000_000, format: .flac, sampleRate: 96_000, bitDepth: 24,
            durationSeconds: 185, isLossless: true, title: "One", artists: ["Tess Arden"], album: "Low Tide"
        )
        track.albumArtists = ["Tess Arden"]
        track.trackNumber = 1
        track.trackTotal = 9
        let tags = SongInfoLine.tags(of: track)
        XCTAssertEqual(tags.map(\.value).prefix(3), ["One", "Tess Arden", "Low Tide"])
        XCTAssertEqual(tags.count, 4, "No line for the genre, the composer, the year, the disc or the same artist again")

        let file = SongInfoLine.file(of: track, folder: "").map(\.value)
        XCTAssertTrue(file.contains("01 One.flac"))
        XCTAssertTrue(file.contains("96 kHz"))
        XCTAssertFalse(file.contains(""))
        XCTAssertEqual(Set(SongInfoLine.file(of: track, folder: "Jazz").map(\.id)).count, file.count + 1, "Every line has its own label")

        track.rating = 80
        track.playCount = 3
        let listening = SongInfoLine.listening(of: track).map(\.value)
        XCTAssertEqual(listening.prefix(2), ["★★★★", "3"])
    }
}
