import CoreGraphics
import AVFoundation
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

    func testOnly16BitFilesCountAsCopiesOfACD() throws {
        let folder = try makeTempDir("bits")
        for (codec, name) in [(kAudioFormatFLAC, "flac"), (kAudioFormatAppleLossless, "m4a")] {
            for bits in [16, 24] {
                let url = folder.appendingPathComponent("\(bits).\(name)")
                try {
                    let file = try AVAudioFile(forWriting: url, settings: [
                        AVFormatIDKey: codec, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: bits
                    ], commonFormat: bits == 16 ? .pcmFormatInt16 : .pcmFormatInt32, interleaved: true)
                    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
                    buffer.frameLength = 44_100
                    for n in 0..<88_200 {
                        let value = sin(Double(n) * 0.05) * 0.3
                        if bits == 16 { buffer.int16ChannelData![0][n] = Int16(value * 32_767) }
                        else { buffer.int32ChannelData![0][n] = Int32(value * 2_147_483_647) }
                    }
                    try file.write(from: buffer)
                }()
                let checksum = try RipVerificationService().computeTrackChecksum(at: url, trackNumber: 1, isFirstTrack: true, isLastTrack: true)
                XCTAssertEqual(checksum.isRedBookCDDA, bits == 16, "\(bits)-bit \(name)")
            }
        }
    }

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

        // 5. The login page of a hotel answers instead: neither a mismatch nor "not in the database"
        mockHTTP.updateHandler { _ in HTTPResponse(statusCode: 200, data: Data(("<html>" + String(repeating: "Sign in ", count: 400)).utf8)) }
        do {
            let report = try await service.verifyAlbum(trackURLs: [t1URL, t2URL, t3URL], optInToNetworkLookup: true)
            XCTFail("A web page was read as an answer: \(report.outcome)")
        } catch let error as SonoKeepError {
            guard case .networkError = error else { return XCTFail("\(error)") }
        }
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

    /// A disc copied as one file lists its results in a summary instead of a section for each track.
    func testRipLogsOfWholeDiscsAreRead() {
        let service = RipVerificationService()
        let eac = service.parseRipLog(content: """
        Exact Audio Copy V1.6 from 23. October 2020

        EAC extraction logfile from 2. May 2025, 12:00

        Nina Simone / Pastel Blues

        Used drive  : PLEXTOR DVDR   PX-716A   Adapter: 0  ID: 1

        Range status and errors

        Selected range

             Peak level 97.7 %
             Range quality 100.0 %
             Test CRC 1234ABCD
             Copy CRC 1234ABCD
             Copy OK

        No errors occurred

        AccurateRip summary

        Track  1  accurately ripped (confidence 7)  [AB12CD34]  (AR v2)
        Track  2  accurately ripped (confidence 5)  [AB12CD35]  (AR v2)
        Track  3  not present in database

        End of status report
        """)
        XCTAssertEqual(eac.tracks.map(\.trackNumber), [1, 2, 3])
        XCTAssertEqual(eac.outcome, .accurate(confidence: 5))
        XCTAssertEqual(eac.tracks[0].accurateRipCRC, "AB12CD34")

        let xld = service.parseRipLog(content: """
        X Lossless Decoder version 20240504 (157.0)

        AccurateRip Summary (DiscID: 0010f8e3-00a0b4d4-8b0a600b)
            Track 01 : OK (v1+v2, confidence 12+34/56)
            Track 02 : NG (total 8 submissions)
        """)
        XCTAssertEqual(xld.tracks[0].accurateRipState, .accurate(confidence: 46, version: 2))
        XCTAssertEqual(xld.outcome, .mismatch(tracks: [2]))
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
