import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Native iOS per-output-route Equalizer editor.
/// Remembers independent 10-band graphic EQ, preamp, headphone correction profile,
/// and BS2B crossfeed settings for AirPods, Wired Headphones, CarPlay, Bluetooth, and Speaker.
public struct PerRouteEQSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileThemePalette) private var palette

    @State private var selectedRoute: AudioOutputRouteKind

    private static let bandLabels: [String] = [
        "31 Hz", "62 Hz", "125 Hz", "250 Hz", "500 Hz",
        "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"
    ]

    public init(controller: MobilePlaybackController) {
        self.controller = controller
        self._selectedRoute = State(initialValue: controller.telemetry.outputRouteKind)
    }

    private var activeRoute: AudioOutputRouteKind {
        controller.telemetry.outputRouteKind
    }

    private var currentSettings: EQSettings {
        controller.perRouteEQ.settings(for: selectedRoute)
    }

    private var supportsHeadphoneFeatures: Bool {
        switch selectedRoute {
        case .wiredHeadphones, .airPods, .bluetooth:
            return true
        case .speaker, .carPlay:
            return false
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                routeSelectionSection
                enableAndPresetSection
                tenBandSection
                if supportsHeadphoneFeatures {
                    headphoneAndCrossfeedSection
                }
                resetSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationBackground(.regularMaterial)
        .mobilePresentationSizingForm()
    }

    private var routeSelectionSection: some View {
        Section {
            Picker("Output Route", selection: $selectedRoute) {
                ForEach(AudioOutputRouteKind.allCases) { route in
                    HStack {
                        Label(route.displayName, systemImage: route.systemImage)
                        if route == activeRoute {
                            Text("(Active)")
                        }
                    }
                    .tag(route)
                }
            }
            .pickerStyle(.navigationLink)
        } footer: {
            Text("Current output: \(controller.telemetry.outputRouteName). Settings switch automatically when your output changes.")
        }
    }

    private var enableAndPresetSection: some View {
        Section("Profile") {
            Toggle(
                "Enable Equalizer for \(selectedRoute.displayName)",
                isOn: Binding(
                    get: { currentSettings.isEnabled },
                    set: { newValue in
                        var updated = currentSettings
                        updated.isEnabled = newValue
                        controller.updateEQSettings(updated, for: selectedRoute)
                    }
                )
            )

            Picker(
                "Preset",
                selection: Binding(
                    get: { currentSettings.presetID },
                    set: { newPresetID in
                        if let preset = EQPreset.builtIn(id: newPresetID) {
                            controller.applyEQPreset(preset, for: selectedRoute)
                        }
                    }
                )
            ) {
                ForEach(EQPreset.builtIns) { preset in
                    Text(preset.name).tag(preset.id)
                }
                if EQPreset.builtIn(id: currentSettings.presetID) == nil {
                    Text("Custom").tag(currentSettings.presetID)
                }
            }
            .disabled(!currentSettings.isEnabled)
            .opacity(currentSettings.isEnabled ? 1.0 : 0.45)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Preamp")
                    Spacer()
                    Text(formatDb(currentSettings.preampDb))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { currentSettings.preampDb },
                        set: { newValue in
                            var updated = currentSettings
                            updated.preampDb = (newValue * 2.0).rounded() / 2.0
                            updated.presetID = "custom"
                            controller.updateEQSettings(updated, for: selectedRoute)
                        }
                    ),
                    in: -12.0...12.0,
                    step: 0.5
                )
                .tint(currentSettings.isEnabled ? palette.accentColor : palette.secondaryInk)
                .disabled(!currentSettings.isEnabled)
                .accessibilityLabel("Preamp gain")
                .accessibilityValue(formatDb(currentSettings.preampDb))
            }
            .opacity(currentSettings.isEnabled ? 1.0 : 0.45)
            .padding(.vertical, 2)
        }
    }

    private var tenBandSection: some View {
        Section("10-Band Graphic EQ") {
            if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible(), spacing: 20)],
                    spacing: 12
                ) {
                    ForEach(0..<10, id: \.self) { index in
                        bandSliderRow(index: index)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(0..<10, id: \.self) { index in
                    bandSliderRow(index: index)
                        .padding(.vertical, 2)
                }
            }
        }
        .opacity(currentSettings.isEnabled ? 1.0 : 0.45)
    }

    private func bandSliderRow(index: Int) -> some View {
        let gain = index < currentSettings.graphicGainsDb.count
            ? currentSettings.graphicGainsDb[index]
            : 0.0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(Self.bandLabels[index])
                    .font(.subheadline.monospacedDigit())
                Spacer()
                Text(formatDb(gain))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { gain },
                    set: { newValue in
                        var updated = currentSettings
                        if updated.graphicGainsDb.count < 10 {
                            updated.graphicGainsDb = Array(repeating: 0.0, count: 10)
                        }
                        updated.graphicGainsDb[index] = (newValue * 2.0).rounded() / 2.0
                        updated.presetID = "custom"
                        controller.updateEQSettings(updated, for: selectedRoute)
                    }
                ),
                in: -12.0...12.0,
                step: 0.5
            )
            .tint(currentSettings.isEnabled ? palette.accentColor : palette.secondaryInk)
            .disabled(!currentSettings.isEnabled)
            .accessibilityLabel("\(Self.bandLabels[index]) band")
            .accessibilityValue(formatDb(gain))
        }
    }

    private var headphoneAndCrossfeedSection: some View {
        Section("Headphone Compensation & Crossfeed") {
            Picker(
                "Headphone Profile",
                selection: Binding(
                    get: { currentSettings.headphoneProfileID ?? "" },
                    set: { newID in
                        var updated = currentSettings
                        updated.headphoneProfileID = newID.isEmpty ? nil : newID
                        controller.updateEQSettings(updated, for: selectedRoute)
                    }
                )
            ) {
                Text("None").tag("")
                ForEach(HeadphoneProfile.builtIns) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }

            Picker(
                "Crossfeed",
                selection: Binding(
                    get: { currentSettings.crossfeedPreset },
                    set: { newPreset in
                        var updated = currentSettings
                        updated.crossfeedPreset = newPreset
                        controller.updateEQSettings(updated, for: selectedRoute)
                    }
                )
            ) {
                ForEach(CrossfeedPreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
        }
    }

    private var isAlreadyFlatAndOff: Bool {
        !currentSettings.isEnabled
            && abs(currentSettings.preampDb) < 0.05
            && currentSettings.graphicGainsDb.allSatisfy { abs($0) < 0.05 }
            && currentSettings.headphoneProfileID == nil
            && currentSettings.crossfeedPreset == .off
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                controller.resetEQSettings(for: selectedRoute)
            } label: {
                Text("Reset \(selectedRoute.displayName) to Flat")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .mobilePointerHover(.highlight)
            .disabled(isAlreadyFlatAndOff)
        }
    }

    private func formatDb(_ value: Double) -> String {
        if abs(value) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", value)
    }
}
