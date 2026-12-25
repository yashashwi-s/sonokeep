import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// Target: SonoKeepIntegrationsTests. A long sync converts songs. Meanwhile the genre of a song that is still to come is
/// edited and written into its file. The converted song may get the old genre now, but not for ever.
final class TagEditDuringDriveSyncTests: XCTestCase {
    func testAnEditMadeDuringTheSyncReachesTheDrive() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_edit_in_sync_\(UUID().uuidString)", isDirectory: true)
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let source = folder.appendingPathComponent("song.wav")
        try writeTone(to: source)
        var track = Track(
            filePath: source.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true,
            title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], genres: ["Rock"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = .transcodeLosslessToAAC(bitrateKbps: 256)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()

        // The sync has begun: its plan holds the song as it was.
        let running = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)

        // The edit, as the app leaves it: the file has the new genre, and the row has no mark of an unwritten edit.
        track.genres = ["Jazz"]
        track.userEditedFields = [TrackMetadataField.genre.rawValue]
        try MetadataIO.writeUserEdits(of: track, intoCopyAt: source)
        track.userEditedFields = []
        track.tagsUpdatedAt = Date()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: source.path)
        XCTAssertEqual(try MetadataIO.readTrack(at: source).track.genres, ["Jazz"], "The edit is in the original")

        let first = try await engine.executeSync(plan: running, profile: profile, destinationURL: drive)
        XCTAssertEqual(first.transcodedCount, 1, first.warnings.joined(separator: "\n"))

        // Every later sync knows the new row.
        let next = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        _ = try await engine.executeSync(plan: next, profile: profile, destinationURL: drive)
        let onDrive = drive.appendingPathComponent(try XCTUnwrap(next.trackRelativePathsByID[track.id]))
        XCTAssertEqual(try MetadataIO.readTrack(at: onDrive).track.genres, ["Jazz"], "The drive keeps the old genre for ever")
    }

    private func writeTone(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.int16ChannelData)[0]
        for frame in 0..<22_050 {
            let phase: Double = 2 * Double.pi * 440 * Double(frame) / 44_100
            let value = Int16(sin(phase) * 9_000)
            samples[frame * 2] = value
            samples[frame * 2 + 1] = value
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }
}
