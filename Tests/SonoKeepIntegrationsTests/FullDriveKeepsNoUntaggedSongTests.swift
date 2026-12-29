import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// A converted song is written first without tags and then a second time with them. When
/// the drive has room for one of the two only, the song has to count as failed, and the good file of the last sync has to stay.
final class FullDriveKeepsNoUntaggedSongTests: XCTestCase {
    private var folder: URL!
    private let target = UUID()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_full_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testASongWithoutRoomForItsTagsIsNotRecordedAsDone() async throws {
        let source = folder.appendingPathComponent("noise.wav")
        try writeNoise(to: source, seconds: 40)
        var track = Track(
            filePath: source.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 40, isLossless: true,
            title: "Noise", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], genres: ["Jazz"], trackNumber: 1
        )
        // As in a real library the tags stand in the file too. The copy takes them from there.
        track.userEditedFields = [
            TrackMetadataField.title.rawValue, TrackMetadataField.artist.rawValue, TrackMetadataField.album.rawValue,
            TrackMetadataField.albumArtist.rawValue, TrackMetadataField.genre.rawValue, TrackMetadataField.trackNumber.rawValue
        ]
        try MetadataIO.writeUserEdits(of: track, intoCopyAt: source)
        track.userEditedFields = []
        XCTAssertEqual(try MetadataIO.readTrack(at: source).track.genres, ["Jazz"])

        // How large the finished song is, on a disk with enough room.
        let roomy = folder.appendingPathComponent("roomy", isDirectory: true)
        try FileManager.default.createDirectory(at: roomy, withIntermediateDirectories: true)
        let sample = try await sync(track, kbps: 256, to: roomy)
        XCTAssertEqual(sample.report.failedCount, 0, sample.report.warnings.joined(separator: "\n"))
        XCTAssertEqual(try MetadataIO.readTrack(at: sample.file).track.genres, ["Jazz"])
        let size = try XCTUnwrap(sample.file.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        for (index, room) in [1.3, 1.5, 1.7].enumerated() {
            let image = folder.appendingPathComponent("card\(index).dmg").path
            let drive = folder.appendingPathComponent("card\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            try XCTSkipUnless(
                hdiutil(["create", "-quiet", "-size", "60m", "-fs", "MS-DOS FAT32", "-volname", "SKFULL", "-layout", "MBRSPUD", image])
                    && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", drive.path, image]),
                "No FAT32 test disk on this Mac"
            )
            defer { _ = hdiutil(["detach", "-quiet", "-force", drive.path]) }

            // A good song from an earlier sync, at another bitrate.
            let before = try await sync(track, kbps: 320, to: drive)
            XCTAssertEqual(before.report.failedCount, 0, before.report.warnings.joined(separator: "\n"))
            let good = try Data(contentsOf: before.file)

            let attributes = try FileManager.default.attributesOfFileSystem(forPath: drive.path)
            let free = try XCTUnwrap(attributes[.systemFreeSize] as? NSNumber).intValue
            try Data(count: free - Int(Double(size) * room)).write(to: drive.appendingPathComponent("filler.bin"))

            let after = try await sync(track, kbps: 256, to: drive)
            if after.report.failedCount > 0 {
                XCTAssertEqual(try Data(contentsOf: after.file), good, "Room for \(room) songs: the good file was replaced")
            } else {
                XCTAssertEqual(
                    try MetadataIO.readTrack(at: after.file).track.genres, ["Jazz"],
                    "Room for \(room) songs: a song without tags replaced the good one and counts as done"
                )
            }
        }
    }

    private func sync(_ track: Track, kbps: Int, to drive: URL) async throws -> (report: PortableSyncReport, file: URL) {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.id = target
        profile.transcodeRule = .transcodeLosslessToAAC(bitrateKbps: kbps)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        return (report, drive.appendingPathComponent(try XCTUnwrap(plan.trackRelativePathsByID[track.id])))
    }

    private func writeNoise(to url: URL, seconds: Int) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true))
        let frames = 44_100 * seconds
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.int16ChannelData)[0]
        var state: UInt32 = 1
        for index in 0..<(frames * 2) {
            state = state &* 1_664_525 &+ 1_013_904_223
            samples[index] = Int16(truncatingIfNeeded: state >> 16) / 4
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }

    private func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
