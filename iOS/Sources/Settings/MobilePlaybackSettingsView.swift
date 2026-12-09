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
            return "\(totalNeedingScan) \(totalNeedingScan == 1 ? "track" : "tracks") unscanned"
        }
        return "Up to date"
    }
}

/// Native grouped Playback settings screen: Loudness Levelling (ReplayGain + background scan),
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

    public let onStartLoudnessScan: () -> Void
    public let onStopLoudnessScan: () -> Void
    public let onOpenPerRouteEQ: () -> Void
    public let onOpenSleepTimer: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        loudnessLevellingEnabled: Binding<Bool>,
        crossfadeEnabled: Binding<Bool>,
        crossfadeDurationSeconds: Binding<Double>,
        loudnessScanStatus: MobileLoudnessScanStatus = .idle,
        activeRouteKind: AudioOutputRouteKind = .speaker,
        activeRouteName: String = "Speaker",
        perRouteEQ: PerRouteEQStore = PerRouteEQStore(),
        sleepTimerStatusText: String = "Off",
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
        self.onStartLoudnessScan = onStartLoudnessScan
        self.onStopLoudnessScan = onStopLoudnessScan
        self.onOpenPerRouteEQ = onOpenPerRouteEQ
        self.onOpenSleepTimer = onOpenSleepTimer
    }

    public var body: some View {
        Form {
            loudnessSection
            equalizerSection
            crossfadeSection
            sleepTimerSection
            formatsSection
        }
        .formStyle(.grouped)
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
    }

    // MARK: - Loudness Levelling (ReplayGain + Background On-Device Scan)

    private var loudnessSection: some View {
        Section {
            Toggle("Loudness Leveling", isOn: $loudnessLevellingEnabled)
                .accessibilityHint("Balances volume across tracks using ReplayGain tags or on-device loudness data.")

            HStack(spacing: MobileDesignTokens.space12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Background Loudness Scan")
                        .foregroundStyle(palette.primaryInk)
                    Text(loudnessScanStatus.summaryText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer()

                if loudnessScanStatus.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, MobileDesignTokens.space4)

                    Button("Stop") {
                        onStopLoudnessScan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mobilePointerHover(.highlight)
                } else {
                    Button("Scan Now") {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        onStartLoudnessScan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mobilePointerHover(.highlight)
                }
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("Loudness")
        } footer: {
            Text("Applies ReplayGain tags when present and measures remaining tracks on device in the background. Audio files are never modified.")
        }
    }

    // MARK: - Per-Output Equalizer

    private var equalizerSection: some View {
        let activeEQ = perRouteEQ.settings(for: activeRouteKind)
        let activeRoutesCount = AudioOutputRouteKind.allCases.filter { perRouteEQ.settings(for: $0).isEnabled }.count

        return Section {
            Button {
                onOpenPerRouteEQ()
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("Per-Output EQ", systemImage: "slider.horizontal.3")
                        .foregroundStyle(palette.primaryInk)

                    Spacer()

                    Text("\(activeRouteName) · \(activeEQ.isEnabled ? "On" : "Off")")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Per-Output Equalizer")
            .accessibilityValue("\(activeRouteName), \(activeEQ.isEnabled ? "enabled" : "off")")

            if activeRoutesCount > 0 {
                HStack {
                    Text("Saved EQ Profiles")
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Text("\(activeRoutesCount) \(activeRoutesCount == 1 ? "output" : "outputs") active")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                .font(.subheadline)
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
                    HStack {
                        Text("Duration")
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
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
            Text("Off by default. Never crossfades consecutive album tracks.")
        }
    }

    // MARK: - Sleep Timer

    private var sleepTimerSection: some View {
        Section {
            Button {
                onOpenSleepTimer()
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("Sleep Timer", systemImage: "moon.zzz")
                        .foregroundStyle(palette.primaryInk)

                    Spacer()

                    Text(sleepTimerStatusText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Sleep Timer")
            .accessibilityValue(sleepTimerStatusText)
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
                    .foregroundStyle(palette.tertiaryInk)
            }
            .padding(.vertical, MobileDesignTokens.space4)
        } header: {
            Text("Audio Engine")
        }
    }
}
