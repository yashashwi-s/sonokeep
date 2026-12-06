import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class Foobar2000ImporterTests: XCTestCase {

    func testNativeBinaryFPLRoundTripAndPathRemapping() throws {
        let modDate = Date(timeIntervalSince1970: 1_710_000_000) // 2024-03-09
        let entry1 = FPLTrackEntry(
            filePath: "file://C:\\Music\\Autechre\\Amber\\01 Foil.flac",
            originalPath: "file://C:\\Music\\Autechre\\Amber\\01 Foil.flac",
            subsong: 0,
            fileSize: 42_000_000,
            fileModifiedDate: modDate,
            durationSeconds: 364.25,
            replayGainAlbumDb: -6.25,
            replayGainTrackDb: -6.80,
            replayGainAlbumPeak: 0.992,
            replayGainTrackPeak: 0.975,
            metadata: [
                "title": ["Foil"],
                "artist": ["Autechre"],
                "album": ["Amber"],
                "genre": ["IDM", "Electronic"],
                "date": ["1994"],
                "tracknumber": ["1/11"],
                "rating": ["5"]
            ],
            technicalInfo: [
                "samplerate": "44100",
                "bitspersample": "16",
                "channels": "2",
                "bitrate": "920",
                "codec": "FLAC",
                "encoding": "lossless"
            ]
        )
        let entry2 = FPLTrackEntry(
            filePath: "file://C:\\Music\\Autechre\\Amber\\02 Montreal.flac",
            originalPath: "file://C:\\Music\\Autechre\\Amber\\02 Montreal.flac",
            subsong: 2,
            fileSize: 48_500_000,
            fileModifiedDate: modDate,
            durationSeconds: 435.5,
            replayGainAlbumDb: nil, // should encode sentinel -1000.0 and decode back as nil
            replayGainTrackDb: nil,
            replayGainAlbumPeak: nil,
            replayGainTrackPeak: nil,
            metadata: [
                "title": ["Montreal"],
                "artist": ["Autechre"],
                "album": ["Amber"],
                "tracknumber": ["2"],
                "totaltracks": ["11"]
            ],
            technicalInfo: [
                "samplerate": "96000",
                "bitspersample": "24",
                "codec": "FLAC"
            ]
        )

        let binaryFPL = Foobar2000Importer.serializeFPL(entries: [entry1, entry2], includeMetadata: true)

        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "FoobarFPLTests")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fplURL = dir.appendingPathComponent("Warp Classics.fpl")
        try binaryFPL.write(to: fplURL)

        let parsed = try Foobar2000Importer.parseFPL(
            from: fplURL,
            pathRemappings: [("C:\\Music", "/Users/alex/Music")]
        )

        XCTAssertEqual(parsed.name, "Warp Classics")
        XCTAssertEqual(parsed.entries.count, 2)
        XCTAssertTrue(parsed.warnings.isEmpty)

        let p1 = parsed.entries[0]
        XCTAssertEqual(p1.filePath, "/Users/alex/Music/Autechre/Amber/01 Foil.flac")
        XCTAssertEqual(p1.fileSize, 42_000_000)
        XCTAssertEqual(p1.durationSeconds, 364.25, accuracy: 0.001)
        XCTAssertEqual(p1.replayGainAlbumDb ?? 0, -6.25, accuracy: 0.01)
        XCTAssertEqual(p1.replayGainTrackDb ?? 0, -6.80, accuracy: 0.01)
        XCTAssertEqual(p1.replayGainAlbumPeak ?? 0, 0.992, accuracy: 0.001)
        XCTAssertEqual(p1.replayGainTrackPeak ?? 0, 0.975, accuracy: 0.001)
        XCTAssertEqual(p1.firstMetadataValue(forKeys: ["title"]), "Foil")
        XCTAssertEqual(p1.allMetadataValues(forKeys: ["genre"]), ["IDM", "Electronic"])
        XCTAssertEqual(p1.fileModifiedDate?.timeIntervalSince1970 ?? 0, modDate.timeIntervalSince1970, accuracy: 1.0)

        let p2 = parsed.entries[1]
        XCTAssertEqual(p2.filePath, "/Users/alex/Music/Autechre/Amber/02 Montreal.flac")
        XCTAssertEqual(p2.subsong, 2)
        XCTAssertNil(p2.replayGainAlbumDb)
        XCTAssertNil(p2.replayGainTrackPeak)

        // Import as SonoKeep Tracks + ManualPlaylist
        let imported = try Foobar2000Importer.importPlaylist(
            from: fplURL,
            pathRemappings: [("C:\\Music", "/Users/alex/Music")]
        )
        XCTAssertEqual(imported.tracks.count, 2)
        XCTAssertEqual(imported.manualPlaylists.count, 1)
        XCTAssertEqual(imported.manualPlaylists[0].name, "Warp Classics")
        XCTAssertEqual(imported.manualPlaylists[0].trackIDs, imported.tracks.map(\.id))
        XCTAssertEqual(imported.tracks[0].rating, 100)
        XCTAssertEqual(imported.tracks[0].trackNumber, 1)
        XCTAssertEqual(imported.tracks[0].trackTotal, 11)
        XCTAssertTrue(imported.tracks[1].isHiRes)
        XCTAssertEqual(imported.tracks[1].cueTrackNumber, 2)
    }

    func testMinimalFPLFlagsZeroAndCorruptFPLRejection() throws {
        let minimalEntry = FPLTrackEntry(
            filePath: "D:\\Audio\\01 Minimal.mp3",
            originalPath: "D:\\Audio\\01 Minimal.mp3"
        )
        let data = Foobar2000Importer.serializeFPL(entries: [minimalEntry], includeMetadata: false)
        let parsed = try Foobar2000Importer.parseFPL(
            data: data,
            name: "Minimal",
            pathRemappings: [("D:\\Audio", "/Volumes/Music")]
        )
        XCTAssertEqual(parsed.entries.count, 1)
        XCTAssertEqual(parsed.entries[0].filePath, "/Volumes/Music/01 Minimal.mp3")

        // Corrupt magic must throw
        let badData = Data("NOT_AN_FPL_FILE_PAYLOAD_1234567890".utf8)
        XCTAssertThrowsError(try Foobar2000Importer.parseFPL(data: badData))
    }

    func testFooPlaycountXMLParsingAndStatsMerge() throws {
        let addedDate = Date(timeIntervalSince1970: 1_680_000_000)       // 2023-03-28
        let firstPlayedDate = Date(timeIntervalSince1970: 1_680_100_000)
        let lastPlayedDate = Date(timeIntervalSince1970: 1_720_000_000)  // 2024-07-03

        let addedFT = Foobar2000Importer.windowsFileTime(from: addedDate)
        let firstFT = Foobar2000Importer.windowsFileTime(from: firstPlayedDate)
        let lastFT = Foobar2000Importer.windowsFileTime(from: lastPlayedDate)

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

        let combined = try Foobar2000Importer.importLibrary(
            playlistURLs: [m3u8URL],
            playbackStatisticsURL: statsURL,
            pathRemappings: [("C:\\Music", "/Users/alex/Music")]
        )

        XCTAssertEqual(combined.tracks.count, 1)
        XCTAssertEqual(combined.manualPlaylists.count, 1)
        XCTAssertEqual(combined.tracks[0].filePath, "/Users/alex/Music/Aphex Twin/Selected Ambient Works/01 Xtal.flac")
        XCTAssertEqual(combined.tracks[0].rating, 100)
        XCTAssertEqual(combined.tracks[0].playCount, 51)
    }
}
