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
        let activeProfile = currentSettings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }
        return Section("Headphone Compensation & Crossfeed") {
            NavigationLink {
                MobileAutoEQBrowserView(
                    selectedProfileID: currentSettings.headphoneProfileID,
                    connectedRouteName: selectedRoute == activeRoute ? controller.telemetry.outputRouteName : nil
                ) { chosenID in
                    var updated = currentSettings
                    updated.headphoneProfileID = chosenID
                    controller.updateEQSettings(updated, for: selectedRoute)
                }
            } label: {
                HStack {
                    Text("Headphone Profile")
                    Spacer()
                    Text(activeProfile?.name ?? "None")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let activeProfile {
                Text("\(activeProfile.source) · Preamp \(formatDb(activeProfile.preampDb)) · \(activeProfile.bands.count) parametric bands")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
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

/// Searchable iPhone/iPad AutoEQ catalog picker over SonoKeep's 8,850+ offline headphone & IEM profiles.
public struct MobileAutoEQBrowserView: View {
    public let selectedProfileID: String?
    public let connectedRouteName: String?
    public let onSelect: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var formFactor: AutoEQFormFactor? = nil
    @State private var entries: [AutoEQCatalogEntry] = []
    @State private var suggested: AutoEQCatalogEntry? = nil

    public init(
        selectedProfileID: String?,
        connectedRouteName: String? = nil,
        onSelect: @escaping (String?) -> Void
    ) {
        self.selectedProfileID = selectedProfileID
        self.connectedRouteName = connectedRouteName
        self.onSelect = onSelect
    }

    public var body: some View {
        List {
            if let suggested, searchText.isEmpty {
                Section("Matched Connected Output") {
                    Button {
                        onSelect(suggested.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggested.name)
                                    .foregroundStyle(.primary)
                                Text("\(suggested.source) · Preamp \(String(format: "%+.1f dB", suggested.preampDb))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selectedProfileID == suggested.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            } else {
                                Text("Apply")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    onSelect(nil)
                    dismiss()
                } label: {
                    HStack {
                        Text("None (Flat)")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedProfileID == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            Section {
                Picker("Form Factor", selection: $formFactor) {
                    Text("All").tag(AutoEQFormFactor?.none)
                    ForEach(AutoEQFormFactor.allCases) { factor in
                        Text(factor.shortLabel).tag(AutoEQFormFactor?.some(factor))
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("\(AutoEQCatalog.shared.count.formatted()) Offline AutoEQ Profiles") {
                ForEach(entries) { entry in
                    Button {
                        onSelect(entry.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .foregroundStyle(.primary)
                                Text("\(entry.source) · \(entry.formFactor.shortLabel) · \(String(format: "%+.1f dB", entry.preampDb))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selectedProfileID == entry.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("AutoEQ Profiles")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search headphone or IEM")
        .onAppear {
            if let route = connectedRouteName, !route.isEmpty {
                suggested = AutoEQCatalog.shared.bestMatch(forOutputDeviceName: route)
            }
            refresh()
        }
        .onChange(of: searchText) { _, _ in refresh() }
        .onChange(of: formFactor) { _, _ in refresh() }
    }

    private func refresh() {
        entries = AutoEQCatalog.shared.search(query: searchText, formFactor: formFactor, limit: 100)
    }
}
