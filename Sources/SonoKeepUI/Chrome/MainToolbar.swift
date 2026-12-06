import SwiftUI
import SonoKeepCore

/// Search operator token metadata shared by toolbar `.searchSuggestions` and the Help syntax reference.
public struct SearchScopeToken: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let token: String
    public let description: String

    public static let builtIns: [SearchScopeToken] = [
        SearchScopeToken(id: "artist", label: "artist:", token: "artist:", description: "Filter by track or album artist"),
        SearchScopeToken(id: "album", label: "album:", token: "album:", description: "Filter by album title"),
        SearchScopeToken(id: "composer", label: "composer:", token: "composer:", description: "Filter by composer"),
        SearchScopeToken(id: "work", label: "work:", token: "work:", description: "Filter by classical work"),
        SearchScopeToken(id: "genre", label: "genre:", token: "genre:", description: "Filter by genre"),
        SearchScopeToken(id: "year", label: "year:1970..1979", token: "year:1970..1979", description: "Inclusive year range"),
        SearchScopeToken(id: "format", label: "format:flac", token: "format:flac", description: "Audio format filter"),
        SearchScopeToken(id: "hires", label: "hires:true", token: "hires:true", description: "Hi-Res lossless tracks only"),
        SearchScopeToken(id: "rating", label: "rating:>=4", token: "rating:>=4", description: "Rated 4 stars or higher"),
        SearchScopeToken(id: "dr", label: "dr:>=10", token: "dr:>=10", description: "Dynamic Range DR10 or higher"),
        SearchScopeToken(id: "integrity", label: "integrity:suspect", token: "integrity:suspect", description: "Filter by spectral integrity (suspect, upsampled, lossy, hires, lossless)"),
        SearchScopeToken(id: "replaygain", label: "has:replaygain", token: "has:replaygain", description: "Tracks with ReplayGain metadata"),
        SearchScopeToken(id: "negate", label: "-genre:Live", token: "-genre:Live", description: "Exclude matching tracks"),
        SearchScopeToken(id: "virtual", label: "virtual:decade:", token: "virtual:decade:", description: "Filter by Virtual Tag value"),
        SearchScopeToken(id: "regex", label: "/pattern/i", token: "/pattern/i", description: "Regular expression search")
    ]
}

/// Native macOS 15 customizable toolbar content for the main SonoKeep window.
/// Eliminates secondary custom toolbars and lets AppKit manage compression/overflow cleanly.
public struct MainToolbarContent: CustomizableToolbarContent {
    @ObservedObject var appState: AppState
    @Binding var showSaveLayoutPopover: Bool
    @Binding var newLayoutName: String
    let onCommitSaveLayout: () -> Void

    private static let groupByOptions: [(String, String?)] = [
        ("None", nil),
        ("Album", "album"),
        ("Artist", "artist"),
        ("Composer", "composer"),
        ("Work", "work"),
        ("Genre", "genre"),
        ("Year", "year")
    ]

    public init(
        appState: AppState,
        showSaveLayoutPopover: Binding<Bool>,
        newLayoutName: Binding<String>,
        onCommitSaveLayout: @escaping () -> Void
    ) {
        self.appState = appState
        self._showSaveLayoutPopover = showSaveLayoutPopover
        self._newLayoutName = newLayoutName
        self.onCommitSaveLayout = onCommitSaveLayout
    }

    public var body: some CustomizableToolbarContent {
        ToolbarItem(id: "scan-status", placement: .status) {
            if appState.isScanning {
                ProgressView()
                    .controlSize(.small)
                    .help(appState.scanStatusText.isEmpty ? "Scanning library…" : appState.scanStatusText)
                    .accessibilityLabel(appState.scanStatusText.isEmpty ? "Scanning library" : appState.scanStatusText)
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }

        // Default Item 1: View menu (Group By, Layouts, Show Column Browser, Filter Bar, Inspector)
        ToolbarItem(id: "view-menu", placement: .primaryAction) {
            Menu {
                if appState.destination.supportsColumnBrowser {
                    Menu("Group By") {
                        groupByMenuItems
                    }
                }

                Menu("Layouts") {
                    layoutMenuItems
                }

                Divider()

                if appState.destination.supportsColumnBrowser {
                    Toggle("Show Column Browser", isOn: columnBrowserBinding)
                }

                Toggle("Show Filter Bar", isOn: $appState.showFocusBar)
                Toggle("Show Inspector", isOn: inspectorBinding)
            } label: {
                Label("View", systemImage: "rectangle.3.group")
            }
            .help("View Options, Grouping & Layouts")
        }

        // Default Item 2: Column Browser toggle (always present to avoid toolbar reflow; disabled when unsupported)
        ToolbarItem(id: "column-browser", placement: .primaryAction) {
            Toggle(isOn: columnBrowserBinding) {
                Label("Column Browser", systemImage: "rectangle.split.3x1")
            }
            .toggleStyle(.button)
            .disabled(!appState.destination.supportsColumnBrowser)
            .help(
                appState.destination.supportsColumnBrowser
                    ? "Toggle Column Browser (⇧⌘B)"
                    : "Column Browser is available in track list views"
            )
        }

        // Default Item 3: Native Inspector toggle
        ToolbarItem(id: "inspector", placement: .primaryAction) {
            Toggle(isOn: inspectorBinding) {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .toggleStyle(.button)
            .help("Toggle Inspector (⌥⌘I)")
        }
    }

    // MARK: - Bindings & Menu Builders

    private var columnBrowserBinding: Binding<Bool> {
        Binding(
            get: { appState.showColumnBrowser },
            set: { newValue in
                appState.showColumnBrowser = newValue
                appState.persistActiveLayoutEdits()
            }
        )
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { appState.showInspector },
            set: { newValue in
                appState.showInspector = newValue
                appState.persistActiveLayoutEdits()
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
    private var layoutMenuItems: some View {
        Section("Workspace Mode") {
            ForEach(SKLayoutPreset.allCases) { preset in
                Button {
                    appState.applyLayoutPreset(preset)
                } label: {
                    if appState.preferences.activeLayoutPreset == preset {
                        Label(preset.displayName, systemImage: "checkmark")
                    } else {
                        Text(preset.displayName)
                    }
                }
            }
        }
        Divider()
        Picker(
            "Layouts",
            selection: Binding<UUID>(
                get: { appState.activeLayout.id },
                set: { selectedID in
                    if let layout = appState.savedLayouts.first(where: { $0.id == selectedID }) {
                        appState.applyLayout(layout)
                    }
                }
            )
        ) {
            ForEach(appState.savedLayouts) { layout in
                Text(layout.name).tag(layout.id)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button("Save Current Layout…") {
            appState.activeSheet = .saveLayout
        }
    }

    private var saveLayoutPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Layout")
                .font(.headline)
            Text("Saves visible columns, widths, sort order, column browser panes, and inspector visibility.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Layout Name", text: $newLayoutName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { onCommitSaveLayout() }
            HStack {
                Spacer()
                Button("Cancel") { showSaveLayoutPopover = false }
                Button("Save") { onCommitSaveLayout() }
                    .buttonStyle(.borderedProminent)
                    .disabled(newLayoutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 280)
    }
}

/// Search query syntax cheat-sheet presented from Help ▸ Search Syntax.
public struct SearchSyntaxCheatSheetView: View {
    @Environment(\.dismiss) private var dismiss

    public init() {}

    private let rows: [(String, String)] = [
        ("artist:\"Miles Vance\"", "Scoped phrase match"),
        ("year:1970..1979", "Inclusive numeric range"),
        ("dr:>=10  rating:>=4", "DR10 or higher and 4★ or higher"),
        ("has:replaygain  hires:true", "Audio & metadata flags"),
        ("-genre:Live  NOT vinyl", "Negate / exclude terms"),
        ("/movement \\d+/i", "Case-insensitive regex"),
        ("flac OR alac", "Boolean OR grouping"),
        ("virtual:decade:1970s", "Match a Virtual Tag value")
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
