import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class LyricsSyncReadOnlyPersistenceTests: XCTestCase {

    func testSaveSyncedLyricsToLibraryPersistsInDBWithoutWritingSidecarOrAudioFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyricsSyncReadOnly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: false)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        // Create a real audio file and record its bytes
        let audioURL = dir.appendingPathComponent("so_what.wav")
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: [36, 0, 0, 0])
        wav.append(Data("WAVEfmt ".utf8))
        wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 2, 0, 0x44, 0xAC, 0, 0, 0x10, 0xB1, 2, 0, 4, 0, 16, 0])
        wav.append(Data("data".utf8))
        wav.append(contentsOf: [0, 0, 0, 0])
        try wav.write(to: audioURL)
        let originalAudioBytes = try Data(contentsOf: audioURL)

        let sidecarURL = LRCBuilderEngine.sidecarLRCURL(forAudioURL: audioURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))

        // 1. Track with existing plain lyrics: plain lyrics must be preserved when synced LRC is saved
        var trackWithPlain = Track(
            filePath: audioURL.path,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 180,
            isLossless: true,
            lyricsPlain: "Existing plain lyrics line",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        trackWithPlain.hasLyricsFlag = true
        try await state.database.upsertTrack(trackWithPlain)
        await state.reloadTracksFromDatabase()

        let renderedLRC = LRCBuilderEngine.renderLRC(
            lines: [
                LRCSyncLine(text: "First timed line", timestampSeconds: 1.5),
                LRCSyncLine(text: "Second timed line", timestampSeconds: 4.25)
            ],
            title: trackWithPlain.displayTitle,
            artist: trackWithPlain.artistDisplay,
            album: trackWithPlain.album
        )

        let saved = await state.saveSyncedLyricsToLibrary(renderedLRC, for: trackWithPlain)
        XCTAssertTrue(saved)

        // Zero files touched on disk: no .lrc sidecar written, audio bytes unchanged
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))
        XCTAssertEqual(try Data(contentsOf: audioURL), originalAudioBytes)

        // Persisted in SQLite (survives closing sheet / switching tracks / relaunching)
        let dbLyrics = try await state.database.fetchLyrics(trackID: trackWithPlain.id)
        XCTAssertEqual(dbLyrics.syncedLRC, renderedLRC.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(dbLyrics.plain, "Existing plain lyrics line")

        // Undoable library-only transaction recorded without modifying disk
        let latestTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertFalse(latestTx.modifiedFilesOnDisk)
        XCTAssertEqual(latestTx.writePolicyAtCommit, .neverModifyFiles)

        // 2. Track without plain lyrics: plain text is derived from synced LRC
        let audio2URL = dir.appendingPathComponent("blue_in_green.wav")
        try wav.write(to: audio2URL)
        let trackWithoutPlain = Track(
            filePath: audio2URL.path,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 120,
            isLossless: true,
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        try await state.database.upsertTrack(trackWithoutPlain)
        await state.reloadTracksFromDatabase()

        let saved2 = await state.saveSyncedLyricsToLibrary(renderedLRC, for: trackWithoutPlain)
        XCTAssertTrue(saved2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: LRCBuilderEngine.sidecarLRCURL(forAudioURL: audio2URL).path))

        let dbLyrics2 = try await state.database.fetchLyrics(trackID: trackWithoutPlain.id)
        XCTAssertEqual(dbLyrics2.syncedLRC, renderedLRC.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertTrue(dbLyrics2.plain?.contains("First timed line") == true)
    }
}
