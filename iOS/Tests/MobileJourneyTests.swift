import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Days with a music library that do not go as planned: a drive that comes back elsewhere, a phone that is locked, a
/// heart in the middle of an import.
final class MobileJourneyTests: XCTestCase {
    private var folder: URL!
    private var music: URL!
    private var database: LibraryDatabase!
    private var links: LinkedFoldersStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepJourney-\(UUID().uuidString)", isDirectory: true)
        music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
        links = LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    @MainActor
    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: music,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: links
        )
    }

    /// A short tone. Every `pitch` is another song.
    @discardableResult
    private func writeTone(_ name: String, pitch: Double, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<(rate / 4) {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        let url = directory.appendingPathComponent(name)
        try file.write(to: url)
        return url
    }

    // MARK: - Hearts and ratings while something else works on the same songs

    func testAChangeOfManySongsStartsFromWhatTheLibraryHoldsNow() async throws {
        var first = Track(filePath: "/music/one.flac", title: "One")
        first.lyricsPlain = "Words"
        let second = Track(filePath: "/music/two.flac", title: "Two")
        try await database.upsertTracks([first, second])
        try await database.setLoved(trackID: first.id, isLoved: true)
        let firstID = first.id
        let changed = try await database.changeMobileTracks([first.id, second.id]) { track in
            guard track.id == firstID else { return false }
            track.isOffline = true
            return true
        }
        XCTAssertEqual(changed.map(\.id), [first.id])
        let row = try await database.fetchTrack(id: first.id)
        XCTAssertEqual(row?.isOffline, true)
        XCTAssertEqual(row?.isLoved, true)
        XCTAssertEqual(row?.lyricsPlain, "Words", "Lyrics are left out of the quick read, and must stay")
        let other = try await database.fetchTrack(id: second.id)
        XCTAssertEqual(other?.isOffline, false)
    }
}
