import SwiftUI
import SonoKeepCore

/// Snapshot of background loudness scanning progress surfaced inside Playback settings.
public struct MobileLoudnessScanStatus: Sendable, Equatable {
    public var isScanning: Bool
    public var scannedCount: Int
    public var totalNeedingScan: Int

    public static let idle = MobileLoudnessScanStatus()

    public init(
        isScanning: Bool = false,
        scannedCount: Int = 0,
        totalNeedingScan: Int = 0
    ) {
        self.isScanning = isScanning
        self.scannedCount = max(0, scannedCount)
        self.totalNeedingScan = max(0, totalNeedingScan)
    }

    public var summaryText: String {
        if isScanning {
            if totalNeedingScan > 0 {
                return "Scanning \(scannedCount) of \(totalNeedingScan)"
            }
            return "Scanning in background"
        }
        if totalNeedingScan > 0 {
            return "\(totalNeedingScan) \(totalNeedingScan == 1 ? "song" : "songs") unscanned"
        }
        return "Up to date"
    }
}

/// Native grouped Playback settings screen: Loudness Leveling (ReplayGain + background scan),
/// Per-Output EQ link, Crossfade toggle & duration slider, and Sleep Timer link.
public struct MobilePlaybackSettingsView: View {
    @Binding public var loudnessLevellingEnabled: Bool
    @Binding public var crossfadeEnabled: Bool
    @Binding public var crossfadeDurationSeconds: Double

    public let loudnessScanStatus: MobileLoudnessScanStatus
    public let activeRouteKind: AudioOutputRouteKind
    public let activeRouteName: String
    public let perRouteEQ: PerRouteEQStore
    public let sleepTimerStatusText: String
    public let sleepTimerEndOfSong: Bool
    public let playbackClock: MobilePlaybackClock?

    public let onStartLoudnessScan: () -> Void
    public let onStopLoudnessScan: () -> Void
    public let onOpenPerRouteEQ: () -> Void
    public let onOpenSleepTimer: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        loudnessLevellingEnabled: Binding<Bool>,
        crossfadeEnabled: Binding<Bool>,
        crossfadeDurationSeconds: Binding<Double>,
        loudnessScanStatus: MobileLoudnessScanStatus = .idle,
        activeRouteKind: AudioOutputRouteKind = .speaker,
        activeRouteName: String = "Speaker",
        perRouteEQ: PerRouteEQStore = PerRouteEQStore(),
        sleepTimerStatusText: String = "Off",
        sleepTimerEndOfSong: Bool = false,
        playbackClock: MobilePlaybackClock? = nil,
        onStartLoudnessScan: @escaping () -> Void = {},
        onStopLoudnessScan: @escaping () -> Void = {},
        onOpenPerRouteEQ: @escaping () -> Void = {},
        onOpenSleepTimer: @escaping () -> Void = {}
    ) {
        self._loudnessLevellingEnabled = loudnessLevellingEnabled
        self._crossfadeEnabled = crossfadeEnabled
        self._crossfadeDurationSeconds = crossfadeDurationSeconds
        self.loudnessScanStatus = loudnessScanStatus
        self.activeRouteKind = activeRouteKind
        self.activeRouteName = activeRouteName
        self.perRouteEQ = perRouteEQ
        self.sleepTimerStatusText = sleepTimerStatusText
        self.sleepTimerEndOfSong = sleepTimerEndOfSong
        self.playbackClock = playbackClock
        self.onStartLoudnessScan = onStartLoudnessScan
        self.onStopLoudnessScan = onStopLoudnessScan
        self.onOpenPerRouteEQ = onOpenPerRouteEQ
        self.onOpenSleepTimer = onOpenSleepTimer
    }

    private var customRowBackground: Color? {
        palette.usesCustomSurface ? palette.surfaceBackground : nil
    }

    public var body: some View {
        Form {
            loudnessSection
                .listRowBackground(customRowBackground)
            equalizerSection
                .listRowBackground(customRowBackground)
            crossfadeSection
                .listRowBackground(customRowBackground)
            sleepTimerSection
                .listRowBackground(customRowBackground)
            formatsSection
                .listRowBackground(customRowBackground)
        }
        .formStyle(.grouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
    }

    // MARK: - Loudness Leveling (ReplayGain + Background On-Device Scan)

    private var loudnessSection: some View {
        Section {
            Toggle("Loudness Leveling (ReplayGain)", isOn: $loudnessLevellingEnabled)
                .accessibilityHint("Balances volume across songs using ReplayGain tags or on-device loudness data.")

            let scanRowLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: MobileDesignTokens.space8))
                : AnyLayout(HStackLayout(spacing: MobileDesignTokens.space12))

            scanRowLayout {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Background Loudness Scan")
                        .foregroundStyle(palette.primaryInk)
                    Text(loudnessScanStatus.summaryText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                .accessibilityElement(children: .combine)

                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }

                HStack(spacing: MobileDesignTokens.space8) {
                    if loudnessScanStatus.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)

                        Button("Stop") {
                            onStopLoudnessScan()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Stop background loudness scan")
                    } else {
                        Button("Scan Now") {
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            onStartLoudnessScan()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Scan songs for loudness now")
                    }
                }
            }
        } header: {
            Text("Loudness")
        } footer: {
            Text("Applies ReplayGain tags when present and measures remaining songs on device in the background. Audio files are never modified.")
        }
    }

    // MARK: - Per-Output Equalizer

    private var equalizerSection: some View {
        let activeEQ = perRouteEQ.settings(for: activeRouteKind)
        let isActiveDSP = activeEQ.isEnabled || activeEQ.headphoneProfileID != nil || activeEQ.crossfeedPreset != .off
        let activeRoutesCount = AudioOutputRouteKind.allCases.filter {
            let s = perRouteEQ.settings(for: $0)
            return s.isEnabled || s.headphoneProfileID != nil || s.crossfeedPreset != .off
        }.count

        return Section {
            Button {
                onOpenPerRouteEQ()
            } label: {
                LabeledContent {
                    Text("\(activeRouteName) · \(isActiveDSP ? "On" : "Off")")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Label("Per-Output EQ", systemImage: "slider.horizontal.3")
                        .foregroundStyle(palette.primaryInk)
                }
                .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Per-Output Equalizer")
            .accessibilityValue("\(activeRouteName), \(isActiveDSP ? "enabled" : "off")")

            if activeRoutesCount > 0 {
                LabeledContent {
                    Text("\(activeRoutesCount) \(activeRoutesCount == 1 ? "output" : "outputs") active")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Text("Saved EQ Profiles")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        } header: {
            Text("Equalizer")
        } footer: {
            Text("Remembers separate 10-band equalizer settings for AirPods, wired headphones, CarPlay, Bluetooth, and speaker.")
        }
    }

    // MARK: - Crossfade

    private var crossfadeSection: some View {
        Section {
            Toggle("Crossfade", isOn: $crossfadeEnabled)

            if crossfadeEnabled {
                VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                    LabeledContent("Duration") {
                        Text(String(format: "%.1f s", crossfadeDurationSeconds))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Slider(
                        value: $crossfadeDurationSeconds,
                        in: 1.0...12.0,
                        step: 0.5
                    )
                    .accessibilityLabel("Crossfade duration")
                    .accessibilityValue(String(format: "%.1f seconds", crossfadeDurationSeconds))
                }
                .padding(.vertical, MobileDesignTokens.space4)
            }
        } header: {
            Text("Transitions")
        } footer: {
            Text("Off by default. Never crossfades consecutive album songs.")
        }
    }

    // MARK: - Sleep Timer

    private var sleepTimerSection: some View {
        Section {
            if let playbackClock {
                PlaybackSettingsSleepTimerRow(
                    clock: playbackClock,
                    sleepTimerEndOfSong: sleepTimerEndOfSong,
                    onTap: onOpenSleepTimer
                )
            } else {
                Button {
                    onOpenSleepTimer()
                } label: {
                    LabeledContent {
                        Text(sleepTimerStatusText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    } label: {
                        Label("Sleep Timer", systemImage: "moon.zzz")
                            .foregroundStyle(palette.primaryInk)
                    }
                    .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Sleep Timer")
                .accessibilityValue(sleepTimerStatusText)
            }
        } header: {
            Text("Timer")
        } footer: {
            Text("Stop playback after a set duration or at the end of the current song.")
        }
    }

    // MARK: - Supported Formats Note

    private var formatsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                Text("FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, and APE play gaplessly on device.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
                Text("DSD (.dsf, .dff) and WMA (.wma) are not supported on iPhone and iPad.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.vertical, MobileDesignTokens.space4)
        } header: {
            Text("Audio Engine")
        }
    }
}

private struct PlaybackSettingsSleepTimerRow: View {
    @ObservedObject var clock: MobilePlaybackClock
    let sleepTimerEndOfSong: Bool
    let onTap: () -> Void
    @Environment(\.mobileThemePalette) private var palette

    private var statusText: String {
        if sleepTimerEndOfSong {
            return "End of this song"
        }
        if let rem = clock.sleepTimerRemainingSeconds, rem > 0 {
            return MobileDesignTokens.formatDuration(rem)
        }
        return "Off"
    }

    var body: some View {
        Button(action: onTap) {
            LabeledContent {
                Text(statusText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            } label: {
                Label("Sleep Timer", systemImage: "moon.zzz")
                    .foregroundStyle(palette.primaryInk)
            }
            .contentShape(Rectangle())
        }
        .mobilePointerHover(.highlight)
        .accessibilityLabel("Sleep Timer")
        .accessibilityValue(statusText)
    }
}
