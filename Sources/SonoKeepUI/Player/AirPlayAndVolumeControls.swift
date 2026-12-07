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
                .frame(minWidth: 24, minHeight: 24)
                .accessibilityHidden(true)

            Text(AppVolumeFormatter.bitPerfectBypassLabel)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, SKTokens.space8)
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
            .help("In-app volume (Cmd+Up / Cmd+Down): \(AppVolumeFormatter.formattedReadout(for: volume, isMuted: isMuted, isExclusiveBitPerfect: false))")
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

/// Native macOS `AVKit.AVRoutePickerView` wrapper for system AirPlay 2 & multi-room routing.
public struct SKAirPlayRoutePickerView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = true
        picker.setRoutePickerButtonColor(.labelColor, for: .normal)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        picker.setAccessibilityLabel("System AirPlay Picker")
        picker.setAccessibilityHelp("Choose AirPlay 2 speakers and multi-room groups via macOS")
        return picker
    }

    public func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(.labelColor, for: .normal)
        nsView.setRoutePickerButtonColor(.controlAccentColor, for: .active)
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

    @State private var multiRoomTargets: [String: MultiRoomTargetState] = [:]
    @State private var lastActiveDeviceUID: String?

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

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            popoverHeader
            hairlineDivider

            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    thisMacSection
                    hairlineDivider
                    airPlaySection
                }
                .padding(SKTokens.space16)
            }
            .frame(maxHeight: 520)
        }
        .frame(width: 360)
        .background(palette.background)
        .onAppear {
            appState.beginOutputDiscovery()
            appState.refreshAudioDevices()
            lastActiveDeviceUID = appState.activeOutputDevice?.uid
            syncMultiRoomStateFromDiscovery(appState.networkRenderers)
        }
        .onDisappear {
            appState.endOutputDiscovery()
        }
        .onChange(of: appState.activeOutputDevice?.uid) { _, newUID in
            lastActiveDeviceUID = newUID
        }
        .onChange(of: appState.networkRenderers) { _, newRenderers in
            syncMultiRoomStateFromDiscovery(newRenderers)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio Output and AirPlay")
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
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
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
        }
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

                        if device.isDefault {
                            Text("Default")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }

                    Text(coreAudioDetailLine(device))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                Spacer(minLength: SKTokens.space8)

                if isBitPerfect {
                    Text(Self.bitPerfectBadgeLabel)
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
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
                    Toggle("Exclusive / Hog Mode", isOn: Binding(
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
                    Text("Scanning local network for AirPlay, OpenHome, and Cast speakers...")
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
                VStack(spacing: SKTokens.space8) {
                    ForEach(appState.networkRenderers) { renderer in
                        networkRendererMultiRoomRow(renderer)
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

    private func networkRendererMultiRoomRow(_ renderer: NetworkAudioRenderer) -> some View {
        let matchedCoreAudio = appState.networkRendererDiscovery.matchingCoreAudioDevice(
            for: renderer,
            in: appState.outputDevices
        )
        let targetState = multiRoomTargets[renderer.id] ?? MultiRoomTargetState(
            id: renderer.id,
            isSelected: matchedCoreAudio != nil && matchedCoreAudio?.uid == appState.activeOutputDevice?.uid,
            volume: appState.volume
        )

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space8) {
                Toggle(isOn: Binding(
                    get: { targetState.isSelected },
                    set: { checked in
                        var updated = targetState
                        updated.isSelected = checked
                        multiRoomTargets[renderer.id] = updated
                        if checked, let coreAudioDev = matchedCoreAudio {
                            appState.selectOutputDevice(coreAudioDev)
                        }
                    }
                )) {
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: PlayerIcons.symbol(for: renderer.rendererProtocol))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(targetState.isSelected ? palette.ink : palette.secondaryInk)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(renderer.name)
                                .font(SKTokens.bodyFont(textSize, weight: targetState.isSelected ? .medium : .regular))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)

                            Text(networkRendererSubtitle(renderer, matchedCoreAudio: matchedCoreAudio))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                }
                .toggleStyle(.checkbox)

                Spacer(minLength: SKTokens.space4)

                Text(AppVolumeFormatter.formattedPercentage(for: targetState.volume, isMuted: false))
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(targetState.isSelected ? palette.ink : palette.tertiaryInk)
                    .frame(width: 36, alignment: .trailing)
            }

            if targetState.isSelected {
                HStack(spacing: SKTokens.space8) {
                    Image(systemName: "speaker.wave.2")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 16)
                        .accessibilityHidden(true)

                    Slider(
                        value: Binding<Double>(
                            get: { Double(targetState.volume) },
                            set: { newValue in
                                var updated = targetState
                                updated.volume = AppVolumeFormatter.clamped(Float(newValue))
                                multiRoomTargets[renderer.id] = updated
                                if let coreAudioDev = matchedCoreAudio,
                                   appState.activeOutputDevice?.uid == coreAudioDev.uid {
                                    appState.volume = updated.volume
                                }
                            }
                        ),
                        in: 0.0...1.0
                    )
                    .controlSize(.small)
                    .tint(palette.accent)
                    .accessibilityLabel("\(renderer.name) volume")
                    .accessibilityValue("\(AppVolumeFormatter.percentage(for: targetState.volume, isMuted: false)) percent")
                }
                .padding(.leading, 22)
            }
        }
        .padding(SKTokens.space8)
        .background(targetState.isSelected ? palette.surface : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .stroke(
                    targetState.isSelected ? palette.hairline : Color.clear,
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

    private func syncMultiRoomStateFromDiscovery(_ renderers: [NetworkAudioRenderer]) {
        for renderer in renderers where multiRoomTargets[renderer.id] == nil {
            let matched = appState.networkRendererDiscovery.matchingCoreAudioDevice(
                for: renderer,
                in: appState.outputDevices
            )
            let active = matched != nil && matched?.uid == appState.activeOutputDevice?.uid
            multiRoomTargets[renderer.id] = MultiRoomTargetState(
                id: renderer.id,
                isSelected: active,
                volume: appState.volume
            )
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }
}
