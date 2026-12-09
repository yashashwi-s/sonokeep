import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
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

        // 4. Switching to Albums loads directly from SQLite AlbumGridViewModel WITHOUT forcing full-library hydration
        appState.destination = .albums
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(appState.allTracks.isEmpty, "Virtualized Albums view must stay SQLite-backed and avoid eager allTracks hydration.")
        let albumVM = AlbumGridViewModel()
        await albumVM.loadNow(appState: appState, query: AlbumGridQueryState())
        XCTAssertEqual(albumVM.albums.count, 25)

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

    /// Audit #1 regression test: verifies playback, full-context queueing, nextTrack across reloads,
    /// rating/love persistence without mutating currentTrack, SQL Command Palette search, and .m3u8 import
    /// on a cold virtualized library (> threshold) BEFORE ever visiting Albums.
    func testVirtualizedColdPlaybackQueueReloadRatingSearchAndM3U8Import() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_virt_play_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Write a tiny valid 0.05s PCM WAV once and hard-link / copy 250 real files so playbackEngine can open them
        let seedWAV = tmpDir.appendingPathComponent("seed.wav")
        var wavData = Data()
        let sampleRate: UInt32 = 44100
        let frameCount = 44_100 * 60 // 60 s so playback cannot auto-advance during slow CI awaits
        let dataBytes = UInt32(frameCount * 4)
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        wavData.append(contentsOf: "RIFF".utf8)
        wavData.append(contentsOf: le32(36 + dataBytes))
        wavData.append(contentsOf: "WAVEfmt ".utf8)
        wavData.append(contentsOf: le32(16))
        wavData.append(contentsOf: le16(1))
        wavData.append(contentsOf: le16(2))
        wavData.append(contentsOf: le32(sampleRate))
        wavData.append(contentsOf: le32(sampleRate * 4))
        wavData.append(contentsOf: le16(4))
        wavData.append(contentsOf: le16(16))
        wavData.append(contentsOf: "data".utf8)
        wavData.append(contentsOf: le32(dataBytes))
        wavData.append(Data(count: Int(dataBytes)))
        try wavData.write(to: seedWAV)

        let appState = AppState(appDataDirectory: tmpDir)
        appState.virtualizationThreshold = 100
        let source = LibrarySource(name: "Cold Archive", rootPath: tmpDir.path)
        try await appState.database.upsertSource(source)

        var seeded: [Track] = []
        seeded.reserveCapacity(250)
        for i in 0..<250 {
            let fileURL = tmpDir.appendingPathComponent(String(format: "track_%03d.wav", i))
            try FileManager.default.linkItem(at: seedWAV, to: fileURL)
            let t = Track(
                id: UUID(),
                sourceID: source.id,
                filePath: fileURL.path,
                fileSize: Int64(wavData.count),
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 60,
                isLossless: true,
                title: String(format: "Cold Song %03d", i),
                artists: ["Artist \(i % 10)"],
                album: String(format: "Album %02d", i / 10),
                albumArtists: ["Artist \(i % 10)"],
                genres: ["Jazz"],
                trackNumber: (i % 10) + 1,
                year: 2020
            )
            seeded.append(t)
        }
        try await appState.database.upsertTracks(seeded)
        appState.sources = try await appState.database.fetchSources()

        // Cold reload on All Tracks — NEVER visit Albums!
        appState.destination = .allTracks
        appState.sortSpec = TrackSortSpec(field: "title", ascending: true)
        await appState.reloadTracksFromDatabase()
        XCTAssertTrue(appState.isVirtualizedLibraryMode)
        XCTAssertTrue(appState.allTracks.isEmpty)
        XCTAssertTrue(appState.tracksByID.isEmpty)

        // 1. Play row 0 via playTrackFromVirtualizedTable -> currentTrack is row 0 and queue has ALL 250 tracks
        let ordered = try await appState.database.fetchOrderedTrackIDs(
            query: "",
            sourceID: nil,
            sort: appState.sortSpec,
            onlineOnly: true
        )
        XCTAssertEqual(ordered.count, 250)
        await appState.playTrackFromVirtualizedTable(
            id: ordered[0],
            sort: appState.sortSpec,
            query: "",
            sourceID: nil
        )
        XCTAssertEqual(appState.currentTrack?.id, ordered[0], "Audit #1: Playing row 0 in virtualized mode must set currentTrack.")
        XCTAssertEqual(appState.queueTrackIDs.count, 250, "Audit #1: Queue must contain all 250 ordered tracks, not 1.")

        // 2. Full reload while playing must NOT break nextTrack()!
        await appState.reloadTracksFromDatabase()
        XCTAssertTrue(appState.allTracks.isEmpty)
        await appState.nextTrack()
        XCTAssertEqual(appState.currentTrack?.id, ordered[1], "Audit #1: nextTrack() must play row 1 even after reloadTracksFromDatabase().")

        // 3. Rating a selected row persists to SQLite and NEVER changes currentTrack (ordered[1])
        let row5ID = ordered[5]
        appState.selectedTrackIDs = [row5ID]
        await waitUntil { !appState.selectedTracks.isEmpty }
        XCTAssertEqual(appState.selectedTracks.first?.id, row5ID)
        await appState.setTracksRating(trackIDs: [row5ID], rating: 80)
        let fetchedRow5 = try await appState.database.fetchTrack(id: row5ID)
        let fetchedPlaying = try await appState.database.fetchTrack(id: ordered[1])
        XCTAssertEqual(fetchedRow5?.rating, 80, "Audit #1: Rating in virtualized mode must persist to SQLite.")
        XCTAssertEqual(fetchedPlaying?.rating, 0, "Audit #1: Rating selected track must never mutate currently playing track.")

        // 4. SQL search (used by Command Palette in virtualized mode) finds Cold Song 142
        let found = try await appState.database.searchTracks(query: "Cold Song 142", limit: 12)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.title, "Cold Song 142")

        // 5. .m3u8 import matches tracks via SQLite even while allTracks is empty
        let m3uURL = tmpDir.appendingPathComponent("cold_import.m3u8")
        let m3uContent = "#EXTM3U\n\(seeded[10].filePath)\n\(seeded[20].filePath)\n\(seeded[30].filePath)\n"
        try m3uContent.write(to: m3uURL, atomically: true, encoding: .utf8)
        let imported = try PlaylistFileIO.importPlaylist(from: m3uURL)
        let matched = await appState.matchTrackIDsForImportedPlaylist(imported)
        XCTAssertEqual(matched, [seeded[10].id, seeded[20].id, seeded[30].id], "Audit #1: .m3u8 import must match entries in virtualized mode.")

        appState.playbackEngine.stop()
    }
}
