import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// What only the library knows has to reach the copy on a drive, and what changed in the file since the scan does too.
final class DriveCopyKeepsLibraryOnlyValuesTests: XCTestCase {
    /// "Write ReplayGain" in Library Only mode: the row has the new gain, the file an old one, and gain has no mark of an edit.
    func testLoudnessScannedInLibraryOnlyMode() {
        var row = Track(filePath: "/m/a.flac", title: "T")
        row.replayGainTrackDb = -3.0
        row.replayGainAlbumDb = -2.5
        var file = row
        file.replayGainTrackDb = -11.0
        file.replayGainAlbumDb = -10.0
        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file)
        XCTAssertEqual(merged.replayGainTrackDb, -3.0)
        XCTAssertEqual(merged.replayGainAlbumDb, -2.5)
    }
    /// A library from version 1.0: its edits have no names, only the guard says that they are there.
    func testEditsOfVersionOneBehindTheGuard() {
        var row = Track(filePath: "/m/a.flac", title: "My Title", artists: ["Mine"], genres: ["Jazz"])
        row.hasLegacyMetadataGuard = true
        var file = row
        file.title = "File Title"; file.artists = ["File"]; file.genres = ["Rock"]
        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file)
        XCTAssertEqual(merged.title, "My Title")
        XCTAssertEqual(merged.artists, ["Mine"])
        XCTAssertEqual(merged.genres, ["Jazz"])
    }

    /// Found while files are not changed, and without a mark of an edit.
    func testAFileThatDidNotChangeSinceTheScanLosesToTheLibrary() {
        var row = Track(filePath: "/m/a.flac", title: "T", genres: ["Jazz"])
        row.musicBrainzRecordingID = "found"
        var file = row
        file.musicBrainzRecordingID = "old"
        file.genres = ["Rock"]
        file.composers = ["Only in the file"]
        let same = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file, fileIsAsScanned: true)
        XCTAssertEqual(same.musicBrainzRecordingID, "found")
        XCTAssertEqual(same.genres, ["Jazz"])
        XCTAssertEqual(same.composers, ["Only in the file"])
        let changed = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file, fileIsAsScanned: false)
        XCTAssertEqual(changed.genres, ["Rock"])
    }

    /// The rows of a list only say that there are lyrics. The words of an edit that never went into the file came nowhere.
    func testLyricsWrittenInTheLibraryReachTheCopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_drive_lyrics_\(UUID().uuidString)")
        let drive = folder.appendingPathComponent("Drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("song.mp3")
        try Self.shortSong.write(to: source)

        var track = Track(filePath: source.path, format: .mp3, title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"])
        track.hasLyricsFlag = true
        track.userEditedFields = [TrackMetadataField.lyrics.rawValue]
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        let report = try await engine.executeSync(
            plan: plan, profile: profile, destinationURL: drive, lyrics: { _ in (plain: "My words", synced: nil) }
        )
        XCTAssertEqual(report.copiedCount, 1, report.warnings.joined(separator: "\n"))
        let copy = drive.appendingPathComponent(try XCTUnwrap(plan.trackRelativePathsByID[track.id]))
        XCTAssertEqual(try MetadataIO.readTrack(at: copy).track.lyricsPlain, "My words")
    }

    /// While files are not changed, a cover found for an album is in the library only. The player got the old one or none.
    func testACoverChosenInTheLibraryReachesTheCopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_drive_own_cover_\(UUID().uuidString)")
        let drive = folder.appendingPathComponent("Drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("song.mp3")
        try Self.shortSong.write(to: source)
        let bytes = try Data(contentsOf: source)
        let picture = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR42mM4ISeHFTEMLQkAkL9BAc9woTwAAAAASUVORK5CYII="))

        var track = Track(filePath: source.path, format: .mp3, title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"])
        track.artworkHash = "chosen"
        track.userEditedFields = [TrackMetadataField.artwork.rawValue]
        track.tagsUpdatedAt = Date()
        let profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        let engine = PortableFolderSyncEngine()
        let covers: @Sendable (String) async -> Data? = { $0 == "chosen" ? picture : nil }
        let plan = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive, cover: covers)
        XCTAssertEqual(report.copiedCount, 1, report.warnings.joined(separator: "\n"))
        let copy = drive.appendingPathComponent(try XCTUnwrap(plan.trackRelativePathsByID[track.id]))
        XCTAssertEqual(try MetadataIO.extractArtworks(from: copy).map(\.data), [picture])
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().appendingPathComponent("cover.jpg").path))
        XCTAssertEqual(try Data(contentsOf: source), bytes, "The file itself stays as it is")
        // Once it is there, there is nothing more to copy.
        let again = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        XCTAssertEqual(again.items.map(\.action), [.skipUnchanged])
    }

    private static let shortSong: Data = {
        let title = Data("TIT2".utf8) + Data([0, 0, 0, 5, 0, 0, 3]) + Data("Song".utf8)
        let tag = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, UInt8(title.count)]) + title
        return tag + Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413)
    }()
}
