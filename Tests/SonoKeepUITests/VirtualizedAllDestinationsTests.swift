import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// P0-1 regression test: verifies that libraries exceeding `virtualizationThreshold` (> 10k default; tested here
/// with threshold = 100 and 250 tracks) NEVER render empty across playlists, browse views, Column Browser facets,
/// or v2 tools (Radio, Insights, Duplicates, Devices, Tag Workbench).
@MainActor
final class VirtualizedAllDestinationsTests: XCTestCase {

    private func waitUntil(timeoutSeconds: Double = 5.0, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    func testVirtualizedLibraryAboveThresholdPopulatesEveryDestinationAndColumnFacets() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_virt_all_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let appState = AppState(appDataDirectory: tmpDir)
        appState.virtualizationThreshold = 100

        let source = LibrarySource(name: "Large Archive", rootPath: tmpDir.path)
        try await appState.database.upsertSource(source)

        var seeded: [Track] = []
        seeded.reserveCapacity(250)
        for i in 0..<250 {
            let albumIdx = i / 10
            let genre = i % 3 == 0 ? "Classical" : (i % 3 == 1 ? "Jazz" : "Electronic")
            let t = Track(
                id: UUID(),
                sourceID: source.id,
                filePath: tmpDir.appendingPathComponent("album_\(albumIdx)/track_\(i).flac").path,
                fileSize: 12_000_000,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 210,
                isLossless: true,
                title: "Track \(i)",
                artists: ["Artist \(albumIdx % 8)"],
                album: "Album \(albumIdx)",
                albumArtists: ["Artist \(albumIdx % 8)"],
                genres: [genre],
                trackNumber: (i % 10) + 1,
                year: 1995 + (albumIdx % 25),
                composers: genre == "Classical" ? ["Ludwig van Beethoven"] : [],
                work: genre == "Classical" ? "Symphony No. \((albumIdx % 5) + 1)" : nil
            )
            seeded.append(t)
        }
        try await appState.database.upsertTracks(seeded)

        let playlist = ManualPlaylist(name: "Favorites 25", trackIDs: Array(seeded.prefix(25).map(\.id)))
        try await appState.database.upsertManualPlaylist(playlist)
        appState.manualPlaylists = try await appState.database.fetchManualPlaylists()
        appState.sources = try await appState.database.fetchSources()

        // 1. Cold reload enters virtualized mode cleanly without eagerly hydrating allTracks
        await appState.reloadTracksFromDatabase()
        XCTAssertTrue(appState.isVirtualizedLibraryMode, "Library > threshold must enter virtualized mode.")
        XCTAssertTrue(appState.allTracks.isEmpty, "Virtualized launch must not eagerly hydrate allTracks on All Tracks.")
        XCTAssertFalse(appState.shouldShowEmptyLibrary, "P0-A: Virtualized library with 250 tracks must NEVER show empty-library view.")
        await waitUntil { appState.virtualizedRowCount == 250 }
        XCTAssertEqual(appState.virtualizedRowCount, 250)
        XCTAssertEqual(appState.effectiveDisplayedTrackCount, 250)

        // 2. Column Browser distinct SQL facets work BEFORE full hydration
        let facets = try await appState.database.fetchDistinctBrowserFacets(
            fields: [.genre, .albumArtist, .album],
            sourceID: nil
        )
        XCTAssertEqual(facets[0].count, 3, "Expected 3 genres from SQL facets")
        XCTAssertEqual(facets[1].count, 8, "Expected 8 album artists from SQL facets")
        XCTAssertEqual(facets[2].count, 25, "Expected 25 albums from SQL facets")

        // 3. Manual Playlist loads directly via fetchTracks(ids:) WITHOUT forcing full-library hydration
        appState.destination = .manualPlaylist(playlist.id)
        await waitUntil { appState.displayedTracks.count == 25 }
        XCTAssertEqual(appState.displayedTracks.count, 25, "Manual playlist must show all 25 tracks in virtualized mode.")
        XCTAssertTrue(appState.allTracks.isEmpty, "Manual playlist must not force full-library hydration.")

        // 4. Switching to Albums (or any browse / tool view) hydrates on demand and NEVER renders empty
        appState.destination = .albums
        await waitUntil { appState.allTracks.count == 250 && appState.displayedTracks.count == 250 }
        XCTAssertEqual(appState.allTracks.count, 250)
        XCTAssertEqual(appState.displayedTracks.count, 250)
        XCTAssertEqual(appState.albums.count, 25)

        // 5. Verify Artists, Genres, Classical, Folders, Years, Radio, Insights, Duplicates, Health, Devices, Tag Workbench
        for dest: SidebarDestination in [
            .artists, .genres, .classical, .folders, .yearsAndDecades,
            .hiResAndFormats, .radio, .insights(.overview), .duplicateFinder, .libraryHealth, .tagWorkbench
        ] {
            appState.destination = dest
            await waitUntil { !appState.allTracks.isEmpty }
            XCTAssertEqual(appState.allTracks.count, 250, "Destination \(dest) lost tracks in virtualized mode.")
        }

        // 6. Verify Column Browser selection does not blank the table
        appState.destination = .allTracks
        appState.showColumnBrowser = true
        appState.columnBrowserSelections = [.genre: ["Jazz"]]
        appState.recomputeDisplayedTracks()
        await waitUntil { !appState.displayedTracks.isEmpty }
        XCTAssertGreaterThan(appState.displayedTracks.count, 70, "Column Browser selection must return Jazz tracks, not 0.")

        // 7. P0-B: After hydration in virtualized mode, edits and deletes MUST patch allTracks & tracksByID
        // so consecutive edits never silently revert earlier changes.
        let targetID = seeded[0].id
        guard var editA = appState.tracksByID[targetID] else {
            return XCTFail("Expected hydrated tracksByID to contain target track.")
        }
        editA.title = "Edited Title A"
        try await appState.database.upsertTracks([editA])
        appState.applyUpsertedTracks([editA])
        XCTAssertEqual(appState.tracksByID[targetID]?.title, "Edited Title A", "P0-B: First edit must patch hydrated tracksByID.")
        XCTAssertEqual(appState.allTracks.first(where: { $0.id == targetID })?.title, "Edited Title A", "P0-B: First edit must patch hydrated allTracks.")

        guard var editB = appState.tracksByID[targetID] else {
            return XCTFail("Expected hydrated tracksByID to still contain target track before second edit.")
        }
        editB.genres = ["Ambient"]
        try await appState.database.upsertTracks([editB])
        appState.applyUpsertedTracks([editB])
        XCTAssertEqual(appState.tracksByID[targetID]?.title, "Edited Title A", "P0-B: Second edit must preserve earlier title edit.")
        XCTAssertEqual(appState.tracksByID[targetID]?.genres, ["Ambient"], "P0-B: Second edit must apply genre edit.")

        try await appState.database.deleteTracks(ids: [targetID])
        appState.applyDeletedTrackIDs([targetID])
        XCTAssertNil(appState.tracksByID[targetID], "P0-B: Deleted track must be removed from hydrated tracksByID.")
        XCTAssertNil(appState.allTracks.first(where: { $0.id == targetID }), "P0-B: Deleted track must be removed from hydrated allTracks.")
    }
}
