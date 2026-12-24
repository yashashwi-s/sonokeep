import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Playlists and CUE sheets with strange names, and with damage at random places.
///
/// `SONOKEEP_PLAYLIST_ROUNDS` runs more rounds.
final class RandomPlaylistTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try TestAudioFixtures.makeTempDirectory(prefix: "RandomPlaylists")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var rounds: Range<Int> {
        0..<(ProcessInfo.processInfo.environment["SONOKEEP_PLAYLIST_ROUNDS"].flatMap(Int.init) ?? 60)
    }

    private static let names = [
        "plain", "#1 Hits", "50% off", "100%25", "%41bc", "a\\b", "12\" Mix", "it's", " leading space", "a;b", "File1=x", "[brackets]",
        "日本語", "e\u{301}te\u{301}", "🎧", "<b>&amp;", "a - b", "c:d", "?query#part", "~", "C:\\Music", "http", "INDEX 01 00:00:00", "..."
    ]

    func testEveryPlaylistFormatFindsItsSongsAgain() throws {
        var problems: Set<String> = []
        for round in rounds {
            var random = RandomTagTests.Random(round)
            let base = folder.appendingPathComponent("\(round)")
            var tracks: [Track] = []
            for number in 0..<(1 + random.below(5)) {
                var url = base
                for _ in 0..<random.below(3) { url.appendPathComponent(Self.names[random.below(Self.names.count)]) }
                url.appendPathComponent("\(Self.names[random.below(Self.names.count)])\(number).flac")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
                tracks.append(Track(filePath: url.path, format: .flac, durationSeconds: Double(random.below(500)),
                                    title: random.text(round), artists: random.chance(80) ? [random.text(round)] : [], album: random.text(round)))
            }
            var list = base
            if random.chance(50) { list.appendPathComponent(Self.names[random.below(Self.names.count)]) }
            for format in PlaylistFileFormat.allCases {
                for isRelative in [true, false] {
                    let file = list.appendingPathComponent("list.\(format.fileExtension)")
                    let name = random.text(round)
                    try PlaylistFileIO.exportPlaylist(name: name, tracks: tracks, to: file, format: format, useRelativePaths: isRelative)
                    do {
                        let read = try PlaylistFileIO.importPlaylist(from: file)
                        let paths = read.entries.map(\.filePath)
                        if paths != tracks.map({ URL(fileURLWithPath: $0.filePath).standardizedFileURL.path }) {
                            problems.insert("\(format) round \(round): \(tracks.map(\.filePath)) came back as \(paths)")
                        }
                        if PlaylistFileIO.matchTracks(read.entries, in: tracks.shuffled(using: &random)) != tracks.map(\.id) {
                            problems.insert("\(format) round \(round): other songs")
                        }
                    } catch {
                        problems.insert("\(format) round \(round): \(error)")
                    }
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.sorted().prefix(12).joined(separator: "\n"))
    }

    // MARK: - CUE sheets

    func testDamagedCueSheetsGiveEverySongOneIdentityAndAPlaceInTheFile() throws {
        let audio = folder.appendingPathComponent("album.wav")
        try TestAudioFixtures.writeSineWAV(to: audio, sampleRate: 8_000, channels: 1, durationSeconds: 60)
        var problems: Set<String> = []
        for round in 0..<(rounds.upperBound * 10) {
            var random = RandomTagTests.Random(round + 5_000)
            var lines = ["PERFORMER \"Somebody\"", "TITLE \"Album\"", "FILE \"album.wav\" WAVE"]
            for number in 1...8 {
                lines += ["  TRACK 0\(number) AUDIO", "    TITLE \"Song \(number)\"", "    INDEX 00 00:0\(number):10", "    INDEX 01 00:0\(number):50"]
            }
            for _ in 0..<random.below(5) {
                let at = random.below(lines.count)
                switch random.below(7) {
                case 0: lines.remove(at: at)
                case 1: lines.insert(lines[at], at: at)
                case 2: lines.swapAt(at, random.below(lines.count))
                case 3: lines[at] = String(lines[at].prefix(random.below(lines[at].count + 1)))
                case 4: lines[at] += "\u{0}\u{FFFD}\""
                case 5: lines[at] = lines[at].replacingOccurrences(of: "0", with: ["9", "-1", "x", "inf", "99999999999999999999"][random.below(5)])
                default: lines.insert(random.text(round), at: at)
                }
            }
            guard let sheet = try? CueSheetEngine.parse(text: lines.joined(separator: "\n"), sheetPath: folder.appendingPathComponent("a.cue").path)
            else { continue }
            _ = CueSheetEngine.serialize(sheet)
            guard let songs = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audio) else { continue }
            if Set(songs.map(\.id)).count != songs.count { problems.insert("round \(round): two songs with one identity\n" + lines.joined(separator: "\n")) }
            for song in songs {
                guard let start = song.cueStartSeconds, let end = song.cueEndSeconds, start >= 0, end > start, end <= 60.01 else {
                    problems.insert("round \(round): \(song.title) from \(song.cueStartSeconds ?? -1) to \(song.cueEndSeconds ?? -1)")
                    continue
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.sorted().prefix(4).joined(separator: "\n"))
    }

    /// A start time that cannot be read is no reason to play the beginning of the album instead.
    func testASongWithoutAStartTimeIsLeftOut() throws {
        let sheet = try CueSheetEngine.parse(text: """
        FILE "album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:x0:00
          TRACK 03 AUDIO
            TITLE "Three"
            INDEX 00 00:30:00
          TRACK 04 AUDIO
            TITLE "Four"
            INDEX 01 00:40:00
        """)
        XCTAssertEqual(sheet.tracks.map(\.title), ["One", "Three", "Four"])
        XCTAssertEqual(sheet.tracks.map(\.index01Seconds), [0, 30, 40])
        XCTAssertEqual(sheet.tracks[0].durationSeconds, 30)
    }

    /// Sheets for one file per song often have no times at all.
    func testSongsWithTheirOwnFilesNeedNoStartTime() throws {
        let sheet = try CueSheetEngine.parse(text: "FILE \"1.wav\" WAVE\nTRACK 01 AUDIO\nFILE \"2.wav\" WAVE\nTRACK 02 AUDIO\n")
        XCTAssertEqual(sheet.tracks.map(\.index01Seconds), [0, 0])
    }
}
