import SwiftUI
import SonoKeepCore

/// Search operator token metadata shared by toolbar `.searchSuggestions` and the Help syntax reference.
public struct SearchScopeToken: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let token: String
    public let description: String

    public static let builtIns: [SearchScopeToken] = [
        SearchScopeToken(id: "artist", label: "artist:", token: "artist:", description: String(localized: "Filter by track or album artist")),
        SearchScopeToken(id: "album", label: "album:", token: "album:", description: String(localized: "Filter by album title")),
        SearchScopeToken(id: "composer", label: "composer:", token: "composer:", description: String(localized: "Filter by composer")),
        SearchScopeToken(id: "work", label: "work:", token: "work:", description: String(localized: "Filter by classical work")),
        SearchScopeToken(id: "genre", label: "genre:", token: "genre:", description: String(localized: "Filter by genre")),
        SearchScopeToken(id: "year", label: "year:1970..1979", token: "year:1970..1979", description: String(localized: "Inclusive year range")),
        SearchScopeToken(id: "format", label: "format:flac", token: "format:flac", description: String(localized: "Audio format filter")),
        SearchScopeToken(id: "hires", label: "hires:true", token: "hires:true", description: String(localized: "Hi-Res lossless tracks only")),
        SearchScopeToken(id: "rating", label: String(localized: "rating:>=4"), token: "rating:>=4", description: String(localized: "Rated 4 stars or higher")),
        SearchScopeToken(id: "dr", label: String(localized: "dr:>=10"), token: "dr:>=10", description: String(localized: "Dynamic Range DR10 or higher")),
        SearchScopeToken(id: "integrity", label: "integrity:suspect", token: "integrity:suspect", description: String(localized: "Filter by spectral integrity (suspect, upsampled, lossy, hires, lossless)")),
        SearchScopeToken(id: "replaygain", label: "has:replaygain", token: "has:replaygain", description: String(localized: "Tracks with ReplayGain metadata")),
        SearchScopeToken(id: "negate", label: String(localized: "-genre:Live"), token: "-genre:Live", description: String(localized: "Exclude matching tracks")),
        SearchScopeToken(id: "virtual", label: "virtual:decade:", token: "virtual:decade:", description: String(localized: "Filter by Virtual Tag value")),
        SearchScopeToken(id: "regex", label: "/pattern/i", token: "/pattern/i", description: String(localized: "Regular expression search"))
    ]
}

/// Native macOS 15 customizable toolbar content for the main SonoKeep window.
/// Eliminates secondary custom toolbars and lets AppKit manage compression/overflow cleanly.
public struct MainToolbarContent: CustomizableToolbarContent {
    @ObservedObject var appState: AppState
    @Environment(\.skPalette) private var palette

    private static let groupByOptions: [(String, String?)] = [
        (String(localized: "None"), nil),
        (String(localized: "Album"), "album"),
        (String(localized: "Artist"), "artist"),
        (String(localized: "Composer"), "composer"),
        (String(localized: "Work"), "work"),
        (String(localized: "Genre"), "genre"),
        (String(localized: "Year"), "year")
    ]

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some CustomizableToolbarContent {
        // P1-6: Only emit the scan-status ToolbarItem when actually scanning so macOS never draws an empty glass capsule hairline.
        if appState.isScanning {
            ToolbarItem(id: "scan-status", placement: .status) {
                ProgressView()
                    .controlSize(.small)
                    .help(appState.scanStatusText.isEmpty ? String(localized: "Scanning library…") : appState.scanStatusText)
                    .accessibilityLabel(appState.scanStatusText.isEmpty ? String(localized: "Scanning library") : appState.scanStatusText)
            }
        }

        ToolbarItem(id: "customize", placement: .primaryAction) {
            Button { appState.studioPresented.toggle() } label: {
                Label("Customize", systemImage: "slider.horizontal.3")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(appState.studioPresented ? palette.accentText : palette.ink)
            }
            .help("Customize (⇧⌘,)")
            .accessibilityValue(appState.studioPresented ? "Open" : "Closed")
        }

        // Default Item 1: View menu (Group By, Layouts, Row Density, Right Panel, Columns, Column Browser, Filter Bar)
        ToolbarItem(id: "view-menu", placement: .primaryAction) {
            Menu {
                if appState.destination.supportsColumnBrowser {
                    Menu("Group By") {
                        groupByMenuItems
                    }
                }

                let supportsCenterView: Bool = {
                    switch appState.destination {
                    case .allTracks, .recentlyAdded, .albums, .manualPlaylist, .smartPlaylist, .source:
                        return true
                    default:
                        return false
                    }
                }()

                Menu("Center View") {
                    Picker(
                        "Center View",
                        selection: Binding<StudioLibraryViewMode>(
                            get: { appState.studioCenterMode },
                            set: { appState.setStudioCenterViewMode($0) }
                        )
                    ) {
                        ForEach(StudioLibraryViewMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .disabled(!supportsCenterView)
                Menu("Layouts") {
                    layoutMenuItems
                }

                Menu("Row Density") {
                    rowDensityMenuItems
                }

                Menu("Right Panel") {
                    rightPanelMenuItems
                }

                Divider()

                Menu("Theme") {
                    themeMenuItems
                }

                Menu("Accent") {
                    accentMenuItems
                }

                Divider()

                if appState.destination.supportsColumnBrowser {
                    Toggle("Show Column Browser", isOn: columnBrowserBinding)
                    Button("Configure Columns…") {
                        appState.isColumnConfigSheetPresented = true
                    }
                }

                Button("Customize Sidebar…") {
                    appState.isSidebarCustomizationSheetPresented = true
                }

                Toggle("Show Filter Bar", isOn: $appState.showFocusBar)
                Toggle("Show Status Bar", isOn: Binding(
                    get: { appState.studioWorkspace.showStatusBar },
                    set: { show in appState.editWorkspace { $0.showStatusBar = show } }
                ))
            } label: {
                Label("View", systemImage: "rectangle.3.group")
            }
            .help("Themes, Accents, Density, Layouts & View Options")
        }

        // Default Item 2: Column Browser toggle (clean button avoids bright Tahoe blue toggle blobs)
        ToolbarItem(id: "column-browser", placement: .primaryAction) {
            let isOn = columnBrowserBinding.wrappedValue
            Button {
                columnBrowserBinding.wrappedValue = !isOn
            } label: {
                Label("Column Browser", systemImage: "rectangle.split.3x1")
                    .symbolVariant(isOn ? .fill : .none)
                    .foregroundStyle(
                        !appState.destination.supportsColumnBrowser
                            ? palette.tertiaryInk
                            : (isOn ? palette.accentText : palette.secondaryInk)
                    )
            }
            .disabled(!appState.destination.supportsColumnBrowser)
            .help(
                appState.destination.supportsColumnBrowser
                    ? "Toggle Column Browser (⇧⌘B)"
                    : "Column Browser is available in track list views"
            )
            .accessibilityValue(isOn ? "On" : "Off")
        }

        // Default Item 3: Unified Right Panel toggle (Queue / Lyrics / Inspector)
        ToolbarItem(id: "inspector", placement: .primaryAction) {
            let isOn = rightPanelToggleBinding.wrappedValue
            Button {
                rightPanelToggleBinding.wrappedValue = !isOn
            } label: {
                Label("Right Panel", systemImage: "sidebar.trailing")
                    .symbolVariant(isOn ? .fill : .none)
                    .foregroundStyle(isOn ? palette.accentText : palette.secondaryInk)
            }
            .help("Toggle Right Panel (⌥⌘I)")
            .accessibilityValue(isOn ? "On" : "Off")
        }

        // Studio Pass Quick Command Buttons (up to 4 pinned from shared SonoKeepCommandID catalog; defaults to 0)
        if appState.studioWorkspace.pinnedToolbarCommands.indices.contains(0) {
            ToolbarItem(id: "quick-cmd-1", placement: .primaryAction) { quickCommandToolbarSlot(0) }
        }
        if appState.studioWorkspace.pinnedToolbarCommands.indices.contains(1) {
            ToolbarItem(id: "quick-cmd-2", placement: .primaryAction) { quickCommandToolbarSlot(1) }
        }
        if appState.studioWorkspace.pinnedToolbarCommands.indices.contains(2) {
            ToolbarItem(id: "quick-cmd-3", placement: .primaryAction) { quickCommandToolbarSlot(2) }
        }
        if appState.studioWorkspace.pinnedToolbarCommands.indices.contains(3) {
            ToolbarItem(id: "quick-cmd-4", placement: .primaryAction) { quickCommandToolbarSlot(3) }
        }
    }

    @ViewBuilder
    private func quickCommandToolbarSlot(_ index: Int) -> some View {
        let pinned = appState.studioWorkspace.pinnedToolbarCommands
        if pinned.indices.contains(index) {
            let cmd = pinned[index]
            let active = isCommandActive(cmd)
            let enabled = isCommandEnabled(cmd)
            Button {
                appState.performCommand(cmd)
            } label: {
                Label(cmd.shortTitle, systemImage: cmd.systemImage)
                    .symbolVariant(active ? .fill : .none)
                    .foregroundStyle(
                        !enabled
                            ? palette.tertiaryInk
                            : (active ? palette.accentText : palette.secondaryInk)
                    )
            }
            .disabled(!enabled)
            .help(cmd.title)
            .accessibilityLabel(cmd.title)
            .accessibilityValue(isToggleCommand(cmd) ? (active ? "On" : "Off") : "")
        }
    }

    private func isToggleCommand(_ cmd: SonoKeepCommandID) -> Bool {
        switch cmd {
        case .toggleTheaterMode, .toggleAutoDJ, .stopAfterCurrent, .toggleEqualizer,
             .toggleStatusBar, .toggleFocusNowPlaying, .cycleReplayGain:
            return true
        default:
            return false
        }
    }

    private func isCommandEnabled(_ cmd: SonoKeepCommandID) -> Bool {
        switch cmd {
        case .revealCurrentTrack:
            return appState.currentTrack != nil
        case .stopAfterCurrent:
            return appState.currentTrack != nil
        default:
            return true
        }
    }

    private func isCommandActive(_ cmd: SonoKeepCommandID) -> Bool {
        switch cmd {
        case .toggleTheaterMode: return appState.theaterPresented || appState.destination == .theater
        case .toggleAutoDJ: return appState.isAutoDJActive
        case .stopAfterCurrent: return appState.stopAfterCurrent
        case .toggleEqualizer: return appState.isEQEnabled
        case .toggleStatusBar: return appState.studioWorkspace.showStatusBar
        case .toggleFocusNowPlaying: return appState.isInNowPlaying
        case .cycleReplayGain: return appState.preferences.replayGain.mode != .off
        default: return false
        }
    }

    // MARK: - Bindings & Menu Builders

    private var columnBrowserBinding: Binding<Bool> {
        Binding(
            get: { appState.studioFilters },
            set: { newValue in
                appState.editDetails { $0.filters = newValue }
            }
        )
    }

    private var rightPanelToggleBinding: Binding<Bool> {
        Binding(
            get: { !appState.studioWorkspace.rightPanelSlots.isEmpty },
            set: { newValue in
                appState.setStudioRightPanelVisible(newValue)
            }
        )
    }

    @ViewBuilder
    private var groupByMenuItems: some View {
        Picker(
            "Group By",
            selection: Binding<String?>(
                get: { appState.activeLayout.groupByField },
                set: { appState.setGroupByField($0) }
            )
        ) {
            ForEach(Self.groupByOptions, id: \.0) { title, field in
                Text(title).tag(field)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    @ViewBuilder
    private var rowDensityMenuItems: some View {
        Picker(
            "Row Density",
            selection: Binding<SKRowDensity>(
                get: { appState.studioDensity },
                set: { v in appState.editDetails { $0.density = v } }
            )
        ) {
            ForEach(SKRowDensity.allCases) { density in
                Text(density.displayName).tag(density)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    @ViewBuilder
    private var rightPanelMenuItems: some View {
        ForEach(RightPanelMode.allCases) { mode in
            let isChecked: Bool = (mode == .none)
                ? appState.studioWorkspace.rightPanelSlots.isEmpty
                : (appState.studioWorkspace.panelMode == mode)
            Button {
                appState.setStudioRightPanel(mode)
            } label: {
                let title = mode == .lyrics ? String(localized: "Live Lyrics") : mode.displayName
                if isChecked {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
    }

    @ViewBuilder
    private var themeMenuItems: some View {
        let showPassSuffix = !appState.hasStudioPassEntitlement
        Picker("Theme", selection: Binding(get: { appState.studioAppearance.skin }, set: { v in appState.editLook { $0.skin = v } })) {
            ForEach(StudioSkinID.allCases) { skin in
                Text(showPassSuffix && skin.isStudioPass ? String(localized: "\(skin.shortName) · Studio Pass") : skin.shortName).tag(skin)
            }
        }.pickerStyle(.inline).labelsHidden()
    }

    @ViewBuilder
    private var accentMenuItems: some View {
        let showPassSuffix = !appState.hasStudioPassEntitlement
        let baseSources: [StudioAccentSource] = [.system, .ink] + StudioAccentPresetID.allCases.map(StudioAccentSource.preset)
        let sources: [StudioAccentSource] = {
            if case .custom(let hex) = appState.studioAppearance.accentSource {
                return baseSources + [.custom(hex: hex)]
            }
            return baseSources
        }()
        Picker("Accent", selection: Binding(get: { appState.studioAppearance.accentSource }, set: { v in appState.editLook { $0.accentSource = v } })) {
            ForEach(sources, id: \.self) { source in
                Text(showPassSuffix && source.isStudioPass ? String(localized: "\(source.displayName) · Studio Pass") : source.displayName).tag(source)
            }
        }.pickerStyle(.inline).labelsHidden()
        Button("Custom Color…") { appState.studioTab = .look; appState.studioPresented = true }
    }

    @ViewBuilder
    private var layoutMenuItems: some View {
        let builtIns = appState.savedLayouts.filter(\.isBuiltIn)
        let customLayouts = appState.savedLayouts.filter { !$0.isBuiltIn }
        let activeID = appState.effectiveActiveLayoutID

        ForEach(builtIns) { layout in
            Button {
                appState.applyLayout(layout)
            } label: {
                if activeID == layout.id {
                    Label(layout.name, systemImage: "checkmark")
                } else {
                    Text(layout.name)
                }
            }
        }

        if !customLayouts.isEmpty {
            Divider()
            ForEach(customLayouts) { layout in
                Button {
                    appState.applyLayout(layout)
                } label: {
                    if activeID == layout.id {
                        Label(layout.name, systemImage: "checkmark")
                    } else {
                        Text(layout.name)
                    }
                }
            }
        }

        Divider()

        Button("Save Current Layout…") {
            appState.activeSheet = .saveLayout
        }

        if !appState.isInNowPlaying && !appState.activeLayout.isBuiltIn {
            Button("Update “\(appState.activeLayout.name)”") {
                let id = appState.activeLayout.id
                Task { await appState.updateLayout(id: id) }
            }
        }

        if !appState.isInNowPlaying && appState.activeLayout.isBuiltIn && appState.activeLayout.isModifiedFromDefault {
            Button("Reset “\(appState.activeLayout.name)” to Default") {
                let id = appState.activeLayout.id
                Task { await appState.resetBuiltInLayout(id: id) }
            }
        }

        Button("Manage Layouts…") {
            appState.isManageLayoutsSheetPresented = true
        }
    }
}

/// Search query syntax cheat-sheet presented from Help ▸ Search Syntax.
public struct SearchSyntaxCheatSheetView: View {
    @Environment(\.dismiss) private var dismiss

    public init() {}

    private let rows: [(String, String)] = [
        ("artist:\"Miles Vance\"", String(localized: "Scoped phrase match")),
        ("year:1970..1979", String(localized: "Inclusive numeric range")),
        ("dr:>=10  rating:>=4", String(localized: "DR10 or higher and 4★ or higher")),
        ("has:replaygain  hires:true", String(localized: "Audio & metadata flags")),
        ("-genre:Live  NOT vinyl", String(localized: "Negate / exclude terms")),
        ("/movement \\d+/i", String(localized: "Case-insensitive regex")),
        ("flac OR alac", String(localized: "Boolean OR grouping")),
        ("virtual:decade:1970s", String(localized: "Match a Virtual Tag value"))
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Search Syntax")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows, id: \.0) { syntax, desc in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(syntax)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .frame(width: 184, alignment: .leading)
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}
