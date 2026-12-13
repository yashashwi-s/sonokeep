import SwiftUI
import SonoKeepCore

struct StudioArranger: View {
    @EnvironmentObject var state: AppState
    @Environment(\.skPalette) private var p
    @State private var customKey = ""
    private var w: StudioWorkspaceExtensions {
        var value = state.studioWorkspace
        value.viewMode = state.studioCenterMode
        return value
    }

    private func bind<T>(_ key: WritableKeyPath<StudioWorkspaceExtensions,T>) -> Binding<T> {
        Binding(get: { w[keyPath: key] }, set: { v in state.editWorkspace { $0[keyPath: key] = v } })
    }
    private func zone(_ id: StudioZone, _ title: String, visible: Bool = true) -> some View {
        let selected = state.studioZone == id
        return Button { state.studioZone = id } label: {
            Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center)
                .foregroundStyle(selected ? p.accentText : p.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected ? p.accentSoftFill : p.surface, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? p.selectionBorder : p.hairline,
                    style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: visible ? [] : [3, 2])))
        }.buttonStyle(.plain).accessibilityLabel(id.rawValue)
    }

    private var diagram: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                VStack(spacing: 4) {
                    zone(.sidebar, "Sidebar", visible: state.studioSidebar)
                    if w.sidebarArtworkMode != .off { zone(.sidebar, "Art").frame(height: w.sidebarArtworkMode == .sleeve ? 44 : 22) }
                }.frame(width: 48)
                if w.browserPlacement == .left { zone(.filters, "Filters", visible: state.studioFilters).frame(width: 40) }
                VStack(spacing: 4) {
                    if w.browserPlacement == .top { zone(.filters, "Filters", visible: state.studioFilters).frame(height: 28) }
                    zone(.center, w.viewMode.displayName)
                }
                GeometryReader { rightGeo in
                    let available = max(1, rightGeo.size.height - (w.rightPanelSlots.count == 2 ? 4 : 0))
                    let topFraction = min(0.75, max(0.25, w.rightPanelSplitFraction))
                    VStack(spacing: 4) {
                        if w.rightPanelSlots.isEmpty {
                            zone(.right, "Right", visible: false)
                        } else if w.rightPanelSlots.count == 1 {
                            zone(.right, w.rightPanelSlots[0].content.displayName)
                        } else {
                            zone(.right, w.rightPanelSlots[0].content.displayName)
                                .frame(height: available * topFraction)
                            zone(.right, w.rightPanelSlots[1].content.displayName)
                                .frame(height: available * (1 - topFraction))
                        }
                    }
                }.frame(width: 62)
            }
            zone(.player, "Transport · \(Int(w.transportHeight.nominalPoints)) pt").frame(height: 26)
        }.padding(6).frame(height: 146).background(p.background, in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Editing \(state.activeLayout.name) · This layout").font(.headline).lineLimit(2)
            diagram
            Text("Select an area to customize")
                .font(.caption)
                .foregroundStyle(p.secondaryInk)
            HStack {
                Text(state.studioZone.rawValue).font(.headline)
                Spacer()
                Button("Reset") { reset() }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.accentText)
                    .help("Reset \(state.studioZone.rawValue)")
            }
            switch state.studioZone {
            case .sidebar:
                Toggle("Show Sidebar", isOn: Binding(get: { state.studioSidebar }, set: { value in state.editDetails { $0.sidebar = value } }))
                studioPicker("Artwork Card", bind(\.sidebarArtworkMode), \.displayName, isStudioPass: \.isStudioPass)
                Toggle("Hide empty sections", isOn: bind(\.hideEmptySidebarSections))
            case .filters: filters
            case .center:
                studioPicker("View", bind(\.viewMode), \.displayName, isStudioPass: \.isStudioPass)
                if w.viewMode == .albums || state.destination == .albums { StudioCaptionControls() }
            case .right: panels
            case .player:
                studioPicker("Height", bind(\.transportHeight), \.displayName, isStudioPass: \.isStudioPass)
                studioPicker("Seekbar", bind(\.seekbarStyle), \.displayName, isStudioPass: \.isStudioPass)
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
            }
        }.controlSize(.small)
    }

    private var filters: some View {
        Group {
            Toggle("Show Filters", isOn: Binding(get: { state.studioFilters }, set: { v in state.editDetails { $0.filters = v } }))
            studioPicker("Placement", bind(\.browserPlacement), \.displayName, isStudioPass: \.isStudioPass)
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
                    Menu("Virtual Tags") {
                        ForEach(state.virtualTags) { v in Button(v.displayName) { add("virtual:" + v.key) } }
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
                options: [(0, "Hidden"), (1, "One Pane"), (2, "Split")],
                selection: Binding(get: { w.rightPanelSlots.count }, set: { count in
                    state.editWorkspace { value in
                        value.rightPanelSlots = Array(value.rightPanelSlots.prefix(count))
                        while value.rightPanelSlots.count < count {
                            value.rightPanelSlots.append(.init(content: value.rightPanelSlots.isEmpty ? .artwork : .upNext))
                        }
                    }
                })
            )
            .accessibilityLabel("Right Side Panes")
            ForEach(w.rightPanelSlots.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    if w.rightPanelSlots.count == 2 {
                        Text(i == 0 ? "Top" : "Bottom")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(p.secondaryInk)
                    }
                    StudioSlotControl(index: i)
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
                value.browserFacetKeys = base.browserFacetKeys
            case .center:
                value.viewMode = base.viewMode
                value.albumCaptionTemplate = .standard
                value.albumCoverZoomPoints = 160
            case .right:
                value.rightPanelSlots = base.rightPanelSlots
                value.rightPanelSplitFraction = 0.44
            case .player:
                value.transportHeight = .compact
                value.seekbarStyle = base.seekbarStyle
                value.transportExtras = base.transportExtras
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
                            .disabled(module == .inspector && slots.indices.contains { $0 != index && slots[$0].content == .inspector })
                    }
                } label: { Label(slot.content.displayName, systemImage: slot.content.systemImage) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(index == 0 ? "Upper pane" : "Lower pane")

                if compact {
                    Spacer(minLength: 4)
                }

                if slot.content == .inspector || slot.content == .upNext {
                    Text(slot.source.displayName).font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .help(slot.content == .inspector ? "Inspector always follows your selection" : "Up Next always follows playback queue")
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
        case .albumArt: "Album Art"
        case .love: "Love"
        case .rating: "Rating"
        case .fileBadge: "File Badge"
        case .measuredDR: "DR"
        case .signalPath: "Signal Path"
        case .shuffleRepeat: "Shuffle/Repeat"
        case .queue: "Queue"
        case .eq: "EQ"
        case .volume: "Volume"
        }
    }
}
