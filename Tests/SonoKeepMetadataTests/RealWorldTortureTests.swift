import XCTest
import AudioToolbox
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class RealWorldTortureTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "RealWorldTortureTests")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - 1. Dynamic Range (TT DR14) & PLR Scanner

    func testDynamicRangeScannerDR14AndPLRAccuracyAndAlbumScan() async throws {
        let sr: Double = 16000.0
        let channels = 2

        // A. Pure full-scale 1 kHz stereo sine wave (6.0 seconds = 2 full 3.0s blocks) -> DR0!
        let sineFrames = Int(sr * 6.0)
        var fullScaleSine = [Float](repeating: 0, count: sineFrames * channels)
        for n in 0..<sineFrames {
            let s = Float(sin(2.0 * .pi * 1000.0 * Double(n) / sr))
            fullScaleSine[n * 2] = s
            fullScaleSine[n * 2 + 1] = s
        }
        let sineDR = DynamicRangeScanner.analyzePCM(samples: fullScaleSine, sampleRate: sr, channels: channels)
        XCTAssertLessThanOrEqual(sineDR.drScore, 1, "Full-scale pure sine wave must measure DR0..DR1 (got DR\(sineDR.drScore))")
        XCTAssertEqual(sineDR.drScore, 0)
        XCTAssertEqual(sineDR.channelDRs.count, 2)
        XCTAssertEqual(sineDR.peakDb, 0.0, accuracy: 0.15)
        XCTAssertEqual(sineDR.rmsDb, 0.0, accuracy: 0.15)
        XCTAssertEqual(sineDR.peakToLoudnessRatio, sineDR.peakDb - sineDR.integratedLUFS, accuracy: 0.05)

        // B. High-dynamic pulsed waveform (6.0 seconds = 2 blocks of 3.0s)
        // Each 3s block contains a crisp 50ms 1 kHz peak transient at 0.95 amplitude over a continuous -15 dB bed
        // (keeps bed above BS.1770-4's -10 LU relative gate so both TT DR14 and EBU R128 PLR measure >= 12 dB)
        let pulseFrames = Int(sr * 6.0)
        var pulsed = [Float](repeating: 0, count: pulseFrames * channels)
        let blockSamples = Int(sr * 3.0)
        let burstLen = Int(sr * 0.05) // 50ms transient peak per 3.0s block
        let bedAmp = pow(10.0, -15.0 / 20.0)
        for n in 0..<pulseFrames {
            let posInBlock = n % blockSamples
            let amp = (posInBlock < burstLen) ? 0.95 : bedAmp
            let s = Float(amp * sin(2.0 * .pi * 1000.0 * Double(n) / sr))
            pulsed[n * 2] = s
            pulsed[n * 2 + 1] = s
        }
        let pulsedDR = DynamicRangeScanner.analyzePCM(samples: pulsed, sampleRate: sr, channels: channels)
        XCTAssertGreaterThanOrEqual(pulsedDR.drScore, 10, "Pulsed high-dynamic waveform must measure DR10+ (got DR\(pulsedDR.drScore))")
        XCTAssertGreaterThanOrEqual(pulsedDR.peakToLoudnessRatio, 10.0)
        XCTAssertEqual(pulsedDR.peakToLoudnessRatio, pulsedDR.peakDb - pulsedDR.integratedLUFS, accuracy: 0.05)

        // C. Short (<3s) fallback & digital silence must yield finite Codable values (no NaN/Inf)
        let silenceDR = DynamicRangeScanner.analyzePCM(samples: [Float](repeating: 0, count: 4000 * 2), sampleRate: sr, channels: 2)
        XCTAssertEqual(silenceDR.drScore, 0)
        XCTAssertTrue(silenceDR.peakDb.isFinite && silenceDR.rmsDb.isFinite && silenceDR.integratedLUFS.isFinite && silenceDR.peakToLoudnessRatio.isFinite)
        let encodedSilence = try JSONEncoder().encode(silenceDR)
        let decodedSilence = try JSONDecoder().decode(DynamicRangeResult.self, from: encodedSilence)
        XCTAssertEqual(decodedSilence, silenceDR)

        // D. Disk scanning: scanTrack & scanAlbum
        let sineWAV = tempDir.appendingPathComponent("dr_sine.wav")
        let pulsedWAV = tempDir.appendingPathComponent("dr_pulsed.wav")
        try writeStereoFloatPCMAsWAV16(samples: fullScaleSine, sampleRate: Int(sr), to: sineWAV)
        try writeStereoFloatPCMAsWAV16(samples: pulsed, sampleRate: Int(sr), to: pulsedWAV)

        let diskSine = try await DynamicRangeScanner.scanTrack(at: sineWAV)
        let diskPulsed = try await DynamicRangeScanner.scanTrack(at: pulsedWAV)
        XCTAssertLessThanOrEqual(diskSine.drScore, 1)
        XCTAssertGreaterThanOrEqual(diskPulsed.drScore, 10)

        let t1 = Track(filePath: sineWAV.path, title: "Compressed Sine")
        let t2 = Track(filePath: pulsedWAV.path, title: "Dynamic Pulses")
        let albumResult = try await DynamicRangeScanner.scanAlbum(tracks: [t1, t2])
        XCTAssertEqual(albumResult.trackResults.count, 2)
        XCTAssertEqual(albumResult.trackResults[t1.id]?.drScore, diskSine.drScore)
        XCTAssertEqual(albumResult.trackResults[t2.id]?.drScore, diskPulsed.drScore)
        XCTAssertGreaterThanOrEqual(albumResult.albumDR, 5)
        XCTAssertGreaterThan(albumResult.averagePLR, 4.0)
    }

    // MARK: - 2. Mp3tag-Style Tag Action Groups Pipeline Runner

    func testTagActionRunnerBuiltInGroupsAndSingleCombinedDiffPreview() throws {
        // 1. Standard Album Cleanup
        let cleanupGroup = try XCTUnwrap(TagActionGroup.builtIns.first { $0.name == "Standard Album Cleanup" })
        let messyTracks = [
            Track(
                filePath: "/music/01.flac",
                title: "  the dark side of the moon: part iv\u{200B}  ",
                artists: ["The   Beatles"],
                album: "  abbey road (uk ep)  ",
                albumArtists: ["The Beatles"],
                genres: ["  rock  "],
                comment: "Exact Audio Copy v1.6 - http://ripper.example.com/release"
            ),
            Track(
                filePath: "/music/02.flac",
                title: "caf\u{0065}\u{0301} de la lune",
                artists: ["Miles Davis"],
                album: "kind of blue",
                comment: "Remastered 2024 | Downloaded from www.spam-music.org | iTunNORM 00000000 00000210 000006F0"
            ),
            Track(
                filePath: "/music/03.flac",
                title: "blue in green",
                artists: ["Miles Davis"],
                album: "kind of blue",
                comment: "Amazon.com Song ID: 204958172\nEncoded by LAME 3.100\nEAC v1.3 secure"
            )
        ]

        let (cleaned, cleanupPreview) = try TagActionRunner.run(group: cleanupGroup, on: messyTracks)
        XCTAssertEqual(cleanupPreview.operationName, "Standard Album Cleanup")
        XCTAssertEqual(cleanupPreview.affectedTrackCount, 3)

        XCTAssertEqual(cleaned[0].title, "The Dark Side of the Moon: Part IV")
        XCTAssertEqual(cleaned[0].artists, ["The Beatles"])
        XCTAssertEqual(cleaned[0].album, "Abbey Road (UK EP)")
        XCTAssertNil(cleaned[0].comment, "Pure EAC + URL junk comment must be stripped completely")
        XCTAssertEqual(cleaned[0].sortArtist, "Beatles, The")
        XCTAssertEqual(cleaned[0].sortTitle, "Dark Side of the Moon: Part IV, The")

        XCTAssertEqual(cleaned[1].title, "Café de la Lune")
        XCTAssertEqual(cleaned[1].comment, "Remastered 2024", "Legitimate comment prefix must survive junk stripping")
        XCTAssertNil(cleaned[2].comment, "Amazon Song ID + Encoded by + EAC must be stripped completely")

        // Verify ONE single combined diff preview (one entry per track+field, not intermediate step churn)
        let titleEntriesForTrack0 = cleanupPreview.entries.filter { $0.trackID == messyTracks[0].id && $0.field == .title }
        XCTAssertEqual(titleEntriesForTrack0.count, 1)
        XCTAssertEqual(titleEntriesForTrack0[0].oldValue, messyTracks[0].title)
        XCTAssertEqual(titleEntriesForTrack0[0].newValue, "The Dark Side of the Moon: Part IV")

        // 2. New Download Hygiene
        let hygieneGroup = try XCTUnwrap(TagActionGroup.builtIns.first { $0.name == "New Download Hygiene" })
        let downloadTracks = [
            Track(filePath: "/dl/1.mp3", title: "Miles_Davis - So_What", album: "Kind_of_Blue", discNumber: 1),
            Track(filePath: "/dl/2.mp3", title: "Miles_Davis - Freddie_Freeloader", album: "Kind_of_Blue", discNumber: 1),
            Track(filePath: "/dl/3.mp3", title: "Miles_Davis - Flamenco_Sketches", album: "Kind_of_Blue", discNumber: 2)
        ]
        let (hygieneOut, hygienePreview) = try TagActionRunner.run(group: hygieneGroup, on: downloadTracks)
        XCTAssertEqual(hygienePreview.operationName, "New Download Hygiene")
        XCTAssertEqual(hygieneOut[0].artists, ["Miles Davis"])
        XCTAssertEqual(hygieneOut[0].title, "So What")
        XCTAssertEqual(hygieneOut[0].album, "Kind of Blue")
        XCTAssertEqual(hygieneOut.map(\.trackNumber), [1, 2, 1])
        XCTAssertEqual(hygieneOut.map(\.trackTotal), [2, 2, 1])

        // 3. Classical Cataloging
        let classicalGroup = try XCTUnwrap(TagActionGroup.builtIns.first { $0.name == "Classical Cataloging" })
        let classicalTrack = Track(
            filePath: "/classical/01.flac",
            title: "  I. Allegro con brio  ",
            artists: ["Herbert von Karajan"],
            composers: ["  Ludwig van Beethoven  "],
            work: "  Symphony No. 5 in C Minor  ",
            movement: "  Allegro con brio  ",
            conductors: ["  Herbert von Karajan  "],
            orchestra: "  Berlin Philharmonic Orchestra  "
        )
        let (classicalOut, classicalPreview) = try TagActionRunner.run(group: classicalGroup, on: [classicalTrack])
        XCTAssertEqual(classicalPreview.operationName, "Classical Cataloging")
        XCTAssertEqual(classicalOut[0].composers, ["Ludwig van Beethoven"])
        XCTAssertEqual(classicalOut[0].sortComposer, "Beethoven, Ludwig van")
        XCTAssertEqual(classicalOut[0].sortArtist, "Karajan, Herbert von")
        XCTAssertEqual(classicalOut[0].orchestra, "Berlin Philharmonic Orchestra")

        // 4. Custom group with disabled step + tagFromFilename + formatField
        let customGroup = TagActionGroup(
            name: "Import & Format",
            steps: [
                TagActionStep(kind: .tagFromFilename, fields: [], parameterA: "%albumartist%/%year% - %album%/%track% %title%"),
                TagActionStep(kind: .normalizeCase, isEnabled: false, fields: [.title], parameterA: "upperCase"),
                TagActionStep(kind: .formatField, fields: [.grouping], parameterA: "%albumartist% [%year%]")
            ]
        )
        let rawPathTrack = Track(filePath: "/Music/Radiohead/1997 - OK Computer/01 Airbag.flac")
        let (customOut, customPreview) = try TagActionRunner.run(group: customGroup, on: [rawPathTrack])
        XCTAssertEqual(customOut[0].title, "Airbag", "Disabled upperCase step must NOT run")
        XCTAssertEqual(customOut[0].albumArtists, ["Radiohead"])
        XCTAssertEqual(customOut[0].year, 1997)
        XCTAssertEqual(customOut[0].grouping, "Radiohead [1997]")
        XCTAssertEqual(customPreview.operationName, "Import & Format")
    }

    // MARK: - 3. Extended Raw Tag Frame Inspector across MP3, FLAC, M4A, WAV

    func testInspectRawFramesAcrossMP3FLACM4AWAV() async throws {
        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 400, height: 400, format: .jpeg)
        let cover = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", description: "Front Cover", width: 400, height: 400, data: coverJPEG)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("inspect_snaps"))

        // Source WAV
        let wavURL = tempDir.appendingPathComponent("inspect.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 0.6)
        let richWAV = TestAudioFixtures.makeRichTrack(filePath: wavURL.path)
        _ = try writer.writeTrack(richWAV, artworks: [cover], policy: .canWriteTags, operationName: "Tag WAV")

        // 1. WAV raw frames (BOTH RIFF INFO + ID3v2.4)
        let wavFrames = try MetadataIO.inspectRawFrames(at: wavURL)
        XCTAssertTrue(wavFrames.contains { $0.container == .riffInfo && $0.frameID == "INAM" && $0.value == richWAV.title && $0.byteSize > 0 })
        XCTAssertTrue(wavFrames.contains { $0.container == .riffInfo && $0.frameID == "IART" && $0.byteSize > 0 })
        XCTAssertTrue(wavFrames.contains { $0.container == .id3v24 && $0.frameID == "TIT2" && $0.value == richWAV.title && $0.byteSize > 0 })
        XCTAssertTrue(wavFrames.contains { $0.container == .id3v24 && $0.frameID == "APIC" && $0.byteSize > coverJPEG.count })

        // 2. M4A (ALAC created natively via CoreAudio!) raw frames
        let m4aURL = tempDir.appendingPathComponent("inspect.m4a")
        let alacPreset = ConversionPreset.defaults.first { $0.targetFormat == .alac }!
        _ = try await FormatConverter.convert(track: richWAV, outputURL: m4aURL, preset: alacPreset, artworksOverride: [cover])

        let m4aFrames = try MetadataIO.inspectRawFrames(at: m4aURL)
        XCTAssertTrue(m4aFrames.contains { $0.container == .mp4 && $0.frameID == "©nam" && $0.value == richWAV.title && $0.byteSize > 0 })
        XCTAssertTrue(m4aFrames.contains { $0.container == .mp4 && $0.frameID == "aART" && $0.byteSize > 0 })
        XCTAssertTrue(m4aFrames.contains { $0.container == .mp4 && $0.frameID == "trkn" && $0.value == "1/4" && $0.byteSize > 0 })
        XCTAssertTrue(m4aFrames.contains { $0.container == .mp4 && $0.frameID.hasPrefix("----:") && $0.description == "EDITION" && $0.value == "SHM-SACD Remaster" })
        XCTAssertTrue(m4aFrames.contains { $0.container == .mp4 && $0.frameID == "covr" && $0.byteSize > coverJPEG.count })

        // 3. MP3 raw frames (ID3v2.4 + trailing ID3v1)
        let mp3URL = tempDir.appendingPathComponent("inspect.mp3")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wavURL, outputURL: mp3URL, extraArgs: ["-c:a", "libmp3lame", "-b:a", "192k"])
        var richMP3 = TestAudioFixtures.makeRichTrack(filePath: mp3URL.path)
        richMP3.filePath = mp3URL.path
        _ = try writer.writeTrack(richMP3, artworks: [cover], policy: .canWriteTags, operationName: "Tag MP3")
        // Also append an ID3v1 footer to prove inspectRawFrames inspects both ID3v2 and ID3v1!
        var mp3Bytes = try Data(contentsOf: mp3URL)
        mp3Bytes.append(ID3TagCodec.buildID3v1(from: richMP3))
        try mp3Bytes.write(to: mp3URL, options: .atomic)

        let mp3Frames = try MetadataIO.inspectRawFrames(at: mp3URL)
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "TIT2" && $0.value == richMP3.title && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "TPE1" && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "TXXX:EDITION" && $0.value == "SHM-SACD Remaster" && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "COMM" && $0.value == richMP3.comment && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "USLT" && $0.value.contains("Line one") && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "POPM" && $0.value.contains("rating=255") && $0.byteSize > 0 })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v24 && $0.frameID == "APIC" && $0.byteSize > coverJPEG.count })
        XCTAssertTrue(mp3Frames.contains { $0.container == .id3v1 && $0.frameID == "TITLE" && $0.byteSize == 30 })

        // 4. FLAC raw frames (Vorbis comments + PICTURE metadata block)
        let flacURL = tempDir.appendingPathComponent("inspect.flac")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wavURL, outputURL: flacURL, extraArgs: ["-c:a", "flac"])
        let richFLAC = TestAudioFixtures.makeRichTrack(filePath: flacURL.path)
        _ = try writer.writeTrack(richFLAC, artworks: [cover], policy: .canWriteTags, operationName: "Tag FLAC")

        let flacFrames = try MetadataIO.inspectRawFrames(at: flacURL)
        // Vorbis names ignore case, and a name the file already uses keeps its spelling.
        XCTAssertTrue(flacFrames.contains { $0.container == .vorbis && $0.frameID.uppercased() == "TITLE" && $0.value == richFLAC.title && $0.byteSize > 0 })
        XCTAssertTrue(flacFrames.contains { $0.container == .vorbis && $0.frameID == "ARTIST" && $0.value == "Berlin Philharmonic" && $0.byteSize > 0 })
        XCTAssertTrue(flacFrames.contains { $0.container == .vorbis && $0.frameID == "EDITION" && $0.value == "SHM-SACD Remaster" && $0.byteSize > 0 })
        XCTAssertTrue(flacFrames.contains { $0.container == .vorbis && $0.frameID == "METADATA_BLOCK_PICTURE" && $0.byteSize > coverJPEG.count })
    }

    // MARK: - 4. Multi-File CUE Sheet Support

    func testMultiFileCueSheetParsingSerializationAndExpansion() throws {
        let albumDir = tempDir.appendingPathComponent("MultiFileCueAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let wav1 = albumDir.appendingPathComponent("01 - Prelude.wav")
        let wav2 = albumDir.appendingPathComponent("02 - Fugue.wav")
        let wav3 = albumDir.appendingPathComponent("03 - Finale.wav")
        try TestAudioFixtures.writeSineWAV(to: wav1, frequenciesHz: [440], durationSeconds: 1.0)
        try TestAudioFixtures.writeSineWAV(to: wav2, frequenciesHz: [523.25], durationSeconds: 2.0)
        try TestAudioFixtures.writeSineWAV(to: wav3, frequenciesHz: [659.25], durationSeconds: 1.5)

        // Include EAC non-compliant multi-file layout where Track 02 INDEX 00 precedes FILE "02 - Fugue.wav"
        let cueText = """
        REM GENRE Classical
        REM DATE 1981
        PERFORMER "Glenn Gould"
        TITLE "Goldberg Variations"
        FILE "01 - Prelude.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Prelude"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Fugue"
            INDEX 00 00:00:70
        FILE "02 - Fugue.wav" WAVE
            INDEX 01 00:00:00
        FILE "03 - Finale.wav" WAVE
          TRACK 03 AUDIO
            TITLE "Finale"
            INDEX 01 00:00:00
        """

        let cueURL = albumDir.appendingPathComponent("Goldberg.cue")
        try cueText.write(to: cueURL, atomically: true, encoding: .utf8)

        let sheet = try CueSheetEngine.parse(url: cueURL)
        XCTAssertEqual(sheet.tracks.count, 3)
        XCTAssertEqual(sheet.tracks[0].remFields[CueSheetEngine.trackFileRemKey], "01 - Prelude.wav")
        XCTAssertEqual(sheet.tracks[1].remFields[CueSheetEngine.trackFileRemKey], "02 - Fugue.wav")
        XCTAssertEqual(sheet.tracks[2].remFields[CueSheetEngine.trackFileRemKey], "03 - Finale.wav")
        XCTAssertEqual(CueSheetEngine.referencedAudioFiles(in: sheet), ["01 - Prelude.wav", "02 - Fugue.wav", "03 - Finale.wav"])

        // Expand into virtual tracks pointing to each individual audio file!
        let virtuals = try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: wav1)
        XCTAssertEqual(virtuals.count, 3)
        XCTAssertEqual(URL(fileURLWithPath: virtuals[0].filePath).lastPathComponent, "01 - Prelude.wav")
        XCTAssertEqual(URL(fileURLWithPath: virtuals[1].filePath).lastPathComponent, "02 - Fugue.wav")
        XCTAssertEqual(URL(fileURLWithPath: virtuals[2].filePath).lastPathComponent, "03 - Finale.wav")
        XCTAssertEqual(virtuals[0].effectiveDurationSeconds, 1.0, accuracy: 0.05)
        XCTAssertEqual(virtuals[1].effectiveDurationSeconds, 2.0, accuracy: 0.05)
        XCTAssertEqual(virtuals[2].effectiveDurationSeconds, 1.5, accuracy: 0.05)

        // Roundtrip serialize -> re-parse preserves all 3 FILE directives without leaking REM __FILE
        let serialized = CueSheetEngine.serialize(sheet)
        XCTAssertFalse(serialized.contains("REM __FILE"))
        XCTAssertTrue(serialized.contains(#"FILE "01 - Prelude.wav""#))
        XCTAssertTrue(serialized.contains(#"FILE "02 - Fugue.wav""#))
        XCTAssertTrue(serialized.contains(#"FILE "03 - Finale.wav""#))

        let reparsed = try CueSheetEngine.parse(text: serialized, sheetPath: cueURL.path)
        XCTAssertEqual(CueSheetEngine.referencedAudioFiles(in: reparsed), ["01 - Prelude.wav", "02 - Fugue.wav", "03 - Finale.wav"])
    }

    // MARK: - 5. Native Apple CoreAudio (ExtAudioFile) Format Conversion (Zero ffmpeg!)

    func testNativeCoreAudioFormatConversionWAVToALACAIFFAndAACWithTagsAndArtwork() async throws {
        let wavURL = tempDir.appendingPathComponent("coreaudio_master.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, frequenciesHz: [440.0, 659.25], sampleRate: 44100, channels: 2, durationSeconds: 1.5)

        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 500, height: 500, format: .jpeg, red: 0.1, green: 0.7, blue: 0.4)
        let cover = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 500, height: 500, data: coverJPEG)
        let rich = TestAudioFixtures.makeRichTrack(filePath: wavURL.path)

        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("ca_snaps"))
        _ = try writer.writeTrack(rich, artworks: [cover], policy: .canWriteTags, operationName: "Tag WAV Master")

        // A. Direct native CoreAudio ExtAudioFile call (proving zero ffmpeg usage!) -> ALAC M4A
        let alacPreset = ConversionPreset.defaults.first { $0.targetFormat == .alac }!
        let rawNativeALAC = tempDir.appendingPathComponent("direct_native.m4a")
        try FormatConverter.convertWithCoreAudio(sourceURL: wavURL, outputURL: rawNativeALAC, preset: alacPreset, sourceBitDepth: 16)
        let (rawAlacTrack, _) = try MetadataIO.readTrack(at: rawNativeALAC)
        XCTAssertEqual(rawAlacTrack.format, .alac)
        XCTAssertTrue(rawAlacTrack.isLossless)
        XCTAssertEqual(rawAlacTrack.sampleRate, 44100)
        XCTAssertEqual(rawAlacTrack.durationSeconds, 1.5, accuracy: 0.1)
        assertReadableByCoreAudio(rawNativeALAC)

        // B. Full FormatConverter.convert -> ALAC M4A with full tag & artwork preservation
        let alacOut = tempDir.appendingPathComponent("tagged_native.m4a")
        let alacRes = try await FormatConverter.convert(track: rich, outputURL: alacOut, preset: alacPreset)
        XCTAssertEqual(alacRes.outputTrack.format, .alac)
        XCTAssertTrue(alacRes.outputTrack.isLossless)
        XCTAssertEqual(alacRes.outputTrack.title, rich.title)
        XCTAssertEqual(alacRes.outputTrack.artists, rich.artists)
        XCTAssertEqual(alacRes.outputTrack.genres, rich.genres)
        XCTAssertEqual(alacRes.outputTrack.work, rich.work)
        XCTAssertEqual(alacRes.outputTrack.customFields["EDITION"], ["SHM-SACD Remaster"])
        XCTAssertTrue(alacRes.outputTrack.hasFrontCover)
        XCTAssertEqual(alacRes.outputTrack.artworkWidth, 500)
        assertReadableByCoreAudio(alacOut)
        try TestAudioFixtures.assertValidWithFFprobe(url: alacOut)

        // C. Full FormatConverter.convert -> AIFF with full tag & artwork preservation
        let aiffPreset = ConversionPreset.defaults.first { $0.targetFormat == .aiff }!
        let aiffOut = tempDir.appendingPathComponent("tagged_native.aiff")
        let aiffRes = try await FormatConverter.convert(track: rich, outputURL: aiffOut, preset: aiffPreset)
        XCTAssertEqual(aiffRes.outputTrack.format, .aiff)
        XCTAssertTrue(aiffRes.outputTrack.isLossless)
        XCTAssertEqual(aiffRes.outputTrack.sampleRate, 44100)
        XCTAssertEqual(aiffRes.outputTrack.bitDepth, 16)
        XCTAssertEqual(aiffRes.outputTrack.title, rich.title)
        XCTAssertEqual(aiffRes.outputTrack.artists, rich.artists)
        XCTAssertEqual(aiffRes.outputTrack.work, rich.work)
        XCTAssertTrue(aiffRes.outputTrack.hasFrontCover)
        XCTAssertEqual(aiffRes.outputTrack.artworkWidth, 500)
        assertReadableByCoreAudio(aiffOut)
        try TestAudioFixtures.assertValidWithFFprobe(url: aiffOut)

        // D. Full FormatConverter.convert -> AAC M4A with tags & artwork + trim window
        let aacPreset = ConversionPreset.defaults.first { $0.targetFormat == .aac }!
        let aacOut = tempDir.appendingPathComponent("tagged_native_aac.m4a")
        let aacRes = try await FormatConverter.convert(
            track: rich,
            outputURL: aacOut,
            preset: aacPreset,
            trimStartSeconds: 0.25,
            trimEndSeconds: 1.0
        )
        XCTAssertEqual(aacRes.outputTrack.format, .aac)
        XCTAssertEqual(aacRes.outputTrack.title, rich.title)
        XCTAssertEqual(aacRes.outputTrack.durationSeconds, 0.75, accuracy: 0.15)
        XCTAssertTrue(aacRes.outputTrack.hasFrontCover)
        assertReadableByCoreAudio(aacOut)
        try TestAudioFixtures.assertValidWithFFprobe(url: aacOut)
    }

    // MARK: - 6. Unicode NFD/NFC macOS Filenames & Corrupt / Zero-Byte File Resilience

    func testUnicodeNFDNFCFilenamesAndCorruptZeroByteResilience() throws {
        let unicodeDir = tempDir.appendingPathComponent("UnicodeCorpus", isDirectory: true)
        try FileManager.default.createDirectory(at: unicodeDir, withIntermediateDirectories: true)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("unicode_snaps"))

        let testFilenames: [(name: String, title: String, artist: String)] = [
            ("音楽_東京.wav", "東京の夜", "坂本龍一"),
            ("음악_서울.wav", "서울의 봄", "김광석"),
            ("Музыка_Чайковский.wav", "Лебединое озеро", "Пётр Чайковский"),
            ("موسيقى_عربية.wav", "ألف ليلة وليلة", "أم كلثوم"),
            ("U\u{0308}ber_Mu\u{0308}nchen_NFD.wav", "Über München (NFD)", "Jürgen Müller"),
            ("Über_München_NFC.wav", "Über München (NFC)", "Jürgen Müller")
        ]

        for entry in testFilenames {
            let fileURL = unicodeDir.appendingPathComponent(entry.name)
            try TestAudioFixtures.writeSineWAV(to: fileURL, durationSeconds: 0.3)

            var track = Track(
                filePath: fileURL.path,
                title: entry.title,
                artists: [entry.artist],
                album: "Global Anthology"
            )
            _ = try writer.writeTrack(track, artworks: [], policy: .canWriteTags, operationName: "Tag Unicode")

            let (readBack, _) = try MetadataIO.readTrack(at: fileURL)
            XCTAssertEqual(readBack.title, entry.title, "Title mismatch for \(entry.name)")
            XCTAssertEqual(readBack.artists, [entry.artist], "Artist mismatch for \(entry.name)")
            XCTAssertFalse(readBack.isCorrupt)

            let rawFrames = try MetadataIO.inspectRawFrames(at: fileURL)
            XCTAssertTrue(rawFrames.contains { $0.frameID == "TIT2" && $0.value == entry.title })
            track = readBack
            _ = track
        }

        // Corrupt / Truncated / Zero-byte resilience across all 13 audio format extensions
        let corruptDir = tempDir.appendingPathComponent("CorruptCorpus", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)

        let extensions = ["flac", "m4a", "mp3", "aac", "wav", "aiff", "ogg", "opus", "wv", "ape", "wma", "dsf", "dff"]
        for ext in extensions {
            // 1. Zero-byte file
            let zeroURL = corruptDir.appendingPathComponent("zero.\(ext)")
            try Data().write(to: zeroURL)
            let zeroCheck = MetadataIO.validateFileIntegrity(at: zeroURL)
            XCTAssertTrue(zeroCheck.isCorrupt, "Zero-byte .\(ext) must be flagged corrupt")

            // 2. Truncated 6-byte garbage file
            let truncURL = corruptDir.appendingPathComponent("trunc.\(ext)")
            try Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01]).write(to: truncURL)
            let truncCheck = MetadataIO.validateFileIntegrity(at: truncURL)
            XCTAssertTrue(truncCheck.isCorrupt, "Truncated garbage .\(ext) must be flagged corrupt")
        }
    }

    // MARK: - 7. LSH Acoustic Duplicate Scaling on 2,000 Fingerprints (< 50 ms!)

    func testLSHAcousticDuplicateFinderScalingOn2000FingerprintsUnder50ms() {
        // Deterministic xorshift64* PRNG for repeatable synthetic fingerprints
        struct PRNG {
            var state: UInt64 = 0x5EED_CAFE_BABE_1337
            mutating func nextUInt64() -> UInt64 {
                state ^= state >> 12
                state ^= state << 25
                state ^= state >> 27
                return state &* 2685821657736338717
            }
            mutating func nextUInt32() -> UInt32 {
                UInt32(truncatingIfNeeded: nextUInt64() >> 32)
            }
        }

        func encodeFingerprint(_ words: [UInt32]) -> String {
            var bytes = Data(capacity: words.count * 4)
            for w in words {
                bytes.append(UInt8(w & 0xFF))
                bytes.append(UInt8((w >> 8) & 0xFF))
                bytes.append(UInt8((w >> 16) & 0xFF))
                bytes.append(UInt8((w >> 24) & 0xFF))
            }
            return "mbaf1:" + bytes.base64EncodedString()
        }

        var rng = PRNG()
        let wordCount = 64 // 2048 bits per fingerprint
        var tracks: [Track] = []
        tracks.reserveCapacity(2000)

        // Generate 1,990 completely distinct synthetic tracks
        var baseWordArrays: [[UInt32]] = []
        for i in 0..<1995 {
            var words = [UInt32](repeating: 0, count: wordCount)
            for k in 0..<wordCount {
                words[k] = rng.nextUInt32()
            }
            if i < 5 {
                baseWordArrays.append(words)
            }
            tracks.append(Track(
                filePath: "/lib/track_\(i).flac",
                audioFingerprint: encodeFingerprint(words),
                format: .flac,
                durationSeconds: 200.0,
                isLossless: true,
                title: "Track \(i)",
                artists: ["Artist \(i % 50)"]
            ))
        }

        // Plant 5 duplicate copies matching tracks 0..4:
        // - 2 exact copies (tracks 0, 1)
        // - 3 near-duplicates with ~4% random bit flips (~96% acoustic similarity) (tracks 2, 3, 4)
        var plantedPairIDs: [Set<UUID>] = []
        for p in 0..<5 {
            var copyWords = baseWordArrays[p]
            if p >= 2 {
                // Flip 80 out of 2048 bits (~3.9% flipped -> ~96.1% bit similarity)
                for _ in 0..<80 {
                    let wordIdx = Int(rng.nextUInt32()) % wordCount
                    let bitIdx = UInt32(rng.nextUInt32() % 32)
                    copyWords[wordIdx] ^= (1 << bitIdx)
                }
            }
            let dupTrack = Track(
                filePath: "/lib/dup_\(p).mp3",
                audioFingerprint: encodeFingerprint(copyWords),
                format: .mp3,
                bitrateKbps: 192,
                durationSeconds: 200.5,
                isLossless: false,
                title: "Track \(p) (MP3)",
                artists: ["Artist \(p)"]
            )
            plantedPairIDs.append([tracks[p].id, dupTrack.id])
            tracks.append(dupTrack)
        }

        XCTAssertEqual(tracks.count, 2000)

        let start = CFAbsoluteTimeGetCurrent()
        let groups = DuplicateFinder.findDuplicates(
            tracks: tracks,
            method: .audioFingerprint,
            fingerprintThreshold: 0.85
        )
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertEqual(groups.count, 5, "Must detect all 5 planted duplicate groups with zero false positives")
        let foundSets = Set(groups.map { Set($0.trackIDs) })
        for expected in plantedPairIDs {
            XCTAssertTrue(foundSets.contains(expected), "Missing planted duplicate pair \(expected)")
        }
        #if DEBUG && arch(x86_64)
        let maxElapsedMs = 750.0 // GitHub's Intel Macs are about three times slower.
        #elseif DEBUG
        let maxElapsedMs = 250.0
        #else
        let maxElapsedMs = 50.0
        #endif
        XCTAssertLessThan(
            elapsedMs,
            maxElapsedMs,
            "LSH acoustic duplicate search over 2,000 tracks took \(String(format: "%.1f", elapsedMs)) ms (must be < \(Int(maxElapsedMs)) ms)"
        )
    }

    // MARK: - 8. iTunes Importer (24-Bit ALAC + Nested SLst) & Network Share Polling

    func testITunesImporter24BitALACAndRecursiveNestedSLst() throws {
        // Build inner SLst (ALL: Rating > 60 AND Year > 1955)
        var innerSLst = Data("SLst".utf8)
        innerSLst.append(TestAudioFixtures.uint32BE(0x00010001))
        innerSLst.append(TestAudioFixtures.uint32BE(2)) // 2 rules
        innerSLst.append(TestAudioFixtures.uint32BE(0)) // ALL (AND)
        innerSLst.append(Data(repeating: 0, count: 120))

        // Inner Rule 1: Rating (0x19) > 60
        innerSLst.append(TestAudioFixtures.uint32BE(0x19))
        innerSLst.append(Data([0x00, 0x00, 0x00, 0x10]))
        innerSLst.append(Data(repeating: 0, count: 44))
        innerSLst.append(TestAudioFixtures.uint32BE(68))
        var ratingPayload = Data(repeating: 0, count: 68)
        ratingPayload.replaceSubrange(0..<8, with: TestAudioFixtures.uint64BE(60))
        innerSLst.append(ratingPayload)

        // Inner Rule 2: Year (0x07) > 1955
        innerSLst.append(TestAudioFixtures.uint32BE(0x07))
        innerSLst.append(Data([0x00, 0x00, 0x00, 0x10]))
        innerSLst.append(Data(repeating: 0, count: 44))
        innerSLst.append(TestAudioFixtures.uint32BE(68))
        var yearPayload = Data(repeating: 0, count: 68)
        yearPayload.replaceSubrange(0..<8, with: TestAudioFixtures.uint64BE(1955))
        innerSLst.append(yearPayload)

        // Build outer SLst (ANY: Genre contains "Jazz" OR [innerSLst])
        var outerSLst = Data("SLst".utf8)
        outerSLst.append(TestAudioFixtures.uint32BE(0x00010001))
        outerSLst.append(TestAudioFixtures.uint32BE(2)) // 2 rules
        outerSLst.append(TestAudioFixtures.uint32BE(1)) // ANY (OR)
        outerSLst.append(Data(repeating: 0, count: 120))

        // Outer Rule 1: Genre (0x08) contains "Jazz"
        let jazzUTF16 = "Jazz".data(using: .utf16BigEndian)!
        outerSLst.append(TestAudioFixtures.uint32BE(0x08))
        outerSLst.append(Data([0x01, 0x00, 0x00, 0x02]))
        outerSLst.append(Data(repeating: 0, count: 44))
        outerSLst.append(TestAudioFixtures.uint32BE(UInt32(jazzUTF16.count)))
        outerSLst.append(jazzUTF16)

        // Outer Rule 2: Nested sub-group (fieldID == 0, payload == innerSLst)
        outerSLst.append(TestAudioFixtures.uint32BE(0x00000000))
        outerSLst.append(Data([0x00, 0x00, 0x00, 0x00]))
        outerSLst.append(Data(repeating: 0, count: 44))
        outerSLst.append(TestAudioFixtures.uint32BE(UInt32(innerSLst.count)))
        outerSLst.append(innerSLst)

        let plist: [String: Any] = [
            "Tracks": [
                "1": [
                    "Track ID": 1,
                    "Name": "Hi-Res 24-bit ALAC",
                    "Artist": "Miles Davis",
                    "Kind": "Apple Lossless audio file",
                    "Sample Rate": 44100,
                    "Bit Rate": 1750,
                    "Total Time": 300000,
                    "Location": "file:///Music/hires_24bit.m4a"
                ],
                "2": [
                    "Track ID": 2,
                    "Name": "CD Quality 16-bit ALAC",
                    "Artist": "Miles Davis",
                    "Kind": "Apple Lossless audio file",
                    "Sample Rate": 44100,
                    "Bit Rate": 920,
                    "Total Time": 300000,
                    "Location": "file:///Music/cd_16bit.m4a"
                ]
            ],
            "Playlists": [
                [
                    "Name": "Nested Jazz Or Classics",
                    "Smart Criteria": outerSLst
                ]
            ]
        ]

        let xmlData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let imported = try ITunesLibraryImporter.importLibrary(data: xmlData)

        XCTAssertEqual(imported.tracks.count, 2)
        XCTAssertEqual(imported.tracks[0].bitDepth, 24, "ALAC with Bit Rate > 1500 kbps must detect 24-bit depth")
        XCTAssertTrue(imported.tracks[0].isHiRes)
        XCTAssertEqual(imported.tracks[1].bitDepth, 16)
        XCTAssertFalse(imported.tracks[1].isHiRes)

        XCTAssertEqual(imported.smartPlaylists.count, 1)
        let smart = imported.smartPlaylists[0]
        XCTAssertEqual(smart.rootGroup.matchMode, .any)
        XCTAssertEqual(smart.rootGroup.children.count, 2)
        if case .group(let nested) = smart.rootGroup.children[1] {
            XCTAssertEqual(nested.matchMode, .all)
            XCTAssertEqual(nested.children.count, 2)
            if case .predicate(let p1) = nested.children[0] {
                XCTAssertEqual(p1.field, .rating)
                XCTAssertEqual(p1.value, "60")
            } else {
                XCTFail("Expected rating predicate inside nested group")
            }
            if case .predicate(let p2) = nested.children[1] {
                XCTAssertEqual(p2.field, .year)
                XCTAssertEqual(p2.value, "1955")
            } else {
                XCTFail("Expected year predicate inside nested group")
            }
        } else {
            XCTFail("Expected nested SmartRuleGroup as second child of outer group")
        }
    }

    func testFolderWatcherNetworkSharePollingOnlyForNetworkSources() throws {
        let localDir = tempDir.appendingPathComponent("LocalShare", isDirectory: true)
        let netDir = tempDir.appendingPathComponent("NetworkShare", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: netDir, withIntermediateDirectories: true)

        let localSource = LibrarySource(name: "Local", rootPath: localDir.path, isNetwork: false)
        let netSource = LibrarySource(name: "SMB NAS", rootPath: netDir.path, isNetwork: true)

        let watcher = FolderWatcher(coalesceIntervalSeconds: 0.05, networkPollIntervalSeconds: 30.0)
        try watcher.startWatching(source: localSource)
        try watcher.startWatching(source: netSource)
        defer { watcher.stopAll() }

        XCTAssertFalse(watcher.isNetworkPollingActive(for: localSource.id), "Local sources must NOT start a polling timer")
        XCTAssertTrue(watcher.isNetworkPollingActive(for: netSource.id), "Network sources MUST start a periodic reconciliation timer")

        // Verify snapshot diff detects .added, .modified, and .removed accurately
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)
        let prev: [String: Date] = [
            "/nas/a.flac": t0,
            "/nas/b.flac": t0
        ]
        let curr: [String: Date] = [
            "/nas/a.flac": t1,  // modified
            "/nas/c.flac": t1   // added (and b.flac removed)
        ]
        let diffEvents = FolderWatcher.diffSnapshots(previous: prev, current: curr, sourceID: netSource.id)
        XCTAssertTrue(diffEvents.contains(.modified(url: URL(fileURLWithPath: "/nas/a.flac"), sourceID: netSource.id)))
        XCTAssertTrue(diffEvents.contains(.added(url: URL(fileURLWithPath: "/nas/c.flac"), sourceID: netSource.id)))
        XCTAssertTrue(diffEvents.contains(.removed(url: URL(fileURLWithPath: "/nas/b.flac"), sourceID: netSource.id)))

        watcher.stopWatching(sourceID: netSource.id)
        XCTAssertFalse(watcher.isNetworkPollingActive(for: netSource.id))
    }

    // MARK: - Helpers

    private func assertReadableByCoreAudio(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        var extFile: ExtAudioFileRef?
        let status = ExtAudioFileOpenURL(url as CFURL, &extFile)
        XCTAssertEqual(status, noErr, "CoreAudio ExtAudioFileOpenURL failed for \(url.lastPathComponent) with status \(status)", file: file, line: line)
        if let extFile {
            var frameCount: Int64 = 0
            var size = UInt32(MemoryLayout<Int64>.size)
            let propStatus = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileLengthFrames, &size, &frameCount)
            XCTAssertEqual(propStatus, noErr, file: file, line: line)
            XCTAssertGreaterThan(frameCount, 0, "Decoded frame count must be > 0 for \(url.lastPathComponent)", file: file, line: line)
            ExtAudioFileDispose(extFile)
        }
    }

    private func writeStereoFloatPCMAsWAV16(samples: [Float], sampleRate: Int, to url: URL) throws {
        let channels = 2
        let bitsPerSample = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * blockAlign
        let frameCount = samples.count / channels
        let dataSize = frameCount * blockAlign

        var pcm = Data(count: dataSize)
        pcm.withUnsafeMutableBytes { rawBuf in
            guard let dst = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                for i in 0..<samples.count {
                    let clamped = max(-1.0, min(1.0, Double(base[i])))
                    dst[i] = Int16((clamped * 32767.0).rounded()).littleEndian
                }
            }
        }

        var wav = Data(capacity: 44 + dataSize)
        wav.append(Data("RIFF".utf8))
        wav.append(TestAudioFixtures.uint32LE(UInt32(36 + dataSize)))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8))
        wav.append(TestAudioFixtures.uint32LE(16))
        wav.append(TestAudioFixtures.uint16LE(1))
        wav.append(TestAudioFixtures.uint16LE(UInt16(channels)))
        wav.append(TestAudioFixtures.uint32LE(UInt32(sampleRate)))
        wav.append(TestAudioFixtures.uint32LE(UInt32(byteRate)))
        wav.append(TestAudioFixtures.uint16LE(UInt16(blockAlign)))
        wav.append(TestAudioFixtures.uint16LE(UInt16(bitsPerSample)))
        wav.append(Data("data".utf8))
        wav.append(TestAudioFixtures.uint32LE(UInt32(dataSize)))
        wav.append(pcm)

        try wav.write(to: url, options: .atomic)
    }
}
