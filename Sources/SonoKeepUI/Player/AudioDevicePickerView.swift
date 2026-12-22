import AppKit
import AVKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Native macOS `AVRoutePickerView` wrapper for system AirPlay 2 output routing.
public struct AirPlayRoutePickerButton: NSViewRepresentable {
    @Environment(\.skPalette) private var palette

    public init() {}

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = true
        picker.setRoutePickerButtonColor(palette.inkNSColor, for: .normal)
        picker.setRoutePickerButtonColor(palette.buttonFillNSColor, for: .active)
        picker.setAccessibilityLabel("AirPlay Output")
        picker.setAccessibilityHelp("Select an AirPlay 2 speaker or HomePod for system audio output")
        return picker
    }

    public func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(palette.inkNSColor, for: .normal)
        nsView.setRoutePickerButtonColor(palette.buttonFillNSColor, for: .active)
    }
}

/// Native macOS CoreAudio output selector, AirPlay 2 picker, read-only LAN renderer availability list,
/// and per-device hardware configuration.
/// Starts Bonjour/SSDP discovery only from the "Find Network Speakers" button and stops it on disappear.
public struct AudioDevicePickerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let embedded: Bool
    @State private var inspectedDeviceUID: String? = nil
    @State private var refreshRotationDegrees: Double = 0
    @State private var isFindingSpeakers = false
    @State private var cachedAutoEQMatch: AutoEQCatalogEntry? = nil
    @State private var cachedCatalogHeadphoneProfile: HeadphoneProfile? = nil

    /// Picker tag for "no profile on this device", as opposed to "" which follows the global choice.
    private static let noHeadphoneProfileTag = "sonokeep.no-headphone-profile"

    public init(embedded: Bool = false) {
        self.embedded = embedded
    }

    private var disconnectedSavedDeviceUIDs: [String] {
        let connectedUIDs = Set(appState.outputDevices.map(\.uid))
        return appState.preferences.perDeviceAudioSettings.keys
            .filter { !connectedUIDs.contains($0) }
            .sorted()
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
                .background(palette.background)
            }
        }
        .onAppear {
            appState.refreshAudioDevices()
            if inspectedDeviceUID == nil {
                inspectedDeviceUID = appState.activeOutputDevice?.uid ?? appState.outputDevices.first?.uid
            }
        }
        .onDisappear {
            if isFindingSpeakers {
                isFindingSpeakers = false
                appState.endOutputDiscovery()
            }
        }
        .onChange(of: appState.activeOutputDevice?.uid) { _, newUID in
            if let newUID {
                inspectedDeviceUID = newUID
            }
        }
        .task(id: selectedDevice?.name) {
            guard let name = selectedDevice?.name, !name.isEmpty else {
                cachedAutoEQMatch = nil
                return
            }
            let match = await Task.detached(priority: .utility) {
                AutoEQCatalog.shared.bestMatch(forOutputDeviceName: name)
            }.value
            guard !Task.isCancelled else { return }
            cachedAutoEQMatch = match
        }
        .task(id: selectedDevice.flatMap { appState.preferences.perDeviceAudioSettings[$0.uid]?.preferredHeadphoneProfileID }) {
            let hpID = selectedDevice.flatMap { appState.preferences.perDeviceAudioSettings[$0.uid]?.preferredHeadphoneProfileID } ?? ""
            guard !hpID.isEmpty, !appState.headphoneProfiles.contains(where: { $0.id == hpID }) else {
                cachedCatalogHeadphoneProfile = nil
                return
            }
            let resolved = await Task.detached(priority: .utility) {
                HeadphoneProfile.resolve(id: hpID)
            }.value
            guard !Task.isCancelled else { return }
            cachedCatalogHeadphoneProfile = resolved
        }
    }

    private var contentBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            // MARK: CoreAudio Output Devices
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Output Devices")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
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
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh audio devices")
                    .accessibilityLabel("Refresh audio devices")
                }

                if appState.outputDevices.isEmpty {
                    Text("No CoreAudio output devices detected.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 2) {
                        ForEach(appState.outputDevices) { device in
                            deviceRow(device)
                        }
                    }
                }

                if !disconnectedSavedDeviceUIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Disconnected")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .padding(.top, 6)
                        ForEach(disconnectedSavedDeviceUIDs, id: \.self) { uid in
                            let saved = appState.preferences.perDeviceAudioSettings[uid]
                            HStack(spacing: 8) {
                                Image(systemName: "cable.connector.slash")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .frame(width: 18, alignment: .center)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(AudioOutputPopoverView.friendlyDeviceName(forUID: uid))
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                    Text(AudioOutputPopoverView.savedSettingsSummary(saved))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text("Disconnected")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(AudioOutputPopoverView.friendlyDeviceName(forUID: uid)), Disconnected")
                        }
                    }
                }
            }

            pickerHairline

            // MARK: AirPlay 2 & Discovered LAN Renderers
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("AirPlay & Network")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    HStack(spacing: 6) {
                        Text("AirPlay Output…")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        AirPlayRoutePickerButton()
                            .frame(width: 26, height: 20)
                    }
                }

                // The local network is searched only when the user asks for it here.
                if !isFindingSpeakers || appState.networkRenderers.isEmpty {
                    HStack(spacing: 6) {
                        Text(isFindingSpeakers ? "Looking for speakers on your network…" : "See which speakers are on your network.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Spacer(minLength: 4)
                        Button(isFindingSpeakers ? "Search Again" : "Find Network Speakers") {
                            if isFindingSpeakers {
                                appState.networkRendererDiscovery.stopDiscovery()
                                appState.networkRendererDiscovery.startDiscovery(includeSSDP: true)
                            } else {
                                isFindingSpeakers = true
                                appState.beginOutputDiscovery()
                            }
                        }
                        .buttonStyle(.link)
                        .font(SKTokens.captionFont(textSize))
                    }
                }
                if !appState.networkRenderers.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(appState.networkRenderers) { renderer in
                            networkRendererRow(renderer)
                        }
                    }
                }

                Text("AirPlay 2 routes via the macOS AirPlay picker above. Discovered UPnP/DLNA and OpenHome devices are listed for availability only; direct network transport is not active.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // MARK: Per-Device Hardware Settings
            if let device = selectedDevice {
                pickerHairline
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
                    .foregroundStyle(isActive ? palette.accent : palette.secondaryInk)
                    .frame(width: 18, alignment: .center)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(device.name)
                            .font(SKTokens.bodyFont(textSize, weight: isActive ? .medium : .regular))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        if device.isDefault {
                            Text("Default")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }

                    Text(deviceDetailLine(device))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .fill(isActive ? palette.selectionBackground : Color.clear)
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
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(isActive ? palette.accent : palette.secondaryInk)
                .frame(width: 18, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(renderer.name)
                    .font(SKTokens.bodyFont(textSize, weight: isActive ? .medium : .regular))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                Text(rendererDetailLine(renderer))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isActive {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.accent)
            } else if let trailingText {
                Text(trailingText)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .fill(isActive ? palette.selectionBackground : Color.clear)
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
        let isActiveDevice = appState.activeOutputDevice?.uid == device.uid
        let isExclusiveLive = isActiveDevice && (appState.signalPath.isExclusiveMode || appState.playbackEngine.isExclusiveModeActive)

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if !device.supportedSampleRates.isEmpty {
                    let ratesText = device.supportedSampleRates
                        .map { PlayerIcons.formatSampleRate($0) }
                        .joined(separator: ", ")
                    Text("Supported rates: \(ratesText)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                trailingToggleRow(
                    title: "Bit-Perfect Mode",
                    subtitle: AudioOutputWording.bitPerfect(device: device, settings: settingsBinding.wrappedValue),
                    isOn: Binding(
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
                    )
                )

                trailingToggleRow(
                    title: device.supportsHogMode ? "Exclusive Mode" : "Exclusive Mode (Unsupported)",
                    subtitle: exclusiveStatusSubtitle(
                        device: device,
                        enabled: settingsBinding.wrappedValue.exclusiveModeEnabled,
                        isExclusiveLive: isExclusiveLive
                    ),
                    isOn: Binding(
                        get: { device.supportsHogMode ? settingsBinding.wrappedValue.exclusiveModeEnabled : false },
                        set: { val in
                            var s = settingsBinding.wrappedValue
                            s.exclusiveModeEnabled = val
                            if val { s.bitPerfectEnabled = true }
                            settingsBinding.wrappedValue = s
                        }
                    ),
                    disabled: !device.supportsHogMode
                )

                trailingToggleRow(
                    title: "Auto Sample-Rate Switching",
                    subtitle: "Matches the device to each track. Applies from the next track.",
                    isOn: Binding(
                        get: { settingsBinding.wrappedValue.autoSampleRateSwitching },
                        set: { val in
                            var s = settingsBinding.wrappedValue
                            s.autoSampleRateSwitching = val
                            settingsBinding.wrappedValue = s
                        }
                    )
                )

                trailingToggleRow(
                    title: "DSD over PCM (DoP v1.1)",
                    subtitle: "Only for DACs that play DSD. Volume is then set on the DAC.",
                    isOn: Binding(
                        get: { settingsBinding.wrappedValue.dsdOverPCM },
                        set: { val in
                            var s = settingsBinding.wrappedValue
                            s.dsdOverPCM = val
                            if val { s.bitPerfectEnabled = true }
                            settingsBinding.wrappedValue = s
                        }
                    )
                )

                pickerHairline
                    .padding(.vertical, 2)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Max Sample Rate")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.ink)
                        Text("Applies from the next track.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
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
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: embedded ? 180 : 150)
                }

                HStack(alignment: .center, spacing: 12) {
                    Text("Crossfeed")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                        .help("For headphones. Lets each ear hear a little of the other channel, as it would with speakers.")
                    Spacer()
                    Picker("Crossfeed", selection: Binding<CrossfeedPreset?>(
                        get: { settingsBinding.wrappedValue.crossfeedOverride },
                        set: { newPreset in
                            var s = settingsBinding.wrappedValue
                            s.crossfeedOverride = newPreset
                            settingsBinding.wrappedValue = s
                        }
                    )) {
                        Text("Use Global (\(shortCrossfeedLabel(appState.preferences.crossfeedPreset)))")
                            .tag(CrossfeedPreset?.none)
                        ForEach(CrossfeedPreset.allCases, id: \.self) { preset in
                            Text(shortCrossfeedLabel(preset)).tag(CrossfeedPreset?.some(preset))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: embedded ? 180 : 150)
                }

                HStack(alignment: .center, spacing: 12) {
                    Text("Headphone Profile")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    let currentHPID = settingsBinding.wrappedValue.preferredHeadphoneProfileID ?? ""
                    let resolvedCatalogHP: HeadphoneProfile? = (!currentHPID.isEmpty && cachedCatalogHeadphoneProfile?.id == currentHPID)
                        ? cachedCatalogHeadphoneProfile
                        : nil
                    Picker("Headphone Profile", selection: Binding<String>(
                        get: {
                            settingsBinding.wrappedValue.headphoneOverrideIsNone
                                ? Self.noHeadphoneProfileTag
                                : (settingsBinding.wrappedValue.preferredHeadphoneProfileID ?? "")
                        },
                        set: { newID in
                            var s = settingsBinding.wrappedValue
                            if newID == Self.noHeadphoneProfileTag {
                                s.headphoneOverrideIsNone = true
                            } else {
                                s.headphoneOverrideIsNone = false
                                s.preferredHeadphoneProfileID = newID.isEmpty ? nil : newID
                            }
                            settingsBinding.wrappedValue = s
                        }
                    )) {
                        Text("Use Global").tag("")
                        Text("None").tag(Self.noHeadphoneProfileTag)
                        if let resolvedCatalogHP {
                            Text(resolvedCatalogHP.name).tag(resolvedCatalogHP.id)
                        }
                        ForEach(appState.headphoneProfiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: embedded ? 180 : 150)
                }

                if let matched = cachedAutoEQMatch,
                   settingsBinding.wrappedValue.preferredHeadphoneProfileID != matched.id {
                    HStack(spacing: 8) {
                        Image(systemName: "headphones")
                            .font(.caption2)
                            .foregroundStyle(palette.accent)
                        Text("AutoEQ match: \(matched.name)")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Spacer()
                        Button("Bind to Device") {
                            var s = settingsBinding.wrappedValue
                            s.preferredHeadphoneProfileID = matched.id
                            settingsBinding.wrappedValue = s
                        }
                        .controlSize(.mini)
                    }
                }

                if !embedded {
                    HStack {
                        Spacer()
                        Button("Open EQ & DSP…") {
                            dismiss()
                            appState.navigate(to: .eqAndDSP)
                        }
                        .buttonStyle(.link)
                        .font(SKTokens.captionFont(textSize))
                    }
                }
            }
        }
    }

    private func trailingToggleRow(
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink.opacity(disabled ? 0.55 : 1.0))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk.opacity(disabled ? 0.65 : 1.0))
                }
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func exclusiveStatusSubtitle(device: AudioDeviceInfo, enabled: Bool, isExclusiveLive: Bool) -> String? {
        guard device.supportsHogMode, enabled || isExclusiveLive else { return nil }
        if isExclusiveLive {
            if appState.playbackEngine.isDoPActive {
                return "Active: set the volume on your DAC."
            }
            return AppVolumeFormatter.clamped(appState.volume) < 0.9999
                ? "Active: set the volume to 100% for bit-perfect."
                : "Active: other apps cannot use this device."
        }
        if appState.activeOutputDevice?.uid == device.uid && appState.playbackStatus == .playing {
            return "Device busy: playing in shared output mode."
        }
        return "Armed: acquires exclusive DAC access during playback."
    }

    private var pickerHairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    private func applyUpdatedDeviceSettings(_ settings: PerDeviceAudioSettings, device: AudioDeviceInfo) {
        appState.updatePerDeviceSettings(settings)
        if appState.activeOutputDevice?.uid == device.uid {
            if let hpID = settings.resolvedHeadphoneProfileID(global: appState.preferences.activeHeadphoneProfileID) {
                if let profile = appState.headphoneProfiles.first(where: { $0.id == hpID }) ?? HeadphoneProfile.resolve(id: hpID) {
                    appState.playbackEngine.equalizer.headphoneProfile = profile
                }
            } else {
                appState.playbackEngine.equalizer.headphoneProfile = nil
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
