import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// The drive was pulled out in the middle of a song or a playlist, or refused one change. The next sync finds everything
/// again: nothing is there twice and nothing stays behind that no list knows.
final class PulledDriveTests: XCTestCase {
    private let engine = PortableFolderSyncEngine()
    private var folder: URL!
    private var drive: URL!
    private var profile: PortableSyncProfile!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_pulled_drive_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ title: String) throws -> Track {
        let file = folder.appendingPathComponent("\(title).flac")
        try Data("sound of \(title)".utf8).write(to: file)
        return Track(
            filePath: file.path, format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
    }

    @discardableResult
    private func sync(_ tracks: [Track], list: String = "Mix") async throws -> PortableSyncReport {
        let spec = PortablePlaylistExportSpec(name: list, trackIDs: tracks.map(\.id))
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [spec], destinationURL: drive)
        return try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
    }

    private func files() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: drive.path)
            .filter { ["flac", "m3u8"].contains(($0 as NSString).pathExtension) }
            .map { ($0 as NSString).lastPathComponent }.sorted()
    }

    private func url(_ path: String) -> URL { drive.appendingPathComponent(path) }

    private func writeJournal(_ lines: [String]) throws {
        try Data(lines.joined(separator: "\n").utf8).write(to: url(PortableSyncManifest.journalFilename))
    }

    private func line(_ kind: String, _ id: UUID, path: String? = nil, size: Int64 = 0, playlist: String? = nil) -> String {
        let record = path.map {
            """
            ,"record":{"trackID":"\(id.uuidString)","relativePath":"\($0)","sourceFileSize":\(size),"sourceModifiedEpoch":0,\
            "transcodeRuleKey":"keep_original","syncedByteSize":\(size)}
            """
        } ?? ""
        let list = playlist.map { ",\"playlistPath\":\"\($0)\"" } ?? ""
        return """
        {"kind":"\(kind)","profileID":"\(profile.id.uuidString)","deviceKind":"usbDrive","trackID":"\(id.uuidString)",\
        "timestamp":"2026-12-29T00:00:00Z"\(record)\(list)}
        """
    }

    /// The new file of a renamed song is there and the old one was not deleted yet.
    func testARenamedSongIsThereOnceAfterThePull() async throws {
        var one = try song("One")
        try await sync([one])
        try FileManager.default.copyItem(at: url("Music/Artist/Album/01 One.flac"), to: url("Music/Artist/Album/01 New.flac"))
        try writeJournal([
            line("upsert", UUID(), path: "Music/Artist/Album/01 One.flac", size: -2),
            line("upsert", one.id, path: "Music/Artist/Album/01 New.flac", size: 1),
        ])
        one.title = "New"
        let report = try await sync([one])
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(try files(), ["01 New.flac", "Mix.m3u8"])
        XCTAssertEqual(engine.readManifest(at: drive)?.entries.count, 1)
    }

    /// The playlist was written, but the drive was gone before the list of files was.
    func testANewPlaylistIsThereOnceAfterThePull() async throws {
        let one = try song("One")
        try await sync([one], list: "Old")
        try Data("#EXTM3U\n".utf8).write(to: url("Playlists/New.m3u8"))
        // The last line was cut off in the middle.
        try writeJournal([line("playlist", profile.id, playlist: "Playlists/New.m3u8"), "{\"kind\":\"ups"])
        try await sync([one], list: "New")
        XCTAssertEqual(try files(), ["01 One.flac", "New.m3u8"])
    }

    /// A song the drive refuses to delete stays in the list and goes at the next sync.
    func testAFileThatCannotBeDeletedIsNotForgotten() async throws {
        try XCTSkipIf(getuid() == 0, "The administrator may delete everything")
        var one = try song("One")
        let two = try song("Two")
        try await sync([one, two])
        let old = url("Music/Artist/Album")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: old.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path) }

        one.album = "Other"
        profile.pruneRemovedSonoKeepFiles = true
        try await sync([one])
        XCTAssertEqual(try files(), ["01 One.flac", "01 One.flac", "01 Two.flac", "Mix.m3u8"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
        try await sync([one])
        // The second song goes first, then the old place of the first one, at the latest one sync later.
        try await sync([one])
        XCTAssertEqual(try files(), ["01 One.flac", "Mix.m3u8"])
        XCTAssertEqual(engine.readManifest(at: drive)?.entries.count, 1)
    }

    /// Songs and playlists that did not change are left alone, so the drive wears out less.
    func testASecondSyncWritesNoSongAndNoPlaylist() async throws {
        let one = try song("One")
        try await sync([one])
        let paths = ["Music/Artist/Album/01 One.flac", "Playlists/Mix.m3u8"]
        func numbers() throws -> [Int?] {
            try paths.map { try (FileManager.default.attributesOfItem(atPath: url($0).path)[.systemFileNumber] as? NSNumber)?.intValue }
        }
        let before = try numbers()
        try await sync([one])
        XCTAssertEqual(try numbers(), before)
    }
}
