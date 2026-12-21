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

    @Environment(\.mobilePlaybackController) private var playback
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
            if let playback {
                PlaybackReplayGainSection(
                    controller: playback,
                    loudnessScanStatus: loudnessScanStatus,
                    onStartLoudnessScan: onStartLoudnessScan,
                    onStopLoudnessScan: onStopLoudnessScan
                )
                .listRowBackground(customRowBackground)
            } else {
                loudnessSection
                    .listRowBackground(customRowBackground)
            }
            equalizerSection
                .listRowBackground(customRowBackground)
            dacOutputSection
                .listRowBackground(customRowBackground)
            crossfadeSection
                .listRowBackground(customRowBackground)
            if let playback {
                PlaybackSilenceAndFadeSection(controller: playback)
                    .listRowBackground(customRowBackground)
                PlaybackHardwareAndLockScreenSection(controller: playback)
                    .listRowBackground(customRowBackground)
            }
            gesturesSection
                .listRowBackground(customRowBackground)
            sleepTimerSection
                .listRowBackground(customRowBackground)
            if let playback {
                PlaybackHearingDoseSection(controller: playback)
                    .listRowBackground(customRowBackground)
            }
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
            if let playback {
                PlaybackAlbumSwipeToggleRow(controller: playback)
            }
        } header: {
            Text("Now Playing Gestures")
        } footer: {
            Text("Customize artwork gestures in Now Playing. Enable album swipe for Poweramp-style next/previous album skipping. Always free.")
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

// MARK: - Wave N Playback Engine Sections (ReplayGain, Silence Trimmer, Lock Screen, Bluetooth, Hearing Dose)

private struct PlaybackReplayGainSection: View {
    @ObservedObject var controller: MobilePlaybackController
    let loudnessScanStatus: MobileLoudnessScanStatus
    let onStartLoudnessScan: () -> Void
    let onStopLoudnessScan: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func modeLabel(_ mode: ReplayGainMode) -> String {
        switch mode {
        case .off: return "Off"
        case .track: return "Track"
        case .album: return "Album"
        case .auto: return "Auto (Album / Track)"
        }
    }

    private func dbText(_ value: Double) -> String {
        abs(value) < 0.05 ? "0.0 dB" : String(format: "%+.1f dB", value)
    }

    var body: some View {
        Section {
            Picker("ReplayGain Mode", selection: $controller.replayGainSettings.mode) {
                ForEach(ReplayGainMode.allCases, id: \.self) { mode in
                    Text(modeLabel(mode)).tag(mode)
                }
            }

            if controller.replayGainSettings.mode != .off {
                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Preamp (Tagged Songs)") {
                        Text(dbText(controller.replayGainSettings.preampDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(value: $controller.replayGainSettings.preampDb, in: -12...12, step: 0.5)
                        .accessibilityLabel("ReplayGain preamp")
                        .accessibilityValue(dbText(controller.replayGainSettings.preampDb))
                }

                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Preamp (Untagged Songs)") {
                        Text(dbText(controller.replayGainSettings.nonReplayGainPreampDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(value: $controller.replayGainSettings.nonReplayGainPreampDb, in: -12...6, step: 0.5)
                        .accessibilityLabel("Non-ReplayGain preamp")
                        .accessibilityValue(dbText(controller.replayGainSettings.nonReplayGainPreampDb))
                }

                Toggle("Prevent Clipping", isOn: $controller.replayGainSettings.preventClipping)
            }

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
                        Button("Stop") { onStopLoudnessScan() }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                    } else {
                        Button("Scan Now") {
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            onStartLoudnessScan()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .mobilePointerHover(.highlight)
                    }
                }
            }
        } header: {
            Text("Loudness & ReplayGain")
        } footer: {
            Text("Applies ReplayGain tags when present and measures remaining songs on device in the background. Audio files are never modified.")
        }
    }
}

private struct PlaybackSilenceAndFadeSection: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.mobileThemePalette) private var palette

    private var pauseFadeBinding: Binding<Double> {
        Binding(
            get: {
                let current = controller.pauseFadeMilliseconds
                let options: [Double] = [12, 250, 450]
                return options.min(by: { abs($0 - current) < abs($1 - current) }) ?? 12
            },
            set: { controller.pauseFadeMilliseconds = $0 }
        )
    }

    var body: some View {
        Section {
            Toggle("Silence Trimmer (Skip Dead Air)", isOn: $controller.transitionSettings.skipSilenceEnabled)

            if controller.transitionSettings.skipSilenceEnabled {
                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Silence Threshold") {
                        Text(String(format: "%.0f dBFS", controller.transitionSettings.silenceThresholdDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(value: $controller.transitionSettings.silenceThresholdDb, in: -60...(-28), step: 1)
                        .accessibilityLabel("Silence trimmer threshold")
                        .accessibilityValue(String(format: "%.0f dBFS", controller.transitionSettings.silenceThresholdDb))
                }

                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Minimum Silence Gap") {
                        Text(String(format: "%.1f s", controller.transitionSettings.minSilenceGapSeconds))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(value: $controller.transitionSettings.minSilenceGapSeconds, in: 0.4...10.0, step: 0.2)
                        .accessibilityLabel("Minimum silence gap")
                        .accessibilityValue(String(format: "%.1f seconds", controller.transitionSettings.minSilenceGapSeconds))
                }
            }

            Picker("Pause / Resume Fade", selection: pauseFadeBinding) {
                Text("Crisp (12 ms)").tag(12.0)
                Text("Smooth (250 ms)").tag(250.0)
                Text("Velvet (450 ms)").tag(450.0)
            }
        } header: {
            Text("Silence Trimmer & Pause Fade")
        } footer: {
            Text("Silence Trimmer trims extended dead air and hidden-track gaps while keeping consecutive album tracks gapless.")
        }
    }
}

private struct PlaybackHardwareAndLockScreenSection: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.mobileThemePalette) private var palette

    private var currentRouteIsBluetoothLike: Bool {
        switch controller.telemetry.outputRouteKind {
        case .bluetooth, .airPods, .carPlay:
            return !controller.telemetry.outputRouteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return false
        }
    }

    var body: some View {
        Section {
            Toggle("±N sec Skip on Lock Screen", isOn: $controller.useSkipIntervalOnLockScreen)
            if controller.useSkipIntervalOnLockScreen {
                Picker("Skip Interval", selection: $controller.lockScreenSkipIntervalSeconds) {
                    Text("10 s").tag(10.0)
                    Text("15 s").tag(15.0)
                    Text("30 s").tag(30.0)
                }
                .pickerStyle(.segmented)
            }

            Picker("Previous-Track Restart", selection: $controller.previousTrackRestartThresholdSeconds) {
                Text("2 s").tag(2.0)
                Text("3 s").tag(3.0)
                Text("5 s").tag(5.0)
            }

            Toggle("Pause When Volume Reaches Zero", isOn: $controller.pauseOnVolumeZero)

            if currentRouteIsBluetoothLike {
                let deviceName = controller.telemetry.outputRouteName
                Toggle("Auto-Resume on \(deviceName)", isOn: Binding(
                    get: { controller.isBluetoothAutoResumeEnabled(forDeviceName: deviceName) },
                    set: { controller.setBluetoothAutoResume($0, forDeviceName: deviceName) }
                ))
            }

            let savedDevices = controller.bluetoothAutoResumeDeviceNames.sorted()
            if !savedDevices.isEmpty {
                ForEach(savedDevices, id: \.self) { device in
                    HStack {
                        Label(device, systemImage: "dot.radiowaves.left.and.right")
                            .font(.subheadline)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            controller.setBluetoothAutoResume(false, forDeviceName: device)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("Lock Screen, Volume & Bluetooth")
        } footer: {
            Text("Lock Screen skip replaces Next/Previous buttons with ±10/15/30 s jump controls. Bluetooth auto-resume is strictly opt-in per device.")
        }
    }
}

private struct PlaybackAlbumSwipeToggleRow: View {
    @ObservedObject var controller: MobilePlaybackController

    var body: some View {
        Toggle("Swipe Artwork Changes Album", isOn: $controller.artworkSwipeNavigatesAlbums)
    }
}

private struct PlaybackHearingDoseSection: View {
    let controller: MobilePlaybackController
    @ObservedObject private var metersState: MobilePlaybackMetersState
    @Environment(\.mobileThemePalette) private var palette

    init(controller: MobilePlaybackController) {
        self.controller = controller
        self._metersState = ObservedObject(wrappedValue: controller.metersState)
    }

    private func formattedMinutes(_ seconds: Double) -> String {
        let mins = Int((seconds / 60.0).rounded())
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return "\(mins)m"
    }

    var body: some View {
        Section {
            if let dose = metersState.todayHearingDose, dose.listeningSeconds > 0 {
                LabeledContent("Today's Listening") {
                    Text(formattedMinutes(dose.listeningSeconds))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                LabeledContent("Estimated Level (L_eq)") {
                    Text(String(format: "%.1f dB SPL", dose.estimatedEquivalentSPLdB))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                LabeledContent("NIOSH Daily Dose") {
                    Text(String(format: "%.1f%%", dose.nioshDosePercent))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(dose.nioshDosePercent >= 80 ? palette.criticalColor : palette.secondaryInk)
                }
                LabeledContent("WHO-ITU Daily Dose") {
                    Text(String(format: "%.1f%%", dose.whoDosePercent))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(dose.whoDosePercent >= 80 ? palette.criticalColor : palette.secondaryInk)
                }
            } else {
                Text("No listening dose recorded today yet.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryInk)
            }
        } header: {
            Text("Hearing Safety (On-Device)")
        } footer: {
            Text("Estimated from your Night Contour reference SPL, hardware volume, and fine digital trim using NIOSH (85 dB / 8h) and WHO-ITU (80 dB / 40h week) 3 dB exchange models. Stored locally only.")
        }
    }
}
