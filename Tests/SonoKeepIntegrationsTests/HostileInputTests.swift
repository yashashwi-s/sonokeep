import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// Puts pieces of a file together. Long `+` chains take older compilers too long.
private func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

/// Text and databases from other apps can hold anything: "nan" as a play count, a year of 99999999999, half a file.
/// None of it may stop the app. Each sample is damaged in repeatable ways and then read, saved, searched and exported.
///
/// `SONOKEEP_HOSTILE_ROUNDS` and `SONOKEEP_HOSTILE_START` choose the rounds, and `SONOKEEP_HOSTILE_LOG` names each one
/// before it runs.
final class HostileInputTests: XCTestCase {

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
        mutating func pick<T>(_ values: [T]) -> T { values[below(values.count)] }
    }

    private static let oddNumbers = [
        "nan", "inf", "-inf", "1e99", "-1e99", "1e19", "-1", "0", "-0", "0.0000001", "9223372036854775807",
        "9223372036854775808", "-9223372036854775808", "18446744073709551615", "99999999999999999999999", "4294967296",
        "2147483648", "", " ", "0x1F", "1.7976931348623157e308", "١٢٣", "½", "1,5", "+", "-", "."
    ]

    /// Swaps numbers for odd ones, and removes, repeats or cuts parts of the text.
    private static func damage(_ text: String, random: inout Random) -> String {
        var result = text
        for _ in 0...random.below(4) {
            switch random.below(6) {
            case 0, 1, 2:
                let numbers = result.ranges(of: #/\d+(\.\d+)?/#)
                guard !numbers.isEmpty else { continue }
                result.replaceSubrange(random.pick(numbers), with: random.pick(oddNumbers))
            case 3:
                var lines = result.components(separatedBy: "\n")
                let index = random.below(lines.count)
                if random.below(2) == 0 { lines.remove(at: index) } else { lines.insert(lines[random.below(lines.count)], at: index) }
                result = lines.joined(separator: "\n")
            case 4:
                guard !result.isEmpty else { continue }
                let index = result.index(result.startIndex, offsetBy: random.below(result.count))
                if random.below(4) == 0 {
                    result = String(result[..<index])
                } else {
                    result.remove(at: index)
                }
            default:
                let index = result.index(result.startIndex, offsetBy: random.below(result.count + 1))
                result.insert(contentsOf: random.pick(["\"", "\u{0}", "]", "[", ":", ",", "\r", "\u{FEFF}", "(", ")", "*", "\\", "🎵", "%", "/"]), at: index)
            }
        }
        return result
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sk-hostile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    /// Runs `body` over damaged copies of each sample and reports the slowest.
    private func run(_ name: String, samples: [String], rounds defaultRounds: Int = 150, _ body: (String) throws -> Void) {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_HOSTILE_ROUNDS"].flatMap(Int.init) ?? defaultRounds
        let start = environment["SONOKEEP_HOSTILE_START"].flatMap(Int.init) ?? 0
        for (index, sample) in samples.enumerated() {
            for round in start..<(start + rounds) {
                var random = Random(state: UInt64(index) << 32 | UInt64(round))
                let text = round == start ? sample : Self.damage(sample, random: &random)
                if environment["SONOKEEP_HOSTILE_LOG"] != nil {
                    FileHandle.standardError.write(Data("hostile: \(name) \(index) round \(round)\n".utf8))
                }
                let began = Date()
                autoreleasepool { try? body(text) }
                XCTAssertLessThan(Date().timeIntervalSince(began), 5, "\(name) \(index) round \(round) took too long:\n\(text)")
            }
        }
    }

    /// Everything the app does with a song once it has one.
    private func useEverywhere(_ tracks: [Track], database: LibraryDatabase) async throws {
        try await database.upsertTracks(tracks)
        let saved = try await database.fetchTracks(ids: tracks.map(\.id))
        XCTAssertEqual(saved.count, Set(tracks.map(\.id)).count)
        for track in saved {
            XCTAssertTrue(track.durationSeconds.isFinite && track.durationSeconds >= 0)
            XCTAssertTrue((0...100).contains(track.rating) && track.playCount >= 0)
            _ = track.displayTitle + track.artistDisplay
        }
        for format in [PlaylistFileFormat.m3u8, .pls, .xspf, .cue] {
            try PlaylistFileIO.exportPlaylist(
                name: "Out", tracks: saved, to: directory.appendingPathComponent("out.\(format.rawValue)"), format: format
            )
        }
    }

    func testDamagedLyricsNeverCrash() {
        run("lyrics", samples: [
            "[ti:Song]\n[offset:250]\n[00:12.50]First line\n[01:02.345][02:10.1]Twice\n[03:04]No fraction\n",
            "[00:01.00]<00:01.10>Word <00:01.50>by <00:02.00>word\n[99:59.99]End"
        ]) { text in
            let parsed = LyricsManager.parseLRC(text)
            _ = LyricsManager.formatLRC(parsed.lines, metadata: parsed.metadata)
            _ = LyricsManager.shiftLRC(text, offsetSeconds: -3.5)
            var lines = LRCBuilderEngine.parseLines(from: text)
            LRCBuilderEngine.shiftAll(lines: &lines, by: 1.25)
            _ = LRCBuilderEngine.activeLineIndex(in: lines, atSeconds: 60)
            _ = lines.map { LRCBuilderEngine.formatTimestamp($0.timestampSeconds ?? 0) }
        }
    }

    func testDamagedPlaylistsAndCueSheetsNeverCrash() throws {
        let audio = directory.appendingPathComponent("Album.flac")
        try Data("not audio".utf8).write(to: audio)
        run("cue", samples: ["""
        REM GENRE Jazz
        REM DATE 1959
        REM REPLAYGAIN_ALBUM_GAIN -6.20 dB
        PERFORMER "Miles Davis"
        TITLE "Kind of Blue"
        FILE "Album.flac" WAVE
          TRACK 01 AUDIO
            TITLE "So What"
            REM REPLAYGAIN_TRACK_GAIN -5.10 dB
            INDEX 00 00:00:00
            INDEX 01 00:02:33
          TRACK 02 AUDIO
            TITLE "Freddie Freeloader"
            INDEX 01 09:22:10
        """]) { text in
            let sheet = try CueSheetEngine.parse(text: text, sheetPath: self.directory.appendingPathComponent("a.cue").path)
            _ = CueSheetEngine.serialize(sheet)
            _ = CueSheetEngine.validateTimestamps(sheet, audioDurationsByFile: ["Album.flac": 1_200])
            _ = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audio)
        }
        let playlists: [(String, String)] = [
            ("m3u8", "#EXTM3U\n#PLAYLIST:Jazz\n#EXTINF:562,Miles Davis - So What\n/Music/01.flac\n#EXTINF:-1,Stream\nhttp://example.com/a\n"),
            ("pls", "[playlist]\nFile1=/Music/01.flac\nTitle1=So What\nLength1=562\nFile2=02.flac\nLength2=-1\nNumberOfEntries=2\nVersion=2\n"),
            ("xspf", "<?xml version=\"1.0\"?><playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\"><title>Jazz</title><trackList><track><location>file:///Music/01.flac</location><title>So What</title><duration>562000</duration></track></trackList></playlist>")
        ]
        for (type, sample) in playlists {
            run(type, samples: [sample]) { text in
                let url = self.directory.appendingPathComponent("in.\(type)")
                try Data(text.utf8).write(to: url)
                _ = try PlaylistFileIO.importPlaylist(from: url)
                _ = StreamingPlaylistMatcher.parse(contents: text, fileExtension: type)
            }
        }
        run("csv", samples: [
            "Track Name,Artist Name(s),Album Name,Duration (ms),Popularity,Added At\nSo What,\"Miles Davis, Cannonball\",Kind of Blue,562000,70,2023-01-02T03:04:05Z\n",
            "Title,Artist,Time\nSo What,Miles Davis,9:22\nBlue in Green,Bill Evans,1:05:37\n"
        ]) { text in
            _ = StreamingPlaylistMatcher.parse(contents: text, fileExtension: "csv")
            _ = StreamingPlaylistMatcher.parse(contents: text, fileExtension: "txt")
            _ = ListeningJournalService.importCSV(text)
        }
    }

    func testDamagedLibrariesFromOtherAppsNeverCrashOrCorruptTheLibrary() async throws {
        let iTunes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Tracks</key><dict><key>101</key><dict>
        <key>Track ID</key><integer>101</integer><key>Name</key><string>Airbag</string><key>Artist</key><string>Radiohead</string>
        <key>Size</key><integer>34567890</integer><key>Total Time</key><integer>284000</integer><key>Track Number</key><integer>1</integer>
        <key>Year</key><integer>1997</integer><key>Sample Rate</key><integer>96000</integer><key>Bit Rate</key><integer>900</integer>
        <key>Rating</key><integer>100</integer><key>Play Count</key><integer>27</integer><key>Skip Count</key><integer>2</integer>
        <key>BPM</key><integer>120</integer><key>ReplayGain Track Gain</key><string>-8.42 dB</string>
        <key>Location</key><string>file://localhost/Music/01.flac</string></dict></dict>
        <key>Playlists</key><array><dict><key>Name</key><string>Mix</string><key>Playlist ID</key><integer>7</integer>
        <key>Playlist Items</key><array><dict><key>Track ID</key><integer>101</integer></dict></array></dict></array></dict></plist>
        """
        let musicBee = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MusicBeeLibrary><Tracks><Track><FilePath>D:\\Music\\01.flac</FilePath><Title>So What</Title><Artist>Miles Davis</Artist>
        <Year>1959</Year><Rating>90</Rating><PlayCount>44</PlayCount><SkipCount>3</SkipCount><TrackNumber>1</TrackNumber>
        <Bitrate>900</Bitrate><Duration>562</Duration><BPM>136</BPM><DateAdded>2021-07-01T12:00:00Z</DateAdded>
        <ReplayGainTrackGain>-4.10 dB</ReplayGainTrackGain></Track></Tracks></MusicBeeLibrary>
        """
        let foobar = """
        <?xml version="1.0" encoding="UTF-8"?>
        <PlaybackStatistics><Entry ID="a1b2" Count="33" Added="133244736000000000" LastPlayed="133644736000000000" Rating="5">
        <Item Path="file://C:\\Music\\01.flac" Subsong="0" /></Entry></PlaybackStatistics>
        """
        var imported: [[Track]] = []
        run("iTunes", samples: [iTunes]) { imported.append(try ITunesLibraryImporter.importLibrary(data: Data($0.utf8)).tracks) }
        run("MusicBee", samples: [musicBee, iTunes]) { imported.append(try MusicBeeImporter.importLibrary(data: Data($0.utf8)).tracks) }
        run("foobar", samples: [foobar]) { text in
            let statistics = try Foobar2000Importer.importPlaybackStatistics(data: Data(text.utf8))
            _ = statistics.compactMap(\.starRating)
        }
        XCTAssertGreaterThan(imported.filter { !$0.isEmpty }.count, 50, "many damaged libraries still import")

        let database = try LibraryDatabase(inMemory: true)
        for tracks in imported where !tracks.isEmpty {
            try await useEverywhere(tracks, database: database)
        }
        let stats = try await database.fetchLibraryStats()
        XCTAssertTrue(stats.totalDurationSeconds.isFinite)
    }

    func testOddSearchesAndSmartPlaylistRulesNeverCrash() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let track = Track(
            filePath: "/Music/01.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, durationSeconds: 562,
            title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", year: 1959, bpm: 136, rating: 90, playCount: 4
        )
        try await database.upsertTracks([track])

        var searches: [String] = []
        run("search", samples: [
            "artist:\"Miles Davis\" year:1950..1960 -live", "rating:>=4 bpm:120-140 OR plays:>10", "added:<30d duration:>5:00 bitrate:320",
            "samplerate:96 (title:so OR title:what) dr:>10", "year:1959 track:1 disc:1 lastplayed:7d"
        ]) { text in
            _ = SearchQueryParser.parse(text)
            _ = try? SearchQueryParser.parseStrict(text)
            searches.append(text)
        }
        for search in searches {
            _ = try? await database.searchTracks(query: search, limit: 5)
        }

        for field in SmartRuleField.allCases {
            for op in SmartRuleOperator.allCases {
                for (index, value) in Self.oddNumbers.enumerated() {
                    let rule = SmartRulePredicate(
                        field: field, fieldKey: "key", op: op, value: value,
                        secondaryValue: Self.oddNumbers[(index + 7) % Self.oddNumbers.count]
                    )
                    let playlist = SmartPlaylist(name: "Odd", rootGroup: SmartRuleGroup(children: [.predicate(rule)]))
                    _ = SmartPlaylistEvaluator().evaluate(playlist, tracks: [track])
                }
            }
        }
        // The number field in the playlist editor accepts any number of digits.
        for unit in SmartLimitUnit.allCases {
            for amount in [Int.max, Int.min, 0, -1, Int(Int32.max) + 1] {
                for wholeAlbums in [false, true] {
                    let playlist = SmartPlaylist(
                        name: "Odd", limit: SmartPlaylistLimit(amount: amount, unit: unit), wholeAlbumsMode: wholeAlbums
                    )
                    let result = SmartPlaylistEvaluator().evaluate(playlist, tracks: [track])
                    if amount > 1 { XCTAssertEqual(result.count, 1, "\(amount) \(unit)") }
                }
            }
        }
    }

    /// Rules of Apple Music smart playlists are stored as numbers in a binary list.
    func testDamagedAppleSmartPlaylistRulesNeverCrash() {
        var good = joined([UInt8]("SLst".utf8), [0, 1, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0], [UInt8](repeating: 0, count: 120))
        // One "in the last 14 days" rule on the date added.
        good += joined([0, 0, 0, 0x10, 0, 0, 2, 0], [UInt8](repeating: 0, count: 44), [0, 0, 0, 68])
        func number(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) } }
        good += joined(number(0x2dae_2dae_2dae_2dae), number(UInt64(bitPattern: -14)), number(86_400))
        good += joined(number(0x2dae_2dae_2dae_2dae), number(0), number(1), [UInt8](repeating: 0, count: 20))
        // Live update, rules, limit on, 25 items, most recently added.
        let info = joined([1, 1, 1, 3, 0, 0, 0, 0x15, 0, 0, 0, 25], [UInt8](repeating: 0, count: 100))

        // The undamaged sample has to be understood, or the damaged ones below would test nothing.
        let intact = ITunesLibraryImporter.decodeSmartPlaylist(
            name: "Rules", criteriaData: Data(good), infoData: Data(info)
        ).playlist
        guard case .predicate(let rule)? = intact.rootGroup.children.first else { return XCTFail("\(intact.rootGroup)") }
        XCTAssertEqual(intact.rootGroup.children.count, 1)
        XCTAssertEqual(rule.op, .inLastDays)
        XCTAssertEqual(rule.value, "14")
        XCTAssertEqual(intact.limit, SmartPlaylistLimit(amount: 25, unit: .tracks))

        let extremes: [UInt64] = [.max, 0, 1 << 63, UInt64(Int64.max), 1]
        for round in 0..<3_000 {
            var random = Random(state: UInt64(round))
            var criteria = good
            var limits = info
            for _ in 0...random.below(3) {
                if random.below(3) == 0 {
                    criteria.replaceSubrange((good.count - 68)..<(good.count - 60), with: number(random.pick(extremes)))
                }
                let position = good.count - 68 + random.below(6) * 8
                criteria.replaceSubrange(position..<(position + 8), with: number(random.pick(extremes)))
                if random.below(3) == 0 { criteria[random.below(good.count)] = UInt8(random.below(256)) }
                if random.below(3) == 0 { limits.replaceSubrange(8..<12, with: [255, 255, 255, 255]) }
                limits[2] = UInt8(random.below(3))
                limits[3] = UInt8(random.below(7))
            }
            if random.below(5) == 0 { criteria.removeLast(1 + random.below(criteria.count - 1)) }
            let decoded = ITunesLibraryImporter.decodeSmartPlaylist(
                name: "Rules", criteriaData: Data(criteria), infoData: Data(limits)
            )
            _ = SmartPlaylistEvaluator().evaluate(decoded.playlist, tracks: [Track(filePath: "/a.flac", title: "A")])
        }
    }

    func testDamagedEqualizerRadioAndRipFilesNeverCrash() {
        run("equalizer", samples: [
            "Preamp: -6.4 dB\nFilter 1: ON PK Fc 105 Hz Gain 5.5 dB Q 0.70\nFilter 2: ON LSC Fc 105 Hz Gain -2.0 dB Q 0.71\nFilter 3: OFF HSC Fc 10000 Hz Gain 1 dB\nGraphicEQ: 20 -1.5; 40 2; 20000 0\n"
        ]) { text in
            let profile = EqualizerAPOCodec.parse(text)
            for band in profile.bands {
                XCTAssertTrue(band.frequencyHz.isFinite && band.gainDb.isFinite && band.q.isFinite, text)
            }
            XCTAssertTrue(profile.preampDb.isFinite, text)
            _ = EqualizerAPOCodec.export(name: "Out", preampDb: profile.preampDb, bands: profile.bands)
        }
        run("radio", samples: ["[playlist]\nFile1=http://example.com/live\nTitle1=Live\nLength1=-1\nNumberOfEntries=1\n", "#EXTM3U\n#EXTINF:-1,Radio\nhttp://example.com/a.mp3\n"]) {
            _ = InternetRadioParser.parseStationPlaylist($0)
            _ = InternetRadioParser.parseICYStreamTitle($0)
        }
        run("rip log", samples: ["""
        Exact Audio Copy V1.6 from 23. October 2020
        EAC extraction logfile from 1. January 2024, 12:00
        TOC of the extracted CD
             Track |   Start  |  Length  | Start sector | End sector
                1  |  0:00.00 |  4:44.25 |         0    |    21324
        Track  1
             Peak level 98.5 %
             Track quality 100.0 %
             Copy CRC 1A2B3C4D
             Accurately ripped (confidence 12)  [ABCD1234]  (AR v2)
        """]) { _ = RipVerificationService().parseRipLog(content: $0) }
        run("disc table", samples: ["Track 1: 00:02:00 (0)\nTrack 2: 04:46:25 (21325)\nLead-out: 52:10:40 (234640)\n"]) {
            _ = CDRipperService.parseDrutilTOC($0)
        }
        run("small values", samples: ["1959-08-17", "8A", "A1", "9:22", "1:02:03", "120", "4.5"]) { text in
            _ = HarmonicKey.parse(text)
            _ = DiscogsClient.parseTrackPosition(text, fallbackTrack: 1)
            _ = DiscogsClient.parseDuration(text)
            _ = HTTPUtilities.parseYear(from: text)
            _ = HTTPUtilities.parseRetryAfter(text)
            _ = MusicBeeImporter.parseMusicBeeRating(text)
            _ = CueSheetEngine.parseCueTimestamp(text)
            _ = CueSheetEngine.formatCueTimestamp(Double(text) ?? 0)
        }
    }

    func testDamagedIPodDatabaseNeverCrashes() throws {
        let tracks = (1...3).map { index in
            ITunesDBTrack(
                uniqueID: UInt32(index), dbID: UInt64(index), title: "Song \(index)", ipodLocation: ":iPod_Control:Music:F00:S\(index).mp3",
                album: "Album", artist: "Artist"
            )
        }
        let good = [UInt8](ITunesDBCodec.serialize(ITunesDatabase(
            tracks: tracks, playlists: [ITunesDBPlaylist(playlistID: 1, name: "iPod", isMaster: true, trackIDs: [1, 2, 3])]
        )))
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_HOSTILE_ROUNDS"].flatMap(Int.init) ?? 400
        let start = environment["SONOKEEP_HOSTILE_START"].flatMap(Int.init) ?? 0
        let extremes: [[UInt8]] = [[255, 255, 255, 255], [255, 255, 255, 127], [0, 0, 0, 128], [0, 0, 0, 0], [1, 0, 0, 0], [0, 0, 1, 0]]
        for round in start..<(start + rounds) {
            if environment["SONOKEEP_HOSTILE_LOG"] != nil { FileHandle.standardError.write(Data("hostile: iPod round \(round)\n".utf8)) }
            var random = Random(state: UInt64(round))
            var bytes = good
            for _ in 0...random.below(3) {
                let position = random.below(bytes.count / 4 - 1) * 4
                switch random.below(4) {
                case 0: bytes[position] ^= UInt8(1 << random.below(8))
                case 1: bytes.removeSubrange((position + 8)...)
                default: bytes.replaceSubrange(position..<(position + 4), with: random.pick(extremes))
                }
                if bytes.count < 32 { break }
            }
            let began = Date()
            _ = ITunesDBCodec.auditBinaryIntegrity(Data(bytes))
            if let parsed = try? ITunesDBCodec.parse(Data(bytes)) { _ = ITunesDBCodec.serialize(parsed) }
            XCTAssertLessThan(Date().timeIntervalSince(began), 5, "round \(round)")
        }
    }
}
