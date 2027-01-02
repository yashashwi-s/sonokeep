import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class Foobar2000ImporterTests: XCTestCase {

    private let publicMusic = [(from: "C:\\Users\\Public\\Music", to: "/Users/alex/Music")]

    private func write(_ data: Data, _ name: String) throws -> URL {
        let folder = try TestAudioFixtures.makeTempDirectory(prefix: "Foobar")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testPlaylistSavedByFoobar2000() throws {
        let url = try write(FoobarSamplePlaylists.threeSongs, "Samples.fpl")
        let result = try Foobar2000Importer.importPlaylist(from: url, pathRemappings: publicMusic)
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(result.manualPlaylists.map(\.name), ["Samples"])
        XCTAssertEqual(result.manualPlaylists[0].trackIDs, result.tracks.map(\.id))
        XCTAssertEqual(result.tracks.map(\.filePath), [
            "/Users/alex/Music/Sample Music/Kalimba.mp3",
            "/Users/alex/Music/Sample Music/Maid with the Flaxen Hair.mp3",
            "/Users/alex/Music/Sample Music/Sleep Away.mp3"
        ])
        XCTAssertEqual(result.tracks.map(\.title), ["Kalimba", "Maid with the Flaxen Hair", "Sleep Away"])
        let song = result.tracks[1]
        XCTAssertEqual(song.artists, ["Richard Stoltzman", "Slovak Radio Symphony Orchestra"])
        XCTAssertEqual(song.albumArtists, ["Richard Stoltzman"])
        XCTAssertEqual(song.album, "Fine Music, Vol. 1")
        XCTAssertEqual(song.composers, ["Claude Debussy"])
        XCTAssertEqual(song.genres, ["Classical"])
        XCTAssertEqual(song.year, 2008)
        XCTAssertEqual(song.trackNumber, 2)
        XCTAssertEqual(song.fileSize, 4_113_874)
        XCTAssertEqual(song.durationSeconds, 169.65, accuracy: 0.01)
        XCTAssertEqual(song.bitrateKbps, 192)
        XCTAssertEqual(song.codecName, "MP3")
        XCTAssertNil(song.replayGainTrackDb)
        XCTAssertNil(song.replayGainAlbumPeak)
    }

    func testStationsAreLeftOutAndSaidSo() throws {
        let radio = try Foobar2000Importer.parseFPL(data: FoobarSamplePlaylists.radio)
        XCTAssertEqual(radio.entries, [])
        XCTAssertEqual(radio.warnings.count, 1)
        XCTAssertTrue(radio.warnings[0].contains("8"), radio.warnings[0])

        let mixed = try Foobar2000Importer.parseFPL(data: FoobarSamplePlaylists.neverPlayed, baseDirectory: URL(fileURLWithPath: "/Lists"))
        XCTAssertEqual(mixed.entries.map(\.filePath), ["/Lists/src/vntools.other/HCA_decoder/hca_quality_samples/sample.wav"])
        XCTAssertEqual(mixed.entries[0].technicalInfo["samplerate"], "48000")
        XCTAssertEqual(mixed.entries[0].metadata, [:])
        XCTAssertEqual(mixed.warnings.count, 1)
    }

    func testDamagedPlaylistsNeverCrash() throws {
        XCTAssertThrowsError(try Foobar2000Importer.parseFPL(data: Data("NOT_AN_FPL_FILE_PAYLOAD_1234567890".utf8)))
        XCTAssertThrowsError(try Foobar2000Importer.parseFPL(data: Data()))
        let whole = FoobarSamplePlaylists.threeSongs
        for length in stride(from: 16, to: whole.count, by: 7) {
            guard let part = try? Foobar2000Importer.parseFPL(data: whole.prefix(length)) else { continue }
            XCTAssertLessThan(part.entries.count, 3)
            XCTAssertEqual(part.warnings.count, 1)
        }
        // Every place a number can be, with the largest number in it
        for place in stride(from: 16, to: whole.count - 4, by: 4) {
            var broken = whole
            broken.replaceSubrange(place..<place + 4, with: [0xFF, 0xFF, 0xFF, 0xFF])
            _ = try? Foobar2000Importer.parseFPL(data: broken)
        }
    }

    /// A playlist with paths only, as foobar2000 writes it for entries it never opened.
    private func pathsOnly(_ entries: [(path: String, subsong: UInt32)]) -> Data {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        var texts = Data(), records = Data()
        for entry in entries {
            records += number(0) + number(texts.count) + number(Int(entry.subsong))
            texts += Data(entry.path.utf8) + [0]
        }
        return Foobar2000Importer.fplMagic + number(texts.count) + texts + number(entries.count) + records
    }

    func testSongsOfTheLibraryAndOfCueSheetsAreFound() throws {
        func cueSong(_ number: Int) -> Track {
            var track = Track(filePath: "/Users/alex/Music/Live/Live.flac", title: "Part \(number)")
            track.cueSheetPath = "/Users/alex/Music/Live/Live.cue"
            track.cueTrackNumber = number
            return track
        }
        let library = [cueSong(1), cueSong(2), Track(filePath: "/Users/alex/Music/100%25.mp3", title: "Percent")]
        let folder = "file://C:\\Users\\Public\\Music"
        let url = try write(pathsOnly([
            ("\(folder)\\Live\\Live.cue", 2), ("\(folder)\\100%25.mp3", 0), ("\(folder)\\Live\\Live.flac", 1), ("\(folder)\\New.mp3", 0),
            ("\(folder)\\New.mp3", 0), ("\(folder)\\Other\\Other.cue", 1), ("\(folder)\\Live\\Live.cue", 3), ("unpack://zip|9|file://C:\\a.zip|a.mp3", 0)
        ]), "Mix.fpl")
        let result = try Foobar2000Importer.importPlaylist(from: url, pathRemappings: publicMusic, library: library)
        let new = try XCTUnwrap(result.tracks.first)
        XCTAssertEqual(result.tracks.map(\.filePath), ["/Users/alex/Music/New.mp3"])
        XCTAssertEqual(result.manualPlaylists[0].trackIDs, [library[1].id, library[2].id, library[0].id, new.id, new.id])
        XCTAssertEqual(result.warnings.count, 2)

        // Play counts name the songs of a CUE sheet the same way. A count for the whole file belongs to none of its songs.
        func plays(_ path: String, _ subsong: Int) -> FoobarPlaybackStatistic {
            FoobarPlaybackStatistic(filePath: "/Users/alex/Music/Live/\(path)", subsong: subsong, playCount: 7)
        }
        let counted = Foobar2000Importer.applyPlaybackStatistics([plays("Live.cue", 2), plays("Live.flac", 0), plays("Live.cue", 9)], to: library)
        XCTAssertEqual(counted.updatedTracks.map(\.playCount), [0, 7, 0])
        XCTAssertEqual(counted.unmatchedPaths.count, 2)
    }

    func testFooPlaycountXMLParsingAndStatsMerge() throws {
        let addedDate = Date(timeIntervalSince1970: 1_680_000_000)       // 2023-03-28
        let firstPlayedDate = Date(timeIntervalSince1970: 1_680_100_000)
        let lastPlayedDate = Date(timeIntervalSince1970: 1_720_000_000)  // 2024-07-03

        // Windows counts tenths of a microsecond from the year 1601
        func windowsTime(_ date: Date) -> UInt64 { (UInt64(date.timeIntervalSince1970) + 11_644_473_600) * 10_000_000 }
        let addedFT = windowsTime(addedDate), firstFT = windowsTime(firstPlayedDate), lastFT = windowsTime(lastPlayedDate)

        // Tests BOTH official attribute-based FILETIME format AND child-element ISO format in one file!
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <PlaybackStatistics>
          <Entry ID="a1b2c3d4e5f60718" Count="33" Added="\(addedFT)" FirstPlayed="\(firstFT)" LastPlayed="\(lastFT)" Rating="5">
            <Item Path="file://C:\\Music\\Autechre\\Amber\\01 Foil.flac" Subsong="0" />
          </Entry>
          <Entry ID="9988776655443322">
            <Item>
              <Path>C:\\Music\\Autechre\\Amber\\02 Montreal.flac</Path>
              <Subsong>0</Subsong>
              <Added>2023-05-10 14:22:10</Added>
              <FirstPlayed>2023-05-10 15:00:05</FirstPlayed>
              <LastPlayed>2025-01-15 22:15:40</LastPlayed>
              <Rating>4</Rating>
              <Count>12</Count>
            </Item>
          </Entry>
        </PlaybackStatistics>
        """

        let stats = try Foobar2000Importer.importPlaybackStatistics(
            data: Data(xml.utf8),
            pathRemappings: [("C:\\Music", "/Users/alex/Music")]
        )
        XCTAssertEqual(stats.count, 2)

        XCTAssertEqual(stats[0].filePath, "/Users/alex/Music/Autechre/Amber/01 Foil.flac")
        XCTAssertEqual(stats[0].rating, 100)
        XCTAssertEqual(stats[0].starRating ?? 0, 5.0, accuracy: 0.001)
        XCTAssertEqual(stats[0].playCount, 33)
        XCTAssertEqual(stats[0].added?.timeIntervalSince1970 ?? 0, addedDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(stats[0].firstPlayed?.timeIntervalSince1970 ?? 0, firstPlayedDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(stats[0].lastPlayed?.timeIntervalSince1970 ?? 0, lastPlayedDate.timeIntervalSince1970, accuracy: 1.0)

        let impossible = try Foobar2000Importer.importPlaybackStatistics(
            data: Data(xml.replacingOccurrences(of: "Count=\"33\"", with: "Count=\"2967994880\"").utf8), pathRemappings: []
        )
        XCTAssertEqual(impossible.map(\.playCount), [nil, 12])

        XCTAssertEqual(stats[1].filePath, "/Users/alex/Music/Autechre/Amber/02 Montreal.flac")
        XCTAssertEqual(stats[1].rating, 80)
        XCTAssertEqual(stats[1].playCount, 12)
        XCTAssertNotNil(stats[1].firstPlayed)
        XCTAssertNotNil(stats[1].lastPlayed)

        // Apply to existing SonoKeep tracks
        let existingTracks = [
            Track(
                filePath: "/Users/alex/Music/Autechre/Amber/01 Foil.flac",
                dateAdded: Date(timeIntervalSince1970: 1_730_000_000),
                title: "Foil",
                rating: 60,
                playCount: 5
            ),
            Track(
                filePath: "/Users/alex/Music/Autechre/Amber/02 Montreal.flac",
                title: "Montreal",
                rating: 0,
                playCount: 20 // higher than foobar's 12 -> takeMaximum keeps 20!
            )
        ]

        let merged = Foobar2000Importer.applyPlaybackStatistics(stats, to: existingTracks, strategy: .takeMaximum)
        XCTAssertEqual(merged.matchedTrackIDs.count, 2)
        XCTAssertTrue(merged.unmatchedPaths.isEmpty)
        XCTAssertEqual(merged.updatedCount, 2)

        XCTAssertEqual(merged.updatedTracks[0].rating, 100)
        XCTAssertEqual(merged.updatedTracks[0].playCount, 33)
        XCTAssertEqual(merged.updatedTracks[0].dateAdded.timeIntervalSince1970, addedDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertNotNil(merged.updatedTracks[0].customFields["FOOBAR_FIRST_PLAYED"])

        XCTAssertEqual(merged.updatedTracks[1].rating, 80)
        XCTAssertEqual(merged.updatedTracks[1].playCount, 20) // preserved higher local count
    }

    func testStatisticsRatingsUseTheScaleOfTheFile() throws {
        let expected = ["0": 0, "1": 20, "3": 60, "5": 100, "51": 20, "102": 40, "153": 60, "204": 80, "234": 100, "255": 100]
        for (written, rating) in expected {
            let xml = "<PlaybackStatistics><Entry ID=\"1\" Rating=\"\(written)\"><Item Path=\"C:\\Music\\a.mp3\"/></Entry></PlaybackStatistics>"
            XCTAssertEqual(try Foobar2000Importer.importPlaybackStatistics(data: Data(xml.utf8)).map(\.rating), [rating], written)
        }
    }

    func testFoobarCombinedPlaylistM3U8AndXSPFWithPlaybackStats() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "FoobarCombined")
        defer { try? FileManager.default.removeItem(at: dir) }

        let m3u8 = """
        #EXTM3U
        #EXTINF:240,Aphex Twin - Xtal
        C:\\Music\\Aphex Twin\\Selected Ambient Works\\01 Xtal.flac
        """
        let m3u8URL = dir.appendingPathComponent("Ambient.m3u8")
        try m3u8.write(to: m3u8URL, atomically: true, encoding: .utf8)

        let statsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <PlaybackStatistics>
          <Entry ID="1234" Count="51" Rating="5" LastPlayed="2025-09-01 10:00:00">
            <Item Path="file://C:\\Music\\Aphex Twin\\Selected Ambient Works\\01 Xtal.flac" Subsong="0" />
          </Entry>
        </PlaybackStatistics>
        """
        let statsURL = dir.appendingPathComponent("playback_statistics.xml")
        try statsXML.write(to: statsURL, atomically: true, encoding: .utf8)

        let folders = [(from: "C:\\Music", to: "/Users/alex/Music")]
        var combined = try Foobar2000Importer.importPlaylist(from: m3u8URL, pathRemappings: folders)
        let statistics = try Foobar2000Importer.importPlaybackStatistics(from: statsURL, pathRemappings: folders)
        combined.tracks = Foobar2000Importer.applyPlaybackStatistics(statistics, to: combined.tracks).updatedTracks

        XCTAssertEqual(combined.tracks.count, 1)
        XCTAssertEqual(combined.manualPlaylists.count, 1)
        XCTAssertEqual(combined.tracks[0].filePath, "/Users/alex/Music/Aphex Twin/Selected Ambient Works/01 Xtal.flac")
        XCTAssertEqual(combined.tracks[0].rating, 100)
        XCTAssertEqual(combined.tracks[0].playCount, 51)
    }

    func testOscillatingFPLTagRangesDoNotMultiplyValues() throws {
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        let texts = Data("a.mp3\0k\0val\0".utf8)
        let tagCount = 2000
        let valCount = 2000
        var numbers: [Int] = [tagCount, 0, 0]
        for i in 0..<tagCount {
            numbers.append(i.isMultiple(of: 2) ? 0 : valCount)
            numbers.append(6) // "k"
        }
        numbers.append(valCount)
        for _ in 0..<valCount {
            numbers.append(8) // "val"
        }

        var entry = Data()
        entry += u32(1) // flags: has metadata
        entry += u32(0) // path "a.mp3"
        entry += u32(0) // subsong
        entry += Data(repeating: 0, count: 40) // size, mtime, duration, 4x replaygain floats
        entry += u32(numbers.count)
        for n in numbers { entry += u32(n) }

        // One step at a time: the compiler takes very long for one long sum.
        var fpl = Data(Foobar2000Importer.fplMagic)
        fpl += u32(texts.count)
        fpl += texts
        fpl += u32(1)
        fpl += entry
        let playlist = try Foobar2000Importer.parseFPL(data: fpl)
        XCTAssertEqual(playlist.entries.count, 1)
        let values = playlist.entries[0].metadata["k"] ?? []
        XCTAssertLessThanOrEqual(values.count, valCount)
    }
}
