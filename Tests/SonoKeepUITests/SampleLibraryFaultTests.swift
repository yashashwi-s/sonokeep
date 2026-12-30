import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The sample library, loaded, loaded again and removed.
@MainActor
final class SampleLibraryFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSample-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The button in Settings is always there. The second time it ended with a database error.
    func testLoadingTheSampleLibraryTwiceKeepsOne() async throws {
        await state.loadDemoLibrary()
        let manual = state.manualPlaylists.count, smart = state.smartPlaylists.count
        let plays = try await state.database.fetchPlayHistory(limit: 1_000).count
        XCTAssertFalse(state.allTracks.isEmpty)
        state.toast = nil
        await state.loadDemoLibrary()
        XCTAssertNotEqual(state.toast?.isError, true, state.toast?.detail ?? "")
        XCTAssertEqual(state.sources.count, 1)
        let places = state.allTracks.map { "\($0.filePath) \($0.cueTrackNumber ?? 0)" }
        XCTAssertEqual(Set(places).count, places.count, "Every song once")
        XCTAssertEqual(state.manualPlaylists.count, manual)
        XCTAssertEqual(state.smartPlaylists.count, smart)
        let playsNow = try await state.database.fetchPlayHistory(limit: 1_000).count
        XCTAssertEqual(playsNow, plays)
    }

    /// The File menu offers it until the songs are there. The second click ended with "Sample Library Error" and a database message.
    func testASecondClickWhileTheSongsAreMadeChangesNothing() async throws {
        let state = try XCTUnwrap(self.state)
        let clicks = (0..<2).map { _ in Task { await state.loadDemoLibrary() } }
        for click in clicks { await click.value }
        XCTAssertNotEqual(state.toast?.isError, true, state.toast?.detail ?? "")
        XCTAssertEqual(state.sources.count, 1)
        let places = state.allTracks.map { "\($0.filePath) \($0.cueTrackNumber ?? 0)" }
        XCTAssertFalse(places.isEmpty)
        XCTAssertEqual(Set(places).count, places.count, "Every song once")
    }

    /// Its folder was deleted in the Finder: "Sample Library Ready", but every song stayed away.
    func testLoadingAgainBringsDeletedFilesBack() async throws {
        await state.loadDemoLibrary()
        let count = state.allTracks.count
        let sample = try XCTUnwrap(state.sources.first)
        try FileManager.default.removeItem(atPath: sample.rootPath)
        await state.loadDemoLibrary()
        XCTAssertEqual(state.sources.count, 1)
        let songs = try await state.database.fetchAllTracks()
        XCTAssertEqual(songs.count, count)
        XCTAssertTrue(songs.allSatisfy { !$0.isOffline && FileManager.default.fileExists(atPath: $0.filePath) })
    }

    /// 180 made-up plays stayed in Year in Review and in the journal after the sample library was gone, beside an empty playlist.
    func testRemovingTheSampleLibraryRemovesItsPlays() async throws {
        await state.loadDemoLibrary()
        let mine = Track(filePath: "/Records/mine.flac", format: .flac, title: "Mine", artists: ["Me"], album: "Mine")
        try await state.database.upsertTracks([mine])
        try await state.database.recordPlay(trackID: mine.id, completed: true, durationPlayed: 200, playedAt: Date())
        let sample = try XCTUnwrap(state.sources.first)
        await state.removeSource(sample, deleteTracks: true)
        let plays = try await state.database.fetchPlayHistory(limit: 1_000)
        XCTAssertEqual(Set(plays.map(\.trackID)), [mine.id])
        let events = try await state.database.fetchPlayEvents()
        XCTAssertEqual(Set(events.map(\.trackID)), [mine.id])
        XCTAssertFalse(state.manualPlaylists.contains { $0.description == DemoLibraryGenerator.playlistDescription })

        // Loaded once more, the smart playlists that stayed are not there twice.
        let smart = state.smartPlaylists.count
        await state.loadDemoLibrary()
        XCTAssertEqual(state.smartPlaylists.count, smart)
        XCTAssertEqual(state.manualPlaylists.filter { $0.description == DemoLibraryGenerator.playlistDescription }.count, 1)
    }

    /// Removed without its songs and loaded again, every sample song was in the library twice.
    func testKeptSampleSongsAreTakenUpAgain() async throws {
        await state.loadDemoLibrary()
        let songs = Set(state.allTracks.map(\.id))
        let sample = try XCTUnwrap(state.sources.first)
        await state.removeSource(sample, deleteTracks: false)
        XCTAssertEqual(state.allTracks.count, songs.count)
        await state.loadDemoLibrary()
        XCTAssertEqual(Set(state.allTracks.map(\.id)), songs)
        XCTAssertEqual(state.sources.count, 1)
        XCTAssertEqual(state.manualPlaylists.count, 1)
    }
}
