import SwiftUI
import SonoKeepCore

struct StudioArranger: View {
    @EnvironmentObject var state: AppState
    @Environment(\.skPalette) private var p
    @State private var customKey = ""
    @State private var metadataExpanded = false
    @State private var controlsExpanded = false
    @State private var toolbarExpanded = false
    private var w: StudioWorkspaceExtensions {
        var value = state.studioWorkspace
        value.viewMode = state.studioCenterMode
        return value
    }

    private func bind<T>(_ key: WritableKeyPath<StudioWorkspaceExtensions,T>) -> Binding<T> {
        Binding(get: { w[keyPath: key] }, set: { v in state.editWorkspace { $0[keyPath: key] = v } })
    }
    private func zone(_ id: StudioZone, _ title: String, visible: Bool = true, rightSlotIndex: Int? = nil) -> some View {
        let selected: Bool = {
            guard state.studioZone == id else { return false }
            if id == .right, let rightSlotIndex, let focused = state.focusedStudioRightSlot {
                return focused == rightSlotIndex
            }
            return true
        }()
        return Button {
            state.studioZone = id
            state.focusedStudioRightSlot = (id == .right) ? rightSlotIndex : nil
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .padding(.horizontal, 3)
                .foregroundStyle(selected ? p.accentText : p.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected ? p.accentSoftFill : p.surface, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? p.selectionBorder : p.hairline,
                    style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: visible ? [] : [3, 2])))
        }.buttonStyle(.plain).accessibilityLabel(rightSlotIndex.map { $0 == 0 ? String(localized: "Right Side Top Pane") : String(localized: "Right Side Bottom Pane") } ?? id.title)
    }

    private func slotDiagramTitle(_ slot: StudioRightPanelSlot) -> String {
        let base: String
        switch slot.content {
        case .trackInfo: base = String(localized: "Info")
        case .liveLyrics: base = String(localized: "Lyrics")
        case .upNext: base = String(localized: "Queue")
        case .artwork: base = String(localized: "Art")
        case .meters: base = String(localized: "Meters")
        case .inspector: base = String(localized: "Inspect")
        }
        let extra = slot.tabs.count - 1
        return extra > 0 ? "\(base) +\(extra)" : base
    }

    private var diagram: some View {
        VStack(spacing: 4) {
            if w.transportPlacement == .top {
                zone(.player, String(localized: "Transport · \(Int(w.transportHeight.nominalPoints)) pt")).frame(height: 24)
            }
            HStack(spacing: 4) {
                VStack(spacing: 4) {
                    zone(.sidebar, String(localized: "Sidebar"), visible: state.studioSidebar)
                    if w.sidebarArtworkMode != .off { zone(.sidebar, String(localized: "Art")).frame(height: w.sidebarArtworkMode == .sleeve ? 44 : 22) }
                }.frame(width: 48)
                if w.browserPlacement == .left { zone(.filters, String(localized: "Filters"), visible: state.studioFilters).frame(width: 40) }
                VStack(spacing: 4) {
                    if w.browserPlacement == .top { zone(.filters, w.browserPresentation == .thumbnails ? String(localized: "Thumbs") : String(localized: "Filters"), visible: state.studioFilters).frame(height: 26) }
                    zone(.center, w.viewMode.displayName)
                }
                GeometryReader { rightGeo in
                    let available = max(1, rightGeo.size.height - (w.rightPanelSlots.count == 2 ? 4 : 0))
                    let topFraction = min(0.75, max(0.25, w.rightPanelSplitFraction))
                    VStack(spacing: 4) {
                        if w.rightPanelSlots.isEmpty {
                            zone(.right, String(localized: "Right"), visible: false)
                        } else if w.rightPanelSlots.count == 1 {
                            zone(.right, slotDiagramTitle(w.rightPanelSlots[0]), rightSlotIndex: 0)
                        } else {
                            zone(.right, slotDiagramTitle(w.rightPanelSlots[0]), rightSlotIndex: 0)
                                .frame(height: available * topFraction)
                            zone(.right, slotDiagramTitle(w.rightPanelSlots[1]), rightSlotIndex: 1)
                                .frame(height: available * (1 - topFraction))
                        }
                    }
                }.frame(width: 66)
            }
            if w.transportPlacement == .bottom {
                zone(.player, String(localized: "Transport · \(Int(w.transportHeight.nominalPoints)) pt")).frame(height: 24)
            }
            zone(.statusBar, String(localized: "Status Bar"), visible: w.showStatusBar).frame(height: 16)
        }.padding(6).frame(height: 164).background(p.background, in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Editing \(state.activeLayout.name) · This layout").font(.headline).lineLimit(2)
            diagram
            Text("Select an area to customize")
                .font(.caption)
                .foregroundStyle(p.secondaryInk)
            HStack {
                Text(LocalizedStringKey(state.studioZone.rawValue)).font(.headline)
                Spacer()
                Button("Reset") { reset() }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.accentText)
                    .help("Reset \(state.studioZone.title)")
            }
            switch state.studioZone {
            case .sidebar:
                let showBadge = !state.hasStudioPassEntitlement
                Toggle("Show Sidebar", isOn: Binding(get: { state.studioSidebar }, set: { value in state.editDetails { $0.sidebar = value } }))
                studioPicker(String(localized: "Artwork Card"), bind(\.sidebarArtworkMode), \.displayName, showPassBadge: showBadge, isStudioPass: \.isStudioPass)
                Toggle("Hide empty sections", isOn: bind(\.hideEmptySidebarSections))
            case .filters: filters
            case .center:
                studioPicker(
                    String(localized: "View"),
                    Binding(get: { state.studioCenterMode }, set: { state.setStudioCenterViewMode($0) }),
                    \.displayName
                )
                Toggle("Show Alphabet Index", isOn: bind(\.showAlphabetIndex))
                if w.viewMode == .albums || state.destination == .albums { StudioCaptionControls() }
            case .right: panels
            case .player:
                let showBadge = !state.hasStudioPassEntitlement
                VStack(alignment: .leading, spacing: 6) {
                    Text("Placement").font(.caption).foregroundStyle(p.secondaryInk)
                    HStack(spacing: 4) {
                        ForEach(StudioTransportPlacement.allCases) { place in
                            let selected = w.transportPlacement == place
                            Button {
                                state.editWorkspace { $0.transportPlacement = place }
                            } label: {
                                Label(place.displayName, systemImage: place.systemImage)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .foregroundStyle(selected ? (p.resolved?.accent.onFill.color ?? .white) : p.ink)
                                    .background(selected ? p.buttonFillColor : p.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(2)
                    .background(p.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(p.hairline, lineWidth: 0.75))
                    .accessibilityLabel("Transport placement")
                }
                studioPicker(String(localized: "Height"), bind(\.transportHeight), \.displayName)
                studioPicker(String(localized: "Seekbar"), bind(\.seekbarStyle), \.displayName, showPassBadge: showBadge, isStudioPass: \.isStudioPass)
                if w.seekbarStyle == .waveformBar {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Waveform").font(.caption).foregroundStyle(p.secondaryInk)
                        StudioSegmentedControl(
                            options: [
                                (WaveformPresentation.monochrome, String(localized: "Monochrome")),
                                (WaveformPresentation.referenceSpectral, String(localized: "Reference Spectral"))
                            ],
                            selection: Binding(
                                get: { state.studioAppearance.waveformPresentation },
                                set: { choice in state.editLook { $0.waveformPresentation = choice } }
                            )
                        )
                        .accessibilityLabel("Waveform presentation")
                    }
                }
                DisclosureGroup("Metadata", isExpanded: $metadataExpanded) {
                    StudioTransportMetadataEditor().padding(.top, 6)
                }
                DisclosureGroup("Controls", isExpanded: $controlsExpanded) {
                    LazyVGrid(columns: [.init(.flexible(), alignment: .leading), .init(.flexible(), alignment: .leading)], alignment: .leading) {
                        ForEach(StudioTransportExtra.allCases) { extra in
                            Toggle(extra.label, isOn: Binding(get: { w.transportExtras.contains(extra) }, set: { on in
                                state.editWorkspace { value in
                                    value.transportExtras.removeAll { $0 == extra }
                                    if on { value.transportExtras.append(extra) }
                                }
                            }))
                        }
                    }
                    .padding(.top, 6)
                }
                DisclosureGroup("Toolbar Commands", isExpanded: $toolbarExpanded) {
                    StudioToolbarCommandsEditor().padding(.top, 6)
                }
            case .statusBar:
                Toggle("Show Status Bar", isOn: bind(\.showStatusBar))
                Text("Displays selection, filter, or library totals alongside quick Sidebar, Auto-DJ, ReplayGain, EQ, and Right Panel switches.")
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.controlSize(.small)
        .onAppear {
            if state.studioWorkspace.transportMetadata.isStudioPass { metadataExpanded = true }
            if !state.studioWorkspace.pinnedToolbarCommands.isEmpty { toolbarExpanded = true }
            clampFocusedRightSlot(slotCount: state.studioWorkspace.rightPanelSlots.count)
        }
        .onChange(of: state.studioWorkspace.rightPanelSlots.count) { _, newCount in
            clampFocusedRightSlot(slotCount: newCount)
        }
    }

    private func clampFocusedRightSlot(slotCount: Int) {
        guard let focused = state.focusedStudioRightSlot else { return }
        if slotCount == 0 {
            state.focusedStudioRightSlot = nil
        } else if focused >= slotCount {
            state.focusedStudioRightSlot = slotCount - 1
        }
    }

    private var filters: some View {
        Group {
            Toggle("Show Column Browser", isOn: Binding(get: { state.studioFilters }, set: { v in state.editDetails { $0.filters = v } }))
            studioPicker(String(localized: "Placement"), bind(\.browserPlacement), \.displayName)
            VStack(alignment: .leading, spacing: 4) {
                Text("Presentation").font(.caption).foregroundStyle(p.secondaryInk)
                StudioSegmentedControl(
                    options: [(.text, String(localized: "Text")), (.thumbnails, String(localized: "Thumbnails"))],
                    selection: bind(\.browserPresentation)
                )
                .accessibilityLabel("Browser presentation")
            }
            if w.browserPresentation == .thumbnails {
                studioPicker(String(localized: "Thumbnail Size"), bind(\.thumbnailSize), \.displayName)
            }
            ForEach(w.browserFacetKeys, id: \.self) { key in
                HStack {
                    Text(BrowserPaneField(rawValue: key)?.displayName ?? key).lineLimit(1)
                    Spacer()
                    Button { state.editWorkspace { $0.browserFacetKeys.removeAll { $0 == key } } } label: {
                        Image(systemName: "minus.circle")
                    }.disabled(w.browserFacetKeys.count <= 2).accessibilityLabel("Remove \(key)")
                }
            }
            if w.browserFacetKeys.count < 5 {
                Menu("Add field") {
                    ForEach(BrowserPaneField.allCases, id: \.self) { f in
                        Button(f.displayName) { add(f.rawValue) }.disabled(w.browserFacetKeys.contains(f.rawValue))
                    }
                    if !state.virtualTags.isEmpty {
                        Menu("Virtual Tags") {
                            ForEach(state.virtualTags) { v in
                                let key = "virtual:" + v.key
                                Button(v.displayName) { add(key) }
                                    .disabled(w.browserFacetKeys.contains(key))
                            }
                        }
                    }
                }
                HStack {
                    TextField("Custom field key", text: $customKey)
                    Button("Add") { add("custom:" + customKey.trimmingCharacters(in: .whitespaces)); customKey = "" }
                        .disabled(customKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
    private func add(_ key: String) {
        guard !w.browserFacetKeys.contains(key), w.browserFacetKeys.count < 5 else { return }
        state.editWorkspace { $0.browserFacetKeys.append(key) }
    }
    private var panels: some View {
        Group {
            StudioSegmentedControl(
                options: [(0, String(localized: "Hidden")), (1, String(localized: "One Pane")), (2, String(localized: "Split"))],
                selection: Binding(get: { w.rightPanelSlots.count }, set: { count in
                    state.editWorkspace { value in
                        value.rightPanelSlots = Array(value.rightPanelSlots.prefix(count))
                        while value.rightPanelSlots.count < count {
                            if value.rightPanelSlots.isEmpty {
                                value.rightPanelSlots.append(.init(content: .artwork))
                            } else {
                                let hasUpNext = value.rightPanelSlots.contains { slot in
                                    slot.tabs.contains { $0.content == .upNext }
                                }
                                let nextContent: StudioRightPanelModule = hasUpNext ? .artwork : .upNext
                                value.rightPanelSlots.append(.init(content: nextContent))
                            }
                        }
                    }
                    clampFocusedRightSlot(slotCount: count)
                })
            )
            .accessibilityLabel("Right Side Panes")
            ForEach(w.rightPanelSlots.indices, id: \.self) { i in
                let slot = w.rightPanelSlots[i]
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(w.rightPanelSlots.count == 2 ? (i == 0 ? "Top" : "Bottom") : "Pane")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(p.secondaryInk)
                        Spacer()
                        let existingModules = Set(slot.tabs.map(\.content))
                        let inspectorElsewhere = w.rightPanelSlots.indices.contains { $0 != i && w.rightPanelSlots[$0].tabs.contains(where: { $0.content == .inspector }) }
                        let addable = StudioRightPanelModule.allCases.filter { mod in
                            !existingModules.contains(mod) && !(mod == .inspector && inspectorElsewhere)
                        }
                        if !addable.isEmpty {
                            Menu("Add Tab") {
                                ForEach(addable) { mod in
                                    Button(mod.displayName) { state.addRightPanelTab(slotIndex: i, module: mod) }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }

                    if slot.isTabbed {
                        ForEach(Array(slot.tabs.enumerated()), id: \.element.id) { tabIdx, tab in
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.caption2)
                                    .foregroundStyle(p.tertiaryInk)
                                    .accessibilityHidden(true)
                                Button {
                                    state.focusedStudioRightSlot = i
                                    state.selectRightPanelTab(slotIndex: i, tabID: tab.id)
                                } label: {
                                    Label(tab.content.displayName, systemImage: tab.content.systemImage)
                                        .font(.caption.weight(tab.id == slot.activeTab.id ? .semibold : .regular))
                                        .foregroundStyle(tab.id == slot.activeTab.id ? p.accentText : p.ink)
                                }
                                .buttonStyle(.plain)
                                Spacer(minLength: 4)
                                if tab.content != .inspector && tab.content != .upNext && tab.content != .meters {
                                    Menu(tab.source.displayName) {
                                        ForEach(StudioPanelSource.allCases) { src in
                                            Button(src.displayName) {
                                                state.focusedStudioRightSlot = i
                                                state.setRightPanelTabSource(slotIndex: i, tabID: tab.id, source: src)
                                            }
                                        }
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                }
                                if tabIdx > 0 {
                                    Button {
                                        state.focusedStudioRightSlot = i
                                        state.moveRightPanelTab(fromSlot: i, tabID: tab.id, toSlot: i, insertIndex: tabIdx - 1)
                                    } label: { Image(systemName: "chevron.up").font(.caption2) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Move \(tab.content.displayName) tab up")
                                }
                                Button {
                                    state.focusedStudioRightSlot = i
                                    state.removeRightPanelTab(slotIndex: i, tabID: tab.id)
                                } label: { Image(systemName: "xmark").font(.caption2) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Close \(tab.content.displayName) tab")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(p.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .draggable("\(i):\(tab.id.uuidString)")
                            .dropDestination(for: String.self) { payloads, _ in
                                guard let payload = payloads.first else { return false }
                                let parts = payload.split(separator: ":", maxSplits: 1)
                                guard parts.count == 2,
                                      let srcSlot = Int(parts[0]),
                                      let tabID = UUID(uuidString: String(parts[1])) else { return false }
                                state.focusedStudioRightSlot = i
                                state.moveRightPanelTab(fromSlot: srcSlot, tabID: tabID, toSlot: i, insertIndex: tabIdx)
                                return true
                            }
                        }
                    } else {
                        StudioSlotControl(index: i)
                    }
                }
            }
            if w.rightPanelSlots.count == 2 {
                Button("Swap panes") { state.editWorkspace { $0.rightPanelSlots.reverse() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.accentText)
            }
        }
    }
    private func reset() {
        let layout = WorkspaceLayout.canonicalBuiltIn(for: state.activeLayout.builtInKind ?? .songs)
        let base = layout.effectiveStudioExtensions
        state.editDetails { draft in
            var value = w
            switch state.studioZone {
            case .sidebar:
                draft.sidebar = layout.showSidebar
                value.sidebarArtworkMode = .off
                value.hideEmptySidebarSections = false
            case .filters:
                draft.filters = layout.showColumnBrowser
                value.browserPlacement = .top
                value.browserPresentation = .text
                value.thumbnailSize = .medium
                value.browserFacetKeys = base.browserFacetKeys
            case .center:
                value.viewMode = base.viewMode
                value.showAlphabetIndex = false
                value.albumCaptionTemplate = .standard
                value.albumCoverZoomPoints = 160
                draft.hasExplicitViewMode = true
            case .right:
                value.rightPanelSlots = base.rightPanelSlots
                value.rightPanelSplitFraction = 0.44
            case .player:
                value.transportHeight = .compact
                value.transportPlacement = .bottom
                value.transportMetadata = .default
                value.pinnedToolbarCommands = []
                value.seekbarStyle = base.seekbarStyle
                value.transportExtras = base.transportExtras
                var nextAppearance = draft.patch.appearance ?? state.studioAppearance
                nextAppearance.waveformPresentation = StudioAppearancePreferences.default.waveformPresentation
                draft.patch.appearance = nextAppearance
            case .statusBar:
                value.showStatusBar = false
            }
            draft.patch.workspace = value
        }
    }
}

struct StudioSlotControl: View {
    @EnvironmentObject private var state: AppState
    let index: Int
    var compact = false
    private var slots: [StudioRightPanelSlot] { state.studioWorkspace.rightPanelSlots }
    var body: some View {
        if slots.indices.contains(index) {
            let slot = slots[index]
            HStack(spacing: 8) {
                Menu {
                    ForEach(StudioRightPanelModule.allCases) { module in
                        Button(module.displayName) { change(module, slot.source) }
                            .disabled(module == .inspector && slots.indices.contains { $0 != index && slots[$0].tabs.contains(where: { $0.content == .inspector }) })
                    }
                } label: {
                    HStack(spacing: 5) {
                        Label(slot.content.displayName, systemImage: slot.content.systemImage)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                }
                .menuStyle(.button).buttonStyle(.textLink)
                .fixedSize()
                .accessibilityLabel(index == 0 ? "Upper pane" : "Lower pane")

                if compact {
                    Spacer(minLength: 4)
                }

                if slot.content == .inspector || slot.content == .upNext || slot.content == .meters {
                    Text(slot.source.displayName).font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .help(
                            slot.content == .inspector
                                ? "Inspector always follows your selection"
                                : (slot.content == .meters
                                   ? "Analytical Meters always follow live playback"
                                   : "Up Next always follows playback queue")
                        )
                } else {
                    Menu {
                        ForEach(StudioPanelSource.allCases, id: \.self) { source in
                            Button {
                                change(slot.content, source)
                            } label: {
                                if slot.source == source {
                                    Label(source.displayName, systemImage: "checkmark")
                                } else {
                                    Text(source.displayName)
                                }
                            }
                        }
                    } label: {
                        Text(slot.source.displayName)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Change source · \(slot.source.displayName)")
                    .accessibilityLabel("Source for \(slot.content.displayName)")
                }
                if compact {
                    Button { state.editWorkspace { $0.rightPanelSlots.remove(at: index) } } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close \(slot.content.displayName)")
                }
            }.controlSize(.small)
        }
    }
    private func change(_ module: StudioRightPanelModule, _ source: StudioPanelSource) {
        state.editWorkspace { if $0.rightPanelSlots.indices.contains(index) { $0.rightPanelSlots[index] = .init(content: module, source: source) } }
    }
}

extension StudioTransportExtra {
    var label: String {
        switch self {
        case .albumArt: String(localized: "Album Art")
        case .love: String(localized: "Love")
        case .rating: String(localized: "Rating")
        case .fileBadge: String(localized: "File Badge")
        case .measuredDR: String(localized: "DR")
        case .signalPath: String(localized: "Signal Path")
        case .shuffleRepeat: String(localized: "Shuffle/Repeat")
        case .queue: String(localized: "Queue")
        case .eq: String(localized: "EQ")
        case .volume: String(localized: "Volume")
        }
    }
}
