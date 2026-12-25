import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For ba1281ce on `claude/neon-speed-wip-launch-lists`.
final class NeonAlbumNotesAwayTests: XCTestCase {
    /// The notes are read at the first question now, no longer at the start. A folder that is away in that moment
    /// (a drive that was pulled out) must not count as "no notes", or the next saved note replaces all others.
    func testNotesOfADriveThatWasAwayAtTheFirstQuestionSurviveTheNextSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNotesAway-\(UUID().uuidString)", isDirectory: true)
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let away = root.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = library.appendingPathComponent("album-notes.json")

        let earlier = LocalAlbumNotesStore(storageURL: file)
        try await earlier.save(albumKey: "a|one", albumTitle: "One", albumArtist: "A", note: "Bought in Kyoto")

        // The app starts with the drive connected, then the drive goes away and an album is opened.
        let store = LocalAlbumNotesStore(storageURL: file)
        try FileManager.default.moveItem(at: library, to: away)
        _ = await store.note(forKey: "a|two")

        // The drive is back and a note is written.
        try FileManager.default.moveItem(at: away, to: library)
        try await store.save(albumKey: "a|two", albumTitle: "Two", albumArtist: "A", note: "New")

        let afterwards = await LocalAlbumNotesStore(storageURL: file).allNotes().map(\.albumKey)
        XCTAssertEqual(Set(afterwards), ["a|one", "a|two"], "Saving one note must not delete the others")
    }
}
