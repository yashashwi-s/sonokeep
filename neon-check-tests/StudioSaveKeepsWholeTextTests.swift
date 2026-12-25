import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For numbers 76 and 77.
/// What the Sync Studio saves must be what SonoKeep shows afterwards, and must not hide text that was not timed yet.
@MainActor
final class StudioSaveKeepsWholeTextTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioWholeText-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        await state?.database.close()
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// Fails at 4a0365c5: the two lines without a time disappear from the plain lyrics.
    /// The saving function only gets the timed lines today. If the repair hands it the whole text in an argument of its own, pass
    /// `lines.map(\.text).joined(separator: "\n")` here too, or this test stays red although the repair is right.
    func testLinesWithoutATimeStayInThePlainLyrics() async throws {
        state.preferences.tagWritePolicy = .neverModifyFiles
        let song = try await addSong("half-timed")
        let text = URL(fileURLWithPath: song.filePath).deletingPathExtension().appendingPathExtension("txt")
        try "First line\nSecond line\nThird line".write(to: text, atomically: true, encoding: .utf8)
        let before = await state.loadLyrics(for: song)
        XCTAssertEqual(before.plainText?.contains("Third line"), true)

        // The studio with only the first line stamped.
        var lines = LRCBuilderEngine.parseLines(from: try XCTUnwrap(before.plainText))
        XCTAssertEqual(lines.count, 3)
        LRCBuilderEngine.stamp(lines: &lines, index: 0, atSeconds: 1.5)
        let saved = await state.saveSyncedLyricsToLibrary(LRCBuilderEngine.renderLRC(lines: lines), for: song)
        XCTAssertTrue(saved)

        let after = await state.loadLyrics(for: song)
        XCTAssertEqual(after.plainText?.contains("First line"), true)
        XCTAssertEqual(after.plainText?.contains("Third line"), true, "Lines without a time are gone: \(after.plainText ?? "nothing")")
    }

    /// Older than the Neon work, and reached by every song that 4a0365c5 saved in the library.
    /// The studio, with writing allowed, saves only the `.lrc`. The loader then prefers the old times in the library.
    /// This test calls only the writer of the file. If the repair is made in the studio itself, put both steps into one function of
    /// `AppState` and call that here, or this test stays red although the repair is right.
    func testNewTimesSavedBesideTheSongAreTheOnesShown() async throws {
        state.preferences.tagWritePolicy = .neverModifyFiles
        let song = try await addSong("timed-twice")
        let first = LRCBuilderEngine.renderLRC(lines: [LRCSyncLine(text: "Hello", timestampSeconds: 10)])
        let saved = await state.saveSyncedLyricsToLibrary(first, for: song)
        XCTAssertTrue(saved)

        state.preferences.tagWritePolicy = .canWriteTags
        try LRCBuilderEngine.saveSidecarLRC(
            lines: [LRCSyncLine(text: "Hello", timestampSeconds: 12)],
            forAudioURL: URL(fileURLWithPath: song.filePath),
            policy: state.preferences.tagWritePolicy
        )

        let loaded = await state.loadLyrics(for: song)
        let shown = LyricsManager.parseLRC(loaded.syncedLRC ?? "").lines
        XCTAssertEqual(shown.first?.timestampSeconds ?? -1, 12, accuracy: 0.011, "The corrected times were saved but are not shown")
    }

    private func addSong(_ name: String) async throws -> Track {
        let url = folder.appendingPathComponent("\(name).wav")
        try Data("no lyrics in here".utf8).write(to: url)
        let song = Track(filePath: url.path, format: .wav, durationSeconds: 60, title: name)
        try await state.database.upsertTrack(song)
        await state.reloadTracksFromDatabase()
        return song
    }
}
