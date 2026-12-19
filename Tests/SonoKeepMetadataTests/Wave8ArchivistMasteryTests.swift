import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class Wave8ArchivistMasteryTests: XCTestCase {

    // MARK: - 8A: Nested Boolean NOT (RuleMatchMode.none) Smart Playlist Logic

    func testSmartPlaylistNestedNotGroupExcludesMatchingTracks() {
        let jazzHiRes = Track(filePath: "/1.flac", format: .flac, isLossless: true, title: "Blue in Green", genres: ["Jazz"], rating: 90)
        let jazzHoliday = Track(filePath: "/2.flac", format: .flac, isLossless: true, title: "Sleigh Ride", genres: ["Jazz", "Holiday"], rating: 90)
        let jazzLowRated = Track(filePath: "/3.flac", format: .flac, isLossless: true, title: "Outtake", genres: ["Jazz"], rating: 20)
        let rockMP3 = Track(filePath: "/4.mp3", format: .mp3, isLossless: false, title: "Rock", genres: ["Rock"], rating: 100)

        // ALL of [Lossless == true, NONE of [Genre contains Holiday, Rating < 40]]
        let excludeGroup = SmartRuleGroup(
            matchMode: .none,
            children: [
                .predicate(SmartRulePredicate(field: .genre, op: .contains, value: "Holiday")),
                .predicate(SmartRulePredicate(field: .rating, op: .lessThan, value: "40"))
            ]
        )
        let root = SmartRuleGroup(
            matchMode: .all,
            children: [
                .predicate(SmartRulePredicate(field: .isLossless, op: .isTrue)),
                .group(excludeGroup)
            ]
        )
        let playlist = SmartPlaylist(name: "Clean Lossless Jazz", rootGroup: root)
        let evaluator = SmartPlaylistEvaluator()
        let results = evaluator.evaluate(playlist, tracks: [jazzHiRes, jazzHoliday, jazzLowRated, rockMP3])
        XCTAssertEqual(results.map(\.id), [jazzHiRes.id])
    }

    // MARK: - 8B: Batch Audio Integrity Verifier (Read-Only)

    func testAudioIntegrityVerifierDistinguishesValidCorruptAndMissingFilesAndExportsCSV() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Valid 1-second stereo WAV
        let validURL = tempDir.appendingPathComponent("valid.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: validURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buf.frameLength = 44_100
            for i in 0..<44_100 {
                let s = sinf(2 * .pi * 440 * Float(i) / 44_100) * 0.25
                buf.floatChannelData![0][i] = s
                buf.floatChannelData![1][i] = s
            }
            try file.write(from: buf)
        }
        let originalValidBytes = try Data(contentsOf: validURL)

        // 2. Corrupt FLAC with bogus magic header
        let corruptURL = tempDir.appendingPathComponent("corrupt.flac")
        try Data("NOT_A_FLAC_FILE_AT_ALL".utf8).write(to: corruptURL)

        // 3. Missing file
        let missingPath = tempDir.appendingPathComponent("missing.flac").path

        let tValid = Track(filePath: validURL.path, format: .wav, durationSeconds: 1.0, title: "Valid WAV")
        let tCorrupt = Track(filePath: corruptURL.path, format: .flac, durationSeconds: 10.0, title: "Broken FLAC")
        let tMissing = Track(filePath: missingPath, format: .flac, durationSeconds: 10.0, title: "Missing FLAC")

        let resValid = AudioIntegrityVerifier.verify(track: tValid)
        let resCorrupt = AudioIntegrityVerifier.verify(track: tCorrupt)
        let resMissing = AudioIntegrityVerifier.verify(track: tMissing)

        XCTAssertEqual(resValid.status, .verified)
        XCTAssertEqual(resValid.decodedFrames, 44_100)
        XCTAssertEqual(try Data(contentsOf: validURL), originalValidBytes, "Verifier must remain 100% read-only")
        XCTAssertEqual(resCorrupt.status, .corrupt)
        XCTAssertEqual(resMissing.status, .missing)

        let report = AudioIntegrityBatchReport(results: [resValid, resCorrupt, resMissing])
        XCTAssertEqual(report.verifiedCount, 1)
        XCTAssertEqual(report.corruptCount, 1)
        XCTAssertEqual(report.missingCount, 1)

        let csv = report.exportCSV()
        XCTAssertTrue(csv.contains("verified,WAV,Valid WAV"))
        XCTAssertTrue(csv.contains("corrupt,FLAC,Broken FLAC"))
    }

    // MARK: - 8C: Listening Journal Streaks, Day Grouping & CSV/JSON Round-Trip

    func testListeningJournalStreaksDayGroupingAndCSVRoundTrip() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day3 = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 21, minute: 15))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 6, day: 9, hour: 21, minute: 30))!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9, minute: 0))!
        let older = cal.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 14, minute: 0))!

        let entries = [
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Track C", artistDisplay: "Miles Davis", album: "Kind of Blue", playedAt: day3, durationPlayedSeconds: 300),
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Track B", artistDisplay: "Miles Davis", album: "Kind of Blue", playedAt: day2, durationPlayedSeconds: 240),
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Track A", artistDisplay: "Bill Evans", album: "Waltz for Debby", playedAt: day1, durationPlayedSeconds: 200),
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Old Track", artistDisplay: "Coltrane", album: "Blue Train", playedAt: older, durationPlayedSeconds: 180)
        ]

        let summary = ListeningJournalService.summarize(entries, referenceDate: day3, calendar: cal)
        XCTAssertEqual(summary.totalPlays, 4)
        XCTAssertEqual(summary.currentStreakDays, 3)
        XCTAssertEqual(summary.longestStreakDays, 3)
        XCTAssertEqual(summary.peakHourOfDay, 21)
        XCTAssertEqual(summary.topArtist, "Miles Davis")
        XCTAssertEqual(summary.topAlbum, "Kind of Blue")

        let days = ListeningJournalService.groupByDay(entries, calendar: cal)
        XCTAssertEqual(days.count, 4)
        XCTAssertEqual(days.first?.dateKey, "2026-06-10")

        let csv = ListeningJournalService.exportCSV(entries)
        let imported = ListeningJournalService.importCSV(csv)
        XCTAssertEqual(imported.count, 4)
        XCTAssertEqual(imported[0].trackTitle, "Track C")
        XCTAssertEqual(imported[0].artistDisplay, "Miles Davis")

        let jsonData = try ListeningJournalService.exportJSON(entries)
        XCTAssertFalse(jsonData.isEmpty)

        // Wave F1 Regression: RFC 4180 multiline quoted CSV titles, skipped play counts, and uncapped DB history (>400 rows).
        let multilineEntries = [
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Two\nLines, \"Quoted\"", artistDisplay: "Artist, Jr.", album: "Line 1\nLine 2", playedAt: day3, durationPlayedSeconds: 185.5, completed: true),
            PlayHistoryEntry(trackID: UUID(), trackTitle: "Skipped Song", artistDisplay: "Artist", album: "Album", playedAt: day2, durationPlayedSeconds: 12.0, completed: false)
        ]
        let multiSummary = ListeningJournalService.summarize(multilineEntries, referenceDate: day3, calendar: cal)
        XCTAssertEqual(multiSummary.totalPlays, 2)
        XCTAssertEqual(multiSummary.completedPlays, 1)
        XCTAssertEqual(multiSummary.skippedPlays, 1)

        let multiCSV = ListeningJournalService.exportCSV(multilineEntries)
        let roundTripped = ListeningJournalService.importCSV(multiCSV)
        XCTAssertEqual(roundTripped.count, 2)
        XCTAssertEqual(roundTripped[0].trackTitle, "Two\nLines, \"Quoted\"")
        XCTAssertEqual(roundTripped[0].artistDisplay, "Artist, Jr.")
        XCTAssertEqual(roundTripped[0].album, "Line 1\nLine 2")
        XCTAssertTrue(roundTripped[0].completed)
        XCTAssertFalse(roundTripped[1].completed)

        let db = try LibraryDatabase.inMemory()
        for idx in 0..<425 {
            try await db.insertPlayHistoryEntry(PlayHistoryEntry(
                trackID: UUID(),
                trackTitle: "History Track \(idx)",
                artistDisplay: "Archivist",
                album: "Complete Archive",
                playedAt: day1.addingTimeInterval(Double(idx)),
                durationPlayedSeconds: 60,
                completed: idx.isMultiple(of: 2)
            ))
        }
        let allHistory = try await db.fetchAllPlayHistory()
        XCTAssertEqual(allHistory.count, 425, "fetchAllPlayHistory must not silently truncate at 200 or 400 rows")
    }
}
