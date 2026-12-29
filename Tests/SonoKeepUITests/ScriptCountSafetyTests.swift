import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class ScriptCountSafetyTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private var songs: [Track] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepScriptCountSafety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.volume = 0
        songs = []
        for index in 0..<3 {
            let url = folder.appendingPathComponent("track_\(index).wav")
            try TestFixtures.writeSilentWAV(to: url, durationSeconds: 1)
            songs.append(Track(
                filePath: url.path,
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 1,
                isLossless: true,
                title: "Track \(index)",
                artists: ["Artist"],
                album: "Album \(index)",
                albumArtists: ["Artist"],
                trackNumber: index + 1
            ))
        }
        try await state.database.upsertTracks(songs)
        state.destination = .allTracks
        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty)
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func testScriptCountCompletesCleanlyAndUpdatesAfterDatabaseChange() async throws {
        let all = SmartPlaylist(name: "All")
        state.smartPlaylists = [all]

        let initialCount = state.scriptCount(of: all)
        XCTAssertEqual(initialCount, 3)

        let cachedCount = state.scriptCount(of: all)
        XCTAssertEqual(cachedCount, 3)

        try await state.database.deleteTracks(ids: [songs[0].id])
        let updatedCount = state.scriptCount(of: all)
        XCTAssertEqual(updatedCount, 2)
    }

    func testScriptCountWithZeroTimeoutReturnsBoundedAndPreservesFallback() async throws {
        let all = SmartPlaylist(name: "All")
        state.smartPlaylists = [all]

        // Warm cache first
        let warmed = state.scriptCount(of: all)
        XCTAssertEqual(warmed, 3)

        // Zero-duration timeout must return promptly without hanging MainActor,
        // returning either the freshly computed count or the cached fallback (3).
        let start = Date()
        let bounded = state.scriptCount(of: all, timeout: .nanoseconds(0))
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(bounded, 3)
    }
}
