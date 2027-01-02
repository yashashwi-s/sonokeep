import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepAudio
import SonoKeepMetadata

public struct PerRouteEQSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedRoute: AudioOutputRouteKind
    @State private var tab: Page
    @State private var draft: EQSettings?
    @State private var editingProfile: Profile?
    @State private var selectedBand: UUID?
    @State private var previewTask: Task<Void, Never>?
    @State private var expanded = false
    @State private var showingSavePresetAlert = false
    @State private var presetPendingDeletion: EQPreset?
    @State private var presetPendingReplacement: EQPreset?
    @State private var newPresetName = ""
    @State private var importingAPO = false
    @State private var apoStatusMessage: String?

    private enum Page: String, CaseIterable {
        case equalizer = "Equalizer"
        case parametric = "Parametric"
        case lab = "Audio Lab"
    }

    private struct Profile: Hashable {
        let route: AudioOutputRouteKind
        let device: String?
        let output: AudioOutputRouteKind
        let outputName: String
        let rate: Double
        let bypassed: Bool
    }

    public init(controller: MobilePlaybackController) {
        self.init(controller: controller, openAudioLab: false)
    }

    init(controller: MobilePlaybackController, openAudioLab: Bool) {
        self.controller = controller
        _selectedRoute = State(initialValue: controller.telemetry.outputRouteKind)
        _tab = State(initialValue: openAudioLab ? .lab : .equalizer)
    }

    private var activeRoute: AudioOutputRouteKind { controller.telemetry.outputRouteKind }
    private var outputName: String { controller.telemetry.outputRouteName }
    private var activeDeviceName: String? {
        selectedRoute == activeRoute && controller.hasDeviceEQOverride(for: outputName) ? outputName : nil
    }
    private var profile: Profile {
        // Not the song: the sliders belong to the output, and a new song must not take back a slider that is held.
        Profile(route: selectedRoute, device: activeDeviceName,
                output: activeRoute, outputName: outputName,
                rate: controller.telemetry.outputSampleRateHz, bypassed: controller.isEQBypassedForCompare)
    }
    private var bypassed: Bool { selectedRoute == activeRoute && controller.isEQBypassedForCompare }
    private var rate: Double {
        let rate = controller.telemetry.outputSampleRateHz
        return rate.isFinite && rate >= 8_000 ? rate : 48_000
    }
    private var currentSettings: EQSettings {
        if editingProfile == profile, let draft { return draft }
        return controller.perRouteEQ.settings(for: selectedRoute, deviceName: activeDeviceName)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if typeSize.isAccessibilitySize {
                    pagePicker.pickerStyle(.menu)
                } else {
                    pagePicker.mobileSegments()
                }
                MobileList {
                    if tab == .lab {
                        AudioLabSections(controller: controller)
                    } else {
                        routeSection
                        responseSection
                        if tab == .equalizer {
                            presetSection
                            ToneConsoleSection(controller: controller)
                            graphicSection
                            if selectedRoute.supportsHeadphoneDSP { headphoneSection }
                        } else {
                            presetSection
                            parametricSection
                        }
                        Section {
                            Button("Reset \(activeDeviceName ?? selectedRoute.displayName) to Flat", role: .destructive) {
                                controller.resetEQSettings(for: selectedRoute, deviceName: activeDeviceName)
                            }.disabled(currentSettings == .flat)
                        }
                    }
                }
                .mobileGroupedListSurface()
            }
            .background(palette.groupedBackground.ignoresSafeArea())
            .navigationTitle("Sound")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: profile) { old, new in
                cancelEdit()
                if old.route != new.route || old.device != new.device { selectedBand = nil }
                if old.output != new.output || old.outputName != new.outputName || old.route != new.route {
                    if controller.isEQBypassedForCompare { controller.isEQBypassedForCompare = false }
                }
            }
            .onChange(of: tab) { _, _ in
                endEdit()
                if tab == .lab && controller.isEQBypassedForCompare { controller.isEQBypassedForCompare = false }
            }
        }
        .onDisappear {
            guard !expanded else { return }
            endEdit()
            if controller.isEQBypassedForCompare { controller.isEQBypassedForCompare = false }
        }
        .presentationBackground(.regularMaterial)
        .mobilePresentationSizingPage()
        .alert("Save EQ Preset", isPresented: $showingSavePresetAlert) {
            TextField("Preset Name", text: $newPresetName)
            Button("Save") {
                if let existing = controller.customEQPreset(named: newPresetName) {
                    presetPendingReplacement = existing
                } else {
                    savePreset(named: newPresetName)
                }
            }
            Button("Cancel", role: .cancel) { newPresetName = "" }
        } message: {
            Text("Save the current preamp, graphic, and parametric bands as a reusable custom preset.")
        }
        .modifier(PresetReplacementQuestion(
            preset: $presetPendingReplacement,
            replace: { savePreset(named: $0.name) },
            cancel: { newPresetName = "" }
        ))
        .fileImporter(isPresented: $importingAPO, allowedContentTypes: [.plainText, .text]) { result in
            importEqualizerAPO(result)
        }
        .alert("EqualizerAPO Import", isPresented: Binding(
            get: { apoStatusMessage != nil },
            set: { if !$0 { apoStatusMessage = nil } }
        )) {
            Button("OK") { apoStatusMessage = nil }
        } message: {
            Text(apoStatusMessage ?? "")
        }
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        comparison
                        deck
                        addFilter
                    }
                    .padding(20)
                }
                .onChange(of: profile) { old, new in
                    cancelEdit()
                    if old.output != new.output || old.outputName != new.outputName || old.route != new.route {
                        if controller.isEQBypassedForCompare { controller.isEQBypassedForCompare = false }
                    }
                }
                .onDisappear {
                    endEdit()
                    if controller.isEQBypassedForCompare { controller.isEQBypassedForCompare = false }
                }
                .navigationTitle("Mastering EQ")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { endEdit(); expanded = false }
                    }
                }
            }
            .mobileSheetTheme()
        }
    }

    private var pagePicker: some View {
        Picker("Sound controls", selection: $tab) {
            ForEach(Page.allCases, id: \.self) { page in
                Text(LocalizedStringKey(page.rawValue)).tag(page)
            }
        }
        .padding(.horizontal)
        .frame(minHeight: 44)
    }

    private var routeSection: some View {
        Section {
            Picker("Output Route", selection: $selectedRoute) {
                ForEach(AudioOutputRouteKind.allCases) { route in
                    Label(route == activeRoute ? String(localized: "\(route.displayName) (Active)") : route.displayName, systemImage: route.systemImage)
                        .tag(route)
                }
            }
            .pickerStyle(.navigationLink)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            if selectedRoute == activeRoute, PerRouteEQStore.normalizedDeviceKey(outputName) != nil {
                Toggle("Dedicated profile for \(outputName)", isOn: Binding(
                    get: { controller.hasDeviceEQOverride(for: outputName) },
                    set: { controller.setUseDeviceEQOverride($0, forDeviceName: outputName, fallbackRoute: selectedRoute) }
                ))
            }
            Toggle("Enable Equalizer", isOn: setting(\.isEnabled))
        } footer: {
            if selectedRoute != activeRoute {
                Text("Editing an inactive route. Playback continues through \(outputName).")
            } else if activeDeviceName != nil {
                Text("Turning off this profile removes its settings and restores the shared route profile.")
            }
        }
    }

    private var responseSection: some View {
        let settings = currentSettings
        let toneConsoleActive = selectedRoute == activeRoute && controller.toneConsoleSettings.isEffectivelyActive
        let effectiveForHeadroom = toneConsoleActive ? controller.effectiveEQSettings(for: settings) : settings
        // The deck evaluates the live curve off the main actor. Revisit headroom on commit.
        let advice = draft == nil && !bypassed
            ? EqualizerDSP.peakBoostAndRecommendedPreamp(for: effectiveForHeadroom, sampleRate: rate) : nil
        return Section {
            VStack(spacing: 6) {
                comparison.padding(.horizontal, 8)
                if tab == .parametric {
                    if !expanded { deck }
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Button { endEdit(); expanded = true } label: {
                            Label("Expand Mastering EQ", systemImage: "arrow.up.left.and.arrow.down.right")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                    }
                } else {
                    EQResponseGraph(settings: bypassed ? .flat : settings, sampleRate: rate,
                                    onEdit: editingChanged, setGain: setGain)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            if let advice, advice.peakPositiveDb > 0.4 {
                // The DSP recommendation covers the user filters. Account for residual
                // positive gain from a headphone profile or Tone Console without ever increasing the level.
                let preamp = settings.isEnabled ? settings.preampDb : 0
                let macroPreamp = toneConsoleActive ? ToneConsoleMapper.recommendedPreampDb(for: controller.toneConsoleSettings) : 0
                let userSafePreamp = ((advice.recommendedPreampDb - macroPreamp) * 2).rounded(.down) / 2
                let netLimit = ((preamp - advice.peakPositiveDb) * 2).rounded(.down) / 2
                let recommended = max(-18, min(userSafePreamp, netLimit))
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(formatDb(advice.peakPositiveDb)) peak boost may engage the limiter.",
                          systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    if settings.isEnabled && recommended < preamp {
                        Button("Set Preamp to \(formatDb(recommended))") {
                            change { $0.preampDb = recommended }
                        }
                        .frame(minHeight: 44)
                    } else {
                        Text(settings.isEnabled ? "Reduce band gain for more headroom." : "Enable EQ to adjust the preamp.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var comparison: some View {
        let bypassed = controller.isEQBypassedForCompare
        let louder = bypassed ? EqualizerDSP.loudnessGainDb(of: currentSettings, sampleRate: 48_000) : 0
        return VStack(alignment: .leading, spacing: 6) {
            comparisonButtons(bypassed: bypassed)
            if louder >= 0.5 {
                Text("The equalizer makes the music about \(shownNumber("%.1f", louder)) dB louder. Louder often seems better.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func comparisonButtons(bypassed: Bool) -> some View {
        HStack {
            Button {
                controller.isEQBypassedForCompare.toggle()
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } label: {
                Label(bypassed ? "EQ Bypassed" : "Compare A/B",
                      systemImage: bypassed ? "pause.circle.fill" : "circle.lefthalf.filled")
                    .mobileButtonLabel()
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(bypassed ? Color.orange.opacity(0.22) : Color.secondary.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(selectedRoute != activeRoute && !bypassed)
            .accessibilityAddTraits(bypassed ? .isSelected : [])
            .accessibilityHint(bypassed ? "Restore equalization" : "Turns equalizer, headphone correction and crossfeed off, at about the same loudness")
            Spacer()
            Button {
                controller.undoLastEQChange(for: selectedRoute, deviceName: activeDeviceName)
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward").mobileButtonLabel().frame(minHeight: 44).contentShape(Rectangle())
            }
            .disabled(!controller.canUndoEQChange(for: selectedRoute, deviceName: activeDeviceName) || editingProfile != nil)
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
    }

    private func savePreset(named name: String) {
        let saved = controller.saveCustomEQPreset(name: name, from: currentSettings)
        change(custom: false) { $0.presetID = saved.id }
        newPresetName = ""
    }

    private var presetSection: some View {
        let activeCustomPreset = controller.customEQPresets.first(where: { $0.id == currentSettings.presetID })
        let exportName = activeCustomPreset?.name
            ?? EQPreset.builtIn(id: currentSettings.presetID)?.name
            ?? (activeDeviceName ?? selectedRoute.displayName)
        let exportDoc = EqualizerAPOTransferDocument(
            name: exportName,
            preampDb: currentSettings.preampDb,
            bands: currentSettings.allBandsAsFilters
        )

        return Section("Profile & Presets") {
            Picker("Preset", selection: Binding(
                get: { currentSettings.presetID },
                set: { id in
                    if let preset = EQPreset.builtIn(id: id)
                        ?? controller.customEQPresets.first(where: { $0.id == id }) {
                        controller.applyEQPreset(preset, for: selectedRoute, deviceName: activeDeviceName)
                    }
                }
            )) {
                ForEach(EQPreset.builtIns) { preset in
                    Text(preset.displayName).tag(preset.id)
                }
                if !controller.customEQPresets.isEmpty {
                    Divider()
                    ForEach(controller.customEQPresets) { preset in
                        Text(preset.displayName).tag(preset.id)
                    }
                }
                if EQPreset.builtIn(id: currentSettings.presetID) == nil && activeCustomPreset == nil {
                    Text("Custom").tag(currentSettings.presetID)
                }
            }
            SoundSlider(String(localized: "Preamp"), value: setting(\.preampDb, custom: true), in: -18...18,
                        step: 0.5, format: formatDb, onEdit: editingChanged)
                .disabled(!currentSettings.isEnabled)

            HStack(spacing: 12) {
                Button {
                    newPresetName = activeCustomPreset?.name ?? ""
                    showingSavePresetAlert = true
                } label: {
                    Label("Save Preset", systemImage: "square.and.arrow.down")
                        .mobileButtonLabel()
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)

                if let activeCustomPreset {
                    Spacer()
                    Button(role: .destructive) {
                        presetPendingDeletion = activeCustomPreset
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .mobileButtonLabel()
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .confirmationDialog(
                        "Delete \"\(activeCustomPreset.name)\"?",
                        isPresented: Binding(
                            get: { presetPendingDeletion != nil }, set: { if !$0 { presetPendingDeletion = nil } }),
                        titleVisibility: .visible,
                        presenting: presetPendingDeletion
                    ) { preset in
                        Button("Delete", role: .destructive) {
                            controller.deleteCustomEQPreset(id: preset.id)
                            change(custom: false) { $0.presetID = "custom" }
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    importingAPO = true
                } label: {
                    Label("Import APO .txt", systemImage: "doc.badge.plus")
                        .mobileButtonLabel()
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)

                Spacer()

                ShareLink(
                    item: exportDoc,
                    preview: SharePreview("\(exportName).txt")
                ) {
                    Label("Export .txt", systemImage: "square.and.arrow.up")
                        .mobileButtonLabel()
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
            if currentSettings.headphoneProfileID != nil {
                Text("The headphone correction is not included.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func importEqualizerAPO(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let text = try TextEncodingDetector.text(of: url)
            let defaultName = url.deletingPathExtension().lastPathComponent
            let parsed = EqualizerAPOCodec.parse(text, defaultName: defaultName)
            guard !parsed.bands.isEmpty else {
                apoStatusMessage = [String(localized: "No valid EqualizerAPO filter bands were found in this file."), parsed.warningText]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n")
                return
            }
            var updated = currentSettings
            updated.isEnabled = true
            updated.preampDb = parsed.preampDb
            // The file describes the whole curve, so the sliders must not add to it.
            updated.graphicGainsDb = Array(repeating: 0, count: 10)
            updated.parametricBands = parsed.bands
            let saved = controller.saveImportedEQPreset(name: parsed.name, from: updated)
            updated.presetID = saved.id
            controller.updateEQSettings(updated, for: selectedRoute, deviceName: activeDeviceName)
            let warnText = parsed.warnings.isEmpty ? "" : " (\(countText(parsed.warnings.count, "warning")))"
            apoStatusMessage = String(localized: "Imported \"\(saved.name)\" with \(updated.parametricBands.count) bands and \(formatDb(updated.preampDb)) preamp\(warnText).")
            if !parsed.warnings.isEmpty { apoStatusMessage? += "\n\n" + parsed.warningText }
        } catch {
            apoStatusMessage = error.plainText
        }
    }

    private var graphicColumns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 245), spacing: 24)]
    }

    private var graphicSection: some View {
        Section("10-Band Graphic EQ") {
            LazyVGrid(columns: graphicColumns, spacing: 10) {
                ForEach(EQPreset.graphicFrequenciesHz.indices, id: \.self) { index in
                    SoundSlider(frequencyName(index), value: Binding(
                        get: { graphicGain(currentSettings, index) },
                        set: { setGain(index, $0) }
                    ), in: -18...18, step: 0.5, format: formatDb, onEdit: editingChanged)
                }
            }
            .disabled(!currentSettings.isEnabled)
        }
    }

    private var headphoneSection: some View {
        let active = currentSettings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }
        return Section("Headphone Compensation & Crossfeed") {
            NavigationLink {
                MobileAutoEQBrowserView(
                    selectedProfileID: currentSettings.headphoneProfileID,
                    connectedRouteName: selectedRoute == activeRoute ? outputName : nil
                ) { chosenID in
                    change(custom: false) { $0.headphoneProfileID = chosenID }
                }
            } label: {
                LabeledContent("AutoEQ Profile", value: active?.name ?? String(localized: "None"))
            }
            if let active {
                Text("\(active.source) · Preamp \(formatDb(active.preampDb)) · \(active.bands.count) parametric bands")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Picker("BS2B Crossfeed", selection: setting(\.crossfeedPreset)) {
                ForEach(CrossfeedPreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            let crossfeed = currentSettings.crossfeedPreset
            let crossfeedActive = crossfeed != .off && !(selectedRoute == activeRoute && controller.isEQBypassedForCompare)
            MobileCrossfeedCurveView(
                cutoffHz: crossfeed.cutoffHz,
                feedLevelDb: crossfeed.feedLevelDb,
                isEnabled: crossfeedActive,
                sampleRate: controller.engine.crossfeedDSP.sampleRate
            )
        }
    }

    private var deck: some View {
        let owner = profile
        return MobileMasteringEQDeck(
            controller: controller, settings: currentSettings, sampleRate: rate,
            active: selectedRoute == activeRoute, bypassed: bypassed,
            transactionID: AnyHashable(owner), selection: $selectedBand,
            setBands: { bands in
                guard owner == profile, !bypassed, bands != currentSettings.parametricBands else { return }
                change { $0.parametricBands = bands }
            },
            edit: { editing in
                guard owner == profile else { return }
                editingChanged(editing)
            },
            cancel: cancelEdit
        )
    }

    private var addFilter: some View {
        Button {
            let band = EQBand(frequencyHz: 1_000)
            change {
                $0.isEnabled = true
                $0.parametricBands.append(band)
            }
            selectedBand = band.id
        } label: {
            Label("Add Band", systemImage: "plus").frame(minHeight: 44)
        }
        .disabled(bypassed || currentSettings.parametricBands.count >= EqualizerDSP.maxActiveBands - 10)
    }

    private var parametricSection: some View {
        let bands = currentSettings.parametricBands
        return Section("Parametric Filters") {
            addFilter
            ForEach(Array(bands.enumerated()), id: \.element.id) { i, band in
                Button {
                    selectedBand = band.id
                } label: {
                    HStack {
                        Text("\(i + 1)").monospacedDigit()
                        VStack(alignment: .leading) {
                            Text(band.filterType.mobileFilterName)
                            Text("\(band.frequencyHz.formatted(.number.precision(.fractionLength(0)))) Hz · Q \(band.q.formatted(.number.precision(.fractionLength(0...2))))")
                                .font(.caption.monospacedDigit()).foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        if !band.isEnabled { Text("Off").font(.caption) }
                        if (selectedBand ?? bands.first?.id) == band.id { Image(systemName: "checkmark") }
                    }
                    .frame(minHeight: 44)
                }
            }
            .onDelete { indices in
                change { $0.parametricBands.remove(atOffsets: indices) }
                selectedBand = nil
            }
        }
        .disabled(bypassed)
    }

    private func setting<T>(_ path: WritableKeyPath<EQSettings, T>, custom: Bool = false) -> Binding<T> {
        let owner = profile
        return Binding(get: { currentSettings[keyPath: path] }, set: { value in
            guard owner == profile else { return }
            change(custom: custom) { $0[keyPath: path] = value }
        })
    }

    private func setGain(_ index: Int, _ gain: Double) {
        change {
            if $0.graphicGainsDb.count < 10 {
                $0.graphicGainsDb += Array(repeating: 0, count: 10 - $0.graphicGainsDb.count)
            }
            $0.graphicGainsDb[index] = gain
        }
    }

    // Preview the live sound during a drag without persisting or recording Undo for every sample.
    private func change(custom: Bool = true, _ mutation: (inout EQSettings) -> Void) {
        var updated = currentSettings
        mutation(&updated)
        if custom { updated.presetID = "custom" }
        guard updated != currentSettings else { return }
        if let editingProfile {
            guard editingProfile == profile else { return }
            draft = updated
            guard selectedRoute == activeRoute, !controller.isEQBypassedForCompare, previewTask == nil else { return }
            // Stage the newest draft at most once per frame. Persistence happens only on lift.
            previewTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
                previewTask = nil
                guard self.editingProfile == editingProfile, editingProfile == profile, let draft,
                      !controller.isEQBypassedForCompare else { return }
                controller.previewActiveRouteEQ(draft)
            }
        } else {
            controller.updateEQSettings(updated, for: selectedRoute, deviceName: activeDeviceName)
        }
    }

    private func editingChanged(_ editing: Bool) {
        if editing { editingProfile = profile }
        else { endEdit() }
    }

    private func cancelEdit() {
        previewTask?.cancel()
        previewTask = nil
        if draft != nil {
            controller.restoreRouteEQ()
        }
        draft = nil
        editingProfile = nil
    }

    private func endEdit() {
        previewTask?.cancel()
        previewTask = nil
        defer { draft = nil; editingProfile = nil }
        guard let draft, let editingProfile else { return }
        if profile == editingProfile {
            if draft != controller.perRouteEQ.settings(for: selectedRoute, deviceName: activeDeviceName) {
                controller.updateEQSettings(draft, for: selectedRoute, deviceName: activeDeviceName)
            } else {
                controller.restoreRouteEQ()
            }
        } else {
            // An output change interrupted the drag. Never write its preview into another profile.
            controller.restoreRouteEQ()
        }
    }
}

private func formatDb(_ value: Double) -> String {
    abs(value) < 0.05 ? shownNumber("%.1f dB", 0.0) : shownNumber("%+.1f dB", value)
}

private func frequencyName(_ index: Int) -> String {
    let hz = Int(EQPreset.graphicFrequenciesHz[index])
    return hz < 1_000 ? "\(hz) Hz" : "\(hz / 1_000) kHz"
}

private func graphicGain(_ settings: EQSettings, _ index: Int) -> Double {
    settings.graphicGainsDb.indices.contains(index) ? settings.graphicGainsDb[index] : 0
}

private struct SoundSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let onEdit: (Bool) -> Void

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
         format: @escaping (Double) -> String, onEdit: @escaping (Bool) -> Void = { _ in }) {
        self.title = NSLocalizedString(title, comment: "")
        _value = value
        self.range = range
        self.step = step
        self.format = format
        self.onEdit = onEdit
    }

    var body: some View {
        VStack(spacing: 0) {
            LabeledContent(title, value: format(value)).font(.subheadline.monospacedDigit())
            Slider(value: Binding(
                get: { min(range.upperBound, max(range.lowerBound, value)) },
                set: { value = min(range.upperBound, max(range.lowerBound, $0)) }
            ), in: range, step: step, onEditingChanged: onEdit)
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
                .accessibilityAdjustableAction { direction in
                    let delta = direction == .increment ? step : -step
                    value = min(range.upperBound, max(range.lowerBound, value + delta))
                }
        }
    }
}

private struct BufferedSoundSlider: View {
    let title: String
    let committedValue: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let onPreview: ((Double) -> Void)?
    let onCommit: (Double) -> Void

    @State private var draftValue: Double
    @State private var isEditing = false

    init(
        _ title: String,
        value: Double,
        in range: ClosedRange<Double>,
        step: Double,
        format: @escaping (Double) -> String,
        onPreview: ((Double) -> Void)? = nil,
        onCommit: @escaping (Double) -> Void
    ) {
        self.title = NSLocalizedString(title, comment: "")
        self.committedValue = value
        self.range = range
        self.step = step
        self.format = format
        self.onPreview = onPreview
        self.onCommit = onCommit
        _draftValue = State(initialValue: value)
    }

    var body: some View {
        SoundSlider(
            title,
            value: Binding(
                get: { isEditing ? draftValue : committedValue },
                set: { next in
                    let clamped = min(range.upperBound, max(range.lowerBound, next))
                    draftValue = clamped
                    if isEditing {
                        onPreview?(clamped)
                    } else {
                        onCommit(clamped)
                    }
                }
            ),
            in: range,
            step: step,
            format: format,
            onEdit: { editing in
                if editing {
                    draftValue = committedValue
                    isEditing = true
                } else {
                    isEditing = false
                    if abs(draftValue - committedValue) > 1e-6 {
                        onCommit(draftValue)
                    }
                }
            }
        )
        .onChange(of: committedValue) { _, newValue in
            if !isEditing {
                draftValue = newValue
            }
        }
        .onDisappear {
            if isEditing {
                isEditing = false
                if abs(draftValue - committedValue) > 1e-6 {
                    onCommit(draftValue)
                }
            }
        }
    }
}

struct ParametricFilterRow: View {
    @Binding var band: EQBand
    let sampleRate: Double
    let onEdit: (Bool) -> Void

    var body: some View {
        let upper = EQPlotGeometry.maxEditableFrequencyHz(sampleRate: sampleRate)
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Enable Band", isOn: $band.isEnabled).frame(minHeight: 44)
            Picker(String(localized: "eq.filter", defaultValue: "Filter"), selection: $band.filterType) {
                ForEach(EQFilterType.allCases, id: \.self) { type in
                    Text(type.mobileFilterName).tag(type)
                }
            }
            .pickerStyle(.menu).frame(minHeight: 44)
            SoundSlider(String(localized: "Frequency"), value: Binding(
                get: { EQPlotGeometry.normalizedX(forFrequencyHz: band.frequencyHz) },
                set: { band.frequencyHz = EQPlotGeometry.frequencyHz(forNormalizedX: $0, sampleRate: sampleRate) }
            ), in: 0...EQPlotGeometry.normalizedX(forFrequencyHz: upper), step: 0.0001,
                        format: { _ in "\(band.frequencyHz.formatted(.number.precision(.fractionLength(0...1)))) Hz" },
                        onEdit: onEdit)
            if EQPlotGeometry.supportsGainAdjustment(band.filterType) {
                SoundSlider(String(localized: "Gain"), value: $band.gainDb, in: -18...18, step: 0.1, format: formatDb, onEdit: onEdit)
            }
            SoundSlider("Q", value: $band.q, in: 0.1...16, step: 0.05,
                        format: { shownNumber("%.2f", $0) }, onEdit: onEdit)
        }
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
    @State private var totalMatchingCount: Int = 0
    @State private var catalogCount: Int = 0
    @State private var suggested: AutoEQCatalogEntry? = nil
    @State private var isSearching: Bool = false

    private struct SearchQuery: Equatable {
        let text: String
        let formFactor: AutoEQFormFactor?
    }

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
        MobileList {
            if let suggested, searchText.isEmpty {
                Section("Matched Connected Output") {
                    Button {
                        onSelect(suggested.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggested.name)
                                    .foregroundStyle(Color.primary)
                                Text("\(suggested.source) · Preamp \(shownNumber("%+.1f dB", suggested.preampDb))")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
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
                .mobileSegments()
            }

            Section {
                if entries.isEmpty && catalogCount > 0 && !searchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
                ForEach(entries) { entry in
                    Button {
                        onSelect(entry.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .foregroundStyle(Color.primary)
                                Text("\(entry.source) · \(entry.formFactor.shortLabel) · \(shownNumber("%+.1f dB", entry.preampDb))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            if selectedProfileID == entry.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                if isSearching && entries.isEmpty {
                    Text("Searching Offline AutoEQ Profiles…")
                } else if catalogCount > 0 {
                    Text("\(catalogCount.formatted()) Offline AutoEQ Profiles")
                } else {
                    Text("Offline AutoEQ Profiles")
                }
            } footer: {
                if totalMatchingCount > entries.count {
                    Text("Showing \(entries.count.formatted()) of \(totalMatchingCount.formatted()) — search to narrow.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle("AutoEQ Profiles")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search headphone or IEM")
        .task(id: connectedRouteName) {
            let route = connectedRouteName
            let result: (count: Int, match: AutoEQCatalogEntry?) = await Task.detached(priority: .userInitiated) {
                let catalog = AutoEQCatalog.shared
                let match: AutoEQCatalogEntry?
                if let route, !route.isEmpty {
                    match = catalog.bestMatch(forOutputDeviceName: route)
                } else {
                    match = nil
                }
                return (catalog.count, match)
            }.value
            guard !Task.isCancelled else { return }
            catalogCount = result.count
            suggested = result.match
        }
        .task(id: SearchQuery(text: searchText, formFactor: formFactor)) {
            let query = searchText
            let factor = formFactor
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            isSearching = true
            defer { isSearching = false }
            let result: (total: Int, top: [AutoEQCatalogEntry], catalogCount: Int) = await Task.detached(priority: .userInitiated) {
                let catalog = AutoEQCatalog.shared
                let count = catalog.count
                let allMatches = catalog.search(query: query, formFactor: factor, limit: count)
                return (allMatches.count, Array(allMatches.prefix(100)), count)
            }.value
            guard !Task.isCancelled else { return }
            catalogCount = result.catalogCount
            totalMatchingCount = result.total
            entries = result.top
        }
    }
}

private struct EQResponseGraph: View {
    let settings: EQSettings
    let sampleRate: Double
    let onEdit: (Bool) -> Void
    let setGain: (Int, Double) -> Void
    @Environment(\.mobileThemePalette) private var palette
    @State private var selectedBand: Int?
    @State private var startingGain = 0.0

    private static let frequencies = EqualizerDSP.logarithmicPlotFrequencies(count: 96)
    private static let labels = [(31.0, "31"), (125.0, "125"), (500.0, "500"),
                                 (2_000.0, "2k"), (8_000.0, "8k"), (16_000.0, "16k")]

    private struct Plot {
        let rect: CGRect
        init(_ size: CGSize) {
            rect = CGRect(x: 30, y: 12, width: max(1, size.width - 40), height: max(1, size.height - 48))
        }

        func x(_ hz: Double) -> CGFloat { rect.minX + rect.width * log10(hz / 20) / 3 }
        func y(_ db: Double) -> CGFloat { rect.midY - rect.height * EQPlotGeometry.clampGainDb(db) / 36 }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { space in
                let plot = Plot(space.size)
                Canvas { context, _ in
                    drawGrid(in: &context, plot: plot)
                    drawResponse(in: &context, plot: plot)
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge) // the scale has a fixed margin
                .overlay {
                    if settings.isEnabled {
                        BandDragArea(
                            band: { band(at: $0, plot: plot) },
                            begin: { index in
                                selectedBand = index
                                startingGain = graphicGain(settings, index)
                                onEdit(true)
                            },
                            move: { adjust(by: $0, plot: plot) },
                            end: finish
                        )
                    }
                }
            }
            .frame(height: 196)
            .accessibilityHidden(true)
            if let selectedBand {
                Text("\(frequencyName(selectedBand)) · \(formatDb(graphicGain(settings, selectedBand)))")
                    .font(.footnote.weight(.semibold).monospacedDigit())
            } else {
                Text(settings.isEnabled ? "Drag a band up or down to adjust gain." : "Enable the equalizer to adjust bands.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .onChange(of: settings.isEnabled) { _, enabled in if !enabled { finish() } }
        .onDisappear(perform: finish)
    }

    private func drawGrid(in context: inout GraphicsContext, plot: Plot) {
        let rect = plot.rect
        for db in [-18, -9, 0, 9, 18] {
            let y = plot.y(Double(db))
            let line = CGRect(x: rect.minX, y: y, width: rect.width, height: db == 0 ? 1.2 : 0.5)
            context.fill(Path(line), with: .color(palette.separator))
            let label = Text(db > 0 ? "+\(db)" : "\(db)").font(.caption2).foregroundColor(palette.secondaryInk)
            context.draw(label, at: CGPoint(x: rect.minX - 6, y: y), anchor: .trailing)
        }
        for (hz, title) in Self.labels {
            let x = plot.x(hz)
            let line = CGRect(x: x, y: rect.minY, width: 0.5, height: rect.height)
            context.fill(Path(line), with: .color(palette.separator))
            let label = Text(title).font(.caption2).foregroundColor(palette.secondaryInk)
            let stagger = rect.width < 240 && hz == 16_000
            context.draw(label, at: CGPoint(x: x, y: rect.maxY + (stagger ? 26 : 12)))
        }
    }

    private func response() -> [Double] {
        EqualizerDSP.frequencyResponseCurve(settings: settings, frequenciesHz: Self.frequencies, sampleRate: sampleRate)
    }

    // Interpolate the same plotted samples so the handles stay on the combined response,
    // even with overlapping filters, preamp and headphone compensation.
    private func handles(on db: [Double], plot: Plot) -> [CGPoint] {
        EQPreset.graphicFrequenciesHz.map { hz -> CGPoint in
            let sample = log10(hz / 20) / 3 * Double(db.count - 1)
            let left = max(0, min(db.count - 2, Int(sample)))
            let t = CGFloat(sample - Double(left))
            let from: CGFloat = plot.y(db[left])
            let to: CGFloat = plot.y(db[left + 1])
            let y: CGFloat = from + (to - from) * t
            return CGPoint(x: plot.x(hz), y: y)
        }
    }

    private func drawResponse(in context: inout GraphicsContext, plot: Plot) {
        let frequencies = Self.frequencies
        let db = response()
        var curve = Path()
        for i in frequencies.indices {
            let point = CGPoint(x: plot.x(frequencies[i]), y: plot.y(db[i]))
            if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
        }
        context.stroke(curve, with: .color(palette.playerAccent), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        for (index, point) in handles(on: db, plot: plot).enumerated() {
            let radius: CGFloat = index == selectedBand ? 8 : 5
            let handle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: handle), with: .color(palette.canvasBackground))
            context.stroke(Path(ellipseIn: handle), with: .color(palette.primaryInk), lineWidth: 2)
        }
    }

    private func band(at touch: CGPoint, plot: Plot) -> Int? {
        EQHandleTouch.index(at: touch, handles: handles(on: response(), plot: plot))
    }

    private func adjust(by height: CGFloat, plot: Plot) {
        guard settings.isEnabled, let index = selectedBand else { return }
        let gain = startingGain - Double(height / plot.rect.height) * 36
        let next = EQPlotGeometry.clampGainDb((gain * 10).rounded() / 10)
        if next != graphicGain(settings, index) { setGain(index, next) }
    }

    private func finish() {
        guard selectedBand != nil else { return }
        selectedBand = nil
        onEdit(false)
    }
}

/// Which handle a finger means. A touch away from all of them belongs to the list around the curve.
enum EQHandleTouch {
    static func index(at touch: CGPoint, handles: [CGPoint], reach: CGFloat = 26) -> Int? {
        guard let nearest = handles.indices.min(by: { abs(handles[$0].x - touch.x) < abs(handles[$1].x - touch.x) }),
              abs(handles[nearest].x - touch.x) <= reach, abs(handles[nearest].y - touch.y) <= reach else { return nil }
        return nearest
    }
}

/// Only a touch on a handle starts a drag, and then the list and the sheet wait for it.
/// Everywhere else the page scrolls as usual, without changing the sound.
private struct BandDragArea: UIViewRepresentable {
    let band: (CGPoint) -> Int?
    let begin: (Int) -> Void
    let move: (CGFloat) -> Void
    let end: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.area = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var area: BandDragArea
        private var touched: Int?
        init(_ area: BandDragArea) { self.area = area }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view else { return false }
            touched = area.band(touch.location(in: view))
            return touched != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            touched != nil && otherGestureRecognizer is UIPanGestureRecognizer
        }

        @objc func drag(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            switch pan.state {
            case .began:
                guard let touched else { return }
                area.begin(touched)
                // The first few points only decided that this is a drag. They must not make the gain jump.
                pan.setTranslation(.zero, in: view)
            case .changed:
                area.move(pan.translation(in: view).y)
            case .ended, .cancelled, .failed:
                area.end()
            default:
                break
            }
        }
    }
}

private struct EqualizerAPOTransferDocument: Transferable {
    let name: String
    let preampDb: Double
    let bands: [EQBand]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { doc in
            let text = EqualizerAPOCodec.export(
                name: doc.name,
                preampDb: doc.preampDb,
                bands: doc.bands
            )
            return Data(text.utf8)
        }
        .suggestedFileName("SonoKeep-EQ.txt")
    }
}

private struct ToneConsoleSection: View {
    @ObservedObject var controller: MobilePlaybackController
    @State private var previewDraft: ToneConsoleSettings?

    private func formatMacro(_ value: Double) -> String {
        let db = value * 0.6
        if abs(value) < 0.05 { return "0 (0.0 dB)" }
        return shownNumber("%+.1f (%+.1f dB)", value, db)
    }

    private func previewMacro(_ keyPath: WritableKeyPath<ToneConsoleSettings, Double>, value: Double) {
        var next = previewDraft ?? controller.toneConsoleSettings
        next[keyPath: keyPath] = value
        previewDraft = next
        controller.previewToneConsole(next)
    }

    private func commitMacro(_ keyPath: WritableKeyPath<ToneConsoleSettings, Double>, value: Double) {
        previewDraft = nil
        var next = controller.toneConsoleSettings
        next[keyPath: keyPath] = value
        controller.toneConsoleSettings = next
    }

    var body: some View {
        let displayedTone = previewDraft ?? controller.toneConsoleSettings
        return Section {
            Toggle("Enable Tone Console", isOn: $controller.toneConsoleSettings.isEnabled)
            if controller.toneConsoleSettings.isEnabled {
                BufferedSoundSlider(String(localized: "Sub-Bass (55 Hz)"), value: controller.toneConsoleSettings.subBass,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: formatMacro,
                                    onPreview: { previewMacro(\.subBass, value: $0) },
                                    onCommit: { commitMacro(\.subBass, value: $0) })
                BufferedSoundSlider(String(localized: "Warmth (180 Hz)"), value: controller.toneConsoleSettings.warmth,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: formatMacro,
                                    onPreview: { previewMacro(\.warmth, value: $0) },
                                    onCommit: { commitMacro(\.warmth, value: $0) })
                BufferedSoundSlider(String(localized: "Vocal Presence (2.4 kHz)"), value: controller.toneConsoleSettings.vocalPresence,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: formatMacro,
                                    onPreview: { previewMacro(\.vocalPresence, value: $0) },
                                    onCommit: { commitMacro(\.vocalPresence, value: $0) })
                BufferedSoundSlider(String(localized: "Sibilance De-Ess (6.8 kHz)"), value: controller.toneConsoleSettings.sibilanceDeEss,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: { value in
                                        let db = -value * 0.6
                                        if abs(value) < 0.05 { return "0 (0.0 dB)" }
                                        return shownNumber("%+.1f (%+.1f dB)", value, db)
                                    },
                                    onPreview: { previewMacro(\.sibilanceDeEss, value: $0) },
                                    onCommit: { commitMacro(\.sibilanceDeEss, value: $0) })
                BufferedSoundSlider(String(localized: "Treble Sparkle (9.5 kHz)"), value: controller.toneConsoleSettings.trebleSparkle,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: formatMacro,
                                    onPreview: { previewMacro(\.trebleSparkle, value: $0) },
                                    onCommit: { commitMacro(\.trebleSparkle, value: $0) })
                BufferedSoundSlider(String(localized: "Air (14.5 kHz)"), value: controller.toneConsoleSettings.air,
                                    in: ToneConsoleSettings.sliderRange, step: 0.5, format: formatMacro,
                                    onPreview: { previewMacro(\.air, value: $0) },
                                    onCommit: { commitMacro(\.air, value: $0) })

                let recPreamp = ToneConsoleMapper.recommendedPreampDb(for: displayedTone)
                if recPreamp < -0.05 {
                    LabeledContent("Auto Headroom Trim", value: formatDb(recPreamp))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button("Reset Tone Console") {
                    previewDraft = nil
                    controller.toneConsoleSettings = ToneConsoleSettings(isEnabled: true)
                }
                .disabled(!displayedTone.isEffectivelyActive)
            }
        } header: {
            HStack(spacing: 6) {
                Text("Tone Console")
                MobileInfoPopoverButton(
                    title: String(localized: "Tone Console"),
                    message: String(localized: "Six everyday tone controls on top of your equalizer, whose settings stay as they are. The level drops a little if needed so boosts don't distort.")
                )
            }
        }
        .onChange(of: controller.toneConsoleSettings) { _, _ in
            previewDraft = nil
        }
    }
}

private struct AudioLabSections: View {
    @ObservedObject var controller: MobilePlaybackController
    @ObservedObject private var metersState: MobilePlaybackMetersState
    @State private var importing = false
    @State private var loading = false
    @State private var loadError: String?
    @State private var nightContourPreview: NightContourSettings?

    init(controller: MobilePlaybackController) {
        self.controller = controller
        self._metersState = ObservedObject(wrappedValue: controller.metersState)
    }

    var body: some View {
        clippingAndFineTrimSection
        nightContourSection
        matrix
        convolution
        Section("Transitions, Silence & Loudness") {
            Toggle("Sweet Fades", isOn: $controller.transitionSettings.sweetFadesEnabled)
            Toggle("Preserve Gapless Albums", isOn: $controller.transitionSettings.preserveGaplessAlbums)
            Toggle("Silence Trimmer", isOn: $controller.transitionSettings.skipSilenceEnabled)
            if controller.transitionSettings.skipSilenceEnabled {
                BufferedSoundSlider(
                    String(localized: "Silence Threshold"),
                    value: controller.transitionSettings.silenceThresholdDb,
                    in: -60...(-28),
                    step: 1,
                    format: { String(format: "%.0f dBFS", $0) },
                    onCommit: { controller.transitionSettings.silenceThresholdDb = $0 }
                )
            }
            Toggle("Loudness Levelling", isOn: $controller.loudnessLevellingEnabled)
        }
    }

    private var clippingAndFineTrimSection: some View {
        let metrics = metersState.clippingMetrics
        let hasClipped = metrics.clippedSampleCount > 0
        return Section {
            HStack(spacing: 10) {
                Circle()
                    .fill(hasClipped ? Color.red : Color.green.opacity(0.75))
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hasClipped ? "Clipping Detected" : "Output Headroom Clean")
                        .font(.subheadline.weight(.semibold))
                    if hasClipped {
                        let peakOvershootDb = metrics.peakLinear > 1.0 ? 20.0 * log10(Double(metrics.peakLinear)) : 0.0
                        Text("\(metrics.clippedSampleCount) clipped samples · Peak +\(shownNumber("%.2f", peakOvershootDb)) dB")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("0 clipped samples since last reset")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    controller.resetClippingCounter()
                } label: {
                    Text("Reset")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!hasClipped)
            }
            if hasClipped && metrics.suggestedAttenuationDb < -0.05 {
                Button("Apply \(formatDb(metrics.suggestedAttenuationDb)) Headroom Trim") {
                    controller.applySuggestedHeadroomAttenuation()
                }
                .frame(minHeight: 44)
            }

            BufferedSoundSlider(
                String(localized: "Fine Trim (\(controller.telemetry.outputRouteName))"),
                value: controller.fineDigitalTrimDb,
                in: -24...0,
                step: 0.5,
                format: formatDb,
                onPreview: { controller.engine.fineDigitalTrimDb = $0 },
                onCommit: { controller.fineDigitalTrimDb = $0 }
            )
        } header: {
            HStack(spacing: 6) {
                Text("Clip Guard & Fine Trim")
                MobileInfoPopoverButton(
                    title: String(localized: "Clip Guard & Fine Trim"),
                    message: String(localized: "Shows when the equalizer or other effects make the music louder than digital sound can be, and turns it down with one tap. Fine Trim lowers the volume in steps of 0.5 dB, for earphones that are too loud even at low volume. It is saved for each output device.")
                )
            }
        }
    }

    private var nightContourSection: some View {
        let nc = nightContourPreview ?? controller.nightContourSettings
        return Section {
            Toggle("Equal-Loudness Contour", isOn: $controller.nightContourSettings.isEnabled)
            if controller.nightContourSettings.isEnabled {
                BufferedSoundSlider(
                    String(localized: "Reference SPL"),
                    value: controller.nightContourSettings.referenceSPLdB,
                    in: 65...90,
                    step: 1,
                    format: { String(format: "%.0f dB SPL", $0) },
                    onPreview: { value in
                        var draft = controller.nightContourSettings
                        draft.referenceSPLdB = value
                        nightContourPreview = draft
                        controller.engine.applyNightContourSettings(draft)
                    },
                    onCommit: { value in
                        nightContourPreview = nil
                        controller.nightContourSettings.referenceSPLdB = value
                    }
                )
                LabeledContent("Active Compensation") {
                    Text(String(localized: "Bass \(shownNumber("%+.1f", nc.computedBassBoostDb)) dB · Treble \(shownNumber("%+.1f", nc.computedTrebleBoostDb)) dB"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Estimated Listening Level") {
                    Text(String(format: "%.0f dB SPL", nc.estimatedSPLdB))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Night Contour")
                MobileInfoPopoverButton(
                    title: String(localized: "Night Contour"),
                    message: String(localized: "Raises bass (80 Hz) and treble (10 kHz) when you listen more quietly than your reference level, following the equal-loudness curves of ISO 226:2023. At or above that level nothing is changed. With loud songs the limiter can take back part of the bass.")
                )
            }
        }
        .onChange(of: controller.nightContourSettings) { _, _ in
            nightContourPreview = nil
        }
    }

    private var matrix: some View {
        Section("Stereo Channel Matrix") {
            Toggle("Enable Matrix", isOn: $controller.stereoMatrixSettings.isEnabled)
            BufferedSoundSlider(
                String(localized: "Balance"),
                value: controller.stereoMatrixSettings.balance,
                in: -1...1,
                step: 0.01,
                format: { value in
                    if abs(value) < 0.005 { return String(localized: "Center") }
                    return (value < 0 ? "L " : "R ") + percent(abs(value))
                },
                onPreview: { value in
                    var draft = controller.stereoMatrixSettings
                    draft.balance = value
                    controller.engine.applyStereoMatrixSettings(draft)
                },
                onCommit: { controller.stereoMatrixSettings.balance = $0 }
            )
            BufferedSoundSlider(
                String(localized: "Stereo Width"),
                value: controller.stereoMatrixSettings.stereoWidth,
                in: 0...1.5,
                step: 0.01,
                format: percent,
                onPreview: { value in
                    var draft = controller.stereoMatrixSettings
                    draft.stereoWidth = value
                    controller.engine.applyStereoMatrixSettings(draft)
                },
                onCommit: { controller.stereoMatrixSettings.stereoWidth = $0 }
            )
            BufferedSoundSlider(
                String(localized: "Digital Headroom"),
                value: controller.stereoMatrixSettings.headroomDb,
                in: -12...0,
                step: 0.5,
                format: formatDb,
                onPreview: { value in
                    var draft = controller.stereoMatrixSettings
                    draft.headroomDb = value
                    controller.engine.applyStereoMatrixSettings(draft)
                },
                onCommit: { controller.stereoMatrixSettings.headroomDb = $0 }
            )
            Toggle("Mono Fold-Down", isOn: $controller.stereoMatrixSettings.monoDownmix)
            Toggle("Swap Left / Right", isOn: $controller.stereoMatrixSettings.swapChannels)
            Toggle("Invert Left Polarity", isOn: $controller.stereoMatrixSettings.invertPolarityLeft)
            Toggle("Invert Right Polarity", isOn: $controller.stereoMatrixSettings.invertPolarityRight)
        }
    }

    private func percent(_ value: Double) -> String { "\(Int(clamped: (value * 100).rounded()))%" }

    private var convolution: some View {
        Section {
            Button { importing = true } label: {
                Label(loading ? "Loading…" : "Load Impulse Response", systemImage: "folder")
                    .frame(minHeight: 44)
            }
            .disabled(loading)
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.impulseTypes) { result in
                Task { @MainActor in
                    loading = true
                    defer { loading = false }
                    do { try await controller.loadImpulseResponse(from: result.get()) }
                    catch { loadError = error.plainText }
                }
            }
            .alert("Couldn’t Load Impulse Response", isPresented: Binding(
                get: { loadError != nil }, set: { if !$0 { loadError = nil } }
            )) {
                Button("OK") { loadError = nil }
            } message: { Text(loadError ?? "") }

            if let info = controller.loadedImpulseInfo {
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.displayName).font(.headline)
                    Text(MobilePlaybackTelemetry.formatRate(info.originalSampleRate))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    decayPreview(info.waveformPreview)
                }
            } else if controller.convolutionSettings.impulseFilePath != nil {
                Text("\(controller.convolutionSettings.effectiveDisplayName) · Reload this file to use it.")
            } else {
                Text("Choose a WAV, AIFF or CAF file.").font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Enable Convolution", isOn: $controller.convolutionSettings.isEnabled)
                .disabled(controller.loadedImpulseInfo == nil)
            BufferedSoundSlider(
                String(localized: "Wet / Dry Mix"),
                value: controller.convolutionSettings.wetDryMix,
                in: 0...1,
                step: 0.01,
                format: { String(localized: "\(percent($0)) wet") },
                onPreview: { value in
                    var draft = controller.convolutionSettings
                    draft.wetDryMix = value
                    controller.engine.applyConvolutionSettings(draft)
                },
                onCommit: { controller.convolutionSettings.wetDryMix = $0 }
            )
            BufferedSoundSlider(
                String(localized: "Trim Gain"),
                value: controller.convolutionSettings.gainDb,
                in: -18...12,
                step: 0.5,
                format: formatDb,
                onPreview: { value in
                    var draft = controller.convolutionSettings
                    draft.gainDb = value
                    controller.engine.applyConvolutionSettings(draft)
                },
                onCommit: { controller.convolutionSettings.gainDb = $0 }
            )
            Toggle("Auto-Normalize", isOn: $controller.convolutionSettings.autoNormalizeGain)
            if controller.convolutionSettings.impulseFilePath != nil {
                Button("Clear Impulse Response", role: .destructive) { controller.clearImpulseResponse() }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Convolution IR")
                MobileInfoPopoverButton(
                    title: String(localized: "Convolution IR"),
                    message: String(localized: "Applies a correction file (an impulse response) to everything you play. Room-correction tools such as REW and some headphone profiles give you one as a .wav file.")
                )
            }
        }
    }

    private static let impulseTypes: [UTType] = ["wav", "aiff", "aif", "caf"].compactMap {
        UTType(filenameExtension: $0)
    }

    private func decayPreview(_ values: [Float]) -> some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let step = size.width / CGFloat(values.count)
            for (i, value) in values.enumerated() {
                let height = max(1, CGFloat(abs(value)) * size.height)
                let rect = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2,
                                  width: max(1, step * 0.75), height: height)
                context.fill(Path(rect), with: .color(.accentColor))
            }
        }
        .frame(height: 60)
        .accessibilityHidden(true)
    }
}

private struct PresetReplacementQuestion: ViewModifier {
    @Binding var preset: EQPreset?
    let replace: (EQPreset) -> Void
    let cancel: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Replace \"\(preset?.name ?? "")\"?",
            isPresented: Binding(get: { preset != nil }, set: { if !$0 { preset = nil } }),
            presenting: preset
        ) { existing in
            Button("Replace", role: .destructive) { replace(existing) }
            Button("Cancel", role: .cancel, action: cancel)
        } message: { _ in
            Text("You already have a preset with this name. Its settings will be lost.")
        }
    }
}
