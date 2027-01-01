import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Bugs found by the audit of 23 December 2026 in tag writing, playlist files, CUE sheets and duplicates.
final class FileSafetyRegressionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try TestAudioFixtures.makeTempDirectory(prefix: "FileSafety").standardizedFileURL
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testFragmentedM4AIsNeverRewrittenWithMovedFragments() throws {
        func box(_ type: String, _ payload: Data) -> Data {
            TestAudioFixtures.uint32BE(UInt32(payload.count + 8)) + Data(type.utf8) + payload
        }
        let ftyp = box("ftyp", Data("M4A ".utf8) + Data(count: 4) + Data("M4A isom".utf8))
        let moov = box("moov", box("mvhd", Data(count: 100)))
        // tfhd with a base data offset: an absolute position in the file.
        let tfhd = box("tfhd", Data([0, 0, 0, 1]) + TestAudioFixtures.uint32BE(1) + TestAudioFixtures.uint64BE(UInt64(ftyp.count + moov.count)))
        let file = ftyp + moov + box("moof", box("traf", tfhd)) + box("mdat", Data(repeating: 7, count: 64))
        var track = Track(filePath: "/tmp/f.m4a")
        track.title = String(repeating: "long ", count: 50)
        XCTAssertThrowsError(try MP4TagCodec.writeMP4(originalData: file, track: track, artworks: []))
    }

    func testLargeFLACPicturesCanBeRemovedAgain() throws {
        let wav = dir.appendingPathComponent("a.wav")
        try TestAudioFixtures.writeSineWAV(to: wav)
        let flac = dir.appendingPathComponent("a.flac")
        try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: flac, extraArgs: ["-c:a", "flac"])
        var track = Track(filePath: flac.path, format: .flac)
        track.title = "Big Pictures"
        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("snapshots"))
        let allowed = TagWritePolicy.canWriteTags
        let scan = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x55, count: 9_000_000)
        try writer.writeTrack(track, artworks: [EmbeddedArtwork(data: scan), EmbeddedArtwork(kind: .backCover, data: scan + Data([1]))],
                              policy: allowed, operationName: "Add")
        XCTAssertGreaterThan(try Data(contentsOf: flac).count, 17_000_000)
        try writer.writeTrack(track, artworks: [], policy: allowed, operationName: "Remove")
        XCTAssertLessThan(try Data(contentsOf: flac).count, 2_000_000)
        try TestAudioFixtures.assertValidWithFFprobe(url: flac)
    }

    func testPlaylistFilesKeepOddNames() throws {
        let names = ["#1 Hits/01 Intro.mp3", "Mixes/Top %41 side.mp3", "Mixes/AC\\DC.mp3"]
        for name in names {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0]).write(to: url)
        }
        let tracks = names.map { Track(filePath: dir.appendingPathComponent($0).standardizedFileURL.path) }
        for format in [PlaylistFileFormat.m3u8, .pls, .xspf] {
            let file = dir.appendingPathComponent("p.\(format.rawValue)")
            try PlaylistFileIO.exportPlaylist(name: "P", tracks: tracks, to: file, format: format)
            XCTAssertEqual(try PlaylistFileIO.importPlaylist(from: file).entries.map(\.filePath), tracks.map(\.filePath), "\(format)")
        }
    }

    func testWindowsAndEncodedPlaylistPathsStillWork() {
        XCTAssertEqual(PlaylistFileIO.resolvePath("Albums\\One\\01.mp3", relativeTo: dir), dir.appendingPathComponent("Albums/One/01.mp3").path)
        XCTAssertEqual(PlaylistFileIO.resolvePath("Albums/My%20Song.mp3", relativeTo: dir), dir.appendingPathComponent("Albums/My Song.mp3").path)
    }

    func testPlaylistFromAnotherComputerPicksTheSongInTheRightFolder() {
        let first = Track(filePath: "/Music/Abbey Road/01 Intro.mp3", title: "Intro")
        let second = Track(filePath: "/Music/Low Tide/01 Intro.mp3", title: "Intro")
        let third = Track(filePath: "/Music/Loose/01 Intro.mp3", title: "Opening")
        let library = [first, second, third]
        let entries = [
            PlaylistEntry(filePath: "/Volumes/Old/Low Tide/01 intro.mp3"),
            PlaylistEntry(filePath: "/Volumes/Old/Unknown/01 Intro.mp3", title: "Opening"),
            PlaylistEntry(filePath: "/music/abbey road/01 intro.mp3"),
            PlaylistEntry(filePath: "/Volumes/Old/Nothing.mp3")
        ]
        XCTAssertEqual(PlaylistFileIO.matchTracks(entries, in: library), [second.id, third.id, first.id])
    }

    func testSongsOfOneCueSheetAreToldApartByTitle() {
        let songs = ["Dawn", "Noon", "Dusk"].enumerated().map { place, title in
            var track = Track(filePath: "/Music/Day/Day.flac", title: title)
            track.cueTrackNumber = place + 1
            return track
        }
        let entries = ["Dusk", "Dawn", "Noon"].map { PlaylistEntry(filePath: "/Music/Day/Day.flac", title: $0) }
        XCTAssertEqual(PlaylistFileIO.matchTracks(entries, in: songs), [songs[2].id, songs[0].id, songs[1].id])
    }

    func testMultiFileCueSurvivesParseAndSerialize() throws {
        let text = "REM DISCID 8A0B1C0D\nPERFORMER \"X\"\nTITLE \"Y\"\nFILE \"01.wav\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"One\"\n    INDEX 01 00:00:00\nFILE \"02.wav\" WAVE\n  TRACK 02 AUDIO\n    TITLE \"Two\"\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n"
        let url = dir.appendingPathComponent("a.cue")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let out = CueSheetEngine.serialize(try CueSheetEngine.parse(url: url))
        XCTAssertTrue(out.contains("FILE \"02.wav\" WAVE"), out)
        XCTAssertTrue(out.contains("INDEX 00 00:00:00"), out)
        XCTAssertTrue(out.contains("REM DISCID 8A0B1C0D"), out)
    }

    func testCorruptOrOfflineCopyIsNeverTheOneToKeep() throws {
        var good = Track(filePath: "/Music/good.flac")
        good.format = .flac; good.isLossless = true; good.sampleRate = 44_100; good.bitDepth = 16
        var other = Track(filePath: "/Music/other.flac")
        other.format = .flac; other.isLossless = true; other.sampleRate = 96_000; other.bitDepth = 24
        XCTAssertEqual(try XCTUnwrap(DuplicateQualityRanker.rank(tracks: [other, good])).recommendedKeepTrackID, other.id)
        other.isCorrupt = true
        XCTAssertEqual(try XCTUnwrap(DuplicateQualityRanker.rank(tracks: [other, good])).recommendedKeepTrackID, good.id)
        other.isCorrupt = false
        other.isOffline = true
        XCTAssertEqual(try XCTUnwrap(DuplicateQualityRanker.rank(tracks: [other, good])).recommendedKeepTrackID, good.id)
    }

    func testLoudnessGainIgnoresSilenceAndQuietSongsOfAnAlbum() {
        XCTAssertEqual(ReplayGainScanner.gain(forLUFS: -70), 0)
        XCTAssertEqual(ReplayGainScanner.gain(forLUFS: -.infinity), 0)
        XCTAssertEqual(ReplayGainScanner.gain(forLUFS: -28), 10, accuracy: 0.001)
        func song(_ lufs: Double, seconds: Int) -> [Double] { Array(repeating: pow(10, (lufs + 0.691) / 10), count: seconds * 10) }
        XCTAssertEqual(ReplayGainScanner.albumLUFS(songs: []), -70)
        XCTAssertEqual(ReplayGainScanner.albumLUFS(songs: [song(-10, seconds: 300), song(-10, seconds: 300)]), -10, accuracy: 0.001)
        XCTAssertEqual(ReplayGainScanner.albumLUFS(songs: [song(-10, seconds: 60), song(-13, seconds: 60)]), -11.246, accuracy: 0.001)
        // Half of the album far below the rest (more than 10 LU under the mean) does not count, as if it were one long song.
        let album = ReplayGainScanner.albumLUFS(songs: [song(-14, seconds: 60), song(-36, seconds: 60), song(-80, seconds: 60)])
        XCTAssertEqual(album, -14, accuracy: 0.001)
    }
}
