import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

struct CustomisationStudioView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    var initialScrollAnchor: String? = nil
    @State private var keepAccent = false
    @State private var keepSize = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Customisation Studio").font(.headline)
                Spacer()
                Button("Undo") { state.undoStudio() }
                    .disabled(!state.canUndoStudio)
                    .help("Undo last Customisation Studio change")
                Button {
                    state.studioPresented = false
                } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                    .buttonStyle(.plain).accessibilityLabel("Close Studio")
            }.padding(12)
            StudioSegmentedControl(
                options: StudioTab.allCases.map { ($0, $0.rawValue) },
                selection: $state.studioTab
            )
            .accessibilityLabel("Customisation Studio sections")
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        switch state.studioTab {
                        case .look: StudioLook()
                        case .layout: StudioArranger()
                        case .modes: StudioModes()
                        case .starters: starters
                        }
                    }.padding(14).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(state.studioTab)
                .onAppear {
                    if let anchor = initialScrollAnchor {
                        DispatchQueue.main.async {
                            proxy.scrollTo(anchor, anchor: .bottom)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Menu("Export") {
                    Button("Theme…") { export(theme: true) }
                    Button("Layout…") { export(theme: false) }
                }.disabled(state.studioLocked)
                Button("Import…") { importFile() }
            }.padding(12)
        }.background(p.surface).foregroundStyle(p.ink)
        .alert("Studio file", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Keep my accent", isOn: $keepAccent)
            Toggle("Keep my text size", isOn: $keepSize)
            ForEach(StudioStarterSetupID.allCases) { setup in
                VStack(alignment: .leading, spacing: 7) {
                    Text(setup.displayName).font(.headline)
                    Text(setup.summary).font(.callout).foregroundStyle(p.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Try setup") { state.trySetup(setup, accent: keepAccent, size: keepSize) }
                        Spacer()
                        Text(setup.isStudioPass ? "Studio Pass" : "Included").font(.caption)
                    }
                }.padding(12).background(p.background, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func export(theme: Bool) {
        guard !state.studioLocked else { return }
        let panel = NSSavePanel()
        let ext = theme ? StudioThemeDocument.kindIdentifier : StudioLayoutDocument.kindIdentifier
        let name = theme ? state.studioAppearance.skin.shortName : state.activeLayout.name
        panel.nameFieldStringValue = name + "." + ext
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var layout = state.activeLayout
            layout.studioExtensions = state.studioWorkspace
            layout.showColumnBrowser = state.studioFilters
            layout.showSidebar = state.studioSidebar
            layout.columns = state.studioDraft?.columns ?? layout.columns
            let data = try theme ? StudioThemeDocument(name: name, appearance: state.studioAppearance).encodeValidated()
                : StudioLayoutDocument(name: name, layout: layout).encodeValidated()
            try data.write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [StudioThemeDocument.kindIdentifier, StudioLayoutDocument.kindIdentifier].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: max(StudioThemeDocument.maxBytes, StudioLayoutDocument.maxBytes) + 1) ?? Data()
            if url.pathExtension.lowercased() == StudioThemeDocument.kindIdentifier {
                let document = try StudioThemeDocument.decodeValidated(from: data)
                state.beginStudioPreview(.init(appearance: document.toAppearancePreferences()))
                state.studioTab = .look
            } else {
                let draft = try Self.makeImportedLayoutDraft(from: data, currentState: state)
                state.editStudio(draft, preview: true)
                state.studioTab = .layout
            }
        } catch { self.error = error.localizedDescription }
    }

    @MainActor
    internal static func makeImportedLayoutDraft(from data: Data, currentState state: AppState) throws -> StudioDraft {
        let document = try StudioLayoutDocument.decodeValidated(from: data)
        var w = document.extensions
        let totalInspectors = w.rightPanelSlots.reduce(0) { count, slot in
            count + slot.tabs.filter { $0.content == .inspector }.count
        }
        guard totalInspectors <= 1,
              w.browserFacetKeys.allSatisfy({ BrowserPaneField(rawValue: $0) != nil || $0.hasPrefix("virtual:") || $0.hasPrefix("custom:") })
        else {
            throw StudioDocumentError.invalidField(field: "layout", reason: "Invalid facets or duplicate Inspector.")
        }
        // Preserve full slot IDs, ordered tabs, activeTabIDs, and per-tab sources through centralized validation.
        w.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(w.rightPanelSlots)
        let known = state.activeLayout.columns + TableColumnConfig.defaults
        let columns = document.columns.map { entry in
            TableColumnConfig(id: entry.id, title: known.first { $0.id == entry.id }?.title ?? entry.id,
                              width: entry.width, isVisible: entry.isVisible, isVirtualTag: entry.id.hasPrefix("virtual:"))
        }
        return StudioDraft(
            patch: .init(workspace: w),
            sidebar: document.showSidebar,
            filters: document.showColumnBrowser,
            text: state.studioText,
            density: state.studioDensity,
            columns: columns.isEmpty ? nil : columns,
            name: document.name
        )
    }
}

extension View {
    func studioHighlight(_ zone: StudioZone, _ state: AppState, _ p: SKTokens.Palette) -> some View {
        overlay {
            if state.studioPresented && state.studioTab == .layout && state.studioZone == zone {
                Rectangle().strokeBorder(p.selectionBorder, lineWidth: 2).allowsHitTesting(false)
            }
        }
    }
}

struct StudioModes: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Theater Mode · Studio Pass").font(.headline)
            StudioSegmentedControl(
                options: StudioTheaterPresentation.allCases.map { ($0, $0.displayName) },
                selection: state.listeningBinding(\.theaterPresentation, theater: true)
            )
            .accessibilityLabel("Theater presentation")
            Picker("Stage", selection: state.listeningBinding(\.theaterStage, theater: true)) {
                ForEach(StudioTheaterStage.allCases) { Text($0.displayName).tag($0) }
            }
            if state.studioListening.theaterStage == .albumStage {
                Picker("Backdrop", selection: state.listeningBinding(\.theaterBackdrop, theater: true)) {
                    ForEach(StudioTheaterBackdrop.allCases) { Text($0.displayName).tag($0) }
                }
            }
            if state.studioListening.theaterPresentation == .window {
                Toggle("Native full screen", isOn: state.listeningBinding(\.theaterUseNativeFullScreen, theater: true))
            }
            Button(state.studioListening.theaterPresentation == .workspaceTab ? "Open Theater Tab" : "Open Theater Mode") {
                state.toggleTheater()
            }
            Divider()
            Text("Floating Mini Player").font(.headline)
            StudioSegmentedControl(
                options: StudioMiniPlayerDock.allCases.map { ($0, $0.displayName) },
                selection: state.listeningBinding(\.miniPlayerDock)
            )
            .accessibilityLabel("Mini Player position")
            if state.studioListening.miniPlayerDock == .floating {
                Picker("Style", selection: state.listeningBinding(\.miniPlayerStyle)) {
                    ForEach(StudioMiniPlayerStyle.allCases) { Text($0.displayName + ($0.isStudioPass ? " · Studio Pass" : "")).tag($0) }
                }
            }
            Toggle("Always on Top", isOn: state.listeningBinding(\.miniPlayerAlwaysOnTop))
            if state.studioListening.miniPlayerDock == .floating && state.studioListening.miniPlayerStyle == .compactDeck {
                Toggle("Show Up Next", isOn: state.listeningBinding(\.miniPlayerShowQueue))
            }
            Button("Toggle Mini Player") { state.toggleMiniPlayer() }
        }
    }
}
