import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class MediaToolsAndWatcherTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "MediaToolsTests")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - 1. ReplayGainScanner (ITU-R BS.1770-4 / EBU R128 Accuracy)

    func testReplayGainScannerKnownSineWaveLoudnessAndAlbumGain() async throws {
        // Stereo 1 kHz sine wave at -20 dBFS peak (amplitude = 0.1) -> ITU-R BS.1770-4 = -20.0 LUFS -> RG 2.0 (-18 LUFS target) = +2.0 dB
        let quietWAV = tempDir.appendingPathComponent("sine_minus20dbfs.wav")
        try TestAudioFixtures.writeSineWAV(
            to: quietWAV,
            frequenciesHz: [1000.0],
            amplitudeLinear: pow(10.0, -20.0 / 20.0),
            sampleRate: 48000,
            channels: 2,
            durationSeconds: 2.0
        )

        // Stereo 1 kHz sine wave at -6 dBFS peak (amplitude ≈ 0.5012) -> ITU-R BS.1770-4 = -6.0 LUFS -> RG 2.0 = -12.0 dB
        let loudWAV = tempDir.appendingPathComponent("sine_minus6dbfs.wav")
        try TestAudioFixtures.writeSineWAV(
            to: loudWAV,
            frequenciesHz: [1000.0],
            amplitudeLinear: pow(10.0, -6.0 / 20.0),
            sampleRate: 44100,
            channels: 2,
            durationSeconds: 2.0
        )

        let quietRG = try await ReplayGainScanner.scanTrack(at: quietWAV)
        XCTAssertEqual(quietRG.integratedLUFS, -20.0, accuracy: 0.5, "Stereo -20 dBFS 1kHz sine should read ~-20.0 LUFS")
        XCTAssertEqual(quietRG.trackGainDb, 2.0, accuracy: 0.5, "ReplayGain 2.0 (-18 LUFS ref) should be ~+2.0 dB")
        XCTAssertEqual(quietRG.trackPeak, 0.1, accuracy: 0.015)

        let loudRG = try await ReplayGainScanner.scanTrack(at: loudWAV)
        XCTAssertEqual(loudRG.integratedLUFS, -6.0, accuracy: 0.5, "Stereo -6 dBFS 1kHz sine should read ~-6.0 LUFS")
        XCTAssertEqual(loudRG.trackGainDb, -12.0, accuracy: 0.5, "ReplayGain 2.0 (-18 LUFS ref) should be ~-12.0 dB")
        XCTAssertEqual(loudRG.trackPeak, 0.5012, accuracy: 0.02)

        // Test true block-pooled Album ReplayGain across both tracks
        let t1 = Track(filePath: quietWAV.path, title: "Quiet")
        let t2 = Track(filePath: loudWAV.path, title: "Loud")
        let albumRG = try await ReplayGainScanner.scanAlbum(tracks: [t1, t2])
        XCTAssertEqual(albumRG.trackResults.count, 2)
        XCTAssertEqual(albumRG.albumPeak, loudRG.trackPeak, accuracy: 0.005)
        // Pooled album loudness with -10 LU relative gate: loud track (-6 LUFS) gates out the -20 LUFS blocks,
        // or averages near -9 to -6 LUFS depending on gating — verify albumGainDb is firmly negative and accurate!
        XCTAssertLessThan(albumRG.albumGainDb, -8.0)

        // Test permanent gain adjustment (-6 dB on loudWAV -> should land near -12 LUFS!)
        let adjustedWAV = tempDir.appendingPathComponent("adjusted.wav")
        #if MAC_APP_STORE
        do {
            _ = try await ReplayGainScanner.applyPermanentGainAdjustment(url: loudWAV, gainDb: -6.0, outputURL: adjustedWAV, createBackup: false)
            XCTFail("Permanent gain baking must be disabled in Mac App Store builds")
        } catch SonoKeepError.unsupportedFormat {
            // expected
        }
        #else
        _ = try await ReplayGainScanner.applyPermanentGainAdjustment(url: loudWAV, gainDb: -6.0, outputURL: adjustedWAV, createBackup: false)
        let afterAdjust = try await ReplayGainScanner.scanTrack(at: adjustedWAV)
        XCTAssertEqual(afterAdjust.integratedLUFS, -12.0, accuracy: 0.8)

        // A raise stops at the peaks: +20 dB on a song that peaks at -6 dB
        _ = try await ReplayGainScanner.applyPermanentGainAdjustment(url: loudWAV, gainDb: 20, outputURL: adjustedWAV, createBackup: false)
        let raised = try await ReplayGainScanner.scanTrack(at: adjustedWAV)
        XCTAssertLessThanOrEqual(raised.truePeak, 1.0)
        XCTAssertEqual(raised.integratedLUFS, -0.1, accuracy: 0.8)
        do {
            _ = try await ReplayGainScanner.applyPermanentGainAdjustment(url: adjustedWAV, gainDb: 3, outputURL: adjustedWAV, createBackup: false)
            XCTFail("A song at full scale must stay as it is")
        } catch SonoKeepError.audioEngineError {}
        #endif
    }

    // MARK: - 2. ArtworkManager

    func testArtworkManagerResizeEmbedExtractAndBulkResize() throws {
        let largePNG = try TestAudioFixtures.makeTestImage(width: 1200, height: 800, format: .png, red: 0.9, green: 0.3, blue: 0.2)
        let inspected = try XCTUnwrap(ArtworkManager.inspectImage(largePNG))
        XCTAssertEqual(inspected.width, 1200)
        XCTAssertEqual(inspected.height, 800)
        XCTAssertEqual(inspected.mimeType, "image/png")

        // Aspect-ratio-preserving resize: 1200x800 -> max 300 => 300x200!
        let resized = try ArtworkManager.resizeImage(largePNG, maxDimension: 300, format: .jpeg, quality: 0.85)
        XCTAssertEqual(resized.width, 300)
        XCTAssertEqual(resized.height, 200)
        XCTAssertEqual(resized.mimeType, "image/jpeg")

        // Embed large artwork into FLAC, extract to cover.png, then bulk-resize to max 400px!
        let wavURL = tempDir.appendingPathComponent("art_src.wav")
        let flacURL = tempDir.appendingPathComponent("art_test.flac")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 0.5)
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wavURL, outputURL: flacURL, extraArgs: ["-c:a", "flac"])

        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("art_snaps"))
        let baseTrack = Track(filePath: flacURL.path, title: "Cover Test")
        let largeArt = EmbeddedArtwork(kind: .frontCover, mimeType: "image/png", width: 1200, height: 800, data: largePNG)

        let (embeddedTrack, _) = try ArtworkManager.embedArtwork(largeArt, into: flacURL, track: baseTrack, policy: .canWriteTags, writer: writer)
        XCTAssertTrue(embeddedTrack.hasFrontCover)
        XCTAssertEqual(embeddedTrack.artworkWidth, 1200)

        let extractedURL = try ArtworkManager.extractArtworkToFolder(from: flacURL)
        XCTAssertEqual(extractedURL.lastPathComponent, "cover.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extractedURL.path))

        // The inspector saves the page that is on the screen.
        let page = EmbeddedArtwork(kind: .booklet, mimeType: "image/jpeg", width: 300, height: 200, data: resized.data)
        let pageURL = try ArtworkManager.saveArtworkToFolder(page, beside: flacURL, filenameStem: "booklet")
        XCTAssertEqual(pageURL.lastPathComponent, "booklet.jpg")
        XCTAssertEqual(try Data(contentsOf: pageURL), resized.data)
        XCTAssertThrowsError(try ArtworkManager.saveArtworkToFolder(page, beside: flacURL, policy: .neverModifyFiles))

        let (resizedTracks, tx) = try ArtworkManager.bulkResizeEmbeddedArtwork(
            tracks: [embeddedTrack],
            maxDimension: 400,
            format: .jpeg,
            quality: 0.85,
            policy: .canWriteTags,
            writer: writer
        )
        XCTAssertEqual(tx.snapshots.count, 1)
        XCTAssertEqual(resizedTracks[0].artworkWidth, 400)
        XCTAssertEqual(resizedTracks[0].artworkHeight, 267)

        // Verify on disk
        let (reRead, _) = try MetadataIO.readTrack(at: flacURL)
        XCTAssertEqual(reRead.artworkWidth, 400)
        XCTAssertEqual(reRead.artworkHeight, 267)
    }

    // MARK: - 3. LyricsManager

    func testLyricsManagerLRCParseShiftSidecarAndEmbed() throws {
        let lrc = """
        [ti:Midnight]
        [ar:Miles]
        [00:10.50]First line here
        [00:15.00][01:00.25]Chorus line
        """

        let (lines, meta) = LyricsManager.parseLRC(lrc)
        XCTAssertEqual(meta["ti"], "Midnight")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].timestampSeconds, 10.50, accuracy: 0.01)
        XCTAssertEqual(lines[2].timestampSeconds, 60.25, accuracy: 0.01)
        XCTAssertEqual(lines[2].text, "Chorus line")

        // Shift by +2.5 seconds
        let shifted = LyricsManager.shiftLRC(lrc, offsetSeconds: 2.5)
        let (shiftedLines, _) = LyricsManager.parseLRC(shifted)
        XCTAssertEqual(shiftedLines[0].timestampSeconds, 13.0, accuracy: 0.01)
        XCTAssertEqual(shiftedLines[2].timestampSeconds, 62.75, accuracy: 0.01)

        // Strip timestamps -> clean plain text
        let plain = LyricsManager.stripTimestamps(from: lrc)
        XCTAssertTrue(plain.contains("First line here"))
        XCTAssertFalse(plain.contains("[00:10.50]"))

        // Sidecar read/write
        let audioURL = tempDir.appendingPathComponent("song.flac")
        try Data("stub".utf8).write(to: audioURL)
        let lyricsData = LyricsData(plainText: plain, syncedLRC: shifted)
        let sidecarURL = try LyricsManager.writeSidecarLyrics(lyricsData, for: audioURL)
        XCTAssertEqual(sidecarURL.pathExtension, "lrc")

        let readSidecar = try XCTUnwrap(LyricsManager.readSidecarLyrics(for: audioURL))
        XCTAssertEqual(readSidecar.syncedLRC, shifted)
        XCTAssertNotNil(readSidecar.plainText)
    }

    // MARK: - 4. CueSheetEngine (Parse, Serialize, Expand, Split)

    func testCueSheetParseSerializeExpandAndSplit() async throws {
        let albumWAV = tempDir.appendingPathComponent("album_image.wav")
        try TestAudioFixtures.writeSineWAV(to: albumWAV, frequenciesHz: [440], durationSeconds: 4.0)

        let cueText = """
        REM GENRE Jazz
        REM DATE 1959
        REM DISCID 450B0A05
        REM COMMENT "ExactAudioCopy v1.6"
        PERFORMER "Miles Davis"
        TITLE "Kind of Blue"
        FILE "album_image.wav" WAVE
          TRACK 01 AUDIO
            TITLE "So What"
            PERFORMER "Miles Davis"
            SONGWRITER "Miles Davis"
            ISRC USSM15900001
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Freddie Freeloader"
            PERFORMER "Miles Davis"
            INDEX 00 00:01:60
            INDEX 01 00:02:00
        """

        let cueURL = tempDir.appendingPathComponent("album_image.cue")
        try cueText.write(to: cueURL, atomically: true, encoding: .utf8)

        let parsed = try CueSheetEngine.parse(url: cueURL)
        XCTAssertEqual(parsed.albumTitle, "Kind of Blue")
        XCTAssertEqual(parsed.albumPerformer, "Miles Davis")
        XCTAssertEqual(parsed.genre, "Jazz")
        XCTAssertEqual(parsed.date, "1959")
        XCTAssertEqual(parsed.tracks.count, 2)
        XCTAssertEqual(parsed.tracks[0].index01Seconds, 0.0, accuracy: 0.02)
        XCTAssertEqual(parsed.tracks[1].index01Seconds, 2.0, accuracy: 0.02)
        XCTAssertEqual(parsed.tracks[1].index00Seconds ?? 0, 1.8, accuracy: 0.02)

        // Roundtrip serialize -> re-parse
        let serialized = CueSheetEngine.serialize(parsed)
        let reparsed = try CueSheetEngine.parse(text: serialized, sheetPath: cueURL.path)
        XCTAssertEqual(reparsed.albumTitle, parsed.albumTitle)
        XCTAssertEqual(reparsed.tracks.count, 2)
        XCTAssertEqual(reparsed.tracks[1].title, "Freddie Freeloader")

        // Expand into virtual playable tracks
        let virtualTracks = try CueSheetEngine.expandToVirtualTracks(parsed, audioURL: albumWAV)
        XCTAssertEqual(virtualTracks.count, 2)
        XCTAssertEqual(virtualTracks[0].cueStartSeconds, 0.0)
        XCTAssertEqual(virtualTracks[0].cueEndSeconds, 2.0)
        XCTAssertEqual(virtualTracks[0].effectiveDurationSeconds, 2.0, accuracy: 0.05)
        XCTAssertEqual(virtualTracks[1].cueStartSeconds, 2.0)
        XCTAssertEqual(virtualTracks[1].cueEndSeconds ?? 0, 4.0, accuracy: 0.05)

        // Split CUE into 2 standalone tagged lossless files with artwork!
        let coverData = try TestAudioFixtures.makeTestImage(width: 500, height: 500, format: .jpeg)
        let splitDir = tempDir.appendingPathComponent("SplitOut", isDirectory: true)
        #if MAC_APP_STORE
        let splitPreset = ConversionPreset.defaults.first { $0.targetFormat == .alac }!
        #else
        let splitPreset = ConversionPreset.defaults.first { $0.targetFormat == .flac }!
        #endif
        let splitURLs = try await CueSheetEngine.splitCueSheet(
            parsed,
            audioURL: albumWAV,
            outputDirectory: splitDir,
            preset: splitPreset,
            preserveArtwork: coverData
        )
        XCTAssertEqual(splitURLs.count, 2)

        let (splitTrack1, art1) = try MetadataIO.readTrack(at: splitURLs[0])
        XCTAssertEqual(splitTrack1.title, "So What")
        XCTAssertEqual(splitTrack1.album, "Kind of Blue")
        XCTAssertEqual(splitTrack1.trackNumber, 1)
        XCTAssertEqual(splitTrack1.trackTotal, 2)
        XCTAssertEqual(splitTrack1.durationSeconds, 2.0, accuracy: 0.15)
        XCTAssertEqual(art1.count, 1)

        let (splitTrack2, _) = try MetadataIO.readTrack(at: splitURLs[1])
        XCTAssertEqual(splitTrack2.title, "Freddie Freeloader")
        XCTAssertEqual(splitTrack2.trackNumber, 2)
        XCTAssertEqual(splitTrack2.durationSeconds, 2.0, accuracy: 0.15)
    }

    // MARK: - 5. FormatConverter (WAV -> FLAC & ALAC with Full Metadata + Art Preservation)

    func testFormatConverterWAVToFLACPreservesAllTagsAndArtwork() async throws {
        #if MAC_APP_STORE
        throw XCTSkip("FLAC encoding uses optional external FFmpeg, which is disabled in Mac App Store builds")
        #else
        let wavURL = tempDir.appendingPathComponent("master.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, frequenciesHz: [440, 554.37], durationSeconds: 1.0)

        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 500, height: 500, format: .jpeg)
        let cover = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 500, height: 500, data: coverJPEG)
        let rich = TestAudioFixtures.makeRichTrack(filePath: wavURL.path)

        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("conv_snaps"))
        _ = try writer.writeTrack(rich, artworks: [cover], policy: .canWriteTags, operationName: "Tag WAV")

        let flacOut = tempDir.appendingPathComponent("converted.flac")
        let flacPreset = ConversionPreset.defaults.first { $0.targetFormat == .flac }!
        let result = try await FormatConverter.convert(track: rich, outputURL: flacOut, preset: flacPreset)

        XCTAssertEqual(result.outputTrack.format, .flac)
        XCTAssertTrue(result.outputTrack.isLossless)
        XCTAssertEqual(result.outputTrack.title, rich.title)
        XCTAssertEqual(result.outputTrack.artists, rich.artists)
        XCTAssertEqual(result.outputTrack.genres, rich.genres)
        XCTAssertEqual(result.outputTrack.work, rich.work)
        XCTAssertEqual(result.outputTrack.customFields["EDITION"], ["SHM-SACD Remaster"])
        XCTAssertTrue(result.outputTrack.hasFrontCover)
        XCTAssertEqual(result.outputTrack.artworkWidth, 500)
        try TestAudioFixtures.assertValidWithFFprobe(url: flacOut)
        #endif
    }

    // MARK: - 6. ITunesLibraryImporter (Tracks, Folders, Manual + Binary Smart Criteria)

    func testITunesLibraryImporterParsesTracksFoldersManualAndSmartPlaylists() throws {
        // Construct genuine Apple SLst binary Smart Criteria:
        // Rule 1: Genre (0x08) contains (string, code=2) "Jazz"
        // Rule 2: Rating (0x19) greaterThan (int, code=0x10) 60
        var criteria = Data("SLst".utf8)
        criteria.append(TestAudioFixtures.uint32BE(0x00010001))
        criteria.append(TestAudioFixtures.uint32BE(2)) // 2 rules
        criteria.append(TestAudioFixtures.uint32BE(0)) // match ALL (AND)
        criteria.append(Data(repeating: 0, count: 120)) // 136-byte header total

        // Rule 1: String rule (Genre contains "Jazz")
        let jazzUTF16 = "Jazz".data(using: .utf16BigEndian)!
        criteria.append(TestAudioFixtures.uint32BE(0x08)) // Genre
        criteria.append(Data([0x01, 0x00, 0x00, 0x02]))   // string positive + contains
        criteria.append(Data(repeating: 0, count: 44))
        criteria.append(TestAudioFixtures.uint32BE(UInt32(jazzUTF16.count)))
        criteria.append(jazzUTF16)

        // Rule 2: Numeric rule (Rating > 60)
        criteria.append(TestAudioFixtures.uint32BE(0x19)) // Rating
        criteria.append(Data([0x00, 0x00, 0x00, 0x10]))   // int positive + greaterThan
        criteria.append(Data(repeating: 0, count: 44))
        criteria.append(TestAudioFixtures.uint32BE(68))
        var numPayload = Data(repeating: 0, count: 68)
        numPayload.replaceSubrange(0..<8, with: TestAudioFixtures.uint64BE(60))
        criteria.append(numPayload)

        // Binary Smart Info: limit = 25 songs, highest rating first
        var smartInfo = Data(repeating: 0, count: 24)
        smartInfo[1] = 1    // rules are used
        smartInfo[2] = 1    // limit is on
        smartInfo[3] = 0x03 // items
        smartInfo[7] = 0x1C // highest rating
        smartInfo.replaceSubrange(8..<12, with: TestAudioFixtures.uint32BE(25))

        let plistDict: [String: Any] = [
            "Tracks": [
                "101": [
                    "Track ID": 101,
                    "Name": "So What",
                    "Artist": "Miles Davis",
                    "Album": "Kind of Blue",
                    "Album Artist": "Miles Davis",
                    "Genre": "Jazz",
                    "Composer": "Miles Davis",
                    "Work": "Kind of Blue Suite",
                    "Movement Name": "Part I",
                    "Movement Number": 1,
                    "Movement Count": 5,
                    "Kind": "Apple Lossless audio file",
                    "Total Time": 562000,
                    "Sample Rate": 96000,
                    "Bit Rate": 2400,
                    "Year": 1959,
                    "Rating": 100,
                    "Play Count": 18,
                    "Skip Count": 1,
                    "Loved": true,
                    "Location": "file:///Users/test/Music/So%20What.m4a"
                ]
            ],
            "Playlists": [
                [
                    "Name": "Jazz Collection",
                    "Folder": true,
                    "Playlist Persistent ID": "FOLDER01"
                ],
                [
                    "Name": "Late Night",
                    "Parent Persistent ID": "FOLDER01",
                    "Playlist Items": [["Track ID": 101]]
                ],
                [
                    "Name": "Top Jazz",
                    "Parent Persistent ID": "FOLDER01",
                    "Smart Criteria": criteria,
                    "Smart Info": smartInfo
                ]
            ]
        ]

        let xmlData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        let imported = try ITunesLibraryImporter.importLibrary(data: xmlData)

        XCTAssertEqual(imported.tracks.count, 1)
        let track = imported.tracks[0]
        XCTAssertEqual(track.title, "So What")
        XCTAssertEqual(track.format, .alac)
        XCTAssertTrue(track.isLossless)
        XCTAssertTrue(track.isHiRes)
        XCTAssertEqual(track.filePath, "/Users/test/Music/So What.m4a")
        XCTAssertEqual(track.rating, 100)
        XCTAssertEqual(track.playCount, 18)
        XCTAssertEqual(track.skipCount, 1)
        XCTAssertTrue(track.isLoved)
        XCTAssertEqual(track.work, "Kind of Blue Suite")
        XCTAssertEqual(track.movement, "Part I")

        XCTAssertEqual(imported.folders.count, 1)
        XCTAssertEqual(imported.folders[0].name, "Jazz Collection")

        XCTAssertEqual(imported.manualPlaylists.count, 1)
        XCTAssertEqual(imported.manualPlaylists[0].name, "Late Night")
        XCTAssertEqual(imported.manualPlaylists[0].folderID, imported.folders[0].id)
        XCTAssertEqual(imported.manualPlaylists[0].trackIDs, [track.id])

        XCTAssertEqual(imported.smartPlaylists.count, 1)
        let smart = imported.smartPlaylists[0]
        XCTAssertEqual(smart.name, "Top Jazz")
        XCTAssertEqual(smart.folderID, imported.folders[0].id)
        XCTAssertEqual(smart.rootGroup.matchMode, .all)
        XCTAssertEqual(smart.rootGroup.children.count, 2)
        XCTAssertEqual(smart.limit?.amount, 25)
        XCTAssertEqual(smart.limit?.unit, .tracks)
        XCTAssertEqual(smart.sortBy, .rating)
        XCTAssertFalse(smart.sortAscending)

        if case .predicate(let p1) = smart.rootGroup.children[0] {
            XCTAssertEqual(p1.field, .genre)
            XCTAssertEqual(p1.op, .contains)
            XCTAssertEqual(p1.value, "Jazz")
        } else {
            XCTFail("Expected predicate for rule 1")
        }
        if case .predicate(let p2) = smart.rootGroup.children[1] {
            XCTAssertEqual(p2.field, .rating)
            XCTAssertEqual(p2.op, .greaterThan)
            XCTAssertEqual(p2.value, "60")
        } else {
            XCTFail("Expected predicate for rule 2")
        }
    }

    // MARK: - 7. PlaylistFileIO (M3U8, PLS, XSPF Roundtrip)

    func testPlaylistFileIORoundTripM3U8PLSXSPF() throws {
        let musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let t1 = Track(
            filePath: musicDir.appendingPathComponent("01 So What.flac").path,
            durationSeconds: 562,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        let t2 = Track(
            filePath: musicDir.appendingPathComponent("02 Blue & Green.flac").path,
            durationSeconds: 337,
            title: "Blue & Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )

        let playlistDir = tempDir.appendingPathComponent("Playlists", isDirectory: true)

        for fmt in [PlaylistFileFormat.m3u8, .pls, .xspf] {
            let outURL = playlistDir.appendingPathComponent("Favorites.\(fmt.fileExtension)")
            try PlaylistFileIO.exportPlaylist(name: "My Favorites", tracks: [t1, t2], to: outURL, format: fmt, useRelativePaths: true)

            let imported = try PlaylistFileIO.importPlaylist(from: outURL)
            XCTAssertEqual(imported.format, fmt)
            XCTAssertEqual(imported.entries.count, 2)
            XCTAssertEqual(imported.entries[0].filePath, t1.filePath)
            XCTAssertEqual(imported.entries[1].filePath, t2.filePath)
            XCTAssertEqual(imported.entries[0].title, "So What")
            XCTAssertEqual(imported.entries[1].title, "Blue & Green")
            XCTAssertEqual(imported.entries[0].artist, "Miles Davis")
            XCTAssertEqual(imported.entries[0].durationSeconds ?? 0, 562, accuracy: 1.0)
        }
    }

    // MARK: - 8. FolderWatcher (Volume Inspect, Source Scan & Live FSEvents Add/Rename/Delete)

    func testFolderWatcherScanAndLiveFSEventsAddRenameDelete() async throws {
        let watchDir = tempDir.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        // Volume inspection
        let vol = FolderWatcher.inspectVolume(at: watchDir)
        XCTAssertNotNil(vol)
        XCTAssertFalse(vol?.volumeUUID.isEmpty ?? true)

        // Pre-populate files for scanSource filter test
        let keptFLAC = watchDir.appendingPathComponent("keep.flac")
        let hiddenFLAC = watchDir.appendingPathComponent(".hidden.flac")
        let ignoredTXT = watchDir.appendingPathComponent("notes.txt")
        let excludedDir = watchDir.appendingPathComponent("ExcludeMe", isDirectory: true)
        try FileManager.default.createDirectory(at: excludedDir, withIntermediateDirectories: true)
        let excludedFLAC = excludedDir.appendingPathComponent("skip.flac")

        try Data("a".utf8).write(to: keptFLAC)
        try Data("b".utf8).write(to: hiddenFLAC)
        try Data("c".utf8).write(to: ignoredTXT)
        try Data("d".utf8).write(to: excludedFLAC)

        let source = LibrarySource(
            name: "Test Watch",
            rootPath: watchDir.path,
            filter: SourceFilter(excludePatterns: ["*/ExcludeMe/*"], ignoreHiddenFiles: true)
        )

        let scanned = try await FolderWatcher.scanSource(source)
        XCTAssertEqual(scanned.map(\.lastPathComponent), ["keep.flac"])
        XCTAssertTrue(FolderWatcher.isSourceOnline(source))

        // Start live FSEvents watcher
        final class EventCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [FileWatchEvent] = []
            func append(_ ev: FileWatchEvent) {
                lock.lock()
                items.append(ev)
                lock.unlock()
            }
            func snapshot() -> [FileWatchEvent] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }

        let watcher = FolderWatcher(coalesceIntervalSeconds: 0.1)
        let collector = EventCollector()
        watcher.onEvent = { ev in
            collector.append(ev)
        }
        try watcher.startWatching(source: source)
        defer { watcher.stopAll() }

        // Give FSEvents a brief moment to register
        try await Task.sleep(nanoseconds: 250_000_000)

        // 1. Add a new audio file
        let addedURL = watchDir.appendingPathComponent("live_new.wav")
        try TestAudioFixtures.writeSineWAV(to: addedURL, durationSeconds: 0.2)
        let sawAdd = await eventually {
            collector.snapshot().contains { ev in
                if case .added(let u, let sid) = ev { return u.lastPathComponent == "live_new.wav" && sid == source.id }
                return false
            }
        }

        // 2. Rename the file
        let renamedURL = watchDir.appendingPathComponent("live_renamed.wav")
        try FileManager.default.moveItem(at: addedURL, to: renamedURL)
        let sawRename = await eventually {
            collector.snapshot().contains { ev in
                if case .renamed(let from, let to, let sid) = ev {
                    return from.lastPathComponent == "live_new.wav" && to.lastPathComponent == "live_renamed.wav" && sid == source.id
                }
                return false
            }
        }

        // 3. Delete the file
        try FileManager.default.removeItem(at: renamedURL)
        let sawRemove = await eventually {
            collector.snapshot().contains { ev in
                if case .removed(let u, let sid) = ev { return u.lastPathComponent == "live_renamed.wav" && sid == source.id }
                return false
            }
        }

        let snapshot = collector.snapshot()
        XCTAssertTrue(sawAdd, "Expected live FSEvents .added for live_new.wav; got: \(snapshot)")
        XCTAssertTrue(sawRename, "Expected live FSEvents .renamed from live_new.wav -> live_renamed.wav; got: \(snapshot)")
        XCTAssertTrue(sawRemove, "Expected live FSEvents .removed for live_renamed.wav; got: \(snapshot)")
    }
}
