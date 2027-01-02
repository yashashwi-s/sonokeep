import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class MusicBeeImporterTests: XCTestCase {

    func testRatingConversionZeroToHundredAndZeroToFiveStars() {
        XCTAssertEqual(MusicBeeImporter.ratingToStars(0), 0.0, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(20), 1.0, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(50), 2.5, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(70), 3.5, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(80), 4.0, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(100), 5.0, accuracy: 0.001)
        XCTAssertEqual(MusicBeeImporter.ratingToStars(150), 5.0, accuracy: 0.001)

        XCTAssertEqual(MusicBeeImporter.starsToRating(4.5), 90)
        XCTAssertEqual(MusicBeeImporter.starsToRating(3.0), 60)

        let loved = MusicBeeImporter.parseMusicBeeRating("L")
        XCTAssertTrue(loved.isLoved)
        XCTAssertEqual(loved.rating, 0)

        let halfStar = MusicBeeImporter.parseMusicBeeRating("3.5")
        XCTAssertEqual(halfStar.rating, 70)
        XCTAssertFalse(halfStar.isLoved)

        let hundredScale = MusicBeeImporter.parseMusicBeeRating("80")
        XCTAssertEqual(hundredScale.rating, 80)
    }

    func testWindowsToMacOSPathRemappingBoundaryAndCaseInsensitivity() {
        let rules: [(from: String, to: String)] = [
            ("C:\\Music", "/Users/alex/Music")
        ]

        // Standard Windows drive path (case-insensitive)
        let mapped1 = MusicBeeImporter.remapPath("c:\\music\\Radiohead\\OK Computer\\01 Airbag.flac", pathRemappings: rules)
        XCTAssertEqual(mapped1, "/Users/alex/Music/Radiohead/OK Computer/01 Airbag.flac")

        // file://localhost/C:/ URI with percent-encoding
        let mapped2 = MusicBeeImporter.remapPath("file://localhost/C:/Music/Boards%20of%20Canada/01%20Wildlife.flac", pathRemappings: rules)
        XCTAssertEqual(mapped2, "/Users/alex/Music/Boards of Canada/01 Wildlife.flac")

        // Directory boundary check: C:\MusicBackup must NOT match C:\Music
        let unmapped = MusicBeeImporter.remapPath("C:\\MusicBackup\\Demo.flac", pathRemappings: rules)
        XCTAssertEqual(unmapped, "C:/MusicBackup/Demo.flac")

        // Relative path resolves against baseDirectory
        let base = URL(fileURLWithPath: "/Users/alex/Music/Playlists", isDirectory: true)
        let rel = MusicBeeImporter.remapPath("..\\Jazz\\01 So What.flac", pathRemappings: rules, baseDirectory: base)
        XCTAssertEqual(rel, "/Users/alex/Music/Jazz/01 So What.flac")
    }

    func testImportITunesCompatibleMusicBeeXMLWithCustomFieldsAndPlaylists() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Major Version</key><integer>1</integer>
            <key>Tracks</key>
            <dict>
                <key>101</key>
                <dict>
                    <key>Track ID</key><integer>101</integer>
                    <key>Name</key><string>Airbag</string>
                    <key>Artist</key><string>Radiohead</string>
                    <key>Album Artist</key><string>Radiohead</string>
                    <key>Album</key><string>OK Computer</string>
                    <key>Genre</key><string>Alternative Rock; Art Rock</string>
                    <key>Kind</key><string>FLAC audio file</string>
                    <key>Size</key><integer>34567890</integer>
                    <key>Total Time</key><integer>284000</integer>
                    <key>Track Number</key><integer>1</integer>
                    <key>Track Count</key><integer>12</integer>
                    <key>Year</key><integer>1997</integer>
                    <key>Sample Rate</key><integer>96000</integer>
                    <key>Bit Depth</key><integer>24</integer>
                    <key>Rating</key><integer>100</integer>
                    <key>Play Count</key><integer>27</integer>
                    <key>Skip Count</key><integer>2</integer>
                    <key>Date Added</key><date>2022-03-14T10:00:00Z</date>
                    <key>Play Date UTC</key><date>2025-11-01T18:30:00Z</date>
                    <key>Grouping</key><string>OKNOTOK Collector Edition</string>
                    <key>Mood</key><string>Atmospheric; Melancholic</string>
                    <key>ReplayGain Track Gain</key><string>-8.42 dB</string>
                    <key>ReplayGain Track Peak</key><string>0.991200</string>
                    <key>ReplayGain Album Gain</key><string>-7.95 dB</string>
                    <key>ReplayGain Album Peak</key><string>0.998500</string>
                    <key>Custom1</key><string>24-96 Remaster</string>
                    <key>Loved</key><true/>
                    <key>Location</key><string>file://localhost/C:/Music/Radiohead/OK%20Computer/01%20Airbag.flac</string>
                </dict>
                <key>102</key>
                <dict>
                    <key>Track ID</key><integer>102</integer>
                    <key>Name</key><string>Paranoid Android</string>
                    <key>Artist</key><string>Radiohead</string>
                    <key>Album</key><string>OK Computer</string>
                    <key>Total Time</key><integer>383000</integer>
                    <key>Rating</key><integer>80</integer>
                    <key>Play Count</key><integer>15</integer>
                    <key>Location</key><string>C:\\Music\\Radiohead\\OK Computer\\02 Paranoid Android.flac</string>
                </dict>
            </dict>
            <key>Playlists</key>
            <array>
                <dict>
                    <key>Name</key><string>Library</string>
                    <key>Master</key><true/>
                </dict>
                <dict>
                    <key>Name</key><string>Favorites Folder</string>
                    <key>Folder</key><true/>
                    <key>Playlist Persistent ID</key><string>FOLDER001</string>
                </dict>
                <dict>
                    <key>Name</key><string>Late Night FLACs</string>
                    <key>Parent Persistent ID</key><string>FOLDER001</string>
                    <key>Description</key><string>Migrated from MusicBee</string>
                    <key>Playlist Items</key>
                    <array>
                        <dict><key>Track ID</key><integer>101</integer></dict>
                        <dict><key>Track ID</key><integer>102</integer></dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """

        let result = try MusicBeeImporter.importLibrary(
            data: Data(xml.utf8),
            pathRemappings: [("C:\\Music", "/Users/alex/Music")]
        )

        XCTAssertEqual(result.tracks.count, 2)
        XCTAssertEqual(result.remappedPathCount, 2)
        XCTAssertEqual(result.folders.count, 1)
        XCTAssertEqual(result.manualPlaylists.count, 1)

        let t1 = result.tracks[0]
        XCTAssertEqual(t1.filePath, "/Users/alex/Music/Radiohead/OK Computer/01 Airbag.flac")
        XCTAssertEqual(t1.title, "Airbag")
        XCTAssertEqual(t1.rating, 100)
        XCTAssertEqual(t1.starRating, 5.0, accuracy: 0.001)
        XCTAssertEqual(t1.playCount, 27)
        XCTAssertEqual(t1.skipCount, 2)
        XCTAssertTrue(t1.isLoved)
        XCTAssertEqual(t1.grouping, "OKNOTOK Collector Edition")
        XCTAssertEqual(t1.moods, ["Atmospheric", "Melancholic"])
        XCTAssertEqual(t1.genres, ["Alternative Rock", "Art Rock"])
        XCTAssertEqual(t1.replayGainTrackDb ?? 0, -8.42, accuracy: 0.001)
        XCTAssertEqual(t1.replayGainTrackPeak ?? 0, 0.9912, accuracy: 0.0001)
        XCTAssertEqual(t1.replayGainAlbumDb ?? 0, -7.95, accuracy: 0.001)
        XCTAssertEqual(t1.replayGainAlbumPeak ?? 0, 0.9985, accuracy: 0.0001)
        XCTAssertEqual(t1.customFields["CUSTOM1"], ["24-96 Remaster"])
        XCTAssertTrue(t1.isHiRes)
        XCTAssertNotNil(t1.lastPlayed)

        let t2 = result.tracks[1]
        XCTAssertEqual(t2.filePath, "/Users/alex/Music/Radiohead/OK Computer/02 Paranoid Android.flac")
        XCTAssertEqual(t2.rating, 80)
        XCTAssertEqual(t2.starRating, 4.0, accuracy: 0.001)
        XCTAssertEqual(t2.playCount, 15)

        let pl = result.manualPlaylists[0]
        XCTAssertEqual(pl.name, "Late Night FLACs")
        XCTAssertEqual(pl.folderID, result.folders[0].id)
        XCTAssertEqual(pl.trackIDs, [t1.id, t2.id])
    }

    /// Random bytes in a song's tag read as billions of plays. An export from another player can hold them too.
    func testPlayCountsNoSongCanHaveAreLeftOut() throws {
        func song(_ id: Int, plays: Int, skips: Int) -> String {
            """
            <key>\(id)</key><dict><key>Track ID</key><integer>\(id)</integer><key>Name</key><string>Song \(id)</string>
            <key>Play Count</key><integer>\(plays)</integer><key>Skip Count</key><integer>\(skips)</integer>
            <key>Location</key><string>file://localhost/C:/Music/\(id).mp3</string></dict>
            """
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Major Version</key><integer>1</integer><key>Tracks</key><dict>
        \(song(1, plays: 2_967_994_880, skips: 3))\(song(2, plays: 27, skips: 2_967_994_880))\(song(3, plays: -4, skips: -1))
        </dict></dict></plist>
        """
        let tracks = try MusicBeeImporter.importLibrary(data: Data(xml.utf8), pathRemappings: []).tracks
            .sorted { $0.title < $1.title }
        XCTAssertEqual(tracks.map(\.playCount), [0, 27, 0])
        XCTAssertEqual(tracks.map(\.skipCount), [3, 0, 0])
    }

    func testImportNativeElementMusicBeeXMLAndExternalM3U8AndXSPFPlaylists() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "MusicBeeTests")
        defer { try? FileManager.default.removeItem(at: dir) }

        let nativeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MusicBeeLibrary>
          <Tracks>
            <Track>
              <FilePath>D:\\Lossless\\Miles Davis\\Kind of Blue\\01 So What.flac</FilePath>
              <Title>So What</Title>
              <Artist>Miles Davis</Artist>
              <Album>Kind of Blue</Album>
              <Genre>Jazz</Genre>
              <Year>1959</Year>
              <Rating>90</Rating>
              <PlayCount>44</PlayCount>
              <DateAdded>2021-07-01T12:00:00Z</DateAdded>
              <LastPlayed>2025-10-12T21:15:00Z</LastPlayed>
              <Grouping>Columbia Legacy</Grouping>
              <Mood>Cool; Nocturnal</Mood>
              <ReplayGainTrackGain>-4.10 dB</ReplayGainTrackGain>
            </Track>
            <Track>
              <FilePath>D:\\Lossless\\Miles Davis\\Kind of Blue\\02 Freddie Freeloader.flac</FilePath>
              <Title>Freddie Freeloader</Title>
              <Artist>Miles Davis</Artist>
              <Album>Kind of Blue</Album>
              <Rating>80</Rating>
              <PlayCount>19</PlayCount>
            </Track>
          </Tracks>
        </MusicBeeLibrary>
        """
        let xmlURL = dir.appendingPathComponent("MusicBeeLibrary.xml")
        try nativeXML.write(to: xmlURL, atomically: true, encoding: .utf8)

        let m3u8 = """
        #EXTM3U
        #PLAYLIST:Jazz Essentials
        #EXTINF:562,Miles Davis - So What
        D:\\Lossless\\Miles Davis\\Kind of Blue\\01 So What.flac
        #EXTINF:586,Miles Davis - Freddie Freeloader
        D:\\Lossless\\Miles Davis\\Kind of Blue\\02 Freddie Freeloader.flac
        """
        let m3u8URL = dir.appendingPathComponent("Jazz.m3u8")
        try m3u8.write(to: m3u8URL, atomically: true, encoding: .utf8)

        let xspf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title>Miles Favorites</title>
          <trackList>
            <track>
              <location>file:///D:/Lossless/Miles%20Davis/Kind%20of%20Blue/01%20So%20What.flac</location>
              <title>So What</title>
              <creator>Miles Davis</creator>
              <duration>562000</duration>
            </track>
          </trackList>
        </playlist>
        """
        let xspfURL = dir.appendingPathComponent("Miles.xspf")
        try xspf.write(to: xspfURL, atomically: true, encoding: .utf8)

        let macRoot = URL(fileURLWithPath: "/Volumes/AudioSSD/Library")
        let result = try MusicBeeImporter.importLibrary(
            from: xmlURL,
            remappingRules: [.windowsToMacOS(windowsRoot: "D:\\Lossless", macOSRoot: macRoot)],
            additionalPlaylistURLs: [m3u8URL, xspfURL]
        )

        XCTAssertEqual(result.tracks.count, 2)
        XCTAssertEqual(result.tracks[0].filePath, "/Volumes/AudioSSD/Library/Miles Davis/Kind of Blue/01 So What.flac")
        XCTAssertEqual(result.tracks[0].rating, 90)
        XCTAssertEqual(result.tracks[0].starRating, 4.5, accuracy: 0.001)
        XCTAssertEqual(result.tracks[0].playCount, 44)
        XCTAssertEqual(result.tracks[0].grouping, "Columbia Legacy")
        XCTAssertEqual(result.tracks[0].moods, ["Cool", "Nocturnal"])
        XCTAssertEqual(result.tracks[0].replayGainTrackDb ?? 0, -4.10, accuracy: 0.001)

        XCTAssertEqual(result.manualPlaylists.count, 2)
        XCTAssertEqual(result.manualPlaylists[0].name, "Jazz Essentials")
        XCTAssertEqual(result.manualPlaylists[0].trackIDs, [result.tracks[0].id, result.tracks[1].id])
        XCTAssertEqual(result.manualPlaylists[1].name, "Miles Favorites")
        XCTAssertEqual(result.manualPlaylists[1].trackIDs, [result.tracks[0].id])
    }
}
