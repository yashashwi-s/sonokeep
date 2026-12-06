import XCTest
import Foundation
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

final class UIV2InboxIntegrityTests: XCTestCase {

    // MARK: - 1. Rule-Based Organization Editor (Preview, Collisions, Sanitization, >255-char Path)

    func testRuleEngineTokenTranslationAndThreeTrackPreview() {
        let root = URL(fileURLWithPath: "/Users/test/Music", isDirectory: true)
        let samples = OrganizationRuleEngine.samplePreviewTracks()
        let rule = "{albumartist}/{year} - {album}/{disc}{track:02} {title}"

        let backend = OrganizationRuleEngine.toBackendPattern(rule)
        XCTAssertEqual(backend, "%albumartist%/%year% - %album%/%disc%%track:02d% %title%")

        let eval = OrganizationRuleEngine.evaluate(rule: rule, tracks: samples, rootDirectory: root)
        XCTAssertEqual(eval.items.count, 3)
        XCTAssertEqual(eval.collisionCount, 0)
        XCTAssertTrue(eval.sanitizationWarnings.isEmpty)
        XCTAssertTrue(eval.longPathWarnings.isEmpty)
        XCTAssertEqual(
            eval.items[0].relativeDestinationPath,
            "Radiohead/2000 - Kid A/01 Everything In Its Right Place.flac"
        )
    }

    func testRuleEngineDetectsCollisionsSanitizationAndLongPaths() {
        let root = URL(fileURLWithPath: "/Users/test/Music", isDirectory: true)

        // Two tracks mapping to the same destination -> collision warning
        let t1 = Track(
            filePath: "/Downloads/a.flac",
            format: .flac,
            isLossless: true,
            title: "Same Title",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"],
            trackNumber: 1,
            year: 2024
        )
        let t2 = Track(
            filePath: "/Downloads/b.flac",
            format: .flac,
            isLossless: true,
            title: "Same Title",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"],
            trackNumber: 1,
            year: 2024
        )

        // Track with unsafe characters for FAT32/macOS -> sanitization warning
        let tUnsafe = Track(
            filePath: "/Downloads/c.flac",
            format: .flac,
            isLossless: true,
            title: "What? A:B*C",
            artists: ["Artist"],
            album: "Album/Live",
            albumArtists: ["Artist"],
            trackNumber: 2,
            year: 2024
        )

        // Track producing a >255-character destination path -> long path warning
        let longAlbum = String(repeating: "Symphony ", count: 16).trimmingCharacters(in: .whitespaces)
        let longTitle = String(repeating: "Movement ", count: 16).trimmingCharacters(in: .whitespaces)
        let tLong = Track(
            filePath: "/Downloads/d.flac",
            format: .flac,
            isLossless: true,
            title: longTitle,
            artists: ["Orchestra of Very Long Names"],
            album: longAlbum,
            albumArtists: ["Orchestra of Very Long Names"],
            trackNumber: 3,
            year: 2024
        )

        let eval = OrganizationRuleEngine.evaluate(
            rule: "{albumartist}/{year} - {album}/{track:02} {title}",
            tracks: [t1, t2, tUnsafe, tLong],
            rootDirectory: root,
            fat32Safe: true
        )

        XCTAssertEqual(eval.collisionCount, 1, "Second identical track should trigger a collision warning")
        XCTAssertTrue(eval.items[1].hasCollision)
        XCTAssertFalse(eval.sanitizationWarnings.isEmpty, "Unsafe chars (?, :, *, /) should produce orange sanitization warnings")
        XCTAssertFalse(eval.items[2].sanitizedCharacters.isEmpty)
        XCTAssertFalse(eval.longPathWarnings.isEmpty, "Path > 255 characters should produce a long-path warning")
        XCTAssertTrue(eval.items[3].exceedsMaxPathLength)
        XCTAssertGreaterThan(eval.items[3].pathCharacterCount, OrganizationRuleEngine.maxRecommendedPathLength)
    }

    // MARK: - 2. Spectrogram Overlay Selection (44.1k, 48k, 96k, 192k)

    func testSpectrogramOverlaysFor441k() {
        let lines = SpectrogramOverlayBuilder.overlayLines(
            sampleRateHz: 44_100,
            effectiveCutoffHz: 16_000,
            verdict: .fakeLossless
        )
        let kinds = Set(lines.map(\.kind))
        XCTAssertTrue(kinds.contains(.nyquist))
        XCTAssertFalse(kinds.contains(.ceiling24k), "44.1 kHz file must NOT draw a 24 kHz overlay")
        XCTAssertFalse(kinds.contains(.ceiling2205k), "44.1 kHz file must NOT duplicate 22.05 kHz ceiling when Nyquist is 22.05 kHz")
        XCTAssertTrue(kinds.contains(.lossy195k))
        XCTAssertTrue(kinds.contains(.lossy16k))
        XCTAssertTrue(kinds.contains(.detectedCutoff))
        XCTAssertEqual(lines.first(where: { $0.kind == .nyquist })?.leftLabel, "22.05k")
    }

    func testSpectrogramOverlaysFor48k() {
        let lines = SpectrogramOverlayBuilder.overlayLines(
            sampleRateHz: 48_000,
            effectiveCutoffHz: 22_050,
            verdict: .upsampled44to48
        )
        let kinds = Set(lines.map(\.kind))
        XCTAssertTrue(kinds.contains(.nyquist))
        XCTAssertFalse(kinds.contains(.ceiling24k), "48 kHz file must NOT duplicate 24 kHz ceiling when Nyquist is 24 kHz")
        XCTAssertTrue(kinds.contains(.ceiling2205k), "48 kHz file MUST show 22.05 kHz CD ceiling")
        XCTAssertTrue(kinds.contains(.detectedCutoff))
        XCTAssertEqual(lines.first(where: { $0.kind == .nyquist })?.leftLabel, "24k")
    }

    func testSpectrogramOverlaysFor96kAnd192k() {
        let lines96 = SpectrogramOverlayBuilder.overlayLines(
            sampleRateHz: 96_000,
            effectiveCutoffHz: 21_800,
            verdict: .fakeHiRes
        )
        let kinds96 = Set(lines96.map(\.kind))
        XCTAssertTrue(kinds96.contains(.nyquist))
        XCTAssertTrue(kinds96.contains(.ceiling24k))
        XCTAssertTrue(kinds96.contains(.ceiling2205k))
        XCTAssertTrue(kinds96.contains(.detectedCutoff))
        XCTAssertEqual(lines96.first(where: { $0.kind == .nyquist })?.leftLabel, "48k")

        let lines192 = SpectrogramOverlayBuilder.overlayLines(
            sampleRateHz: 192_000,
            effectiveCutoffHz: 44_000,
            verdict: .verifiedHiRes
        )
        let kinds192 = Set(lines192.map(\.kind))
        XCTAssertTrue(kinds192.contains(.nyquist))
        XCTAssertTrue(kinds192.contains(.ceiling24k))
        XCTAssertTrue(kinds192.contains(.ceiling2205k))
        XCTAssertTrue(kinds192.contains(.detectedCutoff))
        XCTAssertFalse(kinds192.contains(.lossy16k), "Clean 192 kHz verified hi-res should not show lossy 16 kHz line")
        XCTAssertEqual(lines192.first(where: { $0.kind == .nyquist })?.leftLabel, "96k")

        // Verify linear & logarithmic coordinate mapping round-trip
        for scale in SpectrogramFrequencyScale.allCases {
            let yFrac = SpectrogramOverlayBuilder.topDownYFraction(forFrequencyHz: 22_050, nyquistHz: 48_000, scale: scale)
            let roundTripped = SpectrogramOverlayBuilder.frequencyHz(forTopDownYFraction: yFrac, nyquistHz: 48_000, scale: scale)
            XCTAssertEqual(roundTripped, 22_050, accuracy: 25.0)
        }
    }

    // MARK: - 3. Duplicate Quality Matrix Ranking (Genuine 16/44.1 Beats Upsampled 24/96)

    func testDuplicateMatrixGenuine1644BeatsUpsampled2496AndLossy() {
        let genuineCD = Track(
            filePath: "/Music/Radiohead/Kid A/01 Everything.flac",
            fileSize: 32_000_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: true,
            dynamicRangeDR: 12,
            artworkWidth: 1400,
            artworkHeight: 1400,
            hasFrontCover: true,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A",
            albumArtists: ["Radiohead"],
            genres: ["Alternative"],
            trackNumber: 1,
            year: 2000,
            rating: 80,
            playCount: 41,
            spectralVerdict: SpectralVerdict.verifiedLossless.rawValue
        )

        let fakeHiRes2496 = Track(
            filePath: "/Downloads/Kid A/01 Everything 24-96.flac",
            fileSize: 98_000_000,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 12,
            artworkWidth: 600,
            artworkHeight: 600,
            hasFrontCover: true,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A",
            trackNumber: 1,
            spectralVerdict: SpectralVerdict.fakeHiRes.rawValue
        )

        let mp3Copy = Track(
            filePath: "/Old/Kid A/01 Everything.mp3",
            fileSize: 9_000_000,
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            bitrateKbps: 320,
            isLossless: false,
            dynamicRangeDR: 9,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A",
            genres: ["Alternative"],
            trackNumber: 1,
            year: 2000,
            playCount: 12,
            spectralVerdict: SpectralVerdict.lossy.rawValue
        )

        guard let cluster = DuplicateQualityMatrixBuilder.buildCluster(
            tracks: [fakeHiRes2496, mp3Copy, genuineCD]
        ) else {
            XCTFail("Expected non-nil DuplicateMatrixCluster")
            return
        }

        XCTAssertEqual(cluster.recommendedKeepTrackID, genuineCD.id, "Genuine 16/44.1 lossless MUST outrank fake hi-res 24/96")
        XCTAssertEqual(cluster.copies.first?.track.id, genuineCD.id)
        XCTAssertTrue(cluster.copies[0].isBestIntegrity)
        XCTAssertTrue(cluster.copies[0].isBestArtwork)
        XCTAssertTrue(cluster.copies[0].isBestTags)
        XCTAssertFalse(cluster.copies[1].isBestResolution, "Suspect fake hi-res must not be bolded as best resolution")
        XCTAssertFalse(cluster.summaryReason.isEmpty)
        XCTAssertFalse(cluster.summaryReason.contains("—"))
        XCTAssertFalse(cluster.summaryReason.contains("–"))
    }

    // MARK: - 4. Import Wizard Dry-Run State Transitions & Artwork Protection

    func testImportWizardDryRunTransitionsAndArtworkProtection() throws {
        var machine = ImportWizardStateMachine()
        XCTAssertEqual(machine.step, .source)
        XCTAssertFalse(machine.canAdvance, "Cannot advance past Source before selecting a file")
        XCTAssertFalse(machine.overwriteArtworkConsent, "Manual artwork protection must be permanently off")
        XCTAssertTrue(machine.sonoKeepTagsTakePriority)

        // Create a temporary Apple Music plist XML with 1 updated existing track + 1 brand-new track
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("UIV2ImportTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let existingPath = "/Music/Artist/Album/01 Track One.flac"
        let newPath = "/Music/Artist/Album/02 Track Two.flac"
        let plistDict: [String: Any] = [
            "Tracks": [
                "1": [
                    "Track ID": 1,
                    "Name": "Track One",
                    "Artist": "Artist",
                    "Album": "Album",
                    "Rating": 100,
                    "Play Count": 15,
                    "Location": URL(fileURLWithPath: existingPath).absoluteString
                ],
                "2": [
                    "Track ID": 2,
                    "Name": "Track Two",
                    "Artist": "Artist",
                    "Album": "Album",
                    "Rating": 80,
                    "Play Count": 3,
                    "Location": URL(fileURLWithPath: newPath).absoluteString
                ]
            ],
            "Playlists": []
        ]
        let xmlData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        let xmlURL = tmpDir.appendingPathComponent("Library.xml")
        try xmlData.write(to: xmlURL)

        let existingTrack = Track(
            filePath: existingPath,
            format: .flac,
            isLossless: true,
            artworkHash: "manual-art-sha256",
            artworkWidth: 1400,
            artworkHeight: 1400,
            hasFrontCover: true,
            title: "Track One",
            artists: ["Artist"],
            album: "Album",
            rating: 60,
            playCount: 5
        )

        machine.primaryFileURL = xmlURL
        XCTAssertTrue(machine.canAdvance)
        machine.advance()
        XCTAssertEqual(machine.step, .changes)
        XCTAssertFalse(machine.canAdvance, "Cannot advance past Changes until dry-run diff finishes")

        let dryRun = try ImportWizardEngine.runDryRun(
            source: .appleMusic,
            primaryURL: xmlURL,
            existingTracks: [existingTrack],
            options: machine.effectiveIncrementalOptions
        )
        XCTAssertEqual(dryRun.addedTrackCount, 1)
        XCTAssertEqual(dryRun.changedTrackCount, 1)
        XCTAssertEqual(dryRun.removedTrackCount, 0)
        XCTAssertFalse(dryRun.fieldDiffs.isEmpty)
        XCTAssertFalse(machine.effectiveIncrementalOptions.overwriteArtworkConsent)

        machine.dryRunSummary = dryRun
        XCTAssertTrue(machine.canAdvance)
        machine.advance()
        XCTAssertEqual(machine.step, .options)

        // Flip tag priority toggle and verify manual artwork overwrite remains strictly FALSE
        machine.sonoKeepTagsTakePriority = false
        XCTAssertEqual(machine.effectiveConflictPolicy, .preferIncoming)
        XCTAssertFalse(machine.effectiveIncrementalOptions.overwriteArtworkConsent)

        machine.advance()
        XCTAssertEqual(machine.step, .apply)

        // Re-import Changes entry point starts directly on Step 2 (.changes)
        let reimportMachine = ImportWizardStateMachine(
            initialStep: .changes,
            source: .appleMusic,
            primaryFileURL: xmlURL
        )
        XCTAssertEqual(reimportMachine.step, .changes)
    }

    // MARK: - 5. Rip Verification Off-By-Default Guard & Offline EAC/XLD Log Parsing

    func testRipVerificationOffByDefaultGuardAndOfflineLogParsing() {
        // Default preferences and guard MUST be off by default (zero unsolicited network)
        let prefs = AppPreferences()
        XCTAssertFalse(prefs.ripVerificationEnabled, "AccurateRip verification must be OFF by default")

        let guardDefault = RipVerificationGuard()
        XCTAssertFalse(guardDefault.isAccurateRipEnabled)

        // Local EAC log parsing works completely offline while AccurateRip is OFF
        let sampleEACLog = """
        Exact Audio Copy V1.6 from 23. October 2020

        EAC extraction logfile from 12. January 2026, 18:10

        Radiohead / Kid A

        Used drive  : PIONEER  BD-RW   BDR-212M   Adapter: 0  ID: 0
        Read mode   : Secure

        Track  1
             Track quality 100.0 %
             Test CRC A1B2C3D4
             Copy CRC A1B2C3D4
             Accurately ripped (confidence 23)  [11223344]  (AR v2)
             Copy OK

        Track  2
             Track quality 100.0 %
             Test CRC 55667788
             Copy CRC 55667788
             Accurately ripped (confidence 27)  [99AABBCC]  (AR v2)
             Copy OK

        All tracks accurately ripped

        No errors occurred
        """

        let parsed = guardDefault.parseOfflineLog(content: sampleEACLog, fileName: "Kid A.log")
        XCTAssertEqual(parsed.tool, .eac)
        XCTAssertEqual(parsed.tracks.count, 2)
        XCTAssertEqual(parsed.outcome, .accurate(confidence: 23))
        XCTAssertTrue(parsed.isCleanSecureRip)

        // Outcome formatting matches Opus Spec §9.9 with zero em/en dashes
        let accurateText = RipVerificationPresentation.outcomeLabel(for: .accurate(confidence: 23))
        let notFoundText = RipVerificationPresentation.outcomeLabel(for: .notInDatabase)
        let mismatchText = RipVerificationPresentation.outcomeLabel(for: .mismatch(tracks: [4]))

        XCTAssertEqual(accurateText, "✓ Accurate (confidence 23)")
        XCTAssertEqual(notFoundText, "Not in database")
        XCTAssertEqual(mismatchText, "✕ Mismatch · track 4")

        for text in [accurateText, notFoundText, mismatchText, RipVerificationPresentation.privacyDisclosureText] {
            XCTAssertFalse(text.contains("—"), "Must not contain em dash: \(text)")
            XCTAssertFalse(text.contains("–"), "Must not contain en dash: \(text)")
        }
    }
}
