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
        .foregroundStyle(palette.ink)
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
                    .foregroundStyle(isMono ? palette.background : (pane == .appearance ? palette.onFill : Color.white))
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
        case .playback:
            PlaybackSettingsView(onOpenAudioSettings: {
                choose(SettingsSearchResult(pane: .audio))
            })
        case .shortcuts:
            ShortcutsSettingsView()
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

internal struct SettingsPaneScaffold<Content: View>: View {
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

internal struct SettingsSectionCard<Content: View>: View {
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

internal struct SettingsCardDivider: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(palette.hairline)
            // Half a point is no whole pixel on a plain display, and some of the lines were not drawn there.
            .frame(height: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
            .padding(.leading, 14)
    }
}

internal struct SettingsRow<Control: View>: View {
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

/// The value beside a slider. "Off" is a longer word in Spanish and French, and larger text needs more room.
internal struct SettingsReadout: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let text: String
    let minWidth: CGFloat

    var body: some View {
        Text(text)
            .font(SKTokens.monoCaption(textSize))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryInk)
            .fixedSize()
            .frame(minWidth: minWidth, alignment: .trailing)
    }
}

// MARK: - Pane 1: General

private struct GeneralSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.settingsHighlightedSection) private var highlightedSection
    @State private var isReindexingSpotlight: Bool = false
    @State private var spotlightProgressText: String? = nil
    @State private var spotlightTask: Task<Void, Never>? = nil
    @State private var spotlightClearing: Task<Void, Never>? = nil

    var body: some View {
        SettingsPaneScaffold(pane: .general) {
            SettingsSectionCard(title: String(localized: "Playback")) {
                SettingsRow(
                    label: String(localized: "Remember position for tracks longer than"),
                    subtitle: String(localized: "Saves resume timestamps automatically for long mixes, sets, and classical works.")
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
                    .frame(width: 130, alignment: .trailing)
                }
            }

            SettingsSectionCard(
                title: String(localized: "File Safety & Tag Writing"),
                footer: appState.preferences.tagWritePolicy == .neverModifyFiles
                    ? String(localized: "Edits stay in SonoKeep. Choose Safe Tag Writing to save changes to the original audio files.")
                    : String(localized: "SonoKeep saves a snapshot before writing tags. Managed folders can also move files during scans.")
            ) {
                SettingsRow(label: String(localized: "Tag Write Policy")) {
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
                    .fixedSize()
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "ID3 Write Version")) {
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
                    .fixedSize()
                }
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Write Ratings & Play Counts to Audio File Tags")) {
                    Toggle("Write ratings and play counts to audio files", isOn: Binding(
                        get: { appState.preferences.writeRatingsAndPlayCountsToTags },
                        set: { val in
                            appState.preferences.writeRatingsAndPlayCountsToTags = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Confirm before removing tracks from Library")) {
                    Toggle("Confirm before removing tracks from the library", isOn: Binding(
                        get: { appState.preferences.confirmBeforeRemovingFromLibrary },
                        set: { val in
                            appState.preferences.confirmBeforeRemovingFromLibrary = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
            }

            SettingsSectionCard(title: String(localized: "macOS Integration")) {
                SettingsRow(
                    label: String(localized: "Workspace Complexity"),
                    subtitle: appState.preferences.workspaceComplexityMode.subtitle
                ) {
                    Picker("Workspace Complexity", selection: Binding(
                        get: { appState.preferences.workspaceComplexityMode },
                        set: { mode in
                            appState.applyWorkspaceComplexityMode(mode)
                        }
                    )) {
                        ForEach(WorkspaceComplexityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .segmentsOrMenu()
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Show Menu-Bar Mini Player")) {
                    Toggle("Show menu bar mini player", isOn: Binding(
                        get: { appState.preferences.menuBarMiniPlayerEnabled },
                        set: { val in
                            appState.preferences.menuBarMiniPlayerEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Dock Icon Progress Ring"),
                    subtitle: String(localized: "Display a circular playback progress ring and play/pause glyph over the Dock icon.")
                ) {
                    Toggle("Dock icon progress ring", isOn: Binding(
                        get: { appState.preferences.dockProgressBadgeEnabled },
                        set: { val in
                            appState.preferences.dockProgressBadgeEnabled = val
                            appState.savePreferences()
                            appState.updateDockProgressBadgeIfNeeded()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
                .background(highlightedSection == String(localized: "Dock Icon Progress Ring") ? palette.accentSoftFill : Color.clear)
                .id(String(localized: "Dock Icon Progress Ring"))

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Quick Peek Cursor HUD"),
                    subtitle: String(localized: "Show a lightweight floating Now Playing card near your pointer (⌃⌥P) without stealing focus.")
                ) {
                    HStack(spacing: 10) {
                        Button("Preview") {
                            appState.triggerQuickPeekHUD(autoHideAfter: 3.0)
                        }
                        .controlSize(.small)
                        .disabled(!appState.preferences.quickPeekHUDEnabled)

                        Toggle("Quick Peek HUD", isOn: Binding(
                            get: { appState.preferences.quickPeekHUDEnabled },
                            set: { val in
                                appState.preferences.quickPeekHUDEnabled = val
                                appState.savePreferences()
                                if !val {
                                    QuickPeekHUDController.shared.dismiss()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }
                }
                .background(highlightedSection == String(localized: "Quick Peek Cursor HUD") ? palette.accentSoftFill : Color.clear)
                .id(String(localized: "Quick Peek Cursor HUD"))

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Spotlight Index"),
                    subtitle: spotlightProgressText ?? String(localized: "Search tracks directly from macOS Spotlight.")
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
                                    // The songs being written right now would stay in Spotlight.
                                    let lastRun = spotlightTask
                                    spotlightTask?.cancel()
                                    spotlightTask = nil
                                    isReindexingSpotlight = false
                                    spotlightProgressText = nil
                                    spotlightClearing = Task {
                                        await lastRun?.value
                                        try? await appState.spotlightIndexer.deleteAllIndexedTracks()
                                    }
                                } else {
                                    // Switching it off emptied Spotlight, and scans add only new songs.
                                    startSpotlightReindex()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }
                }
            }

            SettingsSectionCard(title: String(localized: "Artwork & Library Health")) {
                SettingsRow(
                    label: String(localized: "Low-Res Artwork Threshold"),
                    subtitle: String(localized: "Albums below this pixel dimension are flagged in Library Health.")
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

            SettingsSectionCard(title: String(localized: "Setup & Demo Library")) {
                SettingsRow(
                    label: String(localized: "Onboarding & Sample Collection"),
                    subtitle: String(localized: "Reopen the guided setup assistant or load the offline sample library.")
                ) {
                    SettingsRowButtons {
                        Button("Open Setup Assistant…") {
                            appState.bringFirstWindowToFront()
                            appState.openSetupAssistant()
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
    }

    private func startSpotlightReindex() {
        let clearing = spotlightClearing
        spotlightTask?.cancel()
        isReindexingSpotlight = true
        spotlightProgressText = String(localized: "Preparing Spotlight index…")
        spotlightTask = Task { @MainActor in
            defer {
                // After Cancel another run may have begun already.
                if !Task.isCancelled {
                    isReindexingSpotlight = false
                    spotlightProgressText = nil
                    spotlightTask = nil
                }
            }
            do {
                await clearing?.value
                let (indexed, total) = try await SpotlightReindex.run(appState, into: appState.spotlightIndexer) { indexed, total in
                    if !Task.isCancelled { spotlightProgressText = String(localized: "Indexing \(indexed) of \(total) tracks…") }
                }
                guard appState.preferences.spotlightIndexingEnabled else { return }
                if indexed < total {
                    appState.showToast(String(localized: "Spotlight Reindex Cancelled"), detail: String(localized: "Indexed \(indexed) of \(total) tracks."))
                } else {
                    appState.showToast(String(localized: "Spotlight Updated"), detail: String(localized: "Indexed \(countText(total, "track"))"))
                }
            } catch is CancellationError {
                // Cancel was clicked; that is no error.
            } catch {
                appState.showToast(String(localized: "Spotlight Error"), detail: error.plainText, isError: true)
            }
        }
    }
}

/// Puts all songs into Spotlight. It goes on when Settings is closed.
@MainActor
enum SpotlightReindex {
    static func run(
        _ state: AppState, into indexer: SpotlightIndexer, chunkSize: Int = 1_000, progress: (_ indexed: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> (indexed: Int, total: Int) {
        let library = state.activeLibraryGeneration
        let tracks = try await state.wholeLibraryTracks()
        var indexed = 0
        while indexed < tracks.count {
            // Another library was opened: its songs come with its own scan.
            guard !Task.isCancelled, state.activeLibraryGeneration == library else { break }
            let end = min(tracks.count, indexed + chunkSize)
            try await indexer.indexTracks(Array(tracks[indexed..<end]))
            // Switched off meanwhile, perhaps after Settings was closed and opened again.
            guard state.preferences.spotlightIndexingEnabled else {
                try await indexer.deleteAllIndexedTracks()
                break
            }
            indexed = end
            progress(indexed, tracks.count)
        }
        return (indexed, tracks.count)
    }
}

// MARK: - Pane 2: Appearance

private struct AppearanceSettingsPane: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.settingsHighlightedSection) private var highlightedSection

    private var isAppearanceHighlighted: Bool {
        highlightedSection == String(localized: "Theme")
            || highlightedSection == String(localized: "Accent Color")
            || highlightedSection == String(localized: "App Icon")
            || highlightedSection == String(localized: "Text & Spacing")
    }

    var body: some View {
        SettingsPaneScaffold(pane: .appearance) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: 0, height: 0).id(String(localized: "Theme"))
                Color.clear.frame(width: 0, height: 0).id(String(localized: "Accent Color"))
                Color.clear.frame(width: 0, height: 0).id(String(localized: "App Icon"))
                Color.clear.frame(width: 0, height: 0).id(String(localized: "Text & Spacing"))
                StudioLook()
                    .skCard()
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isAppearanceHighlighted ? palette.accent : Color.clear, lineWidth: 1.5)
                            .allowsHitTesting(false)
                    )
            }
            if appState.studioDraft != nil {
                Button("View preview in library") { appState.bringFirstWindowToFront(); appState.studioPresented = true }
            }
        }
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

    var body: some View {
        SettingsPaneScaffold(pane: .workspace) {
            Text("Editing \(appState.activeLayout.displayName) · This layout").font(.headline)
            Button("Open Live Customisation Studio…") {
                appState.studioTab = .layout
                appState.studioPresented = true
                appState.bringFirstWindowToFront()
            }
            // 1. Sidebar Sections
            SettingsSectionCard(title: String(localized: "Sidebar Sections")) {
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
                title: String(localized: "Right Side Panel"),
                footer: String(localized: "Saved per active layout (currently \(appState.activeLayout.displayName)).")
            ) {
                SettingsRow(label: String(localized: "Default Panel")) {
                    // Artwork or meters alone are none of these four, so none of them is marked then.
                    Picker("Default Panel", selection: Binding<RightPanelMode?>(
                        get: {
                            let shown = appState.studioWorkspace
                            return shown.panelMode == .none && !shown.rightPanelSlots.isEmpty ? nil : shown.panelMode
                        },
                        set: { if let mode = $0 { appState.setStudioRightPanel(mode) } }
                    )) {
                        ForEach(RightPanelMode.allCases) { mode in
                            Text(mode.shortDisplayName).tag(Optional(mode))
                        }
                    }
                    .labelsHidden()
                    .segmentsOrMenu()
                }
            }

            // 3. Table Columns
            SettingsSectionCard(title: String(localized: "Table Columns")) {
                SettingsRow(
                    label: String(localized: "Active Layout: \(appState.activeLayout.displayName)"),
                    subtitle: String(localized: "\(visibleColumnCount) of \(appState.activeLayout.columns.count) columns visible.")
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
                        .disabled(appState.activeLayout.hasDefaultColumns)
                    }
                }
            }

            // 4. Named Layouts
            SettingsSectionCard(title: String(localized: "Named Layouts")) {
                ForEach(Array(builtInLayouts.enumerated()), id: \.element.id) { index, layout in
                    let isActive = (appState.effectiveActiveLayoutID == layout.id)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(layout.displayName)
                                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                                    .foregroundStyle(isActive ? palette.accentText : palette.ink)
                                if let keys = layout.builtInKind.flatMap({ appState.shortcutText(for: $0) }) {
                                    Text(verbatim: keys)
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
                                    Text(layout.displayName)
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
                    .buttonStyle(StudioPrimaryButton())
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
                    .buttonStyle(StudioPrimaryButton())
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
            return String(localized: "Dynamic user items")
        }
        if items.isEmpty {
            return String(localized: "All items hidden")
        }
        return items.prefix(3).map(\.displayName).joined(separator: ", ") + (items.count > 3 ? "…" : "")
    }
}

// MARK: - Pane 4: Sources

/// The two fields with file patterns, separated by commas.
enum SourcePatternField {
    static func patterns(in text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Saving happens while somebody still types. A comma at the end stays, or the next pattern would grow into this one.
    static func text(for patterns: [String], typed: String) -> String {
        self.patterns(in: typed) == patterns ? typed : patterns.joined(separator: ", ")
    }
}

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

    private static let allSelectableFormats: [AudioFormat] = AudioFormat.selectable()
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
                        Text(verbatim: source.isOnline ? source.name : "\(source.name) (\(String(localized: "Offline")))")
                            .tag(Optional(source.id))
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
            .replacingOccurrences(of: "%albumartist%", with: "Clara Vane")
            .replacingOccurrences(of: "%artist%", with: "Clara Vane")
            .replacingOccurrences(of: "%year%", with: "2024")
            .replacingOccurrences(of: "%album%", with: "Quiet Harbor")
            .replacingOccurrences(of: "%disc%", with: "1")
            .replacingOccurrences(of: "%track:02d%", with: "01")
            .replacingOccurrences(of: "%track%", with: "1")
            .replacingOccurrences(of: "%title%", with: "Morning Light")
        return "\(replaced).flac"
    }

    private func sourceEditorDetail(_ source: LibrarySource) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSectionCard(title: String(localized: "Source")) {
                    SettingsRow(label: String(localized: "Status")) {
                        HStack(spacing: 6) {
                            if let counts = trackCountBySourceID {
                                let count = counts[source.id, default: 0]
                                Text(countText(count, "track"))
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

                    SettingsRow(label: String(localized: "Location")) {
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
                        SettingsRow(label: String(localized: "Last Scan")) {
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

                SettingsSectionCard(title: String(localized: "Organization & Watching")) {
                    SettingsRow(label: String(localized: "Organization mode"),
                                subtitle: draftSource?.managementMode == .managed
                                    ? (appState.preferences.tagWritePolicy == .neverModifyFiles
                                       ? String(localized: "Moving files is paused while Library Only is enabled.")
                                       : String(localized: "Scanning can move files into folders that match your pattern."))
                                    : String(localized: "Keep your music files in their current folders.")) {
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
                        .frame(width: 220, alignment: .trailing)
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

                    SettingsRow(label: String(localized: "Watch Folder Automatically")) {
                        Toggle("Watch folder automatically", isOn: Binding(
                            get: { draftSource?.watchEnabled ?? true },
                            set: {
                                draftSource?.watchEnabled = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Inbox / Staging Folder")) {
                        Toggle("Use as an inbox folder", isOn: Binding(
                            get: { draftSource?.isInbox ?? false },
                            set: {
                                draftSource?.isInbox = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }
                }

                SettingsSectionCard(
                    title: String(localized: "Scan Filters"),
                    footer: String(localized: "Songs that are already in your library stay there when you change a filter.")
                ) {
                    SettingsRow(label: String(localized: "File Patterns")) {
                        TextField("File Patterns", text: editing($includePatternsText, immediate: false), prompt: Text("Blank = all audio files"))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .frame(width: 220)
                            .onSubmit { scheduleSourceSave(immediate: true) }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Exclude Globs")) {
                        TextField("Exclude Globs", text: editing($excludePatternsText, immediate: false), prompt: Text("e.g. */.Trashes/*, */._*"))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .frame(width: 220)
                            .onSubmit { scheduleSourceSave(immediate: true) }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Ignore Hidden Files")) {
                        Toggle("Ignore hidden files", isOn: Binding(
                            get: { draftSource?.filter.ignoreHiddenFiles ?? true },
                            set: {
                                draftSource?.filter.ignoreHiddenFiles = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Follow Symbolic Links")) {
                        Toggle("Follow symbolic links", isOn: Binding(
                            get: { draftSource?.filter.followSymlinks ?? false },
                            set: {
                                draftSource?.filter.followSymlinks = $0
                                scheduleSourceSave(immediate: true)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Minimum Bitrate Filter")) {
                        Toggle("Filter by minimum bitrate", isOn: editing($minBitrateEnabled))
                            .labelsHidden()
                            .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    }

                    if minBitrateEnabled {
                        SettingsCardDivider()
                        SettingsRow(label: String(localized: "Minimum Bitrate")) {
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

                    SettingsRow(label: String(localized: "Restrict Audio Formats")) {
                        Toggle("Restrict audio formats", isOn: editing($restrictFormats))
                            .labelsHidden()
                            .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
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
        includePatternsText = SourcePatternField.text(for: src.filter.includePatterns, typed: includePatternsText)
        excludePatternsText = SourcePatternField.text(for: src.filter.excludePatterns, typed: excludePatternsText)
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
        updated.filter.includePatterns = SourcePatternField.patterns(in: includePatternsText)
        updated.filter.excludePatterns = SourcePatternField.patterns(in: excludePatternsText)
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
                catch { appState.showToast(String(localized: "Couldn’t watch this folder"), detail: error.plainText, isError: true) }
            } else {
                appState.folderWatcher.stopWatching(sourceID: saved.id)
            }
        } catch {
            appState.showToast(String(localized: "Source Save Failed"), detail: error.plainText, isError: true)
        }
    }

    private func chooseAndReconnectFolder(for source: LibrarySource) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Reconnect \"\(source.name)\"")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Reconnect")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await appState.reconnectSource(source, to: url)
        }
    }

    private func chooseAndAddFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add Music Library Folder")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add Source")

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
            SettingsSectionCard(title: String(localized: "Output Devices & Hardware")) {
                AudioDevicePickerView(embedded: true)
                    .environmentObject(appState)
                    .tint(palette.buttonTint)
                    .padding(14)
            }

            SettingsSectionCard(title: String(localized: "Playback Transitions")) {
                SettingsRow(label: String(localized: "Crossfade")) {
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
                                ? String(localized: "Off")
                                : String(localized: "\(shownNumber("%.1f", appState.preferences.crossfadeSeconds)) seconds")
                        )
                        .frame(width: 190)

                        SettingsReadout(text: appState.preferences.crossfadeSeconds <= 0.05 ? String(localized: "Off") : shownNumber("%.1f s", appState.preferences.crossfadeSeconds), minWidth: 46)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Skip crossfade on consecutive album tracks"),
                    subtitle: String(localized: "Keep consecutive tracks on the same album and CUE boundaries gapless.")
                ) {
                    Toggle("Skip crossfade on consecutive album tracks", isOn: Binding(
                        get: { appState.preferences.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks },
                        set: { val in
                            appState.setSkipCrossfadeOnConsecutiveAlbumTracks(val)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                if let bypassReason = appState.crossfadeBypassExplanation {
                    SettingsCardDivider()
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                            .padding(.top, 1)
                        Text(bypassReason)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(palette.accentSoftFill.opacity(0.6))
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Pause fade")) {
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
                        .accessibilityValue("\(String(format: "%.0f", appState.preferences.pauseFadeMilliseconds)) milliseconds")
                        .frame(width: 190)

                        SettingsReadout(text: String(format: "%.0f ms", appState.preferences.pauseFadeMilliseconds), minWidth: 46)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Pause on disconnect"),
                    subtitle: String(localized: "Pause playback when headphones or a USB DAC are unplugged instead of switching to built-in speakers.")
                ) {
                    Toggle("Pause when audio output disconnects", isOn: Binding(
                        get: { appState.preferences.pauseOnOutputDeviceDisconnect },
                        set: { enabled in
                            appState.preferences.pauseOnOutputDeviceDisconnect = enabled
                            appState.playbackEngine.pauseOnOutputDeviceDisconnect = enabled
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
            }

            SettingsSectionCard(title: String(localized: "ReplayGain & DSP")) {
                SettingsRow(label: String(localized: "ReplayGain Mode")) {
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
                    .segmentsOrMenu()
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "ReplayGain preamp")) {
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
                        .accessibilityValue("\(shownNumber("%+.1f", appState.preferences.replayGain.preampDb)) decibels")
                        .frame(width: 190)

                        SettingsReadout(text: shownNumber("%+.1f dB", appState.preferences.replayGain.preampDb), minWidth: 54)
                    }
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Preamp without ReplayGain")) {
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
                        .accessibilityValue("\(shownNumber("%+.1f", appState.preferences.replayGain.nonReplayGainPreampDb)) decibels")
                        .frame(width: 190)

                        SettingsReadout(text: shownNumber("%+.1f dB", appState.preferences.replayGain.nonReplayGainPreampDb), minWidth: 54)
                    }
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Prevent Clipping (Peak Limiter)")) {
                    Toggle("Prevent clipping", isOn: Binding(
                        get: { appState.preferences.replayGain.preventClipping },
                        set: { prevent in
                            appState.preferences.replayGain.preventClipping = prevent
                            appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
                .disabled(isReplayGainOff)

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Equalizer & DSP")) {
                    Button("Open EQ & DSP Console…") {
                        appState.bringBrowserWindowToFront().navigate(to: .eqAndDSP)
                    }
                    .controlSize(.small)
                }
            }

            #if !MAC_APP_STORE
            SettingsSectionCard(
                title: String(localized: "Optional External FFmpeg"),
                footer: String(localized: "Optional. All 12 built-in formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE) decode natively in-process without FFmpeg. Choose a user-installed ffmpeg binary (such as /opt/homebrew/bin/ffmpeg) only if you need legacy formats like WMA or external format conversions.")
            ) {
                SettingsRow(label: String(localized: "Binary")) {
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
                                appState.showToast(String(localized: "FFmpeg Cleared"), detail: String(localized: "Cleared custom FFmpeg bookmark."))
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
        panel.title = String(localized: "Select External FFmpeg Binary")
        panel.prompt = String(localized: "Select")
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
            appState.showToast(String(localized: "FFmpeg Configured"), detail: resolved.lastPathComponent)
        } catch {
            ffmpegSelectionError = error.plainText
            appState.showToast(String(localized: "FFmpeg Selection Failed"), detail: error.plainText, isError: true)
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
    @State private var listenBrainzTokenDraft: String = ""
    @State private var discogsTokenDraft: String = ""
    @State private var hasEditedTokenDrafts: Bool = false
    @FocusState private var focusedLastFMField: LastFMField?
    @State private var lastObservedLastFMField: LastFMField?
    @State private var lastFMAuthToken: String = ""
    @State private var isExchangingToken: Bool = false
    @State private var isFlushingScrobbles: Bool = false
    @State private var credentialSaveTask: Task<Void, Never>? = nil
    @State private var hasPendingCredentialSave: Bool = false
    @State private var hasPendingDiscordAppIDSync: Bool = false

    private var hasUnsavedLastFMChanges: Bool {
        lastFMUsernameDraft != appState.preferences.lastFMUsername
            || lastFMAPIKeyDraft != appState.preferences.lastFMAPIKey
            || lastFMAPISecretDraft != appState.preferences.lastFMAPISecret
            || lastFMSessionKeyDraft != appState.preferences.lastFMSessionKey
    }

    @State private var discordConnected: Bool = false

    private var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private static let urlSchemeExamples: [(String, String)] = [
        ("sonokeep://controls/playpause", String(localized: "Toggle Play / Pause")),
        ("sonokeep://controls/next", String(localized: "Skip to Next Track")),
        ("sonokeep://search?q=flac", String(localized: "Search Library")),
        ("sonokeep://play?track=<UUID>", String(localized: "Play Track")),
        ("sonokeep://playlist/<UUID>", String(localized: "Open Playlist")),
        ("sonokeep://album?artist=Clara%20Vane&album=Quiet%20Harbor", String(localized: "Open Album"))
    ]

    var body: some View {
        SettingsPaneScaffold(pane: .integrations) {
            // MARK: Last.fm
            SettingsSectionCard(title: String(localized: "Last.fm")) {
                SettingsRow(label: String(localized: "Enable Scrobbling & Now Playing")) {
                    Toggle("Enable Last.fm scrobbling and Now Playing", isOn: Binding(
                        get: { appState.preferences.lastFMEnabled },
                        set: { val in
                            appState.preferences.lastFMEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Username")) {
                    TextField("Username", text: $lastFMUsernameDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .username)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "API Key")) {
                    TextField("API Key", text: $lastFMAPIKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .apiKey)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "API Secret")) {
                    SecureField("API Secret", text: $lastFMAPISecretDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .focused($focusedLastFMField, equals: .apiSecret)
                        .onSubmit { commitLastFMSettings() }
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Session Key")) {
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
                    label: String(localized: "Token Exchange"),
                    subtitle: String(localized: "After approving in your browser, paste the token from the redirect URL.")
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

                SettingsRow(label: String(localized: "Offline Queue")) {
                    HStack(spacing: 10) {
                        Text("\(appState.scrobbleQueue.count) pending")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        Button(isFlushingScrobbles ? "Flushing…" : "Flush Offline Queue") {
                            Task { await flushScrobbles() }
                        }
                        .controlSize(.small)
                        // With both services off nothing is sent, and the answer was a cheerful "Submitted 0".
                        .disabled(
                            isFlushingScrobbles || appState.scrobbleQueue.isEmpty
                                || !(appState.preferences.lastFMEnabled || appState.preferences.listenBrainzEnabled)
                        )
                    }
                }
            }

            // MARK: ListenBrainz
            SettingsSectionCard(title: String(localized: "ListenBrainz")) {
                SettingsRow(label: String(localized: "Enable ListenBrainz Submissions")) {
                    Toggle("Enable ListenBrainz submissions", isOn: Binding(
                        get: { appState.preferences.listenBrainzEnabled },
                        set: { val in
                            appState.preferences.listenBrainzEnabled = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "User Token")) {
                    SecureField("User Token", text: Binding(
                        get: { listenBrainzTokenDraft },
                        set: { value in
                            listenBrainzTokenDraft = value
                            hasEditedTokenDrafts = true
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
                SettingsSectionCard(title: String(localized: "Discord Rich Presence")) {
                    SettingsRow(label: String(localized: "Local IPC")) {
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
                            .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(label: String(localized: "Discord Application ID")) {
                        TextField(
                            "Discord Application ID",
                            text: Binding(
                                get: { appState.preferences.discordApplicationID },
                                set: { val in
                                    appState.preferences.discordApplicationID = val
                                    hasPendingDiscordAppIDSync = true
                                    scheduleDebouncedCredentialSave()
                                }
                            ),
                            prompt: Text(DiscordPresenceClient.defaultClientID)
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .frame(width: 240)
                        .onSubmit {
                            hasPendingDiscordAppIDSync = true
                            flushDebouncedCredentialSave()
                        }
                    }
                }
            }
            #endif

            // MARK: Discogs & MusicBrainz
            SettingsSectionCard(
                title: String(localized: "Discogs & MusicBrainz"),
                footer: String(localized: "MusicBrainz works without a key. Discogs needs a Personal Access Token, which is free.")
            ) {
                SettingsRow(label: String(localized: "Discogs Personal Access Token")) {
                    SecureField("Personal Access Token", text: Binding(
                        get: { discogsTokenDraft },
                        set: {
                            discogsTokenDraft = $0
                            hasEditedTokenDrafts = true
                            scheduleDebouncedCredentialSave()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit { flushDebouncedCredentialSave() }
                }
            }

            // MARK: Rip Verification
            SettingsSectionCard(title: String(localized: "Rip Verification")) {
                SettingsRow(
                    label: String(localized: "AccurateRip & Log Checking"),
                    subtitle: String(localized: "Opt-in AccurateRip verification and offline EAC/XLD log checking live in Library Health.")
                ) {
                    Button("Open in Library Health") {
                        appState.bringBrowserWindowToFront().navigate(to: .libraryHealth)
                    }
                    .controlSize(.small)
                }
            }

            // MARK: URL Scheme, Shortcuts & AppleScript
            SettingsSectionCard(title: String(localized: "URL Scheme, Shortcuts & AppleScript")) {
                SettingsRow(
                    label: String(localized: "Allow changes from external links"),
                    subtitle: String(localized: "Links from other apps can then also rate tracks. They can always control playback.")
                ) {
                    Toggle("Allow changes from external links", isOn: Binding(
                        get: { appState.preferences.allowExternalURLMutations },
                        set: { val in
                            appState.preferences.allowExternalURLMutations = val
                            appState.savePreferences()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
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
                                appState.showToast(String(localized: "Copied URL"), detail: route)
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

            // MARK: OpenSubsonic Bridge (Opt-In LAN Server & Remote Client)
            OpenSubsonicBridgeSettingsCard()

            // MARK: SonoKeep Remote (Opt-In iPhone/iPad Remote Control Server)
            RemoteControlSettingsCard()
        }
        .onAppear {
            loadKeychainCredentialsIfNeeded()
            syncLastFMDraftsFromPreferences()
            listenBrainzTokenDraft = appState.preferences.listenBrainzToken
            discogsTokenDraft = appState.preferences.discogsPersonalToken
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
        let shouldSyncDiscord = hasPendingDiscordAppIDSync
        guard hasPendingCredentialSave || shouldSyncDiscord else { return }
        hasPendingCredentialSave = false
        hasPendingDiscordAppIDSync = false
        if hasEditedTokenDrafts {
            hasEditedTokenDrafts = false
            if appState.preferences.listenBrainzToken != listenBrainzTokenDraft {
                appState.preferences.listenBrainzToken = listenBrainzTokenDraft
            }
            if appState.preferences.discogsPersonalToken != discogsTokenDraft {
                appState.preferences.discogsPersonalToken = discogsTokenDraft
            }
        }
        persistCredential(key: AppState.CredentialKey.listenBrainzToken, value: appState.preferences.listenBrainzToken)
        persistCredential(key: AppState.CredentialKey.discogsPersonalToken, value: appState.preferences.discogsPersonalToken)
        appState.savePreferences()
        #if !MAC_APP_STORE
        if shouldSyncDiscord && !isSandboxed {
            Task { @MainActor in
                await syncDiscordApplicationID()
            }
        }
        #endif
    }

    #if !MAC_APP_STORE
    private func syncDiscordApplicationID() async {
        let trimmed = appState.preferences.discordApplicationID.trimmingCharacters(in: .whitespacesAndNewlines)
        await appState.discordPresence.setApplicationID(trimmed.isEmpty ? nil : trimmed)
        if appState.preferences.discordPresenceEnabled {
            await applyDiscordToggle(true)
        } else {
            await refreshDiscordStatus()
        }
    }
    #endif

    // MARK: - Discord Helpers

    private var discordDotColor: Color {
        if !appState.preferences.discordPresenceEnabled {
            return palette.tertiaryInk.opacity(0.45)
        }
        return discordConnected ? palette.accent : SKTokens.cautionColor
    }

    private var discordStatusText: String {
        if !appState.preferences.discordPresenceEnabled {
            return String(localized: "Disabled")
        }
        return discordConnected ? String(localized: "Connected") : String(localized: "Waiting for Discord")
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
            appState.showToast(String(localized: "Last.fm Authorized"), detail: String(localized: "Session key saved for \(session.username)."))
        } catch {
            appState.showToast(String(localized: "Last.fm Token Exchange Failed"), detail: error.plainText, isError: true)
        }
    }

    private func flushScrobbles() async {
        isFlushingScrobbles = true
        defer { isFlushingScrobbles = false }
        let summary = await appState.scrobbleManager.flushQueue(forceRetry: true)
        appState.scrobbleQueue = (try? await appState.database.fetchScrobbleQueue()) ?? []
        if summary.failedCount > 0 {
            appState.showToast(
                String(localized: "Scrobble Queue Flushed"),
                detail: String(localized: "Submitted \(summary.submittedCount), failed \(summary.failedCount), \(summary.remainingQueueCount) remaining."),
                isError: true
            )
        } else {
            appState.showToast(
                String(localized: "Scrobble Queue Flushed"),
                detail: String(localized: "Submitted \(summary.submittedCount); \(summary.remainingQueueCount) remaining.")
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
    @State private var backups: [LibraryBackupFile] = []
    @State private var backupToRestore: LibraryBackupFile?
    @State private var isRestoringBackup = false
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
        return fileSizeText(bytes)
    }

    private var librarySizeSummary: String {
        let trackCount = appState.libraryStats.totalTracks
        let albumCount = appState.libraryStats.totalAlbums
        let tracksText = trackCount == 1 ? String(localized: "1 track") : String(localized: "\(trackCount) tracks")
        let albumsText = albumCount == 1 ? String(localized: "1 album") : String(localized: "\(albumCount) albums")
        if appState.isUsingInMemoryDatabase || dbFileURL == nil {
            return String(localized: "\(tracksText) · \(albumsText) · In memory")
        }
        if let sizeText = dbFileSizeFormatted {
            return "\(tracksText) · \(albumsText) · \(sizeText)"
        }
        return "\(tracksText) · \(albumsText)"
    }

    var body: some View {
        SettingsPaneScaffold(pane: .libraryAndBackups) {
            SettingsSectionCard(title: String(localized: "Library Database")) {
                SettingsRow(label: String(localized: "Active Library")) {
                    HStack(spacing: 8) {
                        Text(appState.activeLibraryEntry?.name ?? String(localized: "Main Library"))
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Button("Manage Libraries…") {
                            appState.bringFirstWindowToFront()
                            appState.openLibraryManager()
                        }
                        .controlSize(.small)
                    }
                }

                SettingsCardDivider()

                SettingsRow(label: String(localized: "Database Path")) {
                    HStack(spacing: 8) {
                        Text(dbFileURL?.path ?? String(localized: "In-Memory Database"))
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

                SettingsRow(label: String(localized: "Library Size")) {
                    Text(librarySizeSummary)
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            SettingsSectionCard(title: String(localized: "Automatic Backups")) {
                SettingsRow(label: String(localized: "Auto-Backup Interval")) {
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
                    .fixedSize()
                }

                SettingsCardDivider()

                // French and Spanish need more than the width of the page for the three.
                RowOrStack(spacing: 8) {
                    Button(isBackingUp ? "Creating Backup…" : "Create Backup Now") {
                        Task { await runManualBackup() }
                    }
                    .controlSize(.small)
                    .disabled(isBackingUp)

                    Menu("Open Backup") {
                        ForEach(backups) { backup in
                            Button("\(backup.date.formatted(date: .abbreviated, time: .shortened)) · \(fileSizeText(backup.size))") {
                                backupToRestore = backup
                            }
                        }
                        if !backups.isEmpty { Divider() }
                        Button("Choose File…") { chooseBackupFile() }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isRestoringBackup)

                    Button("Show Backups in Finder") {
                        let folder = appState.libraryBackupsFolder
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let status = backupStatus {
                    SettingsCardDivider()
                    inlineStatusRow(status)
                }
            }
            .task(id: appState.activeLibraryDirectory) { backups = await appState.libraryBackups() }
            .alert(
                "Open the backup from \((backupToRestore?.date ?? Date()).formatted(date: .long, time: .shortened))?",
                isPresented: Binding(get: { backupToRestore != nil }, set: { if !$0 { backupToRestore = nil } }),
                presenting: backupToRestore
            ) { backup in
                Button("Open Backup") { Task { await openBackup(backup) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The backup opens as its own library. Your current library stays as it is, and you can go back to it with Manage Libraries. Your music files are not changed.")
            }

            SettingsSectionCard(title: String(localized: "Maintenance")) {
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
                title: String(localized: "Library Export"),
                footer: String(localized: "Exports track metadata, multi-value tags, ReplayGain values, ratings, play counts, and local album notes.")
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

            SettingsSectionCard(title: String(localized: "Portable Setup & Shareable Skins")) {
                SettingsRow(
                    label: String(localized: "Workstation Setup (.sksetup)"),
                    subtitle: String(localized: "Back up or move themes, layouts, smart playlists, virtual tags, and shortcuts in one credential-free file.")
                ) {
                    SettingsRowButtons {
                        Button("Export .sksetup…") {
                            appState.presentExportPortableSetupPanel()
                        }
                        .controlSize(.small)

                        Button("Import .sksetup…") {
                            appState.presentImportPortableSetupPanel()
                        }
                        .controlSize(.small)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Shareable Skin (.sktheme)"),
                    subtitle: String(localized: "Export or import custom Studio themes for sharing with the SonoKeep community.")
                ) {
                    HStack(spacing: 8) {
                        Button("Export Skin…") {
                            appState.presentExportShareableSkinPanel()
                        }
                        .controlSize(.small)

                        Button("Import Skin…") {
                            appState.presentImportShareableSkinPanel()
                        }
                        .controlSize(.small)
                    }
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

    private func chooseBackupFile() {
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Open Backup"), allowedExtensions: ["sqlite"], initialURL: appState.libraryBackupsFolder
        ) else { return }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        backupToRestore = LibraryBackupFile(url: url, date: values?.creationDate ?? Date(), size: Int64(values?.fileSize ?? 0))
    }

    private func openBackup(_ backup: LibraryBackupFile) async {
        isRestoringBackup = true
        defer { isRestoringBackup = false }
        let outcome = await appState.restoreLibraryBackup(from: backup.url)
        backupStatus = outcome.succeeded
            ? (true, String(localized: "Opened \(outcome.activeLibrary.name)."))
            : (false, outcome.errorMessage ?? String(localized: "Could not open the backup."))
        backups = await appState.libraryBackups()
    }

    private func runManualBackup() async {
        isBackingUp = true
        defer { isBackingUp = false }
        let saved = await appState.createDatabaseBackup()
        backups = await appState.libraryBackups()
        if saved {
            let time = Date().formatted(date: .omitted, time: .shortened)
            backupStatus = (true, String(localized: "Backup created at \(time)."))
        } else if appState.isUsingInMemoryDatabase {
            backupStatus = (false, String(localized: "Backup unavailable in temporary in-memory database mode."))
        } else {
            backupStatus = (false, String(localized: "Backup Failed"))
        }
    }

    private func runIntegrityCheck() async {
        isCheckingIntegrity = true
        defer { isCheckingIntegrity = false }
        do {
            let ok = try await appState.database.checkIntegrity(full: true)
            let time = Date().formatted(date: .omitted, time: .shortened)
            if ok {
                maintenanceStatus = (true, String(localized: "Library integrity check passed at \(time)."))
                appState.showToast(String(localized: "Library Integrity OK"), detail: String(localized: "All tables and indexes verified."))
            } else {
                maintenanceStatus = (false, String(localized: "Integrity check reported inconsistencies at \(time)."))
                appState.showToast(String(localized: "Library Integrity Warning"), detail: String(localized: "Inconsistencies found."), isError: true)
            }
        } catch {
            maintenanceStatus = (false, String(localized: "Integrity check failed: \(error.plainText)"))
        }
    }

    private func runOptimizeDatabase() async {
        isOptimizing = true
        defer { isOptimizing = false }
        let time = Date().formatted(date: .omitted, time: .shortened)
        do {
            try await appState.database.checkpointWAL()
            try await appState.database.vacuum()
            maintenanceStatus = (true, String(localized: "Database optimized at \(time)."))
            appState.showToast(String(localized: "Database Optimized"), detail: String(localized: "Compacted library storage."))
        } catch {
            maintenanceStatus = (false, String(localized: "Optimization failed: \(error.plainText)"))
            appState.showToast(String(localized: "Optimization Failed"), detail: error.plainText, isError: true)
        }
    }

    private func exportLibrary(format: ExportFormat) {
        let asJSON = (format == .json)
        let panel = NSSavePanel()
        panel.title = asJSON ? String(localized: "Export SonoKeep Library as JSON") : String(localized: "Export SonoKeep Library as CSV")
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
                exportStatus = (true, String(localized: "Exported \(dest.lastPathComponent) at \(time)."))
                appState.showToast(String(localized: "Library Exported"), detail: dest.lastPathComponent)
            } catch {
                exportStatus = (false, String(localized: "Export failed: \(error.plainText)"))
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    private func exportAlbumNotesMarkdown() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Album Notes as Markdown")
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
                exportStatus = (true, String(localized: "Exported \(dest.lastPathComponent) at \(time)."))
                appState.showToast(String(localized: "Album Notes Exported"), detail: dest.lastPathComponent)
            } catch {
                exportStatus = (false, String(localized: "Export failed: \(error.plainText)"))
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }
}

// MARK: - Pane 8: About & Charter

private struct AboutAndCharterSettingsPane: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    #if !MAC_APP_STORE
    @State private var isCheckingUpdates: Bool = false
    @State private var updateStatusText: String? = nil
    @State private var updateReleaseURL: URL? = nil
    #endif

    private var shortAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    }

    private var appVersionLabel: String {
        let shortVersion = shortAppVersion
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: String(localized: "CFBundleVersion")) as? String
        if let buildNumber, !buildNumber.isEmpty, buildNumber != shortVersion {
            return String(localized: "Version \(shortVersion) (Build \(buildNumber))")
        }
        return String(localized: "Version \(shortVersion)")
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
            title: String(localized: "No account required"),
            detail: String(localized: "Your library and playback work offline.")
        ),
        CharterItem(
            id: "telemetry",
            symbol: "hand.raised",
            title: String(localized: "No analytics"),
            detail: String(localized: "You choose when to sync to a device, look up metadata, or share listening activity with a service.")
        ),
        CharterItem(
            id: "subscriptions",
            symbol: "checkmark.seal",
            title: String(localized: "No subscription"),
            detail: String(localized: "Playback, library tools, and device sync are included.")
        ),
        CharterItem(
            id: "files",
            symbol: "lock.doc",
            title: String(localized: "Your files stay in place by default"),
            detail: String(localized: "Library Only keeps edits in SonoKeep. If you turn on file writing, SonoKeep saves a snapshot before changing tags.")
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

                #if !MAC_APP_STORE
                VStack(alignment: .trailing, spacing: 4) {
                    Button(isCheckingUpdates ? "Checking…" : "Check for Updates…") {
                        checkForUpdates()
                    }
                    .controlSize(.small)
                    .disabled(isCheckingUpdates)

                    if let status = updateStatusText {
                        if let url = updateReleaseURL {
                            Link(status, destination: url)
                                .font(.caption2)
                        } else {
                            Text(status)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
                #endif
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
            SettingsSectionCard(title: String(localized: "Your Music Stays Yours")) {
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

            #if MAC_APP_STORE
            StudioPassSettingsCard()
            #endif

            // Open Source & GitHub
            SettingsSectionCard(
                title: String(localized: "Open Source"),
                footer: String(localized: "Licensed under the Apache License 2.0.")
            ) {
                SettingsRow(
                    label: String(localized: "GitHub Repository"),
                    subtitle: "github.com/yashashwi-s/sonokeep"
                ) {
                    Button {
                        if let url = URL(string: "https://github.com/yashashwi-s/sonokeep") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Star on GitHub", systemImage: "star")
                    }
                    .buttonStyle(StudioPrimaryButton())
                    .controlSize(.small)
                    .help("Open the SonoKeep repository on GitHub")
                }

                SettingsCardDivider()

                Text(verbatim: ThirdPartyNotices.autoEq)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
        }
    }

    #if !MAC_APP_STORE
    private func checkForUpdates() {
        isCheckingUpdates = true
        updateStatusText = nil
        updateReleaseURL = nil
        let current = shortAppVersion
        Task {
            defer { isCheckingUpdates = false }
            do {
                let res = try await UpdateCheckerService.checkLatestRelease(currentVersion: current)
                if res.isUpdateAvailable {
                    updateStatusText = String(localized: "Update available: v\(res.latestVersion) ↗")
                    updateReleaseURL = res.releaseURL
                } else {
                    updateStatusText = String(localized: "You’re up to date (v\(current)).")
                }
            } catch {
                updateStatusText = String(localized: "Update check failed.")
            }
        }
    }
    #endif
}
