import AppKit
import AVKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

// MARK: - App Volume Formatting & Bypass Logic

/// Pure formatting and stepping helpers for the dedicated in-app volume control (Opus Spec 9.6).
public enum AppVolumeFormatter {
    public static let bitPerfectBypassLabel = "Device volume (digital volume bypassed)"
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

    /// Computes relative gain in decibels (`20 * log10(v)`), returning `-.infinity` when muted or silent.
    public static func decibels(for volume: Float, isMuted: Bool) -> Double {
        let v = Double(clamped(volume))
        if isMuted || v <= 0.0001 {
            return -.infinity
        }
        if v >= 0.9999 {
            return 0.0
        }
        return 20.0 * log10(v)
    }

    /// Formats percentage text (e.g. `"100%"`, `"50%"`, `"0%"`).
    public static func formattedPercentage(for volume: Float, isMuted: Bool) -> String {
        "\(percentage(for: volume, isMuted: isMuted))%"
    }

    /// Formats relative decibel readout using ASCII hyphen (never em/en dashes), e.g. `"0.0 dB"`, `"-6.0 dB"`, `"-inf dB"`.
    public static func formattedDecibels(for volume: Float, isMuted: Bool) -> String {
        let db = decibels(for: volume, isMuted: isMuted)
        guard db.isFinite else { return "-inf dB" }
        if abs(db) < 0.05 {
            return "0.0 dB"
        }
        return String(format: "%.1f dB", db)
    }

    /// Formats the combined monospaced readout shown beside the in-app volume slider,
    /// or the honest bypass label when exclusive bit-perfect mode is active.
    public static func formattedReadout(
        for volume: Float,
        isMuted: Bool,
        isExclusiveBitPerfect: Bool
    ) -> String {
        if isExclusiveBitPerfect {
            return bitPerfectBypassLabel
        }
        let pct = formattedPercentage(for: volume, isMuted: isMuted)
        let db = formattedDecibels(for: volume, isMuted: isMuted)
        return "\(pct) · \(db)"
    }

    /// Accessibility value for VoiceOver on the volume control.
    public static func accessibilityValue(
        for volume: Float,
        isMuted: Bool,
        isExclusiveBitPerfect: Bool
    ) -> String {
        if isExclusiveBitPerfect {
            return bitPerfectBypassLabel
        }
        if isMuted {
            return "Muted"
        }
        let pct = percentage(for: volume, isMuted: false)
        let db = formattedDecibels(for: volume, isMuted: false)
        return "\(pct) percent, \(db)"
    }
}

// MARK: - Dedicated In-App Volume Control (Opus Spec 9.6)

/// Dedicated in-app volume control (`0.0...1.0`, Cmd+Up / Cmd+Down, independent of macOS system volume).
/// When `isExclusiveBitPerfect` is active, locks the control and shows `"Device volume (digital volume bypassed)"`.
public struct AppVolumeControlView: View {
    @Binding public var volume: Float
    @Binding public var isMuted: Bool
    public let isExclusiveBitPerfect: Bool
    public let showReadout: Bool
    public let sliderWidth: CGFloat

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        volume: Binding<Float>,
        isMuted: Binding<Bool>,
        isExclusiveBitPerfect: Bool = false,
        showReadout: Bool = true,
        sliderWidth: CGFloat = 88
    ) {
        self._volume = volume
        self._isMuted = isMuted
        self.isExclusiveBitPerfect = isExclusiveBitPerfect
        self.showReadout = showReadout
        self.sliderWidth = sliderWidth
    }

    public var body: some View {
        Group {
            if isExclusiveBitPerfect {
                exclusiveBypassView
            } else {
                interactiveSliderView
            }
        }
        .accessibilityElement(children: isExclusiveBitPerfect ? .combine : .contain)
        .accessibilityLabel("In-app volume")
        .accessibilityValue(
            AppVolumeFormatter.accessibilityValue(
                for: volume,
                isMuted: isMuted,
                isExclusiveBitPerfect: isExclusiveBitPerfect
            )
        )
    }

    private var exclusiveBypassView: some View {
        HStack(spacing: SKTokens.space4) {
            Image(systemName: "lock.fill")
                .font(SKTokens.monoCaption(textSize, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .frame(minWidth: showReadout ? 24 : 16, minHeight: showReadout ? 24 : 20)
                .accessibilityHidden(true)

            Text(showReadout ? AppVolumeFormatter.bitPerfectBypassLabel : "Device volume")
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .fixedSize(horizontal: !showReadout, vertical: false)
                .truncationMode(.tail)
        }
        .padding(.horizontal, showReadout ? SKTokens.space8 : 6)
        .padding(.vertical, 2)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .stroke(
                    palette.hairline,
                    lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
        .help("Exclusive bit-perfect output active. Adjust volume on your DAC or amplifier.")
    }

    private var interactiveSliderView: some View {
        HStack(spacing: SKTokens.space4) {
            Button {
                isMuted.toggle()
            } label: {
                Image(systemName: speakerSymbolName)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(isMuted ? palette.tertiaryInk : palette.secondaryInk)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isMuted ? "Unmute in-app audio" : "Mute in-app audio")
            .accessibilityLabel(isMuted ? "Unmute in-app audio" : "Mute in-app audio")

            Slider(
                value: Binding<Double>(
                    get: { Double(isMuted ? 0 : AppVolumeFormatter.clamped(volume)) },
                    set: { newValue in
                        let clamped = AppVolumeFormatter.clamped(Float(newValue))
                        if isMuted && clamped > 0 {
                            isMuted = false
                        }
                        volume = clamped
                    }
                ),
                in: 0.0...1.0
            )
            .controlSize(.small)
            .tint(palette.accent)
            .frame(width: sliderWidth)
            .help("In-app volume (⌘↑ / ⌘↓): \(AppVolumeFormatter.formattedReadout(for: volume, isMuted: isMuted, isExclusiveBitPerfect: false))")
            .accessibilityLabel("In-app volume slider")
            .accessibilityValue(
                AppVolumeFormatter.accessibilityValue(
                    for: volume,
                    isMuted: isMuted,
                    isExclusiveBitPerfect: false
                )
            )
            .accessibilityAdjustableAction { direction in
                let delta: Float = (direction == .increment)
                    ? AppVolumeFormatter.defaultStepDelta
                    : -AppVolumeFormatter.defaultStepDelta
                isMuted = false
                volume = AppVolumeFormatter.stepVolume(volume, delta: delta)
            }

            if showReadout {
                Text(
                    AppVolumeFormatter.formattedReadout(
                        for: volume,
                        isMuted: isMuted,
                        isExclusiveBitPerfect: false
                    )
                )
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(isMuted ? palette.tertiaryInk : palette.secondaryInk)
                .lineLimit(1)
                .frame(minWidth: 88, alignment: .trailing)
            }
        }
    }

    private var speakerSymbolName: String {
        let effective = AppVolumeFormatter.clamped(volume)
        if isMuted || effective <= 0.001 {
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

    private var isExclusiveBitPerfect: Bool {
        appState.signalPath.isExclusiveMode || appState.playbackEngine.isExclusiveModeActive
    }

    public var body: some View {
        AppVolumeControlView(
            volume: $appState.volume,
            isMuted: $appState.isMuted,
            isExclusiveBitPerfect: isExclusiveBitPerfect,
            showReadout: showReadout,
            sliderWidth: sliderWidth
        )
    }
}

// MARK: - Native AVKit AirPlay Route Picker Wrapper

/// Native macOS `AVKit.AVRoutePickerView` wrapper for system AirPlay 2 output routing.
public struct SKAirPlayRoutePickerView: NSViewRepresentable {
    @Environment(\.skPalette) private var palette

    public init() {}

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = true
        picker.setRoutePickerButtonColor(palette.inkNSColor, for: .normal)
        picker.setRoutePickerButtonColor(palette.buttonFillNSColor, for: .active)
        picker.setAccessibilityLabel("System AirPlay Picker")
        picker.setAccessibilityHelp("Choose AirPlay 2 speakers via macOS")
        return picker
    }

    public func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(palette.inkNSColor, for: .normal)
        nsView.setRoutePickerButtonColor(palette.buttonFillNSColor, for: .active)
    }
}

// MARK: - Audio Output Popover (Opus Spec 9.6, Shortcut Option+Cmd+O)

/// Multi-room AirPlay target selection state managed inside `AudioOutputPopoverView`.
public struct MultiRoomTargetState: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var isSelected: Bool
    public var volume: Float

    public init(id: String, isSelected: Bool = false, volume: Float = 0.8) {
        self.id = id
        self.isSelected = isSelected
        self.volume = AppVolumeFormatter.clamped(volume)
    }
}

/// Table-stakes Audio Output popover (Opus Spec 9.6, shortcut `⌥⌘O`):
/// - **This Mac**: CoreAudio output devices with `BIT-PERFECT` monospaced label and active checkmark.
/// - **AirPlay**: native `AVRoutePickerView`, discovered network renderers with multi-room toggles &
///   per-target volume sliders, and the required honest note `"AirPlay · resampled, not bit-perfect"`.
public struct AudioOutputPopoverView: View {
    public static let bitPerfectBadgeLabel = "BIT-PERFECT"
    public static let airPlayResampledNote = "AirPlay · resampled, not bit-perfect"
    public static let shortcutHint = "⌥⌘O"

    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refreshRotationDegrees: Double = 0

    public init() {}

    /// Determines whether a CoreAudio output device should display the `BIT-PERFECT` monospaced label.
    /// AirPlay and Bluetooth outputs never qualify as bit-perfect.
    public static func isBitPerfectEligible(
        device: AudioDeviceInfo,
        settings: PerDeviceAudioSettings?,
        signalPath: SignalPathInfo?,
        isActiveDevice: Bool
    ) -> Bool {
        guard device.transportType != .airPlay && device.transportType != .bluetooth else {
            return false
        }
        if isActiveDevice, let path = signalPath,
           path.badge == .bitPerfect || path.isExclusiveMode {
            return true
        }
        if let settings {
            if settings.bitPerfectEnabled && (settings.exclusiveModeEnabled || settings.autoSampleRateSwitching) {
                return true
            }
            if device.supportsHogMode && settings.exclusiveModeEnabled {
                return true
            }
        }
        return false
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
            appState.beginOutputDiscovery()
            appState.refreshAudioDevices()
        }
        .onDisappear {
            appState.endOutputDiscovery()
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
        guard let settings else { return "Saved DAC profile" }
        var tags: [String] = []
        if settings.bitPerfectEnabled { tags.append("Bit-Perfect") }
        if settings.exclusiveModeEnabled { tags.append("Exclusive") }
        if settings.dsdOverPCM { tags.append("DoP") }
        if let maxRate = settings.maxSampleRateHz, maxRate > 0 {
            tags.append("Max \(PlayerIcons.formatSampleRate(maxRate))")
        }
        return tags.isEmpty ? "Saved profile · waiting for reconnect" : tags.joined(separator: " · ")
    }

    private func coreAudioDeviceRow(_ device: AudioDeviceInfo) -> some View {
        let isActive = appState.activeOutputDevice?.uid == device.uid
        let settings = appState.preferences.perDeviceAudioSettings[device.uid]
        let isBitPerfect = Self.isBitPerfectEligible(
            device: device,
            settings: settings,
            signalPath: appState.signalPath,
            isActiveDevice: isActive
        )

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

                        if isBitPerfect {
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
        .accessibilityLabel("\(device.name), \(coreAudioDetailLine(device))\(isBitPerfect ? ", bit-perfect" : "")")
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
            parts.append("Exclusive capable")
        }
        return parts.joined(separator: " · ")
    }

    private func activeDeviceBitPerfectStrip(for device: AudioDeviceInfo) -> some View {
        let current = appState.preferences.perDeviceAudioSettings[device.uid]
            ?? PerDeviceAudioSettings(deviceUID: device.uid)
        let isExclusiveLive = appState.signalPath.isExclusiveMode || appState.playbackEngine.isExclusiveModeActive

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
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
                .toggleStyle(.checkbox)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.ink)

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
                    .toggleStyle(.checkbox)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.ink)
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
                        Text("Exclusive Mode active · digital volume bypassed")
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

                HStack(spacing: SKTokens.space8) {
                    Text("System Picker")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    SKAirPlayRoutePickerView()
                        .frame(width: 28, height: 24)
                }
            }

            // Required honest resampling note (Opus Spec 9.6)
            HStack(spacing: SKTokens.space4) {
                Image(systemName: "info.circle")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)
                Text(Self.airPlayResampledNote)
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
            .accessibilityLabel(Self.airPlayResampledNote)

            if !mountedAirPlayDevices.isEmpty {
                VStack(spacing: SKTokens.space4) {
                    ForEach(mountedAirPlayDevices) { device in
                        mountedAirPlayDeviceRow(device)
                    }
                }
            }

            if appState.networkRenderers.isEmpty {
                HStack(spacing: SKTokens.space8) {
                    Text("Scanning local network for AirPlay, OpenHome, and Cast speakers…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: SKTokens.space4)

                    Button("Rescan") {
                        appState.networkRendererDiscovery.stopDiscovery()
                        appState.networkRendererDiscovery.startDiscovery(includeSSDP: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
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
                    trailingText: isActive ? nil : "Select",
                    isActive: isActive
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(renderer.name), \(renderer.rendererProtocol.displayName)")
            .accessibilityValue(isActive ? "Active output device" : "Ready to select")
            .accessibilityAddTraits(isActive ? .isSelected : [])
        } else {
            let statusLabel: String = (renderer.rendererProtocol == .airPlay || renderer.rendererProtocol == .raop)
                ? "Use System Picker"
                : "Detected (read-only)"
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
            parts.append("Ready")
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
