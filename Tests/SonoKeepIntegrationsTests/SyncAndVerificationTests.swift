import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations

// MARK: - Test Doubles

private final class MockBrimdropWorkspace: BrimdropWorkspaceProviding, @unchecked Sendable {
    private let lock = NSLock()
    var appURLByBundleID: [String: URL] = [:]
    var schemeHandlerURL: URL?
    var openedURLs: [URL] = []
    var revealedURLs: [[URL]] = []
    var openReturnValue: Bool = true

    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
        lock.withLock { appURLByBundleID[bundleIdentifier] }
    }

    func urlForApplication(toOpen url: URL) -> URL? {
        lock.withLock { schemeHandlerURL }
    }

    @MainActor
    func open(_ url: URL) -> Bool {
        lock.withLock {
            openedURLs.append(url)
            return openReturnValue
        }
    }

    @MainActor
    func revealInFinder(_ urls: [URL]) {
        lock.withLock {
            revealedURLs.append(urls)
        }
    }
}

private final class MockIPodVolumeEjector: IPodVolumeEjecting, @unchecked Sendable {
    private let lock = NSLock()
    var ejectedVolumes: [URL] = []

    func unmountAndEject(volumeURL: URL) throws {
        lock.withLock {
            ejectedVolumes.append(volumeURL)
        }
    }
}

// MARK: - Sync & Verification Test Suite

final class SyncAndVerificationTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
    }

    // MARK: - Local Fixtures

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-SyncTests-\(label)-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeWAVFile(
        at url: URL,
        sampleRate: Int = 44_100,
        channels: Int = 2,
        frameCount: Int = 4_410,
        frequencyHz: Double = 440.0
    ) throws {
        let bitsPerSample = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        var pcm = Data(capacity: dataSize)
        for n in 0..<frameCount {
            let t = Double(n) / Double(sampleRate)
            let sample = Int16((0.4 * sin(2.0 * .pi * frequencyHz * t) * 32767.0).rounded())
            let lo = UInt8(truncatingIfNeeded: sample)
            let hi = UInt8(truncatingIfNeeded: sample >> 8)
            for _ in 0..<channels {
                pcm.append(lo)
                pcm.append(hi)
            }
        }

        var wav = Data(capacity: 44 + dataSize)
        wav.append(Data("RIFF".utf8))
        wav.append(le32(UInt32(36 + dataSize)))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8))
        wav.append(le32(16))
        wav.append(le16(1))
        wav.append(le16(UInt16(channels)))
        wav.append(le32(UInt32(sampleRate)))
        wav.append(le32(UInt32(byteRate)))
        wav.append(le16(UInt16(blockAlign)))
        wav.append(le16(UInt16(bitsPerSample)))
        wav.append(Data("data".utf8))
        wav.append(le32(UInt32(dataSize)))
        wav.append(pcm)
        try wav.write(to: url, options: [.atomic])
    }

    private func makeTestImageData(
        width: Int = 128,
        height: Int = 128,
        format: ArtworkOutputFormat = .jpeg,
        red: CGFloat = 0.25,
        green: CGFloat = 0.55,
        blue: CGFloat = 0.85
    ) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = (format == .png)
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 1.0 - red, green: 0.15, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))

        let image = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, format.utTypeIdentifier, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeSamplePDF(at url: URL, pageCount: Int = 2) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 300)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "PDFTest", code: 1)
        }
        for _ in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(red: 0.9, green: 0.9, blue: 0.95, alpha: 1.0)
            ctx.fill(mediaBox)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func le16(_ v: UInt16) -> Data {
        Data([UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)])
    }

    private func le32(_ v: UInt32) -> Data {
        Data([
            UInt8(truncatingIfNeeded: v),
            UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v >> 16),
            UInt8(truncatingIfNeeded: v >> 24)
        ])
    }

    // MARK: - 1. Companion Sync Engine Tests

    func testCompanionPairingSessionSixDigitPINValidationLockoutAndExpiry() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var session = CompanionPairingSession(createdAt: now, ttlSeconds: 120)
        XCTAssertEqual(session.pin.count, 6)
        XCTAssertTrue(session.pin.allSatisfy(\.isNumber))

        // Wrong PIN decrements attempts
        let wrong = session.verify(submittedPIN: "000000" == session.pin ? "999999" : "000000", deviceID: "ios-1", deviceName: "iPhone", now: now.addingTimeInterval(5))
        XCTAssertEqual(wrong, .invalidPIN(remainingAttempts: 4))
        XCTAssertFalse(session.isPaired)

        // Correct PIN pairs and produces SHA-256 session token
        let ok = session.verify(submittedPIN: session.pin, deviceID: "ios-1", deviceName: "Yash iPhone", now: now.addingTimeInterval(10))
        if case .paired(let token, let devID, let devName) = ok {
            XCTAssertEqual(token.count, 64)
            XCTAssertEqual(devID, "ios-1")
            XCTAssertEqual(devName, "Yash iPhone")
        } else {
            XCTFail("Expected paired result, got \(ok)")
        }
        XCTAssertTrue(session.isPaired)

        // Expiry check
        var expiring = CompanionPairingSession(pin: "482913", createdAt: now, ttlSeconds: 30)
        XCTAssertEqual(
            expiring.verify(submittedPIN: "482913", deviceID: "ios-2", deviceName: "iPhone", now: now.addingTimeInterval(31)),
            .expired
        )

        // Lockout after 5 failed attempts
        var locked = CompanionPairingSession(pin: "123456", createdAt: now, ttlSeconds: 300)
        for attempt in 1...4 {
            let res = locked.verify(submittedPIN: "654321", deviceID: "ios-3", deviceName: "iPhone", now: now.addingTimeInterval(Double(attempt)))
            XCTAssertEqual(res, .invalidPIN(remainingAttempts: 5 - attempt))
        }
        XCTAssertEqual(
            locked.verify(submittedPIN: "654321", deviceID: "ios-3", deviceName: "iPhone", now: now.addingTimeInterval(10)),
            .lockedOut
        )
        // Even correct PIN is rejected once locked out
        XCTAssertEqual(
            locked.verify(submittedPIN: "123456", deviceID: "ios-3", deviceName: "iPhone", now: now.addingTimeInterval(11)),
            .lockedOut
        )

        // Bonjour TXT record & service type contract
        XCTAssertEqual(CompanionSyncEngine.bonjourServiceType, "_sonokeep-sync._tcp")
        let txt = CompanionBonjourService.makeTXTRecords(deviceID: "mac-01", deviceName: "Studio Mac")
        XCTAssertEqual(txt["ver"], "1")
        XCTAssertEqual(txt["id"], "mac-01")
        XCTAssertEqual(txt["art"], "sha256-dual")
    }

    func testCompanionTwoWayStatsMerge() {
        let engine = CompanionSyncEngine()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = baseDate.addingTimeInterval(3600)
        let olderDate = baseDate.addingTimeInterval(-3600)

        let id1 = UUID()
        let id2 = UUID()
        let t1 = Track(
            id: id1,
            filePath: "/music/a.m4a",
            dateModified: baseDate,
            title: "Track A",
            rating: 60,
            playCount: 12, // Mac had 10 at sync time, gained +2 on Mac since sync
            skipCount: 1,
            lastPlayed: baseDate,
            isLoved: false
        )
        let t2 = Track(
            id: id2,
            filePath: "/music/b.m4a",
            dateModified: newerDate,
            title: "Track B",
            rating: 100,
            playCount: 5,
            skipCount: 0,
            lastPlayed: newerDate,
            isLoved: true
        )

        let deltas = [
            // Device played Track A 3 more times (base 10 -> 13) and rated it 5 stars newer than Mac
            CompanionTrackStatsDelta(
                trackID: id1,
                basePlayCount: 10,
                devicePlayCount: 13,
                baseSkipCount: 1,
                deviceSkipCount: 2,
                deviceRating: 100,
                deviceRatingModifiedAt: newerDate,
                deviceIsLoved: true,
                deviceLovedModifiedAt: newerDate,
                deviceLastPlayed: newerDate
            ),
            // Device has an older rating for Track B — Mac's newer 5-star rating must win!
            CompanionTrackStatsDelta(
                trackID: id2,
                basePlayCount: 5,
                devicePlayCount: 6,
                deviceRating: 40,
                deviceRatingModifiedAt: olderDate,
                deviceIsLoved: false,
                deviceLovedModifiedAt: olderDate,
                deviceLastPlayed: olderDate
            )
        ]

        let result = engine.mergeTwoWayStats(tracks: [t1, t2], deltas: deltas)
        XCTAssertEqual(result.addedPlayCountTotal, 4) // +3 on A, +1 on B
        XCTAssertEqual(result.updatedRatingCount, 1) // Only A updated
        XCTAssertEqual(result.mergedTracks[0].playCount, 15) // 12 + 3
        XCTAssertEqual(result.mergedTracks[0].skipCount, 2)
        XCTAssertEqual(result.mergedTracks[0].rating, 100)
        XCTAssertTrue(result.mergedTracks[0].isLoved)
        XCTAssertEqual(result.mergedTracks[0].lastPlayed, newerDate)

        XCTAssertEqual(result.mergedTracks[1].playCount, 6)
        XCTAssertEqual(result.mergedTracks[1].rating, 100) // Mac's newer rating preserved
        XCTAssertTrue(result.mergedTracks[1].isLoved)
        XCTAssertEqual(result.mergedTracks[1].lastPlayed, newerDate)
    }

    func testCompanionFolderExportArtworkIntegrityIncrementalDeltaAndTranscode() async throws {
        let engine = CompanionSyncEngine()
        let srcDir = try makeTempDir("companion-src")
        let destDir = try makeTempDir("companion-dest")

        // Create two real ALAC M4A tracks using native CoreAudio FormatConverter so tags & embedded artwork work cleanly
        let wav1 = srcDir.appendingPathComponent("src1.wav")
        let wav2 = srcDir.appendingPathComponent("src2.wav")
        try makeWAVFile(at: wav1, sampleRate: 44_100, frameCount: 4_410, frequencyHz: 440)
        try makeWAVFile(at: wav2, sampleRate: 44_100, frameCount: 4_410, frequencyHz: 554)

        let cover1Bytes = try makeTestImageData(width: 200, height: 200, format: .jpeg, red: 0.1, green: 0.6, blue: 0.9)
        let cover1Art = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 200, height: 200, data: cover1Bytes)

        let alacPreset = ConversionPreset(id: "alac", name: "ALAC", targetFormat: .alac)
        let alac1URL = srcDir.appendingPathComponent("01-Embedded.m4a")

        var rawT1 = Track(
            filePath: wav1.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.1,
            isLossless: true,
            title: "Dawn Light",
            artists: ["Nils Frahm"],
            album: "Spaces",
            albumArtists: ["Nils Frahm"],
            genres: ["Modern Classical"],
            trackNumber: 1,
            trackTotal: 2,
            year: 2013,
            rating: 100,
            playCount: 7
        )
        let conv1 = try await FormatConverter.convert(
            track: rawT1,
            outputURL: alac1URL,
            preset: alacPreset,
            artworksOverride: [cover1Art]
        )
        rawT1 = conv1.outputTrack
        rawT1.rating = 100
        rawT1.playCount = 7

        // Track 2 has NO embedded artwork, only a folder sidecar `cover.jpg` in its album directory
        let sidecarDir = srcDir.appendingPathComponent("SidecarAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
        let cover2Bytes = try makeTestImageData(width: 180, height: 180, format: .jpeg, red: 0.85, green: 0.3, blue: 0.15)
        try cover2Bytes.write(to: sidecarDir.appendingPathComponent("cover.jpg"))

        var rawT2 = Track(
            filePath: wav2.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.1,
            isLossless: true,
            title: "Says",
            artists: ["Nils Frahm"],
            album: "Sidecar Sessions",
            albumArtists: ["Nils Frahm"],
            genres: ["Ambient"],
            trackNumber: 1,
            trackTotal: 1,
            year: 2014,
            rating: 60,
            playCount: 2
        )
        let sidecarTrackURL = sidecarDir.appendingPathComponent("01-Says.m4a")
        let conv2 = try await FormatConverter.convert(
            track: rawT2,
            outputURL: sidecarTrackURL,
            preset: alacPreset,
            artworksOverride: []
        )
        rawT2 = conv2.outputTrack
        rawT2.rating = 60
        rawT2.playCount = 2

        let manualPlaylist = ManualPlaylist(name: "Favorites", trackIDs: [rawT1.id, rawT2.id])
        let smartPlaylist = SmartPlaylist(
            name: "Top Rated",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))]
            )
        )

        // 1. Initial export
        let report1 = try await engine.exportSyncBundle(
            tracks: [rawT1, rawT2],
            manualPlaylists: [manualPlaylist],
            smartPlaylists: [smartPlaylist],
            destinationURL: destDir,
            options: CompanionSyncExportOptions(
                libraryDeviceID: "mac-studio-1",
                libraryDeviceName: "Studio Mac",
                transcodePolicy: .original,
                ensureEmbeddedArtwork: true,
                writeAlbumSidecarArtwork: true,
                exportM3U8Playlists: true,
                removeDeletedItems: true
            )
        )

        XCTAssertEqual(report1.manifest.schemaVersion, 1)
        XCTAssertEqual(report1.tracksTransferredCount, 2)
        XCTAssertEqual(report1.tracksSkippedUnchangedCount, 0)
        XCTAssertEqual(report1.artworkPayloadsWrittenCount, 2)
        XCTAssertEqual(report1.embeddedArtworksInjectedCount, 1) // Track 2 got embedded artwork injected on export copy!
        XCTAssertEqual(report1.playlistsWrittenCount, 2)
        XCTAssertEqual(report1.manifest.smartPlaylists.first?.trackIDs, [rawT1.id]) // Only 5-star track matched!
        XCTAssertEqual(report1.manifest.albums.count, 2)

        // Verify original Track 2 on Mac was NEVER modified (still has 0 embedded artworks)
        let originalMacT2Arts = try MetadataIO.extractArtworks(from: sidecarTrackURL)
        XCTAssertTrue(originalMacT2Arts.isEmpty)

        // Verify exported Track 2 copy HAS embedded artwork AND matching standalone + sidecar hashes!
        let exportedT2Meta = try XCTUnwrap(report1.manifest.tracks.first(where: { $0.trackID == rawT2.id }))
        let artRef2 = try XCTUnwrap(exportedT2Meta.artwork)
        XCTAssertNotNil(artRef2.embeddedSHA256)
        XCTAssertEqual(artRef2.embeddedSHA256, artRef2.sidecarSHA256)
        XCTAssertEqual(artRef2.artworkID, artRef2.sidecarSHA256)
        XCTAssertTrue(artRef2.verifiedEmbeddedMatch)

        // Bundle verifier must report 100% valid
        let verify1 = try engine.verifyExportedBundle(at: destDir)
        XCTAssertTrue(verify1.isValid, "Unexpected bundle issues: \(verify1.issues)")
        XCTAssertEqual(verify1.verifiedTrackCount, 2)
        XCTAssertEqual(verify1.verifiedArtworkPayloadCount, 2)
        XCTAssertEqual(verify1.verifiedSidecarCount, 2)

        // 2. Incremental re-export with zero changes -> 0 tracks transferred, 2 skipped!
        let report2 = try await engine.exportSyncBundle(
            tracks: [rawT1, rawT2],
            manualPlaylists: [manualPlaylist],
            smartPlaylists: [smartPlaylist],
            destinationURL: destDir
        )
        XCTAssertEqual(report2.tracksTransferredCount, 0)
        XCTAssertEqual(report2.tracksSkippedUnchangedCount, 2)
        XCTAssertTrue(report2.plan.isUpToDate)

        // 3. Remove Track 2 -> deleted cleanly along with orphaned artwork
        let report3 = try await engine.exportSyncBundle(
            tracks: [rawT1],
            manualPlaylists: [manualPlaylist],
            smartPlaylists: [smartPlaylist],
            destinationURL: destDir
        )
        XCTAssertEqual(report3.tracksDeletedCount, 1)
        XCTAssertEqual(report3.manifest.tracks.count, 1)
        XCTAssertEqual(report3.manifest.artworks.count, 1)
        let verify3 = try engine.verifyExportedBundle(at: destDir)
        XCTAssertTrue(verify3.isValid, "Post-deletion issues: \(verify3.issues)")

        // 4. Native CoreAudio Hi-Res -> ALAC transcode export test
        let hiResWAV = srcDir.appendingPathComponent("hires96.wav")
        try makeWAVFile(at: hiResWAV, sampleRate: 96_000, frameCount: 9_600, frequencyHz: 660)
        let hiResTrack = Track(
            filePath: hiResWAV.path,
            format: .wav,
            sampleRate: 96_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.1,
            isLossless: true,
            isHiRes: true,
            title: "HiRes Master",
            artists: ["Audio Test"],
            album: "HiRes EP",
            trackNumber: 1
        )
        let transcodeDest = try makeTempDir("companion-transcode")
        let transcodeReport = try await engine.exportSyncBundle(
            tracks: [hiResTrack],
            destinationURL: transcodeDest,
            options: CompanionSyncExportOptions(transcodePolicy: .hiResToALAC(maxSampleRate: 48_000))
        )
        XCTAssertEqual(transcodeReport.tracksTranscodedCount, 1)
        XCTAssertEqual(transcodeReport.manifest.tracks.first?.transcodedFormat, .alac)
        XCTAssertTrue(transcodeReport.manifest.tracks.first?.relativeAudioPath.hasSuffix(".m4a") == true)
        XCTAssertTrue(try engine.verifyExportedBundle(at: transcodeDest).isValid)
    }

    // MARK: - 2. iPod Classic Binary iTunesDB Round-Trip & Sync Tests

    func testITunesDBBinaryRoundTripAndChunkIntegrityAudit() throws {
        let addedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let playedDate = Date(timeIntervalSince1970: 1_700_123_456)

        let track1 = ITunesDBTrack(
            uniqueID: 101,
            dbID: 0x1122_3344_5566_7788,
            visible: true,
            fileTypeFourCC: "M4A ",
            isVBR: false,
            isMP3: false,
            isCompilation: false,
            rating: 100,
            lastModifiedTime: addedDate,
            fileSize: 28_456_789,
            durationMs: 245_120,
            trackNumber: 1,
            totalTracks: 10,
            year: 2024,
            bitrateKbps: 980,
            sampleRate: 44_100,
            playCount: 42,
            lastPlayedTime: playedDate,
            discNumber: 1,
            totalDiscs: 2,
            dateAdded: addedDate,
            bpm: 124,
            artworkCount: 1,
            artworkSize: 64_000,
            hasArtwork: true,
            skipCount: 3,
            isGapless: true,
            title: "Café del Mar — 東京",
            ipodLocation: ":iPod_Control:Music:F00:SK01.m4a",
            album: "Midnight Classics",
            artist: "Ryuichi Sakamoto",
            albumArtist: "Ryuichi Sakamoto",
            genre: "Classical",
            fileTypeDescription: "Apple Lossless audio file",
            comment: "Synced by SonoKeep",
            composer: "Ryuichi Sakamoto",
            grouping: "Hi-Fi Favorites",
            sortTitle: "Cafe del Mar",
            sortAlbum: "Midnight Classics",
            sortArtist: "Sakamoto, Ryuichi",
            sortAlbumArtist: "Sakamoto, Ryuichi",
            sortComposer: "Sakamoto, Ryuichi"
        )

        let track2 = ITunesDBTrack(
            uniqueID: 102,
            dbID: 0x8877_6655_4433_2211,
            fileTypeFourCC: "MP3 ",
            isVBR: true,
            isMP3: true,
            rating: 80,
            lastModifiedTime: addedDate,
            fileSize: 8_123_456,
            durationMs: 198_500,
            trackNumber: 2,
            totalTracks: 10,
            year: 1997,
            bitrateKbps: 320,
            sampleRate: 44_100,
            playCount: 11,
            discNumber: 1,
            totalDiscs: 1,
            dateAdded: addedDate,
            hasArtwork: false,
            title: "Paranoid Android",
            ipodLocation: ":iPod_Control:Music:F01:AB99.mp3",
            album: "OK Computer",
            artist: "Radiohead",
            genre: "Alternative",
            fileTypeDescription: "MPEG audio file"
        )

        let master = ITunesDBPlaylist(
            playlistID: 1,
            name: "Classic 160GB",
            isMaster: true,
            timestamp: addedDate,
            trackIDs: [101, 102]
        )
        let roadTrip = ITunesDBPlaylist(
            playlistID: 2,
            name: "Late Night Drive",
            isMaster: false,
            timestamp: addedDate,
            trackIDs: [102, 101]
        )

        let db = ITunesDatabase(
            databaseID: 0x0102_0304_0506_0708,
            libraryPersistentID: 0x0A0B_0C0D_0E0F_1011,
            platform: 1,
            language: "en",
            tracks: [track1, track2],
            playlists: [master, roadTrip]
        )

        let binary = ITunesDBCodec.serialize(db)

        // Audit every MHBD/MHSD/MHLT/MHIT/MHOD/MHLP/MHYP/MHIP length & hash58 checksum!
        let audit = ITunesDBCodec.auditBinaryIntegrity(binary)
        XCTAssertTrue(audit.isValid, "Audit issues: \(audit.issues)")
        XCTAssertEqual(audit.mhbdHeaderLength, ITunesDBCodec.mhbdHeaderLength)
        XCTAssertEqual(audit.mhbdTotalLength, UInt32(binary.count))
        XCTAssertEqual(audit.mhsdCount, 2)
        XCTAssertEqual(audit.mhitCount, 2)
        XCTAssertEqual(audit.mhypCount, 2)
        XCTAssertEqual(audit.mhipCount, 4) // 2 tracks in master + 2 tracks in roadTrip
        XCTAssertTrue(audit.isHash58Valid)
        XCTAssertEqual(audit.hash58Hex.count, 40)

        // Corrupt a single byte and confirm integrity audit detects hash58 mismatch
        var tampered = binary
        tampered[binary.count - 1] ^= 0xFF
        let tamperedAudit = ITunesDBCodec.auditBinaryIntegrity(tampered)
        XCTAssertFalse(tamperedAudit.isHash58Valid)
        XCTAssertFalse(tamperedAudit.isValid)

        // Re-parse back and assert exact round-trip fidelity
        let parsed = try ITunesDBCodec.parse(binary)
        XCTAssertTrue(parsed.isHash58Valid)
        XCTAssertEqual(parsed.databaseID, db.databaseID)
        XCTAssertEqual(parsed.libraryPersistentID, db.libraryPersistentID)
        XCTAssertEqual(parsed.language, "en")
        XCTAssertEqual(parsed.tracks.count, 2)
        XCTAssertEqual(parsed.playlists.count, 2)

        let p1 = parsed.tracks[0]
        XCTAssertEqual(p1.uniqueID, 101)
        XCTAssertEqual(p1.dbID, 0x1122_3344_5566_7788)
        XCTAssertEqual(p1.title, "Café del Mar — 東京")
        XCTAssertEqual(p1.ipodLocation, ":iPod_Control:Music:F00:SK01.m4a")
        XCTAssertEqual(p1.artist, "Ryuichi Sakamoto")
        XCTAssertEqual(p1.album, "Midnight Classics")
        XCTAssertEqual(p1.albumArtist, "Ryuichi Sakamoto")
        XCTAssertEqual(p1.composer, "Ryuichi Sakamoto")
        XCTAssertEqual(p1.sortArtist, "Sakamoto, Ryuichi")
        XCTAssertEqual(p1.rating, 100)
        XCTAssertEqual(p1.playCount, 42)
        XCTAssertEqual(p1.skipCount, 3)
        XCTAssertEqual(p1.bpm, 124)
        XCTAssertEqual(p1.artworkCount, 1)
        XCTAssertEqual(p1.artworkSize, 64_000)
        XCTAssertTrue(p1.hasArtwork)
        XCTAssertTrue(p1.isGapless)

        let p2 = parsed.tracks[1]
        XCTAssertEqual(p2.title, "Paranoid Android")
        XCTAssertTrue(p2.isMP3)
        XCTAssertTrue(p2.isVBR)
        XCTAssertFalse(p2.hasArtwork)

        XCTAssertTrue(parsed.playlists[0].isMaster)
        XCTAssertEqual(parsed.playlists[0].trackIDs, [101, 102])
        XCTAssertFalse(parsed.playlists[1].isMaster)
        XCTAssertEqual(parsed.playlists[1].name, "Late Night Drive")
        XCTAssertEqual(parsed.playlists[1].trackIDs, [102, 101])
    }

    func testIPodClassicVolumeDetectionSyncBackupAndEject() async throws {
        let mockEjector = MockIPodVolumeEjector()
        let engine = IPodClassicSyncEngine(volumeEjector: mockEjector)

        let ipodRoot = try makeTempDir("mock-ipod")
        let iTunesDir = ipodRoot.appendingPathComponent("iPod_Control/iTunes", isDirectory: true)
        try FileManager.default.createDirectory(at: iTunesDir, withIntermediateDirectories: true)
        let dbURL = iTunesDir.appendingPathComponent("iTunesDB")

        // Seed an empty valid iTunesDB so detection recognizes the mounted iPod volume
        let initialDBData = ITunesDBCodec.serialize(ITunesDatabase())
        try initialDBData.write(to: dbURL, options: [.atomic])

        let detected = engine.detectMountedIPods(candidateVolumeURLs: [ipodRoot])
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected[0].volumeURL, ipodRoot)
        XCTAssertEqual(detected[0].existingTrackCount, 0)
        XCTAssertTrue(detected[0].isWritable)

        // Create two ALAC tracks with embedded cover artwork
        let srcDir = try makeTempDir("ipod-src")
        let wav1 = srcDir.appendingPathComponent("a.wav")
        let wav2 = srcDir.appendingPathComponent("b.wav")
        try makeWAVFile(at: wav1, frameCount: 4_410, frequencyHz: 330)
        try makeWAVFile(at: wav2, frameCount: 4_410, frequencyHz: 523)

        let artBytes = try makeTestImageData(width: 150, height: 150, format: .jpeg)
        let cover = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 150, height: 150, data: artBytes)
        let preset = ConversionPreset(id: "alac", name: "ALAC", targetFormat: .alac)

        let m4a1 = srcDir.appendingPathComponent("t1.m4a")
        let m4a2 = srcDir.appendingPathComponent("t2.m4a")
        var track1 = Track(filePath: wav1.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2, durationSeconds: 0.1, isLossless: true, title: "Intro", artists: ["Boards of Canada"], album: "Geogaddi", trackNumber: 1, year: 2002, rating: 100)
        var track2 = Track(filePath: wav2.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2, durationSeconds: 0.1, isLossless: true, title: "Music Is Math", artists: ["Boards of Canada"], album: "Geogaddi", trackNumber: 2, year: 2002, rating: 80)

        track1 = try await FormatConverter.convert(track: track1, outputURL: m4a1, preset: preset, artworksOverride: [cover]).outputTrack
        track1.rating = 100
        track2 = try await FormatConverter.convert(track: track2, outputURL: m4a2, preset: preset, artworksOverride: [cover]).outputTrack
        track2.rating = 80

        let playlist = ManualPlaylist(name: "Boards Essentials", trackIDs: [track2.id, track1.id])

        // 1. Plan & Execute initial sync
        let plan = try engine.planSync(tracks: [track1, track2], playlists: [playlist], volumeURL: ipodRoot)
        XCTAssertEqual(plan.tracksToAdd.count, 2)
        XCTAssertEqual(plan.tracksToRemove.count, 0)
        XCTAssertTrue(plan.hasSufficientSpace)

        let report = try await engine.executeSync(
            tracks: [track1, track2],
            playlists: [playlist],
            volumeURL: ipodRoot,
            options: IPodSyncOptions(iPodName: "Classic 7th Gen")
        )
        XCTAssertEqual(report.tracksAddedCount, 2)
        XCTAssertEqual(report.totalTracksInDatabase, 2)
        XCTAssertEqual(report.totalPlaylistsInDatabase, 2) // Master + Boards Essentials
        XCTAssertNotNil(report.backupDBURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.backupDBURL!.path))

        // Verify copied files live in iPod_Control/Music/F00..F49 with safe 4-char filenames!
        for fileURL in report.copiedFileURLs {
            let folderName = fileURL.deletingLastPathComponent().lastPathComponent
            let stem = fileURL.deletingPathExtension().lastPathComponent
            XCTAssertTrue(folderName.hasPrefix("F") && folderName.count == 3, "Expected F00..F49 folder, got \(folderName)")
            XCTAssertEqual(stem.count, 4, "Expected 4-char filename stem, got \(stem)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        }

        // Re-parse binary iTunesDB from disk and verify audit & metadata
        let writtenBytes = try Data(contentsOf: dbURL)
        let audit = ITunesDBCodec.auditBinaryIntegrity(writtenBytes)
        XCTAssertTrue(audit.isValid, "Binary audit failed: \(audit.issues)")
        let reparsed = try ITunesDBCodec.parse(writtenBytes)
        XCTAssertEqual(reparsed.tracks.count, 2)
        XCTAssertTrue(reparsed.tracks.allSatisfy(\.hasArtwork))
        XCTAssertTrue(reparsed.tracks.allSatisfy { $0.artworkSize > 0 })
        XCTAssertEqual(reparsed.playlists.count, 2)
        XCTAssertEqual(reparsed.playlists[1].name, "Boards Essentials")
        XCTAssertEqual(reparsed.playlists[1].trackIDs.count, 2)

        // 2. Incremental re-sync with no changes -> 0 added, 2 unchanged
        let resync = try await engine.executeSync(tracks: [track1, track2], playlists: [playlist], volumeURL: ipodRoot)
        XCTAssertEqual(resync.tracksAddedCount, 0)
        XCTAssertEqual(resync.tracksUnchangedCount, 2)

        // 3. Remove track2 -> file & DB entry removed cleanly
        let removeSync = try await engine.executeSync(tracks: [track1], playlists: [], volumeURL: ipodRoot)
        XCTAssertEqual(removeSync.tracksRemovedCount, 1)
        XCTAssertEqual(removeSync.totalTracksInDatabase, 1)

        // 4. Clean eject
        try engine.ejectVolume(at: ipodRoot)
        XCTAssertEqual(mockEjector.ejectedVolumes, [ipodRoot])
    }

    // MARK: - 3. Brimdrop Android Album Handoff Tests

    @MainActor
    func testBrimdropAlbumStagingInstalledHandoffAndFallbacks() throws {
        let srcDir = try makeTempDir("brimdrop-src")
        let stageRoot = try makeTempDir("brimdrop-stage")

        let wav1 = srcDir.appendingPathComponent("01.wav")
        let wav2 = srcDir.appendingPathComponent("02.wav")
        try makeWAVFile(at: wav1, frameCount: 2_205, frequencyHz: 440)
        try makeWAVFile(at: wav2, frameCount: 2_205, frequencyHz: 660)
        let coverData = try makeTestImageData(width: 160, height: 160, format: .png)
        try coverData.write(to: srcDir.appendingPathComponent("cover.png"))

        let t1 = Track(filePath: wav1.path, format: .wav, durationSeconds: 0.05, title: "First Step", artists: ["Hans Zimmer"], album: "Interstellar", albumArtists: ["Hans Zimmer"], trackNumber: 1, year: 2014)
        let t2 = Track(filePath: wav2.path, format: .wav, durationSeconds: 0.05, title: "Cornfield Chase", artists: ["Hans Zimmer"], album: "Interstellar", albumArtists: ["Hans Zimmer"], trackNumber: 2, year: 2014)

        // Case A: Brimdrop IS installed locally
        let installedWorkspace = MockBrimdropWorkspace()
        let fakeAppURL = URL(fileURLWithPath: "/Applications/Brimdrop.app")
        installedWorkspace.appURLByBundleID["com.brimdrop.mac"] = fakeAppURL
        installedWorkspace.schemeHandlerURL = fakeAppURL

        let serviceInstalled = BrimdropHandoffService(workspace: installedWorkspace, stagingRootURL: stageRoot)
        let avail = serviceInstalled.checkAvailability()
        XCTAssertTrue(avail.isInstalled)
        XCTAssertTrue(avail.supportsURLScheme)
        XCTAssertEqual(avail.applicationURL, fakeAppURL)

        let pkg = try serviceInstalled.stageAlbum(tracks: [t2, t1]) // intentionally unsorted -> service sorts by trackNumber!
        XCTAssertEqual(pkg.audioFileURLs.count, 2)
        XCTAssertEqual(pkg.manifest.tracks[0].title, "First Step")
        XCTAssertEqual(pkg.manifest.tracks[1].title, "Cornfield Chase")
        XCTAssertEqual(pkg.manifest.schemaVersion, 1)
        XCTAssertNotNil(pkg.artworkURL)
        XCTAssertNotNil(pkg.manifest.artworkSHA256)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkg.playlistURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkg.manifestURL.path))

        // Verify .m3u8 playlist imports cleanly and references staged files
        let importedM3U = try PlaylistFileIO.importPlaylist(from: pkg.playlistURL)
        XCTAssertEqual(importedM3U.entries.count, 2)
        XCTAssertEqual(pkg.handoffURL.scheme, "brimdrop")
        XCTAssertEqual(pkg.handoffURL.host, "send")

        let (actionA, launchedA) = serviceInstalled.performHandoff(for: pkg)
        XCTAssertTrue(launchedA)
        if case .brimdropApp(let appURL, let url) = actionA {
            XCTAssertEqual(appURL, fakeAppURL)
            XCTAssertEqual(url, pkg.handoffURL)
        } else {
            XCTFail("Expected .brimdropApp, got \(actionA)")
        }
        XCTAssertEqual(installedWorkspace.openedURLs, [pkg.handoffURL])

        // Case B: Brimdrop NOT installed -> clean fallbacks (web app + Finder reveal, Share Sheet, Finder only)
        let missingWorkspace = MockBrimdropWorkspace()
        let serviceFallback = BrimdropHandoffService(workspace: missingWorkspace, stagingRootURL: stageRoot)
        XCTAssertFalse(serviceFallback.checkAvailability().isInstalled)

        let shareAction = serviceFallback.resolveDeliveryAction(for: pkg, fallbackPreference: .macOSShareSheet)
        if case .macOSShareSheet(let items) = shareAction {
            XCTAssertEqual(items.count, 4) // 2 audio + cover + m3u8
        } else {
            XCTFail("Expected .macOSShareSheet, got \(shareAction)")
        }

        let (webAction, launchedWeb) = serviceFallback.performHandoff(for: pkg, fallbackPreference: .webAppAndFinder)
        XCTAssertTrue(launchedWeb)
        if case .webAppFallback(let webURL, _) = webAction {
            XCTAssertEqual(webURL.absoluteString, "https://brimdrop.vercel.app")
        } else {
            XCTFail("Expected .webAppFallback, got \(webAction)")
        }
        XCTAssertEqual(missingWorkspace.openedURLs, [BrimdropHandoffService.webFallbackURL])
        XCTAssertEqual(missingWorkspace.revealedURLs.count, 1)

        try serviceFallback.cleanupStagingDirectory(pkg.stagingDirectoryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pkg.stagingDirectoryURL.path))
    }

    // MARK: - 4. Opt-In AccurateRip Verification & EAC/XLD Offline Log Parsing Tests

    func testAccurateRipCRCMathExactnessAndBoundarySkipping() {
        // Middle track (no boundary skip): 3 stereo frames -> exact hand-computed v1 & v2!
        let samples: [Int16] = [
            100, -200,      // frame 0 (multiplier 1)
            1000, 2000,     // frame 1 (multiplier 2)
            -32000, 15000   // frame 2 (multiplier 3)
        ]

        var expectedV1: UInt32 = 0
        var expectedV2: UInt32 = 0
        for i in 0..<3 {
            let l = UInt32(UInt16(bitPattern: samples[i * 2]))
            let r = UInt32(UInt16(bitPattern: samples[i * 2 + 1]))
            let s32 = l | (r << 16)
            let mult = UInt64(i + 1)
            expectedV1 = expectedV1 &+ (s32 &* UInt32(mult))
            let prod = UInt64(s32) &* mult
            expectedV2 = expectedV2 &+ UInt32(truncatingIfNeeded: prod & 0xFFFF_FFFF) &+ UInt32(truncatingIfNeeded: prod >> 32)
        }

        let (v1, v2) = RipVerificationService.computeAccurateRipCRCs(
            interleavedStereoInt16: samples,
            isFirstTrack: false,
            isLastTrack: false
        )
        XCTAssertEqual(v1, expectedV1)
        XCTAssertEqual(v2, expectedV2)

        // Verify first-track boundary skip (2939 frames) ignores samples inside the first 5 sectors
        let fullTrackFrames = 5 * 588 + 500
        let trackA = [Int16](repeating: 1234, count: fullTrackFrames * 2)
        var trackB = trackA
        trackB[0] = 9999 // inside skipped first-track lead-in boundary
        trackB[100] = -8888

        let crcA = RipVerificationService.computeAccurateRipCRCs(interleavedStereoInt16: trackA, isFirstTrack: true, isLastTrack: false)
        let crcB = RipVerificationService.computeAccurateRipCRCs(interleavedStereoInt16: trackB, isFirstTrack: true, isLastTrack: false)
        XCTAssertEqual(crcA.crcV1, crcB.crcV1)
        XCTAssertEqual(crcA.crcV2, crcB.crcV2)

        // Modifying a sample AFTER boundary must change both v1 and v2
        trackB[(5 * 588 + 10) * 2] = 7777
        let crcC = RipVerificationService.computeAccurateRipCRCs(interleavedStereoInt16: trackB, isFirstTrack: true, isLastTrack: false)
        XCTAssertNotEqual(crcA.crcV1, crcC.crcV1)
        XCTAssertNotEqual(crcA.crcV2, crcC.crcV2)
    }

    func testRipVerificationStrictOptInAndAccurateRipLookupOutcomes() async throws {
        let dir = try makeTempDir("accuraterip")
        let t1URL = dir.appendingPathComponent("01.wav")
        let t2URL = dir.appendingPathComponent("02.wav")
        let t3URL = dir.appendingPathComponent("03.wav")

        // 10 CD sectors each (5880 frames)
        try makeWAVFile(at: t1URL, sampleRate: 44_100, channels: 2, frameCount: 5_880, frequencyHz: 220)
        try makeWAVFile(at: t2URL, sampleRate: 44_100, channels: 2, frameCount: 5_880, frequencyHz: 440)
        try makeWAVFile(at: t3URL, sampleRate: 44_100, channels: 2, frameCount: 5_880, frequencyHz: 880)

        let mockHTTP = MockHTTPClient { _ in
            HTTPResponse(statusCode: 500)
        }
        let service = RipVerificationService(httpClient: mockHTTP)

        // 1. Default optInToNetworkLookup == false -> ZERO network requests!
        let localReport = try await service.verifyAlbum(trackURLs: [t1URL, t2URL, t3URL], optInToNetworkLookup: false)
        XCTAssertEqual(localReport.outcome, .localChecksumsOnly)
        XCTAssertFalse(localReport.usedNetworkLookup)
        XCTAssertEqual(mockHTTP.recordedRequests.count, 0)
        XCTAssertEqual(localReport.trackDetails.count, 3)
        XCTAssertTrue(localReport.trackDetails.allSatisfy(\.checksum.isRedBookCDDA))

        // Build a matching binary AccurateRip pressing response (using v2 for tracks 1 & 3 and v1 for track 2!)
        let matchingPressing = AccurateRipPressing(
            trackCount: 3,
            discID1: localReport.discID.discID1,
            discID2: localReport.discID.discID2,
            cddbDiscID: localReport.discID.cddbDiscID,
            tracks: [
                .init(confidence: 18, crc: localReport.trackDetails[0].checksum.crcV2, frame450CRC: 0),
                .init(confidence: 12, crc: localReport.trackDetails[1].checksum.crcV1, frame450CRC: 0),
                .init(confidence: 25, crc: localReport.trackDetails[2].checksum.crcV2, frame450CRC: 0)
            ]
        )
        let binaryPayload = RipVerificationService.serializeAccurateRipBinaryResponse([matchingPressing])

        // 2. Opt-in accurate match -> .accurate(confidence: 12) (min across tracks)
        mockHTTP.updateHandler { request in
            XCTAssertTrue(request.url?.path.contains("dBAR-003-") == true)
            return HTTPResponse(statusCode: 200, data: binaryPayload)
        }
        let accurateReport = try await service.verifyAlbum(trackURLs: [t1URL, t2URL, t3URL], optInToNetworkLookup: true)
        XCTAssertEqual(accurateReport.outcome, .accurate(confidence: 12))
        XCTAssertTrue(accurateReport.usedNetworkLookup)
        XCTAssertEqual(accurateReport.matchedPressingCount, 1)
        XCTAssertEqual(mockHTTP.recordedRequests.count, 1)

        // 3. Opt-in 404 -> .notInDatabase
        mockHTTP.updateHandler { _ in HTTPResponse(statusCode: 404) }
        let notFoundReport = try await service.verifyAlbum(trackURLs: [t1URL, t2URL, t3URL], optInToNetworkLookup: true)
        XCTAssertEqual(notFoundReport.outcome, .notInDatabase)

        // 4. Opt-in mismatch on Track 2 -> .mismatch(tracks: [2])
        let mismatchPressing = AccurateRipPressing(
            trackCount: 3,
            discID1: localReport.discID.discID1,
            discID2: localReport.discID.discID2,
            cddbDiscID: localReport.discID.cddbDiscID,
            tracks: [
                .init(confidence: 10, crc: localReport.trackDetails[0].checksum.crcV2, frame450CRC: 0),
                .init(confidence: 10, crc: 0xDEAD_BEEF, frame450CRC: 0),
                .init(confidence: 10, crc: localReport.trackDetails[2].checksum.crcV2, frame450CRC: 0)
            ]
        )
        let mismatchPayload = RipVerificationService.serializeAccurateRipBinaryResponse([mismatchPressing])
        mockHTTP.updateHandler { _ in HTTPResponse(statusCode: 200, data: mismatchPayload) }
        let mismatchReport = try await service.verifyAlbum(trackURLs: [t1URL, t2URL, t3URL], optInToNetworkLookup: true)
        XCTAssertEqual(mismatchReport.outcome, .mismatch(tracks: [2]))
    }

    func testOfflineEACAndXLDRipLogParsing() throws {
        let service = RipVerificationService()
        let dir = try makeTempDir("riplogs")

        // 1. Classic EAC log saved as UTF-16LE with BOM
        let eacText = """
        Exact Audio Copy V1.6 from 23. October 2020

        EAC extraction logfile from 14. March 2025, 19:22

        Miles Davis / Kind of Blue

        Used drive  : PIONEER BD-RW   BDR-XD07U   Adapter: 1  ID: 0
        Read mode   : Secure

        Track  1
             Track quality 100.0 %
             Test CRC A1B2C3D4
             Copy CRC A1B2C3D4
             Accurately ripped (confidence 48)  [12345678]  (AR v2)
             Copy OK

        Track  2
             Track quality 100.0 %
             Test CRC 11223344
             Copy CRC 11223344
             Accurately ripped (confidence 35)  [87654321]  (AR v2)
             Copy OK

        All tracks accurately ripped

        No errors occurred
        """
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(try XCTUnwrap(eacText.data(using: .utf16LittleEndian)))
        let eacURL = dir.appendingPathComponent("Miles Davis - Kind of Blue.log")
        try utf16Data.write(to: eacURL)

        let parsedEAC = try service.parseRipLog(at: eacURL)
        XCTAssertEqual(parsedEAC.tool, .eac)
        XCTAssertEqual(parsedEAC.albumTitle, "Miles Davis / Kind of Blue")
        XCTAssertEqual(parsedEAC.readMode, "Secure")
        XCTAssertTrue(parsedEAC.hasNoErrorsFooter)
        XCTAssertEqual(parsedEAC.tracks.count, 2)
        XCTAssertEqual(parsedEAC.tracks[0].crcMatched, true)
        XCTAssertEqual(parsedEAC.tracks[0].trackQualityPercent, 100.0)
        XCTAssertEqual(parsedEAC.outcome, .accurate(confidence: 35))
        XCTAssertTrue(parsedEAC.isCleanSecureRip)

        // 2. XLD log with a mismatched track
        let xldText = """
        X Lossless Decoder version 20240504 (157.0)

        XLD extraction logfile from 2025-05-01 12:00:00 +0000

        Radiohead / In Rainbows

        Used drive : HL-DT-ST DVDRW  GX50N (revision RR06)
        Ripper mode : XLD Secure Ripper

        Track 01
            CRC32 hash               : 99AABBCC
            CRC32 hash (test run)    : 99AABBCC
            AccurateRip v2 signature : 55667788
                ->Accurately ripped (v2, confidence 22/40)

        Track 02
            CRC32 hash               : DDEEFF00
            CRC32 hash (test run)    : DDEEFF00
            AccurateRip v2 signature : 00112233
                ->Rip may not be accurate (confidence 15).

        No errors occurred
        """
        let parsedXLD = service.parseRipLog(content: xldText, fileName: "xld.log")
        XCTAssertEqual(parsedXLD.tool, .xld)
        XCTAssertEqual(parsedXLD.albumTitle, "Radiohead / In Rainbows")
        XCTAssertEqual(parsedXLD.tracks.count, 2)
        XCTAssertEqual(parsedXLD.outcome, .mismatch(tracks: [2]))

        // 3. XLD log not present in AccurateRip database
        let xldNotFound = """
        X Lossless Decoder version 20240504 (157.0)

        Track 01
            CRC32 hash               : 12345678
            CRC32 hash (test run)    : 12345678
                ->Track not present in AccurateRip database

        No errors occurred
        """
        let parsedNotInDB = service.parseRipLog(content: xldNotFound)
        XCTAssertEqual(parsedNotInDB.tool, .xld)
        XCTAssertEqual(parsedNotInDB.outcome, .notInDatabase)
    }

    // MARK: - 5. Digital Booklet Discovery Tests

    func testDigitalBookletDiscoveryDeterministicOrderingAndFiltering() throws {
        let albumDir = try makeTempDir("booklets")
        let scansDir = albumDir.appendingPathComponent("Scans", isDirectory: true)
        try FileManager.default.createDirectory(at: scansDir, withIntermediateDirectories: true)

        // Create PDFs
        let pdfA = albumDir.appendingPathComponent("Digital Booklet - Kind of Blue.pdf")
        let pdfB = albumDir.appendingPathComponent("Liner Notes.pdf")
        try makeSamplePDF(at: pdfA, pageCount: 3)
        try makeSamplePDF(at: pdfB, pageCount: 1)

        // Create liner-note & booklet scans across PNG, JPG, TIFF, WebP
        let dummyImg = try makeTestImageData(width: 64, height: 64, format: .png)
        try dummyImg.write(to: albumDir.appendingPathComponent("booklet_10.png"))
        try dummyImg.write(to: albumDir.appendingPathComponent("booklet_2.png"))
        try dummyImg.write(to: albumDir.appendingPathComponent("liner_notes.jpg"))
        try dummyImg.write(to: albumDir.appendingPathComponent("inlay.tiff"))
        try dummyImg.write(to: albumDir.appendingPathComponent("tray.webp"))
        try dummyImg.write(to: albumDir.appendingPathComponent("back.jpg"))
        try dummyImg.write(to: albumDir.appendingPathComponent("cd1.png"))
        try dummyImg.write(to: scansDir.appendingPathComponent("scan_01.jpg"))

        // Create non-booklet files that must NOT be picked up
        try dummyImg.write(to: albumDir.appendingPathComponent("cover.jpg"))
        try dummyImg.write(to: albumDir.appendingPathComponent("folder.png"))
        try Data("audio".utf8).write(to: albumDir.appendingPathComponent("01 - So What.flac"))
        try Data("hidden".utf8).write(to: albumDir.appendingPathComponent("._booklet.pdf"))

        let result = DigitalBookletDiscovery.discover(in: albumDir)
        XCTAssertEqual(result.pdfBooklets.count, 2)
        XCTAssertEqual(result.imageScans.count, 8)
        XCTAssertEqual(result.assets.count, 10)

        // PDFs must appear strictly first in deterministic order
        XCTAssertTrue(result.assets[0].isPDF)
        XCTAssertTrue(result.assets[1].isPDF)
        XCTAssertEqual(result.assets[0].displayName, "Digital Booklet - Kind of Blue")
        XCTAssertEqual(result.assets[0].pageCount, 3)
        XCTAssertEqual(result.assets[1].displayName, "Liner Notes")
        XCTAssertEqual(result.assets[1].pageCount, 1)

        // Scans follow deterministically: booklet_2 BEFORE booklet_10 (natural sort!), then liner, inlay, tray, back, cd, scan
        let scanNames = result.imageScans.map(\.relativePath)
        XCTAssertEqual(scanNames, [
            "booklet_2.png",
            "booklet_10.png",
            "liner_notes.jpg",
            "inlay.tiff",
            "tray.webp",
            "back.jpg",
            "cd1.png",
            "Scans/scan_01.jpg"
        ])

        // Non-existent folder returns empty without error
        let missingResult = DigitalBookletDiscovery.discover(in: albumDir.appendingPathComponent("DoesNotExist"))
        XCTAssertTrue(missingResult.isEmpty)
    }
}
