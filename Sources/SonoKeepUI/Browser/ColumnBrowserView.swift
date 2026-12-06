import AppKit
import SwiftUI
import SonoKeepCore

public struct ColumnBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @FocusState private var focusedPaneIndex: Int?

    @State private var cachedPaneItems: [[String]] = []
    @State private var computeTask: Task<Void, Never>?

    public init() {}

    public static func paneAccessibilityLabel(for field: BrowserPaneField) -> String {
        "\(field.displayName) column browser"
    }

    public static func paneListAccessibilityLabel(for field: BrowserPaneField) -> String {
        "\(field.displayName) list"
    }

    public static func allRowAccessibilityLabel(for field: BrowserPaneField, count: Int) -> String {
        "All \(field.displayName) (\(count) \(count == 1 ? "item" : "items"))"
    }

    private var panes: [BrowserPaneField] {
        let configured = appState.activeLayout.columnBrowserPanes
        if configured.isEmpty {
            return [.genre, .albumArtist, .album]
        }
        return Array(configured.prefix(4))
    }

    private struct CacheKey: Equatable {
        let tracksToken: TrackCollectionToken
        let panes: [BrowserPaneField]
        let selections: [BrowserPaneField: Set<String>]
        let destination: SidebarDestination
        let sourceCount: Int
        let virtualTagCount: Int
    }

    private var cacheKey: CacheKey {
        CacheKey(
            tracksToken: TrackCollectionToken(tracks: appState.allTracks, revisionHint: appState.tagTransactions.count),
            panes: panes,
            selections: appState.columnBrowserSelections,
            destination: appState.destination,
            sourceCount: appState.sources.count,
            virtualTagCount: appState.virtualTags.count
        )
    }

    public var body: some View {
        HSplitView {
            ForEach(Array(panes.enumerated()), id: \.offset) { paneIndex, field in
                let items = cachedPaneItems.indices.contains(paneIndex) ? cachedPaneItems[paneIndex] : []
                ColumnBrowserPane(
                    paneIndex: paneIndex,
                    field: field,
                    canAdd: panes.count < 4,
                    canRemove: panes.count > 2,
                    items: items,
                    selectedValues: appState.columnBrowserSelections[field] ?? [],
                    isFocused: focusedPaneIndex == paneIndex,
                    onSelectAll: {
                        focusedPaneIndex = paneIndex
                        clearPaneAndDownstream(from: paneIndex)
                    },
                    onSelectItem: { value, isAdditive, rangeValues in
                        focusedPaneIndex = paneIndex
                        handleItemSelect(
                            paneIndex: paneIndex,
                            field: field,
                            value: value,
                            additive: isAdditive,
                            rangeValues: rangeValues
                        )
                    },
                    onDoubleClickItem: { value in
                        focusedPaneIndex = paneIndex
                        handleItemSelect(paneIndex: paneIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                        let tracksToPlay = appState.displayedTracks
                        if !tracksToPlay.isEmpty {
                            Task { await appState.playTracks(tracksToPlay) }
                        }
                    },
                    onChangeField: { newField in
                        replacePaneField(at: paneIndex, with: newField)
                    },
                    onAddPane: { newField in
                        addPane(field: newField)
                    },
                    onRemovePane: {
                        removePane(at: paneIndex)
                    },
                    onOpenGenreCleanup: {
                        appState.destination = .genreCleanup
                    }
                )
                .focused($focusedPaneIndex, equals: paneIndex)
                .frame(minWidth: 140, idealWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minHeight: 140, idealHeight: 180, maxHeight: 240)
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Column Browser")
        .accessibilityIdentifier("columnBrowser")
        .onAppear {
            recomputeCachedPanes()
        }
        .onChange(of: cacheKey) { _ in
            recomputeCachedPanes()
        }
        .onDisappear {
            computeTask?.cancel()
            computeTask = nil
        }
    }

    // MARK: - Single-Pass Cascading Cache Computation

    private func recomputeCachedPanes() {
        computeTask?.cancel()
        computeTask = nil

        let currentPanes = panes
        let selections = appState.columnBrowserSelections
        let dest = appState.destination
        let sourceNames = Dictionary(uniqueKeysWithValues: appState.sources.map { ($0.id, $0.name) })
        let vTags = appState.virtualTags
        let tracksSnapshot = appState.allTracks

        if tracksSnapshot.count <= 4_000 {
            cachedPaneItems = Self.computeCascadingPanes(
                tracks: tracksSnapshot,
                panes: currentPanes,
                selections: selections,
                destination: dest,
                sourceNames: sourceNames,
                virtualTags: vTags
            )
            return
        }

        computeTask = Task.detached(priority: .userInitiated) {
            let computed = Self.computeCascadingPanes(
                tracks: tracksSnapshot,
                panes: currentPanes,
                selections: selections,
                destination: dest,
                sourceNames: sourceNames,
                virtualTags: vTags
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                cachedPaneItems = computed
            }
        }
    }

    private nonisolated static func computeCascadingPanes(
        tracks: [Track],
        panes: [BrowserPaneField],
        selections: [BrowserPaneField: Set<String>],
        destination: SidebarDestination,
        sourceNames: [UUID: String],
        virtualTags: [VirtualTagDefinition]
    ) -> [[String]] {
        let vEngine = VirtualTagEngine.shared
        let decadeDef = virtualTags.first(where: { $0.key == "decade" })

        var subset: [Track]
        if case .source(let sid) = destination {
            subset = tracks.filter { $0.sourceID == sid }
        } else {
            subset = tracks
        }

        var result: [[String]] = []
        result.reserveCapacity(panes.count)

        for field in panes {
            if Task.isCancelled { return [] }
            let selected = selections[field]
            let hasSelection = (selected?.isEmpty == false)
            var unique = Set<String>()
            var nextSubset: [Track] = []
            if hasSelection {
                nextSubset.reserveCapacity(subset.count / 4)
            }

            for track in subset {
                let vals = fieldValues(
                    for: field,
                    track: track,
                    vEngine: vEngine,
                    decadeDef: decadeDef,
                    sourceNames: sourceNames
                )
                var matched = false
                for v in vals {
                    unique.insert(v)
                    if let selected, !matched, selected.contains(v) {
                        matched = true
                    }
                }
                if matched {
                    nextSubset.append(track)
                }
            }

            result.append(unique.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            if hasSelection {
                subset = nextSubset
            }
        }

        return result
    }

    private nonisolated static func fieldValues(
        for field: BrowserPaneField,
        track: Track,
        vEngine: VirtualTagEngine,
        decadeDef: VirtualTagDefinition?,
        sourceNames: [UUID: String]
    ) -> [String] {
        switch field {
        case .genre: return track.genres.isEmpty ? ["(No Genre)"] : track.genres
        case .albumArtist: return [track.albumArtistDisplay.isEmpty ? "(Unknown Artist)" : track.albumArtistDisplay]
        case .artist: return track.artists.isEmpty ? ["(Unknown Artist)"] : track.artists
        case .album: return [track.album.isEmpty ? "(No Album)" : track.album]
        case .composer: return track.composers.isEmpty ? ["(No Composer)"] : track.composers
        case .work: return [track.work?.isEmpty == false ? track.work! : "(No Work)"]
        case .conductor: return track.conductors.isEmpty ? ["(No Conductor)"] : track.conductors
        case .year: return [track.year.map(String.init) ?? "(Unknown Year)"]
        case .decade:
            if let decadeDef {
                return [vEngine.evaluate(definition: decadeDef, for: track)]
            }
            return [track.year.map { "\(($0 / 10) * 10)s" } ?? "Unknown"]
        case .format: return [track.format.displayName]
        case .hiRes: return [track.computedIsHiRes ? "Hi-Res" : (track.isLossless ? "CD Lossless" : "Lossy")]
        case .recordLabel: return [track.recordLabel?.isEmpty == false ? track.recordLabel! : "(No Label)"]
        case .source: return [track.sourceID.flatMap { sourceNames[$0] } ?? "(Unassigned)"]
        }
    }

    // MARK: - Cascading Selection & Pane Configuration

    private func handleItemSelect(
        paneIndex: Int,
        field: BrowserPaneField,
        value: String,
        additive: Bool,
        rangeValues: [String]? = nil,
        toggleOffIfSingle: Bool = true
    ) {
        if let rangeValues, !rangeValues.isEmpty {
            appState.columnBrowserSelections[field] = Set(rangeValues)
        } else if additive {
            var current = appState.columnBrowserSelections[field] ?? []
            if current.contains(value) {
                current.remove(value)
            } else {
                current.insert(value)
            }
            appState.columnBrowserSelections[field] = current
        } else {
            var set = appState.columnBrowserSelections[field] ?? []
            if toggleOffIfSingle && set.contains(value) && set.count == 1 {
                set.removeAll()
            } else {
                set = [value]
            }
            appState.columnBrowserSelections[field] = set
        }

        let currentPanes = panes
        if paneIndex + 1 < currentPanes.count {
            for nextIdx in (paneIndex + 1)..<currentPanes.count {
                appState.columnBrowserSelections.removeValue(forKey: currentPanes[nextIdx])
            }
        }
        appState.recomputeDisplayedTracks()
    }

    private func clearPaneAndDownstream(from paneIndex: Int) {
        let currentPanes = panes
        for idx in paneIndex..<currentPanes.count {
            appState.columnBrowserSelections.removeValue(forKey: currentPanes[idx])
        }
        appState.recomputeDisplayedTracks()
    }

    private func replacePaneField(at index: Int, with newField: BrowserPaneField) {
        var updated = panes
        guard updated.indices.contains(index) else { return }
        let oldField = updated[index]
        updated[index] = newField
        appState.columnBrowserSelections.removeValue(forKey: oldField)
        appState.activeLayout.columnBrowserPanes = updated
        appState.persistActiveLayoutEdits()
        appState.recomputeDisplayedTracks()
    }

    private func addPane(field: BrowserPaneField) {
        var updated = panes
        guard updated.count < 4 else { return }
        updated.append(field)
        appState.activeLayout.columnBrowserPanes = updated
        appState.persistActiveLayoutEdits()
        appState.recomputeDisplayedTracks()
    }

    private func removePane(at index: Int) {
        var updated = panes
        guard updated.count > 2, updated.indices.contains(index) else { return }
        let removed = updated.remove(at: index)
        appState.columnBrowserSelections.removeValue(forKey: removed)
        appState.activeLayout.columnBrowserPanes = updated
        appState.persistActiveLayoutEdits()
        appState.recomputeDisplayedTracks()
    }
}

// MARK: - Single Pane

private struct ColumnBrowserPane: View {
    let paneIndex: Int
    let field: BrowserPaneField
    let canAdd: Bool
    let canRemove: Bool
    let items: [String]
    let selectedValues: Set<String>
    let isFocused: Bool
    let onSelectAll: () -> Void
    let onSelectItem: (String, Bool, [String]?) -> Void
    let onDoubleClickItem: (String) -> Void
    let onChangeField: (BrowserPaneField) -> Void
    let onAddPane: (BrowserPaneField) -> Void
    let onRemovePane: () -> Void
    let onOpenGenreCleanup: () -> Void

    @State private var anchorValue: String?

    private var genreCaseVariantGroupCount: Int {
        guard field == .genre else { return 0 }
        var groups: [String: Int] = [:]
        for item in items where !item.hasPrefix("(") {
            groups[item.lowercased(), default: 0] += 1
        }
        return groups.values.filter { $0 > 1 }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            paneHeader
            Divider()
            paneList
        }
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ColumnBrowserView.paneAccessibilityLabel(for: field))
        .accessibilityIdentifier("columnBrowserPane.\(field.rawValue)")
        .focusable()
        .focusEffectDisabledIfAvailable()
        .onKeyPressIfAvailable(.upArrow) {
            stepSelection(delta: -1)
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            stepSelection(delta: 1)
            return .handled
        }
        .onKeyPressIfAvailable(.escape) {
            onSelectAll()
            return .handled
        }
    }

    private var paneHeader: some View {
        HStack(spacing: 4) {
            Menu {
                Section("Change Field") {
                    Picker(
                        "Change Field",
                        selection: Binding<BrowserPaneField>(
                            get: { field },
                            set: { onChangeField($0) }
                        )
                    ) {
                        ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                            Text(candidate.displayName).tag(candidate)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if canAdd {
                    Divider()
                    Menu("Add Pane") {
                        ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                            Button(candidate.displayName) {
                                onAddPane(candidate)
                            }
                        }
                    }
                }
                if canRemove {
                    Divider()
                    Button("Remove Pane", role: .destructive) {
                        onRemovePane()
                    }
                }
            } label: {
                Text(field.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("\(field.displayName) column pane field menu")

            Spacer(minLength: 4)

            Text("\(items.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(items.count) \(field.displayName.lowercased()) \(items.count == 1 ? "item" : "items")")
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Color(nsColor: .windowBackgroundColor))
        .contextMenu {
            Menu("Change Field") {
                Picker(
                    "Change Field",
                    selection: Binding<BrowserPaneField>(
                        get: { field },
                        set: { onChangeField($0) }
                    )
                ) {
                    ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                        Text(candidate.displayName).tag(candidate)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if canAdd {
                Menu("Add Pane") {
                    ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                        Button(candidate.displayName) {
                            onAddPane(candidate)
                        }
                    }
                }
            }
            if canRemove {
                Divider()
                Button("Remove Pane", role: .destructive) {
                    onRemovePane()
                }
            }
        }
    }

    private var paneList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    allRow
                        .id("__ALL__")
                        .onTapGesture {
                            anchorValue = nil
                            onSelectAll()
                        }

                    ForEach(items, id: \.self) { item in
                        let selected = selectedValues.contains(item)
                        paneRow(label: item, isSelected: selected)
                            .id(item)
                            .onTapGesture {
                                let event = NSApp.currentEvent
                                if event?.clickCount == 2 {
                                    anchorValue = item
                                    onDoubleClickItem(item)
                                    return
                                }
                                let flags = event?.modifierFlags ?? []
                                if flags.contains(.shift),
                                   let anchor = anchorValue,
                                   let anchorIdx = items.firstIndex(of: anchor),
                                   let targetIdx = items.firstIndex(of: item) {
                                    let lo = min(anchorIdx, targetIdx)
                                    let hi = max(anchorIdx, targetIdx)
                                    onSelectItem(item, false, Array(items[lo...hi]))
                                } else {
                                    anchorValue = item
                                    let additive = flags.contains(.command)
                                    onSelectItem(item, additive, nil)
                                }
                            }
                    }

                    let variantCount = genreCaseVariantGroupCount
                    if variantCount > 0 {
                        Button {
                            onOpenGenreCleanup()
                        } label: {
                            HStack {
                                Text("\(variantCount) case variant\(variantCount == 1 ? "" : "s") · Clean Up…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clean up \(variantCount) genre case \(variantCount == 1 ? "variant" : "variants")")
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ColumnBrowserView.paneListAccessibilityLabel(for: field))
            .onChange(of: selectedValues) { newSel in
                if let first = newSel.first {
                    proxy.scrollTo(first, anchor: .center)
                }
            }
        }
    }

    private var allRow: some View {
        let isAllSelected = selectedValues.isEmpty
        return HStack(spacing: 4) {
            Text("All")
                .font(.callout.weight(isAllSelected ? .medium : .regular))
                .foregroundStyle(isAllSelected && isFocused ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            isAllSelected
                ? (isFocused ? Color(nsColor: .selectedContentBackgroundColor) : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ColumnBrowserView.allRowAccessibilityLabel(for: field, count: items.count))
        .accessibilityAddTraits(isAllSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func paneRow(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.callout)
                .foregroundStyle(isSelected && isFocused ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            isSelected
                ? (isFocused ? Color(nsColor: .selectedContentBackgroundColor) : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(field.displayName)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func stepSelection(delta: Int) {
        guard !items.isEmpty else { return }
        if selectedValues.isEmpty {
            if delta > 0, let first = items.first {
                anchorValue = first
                onSelectItem(first, false, nil)
            }
            return
        }
        let selectedIndices = items.enumerated().compactMap { selectedValues.contains($0.element) ? $0.offset : nil }
        guard !selectedIndices.isEmpty else {
            if let first = items.first {
                anchorValue = first
                onSelectItem(first, false, nil)
            }
            return
        }
        let referenceIdx = delta > 0 ? (selectedIndices.last ?? 0) : (selectedIndices.first ?? 0)
        let nextIdx = referenceIdx + delta
        if nextIdx < 0 {
            anchorValue = nil
            onSelectAll()
        } else if nextIdx < items.count {
            let nextItem = items[nextIdx]
            anchorValue = nextItem
            onSelectItem(nextItem, false, nil)
        }
    }
}
