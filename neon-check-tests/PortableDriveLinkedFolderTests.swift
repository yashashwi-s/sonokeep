import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Target: SonoKeepIntegrationsTests. Folders on the drive that are links to another place.
final class PortableDriveLinkedFolderTests: XCTestCase {
    private var folder: URL!
    private var drive: URL!
    private var outside: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_drive_links_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("DAP", isDirectory: true)
        outside = folder.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Numbers 24 and 30, written so that it can be built: replaces `testSymlinkedArtistFolderIsSkippedWithoutWritingOutsideOrDuplicating`.
    /// A guard: green at 41f3ca89 as soon as the test target can be built again.
    func testALinkedArtistFolderIsLeftOutAtEverySyncAndNothingIsDoubled() async throws {
        let kindOfBlue = outside.appendingPathComponent("Kind of Blue", isDirectory: true)
        try FileManager.default.createDirectory(at: kindOfBlue, withIntermediateDirectories: true)
        let existing = kindOfBlue.appendingPathComponent("01 - So What.wav")
        try Data("EXISTING".utf8).write(to: existing)
        try FileManager.default.createSymbolicLink(
            atPath: drive.appendingPathComponent("Miles Davis").path, withDestinationPath: outside.path
        )
        let miles = try song("So What", artist: "Miles Davis", album: "Kind of Blue")
        let bill = try song("Waltz for Debby", artist: "Bill Evans", album: "Village Vanguard")

        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        profile.folderTemplate = "{albumartist}/{album}/{track:02} - {title}"
        let engine = PortableFolderSyncEngine()
        for run in 1...3 {
            let plan = engine.planSync(profile: profile, tracks: [miles, bill], playlists: [], destinationURL: drive)
            let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
            XCTAssertEqual(report.failedCount, 1, "Sync \(run)")
            XCTAssertEqual(report.copiedCount, run == 1 ? 1 : 0, "Sync \(run)")
            XCTAssertFalse(report.warnings.isEmpty, "Sync \(run)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kindOfBlue.path), ["01 - So What.wav"])
        XCTAssertEqual(try Data(contentsOf: existing), Data("EXISTING".utf8))
        let copied = drive.appendingPathComponent("Bill Evans/Village Vanguard/01 - Waltz for Debby.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
    }

    /// Songs that cannot be copied need no space. Otherwise "Not enough free space" keeps all other songs away as well.
    func testSongsBehindALinkDoNotCountAsSpaceNeeded() throws {
        try FileManager.default.createSymbolicLink(
            atPath: drive.appendingPathComponent("Miles Davis").path, withDestinationPath: outside.path
        )
        let miles = try song("So What", artist: "Miles Davis", album: "Kind of Blue")
        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, destinationURL: drive)
        // The standard template begins with "Music/", which would not lead through the link.
        profile.folderTemplate = "{albumartist}/{album}/{track:02} - {title}"
        let plan = PortableFolderSyncEngine().planSync(profile: profile, tracks: [miles], playlists: [], destinationURL: drive)
        XCTAssertEqual(plan.estimatedBytesToWrite, 0)
        XCTAssertEqual(plan.items.count, 1, "The song has to stay in the plan, or nobody is told that it was left out")
    }

    // MARK: - Helpers

    private func song(_ title: String, artist: String, album: String) throws -> Track {
        let url = folder.appendingPathComponent("\(title).wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410))
        buffer.frameLength = 4_410
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
        return Track(
            filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.1, isLossless: true,
            title: title, artists: [artist], album: album, albumArtists: [artist], trackNumber: 1
        )
    }
}
