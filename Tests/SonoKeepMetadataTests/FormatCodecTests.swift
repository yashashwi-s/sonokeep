import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class FormatCodecTests: XCTestCase {

    private var tempDir: URL!
    private var baseWAV: URL!
    private var frontCover: EmbeddedArtwork!
    private var backCover: EmbeddedArtwork!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "FormatCodecTests")
        baseWAV = tempDir.appendingPathComponent("source.wav")
        try TestAudioFixtures.writeSineWAV(to: baseWAV, frequenciesHz: [440, 660], amplitudeLinear: 0.4, sampleRate: 44100, channels: 2, durationSeconds: 1.0)

        let frontJPEG = try TestAudioFixtures.makeTestImage(width: 600, height: 600, format: .jpeg, red: 0.8, green: 0.2, blue: 0.1)
        let backPNG = try TestAudioFixtures.makeTestImage(width: 400, height: 400, format: .png, red: 0.1, green: 0.7, blue: 0.3)

        frontCover = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", description: "Front Cover", width: 600, height: 600, data: frontJPEG)
        backCover = EmbeddedArtwork(kind: .backCover, mimeType: "image/png", description: "Back Cover", width: 400, height: 400, data: backPNG)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// A frame this app cannot read stays as it is, together with the note that its bytes are unsynchronised.
    func testACompressedFrameOfAnUnsynchronisedTagStaysReadable() throws {
        let secret = Data([0, 0, 0, 9, 0x78, 0xFF, 0x00, 0xE1, 0x33, 0xFF, 0x00, 0x00])
        func frame(_ id: String, _ flags: UInt8, _ payload: Data) -> Data {
            Data(id.utf8) + Data([0, 0, 0, UInt8(payload.count), 0, flags]) + payload
        }
        // Only the head of the tag says that it is unsynchronised.
        let body = frame("TIT2", 0, Data([3]) + Data("Old".utf8)) + frame("XYZW", 0x09, secret) + Data(count: 40)
        let file = Data("ID3".utf8) + Data([4, 0, 0x80, 0, 0, 0, UInt8(body.count)]) + body + Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413)
        let url = tempDir.appendingPathComponent("unsync.mp3")
        try file.write(to: url)
        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(track.title, "Old")
        track.title = "New"
        track.userEditedFields = ["title"]
        try MetadataIO.writeUserEdits(of: track, intoCopyAt: url)
        let written = try Data(contentsOf: url)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "New")
        let place = try XCTUnwrap(written.range(of: Data("XYZW".utf8)))
        XCTAssertEqual(written[5] & 0x80, 0)
        XCTAssertEqual(Data(written[(place.upperBound + 6)..<(place.upperBound + 6 + secret.count)]), secret)
        XCTAssertEqual(written[place.upperBound + 5], 0x0B)
    }

    // MARK: - Rich Metadata Round-Trip Assertions

    private func assertRichTrackRoundTrip(
        original expected: Track,
        readBack actual: Track,
        artworks: [EmbeddedArtwork],
        expectTwoCovers: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.title, expected.title, file: file, line: line)
        XCTAssertEqual(actual.artists, expected.artists, file: file, line: line)
        XCTAssertEqual(actual.album, expected.album, file: file, line: line)
        XCTAssertEqual(actual.albumArtists, expected.albumArtists, file: file, line: line)
        XCTAssertEqual(actual.genres, expected.genres, file: file, line: line)
        XCTAssertEqual(actual.trackNumber, expected.trackNumber, file: file, line: line)
        XCTAssertEqual(actual.trackTotal, expected.trackTotal, file: file, line: line)
        XCTAssertEqual(actual.discNumber, expected.discNumber, file: file, line: line)
        XCTAssertEqual(actual.discTotal, expected.discTotal, file: file, line: line)
        XCTAssertEqual(actual.year, expected.year, file: file, line: line)
        XCTAssertEqual(actual.originalYear, expected.originalYear, file: file, line: line)
        XCTAssertEqual(actual.comment, expected.comment, file: file, line: line)
        XCTAssertEqual(actual.grouping, expected.grouping, file: file, line: line)
        XCTAssertEqual(actual.copyright, expected.copyright, file: file, line: line)
        XCTAssertEqual(actual.isrc, expected.isrc, file: file, line: line)
        XCTAssertEqual(actual.barcode, expected.barcode, file: file, line: line)
        XCTAssertEqual(actual.catalogNumber, expected.catalogNumber, file: file, line: line)
        XCTAssertEqual(actual.recordLabel, expected.recordLabel, file: file, line: line)
        XCTAssertEqual(actual.bpm, expected.bpm, file: file, line: line)
        XCTAssertEqual(actual.musicalKey, expected.musicalKey, file: file, line: line)
        XCTAssertEqual(actual.isCompilation, expected.isCompilation, file: file, line: line)
        XCTAssertEqual(actual.isGapless, expected.isGapless, file: file, line: line)

        // Sort tags
        XCTAssertEqual(actual.sortTitle, expected.sortTitle, file: file, line: line)
        XCTAssertEqual(actual.sortArtist, expected.sortArtist, file: file, line: line)
        XCTAssertEqual(actual.sortAlbum, expected.sortAlbum, file: file, line: line)
        XCTAssertEqual(actual.sortAlbumArtist, expected.sortAlbumArtist, file: file, line: line)
        XCTAssertEqual(actual.sortComposer, expected.sortComposer, file: file, line: line)

        // Classical
        XCTAssertEqual(actual.composers, expected.composers, file: file, line: line)
        XCTAssertEqual(actual.work, expected.work, file: file, line: line)
        XCTAssertEqual(actual.movement, expected.movement, file: file, line: line)
        XCTAssertEqual(actual.movementNumber, expected.movementNumber, file: file, line: line)
        XCTAssertEqual(actual.movementTotal, expected.movementTotal, file: file, line: line)
        XCTAssertEqual(actual.conductors, expected.conductors, file: file, line: line)
        XCTAssertEqual(actual.performers, expected.performers, file: file, line: line)
        XCTAssertEqual(actual.orchestra, expected.orchestra, file: file, line: line)

        // Moods, styles & custom fields
        XCTAssertEqual(actual.moods, expected.moods, file: file, line: line)
        XCTAssertEqual(actual.styles, expected.styles, file: file, line: line)
        XCTAssertEqual(actual.customFields["EDITION"], expected.customFields["EDITION"], file: file, line: line)
        XCTAssertEqual(actual.customFields["DYNAMIC_RANGE"], expected.customFields["DYNAMIC_RANGE"], file: file, line: line)

        // ReplayGain
        XCTAssertEqual(actual.replayGainTrackDb ?? 0, expected.replayGainTrackDb ?? 0, accuracy: 0.02, file: file, line: line)
        XCTAssertEqual(actual.replayGainTrackPeak ?? 0, expected.replayGainTrackPeak ?? 0, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(actual.replayGainAlbumDb ?? 0, expected.replayGainAlbumDb ?? 0, accuracy: 0.02, file: file, line: line)
        XCTAssertEqual(actual.replayGainAlbumPeak ?? 0, expected.replayGainAlbumPeak ?? 0, accuracy: 0.0001, file: file, line: line)

        // External IDs & play stats
        XCTAssertEqual(actual.musicBrainzTrackID, expected.musicBrainzTrackID, file: file, line: line)
        XCTAssertEqual(actual.musicBrainzRecordingID, expected.musicBrainzRecordingID, file: file, line: line)
        XCTAssertEqual(actual.musicBrainzReleaseID, expected.musicBrainzReleaseID, file: file, line: line)
        XCTAssertEqual(actual.musicBrainzArtistID, expected.musicBrainzArtistID, file: file, line: line)
        XCTAssertEqual(actual.discogsReleaseID, expected.discogsReleaseID, file: file, line: line)
        XCTAssertEqual(actual.rating, expected.rating, file: file, line: line)
        XCTAssertEqual(actual.playCount, expected.playCount, file: file, line: line)
        XCTAssertEqual(actual.skipCount, expected.skipCount, file: file, line: line)
        XCTAssertEqual(actual.isLoved, expected.isLoved, file: file, line: line)

        // Lyrics
        XCTAssertEqual(actual.lyricsPlain, expected.lyricsPlain, file: file, line: line)
        XCTAssertNotNil(actual.lyricsSyncedLRC, file: file, line: line)
        let syncedLines = LyricsData(syncedLRC: actual.lyricsSyncedLRC).parsedSyncedLines
        XCTAssertEqual(syncedLines.count, 2, file: file, line: line)
        XCTAssertEqual(syncedLines[0].text, "Line one of lyrics", file: file, line: line)
        XCTAssertEqual(syncedLines[1].timestampSeconds, 5.5, accuracy: 0.05, file: file, line: line)

        // Embedded artwork
        XCTAssertTrue(actual.hasFrontCover, file: file, line: line)
        XCTAssertEqual(actual.artworkWidth, 600, file: file, line: line)
        XCTAssertEqual(actual.artworkHeight, 600, file: file, line: line)
        if expectTwoCovers {
            XCTAssertEqual(artworks.count, 2, file: file, line: line)
            XCTAssertTrue(actual.hasBackCover, file: file, line: line)
        }
    }

    // MARK: - Format Round-Trip Tests

    func testMP3ID3v24RoundTripAndPlayability() throws {
        let mp3URL = tempDir.appendingPathComponent("test.mp3")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: mp3URL, extraArgs: ["-c:a", "libmp3lame", "-b:a", "192k"])

        let rich = TestAudioFixtures.makeRichTrack(filePath: mp3URL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test MP3")

        let (readBack, artworks) = try MetadataIO.readTrack(at: mp3URL)
        XCTAssertEqual(readBack.format, .mp3)
        XCTAssertTrue(readBack.tagTypes.contains(.id3v24))
        XCTAssertEqual(readBack.sampleRate, 44100)
        XCTAssertEqual(readBack.channels, 2)
        XCTAssertGreaterThan(readBack.durationSeconds, 0.8)
        XCTAssertFalse(readBack.isCorrupt)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)
        try TestAudioFixtures.assertValidWithFFprobe(url: mp3URL)
    }

    func testFLACVorbisRoundTripAndInPlacePaddingWrite() throws {
        let flacURL = tempDir.appendingPathComponent("test.flac")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: flacURL, extraArgs: ["-c:a", "flac"])

        let rich = TestAudioFixtures.makeRichTrack(filePath: flacURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test FLAC")

        let (readBack, artworks) = try MetadataIO.readTrack(at: flacURL)
        XCTAssertEqual(readBack.format, .flac)
        XCTAssertTrue(readBack.isLossless)
        XCTAssertEqual(readBack.sampleRate, 44100)
        XCTAssertEqual(readBack.bitDepth, 16)
        XCTAssertEqual(readBack.channels, 2)
        XCTAssertFalse(readBack.isCorrupt)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)

        // Now test FLAC in-place padding rewrite (shorter edit fits within the 4KB padding!)
        var updated = readBack
        updated.title = "In-Place Updated Title"
        let didWriteInPlace = try FLACVorbisCodec.writeFLACInPlaceIfPossible(at: flacURL, track: updated, artworks: artworks)
        XCTAssertTrue(didWriteInPlace, "Small FLAC tag edit should fit in existing 4KB padding block and write in-place")

        let (afterInPlace, _) = try MetadataIO.readTrack(at: flacURL)
        XCTAssertEqual(afterInPlace.title, "In-Place Updated Title")
        XCTAssertFalse(afterInPlace.isCorrupt)
        try TestAudioFixtures.assertValidWithFFprobe(url: flacURL)
    }

    func testM4AAACFaststartMoovBeforeMdatRoundTrip() throws {
        // Specifically place moov BEFORE mdat (-movflags +faststart) to prove stco chunk offsets shift properly!
        let m4aURL = tempDir.appendingPathComponent("faststart.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: m4aURL,
            extraArgs: ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        )

        let rich = TestAudioFixtures.makeRichTrack(filePath: m4aURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test M4A Faststart")

        let (readBack, artworks) = try MetadataIO.readTrack(at: m4aURL)
        XCTAssertEqual(readBack.format, .aac)
        XCTAssertFalse(readBack.isLossless)
        XCTAssertTrue(readBack.tagTypes.contains(.mp4))
        XCTAssertEqual(readBack.sampleRate, 44100)
        XCTAssertFalse(readBack.isCorrupt)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)
        try TestAudioFixtures.assertValidWithFFprobe(url: m4aURL)
    }

    func testM4AALACHiResLosslessRoundTrip() throws {
        let hiResWAV = tempDir.appendingPathComponent("hires96.wav")
        try TestAudioFixtures.writeSineWAV(to: hiResWAV, frequenciesHz: [440], sampleRate: 96000, channels: 2, durationSeconds: 0.6)
        let alacURL = tempDir.appendingPathComponent("hires.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: hiResWAV,
            outputURL: alacURL,
            extraArgs: ["-c:a", "alac", "-sample_fmt", "s32p", "-movflags", "+faststart"]
        )

        let rich = TestAudioFixtures.makeRichTrack(filePath: alacURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test ALAC")

        let (readBack, artworks) = try MetadataIO.readTrack(at: alacURL)
        XCTAssertEqual(readBack.format, .alac)
        XCTAssertTrue(readBack.isLossless)
        XCTAssertTrue(readBack.isHiRes)
        XCTAssertEqual(readBack.sampleRate, 96000)
        XCTAssertGreaterThanOrEqual(readBack.bitDepth, 24)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)
        try TestAudioFixtures.assertValidWithFFprobe(url: alacURL)
    }

    func testOggVorbisMultiPageArtworkRoundTrip() throws {
        let oggURL = tempDir.appendingPathComponent("test.ogg")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: oggURL,
            extraArgs: ["-c:a", "vorbis", "-strict", "-2", "-b:a", "192k"]
        )

        let rich = TestAudioFixtures.makeRichTrack(filePath: oggURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test Ogg")

        let (readBack, artworks) = try MetadataIO.readTrack(at: oggURL)
        XCTAssertEqual(readBack.format, .ogg)
        XCTAssertEqual(readBack.sampleRate, 44100)
        XCTAssertGreaterThan(readBack.durationSeconds, 0.8)
        XCTAssertFalse(readBack.isCorrupt)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)
        try TestAudioFixtures.assertValidWithFFprobe(url: oggURL)
    }

    func testOggOpusRoundTrip() throws {
        let opusURL = tempDir.appendingPathComponent("test.opus")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: opusURL,
            extraArgs: ["-c:a", "libopus", "-b:a", "128k"]
        )

        let rich = TestAudioFixtures.makeRichTrack(filePath: opusURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(rich, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test Opus")

        let (readBack, artworks) = try MetadataIO.readTrack(at: opusURL)
        XCTAssertEqual(readBack.format, .opus)
        XCTAssertEqual(readBack.channels, 2)
        XCTAssertGreaterThan(readBack.durationSeconds, 0.8)
        XCTAssertFalse(readBack.isCorrupt)
        assertRichTrackRoundTrip(original: rich, readBack: readBack, artworks: artworks)
        try TestAudioFixtures.assertValidWithFFprobe(url: opusURL)
    }

    /// ID3v2.3 keeps lists as one text with semicolons, but these fields are no lists.
    func testSingleValuesInID3v23KeepTheirSemicolons() throws {
        var track = Track(filePath: "/song.mp3", format: .mp3, title: "Song")
        track.catalogNumber = "ABC 1; second pressing"
        track.barcode = "0123; 4567"
        track.work = "Mass; for choir"
        track.orchestra = "Strings; winds"
        track.moods = ["Calm", "Warm"]
        let tag = ID3TagCodec.updateID3v2(existingTags: [], previous: nil, track: track, artworks: [], version: .v23, paddingBytes: 0)
        var read = Track(filePath: "/song.mp3", format: .mp3, title: "")
        var artworks: [EmbeddedArtwork] = []
        try ID3TagCodec.parseID3v2(data: tag, into: &read, artworks: &artworks)
        XCTAssertEqual(read.catalogNumber, track.catalogNumber)
        XCTAssertEqual(read.barcode, track.barcode)
        XCTAssertEqual(read.work, track.work)
        XCTAssertNil(read.grouping, "The work is not a grouping")
        XCTAssertEqual(read.orchestra, track.orchestra)
        XCTAssertEqual(read.moods, track.moods)
    }

    func testAZeroByteAtTheEndOfAnAIFFTextIsNotPartOfIt() throws {
        func chunk(_ id: String, _ payload: Data) -> Data {
            Data(id.utf8) + TestAudioFixtures.uint32BE(UInt32(payload.count)) + payload + Data(count: payload.count % 2)
        }
        let common = Data([0, 1, 0, 0, 0, 1, 0, 16, 0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])
        let body = Data("AIFF".utf8) + chunk("COMM", common) + chunk("NAME", Data("A song\0\0".utf8)) + chunk("AUTH", Data("Someone\0".utf8))
            + chunk("SSND", Data(count: 10))
        let track = try RIFFAndDSDCodec.readAIFF(
            data: Data("FORM".utf8) + TestAudioFixtures.uint32BE(UInt32(body.count)) + body, url: URL(fileURLWithPath: "/song.aiff")
        ).track
        XCTAssertEqual(track.title, "A song")
        XCTAssertEqual(track.artists, ["Someone"])
    }

    func testWAVAndAIFFID3RoundTrip() throws {
        // WAV
        let wavURL = tempDir.appendingPathComponent("roundtrip.wav")
        try FileManager.default.copyItem(at: baseWAV, to: wavURL)
        let richWav = TestAudioFixtures.makeRichTrack(filePath: wavURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(richWav, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test WAV")

        let (readWav, wavArt) = try MetadataIO.readTrack(at: wavURL)
        XCTAssertEqual(readWav.format, .wav)
        XCTAssertTrue(readWav.isLossless)
        XCTAssertEqual(readWav.sampleRate, 44100)
        XCTAssertEqual(readWav.bitDepth, 16)
        XCTAssertFalse(readWav.isCorrupt)
        assertRichTrackRoundTrip(original: richWav, readBack: readWav, artworks: wavArt)
        try TestAudioFixtures.assertValidWithFFprobe(url: wavURL)

        // AIFF
        let aiffURL = tempDir.appendingPathComponent("roundtrip.aiff")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: aiffURL, extraArgs: ["-c:a", "pcm_s16be"])
        let richAiff = TestAudioFixtures.makeRichTrack(filePath: aiffURL.path)
        _ = try writer.writeTrack(richAiff, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test AIFF")

        let (readAiff, aiffArt) = try MetadataIO.readTrack(at: aiffURL)
        XCTAssertEqual(readAiff.format, .aiff)
        XCTAssertTrue(readAiff.isLossless)
        XCTAssertEqual(readAiff.sampleRate, 44100)
        XCTAssertEqual(readAiff.bitDepth, 16)
        XCTAssertEqual(readAiff.durationSeconds, 1.0, accuracy: 0.05)
        XCTAssertFalse(readAiff.isCorrupt)
        assertRichTrackRoundTrip(original: richAiff, readBack: readAiff, artworks: aiffArt)
        try TestAudioFixtures.assertValidWithFFprobe(url: aiffURL)
    }

    func testWavPackAndMonkeyAudioAPEv2RoundTrip() throws {
        // Real WavPack via ffmpeg
        let wvURL = tempDir.appendingPathComponent("test.wv")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: wvURL, extraArgs: ["-c:a", "wavpack"])

        let richWV = TestAudioFixtures.makeRichTrack(filePath: wvURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(richWV, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test WavPack")

        let (readWV, wvArt) = try MetadataIO.readTrack(at: wvURL)
        XCTAssertEqual(readWV.format, .wavpack)
        XCTAssertTrue(readWV.isLossless)
        XCTAssertTrue(readWV.tagTypes.contains(.apev2))
        XCTAssertEqual(readWV.sampleRate, 44100)
        XCTAssertEqual(readWV.bitDepth, 16)
        assertRichTrackRoundTrip(original: richWV, readBack: readWV, artworks: wvArt)
        try TestAudioFixtures.assertValidWithFFprobe(url: wvURL)

        // Synthetic Monkey's Audio (.ape) header + APEv2 roundtrip
        let apeURL = tempDir.appendingPathComponent("test.ape")
        try TestAudioFixtures.writeSyntheticAPE(to: apeURL, sampleRate: 96000, bitDepth: 24, channels: 2)
        let richAPE = TestAudioFixtures.makeRichTrack(filePath: apeURL.path)
        _ = try writer.writeTrack(richAPE, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test APE")

        let (readAPE, apeArt) = try MetadataIO.readTrack(at: apeURL)
        XCTAssertEqual(readAPE.format, .ape)
        XCTAssertTrue(readAPE.isLossless)
        XCTAssertTrue(readAPE.isHiRes)
        XCTAssertEqual(readAPE.sampleRate, 96000)
        XCTAssertEqual(readAPE.bitDepth, 24)
        assertRichTrackRoundTrip(original: richAPE, readBack: readAPE, artworks: apeArt)
    }

    func testDSFRoundTripAndDFFAndWMARead() throws {
        // DSF full read + ID3v2 write roundtrip
        let dsfURL = tempDir.appendingPathComponent("audiophile.dsf")
        try TestAudioFixtures.writeSyntheticDSF(to: dsfURL)

        let richDSF = TestAudioFixtures.makeRichTrack(filePath: dsfURL.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        _ = try writer.writeTrack(richDSF, artworks: [frontCover, backCover], policy: .canWriteTags, operationName: "Test DSF")

        let (readDSF, dsfArt) = try MetadataIO.readTrack(at: dsfURL)
        XCTAssertEqual(readDSF.format, .dsf)
        XCTAssertTrue(readDSF.isLossless)
        XCTAssertTrue(readDSF.isHiRes)
        XCTAssertEqual(readDSF.sampleRate, 2_822_400)
        XCTAssertEqual(readDSF.bitDepth, 1)
        XCTAssertEqual(readDSF.durationSeconds, 1.0, accuracy: 0.01)
        XCTAssertTrue(readDSF.tagTypes.contains(.dsfId3))
        assertRichTrackRoundTrip(original: richDSF, readBack: readDSF, artworks: dsfArt)

        // DFF read
        let dffURL = tempDir.appendingPathComponent("sacd.dff")
        try TestAudioFixtures.writeSyntheticDFF(to: dffURL, title: "Blue in Green", artist: "Miles Davis")
        let (readDFF, _) = try MetadataIO.readTrack(at: dffURL)
        XCTAssertEqual(readDFF.format, .dff)
        XCTAssertEqual(readDFF.sampleRate, 5_644_800)
        XCTAssertTrue(readDFF.isHiRes)
        XCTAssertEqual(readDFF.title, "Blue in Green")
        XCTAssertEqual(readDFF.artists, ["Miles Davis"])

        // WMA / ASF read
        let wmaURL = tempDir.appendingPathComponent("lossless.wma")
        try TestAudioFixtures.writeSyntheticWMA(to: wmaURL, title: "So What", artist: "Miles Davis", album: "Kind of Blue", coverJPEG: frontCover.data)
        let (readWMA, wmaArt) = try MetadataIO.readTrack(at: wmaURL)
        XCTAssertEqual(readWMA.format, .wma)
        XCTAssertTrue(readWMA.isLossless)
        XCTAssertTrue(readWMA.isHiRes)
        XCTAssertEqual(readWMA.sampleRate, 96000)
        XCTAssertEqual(readWMA.bitDepth, 24)
        XCTAssertEqual(readWMA.durationSeconds, 125.0, accuracy: 0.5)
        XCTAssertEqual(readWMA.title, "So What")
        XCTAssertEqual(readWMA.artists, ["Miles Davis"])
        XCTAssertEqual(readWMA.album, "Kind of Blue")
        XCTAssertEqual(readWMA.genres, ["Jazz"])
        XCTAssertEqual(wmaArt.count, 1)
        XCTAssertTrue(readWMA.hasFrontCover)
    }

    func testSafeTagWriterReadOnlyPolicyAndSnapshotRestore() throws {
        let flacURL = tempDir.appendingPathComponent("safe.flac")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: flacURL, extraArgs: ["-c:a", "flac"])

        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snapshots"))
        let initial = Track(filePath: flacURL.path, title: "Original Title", artists: ["Original Artist"])
        _ = try writer.writeTrack(initial, artworks: [frontCover], policy: .canWriteTags, operationName: "Seed")

        let hashBeforeReadOnly = try MetadataIO.computeFileSHA256(at: flacURL)

        // 1. Read-only policy MUST throw and leave file completely untouched
        var attempted = initial
        attempted.title = "Should Not Write"
        XCTAssertThrowsError(
            try writer.writeTrack(attempted, policy: .neverModifyFiles, operationName: "Blocked Edit")
        ) { err in
            guard case SonoKeepError.readOnlyPolicyViolation = err else {
                XCTFail("Expected readOnlyPolicyViolation, got \(err)")
                return
            }
        }
        let hashAfterReadOnly = try MetadataIO.computeFileSHA256(at: flacURL)
        XCTAssertEqual(hashBeforeReadOnly, hashAfterReadOnly)

        // 2. Write edit + move file + restoreTransaction must undo BOTH move AND tag edit!
        var edited = initial
        edited.title = "Modified Title"
        edited.artists = ["Modified Artist"]
        var tx = try writer.writeTracks([edited], policy: .canWriteTags, operationName: "Batch Rename")

        let movedURL = tempDir.appendingPathComponent("moved/safe_moved.flac")
        let moves = try FileOrganizer.executeMoves([FileMoveRecord(trackID: edited.id, sourcePath: flacURL.path, destinationPath: movedURL.path)])
        tx.fileMoves = moves
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flacURL.path))

        // Restore entire transaction
        let restored = try writer.restoreTransaction(tx, policy: .canWriteTags)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flacURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertEqual(restored.first?.title, "Original Title")
        XCTAssertEqual(restored.first?.artists, ["Original Artist"])
        let hashAfterRestore = try MetadataIO.computeFileSHA256(at: flacURL)
        XCTAssertEqual(hashAfterRestore, hashBeforeReadOnly, "Raw snapshot restore should match byte-for-byte original")
    }

    func testCorruptionAndTruncationDetection() throws {
        // Truncated WAV
        let truncWAV = tempDir.appendingPathComponent("truncated.wav")
        let fullBytes = try Data(contentsOf: baseWAV)
        try Data(fullBytes.prefix(fullBytes.count / 2)).write(to: truncWAV)
        let wavCheck = MetadataIO.validateFileIntegrity(at: truncWAV)
        XCTAssertTrue(wavCheck.isCorrupt)

        // Garbage MP3
        let badMP3 = tempDir.appendingPathComponent("garbage.mp3")
        try Data(repeating: 0x12, count: 512).write(to: badMP3)
        let mp3Check = MetadataIO.validateFileIntegrity(at: badMP3)
        XCTAssertTrue(mp3Check.isCorrupt)
    }

    func testID3v23AndID3v1FallbackAndM4AMoovAfterMdat() throws {
        // 1. MP3 with ID3v2.3 UTF-16 encoding
        let mp3v23 = tempDir.appendingPathComponent("v23.mp3")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: mp3v23, extraArgs: ["-c:a", "libmp3lame", "-b:a", "192k"])
        let origBytes = try Data(contentsOf: mp3v23)
        let rich = TestAudioFixtures.makeRichTrack(filePath: mp3v23.path)
        let v23Bytes = try ID3TagCodec.writeMP3(originalData: origBytes, track: rich, artworks: [frontCover], version: .v23)
        try v23Bytes.write(to: mp3v23, options: .atomic)

        let (readV23, artV23) = try MetadataIO.readTrack(at: mp3v23)
        XCTAssertTrue(readV23.tagTypes.contains(.id3v23))
        XCTAssertEqual(readV23.title, rich.title)
        XCTAssertEqual(readV23.artists, rich.artists)
        XCTAssertEqual(readV23.year, 1963)
        XCTAssertEqual(artV23.count, 1)
        try TestAudioFixtures.assertValidWithFFprobe(url: mp3v23)

        // 2. MP3 with trailing ID3v1.1 only (no ID3v2)
        let mp3v1 = tempDir.appendingPathComponent("v1only.mp3")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: mp3v1, extraArgs: ["-c:a", "libmp3lame", "-b:a", "128k", "-id3v2_version", "0"])
        var rawMP3 = try Data(contentsOf: mp3v1)
        let v1Track = Track(filePath: mp3v1.path, title: "Classic V1", artists: ["Miles"], album: "Blue", genres: ["Jazz"], trackNumber: 3, year: 1959, comment: "Mono")
        rawMP3.append(ID3TagCodec.buildID3v1(from: v1Track))
        try rawMP3.write(to: mp3v1, options: .atomic)

        let (readV1, _) = try MetadataIO.readTrack(at: mp3v1)
        XCTAssertTrue(readV1.tagTypes.contains(.id3v1))
        XCTAssertEqual(readV1.title, "Classic V1")
        XCTAssertEqual(readV1.artists, ["Miles"])
        XCTAssertEqual(readV1.album, "Blue")
        XCTAssertEqual(readV1.genres, ["Jazz"])
        XCTAssertEqual(readV1.year, 1959)
        XCTAssertEqual(readV1.trackNumber, 3)
        XCTAssertEqual(readV1.comment, "Mono")

        // 3. M4A with moov AFTER mdat (standard non-faststart MP4 layout)
        let m4aStd = tempDir.appendingPathComponent("standard_tail_moov.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: baseWAV, outputURL: m4aStd, extraArgs: ["-c:a", "aac", "-b:a", "192k"])
        let richM4A = TestAudioFixtures.makeRichTrack(filePath: m4aStd.path)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps_m4a"))
        _ = try writer.writeTrack(richM4A, artworks: [frontCover], policy: .canWriteTags, operationName: "M4A Tail Moov")
        let (readM4A, artM4A) = try MetadataIO.readTrack(at: m4aStd)
        XCTAssertEqual(readM4A.title, richM4A.title)
        XCTAssertEqual(artM4A.count, 1)
        try TestAudioFixtures.assertValidWithFFprobe(url: m4aStd)
    }

    // MARK: DSD in all its containers

    func testDSDRatesHaveTheirCommonNames() {
        let names = [2_822_400: "DSD64", 5_644_800: "DSD128", 11_289_600: "DSD256", 22_579_200: "DSD512",
                     3_072_000: "DSD64", 6_144_000: "DSD128", 12_288_000: "DSD256", 0: "DSD64"]
        for (rate, name) in names { XCTAssertEqual(DSDRate.name(rate), name, "\(rate)") }
    }

    func testDFFWithOldTextAndBytesBehindItsEnd() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dff")
        defer { try? FileManager.default.removeItem(at: url) }
        try TestAudioFixtures.writeSyntheticDFF(to: url, title: "Jóga", artist: "Bj_rk")
        var data = try Data(contentsOf: url)
        let letter = try XCTUnwrap(data.range(of: Data("Bj_rk".utf8))).lowerBound + 2
        data[letter] = 0xF6 // "ö" in the encoding of older software
        let whole = data
        data += Data(repeating: 0xEE, count: 21)
        let track = try RIFFAndDSDCodec.readDFF(data: data, url: url).track
        XCTAssertEqual(track.artists, ["Björk"])
        XCTAssertEqual(track.title, "Jóga")
        XCTAssertEqual(track.codecName, "DSD128 (DFF)")
        XCTAssertEqual(track.durationSeconds, 16384 * 8 / 2 / 5_644_800, accuracy: 0.0001)
        // Bytes missing inside are something else
        XCTAssertTrue(try RIFFAndDSDCodec.readDFF(data: whole.dropLast(40), url: url).track.isCorrupt)
    }

    /// An unfinished download of a .dff was not shown at all, while the same .dsf was, with its mark.
    func testHalfADFFIsASongThatIsMarkedAsDamaged() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dff")
        defer { try? FileManager.default.removeItem(at: url) }
        try TestAudioFixtures.writeSyntheticDFF(to: url, title: "Title", artist: "Artist")
        let whole = try Data(contentsOf: url)
        XCTAssertFalse(try RIFFAndDSDCodec.readDFF(data: whole, url: url).track.isCorrupt)
        let sound = try XCTUnwrap(whole.range(of: Data("DSD ".utf8), in: 16..<whole.count)).upperBound + 8
        let track = try RIFFAndDSDCodec.readDFF(data: Data(whole.prefix(sound + 8_192)), url: url).track
        XCTAssertTrue(track.isCorrupt)
        XCTAssertEqual(track.title, "Title")
        XCTAssertEqual(track.durationSeconds, 8_192 * 8 / 2 / 5_644_800, accuracy: 0.0001)
    }

    /// Some programs write 0 or the bits for the bytes in a second. The song was then eight times too short.
    func testLengthOfAWAVWithAWrongByteRate() throws {
        func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        for wrong in [0, 1, 1_411_200, 0xFFFF_FFFF] {
            let format = little(1, 2) + little(2, 2) + little(44_100, 4) + little(wrong, 4) + little(4, 2) + little(16, 2)
            let sound = Data("data".utf8) + little(88_200, 4) + Data(count: 88_200)
            let body = Data("WAVEfmt ".utf8) + little(16, 4) + format + sound
            let file = Data("RIFF".utf8) + little(body.count, 4) + body
            let track = try RIFFAndDSDCodec.readWAV(data: file, url: URL(fileURLWithPath: "/a.wav")).track
            XCTAssertEqual(track.durationSeconds, 0.5, accuracy: 0.0001, "\(wrong)")
            XCTAssertEqual(track.bitrateKbps, 1_411, "\(wrong)")
        }
    }

    func testCompressedDFFKnowsItsLength() throws {
        func number(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        func chunk(_ id: String, _ payload: Data) -> Data { Data(id.utf8) + number(payload.count, 8) + payload }
        let properties = Data("SND ".utf8) + chunk("FS  ", number(2_822_400, 4)) + chunk("CMPR", Data("DST ".utf8) + [0, 0])
        let sound = chunk("FRTE", number(75 * 90, 4) + number(75, 2)) + chunk("DSTF", Data(repeating: 1, count: 8))
        let file = chunk("FRM8", Data("DSD ".utf8) + chunk("PROP", properties) + chunk("DST ", sound))
        let track = try RIFFAndDSDCodec.readDFF(data: file, url: URL(fileURLWithPath: "/a.dff")).track
        XCTAssertEqual(track.durationSeconds, 90)
        XCTAssertEqual(track.codecName, "DST (DFF)")
    }

    func testDSDInsideWavPack() throws {
        func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        // Ten seconds of DSD64: 352,800 bytes a second, written as 88,200 times four
        var file = Data("wvpk".utf8) + number(28) + [0x10, 0x04, 0, 0] + number(3_528_000) + number(0) + number(4096)
        file += number(0x8000_0000 | 12 << 23) + number(0)
        file += [0x0E, 1, 2, 0]
        let track = try APEv2Codec.readWavPack(data: file, url: URL(fileURLWithPath: "/a.wv")).track
        XCTAssertEqual(track.sampleRate, 2_822_400)
        XCTAssertEqual(track.durationSeconds, 10)
        XCTAssertEqual(track.bitDepth, 1)
    }
}
