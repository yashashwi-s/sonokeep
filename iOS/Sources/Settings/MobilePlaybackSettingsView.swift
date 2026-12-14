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
    @Binding public var matchUSBDACSampleRate: Bool
    @Binding public var sweetFadesEnabled: Bool
    @Binding public var gesturePreferences: MobileGesturePreferences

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
        matchUSBDACSampleRate: Binding<Bool> = .constant(true),
        sweetFadesEnabled: Binding<Bool> = .constant(false),
        gesturePreferences: Binding<MobileGesturePreferences> = .constant(.default),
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
        self._matchUSBDACSampleRate = matchUSBDACSampleRate
        self._sweetFadesEnabled = sweetFadesEnabled
        self._gesturePreferences = gesturePreferences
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
            dacOutputSection
                .listRowBackground(customRowBackground)
            crossfadeSection
                .listRowBackground(customRowBackground)
            gesturesSection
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
            Text("Equalizer & Audio Lab")
        } footer: {
            Text("Remembers separate EQ, AutoEQ headphone compensation, and crossfeed settings for USB DACs, AirPods, wired headphones, CarPlay, AirPlay, Bluetooth, and speaker — plus per-device profiles.")
        }
    }

    // MARK: - USB-C DAC Output

    private var dacOutputSection: some View {
        Section {
            Toggle("Match USB DAC Sample Rate", isOn: $matchUSBDACSampleRate)
        } header: {
            Text("USB-C DAC & High-Resolution Output")
        } footer: {
            Text("Requests iOS to match your connected USB-C DAC's hardware sample rate to each song's native rate up to 192 kHz when supported by the DAC.")
        }
    }

    // MARK: - Crossfade & Sweet Fades

    private var crossfadeSection: some View {
        Section {
            Toggle("Sweet Fades", isOn: $sweetFadesEnabled)
            Toggle("Fixed Crossfade", isOn: $crossfadeEnabled)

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
            Text("Sweet Fades analyzes song fade tails for smooth overlaps. Consecutive tracks on the same album always stay gapless.")
        }
    }

    // MARK: - Now Playing Gestures

    private var gesturesSection: some View {
        Section {
            Picker("Swipe Artwork Left / Right", selection: $gesturePreferences.swipeHorizontalAction) {
                ForEach(MobileArtworkGestureAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            Picker("Double-Tap Artwork", selection: $gesturePreferences.doubleTapAction) {
                ForEach(MobileArtworkGestureAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            Picker("Long-Press Artwork", selection: $gesturePreferences.longPressAction) {
                ForEach(MobileArtworkGestureAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            Toggle("Swipe Up to Peek Queue", isOn: $gesturePreferences.swipeUpForQueuePeek)
        } header: {
            Text("Now Playing Gestures")
        } footer: {
            Text("Customize artwork gestures in Now Playing. Always free.")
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
                Text("FLAC, ALAC, WAV, AIFF, WavPack, APE, Ogg Vorbis, Opus, AAC, MP3, and DSD64/128/256 (.dsf, .dff via pure-Swift PCM decimation) play gaplessly on device.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
                Text("WMA (.wma) is not supported on iPhone and iPad.")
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
