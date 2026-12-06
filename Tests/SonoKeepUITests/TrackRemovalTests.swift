import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class TrackRemovalTests: XCTestCase {
    func testRemoveTracksFromManualPlaylistLeavesLibraryIntact() async throws {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: "/tmp/sonokeep-test-1.flac", format: .flac, title: "Alpha", artists: ["Artist A"], album: "Album 1", trackNumber: 1)
        let t2 = Track(filePath: "/tmp/sonokeep-test-2.flac", format: .flac, title: "Beta", artists: ["Artist A"], album: "Album 1", trackNumber: 2)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        await state.createManualPlaylist(name: "Favorites", trackIDs: [t1.id, t2.id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Favorites" }))
        XCTAssertEqual(playlist.trackIDs, [t1.id, t2.id])

        state.destination = .manualPlaylist(playlist.id)
        await state.removeTracks([t1.id], fromManualPlaylist: playlist.id)

        let updatedPlaylist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.id == playlist.id }))
        XCTAssertEqual(updatedPlaylist.trackIDs, [t2.id])
        XCTAssertEqual(state.allTracks.count, 2, "Removing from a playlist must keep the track in the library")
    }

    func testRemoveTracksFromLibraryDeletesFromDBAndPlaylistsWithoutDeletingFileOnDisk() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-rm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let audioFile = tmpDir.appendingPathComponent("preserve-me.flac")
        try Data("audio-bytes".utf8).write(to: audioFile)

        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: audioFile.path, format: .flac, title: "Preserve Disk File", artists: ["Artist B"], album: "Album 2", trackNumber: 1)
        let t2 = Track(filePath: tmpDir.appendingPathComponent("other.flac").path, format: .flac, title: "Keep Track", artists: ["Artist B"], album: "Album 2", trackNumber: 2)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        await state.createManualPlaylist(name: "Mix", trackIDs: [t1.id, t2.id])
        await state.removeTracksFromLibrary([t1.id])

        XCTAssertEqual(state.allTracks.map(\.id), [t2.id])
        XCTAssertNil(state.tracksByID[t1.id])
        XCTAssertEqual(state.libraryStats.totalTracks, 1)
        let mix = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Mix" }))
        XCTAssertEqual(mix.trackIDs, [t2.id], "Removed library tracks must also be cleaned out of manual playlists")
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path), "Remove from Library must never delete audio files on disk")
    }

    func testRemoveSourceWithDeleteTracksUpdatesStateAndPreservesFilesOnDisk() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-rmsrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let audioFile = tmpDir.appendingPathComponent("keep-on-disk.flac")
        try Data("audio-bytes".utf8).write(to: audioFile)

        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let src = LibrarySource(name: "Removable Source", rootPath: tmpDir.path)
        try await state.database.upsertSource(src)
        state.sources = try await state.database.fetchSources()

        let t1 = Track(sourceID: src.id, filePath: audioFile.path, format: .flac, title: "Source Track", artists: ["Artist"], album: "Album")
        try await state.database.upsertTracks([t1])
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.allTracks.count, 1)

        await state.removeSource(src, deleteTracks: true)
        XCTAssertTrue(state.sources.isEmpty)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertNil(state.tracksByID[t1.id])
        XCTAssertEqual(state.libraryStats.totalTracks, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path))
    }
}
