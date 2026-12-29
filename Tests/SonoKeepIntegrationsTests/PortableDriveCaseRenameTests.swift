import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Verifies portable drive sync on case-sensitive volumes (such as Linux/DAP cards or Case-sensitive APFS).
/// On a standard case-insensitive macOS disk, mounts a temporary Case-sensitive APFS disk image with `hdiutil`
/// so every case-only rename, pruning, and unmanaged-file safety assertion runs for real.
final class PortableDriveCaseRenameTests: XCTestCase {
    private static let minimalValidPNGBytes: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
        0x0C, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xDF, 0xE0, 0x00,
        0x00, 0x04, 0x41, 0x01, 0xC0, 0x0C, 0xD1, 0xED, 0x91, 0x00, 0x00, 0x00,
        0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
    ]

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_case_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func isVolumeCaseSensitive(at dir: URL) throws -> Bool {
        let lower = dir.appendingPathComponent(".sk_case_probe_a")
        let upper = dir.appendingPathComponent(".sk_case_probe_A")
        try Data("x".utf8).write(to: lower)
        defer { try? FileManager.default.removeItem(at: lower) }
        return !FileManager.default.fileExists(atPath: upper.path)
    }

    private func isVolumeNormalizationSensitive(at dir: URL) throws -> Bool {
        let nfd = dir.appendingPathComponent(".sk_norm_cafe\u{0301}")
        let nfc = dir.appendingPathComponent(".sk_norm_caf\u{00E9}")
        try Data("x".utf8).write(to: nfd)
        defer { try? FileManager.default.removeItem(at: nfd) }
        return !FileManager.default.fileExists(atPath: nfc.path)
    }

    private func regularRelativeFiles(under root: URL) throws -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for rel in try fm.subpathsOfDirectory(atPath: root.path) {
            if rel.hasPrefix(".") || rel.contains("/.") { continue }
            var isDir: ObjCBool = false
            let full = root.appendingPathComponent(rel)
            if fm.fileExists(atPath: full.path, isDirectory: &isDir), !isDir.boolValue {
                out.append(rel)
            }
        }
        return out.sorted()
    }

    /// Writes a minimal valid 16-bit stereo 44.1 kHz PCM WAV file (no AVFoundation needed).
    private func writeMinimalWAV(to url: URL, durationSeconds: Double = 0.25) throws {
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let frames = max(1, Int((Double(sampleRate) * durationSeconds).rounded()))
        let dataByteCount = UInt32(frames * Int(channels) * Int(bitsPerSample / 8))
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let riffSize = 36 + dataByteCount

        var data = Data(capacity: Int(44 + dataByteCount))
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE32(riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE32(dataByteCount)
        data.append(Data(count: Int(dataByteCount)))
        try data.write(to: url, options: .atomic)
    }

    #if os(macOS)
    private func runHdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
    #endif

    /// Executes `body` with a guaranteed case-sensitive destination folder.
    /// Uses the temp directory directly if already case-sensitive; otherwise mounts a temporary
    /// Case-sensitive APFS disk image on macOS via `hdiutil`.
    private func withCaseSensitiveDrive(_ label: String, _ body: (URL) async throws -> Void) async throws {
        let wrapper = try makeTempDir(label)
        defer { try? FileManager.default.removeItem(at: wrapper) }

        if try isVolumeCaseSensitive(at: wrapper) {
            let drive = wrapper.appendingPathComponent("drive", isDirectory: true)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            try await body(drive)
            return
        }

        #if os(macOS)
        let imagePath = wrapper.appendingPathComponent("case.dmg").path
        let mountDir = wrapper.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let mounted = runHdiutil([
            "create", "-quiet", "-size", "60m", "-fs", "Case-sensitive APFS", "-volname", "SKCASE", imagePath
        ]) && runHdiutil([
            "attach", "-quiet", "-nobrowse", "-mountpoint", mountDir.path, imagePath
        ])
        try XCTSkipUnless(mounted, "Could not mount Case-sensitive APFS test disk image via hdiutil")
        defer { _ = runHdiutil(["detach", "-quiet", "-force", mountDir.path]) }
        try await body(mountDir)
        #else
        throw XCTSkip("Case-sensitive filesystem unavailable on this host")
        #endif
    }

    func testInodeEqualityHelpersDistinguishSameInodeFromDistinctFiles() throws {
        let dir = try makeTempDir("inode_helpers")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.wav")
        let fileB = dir.appendingPathComponent("b.wav")
        let linkA = dir.appendingPathComponent("a_hardlink.wav")
        let missing = dir.appendingPathComponent("missing.wav")

        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)
        try FileManager.default.linkItem(at: fileA, to: linkA)

        XCTAssertTrue(PortableFolderSyncEngine.isSameFileOnDisk(fileA, fileA))
        XCTAssertFalse(PortableFolderSyncEngine.isDifferentFileOnDisk(fileA, fileA))

        XCTAssertTrue(PortableFolderSyncEngine.isSameFileOnDisk(fileA, linkA), "Hard-linked paths share one inode")
        XCTAssertFalse(PortableFolderSyncEngine.isDifferentFileOnDisk(fileA, linkA), "Same-inode paths must never be treated as distinct files")

        XCTAssertFalse(PortableFolderSyncEngine.isSameFileOnDisk(fileA, fileB))
        XCTAssertTrue(PortableFolderSyncEngine.isDifferentFileOnDisk(fileA, fileB))

        XCTAssertFalse(PortableFolderSyncEngine.isSameFileOnDisk(fileA, missing))
        XCTAssertFalse(PortableFolderSyncEngine.isDifferentFileOnDisk(fileA, missing))
    }

    /// Fault #88: Network/FUSE mounts such as sshfs/macFUSE can synthesize different inode numbers for case variants
    /// of one underlying file. Deleting is only safe when the directory listing confirms both distinct names exist.
    func testIsDifferentFileOnDiskRequiresBothDirectoryEntriesForSyntheticInodes() {
        let lowerFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/Album/01 song.wav")
        let upperFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/Album/01 Song.wav")
        let syntheticIDs: (URL) -> (dev_t, ino_t)? = { url in
            switch url.path {
            case lowerFile.path: return (dev_t(42), ino_t(1001))
            case upperFile.path: return (dev_t(42), ino_t(1002))
            default: return nil
            }
        }

        // Single spelling in directory listing (sshfs/macFUSE over case-insensitive remote): must return false!
        XCTAssertFalse(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                lowerFile,
                upperFile,
                fileIdentity: syntheticIDs,
                listDirectory: { path in
                    path == "/mnt/drive/Music/Artist/Album" ? ["01 song.wav"] : nil
                }
            ),
            "Synthetic distinct inodes with only one directory entry must never be treated as two files"
        )

        // Unreadable directory listing: when in doubt, return false (delete nothing).
        XCTAssertFalse(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                lowerFile,
                upperFile,
                fileIdentity: syntheticIDs,
                listDirectory: { _ in nil }
            ),
            "Unreadable directory must conservatively return false"
        )

        // Both exact spellings present in directory listing: genuinely two files on disk.
        XCTAssertTrue(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                lowerFile,
                upperFile,
                fileIdentity: syntheticIDs,
                listDirectory: { path in
                    path == "/mnt/drive/Music/Artist/Album" ? ["01 song.wav", "01 Song.wav"] : nil
                }
            ),
            "Distinct inodes with both spellings listed in the parent directory are two distinct files"
        )

        // Folder-only case variant on sshfs/macFUSE: diverging ancestor folder only lists one spelling -> false!
        let lowerDirFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/album/01 song.wav")
        let upperDirFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/Album/01 song.wav")
        let dirSyntheticIDs: (URL) -> (dev_t, ino_t)? = { url in
            switch url.path {
            case lowerDirFile.path: return (dev_t(42), ino_t(2001))
            case upperDirFile.path: return (dev_t(42), ino_t(2002))
            default: return nil
            }
        }
        XCTAssertFalse(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                lowerDirFile,
                upperDirFile,
                fileIdentity: dirSyntheticIDs,
                listDirectory: { path in
                    switch path {
                    case "/mnt/drive/Music/Artist": return ["album"]
                    case "/mnt/drive/Music/Artist/album", "/mnt/drive/Music/Artist/Album": return ["01 song.wav"]
                    default: return nil
                    }
                }
            ),
            "Diverging ancestor folder with only one spelling in listing must not treat case-variant folders as distinct"
        )

        // Both diverging folders truly exist in ancestor listing AND both contain the file -> true!
        XCTAssertTrue(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                lowerDirFile,
                upperDirFile,
                fileIdentity: dirSyntheticIDs,
                listDirectory: { path in
                    switch path {
                    case "/mnt/drive/Music/Artist": return ["album", "Album"]
                    case "/mnt/drive/Music/Artist/album", "/mnt/drive/Music/Artist/Album": return ["01 song.wav"]
                    default: return nil
                    }
                }
            )
        )

        // NFC vs NFD single entry on FUSE mount: must return false!
        let nfcFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/Album/01 \u{00E9}t\u{00E9}.wav")
        let nfdFile = URL(fileURLWithPath: "/mnt/drive/Music/Artist/Album/01 e\u{0301}te\u{0301}.wav")
        let normIDs: (URL) -> (dev_t, ino_t)? = { url in
            if url.path.utf8.elementsEqual(nfcFile.path.utf8) { return (dev_t(42), ino_t(3001)) }
            if url.path.utf8.elementsEqual(nfdFile.path.utf8) { return (dev_t(42), ino_t(3002)) }
            return nil
        }
        XCTAssertFalse(
            PortableFolderSyncEngine.isDifferentFileOnDisk(
                nfcFile,
                nfdFile,
                fileIdentity: normIDs,
                listDirectory: { path in
                    path == "/mnt/drive/Music/Artist/Album" ? ["01 e\u{0301}te\u{0301}.wav"] : nil
                }
            ),
            "Single NFD entry must not satisfy both NFC and NFD lookups"
        )
    }

    func testCaseOnlyTrackFolderCoverAndPlaylistRenameLeavesNoDuplicates() async throws {
        let srcDir = try makeTempDir("rename_src")
        defer { try? FileManager.default.removeItem(at: srcDir) }

        let wav1 = srcDir.appendingPathComponent("t1.wav")
        let wav2 = srcDir.appendingPathComponent("t2.wav")
        try writeMinimalWAV(to: wav1, durationSeconds: 0.2)
        try writeMinimalWAV(to: wav2, durationSeconds: 0.3)
        try Data(Self.minimalValidPNGBytes).write(to: srcDir.appendingPathComponent("cover.png"))

        let size1 = (try FileManager.default.attributesOfItem(atPath: wav1.path)[.size] as? NSNumber)?.int64Value ?? 0
        let size2 = (try FileManager.default.attributesOfItem(atPath: wav2.path)[.size] as? NSNumber)?.int64Value ?? 0

        try await withCaseSensitiveDrive("rename_dst") { dstDir in
            var t1 = Track(id: UUID(), filePath: wav1.path, fileSize: size1, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.2, isLossless: true, title: "dawn", artists: ["miles"], album: "sessions", albumArtists: ["miles"], trackNumber: 1)
            var t2 = Track(id: UUID(), filePath: wav2.path, fileSize: size2, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.3, isLossless: true, title: "dusk", artists: ["miles"], album: "sessions", albumArtists: ["miles"], trackNumber: 2)

            var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: dstDir)
            profile.transcodeRule = .keepOriginal
            profile.pruneRemovedSonoKeepFiles = true
            profile.artworkPolicy.writeFolderCoverJPG = true
            let engine = PortableFolderSyncEngine()

            let plan1 = engine.planSync(
                profile: profile,
                tracks: [t1, t2],
                playlists: [PortablePlaylistExportSpec(name: "mix", trackIDs: [t1.id, t2.id])],
                destinationURL: dstDir
            )
            let rep1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: dstDir)
            XCTAssertEqual(rep1.copiedCount, 2)
            XCTAssertEqual(rep1.failedCount, 0)

            t1.artists = ["Miles"]; t1.albumArtists = ["Miles"]; t1.album = "Sessions"; t1.title = "Dawn"
            t2.artists = ["Miles"]; t2.albumArtists = ["Miles"]; t2.album = "Sessions"; t2.title = "Dusk"

            let plan2 = engine.planSync(
                profile: profile,
                tracks: [t1, t2],
                playlists: [PortablePlaylistExportSpec(name: "Mix", trackIDs: [t1.id, t2.id])],
                destinationURL: dstDir
            )
            let rep2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: dstDir)
            XCTAssertEqual(rep2.copiedCount, 2)
            XCTAssertEqual(rep2.failedCount, 0)

            let filesAfterRename = try regularRelativeFiles(under: dstDir)
            XCTAssertEqual(filesAfterRename.filter { $0.hasSuffix(".wav") }.count, 2, "Case-only rename must not leave duplicate audio files: \(filesAfterRename)")
            XCTAssertEqual(filesAfterRename.filter { $0.hasSuffix(".m3u8") }.count, 1, "Case-only playlist rename must not leave duplicate playlists: \(filesAfterRename)")
            XCTAssertEqual(filesAfterRename.filter { $0.hasSuffix("cover.jpg") }.count, 1, "Old folder cover.jpg must be pruned cleanly: \(filesAfterRename)")
            XCTAssertTrue(filesAfterRename.contains("Music/Miles/Sessions/01 Dawn.wav"))
            XCTAssertTrue(filesAfterRename.contains("Music/Miles/Sessions/02 Dusk.wav"))
            XCTAssertTrue(filesAfterRename.contains("Music/Miles/Sessions/cover.jpg"))
            XCTAssertTrue(filesAfterRename.contains("Playlists/Mix.m3u8"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("Music/miles").path))

            let manifest2 = try XCTUnwrap(engine.readManifest(at: dstDir))
            XCTAssertTrue(
                manifest2.coverPaths.contains("Music/Miles/Sessions/cover.jpg"),
                "New folder cover.jpg must remain tracked in manifest.coverPaths: \(manifest2.coverPaths)"
            )

            let plan3 = engine.planSync(profile: profile, tracks: [], playlists: [], destinationURL: dstDir)
            let rep3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: dstDir)
            XCTAssertEqual(rep3.removedCount, 2)
            XCTAssertEqual(try regularRelativeFiles(under: dstDir), [], "Removing all tracks must prune SonoKeep's cover.jpg too")
        }
    }

    func testCaseOnlyReplacementByDifferentTrackRespectsPruneSetting() async throws {
        let srcDir = try makeTempDir("replace_src")
        defer { try? FileManager.default.removeItem(at: srcDir) }

        let wavA = srcDir.appendingPathComponent("a.wav")
        let wavB = srcDir.appendingPathComponent("b.wav")
        try writeMinimalWAV(to: wavA, durationSeconds: 0.2)
        try writeMinimalWAV(to: wavB, durationSeconds: 0.4)
        let sizeA = (try FileManager.default.attributesOfItem(atPath: wavA.path)[.size] as? NSNumber)?.int64Value ?? 0
        let sizeB = (try FileManager.default.attributesOfItem(atPath: wavB.path)[.size] as? NSNumber)?.int64Value ?? 0

        let tA = Track(id: UUID(), filePath: wavA.path, fileSize: sizeA, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.2, isLossless: true, title: "song", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)
        let tB = Track(id: UUID(), filePath: wavB.path, fileSize: sizeB, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.4, isLossless: true, title: "Song", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)

        try await withCaseSensitiveDrive("replace_dst") { mountDir in
            let engine = PortableFolderSyncEngine()

            // 1) pruneRemovedSonoKeepFiles == true: superseded track differing only in case is removed.
            let pruneOnDir = mountDir.appendingPathComponent("prune_on", isDirectory: true)
            try FileManager.default.createDirectory(at: pruneOnDir, withIntermediateDirectories: true)
            var pOn = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: pruneOnDir)
            pOn.transcodeRule = .keepOriginal
            pOn.pruneRemovedSonoKeepFiles = true
            pOn.artworkPolicy.writeFolderCoverJPG = false

            for tracks in [[tA], [tB]] {
                let plan = engine.planSync(profile: pOn, tracks: tracks, playlists: [], destinationURL: pruneOnDir)
                let rep = try await engine.executeSync(plan: plan, profile: pOn, destinationURL: pruneOnDir)
                XCTAssertEqual(rep.failedCount, 0)
            }
            let filesOn = try regularRelativeFiles(under: pruneOnDir)
            XCTAssertEqual(filesOn, ["Music/Art/Alb/01 Song.wav"], "Superseded track differing only in case must be removed when pruning is on: \(filesOn)")

            // 2) pruneRemovedSonoKeepFiles == false: prior track stays on the drive and new track gets " (2)".
            let pruneOffDir = mountDir.appendingPathComponent("prune_off", isDirectory: true)
            try FileManager.default.createDirectory(at: pruneOffDir, withIntermediateDirectories: true)
            var pOff = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: pruneOffDir)
            pOff.transcodeRule = .keepOriginal
            pOff.pruneRemovedSonoKeepFiles = false
            pOff.artworkPolicy.writeFolderCoverJPG = false

            for tracks in [[tA], [tB]] {
                let plan = engine.planSync(profile: pOff, tracks: tracks, playlists: [], destinationURL: pruneOffDir)
                let rep = try await engine.executeSync(plan: plan, profile: pOff, destinationURL: pruneOffDir)
                XCTAssertEqual(rep.failedCount, 0)
            }
            let filesOff = try regularRelativeFiles(under: pruneOffDir)
            XCTAssertTrue(filesOff.contains("Music/Art/Alb/01 song.wav"), "Prior song must stay when pruning is off: \(filesOff)")
            XCTAssertTrue(filesOff.contains("Music/Art/Alb/01 Song (2).wav"), "New song must disambiguate to (2) when pruning is off: \(filesOff)")
            XCTAssertEqual(filesOff.count, 2, "\(filesOff)")

            // Repeating sync with [tB] recognizes the disambiguated path and skips cleanly.
            let repeatPlan = engine.planSync(profile: pOff, tracks: [tB], playlists: [], destinationURL: pruneOffDir)
            let repeatRep = try await engine.executeSync(plan: repeatPlan, profile: pOff, destinationURL: pruneOffDir)
            XCTAssertEqual(repeatRep.copiedCount, 0)
            XCTAssertEqual(repeatRep.removedCount, 0)
            XCTAssertEqual(repeatRep.skippedCount, 1)
        }
    }

    func testUnmanagedFilesAndCoverAtDifferentCaseNeverOverwrittenOrPruned() async throws {
        let srcDir = try makeTempDir("unmanaged_src")
        defer { try? FileManager.default.removeItem(at: srcDir) }

        let wavA = srcDir.appendingPathComponent("a.wav")
        let wavB = srcDir.appendingPathComponent("b.wav")
        try writeMinimalWAV(to: wavA, durationSeconds: 0.2)
        try writeMinimalWAV(to: wavB, durationSeconds: 0.3)
        try Data(Self.minimalValidPNGBytes).write(to: srcDir.appendingPathComponent("cover.png"))
        let sizeA = (try FileManager.default.attributesOfItem(atPath: wavA.path)[.size] as? NSNumber)?.int64Value ?? 0
        let sizeB = (try FileManager.default.attributesOfItem(atPath: wavB.path)[.size] as? NSNumber)?.int64Value ?? 0

        try await withCaseSensitiveDrive("unmanaged_dst") { mountDir in
            let engine = PortableFolderSyncEngine()

            // 1) Unmanaged track and playlist differing only in case are preserved; old managed files are removed.
            let filesDir = mountDir.appendingPathComponent("tracks", isDirectory: true)
            try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
            var pFiles = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: filesDir)
            pFiles.transcodeRule = .keepOriginal
            pFiles.artworkPolicy.writeFolderCoverJPG = false

            var track = Track(id: UUID(), filePath: wavA.path, fileSize: sizeA, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.2, isLossless: true, title: "song", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)
            let pl1 = engine.planSync(profile: pFiles, tracks: [track], playlists: [PortablePlaylistExportSpec(name: "mix", trackIDs: [track.id])], destinationURL: filesDir)
            _ = try await engine.executeSync(plan: pl1, profile: pFiles, destinationURL: filesDir)

            let userTrackURL = filesDir.appendingPathComponent("Music/Art/Alb/01 Song.wav")
            let userPlaylistURL = filesDir.appendingPathComponent("Playlists/Mix.m3u8")
            try Data("USER_PRECIOUS_TRACK".utf8).write(to: userTrackURL)
            try Data("#USER_PRECIOUS_PLAYLIST\n".utf8).write(to: userPlaylistURL)

            track.title = "Song"
            let pl2 = engine.planSync(profile: pFiles, tracks: [track], playlists: [PortablePlaylistExportSpec(name: "Mix", trackIDs: [track.id])], destinationURL: filesDir)
            _ = try await engine.executeSync(plan: pl2, profile: pFiles, destinationURL: filesDir)

            XCTAssertEqual(try Data(contentsOf: userTrackURL), Data("USER_PRECIOUS_TRACK".utf8))
            XCTAssertEqual(try Data(contentsOf: userPlaylistURL), Data("#USER_PRECIOUS_PLAYLIST\n".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: filesDir.appendingPathComponent("Music/Art/Alb/01 song.wav").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: filesDir.appendingPathComponent("Playlists/mix.m3u8").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: filesDir.appendingPathComponent("Music/Art/Alb/01 Song (2).wav").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: filesDir.appendingPathComponent("Playlists/Mix (2).m3u8").path))

            // 2) Unmanaged cover.jpg in a different-case album folder is never overwritten on artwork change or pruned.
            let coverDir = mountDir.appendingPathComponent("covers", isDirectory: true)
            try FileManager.default.createDirectory(at: coverDir, withIntermediateDirectories: true)
            var pCov = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: coverDir)
            pCov.transcodeRule = .keepOriginal
            pCov.pruneRemovedSonoKeepFiles = true
            pCov.artworkPolicy.writeFolderCoverJPG = true

            var c1 = Track(id: UUID(), filePath: wavA.path, fileSize: sizeA, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.2, isLossless: true, title: "one", artists: ["miles"], album: "sessions", albumArtists: ["miles"], trackNumber: 1)
            c1.artworkHash = "cov-v1"
            var c2 = Track(id: UUID(), filePath: wavB.path, fileSize: sizeB, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.3, isLossless: true, title: "two", artists: ["miles"], album: "sessions", albumArtists: ["miles"], trackNumber: 2)
            c2.artworkHash = "cov-v1"

            let cp1 = engine.planSync(profile: pCov, tracks: [c1, c2], playlists: [], destinationURL: coverDir)
            _ = try await engine.executeSync(plan: cp1, profile: pCov, destinationURL: coverDir)

            let userCoverDir = coverDir.appendingPathComponent("Music/Miles/Sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: userCoverDir, withIntermediateDirectories: true)
            let userCoverURL = userCoverDir.appendingPathComponent("cover.jpg")
            try Data("USER_PRECIOUS_COVER".utf8).write(to: userCoverURL)

            c2.artists = ["Miles"]; c2.albumArtists = ["Miles"]; c2.album = "Sessions"; c2.artworkHash = "cov-v2"
            let cp2 = engine.planSync(profile: pCov, tracks: [c1, c2], playlists: [], destinationURL: coverDir)
            _ = try await engine.executeSync(plan: cp2, profile: pCov, destinationURL: coverDir)
            XCTAssertEqual(try Data(contentsOf: userCoverURL), Data("USER_PRECIOUS_COVER".utf8))

            let cp3 = engine.planSync(profile: pCov, tracks: [c1], playlists: [], destinationURL: coverDir)
            _ = try await engine.executeSync(plan: cp3, profile: pCov, destinationURL: coverDir)
            XCTAssertTrue(FileManager.default.fileExists(atPath: userCoverURL.path))
            XCTAssertEqual(try Data(contentsOf: userCoverURL), Data("USER_PRECIOUS_COVER".utf8))

            // 3) Unicode NFD manifest entry rewritten to NFC leaves only one file on disk.
            let uniDir = mountDir.appendingPathComponent("unicode", isDirectory: true)
            try FileManager.default.createDirectory(at: uniDir, withIntermediateDirectories: true)
            var pUni = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: uniDir)
            pUni.transcodeRule = .keepOriginal
            pUni.artworkPolicy.writeFolderCoverJPG = false
            let uniID = UUID()
            let uniTrack = Track(id: uniID, filePath: wavA.path, fileSize: sizeA, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 0.2, isLossless: true, title: "Caf\u{00E9}", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)
            let nfdRel = "Music/Art/Alb/01 Cafe\u{0301}.wav"
            let nfdURL = uniDir.appendingPathComponent(nfdRel)
            try FileManager.default.createDirectory(at: nfdURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old-nfd".utf8).write(to: nfdURL)
            let priorUniManifest = PortableSyncManifest(
                profileID: pUni.id,
                deviceKind: pUni.deviceKind,
                entries: [
                    uniID.uuidString: SyncedTrackRecord(
                        trackID: uniID,
                        relativePath: nfdRel,
                        sourceFileSize: 999_999,
                        sourceModifiedEpoch: 0,
                        transcodeRuleKey: "keep_original",
                        artworkHash: nil,
                        syncedByteSize: 7
                    )
                ]
            )
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            try enc.encode(priorUniManifest).write(to: uniDir.appendingPathComponent(PortableSyncManifest.filename))

            let uniPlan = engine.planSync(profile: pUni, tracks: [uniTrack], playlists: [], destinationURL: uniDir)
            _ = try await engine.executeSync(plan: uniPlan, profile: pUni, destinationURL: uniDir)
            let uniFiles = try regularRelativeFiles(under: uniDir)
            XCTAssertEqual(uniFiles.count, 1, "Old NFD file must be removed when rewritten to NFC: \(uniFiles)")
            XCTAssertEqual(uniFiles[0].precomposedStringWithCanonicalMapping, "Music/Art/Alb/01 Caf\u{00E9}.wav")
            if try isVolumeNormalizationSensitive(at: uniDir) {
                XCTAssertTrue(uniFiles[0].utf8.elementsEqual("Music/Art/Alb/01 Caf\u{00E9}.wav".utf8))
            }
        }
    }

    /// Fault #67 (a): Re-adding a library assigns fresh track IDs. With pruning off (the default),
    /// edited or re-dated songs must replace their own drive files in place instead of doubling as "(2)" / "(3)".
    func testReaddedLibraryReplacesEditedAndRedatedSongsInPlace() async throws {
        let engine = PortableFolderSyncEngine()
        let titles = ["One", "Two", "Three"]

        func runScenario(label: String, mutate: (URL) throws -> Void) async throws {
            let music = try makeTempDir("readd_music_\(label)")
            let drive = try makeTempDir("readd_drive_\(label)")
            defer {
                try? FileManager.default.removeItem(at: music)
                try? FileManager.default.removeItem(at: drive)
            }

            let files = titles.map { music.appendingPathComponent("\($0).wav") }
            for file in files {
                try Data("first \(file.lastPathComponent)".utf8).write(to: file)
            }
            func makeTracks() -> [Track] {
                zip(files, titles).enumerated().map { idx, pair in
                    Track(
                        filePath: pair.0.path, format: .wav, sampleRate: 44_100, bitDepth: 16,
                        durationSeconds: 1, isLossless: true,
                        title: pair.1, artists: ["Artist"], album: "Album", albumArtists: ["Artist"],
                        trackNumber: idx + 1
                    )
                }
            }
            var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
            XCTAssertFalse(profile.pruneRemovedSonoKeepFiles)
            profile.artworkPolicy.writeFolderCoverJPG = false

            let expected = ["Music/Artist/Album/01 One.wav", "Music/Artist/Album/02 Two.wav", "Music/Artist/Album/03 Three.wav"]

            let initialTracks = makeTracks()
            let initialPlan = engine.planSync(
                profile: profile,
                tracks: initialTracks,
                playlists: [PortablePlaylistExportSpec(name: "Mix", trackIDs: initialTracks.map(\.id))],
                destinationURL: drive
            )
            let first = try await engine.executeSync(plan: initialPlan, profile: profile, destinationURL: drive)
            XCTAssertEqual(first.copiedCount, 3, label)

            for file in files { try mutate(file) }

            for round in ["readded", "readded-again"] {
                let tracks = makeTracks()
                let plan = engine.planSync(
                    profile: profile,
                    tracks: tracks,
                    playlists: [PortablePlaylistExportSpec(name: "Mix", trackIDs: tracks.map(\.id))],
                    destinationURL: drive
                )
                let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
                XCTAssertEqual(report.failedCount, 0, "\(label)/\(round)")
                XCTAssertEqual(report.warnings, [], "\(label)/\(round)")
                let wavs = try regularRelativeFiles(under: drive).filter { $0.hasSuffix(".wav") }
                XCTAssertEqual(wavs, expected, "\(label)/\(round): must not create (2)/(3) duplicates")
                for (file, rel) in zip(files, expected) {
                    XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent(rel)), try Data(contentsOf: file), "\(label)/\(round)")
                }
                let entries = try XCTUnwrap(engine.readManifest(at: drive)).entries
                XCTAssertEqual(Set(entries.keys), Set(tracks.map(\.id.uuidString)), "\(label)/\(round)")
                if round == "readded-again" {
                    XCTAssertEqual(report.copiedCount, 0, "\(label)/\(round)")
                }
            }
        }

        try await runScenario(label: "edited") { file in
            try Data("edited contents \(file.lastPathComponent)".utf8).write(to: file)
        }
        try await runScenario(label: "redated") { file in
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -86_400)],
                ofItemAtPath: file.path
            )
        }
    }

    /// Fault #67 (b): When an existing track "song" is retitled to "Tune" while a new track "Song" claims its slot
    /// in the same sync (with pruning off), the superseded "01 song.wav" must not be orphaned on a case-sensitive drive.
    func testRetitledSongLeavesNoOrphanedCaseVariantWhenPruningOff() async throws {
        let srcDir = try makeTempDir("retitle_src")
        defer { try? FileManager.default.removeItem(at: srcDir) }
        let fileA = srcDir.appendingPathComponent("a.wav")
        let fileB = srcDir.appendingPathComponent("b.wav")
        try Data("sound a".utf8).write(to: fileA)
        try Data("another sound b".utf8).write(to: fileB)

        try await withCaseSensitiveDrive("retitle_dst") { drive in
            var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
            profile.transcodeRule = .keepOriginal
            profile.pruneRemovedSonoKeepFiles = false
            profile.artworkPolicy.writeFolderCoverJPG = false
            let engine = PortableFolderSyncEngine()

            var oldTrack = Track(
                filePath: fileA.path, format: .wav, sampleRate: 44_100, bitDepth: 16,
                durationSeconds: 1, isLossless: true,
                title: "song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
            )
            let p1 = engine.planSync(profile: profile, tracks: [oldTrack], playlists: [], destinationURL: drive)
            let r1 = try await engine.executeSync(plan: p1, profile: profile, destinationURL: drive)
            XCTAssertEqual(r1.failedCount, 0)
            XCTAssertEqual(try regularRelativeFiles(under: drive).filter { $0.hasSuffix(".wav") }, ["Music/Artist/Album/01 song.wav"])

            oldTrack.title = "Tune"
            let newTrack = Track(
                filePath: fileB.path, format: .wav, sampleRate: 44_100, bitDepth: 16,
                durationSeconds: 1, isLossless: true,
                title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
            )
            let p2 = engine.planSync(profile: profile, tracks: [newTrack, oldTrack], playlists: [], destinationURL: drive)
            let r2 = try await engine.executeSync(plan: p2, profile: profile, destinationURL: drive)
            XCTAssertEqual(r2.failedCount, 0)
            XCTAssertEqual(
                try regularRelativeFiles(under: drive).filter { $0.hasSuffix(".wav") },
                ["Music/Artist/Album/01 Song.wav", "Music/Artist/Album/01 Tune.wav"]
            )
        }
    }

    /// Fault #86 / Step 6: If replacing an existing managed file fails mid-sync, the earlier manifest owner
    /// and path index must be restored so the next sync updates the file in place instead of creating "(2)".
    func testFailedReplaceRestoresEarlierOwnerSoNextSyncDoesNotDoubleSong() async throws {
        let srcDir = try makeTempDir("replace_fail_src")
        let drive = try makeTempDir("replace_fail_dst")
        defer {
            try? FileManager.default.removeItem(at: srcDir)
            try? FileManager.default.removeItem(at: drive)
        }

        let sourceFile = srcDir.appendingPathComponent("One.wav")
        try Data("version-1".utf8).write(to: sourceFile)

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = .keepOriginal
        profile.pruneRemovedSonoKeepFiles = false
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()

        let track1 = Track(
            filePath: sourceFile.path, format: .wav, sampleRate: 44_100, bitDepth: 16,
            durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        let plan1 = engine.planSync(profile: profile, tracks: [track1], playlists: [], destinationURL: drive)
        let rep1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: drive)
        XCTAssertEqual(rep1.copiedCount, 1)
        XCTAssertEqual(rep1.failedCount, 0)

        let targetRel = "Music/Artist/Album/01 One.wav"
        let targetURL = drive.appendingPathComponent(targetRel)
        let originalBytes = try Data(contentsOf: targetURL)

        // Force replaceItemAt to fail cleanly by temporarily putting a non-empty directory at targetURL.
        try FileManager.default.removeItem(at: targetURL)
        try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
        try Data("blocker".utf8).write(to: targetURL.appendingPathComponent("keep"))

        // Re-added track (new ID) with edited source bytes tries to replace targetURL and fails.
        try Data("version-2-edited".utf8).write(to: sourceFile)
        let track2 = Track(
            filePath: sourceFile.path, format: .wav, sampleRate: 44_100, bitDepth: 16,
            durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        let plan2 = engine.planSync(profile: profile, tracks: [track2], playlists: [], destinationURL: drive)
        let rep2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: drive)
        XCTAssertEqual(rep2.failedCount, 1)
        XCTAssertEqual(rep2.copiedCount, 0)

        // Earlier owner must still be in the manifest after the failed replace.
        let manifestAfterFail = try XCTUnwrap(engine.readManifest(at: drive))
        XCTAssertNotNil(manifestAfterFail.entries[track1.id.uuidString], "Earlier owner must be restored after replace failure")

        // Restore the original regular file (simulating transient I/O error clearing) and sync again.
        try FileManager.default.removeItem(at: targetURL)
        try originalBytes.write(to: targetURL)

        let plan3 = engine.planSync(profile: profile, tracks: [track2], playlists: [], destinationURL: drive)
        let rep3 = try await engine.executeSync(plan: plan3, profile: profile, destinationURL: drive)
        XCTAssertEqual(rep3.failedCount, 0)
        XCTAssertEqual(rep3.warnings, [])
        let wavs = try regularRelativeFiles(under: drive).filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(wavs, [targetRel], "Next sync must replace in place, never create '01 One (2).wav'")
        XCTAssertEqual(try Data(contentsOf: targetURL), Data("version-2-edited".utf8))
    }

    /// Fault #75: Syncing while the external music disk is unavailable keeps previously synced songs
    /// in the drive's playlists instead of rewriting those playlists empty.
    func testPlaylistPreservesSyncedSongsWhenMusicDiskIsUnavailable() async throws {
        let folder = try makeTempDir("music_away")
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
                filePath: file.path, fileSize: Int64(bytes.count), format: .wav,
                durationSeconds: 1, isLossless: true,
                title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"],
                trackNumber: index + 1
            )
        }

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()
        let mix = PortablePlaylistExportSpec(name: "Mix", trackIDs: tracks.map(\.id))

        let plan1 = engine.planSync(profile: profile, tracks: tracks, playlists: [mix], destinationURL: drive)
        let rep1 = try await engine.executeSync(plan: plan1, profile: profile, destinationURL: drive)
        XCTAssertEqual(rep1.copiedCount, 2)
        XCTAssertEqual(rep1.failedCount, 0)

        func playlistEntries(_ name: String) throws -> [String] {
            try String(contentsOf: drive.appendingPathComponent("Playlists/\(name).m3u8"), encoding: .utf8)
                .split(separator: "\n")
                .filter { !$0.hasPrefix("#") }
                .map(String.init)
        }

        let expected = ["../Music/Artist/Album/01 One.wav", "../Music/Artist/Album/02 Two.wav"]
        XCTAssertEqual(try playlistEntries("Mix"), expected)

        // Unplug music disk and sync again.
        try FileManager.default.moveItem(at: music, to: folder.appendingPathComponent("Unplugged"))
        let plan2 = engine.planSync(profile: profile, tracks: tracks, playlists: [mix], destinationURL: drive)
        let rep2 = try await engine.executeSync(plan: plan2, profile: profile, destinationURL: drive)
        XCTAssertEqual(rep2.failedCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: drive.appendingPathComponent("Music/Artist/Album/01 One.wav").path))
        XCTAssertEqual(try playlistEntries("Mix"), expected, "Both songs remain on the player and must stay in the playlist")
    }

    /// Fault #75 / Step 7: When an unplugged track's old drive path is claimed by another track later in the same sync,
    /// the post-loop playlist pass must not point the unplugged track's playlist at the new track's file.
    func testPlaylistDoesNotPointUnpluggedSongToLaterTrackClaimingSamePath() async throws {
        let folder = try makeTempDir("music_away_claim")
        defer { try? FileManager.default.removeItem(at: folder) }
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        let local = folder.appendingPathComponent("Local", isDirectory: true)
        let drive = folder.appendingPathComponent("Player", isDirectory: true)
        for dir in [music, local, drive] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fileA = music.appendingPathComponent("A.wav")
        try Data("original track A".utf8).write(to: fileA)
        let fileB = local.appendingPathComponent("B.wav")
        try Data("replacement track B".utf8).write(to: fileB)

        var trackA = Track(
            filePath: fileA.path, format: .wav, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        let trackB = Track(
            filePath: fileB.path, format: .wav, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )

        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.artworkPolicy.writeFolderCoverJPG = false
        let engine = PortableFolderSyncEngine()

        // Sync 1: Track A lives at 01 One.wav.
        let p1 = engine.planSync(
            profile: profile,
            tracks: [trackA],
            playlists: [PortablePlaylistExportSpec(name: "ListA", trackIDs: [trackA.id])],
            destinationURL: drive
        )
        _ = try await engine.executeSync(plan: p1, profile: profile, destinationURL: drive)

        // Unplug Track A's source disk and retitle A -> "Two", while Track B ("One") claims 01 One.wav in the same sync.
        try FileManager.default.removeItem(at: fileA)
        trackA.title = "Two"
        let p2 = engine.planSync(
            profile: profile,
            tracks: [trackA, trackB],
            playlists: [
                PortablePlaylistExportSpec(name: "ListA", trackIDs: [trackA.id]),
                PortablePlaylistExportSpec(name: "ListB", trackIDs: [trackB.id])
            ],
            destinationURL: drive
        )
        _ = try await engine.executeSync(plan: p2, profile: profile, destinationURL: drive)

        func playlistEntries(_ name: String) throws -> [String] {
            try String(contentsOf: drive.appendingPathComponent("Playlists/\(name).m3u8"), encoding: .utf8)
                .split(separator: "\n")
                .filter { !$0.hasPrefix("#") }
                .map(String.init)
        }

        XCTAssertEqual(try playlistEntries("ListB"), ["../Music/Artist/Album/01 One.wav"])
        XCTAssertEqual(try playlistEntries("ListA"), [], "ListA must not point to Track B's overwritten file")
    }
}
