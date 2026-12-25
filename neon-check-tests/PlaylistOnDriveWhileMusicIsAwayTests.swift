import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Target: SonoKeepIntegrationsTests. The music lies on a disk that is not connected while a player is synced. The songs are
/// still on the player, so its playlists have to keep them.
final class PlaylistOnDriveWhileMusicIsAwayTests: XCTestCase {
    func testAPlaylistKeepsSongsThatAreOnThePlayer() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_music_away_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        let drive = folder.appendingPathComponent("Player", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)

        let tracks = try ["One", "Two"].enumerated().map { index, title -> Track in
            let file = music.appendingPathComponent("\(title).wav")
            let bytes = Data("sound of \(title)".utf8)
            try bytes.write(to: file)
            return Track(
                filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
                title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: index + 1
            )
        }
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()
        let mix = PortablePlaylistExportSpec(name: "Mix", trackIDs: tracks.map(\.id))
        func sync() async throws {
            let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [mix], destinationURL: drive)
            _ = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        }
        func songsInPlaylist() throws -> [String] {
            try String(contentsOf: drive.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
                .split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
        }
        let expected = ["../Music/Artist/Album/01 One.wav", "../Music/Artist/Album/02 Two.wav"]
        try await sync()
        XCTAssertEqual(try songsInPlaylist(), expected)

        try FileManager.default.moveItem(at: music, to: folder.appendingPathComponent("Unplugged"))
        try await sync()
        XCTAssertTrue(FileManager.default.fileExists(atPath: drive.appendingPathComponent("Music/Artist/Album/01 One.wav").path))
        XCTAssertEqual(try songsInPlaylist(), expected, "Both songs are still on the player")
    }
}
