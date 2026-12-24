import XCTest
@testable import SonoKeepCore

final class AudiophileModelTests: XCTestCase {

    // MARK: - Per-device overrides

    private func decode(_ json: String) throws -> PerDeviceAudioSettings {
        try JSONDecoder().decode(PerDeviceAudioSettings.self, from: Data(json.utf8))
    }

    func testOldDeviceSettingsOffAndMissingMeanUseGlobal() throws {
        let off = try decode(#"{"deviceUID":"dac","bitPerfectEnabled":true,"exclusiveModeEnabled":false,"autoSampleRateSwitching":true,"dsdOverPCM":false,"crossfeedPreset":"off"}"#)
        XCTAssertNil(off.crossfeedOverride)
        XCTAssertFalse(off.headphoneOverrideIsNone)
        XCTAssertTrue(off.bitPerfectEnabled)
        XCTAssertEqual(off.resolvedCrossfeedPreset(global: .cmoy), .cmoy)
        XCTAssertEqual(off.resolvedHeadphoneProfileID(global: "hd650"), "hd650")

        let specific = try decode(#"{"deviceUID":"dac","crossfeedPreset":"jmeier","preferredHeadphoneProfileID":"dt770"}"#)
        XCTAssertEqual(specific.crossfeedOverride, .jmeier)
        XCTAssertEqual(specific.resolvedCrossfeedPreset(global: .cmoy), .jmeier)
        XCTAssertEqual(specific.resolvedHeadphoneProfileID(global: "hd650"), "dt770")

        let bare = try decode(#"{"deviceUID":"dac"}"#)
        XCTAssertNil(bare.crossfeedOverride)
    }

    func testDeviceOverrideKeepsAllThreeStatesThroughARoundTrip() throws {
        let choices: [CrossfeedPreset?] = [nil, .off, .cmoy]
        for override in choices {
            let settings = PerDeviceAudioSettings(deviceUID: "dac", crossfeedOverride: override)
            let restored = try JSONDecoder().decode(PerDeviceAudioSettings.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(restored, settings)
        }
        let none = PerDeviceAudioSettings(deviceUID: "dac", headphoneOverrideIsNone: true)
        let restored = try JSONDecoder().decode(PerDeviceAudioSettings.self, from: JSONEncoder().encode(none))
        XCTAssertTrue(restored.headphoneOverrideIsNone)
        XCTAssertNil(restored.resolvedHeadphoneProfileID(global: "hd650"), "Off must stay off with a global profile set")
    }

    func testHeadphoneOffAndSpecificProfileExcludeEachOther() {
        var settings = PerDeviceAudioSettings(deviceUID: "dac", preferredHeadphoneProfileID: "hd650")
        settings.headphoneOverrideIsNone = true
        XCTAssertNil(settings.preferredHeadphoneProfileID)
        settings.preferredHeadphoneProfileID = "dt770"
        XCTAssertFalse(settings.headphoneOverrideIsNone)
    }

    // MARK: - Vault Ledger

    func testLedgerListsTheNewestCheckOfEachTrackAndKeepsTheLastGoodOne() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepLedger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appendingPathComponent("library.sqlite"))
        defer { db.closeSynchronously() }

        let first = UUID(), second = UUID()
        func entry(_ track: UUID, _ time: Double, _ status: VaultVerificationStatus, _ hash: String?) -> VaultLedgerEntry {
            VaultLedgerEntry(
                trackID: track, filePath: "/m/a.flac", verifiedAt: Date(timeIntervalSince1970: time),
                sha256Hex: hash, status: status
            )
        }
        let good = entry(first, 100, .verified, "aa")
        let changed = entry(first, 200, .mismatch, "bb")
        let other = entry(second, 150, .verified, nil)
        try await db.upsertVaultLedgerEntries([good, changed, other])

        let latest = try await db.fetchLatestVaultLedgerEntries()
        XCTAssertEqual(latest.map(\.id), [changed.id, other.id])
        let reference = try await db.fetchLastGoodVaultLedgerEntry(trackID: first)
        XCTAssertEqual(reference?.id, good.id)
        let withoutHash = try await db.fetchLastGoodVaultLedgerEntry(trackID: second)
        XCTAssertNil(withoutHash)
    }

    // MARK: - Edition Compare

    private func fingerprint(lufs: Double) -> MasterFingerprint {
        MasterFingerprint(
            integratedLUFS: lufs, loudnessRangeLU: 6, truePeakDBTP: -3, samplePeakDBFS: -3, dynamicRangeDR: 12,
            crestFactorDB: 12, peakToLoudnessRatioDB: 11, clippedRunCount: 0, dcOffset: 0, stereoCorrelation: 0.8,
            sideMidRatioDB: -6,
            amplitudeHistogramBins: Array(repeating: 0, count: MasterFingerprint.histogramBinCount),
            ltasThirdOctaveDB: Array(repeating: lufs - 6, count: ThirdOctaveBands.count),
            shortTermLUFSTimeline: [Float(lufs)], alignmentEnvelope100Hz: [0], durationSeconds: 60,
            sampleRate: 44_100, channels: 2
        )
    }

    func testEditionVerdictsDescribeMeasurementsOnly() {
        let silent = fingerprint(lufs: MasterFingerprint.silenceFloorLUFS)
        let silence = EditionDiff.compute(editionA: silent, editionB: silent, alignment: .identity)
        XCTAssertFalse(silence.verdicts.contains { $0.kind == .sameMasterDifferentEncoding })

        let louder = EditionDiff.compute(editionA: fingerprint(lufs: -18), editionB: fingerprint(lufs: -14), alignment: .identity)
        XCTAssertFalse(louder.verdicts.isEmpty)
        XCTAssertTrue(louder.verdicts.contains { $0.text.contains("4.0 LU louder") })
        let quieter = EditionDiff.compute(editionA: fingerprint(lufs: -14), editionB: fingerprint(lufs: -18), alignment: .identity)
        XCTAssertTrue(quieter.verdicts.contains { $0.text.contains(" 4.0 LU quieter") }, "Quieter by 4, not by minus 4")
        for verdict in louder.verdicts {
            XCTAssertFalse(verdict.text.contains("Remaster"), "A level change alone does not prove a remaster")
        }
    }

    func testLossyFilesShowNoBitDepth() {
        let mp3 = Track(filePath: "/a.mp3", format: .mp3, sampleRate: 44_100, bitDepth: 16, bitrateKbps: 320, isLossless: false)
        let flac = Track(filePath: "/b.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true)
        XCTAssertNil(mp3.storedBitDepth)
        XCTAssertEqual(flac.storedBitDepth, 24)
        XCTAssertEqual(mp3.formatBadge, "MP3 320k")
        XCTAssertEqual(flac.formatBadge, "FLAC 24/96")
    }
}
