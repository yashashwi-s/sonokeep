import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class HealthAndDuplicatesTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "HealthDupTests")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testLibraryHealthScannerAllEightCategoriesAndAutoFixes() throws {
        let albumDir = tempDir.appendingPathComponent("Album1", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let good1 = albumDir.appendingPathComponent("01.wav")
        let good2 = albumDir.appendingPathComponent("02.wav")
        let corruptURL = albumDir.appendingPathComponent("03_corrupt.wav")
        let missingURL = albumDir.appendingPathComponent("04_missing.wav")

        try TestAudioFixtures.writeSineWAV(to: good1, sampleRate: 44100, durationSeconds: 0.5)
        try TestAudioFixtures.writeSineWAV(to: good2, sampleRate: 96000, durationSeconds: 0.5)
        // Truncated WAV for corruptOrTruncated check
        let validBytes = try Data(contentsOf: good1)
        try Data(validBytes.prefix(128)).write(to: corruptURL)

        // Track 1: has low-res cover (200x200), missing albumArtist, album "Kind of Blue", track 1, 44.1kHz
        let t1 = Track(
            filePath: good1.path,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            artworkHash: "hash1",
            artworkWidth: 200,
            artworkHeight: 200,
            hasFrontCover: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: [],
            trackNumber: 1,
            discNumber: 1
        )
        // Track 2: missing artwork (sibling t1 has artwork!), variant album name "Kind Of Blue (Remaster)", numbering gap (track 3, skipping 2!), 96kHz mixed sample rate!
        let t2 = Track(
            filePath: good2.path,
            format: .wav,
            sampleRate: 96000,
            bitDepth: 24,
            hasFrontCover: false,
            title: "Freddie Freeloader",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: [],
            trackNumber: 3, // gap!
            discNumber: 1
        )
        // Track 3: corrupt on disk + variant album name in same directory
        let t3 = Track(
            filePath: corruptURL.path,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            hasFrontCover: false,
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue (Remaster)",
            albumArtists: [],
            trackNumber: 4,
            discNumber: 1
        )
        // Track 4: missing on disk while online!
        let t4 = Track(
            filePath: missingURL.path,
            isOffline: false,
            format: .wav,
            title: "All Blues",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 5,
            discNumber: 1
        )

        let allTracks = [t1, t2, t3, t4]
        let report = LibraryHealthScanner.scan(
            tracks: allTracks,
            options: HealthScanOptions(lowResThresholdPx: 500, checkDiskIntegrity: true, checkFileExistence: true)
        )

        let foundKinds = Set(report.issues.map(\.kind))
        XCTAssertTrue(foundKinds.contains(.missingArtwork), "Should detect missing artwork")
        XCTAssertTrue(foundKinds.contains(.lowResArtwork), "Should detect low-res artwork (<500px)")
        XCTAssertTrue(foundKinds.contains(.missingAlbumArtist), "Should detect missing album artist")
        XCTAssertTrue(foundKinds.contains(.inconsistentAlbumNames), "Should detect inconsistent album names in folder")
        XCTAssertTrue(foundKinds.contains(.numberingGaps), "Should detect numbering gaps")
        XCTAssertTrue(foundKinds.contains(.mixedSampleRates), "Should detect mixed sample rates in album")
        XCTAssertTrue(foundKinds.contains(.corruptOrTruncated), "Should detect corrupt/truncated WAV")
        XCTAssertTrue(foundKinds.contains(.movedOrMissingFiles), "Should detect missing file on disk")
        XCTAssertLessThan(report.healthScore, 90)
        XCTAssertGreaterThanOrEqual(report.healthScore, 0)

        // Verify sibling artwork candidate finder
        if let missingArtIssue = report.issues.first(where: { $0.kind == .missingArtwork && $0.canAutoFix }) {
            let candidates = LibraryHealthScanner.findSiblingArtworkCandidates(for: missingArtIssue, tracks: allTracks)
            XCTAssertEqual(candidates[t2.id], good1.path)
        } else {
            XCTFail("Expected auto-fixable missingArtwork issue with sibling donor")
        }

        // Verify auto-fix for missingAlbumArtist infers "Miles Davis"
        let missingAAIssue = try XCTUnwrap(report.issues.first { $0.kind == .missingAlbumArtist })
        let (fixedAA, aaPreview) = LibraryHealthScanner.previewAutoFix(issue: missingAAIssue, tracks: allTracks)
        XCTAssertGreaterThan(aaPreview.entries.count, 0)
        XCTAssertEqual(fixedAA.first(where: { $0.id == t1.id })?.albumArtists, ["Miles Davis"])

        // Verify auto-fix for numbering gaps renumbers sequentially
        let gapIssue = try XCTUnwrap(report.issues.first { $0.kind == .numberingGaps })
        let (fixedGaps, _) = LibraryHealthScanner.previewAutoFix(issue: gapIssue, tracks: allTracks)
        XCTAssertEqual(fixedGaps.compactMap(\.trackNumber), Array(1...fixedGaps.count))

        // Verify auto-fix for inconsistent album names unifies album title
        let incIssue = try XCTUnwrap(report.issues.first { $0.kind == .inconsistentAlbumNames })
        let (fixedInc, incPreview) = LibraryHealthScanner.previewAutoFix(issue: incIssue, tracks: allTracks)
        XCTAssertEqual(Set(fixedInc.map(\.album)).count, 1)
        XCTAssertGreaterThan(incPreview.entries.count, 0)
    }

    func testFileRelinkerMatchesByHashFingerprintAndMetadata() async throws {
        let searchRoot = tempDir.appendingPathComponent("NewHome", isDirectory: true)
        try FileManager.default.createDirectory(at: searchRoot, withIntermediateDirectories: true)

        // 1. Exact SHA-256 hash relink (file moved & renamed)
        let movedHashFile = searchRoot.appendingPathComponent("completely_renamed_hash.wav")
        try TestAudioFixtures.writeSineWAV(to: movedHashFile, frequenciesHz: [330, 495], amplitudeLinear: 0.4, durationSeconds: 1.0)
        let exactHash = try MetadataIO.computeFileSHA256(at: movedHashFile)
        let hashSize = Int64((try Data(contentsOf: movedHashFile)).count)
        let missingByHash = Track(
            filePath: tempDir.appendingPathComponent("OldDir/original_name.wav").path,
            fileSize: hashSize,
            fileHash: exactHash,
            title: "Hash Track"
        )

        // 2. Acoustic fingerprint relink (re-encoded to MP3 so SHA-256 & size differ completely!)
        let fpOrigWAV = tempDir.appendingPathComponent("fp_orig.wav")
        try TestAudioFixtures.writeSineWAV(to: fpOrigWAV, frequenciesHz: [261.63, 329.63, 392.0], amplitudeLinear: 0.5, durationSeconds: 2.0, modulateMelody: true)
        let origFP = try await AudioFingerprinter.fingerprint(for: fpOrigWAV)
        let movedMP3 = searchRoot.appendingPathComponent("reencoded_track.mp3")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: fpOrigWAV, outputURL: movedMP3, extraArgs: ["-c:a", "libmp3lame", "-b:a", "192k"])
        try FileManager.default.removeItem(at: fpOrigWAV)

        let missingByFP = Track(
            filePath: fpOrigWAV.path,
            audioFingerprint: origFP,
            title: "Fingerprint Track"
        )

        // 3. Size + Duration + Filename similarity relink
        let movedMetaFile = searchRoot.appendingPathComponent("01 - Autumn Leaves.wav")
        try TestAudioFixtures.writeSineWAV(to: movedMetaFile, frequenciesHz: [523.25], amplitudeLinear: 0.3, durationSeconds: 1.2)
        let metaSize = Int64((try Data(contentsOf: movedMetaFile)).count)
        let missingByMeta = Track(
            filePath: tempDir.appendingPathComponent("Gone/01 - Autumn Leaves.wav").path,
            fileSize: metaSize,
            durationSeconds: 1.2,
            title: "Autumn Leaves"
        )

        let relinked = await FileRelinker.relinkMissingTracks(
            missing: [missingByHash, missingByFP, missingByMeta],
            searchRoots: [searchRoot]
        )

        let byID = Dictionary(uniqueKeysWithValues: relinked.map { ($0.trackID, $0) })
        func canonical(_ path: String?) -> String? {
            path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        }
        XCTAssertEqual(canonical(byID[missingByHash.id]?.candidatePath), canonical(movedHashFile.path))
        XCTAssertEqual(byID[missingByHash.id]?.confidence, 1.0)

        XCTAssertEqual(canonical(byID[missingByFP.id]?.candidatePath), canonical(movedMP3.path))
        XCTAssertGreaterThanOrEqual(byID[missingByFP.id]?.confidence ?? 0, 0.85)

        XCTAssertEqual(canonical(byID[missingByMeta.id]?.candidatePath), canonical(movedMetaFile.path))
        XCTAssertGreaterThanOrEqual(byID[missingByMeta.id]?.confidence ?? 0, 0.65)
    }

    func testAudioFingerprinterAndDuplicateFinderAllModesAndKeepBest() async throws {
        // Generate two distinct musical melodies + one lossy MP3 copy of Melody A + one exact copy of Melody A
        let wavA1 = tempDir.appendingPathComponent("melodyA_hires.wav")
        let wavA2Exact = tempDir.appendingPathComponent("melodyA_exact_copy.wav")
        let mp3A = tempDir.appendingPathComponent("melodyA_lossy.mp3")
        let wavB = tempDir.appendingPathComponent("melodyB_different.wav")

        try TestAudioFixtures.writeSineWAV(to: wavA1, frequenciesHz: [261.63, 329.63, 392.0, 523.25], amplitudeLinear: 0.5, sampleRate: 44100, durationSeconds: 2.5, modulateMelody: true)
        try FileManager.default.copyItem(at: wavA1, to: wavA2Exact)
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wavA1, outputURL: mp3A, extraArgs: ["-c:a", "libmp3lame", "-b:a", "128k"])
        try TestAudioFixtures.writeSineWAV(to: wavB, frequenciesHz: [740.0, 1108.73, 1480.0], amplitudeLinear: 0.5, sampleRate: 44100, durationSeconds: 2.5, modulateMelody: false)

        let fpA1 = try await AudioFingerprinter.fingerprint(for: wavA1)
        let fpMP3 = try await AudioFingerprinter.fingerprint(for: mp3A)
        let fpB = try await AudioFingerprinter.fingerprint(for: wavB)

        let simSame = AudioFingerprinter.similarity(between: fpA1, and: fpMP3)
        let simDiff = AudioFingerprinter.similarity(between: fpA1, and: fpB)
        XCTAssertGreaterThan(simSame, 0.85, "WAV and its 128k MP3 encode should match acoustically (got \(simSame))")
        XCTAssertLessThan(simDiff, 0.78, "Unrelated melodies should have significantly lower similarity (got \(simDiff))")

        let hashA = try MetadataIO.computeFileSHA256(at: wavA1)
        let hashB = try MetadataIO.computeFileSHA256(at: wavB)

        let trackFLAC = Track(
            filePath: wavA1.path,
            fileSize: 500_000,
            fileHash: hashA,
            audioFingerprint: fpA1,
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            durationSeconds: 2.5,
            isLossless: true,
            isHiRes: true,
            artworkWidth: 1200,
            artworkHeight: 1200,
            hasFrontCover: true,
            title: "Blue Train",
            artists: ["John Coltrane"],
            album: "Blue Train",
            albumArtists: ["John Coltrane"],
            genres: ["Jazz"],
            trackNumber: 1,
            year: 1957,
            rating: 80,
            playCount: 10
        )
        let trackCopy = Track(
            filePath: wavA2Exact.path,
            fileSize: 500_000,
            fileHash: hashA,
            audioFingerprint: fpA1,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            durationSeconds: 2.5,
            isLossless: true,
            title: "Blue Train",
            artists: ["John Coltrane"]
        )
        let trackMP3 = Track(
            filePath: mp3A.path,
            fileSize: 40_000,
            fileHash: "mp3-hash",
            audioFingerprint: fpMP3,
            format: .mp3,
            sampleRate: 44100,
            bitrateKbps: 128,
            durationSeconds: 2.55,
            isLossless: false,
            title: "Blue Train (Remastered)",
            artists: ["John Coltrane"],
            rating: 100,
            playCount: 25,
            isLoved: true
        )
        let trackOther = Track(
            filePath: wavB.path,
            fileHash: hashB,
            audioFingerprint: fpB,
            format: .flac,
            durationSeconds: 2.5,
            isLossless: true,
            title: "Giant Steps",
            artists: ["John Coltrane"]
        )

        let tracks = [trackFLAC, trackCopy, trackMP3, trackOther]

        // 1. Exact hash duplicates
        let exactGroups = DuplicateFinder.findDuplicates(tracks: tracks, method: .exactHash)
        XCTAssertEqual(exactGroups.count, 1)
        XCTAssertEqual(Set(exactGroups[0].trackIDs), Set([trackFLAC.id, trackCopy.id]))
        XCTAssertEqual(exactGroups[0].recommendedKeepTrackID, trackFLAC.id)

        // 2. Acoustic fingerprint duplicates (groups FLAC + WAV copy + 128k MP3, excludes Giant Steps!)
        let fpGroups = DuplicateFinder.findDuplicates(tracks: tracks, method: .audioFingerprint, fingerprintThreshold: 0.85)
        XCTAssertEqual(fpGroups.count, 1)
        XCTAssertEqual(Set(fpGroups[0].trackIDs), Set([trackFLAC.id, trackCopy.id, trackMP3.id]))
        XCTAssertEqual(fpGroups[0].recommendedKeepTrackID, trackFLAC.id, "Hi-Res lossless FLAC with cover art must outscore 128k MP3")

        // 3. Fuzzy tag duplicates (strips "(Remastered)" suffix and checks <= 3s duration tolerance)
        let tagGroups = DuplicateFinder.findDuplicates(tracks: tracks, method: .tags)
        XCTAssertEqual(tagGroups.count, 1)
        XCTAssertEqual(Set(tagGroups[0].trackIDs), Set([trackFLAC.id, trackCopy.id, trackMP3.id]))

        // 4. Play stat merging into kept track
        let merged = DuplicateFinder.mergePlayStats(into: trackFLAC, from: [trackMP3, trackCopy])
        XCTAssertEqual(merged.rating, 100)
        XCTAssertEqual(merged.playCount, 35)
        XCTAssertTrue(merged.isLoved)
    }
}
