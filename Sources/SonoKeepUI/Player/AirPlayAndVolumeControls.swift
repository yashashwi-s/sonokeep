import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

// MARK: - App Volume Formatting & Bypass Logic

/// Pure formatting and stepping helpers for the dedicated in-app volume control (Opus Spec 9.6).
public enum AppVolumeFormatter {
    /// Shown while a DSD stream is sent untouched to the DAC, the only case where the app cannot change the level.
    public static let dsdVolumeLockedLabel = String(localized: "DSD: set the volume on your DAC")
    /// Shown for exclusive PCM output while the slider is below 100%.
    public static let bitPerfectVolumeHint = String(localized: "Set to 100% for bit-perfect")
    public static let defaultStepDelta: Float = 0.05

    /// Clamps a raw volume scalar into `0.0...1.0`, mapping NaN/negative to `0.0`.
    public static func clamped(_ volume: Float) -> Float {
        guard volume.isFinite else { return 0.0 }
        return max(0.0, min(1.0, volume))
    }

    /// Steps volume up or down (e.g. for Cmd+Up / Cmd+Down) and clamps cleanly to `0.0...1.0`.
    public static func stepVolume(_ current: Float, delta: Float = defaultStepDelta) -> Float {
        let next = clamped(current) + delta
        let rounded = (next * 100.0).rounded() / 100.0
        return clamped(rounded)
    }

    /// Returns rounded integer percentage (`0...100`), returning `0` when muted.
    public static func percentage(for volume: Float, isMuted: Bool) -> Int {
        if isMuted { return 0 }
        return Int((clamped(volume) * 100.0).rounded())
    }

    /// The gain the engine really applies for this slider position, in decibels.
    /// Uses the engine's own slider curve so the readout always matches Signal Path.
    /// Returns `-.infinity` when muted or silent.
    @MainActor
    public static func decibels(for volume: Float, isMuted: Bool) -> Double {
        let gain = Double(AudioPlaybackEngine.perceptualVolumeToLinear(clamped(volume)))
        if isMuted || gain <= 0 {
            return -.infinity
        }
        return 20.0 * log10(gain)
    }

    /// The short line shown under the slider, or `nil` when there is nothing to explain.
    public static func volumeNote(for volume: Float, isVolumeLocked: Bool, isExclusivePCM: Bool) -> String? {
        if isVolumeLocked { return dsdVolumeLockedLabel }
        if isExclusivePCM && clamped(volume) < 0.9999 { return bitPerfectVolumeHint }
        return nil
    }

    /// Formats percentage text (e.g. `"100%"`, `"50%"`, `"0%"`).
    public static func formattedPercentage(for volume: Float, isMuted: Bool) -> String {
        "\(percentage(for: volume, isMuted: isMuted))%"
    }

    /// Formats relative decibel readout using ASCII hyphen (never em/en dashes), e.g. `"0.0 dB"`, `"-30.0 dB"`, `"-inf dB"`.
    @MainActor
    public static func formattedDecibels(for volume: Float, isMuted: Bool) -> String {
        let db = decibels(for: volume, isMuted: isMuted)
        guard db.isFinite else { return "-inf dB" }
        if abs(db) < 0.05 {
            return shownNumber("%.1f dB", 0.0)
        }
        return shownNumber("%.1f dB", db)
    }

    /// Formats the combined monospaced readout shown beside the in-app volume slider.
    /// While the level is locked for DSD the stream always plays at 100%.
    @MainActor
    public static func formattedReadout(
        for volume: Float,
        isMuted: Bool,
        isVolumeLocked: Bool = false
    ) -> String {
        let volume: Float = isVolumeLocked ? 1.0 : volume
        let pct = formattedPercentage(for: volume, isMuted: isMuted)
        let db = formattedDecibels(for: volume, isMuted: isMuted)
        return "\(pct) · \(db)"
    }

    /// Accessibility value for VoiceOver on the volume control.
    @MainActor
    public static func accessibilityValue(
        for volume: Float,
        isMuted: Bool,
        isVolumeLocked: Bool = false
    ) -> String {
        if isMuted {
            return String(localized: "Muted")
        }
        if isVolumeLocked {
            return dsdVolumeLockedLabel
        }
        let pct = percentage(for: volume, isMuted: false)
        let db = formattedDecibels(for: volume, isMuted: false)
        return String(localized: "\(pct) percent, \(db)")
    }
}

// MARK: - Dedicated In-App Volume Control (Opus Spec 9.6)

/// Dedicated in-app volume control (`0.0...1.0`, Cmd+Up / Cmd+Down, independent of macOS system volume).
/// The slider is locked only while DSD is sent untouched to the DAC. The mute button always works.
public struct AppVolumeControlView: View {
    @Binding public var volume: Float
    @Binding public var isMuted: Bool
    public let isVolumeLocked: Bool
    public let isExclusivePCM: Bool
    public let isMacVolume: Bool
    public let showReadout: Bool
    public let sliderWidth: CGFloat
    /// Set while macOS keeps the output silent whatever this slider says.
    private let systemSilence: SystemOutputSilence?
    private let onUnmuteSystem: (() -> Void)?
    /// Hears every slider step. `volume` follows a few times a second, because each change redraws much of the window.
    private let onPreview: ((Float) -> Void)?

    @State private var draft: Float?
    @State private var isDragging = false
    @State private var commitTask: Task<Void, Never>?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public init(
        volume: Binding<Float>,
        isMuted: Binding<Bool>,
        isVolumeLocked: Bool = false,
        isExclusivePCM: Bool = false,
        isMacVolume: Bool = false,
        showReadout: Bool = true,
        sliderWidth: CGFloat = 88,
        systemSilence: SystemOutputSilence? = nil,
        onUnmuteSystem: (() -> Void)? = nil,
        onPreview: ((Float) -> Void)? = nil
    ) {
        self.systemSilence = systemSilence
        self.onUnmuteSystem = onUnmuteSystem
        self._volume = volume
        self._isMuted = isMuted
        self.isVolumeLocked = isVolumeLocked
        self.isExclusivePCM = isExclusivePCM
        self.isMacVolume = isMacVolume
        self.showReadout = showReadout
        self.sliderWidth = sliderWidth
        self.onPreview = onPreview
    }

    /// What the control shows: the slider's own value while it moves, the app's volume otherwise.
    private var shownVolume: Float { draft ?? volume }

    private func sliderMoved(to value: Float) {
        guard let onPreview else {
            volume = value
            return
        }
        draft = value
        onPreview(value)
        guard commitTask == nil else { return }
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            commitDraft()
        }
    }

    private func commitDraft() {
        commitTask?.cancel()
        commitTask = nil
        if let draft, volume != draft { volume = draft }
        if !isDragging { draft = nil }
    }

    private var note: String? {
        AppVolumeFormatter.volumeNote(for: shownVolume, isVolumeLocked: isVolumeLocked, isExclusivePCM: isExclusivePCM)
    }

    private var sliderHelp: String {
        if isVolumeLocked {
            return String(localized: "DSD plays untouched, so the app cannot change its level. Use the volume on your DAC or amplifier. Mute still works.")
        }
        if isMacVolume {
            return String(localized: "Mac volume (⌘↑ / ⌘↓): \(AppVolumeFormatter.percentage(for: shownVolume, isMuted: isMuted))%")
        }
        let readout = AppVolumeFormatter.formattedReadout(for: shownVolume, isMuted: isMuted)
        let base = String(localized: "In-app volume (⌘↑ / ⌘↓): \(readout)")
        return note.map { "\(base). \($0)" } ?? base
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            controlRow
            // The line keeps its height while exclusive output is on, so dragging past 100% never moves anything.
            if showReadout && (isVolumeLocked || isExclusivePCM) {
                Text(note ?? AppVolumeFormatter.bitPerfectVolumeHint)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .opacity(note == nil ? 0 : 1)
                    .accessibilityHidden(note == nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("In-app volume")
        .accessibilityValue(
            AppVolumeFormatter.accessibilityValue(
                for: shownVolume,
                isMuted: isMuted,
                isVolumeLocked: isVolumeLocked
            )
        )
    }

    private var controlRow: some View {
        HStack(spacing: SKTokens.space4) {
            Button {
                if let onUnmuteSystem, systemSilence != nil, !isMuted {
                    onUnmuteSystem()
                } else {
                    isMuted.toggle()
                }
            } label: {
                Image(systemName: speakerSymbolName)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(muteButtonColor)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(muteButtonHelp)
            .accessibilityLabel(muteButtonHelp)

            Slider(
                value: Binding<Double>(
                    get: { isMuted ? 0 : (isVolumeLocked ? 1 : Double(AppVolumeFormatter.clamped(shownVolume))) },
                    set: { newValue in
                        guard !isVolumeLocked else { return }
                        let clamped = AppVolumeFormatter.clamped(Float(newValue))
                        if isMuted && clamped > 0 {
                            isMuted = false
                        }
                        sliderMoved(to: clamped)
                    }
                ),
                in: 0.0...1.0,
                onEditingChanged: { editing in
                    isDragging = editing
                    if !editing { commitDraft() }
                }
            )
            .onDisappear {
                isDragging = false
                commitDraft()
            }
            .controlSize(.small)
            .tint(palette.secondaryInk)
            .frame(width: sliderWidth)
            .disabled(isVolumeLocked)
            .help(sliderHelp)
            .accessibilityLabel("In-app volume slider")
            .accessibilityValue(
                AppVolumeFormatter.accessibilityValue(
                    for: shownVolume,
                    isMuted: isMuted,
                    isVolumeLocked: isVolumeLocked
                )
            )
            .accessibilityAdjustableAction { direction in
                guard !isVolumeLocked else { return }
                let delta: Float = (direction == .increment)
                    ? AppVolumeFormatter.defaultStepDelta
                    : -AppVolumeFormatter.defaultStepDelta
                isMuted = false
                volume = AppVolumeFormatter.stepVolume(volume, delta: delta)
            }

            if showReadout {
                Text(
                    systemSilence.map(SystemOutputSilenceText.readout) ?? (isMacVolume && !isMuted ? "\(AppVolumeFormatter.percentage(for: shownVolume, isMuted: false))%" : nil) ?? AppVolumeFormatter.formattedReadout(
                        for: shownVolume,
                        isMuted: isMuted,
                        isVolumeLocked: isVolumeLocked
                    )
                )
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(isMuted ? palette.tertiaryInk : palette.secondaryInk)
                .lineLimit(1)
                .frame(minWidth: 104, alignment: .trailing)
            }
        }
    }

    private var muteButtonColor: Color {
        if isMuted { return palette.tertiaryInk }
        return systemSilence == nil ? palette.secondaryInk : palette.cautionTextColor
    }

    private var muteButtonHelp: String {
        if isMuted { return String(localized: "Unmute in-app audio") }
        return systemSilence.map(SystemOutputSilenceText.help) ?? String(localized: "Mute in-app audio")
    }

    private var speakerSymbolName: String {
        let effective: Float = isVolumeLocked ? 1.0 : AppVolumeFormatter.clamped(shownVolume)
        if isMuted || effective <= 0.001 || systemSilence != nil {
            return "speaker.slash.fill"
        } else if effective < 0.34 {
            return "speaker.wave.1.fill"
        } else if effective < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }
}

/// Convenience wrapper binding `AppVolumeControlView` directly to `AppState` for the transport bar.
public struct TransportAppVolumeControlView: View {
    @EnvironmentObject private var appState: AppState
    public let showReadout: Bool
    public let sliderWidth: CGFloat

    public init(showReadout: Bool = true, sliderWidth: CGFloat = 84) {
        self.showReadout = showReadout
        self.sliderWidth = sliderWidth
    }

    public var body: some View {
        Control(system: appState.playbackEngine.systemOutputVolume, showReadout: showReadout, sliderWidth: sliderWidth)
    }

    /// Follows the volume keys of the keyboard while the slider stands for the Mac's volume.
    private struct Control: View {
        @EnvironmentObject private var appState: AppState
        @ObservedObject var system: SystemOutputVolume
        let showReadout: Bool
        let sliderWidth: CGFloat

        var body: some View {
            let engine = appState.playbackEngine
            let isMacVolume = appState.usesMacVolume
            AppVolumeControlView(
                volume: isMacVolume
                    ? Binding(get: { system.level ?? 1 }, set: { appState.setVolume($0) })
                    : $appState.volume,
                isMuted: $appState.isMuted,
                isVolumeLocked: appState.isVolumeLocked,
                isExclusivePCM: !isMacVolume && appState.fullVolumeMakesBitPerfect,
                isMacVolume: isMacVolume,
                showReadout: showReadout,
                sliderWidth: sliderWidth,
                systemSilence: appState.systemOutputSilence,
                onUnmuteSystem: { appState.unmuteSystemOutput() },
                onPreview: { isMacVolume ? engine.setSystemOutputVolume($0) : engine.previewVolume($0) }
            )
            .contextMenu { VolumeOwnerPicker().pickerStyle(.inline) }
        }
    }
}

/// Whose volume the slider changes.
struct VolumeOwnerPicker: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        RowPicker("Volume slider changes", selection: Binding(
            get: { appState.wantsMacVolume },
            set: { appState.setWantsMacVolume($0) }
        )) {
            Text("SonoKeep only").tag(false)
            Text("The Mac’s volume").tag(true)
        }
    }
}

// MARK: - AirPlay speakers

/// Opens macOS Sound settings, where macOS connects an AirPlay speaker and makes it an output device SonoKeep can use.
///
/// AVKit's AirPlay button is no use here: it only redirects sound played by an `AVPlayer`, and SonoKeep plays through
/// its own engine. The speaker would look selected while the Mac kept playing.
struct AirPlaySoundSettingsButton: View {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")
    static let explanation = String(localized: "Connect an AirPlay speaker in macOS Sound settings. It then appears here as an output.")
    static let unconnectedSpeakerNote = String(localized: "Connect in Sound settings")

    var body: some View {
        Button("Open Sound Settings") {
            if let url = Self.settingsURL { NSWorkspace.shared.open(url) }
        }
        .accessibilityHint(Self.explanation)
    }
}

// MARK: - Audio Output Popover (Opus Spec 9.6, Shortcut Option+Cmd+O)

/// Table-stakes Audio Output popover (Opus Spec 9.6, shortcut `⌥⌘O`):
/// - **This Mac**: CoreAudio output devices, with a `BIT-PERFECT` label on the active one while the sound really is.
/// - **AirPlay**: speakers macOS is connected to, a way to connect one, speakers found on the network, and the note `"AirPlay · not bit-perfect"`.
public struct AudioOutputPopoverView: View {
    public static let bitPerfectBadgeLabel = "BIT-PERFECT"
    public static let bitPerfectCapableLabel = String(localized: "Bit-perfect capable")
    public static let airPlayNote = String(localized: "AirPlay · not bit-perfect")
    public static let shortcutHint = "⌥⌘O"

    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refreshRotationDegrees: Double = 0
    @State private var isFindingSpeakers = false

    public init() {}

    /// What the output list may say about a device.
    public enum BitPerfectBadge: Sendable, Hashable {
        /// The sound playing right now reaches this device unaltered.
        case live
        /// The device is set up for it, but that is not what is happening right now.
        case capable
    }

    /// `BIT-PERFECT` describes the live signal, never a setting. AirPlay and Bluetooth never qualify.
    public static func bitPerfectBadge(
        device: AudioDeviceInfo,
        settings: PerDeviceAudioSettings?,
        signalPath: SignalPathInfo?,
        isActiveDevice: Bool
    ) -> BitPerfectBadge? {
        guard device.transportType != .airPlay && device.transportType != .bluetooth else {
            return nil
        }
        if isActiveDevice, signalPath?.badge == .bitPerfect {
            return .live
        }
        if let settings, device.supportsHogMode, settings.bitPerfectEnabled, settings.exclusiveModeEnabled {
            return .capable
        }
        return nil
    }

    private var localCoreAudioDevices: [AudioDeviceInfo] {
        let nonAirPlay = appState.outputDevices.filter { $0.transportType != .airPlay }
        return nonAirPlay.isEmpty ? appState.outputDevices : nonAirPlay
    }

    private var mountedAirPlayDevices: [AudioDeviceInfo] {
        appState.outputDevices.filter { $0.transportType == .airPlay }
    }

    private var disconnectedSavedDeviceUIDs: [String] {
        let connectedUIDs = Set(appState.outputDevices.map(\.uid))
        return appState.preferences.perDeviceAudioSettings.keys
            .filter { !connectedUIDs.contains($0) }
            .sorted()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            popoverHeader
            hairlineDivider

            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    SignalPathPopoverView(embedded: true)
                    hairlineDivider
                    thisMacSection
                    hairlineDivider
                    airPlaySection
                }
                .padding(SKTokens.space16)
            }
            .frame(maxHeight: 560)
        }
        .frame(width: 392)
        .background(palette.background)
        .onAppear {
            appState.refreshAudioDevices()
        }
        .onDisappear {
            if isFindingSpeakers {
                isFindingSpeakers = false
                appState.endOutputDiscovery()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio Output, Signal Path, and AirPlay")
    }

    // MARK: - Header

    private var popoverHeader: some View {
        HStack(spacing: SKTokens.space8) {
            Text("Audio Output")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Text(Self.shortcutHint)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.tertiaryInk)

            Spacer()

            Button {
                appState.refreshAudioDevices()
                if !reduceMotion {
                    withAnimation(.easeOut(duration: 0.35)) {
                        refreshRotationDegrees += 360
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .rotationEffect(.degrees(refreshRotationDegrees))
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh output devices")
            .accessibilityLabel("Refresh output devices")
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
    }

    // MARK: - Section 1: This Mac (CoreAudio Devices)

    private var thisMacSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text("THIS MAC")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            if localCoreAudioDevices.isEmpty {
                Text("No CoreAudio output devices detected.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.vertical, SKTokens.space4)
            } else {
                VStack(spacing: SKTokens.space4) {
                    ForEach(localCoreAudioDevices) { device in
                        coreAudioDeviceRow(device)
                    }
                }
            }

            if let active = appState.activeOutputDevice, active.transportType != .airPlay {
                activeDeviceBitPerfectStrip(for: active)
            }

            VStack(alignment: .leading, spacing: 3) {
                VolumeOwnerPicker()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .font(SKTokens.captionFont(textSize))
                if appState.wantsMacVolume, !appState.usesMacVolume {
                    Text("This output has no volume the Mac can set, so the slider changes SonoKeep only.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, SKTokens.space4)

            if !disconnectedSavedDeviceUIDs.isEmpty {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    Text("DISCONNECTED")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .padding(.top, SKTokens.space4)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(disconnectedSavedDeviceUIDs, id: \.self) { uid in
                        let saved = appState.preferences.perDeviceAudioSettings[uid]
                        HStack(spacing: SKTokens.space8) {
                            Image(systemName: "cable.connector.slash")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .frame(width: 20, alignment: .center)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(Self.friendlyDeviceName(forUID: uid))
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                                Text(Self.savedSettingsSummary(saved))
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Text("Disconnected")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .padding(.horizontal, SKTokens.space8)
                        .padding(.vertical, SKTokens.space4)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(Self.friendlyDeviceName(forUID: uid)), Disconnected, \(Self.savedSettingsSummary(saved))")
                    }
                }
            }
        }
    }

    internal static func friendlyDeviceName(forUID uid: String) -> String {
        let components = uid.components(separatedBy: ":")
        if let last = components.last, !last.isEmpty, last.count >= 3 {
            return last.replacingOccurrences(of: "_", with: " ")
        }
        return uid
    }

    internal static func savedSettingsSummary(_ settings: PerDeviceAudioSettings?) -> String {
        guard let settings else { return String(localized: "Saved DAC profile") }
        var tags: [String] = []
        if settings.bitPerfectEnabled { tags.append(String(localized: "Bit-Perfect")) }
        if settings.exclusiveModeEnabled { tags.append(String(localized: "Exclusive")) }
        if settings.dsdOverPCM { tags.append(String(localized: "DoP")) }
        if let maxRate = settings.maxSampleRateHz, maxRate > 0 {
            tags.append(String(localized: "Max \(PlayerIcons.formatSampleRate(maxRate))"))
        }
        return tags.isEmpty ? String(localized: "Saved profile · waiting for reconnect") : tags.joined(separator: " · ")
    }

    private func coreAudioDeviceRow(_ device: AudioDeviceInfo) -> some View {
        let isActive = appState.activeOutputDevice?.uid == device.uid
        let settings = appState.preferences.perDeviceAudioSettings[device.uid]
        let badge = Self.bitPerfectBadge(
            device: device,
            settings: settings,
            signalPath: appState.signalPath,
            isActiveDevice: isActive
        )
        let spokenBadge: String
        switch badge {
        case .live?: spokenBadge = ", " + String(localized: "Bit-Perfect")
        case .capable?: spokenBadge = ", " + Self.bitPerfectCapableLabel
        case nil: spokenBadge = ""
        }

        return Button {
            appState.selectOutputDevice(device)
        } label: {
            HStack(spacing: SKTokens.space8) {
                Image(systemName: PlayerIcons.symbol(for: device.transportType))
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(isActive ? palette.ink : palette.secondaryInk)
                    .frame(width: 20, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: SKTokens.space8) {
                        Text(device.name)
                            .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .layoutPriority(1)

                        if device.isDefault {
                            Text("Default")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .fixedSize()
                        }

                        Spacer(minLength: 4)

                        switch badge {
                        case .some(.live):
                            Text(Self.bitPerfectBadgeLabel)
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .fixedSize()
                                .padding(.horizontal, SKTokens.space4)
                                .padding(.vertical, 2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                        .stroke(
                                            palette.hairline,
                                            lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                                        )
                                )
                                .help("The music reaches this device exactly as it is in the file.")
                        case .some(.capable):
                            Text(Self.bitPerfectCapableLabel)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .fixedSize()
                                .padding(.vertical, 2)
                                .help("Set up for unaltered playback, but the sound is being changed or nothing is playing. See Signal Path.")
                        case .none:
                            EmptyView()
                        }
                    }

                    Text(coreAudioDetailLine(device))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                if isActive {
                    Image(systemName: "checkmark")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 16, alignment: .center)
                }
            }
            .padding(.horizontal, SKTokens.space8)
            .padding(.vertical, SKTokens.space8)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .fill(isActive ? palette.surface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(
                        isActive ? palette.hairline : Color.clear,
                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(device.name), \(coreAudioDetailLine(device))\(spokenBadge)")
        .accessibilityValue(isActive ? "Active output device" : "Not selected")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func coreAudioDetailLine(_ device: AudioDeviceInfo) -> String {
        var parts = [
            PlayerIcons.transportName(for: device.transportType),
            PlayerIcons.formatSampleRate(device.nominalSampleRate),
            "\(device.outputChannels)ch"
        ]
        if device.supportsHogMode {
            parts.append(String(localized: "Exclusive capable"))
        }
        return parts.joined(separator: " · ")
    }

    private var exclusiveActiveText: String {
        if appState.playbackEngine.isDoPActive {
            return String(localized: "Exclusive · set the volume on your DAC")
        }
        if appState.fullVolumeMakesBitPerfect, AppVolumeFormatter.clamped(appState.volume) < 0.9999 {
            return String(localized: "Exclusive · set volume to 100% for bit-perfect")
        }
        return String(localized: "Exclusive Mode active")
    }

    private func activeDeviceBitPerfectStrip(for device: AudioDeviceInfo) -> some View {
        let current = appState.preferences.perDeviceAudioSettings[device.uid]
            ?? PerDeviceAudioSettings(deviceUID: device.uid)
        let isExclusiveLive = appState.signalPath.isExclusiveMode || appState.playbackEngine.isExclusiveModeActive

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            if let silence = appState.systemOutputSilence {
                HStack(spacing: SKTokens.space8) {
                    Image(systemName: "speaker.slash.fill")
                        .foregroundStyle(palette.cautionTextColor)
                        .accessibilityHidden(true)
                    Text(SystemOutputSilenceText.title(silence, deviceName: device.name))
                        .foregroundStyle(palette.cautionTextColor)
                    Spacer()
                    Button(SystemOutputSilenceText.action(silence)) { appState.unmuteSystemOutput() }
                        .controlSize(.small)
                }
                .font(SKTokens.captionFont(textSize))
            }

            HStack(spacing: SKTokens.space12) {
                Toggle("Bit-Perfect Mode", isOn: Binding(
                    get: { current.bitPerfectEnabled },
                    set: { enabled in
                        var updated = current
                        updated.bitPerfectEnabled = enabled
                        if !enabled {
                            updated.dsdOverPCM = false
                            updated.exclusiveModeEnabled = false
                        }
                        appState.updatePerDeviceSettings(updated)
                    }
                ))
                .accentCheckbox()
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.ink)
                .help(AudioOutputWording.bitPerfect(device: device, settings: current))

                if device.supportsHogMode {
                    Toggle("Exclusive Mode", isOn: Binding(
                        get: { current.exclusiveModeEnabled },
                        set: { enabled in
                            var updated = current
                            updated.exclusiveModeEnabled = enabled
                            if enabled { updated.bitPerfectEnabled = true }
                            appState.updatePerDeviceSettings(updated)
                        }
                    ))
                    .accentCheckbox()
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.ink)
                    .help("Other apps cannot use this device while SonoKeep is playing.")
                }

                Spacer()
            }

            if device.supportsHogMode && (current.exclusiveModeEnabled || isExclusiveLive) {
                HStack(spacing: SKTokens.space4) {
                    if isExclusiveLive {
                        Image(systemName: "lock.fill")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                        Text(exclusiveActiveText)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.ink)
                    } else if appState.playbackStatus == .playing {
                        Image(systemName: "exclamationmark.triangle")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.cautionTextColor)
                            .accessibilityHidden(true)
                        Text("Exclusive Mode busy · using shared output")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.cautionTextColor)
                    } else {
                        Image(systemName: "lock.open")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityHidden(true)
                        Text("Exclusive Mode armed · engages during playback")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(SKTokens.space8)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .stroke(
                    palette.hairline,
                    lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
    }

    // MARK: - Section 2: AirPlay & Multi-Room Network Renderers

    private var airPlaySection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack(spacing: SKTokens.space8) {
                Text("AIRPLAY")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                AirPlaySoundSettingsButton()
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if mountedAirPlayDevices.isEmpty {
                Text(AirPlaySoundSettingsButton.explanation)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Required honest resampling note (Opus Spec 9.6)
            HStack(spacing: SKTokens.space4) {
                Image(systemName: "info.circle")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)
                Text(Self.airPlayNote)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, SKTokens.space8)
            .padding(.vertical, SKTokens.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(
                        palette.hairline,
                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.airPlayNote)

            if !mountedAirPlayDevices.isEmpty {
                VStack(spacing: SKTokens.space4) {
                    ForEach(mountedAirPlayDevices) { device in
                        mountedAirPlayDeviceRow(device)
                    }
                }
            }

            // The local network is searched only when the user asks for it here.
            if !isFindingSpeakers || appState.networkRenderers.isEmpty {
                HStack(spacing: SKTokens.space8) {
                    Text(isFindingSpeakers
                        ? "Looking for speakers on your network… Only AirPlay speakers can play from SonoKeep. Others are listed for information."
                        : "See which speakers are on your network.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: SKTokens.space4)

                    Button(isFindingSpeakers ? "Search Again" : "Find Network Speakers") {
                        if isFindingSpeakers {
                            appState.networkRendererDiscovery.stopDiscovery()
                            appState.networkRendererDiscovery.startDiscovery(includeSSDP: true)
                        } else {
                            isFindingSpeakers = true
                            appState.beginOutputDiscovery()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            if !appState.networkRenderers.isEmpty {
                VStack(spacing: SKTokens.space4) {
                    ForEach(appState.networkRenderers) { renderer in
                        networkRendererRow(renderer)
                    }
                }
            }
        }
    }

    private func mountedAirPlayDeviceRow(_ device: AudioDeviceInfo) -> some View {
        let isActive = appState.activeOutputDevice?.uid == device.uid
        return Button {
            appState.selectOutputDevice(device)
        } label: {
            HStack(spacing: SKTokens.space8) {
                Image(systemName: "airplayaudio")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(isActive ? palette.ink : palette.secondaryInk)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text("AirPlay CoreAudio · \(PlayerIcons.formatSampleRate(device.nominalSampleRate))")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer()

                if isActive {
                    Image(systemName: "checkmark")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, SKTokens.space8)
            .padding(.vertical, SKTokens.space8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .fill(isActive ? palette.surface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(
                        isActive ? palette.hairline : Color.clear,
                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func networkRendererRow(_ renderer: NetworkAudioRenderer) -> some View {
        let matchedCoreAudio = appState.networkRendererDiscovery.matchingCoreAudioDevice(
            for: renderer,
            in: appState.outputDevices
        )
        let isActive = matchedCoreAudio != nil && matchedCoreAudio?.uid == appState.activeOutputDevice?.uid

        if let coreAudioDev = matchedCoreAudio {
            Button {
                appState.selectOutputDevice(coreAudioDev)
            } label: {
                networkRendererRowContent(
                    renderer: renderer,
                    matchedCoreAudio: coreAudioDev,
                    trailingText: isActive ? nil : String(localized: "Select"),
                    isActive: isActive
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(renderer.name), \(renderer.rendererProtocol.displayName)")
            .accessibilityValue(isActive ? "Active output device" : "Ready to select")
            .accessibilityAddTraits(isActive ? .isSelected : [])
        } else {
            let statusLabel: String = (renderer.rendererProtocol == .airPlay || renderer.rendererProtocol == .raop)
                ? AirPlaySoundSettingsButton.unconnectedSpeakerNote
                : String(localized: "Detected (read-only)")
            networkRendererRowContent(
                renderer: renderer,
                matchedCoreAudio: nil,
                trailingText: statusLabel,
                isActive: false
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(renderer.name), \(renderer.rendererProtocol.displayName), \(statusLabel)")
        }
    }

    private func networkRendererRowContent(
        renderer: NetworkAudioRenderer,
        matchedCoreAudio: AudioDeviceInfo?,
        trailingText: String?,
        isActive: Bool
    ) -> some View {
        HStack(spacing: SKTokens.space8) {
            Image(systemName: PlayerIcons.symbol(for: renderer.rendererProtocol))
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(isActive ? palette.ink : palette.secondaryInk)
                .frame(width: 18, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(renderer.name)
                    .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                Text(networkRendererSubtitle(renderer, matchedCoreAudio: matchedCoreAudio))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: SKTokens.space4)

            if isActive {
                Image(systemName: "checkmark")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.accent)
            } else if let trailingText {
                Text(trailingText)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
        .padding(.horizontal, SKTokens.space8)
        .padding(.vertical, SKTokens.space8)
        .contentShape(Rectangle())
        .background(isActive ? palette.surface : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .stroke(
                    isActive ? palette.hairline : Color.clear,
                    lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
    }

    private func networkRendererSubtitle(
        _ renderer: NetworkAudioRenderer,
        matchedCoreAudio: AudioDeviceInfo?
    ) -> String {
        var parts = [renderer.rendererProtocol.displayName]
        if matchedCoreAudio != nil {
            parts.append(String(localized: "Ready"))
        } else if let host = renderer.host, !host.isEmpty {
            parts.append(host)
        } else if let model = renderer.model, !model.isEmpty {
            parts.append(model)
        }
        return parts.joined(separator: " · ")
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }
}

extension AppState {
    /// Whether the volume is what stands between this song and bit-perfect. A lossy or mono file, one with 32 bits, another
    /// sample rate at the output or Exclusive Mode alone never get there, so nothing may promise it.
    var fullVolumeMakesBitPerfect: Bool {
        signalPath.isBitPerfectAtFullVolume == true && !playbackEngine.isDoPActive
    }
}

enum AudioOutputWording {
    /// Bit-Perfect Mode does its work only together with Exclusive Mode, so the text says which of the two is missing.
    static func bitPerfect(device: AudioDeviceInfo, settings: PerDeviceAudioSettings) -> String {
        if settings.exclusiveModeEnabled, device.supportsHogMode {
            return String(localized: "Sends the file's audio unchanged. EQ, ReplayGain and other effects are skipped.")
        }
        return device.supportsHogMode
            ? String(localized: "Works together with Exclusive Mode. Until that is on, EQ and other effects still apply.")
            : String(localized: "This device has no Exclusive Mode, so EQ and other effects still apply.")
    }
}

/// Words for an output that macOS keeps silent, so that the slider's "100%" is never the only thing on screen.
enum SystemOutputSilenceText {
    static func title(_ silence: SystemOutputSilence, deviceName: String) -> String {
        switch silence {
        case .muted: return String(localized: "“\(deviceName)” is muted in macOS")
        case .turnedDown: return String(localized: "“\(deviceName)” is turned all the way down in macOS")
        }
    }

    static func action(_ silence: SystemOutputSilence) -> String {
        silence == .muted ? String(localized: "Unmute") : String(localized: "Turn Up")
    }

    static func readout(_ silence: SystemOutputSilence) -> String {
        silence == .muted ? String(localized: "Muted by macOS") : String(localized: "Turned down")
    }

    static func help(_ silence: SystemOutputSilence) -> String {
        silence == .muted
            ? String(localized: "This output is muted in macOS. Click to unmute it.")
            : String(localized: "The volume of this output is at zero in macOS. Click to turn it up.")
    }
}
