import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Target: SonoKeepIntegrationsTests. Harmless names and folders on a drive that the path check refuses.
final class DriveTakesNamesWithTildeAndBackslashTests: XCTestCase {
    private var folder: URL!
    private var drive: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_drive_names_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The car profile begins its paths with the artist, so the path of this song begins with "~".
    func testASongByAnArtistWithATildeIsCopiedToACarDriveOnce() async throws {
        let track = try song("One", artist: "~Nois")
        var profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        try await syncTwice([track], playlists: [], profile: profile)
        XCTAssertEqual(try files(endingIn: ".wav").count, 1)
    }

    /// The car profile puts playlists at the top of the drive.
    func testAPlaylistWithATildeIsWrittenOnce() async throws {
        let track = try song("One", artist: "Artist")
        var profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        let list = PortablePlaylistExportSpec(name: "~ Favourites", trackIDs: [track.id])
        try await syncTwice([track], playlists: [list], profile: profile)
        XCTAssertEqual(try files(endingIn: ".m3u8").count, 1)
    }

    /// With "FAT32-safe filenames" switched off, a backslash stays in the name.
    func testASongWithABackslashIsCopiedOnce() async throws {
        let track = try song("Back\\slash", artist: "Artist")
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.fat32SafeFilenames = false
        profile.artworkPolicy.writeFolderCoverJPG = false
        try await syncTwice([track], playlists: [], profile: profile)
        XCTAssertEqual(try files(endingIn: ".wav").count, 1)
    }

    /// The user moved an artist folder to another disk and left a link. The song is still there, so the playlist keeps it.
    func testAPlaylistKeepsSongsInAFolderThatBecameALink() async throws {
        let track = try song("One", artist: "Artist")
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let list = PortablePlaylistExportSpec(name: "Mix", trackIDs: [track.id])
        _ = try await sync([track], playlists: [list], profile: profile)

        let artist = drive.appendingPathComponent("Music/Artist", isDirectory: true)
        let elsewhere = folder.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: artist, to: elsewhere)
        try FileManager.default.createSymbolicLink(atPath: artist.path, withDestinationPath: elsewhere.path)
        _ = try await sync([track], playlists: [list], profile: profile)

        let text = try String(contentsOf: drive.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
        XCTAssertTrue(text.contains("../Music/Artist/Album/01 One.wav"), text)
    }

    // MARK: - Helpers

    private func song(_ title: String, artist: String) throws -> Track {
        let file = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let bytes = Data("sound of \(title)".utf8)
        try bytes.write(to: file)
        return Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: title, artists: [artist], album: "Album", albumArtists: [artist], trackNumber: 1
        )
    }

    private func sync(
        _ tracks: [Track], playlists: [PortablePlaylistExportSpec], profile: PortableSyncProfile
    ) async throws -> PortableSyncReport {
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: playlists, destinationURL: drive)
        return try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
    }

    private func syncTwice(
        _ tracks: [Track], playlists: [PortablePlaylistExportSpec], profile: PortableSyncProfile
    ) async throws {
        let first = try await sync(tracks, playlists: playlists, profile: profile)
        XCTAssertEqual(first.copiedCount, tracks.count, "\(first.warnings)")
        XCTAssertEqual(first.failedCount, 0, "\(first.warnings)")
        let second = try await sync(tracks, playlists: playlists, profile: profile)
        XCTAssertEqual(second.skippedCount, tracks.count, "\(second.warnings)")
        XCTAssertEqual(second.failedCount, 0, "\(second.warnings)")
    }

    private func files(endingIn ending: String) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: drive.path).filter { $0.hasSuffix(ending) }
    }
}
