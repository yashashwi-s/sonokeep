import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

final class UIV2ShellIntegrationTests: XCTestCase {

    // MARK: - 1. Integrity Search Tokens & Smart Playlist Field

    func testIntegritySearchTokensParseAndMatch() {
        let verifiedHiRes = Track(
            filePath: "/music/hires.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: true,
            title: "True 96k",
            spectralVerdict: SpectralVerdict.verifiedHiRes.rawValue,
            effectiveCutoffHz: 44_000
        )
        let verifiedLossless = Track(
            filePath: "/music/cd.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: true,
            title: "True CD",
            spectralVerdict: SpectralVerdict.verifiedLossless.rawValue,
            effectiveCutoffHz: 21_900
        )
        let upsampled = Track(
            filePath: "/music/up.flac",
            format: .flac,
            sampleRate: 48_000,
            bitDepth: 24,
            isLossless: true,
            title: "Upsampled 44 to 48",
            spectralVerdict: SpectralVerdict.upsampled44to48.rawValue,
            effectiveCutoffHz: 22_000
        )
        let fakeHiRes = Track(
            filePath: "/music/fakehires.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: true,
            title: "Fake 96k",
            spectralVerdict: SpectralVerdict.fakeHiRes.rawValue,
            effectiveCutoffHz: 21_800
        )
        let fakeLossless = Track(
            filePath: "/music/transcode.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: true,
            title: "MP3 in FLAC",
            spectralVerdict: SpectralVerdict.fakeLossless.rawValue,
            effectiveCutoffHz: 16_000
        )
        let all = [verifiedHiRes, verifiedLossless, upsampled, fakeHiRes, fakeLossless]

        let suspectQuery = SearchQueryParser.parse("integrity:suspect")
        let suspectMatches = all.filter { suspectQuery.matches(track: $0) }
        XCTAssertEqual(Set(suspectMatches.map(\.id)), Set([upsampled.id, fakeHiRes.id, fakeLossless.id]))

        let upsampledQuery = SearchQueryParser.parse("integrity:upsampled")
        let upsampledMatches = all.filter { upsampledQuery.matches(track: $0) }
        XCTAssertEqual(Set(upsampledMatches.map(\.id)), Set([upsampled.id, fakeHiRes.id]))

        let lossyQuery = SearchQueryParser.parse("integrity:lossy")
        let lossyMatches = all.filter { lossyQuery.matches(track: $0) }
        XCTAssertEqual(Set(lossyMatches.map(\.id)), Set([fakeLossless.id]))

        let hiResQuery = SearchQueryParser.parse("integrity:hires")
        XCTAssertEqual(all.filter { hiResQuery.matches(track: $0) }.map(\.id), [verifiedHiRes.id])

        let losslessQuery = SearchQueryParser.parse("integrity:lossless")
        XCTAssertEqual(all.filter { losslessQuery.matches(track: $0) }.map(\.id), [verifiedLossless.id])
    }

    func testSmartPlaylistIntegrityFieldEvaluation() {
        let evaluator = SmartPlaylistEvaluator()
        let clean = Track(filePath: "/a.flac", format: .flac, title: "Clean", spectralVerdict: SpectralVerdict.verifiedLossless.rawValue)
        let suspect = Track(filePath: "/b.flac", format: .flac, title: "Suspect", spectralVerdict: SpectralVerdict.fakeLossless.rawValue)
        let upsampled = Track(filePath: "/c.flac", format: .flac, title: "Upsampled", spectralVerdict: SpectralVerdict.upsampled44to48.rawValue)

        let isSuspect = SmartRulePredicate(field: .integrity, op: .equals, value: "suspect")
        XCTAssertFalse(evaluator.matches(predicate: isSuspect, track: clean))
        XCTAssertTrue(evaluator.matches(predicate: isSuspect, track: suspect))
        XCTAssertTrue(evaluator.matches(predicate: isSuspect, track: upsampled))

        let notSuspect = SmartRulePredicate(field: .integrity, op: .notEquals, value: "suspect")
        XCTAssertTrue(evaluator.matches(predicate: notSuspect, track: clean))
        XCTAssertFalse(evaluator.matches(predicate: notSuspect, track: suspect))
    }

    // MARK: - 2. FocusFilterState.hideSuspectFiles

    func testFocusFilterHideSuspectFiles() {
        var filter = FocusFilterState()
        XCTAssertFalse(filter.isActive)

        filter.hideSuspectFiles = true
        XCTAssertTrue(filter.isActive)

        let clean = Track(filePath: "/clean.flac", format: .flac, spectralVerdict: SpectralVerdict.verifiedHiRes.rawValue)
        let unscanned = Track(filePath: "/raw.flac", format: .flac, spectralVerdict: nil)
        let upsampled = Track(filePath: "/up.flac", format: .flac, spectralVerdict: SpectralVerdict.upsampled44to48.rawValue)
        let fakeLossless = Track(filePath: "/fake.flac", format: .flac, spectralVerdict: SpectralVerdict.fakeLossless.rawValue)

        XCTAssertTrue(filter.matches(clean))
        XCTAssertTrue(filter.matches(unscanned))
        XCTAssertFalse(filter.matches(upsampled))
        XCTAssertFalse(filter.matches(fakeLossless))

        let smart = filter.toSmartPlaylist(name: "Verified Only")
        let evaluator = SmartPlaylistEvaluator()
        let result = evaluator.evaluate(smart, tracks: [clean, unscanned, upsampled, fakeLossless])
        XCTAssertEqual(Set(result.map(\.id)), Set([clean.id, unscanned.id]))
    }

    // MARK: - 3. Column Browser Accent & Leading-Article Insensitive Filtering

    func testColumnBrowserTypeToFilterIgnoresAccentsAndArticles() {
        let artists = [
            "The Beatles",
            "A Tribe Called Quest",
            "An Overview on Phenomenal Nature",
            "Björk",
            "Café Tacvba",
            "Miles Davis"
        ]

        XCTAssertEqual(ColumnBrowserFilterEngine.filter(artists, query: "beatles"), ["The Beatles"])
        XCTAssertEqual(ColumnBrowserFilterEngine.filter(artists, query: "tribe"), ["A Tribe Called Quest"])
        XCTAssertEqual(ColumnBrowserFilterEngine.filter(artists, query: "bjork"), ["Björk"])
        XCTAssertEqual(ColumnBrowserFilterEngine.filter(artists, query: "cafe"), ["Café Tacvba"])
        XCTAssertEqual(ColumnBrowserFilterEngine.filter(artists, query: "THE BEAT"), ["The Beatles"])

        // Substring highlight range resolves cleanly inside original string
        let range = ColumnBrowserFilterEngine.matchedRange(in: "The Beatles", query: "beatles")
        XCTAssertNotNil(range)
        if let range {
            XCTAssertEqual(String("The Beatles"[range]), "Beatles")
        }
    }

    // MARK: - 4. Text Size Scaling & Stepping

    func testTextSizeScalingAndNextLargerSmaller() {
        XCTAssertEqual(SKTextSize.compact.bodyFontSize, 11)
        XCTAssertEqual(SKTextSize.compact.tableRowHeight, 20)
        XCTAssertEqual(SKTextSize.standard.bodyFontSize, 13)
        XCTAssertEqual(SKTextSize.standard.tableRowHeight, 24)
        XCTAssertEqual(SKTextSize.large.bodyFontSize, 15)
        XCTAssertEqual(SKTextSize.large.tableRowHeight, 28)
        XCTAssertEqual(SKTextSize.extraLarge.bodyFontSize, 17)
        XCTAssertEqual(SKTextSize.extraLarge.tableRowHeight, 34)

        XCTAssertEqual(SKTextSize.compact.nextLarger, .standard)
        XCTAssertEqual(SKTextSize.standard.nextLarger, .large)
        XCTAssertEqual(SKTextSize.large.nextLarger, .extraLarge)
        XCTAssertEqual(SKTextSize.extraLarge.nextLarger, .extraLarge)

        XCTAssertEqual(SKTextSize.extraLarge.nextSmaller, .large)
        XCTAssertEqual(SKTextSize.large.nextSmaller, .standard)
        XCTAssertEqual(SKTextSize.standard.nextSmaller, .compact)
        XCTAssertEqual(SKTextSize.compact.nextSmaller, .compact)
    }

    // MARK: - 5. Layout Preset Switching

    @MainActor
    func testLayoutPresetSwitchingOnAppState() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonokeep-v2-layout-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(appDataDirectory: tempDir, launchOverrides: LaunchOverrides(suppressOnboarding: true))

        state.applyLayoutPreset(.classic)
        XCTAssertEqual(state.preferences.activeLayoutPreset, .classic)
        XCTAssertFalse(state.showColumnBrowser)
        XCTAssertTrue(state.showInspector)

        state.applyLayoutPreset(.browser)
        XCTAssertEqual(state.preferences.activeLayoutPreset, .browser)
        XCTAssertTrue(state.showColumnBrowser)

        state.applyLayoutPreset(.gallery)
        XCTAssertEqual(state.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(state.destination, .albums)
        XCTAssertFalse(state.showColumnBrowser)
        XCTAssertFalse(state.showInspector)

        state.applyLayoutPreset(.focus)
        XCTAssertEqual(state.preferences.activeLayoutPreset, .focus)
        XCTAssertFalse(state.showColumnBrowser)
        XCTAssertFalse(state.showInspector)

        // Text size stepping via AppState
        state.preferences.textSize = .standard
        state.increaseTextSize()
        XCTAssertEqual(state.preferences.textSize, .large)
        state.decreaseTextSize()
        XCTAssertEqual(state.preferences.textSize, .standard)
    }

    // MARK: - 6. Resume Playback Threshold & Formatting

    func testResumePlaybackThresholdAndFormatting() {
        // Default 15-minute threshold (900 seconds)
        XCTAssertFalse(ResumePlaybackHelper.shouldRememberPosition(durationSeconds: 300, thresholdMinutes: 15))
        XCTAssertTrue(ResumePlaybackHelper.shouldRememberPosition(durationSeconds: 900, thresholdMinutes: 15))
        XCTAssertTrue(ResumePlaybackHelper.shouldRememberPosition(durationSeconds: 3600, thresholdMinutes: 15))
        XCTAssertFalse(ResumePlaybackHelper.shouldRememberPosition(durationSeconds: 3600, thresholdMinutes: 0))

        // Completion clear at >= 95%
        XCTAssertFalse(ResumePlaybackHelper.shouldClearPosition(elapsedSeconds: 900, durationSeconds: 1000))
        XCTAssertTrue(ResumePlaybackHelper.shouldClearPosition(elapsedSeconds: 950, durationSeconds: 1000))

        // Remaining badge format: "◔ MM:SS left"
        let badge = ResumePlaybackHelper.formattedRemainingBadge(
            durationSeconds: 3600,
            resumePositionSeconds: 1070,
            thresholdMinutes: 15
        )
        XCTAssertEqual(badge, "◔ 42:10 left")

        // Short track (< 15 min) produces no resume badge
        XCTAssertNil(
            ResumePlaybackHelper.formattedRemainingBadge(
                durationSeconds: 240,
                resumePositionSeconds: 100,
                thresholdMinutes: 15
            )
        )
    }

    // MARK: - 7. Demo Library Richness for v2 Views

    func testDemoLibraryPopulatesV2Features() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonokeep-v2-demo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let result = try DemoLibraryGenerator().generate(in: tempDir)

        // 1. Varied spectral verdicts (verified hi-res, verified lossless, and upsampled 44->48)
        let verdicts = Set(result.tracks.compactMap { $0.spectralVerdict }.compactMap(SpectralVerdict.init(rawValue:)))
        XCTAssertTrue(verdicts.contains(.verifiedHiRes))
        XCTAssertTrue(verdicts.contains(.verifiedLossless))
        XCTAssertTrue(verdicts.contains(.upsampled44to48))

        // 2. At least one On This Day anniversary today
        let anniversaries = OnThisDayCalculator.anniversaries(from: result.tracks)
        XCTAssertFalse(anniversaries.isEmpty, "Demo library should include an album with today's month/day release date")

        // 3. Varied album types (Studio, Live, EP)
        let albumBuckets = Dictionary(grouping: result.tracks) { "\($0.albumArtistDisplay)|\($0.album)" }
        let presentTypes = Set(AlbumTypeClassifier.presentTypeCounts(for: Array(albumBuckets.values)).map(\.type))
        XCTAssertTrue(presentTypes.contains(.studio))
        XCTAssertTrue(presentTypes.contains(.live))
        XCTAssertTrue(presentTypes.contains(.ep))

        // 4. Long track (>= 16 min) with saved resume position
        let resumableTrack = result.tracks.first {
            ResumePlaybackHelper.shouldResume(
                durationSeconds: $0.effectiveDurationSeconds,
                resumePositionSeconds: $0.resumePositionSeconds,
                thresholdMinutes: 15
            )
        }
        XCTAssertNotNil(resumableTrack)

        // 5. Seeded play_events spanning >= 12 hours for Year in Review unlock (> 10h threshold)
        let totalEventHours = result.playEvents.reduce(0.0) { $0 + $1.durationSeconds } / 3600.0
        XCTAssertGreaterThanOrEqual(totalEventHours, 12.0)
    }

    // MARK: - 8. Zero CD Ripping Controls in PreferencesView (Opus Spec §0.2 & §9.9)

    func testPreferencesViewContainsNoCDRippingControls() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // SonoKeepUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let prefsURL = repoRoot.appendingPathComponent("Sources/SonoKeepUI/Settings/PreferencesView.swift")
        let source = try String(contentsOf: prefsURL, encoding: .utf8)

        XCTAssertFalse(source.contains("CD Ripping & AccurateRip"), "CD Ripping section must be removed from PreferencesView")
        XCTAssertFalse(source.contains("Detect Audio CDs"), "Detect Audio CDs button must be removed from PreferencesView")
        XCTAssertFalse(source.contains("Rip CD"), "Rip CD controls must be removed from PreferencesView")
        XCTAssertFalse(source.contains("CDRipFormat"), "CDRipFormat picker must be removed from PreferencesView")
        XCTAssertFalse(source.contains("Optical Drive"), "Optical Drive UI must be removed from PreferencesView")
        XCTAssertTrue(source.contains("Rip Verification"), "Opt-in Rip Verification pointer should be present")
        XCTAssertTrue(source.contains("SKThemePreset"), "Theme picker should be present in General preferences")
        XCTAssertTrue(source.contains("SKTextSize"), "Text Size picker should be present in General preferences")
    }
}
