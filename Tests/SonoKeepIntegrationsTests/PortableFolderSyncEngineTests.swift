import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class PortableFolderSyncEngineTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_portable_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeSineWAV(to url: URL, sampleRate: Double = 44_100, durationSeconds: Double = 0.5) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 2, interleaved: true)!
        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let ptr = buffer.int16ChannelData![0]
        for i in 0..<Int(frameCount) {
            let s = Int16(sin(2.0 * .pi * 440.0 * Double(i) / sampleRate) * 14_000.0)
            ptr[i * 2] = s
            ptr[i * 2 + 1] = s
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }

    func testFAT32SanitizationAndCollisionDisambiguation() throws {
        let sanitized = PortableFolderSyncEngine.sanitizePathComponent("A/B:C*D?\"E<F>G|H...", fat32Safe: true)
        XCTAssertFalse(sanitized.contains(":"))
        XCTAssertFalse(sanitized.contains("*"))
        XCTAssertFalse(sanitized.contains("?"))
        XCTAssertFalse(sanitized.hasSuffix("."))

        let profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: URL(fileURLWithPath: "/tmp/Car"))
        let t1 = Track(filePath: "/src/a.flac", format: .flac, title: "Intro?", artists: ["Artist:1"], album: "Live*Set", trackNumber: 1)
        let t2 = Track(filePath: "/src/b.flac", format: .flac, title: "Intro?", artists: ["Artist:1"], album: "Live*Set", trackNumber: 1)
        var used = Set<String>()
        let p1 = PortableFolderSyncEngine.buildRelativePath(for: t1, profile: profile, usedLowerPaths: &used)
        let p2 = PortableFolderSyncEngine.buildRelativePath(for: t2, profile: profile, usedLowerPaths: &used)
        XCTAssertNotEqual(p1.relativePath.lowercased(), p2.relativePath.lowercased())
        XCTAssertTrue(p1.relativePath.hasSuffix(".m4a"))
        XCTAssertTrue(p2.relativePath.contains("(2).m4a"))
    }

    func testSafeIncrementalSyncPlaylistExportAndOrphanPruningPreservesUnrelatedFiles() async throws {
        let srcDir = try makeTempDir("src")
        let dstDir = try makeTempDir("dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav1 = srcDir.appendingPathComponent("track1.wav")
        let wav2 = srcDir.appendingPathComponent("track2.wav")
        try writeSineWAV(to: wav1)
        try writeSineWAV(to: wav2)

        // Create an unrelated user file on the drive that MUST NEVER be deleted
        let userPhotoDir = dstDir.appendingPathComponent("MyPhotos", isDirectory: true)
        try FileManager.default.createDirectory(at: userPhotoDir, withIntermediateDirectories: true)
        let userPhoto = userPhotoDir.appendingPathComponent("vacation.jpg")
        try Data("user-data".utf8).write(to: userPhoto)

        let t1 = Track(id: UUID(), filePath: wav1.path, fileSize: 88244, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true, title: "Dawn", artists: ["Miles"], album: "Sessions", albumArtists: ["Miles"], trackNumber: 1)
        let t2 = Track(id: UUID(), filePath: wav2.path, fileSize: 88244, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true, title: "Dusk", artists: ["Miles"], album: "Sessions", albumArtists: ["Miles"], trackNumber: 2)

        var profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        profile.pruneRemovedSonoKeepFiles = true

        let engine = PortableFolderSyncEngine()
        let playlists = [PortablePlaylistExportSpec(name: "Road Trip", trackIDs: [t1.id, t2.id])]

        // First sync: copies both tracks and writes relative .m3u8 playlist
        let plan1 = engine.planSync(profile: profile, tracks: [t1, t2], playlists: playlists, destinationURL: dstDir)
        XCTAssertEqual(plan1.copyCount, 2)
        XCTAssertEqual(plan1.skipCount, 0)
        let report1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report1.copiedCount, 2)
        XCTAssertEqual(report1.playlistsWritten, 1)

        let m3uURL = dstDir.appendingPathComponent("Playlists/Road Trip.m3u8")
        let m3uText = try String(contentsOf: m3uURL, encoding: .utf8)
        XCTAssertTrue(m3uText.contains("#EXTM3U"))
        XCTAssertTrue(m3uText.contains("../Music/Miles/Sessions/01 Dawn.wav"))

        // Second sync with zero changes: skips 100% of tracks
        let plan2 = engine.planSync(profile: profile, tracks: [t1, t2], playlists: playlists, destinationURL: dstDir)
        XCTAssertEqual(plan2.copyCount, 0)
        XCTAssertEqual(plan2.skipCount, 2)
        let report2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report2.copiedCount, 0)
        XCTAssertEqual(report2.skippedCount, 2)

        // Third sync removing t2: prunes ONLY t2 while leaving MyPhotos/vacation.jpg untouched
        let plan3 = engine.planSync(profile: profile, tracks: [t1], playlists: [PortablePlaylistExportSpec(name: "Road Trip", trackIDs: [t1.id])], destinationURL: dstDir)
        XCTAssertEqual(plan3.removeCount, 1)
        let report3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report3.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userPhoto.path), "Unrelated user files must NEVER be pruned.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("Music/Miles/Sessions/02 Dusk.wav").path))
    }

    func testSandboxNativeAACAndHiResALACTranscodingZeroFFmpeg() async throws {
        let srcDir = try makeTempDir("tx_src")
        let dstDir = try makeTempDir("tx_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let hiResWAV = srcDir.appendingPathComponent("hires96.wav")
        try writeSineWAV(to: hiResWAV, sampleRate: 96_000, durationSeconds: 0.4)
        let track = Track(id: UUID(), filePath: hiResWAV.path, fileSize: 153_644, format: .wav, sampleRate: 96_000, bitDepth: 24, durationSeconds: 0.4, isLossless: true, title: "HiRes", artists: ["Tester"], album: "Suite", albumArtists: ["Tester"], trackNumber: 1)

        let engine = PortableFolderSyncEngine()

        // 1. Transcode lossless -> AAC 256 (.m4a)
        let aacProfile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: dstDir.appendingPathComponent("AAC"))
        let aacPlan = engine.planSync(profile: aacProfile, tracks: [track], playlists: [], destinationURL: dstDir.appendingPathComponent("AAC"))
        XCTAssertEqual(aacPlan.transcodeCount, 1)
        let aacReport = try await engine.executeSync(plan: aacPlan, profile: aacProfile, destinationURL: dstDir.appendingPathComponent("AAC"))
        XCTAssertEqual(aacReport.transcodedCount, 1)
        let aacFile = try AVAudioFile(forReading: dstDir.appendingPathComponent("AAC/\(aacPlan.trackRelativePathsByID[track.id]!)"))
        XCTAssertGreaterThan(aacFile.length, 0)

        // 2. Downsample hi-res 96k -> 16/44.1 ALAC (.m4a)
        let alacProfile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir.appendingPathComponent("ALAC"))
        let alacPlan = engine.planSync(profile: alacProfile, tracks: [track], playlists: [], destinationURL: dstDir.appendingPathComponent("ALAC"))
        XCTAssertEqual(alacPlan.transcodeCount, 1)
        let alacReport = try await engine.executeSync(plan: alacPlan, profile: alacProfile, destinationURL: dstDir.appendingPathComponent("ALAC"))
        XCTAssertEqual(alacReport.transcodedCount, 1)
        let alacFile = try AVAudioFile(forReading: dstDir.appendingPathComponent("ALAC/\(alacPlan.trackRelativePathsByID[track.id]!)"))
        XCTAssertEqual(alacFile.fileFormat.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertGreaterThan(alacFile.length, 0)
    }

    func testRockboxAutoDetection() throws {
        let dir = try makeTempDir("rb")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".rockbox"), withIntermediateDirectories: true)
        XCTAssertEqual(PortableFolderSyncEngine.detectSuggestedDeviceKind(at: dir), .rockboxIPod)
    }
}
