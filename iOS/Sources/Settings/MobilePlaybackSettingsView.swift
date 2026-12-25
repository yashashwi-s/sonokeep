import SwiftUI
import SonoKeepCore

/// Snapshot of background loudness scanning progress surfaced inside Playback settings.
public struct MobileLoudnessScanStatus: Sendable, Equatable {
    public var isScanning: Bool
    public var scannedCount: Int
    public var totalNeedingScan: Int
    /// How many songs of the library have no loudness yet. Nil while nobody has counted them.
    var unmeasured: Int?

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

    /// How far a running scan is, or nil while the number of songs is not known yet.
    var fraction: Double? {
        guard isScanning, totalNeedingScan > 0 else { return nil }
        return min(1, Double(scannedCount) / Double(totalNeedingScan))
    }

    public var summaryText: String {
        if isScanning {
            if totalNeedingScan > 0 {
                return String(localized: "Scanning \(scannedCount) of \(totalNeedingScan)")
            }
            return String(localized: "Scanning in background")
        }
        // A scan that has ended does not say how many songs it left out, and before the first one there is no number.
        let missing = unmeasured ?? (totalNeedingScan - scannedCount)
        if missing > 0 {
            return String(localized: "\(countText(missing, "song")) not measured yet")
        }
        return String(localized: "Up to date")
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
    @State private var draftCrossfadeDuration: Double = 3.0
    @State private var isEditingCrossfade = false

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
        sleepTimerStatusText: String = String(localized: "Off"),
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

    private var customRowBackground: MobileRowSurface? {
        palette.usesCustomSurface ? MobileRowSurface(palette.surfaceBackground) : nil
    }

    public var body: some View {
        MobileForm {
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
        .onAppear {
            draftCrossfadeDuration = crossfadeDurationSeconds
        }
        .onChange(of: crossfadeDurationSeconds) { _, next in
            if !isEditingCrossfade {
                draftCrossfadeDuration = next
            }
        }
        .onDisappear {
            if isEditingCrossfade {
                isEditingCrossfade = false
                if abs(crossfadeDurationSeconds - draftCrossfadeDuration) > 0.01 {
                    crossfadeDurationSeconds = draftCrossfadeDuration
                }
            }
        }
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
        let resolvedDeviceName = playback?.telemetry.outputRouteName ?? activeRouteName
        let activeEQ = perRouteEQ.settings(for: activeRouteKind, deviceName: resolvedDeviceName)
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
                    Text("\(activeRouteName) · \(isActiveDSP ? String(localized: "On") : String(localized: "Off"))")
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
            .accessibilityValue("\(activeRouteName), \(isActiveDSP ? String(localized: "On") : String(localized: "Off"))")

            if activeRoutesCount > 0 {
                LabeledContent {
                    Text("\(countText(activeRoutesCount, "output")) active")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Text("Saved EQ Profiles")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Equalizer & Audio Lab")
                MobileInfoPopoverButton(
                    title: String(localized: "Per-Output Equalizer"),
                    message: String(localized: "Remembers separate EQ, AutoEQ headphone compensation, and crossfeed settings for USB DACs, AirPods, wired headphones, CarPlay, AirPlay, Bluetooth, and speaker — plus per-device profiles.")
                )
            }
        }
    }

    // MARK: - USB-C DAC Output

    private var dacOutputSection: some View {
        Section {
            Toggle("Match USB DAC Sample Rate", isOn: $matchUSBDACSampleRate)
        } header: {
            Text("USB-C DAC & High-Resolution Output")
        } footer: {
            Text("Asks iOS to run your USB-C DAC at the sample rate of each song, up to 192 kHz, if the DAC supports it.")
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
                        Text(shownNumber("%.1f s", isEditingCrossfade ? draftCrossfadeDuration : crossfadeDurationSeconds))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Slider(
                        value: $draftCrossfadeDuration,
                        in: 1.0...12.0,
                        step: 0.5,
                        onEditingChanged: { editing in
                            isEditingCrossfade = editing
                            if !editing && abs(crossfadeDurationSeconds - draftCrossfadeDuration) > 0.01 {
                                crossfadeDurationSeconds = draftCrossfadeDuration
                            }
                        }
                    )
                    .accessibilityLabel("Crossfade duration")
                    .accessibilityValue("\(shownNumber("%.1f", draftCrossfadeDuration)) seconds")
                }
                .padding(.vertical, MobileDesignTokens.space4)

                if sweetFadesEnabled {
                    Text("Sweet Fades is on and takes the place of Fixed Crossfade.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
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
            if let playback {
                PlaybackAlbumSwipeToggleRow(controller: playback, isUsed: gesturePreferences.canChangeSongs)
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
            // The iPad player always has the queue one tap away and knows no such swipe.
            if UIDevice.current.userInterfaceIdiom != .pad {
                Toggle("Swipe Up to Peek Queue", isOn: $gesturePreferences.swipeUpForQueuePeek)
            }
        } header: {
            Text("Now Playing Gestures")
        } footer: {
            Text("Choose what happens when you tap, hold or swipe the cover in Now Playing. Swiping can also go to the next or previous album instead of the next song.")
        }
    }

    // MARK: - Sleep Timer

    private var sleepTimerSection: some View {
        Section {
            if let playbackClock {
                PlaybackSettingsSleepTimerRow(
                    clock: playbackClock,
                    sleepTimerEndOfSong: sleepTimerEndOfSong,
                    otherStatus: sleepTimerStatusText,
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
            LabeledContent("Supported Formats", value: String(localized: "Gapless PCM & DSD256"))
                .font(.subheadline)
        } header: {
            HStack(spacing: 6) {
                Text("Audio Engine")
                MobileInfoPopoverButton(
                    title: String(localized: "Supported Audio Formats"),
                    message: String(localized: "SonoKeep plays FLAC, ALAC, WAV, AIFF, WavPack, APE, Ogg Vorbis, Opus, AAC, MP3 and DSD64/128/256 (.dsf, .dff) without gaps between songs. DSD is converted to PCM while it plays. WMA (.wma) is not supported on iPhone and iPad.")
                )
            }
        }
    }
}

struct PlaybackSettingsSleepTimerRow: View {
    @ObservedObject var clock: MobilePlaybackClock
    let sleepTimerEndOfSong: Bool
    /// Timers without a clock: a number of songs, the end of the album or of the queue. "Off" without a timer.
    let otherStatus: String
    let onTap: () -> Void
    @Environment(\.mobileThemePalette) private var palette

    var statusText: String {
        if sleepTimerEndOfSong {
            return String(localized: "End of this song")
        }
        if let rem = clock.sleepTimerRemainingSeconds, rem > 0 {
            return MobileDesignTokens.formatDuration(rem)
        }
        return otherStatus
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
    @State private var draftPreampDb: Double = 0.0
    @State private var draftNonRGPreampDb: Double = 0.0
    @State private var isEditingPreamp = false
    @State private var isEditingNonRGPreamp = false
    @Environment(\.nowPlayingLibrary) private var library
    @State private var unmeasured: Int?
    @State private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var scanStatus: MobileLoudnessScanStatus {
        var status = loudnessScanStatus
        status.unmeasured = unmeasured
        return status
    }

    private func modeLabel(_ mode: ReplayGainMode) -> String {
        switch mode {
        case .off: return String(localized: "Off")
        case .track: return String(localized: "Track")
        case .album: return String(localized: "Album")
        case .auto: return String(localized: "Auto (Album / Track)")
        }
    }

    private func dbText(_ value: Double) -> String {
        abs(value) < 0.05 ? shownNumber("%.1f dB", 0.0) : shownNumber("%+.1f dB", value)
    }

    var body: some View {
        Section {
            Picker("Loudness Levelling", selection: $controller.replayGainSettings.mode) {
                ForEach(ReplayGainMode.allCases, id: \.self) { mode in
                    Text(modeLabel(mode)).tag(mode)
                }
            }

            if controller.replayGainSettings.mode != .off {
                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Preamp (Tagged Songs)") {
                        Text(dbText(isEditingPreamp ? draftPreampDb : controller.replayGainSettings.preampDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: $draftPreampDb,
                        in: -12...12,
                        step: 0.5,
                        onEditingChanged: { editing in
                            isEditingPreamp = editing
                            if !editing && abs(controller.replayGainSettings.preampDb - draftPreampDb) > 0.01 {
                                controller.replayGainSettings.preampDb = draftPreampDb
                            }
                        }
                    )
                    .accessibilityLabel("ReplayGain preamp")
                    .accessibilityValue(dbText(draftPreampDb))
                }

                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Preamp (Untagged Songs)") {
                        Text(dbText(isEditingNonRGPreamp ? draftNonRGPreampDb : controller.replayGainSettings.nonReplayGainPreampDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: $draftNonRGPreampDb,
                        in: -12...6,
                        step: 0.5,
                        onEditingChanged: { editing in
                            isEditingNonRGPreamp = editing
                            if !editing && abs(controller.replayGainSettings.nonReplayGainPreampDb - draftNonRGPreampDb) > 0.01 {
                                controller.replayGainSettings.nonReplayGainPreampDb = draftNonRGPreampDb
                            }
                        }
                    )
                    .accessibilityLabel("Non-ReplayGain preamp")
                    .accessibilityValue(dbText(draftNonRGPreampDb))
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
                    Text(scanStatus.summaryText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .opacity(library != nil && unmeasured == nil && !loudnessScanStatus.isScanning ? 0 : 1)
                    if isLowPower, !loudnessScanStatus.isScanning, let unmeasured, unmeasured > 0 {
                        Text("Paused automatically in Low Power Mode.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    if let fraction = loudnessScanStatus.fraction {
                        ProgressView(value: fraction)
                    }
                }
                .accessibilityElement(children: .combine)

                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }

                HStack(spacing: MobileDesignTokens.space8) {
                    if loudnessScanStatus.isScanning {
                        if loudnessScanStatus.fraction == nil {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                        }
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
                        .disabled(unmeasured == 0)
                    }
                }
            }
            .task(id: loudnessScanStatus.isScanning) {
                guard !loudnessScanStatus.isScanning, let library else { return }
                let count = try? await library.database.countTracksMissingReplayGain()
                if !Task.isCancelled { unmeasured = count ?? 0 }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)
            ) { _ in
                isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        } header: {
            Text("Loudness & ReplayGain")
        } footer: {
            Text("Applies ReplayGain tags when present and measures remaining songs on device in the background. Audio files are never modified.")
        }
        .onAppear {
            draftPreampDb = controller.replayGainSettings.preampDb
            draftNonRGPreampDb = controller.replayGainSettings.nonReplayGainPreampDb
        }
        .onChange(of: controller.replayGainSettings) { _, next in
            if !isEditingPreamp { draftPreampDb = next.preampDb }
            if !isEditingNonRGPreamp { draftNonRGPreampDb = next.nonReplayGainPreampDb }
        }
        .onDisappear {
            if isEditingPreamp {
                isEditingPreamp = false
                if abs(controller.replayGainSettings.preampDb - draftPreampDb) > 0.01 {
                    controller.replayGainSettings.preampDb = draftPreampDb
                }
            }
            if isEditingNonRGPreamp {
                isEditingNonRGPreamp = false
                if abs(controller.replayGainSettings.nonReplayGainPreampDb - draftNonRGPreampDb) > 0.01 {
                    controller.replayGainSettings.nonReplayGainPreampDb = draftNonRGPreampDb
                }
            }
        }
    }
}

private struct PlaybackSilenceAndFadeSection: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.mobileThemePalette) private var palette
    @State private var draftSilenceThresholdDb: Double = -48.0
    @State private var draftMinSilenceGapSeconds: Double = 2.0
    @State private var isEditingThreshold = false
    @State private var isEditingMinGap = false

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
                        Text(String(format: "%.0f dBFS", isEditingThreshold ? draftSilenceThresholdDb : controller.transitionSettings.silenceThresholdDb))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: $draftSilenceThresholdDb,
                        in: -60...(-28),
                        step: 1,
                        onEditingChanged: { editing in
                            isEditingThreshold = editing
                            if !editing && abs(controller.transitionSettings.silenceThresholdDb - draftSilenceThresholdDb) > 0.01 {
                                controller.transitionSettings.silenceThresholdDb = draftSilenceThresholdDb
                            }
                        }
                    )
                    .accessibilityLabel("Silence trimmer threshold")
                    .accessibilityValue(String(format: "%.0f dBFS", draftSilenceThresholdDb))
                }

                VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                    LabeledContent("Minimum Silence Gap") {
                        Text(shownNumber("%.1f s", isEditingMinGap ? draftMinSilenceGapSeconds : controller.transitionSettings.minSilenceGapSeconds))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: $draftMinSilenceGapSeconds,
                        in: 0.4...10.0,
                        step: 0.2,
                        onEditingChanged: { editing in
                            isEditingMinGap = editing
                            if !editing && abs(controller.transitionSettings.minSilenceGapSeconds - draftMinSilenceGapSeconds) > 0.01 {
                                controller.transitionSettings.minSilenceGapSeconds = draftMinSilenceGapSeconds
                            }
                        }
                    )
                    .accessibilityLabel("Minimum silence gap")
                    .accessibilityValue("\(shownNumber("%.1f", draftMinSilenceGapSeconds)) seconds")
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
        .onAppear {
            draftSilenceThresholdDb = controller.transitionSettings.silenceThresholdDb
            draftMinSilenceGapSeconds = controller.transitionSettings.minSilenceGapSeconds
        }
        .onChange(of: controller.transitionSettings) { _, next in
            if !isEditingThreshold { draftSilenceThresholdDb = next.silenceThresholdDb }
            if !isEditingMinGap { draftMinSilenceGapSeconds = next.minSilenceGapSeconds }
        }
        .onDisappear {
            if isEditingThreshold {
                isEditingThreshold = false
                if abs(controller.transitionSettings.silenceThresholdDb - draftSilenceThresholdDb) > 0.01 {
                    controller.transitionSettings.silenceThresholdDb = draftSilenceThresholdDb
                }
            }
            if isEditingMinGap {
                isEditingMinGap = false
                if abs(controller.transitionSettings.minSilenceGapSeconds - draftMinSilenceGapSeconds) > 0.01 {
                    controller.transitionSettings.minSilenceGapSeconds = draftMinSilenceGapSeconds
                }
            }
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
            Toggle("Skip by Seconds on Lock Screen", isOn: $controller.useSkipIntervalOnLockScreen)
            if controller.useSkipIntervalOnLockScreen {
                Picker("Skip Interval", selection: $controller.lockScreenSkipIntervalSeconds) {
                    Text("10 s").tag(10.0)
                    Text("15 s").tag(15.0)
                    Text("30 s").tag(30.0)
                }
                .pickerStyle(.segmented)
            }

            Picker("Previous Restarts Song After", selection: $controller.previousTrackRestartThresholdSeconds) {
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
                        Button(role: .destructive) {
                            controller.setBluetoothAutoResume(false, forDeviceName: device)
                        } label: {
                            Text("Remove")
                                .font(.caption)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("Lock Screen, Volume & Bluetooth")
        } footer: {
            Text("The Lock Screen can show buttons that jump 10, 15 or 30 seconds instead of Next and Previous. With auto-resume, music goes on by itself when a Bluetooth device connects, but only on the devices you turn on here.")
        }
    }
}

private struct PlaybackAlbumSwipeToggleRow: View {
    @ObservedObject var controller: MobilePlaybackController
    let isUsed: Bool
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Swipe Artwork Changes Album", isOn: $controller.artworkSwipeNavigatesAlbums)
                .disabled(!isUsed)
            if !isUsed {
                Text("Set a gesture to “Previous / Next Song” to use this.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }
}

extension MobileGesturePreferences {
    /// Only a gesture that goes to the next song can go to the next album instead.
    var canChangeSongs: Bool {
        [swipeHorizontalAction, doubleTapAction, longPressAction].contains(.nextPreviousTrack)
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
        let minutes = (seconds / 60).rounded()
        return shortTimeText(minutes * 60, in: minutes >= 60 ? [.hours, .minutes] : [.minutes])
    }

    var body: some View {
        Section {
            if let dose = metersState.todayHearingDose, dose.listeningSeconds > 0 {
                LabeledContent("Today's Listening") {
                    Text(formattedMinutes(dose.listeningSeconds))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                LabeledContent("Estimated Level (Leq)") {
                    Text(shownNumber("%.1f dB SPL", dose.estimatedEquivalentSPLdB))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                LabeledContent("NIOSH Daily Dose") {
                    Text(shownNumber("%.1f%%", dose.nioshDosePercent))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(dose.nioshDosePercent >= 80 ? palette.criticalColor : palette.secondaryInk)
                }
                LabeledContent("WHO-ITU Daily Dose") {
                    Text(shownNumber("%.1f%%", dose.whoDosePercent))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(dose.whoDosePercent >= 80 ? palette.criticalColor : palette.secondaryInk)
                }
            } else {
                Text("No listening dose recorded today yet.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryInk)
            }
        } header: {
            HStack(spacing: 6) {
                Text("Hearing Safety (On-Device)")
                MobileInfoPopoverButton(
                    title: String(localized: "On-Device Hearing Safety"),
                    message: String(localized: "Estimated from the volume of this device and the reference level in Night Contour, with the limits of NIOSH (85 dB for 8 hours a day) and WHO-ITU (80 dB for 40 hours a week). Stored only on this device.")
                )
            }
        }
        .task {
            await controller.refreshTodayHearingDose()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await controller.refreshTodayHearingDose() }
        }
    }
}
