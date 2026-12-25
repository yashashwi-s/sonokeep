import AVFoundation
import Foundation
import os
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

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
        let steps = OSAllocatedUnfairLock(initialState: [String]())
        let report3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir) { done, total, _ in
            steps.withLock { $0.append("\(done) of \(total)") }
        }
        XCTAssertEqual(report3.removedCount, 1)
        XCTAssertEqual(steps.withLock { $0 }, ["1 of 2", "2 of 2"], "a song that stays as it is, is no step")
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

    /// Stopped after the first of three playlists: the other two are still wanted and stay on the drive.
    func testStoppingWhilePlaylistsAreWrittenKeepsTheOthers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepStop-\(UUID().uuidString)", isDirectory: true)
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("song.flac")
        try Data(repeating: 7, count: 2_000).write(to: file)
        let song = Track(filePath: file.path, fileSize: 2_000, format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true,
                         title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1)
        var profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let lists = ["A", "B", "C"].map { PortablePlaylistExportSpec(name: $0, trackIDs: [song.id]) }
        func sync(stopAfterFirstList: Bool) async throws {
            let plan = engine.planSync(profile: profile, tracks: [song], playlists: lists, destinationURL: drive)
            let task = Task {
                try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive) { _, _, text in
                    if stopAfterFirstList, text.hasSuffix(": A") { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            _ = try? await task.value
        }
        func onDrive() -> [String] { ["A", "B", "C"].filter { FileManager.default.fileExists(atPath: drive.appendingPathComponent("Playlists/\($0).m3u8").path) } }

        try await sync(stopAfterFirstList: false)
        XCTAssertEqual(onDrive(), ["A", "B", "C"])
        try await sync(stopAfterFirstList: true)
        XCTAssertEqual(onDrive(), ["A", "B", "C"])
        // They are still known as the app's own, so the next sync writes no "B (2)".
        XCTAssertEqual(engine.readManifest(at: drive)?.playlistPaths.sorted(), ["Playlists/A.m3u8", "Playlists/B.m3u8", "Playlists/C.m3u8"])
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

    func testP0_PlaylistExportNeverOverwritesOrPrunesUserPlaylist() async throws {
        let srcDir = try makeTempDir("p0pl_src")
        let dstDir = try makeTempDir("p0pl_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("dawn.wav")
        try writeSineWAV(to: wav)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        let track = Track(id: UUID(), filePath: wav.path, fileSize: size, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true, title: "Dawn", artists: ["Miles"], album: "Sessions", albumArtists: ["Miles"], trackNumber: 1)

        // Pre-existing user playlist on the drive MUST NEVER be overwritten or pruned
        let userPLDir = dstDir.appendingPathComponent("Playlists", isDirectory: true)
        try FileManager.default.createDirectory(at: userPLDir, withIntermediateDirectories: true)
        let userPLURL = userPLDir.appendingPathComponent("Favorites.m3u8")
        let userSentinel = "#EXTM3U\n../MyOwnMusic/custom.flac\n"
        try Data(userSentinel.utf8).write(to: userPLURL)

        var profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let plSpec = [PortablePlaylistExportSpec(name: "Favorites", trackIDs: [track.id])]

        // Sync 1: disambiguates to Favorites (2).m3u8 and preserves user's Favorites.m3u8
        let plan1 = engine.planSync(profile: profile, tracks: [track], playlists: plSpec, destinationURL: dstDir)
        let rep1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(try String(contentsOf: userPLURL, encoding: .utf8), userSentinel, "User's Favorites.m3u8 must remain untouched.")
        let disambigURL = userPLDir.appendingPathComponent("Favorites (2).m3u8")
        XCTAssertTrue(FileManager.default.fileExists(atPath: disambigURL.path))
        XCTAssertFalse(rep1.warnings.isEmpty)

        // Sync 2 with same playlist: reuses Favorites (2).m3u8 instead of creating (3)
        let plan2 = engine.planSync(profile: profile, tracks: [track], playlists: plSpec, destinationURL: dstDir)
        _ = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: userPLDir.appendingPathComponent("Favorites (3).m3u8").path))

        // Sync 3 unselecting Favorites: removes ONLY SonoKeep's Favorites (2).m3u8, user's Favorites.m3u8 stays intact
        let plan3 = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: dstDir)
        _ = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(try String(contentsOf: userPLURL, encoding: .utf8), userSentinel, "User's Favorites.m3u8 must NEVER be pruned.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: disambigURL.path))
    }

    func testP1_2_CancelPropagatesToDetachedSyncWorkerAndPersistsManifest() async throws {
        let srcDir = try makeTempDir("cancel_src")
        let dstDir = try makeTempDir("cancel_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("track.wav")
        try writeSineWAV(to: wav)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        var tracks: [Track] = []
        for idx in 1...12 {
            tracks.append(Track(id: UUID(), filePath: wav.path, fileSize: size, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true, title: "Song \(idx)", artists: ["Artist"], album: "CancelTest", albumArtists: ["Artist"], trackNumber: idx))
        }

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [], destinationURL: dstDir)

        let task = Task {
            try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        }
        task.cancel()
        let report = try await task.value
        XCTAssertTrue(report.warnings.contains(where: { $0.localizedCaseInsensitiveContains("cancelled") }), "Cancelled sync should propagate cancellation into detached worker.")
        XCTAssertNotNil(engine.readManifest(at: dstDir), "Manifest must still be persisted in defer after cancellation.")
        XCTAssertTrue(report.wasCancelled)
    }

    func testCUETracksAreExportedAsSeparateFilesOfTheRightLength() async throws {
        let srcDir = try makeTempDir("cue_src")
        let dstDir = try makeTempDir("cue_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }
        let albumURL = srcDir.appendingPathComponent("album.wav")
        try writeSineWAV(to: albumURL, durationSeconds: 3.0)

        func cueTrack(_ number: Int, start: Double, end: Double?) -> Track {
            Track(
                filePath: albumURL.path,
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: (end ?? 3.0) - start,
                isLossless: true,
                cueSheetPath: srcDir.appendingPathComponent("album.cue").path,
                cueTrackNumber: number,
                cueStartSeconds: start,
                cueEndSeconds: end,
                title: "Part \(number)",
                artists: ["Artist"],
                album: "One File Album",
                albumArtists: ["Artist"],
                trackNumber: number
            )
        }
        let tracks = [cueTrack(1, start: 0, end: 1.0), cueTrack(2, start: 1.0, end: nil)]

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [], destinationURL: dstDir)
        XCTAssertEqual(plan.transcodeCount, 2, "Copying the album file would give every track the whole album")
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report.transcodedCount, 2)
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertFalse(report.wasCancelled)

        for (track, seconds) in zip(tracks, [1.0, 2.0]) {
            let path = try XCTUnwrap(plan.trackRelativePathsByID[track.id])
            let file = try AVAudioFile(forReading: dstDir.appendingPathComponent(path))
            XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, seconds, accuracy: 0.05, track.title)
        }

        let again = engine.planSync(profile: profile, tracks: tracks, playlists: [], destinationURL: dstDir)
        XCTAssertEqual(again.skipCount, 2, "Unchanged CUE tracks must not be converted on every sync")
    }

    func testDiscsOfASetStayInOrder() {
        let profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: URL(fileURLWithPath: "/tmp/iPod"))
        var used = Set<String>()
        var names: [String] = []
        for (disc, track) in [(2, 1), (1, 2), (1, 1), (2, 2)] {
            let song = Track(
                filePath: "/src/\(disc)-\(track).flac", format: .flac, title: "Song", artists: ["Artist"],
                album: "Set", albumArtists: ["Artist"], trackNumber: track, discNumber: disc, discTotal: 2
            )
            let path = PortableFolderSyncEngine.buildRelativePath(for: song, profile: profile, usedLowerPaths: &used).relativePath
            names.append((path as NSString).lastPathComponent)
        }
        XCTAssertEqual(names.sorted().map { String($0.prefix(4)) }, ["1-01", "1-02", "2-01", "2-02"])
    }

    func testEditsKeptInTheLibraryReachThePlayer() async throws {
        let srcDir = try makeTempDir("edit_src")
        let dstDir = try makeTempDir("edit_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }
        let source = srcDir.appendingPathComponent("song.wav")
        try writeSineWAV(to: source)
        let original = try Data(contentsOf: source)
        var song = Track(
            filePath: source.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5,
            isLossless: true, title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let first = engine.planSync(profile: profile, tracks: [song], playlists: [], destinationURL: dstDir)
        _ = try await engine.executeSync(plan: first, profile: profile, destinationURL: dstDir)

        // The genre is changed with "Read-only" on, so only the library knows it.
        song.genres = ["Jazz"]
        song.userEditedFields = [TrackMetadataField.genre.rawValue]
        song.tagsUpdatedAt = Date()
        let second = engine.planSync(profile: profile, tracks: [song], playlists: [], destinationURL: dstDir)
        XCTAssertEqual(second.copyCount, 1, "The song on the player still has the old genre")
        _ = try await engine.executeSync(plan: second, profile: profile, destinationURL: dstDir)

        let path = try XCTUnwrap(second.trackRelativePathsByID[song.id])
        let copy = try MetadataIO.readTrack(at: dstDir.appendingPathComponent(path)).track
        XCTAssertEqual(copy.genres, ["Jazz"])
        XCTAssertEqual(try Data(contentsOf: source), original, "The original must stay as it is")
        let third = engine.planSync(profile: profile, tracks: [song], playlists: [], destinationURL: dstDir)
        XCTAssertEqual(third.skipCount, 1)
    }

    func testTracksThatDidNotReachTheDeviceAreCountedAsFailed() async throws {
        let srcDir = try makeTempDir("failed_src")
        let dstDir = try makeTempDir("failed_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }
        let wav = srcDir.appendingPathComponent("here.wav")
        try writeSineWAV(to: wav)
        let present = Track(filePath: wav.path, format: .wav, durationSeconds: 0.5, isLossless: true, title: "Here", artists: ["Artist"], album: "Album", trackNumber: 1)
        let missing = Track(filePath: srcDir.appendingPathComponent("gone.wav").path, format: .wav, durationSeconds: 0.5, isLossless: true, title: "Gone", artists: ["Artist"], album: "Album", trackNumber: 2)

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [present, missing], playlists: [], destinationURL: dstDir)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report.copiedCount, 1)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertFalse(report.wasCancelled)
    }

    func testP1_3_FailedTranscodeDoesNotWriteCorruptM4AOrListInPlaylist() async throws {
        let srcDir = try makeTempDir("failtx_src")
        let dstDir = try makeTempDir("failtx_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        // Write corrupt non-audio bytes claiming to be a FLAC file so native transcode fails
        let corruptURL = srcDir.appendingPathComponent("corrupt.flac")
        try Data("NOT_A_REAL_FLAC_STREAM_CORRUPT_DATA".utf8).write(to: corruptURL)
        let badTrack = Track(id: UUID(), filePath: corruptURL.path, fileSize: 35, format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 2.0, isLossless: true, title: "Corrupt", artists: ["Tester"], album: "BadAlbum", albumArtists: ["Tester"], trackNumber: 1)

        let profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: dstDir)
        let engine = PortableFolderSyncEngine()
        let plSpec = [PortablePlaylistExportSpec(name: "Drive", trackIDs: [badTrack.id])]
        let plan = engine.planSync(profile: profile, tracks: [badTrack], playlists: plSpec, destinationURL: dstDir)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)

        XCTAssertEqual(report.transcodedCount, 0)
        XCTAssertEqual(report.copiedCount, 0)
        XCTAssertFalse(report.warnings.isEmpty)
        let expectedM4A = dstDir.appendingPathComponent(plan.trackRelativePathsByID[badTrack.id]!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedM4A.path), "Failed transcode must NOT write raw corrupt bytes to a .m4a path.")
        let manifest = engine.readManifest(at: dstDir)
        XCTAssertNil(manifest?.entries[badTrack.id.uuidString], "Failed track must NOT be recorded in manifest.")
        let plText = try String(contentsOf: dstDir.appendingPathComponent("Drive.m3u8"), encoding: .utf8)
        XCTAssertFalse(plText.contains("Corrupt"), "Exported playlist must NOT reference a track that failed to sync.")
    }

    func testP2_DisambiguatedPathSkippedOnNextSyncAndOrphanPrunesCoverAndEmptyDir() async throws {
        let srcDir = try makeTempDir("p2_src")
        let dstDir = try makeTempDir("p2_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("solo.wav")
        try writeSineWAV(to: wav)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        let track = Track(id: UUID(), filePath: wav.path, fileSize: size, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.5, isLossless: true, title: "Solo", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)

        // Pre-existing user file forces disambiguation to "01 Solo (2).wav"
        let albumDir = dstDir.appendingPathComponent("Music/Art/Alb", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        let foreignFile = albumDir.appendingPathComponent("01 Solo.wav")
        try Data("FOREIGN".utf8).write(to: foreignFile)

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
        profile.transcodeRule = .keepOriginal
        profile.pruneRemovedSonoKeepFiles = true
        let engine = PortableFolderSyncEngine()

        let plan1 = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: dstDir)
        _ = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: albumDir.appendingPathComponent("01 Solo (2).wav").path))

        // Next sync MUST skip the disambiguated file rather than rewriting it
        let plan2 = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: dstDir)
        XCTAssertEqual(plan2.skipCount, 1)
        XCTAssertEqual(plan2.copyCount, 0)

        // Now test cover.jpg pruning:
        // (a) A USER-OWNED cover.jpg (NOT written by SonoKeep / NOT in manifest) MUST NEVER be deleted!
        try FileManager.default.removeItem(at: foreignFile)
        let userCoverURL = albumDir.appendingPathComponent("cover.jpg")
        try Data("USER_OWNED_COVER_JPG".utf8).write(to: userCoverURL)
        let plan3 = engine.planSync(profile: profile, tracks: [], playlists: [], destinationURL: dstDir)
        let rep3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(rep3.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userCoverURL.path), "P1-2: User's own cover.jpg must NEVER be deleted by orphan pruning.")
    }

    func testP2_2_FailedTranscodeOnRenamePreservesPreviousWorkingFileAndP2_3_CaseRenamePlaylistSurvives() async throws {
        let srcDir = try makeTempDir("p22_src")
        let dstDir = try makeTempDir("p22_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: dstDir)
        }

        let wav = srcDir.appendingPathComponent("good.wav")
        try writeSineWAV(to: wav, sampleRate: 96_000, durationSeconds: 0.4)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0
        var track = Track(id: UUID(), filePath: wav.path, fileSize: size, format: .wav, sampleRate: 96_000, bitDepth: 24, durationSeconds: 0.4, isLossless: true, title: "Original", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)

        let profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: dstDir)
        let engine = PortableFolderSyncEngine()

        // Initial valid transcode + playlist "mix"
        let plan1 = engine.planSync(
            profile: profile,
            tracks: [track],
            playlists: [PortablePlaylistExportSpec(name: "mix", trackIDs: [track.id])],
            destinationURL: dstDir
        )
        let rep1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(rep1.transcodedCount, 1)
        let oldSyncedURL = dstDir.appendingPathComponent(plan1.trackRelativePathsByID[track.id]!)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSyncedURL.path))

        // Corrupt the source file and rename track title -> transcode MUST fail AND old working file on drive must survive!
        // Also rename playlist by case only ("mix" -> "Mix") -> playlist file must NOT be deleted on case-insensitive APFS!
        try Data("CORRUPT_NOT_AUDIO".utf8).write(to: wav)
        track.title = "Renamed"
        let plan2 = engine.planSync(
            profile: profile,
            tracks: [track],
            playlists: [PortablePlaylistExportSpec(name: "Mix", trackIDs: [track.id])],
            destinationURL: dstDir
        )
        let rep2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(rep2.transcodedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSyncedURL.path), "P2-2: Previous working file on drive must survive when renamed transcode fails.")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("Mix.m3u8").path)
            || FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("mix.m3u8").path),
            "P2-3: Case-only playlist rename must not delete the playlist file on case-insensitive volumes."
        )
    }

    func testMaliciousManifestPathTraversalNeverDeletesOutsideDestination() async throws {
        let parentDir = try makeTempDir("traversal")
        defer { try? FileManager.default.removeItem(at: parentDir) }
        let dstDir = parentDir.appendingPathComponent("DAP", isDirectory: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let outsideSecret = parentDir.appendingPathComponent("do-not-delete.flac")
        try Data("PRECIOUS".utf8).write(to: outsideSecret)

        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("../do-not-delete.flac", inside: dstDir))
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("/etc/passwd", inside: dstDir))
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("Artist/../../do-not-delete.flac", inside: dstDir))
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("Artist/./do-not-delete.flac", inside: dstDir))
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("Artist/bad\0name.flac", inside: dstDir))
        XCTAssertTrue(PortableFolderSyncEngine.isSafeRelativePath("Artist/Album/01 Track.flac", inside: dstDir))
        XCTAssertTrue(PortableFolderSyncEngine.isSafeRelativePath("~Nois/Album/01 Back\\slash.flac", inside: dstDir))

        // Plant a tampered manifest on the portable drive attempting to delete ../do-not-delete.flac
        let evilTrackID = UUID()
        let tampered = PortableSyncManifest(
            profileID: UUID(),
            deviceKind: .portablePlayer,
            entries: [
                evilTrackID.uuidString: SyncedTrackRecord(
                    trackID: evilTrackID,
                    relativePath: "../do-not-delete.flac",
                    sourceFileSize: 8,
                    sourceModifiedEpoch: 0,
                    transcodeRuleKey: "keep_original",
                    artworkHash: nil,
                    syncedByteSize: 8
                )
            ],
            playlistPaths: ["../do-not-delete.flac"],
            coverPaths: ["../do-not-delete.flac"]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let tamperedData = try encoder.encode(tampered)
        try tamperedData.write(to: dstDir.appendingPathComponent(PortableSyncManifest.filename))

        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, destinationURL: dstDir)
        profile.pruneRemovedSonoKeepFiles = true
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [], playlists: [], destinationURL: dstDir)
        XCTAssertEqual(plan.removeCount, 0, "Tampered traversal paths must be filtered out of the manifest")
        _ = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideSecret.path), "Path traversal in manifest must never delete files outside destination")
    }

    func testRelativePathCheckRejectsSymlinksOutsideDestination() throws {
        let fm = FileManager.default
        let parentDir = try makeTempDir("symlink-check")
        defer { try? fm.removeItem(at: parentDir) }
        let dstDir = parentDir.appendingPathComponent("DAP", isDirectory: true)
        let outsideDir = parentDir.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        // Live symlink directory pointing outside destination
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("LinkedArtist").path,
            withDestinationPath: outsideDir.path
        )
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("LinkedArtist/Album/01.flac", inside: dstDir))

        // Dangling symlink pointing outside destination
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("BrokenLink").path,
            withDestinationPath: outsideDir.appendingPathComponent("NonExistent").path
        )
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("BrokenLink/01.flac", inside: dstDir))

        // Relative symlink pointing outside destination
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("RelLink").path,
            withDestinationPath: "../Outside"
        )
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("RelLink/01.flac", inside: dstDir))

        // Symlink loop
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("LoopA").path,
            withDestinationPath: "LoopB"
        )
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("LoopB").path,
            withDestinationPath: "LoopA"
        )
        XCTAssertFalse(PortableFolderSyncEngine.isSafeRelativePath("LoopA/01.flac", inside: dstDir))

        // Regular relative path inside destination still passes
        XCTAssertTrue(PortableFolderSyncEngine.isSafeRelativePath("RealArtist/Album/01.flac", inside: dstDir))
    }

    func testInvalidPlaylistDirectoryFallsBackToDriveRoot() async throws {
        let fm = FileManager.default
        let parentDir = try makeTempDir("playlist-dir")
        defer { try? fm.removeItem(at: parentDir) }
        let srcDir = parentDir.appendingPathComponent("Src", isDirectory: true)
        let dstDir = parentDir.appendingPathComponent("DAP", isDirectory: true)
        let outsideDir = parentDir.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("LinkedPL").path,
            withDestinationPath: outsideDir.path
        )

        XCTAssertTrue(PortableFolderSyncEngine.resolvedPlaylistDirectory("../Outside", inside: dstDir).fellBack)
        XCTAssertTrue(PortableFolderSyncEngine.resolvedPlaylistDirectory("/etc", inside: dstDir).fellBack)
        XCTAssertTrue(PortableFolderSyncEngine.resolvedPlaylistDirectory("LinkedPL", inside: dstDir).fellBack)

        let normal = PortableFolderSyncEngine.resolvedPlaylistDirectory("Playlists/", inside: dstDir)
        XCTAssertFalse(normal.fellBack)
        XCTAssertEqual(normal.relativeDirectory, "Playlists")

        let rootChoice = PortableFolderSyncEngine.resolvedPlaylistDirectory("", inside: dstDir)
        XCTAssertFalse(rootChoice.fellBack)
        XCTAssertEqual(rootChoice.relativeDirectory, "")

        let wavURL = srcDir.appendingPathComponent("song.wav")
        try writeSineWAV(to: wavURL)
        let track = Track(
            filePath: wavURL.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Song",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, destinationURL: dstDir)
        profile.playlistDirectory = "../Outside"

        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(
            profile: profile,
            tracks: [track],
            playlists: [PortablePlaylistExportSpec(name: "RoadTrip", trackIDs: [track.id])],
            destinationURL: dstDir
        )
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: dstDir)
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertFalse(fm.fileExists(atPath: outsideDir.appendingPathComponent("RoadTrip.m3u8").path))
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("RoadTrip.m3u8").path))
    }

    func testSanitizePathComponentGuardsDotSegmentsForBothModes() {
        for fat32Safe in [true, false] {
            XCTAssertEqual(PortableFolderSyncEngine.sanitizePathComponent(".", fat32Safe: fat32Safe), "Unknown")
            XCTAssertEqual(PortableFolderSyncEngine.sanitizePathComponent("..", fat32Safe: fat32Safe), "Unknown")
            XCTAssertEqual(PortableFolderSyncEngine.sanitizePathComponent("  ..  ", fat32Safe: fat32Safe), "Unknown")
            XCTAssertEqual(PortableFolderSyncEngine.sanitizePathComponent("", fat32Safe: fat32Safe), "Unknown")
        }
        // UTF-8 byte truncation that leaves only dots/spaces still produces a valid component name.
        let longLeadingDots = String(repeating: ".", count: 80) + String(repeating: "音", count: 80)
        let truncated = PortableFolderSyncEngine.sanitizePathComponent(longLeadingDots, fat32Safe: false, maxLength: 200)
        XCTAssertFalse(truncated.isEmpty)
        XCTAssertNotEqual(truncated, ".")
        XCTAssertNotEqual(truncated, "..")
    }

    func testSweepStaleTempFilesRemovesTempPrefixesAndTwinsOnly() throws {
        let fm = FileManager.default
        let parentDir = try makeTempDir("sweep-temp")
        defer { try? fm.removeItem(at: parentDir) }
        let dstDir = parentDir.appendingPathComponent("DAP", isDirectory: true)
        let subDir = dstDir.appendingPathComponent("Music", isDirectory: true)
        let outsideDir = parentDir.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let shouldRemove = [
            dstDir.appendingPathComponent(".sksync.tmp.1"),
            dstDir.appendingPathComponent("._.sksync.tmp.1"),
            dstDir.appendingPathComponent(".skmanifest.tmp.2"),
            dstDir.appendingPathComponent("._.skmanifest.tmp.2"),
            subDir.appendingPathComponent(".skpl.tmp.3"),
            subDir.appendingPathComponent("._.skpl.tmp.3")
        ]
        for file in shouldRemove {
            try Data("tmp".utf8).write(to: file)
        }

        let keepAudio = subDir.appendingPathComponent("01 Track.flac")
        let keepTwin = subDir.appendingPathComponent("._01 Track.flac")
        let outsideVictim = outsideDir.appendingPathComponent(".sksync.tmp.victim")
        try Data("audio".utf8).write(to: keepAudio)
        try Data("twin".utf8).write(to: keepTwin)
        try Data("keep".utf8).write(to: outsideVictim)

        let symlinkTempFile = dstDir.appendingPathComponent(".sksync.tmp.link")
        try fm.createSymbolicLink(atPath: symlinkTempFile.path, withDestinationPath: outsideVictim.path)

        let symlinkOutsideDir = dstDir.appendingPathComponent("LinkedDir")
        try fm.createSymbolicLink(atPath: symlinkOutsideDir.path, withDestinationPath: outsideDir.path)

        let engine = PortableFolderSyncEngine()
        let removed = engine.sweepStaleTempFiles(in: dstDir)
        XCTAssertEqual(removed, shouldRemove.count)

        for file in shouldRemove {
            XCTAssertFalse(fm.fileExists(atPath: file.path), "Expected removal of \(file.lastPathComponent)")
        }
        XCTAssertTrue(fm.fileExists(atPath: keepAudio.path))
        XCTAssertTrue(fm.fileExists(atPath: keepTwin.path))
        XCTAssertTrue(fm.fileExists(atPath: outsideVictim.path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: symlinkTempFile.path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: symlinkOutsideDir.path))
    }

    func testALinkedArtistFolderIsLeftOutAtEverySyncAndNothingIsDoubled() async throws {
        let fm = FileManager.default
        let folder = try makeTempDir("drive-links")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("DAP", isDirectory: true)
        let outside = folder.appendingPathComponent("Outside", isDirectory: true)
        let kindOfBlue = outside.appendingPathComponent("Kind of Blue", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        try fm.createDirectory(at: kindOfBlue, withIntermediateDirectories: true)

        let existing = kindOfBlue.appendingPathComponent("01 - So What.wav")
        try Data("EXISTING".utf8).write(to: existing)
        try fm.createSymbolicLink(
            atPath: drive.appendingPathComponent("Miles Davis").path,
            withDestinationPath: outside.path
        )

        let srcMiles = folder.appendingPathComponent("So What.wav")
        let srcBill = folder.appendingPathComponent("Waltz for Debby.wav")
        try writeSineWAV(to: srcMiles, durationSeconds: 0.1)
        try writeSineWAV(to: srcBill, durationSeconds: 0.1)

        let miles = Track(
            filePath: srcMiles.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.1, isLossless: true,
            title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], trackNumber: 1
        )
        let bill = Track(
            filePath: srcBill.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.1, isLossless: true,
            title: "Waltz for Debby", artists: ["Bill Evans"], album: "Village Vanguard", albumArtists: ["Bill Evans"], trackNumber: 1
        )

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
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: kindOfBlue.path), ["01 - So What.wav"])
        XCTAssertEqual(try Data(contentsOf: existing), Data("EXISTING".utf8))
        let copied = drive.appendingPathComponent("Bill Evans/Village Vanguard/01 - Waltz for Debby.wav")
        XCTAssertTrue(fm.fileExists(atPath: copied.path))
    }

    func testSongsBehindALinkDoNotCountAsSpaceNeeded() throws {
        let fm = FileManager.default
        let folder = try makeTempDir("symlink-space-estimate")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("DAP", isDirectory: true)
        let outside = folder.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)

        try fm.createSymbolicLink(
            atPath: drive.appendingPathComponent("Miles Davis").path,
            withDestinationPath: outside.path
        )

        let srcMiles = folder.appendingPathComponent("So What.wav")
        try writeSineWAV(to: srcMiles, durationSeconds: 0.1)
        let miles = Track(
            filePath: srcMiles.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.1, isLossless: true,
            title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], trackNumber: 1
        )

        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, destinationURL: drive)
        profile.folderTemplate = "{albumartist}/{album}/{track:02} - {title}"
        let plan = PortableFolderSyncEngine().planSync(profile: profile, tracks: [miles], playlists: [], destinationURL: drive)
        XCTAssertEqual(plan.estimatedBytesToWrite, 0)
        XCTAssertEqual(plan.items.count, 1, "The song has to stay in the plan, or nobody is told that it was left out")
        XCTAssertEqual(plan.items[0].estimatedBytes, 0)
    }

    func testASongByAnArtistWithATildeIsCopiedToACarDriveOnce() async throws {
        let fm = FileManager.default
        let folder = try makeTempDir("drive-tilde-artist")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)

        let file = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let bytes = Data("sound of One".utf8)
        try bytes.write(to: file)
        let track = Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["~Nois"], album: "Album", albumArtists: ["~Nois"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal

        let engine = PortableFolderSyncEngine()
        let first = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(first.copiedCount, 1, "\(first.warnings)")
        XCTAssertEqual(first.failedCount, 0, "\(first.warnings)")
        let second = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(second.skippedCount, 1, "\(second.warnings)")
        XCTAssertEqual(second.failedCount, 0, "\(second.warnings)")
        let wavs = try fm.subpathsOfDirectory(atPath: drive.path).filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(wavs.count, 1)
    }

    func testAPlaylistWithATildeIsWrittenOnce() async throws {
        let fm = FileManager.default
        let folder = try makeTempDir("drive-tilde-playlist")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)

        let file = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let bytes = Data("sound of One".utf8)
        try bytes.write(to: file)
        let track = Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        let list = PortablePlaylistExportSpec(name: "~ Favourites", trackIDs: [track.id])

        let engine = PortableFolderSyncEngine()
        let first = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [list], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(first.copiedCount, 1, "\(first.warnings)")
        XCTAssertEqual(first.failedCount, 0, "\(first.warnings)")
        let second = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [list], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(second.skippedCount, 1, "\(second.warnings)")
        XCTAssertEqual(second.failedCount, 0, "\(second.warnings)")
        let playlists = try fm.subpathsOfDirectory(atPath: drive.path).filter { $0.hasSuffix(".m3u8") }
        XCTAssertEqual(playlists.count, 1)
    }

    func testASongWithABackslashIsCopiedOnce() async throws {
        let fm = FileManager.default
        let folder = try makeTempDir("drive-backslash-song")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)

        let file = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let bytes = Data("sound of Back\\slash".utf8)
        try bytes.write(to: file)
        let track = Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: "Back\\slash", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.fat32SafeFilenames = false
        profile.artworkPolicy.writeFolderCoverJPG = false

        let engine = PortableFolderSyncEngine()
        let first = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(first.copiedCount, 1, "\(first.warnings)")
        XCTAssertEqual(first.failedCount, 0, "\(first.warnings)")
        let second = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive),
            profile: profile, destinationURL: drive
        )
        XCTAssertEqual(second.skippedCount, 1, "\(second.warnings)")
        XCTAssertEqual(second.failedCount, 0, "\(second.warnings)")
        let wavs = try fm.subpathsOfDirectory(atPath: drive.path).filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(wavs.count, 1)
    }

    func testAPlaylistKeepsSongsInAFolderThatBecameALink() async throws {
        let fm = FileManager.default
        let folder = try makeTempDir("drive-linked-playlist")
        defer { try? fm.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)

        let file = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let bytes = Data("sound of One".utf8)
        try bytes.write(to: file)
        let track = Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let list = PortablePlaylistExportSpec(name: "Mix", trackIDs: [track.id])
        let engine = PortableFolderSyncEngine()

        _ = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [list], destinationURL: drive),
            profile: profile, destinationURL: drive
        )

        let artist = drive.appendingPathComponent("Music/Artist", isDirectory: true)
        let elsewhere = folder.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.moveItem(at: artist, to: elsewhere)
        try fm.createSymbolicLink(atPath: artist.path, withDestinationPath: elsewhere.path)

        _ = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [list], destinationURL: drive),
            profile: profile, destinationURL: drive
        )

        let text = try String(contentsOf: drive.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
        XCTAssertTrue(text.contains("../Music/Artist/Album/01 One.wav"), text)

        // Even if the source file changes so sync attempts to rewrite it, the linked folder is skipped without writing outside
        // and the playlist keeps referencing the existing file.
        try Data("sound of One updated".utf8).write(to: file)
        let updatedPlan = engine.planSync(profile: profile, tracks: [track], playlists: [list], destinationURL: drive)
        XCTAssertEqual(updatedPlan.estimatedBytesToWrite, 0)
        let updatedReport = try await engine.executeSync(plan: updatedPlan, profile: profile, destinationURL: drive)
        XCTAssertEqual(updatedReport.failedCount, 1)
        XCTAssertEqual(
            try Data(contentsOf: elsewhere.appendingPathComponent("Album/01 One.wav")),
            bytes,
            "Must never overwrite a file through a linked folder"
        )
        let textAfterUpdate = try String(contentsOf: drive.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
        XCTAssertTrue(textAfterUpdate.contains("../Music/Artist/Album/01 One.wav"), textAfterUpdate)
    }

    func testPathContainmentCacheMatchesDirectChecks() throws {
        let fm = FileManager.default
        let parentDir = try makeTempDir("path-cache")
        defer { try? fm.removeItem(at: parentDir) }
        let dstDir = parentDir.appendingPathComponent("DAP", isDirectory: true)
        let outsideDir = parentDir.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: dstDir.appendingPathComponent("ArtistA/Album1", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("LinkedArtist").path,
            withDestinationPath: outsideDir.path
        )
        let outsideFile = outsideDir.appendingPathComponent("outside.flac")
        try Data("x".utf8).write(to: outsideFile)
        try fm.createSymbolicLink(
            atPath: dstDir.appendingPathComponent("ArtistA/Album1/linked-leaf.flac").path,
            withDestinationPath: outsideFile.path
        )

        var cache = PortableFolderSyncEngine.PathContainmentCache(destinationURL: dstDir)
        XCTAssertTrue(cache.isSafeRelativePath("ArtistA/Album1/01.flac", checkLeafSymlink: false))
        XCTAssertTrue(cache.isSafeRelativePath("ArtistA/Album1/02.flac", checkLeafSymlink: true))
        XCTAssertTrue(cache.isSafeRelativePath("~Nois/Album/01 Back\\slash.flac", checkLeafSymlink: true))
        XCTAssertTrue(cache.isSafeRelativePath("~ Favourites.m3u8", checkLeafSymlink: true))
        XCTAssertFalse(cache.isSafeRelativePath("LinkedArtist/Album1/01.flac", checkLeafSymlink: false))
        XCTAssertFalse(cache.isSafeRelativePath("LinkedArtist/Album1/02.flac", checkLeafSymlink: true))
        XCTAssertFalse(cache.isSafeRelativePath("ArtistA/Album1/linked-leaf.flac", checkLeafSymlink: true))
        XCTAssertFalse(cache.isSafeRelativePath("../Outside/outside.flac", checkLeafSymlink: false))
        XCTAssertFalse(cache.isSafeRelativePath("/etc/hosts", checkLeafSymlink: false))
        XCTAssertTrue(PortableFolderSyncEngine.isSyntacticallySafeRelativePath("LinkedArtist/Album1/01.flac"))
        XCTAssertFalse(PortableFolderSyncEngine.isSyntacticallySafeRelativePath("../Outside/outside.flac"))
    }

    func testTagEditDuringDriveSyncReachesTranscodedM4A() async throws {
        let folder = try makeTempDir("edit_during_sync")
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let source = folder.appendingPathComponent("song.wav")
        try writeSineWAV(to: source)
        var track = Track(
            filePath: source.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Song",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"],
            genres: ["Rock"],
            trackNumber: 1
        )
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = .transcodeLosslessToAAC(bitrateKbps: 256)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()

        // Plan captures the song before the tag edit lands on disk.
        let running = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)

        track.genres = ["Jazz"]
        track.userEditedFields = [TrackMetadataField.genre.rawValue]
        try MetadataIO.writeUserEdits(of: track, intoCopyAt: source)
        track.userEditedFields = []
        track.tagsUpdatedAt = Date()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: source.path)

        let first = try await engine.executeSync(plan: running, profile: profile, destinationURL: drive)
        XCTAssertEqual(first.transcodedCount, 1, first.warnings.joined(separator: "\n"))

        let next = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        _ = try await engine.executeSync(plan: next, profile: profile, destinationURL: drive)
        let onDrive = drive.appendingPathComponent(try XCTUnwrap(next.trackRelativePathsByID[track.id]))
        let onDriveTrack = try MetadataIO.readTrack(at: onDrive).track
        XCTAssertEqual(onDriveTrack.genres, ["Jazz"])
        XCTAssertEqual(onDriveTrack.title, "Song")
        XCTAssertEqual(onDriveTrack.artists, ["Artist"])
        XCTAssertEqual(onDriveTrack.album, "Album")
    }

    func testTrackForTranscodeTagsMergesFilePreservesLibraryFallbackUserEditsAndCue() throws {
        let folder = try makeTempDir("transcode_tag_merge")
        defer { try? FileManager.default.removeItem(at: folder) }

        let untaggedWAV = folder.appendingPathComponent("untagged.wav")
        try writeSineWAV(to: untaggedWAV)
        let libraryTrack = Track(
            filePath: untaggedWAV.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Midnight Blue",
            artists: ["Miles Vance Quartet"],
            album: "Indigo Sessions",
            albumArtists: ["Miles Vance Quartet"],
            genres: ["Jazz"],
            trackNumber: 3,
            year: 2001
        )
        let untaggedResolved = PortableFolderSyncEngine.trackForTranscodeTags(from: libraryTrack, sourceURL: untaggedWAV)
        XCTAssertEqual(untaggedResolved.title, "Midnight Blue")
        XCTAssertEqual(untaggedResolved.artists, ["Miles Vance Quartet"])
        XCTAssertEqual(untaggedResolved.album, "Indigo Sessions")
        XCTAssertEqual(untaggedResolved.genres, ["Jazz"])
        XCTAssertEqual(untaggedResolved.year, 2001)

        var diskSeed = Track(
            filePath: untaggedWAV.path,
            format: .wav,
            title: "Updated Disk Title",
            artists: ["Updated Artist"],
            genres: ["Disk Genre"],
            year: 2024
        )
        diskSeed.userEditedFields = [
            TrackMetadataField.title.rawValue,
            TrackMetadataField.artist.rawValue,
            TrackMetadataField.genre.rawValue,
            TrackMetadataField.year.rawValue
        ]
        try MetadataIO.writeUserEdits(of: diskSeed, intoCopyAt: untaggedWAV)

        var editedLibrary = libraryTrack
        editedLibrary.genres = ["Library Override Genre"]
        editedLibrary.userEditedFields = [TrackMetadataField.genre.rawValue]
        let merged = PortableFolderSyncEngine.trackForTranscodeTags(from: editedLibrary, sourceURL: untaggedWAV)
        XCTAssertEqual(merged.title, "Updated Disk Title")
        XCTAssertEqual(merged.artists, ["Updated Artist"])
        XCTAssertEqual(merged.album, "Indigo Sessions")
        XCTAssertEqual(merged.year, 2024)
        XCTAssertEqual(merged.genres, ["Library Override Genre"])

        var cueTrack = libraryTrack
        cueTrack.cueSheetPath = folder.appendingPathComponent("album.cue").path
        cueTrack.cueTrackNumber = 2
        cueTrack.cueStartSeconds = 0.0
        cueTrack.cueEndSeconds = 0.2
        let cueResolved = PortableFolderSyncEngine.trackForTranscodeTags(from: cueTrack, sourceURL: untaggedWAV)
        XCTAssertEqual(cueResolved.title, "Midnight Blue")
        XCTAssertEqual(cueResolved.artists, ["Miles Vance Quartet"])
        XCTAssertEqual(cueResolved.genres, ["Jazz"])
        XCTAssertEqual(cueResolved.year, 2001)
    }
}
