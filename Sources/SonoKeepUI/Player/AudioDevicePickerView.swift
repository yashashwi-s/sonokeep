import AppKit
import AVKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Native macOS `AVRoutePickerView` wrapper for system AirPlay 2 output routing.
public struct AirPlayRoutePickerButton: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = true
        picker.setRoutePickerButtonColor(.labelColor, for: .normal)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        picker.setAccessibilityLabel("AirPlay Output")
        picker.setAccessibilityHelp("Select an AirPlay 2 speaker or HomePod for system audio output")
        return picker
    }

    public func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(.controlAccentColor, for: .active)
    }
}

/// Native macOS CoreAudio output selector, AirPlay 2 picker, read-only LAN renderer availability list,
/// and per-device hardware configuration.
/// Starts Bonjour/SSDP discovery strictly on appear and stops it on disappear.
public struct AudioDevicePickerView: View {
    @EnvironmentObject private var appState: AppState

    public let embedded: Bool
    @State private var inspectedDeviceUID: String? = nil

    public init(embedded: Bool = false) {
        self.embedded = embedded
    }

    private var selectedDevice: AudioDeviceInfo? {
        if let uid = inspectedDeviceUID,
           let match = appState.outputDevices.first(where: { $0.uid == uid }) {
            return match
        }
        return appState.activeOutputDevice ?? appState.outputDevices.first
    }

    public var body: some View {
        Group {
            if embedded {
                contentBody
            } else {
                ScrollView {
                    contentBody
                        .padding(12)
                }
                .frame(width: 360)
                .frame(maxHeight: 540)
            }
        }
        .onAppear {
            appState.beginOutputDiscovery()
            appState.refreshAudioDevices()
            if inspectedDeviceUID == nil {
                inspectedDeviceUID = appState.activeOutputDevice?.uid ?? appState.outputDevices.first?.uid
            }
        }
        .onDisappear {
            appState.endOutputDiscovery()
        }
        .onChange(of: appState.activeOutputDevice?.uid) { newUID in
            if let newUID {
                inspectedDeviceUID = newUID
            }
        }
    }

    private var contentBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            // MARK: CoreAudio Output Devices
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Output Devices")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        appState.refreshAudioDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh audio devices")
                    .accessibilityLabel("Refresh audio devices")
                }

                if appState.outputDevices.isEmpty {
                    Text("No CoreAudio output devices detected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 2) {
                        ForEach(appState.outputDevices) { device in
                            deviceRow(device)
                        }
                    }
                }
            }

            Divider()

            // MARK: AirPlay 2 & Discovered LAN Renderers
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("AirPlay & Network")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    HStack(spacing: 6) {
                        Text("AirPlay Output…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AirPlayRoutePickerButton()
                            .frame(width: 26, height: 20)
                    }
                }

                if appState.networkRenderers.isEmpty {
                    HStack(spacing: 6) {
                        Text("Scanning local network for AirPlay and UPnP/OpenHome renderers…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Rescan") {
                            appState.networkRendererDiscovery.stopDiscovery()
                            appState.networkRendererDiscovery.startDiscovery(includeSSDP: true)
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                } else {
                    VStack(spacing: 2) {
                        ForEach(appState.networkRenderers) { renderer in
                            networkRendererRow(renderer)
                        }
                    }
                }

                Text("AirPlay 2 routes via the macOS AirPlay picker above. Discovered UPnP/DLNA and OpenHome devices are listed for availability only; direct network transport is not active.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // MARK: Per-Device Hardware Settings
            if let device = selectedDevice {
                Divider()
                perDeviceSettingsSection(for: device)
            }
        }
    }

    // MARK: - Device Row

    private func deviceRow(_ device: AudioDeviceInfo) -> some View {
        let isActive = appState.activeOutputDevice?.uid == device.uid

        return Button {
            inspectedDeviceUID = device.uid
            appState.selectOutputDevice(device)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: PlayerIcons.symbol(for: device.transportType))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                    .frame(width: 18, alignment: .center)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(device.name)
                            .font(Font.callout.weight(isActive ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if device.isDefault {
                            Text("Default")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Text(deviceDetailLine(device))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.10) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(device.name), \(deviceDetailLine(device))")
        .accessibilityValue(isActive ? "Active output device" : "Not selected")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func deviceDetailLine(_ device: AudioDeviceInfo) -> String {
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

    // MARK: - Network Renderer Row (Honest Read-Only LAN Availability Unless Mounted in CoreAudio)

    @ViewBuilder
    private func networkRendererRow(_ renderer: NetworkAudioRenderer) -> some View {
        let matchedCoreAudio = appState.networkRendererDiscovery.matchingCoreAudioDevice(
            for: renderer,
            in: appState.outputDevices
        )
        let isActiveAirPlay = matchedCoreAudio != nil && matchedCoreAudio?.uid == appState.activeOutputDevice?.uid

        if let coreAudioDev = matchedCoreAudio {
            Button {
                inspectedDeviceUID = coreAudioDev.uid
                appState.selectOutputDevice(coreAudioDev)
            } label: {
                networkRendererRowContent(
                    renderer: renderer,
                    trailingText: isActiveAirPlay ? nil : "Select",
                    isActive: isActiveAirPlay
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(renderer.name), \(renderer.rendererProtocol.displayName)")
        } else {
            let statusLabel: String = (renderer.rendererProtocol == .airPlay || renderer.rendererProtocol == .raop)
                ? "Use AirPlay picker"
                : "Detected (read-only)"
            networkRendererRowContent(
                renderer: renderer,
                trailingText: statusLabel,
                isActive: false
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(renderer.name), \(renderer.rendererProtocol.displayName), \(statusLabel)")
        }
    }

    private func networkRendererRowContent(
        renderer: NetworkAudioRenderer,
        trailingText: String?,
        isActive: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: PlayerIcons.symbol(for: renderer.rendererProtocol))
                .font(Font.callout.weight(.regular))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 18, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(renderer.name)
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(rendererDetailLine(renderer))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isActive {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            } else if let trailingText {
                Text(trailingText)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.10) : Color.clear)
        )
    }

    private func rendererDetailLine(_ renderer: NetworkAudioRenderer) -> String {
        var parts = [renderer.rendererProtocol.displayName]
        if let host = renderer.host, !host.isEmpty {
            parts.append(host)
        } else if let model = renderer.model, !model.isEmpty {
            parts.append(model)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Per-Device Hardware Settings

    private func perDeviceSettingsSection(for device: AudioDeviceInfo) -> some View {
        let settingsBinding = Binding<PerDeviceAudioSettings>(
            get: {
                appState.preferences.perDeviceAudioSettings[device.uid]
                    ?? PerDeviceAudioSettings(deviceUID: device.uid)
            },
            set: { updated in
                applyUpdatedDeviceSettings(updated, device: device)
            }
        )

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !device.supportedSampleRates.isEmpty {
                    let ratesText = device.supportedSampleRates
                        .map { PlayerIcons.formatSampleRate($0) }
                        .joined(separator: ", ")
                    Text("Supported rates: \(ratesText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Toggle("Bit-Perfect Mode", isOn: Binding(
                    get: { settingsBinding.wrappedValue.bitPerfectEnabled },
                    set: { val in
                        var s = settingsBinding.wrappedValue
                        s.bitPerfectEnabled = val
                        if !val {
                            s.dsdOverPCM = false
                            s.exclusiveModeEnabled = false
                        }
                        settingsBinding.wrappedValue = s
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: Binding(
                    get: { device.supportsHogMode ? settingsBinding.wrappedValue.exclusiveModeEnabled : false },
                    set: { val in
                        var s = settingsBinding.wrappedValue
                        s.exclusiveModeEnabled = val
                        if val { s.bitPerfectEnabled = true }
                        settingsBinding.wrappedValue = s
                    }
                )) {
                    Text(device.supportsHogMode ? "Exclusive / Hog Mode" : "Exclusive / Hog Mode (Unsupported)")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!device.supportsHogMode)

                Toggle("Auto Sample-Rate Switching", isOn: Binding(
                    get: { settingsBinding.wrappedValue.autoSampleRateSwitching },
                    set: { val in
                        var s = settingsBinding.wrappedValue
                        s.autoSampleRateSwitching = val
                        settingsBinding.wrappedValue = s
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle("DSD over PCM (DoP v1.1)", isOn: Binding(
                    get: { settingsBinding.wrappedValue.dsdOverPCM },
                    set: { val in
                        var s = settingsBinding.wrappedValue
                        s.dsdOverPCM = val
                        if val { s.bitPerfectEnabled = true }
                        settingsBinding.wrappedValue = s
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Divider()
                    .padding(.vertical, 1)

                HStack {
                    Text("Max Sample Rate")
                        .font(.caption)
                    Spacer()
                    Picker("Max Sample Rate", selection: Binding<Double>(
                        get: { settingsBinding.wrappedValue.maxSampleRateHz ?? 0 },
                        set: { newVal in
                            var s = settingsBinding.wrappedValue
                            s.maxSampleRateHz = newVal <= 0 ? nil : newVal
                            settingsBinding.wrappedValue = s
                        }
                    )) {
                        Text("Unlimited").tag(0.0)
                        Text("48 kHz").tag(48_000.0)
                        Text("96 kHz").tag(96_000.0)
                        Text("192 kHz").tag(192_000.0)
                        Text("384 kHz").tag(384_000.0)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 145)
                }

                HStack {
                    Text("Crossfeed")
                        .font(.caption)
                    Spacer()
                    Picker("Crossfeed", selection: Binding(
                        get: { settingsBinding.wrappedValue.crossfeedPreset },
                        set: { newPreset in
                            var s = settingsBinding.wrappedValue
                            s.crossfeedPreset = newPreset
                            settingsBinding.wrappedValue = s
                        }
                    )) {
                        ForEach(CrossfeedPreset.allCases, id: \.self) { preset in
                            Text(shortCrossfeedLabel(preset)).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 145)
                }

                HStack {
                    Text("Headphone Profile")
                        .font(.caption)
                    Spacer()
                    Picker("Headphone Profile", selection: Binding<String>(
                        get: { settingsBinding.wrappedValue.preferredHeadphoneProfileID ?? "" },
                        set: { newID in
                            var s = settingsBinding.wrappedValue
                            s.preferredHeadphoneProfileID = newID.isEmpty ? nil : newID
                            settingsBinding.wrappedValue = s
                        }
                    )) {
                        Text("None").tag("")
                        ForEach(appState.headphoneProfiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 145)
                }

                if !embedded {
                    HStack {
                        Spacer()
                        Button("Open EQ & DSP…") {
                            appState.destination = .eqAndDSP
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
            }
            .font(.caption)
        }
    }

    private func applyUpdatedDeviceSettings(_ settings: PerDeviceAudioSettings, device: AudioDeviceInfo) {
        appState.updatePerDeviceSettings(settings)
        if appState.activeOutputDevice?.uid == device.uid {
            if let hpID = settings.preferredHeadphoneProfileID,
               let profile = appState.headphoneProfiles.first(where: { $0.id == hpID }) {
                appState.playbackEngine.equalizer.headphoneProfile = profile
            } else if settings.preferredHeadphoneProfileID == nil {
                let globalHP = appState.preferences.activeHeadphoneProfileID.flatMap { id in
                    appState.headphoneProfiles.first(where: { $0.id == id })
                }
                appState.playbackEngine.equalizer.headphoneProfile = globalHP
            }
        }
    }

    private func shortCrossfeedLabel(_ preset: CrossfeedPreset) -> String {
        switch preset {
        case .off: return "Off"
        case .default: return "BS2B Default"
        case .cmoy: return "Chu Moy"
        case .jmeier: return "Jan Meier"
        }
    }
}
