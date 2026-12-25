import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// Target: SonoKeepIntegrationsTests. For numbers 42 and 67. A guard: red at a735c212, green since 1d5bbbf3, and it has to stay green
/// with the repair of 67.
/// A drive that tells "song" and "Song" apart. The Macs of the check have a disk that does not, so it needs one of its own.
final class CaseSensitiveDriveTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_case_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// "Remove songs that are no longer in the selection" is off: nothing may be taken off the drive.
    func testASongThatOnlyDiffersInLetterCaseStaysWhenNothingIsToBeRemoved() async throws {
        let image = folder.appendingPathComponent("case.dmg").path
        let drive = folder.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try XCTSkipUnless(
            hdiutil(["create", "-quiet", "-size", "60m", "-fs", "Case-sensitive APFS", "-volname", "SKCASE", image])
                && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", drive.path, image]),
            "No case-sensitive test disk on this Mac"
        )
        defer { _ = hdiutil(["detach", "-quiet", "-force", drive.path]) }

        let first = try song("song", seconds: 0.2), second = try song("Song", seconds: 0.4)
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        profile.pruneRemovedSonoKeepFiles = false
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()
        for tracks in [[first], [second]] {
            let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [], destinationURL: drive)
            let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
            XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
        }

        // Only the folder of the songs: macOS keeps folders of its own at the top of a disk, which may not be readable.
        let songs = drive.appendingPathComponent("Music", isDirectory: true)
        let names = try FileManager.default.subpathsOfDirectory(atPath: songs.path).filter { $0.hasSuffix(".wav") }
        XCTAssertTrue(names.contains("Artist/Album/01 song.wav"), "Taken off the drive although removing is off: \(names)")
        XCTAssertEqual(names.count, 2, "\(names)")
    }

    private func song(_ title: String, seconds: Double) throws -> Track {
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(44_100 * seconds)))
        buffer.frameLength = buffer.frameCapacity
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
        return Track(
            filePath: url.path, format: .wav, durationSeconds: seconds, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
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
