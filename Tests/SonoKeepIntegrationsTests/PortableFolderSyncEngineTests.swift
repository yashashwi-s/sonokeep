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

    func testP0C_ReimportedUUIDSamePathNotDeletedAndNonManifestFilePreserved() async throws {
        let srcDir = try makeTempDir("p0c_src")
        let dstDir = try makeTempDir("p0c_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("dawn.wav")
        try writeSineWAV(to: wav)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0

        let trackA = Track(
            id: UUID(),
            filePath: wav.path,
            fileSize: size,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Dawn",
            artists: ["Miles"],
            album: "Sessions",
            albumArtists: ["Miles"],
            trackNumber: 1
        )

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        profile.pruneRemovedSonoKeepFiles = true

        let engine = PortableFolderSyncEngine()
        let plan1 = engine.planSync(profile: profile, tracks: [trackA], playlists: [], destinationURL: dstDir)
        _ = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)

        let expectedPath = dstDir.appendingPathComponent("Music/Miles/Sessions/01 Dawn.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedPath.path))

        // Re-import same file under a brand new UUID targeting the exact same relative path
        var trackReimported = trackA
        trackReimported.id = UUID()
        let plan2 = engine.planSync(profile: profile, tracks: [trackReimported], playlists: [], destinationURL: dstDir)
        let report2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedPath.path), "Re-imported track targeting same path must NOT be deleted by orphan pruning.")
        XCTAssertEqual(report2.removedCount, 0)

        // Pre-existing non-manifest file on disk at a new track's target path MUST NEVER be overwritten
        let foreignPath = dstDir.appendingPathComponent("Music/Miles/Sessions/02 Foreign.wav")
        let foreignSentinel = Data("USER_ORIGINAL_NON_MANIFEST_BYTES".utf8)
        try foreignSentinel.write(to: foreignPath)

        let wav2 = srcDir.appendingPathComponent("foreign.wav")
        try writeSineWAV(to: wav2)
        let size2 = (try FileManager.default.attributesOfItem(atPath: wav2.path)[.size] as? NSNumber)?.int64Value ?? 0
        let trackB = Track(
            id: UUID(),
            filePath: wav2.path,
            fileSize: size2,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Foreign",
            artists: ["Miles"],
            album: "Sessions",
            albumArtists: ["Miles"],
            trackNumber: 2
        )

        let plan3 = engine.planSync(profile: profile, tracks: [trackReimported, trackB], playlists: [], destinationURL: dstDir)
        let report3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(try Data(contentsOf: foreignPath), foreignSentinel, "Non-manifest pre-existing file must remain untouched.")
        let disambiguated = dstDir.appendingPathComponent("Music/Miles/Sessions/02 Foreign (2).wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: disambiguated.path), "New synced track should disambiguate instead of overwriting.")
        XCTAssertFalse(report3.warnings.isEmpty)
    }

    func testP0D_TranscodedM4ACarriesFullMetadataTags() async throws {
        let srcDir = try makeTempDir("p0d_src")
        let dstDir = try makeTempDir("p0d_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("suite.wav")
        try writeSineWAV(to: wav, sampleRate: 96_000, durationSeconds: 0.4)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        let track = Track(
            id: UUID(),
            filePath: wav.path,
            fileSize: size,
            format: .wav,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 0.4,
            isLossless: true,
            title: "Midnight Blue",
            artists: ["Miles Vance Quartet"],
            album: "Indigo Sessions",
            albumArtists: ["Miles Vance Quartet"],
            genres: ["Jazz"],
            trackNumber: 3,
            year: 2001
        )

        let profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: dstDir)
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: dstDir)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report.transcodedCount, 1)

        let outURL = dstDir.appendingPathComponent(plan.trackRelativePathsByID[track.id]!)
        let asset = AVURLAsset(url: outURL)
        let items = try await asset.load(.commonMetadata)
        var titleFound: String?
        var artistFound: String?
        var albumFound: String?
        for item in items {
            let val = try? await item.load(.stringValue)
            switch item.commonKey {
            case .commonKeyTitle: titleFound = val
            case .commonKeyArtist: artistFound = val
            case .commonKeyAlbumName: albumFound = val
            default: break
            }
        }
        XCTAssertEqual(titleFound, "Midnight Blue")
        XCTAssertEqual(artistFound, "Miles Vance Quartet")
        XCTAssertEqual(albumFound, "Indigo Sessions")
    }

    func testP1_21_RenameRemovesOldManagedFileAndPrunesStalePlaylist() async throws {
        let srcDir = try makeTempDir("p121_src")
        let dstDir = try makeTempDir("p121_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("song.wav")
        try writeSineWAV(to: wav)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        var track = Track(
            id: UUID(),
            filePath: wav.path,
            fileSize: size,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Original Title",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"],
            trackNumber: 1
        )

        var profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()

        let plan1 = engine.planSync(
            profile: profile,
            tracks: [track],
            playlists: [PortablePlaylistExportSpec(name: "Old List", trackIDs: [track.id])],
            destinationURL: dstDir
        )
        _ = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
        let oldAudio = dstDir.appendingPathComponent("Music/Artist/Album/01 Original Title.wav")
        let oldPlaylist = dstDir.appendingPathComponent("Playlists/Old List.m3u8")
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldAudio.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldPlaylist.path))

        // Rename track title and drop the old playlist
        track.title = "Renamed Title"
        let plan2 = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: dstDir)
        _ = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
        let newAudio = dstDir.appendingPathComponent("Music/Artist/Album/01 Renamed Title.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newAudio.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldAudio.path), "Old managed path must be cleaned up after rename.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPlaylist.path), "Removed playlist must be pruned.")
    }

    func testP1_22_FAT32SanitizerEscapesDOSReservedControlCharsAndLeadingDots() {
        XCTAssertNotEqual(PortableFolderSyncEngine.sanitizePathComponent("CON", fat32Safe: true).uppercased(), "CON")
        XCTAssertNotEqual(PortableFolderSyncEngine.sanitizePathComponent("nul", fat32Safe: true).uppercased(), "NUL")
        XCTAssertNotEqual(PortableFolderSyncEngine.sanitizePathComponent("COM1", fat32Safe: true).uppercased(), "COM1")
        XCTAssertNotEqual(PortableFolderSyncEngine.sanitizePathComponent("LPT9", fat32Safe: true).uppercased(), "LPT9")
        XCTAssertFalse(PortableFolderSyncEngine.sanitizePathComponent("...hidden", fat32Safe: true).hasPrefix("."))
        XCTAssertFalse(PortableFolderSyncEngine.sanitizePathComponent("Track\u{0001}\nName", fat32Safe: true).contains("\n"))
        XCTAssertFalse(PortableFolderSyncEngine.sanitizePathComponent("Track\u{0001}\nName", fat32Safe: true).contains("\u{0001}"))
    }
}
