import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// The notes live in a file beside the library. A backup is one file, and on a new Mac it is all there is.
final class AlbumNotesInBackupTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func holdsNotes(_ library: URL) -> Bool {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(library.path, &handle) == SQLITE_OK else { return false }
        return sqlite3_exec(handle, "SELECT notes FROM backup_album_notes;", nil, nil, nil) == SQLITE_OK
    }

    func testABackupBringsTheAlbumNotesAlong() async throws {
        let url = folder.appendingPathComponent("library.sqlite")
        let notesFile = folder.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        let notes = LocalAlbumNotesStore(storageURL: notesFile)
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        try await notes.save(albumKey: "a|one", albumTitle: "One", albumArtist: "A", note: "Bought in Lisbon 🇵🇹", updatedAt: day)
        try await notes.save(albumKey: "a|two", albumTitle: "Two", albumArtist: "A", note: "Old text", updatedAt: day)
        let db = try LibraryDatabase(url: url)
        let slow = folder.appendingPathComponent("slow.sqlite"), quick = folder.appendingPathComponent("quick.sqlite")
        try await db.createBackup(to: slow)
        try LibraryDatabase.copyLibraryFile(at: url, to: quick)
        XCTAssertFalse(holdsNotes(url), "Only the copy changes")

        for (name, backup) in [("slow", slow), ("quick", quick)] {
            XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: backup))
            XCTAssertTrue(holdsNotes(backup))
            // As on a new Mac: the backup and nothing else.
            let new = folder.appendingPathComponent("New \(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
            let library = new.appendingPathComponent("library.sqlite")
            try FileManager.default.copyItem(at: backup, to: library)
            let file = new.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
            try LocalAlbumNotesStore.writeNotes(
                ofBackup: LibraryDatabase.takeAlbumNotes(outOf: library), andOf: folder.appendingPathComponent("none.json"), to: file
            )
            let restored = await LocalAlbumNotesStore(storageURL: file).allNotes()
            XCTAssertEqual(restored.map(\.note), ["Bought in Lisbon 🇵🇹", "Old text"], name)
            XCTAssertFalse(holdsNotes(library), "Notes left in the library would grow old there")
        }

        // On the same Mac what was written after the backup stays.
        try await notes.save(albumKey: "a|two", albumTitle: "Two", albumArtist: "A", note: "New text", updatedAt: day.addingTimeInterval(60))
        try await notes.save(albumKey: "a|three", albumTitle: "Three", albumArtist: "A", note: "Later", updatedAt: day.addingTimeInterval(60))
        try await notes.delete(forKey: "a|one")
        let both = folder.appendingPathComponent("both.json")
        try LocalAlbumNotesStore.writeNotes(ofBackup: LibraryDatabase.takeAlbumNotes(outOf: quick), andOf: notesFile, to: both)
        let joined = await LocalAlbumNotesStore(storageURL: both).allNotes()
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: joined.map { ($0.albumKey, $0.note) }), [
            "a|one": "Bought in Lisbon 🇵🇹", "a|two": "New text", "a|three": "Later",
        ])
        await db.close()
    }

    func testABackupWithoutNotesTakesThoseOfToday() throws {
        let today = folder.appendingPathComponent("today.json"), file = folder.appendingPathComponent("new.json")
        try LocalAlbumNotesStore.writeNotes(ofBackup: nil, andOf: today, to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("no notes".utf8).write(to: today)
        try LocalAlbumNotesStore.writeNotes(ofBackup: nil, andOf: today, to: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("no notes".utf8), "A file that can't be read stays for a rescue")
    }
}
