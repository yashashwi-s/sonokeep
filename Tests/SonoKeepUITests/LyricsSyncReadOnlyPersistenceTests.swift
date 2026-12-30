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

    func testLinesWithoutATimeStayInThePlainLyrics() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioWholeText-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        // 1. Existing .txt sidecar beside song: even without explicit plainText argument, untimed lines stay intact
        let url = folder.appendingPathComponent("half-timed.wav")
        try Data("no lyrics in here".utf8).write(to: url)
        let song = Track(filePath: url.path, format: .wav, durationSeconds: 60, title: "half-timed")
        try await state.database.upsertTrack(song)
        await state.reloadTracksFromDatabase()

        let textURL = url.deletingPathExtension().appendingPathExtension("txt")
        try "First line\nSecond line\nThird line".write(to: textURL, atomically: true, encoding: .utf8)
        let before = await state.loadLyrics(for: song)
        XCTAssertEqual(before.plainText?.contains("Third line"), true)

        var lines = LRCBuilderEngine.parseLines(from: try XCTUnwrap(before.plainText))
        XCTAssertEqual(lines.count, 3)
        LRCBuilderEngine.stamp(lines: &lines, index: 0, atSeconds: 1.5)
        let saved = await state.saveSyncedLyricsToLibrary(LRCBuilderEngine.renderLRC(lines: lines), for: song)
        XCTAssertTrue(saved)

        let after = await state.loadLyrics(for: song)
        XCTAssertEqual(after.plainText?.contains("First line"), true)
        XCTAssertEqual(after.plainText?.contains("Third line"), true, "Lines without a time are gone: \(after.plainText ?? "nothing")")

        // 2. Pasted lyrics with no .txt sidecar: passing plainText from the studio preserves untimed lines too
        let url2 = folder.appendingPathComponent("pasted-half-timed.wav")
        try Data("no lyrics in here".utf8).write(to: url2)
        let song2 = Track(filePath: url2.path, format: .wav, durationSeconds: 60, title: "pasted-half-timed")
        try await state.database.upsertTrack(song2)
        await state.reloadTracksFromDatabase()

        var pastedLines = LRCBuilderEngine.parseLines(from: "Alpha line\nBeta line\nGamma line")
        LRCBuilderEngine.stamp(lines: &pastedLines, index: 0, atSeconds: 2.0)
        let allPlainText = pastedLines.map(\.text).joined(separator: "\n")
        let saved2 = await state.saveSyncedLyricsToLibrary(
            LRCBuilderEngine.renderLRC(lines: pastedLines),
            plainText: allPlainText,
            for: song2
        )
        XCTAssertTrue(saved2)

        let after2 = await state.loadLyrics(for: song2)
        XCTAssertEqual(after2.plainText?.contains("Alpha line"), true)
        XCTAssertEqual(after2.plainText?.contains("Gamma line"), true)
        await state.database.close()
    }

    /// The editor of the inspector said "Lyrics Sidecar Saved", and the old plain text came back.
    func testPlainLyricsCorrectedBesideTimedOnesAreKept() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CorrectedPlain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .canWriteTags
        let url = folder.appendingPathComponent("corrected.wav")
        try Data("no lyrics in here".utf8).write(to: url)
        var song = Track(filePath: url.path, format: .wav, durationSeconds: 60, title: "corrected")
        song.lyricsPlain = "Helo world"
        song.lyricsSyncedLRC = "[00:10.00]Hello world"
        try await state.database.upsertTrack(song)
        await state.reloadTracksFromDatabase()

        let corrected = LyricsData(plainText: "Hello world", syncedLRC: "[00:10.00]Hello world")
        let saved = try await state.saveSidecarAndLibraryLyrics(corrected, for: song, replacingPlainText: true)
        XCTAssertTrue(saved.isInLibrary)
        XCTAssertEqual(saved.file.pathExtension, "lrc")
        let shown = await state.loadLyrics(for: song)
        XCTAssertEqual(shown.plainText, "Hello world")
        XCTAssertEqual(shown.syncedLRC, "[00:10.00]Hello world")

        // Timed lyrics replaced by text without times: the old ones stayed in the library and were shown instead.
        try FileManager.default.removeItem(at: saved.file)
        let untimed = try await state.saveSidecarAndLibraryLyrics(
            LyricsManager.untimedAsPlain(LyricsData(syncedLRC: "Other words")), for: song, replacingPlainText: true
        )
        XCTAssertEqual(untimed.file.pathExtension, "txt")
        let replaced = await state.loadLyrics(for: song)
        XCTAssertEqual(replaced.plainText, "Other words")
        XCTAssertNil(replaced.syncedLRC)

        // A song that is gone meanwhile: the file is written, but nobody may say that the library has the text.
        let gone = Track(filePath: folder.appendingPathComponent("gone.wav").path, format: .wav, title: "gone")
        let notSaved = try await state.saveSidecarAndLibraryLyrics(corrected, for: gone, replacingPlainText: true)
        XCTAssertFalse(notSaved.isInLibrary)
        await state.database.close()
    }

    /// "Erase Lyrics" with files that are never changed: the words came back from the file as soon as the song was shown again.
    func testLyricsErasedInTheLibraryDoNotComeBackFromTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ErasedLyrics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        let url = folder.appendingPathComponent("erased.wav")
        try Data("no lyrics in here".utf8).write(to: url)
        try "From the file".write(to: folder.appendingPathComponent("erased.txt"), atomically: true, encoding: .utf8)
        var song = Track(filePath: url.path, format: .wav, durationSeconds: 60, title: "erased")
        song.lyricsPlain = "From the library"
        try await state.database.upsertTrack(song)
        await state.reloadTracksFromDatabase()
        let before = await state.loadLyrics(for: song)
        XCTAssertEqual(before.plainText, "From the library")

        let row = try await state.database.fetchTrack(id: song.id)
        var erased = try XCTUnwrap(row)
        erased.lyricsPlain = nil
        erased.lyricsSyncedLRC = nil
        erased.hasLyricsFlag = false
        let isSaved = await state.commitTagEdits(updatedTracks: [erased], operationName: "Erase")
        XCTAssertTrue(isSaved)
        let after = await state.loadLyrics(for: song)
        XCTAssertTrue(after.isEmpty, "Came back: \(after.plainText ?? "")")

        let transaction = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Erase" })
        let isUndone = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isUndone)
        let undone = await state.loadLyrics(for: song)
        XCTAssertEqual(undone.plainText, "From the library")
        await state.database.close()
    }

    func testNewTimesSavedBesideTheSongAreTheOnesShown() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioSidecarSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()

        state.preferences.tagWritePolicy = .neverModifyFiles
        let url = folder.appendingPathComponent("timed-twice.wav")
        try Data("no lyrics in here".utf8).write(to: url)
        let song = Track(filePath: url.path, format: .wav, durationSeconds: 60, title: "timed-twice")
        try await state.database.upsertTrack(song)
        await state.reloadTracksFromDatabase()

        let first = LRCBuilderEngine.renderLRC(lines: [LRCSyncLine(text: "Hello", timestampSeconds: 10)])
        let saved = await state.saveSyncedLyricsToLibrary(first, for: song)
        XCTAssertTrue(saved)

        // Refused in read-only mode without touching disk
        let second = LRCBuilderEngine.renderLRC(lines: [LRCSyncLine(text: "Hello", timestampSeconds: 12)])
        do {
            _ = try await state.saveSidecarAndLibraryLyrics(LyricsData(syncedLRC: second), for: song)
            XCTFail("Expected readOnlyPolicyViolation in read-only mode")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: LRCBuilderEngine.sidecarLRCURL(forAudioURL: url).path))
        }

        // Switching to writable mode and saving sidecar updates BOTH disk .lrc and library DB
        state.preferences.tagWritePolicy = .canWriteTags
        let written = try await state.saveSidecarAndLibraryLyrics(
            LyricsData(plainText: "Hello", syncedLRC: second),
            for: song
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.file.path))
        XCTAssertTrue(written.isInLibrary)

        let loaded = await state.loadLyrics(for: song)
        let shown = LyricsManager.parseLRC(loaded.syncedLRC ?? "").lines
        XCTAssertEqual(shown.first?.timestampSeconds ?? -1, 12, accuracy: 0.011, "The corrected times were saved but are not shown")

        // Switching back to read-only mode and updating in DB still takes precedence over stale disk sidecar
        state.preferences.tagWritePolicy = .neverModifyFiles
        let third = LRCBuilderEngine.renderLRC(lines: [LRCSyncLine(text: "Hello", timestampSeconds: 15)])
        let savedReadOnly = await state.saveSyncedLyricsToLibrary(third, for: song)
        XCTAssertTrue(savedReadOnly)

        let loadedReadOnly = await state.loadLyrics(for: song)
        let shownReadOnly = LyricsManager.parseLRC(loadedReadOnly.syncedLRC ?? "").lines
        XCTAssertEqual(shownReadOnly.first?.timestampSeconds ?? -1, 15, accuracy: 0.011)
        await state.database.close()
    }
}
