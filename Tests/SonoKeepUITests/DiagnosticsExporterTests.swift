import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class DiagnosticsExporterTests: XCTestCase {
    func testReportContainsOnlyTechnicalEnvironmentDetailsAndZeroPII() async throws {
        let appState = AppState(inMemory: true)
        await appState.ensureBootstrapped()

        let secretArtist = "SecretJazzQuartetXYZ"
        let secretAlbum = "MidnightSessionPrivate"
        let secretTitle = "HiddenTrackTitle999"
        let secretPath = "/Users/privateuser/Music/SecretVault/01_HiddenTrackTitle999.flac"

        let source = LibrarySource(
            name: "PrivateNASMusicVault",
            rootPath: "/Volumes/PrivateNAS/MusicVault",
            isOnline: true
        )
        let track = Track(
            sourceID: source.id,
            filePath: secretPath,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 245,
            title: secretTitle,
            artists: [secretArtist],
            album: secretAlbum,
            albumArtists: [secretArtist]
        )
        try await appState.database.upsertSource(source)
        try await appState.database.upsertTrack(track)
        appState.sources = [source]
        await appState.reloadTracksFromDatabase()

        // Simulate a Bluetooth device whose name contains a username/possessive
        appState.activeOutputDevice = AudioDeviceInfo(
            deviceID: 42,
            uid: "bt-device-uid",
            name: "\(NSUserName())'s AirPods Max",
            manufacturer: "Apple",
            transportType: .bluetooth,
            nominalSampleRate: 48_000,
            outputChannels: 2,
            supportsHogMode: false,
            isDefault: true
        )
        appState.outputDevices = [appState.activeOutputDevice!]

        let fixedDate = Date(timeIntervalSince1970: 1_775_000_000)
        let report = DiagnosticsExporter.buildReport(from: appState, now: fixedDate)

        // Technical sections must be present
        XCTAssertTrue(report.contains("SonoKeep Local Diagnostics Report"))
        XCTAssertTrue(report.contains("SQLite Schema Version: \(LibraryDatabase.currentSchemaVersion)"))
        XCTAssertTrue(report.contains("File Safety Mode: Library Only"))
        XCTAssertTrue(report.contains("Track Count: 1"))
        XCTAssertTrue(report.contains("Source Count: 1"))
        XCTAssertTrue(report.contains("CPU Architecture:"))
        XCTAssertTrue(report.contains("Physical Memory:"))
        #if MAC_APP_STORE
        XCTAssertTrue(report.contains("Distribution: Mac App Store (13 native formats)"))
        XCTAssertFalse(report.contains("FFmpeg Configured:"))
        #else
        XCTAssertTrue(report.contains("FFmpeg Configured:"))
        #endif
        XCTAssertTrue(report.contains("Nominal Sample Rate: 48000 Hz"))

        // Strict privacy guarantee: zero paths, filenames, titles, artists, source names, or usernames
        XCTAssertFalse(report.contains("/Users/"))
        XCTAssertFalse(report.contains("/Volumes/"))
        XCTAssertFalse(report.contains(".flac"))
        XCTAssertFalse(report.contains("library.sqlite"))
        XCTAssertFalse(report.contains(secretTitle))
        XCTAssertFalse(report.contains(secretArtist))
        XCTAssertFalse(report.contains(secretAlbum))
        XCTAssertFalse(report.contains("PrivateNASMusicVault"))
        XCTAssertFalse(report.contains("AirPods"))
        if NSUserName().count >= 2 {
            XCTAssertFalse(report.lowercased().contains(NSUserName().lowercased()))
        }
        XCTAssertTrue(report.contains("Active Output Device: Redacted (Bluetooth)"))
    }

    func testDefaultFilenameMatchesDateFormat() {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = 2026
        comps.month = 12
        comps.day = 6
        let date = comps.date!
        XCTAssertEqual(DiagnosticsExporter.defaultFilename(for: date), "SonoKeep-Diagnostics-2026-12-06.txt")
    }

    func testExternalFFmpegBookmarkStoreRoundTripAndClear() throws {
        let suiteName = "audio.sonokeep.tests.ffmpegbookmark.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempExec = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonokeep-mock-ffmpeg-\(UUID().uuidString)")
        try "#!/bin/sh\nexit 0\n".write(to: tempExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempExec.path)
        defer { try? FileManager.default.removeItem(at: tempExec) }

        let store = ExternalFFmpegBookmarkStore(defaults: defaults)
        XCTAssertNil(store.resolvedFFmpegURL)
        XCTAssertFalse(store.hasUserSelectedFFmpeg)

        #if MAC_APP_STORE
        XCTAssertThrowsError(try store.setCustomFFmpeg(url: tempExec))
        XCTAssertNil(store.resolvedFFmpegURL)
        XCTAssertFalse(store.hasUserSelectedFFmpeg)
        #else
        let saved = try store.setCustomFFmpeg(url: tempExec)
        XCTAssertEqual(saved.standardizedFileURL.path, tempExec.standardizedFileURL.path)
        XCTAssertTrue(store.hasUserSelectedFFmpeg)

        // Fresh instance restores from persisted bookmark data
        let restoredStore = ExternalFFmpegBookmarkStore(defaults: defaults)
        let restoredURL = restoredStore.restoreBookmarkIfPresent()
        XCTAssertEqual(restoredURL?.standardizedFileURL.path, tempExec.standardizedFileURL.path)
        XCTAssertTrue(restoredStore.hasUserSelectedFFmpeg)

        restoredStore.clearCustomFFmpeg()
        XCTAssertNil(restoredStore.resolvedFFmpegURL)
        XCTAssertFalse(restoredStore.hasUserSelectedFFmpeg)
        #endif
    }
}
