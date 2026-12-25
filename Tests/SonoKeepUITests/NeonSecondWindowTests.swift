import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For fe2ef049 on `claude/neon-speed-wip-clicks`: after a rating or a play the second window
/// of a large library took every later change for a rating too, and did not read its list again.
@MainActor
final class NeonSecondWindowTests: XCTestCase {
    private var songs: [Track] = []

    private func makeWindows() async throws -> (first: AppState, second: AppState) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNeonWindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let first = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await first.ensureBootstrapped()
        first.virtualizationThreshold = 10
        songs = (0..<24).map { Track(filePath: "/music/w\($0).flac", format: .flac, title: "Song \($0)", album: "Album") }
        try await first.database.upsertTracks(songs)
        await first.reloadTracksFromDatabase()
        first.destination = .allTracks
        let second = first.makeSecondaryBrowserState()
        second.destination = .allTracks
        await first.filterTask?.value
        await second.filterTask?.value
        XCTAssertTrue(second.supportsVirtualizedTableForCurrentDestination)
        XCTAssertEqual(second.virtualizedRowCount, 24)
        return (first, second)
    }

    func testARemovedSongLeavesTheSecondWindowAfterARating() async throws {
        let (first, second) = try await makeWindows()
        await first.setTrackRating(trackID: songs[0].id, rating: 80)
        await second.filterTask?.value

        await first.removeTracksFromLibrary([songs[1].id])
        await eventually { first.virtualizedRowCount == 23 }
        XCTAssertEqual(first.virtualizedRowCount, 23)
        await eventually(within: 3) { second.virtualizedRowCount == 23 }
        XCTAssertEqual(second.virtualizedRowCount, 23, "The second window still lists a song that was removed")
    }

    func testNewSongsReachTheSecondWindowAfterAPlay() async throws {
        let (first, second) = try await makeWindows()
        await first.recordPlayEventAndCount(for: songs[0], durationPlayed: 200, completed: true)
        await second.filterTask?.value

        try await first.database.upsertTracks([Track(filePath: "/music/new.flac", format: .flac, title: "New", album: "Album")])
        await first.reloadTracksFromDatabase()
        await eventually { first.virtualizedRowCount == 25 }
        XCTAssertEqual(first.virtualizedRowCount, 25)
        await eventually(within: 3) { second.virtualizedRowCount == 25 }
        XCTAssertEqual(second.virtualizedRowCount, 25, "The second window does not list the new song")
    }
}
