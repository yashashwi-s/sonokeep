import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Editing one tag, or undoing a file move, must leave everything else in the file as it was.
final class TagPreservationTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "TagPreservation")
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    // MARK: - SafeTagWriter

    func testEditFromAListRowKeepsLyricsTheRowDoesNotCarry() throws {
        let url = tempDir.appendingPathComponent("lyrics.flac")
        try writeFLAC(comments: ["TITLE=Old", "ARTIST=Artist", "LYRICS=First line\nSecond line", "SYNCEDLYRICS=[00:01.00]First line"], to: url)

        // A list row: no lyrics text, only the note that the file has some.
        var row = try MetadataIO.readTrack(at: url).track
        row.lyricsPlain = nil
        row.lyricsSyncedLRC = nil
        row.hasLyricsFlag = true
        row.title = "New"
        _ = try makeWriter().writeTrack(row, policy: .canWriteTags, operationName: "Edit Title")

        let edited = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(edited.title, "New")
        XCTAssertEqual(edited.lyricsPlain, "First line\nSecond line")
        XCTAssertEqual(edited.lyricsSyncedLRC, "[00:01.00]First line")
    }

    func testClearedLyricsAreRemovedFromTheFile() throws {
        let url = tempDir.appendingPathComponent("cleared.flac")
        try writeFLAC(comments: ["TITLE=Song", "LYRICS=Words"], to: url)

        var track = try MetadataIO.readTrack(at: url).track
        track.lyricsPlain = nil
        track.lyricsSyncedLRC = nil
        track.hasLyricsFlag = false
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Clear Lyrics")

        XCTAssertEqual(try storedComments(in: url), ["TITLE=Song"])
    }

    func testUndoOfAMoveNeverWritesTags() throws {
        let original = tempDir.appendingPathComponent("Before/song.flac")
        let moved = tempDir.appendingPathComponent("After/song.flac")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeFLAC(comments: ["TITLE=In The File", "LYRICS=Words"], to: moved)
        let bytes = try Data(contentsOf: moved)

        // The library row holds an edit that was never written to the file.
        let id = UUID()
        let transactionID = UUID()
        let row = Track(id: id, filePath: original.path, title: "Library Only")
        let transaction = TagEditTransaction(
            id: transactionID,
            operationName: "Organize",
            snapshots: [TagSnapshot(transactionID: transactionID, trackID: id, filePath: original.path, operationName: "Organize", previousTrack: row)],
            fileMoves: [FileMoveRecord(trackID: id, sourcePath: original.path, destinationPath: moved.path)]
        )
        _ = try makeWriter().restoreTransaction(transaction, policy: .canWriteTags)

        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testUndoOfAMoveWorksForAFormatWithoutATagWriter() throws {
        let original = tempDir.appendingPathComponent("Before/song.dff")
        let moved = tempDir.appendingPathComponent("After/song.dff")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestAudioFixtures.writeSyntheticDFF(to: moved, title: "Title", artist: "Artist")

        let id = UUID()
        let transactionID = UUID()
        let transaction = TagEditTransaction(
            id: transactionID,
            operationName: "Organize",
            snapshots: [TagSnapshot(transactionID: transactionID, trackID: id, filePath: original.path, operationName: "Organize", previousTrack: Track(id: id, filePath: original.path, title: "Title"))],
            fileMoves: [FileMoveRecord(trackID: id, sourcePath: original.path, destinationPath: moved.path)]
        )
        let restored = try makeWriter().restoreTransaction(transaction, policy: .canWriteTags)

        XCTAssertEqual(restored.map(\.filePath), [original.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testBatchEditWithBaseKeepsTagsChangedInAnotherApp() throws {
        let url = tempDir.appendingPathComponent("external.flac")
        try writeFLAC(comments: ["TITLE=Title", "ARTIST=Old Artist"], to: url)
        let base = try MetadataIO.readTrack(at: url).track
        var edited = base
        edited.title = "New Title"

        try writeFLAC(comments: ["TITLE=Title", "ARTIST=Artist From Another App"], to: url)
        _ = try makeWriter().writeTracks(
            [edited],
            baseTracksByID: [base.id: base],
            policy: .canWriteTags,
            operationName: "Edit Title"
        )

        XCTAssertEqual(try storedComments(in: url), ["TITLE=New Title", "ARTIST=Artist From Another App"])
    }

    func testPlayStatsKeepNoBackupAndLeaveOtherTagsAlone() throws {
        let url = tempDir.appendingPathComponent("stats.flac")
        try writeFLAC(comments: ["TITLE=In The File", "LYRICS=Words"], to: url)
        var row = try MetadataIO.readTrack(at: url).track
        row.title = "Library Only"
        row.lyricsPlain = nil
        row.playCount = 7

        try makeWriter().writePlayStats(of: row, policy: .canWriteTags)

        XCTAssertEqual(try storedComments(in: url), ["TITLE=In The File", "LYRICS=Words", "PLAYCOUNT=7"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotDirectory.path), "Play statistics must not use up tag undo backups")
    }

    func testFileNameAtTheLengthLimitCanBeWritten() throws {
        let url = tempDir.appendingPathComponent(String(repeating: "a", count: 250) + ".flac")
        try writeFLAC(comments: ["TITLE=Old"], to: url)
        var track = try MetadataIO.readTrack(at: url).track
        track.title = String(repeating: "Long enough to outgrow the header. ", count: 10).trimmingCharacters(in: .whitespaces)
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, track.title)
    }

    // MARK: - ID3

    func testPerformersInID3v23SurviveRepeatedEdits() throws {
        let url = tempDir.appendingPathComponent("credits.mp3")
        let credits = Data([0x00]) + Data("vocals\0Ella Fitzgerald\0piano\0Oscar Peterson".utf8)
        try writeMP3(version: 3, frames: [
            id3Frame("TIT2", Data([0x00]) + Data("Old".utf8)),
            id3Frame("IPLS", credits)
        ], to: url)
        let performers = ["Ella Fitzgerald (vocals)", "Oscar Peterson (piano)"]
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.performers, performers)

        // An unrelated edit, then an edit that rewrites the credits themselves.
        var track = try MetadataIO.readTrack(at: url).track
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.performers, performers)

        track.performers = performers + ["Herb Ellis (guitar)"]
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Performers")
        let reread = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(reread.performers, performers + ["Herb Ellis (guitar)"])
        XCTAssertEqual(reread.title, "New")
        XCTAssertEqual(try Data(contentsOf: url)[3], 3, "The tag must stay ID3v2.3")
    }

    func testEditingATitleKeepsEveryOtherID3Frame() throws {
        let url = tempDir.appendingPathComponent("extras.mp3")
        let picture = try TestAudioFixtures.makeTestImage(width: 4, height: 4, format: .png)
        func comment(_ id: String, _ language: String, _ description: String, _ text: String) -> Data {
            id3Frame(id, Data([0x03]) + Data("\(language)\(description)\0\(text)".utf8))
        }
        func popularimeter(_ owner: String, _ rating: UInt8) -> Data {
            id3Frame("POPM", Data("\(owner)\0".utf8) + Data([rating, 0, 0, 0, 5]))
        }
        let pieces: [Data] = [Data([0x03]), Data("image/png\0".utf8), Data([0x12]), Data("Drawing\0".utf8), picture]
        let illustration = Data(pieces.joined())
        let kept = [
            comment("COMM", "deu", "", "Hauptkommentar"),
            comment("COMM", "eng", "Ripper", "Second comment"),
            comment("USLT", "jpn", "", "Kashi"),
            comment("USLT", "eng", "", "Lyrics"),
            popularimeter("Windows Media Player 9 Series", 196),
            popularimeter("someone@example.com", 64),
            id3Frame("TXXX", Data([0x03]) + Data("LABELS\0One\0Two".utf8)),
            id3Frame("TRCK", Data([0x03]) + Data("A1".utf8)),
            id3Frame("APIC", illustration),
            id3Frame("PRIV", Data("owner\0".utf8) + Data([1, 2, 3]))
        ]
        try writeMP3(version: 4, frames: [id3Frame("TIT2", Data([0x03]) + Data("Old".utf8))] + kept, to: url)

        var track = try MetadataIO.readTrack(at: url).track
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")

        let written = try Data(contentsOf: url)
        for frame in kept {
            XCTAssertNotNil(written.range(of: frame), "Lost or changed: \(String(decoding: frame.prefix(48), as: UTF8.self))")
        }
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "New")
    }

    func testHalfStarsSurviveInMP3AndMatchMusicBee() throws {
        for (stars, stored) in [(10, 13), (30, 54), (50, 118), (70, 186), (90, 242), (20, 1), (40, 64), (60, 128), (80, 196), (100, 255)] {
            let url = tempDir.appendingPathComponent("rating-\(stars).mp3")
            let theirs = id3Frame("POPM", Data("MusicBee\0".utf8) + Data([UInt8(stored), 0, 0, 0, 0]))
            try writeMP3(version: 3, frames: [id3Frame("TIT2", Data([0x00]) + Data("Old".utf8)), theirs], to: url)
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.rating, stars)

            var track = try MetadataIO.readTrack(at: url).track
            track.rating = stars == 50 ? 100 : 50
            _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Rate")
            track.rating = stars
            _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Rate")
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.rating, stars)
            XCTAssertNotNil(try Data(contentsOf: url).range(of: Data("MusicBee\0".utf8) + Data([UInt8(stored)])), "\(stars)")
        }
    }

    func testLargeWAVFormatIsReadAndNeverWritten() throws {
        // RF64: the 32-bit sizes are 0xFFFFFFFF and the real ones are in `ds64`.
        let unknown = TestAudioFixtures.uint32LE(0xFFFF_FFFF)
        let audio = Data(count: 176_400)
        var body = Data("WAVE".utf8) + Data("ds64".utf8) + TestAudioFixtures.uint32LE(28)
        body += TestAudioFixtures.uint64LE(UInt64(audio.count + 72)) + TestAudioFixtures.uint64LE(UInt64(audio.count))
        body += TestAudioFixtures.uint64LE(44_100) + TestAudioFixtures.uint32LE(0)
        body += Data("fmt ".utf8) + TestAudioFixtures.uint32LE(16)
        body += TestAudioFixtures.uint16LE(1) + TestAudioFixtures.uint16LE(2)
        body += TestAudioFixtures.uint32LE(44_100) + TestAudioFixtures.uint32LE(176_400)
        body += TestAudioFixtures.uint16LE(4) + TestAudioFixtures.uint16LE(16)
        body += Data("data".utf8) + unknown + audio
        let url = tempDir.appendingPathComponent("concert.wav")
        let original = Data("RF64".utf8) + unknown + body
        try original.write(to: url)

        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertFalse(track.isCorrupt, track.corruptionReason ?? "")
        XCTAssertEqual(track.durationSeconds, 1, accuracy: 0.001)
        XCTAssertEqual(track.sampleRate, 44_100)
        XCTAssertEqual(MetadataIO.detectMagicFormat(at: url), .wav)

        track.title = "Concert"
        XCTAssertThrowsError(try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title"))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    // MARK: - Vorbis comments

    func testEditingATitleKeepsEveryOtherVorbisComment() throws {
        let url = tempDir.appendingPathComponent("vorbis.flac")
        let rest = [
            "ARTIST=One", "ARTIST=Two",
            "TRACKNUMBER=A1",
            "MUSICBRAINZ_ARTISTID=11111111-1111-1111-1111-111111111111",
            "MUSICBRAINZ_ARTISTID=22222222-2222-2222-2222-222222222222",
            "ISRC=USSM15900113", "ISRC=USSM15900114",
            "LABEL=Columbia", "LABEL=Legacy",
            "COMMENT=A comment", "DESCRIPTION=A description",
            "ORIGINALDATE=1959-08-17",
            "BPM=118.5",
            "TOTALTRACKS=5"
        ]
        try writeFLAC(comments: ["TITLE=Old"] + rest, to: url)

        var track = try MetadataIO.readTrack(at: url).track
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")

        XCTAssertEqual(try storedComments(in: url), ["TITLE=New"] + rest)
    }

    func testOpusGainStaysAnR128Tag() throws {
        let existing = commentPayload(["TITLE=Song", "R128_TRACK_GAIN=-1280"])

        var track = Track(filePath: "")
        var artworks: [EmbeddedArtwork] = []
        try VorbisCommentCodec.parse(data: existing, into: &track, artworks: &artworks)
        XCTAssertEqual(try XCTUnwrap(track.replayGainTrackDb), 0, accuracy: 0.001)

        track.title = "New"
        XCTAssertEqual(
            commentLines(in: VorbisCommentCodec.update(existing: [existing], track: track)),
            ["TITLE=New", "R128_TRACK_GAIN=-1280"]
        )
        track.replayGainTrackDb = -3
        XCTAssertEqual(
            commentLines(in: VorbisCommentCodec.update(existing: [existing], track: track)),
            ["TITLE=New", "R128_TRACK_GAIN=-2048"]
        )
    }

    func testUnusualPictureTypeSurvivesATitleEdit() throws {
        let url = tempDir.appendingPathComponent("picture.flac")
        let image = try TestAudioFixtures.makeTestImage(width: 4, height: 4, format: .png)
        let block = pictureBlock(type: 17, description: "A bright coloured fish", data: image)
        try writeFLAC(comments: ["TITLE=Old"], pictures: [block], to: url)

        var track = try MetadataIO.readTrack(at: url).track
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")

        XCTAssertNotNil(try Data(contentsOf: url).range(of: block))
    }

    // MARK: - Year and release date

    func testAnEditNeverTakesTheYearOfTheOtherTagInAnMP3() throws {
        // Another program changed the year in the ID3v2 tag only. The APEv2 tag at the end still has the old one.
        let url = tempDir.appendingPathComponent("years.mp3")
        try writeMP3(version: 3, frames: [id3Frame("TIT2", Data("\0Song".utf8)), id3Frame("TYER", Data("\u{0}1995".utf8))], to: url)
        try appendAPETag([apeItem("Year", Data("1999-02-03".utf8))], to: url)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.year, 1995)

        var track = try MetadataIO.readTrack(at: url).track
        track.album = "Album"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Album", id3Version: .v24)

        let edited = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(edited.album, "Album")
        XCTAssertEqual(edited.year, 1995)
        XCTAssertEqual(edited.releaseDate, "1995")
    }

    func testAYearEditedInTheLibraryReachesACopyOfTheSong() throws {
        for year in [2001, nil] {
            let url = tempDir.appendingPathComponent("copy.flac")
            try writeFLAC(comments: ["TITLE=Song", "DATE=1999-05-01"], to: url)
            var row = try MetadataIO.readTrack(at: url).track
            row.year = year
            row.userEditedFields = [TrackMetadataField.year.rawValue]
            try MetadataIO.writeUserEdits(of: row, intoCopyAt: url)
            XCTAssertEqual(try storedComments(in: url), ["TITLE=Song"] + (year == nil ? [] : ["DATE=2001-05-01"]))
        }
    }

    func testAZeroAtTheEndOfACommentOrLyricsIsNotPartOfThem() throws {
        // Written this way by Picard, beets and many others.
        let url = tempDir.appendingPathComponent("zero.mp3")
        let frames: [(String, UInt8, String.Encoding)] = [("COMM", 1, .utf16LittleEndian), ("USLT", 3, .utf8)]
        try writeMP3(version: 4, frames: try frames.map { id, encoding, text in
            let mark = encoding == 1 ? Data([0xFF, 0xFE]) : Data()
            let words = try mark + XCTUnwrap("\0".data(using: text)) + mark + XCTUnwrap("Words\0".data(using: text))
            return id3Frame(id, Data([encoding]) + Data("eng".utf8) + words)
        }, to: url)
        let track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(track.comment, "Words")
        XCTAssertEqual(track.lyricsPlain, "Words")
    }

    // MARK: - APEv2

    func testEditingATitleKeepsEveryOtherAPEItem() throws {
        let url = tempDir.appendingPathComponent("song.ape")
        try TestAudioFixtures.writeSyntheticAPE(to: url)
        let kept = [
            apeItem("Artist", Data("One\0Two".utf8)),
            apeItem("Track", Data("A1".utf8)),
            apeItem("Cuesheet", Data("TITLE \"Album\"\r\nTRACK 01 AUDIO".utf8), flags: 1),
            apeItem("Private Data", Data([0, 1, 2, 0xFF]), flags: 2)
        ]
        try appendAPETag([apeItem("Title", Data("Old".utf8))] + kept, to: url)

        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(track.title, "Old")
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")

        let written = try Data(contentsOf: url)
        for item in kept {
            XCTAssertNotNil(written.range(of: item), "Lost or changed: \(String(decoding: item.dropFirst(8), as: UTF8.self))")
        }
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "New")
    }

    // MARK: - Tags from before Unicode

    private func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// An ID3v2.3 tag that calls every text Latin-1, whatever it is.
    private func legacyID3(_ frames: [(id: String, text: String)], _ encoding: String.Encoding) throws -> Data {
        var body = Data()
        for (id, text) in frames {
            let language = id == "COMM" ? Data("eng\0".utf8) : Data()
            let payload = try Data([0]) + language + XCTUnwrap(text.data(using: encoding), text)
            body += Data(id.utf8) + withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + Data([0, 0]) + payload
        }
        let size = body.count
        return Data("ID3".utf8) + Data([3, 0, 0, UInt8(size >> 21 & 0x7F), UInt8(size >> 14 & 0x7F), UInt8(size >> 7 & 0x7F), UInt8(size & 0x7F)]) + body
    }

    func testSongTagsFromBeforeUnicodeAreReadInTheirLanguage() throws {
        let cases: [(title: String, artist: String, album: String, encoding: String.Encoding)] = [
            ("菊花台", "周杰伦", "依然范特西", encoding(.GB_18030_2000)),
            ("月亮代表我的心", "鄧麗君", "島國之情歌", encoding(.dosChineseTrad)),
            ("スキ", "椎名林檎", "無罪モラトリアム", .shiftJIS),
            ("벚꽃 엔딩", "버스커 버스커", "버스커 버스커 1집", encoding(.dosKorean)),
            ("ГРУППА КРОВИ", "КИНО", "Группа крови", .windowsCP1251),
            ("ｱｲｳｴｵｶｷｸ", "ｻｼｽｾｿ", "ﾊﾝｶｸｶﾀｶﾅ", .shiftJIS),
            ("Hoppípolla", "Sigur Rós", "Takk…", .windowsCP1252),
            ("É o Amor", "Zezé Di Camargo & Luciano", "CORAÇÃO", .windowsCP1252),
            ("AÇÃO", "ÉTIENNE", "NÃO É", .isoLatin1),
            ("桜", "周杰伦", "Café", .utf8)
        ]
        for (title, artist, album, encoding) in cases {
            let tag = try legacyID3([("TIT2", title), ("TPE1", artist), ("TALB", album), ("COMM", title)], encoding)
            var track = Track(filePath: "")
            var artworks: [EmbeddedArtwork] = []
            try ID3TagCodec.parseID3v2(data: tag, into: &track, artworks: &artworks)
            XCTAssertEqual([track.title, track.artists.first, track.album, track.comment], [title, artist, album, title])

            // One edited field leaves the others readable, also when little of the old text is left.
            var edited = track
            edited.artists = ["New Artist"]
            edited.album = "New Album"
            for version in [ID3Version.v23, .v24] {
                let written = ID3TagCodec.updateID3v2(existingTags: [tag], track: edited, artworks: [], version: version, paddingBytes: 0)
                var reread = Track(filePath: "")
                try ID3TagCodec.parseID3v2(data: written, into: &reread, artworks: &artworks)
                XCTAssertEqual([reread.title, reread.artists.first, reread.album, reread.comment], [title, "New Artist", "New Album", title])
            }

            // The short tag at the end of older MP3s cuts its fields at 30 bytes.
            var short = Data("TAG".utf8)
            for text in [title, artist, album] {
                let bytes = try XCTUnwrap(text.data(using: encoding)).prefix(30)
                short += bytes + Data(repeating: 0, count: 30 - bytes.count)
            }
            short += Data(repeating: 0, count: 34) + Data([0xFF])
            var shortTrack = Track(filePath: "")
            ID3TagCodec.parseID3v1(data: short, into: &shortTrack)
            XCTAssertTrue(title.hasPrefix(shortTrack.title) && !shortTrack.title.isEmpty, shortTrack.title)
            XCTAssertTrue(artist.hasPrefix(shortTrack.artists.first ?? "-"), shortTrack.artists.first ?? "")
            XCTAssertEqual(shortTrack.album, album)
        }
    }

    func testTextReadWithTheWrongEncodingIsRecognized() {
        let garbled = MisreadTagText(["ÒÀÈ»·¶ÌØÎ÷", "ÖÜ½ÜÂ×", "Pop"])
        XCTAssertTrue(garbled.isFound)
        XCTAssertTrue(garbled.includes("ÖÜ½ÜÂ×"))
        XCTAssertFalse(garbled.includes("Pop"))
        XCTAssertFalse(garbled.includes("周杰伦"))
        XCTAssertTrue(MisreadTagText(["CafÃ© del Mar"]).isFound)
        for texts in [["Coração", "CANÇÃO"], ["Ágætis byrjun", "Sigur Rós"], ["Für Elise"], ["Naïveté"], ["周杰伦"], ["Don’t"], []] {
            XCTAssertFalse(MisreadTagText(texts).isFound, texts.joined(separator: ", "))
        }
    }

    func testWAVTextFromBeforeUnicodeIsReadAndKept() throws {
        let url = tempDir.appendingPathComponent("japanese.wav")
        try TestAudioFixtures.writeSineWAV(to: url, durationSeconds: 0.1)
        func text(_ id: String, _ value: String) throws -> Data {
            riffChunk(id, try XCTUnwrap(value.data(using: .shiftJIS)) + Data([0]))
        }
        let info = riffChunk("LIST", try Data([Data("INFO".utf8), text("INAM", "桜"), text("IART", "コブクロ"), text("IPRD", "さくら")].joined()))
        var wav = try Data(contentsOf: url) + info
        wav.replaceSubrange(4..<8, with: TestAudioFixtures.uint32LE(UInt32(wav.count - 8)))
        try wav.write(to: url)

        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual([track.title, track.artists.first, track.album], ["桜", "コブクロ", "さくら"])
        track.artists = ["New"]
        track.album = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Artist")
        let reread = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual([reread.title, reread.artists.first, reread.album], ["桜", "New", "New"])
    }

    // MARK: - RIFF and AIFF text

    func testWindowsTextInAWAVIsReadAndKept() throws {
        let url = tempDir.appendingPathComponent("legacy.wav")
        try TestAudioFixtures.writeSineWAV(to: url, durationSeconds: 0.1)
        let artist = riffChunk("IART", Data([0x42, 0x6A, 0xF6, 0x72, 0x6B, 0x00])) // "Björk" in Windows-1252
        let software = riffChunk("ISFT", Data("Old Ripper\0".utf8))
        let title = riffChunk("INAM", Data("Old\0".utf8))
        let info = riffChunk("LIST", Data([Data("INFO".utf8), title, artist, software].joined()))
        var wav = try Data(contentsOf: url) + info
        wav.replaceSubrange(4..<8, with: TestAudioFixtures.uint32LE(UInt32(wav.count - 8)))
        try wav.write(to: url)

        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(track.artists, ["Björk"])
        track.title = "New"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Title")

        let written = try Data(contentsOf: url)
        XCTAssertNotNil(written.range(of: artist))
        XCTAssertNotNil(written.range(of: software))
        let reread = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(reread.title, "New")
        XCTAssertEqual(reread.artists, ["Björk"])
    }

    func testMacTextInAnAIFFIsReadAndKept() throws {
        let url = tempDir.appendingPathComponent("legacy.aiff")
        let title = aiffChunk("NAME", Data([0x43, 0x61, 0x66, 0x8E])) // "Café" in Mac Roman
        let secondNote = aiffChunk("ANNO", Data("Second note".utf8))
        try writeAIFF(chunks: [title, aiffChunk("ANNO", Data("First note".utf8)), secondNote], to: url)

        var track = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(track.title, "Café")
        track.comment = "New note"
        _ = try makeWriter().writeTrack(track, policy: .canWriteTags, operationName: "Edit Comment")

        let written = try Data(contentsOf: url)
        XCTAssertNotNil(written.range(of: title))
        XCTAssertNotNil(written.range(of: secondNote))
        let reread = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(reread.title, "Café")
        XCTAssertEqual(reread.comment, "New note")
    }

    // MARK: - MP4

    func testFragmentedM4AHasItsFullLength() throws {
        func box(_ type: String, _ parts: Data...) -> Data { MP4TagCodec.buildBox(type: type, payload: Data(parts.joined())) }
        func words(_ values: UInt32...) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } } }
        func header(duration: UInt32) -> Data {
            let sound = box("hdlr", words(0, 0), Data("soun".utf8), words(0, 0, 0))
            let samples = box("stts", words(0, 1, duration / 1_024, 1_024))
            let media = box("mdia", box("mdhd", words(0, 0, 0, 48_000, duration, 0)), sound, box("minf", box("stbl", samples)))
            return box("moov",
                box("mvhd", words(0, 0, 0, 48_000, duration, 0)),
                box("trak", box("tkhd", words(0, 0, 0, 7, 0, 0)), media),
                box("mvex", box("trex", words(0, 7, 1, 1_024, 0, 0))))
        }
        // 100 samples of the usual length, 50 of another, and 3 with a length each.
        let usual = box("moof", box("traf", box("tfhd", words(0, 7)), box("trun", words(0, 100))))
        let other = box("moof", box("traf", box("tfhd", words(0x0A, 7, 1, 2_048)), box("trun", words(0x01, 50, 8))))
        let single = box("moof", box("traf", box("tfhd", words(0, 7)), box("trun", words(0x305, 3, 8, 0, 1_000, 9, 2_000, 9, 3_000, 9))))
        let foreign = box("moof", box("traf", box("tfhd", words(0, 8)), box("trun", words(0, 9_999))))
        let sound = box("mdat", Data(repeating: 0, count: 16))
        let samples = 100 * 1_024 + 50 * 2_048 + 6_000

        for headerSamples in [0, 200 * 1_024] {
            let file = Data([box("ftyp", Data("M4A ".utf8)), header(duration: UInt32(headerSamples)), usual, sound, other, sound, single, sound, foreign, sound].joined())
            let track = try MP4TagCodec.readMP4(data: file, url: URL(fileURLWithPath: "/fragments.m4a")).track
            XCTAssertEqual(track.durationSeconds, Double(samples + headerSamples) / 48_000, accuracy: 0.000_1)
        }
    }

    func testEditingATitleKeepsEveryOtherMP4Item() throws {
        let twoValues = freeform(mean: "com.apple.iTunes", name: "MY FIELD", values: ["One", "Two"])
        let foreign = freeform(mean: "com.example.app", name: "PRIVATE", values: ["Secret"])
        let unknown = MP4TagCodec.buildBox(type: "xid ", payload: textData("vendor:isrc:123"))
        let kept = [twoValues, foreign, unknown]
        // Files from older encoders end `udta` with four zero bytes. They used to be refused.
        let original = makeMP4(ilst: [MP4TagCodec.buildBox(type: "©nam", payload: textData("Old"))] + kept, terminatesUdta: true)
        let url = URL(fileURLWithPath: "/tmp/song.m4a")

        var track = try MP4TagCodec.readMP4(data: original, url: url).track
        XCTAssertEqual(track.title, "Old")
        track.title = "New"
        let written = try MP4TagCodec.writeMP4(originalData: original, track: track, artworks: [])

        for item in kept {
            XCTAssertNotNil(written.range(of: item), "Lost or changed: \(String(decoding: item, as: UTF8.self))")
        }
        XCTAssertEqual(try MP4TagCodec.readMP4(data: written, url: url).track.title, "New")
    }

    // MARK: - Fixtures

    private var snapshotDirectory: URL { tempDir.appendingPathComponent("snapshots", isDirectory: true) }

    private func makeWriter() -> SafeTagWriter {
        SafeTagWriter(snapshotDirectory: snapshotDirectory)
    }

    private func commentPayload(_ comments: [String]) -> Data {
        var data = TestAudioFixtures.uint32LE(4) + Data("test".utf8)
        data.append(TestAudioFixtures.uint32LE(UInt32(comments.count)))
        for comment in comments {
            let line = Data(comment.utf8)
            data.append(TestAudioFixtures.uint32LE(UInt32(line.count)))
            data.append(line)
        }
        return data
    }

    private func commentLines(in payload: Data) -> [String] {
        func number(at offset: Int) -> Int {
            (0..<4).reduce(0) { $0 | Int(payload[offset + $1]) << (8 * $1) }
        }
        var offset = 4 + number(at: 0)
        let count = number(at: offset)
        offset += 4
        var lines: [String] = []
        for _ in 0..<count {
            let length = number(at: offset)
            lines.append(String(decoding: payload[(offset + 4)..<(offset + 4 + length)], as: UTF8.self))
            offset += 4 + length
        }
        return lines
    }

    private func flacBlock(_ type: UInt8, _ payload: Data, isLast: Bool = false) -> Data {
        var block = Data([isLast ? type | 0x80 : type])
        block.append(TestAudioFixtures.uint32BE(UInt32(payload.count)).dropFirst())
        block.append(payload)
        return block
    }

    private func pictureBlock(type: UInt32, description: String, data: Data) -> Data {
        let mime = Data("image/png".utf8)
        let text = Data(description.utf8)
        var block = TestAudioFixtures.uint32BE(type)
        block.append(TestAudioFixtures.uint32BE(UInt32(mime.count)))
        block.append(mime)
        block.append(TestAudioFixtures.uint32BE(UInt32(text.count)))
        block.append(text)
        for value: UInt32 in [4, 4, 32, 0, UInt32(data.count)] {
            block.append(TestAudioFixtures.uint32BE(value))
        }
        block.append(data)
        return block
    }

    private func writeFLAC(comments: [String], pictures: [Data] = [], to url: URL) throws {
        var streamInfo = TestAudioFixtures.uint16BE(4096) + TestAudioFixtures.uint16BE(4096) + Data(repeating: 0, count: 6)
        let sampleRate: UInt64 = 44_100 << 44
        let layout: UInt64 = (1 << 41) | (15 << 36) // stereo, 16 bit
        streamInfo.append(TestAudioFixtures.uint64BE(sampleRate | layout | 44_100))
        streamInfo.append(Data(repeating: 0, count: 16))

        var file = Data("fLaC".utf8)
        file.append(flacBlock(0, streamInfo))
        for picture in pictures { file.append(flacBlock(6, picture)) }
        file.append(flacBlock(4, commentPayload(comments), isLast: true))
        file.append(Data([0xFF, 0xF8, 0xC9, 0x18]) + Data(repeating: 0x42, count: 512))
        try file.write(to: url)
    }

    private func storedComments(in url: URL) throws -> [String] {
        let data = try Data(contentsOf: url)
        var offset = 4
        while offset + 4 <= data.count {
            let header = data[offset]
            let length = Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
            if header & 0x7F == 4 {
                return commentLines(in: Data(data[(offset + 4)..<(offset + 4 + length)]))
            }
            if header & 0x80 != 0 { break }
            offset += 4 + length
        }
        return []
    }

    private func id3Frame(_ id: String, _ payload: Data) -> Data {
        // Below 128 bytes the size reads the same in ID3v2.3 and v2.4; larger frames here are v2.4 only.
        let parts: [Data] = [Data(id.utf8), BinaryEncode.syncsafe32(UInt32(payload.count)), Data([0, 0]), payload]
        return Data(parts.joined())
    }

    private func writeMP3(version: UInt8, frames: [Data], to url: URL) throws {
        let body = frames.reduce(Data(), +)
        var file = Data("ID3".utf8) + Data([version, 0, 0])
        file.append(BinaryEncode.syncsafe32(UInt32(body.count)))
        file.append(body)
        for _ in 0..<4 {
            file.append(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(repeating: 0, count: 413))
        }
        try file.write(to: url)
    }

    private func apeItem(_ key: String, _ value: Data, flags: UInt32 = 0) -> Data {
        var item = TestAudioFixtures.uint32LE(UInt32(value.count))
        item.append(TestAudioFixtures.uint32LE(flags))
        item.append(Data(key.utf8) + Data([0]))
        item.append(value)
        return item
    }

    private func appendAPETag(_ items: [Data], to url: URL) throws {
        let body = items.reduce(Data(), +)
        var file = try Data(contentsOf: url)
        file.append(body)
        file.append(Data("APETAGEX".utf8))
        for value: UInt32 in [2000, UInt32(body.count + 32), UInt32(items.count), 0, 0, 0] {
            file.append(TestAudioFixtures.uint32LE(value))
        }
        try file.write(to: url)
    }

    private func riffChunk(_ id: String, _ payload: Data) -> Data {
        var chunk = Data(id.utf8) + TestAudioFixtures.uint32LE(UInt32(payload.count))
        chunk.append(payload)
        if payload.count % 2 == 1 { chunk.append(0) }
        return chunk
    }

    private func aiffChunk(_ id: String, _ payload: Data) -> Data {
        var chunk = Data(id.utf8) + TestAudioFixtures.uint32BE(UInt32(payload.count))
        chunk.append(payload)
        if payload.count % 2 == 1 { chunk.append(0) }
        return chunk
    }

    private func writeAIFF(chunks: [Data], to url: URL) throws {
        var common = TestAudioFixtures.uint16BE(2) + TestAudioFixtures.uint32BE(256)
        common.append(TestAudioFixtures.uint16BE(16))
        common.append(Data([0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])) // 44100 Hz
        var body = Data("AIFF".utf8)
        body.append(aiffChunk("COMM", common))
        for chunk in chunks { body.append(chunk) }
        body.append(aiffChunk("SSND", Data(repeating: 0, count: 8 + 1024)))
        try (Data("FORM".utf8) + TestAudioFixtures.uint32BE(UInt32(body.count)) + body).write(to: url)
    }

    private func textData(_ text: String) -> Data {
        MP4TagCodec.buildDataSubAtom(typeIndicator: 1, value: Data(text.utf8))
    }

    private func freeform(mean: String, name: String, values: [String]) -> Data {
        var payload = MP4TagCodec.buildBox(type: "mean", payload: Data(count: 4) + Data(mean.utf8))
        payload.append(MP4TagCodec.buildBox(type: "name", payload: Data(count: 4) + Data(name.utf8)))
        for value in values { payload.append(textData(value)) }
        return MP4TagCodec.buildBox(type: "----", payload: payload)
    }

    private func makeMP4(ilst items: [Data], terminatesUdta: Bool) -> Data {
        let ftyp = MP4TagCodec.buildBox(type: "ftyp", payload: Data("M4A \u{0}\u{0}\u{0}\u{0}M4A isom".utf8))
        let handler = MP4TagCodec.buildBox(type: "hdlr", payload: Data(count: 8) + Data("mdirappl".utf8) + Data(count: 9))
        let ilst = MP4TagCodec.buildBox(type: "ilst", payload: items.reduce(Data(), +))
        let meta = MP4TagCodec.buildBox(type: "meta", payload: Data(count: 4) + handler + ilst)
        let udta = MP4TagCodec.buildBox(type: "udta", payload: terminatesUdta ? meta + Data(count: 4) : meta)

        func moov(chunkOffset: UInt32) -> Data {
            var movieHeader = Data(count: 20)
            movieHeader[14] = 0x03
            movieHeader[15] = 0xE8
            movieHeader[18] = 0x13
            movieHeader[19] = 0x88
            var box = MP4TagCodec.buildBox(
                type: "stco",
                payload: Data([0, 0, 0, 0, 0, 0, 0, 1]) + TestAudioFixtures.uint32BE(chunkOffset)
            )
            for container in ["stbl", "minf", "mdia", "trak"] {
                box = MP4TagCodec.buildBox(type: container, payload: box)
            }
            return MP4TagCodec.buildBox(type: "moov", payload: MP4TagCodec.buildBox(type: "mvhd", payload: movieHeader) + box + udta)
        }

        let audioStart = UInt32(ftyp.count + moov(chunkOffset: 0).count + 8)
        return ftyp + moov(chunkOffset: audioStart) + MP4TagCodec.buildBox(type: "mdat", payload: Data(repeating: 0x55, count: 64))
    }
}
