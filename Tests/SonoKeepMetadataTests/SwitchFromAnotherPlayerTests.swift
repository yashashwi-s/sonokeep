import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// The music folder is in SonoKeep already, and the other player's file still knows the songs at the place they had before:
/// on a PC, on the old Mac under another user name, or on a drive that was replaced.
final class SwitchFromAnotherPlayerTests: XCTestCase {
    private func song(
        _ path: String, title: String = "One More Time", artist: String = "Daft Punk", seconds: Double = 320, size: Int64 = 0
    ) -> Track {
        Track(filePath: path, fileSize: size, durationSeconds: seconds, title: title, artists: [artist])
    }

    private func importing(_ songs: [Track], playlist: [Track] = [], into library: [Track], lists: [ManualPlaylist] = []) -> IncrementalImportApplyResult {
        AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: ITunesImportResult(
                tracks: songs, manualPlaylists: playlist.isEmpty ? [] : [ManualPlaylist(name: "Party", trackIDs: playlist.map(\.id))]
            ),
            existingTracks: library, existingManualPlaylists: lists
        )
    }

    private let here = "/Volumes/New Drive/Music/Daft Punk/Discovery/01 One More Time.mp3"

    func testSongsFoundUnderAnotherFolderGetTheirStarsAndPlaylists() {
        let mine = song(here)
        for place in [
            "C:/Users/Eva/Music/iTunes/iTunes Media/Music/Daft Punk/Discovery/01 One More Time.mp3",
            "//server/music/Daft Punk/Discovery/01 One More Time.mp3",
            "/Users/old-name/Music/Daft Punk/Discovery/01 One More Time.mp3",
            "/Volumes/Gone Drive/Daft Punk/Discovery/01 One More Time.mp3"
        ] {
            var theirs = song(place, seconds: 320.4)
            (theirs.rating, theirs.playCount, theirs.isLoved) = (80, 12, true)
            let first = importing([theirs], playlist: [theirs], into: [mine])
            XCTAssertEqual(first.addedTracks.map(\.filePath), [], place)
            XCTAssertEqual(first.mergedTracks.map(\.filePath), [here], place)
            XCTAssertEqual(first.mergedTracks.first?.rating, 80, place)
            XCTAssertEqual(first.mergedTracks.first?.playCount, 12, place)
            XCTAssertEqual(first.mergedTracks.first?.isLoved, true, place)
            XCTAssertEqual(first.mergedManualPlaylists.map(\.trackIDs), [[mine.id]], place)
            XCTAssertEqual(first.diff.warnings, [], place)
            XCTAssertEqual(first.matchedTrackIDs, [mine.id], place)

            // A week later, from the same file.
            let second = importing([theirs], playlist: [theirs], into: first.mergedTracks, lists: first.mergedManualPlaylists)
            XCTAssertFalse(second.diff.hasChanges, place)
        }
    }

    func testOnlyTheSameSongIsTaken() {
        let place = "C:/Music/Daft Punk/Discovery/01 One More Time.mp3"
        func stars(_ library: [Track], _ theirs: Track) -> [Int] {
            var theirs = theirs
            theirs.rating = 80
            return importing([theirs], into: library).mergedTracks.map(\.rating)
        }
        XCTAssertEqual(stars([song(here, seconds: 200)], song(place)), [0], "Another length")
        XCTAssertEqual(stars([song(here, title: "Aerodynamic")], song(place)), [0], "Another title")
        XCTAssertEqual(stars([song(here, title: "Aerodynamic", size: 5_000)], song(place, size: 5_000)), [80], "Renamed there, and the same file")
        XCTAssertEqual(stars([song("/Music/Best Of/01 One More Time.mp3")], song(place)), [0], "Another album")
        XCTAssertEqual(stars([song("/A/Discovery/01 One More Time.mp3"), song("/B/Discovery/01 One More Time.mp3")], song(place)), [0, 0], "Nobody knows which")
        XCTAssertEqual(
            stars([song("/A/Discovery/01 One More Time.mp3"), song("/B/Daft Punk/Discovery/01 One More Time.mp3")], song(place)), [0, 80], "The folders say which"
        )
        var ofASheet = song(here)
        ofASheet.cueTrackNumber = 1
        XCTAssertEqual(stars([ofASheet], song(place)), [0], "Part of a file")
    }

    /// Every audiobook and every live album has a "CD 1/01 Intro".
    func testSongsOfTwoAlbumsAreNeverOne() {
        func track(_ album: String, in folder: String) -> Track {
            Track(filePath: "\(folder)/\(album)/CD 1/01 Intro.mp3", fileSize: 5_000, durationSeconds: 60, title: "Intro", artists: ["Singer"], album: album)
        }
        var theirs = track("Live in Paris", in: "C:/Music")
        theirs.rating = 80
        XCTAssertEqual(importing([theirs], into: [track("Live in Rome", in: "/Music")]).mergedTracks.map(\.rating), [0])
        XCTAssertEqual(importing([theirs], into: [track("Live in Paris", in: "/Music")]).mergedTracks.map(\.rating), [80])
    }

    /// A WAV file has no tags. Its names are only in the other player's library, and reading the file must not empty them.
    func testNamesFromTheOtherPlayerFillWhatTheFileDoesNotSay() {
        var read = Track(filePath: here, title: "", artists: [], album: "Own")
        AppleMusicIncrementalImporter.fillEmptyTags(of: &read, from: Track(filePath: here, title: "One More Time", artists: ["Daft Punk"], album: "Discovery"))
        XCTAssertEqual([read.title, read.artistDisplay, read.album], ["One More Time", "Daft Punk", "Own"])
    }

    func testASongThatIsStillThereStaysASongOfItsOwn() throws {
        let folder = try TestAudioFixtures.makeTempDirectory(prefix: "SwitchPlayer")
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("Discovery/01 One More Time.mp3")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: copy)
        XCTAssertEqual(importing([song(copy.path)], into: [song(here)]).addedTracks.count, 1)
    }
}
