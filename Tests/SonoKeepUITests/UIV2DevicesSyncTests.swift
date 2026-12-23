import Foundation
import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
@testable import SonoKeepUI

final class UIV2DevicesSyncTests: XCTestCase {

    // MARK: - iPod Capacity Bar Proportions & Transcode Policy

    func testIPodCapacityBarProportionsSumToOne() {
        let gb: Int64 = 1_000_000_000
        let breakdown = IPodCapacityBreakdown(
            totalBytes: 160 * gb,
            musicBytes: 80 * gb,
            availableBytes: 40 * gb
        )

        XCTAssertFalse(breakdown.isEmpty)
        XCTAssertEqual(breakdown.musicBytes, 80 * gb)
        XCTAssertEqual(breakdown.otherBytes, 40 * gb)
        XCTAssertEqual(breakdown.freeBytes, 40 * gb)
        XCTAssertEqual(breakdown.musicFraction, 0.50, accuracy: 1e-9)
        XCTAssertEqual(breakdown.otherFraction, 0.25, accuracy: 1e-9)
        XCTAssertEqual(breakdown.freeFraction, 0.25, accuracy: 1e-9)
        XCTAssertEqual(
            breakdown.musicFraction + breakdown.otherFraction + breakdown.freeFraction,
            1.0,
            accuracy: 1e-9
        )
        XCTAssertFalse(breakdown.formattedSummary.contains("\u{2014}"))
        XCTAssertFalse(breakdown.formattedSummary.contains("\u{2013}"))
    }

    func testIPodCapacityBarHandlesZeroAndNegativeTotalsCleanly() {
        let zero = IPodCapacityBreakdown(totalBytes: 0, musicBytes: 100, availableBytes: 50)
        XCTAssertTrue(zero.isEmpty)
        XCTAssertEqual(zero.totalBytes, 0)
        XCTAssertEqual(zero.musicFraction, 0.0)
        XCTAssertEqual(zero.otherFraction, 0.0)
        XCTAssertEqual(zero.freeFraction, 0.0)
        XCTAssertFalse(zero.musicFraction.isNaN)
        XCTAssertFalse(zero.otherFraction.isNaN)
        XCTAssertFalse(zero.freeFraction.isNaN)
        XCTAssertEqual(zero.formattedSummary, "Capacity unavailable")

        let negative = IPodCapacityBreakdown(totalBytes: -500, musicBytes: -10, availableBytes: -20)
        XCTAssertTrue(negative.isEmpty)
        XCTAssertEqual(negative.musicFraction + negative.otherFraction + negative.freeFraction, 0.0)
    }

    func testIPodCapacityBarClampsOverflowMusicToUsedSpace() {
        let gb: Int64 = 1_000_000_000
        // Planned music exceeds used space; should clamp cleanly without negative Other
        let breakdown = IPodCapacityBreakdown(
            totalBytes: 100 * gb,
            musicBytes: 90 * gb,
            availableBytes: 40 * gb
        )
        XCTAssertEqual(breakdown.freeBytes, 40 * gb)
        XCTAssertEqual(breakdown.musicBytes, 60 * gb)
        XCTAssertEqual(breakdown.otherBytes, 0)
        XCTAssertEqual(
            breakdown.musicFraction + breakdown.otherFraction + breakdown.freeFraction,
            1.0,
            accuracy: 1e-9
        )

        // Explicit 4-argument initializer also normalizes to sum == 1.0
        let explicit = IPodCapacityBreakdown(
            totalBytes: 100 * gb,
            musicBytes: 50 * gb,
            otherBytes: 20 * gb,
            freeBytes: 30 * gb
        )
        XCTAssertEqual(
            explicit.musicFraction + explicit.otherFraction + explicit.freeFraction,
            1.0,
            accuracy: 1e-9
        )
    }

    func testIPodTranscodePolicyResolution() {
        let gb: Int64 = 1_000_000_000
        XCTAssertEqual(
            IPodTranscodePolicy.keepALAC.resolvedTargetFormat(estimatedALACBytes: 50 * gb, availableBytes: 10 * gb),
            .alac
        )
        XCTAssertEqual(
            IPodTranscodePolicy.aac256WhenFull.resolvedTargetFormat(estimatedALACBytes: 50 * gb, availableBytes: 10 * gb),
            .aac
        )
        XCTAssertEqual(
            IPodTranscodePolicy.aac256WhenFull.resolvedTargetFormat(estimatedALACBytes: 5 * gb, availableBytes: 10 * gb),
            .alac
        )
    }

    // MARK: - Companion Manifest Status & Artwork-Safe Export Default

    func testCompanionManifestStatusFormattingAndArtworkSafeDefault() {
        let defaultSummary = CompanionSyncStatusSummary()
        XCTAssertTrue(defaultSummary.artworkSafeExportEnabled, "Artwork-safe export must default to enabled")
        XCTAssertEqual(
            CompanionSyncStatusSummary.artworkSafeExportOptionTitle,
            "Artwork-safe export (embedded JPEG, 600px baseline)"
        )
        XCTAssertEqual(CompanionSyncStatusSummary.previewBadgeLabel, "PREVIEW")
        XCTAssertEqual(
            defaultSummary.formattedStatusLine(),
            "Manifest v1 · 0 tracks · 0 playlists · not yet exported"
        )

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let twoMinutesEarlier = now.addingTimeInterval(-125)
        let populated = CompanionSyncStatusSummary(
            manifestVersion: 3,
            trackCount: 12_400,
            playlistCount: 412,
            lastUpdated: twoMinutesEarlier,
            artworkSafeExportEnabled: true
        )
        let statusLine = populated.formattedStatusLine(relativeTo: now)
        XCTAssertEqual(statusLine, "Manifest v3 · 12,400 tracks · 412 playlists · 2 min ago")
        XCTAssertFalse(statusLine.contains("\u{2014}"))
        XCTAssertFalse(statusLine.contains("\u{2013}"))

        // Export options inherit artwork-safe toggle cleanly
        let enabledOpts = populated.makeExportOptions()
        XCTAssertTrue(enabledOpts.ensureEmbeddedArtwork)
        XCTAssertTrue(enabledOpts.writeAlbumSidecarArtwork)

        var disabled = populated
        disabled.artworkSafeExportEnabled = false
        let disabledOpts = disabled.makeExportOptions()
        XCTAssertFalse(disabledOpts.ensureEmbeddedArtwork)
        XCTAssertFalse(disabledOpts.writeAlbumSidecarArtwork)
    }

    func testPairedDeviceDescriptorAndKinds() {
        XCTAssertEqual(
            SyncDeviceKind.allCases,
            [.portableFolder, .iphoneCompanion, .ipodClassic, .brimdropAndroid]
        )

        let mount = URL(fileURLWithPath: "/Volumes/Classic 160")
        let descriptor = PairedDeviceDescriptor(
            name: "Classic 160",
            kind: .ipodClassic,
            mountURL: mount,
            isConnected: true
        )
        XCTAssertEqual(descriptor.name, "Classic 160")
        XCTAssertEqual(descriptor.kind, .ipodClassic)
        XCTAssertEqual(descriptor.mountURL, mount)
        XCTAssertTrue(descriptor.isConnected)
    }

    // MARK: - Brimdrop Transfer Log Formatting

    func testBrimdropTransferLogFormatting() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let record = BrimdropTransferRecord(
            deviceName: "Pixel 8",
            albumTitle: "Kid A",
            albumArtist: "Radiohead",
            trackCount: 10,
            bytesTransferred: 320_000_000,
            timestamp: now.addingTimeInterval(-300),
            status: .completed
        )

        let formatted = record.formattedSummaryLine(relativeTo: now)
        XCTAssertTrue(formatted.contains("Completed"))
        XCTAssertTrue(formatted.contains("10 tracks"))
        XCTAssertTrue(formatted.contains("MB"))
        XCTAssertTrue(formatted.contains("5 min ago"))
        XCTAssertFalse(formatted.contains("\u{2014}"))
        XCTAssertFalse(formatted.contains("\u{2013}"))

        let singleTrackFailed = BrimdropTransferRecord(
            deviceName: "Pixel 8",
            albumTitle: "Single",
            albumArtist: "Artist",
            trackCount: 1,
            bytesTransferred: 0,
            timestamp: now.addingTimeInterval(-10),
            status: .failed
        )
        let failedLine = singleTrackFailed.formattedSummaryLine(relativeTo: now)
        XCTAssertTrue(failedLine.contains("Failed"))
        XCTAssertTrue(failedLine.contains("1 track"))
        XCTAssertTrue(failedLine.contains("0 B"))
        XCTAssertTrue(failedLine.contains("just now"))
    }

    // MARK: - App Volume Control Formatting & Bit-Perfect Bypass State

    @MainActor
    func testAppVolumePercentageAndDecibelFormatting() {
        XCTAssertEqual(AppVolumeFormatter.percentage(for: 1.0, isMuted: false), 100)
        XCTAssertEqual(AppVolumeFormatter.decibels(for: 1.0, isMuted: false), 0.0, accuracy: 1e-6)
        XCTAssertEqual(AppVolumeFormatter.formattedDecibels(for: 1.0, isMuted: false), "0.0 dB")
        XCTAssertEqual(
            AppVolumeFormatter.formattedReadout(for: 1.0, isMuted: false, isVolumeLocked: false),
            "100% · 0.0 dB"
        )

        // The readout follows the engine's real slider curve: halfway is 30 dB down, not half amplitude.
        XCTAssertEqual(AppVolumeFormatter.percentage(for: 0.5, isMuted: false), 50)
        XCTAssertEqual(AppVolumeFormatter.decibels(for: 0.5, isMuted: false), -30.0, accuracy: 1e-3)
        XCTAssertEqual(AppVolumeFormatter.formattedDecibels(for: 0.5, isMuted: false), "-30.0 dB")
        XCTAssertEqual(
            AppVolumeFormatter.formattedReadout(for: 0.5, isMuted: false, isVolumeLocked: false),
            "50% · -30.0 dB"
        )

        // Muted or zero volume returns -inf dB and 0%
        XCTAssertEqual(AppVolumeFormatter.percentage(for: 0.8, isMuted: true), 0)
        XCTAssertEqual(AppVolumeFormatter.decibels(for: 0.8, isMuted: true), -.infinity)
        XCTAssertEqual(AppVolumeFormatter.formattedDecibels(for: 0.8, isMuted: true), "-inf dB")
        XCTAssertEqual(
            AppVolumeFormatter.formattedReadout(for: 0.8, isMuted: true, isVolumeLocked: false),
            "0% · -inf dB"
        )
        XCTAssertEqual(
            AppVolumeFormatter.accessibilityValue(for: 0.8, isMuted: true, isVolumeLocked: false),
            "Muted"
        )
    }

    @MainActor
    func testAppVolumeLocksOnlyForDSDAndMuteAlwaysReads() {
        // DSD leaves at full level whatever the slider says, but mute still works.
        XCTAssertEqual(AppVolumeFormatter.formattedReadout(for: 0.5, isMuted: false, isVolumeLocked: true), "100% · 0.0 dB")
        XCTAssertEqual(
            AppVolumeFormatter.accessibilityValue(for: 0.5, isMuted: false, isVolumeLocked: true),
            AppVolumeFormatter.dsdVolumeLockedLabel
        )
        XCTAssertEqual(AppVolumeFormatter.accessibilityValue(for: 0.5, isMuted: true, isVolumeLocked: true), "Muted")

        // Exclusive PCM follows the slider and only gets a hint while it is below 100%.
        XCTAssertEqual(
            AppVolumeFormatter.volumeNote(for: 0.5, isVolumeLocked: false, isExclusivePCM: true),
            AppVolumeFormatter.bitPerfectVolumeHint
        )
        XCTAssertNil(AppVolumeFormatter.volumeNote(for: 1.0, isVolumeLocked: false, isExclusivePCM: true))
        XCTAssertNil(AppVolumeFormatter.volumeNote(for: 0.5, isVolumeLocked: false, isExclusivePCM: false))
        XCTAssertEqual(
            AppVolumeFormatter.volumeNote(for: 0.5, isVolumeLocked: true, isExclusivePCM: false),
            AppVolumeFormatter.dsdVolumeLockedLabel
        )
        for text in [AppVolumeFormatter.dsdVolumeLockedLabel, AppVolumeFormatter.bitPerfectVolumeHint] {
            XCTAssertFalse(text.contains("\u{2014}"))
            XCTAssertFalse(text.contains("\u{2013}"))
        }
    }

    func testAppVolumeStepClamping() {
        XCTAssertEqual(AppVolumeFormatter.stepVolume(0.98, delta: 0.05), 1.0, accuracy: 1e-6)
        XCTAssertEqual(AppVolumeFormatter.stepVolume(0.02, delta: -0.05), 0.0, accuracy: 1e-6)
        XCTAssertEqual(AppVolumeFormatter.stepVolume(0.50, delta: 0.05), 0.55, accuracy: 1e-6)
        XCTAssertEqual(AppVolumeFormatter.clamped(.nan), 0.0)
    }

    // MARK: - AudioOutputPopoverView Bit-Perfect Eligibility & Honest AirPlay Note

    @MainActor
    func testAudioOutputBitPerfectBadgeTellsLiveFromCapableAndHonestAirPlayNote() {
        XCTAssertEqual(
            AudioOutputPopoverView.airPlayResampledNote,
            "AirPlay · resampled, not bit-perfect"
        )
        XCTAssertEqual(AudioOutputPopoverView.bitPerfectBadgeLabel, "BIT-PERFECT")
        XCTAssertNotNil(AirPlaySoundSettingsButton.settingsURL)

        let usbDAC = AudioDeviceInfo(
            deviceID: 42,
            uid: "usb-dac-1",
            name: "Chord Mojo 2",
            transportType: .usb,
            nominalSampleRate: 96_000,
            supportedSampleRates: [44_100, 48_000, 96_000, 192_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: false
        )
        let usbSettings = PerDeviceAudioSettings(
            deviceUID: usbDAC.uid,
            bitPerfectEnabled: true,
            exclusiveModeEnabled: true,
            autoSampleRateSwitching: true
        )
        // Settings alone only make a device capable. The live badge needs a live bit-perfect signal.
        XCTAssertEqual(
            AudioOutputPopoverView.bitPerfectBadge(
                device: usbDAC, settings: usbSettings, signalPath: nil, isActiveDevice: false
            ),
            .capable
        )
        XCTAssertEqual(
            AudioOutputPopoverView.bitPerfectBadge(
                device: usbDAC, settings: usbSettings,
                signalPath: SignalPathInfo(badge: .enhanced, isExclusiveMode: true), isActiveDevice: true
            ),
            .capable
        )
        XCTAssertEqual(
            AudioOutputPopoverView.bitPerfectBadge(
                device: usbDAC, settings: usbSettings,
                signalPath: SignalPathInfo(badge: .bitPerfect, isExclusiveMode: true), isActiveDevice: true
            ),
            .live
        )
        XCTAssertNil(
            AudioOutputPopoverView.bitPerfectBadge(
                device: usbDAC, settings: PerDeviceAudioSettings(deviceUID: usbDAC.uid),
                signalPath: nil, isActiveDevice: false
            )
        )

        // AirPlay and Bluetooth outputs must never claim BIT-PERFECT even if flags are set
        let airPlaySpeaker = AudioDeviceInfo(
            deviceID: 99,
            uid: "airplay-living-room",
            name: "Living Room HomePod",
            transportType: .airPlay,
            nominalSampleRate: 44_100,
            outputChannels: 2,
            supportsHogMode: false,
            isDefault: false
        )
        let forcedSettings = PerDeviceAudioSettings(
            deviceUID: airPlaySpeaker.uid,
            bitPerfectEnabled: true,
            exclusiveModeEnabled: true,
            autoSampleRateSwitching: true
        )
        let activeBitPerfectPath = SignalPathInfo(
            badge: .bitPerfect,
            isExclusiveMode: true
        )
        XCTAssertNil(
            AudioOutputPopoverView.bitPerfectBadge(
                device: airPlaySpeaker,
                settings: forcedSettings,
                signalPath: activeBitPerfectPath,
                isActiveDevice: true
            )
        )
    }
}
