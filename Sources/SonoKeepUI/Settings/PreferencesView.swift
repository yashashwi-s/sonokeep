import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations

public extension Notification.Name {
    static let focusSettingsSearch = Notification.Name("audio.sonokeep.focusSettingsSearch")
}

private struct SettingsHighlightedSectionKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private extension EnvironmentValues {
    var settingsHighlightedSection: String? {
        get { self[SettingsHighlightedSectionKey.self] }
        set { self[SettingsHighlightedSectionKey.self] = newValue }
    }
}

/// A stable sidebar keeps settings discoverable even at the minimum window size.
public struct PreferencesView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("audio.sonokeep.settings.lastPane") private var rememberedPane: SettingsPane = .general
    @State private var initialPane: SettingsPane?
    @State private var search = ""
    @State private var activeResult = 0
    @State private var jump: SettingsJump?
    @State private var highlightedSection: String?
    @State private var highlightClearTask: Task<Void, Never>?
    @FocusState private var searching: Bool

    public init() {}

    init(initialPane: SettingsPane) {
        _initialPane = State(initialValue: initialPane)
    }

    private var selectedPane: SettingsPane { initialPane ?? rememberedPane }
    private var results: [SettingsSearchResult] { SettingsSearchResult.matches(search) }

    public var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
                .frame(width: 202)
            Divider()
            ScrollViewReader { proxy in
                detailPane
                    .environment(\.settingsHighlightedSection, highlightedSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                    .overlay(alignment: .bottom) {
                        if let toast = appState.toast, toast.actionTitle == nil {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: toast.isError ? "exclamationmark.triangle" : "checkmark.circle")
                                    .foregroundStyle(toast.isError ? palette.criticalTextColor : palette.accent)
                                    .accessibilityHidden(true)
                                Text([toast.title, toast.detail].compactMap { $0 }.joined(separator: " · "))
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(palette.ink)
                                    .textSelection(.enabled)
                                Spacer()
                                Button { appState.toast = nil } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Dismiss message")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(palette.surface)
                            .overlay(alignment: .top) { Divider() }
                            .shadow(color: Color.black.opacity(0.08), radius: 6, y: -2)
                        }
                    }
                    .task(id: jump?.id) {
                        guard let title = jump?.section else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            proxy.scrollTo(title, anchor: .top)
                        }
                        triggerSectionHighlight(title)
                    }
            }
        }
        .navigationTitle(selectedPane.title)
        .frame(minWidth: 780, idealWidth: 840, minHeight: 540, idealHeight: 600)
        .background(palette.surface)
        .onReceive(NotificationCenter.default.publisher(for: .focusSettingsSearch)) { _ in
            searching = true
        }
        .onDisappear {
            highlightClearTask?.cancel()
            highlightClearTask = nil
        }
    }

    private func triggerSectionHighlight(_ sectionTitle: String) {
        highlightClearTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            highlightedSection = sectionTitle
        }
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.30)) {
                if highlightedSection == sectionTitle {
                    highlightedSection = nil
                }
            }
        }
    }

    private func selectPane(_ pane: SettingsPane) {
        initialPane = nil
        rememberedPane = pane
        jump = nil
    }

    private func choose(_ result: SettingsSearchResult) {
        initialPane = nil
        rememberedPane = result.pane
        jump = SettingsJump(section: result.section)
        search = ""
        searching = false
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        let matches = results
        guard !matches.isEmpty else { return .ignored }
        let current = search.isEmpty ? (matches.firstIndex { $0.pane == selectedPane } ?? 0) : activeResult
        let next = min(matches.count - 1, max(0, current + delta))
        if search.isEmpty {
            selectPane(matches[next].pane)
        } else {
            activeResult = next
        }
        return .handled
    }

    private var settingsSidebar: some View {
        let matches = results
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)
                TextField("Search Settings", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if matches.indices.contains(activeResult) { choose(matches[activeResult]) }
                    }
                    .onChange(of: search) { _, _ in activeResult = 0 }
                    .onExitCommand { search = ""; searching = false }
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(searching ? palette.accent : palette.hairline, lineWidth: searching ? 2 : 1))
            .padding(12)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if matches.isEmpty {
                            Text("No matching settings")
                                .foregroundStyle(palette.secondaryInk)
                                .padding(10)
                        }
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            sidebarItem(match, selected: search.isEmpty ? selectedPane == match.pane : activeResult == index)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
                .onChange(of: activeResult) { _, new in proxy.scrollTo(new) }
            }
        }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
    }

    private func sidebarItem(_ result: SettingsSearchResult, selected: Bool) -> some View {
        let pane = result.pane
        let isMono = palette.preset == .studioMono && (palette.accentColor == .system || palette.accentColor == .graphite)
        return Button { choose(result) } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 23, height: 23)
                    .foregroundStyle(isMono ? palette.background : Color.white)
                    .background(pane.badgeColor(for: palette), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.section ?? pane.title)
                        .font(SKTokens.bodyFont(textSize, weight: selected ? .semibold : .regular))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if result.section != nil {
                        Text(pane.title)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? palette.selectionBackground : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selectedPane {
        case .general:
            GeneralSettingsPane()
        case .appearance:
            AppearanceSettingsPane()
        case .workspace:
            WorkspaceSettingsPane()
        case .sources:
            SourcesSettingsPane(initialSource: appState.sources.first)
        case .audio:
            AudioSettingsPane()
        case .integrations:
            IntegrationsSettingsPane()
        case .libraryAndBackups:
            LibraryAndBackupsSettingsPane()
        case .aboutAndCharter:
            AboutAndCharterSettingsPane()
        }
    }
}

// MARK: - Shared Settings Layout Primitives

private struct SettingsPaneScaffold<Content: View>: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let pane: SettingsPane
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.title)
                        .accessibilityAddTraits(.isHeader)
                        .font(.system(size: textSize.bodyFontSize + 6, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(pane.subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.bottom, 2)

                content()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.background)
        .id(pane)
    }
}

private struct SettingsSectionCard<Content: View>: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.settingsHighlightedSection) private var highlightedSection
    let title: String
    var footer: String? = nil
    @ViewBuilder let content: () -> Content

    private var isHighlighted: Bool {
        highlightedSection == title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .accessibilityAddTraits(.isHeader)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(isHighlighted ? palette.accentText : palette.secondaryInk)
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? palette.accentSoftFill : Color.clear)
                    .allowsHitTesting(false)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? palette.accent : palette.hairline,
                        lineWidth: isHighlighted ? 1.5 : SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
        .padding(.top, 2)
        .id(title)
    }
}

private struct SettingsCardDivider: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
            .padding(.leading, 14)
    }
}

private struct SettingsRow<Control: View>: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    var subtitle: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink.opacity(isEnabled ? 1.0 : 0.55))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk.opacity(isEnabled ? 1.0 : 0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Pane 1: General

private struct GeneralSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @State private var isReindexingSpotlight: Bool = false
    @State private var spotlightProgressText: String? = nil
    @State private var spotlightTask: Task<Void, Never>? = nil

    var body: some View {
        SettingsPaneScaffold(pane: .general) {
            SettingsSectionCard(title: "Playback") {
                SettingsRow(
                    label: "Remember position for tracks longer than",
                    subtitle: "Saves resume timestamps automatically for long mixes, sets, and classical works."
                ) {
                    Picker("Remember position", selection: Binding(
                        get: { appState.preferences.resumeThresholdMinutes },
                        set: { minutes in
                            appState.preferences.resumeThresholdMinutes = minutes
                            appState.savePreferences()
                        }
                    )) {
                        Text("Off").tag(0)
                        Text("5 min").tag(5)
                        Text("10 min").tag(10)
                        Text("15 min").tag(15)
                        Text("30 min").tag(30)
                        Text("60 min").tag(60)
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
            }

            SettingsSectionCard(
                title: "File Safety & Tag Writing",
                footer: appState.preferences.tagWritePolicy == .neverModifyFiles
                    ? "Edits stay in SonoKeep. Choose Safe Tag Writing to save changes to the original audio files."
                    : "SonoKeep saves a snapshot before writing tags. Managed folders can also move files during scans."
            ) {
                SettingsRow(label: "Tag Write Policy") {
                    Picker("Tag Write Policy", selection: Binding(
                        get: { appState.preferences.tagWritePolicy },
                        set: { policy in
                            appState.preferences.tagWritePolicy = policy
                            appState.preferences.hasAnsweredFirstTagEditPrompt = true
                            appState.savePreferences()
                        }
                    )) {
                        Text("Library Only").tag(TagWritePolicy.neverModifyFiles)
                        Text("Safe Tag Writing").tag(TagWritePolicy.canWriteTags)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                SettingsCardDivider()

                SettingsRow(label: "ID3 Write Version") {
                    Picker("ID3 Write Version", selection: Binding(
                        get: { appState.preferences.id3WriteVersion },
                        set: { version in
                            appState.preferences.id3WriteVersion = version
                            appState.savePreferences()
                        }
                    )) {
                        Text("Preserve Existing").tag(ID3WriteVersionPreference.preserveExisting)
                        Text("ID3v2.3").tag(ID3WriteVersionPreference.v23)
                        Text("ID3v2.4").tag(ID3WriteVersionPreference.v24)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                SettingsCardDivider()

                SettingsRow(label: "Write Ratings & Play Counts to Audio File Tags") {
                    Toggle("Write ratings and play counts to audio files", isOn: Binding(
                        get: { appState.preferences.writeRatingsAndPlayCountsToTags },
                        set: { val in
                            appState.preferences.writeRatingsAndPlayCountsToTags = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                SettingsCardDivider()

                SettingsRow(label: "Confirm before removing tracks from Library") {
                    Toggle("Confirm before removing tracks from the library", isOn: Binding(
                        get: { appState.preferences.confirmBeforeRemovingFromLibrary },
                        set: { val in
                            appState.preferences.confirmBeforeRemovingFromLibrary = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSectionCard(title: "macOS Integration") {
                SettingsRow(label: "Show Menu-Bar Mini Player") {
                    Toggle("Show menu bar mini player", isOn: Binding(
                        get: { appState.preferences.menuBarMiniPlayerEnabled },
                        set: { val in
                            appState.preferences.menuBarMiniPlayerEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsCardDivider()

                SettingsRow(
                    label: "Spotlight Index",
                    subtitle: spotlightProgressText ?? "Search tracks directly from macOS Spotlight."
                ) {
                    HStack(spacing: 10) {
                        if isReindexingSpotlight {
                            Button("Cancel") {
                                spotlightTask?.cancel()
                                spotlightTask = nil
                                isReindexingSpotlight = false
                                spotlightProgressText = nil
                            }
                            .controlSize(.small)
                        } else {
                            Button("Reindex Now") {
                                startSpotlightReindex()
                            }
                            .controlSize(.small)
                            .disabled(!appState.preferences.spotlightIndexingEnabled)
                        }

                        Toggle("Index music in Spotlight", isOn: Binding(
                            get: { appState.preferences.spotlightIndexingEnabled },
                            set: { val in
                                appState.preferences.spotlightIndexingEnabled = val
                                appState.savePreferences()
                                if !val {
                                    spotlightTask?.cancel()
                                    spotlightTask = nil
                                    isReindexingSpotlight = false
                                    spotlightProgressText = nil
                                    Task { try? await appState.spotlightIndexer.deleteAllIndexedTracks() }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
            }

            SettingsSectionCard(title: "Artwork & Library Health") {
                SettingsRow(
                    label: "Low-Res Artwork Threshold",
                    subtitle: "Albums below this pixel dimension are flagged in Library Health."
                ) {
                    Stepper(
                        value: Binding(
                            get: { appState.preferences.lowResArtworkThresholdPx },
                            set: { val in
                                appState.preferences.lowResArtworkThresholdPx = max(200, min(3000, val))
                                appState.savePreferences()
                            }
                        ),
                        in: 200...3000,
                        step: 100
                    ) {
                        Text("\(appState.preferences.lowResArtworkThresholdPx) × \(appState.preferences.lowResArtworkThresholdPx) px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .accessibilityLabel("Low-res artwork threshold")
                    .accessibilityValue("\(appState.preferences.lowResArtworkThresholdPx) pixels")
                }
            }

            SettingsSectionCard(title: "Setup & Demo Library") {
                SettingsRow(
                    label: "Onboarding & Sample Collection",
                    subtitle: "Reopen the guided setup assistant or load the offline sample library."
                ) {
                    HStack(spacing: 8) {
                        Button("Open Setup Assistant…") {
                            appState.openOrFrontBrowserWindow()
                            appState.activeSheet = .onboarding
                        }
                        .controlSize(.small)

                        Button {
                            Task { await appState.loadDemoLibrary() }
                        } label: {
                            if appState.isScanning {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text("Loading…")
                                }
                            } else {
                                Text("Load Sample Library")
                            }
                        }
                        .controlSize(.small)
                        .disabled(appState.isScanning)
                    }
                }
            }
        }
        .onDisappear {
            spotlightTask?.cancel()
            spotlightTask = nil
        }
    }

    private func startSpotlightReindex() {
        spotlightTask?.cancel()
        isReindexingSpotlight = true
        spotlightProgressText = "Preparing Spotlight index…"
        spotlightTask = Task { @MainActor in
            defer {
                isReindexingSpotlight = false
                spotlightProgressText = nil
                spotlightTask = nil
            }
            do {
                let tracksToIndex: [Track]
                if appState.allTracks.isEmpty && appState.isVirtualizedLibraryMode {
                    tracksToIndex = try await appState.database.fetchAllTracks(limit: nil, offset: 0)
                } else {
                    tracksToIndex = appState.allTracks
                }
                let total = tracksToIndex.count
                let chunkSize = 1_000
                var indexed = 0
                while indexed < total {
                    guard !Task.isCancelled else {
                        appState.showToast("Spotlight Reindex Cancelled", detail: "Indexed \(indexed) of \(total) tracks.")
                        return
                    }
                    let end = min(total, indexed + chunkSize)
                    let chunk = Array(tracksToIndex[indexed..<end])
                    try await appState.spotlightIndexer.indexTracks(chunk)
                    indexed = end
                    spotlightProgressText = "Indexing \(indexed) of \(total) tracks…"
                }
                appState.showToast("Spotlight Updated", detail: "Indexed \(total) \(total == 1 ? "track" : "tracks")")
            } catch {
                appState.showToast("Spotlight Error", detail: error.localizedDescription, isError: true)
            }
        }
    }
}

// MARK: - Pane 2: Appearance

private struct AppearanceSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isDefaultAppearance: Bool {
        let prefs = appState.preferences
        return prefs.themePreset == .studio && prefs.accentColor == .system
            && prefs.textSize == .standard && prefs.rowDensity == .standard
    }

    var body: some View {
        SettingsPaneScaffold(pane: .appearance) {
            SettingsSectionCard(title: "Theme") {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(SKThemePreset.allCases) { preset in
                        themeOption(preset)
                    }
                }
                .padding(14)
            }

            SettingsSectionCard(title: "Accent Color") {
                HStack(spacing: 8) {
                    ForEach(SKAccentColor.allCases) { accent in
                        accentOption(accent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }

            SettingsSectionCard(title: "Text & Spacing") {
                SettingsRow(label: "Text size") {
                    Picker("Text size", selection: Binding(
                        get: { appState.preferences.textSize },
                        set: { appState.setTextSize($0) }
                    )) {
                        ForEach(SKTextSize.allCases) { size in
                            Text(size.displayName).tag(size)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 338)
                }
                SettingsCardDivider()
                SettingsRow(label: "Row spacing") {
                    Picker("Row spacing", selection: Binding(
                        get: { appState.preferences.rowDensity },
                        set: { appState.setRowDensity($0) }
                    )) {
                        ForEach(SKRowDensity.allCases) { density in
                            Text(density.displayName).tag(density)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 338)
                }
                SettingsCardDivider()
                livePreview
            }
            HStack {
                Spacer()
                Button("Reset Appearance") { appState.resetAppearanceToDefault() }
                    .disabled(isDefaultAppearance)
                    .help("Restore Studio, the system accent, standard text, and standard row spacing")
            }
        }
    }

    private func themeOption(_ preset: SKThemePreset) -> some View {
        let selected = palette.preset == preset
        let sample = SKTokens.palette(for: preset, accent: palette.accentColor,
                                      increaseContrast: contrast == .increased)
        let mode = sample.preferredColorScheme.map { $0 == .dark ? "Dark" : "Light" } ?? "Automatic"
        return Button { appState.setThemePreset(preset) } label: {
            VStack(spacing: 4) {
                ThemeMiniature(palette: sample)
                    .frame(height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(selected ? palette.accent : palette.ink.opacity(0.22),
                                      lineWidth: selected ? 2.5 : 1))
                    .padding(.bottom, 3)
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.accent)
                    }
                    Text(preset.displayName)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(palette.ink)
                }
                Text(mode).font(.caption).foregroundStyle(palette.secondaryInk)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode == "Automatic" ? "Follows the macOS appearance" : "Always uses a \(mode.lowercased()) background")
        .accessibilityLabel("\(preset.displayName), \(mode)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func accentOption(_ accent: SKAccentColor) -> some View {
        let selected = palette.accentColor == accent
        let dark = (palette.preferredColorScheme ?? colorScheme) == .dark
        let sample = accent == .system && palette.preset == .studioMono
            ? palette.ink : SKTokens.swatchColor(for: accent, isDark: dark)
        return Button { appState.setAccentColor(accent) } label: {
            VStack(spacing: 5) {
                Circle()
                    .fill(sample)
                    .frame(width: 24, height: 24)
                    .padding(4)
                    .overlay(Circle().strokeBorder(selected ? palette.accent : Color.clear, lineWidth: 2))
                HStack(spacing: 3) {
                    if selected {
                        Image(systemName: "checkmark").font(.caption.bold())
                            .foregroundStyle(palette.accent)
                    }
                    Text(accent.displayName).font(.callout.weight(selected ? .medium : .regular))
                }
                .foregroundStyle(palette.ink)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accent.displayName) accent")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var livePreview: some View {
        let size = appState.preferences.textSize
        let height = appState.preferences.rowDensity.tableRowHeight(for: size)
        return VStack(spacing: 1) {
            ForEach(0..<2, id: \.self) { index in
                HStack(spacing: 10) {
                    Image(systemName: index == 0 ? "speaker.wave.2.fill" : "music.note")
                        .font(.caption)
                        .frame(width: 18)
                        .foregroundStyle(index == 0 ? palette.accent : palette.secondaryInk)
                    Text(index == 0 ? "Morning Light" : "Glass Water")
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Quiet Harbor")
                        .foregroundStyle(palette.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(index == 0 ? "3:41" : "4:12").monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                .font(SKTokens.bodyFont(size))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: height)
                .background(index == 0 ? palette.selectionBackground : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track preview")
        .accessibilityValue("\(size.displayName) text, \(appState.preferences.rowDensity.displayName) spacing")
    }
}

/// Draw a small library using the same semantic colors as the actual window.
private struct ThemeMiniature: View {
    let palette: SKTokens.Palette

    var body: some View {
        Canvas { context, size in
            func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(height / 2, 2)), with: .color(color))
            }
            let sidebar = size.width * 0.30
            bar(0, 0, size.width, size.height, palette.background)
            bar(sidebar, 14, size.width - sidebar, size.height - 25, palette.surface)
            for dot in 0..<3 { bar(7 + CGFloat(dot * 6), 5, 4, 4, palette.ink.opacity(0.38)) }
            bar(size.width * 0.68, 5, size.width * 0.25, 5, palette.ink.opacity(0.12))
            for line in 0..<4 {
                let y = 17 + CGFloat(line * 10)
                bar(5, y + 2, sidebar * 0.62, 3, line == 0 ? palette.accent : palette.secondaryInk.opacity(0.44))
                if line == 1 { bar(sidebar + 2, y - 1, size.width - sidebar - 5, 9, palette.selectionBackground) }
                bar(sidebar + 6, y + 1, 5, 5, line == 1 ? palette.accent : palette.ink.opacity(0.2))
                bar(sidebar + 15, y + 2, size.width * (line % 2 == 0 ? 0.26 : 0.34), 3, palette.ink.opacity(0.65))
                bar(size.width * 0.83, y + 2, size.width * 0.10, 3, palette.secondaryInk.opacity(0.56))
            }
            bar(6, 63, size.width - 12, 2, palette.hairline)
            bar(6, 63, size.width * 0.4, 2, palette.accent)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Pane 3: Workspace (Sidebar, Right Side Panel, Table Columns, Named Layouts)

private struct WorkspaceSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    @State private var showSidebarSheet: Bool = false
    @State private var showColumnsSheet: Bool = false
    @State private var showManageLayoutsSheet: Bool = false
    @State private var showSaveLayoutPrompt: Bool = false
    @State private var saveLayoutNameDraft: String = ""
    @State private var renamingLayout: WorkspaceLayout? = nil
    @State private var renameLayoutDraft: String = ""
    @State private var layoutPendingDelete: WorkspaceLayout? = nil

    private var sidebarConfig: SidebarCustomization {
        appState.preferences.sidebarConfig
    }

    private var builtInLayouts: [WorkspaceLayout] {
        appState.savedLayouts.filter(\.isBuiltIn)
    }

    private var savedUserLayouts: [WorkspaceLayout] {
        appState.savedLayouts.filter { !$0.isBuiltIn }
    }

    private var visibleColumnCount: Int {
        appState.activeLayout.columns.filter(\.isVisible).count
    }

    private var isActiveLayoutColumnsDefault: Bool {
        let defaultColumns = WorkspaceLayout.canonicalBuiltIn(for: appState.activeLayout.builtInKind ?? .songs).columns
        return appState.activeLayout.columns == defaultColumns
    }

    var body: some View {
        SettingsPaneScaffold(pane: .workspace) {
            // 1. Sidebar Sections
            SettingsSectionCard(title: "Sidebar Sections") {
                let orderedSections = sidebarConfig.orderedSections()
                ForEach(Array(orderedSections.enumerated()), id: \.element.id) { index, section in
                    HStack(spacing: 10) {
                        Toggle(section.displayName, isOn: Binding(
                            get: { sidebarConfig.isSectionVisible(section) },
                            set: { _ = appState.setSidebarSectionVisible(section, visible: $0) }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(!sidebarConfig.canHideSection(section))

                        Spacer(minLength: 8)

                        Text(sectionItemSummary(for: section))
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)

                    if index < orderedSections.count - 1 {
                        SettingsCardDivider()
                    }
                }

                SettingsCardDivider()

                HStack(spacing: 10) {
                    Button("Customize Sidebar…") {
                        showSidebarSheet = true
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Reset Sidebar to Default") {
                        appState.resetSidebarToDefault()
                    }
                    .controlSize(.small)
                    .disabled(sidebarConfig.isDefault)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            // 2. Right Side Panel Default
            SettingsSectionCard(
                title: "Right Side Panel",
                footer: "Saved per active layout (currently \(appState.activeLayout.name))."
            ) {
                SettingsRow(label: "Default Panel") {
                    Picker("Default Panel", selection: Binding(
                        get: { appState.rightPanel },
                        set: { appState.setRightPanel($0) }
                    )) {
                        ForEach(RightPanelMode.allCases) { mode in
                            Text(mode.shortDisplayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 310)
                }
            }

            // 3. Table Columns
            SettingsSectionCard(title: "Table Columns") {
                SettingsRow(
                    label: "Active Layout: \(appState.activeLayout.name)",
                    subtitle: "\(visibleColumnCount) of \(appState.activeLayout.columns.count) columns visible."
                ) {
                    HStack(spacing: 8) {
                        Button("Configure Columns…") {
                            showColumnsSheet = true
                        }
                        .controlSize(.small)

                        Button("Reset to Default") {
                            appState.resetActiveLayoutColumnsToDefault()
                        }
                        .controlSize(.small)
                        .disabled(isActiveLayoutColumnsDefault)
                    }
                }
            }

            // 4. Named Layouts
            SettingsSectionCard(title: "Named Layouts") {
                ForEach(Array(builtInLayouts.enumerated()), id: \.element.id) { index, layout in
                    let isActive = (appState.effectiveActiveLayoutID == layout.id)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(layout.name)
                                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                                    .foregroundStyle(isActive ? palette.accentText : palette.ink)
                                if let kind = layout.builtInKind {
                                    Text("⌃⌘\(kind.shortcutDigit)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(palette.secondaryInk)
                                }
                                if layout.isModifiedFromDefault {
                                    Text("Modified")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(palette.secondaryInk)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                }
                                if isActive {
                                    Text("Active")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(palette.accentText)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                }
                            }
                            Text(layout.summaryDescription)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer(minLength: 8)

                        Button("Apply") {
                            appState.applyLayout(layout)
                        }
                        .controlSize(.small)
                        .disabled(isActive)

                        Button("Reset") {
                            Task { await appState.resetBuiltInLayout(id: layout.id) }
                        }
                        .controlSize(.small)
                        .disabled(!layout.isModifiedFromDefault)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)

                    if index < builtInLayouts.count - 1 || !savedUserLayouts.isEmpty {
                        SettingsCardDivider()
                    }
                }

                if !savedUserLayouts.isEmpty {
                    ForEach(Array(savedUserLayouts.enumerated()), id: \.element.id) { index, layout in
                        let isActive = (appState.effectiveActiveLayoutID == layout.id)
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(layout.name)
                                        .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                                        .foregroundStyle(isActive ? palette.accentText : palette.ink)
                                    if isActive {
                                        Text("Active")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(palette.accentText)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                    }
                                }
                                Text(layout.summaryDescription)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                            }

                            Spacer(minLength: 8)

                            Button("Apply") {
                                appState.applyLayout(layout)
                            }
                            .controlSize(.small)
                            .disabled(isActive)

                            Button("Duplicate") {
                                Task { _ = await appState.duplicateLayout(id: layout.id) }
                            }
                            .controlSize(.small)

                            Button("Rename…") {
                                renameLayoutDraft = layout.name
                                renamingLayout = layout
                            }
                            .controlSize(.small)

                            Button(role: .destructive) {
                                layoutPendingDelete = layout
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .help("Delete Layout")
                            .accessibilityLabel("Delete layout \(layout.name)")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)

                        if index < savedUserLayouts.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }

                SettingsCardDivider()

                HStack(spacing: 10) {
                    Button("Save Current Layout…") {
                        saveLayoutNameDraft = ""
                        showSaveLayoutPrompt = true
                    }
                    .controlSize(.small)

                    Button("Manage Layouts…") {
                        showManageLayoutsSheet = true
                    }
                    .controlSize(.small)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .sheet(isPresented: $showSidebarSheet) {
            SidebarCustomizationSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showColumnsSheet) {
            ColumnConfigSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showManageLayoutsSheet) {
            ManageLayoutsSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showSaveLayoutPrompt) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Save Current Layout")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                TextField("Layout name", text: $saveLayoutNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let name = saveLayoutNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        showSaveLayoutPrompt = false
                        Task { _ = await appState.saveCurrentAsLayout(name: name) }
                    }
                HStack {
                    Spacer()
                    Button("Cancel") { showSaveLayoutPrompt = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Save") {
                        let name = saveLayoutNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        showSaveLayoutPrompt = false
                        if !name.isEmpty {
                            Task { _ = await appState.saveCurrentAsLayout(name: name) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saveLayoutNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 320)
            .background(palette.background)
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $renamingLayout) { layout in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename Layout")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                TextField("Layout name", text: $renameLayoutDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let name = renameLayoutDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        renamingLayout = nil
                        Task { await appState.renameLayout(id: layout.id, to: name) }
                    }
                HStack {
                    Spacer()
                    Button("Cancel") { renamingLayout = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Rename") {
                        let name = renameLayoutDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        renamingLayout = nil
                        if !name.isEmpty {
                            Task { await appState.renameLayout(id: layout.id, to: name) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(renameLayoutDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 320)
            .background(palette.background)
            .skThemedPresentation(appState: appState)
        }
        .confirmationDialog(
            "Delete Layout \"\(layoutPendingDelete?.name ?? "")\"?",
            isPresented: Binding(
                get: { layoutPendingDelete != nil },
                set: { if !$0 { layoutPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let layout = layoutPendingDelete {
                Button("Delete Layout", role: .destructive) {
                    layoutPendingDelete = nil
                    Task { _ = await appState.deleteLayout(id: layout.id) }
                }
            }
            Button("Cancel", role: .cancel) {
                layoutPendingDelete = nil
            }
        } message: {
            Text("If this layout is active, SonoKeep will switch back to Songs.")
        }
    }

    private func sectionItemSummary(for section: SidebarSectionID) -> String {
        let items = sidebarConfig.visibleItems(in: section)
        if section.defaultItems.isEmpty {
            return "Dynamic user items"
        }
        if items.isEmpty {
            return "All items hidden"
        }
        return items.prefix(3).map(\.displayName).joined(separator: ", ") + (items.count > 3 ? "…" : "")
    }
}

// MARK: - Pane 4: Sources

private struct SourcesSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var selectedSourceID: UUID?
    @State private var draftSource: LibrarySource?
    private struct SourceCountsKey: Equatable {
        let ids: [UUID]
        let total: Int
        let scanning: Bool
    }
    @State private var trackCountBySourceID: [UUID: Int]?
    @State private var includePatternsText: String
    @State private var excludePatternsText: String
    @State private var restrictFormats: Bool
    @State private var selectedFormats: Set<AudioFormat>
    @State private var minBitrateEnabled: Bool
    @State private var minBitrateKbps: Int
    @State private var sourcePendingRemoval: LibrarySource? = nil
    @State private var confirmManagedMode: Bool = false
    @State private var hasPendingDraftChanges: Bool = false
    @State private var sourceSaveTask: Task<Void, Never>? = nil

    private static let allSelectableFormats: [AudioFormat] = AudioFormat.allCases.filter { $0 != .unknown }
    private var selectableFormats: [AudioFormat] { Self.allSelectableFormats }

    init(initialSource: LibrarySource? = nil) {
        _selectedSourceID = State(initialValue: initialSource?.id)
        _draftSource = State(initialValue: initialSource)
        _includePatternsText = State(initialValue: initialSource?.filter.includePatterns.joined(separator: ", ") ?? "")
        _excludePatternsText = State(initialValue: initialSource?.filter.excludePatterns.joined(separator: ", ") ?? "")
        if let allowed = initialSource?.filter.allowedFormats, !allowed.isEmpty {
            _restrictFormats = State(initialValue: true)
            _selectedFormats = State(initialValue: allowed)
        } else {
            _restrictFormats = State(initialValue: false)
            _selectedFormats = State(initialValue: Set(Self.allSelectableFormats))
        }
        if let minBR = initialSource?.filter.minBitrateKbps {
            _minBitrateEnabled = State(initialValue: true)
            _minBitrateKbps = State(initialValue: minBR)
        } else {
            _minBitrateEnabled = State(initialValue: false)
            _minBitrateKbps = State(initialValue: 192)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SettingsPane.sources.title)
                        .accessibilityAddTraits(.isHeader)
                        .font(.system(size: textSize.bodyFontSize + 6, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(SettingsPane.sources.subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button {
                    chooseAndAddFolder()
                } label: {
                    Label("Add Folder…", systemImage: "plus")
                }
                .controlSize(.small)
                .accessibilityLabel("Add music folder")
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))

            if appState.sources.isEmpty {
                ContentUnavailableView {
                    Label("No music folders", systemImage: "folder")
                } description: {
                    Text("Add a folder from this Mac, an external drive, or a network share. SonoKeep keeps your files in place by default.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Picker("Music folder", selection: $selectedSourceID) {
                    ForEach(appState.sources) { source in
                        let suffix = source.isOnline ? "" : " (offline)"
                        Text(source.name + suffix).tag(Optional(source.id))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                if let draft = draftSource {
                    sourceEditorDetail(draft)
                        .id(draft.id)
                }
            }
        }
        .background(palette.background)
        .onAppear {
            if selectedSourceID == nil { selectedSourceID = appState.sources.first?.id }
            if draftSource == nil || draftSource?.id != selectedSourceID {
                loadDraftForSelection()
            }
        }
        .task(id: SourceCountsKey(ids: appState.sources.map(\.id), total: appState.libraryStats.totalTracks,
                                  scanning: appState.isScanning)) {
            guard !appState.isScanning else { return }
            let counts = try? await appState.database.fetchTrackCountsBySource()
            guard !Task.isCancelled else { return }
            trackCountBySourceID = counts
        }
        .onChange(of: selectedSourceID) { _, _ in
            flushPendingSourceDraft()
            loadDraftForSelection()
        }
        .onChange(of: appState.sources) { _, newSources in
            if let sel = selectedSourceID, !newSources.contains(where: { $0.id == sel }) {
                selectedSourceID = newSources.first?.id
                loadDraftForSelection()
            } else if selectedSourceID == nil {
                selectedSourceID = newSources.first?.id
                loadDraftForSelection()
            } else if !hasPendingDraftChanges || draftSource?.id != selectedSourceID {
                loadDraftForSelection()
            }
        }
        .onDisappear {
            flushPendingSourceDraft()
        }
        .confirmationDialog(
            "Organize Files by Pattern?",
            isPresented: $confirmManagedMode,
            titleVisibility: .visible
        ) {
            Button("Enable Organize by Pattern", role: .destructive) {
                confirmManagedMode = false
                if draftSource?.managedPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    draftSource?.managedPattern = "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%"
                }
                draftSource?.managementMode = .managed
                scheduleSourceSave(immediate: true)
            }
            Button("Keep Files in Place", role: .cancel) {
                confirmManagedMode = false
            }
        } message: {
            let preview = sampleManagedPath(for: draftSource?.managedPattern ?? "")
            Text("When Safe Tag Writing is active, scanning can move audio files in this folder into subfolders matching your pattern (for example: \(preview)). You can switch back at any time.")
        }
        .confirmationDialog(
            "Remove Source \"\(sourcePendingRemoval?.name ?? "")\"?",
            isPresented: Binding(
                get: { sourcePendingRemoval != nil },
                set: { if !$0 { sourcePendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let source = sourcePendingRemoval {
                Button("Remove Source & Keep Indexed Tracks") {
                    Task { await appState.removeSource(source, deleteTracks: false) }
                    sourcePendingRemoval = nil
                }
                Button("Remove Source & Remove Tracks from Library", role: .destructive) {
                    Task { await appState.removeSource(source, deleteTracks: true) }
                    sourcePendingRemoval = nil
                }
            }
            Button("Cancel", role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: {
            Text("Audio files on disk are never deleted.")
        }
    }

    private func sampleManagedPath(for rawPattern: String) -> String {
        let trimmed = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%" : trimmed
        let replaced = effective
            .replacingOccurrences(of: "%albumartist%", with: "Miles Davis")
            .replacingOccurrences(of: "%artist%", with: "Miles Davis")
            .replacingOccurrences(of: "%year%", with: "1959")
            .replacingOccurrences(of: "%album%", with: "Kind of Blue")
            .replacingOccurrences(of: "%disc%", with: "1")
            .replacingOccurrences(of: "%track:02d%", with: "01")
            .replacingOccurrences(of: "%track%", with: "1")
            .replacingOccurrences(of: "%title%", with: "So What")
        return "\(replaced).flac"
    }

    private func sourceEditorDetail(_ source: LibrarySource) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSectionCard(title: "Source") {
                    SettingsRow(label: "Status") {
                        HStack(spacing: 6) {
                            if let counts = trackCountBySourceID {
                                let count = counts[source.id, default: 0]
                                Text(count == 1 ? "1 track" : "\(count) tracks")
                                    .font(SKTokens.bodyFont(textSize))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            Circle()
                                .fill(source.isOnline ? palette.ink : SKTokens.cautionColor)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(source.isOnline ? "Online" : "Offline")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(source.isOnline ? palette.secondaryInk : palette.cautionTextColor)
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Location") {
                        Text(source.rootPath)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(source.rootPath)
                    }

                    if let lastScan = source.lastScanDate {
                        SettingsCardDivider()
                        SettingsRow(label: "Last Scan") {
                            Text(lastScan.formatted(date: .abbreviated, time: .shortened))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }

                    SettingsCardDivider()

                    HStack(spacing: 8) {
                        Button("Scan Now") {
                            guard let draft = snapshotCurrentDraft() else { return }
                            sourceSaveTask?.cancel()
                            sourceSaveTask = nil
                            let needsSave = hasPendingDraftChanges
                            hasPendingDraftChanges = false
                            Task { @MainActor in
                                if needsSave {
                                    await persistSource(draft)
                                }
                                await appState.scanSource(draft)
                            }
                        }
                        .controlSize(.small)
                        .disabled(appState.isScanning || !source.isOnline)
                        .help(source.isOnline ? "Scan this folder now" : "Reconnect this folder before scanning")

                        Button("Reconnect Folder…") {
                            chooseAndReconnectFolder(for: source)
                        }
                        .controlSize(.small)

                        Spacer()

                        Button("Remove Source…", role: .destructive) {
                            sourcePendingRemoval = source
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                SettingsSectionCard(title: "Organization & Watching") {
                    SettingsRow(label: "Organization mode",
                                subtitle: draftSource?.managementMode == .managed
                                    ? (appState.preferences.tagWritePolicy == .neverModifyFiles
                                       ? "Moving files is paused while Library Only is enabled."
                                       : "Scanning can move files into folders that match your pattern.")
                                    : "Keep your music files in their current folders.") {
                        Picker("Organization Mode", selection: Binding(
                            get: { draftSource?.managementMode ?? .nonDestructive },
                            set: { nextMode in
                                if nextMode == .managed && draftSource?.managementMode != .managed {
                                    confirmManagedMode = true
                                } else {
                                    draftSource?.managementMode = nextMode
                                    scheduleSourceSave(immediate: true)
                                }
                            }
                        )) {
                            Text("Keep files in place").tag(SourceManagementMode.nonDestructive)
                            Text("Organize by pattern").tag(SourceManagementMode.managed)
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    if draftSource?.managementMode == .managed {
                        let rawPattern = draftSource?.managedPattern ?? ""
                        let isPatternEmpty = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        SettingsCardDivider()
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Folder Pattern")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.secondaryInk)
                            TextField(
                                "Folder Pattern",
                                text: Binding(
                                    get: { draftSource?.managedPattern ?? "" },
                                    set: {
                                        draftSource?.managedPattern = $0
                                        if !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            scheduleSourceSave(immediate: false)
                                        }
                                    }
                                ),
                                prompt: Text("%albumartist%/%year% - %album%/%disc%-%track:02d% %title%")
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(SKTokens.monoCaption(textSize))
                            .onSubmit {
                                if !isPatternEmpty {
                                    scheduleSourceSave(immediate: true)
                                }
                            }

                            if isPatternEmpty {
                                Text("Enter a folder pattern before files can be organized.")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.criticalTextColor)
                            } else {
                                Text("Preview: \(sampleManagedPath(for: rawPattern))")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Watch Folder Automatically") {
                        Toggle("Watch folder automatically", isOn: Binding(
                            get: { draftSource?.watchEnabled ?? true },
                            set: {
                                draftSource?.watchEnabled = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Inbox / Staging Folder") {
                        Toggle("Use as an inbox folder", isOn: Binding(
                            get: { draftSource?.isInbox ?? false },
                            set: {
                                draftSource?.isInbox = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                SettingsSectionCard(title: "Scan Filters") {
                    SettingsRow(label: "File Patterns") {
                        TextField("File Patterns", text: editing($includePatternsText, immediate: false), prompt: Text("Blank = all audio files"))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .frame(width: 220)
                            .onSubmit { scheduleSourceSave(immediate: true) }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Exclude Globs") {
                        TextField("Exclude Globs", text: editing($excludePatternsText, immediate: false), prompt: Text("e.g. */.Trashes/*, */._*"))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .frame(width: 220)
                            .onSubmit { scheduleSourceSave(immediate: true) }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Ignore Hidden Files") {
                        Toggle("Ignore hidden files", isOn: Binding(
                            get: { draftSource?.filter.ignoreHiddenFiles ?? true },
                            set: {
                                draftSource?.filter.ignoreHiddenFiles = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Follow Symbolic Links") {
                        Toggle("Follow symbolic links", isOn: Binding(
                            get: { draftSource?.filter.followSymlinks ?? false },
                            set: {
                                draftSource?.filter.followSymlinks = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Minimum Bitrate Filter") {
                        Toggle("Filter by minimum bitrate", isOn: editing($minBitrateEnabled))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    if minBitrateEnabled {
                        SettingsCardDivider()
                        SettingsRow(label: "Minimum Bitrate") {
                            Stepper(value: editing($minBitrateKbps), in: 64...1411, step: 32) {
                                Text("\(minBitrateKbps) kbps")
                                    .font(SKTokens.monoCaption(textSize))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .accessibilityLabel("Minimum bitrate")
                            .accessibilityValue("\(minBitrateKbps) kilobits per second")
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Restrict Audio Formats") {
                        Toggle("Restrict audio formats", isOn: editing($restrictFormats))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    if restrictFormats {
                        SettingsCardDivider()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(selectableFormats, id: \.self) { fmt in
                                let isLastSelectedFormat = (selectedFormats.count == 1 && selectedFormats.contains(fmt))
                                Toggle(fmt.displayName, isOn: Binding(
                                    get: { selectedFormats.contains(fmt) },
                                    set: { included in
                                        if included { selectedFormats.insert(fmt) } else { selectedFormats.remove(fmt) }
                                        scheduleSourceSave(immediate: true)
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .controlSize(.small)
                                .disabled(isLastSelectedFormat)
                                .help(isLastSelectedFormat ? "Keep at least one format, or turn off Restrict Audio Formats to allow all." : "")
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
    }

    // Schedule writes only from user input. Hydrating a different folder is not an edit.
    private func editing<T>(_ value: Binding<T>, immediate: Bool = true) -> Binding<T> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            value.wrappedValue = newValue
            scheduleSourceSave(immediate: immediate)
        })
    }

    private func loadDraftForSelection() {
        hasPendingDraftChanges = false
        guard let sel = selectedSourceID,
              let src = appState.sources.first(where: { $0.id == sel }) else {
            draftSource = nil
            return
        }
        draftSource = src
        includePatternsText = src.filter.includePatterns.joined(separator: ", ")
        excludePatternsText = src.filter.excludePatterns.joined(separator: ", ")
        if let allowed = src.filter.allowedFormats, !allowed.isEmpty {
            restrictFormats = true
            selectedFormats = allowed
        } else {
            restrictFormats = false
            selectedFormats = Set(selectableFormats)
        }
        if let minBR = src.filter.minBitrateKbps {
            minBitrateEnabled = true
            minBitrateKbps = minBR
        } else {
            minBitrateEnabled = false
            minBitrateKbps = 192
        }
    }

    private func snapshotCurrentDraft() -> LibrarySource? {
        guard var updated = draftSource else { return nil }
        updated.filter.includePatterns = includePatternsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        updated.filter.excludePatterns = excludePatternsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        updated.filter.allowedFormats = restrictFormats && !selectedFormats.isEmpty ? selectedFormats : nil
        updated.filter.minBitrateKbps = minBitrateEnabled ? minBitrateKbps : nil
        return updated
    }

    private func scheduleSourceSave(immediate: Bool) {
        sourceSaveTask?.cancel()
        guard let snapshot = snapshotCurrentDraft() else { return }
        hasPendingDraftChanges = true
        sourceSaveTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await persistSource(snapshot)
            guard !Task.isCancelled else { return }
            hasPendingDraftChanges = false
        }
    }

    private func flushPendingSourceDraft() {
        sourceSaveTask?.cancel()
        sourceSaveTask = nil
        guard hasPendingDraftChanges, let snapshot = snapshotCurrentDraft() else { return }
        hasPendingDraftChanges = false
        Task { await persistSource(snapshot) }
    }

    private func persistSource(_ updated: LibrarySource) async {
        do {
            guard let saved = try await appState.database.saveSourceSettings(updated),
                  !Task.isCancelled,
                  let index = appState.sources.firstIndex(where: { $0.id == saved.id }) else { return }
            appState.sources[index] = saved
            appState.recomputeDisplayedTracks()
            if saved.watchEnabled && saved.isOnline {
                do { try appState.folderWatcher.startWatching(source: saved) }
                catch { appState.showToast("Couldn’t watch this folder", detail: error.localizedDescription, isError: true) }
            } else {
                appState.folderWatcher.stopWatching(sourceID: saved.id)
            }
        } catch {
            appState.showToast("Source Save Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func chooseAndReconnectFolder(for source: LibrarySource) {
        let panel = NSOpenPanel()
        panel.title = "Reconnect \"\(source.name)\""
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Reconnect"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await appState.reconnectSource(source, to: url)
        }
    }

    private func chooseAndAddFolder() {
        let panel = NSOpenPanel()
        panel.title = "Add Music Library Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Source"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await appState.addSource(url: url)
            if let added = appState.sources.first(where: {
                URL(fileURLWithPath: $0.rootPath).standardizedFileURL.path == url.standardizedFileURL.path
            }) { selectedSourceID = added.id }
        }
    }
}

// MARK: - Pane 5: Audio

private struct AudioSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var sliderSaveTask: Task<Void, Never>? = nil
    @State private var hasPendingSliderSave: Bool = false
    #if !MAC_APP_STORE
    @State private var customFFmpegPath: String? = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL?.path
    @State private var ffmpegSelectionError: String? = nil
    #endif

    private func scheduleSliderSave() {
        hasPendingSliderSave = true
        sliderSaveTask?.cancel()
        sliderSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            flushSliderSave()
        }
    }

    private func flushSliderSave() {
        sliderSaveTask?.cancel()
        sliderSaveTask = nil
        if hasPendingSliderSave {
            hasPendingSliderSave = false
            appState.savePreferences()
        }
    }

    var body: some View {
        let isReplayGainOff = (appState.preferences.replayGain.mode == .off)
        return SettingsPaneScaffold(pane: .audio) {
            SettingsSectionCard(title: "Output Devices & Hardware") {
                AudioDevicePickerView(embedded: true)
                    .environmentObject(appState)
                    .tint(palette.buttonTint)
                    .padding(14)
            }

            SettingsSectionCard(title: "Playback Transitions") {
                SettingsRow(label: "Crossfade") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.crossfadeSeconds },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.crossfadeSeconds = snapped
                                    appState.playbackEngine.crossfadeSeconds = snapped
                                    scheduleSliderSave()
                                }
                            ),
                            in: 0.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { flushSliderSave() }
                            }
                        )
                        .tint(palette.accent)
                        .accessibilityLabel("Crossfade")
                        .accessibilityValue(
                            appState.preferences.crossfadeSeconds <= 0.05
                                ? "Off"
                                : String(format: "%.1f seconds", appState.preferences.crossfadeSeconds)
                        )
                        .frame(width: 190)

                        Text(appState.preferences.crossfadeSeconds <= 0.05 ? "Off" : String(format: "%.1f s", appState.preferences.crossfadeSeconds))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 46, alignment: .trailing)
                    }
                }

                SettingsCardDivider()

                SettingsRow(label: "Pause fade") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.pauseFadeMilliseconds },
                                set: { val in
                                    let snapped = (val / 5.0).rounded() * 5.0
                                    appState.preferences.pauseFadeMilliseconds = snapped
                                    appState.playbackEngine.pauseFadeMilliseconds = snapped
                                    scheduleSliderSave()
                                }
                            ),
                            in: 0.0...250.0,
                            step: 5.0,
                            onEditingChanged: { editing in
                                if !editing { flushSliderSave() }
                            }
                        )
                        .tint(palette.accent)
                        .accessibilityLabel("Pause fade")
                        .accessibilityValue(String(format: "%.0f milliseconds", appState.preferences.pauseFadeMilliseconds))
                        .frame(width: 190)

                        Text(String(format: "%.0f ms", appState.preferences.pauseFadeMilliseconds))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 46, alignment: .trailing)
                    }
                }
            }

            SettingsSectionCard(title: "ReplayGain & DSP") {
                SettingsRow(label: "ReplayGain Mode") {
                    Picker("Mode", selection: Binding(
                        get: { appState.preferences.replayGain.mode },
                        set: { mode in
                            appState.preferences.replayGain.mode = mode
                            appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                            appState.savePreferences()
                        }
                    )) {
                        Text("Off").tag(ReplayGainMode.off)
                        Text("Track").tag(ReplayGainMode.track)
                        Text("Album").tag(ReplayGainMode.album)
                        Text("Auto").tag(ReplayGainMode.auto)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                SettingsCardDivider()

                SettingsRow(label: "ReplayGain preamp") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.replayGain.preampDb },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.replayGain.preampDb = snapped
                                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                                    scheduleSliderSave()
                                }
                            ),
                            in: -12.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { flushSliderSave() }
                            }
                        )
                        .tint(palette.accent)
                        .accessibilityLabel("ReplayGain preamp")
                        .accessibilityValue(String(format: "%+.1f decibels", appState.preferences.replayGain.preampDb))
                        .frame(width: 190)

                        Text(String(format: "%+.1f dB", appState.preferences.replayGain.preampDb))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 54, alignment: .trailing)
                    }
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: "Preamp without ReplayGain") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.replayGain.nonReplayGainPreampDb },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.replayGain.nonReplayGainPreampDb = snapped
                                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                                    scheduleSliderSave()
                                }
                            ),
                            in: -12.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { flushSliderSave() }
                            }
                        )
                        .tint(palette.accent)
                        .accessibilityLabel("Preamp without ReplayGain")
                        .accessibilityValue(String(format: "%+.1f decibels", appState.preferences.replayGain.nonReplayGainPreampDb))
                        .frame(width: 190)

                        Text(String(format: "%+.1f dB", appState.preferences.replayGain.nonReplayGainPreampDb))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 54, alignment: .trailing)
                    }
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: "Prevent Clipping (Peak Limiter)") {
                    Toggle("Prevent clipping", isOn: Binding(
                        get: { appState.preferences.replayGain.preventClipping },
                        set: { prevent in
                            appState.preferences.replayGain.preventClipping = prevent
                            appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: "Equalizer & DSP") {
                    Button("Open EQ & DSP Console…") {
                        appState.destination = .eqAndDSP
                        appState.openOrFrontBrowserWindow()
                    }
                    .controlSize(.small)
                }
            }

            #if !MAC_APP_STORE
            SettingsSectionCard(
                title: "Optional External FFmpeg",
                footer: "Optional. All 12 built-in formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE) decode natively in-process without FFmpeg. Choose a user-installed ffmpeg binary (such as /opt/homebrew/bin/ffmpeg) only if you need legacy formats like WMA or external format conversions."
            ) {
                SettingsRow(label: "Binary") {
                    HStack(spacing: 8) {
                        if let path = customFFmpegPath {
                            Text(path)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if let detected = ExternalToolLocator.ffmpegURL {
                            Text("System (\(detected.path))")
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Not Configured")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Button("Choose FFmpeg…") {
                            chooseExternalFFmpegBinary()
                        }
                        .controlSize(.small)

                        if customFFmpegPath != nil {
                            Button("Clear") {
                                ExternalFFmpegBookmarkStore.shared.clearCustomFFmpeg()
                                customFFmpegPath = nil
                                ffmpegSelectionError = nil
                                appState.showToast("FFmpeg Cleared", detail: "Cleared custom FFmpeg bookmark.")
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if let ffmpegSelectionError {
                    SettingsCardDivider()
                    Text(ffmpegSelectionError)
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
            }
            #endif
        }
        #if !MAC_APP_STORE
        .onAppear {
            customFFmpegPath = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL?.path
        }
        #endif
        .onDisappear {
            flushSliderSave()
        }
    }

    #if !MAC_APP_STORE
    private func chooseExternalFFmpegBinary() {
        let panel = NSOpenPanel()
        panel.title = "Select External FFmpeg Binary"
        panel.prompt = "Select"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        let homebrewBin = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        if FileManager.default.fileExists(atPath: homebrewBin.path) {
            panel.directoryURL = homebrewBin
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let resolved = try ExternalFFmpegBookmarkStore.shared.setCustomFFmpeg(url: url)
            customFFmpegPath = resolved.path
            ffmpegSelectionError = nil
            appState.showToast("FFmpeg Configured", detail: resolved.lastPathComponent)
        } catch {
            ffmpegSelectionError = error.localizedDescription
            appState.showToast("FFmpeg Selection Failed", detail: error.localizedDescription, isError: true)
        }
    }
    #endif
}

// MARK: - Pane 6: Integrations

private struct IntegrationsSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette

    private enum LastFMField: Hashable {
        case username
        case apiKey
        case apiSecret
        case sessionKey
    }

    @State private var lastFMUsernameDraft: String = ""
    @State private var lastFMAPIKeyDraft: String = ""
    @State private var lastFMAPISecretDraft: String = ""
    @State private var lastFMSessionKeyDraft: String = ""
    @FocusState private var focusedLastFMField: LastFMField?
    @State private var lastObservedLastFMField: LastFMField?
    @State private var lastFMAuthToken: String = ""
    @State private var isExchangingToken: Bool = false
    @State private var isFlushingScrobbles: Bool = false
    @State private var credentialSaveTask: Task<Void, Never>? = nil
    @State private var hasPendingCredentialSave: Bool = false

    private var isHotkeysDefault: Bool {
        GlobalHotkeyAction.allCases.allSatisfy { action in
            (hotkeyBindings[action] ?? KeyCombo.defaults[action]) == KeyCombo.defaults[action]
        }
    }

    private var hasUnsavedLastFMChanges: Bool {
        lastFMUsernameDraft != appState.preferences.lastFMUsername
            || lastFMAPIKeyDraft != appState.preferences.lastFMAPIKey
            || lastFMAPISecretDraft != appState.preferences.lastFMAPISecret
            || lastFMSessionKeyDraft != appState.preferences.lastFMSessionKey
    }

    @State private var discordConnected: Bool = false

    @State private var hotkeyBindings: [GlobalHotkeyAction: KeyCombo] = GlobalHotkeyManager.shared.configuredBindings
    @State private var recordingAction: GlobalHotkeyAction? = nil
    @State private var hotkeyMonitor: Any? = nil
    @State private var hotkeyValidationMessage: String? = nil

    private var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private static let urlSchemeExamples: [(String, String)] = [
        ("sonokeep://controls/playpause", "Toggle Play / Pause"),
        ("sonokeep://controls/next", "Skip to Next Track"),
        ("sonokeep://search?q=flac", "Search Library"),
        ("sonokeep://play?track=<UUID>", "Play Track"),
        ("sonokeep://playlist/<UUID>", "Open Playlist"),
        ("sonokeep://album?artist=Miles%20Davis&album=Kind%20of%20Blue", "Open Album")
    ]

    var body: some View {
        SettingsPaneScaffold(pane: .integrations) {
            // MARK: Last.fm
            SettingsSectionCard(title: "Last.fm") {
                SettingsRow(label: "Enable Scrobbling & Now Playing") {
                    Toggle("Enable Last.fm scrobbling and Now Playing", isOn: Binding(
                        get: { appState.preferences.lastFMEnabled },
                        set: { val in
                            appState.preferences.lastFMEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsCardDivider()

                SettingsRow(label: "Username") {
                    TextField("Username", text: $lastFMUsernameDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .username)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: "API Key") {
                    TextField("API Key", text: $lastFMAPIKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .apiKey)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: "API Secret") {
                    SecureField("API Secret", text: $lastFMAPISecretDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .apiSecret)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: "Session Key") {
                    SecureField("Session Key", text: $lastFMSessionKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .sessionKey)
                        .onSubmit { commitLastFMSettings() }
                }

                if hasUnsavedLastFMChanges {
                    SettingsCardDivider()
                    HStack {
                        Text("Unsaved Last.fm credential changes")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                        Spacer()
                        Button("Save") {
                            commitLastFMSettings()
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                SettingsCardDivider()

                SettingsRow(
                    label: "Token Exchange",
                    subtitle: "After approving in your browser, paste the token from the redirect URL."
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        TextField("Auth Token", text: $lastFMAuthToken)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)

                        HStack(spacing: 6) {
                            Button("Authorize…") {
                                commitLastFMSettings()
                                openLastFMAuthPage()
                            }
                            .controlSize(.small)
                            .disabled(lastFMAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button(isExchangingToken ? "Exchanging…" : "Exchange Token") {
                                commitLastFMSettings()
                                Task { await exchangeLastFMToken() }
                            }
                            .controlSize(.small)
                            .disabled(
                                isExchangingToken
                                    || lastFMAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || lastFMAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || lastFMAPISecretDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(label: "Offline Queue") {
                    HStack(spacing: 10) {
                        Text("\(appState.scrobbleQueue.count) pending")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        Button(isFlushingScrobbles ? "Flushing…" : "Flush Offline Queue") {
                            Task { await flushScrobbles() }
                        }
                        .controlSize(.small)
                        .disabled(isFlushingScrobbles || appState.scrobbleQueue.isEmpty)
                    }
                }
            }

            // MARK: ListenBrainz
            SettingsSectionCard(title: "ListenBrainz") {
                SettingsRow(label: "Enable ListenBrainz Submissions") {
                    Toggle("Enable ListenBrainz submissions", isOn: Binding(
                        get: { appState.preferences.listenBrainzEnabled },
                        set: { val in
                            appState.preferences.listenBrainzEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsCardDivider()

                SettingsRow(label: "User Token") {
                    SecureField("User Token", text: Binding(
                        get: { appState.preferences.listenBrainzToken },
                        set: { value in
                            appState.preferences.listenBrainzToken = value
                            scheduleDebouncedCredentialSave()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit { flushDebouncedCredentialSave() }
                }
            }

            #if !MAC_APP_STORE
            if !isSandboxed {
                SettingsSectionCard(title: "Discord Rich Presence") {
                    SettingsRow(label: "Local IPC") {
                        HStack(spacing: 10) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(discordDotColor)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                                Text(discordStatusText)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                            }

                            Toggle("Enable Discord Rich Presence", isOn: Binding(
                                get: { appState.preferences.discordPresenceEnabled },
                                set: { enabled in
                                    appState.preferences.discordPresenceEnabled = enabled
                                    appState.savePreferences()
                                    Task {
                                        await applyDiscordToggle(enabled)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: "Discord Application ID") {
                        TextField(
                            "Discord Application ID",
                            text: Binding(
                                get: { appState.preferences.discordApplicationID },
                                set: { val in
                                    appState.preferences.discordApplicationID = val
                                    scheduleDebouncedCredentialSave()
                                }
                            ),
                            prompt: Text(DiscordPresenceClient.defaultClientID)
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .frame(width: 240)
                        .onSubmit { flushDebouncedCredentialSave() }
                    }
                }
            }
            #endif

            // MARK: Discogs & MusicBrainz
            SettingsSectionCard(
                title: "Discogs & MusicBrainz",
                footer: "MusicBrainz metadata lookup works out of the box with no API key. Add a Discogs Personal Access Token for higher rate limits and cover matches."
            ) {
                SettingsRow(label: "Discogs Personal Access Token") {
                    SecureField("Personal Access Token", text: Binding(
                        get: { appState.preferences.discogsPersonalToken },
                        set: {
                            appState.preferences.discogsPersonalToken = $0
                            scheduleDebouncedCredentialSave()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit { flushDebouncedCredentialSave() }
                }
            }

            // MARK: Global Hotkeys
            SettingsSectionCard(title: "Global Hotkeys") {
                SettingsRow(label: "Enable Global Hotkeys") {
                    Toggle("Enable global hotkeys", isOn: Binding(
                        get: { appState.preferences.globalHotkeysEnabled },
                        set: { val in
                            if !val {
                                stopRecordingHotkey()
                            }
                            appState.preferences.globalHotkeysEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                ForEach(GlobalHotkeyAction.allCases) { action in
                    SettingsCardDivider()
                    let isRecordingThis = recordingAction == action
                    let comboText = (hotkeyBindings[action] ?? KeyCombo.defaults[action])?.displayString ?? "Not set"
                    SettingsRow(label: action.displayName) {
                        HStack(spacing: 8) {
                            Text(isRecordingThis ? "Press shortcut…" : comboText)
                                .font(.caption.monospaced())
                                .foregroundStyle(isRecordingThis ? palette.accentText : palette.secondaryInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(isRecordingThis ? palette.accentSoftFill : palette.background)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(
                                            isRecordingThis ? palette.accent : palette.hairline,
                                            lineWidth: isRecordingThis ? 1.0 : 0.5
                                        )
                                )

                            Button(isRecordingThis ? "Cancel" : "Record…") {
                                if isRecordingThis {
                                    stopRecordingHotkey()
                                } else {
                                    startRecordingHotkey(for: action)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .disabled(!appState.preferences.globalHotkeysEnabled)
                    .opacity(appState.preferences.globalHotkeysEnabled || isRecordingThis ? 1.0 : 0.6)
                }

                if let hotkeyValidationMessage {
                    SettingsCardDivider()
                    Text(hotkeyValidationMessage)
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }

                SettingsCardDivider()

                HStack {
                    Text("Esc cancels recording. Press any modifier + key or F1 to F20.")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                    Spacer()
                    Button("Reset to Defaults") {
                        resetHotkeysToDefaults()
                    }
                    .controlSize(.small)
                    .disabled(isHotkeysDefault)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }

            // MARK: Rip Verification
            SettingsSectionCard(title: "Rip Verification") {
                SettingsRow(
                    label: "AccurateRip & Log Checking",
                    subtitle: "Opt-in AccurateRip verification and offline EAC/XLD log checking live in Library Health."
                ) {
                    Button("Open in Library Health") {
                        appState.destination = .libraryHealth
                        appState.openOrFrontBrowserWindow()
                    }
                    .controlSize(.small)
                }
            }

            // MARK: URL Scheme, Shortcuts & AppleScript
            SettingsSectionCard(title: "URL Scheme, Shortcuts & AppleScript") {
                SettingsRow(
                    label: "Allow external URL scheme mutations",
                    subtitle: "Permit external automation links to rate tracks or modify playback state."
                ) {
                    Toggle("Allow external links to change playback and ratings", isOn: Binding(
                        get: { appState.preferences.allowExternalURLMutations },
                        set: { val in
                            appState.preferences.allowExternalURLMutations = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                ForEach(Self.urlSchemeExamples, id: \.0) { route, label in
                    SettingsCardDivider()
                    SettingsRow(label: label) {
                        HStack(spacing: 6) {
                            Text(route)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(route, forType: .string)
                                appState.showToast("Copied URL", detail: route)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(.borderless)
                            .help("Copy \(route)")
                            .accessibilityLabel("Copy \(label) URL")
                        }
                    }
                }
            }
        }
        .onAppear {
            refreshHotkeyBindings()
            loadKeychainCredentialsIfNeeded()
            syncLastFMDraftsFromPreferences()
        }
        .onChange(of: focusedLastFMField) { _, newField in
            let oldField = lastObservedLastFMField
            lastObservedLastFMField = newField
            if oldField != nil && oldField != newField {
                commitLastFMSettings()
            }
        }
        .task {
            #if !MAC_APP_STORE
            if !isSandboxed {
                await refreshDiscordStatus()
            }
            #endif
        }
        .onDisappear {
            commitLastFMSettings()
            flushDebouncedCredentialSave()
            stopRecordingHotkey()
        }
    }

    private func scheduleDebouncedCredentialSave() {
        hasPendingCredentialSave = true
        credentialSaveTask?.cancel()
        credentialSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            flushDebouncedCredentialSave()
        }
    }

    private func flushDebouncedCredentialSave() {
        credentialSaveTask?.cancel()
        credentialSaveTask = nil
        guard hasPendingCredentialSave else { return }
        hasPendingCredentialSave = false
        persistCredential(key: AppState.CredentialKey.listenBrainzToken, value: appState.preferences.listenBrainzToken)
        persistCredential(key: AppState.CredentialKey.discogsPersonalToken, value: appState.preferences.discogsPersonalToken)
        appState.savePreferences()
    }

    // MARK: - Discord Helpers

    private var discordDotColor: Color {
        if !appState.preferences.discordPresenceEnabled {
            return palette.tertiaryInk.opacity(0.45)
        }
        return discordConnected ? palette.accent : SKTokens.cautionColor
    }

    private var discordStatusText: String {
        if !appState.preferences.discordPresenceEnabled {
            return "Disabled"
        }
        return discordConnected ? "Connected" : "Waiting for Discord"
    }

    private func applyDiscordToggle(_ enabled: Bool) async {
        await appState.discordPresence.setEnabled(enabled)
        if enabled {
            if let track = appState.currentTrack {
                await appState.discordPresence.updatePresence(
                    track: track,
                    elapsedSeconds: appState.currentTimeSeconds,
                    isPlaying: appState.playbackStatus == .playing
                )
            } else {
                _ = await appState.discordPresence.connect()
            }
        }
        appState.savePreferences()
        await refreshDiscordStatus()
    }

    private func refreshDiscordStatus() async {
        discordConnected = await appState.discordPresence.isConnectedToDiscord()
    }

    // MARK: - Global Hotkey Recorder Helpers

    private func refreshHotkeyBindings() {
        let configured = GlobalHotkeyManager.shared.configuredBindings
        if !configured.isEmpty {
            hotkeyBindings = configured
            return
        }
        if let data = UserDefaults.standard.data(forKey: GlobalHotkeyManager.userDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            var resolved = KeyCombo.defaults
            for (rawKey, combo) in decoded {
                if let action = GlobalHotkeyAction(rawValue: rawKey) {
                    resolved[action] = combo
                }
            }
            hotkeyBindings = resolved
        } else {
            hotkeyBindings = KeyCombo.defaults
        }
    }

    private func startRecordingHotkey(for action: GlobalHotkeyAction) {
        stopRecordingHotkey()
        hotkeyValidationMessage = nil
        recordingAction = action
        NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.hotkeyRecordingChanged"), object: true)

        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let isBareEscape = (event.keyCode == UInt16(kVK_Escape) && mods.isEmpty)
            let parsedCombo = KeyCombo.from(event: event)
            let shouldConsume = MainActor.assumeIsolated { () -> Bool in
                guard let activeAction = recordingAction else {
                    return false
                }
                if isBareEscape {
                    stopRecordingHotkey()
                    return true
                }
                guard let combo = parsedCombo else {
                    hotkeyValidationMessage = "Include a modifier (⌘, ⌥, ⌃, ⇧) or press F1 to F20."
                    return true
                }
                if let duplicate = GlobalHotkeyAction.allCases.first(where: {
                    $0 != activeAction && (hotkeyBindings[$0] ?? KeyCombo.defaults[$0]) == combo
                }) {
                    hotkeyValidationMessage = "\(combo.displayString) is already assigned to \"\(duplicate.displayName)\"."
                    return true
                }

                if GlobalHotkeyManager.shared.configuredBindings.isEmpty {
                    for (otherAction, otherCombo) in hotkeyBindings where otherAction != activeAction {
                        _ = GlobalHotkeyManager.shared.register(action: otherAction, combo: otherCombo)
                    }
                }
                let ok = GlobalHotkeyManager.shared.register(action: activeAction, combo: combo)
                GlobalHotkeyManager.shared.saveBindingsToDefaults()
                refreshHotkeyBindings()

                if appState.preferences.globalHotkeysEnabled && !ok {
                    hotkeyValidationMessage = "Could not register \(combo.displayString) with macOS (already in use)."
                } else {
                    hotkeyValidationMessage = nil
                }
                stopRecordingHotkey()
                return true
            }
            return shouldConsume ? nil : event
        }
    }

    private func stopRecordingHotkey() {
        let wasRecording = (recordingAction != nil || hotkeyMonitor != nil)
        if let monitor = hotkeyMonitor {
            NSEvent.removeMonitor(monitor)
            hotkeyMonitor = nil
        }
        recordingAction = nil
        if wasRecording {
            NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.hotkeyRecordingChanged"), object: false)
        }
    }

    private func resetHotkeysToDefaults() {
        stopRecordingHotkey()
        hotkeyValidationMessage = nil
        hotkeyBindings = GlobalHotkeyManager.shared.resetToDefaults()
    }

    // MARK: - Last.fm Actions

    private func syncLastFMDraftsFromPreferences() {
        lastFMUsernameDraft = appState.preferences.lastFMUsername
        lastFMAPIKeyDraft = appState.preferences.lastFMAPIKey
        lastFMAPISecretDraft = appState.preferences.lastFMAPISecret
        lastFMSessionKeyDraft = appState.preferences.lastFMSessionKey
    }

    private func commitLastFMSettings() {
        guard hasUnsavedLastFMChanges else { return }
        appState.preferences.lastFMUsername = lastFMUsernameDraft
        appState.preferences.lastFMAPIKey = lastFMAPIKeyDraft
        appState.preferences.lastFMAPISecret = lastFMAPISecretDraft
        appState.preferences.lastFMSessionKey = lastFMSessionKeyDraft
        persistCredential(key: AppState.CredentialKey.lastFMAPISecret, value: lastFMAPISecretDraft)
        persistCredential(key: AppState.CredentialKey.lastFMSessionKey, value: lastFMSessionKeyDraft)
        appState.savePreferences()
    }

    private func openLastFMAuthPage() {
        let key = lastFMAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.last.fm/api/auth/?api_key=\(encoded)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func exchangeLastFMToken() async {
        let token = lastFMAuthToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = lastFMAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiSecret = lastFMAPISecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !apiKey.isEmpty, !apiSecret.isEmpty else { return }

        isExchangingToken = true
        defer { isExchangingToken = false }
        do {
            let session = try await appState.lastFMClient.exchangeAuthToken(
                token: token,
                apiKey: apiKey,
                apiSecret: apiSecret
            )
            appState.preferences.lastFMSessionKey = session.sessionKey
            lastFMSessionKeyDraft = session.sessionKey
            persistCredential(key: AppState.CredentialKey.lastFMSessionKey, value: session.sessionKey)
            if !session.username.isEmpty {
                appState.preferences.lastFMUsername = session.username
                lastFMUsernameDraft = session.username
            }
            lastFMAuthToken = ""
            appState.savePreferences()
            appState.showToast("Last.fm Authorized", detail: "Session key saved for \(session.username).")
        } catch {
            appState.showToast("Last.fm Token Exchange Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func flushScrobbles() async {
        isFlushingScrobbles = true
        defer { isFlushingScrobbles = false }
        let summary = await appState.scrobbleManager.flushQueue(forceRetry: true)
        appState.scrobbleQueue = (try? await appState.database.fetchScrobbleQueue()) ?? []
        if summary.failedCount > 0 {
            appState.showToast(
                "Scrobble Queue Flushed",
                detail: "Submitted \(summary.submittedCount), failed \(summary.failedCount), \(summary.remainingQueueCount) remaining.",
                isError: true
            )
        } else {
            appState.showToast(
                "Scrobble Queue Flushed",
                detail: "Submitted \(summary.submittedCount); \(summary.remainingQueueCount) remaining."
            )
        }
    }

    // MARK: - Keychain Credential Helpers

    private func loadKeychainCredentialsIfNeeded() {
        guard !appState.isUsingInMemoryDatabase else { return }
        if appState.preferences.lastFMAPISecret.isEmpty,
           let secret = KeychainCredentialStore.load(key: AppState.CredentialKey.lastFMAPISecret) {
            appState.preferences.lastFMAPISecret = secret
        }
        if appState.preferences.lastFMSessionKey.isEmpty,
           let sessionKey = KeychainCredentialStore.load(key: AppState.CredentialKey.lastFMSessionKey) {
            appState.preferences.lastFMSessionKey = sessionKey
        }
        if appState.preferences.listenBrainzToken.isEmpty,
           let token = KeychainCredentialStore.load(key: AppState.CredentialKey.listenBrainzToken) {
            appState.preferences.listenBrainzToken = token
        }
        if appState.preferences.discogsPersonalToken.isEmpty,
           let discogsToken = KeychainCredentialStore.load(key: AppState.CredentialKey.discogsPersonalToken) {
            appState.preferences.discogsPersonalToken = discogsToken
        }
    }

    private func persistCredential(key: String, value: String) {
        guard !appState.isUsingInMemoryDatabase else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainCredentialStore.delete(key: key)
        } else {
            try? KeychainCredentialStore.save(key: key, value: trimmed)
        }
    }
}

// MARK: - Pane 7: Library & Backups

private struct LibraryAndBackupsSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum ExportFormat {
        case csv
        case json
        case albumNotes
    }

    @State private var isCheckingIntegrity: Bool = false
    @State private var isOptimizing: Bool = false
    @State private var maintenanceStatus: (ok: Bool, message: String)? = nil
    @State private var isBackingUp: Bool = false
    @State private var backupStatus: (ok: Bool, message: String)? = nil
    @State private var activeExportFormat: ExportFormat? = nil
    @State private var exportStatus: (ok: Bool, message: String)? = nil

    private var dbFileURL: URL? {
        appState.database.databaseURL
    }

    private var dbFileSizeFormatted: String? {
        guard let url = dbFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64 else {
            return nil
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var librarySizeSummary: String {
        let trackCount = appState.libraryStats.totalTracks
        let albumCount = appState.libraryStats.totalAlbums
        let tracksText = trackCount == 1 ? "1 track" : "\(trackCount) tracks"
        let albumsText = albumCount == 1 ? "1 album" : "\(albumCount) albums"
        if appState.isUsingInMemoryDatabase || dbFileURL == nil {
            return "\(tracksText) · \(albumsText) · In memory"
        }
        if let sizeText = dbFileSizeFormatted {
            return "\(tracksText) · \(albumsText) · \(sizeText)"
        }
        return "\(tracksText) · \(albumsText)"
    }

    var body: some View {
        SettingsPaneScaffold(pane: .libraryAndBackups) {
            SettingsSectionCard(title: "Library Database") {
                SettingsRow(label: "Database Path") {
                    HStack(spacing: 8) {
                        Text(dbFileURL?.path ?? "In-Memory Database")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if let url = dbFileURL {
                            Button("Reveal in Finder") {
                                FinderIntegration.revealInFinder(urls: [url])
                            }
                            .controlSize(.small)
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(label: "Library Size") {
                    Text(librarySizeSummary)
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            SettingsSectionCard(title: "Automatic Backups") {
                SettingsRow(label: "Auto-Backup Interval") {
                    Picker("Auto-Backup Interval", selection: Binding(
                        get: { appState.preferences.autoBackupIntervalHours },
                        set: { hours in
                            appState.preferences.autoBackupIntervalHours = hours
                            appState.savePreferences()
                            appState.startAutoBackupLoop()
                        }
                    )) {
                        Text("Every 1 hour").tag(1)
                        Text("Every 6 hours").tag(6)
                        Text("Every 12 hours").tag(12)
                        Text("Every 24 hours").tag(24)
                        Text("Every 48 hours").tag(48)
                        Text("Weekly (168 hours)").tag(168)
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                SettingsCardDivider()

                HStack(spacing: 8) {
                    Button(isBackingUp ? "Creating Backup…" : "Create Backup Now") {
                        Task { await runManualBackup() }
                    }
                    .controlSize(.small)
                    .disabled(isBackingUp)

                    Button("Open Backups Folder") {
                        let backupsDir = appState.appDataDirectory.appendingPathComponent("Backups", isDirectory: true)
                        try? FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(backupsDir)
                    }
                    .controlSize(.small)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let status = backupStatus {
                    SettingsCardDivider()
                    inlineStatusRow(status)
                }
            }

            SettingsSectionCard(title: "Maintenance") {
                HStack(spacing: 8) {
                    Button(isCheckingIntegrity ? "Checking…" : "Check Integrity") {
                        Task { await runIntegrityCheck() }
                    }
                    .controlSize(.small)
                    .disabled(isCheckingIntegrity || isOptimizing)

                    Button(isOptimizing ? "Optimizing…" : "Optimize Database") {
                        Task { await runOptimizeDatabase() }
                    }
                    .controlSize(.small)
                    .disabled(isOptimizing || isCheckingIntegrity)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let result = maintenanceStatus {
                    SettingsCardDivider()
                    inlineStatusRow(result)
                }
            }

            SettingsSectionCard(
                title: "Library Export",
                footer: "Exports track metadata, multi-value tags, ReplayGain values, ratings, play counts, and local album notes."
            ) {
                HStack(spacing: 8) {
                    Button(activeExportFormat == .csv ? "Exporting…" : "Export CSV…") {
                        exportLibrary(format: .csv)
                    }
                    .controlSize(.small)
                    .disabled(activeExportFormat != nil)

                    Button(activeExportFormat == .json ? "Exporting…" : "Export JSON…") {
                        exportLibrary(format: .json)
                    }
                    .controlSize(.small)
                    .disabled(activeExportFormat != nil)

                    Button(activeExportFormat == .albumNotes ? "Exporting…" : "Export Album Notes (Markdown)…") {
                        exportAlbumNotesMarkdown()
                    }
                    .controlSize(.small)
                    .disabled(activeExportFormat != nil)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let status = exportStatus {
                    SettingsCardDivider()
                    inlineStatusRow(status)
                }
            }
        }
    }

    private func inlineStatusRow(_ status: (ok: Bool, message: String)) -> some View {
        HStack(spacing: 6) {
            Image(systemName: status.ok ? "checkmark" : "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(status.ok ? palette.accent : palette.criticalTextColor)
            Text(status.message)
                .font(.caption)
                .foregroundStyle(status.ok ? palette.secondaryInk : palette.criticalTextColor)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func runManualBackup() async {
        isBackingUp = true
        defer { isBackingUp = false }
        await appState.createDatabaseBackup()
        let time = Date().formatted(date: .omitted, time: .shortened)
        if let toast = appState.toast {
            let detail = toast.detail.map { ": \($0)" } ?? ""
            backupStatus = (!toast.isError, "\(toast.title)\(detail) (\(time))")
        } else if appState.isUsingInMemoryDatabase {
            backupStatus = (false, "Backup unavailable in temporary in-memory database mode.")
        } else {
            backupStatus = (true, "Backup created at \(time).")
        }
    }

    private func runIntegrityCheck() async {
        isCheckingIntegrity = true
        defer { isCheckingIntegrity = false }
        do {
            let ok = try await appState.database.checkIntegrity(full: true)
            let time = Date().formatted(date: .omitted, time: .shortened)
            if ok {
                maintenanceStatus = (true, "Library integrity check passed at \(time).")
                appState.showToast("Library Integrity OK", detail: "All tables and indexes verified.")
            } else {
                maintenanceStatus = (false, "Integrity check reported inconsistencies at \(time).")
                appState.showToast("Library Integrity Warning", detail: "Inconsistencies found.", isError: true)
            }
        } catch {
            maintenanceStatus = (false, "Integrity check failed: \(error.localizedDescription)")
        }
    }

    private func runOptimizeDatabase() async {
        isOptimizing = true
        defer { isOptimizing = false }
        let time = Date().formatted(date: .omitted, time: .shortened)
        do {
            try await appState.database.checkpointWAL()
            try await appState.database.vacuum()
            maintenanceStatus = (true, "Database optimized at \(time).")
            appState.showToast("Database Optimized", detail: "Compacted library storage.")
        } catch {
            maintenanceStatus = (false, "Optimization failed: \(error.localizedDescription)")
            appState.showToast("Optimization Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func exportLibrary(format: ExportFormat) {
        let asJSON = (format == .json)
        let panel = NSSavePanel()
        panel.title = asJSON ? "Export SonoKeep Library as JSON" : "Export SonoKeep Library as CSV"
        panel.allowedContentTypes = [asJSON ? .json : .commaSeparatedText]
        panel.nameFieldStringValue = asJSON ? "SonoKeep-Library.json" : "SonoKeep-Library.csv"

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        activeExportFormat = format
        Task {
            defer { activeExportFormat = nil }
            let time = Date().formatted(date: .omitted, time: .shortened)
            do {
                if asJSON {
                    try await appState.database.exportTracksToJSON(url: dest)
                } else {
                    try await appState.database.exportTracksToCSV(url: dest)
                }
                exportStatus = (true, "Exported \(dest.lastPathComponent) at \(time).")
                appState.showToast("Library Exported", detail: dest.lastPathComponent)
            } catch {
                exportStatus = (false, "Export failed: \(error.localizedDescription)")
                appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
            }
        }
    }

    private func exportAlbumNotesMarkdown() {
        let panel = NSSavePanel()
        panel.title = "Export Album Notes as Markdown"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = LocalAlbumNotesStore.defaultMarkdownFilename
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        activeExportFormat = .albumNotes
        Task {
            defer { activeExportFormat = nil }
            let time = Date().formatted(date: .omitted, time: .shortened)
            do {
                let markdown = await appState.albumNotesStore.exportMarkdown()
                guard let data = markdown.data(using: .utf8) else {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
                try data.write(to: dest, options: [.atomic])
                exportStatus = (true, "Exported \(dest.lastPathComponent) at \(time).")
                appState.showToast("Album Notes Exported", detail: dest.lastPathComponent)
            } catch {
                exportStatus = (false, "Export failed: \(error.localizedDescription)")
                appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
            }
        }
    }
}

// MARK: - Pane 8: About & Charter

private struct AboutAndCharterSettingsPane: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var appVersionLabel: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let buildNumber, !buildNumber.isEmpty, buildNumber != shortVersion {
            return "Version \(shortVersion) (Build \(buildNumber))"
        }
        return "Version \(shortVersion)"
    }

    private struct CharterItem: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
    }

    private static let charterItems: [CharterItem] = [
        CharterItem(
            id: "accounts",
            symbol: "person.crop.circle.badge.xmark",
            title: "No account required",
            detail: "Your library and playback work offline."
        ),
        CharterItem(
            id: "telemetry",
            symbol: "hand.raised",
            title: "No analytics",
            detail: "You choose when to sync to a device, look up metadata, or share listening activity with a service."
        ),
        CharterItem(
            id: "subscriptions",
            symbol: "checkmark.seal",
            title: "No subscription",
            detail: "Playback, library tools, and device sync are included."
        ),
        CharterItem(
            id: "files",
            symbol: "lock.doc",
            title: "Your files stay in place by default",
            detail: "Library Only keeps edits in SonoKeep. If you turn on file writing, SonoKeep saves a snapshot before changing tags."
        )
    ]

    var body: some View {
        SettingsPaneScaffold(pane: .aboutAndCharter) {
            // Identity header card
            HStack(spacing: 16) {
                Group {
                    if let iconImage = NSApp?.applicationIconImage {
                        Image(nsImage: iconImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 56, height: 56)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(palette.accentSoftFill)
                                .frame(width: 56, height: 56)
                            Image(systemName: "waveform")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(palette.accent)
                        }
                    }
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("SonoKeep")
                        .font(.system(size: textSize.bodyFontSize + 4, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(appVersionLabel)
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                    Text("A calm, local-first music library and bit-perfect player for macOS.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.top, 2)
                }

                Spacer()
            }
            .padding(16)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        palette.hairline,
                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )

            // SonoKeep Charter / Our Promise
            SettingsSectionCard(title: "SonoKeep Charter") {
                ForEach(Array(Self.charterItems.enumerated()), id: \.element.id) { index, item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .frame(width: 20, height: 20)
                            .padding(.top, 1)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                            Text(item.detail)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if index < Self.charterItems.count - 1 {
                        SettingsCardDivider()
                    }
                }
            }

            // Open Source & GitHub
            SettingsSectionCard(
                title: "Open Source",
                footer: "Licensed under the Apache License 2.0."
            ) {
                SettingsRow(
                    label: "GitHub Repository",
                    subtitle: "github.com/yashashwi-s/sonokeep"
                ) {
                    Button {
                        if let url = URL(string: "https://github.com/yashashwi-s/sonokeep") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Star on GitHub", systemImage: "star")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Open the SonoKeep repository on GitHub")
                }
            }
        }
    }
}
