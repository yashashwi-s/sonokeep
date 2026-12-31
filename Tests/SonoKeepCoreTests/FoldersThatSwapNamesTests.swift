import XCTest
@testable import SonoKeepCore

/// Music folders and songs that get the place of others keep what belongs to them.
final class FoldersThatSwapNamesTests: XCTestCase {
    private func song(_ path: String, _ title: String, rating: Int, seconds: Double, in source: LibrarySource) -> Track {
        var track = Track(sourceID: source.id, filePath: path, format: .mp3, title: title, artists: ["Artist"])
        track.durationSeconds = seconds
        track.rating = rating
        track.ratingUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000 + Double(rating))
        return track
    }

    /// "Music" becomes "Music old" and "Music new" becomes "Music" while the app is closed. The new places are told one
    /// after the other, and the second folder has to wait until the first one has made room.
    func testAFolderThatGetsTheNameOfAnotherOneDoesNotTakeItsSongs() async throws {
        let db = try LibraryDatabase(inMemory: true)
        var first = LibrarySource(name: "Music", rootPath: "/M/Music"), second = LibrarySource(name: "Music new", rootPath: "/M/Music new")
        for source in [first, second] { try await db.upsertSource(source) }
        let a = song("/M/Music/01.mp3", "First", rating: 80, seconds: 200, in: first)
        let b = song("/M/Music new/01.mp3", "Second", rating: 40, seconds: 201, in: second)
        try await db.upsertTracks([a, b])

        second.rootPath = "/M/Music"
        do {
            try await db.relocateSource(second, from: "/M/Music new")
            XCTFail("two folders with one path")
        } catch {}
        first.rootPath = "/M/Music old"
        try await db.relocateSource(first, from: "/M/Music")
        try await db.relocateSource(second, from: "/M/Music new")

        let sources = try await db.fetchSources()
        XCTAssertEqual(Set(sources.map(\.rootPath)), ["/M/Music", "/M/Music old"])
        let songs = Dictionary(uniqueKeysWithValues: try await db.fetchAllTracks().map { ($0.id, $0) })
        XCTAssertEqual(songs.count, 2)
        XCTAssertEqual(songs[a.id]?.filePath, "/M/Music old/01.mp3")
        XCTAssertEqual(songs[a.id]?.rating, 80)
        XCTAssertEqual(songs[a.id]?.sourceID, first.id)
        XCTAssertEqual(songs[b.id]?.filePath, "/M/Music/01.mp3")
        XCTAssertEqual(songs[b.id]?.rating, 40)
    }

    /// The folder was added at its new place before it was connected again: there it is one folder.
    func testAFolderAddedAgainGivesItsSongsBack() async throws {
        let db = try LibraryDatabase(inMemory: true)
        var folder = LibrarySource(name: "Old", rootPath: "/M/Old")
        let again = LibrarySource(name: "New", rootPath: "/M/New")
        for source in [folder, again] { try await db.upsertSource(source) }
        var old = song("/M/Old/01.mp3", "Song", rating: 80, seconds: 200, in: folder)
        old.dateAdded = Date(timeIntervalSince1970: 1_600_000_000)
        var new = song("/M/New/01.mp3", "Song", rating: 0, seconds: 200, in: again)
        new.ratingUpdatedAt = nil
        try await db.upsertTracks([old, new])
        folder.rootPath = "/M/New"
        try await db.relocateSource(folder, from: "/M/Old", takingOverSameFolder: true)
        let sources = try await db.fetchSources().map(\.id)
        XCTAssertEqual(sources, [folder.id])
        let songs = try await db.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [old.id])
        XCTAssertEqual(songs.first?.rating, 80)
    }

    func testAnotherSongWithTheSameFileNameGivesNothingToASongThatHasItsOwn() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let folder = LibrarySource(name: "Music", rootPath: "/M")
        try await db.upsertSource(folder)
        var gone = song("/M/01.mp3", "First", rating: 100, seconds: 200, in: folder)
        (gone.playCount, gone.userEditedFields) = (50, [TrackMetadataField.title.rawValue])
        var kept = song("/M/01.mp3", "Second", rating: 40, seconds: 300, in: folder)
        kept.playCount = 2
        let better = song("/M/01.mp3", "first", rating: 20, seconds: 300, in: folder)
        for (row, plays, rating, title) in [(kept, 2, 40, "Second"), (better, 50, 100, "First")] {
            try await db.upsertTracks([gone, row])
            try await db.mergeTracks([gone.id: row.id])
            let left = try await db.fetchAllTracks()
            XCTAssertEqual(left.map(\.id), [row.id])
            XCTAssertEqual(left.first?.playCount, plays)
            XCTAssertEqual(left.first?.rating, rating)
            XCTAssertEqual(left.first?.title, title)
            try await db.deleteTracks(ids: [row.id])
        }
    }

    /// A file renamed over another one that the library has twice: the first row goes into the second, and that one into the third.
    func testARowThatGoesIntoARowThatGoesTooGivesItsPlaysToTheLast() async throws {
        let folder = LibrarySource(name: "Music", rootPath: "/M")
        for _ in 0..<8 { // The order of a dictionary is another one each time.
            let db = try LibraryDatabase(inMemory: true)
            try await db.upsertSource(folder)
            let rows = (0..<3).map { number in
                var row = song("/M/01.mp3", "Song", rating: 0, seconds: 200, in: folder)
                row.playCount = [100, 20, 3][number]
                return row
            }
            try await db.upsertTracks(rows)
            let list = ManualPlaylist(name: "Mine", trackIDs: rows.map(\.id))
            try await db.upsertManualPlaylist(list)
            try await db.mergeTracks([rows[0].id: rows[1].id, rows[1].id: rows[2].id])
            let left = try await db.fetchAllTracks()
            XCTAssertEqual(left.map(\.id), [rows[2].id])
            XCTAssertEqual(left.first?.playCount, 123)
            let songs = try await db.fetchManualPlaylist(id: list.id)?.trackIDs
            XCTAssertEqual(songs, Array(repeating: rows[2].id, count: 3))
        }
    }

    /// Two rows that go into each other: one of them has to be left.
    func testRowsThatGoIntoEachOtherAreNotBothDeleted() async throws {
        let folder = LibrarySource(name: "Music", rootPath: "/M")
        let db = try LibraryDatabase(inMemory: true)
        try await db.upsertSource(folder)
        let rows = (0..<4).map { song("/M/0\($0).mp3", "Song", rating: 0, seconds: 200, in: folder) }
        try await db.upsertTracks(rows)
        try await db.mergeTracks([rows[0].id: rows[1].id, rows[1].id: rows[0].id, rows[2].id: rows[3].id])
        let left = try await db.fetchAllTracks()
        XCTAssertEqual(Set(left.map(\.id)), [rows[0].id, rows[1].id, rows[3].id])
    }

    /// A WAV file has no tags: its names are only known from the player it was imported from. Moved to another drive, the song
    /// comes in as a new one without names and takes over the old row.
    func testNamesOfAFileWithoutTagsGoAlongToItsNewPlace() async throws {
        let database = try LibraryDatabase.inMemory()
        let old = Track(filePath: "/A/01.wav", fileSize: 500, format: .wav, title: "Named", artists: ["Singer"], album: "Album", trackNumber: 3)
        let new = Track(filePath: "/B/01.wav", fileSize: 500, format: .wav, title: "", artists: [], album: "")
        let otherFile = Track(filePath: "/B/02.wav", fileSize: 700, format: .wav, title: "", artists: [], album: "")
        let another = Track(filePath: "/A/02.wav", fileSize: 600, format: .wav, title: "Not this", artists: ["Nobody"], album: "")
        try await database.upsertTracks([old, new, otherFile, another])
        try await database.mergeTracks([old.id: new.id, another.id: otherFile.id])
        let songs = try await database.fetchAllTracks().sorted { $0.filePath < $1.filePath }
        XCTAssertEqual(songs.map(\.id), [new.id, otherFile.id])
        XCTAssertEqual([songs[0].title, songs[0].artistDisplay, songs[0].album], ["Named", "Singer", "Album"])
        XCTAssertEqual(songs[0].trackNumber, 3)
        XCTAssertEqual(songs[1].title, "", "Another file says itself what it is called")
    }
}
