import XCTest
import SonoKeepTestSupport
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

        // Songs 1, 3 and 5 of an album: probably an incomplete album, so the numbers stay
        let gapIssue = try XCTUnwrap(report.issues.first { $0.kind == .numberingGaps })
        XCTAssertFalse(gapIssue.canAutoFix)
        XCTAssertEqual(gapIssue.severity, .info)

        // Verify auto-fix for inconsistent album names unifies album title
        let incIssue = try XCTUnwrap(report.issues.first { $0.kind == .inconsistentAlbumNames })
        let (fixedInc, incPreview) = LibraryHealthScanner.previewAutoFix(issue: incIssue, tracks: allTracks)
        XCTAssertEqual(Set(fixedInc.map(\.album)).count, 1)
        XCTAssertGreaterThan(incPreview.entries.count, 0)
    }

    // MARK: Fixes must never damage good tags

    private func song(
        _ path: String, _ artist: String, _ album: String, _ number: Int? = nil, title: String? = nil, albumArtist: String? = nil,
        cover: Bool = true
    ) -> Track {
        var track = Track(filePath: "/Music/\(path).flac", title: title ?? path)
        track.artists = [artist]
        track.album = album
        track.trackNumber = number
        track.albumArtists = albumArtist.map { [$0] } ?? []
        track.hasFrontCover = cover
        return track
    }

    private func issues(_ kind: LibraryHealthIssueKind, _ songs: [Track]) -> [LibraryHealthIssue] {
        LibraryHealthScanner.scan(tracks: songs, options: HealthScanOptions(checkDiskIntegrity: false, checkFileExistence: false))
            .issues.filter { $0.kind == kind }
    }

    func testDifferentAlbumsInOneFolderAreNotCalledSpellings() {
        let albums = ["Led Zeppelin", "Led Zeppelin II", "Led Zeppelin III", "Led Zeppelin IV", "Volume 1", "Volume 2", "Thriller", "Thriller Live",
                      "Blue Train", "Blue Rain", "Best Of 1990", "Best Of 1991", "+", "÷", "=", "Greatest Hits", "Greatest Hits II"]
        // All in one folder, once with full albums and once with a single song of each
        for count in [3, 1] {
            let songs = albums.enumerated().flatMap { place, album in
                (0..<count).map { song("Rock/\(album) \($0)", "Artist", album, count == 1 ? place + 1 : $0 + 1) }
            }
            XCTAssertEqual(issues(.inconsistentAlbumNames, songs).map(\.detail), [])
        }
    }

    func testSpellingsOfOneAlbumAreFoundAndOnlyTheirSongsChange() throws {
        let songs = [
            song("Mix/1", "Miles Davis", "Kind of Blue", 1), song("Mix/2", "Miles Davis", "Kind of Blue", 2),
            song("Mix/3", "Miles Davis", "Kind of Bleu", 3), song("Mix/4", "Miles Davis", "Kind of Blue (2011 Remaster)", 4),
            song("Mix/5", "Miles Davis", "KIND OF BLUE", 5),
            song("Mix/6", "Miles Davis", "Bitches Brew", 1), song("Mix/7", "Nina Simone", "Pastel Blues", 1)
        ]
        let found = issues(.inconsistentAlbumNames, songs)
        let wide = try XCTUnwrap(found.max { $0.trackIDs.count < $1.trackIDs.count })
        XCTAssertEqual(Set(wide.trackIDs), Set(songs.prefix(5).map(\.id)))
        let fixed = LibraryHealthScanner.previewAutoFix(issue: wide, tracks: songs).updatedTracks
        XCTAssertEqual(Set(fixed.map(\.album)), ["Kind of Blue"])
        XCTAssertEqual(fixed.count, 5)
    }

    func testMissingTrackNumbersAreFilledWithoutTouchingTheOthers() throws {
        let songs = [song("A/a", "X", "Y", 1), song("A/b", "X", "Y"), song("A/c", "X", "Y", 3), song("A/d", "X", "Y"), song("A/07 e", "X", "Y")]
        let issue = try XCTUnwrap(issues(.numberingGaps, songs).first)
        XCTAssertTrue(issue.canAutoFix)
        let fixed = LibraryHealthScanner.previewAutoFix(issue: issue, tracks: songs)
        XCTAssertEqual(songs.map { song in fixed.updatedTracks.first { $0.id == song.id }?.trackNumber }, [1, 2, 3, 4, 7])
        XCTAssertEqual(fixed.preview.entries.count, 3)
    }

    func testTwoDiscsWithoutDiscNumbersAreNotRenumbered() throws {
        let twice = [song("D/1", "X", "Y", 1), song("D/2", "X", "Y", 2), song("E/1", "X", "Y", 1, title: "Other"), song("E/2", "X", "Y", 2, title: "More")]
        let issue = try XCTUnwrap(issues(.numberingGaps, twice).first)
        XCTAssertFalse(issue.canAutoFix)
        // An MP3 next to the FLAC is no numbering fault
        let copies = [song("D/1", "X", "Y", 1, title: "One"), song("D/2", "X", "Y", 2, title: "Two"), song("E/1", "X", "Y", 1, title: "One")]
        XCTAssertEqual(issues(.numberingGaps, copies), [])
    }

    func testTrackNumbersInFileNames() {
        let expected: [String: Int?] = [
            "07 Title": 7, "7. Title": 7, "2-07 Title": 7, "07 - Title": 7, "07_Title": 7,
            "99 Problems": 99, "1999": nil, "50ft Queenie": nil, "Title 07": nil, "2001 Odyssey": nil, "00 Intro": nil
        ]
        for (name, number) in expected { XCTAssertEqual(LibraryHealthScanner.numberInFileName("/Music/\(name).flac"), number, name) }
    }

    func testGuestsDoNotMakeAnAlbumVariousArtists() throws {
        let songs = [
            song("K/1", "Kanye West", "Graduation", 1), song("K/2", "Kanye West feat. T-Pain", "Graduation", 2),
            song("F/1", "Queen", "Greatest Hits", 1), song("F/2", "Queen", "Greatest Hits", 2),
            song("F/3", "ABBA", "Greatest Hits", 1), song("F/4", "ABBA", "Greatest Hits", 2, albumArtist: "ABBA"),
            song("N/1", "One", "Now 50", 1), song("N/2", "Two", "Now 50", 2)
        ]
        let fixed = LibraryHealthScanner.previewFixMissingAlbumArtist(tracks: songs).updatedTracks
        XCTAssertEqual(fixed.map { $0.albumArtists.first }, [
            "Kanye West", "Kanye West", "Queen", "Queen", "ABBA", "ABBA", "Various Artists", "Various Artists"
        ])
        XCTAssertEqual(fixed.map(\.isCompilation), [false, false, false, false, false, false, true, true])
    }

    func testCoversComeFromTheSameAlbumOnly() {
        let songs = [
            song("Loose/1", "Queen", "Greatest Hits"), song("Loose/2", "ABBA", "Arrival", cover: false),
            song("Loose/3", "Queen feat. Guest", "Greatest Hits", cover: false), song("Loose/4", "Someone Else", "Greatest Hits", cover: false)
        ]
        let found = issues(.missingArtwork, songs)
        XCTAssertEqual(found.first { $0.canAutoFix }?.trackIDs, [songs[2].id, songs[3].id])
        XCTAssertEqual(found.first { !$0.canAutoFix }?.trackIDs, [songs[1].id])
        for issue in found where issue.canAutoFix {
            XCTAssertEqual(LibraryHealthScanner.findSiblingArtworkCandidates(for: issue, tracks: songs)[songs[2].id], songs[0].filePath)
        }
    }

    func testALargeLibraryWithIncompleteAlbumsStaysHealthyAndIsCheckedQuickly() {
        // 20,000 songs in one folder: 2,000 albums, every tenth without its first song
        let songs = (0..<20_000).map { index in
            let album = index / 10
            var track = song("All/\(index)", "Artist \(album % 700)", "Album \(album)", index % 10 + (album % 10 == 0 ? 2 : 1), albumArtist: "Artist \(album % 700)")
            track.hasFrontCover = index % 3 == 0
            return track
        }
        let start = ContinuousClock.now
        let report = LibraryHealthScanner.scan(tracks: songs, options: HealthScanOptions(checkDiskIntegrity: false, checkFileExistence: false))
        let seconds = Double(start.duration(to: .now).components.seconds)
        XCTAssertGreaterThan(report.healthScore, 60)
        XCTAssertEqual(report.issues.filter { $0.kind == .numberingGaps }.count, 200)
        XCTAssertLessThan(seconds, timeLimit(30))
        print("[health] 20,000 songs in one folder: \(start.duration(to: .now))")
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
