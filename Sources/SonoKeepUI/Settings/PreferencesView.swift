import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations

/// Native macOS 6-tab System Settings-style Preferences window for SonoKeep.
public struct PreferencesView: View {
    @EnvironmentObject private var appState: AppState

    public init() {}

    public var body: some View {
        TabView {
            GeneralSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 380, idealHeight: 440)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            AppearanceSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 460, idealHeight: 540)
                .tabItem {
                    Label("Appearance", systemImage: "paintbrush")
                }

            SourcesSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 440, idealHeight: 500)
                .tabItem {
                    Label("Sources", systemImage: "folder")
                }

            AudioSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 420, idealHeight: 500)
                .tabItem {
                    Label("Audio", systemImage: "speaker.wave.2")
                }

            IntegrationsSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 440, idealHeight: 540)
                .tabItem {
                    Label("Integrations", systemImage: "network")
                }

            LibraryAndBackupsSettingsTab()
                .environmentObject(appState)
                .frame(minHeight: 380, idealHeight: 440)
                .tabItem {
                    Label("Library & Backups", systemImage: "externaldrive")
                }
        }
        .frame(width: 680)
    }
}

// MARK: - Tab 1: General

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @State private var isReindexingSpotlight: Bool = false

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Remember position for tracks longer than", selection: Binding(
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
            }

            Section("File Safety & Tag Writing") {
                Picker("Tag Write Policy", selection: Binding(
                    get: { appState.preferences.tagWritePolicy },
                    set: { policy in
                        appState.preferences.tagWritePolicy = policy
                        appState.savePreferences()
                    }
                )) {
                    Text("Library Only").tag(TagWritePolicy.neverModifyFiles)
                    Text("Safe Tag Writing").tag(TagWritePolicy.canWriteTags)
                }

                Text(
                    appState.preferences.tagWritePolicy == .neverModifyFiles
                        ? "Audio files on disk remain untouched. Edits are stored only in SonoKeep's SQLite library."
                        : "Tag edits write atomically to files and store pre-edit rollback snapshots."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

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
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                Toggle("Write Ratings & Play Counts to Audio File Tags", isOn: Binding(
                    get: { appState.preferences.writeRatingsAndPlayCountsToTags },
                    set: { val in
                        appState.preferences.writeRatingsAndPlayCountsToTags = val
                        appState.savePreferences()
                    }
                ))
                .disabled(appState.preferences.tagWritePolicy == .neverModifyFiles)

                Toggle("Confirm before removing tracks from Library", isOn: Binding(
                    get: { appState.preferences.confirmBeforeRemovingFromLibrary },
                    set: { val in
                        appState.preferences.confirmBeforeRemovingFromLibrary = val
                        appState.savePreferences()
                    }
                ))
            }

            Section("macOS Integration") {
                Toggle("Show Menu-Bar Mini Player", isOn: Binding(
                    get: { appState.preferences.menuBarMiniPlayerEnabled },
                    set: { val in
                        appState.preferences.menuBarMiniPlayerEnabled = val
                        appState.savePreferences()
                    }
                ))

                LabeledContent("Spotlight Index") {
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { appState.preferences.spotlightIndexingEnabled },
                            set: { val in
                                appState.preferences.spotlightIndexingEnabled = val
                                appState.savePreferences()
                                if !val {
                                    Task { try? await appState.spotlightIndexer.deleteAllIndexedTracks() }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)

                        Button(isReindexingSpotlight ? "Indexing…" : "Reindex Now") {
                            Task {
                                isReindexingSpotlight = true
                                defer { isReindexingSpotlight = false }
                                do {
                                    // Audit #1: Fetch from SQLite when virtualized so Reindex Now never indexes 0 tracks.
                                    let tracksToIndex: [Track]
                                    if appState.allTracks.isEmpty && appState.isVirtualizedLibraryMode {
                                        tracksToIndex = try await appState.database.fetchAllTracks(limit: nil, offset: 0)
                                    } else {
                                        tracksToIndex = appState.allTracks
                                    }
                                    try await appState.spotlightIndexer.indexTracks(tracksToIndex)
                                    appState.showToast("Spotlight Updated", detail: "Indexed \(tracksToIndex.count) tracks")
                                } catch {
                                    appState.showToast("Spotlight Error", detail: error.localizedDescription, isError: true)
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(!appState.preferences.spotlightIndexingEnabled || isReindexingSpotlight)
                    }
                }
            }

            Section("Artwork & Library Health") {
                LabeledContent("Low-Res Artwork Threshold") {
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
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Setup") {
                HStack(spacing: 10) {
                    Button("Open Setup Assistant…") {
                        appState.activeSheet = .onboarding
                    }

                    Button {
                        Task { await appState.loadDemoLibrary() }
                    } label: {
                        if appState.isScanning {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Loading Sample Library…")
                            }
                        } else {
                            Text("Load Sample Library")
                        }
                    }
                    .disabled(appState.isScanning)
                }
            }

            Section("Open Source") {
                LabeledContent("GitHub Repository") {
                    Button {
                        if let url = URL(string: "https://github.com/yashashwi-s/sonokeep") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Star on GitHub", systemImage: "star")
                    }
                    .help("Open SonoKeep's GitHub repository to leave a star")
                }

                Text("SonoKeep is open source under the Apache-2.0 license. Starring the repository helps other Mac listeners find it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Tab 2: Appearance & Customise

private struct AppearanceSettingsTab: View {
    @EnvironmentObject private var appState: AppState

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

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Surface", selection: Binding(
                    get: { appState.preferences.themePreset },
                    set: { appState.setThemePreset($0) }
                )) {
                    ForEach(SKThemePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                LabeledContent("Accent") {
                    HStack(spacing: 10) {
                        ForEach(SKAccentColor.allCases) { accent in
                            accentSwatchButton(accent)
                        }
                    }
                }

                Picker("Text Size", selection: Binding(
                    get: { appState.preferences.textSize },
                    set: { appState.setTextSize($0) }
                )) {
                    ForEach(SKTextSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Row Density", selection: Binding(
                    get: { appState.preferences.rowDensity },
                    set: { appState.setRowDensity($0) }
                )) {
                    ForEach(SKRowDensity.allCases) { density in
                        Text(density.displayName).tag(density)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("Scales track table, column browser, sidebar, and queue row cadence independently of text size.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to Default") {
                        appState.resetAppearanceToDefault()
                    }
                    .controlSize(.small)
                    .disabled(
                        appState.preferences.themePreset == .studio
                        && appState.preferences.accentColor == .system
                        && appState.preferences.textSize == .standard
                        && appState.preferences.rowDensity == .standard
                    )
                }
            }

            Section("Sidebar") {
                let orderedSections = sidebarConfig.orderedSections()
                ForEach(orderedSections) { section in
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
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 10) {
                    Button("Customize Sidebar…") {
                        showSidebarSheet = true
                    }
                    Spacer()
                    Button("Reset Sidebar to Default") {
                        appState.resetSidebarToDefault()
                    }
                    .controlSize(.small)
                    .disabled(sidebarConfig.isDefault)
                }
            }

            Section("Layouts") {
                ForEach(builtInLayouts) { layout in
                    let isActive = (appState.effectiveActiveLayoutID == layout.id)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(layout.name)
                                    .fontWeight(isActive ? .semibold : .regular)
                                if let kind = layout.builtInKind {
                                    Text("⌃⌘\(kind.shortcutDigit)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                if layout.isModifiedFromDefault {
                                    Text("Modified")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(layout.summaryDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                }

                if !savedUserLayouts.isEmpty {
                    ForEach(savedUserLayouts) { layout in
                        let isActive = (appState.effectiveActiveLayoutID == layout.id)
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(layout.name)
                                    .fontWeight(isActive ? .semibold : .regular)
                                Text(layout.summaryDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("Apply") {
                                appState.applyLayout(layout)
                            }
                            .controlSize(.small)
                            .disabled(isActive)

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
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("Save Current Layout…") {
                        saveLayoutNameDraft = ""
                        showSaveLayoutPrompt = true
                    }
                    Button("Manage Layouts…") {
                        showManageLayoutsSheet = true
                    }
                    Spacer()
                }
            }

            Section("Table Columns") {
                HStack(spacing: 10) {
                    Text("Columns are stored per layout (active: \(appState.activeLayout.name)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Configure Columns…") {
                        showColumnsSheet = true
                    }
                    Button("Reset to Default") {
                        appState.resetActiveLayoutColumnsToDefault()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showSidebarSheet) {
            SidebarCustomizationSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $showColumnsSheet) {
            ColumnConfigSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $showManageLayoutsSheet) {
            ManageLayoutsSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $showSaveLayoutPrompt) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Save Current Layout")
                    .font(.headline)
                TextField("Layout name", text: $saveLayoutNameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { showSaveLayoutPrompt = false }
                    Button("Save") {
                        let name = saveLayoutNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        showSaveLayoutPrompt = false
                        if !name.isEmpty {
                            Task { _ = await appState.saveCurrentAsLayout(name: name) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saveLayoutNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 320)
        }
        .sheet(item: $renamingLayout) { layout in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename Layout")
                    .font(.headline)
                TextField("Layout name", text: $renameLayoutDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { renamingLayout = nil }
                    Button("Rename") {
                        let name = renameLayoutDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        renamingLayout = nil
                        if !name.isEmpty {
                            Task { await appState.renameLayout(id: layout.id, to: name) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameLayoutDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 320)
        }
        .confirmationDialog(
            "Delete Layout “\(layoutPendingDelete?.name ?? "")”?",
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

    private func accentSwatchButton(_ accent: SKAccentColor) -> some View {
        let isSelected = (appState.preferences.accentColor == accent)
        let fill = SKTokens.accentFillColor(for: accent)
        return Button {
            appState.setAccentColor(accent)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(fill)
                        .frame(width: 20, height: 20)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(isSelected ? 0.55 : 0.18), lineWidth: isSelected ? 1.5 : 0.5)
                        )
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                Text(accent.displayName)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accent.displayName) accent")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

// MARK: - Tab 3: Sources

private struct SourcesSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    @State private var selectedSourceID: UUID? = nil
    @State private var draftSource: LibrarySource? = nil
    @State private var trackCountBySourceID: [UUID: Int] = [:]
    @State private var includePatternsText: String = ""
    @State private var excludePatternsText: String = ""
    @State private var restrictFormats: Bool = false
    @State private var selectedFormats: Set<AudioFormat> = []
    @State private var minBitrateEnabled: Bool = false
    @State private var minBitrateKbps: Int = 192
    @State private var sourcePendingRemoval: LibrarySource? = nil
    @State private var isLoadingDraft: Bool = false
    @State private var hasPendingDraftChanges: Bool = false
    @State private var sourceSaveTask: Task<Void, Never>? = nil

    private let selectableFormats: [AudioFormat] = AudioFormat.allCases.filter { $0 != .unknown }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Music Folders")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        chooseAndAddFolder()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add Folder…")
                    .accessibilityLabel("Add music folder")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if appState.sources.isEmpty {
                    VStack(spacing: 6) {
                        Text("No Folders Added")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Add local folders, external drives, or network volumes.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                        Button("Add Folder…") {
                            chooseAndAddFolder()
                        }
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(appState.sources, selection: $selectedSourceID) { source in
                        sourceListRow(source)
                            .tag(source.id)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 215, idealWidth: 235, maxWidth: 265)

            Group {
                if let draft = draftSource {
                    sourceEditorForm(draft)
                } else {
                    Text("Select a source folder to configure scan and watch settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            recomputeTrackCounts()
            if selectedSourceID == nil {
                selectedSourceID = appState.sources.first?.id
            }
            loadDraftForSelection()
        }
        .onChange(of: selectedSourceID) { _, _ in
            flushPendingSourceDraft()
            loadDraftForSelection()
        }
        .onChange(of: appState.sources) { _, newSources in
            recomputeTrackCounts()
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
        .onChange(of: appState.allTracks.count) { _, _ in
            recomputeTrackCounts()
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
                Button("Remove Source & Delete From Library", role: .destructive) {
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

    private func sourceListRow(_ source: LibrarySource) -> some View {
        let trackCount = trackCountBySourceID[source.id] ?? 0
        return HStack(spacing: 8) {
            Circle()
                .fill(source.isOnline ? Color.primary : SKTokens.cautionColor)
                .frame(width: 6, height: 6)
                .help(source.isOnline ? "Online" : "Offline")

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(source.name)
                        .font(.subheadline)
                        .lineLimit(1)
                    if source.isInbox {
                        Text("Inbox")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                            )
                    }
                    if source.isExternal {
                        Image(systemName: "externaldrive")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if source.isNetwork {
                        Image(systemName: "server.rack")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(source.isOnline ? "Online" : "Offline") · \(trackCount) tracks")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func sourceEditorForm(_ source: LibrarySource) -> some View {
        Form {
            Section("Source") {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(source.isOnline ? Color.primary : SKTokens.cautionColor)
                            .frame(width: 6, height: 6)
                        Text(source.isOnline ? "✓ Online" : "Offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Location") {
                    Text(source.rootPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }

                if let lastScan = source.lastScanDate {
                    LabeledContent("Last Scan") {
                        Text(lastScan.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button("Scan Now") {
                        Task { await appState.scanSource(source) }
                    }
                    .controlSize(.small)
                    .disabled(appState.isScanning)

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
            }

            Section("Organization & Watching") {
                Picker("Organization Mode", selection: Binding(
                    get: { draftSource?.managementMode ?? .nonDestructive },
                    set: {
                        draftSource?.managementMode = $0
                        scheduleSourceSave(immediate: true)
                    }
                )) {
                    Text("Non-Destructive (Keep Paths)").tag(SourceManagementMode.nonDestructive)
                    Text("Managed (Organize by Pattern)").tag(SourceManagementMode.managed)
                }

                if draftSource?.managementMode == .managed {
                    TextField(
                        "Folder Pattern",
                        text: Binding(
                            get: { draftSource?.managedPattern ?? "" },
                            set: {
                                draftSource?.managedPattern = $0
                                scheduleSourceSave(immediate: false)
                            }
                        ),
                        prompt: Text("%albumartist%/%year% - %album%/%disc%-%track:02d% %title%")
                    )
                    .font(.caption.monospaced())
                    .onSubmit { scheduleSourceSave(immediate: true) }
                }

                Toggle("Watch Folder Automatically", isOn: Binding(
                    get: { draftSource?.watchEnabled ?? true },
                    set: {
                        draftSource?.watchEnabled = $0
                        scheduleSourceSave(immediate: true)
                    }
                ))

                Toggle("Inbox / Staging Folder", isOn: Binding(
                    get: { draftSource?.isInbox ?? false },
                    set: {
                        draftSource?.isInbox = $0
                        scheduleSourceSave(immediate: true)
                    }
                ))
            }

            Section("Scan Filters") {
                TextField("File Patterns", text: $includePatternsText, prompt: Text("Blank = all audio files"))
                    .font(.caption.monospaced())
                    .onChange(of: includePatternsText) { _, _ in scheduleSourceSave(immediate: false) }
                    .onSubmit { scheduleSourceSave(immediate: true) }

                TextField("Exclude Globs", text: $excludePatternsText, prompt: Text("e.g. */.Trashes/*, */._*"))
                    .font(.caption.monospaced())
                    .onChange(of: excludePatternsText) { _, _ in scheduleSourceSave(immediate: false) }
                    .onSubmit { scheduleSourceSave(immediate: true) }

                Toggle("Ignore Hidden Files", isOn: Binding(
                    get: { draftSource?.filter.ignoreHiddenFiles ?? true },
                    set: {
                        draftSource?.filter.ignoreHiddenFiles = $0
                        scheduleSourceSave(immediate: true)
                    }
                ))

                Toggle("Follow Symbolic Links", isOn: Binding(
                    get: { draftSource?.filter.followSymlinks ?? false },
                    set: {
                        draftSource?.filter.followSymlinks = $0
                        scheduleSourceSave(immediate: true)
                    }
                ))

                Toggle("Minimum Bitrate Filter", isOn: $minBitrateEnabled)
                    .onChange(of: minBitrateEnabled) { _, _ in scheduleSourceSave(immediate: true) }

                if minBitrateEnabled {
                    LabeledContent("Minimum Bitrate") {
                        Stepper(value: $minBitrateKbps, in: 64...1411, step: 32) {
                            Text("\(minBitrateKbps) kbps")
                                .font(.caption.monospacedDigit())
                        }
                        .onChange(of: minBitrateKbps) { _, _ in scheduleSourceSave(immediate: true) }
                    }
                }

                Toggle("Restrict Audio Formats", isOn: $restrictFormats)
                    .onChange(of: restrictFormats) { _, _ in scheduleSourceSave(immediate: true) }

                if restrictFormats {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], alignment: .leading, spacing: 5) {
                        ForEach(selectableFormats, id: \.self) { fmt in
                            Toggle(fmt.displayName, isOn: Binding(
                                get: { selectedFormats.contains(fmt) },
                                set: { included in
                                    if included { selectedFormats.insert(fmt) } else { selectedFormats.remove(fmt) }
                                    scheduleSourceSave(immediate: true)
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func recomputeTrackCounts() {
        var counts: [UUID: Int] = [:]
        for track in appState.allTracks {
            if let sid = track.sourceID {
                counts[sid, default: 0] += 1
            }
        }
        trackCountBySourceID = counts
    }

    private func loadDraftForSelection() {
        isLoadingDraft = true
        hasPendingDraftChanges = false
        defer { isLoadingDraft = false }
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
        guard !isLoadingDraft else { return }
        sourceSaveTask?.cancel()
        guard let snapshot = snapshotCurrentDraft() else { return }
        hasPendingDraftChanges = true
        if immediate {
            hasPendingDraftChanges = false
            sourceSaveTask = Task { await persistSource(snapshot) }
        } else {
            sourceSaveTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                hasPendingDraftChanges = false
                await persistSource(snapshot)
            }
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
            try await appState.database.upsertSource(updated)
            appState.sources = try await appState.database.fetchSources()
            appState.recomputeDisplayedTracks()
            if updated.watchEnabled && updated.isOnline {
                try? appState.folderWatcher.startWatching(source: updated)
            } else {
                appState.folderWatcher.stopWatching(sourceID: updated.id)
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
            selectedSourceID = appState.sources.last?.id
        }
    }
}

// MARK: - Tab 3: Audio

private struct AudioSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    #if !MAC_APP_STORE
    @State private var customFFmpegPath: String? = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL?.path
    @State private var ffmpegSelectionError: String? = nil
    #endif

    var body: some View {
        Form {
            Section("Output Devices & Hardware") {
                AudioDevicePickerView(embedded: true)
                    .environmentObject(appState)
            }

            Section("Playback Transitions") {
                LabeledContent("Crossfade") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.crossfadeSeconds },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.crossfadeSeconds = snapped
                                    appState.playbackEngine.crossfadeSeconds = snapped
                                }
                            ),
                            in: 0.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { appState.savePreferences() }
                            }
                        )
                        .frame(width: 190)

                        Text(appState.preferences.crossfadeSeconds <= 0.05 ? "Off" : String(format: "%.1f s", appState.preferences.crossfadeSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                LabeledContent("Smooth Pause Fade") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.pauseFadeMilliseconds },
                                set: { val in
                                    let snapped = (val / 5.0).rounded() * 5.0
                                    appState.preferences.pauseFadeMilliseconds = snapped
                                    appState.playbackEngine.pauseFadeMilliseconds = snapped
                                }
                            ),
                            in: 0.0...250.0,
                            step: 5.0,
                            onEditingChanged: { editing in
                                if !editing { appState.savePreferences() }
                            }
                        )
                        .frame(width: 190)

                        Text(String(format: "%.0f ms", appState.preferences.pauseFadeMilliseconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }

            Section("ReplayGain") {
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
                .pickerStyle(.segmented)

                LabeledContent("RG Preamp") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.replayGain.preampDb },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.replayGain.preampDb = snapped
                                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                                }
                            ),
                            in: -12.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { appState.savePreferences() }
                            }
                        )
                        .frame(width: 190)

                        Text(String(format: "%+.1f dB", appState.preferences.replayGain.preampDb))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }

                LabeledContent("Non-RG Preamp") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.replayGain.nonReplayGainPreampDb },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.replayGain.nonReplayGainPreampDb = snapped
                                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                                }
                            ),
                            in: -12.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { appState.savePreferences() }
                            }
                        )
                        .frame(width: 190)

                        Text(String(format: "%+.1f dB", appState.preferences.replayGain.nonReplayGainPreampDb))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }

                Toggle("Prevent Clipping (Peak Limiter)", isOn: Binding(
                    get: { appState.preferences.replayGain.preventClipping },
                    set: { prevent in
                        appState.preferences.replayGain.preventClipping = prevent
                        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                        appState.savePreferences()
                    }
                ))

                LabeledContent("Equalizer & DSP") {
                    Button("Open EQ & DSP Console…") {
                        appState.destination = .eqAndDSP
                        appState.openOrFrontBrowserWindow()
                    }
                    .controlSize(.small)
                }
            }

            #if !MAC_APP_STORE
            Section("Optional External FFmpeg") {
                LabeledContent("Binary") {
                    HStack(spacing: 8) {
                        if let path = customFFmpegPath {
                            Text(path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if let detected = ExternalToolLocator.ffmpegURL {
                            Text("System (\(detected.path))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Not Configured")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                    Text(ffmpegSelectionError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Text("Optional. All 12 built-in formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE) decode natively in-process without FFmpeg. Choose a user-installed ffmpeg binary (such as /opt/homebrew/bin/ffmpeg) only if you need legacy formats like WMA or external format conversions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif
        }
        .formStyle(.grouped)
        #if !MAC_APP_STORE
        .onAppear {
            customFFmpegPath = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL?.path
        }
        #endif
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

// MARK: - Tab 4: Integrations

private struct IntegrationsSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    // Last.fm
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

    private var hasUnsavedLastFMChanges: Bool {
        lastFMUsernameDraft != appState.preferences.lastFMUsername
            || lastFMAPIKeyDraft != appState.preferences.lastFMAPIKey
            || lastFMAPISecretDraft != appState.preferences.lastFMAPISecret
            || lastFMSessionKeyDraft != appState.preferences.lastFMSessionKey
    }

    // Discord
    @State private var discordConnected: Bool = false

    // Global Hotkeys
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
        Form {
            // MARK: Last.fm
            Section("Last.fm") {
                Toggle("Enable Scrobbling & Now Playing", isOn: Binding(
                    get: { appState.preferences.lastFMEnabled },
                    set: { val in
                        appState.preferences.lastFMEnabled = val
                        appState.savePreferences()
                    }
                ))

                TextField("Username", text: $lastFMUsernameDraft)
                    .focused($focusedLastFMField, equals: .username)
                    .onSubmit { commitLastFMSettings() }

                TextField("API Key", text: $lastFMAPIKeyDraft)
                    .focused($focusedLastFMField, equals: .apiKey)
                    .onSubmit { commitLastFMSettings() }

                SecureField("API Secret", text: $lastFMAPISecretDraft)
                    .focused($focusedLastFMField, equals: .apiSecret)
                    .onSubmit { commitLastFMSettings() }

                SecureField("Session Key", text: $lastFMSessionKeyDraft)
                    .focused($focusedLastFMField, equals: .sessionKey)
                    .onSubmit { commitLastFMSettings() }

                if hasUnsavedLastFMChanges {
                    HStack {
                        Text("Unsaved Last.fm credential changes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save") {
                            commitLastFMSettings()
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent("Token Exchange") {
                    HStack(spacing: 6) {
                        TextField("Auth Token", text: $lastFMAuthToken)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 120)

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

                LabeledContent("Offline Queue") {
                    HStack(spacing: 10) {
                        Text("\(appState.scrobbleQueue.count) pending")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button(isFlushingScrobbles ? "Flushing…" : "Flush Offline Queue") {
                            Task { await flushScrobbles() }
                        }
                        .controlSize(.small)
                        .disabled(isFlushingScrobbles)
                    }
                }
            }

            // MARK: ListenBrainz
            Section("ListenBrainz") {
                Toggle("Enable ListenBrainz Submissions", isOn: Binding(
                    get: { appState.preferences.listenBrainzEnabled },
                    set: { val in
                        appState.preferences.listenBrainzEnabled = val
                        appState.savePreferences()
                    }
                ))

                SecureField("User Token", text: Binding(
                    get: { appState.preferences.listenBrainzToken },
                    set: { value in
                        appState.preferences.listenBrainzToken = value
                        persistCredential(key: AppState.CredentialKey.listenBrainzToken, value: value)
                        appState.savePreferences()
                    }
                ))
            }

            #if !MAC_APP_STORE
            // MARK: Discord Rich Presence (hidden in App Sandbox and Mac App Store builds)
            if !isSandboxed {
                Section("Discord Rich Presence") {
                    LabeledContent("Local IPC") {
                        HStack(spacing: 10) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(discordDotColor)
                                    .frame(width: 6, height: 6)
                                Text(discordStatusText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Toggle("", isOn: Binding(
                                get: { appState.preferences.discordPresenceEnabled },
                                set: { enabled in
                                    appState.preferences.discordPresenceEnabled = enabled
                                    Task {
                                        await applyDiscordToggle(enabled)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }

                    TextField(
                        "Discord Application ID",
                        text: Binding(
                            get: { appState.preferences.discordApplicationID },
                            set: { val in
                                appState.preferences.discordApplicationID = val
                                appState.savePreferences()
                            }
                        ),
                        prompt: Text(DiscordPresenceClient.defaultClientID)
                    )
                    .font(.caption.monospaced())
                }
            }
            #endif

            // MARK: Discogs Lookup
            Section("Discogs") {
                SecureField("Personal Access Token", text: Binding(
                    get: { appState.preferences.discogsPersonalToken },
                    set: {
                        appState.preferences.discogsPersonalToken = $0
                        appState.savePreferences()
                    }
                ))
            }

            // MARK: Global Hotkeys
            Section("Global Hotkeys") {
                Toggle("Enable Global Hotkeys", isOn: Binding(
                    get: { appState.preferences.globalHotkeysEnabled },
                    set: { val in
                        if !val {
                            stopRecordingHotkey()
                        }
                        appState.preferences.globalHotkeysEnabled = val
                        appState.savePreferences()
                    }
                ))

                ForEach(GlobalHotkeyAction.allCases) { action in
                    let isRecordingThis = recordingAction == action
                    let comboText = (hotkeyBindings[action] ?? KeyCombo.defaults[action])?.displayString ?? "Not set"
                    LabeledContent(action.displayName) {
                        HStack(spacing: 8) {
                            Text(isRecordingThis ? "Press shortcut…" : comboText)
                                .font(.caption.monospaced())
                                .foregroundStyle(isRecordingThis ? Color.accentColor : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(nsColor: .controlBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(
                                            isRecordingThis ? Color.accentColor : Color(nsColor: .separatorColor),
                                            lineWidth: 0.5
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
                    .opacity(appState.preferences.globalHotkeysEnabled || isRecordingThis ? 1.0 : 0.65)
                }

                if let hotkeyValidationMessage {
                    Text(hotkeyValidationMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack {
                    Text("Esc cancels recording. Press any modifier + key or F1 to F20.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Reset to Defaults") {
                        resetHotkeysToDefaults()
                    }
                    .controlSize(.small)
                }
            }

            // MARK: Rip Verification (Lives next to feature in Library Health per Opus §9.9 & §12.6)
            Section("Rip Verification") {
                HStack {
                    Text("Opt-in AccurateRip verification and offline EAC/XLD log checking live in Library Health.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open in Library Health") {
                        appState.destination = .libraryHealth
                    }
                    .controlSize(.small)
                }
            }

            // MARK: Automation Reference
            Section("URL Scheme, Shortcuts & AppleScript") {
                Toggle("Allow external URL scheme mutations", isOn: Binding(
                    get: { appState.preferences.allowExternalURLMutations },
                    set: { val in
                        appState.preferences.allowExternalURLMutations = val
                        appState.savePreferences()
                    }
                ))

                ForEach(Self.urlSchemeExamples, id: \.0) { route, label in
                    LabeledContent(label) {
                        HStack(spacing: 6) {
                            Text(route)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(route, forType: .string)
                                appState.showToast("Copied URL", detail: route)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .help("Copy \(route)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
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
            stopRecordingHotkey()
        }
    }

    // MARK: - Discord Helpers

    private var discordDotColor: Color {
        if !appState.preferences.discordPresenceEnabled {
            return Color.secondary.opacity(0.45)
        }
        return discordConnected ? Color.primary : SKTokens.cautionColor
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
        try? await appState.database.savePreferences(appState.preferences)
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

// MARK: - Tab 5: Library & Backups

private struct LibraryAndBackupsSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    @State private var isCheckingIntegrity: Bool = false
    @State private var isOptimizing: Bool = false
    @State private var maintenanceStatus: (ok: Bool, message: String)? = nil
    @State private var isBackingUp: Bool = false
    @State private var backupStatus: (ok: Bool, message: String)? = nil
    @State private var isExporting: Bool = false
    @State private var exportStatus: (ok: Bool, message: String)? = nil

    private var dbFileURL: URL? {
        appState.database.databaseURL
    }

    private var dbFileSizeFormatted: String {
        guard let url = dbFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64 else {
            return "Not set"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        Form {
            Section("Library Database") {
                LabeledContent("Database Path") {
                    HStack(spacing: 8) {
                        Text(dbFileURL?.path ?? "In-Memory Database")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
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

                LabeledContent("Library Size") {
                    Text("\(appState.libraryStats.totalTracks) tracks · \(appState.libraryStats.totalAlbums) albums · \(dbFileSizeFormatted)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Section("Automatic Backups") {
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

                HStack(spacing: 10) {
                    Button(isBackingUp ? "Creating Backup…" : "Create Backup Now") {
                        Task { await runManualBackup() }
                    }
                    .disabled(isBackingUp)

                    Button("Open Backups Folder") {
                        let backupsDir = appState.appDataDirectory.appendingPathComponent("Backups", isDirectory: true)
                        try? FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(backupsDir)
                    }
                }

                if let status = backupStatus {
                    inlineStatusRow(status)
                }
            }

            Section("Maintenance") {
                HStack(spacing: 10) {
                    Button(isCheckingIntegrity ? "Checking…" : "Check Integrity") {
                        Task { await runIntegrityCheck() }
                    }
                    .disabled(isCheckingIntegrity || isOptimizing)

                    Button(isOptimizing ? "Optimizing…" : "Checkpoint WAL & Compact") {
                        Task { await runOptimizeDatabase() }
                    }
                    .disabled(isOptimizing || isCheckingIntegrity)
                }

                if let result = maintenanceStatus {
                    inlineStatusRow(result)
                }
            }

            Section("Library Export") {
                HStack(spacing: 10) {
                    Button(isExporting ? "Exporting…" : "Export CSV…") {
                        exportLibrary(asJSON: false)
                    }
                    .disabled(isExporting)

                    Button(isExporting ? "Exporting…" : "Export JSON…") {
                        exportLibrary(asJSON: true)
                    }
                    .disabled(isExporting)
                }
                Text("Exports track metadata, multi-value tags, ReplayGain values, ratings, and play counts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let status = exportStatus {
                    inlineStatusRow(status)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func inlineStatusRow(_ status: (ok: Bool, message: String)) -> some View {
        HStack(spacing: 6) {
            Image(systemName: status.ok ? "checkmark" : "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(status.ok ? Color.primary : SKTokens.criticalColor)
            Text(status.message)
                .font(.caption)
                .foregroundStyle(status.ok ? .secondary : SKTokens.criticalColor)
                .textSelection(.enabled)
        }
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
                maintenanceStatus = (true, "PRAGMA integrity_check passed at \(time).")
                appState.showToast("Database Integrity OK", detail: "All tables and indexes verified.")
            } else {
                maintenanceStatus = (false, "Integrity check reported inconsistencies at \(time).")
                appState.showToast("Database Integrity Warning", detail: "Inconsistencies found.", isError: true)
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
            maintenanceStatus = (true, "WAL checkpointed and database compacted at \(time).")
            appState.showToast("Database Optimized", detail: "WAL checkpointed and database compacted.")
        } catch {
            maintenanceStatus = (false, "Optimization failed: \(error.localizedDescription)")
            appState.showToast("Optimization Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func exportLibrary(asJSON: Bool) {
        let panel = NSSavePanel()
        panel.title = asJSON ? "Export SonoKeep Library as JSON" : "Export SonoKeep Library as CSV"
        panel.allowedContentTypes = [asJSON ? .json : .commaSeparatedText]
        panel.nameFieldStringValue = asJSON ? "SonoKeep-Library.json" : "SonoKeep-Library.csv"

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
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
}
