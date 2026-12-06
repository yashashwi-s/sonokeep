import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class VirtualizedAppStateTests: XCTestCase {

    func testAppStateVirtualizedModeSkipsFullHydrationAndResolvesOnDemand() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepVirtualizedUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(
            appDataDirectory: dir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()

        // Lower threshold in unit test so we verify virtualized mode deterministically with 600 tracks
        state.virtualizationThreshold = 200

        var tracks: [Track] = []
        tracks.reserveCapacity(600)
        for i in 0..<600 {
            tracks.append(Track(
                filePath: "/Music/Album_\(i / 10)/Track_\(i).flac",
                fileSize: 20_000_000,
                format: .flac,
                sampleRate: 96000,
                bitDepth: 24,
                durationSeconds: 240,
                isLossless: true,
                isHiRes: true,
                title: "Suite \(i)",
                artists: ["Quartet \(i % 20)"],
                album: "Collection \(i / 10)",
                genres: [i % 2 == 0 ? "Jazz" : "Classical"],
                trackNumber: (i % 10) + 1,
                year: 1970 + (i % 50)
            ))
        }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()

        // Wait briefly for the async virtualized window refresh to populate page 0 + count
        for _ in 0..<40 {
            if state.virtualizedRowCount == 600 { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty, "Virtualized mode must NOT hydrate allTracks into RAM")
        XCTAssertTrue(state.tracksByID.isEmpty, "Virtualized mode must NOT hydrate tracksByID into RAM")
        XCTAssertEqual(state.libraryStats.totalTracks, 600)
        XCTAssertEqual(state.virtualizedRowCount, 600)
        XCTAssertEqual(state.effectiveDisplayedTrackCount, 600)

        // Page 0 should already be cached synchronously for NSTableViewDataSource
        let firstRow = state.virtualizedTrackStore.cachedRow(
            at: 0,
            sort: state.virtualizedActiveSortSpec,
            query: "",
            sourceID: nil
        )
        XCTAssertNotNil(firstRow)

        // On-demand full track hydration works via resolveFullTrack
        if let firstRow {
            let full = await state.resolveFullTrack(id: firstRow.id)
            XCTAssertEqual(full?.id, firstRow.id)
            XCTAssertEqual(full?.title, firstRow.title)
        }

        // Virtualized search updates virtualizedRowCount without hydrating allTracks
        state.searchQuery = "Jazz"
        for _ in 0..<40 {
            if state.virtualizedRowCount == 300 { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(state.virtualizedRowCount, 300)
        XCTAssertTrue(state.allTracks.isEmpty)

        await state.database.close()
    }
}
