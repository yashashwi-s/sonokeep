import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - Column Browser Live Type-to-Filter Engine (Opus Spec §9.4)

public enum ColumnBrowserFilterEngine {
    private static let leadingArticles = ["the ", "a ", "an "]

    public static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func stripLeadingArticle(_ normalized: String) -> String {
        for article in leadingArticles {
            if normalized.hasPrefix(article), normalized.count > article.count {
                return String(normalized.dropFirst(article.count))
            }
        }
        return normalized
    }

    public static func matches(item: String, query: String) -> Bool {
        let normQuery = normalize(query)
        guard !normQuery.isEmpty else { return true }
        let normItem = normalize(item)
        if normItem.contains(normQuery) {
            return true
        }
        let strippedItem = stripLeadingArticle(normItem)
        if strippedItem.contains(normQuery) {
            return true
        }
        let strippedQuery = stripLeadingArticle(normQuery)
        if !strippedQuery.isEmpty && strippedItem.contains(strippedQuery) {
            return true
        }
        return false
    }

    public static func matchedRange(in item: String, query: String) -> Range<String.Index>? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = item.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
            return direct
        }
        let strippedQuery = stripLeadingArticle(trimmed.lowercased())
        if !strippedQuery.isEmpty,
           let strippedMatch = item.range(of: strippedQuery, options: [.caseInsensitive, .diacriticInsensitive]) {
            return strippedMatch
        }
        return nil
    }

    public static func filter(_ items: [String], query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter { matches(item: $0, query: trimmed) }
    }
}

public struct ColumnBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @FocusState private var focusedPaneIndex: Int?

    fileprivate struct PaneArtworkRepresentative: Equatable, Sendable {
        let hash: String?
        let path: String?
    }

    @State private var cachedPaneItems: [[String]] = []
    @State private var cachedPaneArtwork: [[String: PaneArtworkRepresentative]] = []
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

    private var keys: [String] { appState.studioWorkspace.browserFacetKeys }
    private var panes: [BrowserPaneField] { keys.compactMap(BrowserPaneField.init(rawValue:)) }
    private var left: Bool { appState.studioWorkspace.browserPlacement == .left }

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
        let layout = left ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 1))
        layout {
            ForEach(keys, id: \.self) { key in
                if let field = BrowserPaneField(rawValue: key), let paneIndex = panes.firstIndex(of: field) {
                    builtInPane(paneIndex, field)
                } else {
                    ExtraFacetPane(key: key)
                }
            }
        }
        .background(palette.hairline)
        .background(palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Column Browser")
        .accessibilityIdentifier("columnBrowser")
        .onAppear {
            recomputeCachedPanes()
        }
        .onChange(of: cacheKey) { _, _ in
            recomputeCachedPanes()
        }
        .onDisappear {
            computeTask?.cancel()
            computeTask = nil
        }
    }

    private func builtInPane(_ paneIndex: Int, _ field: BrowserPaneField) -> some View {
        let items = cachedPaneItems.indices.contains(paneIndex) ? cachedPaneItems[paneIndex] : []
        let artworkMap = cachedPaneArtwork.indices.contains(paneIndex) ? cachedPaneArtwork[paneIndex] : [:]
        return ColumnBrowserPane(
            paneIndex: paneIndex,
            field: field,
            canAdd: keys.count < 5,
            canRemove: keys.count > 2,
            items: items,
            artworkByValue: artworkMap,
            presentation: appState.studioWorkspace.browserPresentation,
            thumbnailSize: appState.studioWorkspace.thumbnailSize,
            isLeftRail: left,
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
            onPlayCurrentSelection: {
                let tracksToPlay = appState.displayedTracks
                if !tracksToPlay.isEmpty {
                    Task { await appState.playTracks(tracksToPlay) }
                }
            },
            onPlayNextItem: { value in
                focusedPaneIndex = paneIndex
                handleItemSelect(paneIndex: paneIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                let tracksToQueue = appState.displayedTracks
                if !tracksToQueue.isEmpty {
                    appState.playNext(tracksToQueue)
                }
            },
            onQueueItem: { value in
                focusedPaneIndex = paneIndex
                handleItemSelect(paneIndex: paneIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                let tracksToQueue = appState.displayedTracks
                if !tracksToQueue.isEmpty {
                    appState.appendToQueue(tracksToQueue)
                }
            },
            onFocusAdjacentPane: { delta in
                let next = paneIndex + delta
                if next >= 0 && next < panes.count {
                    focusedPaneIndex = next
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
        .frame(minWidth: 62, maxWidth: .infinity, maxHeight: .infinity)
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

        // P0-1 & M7: In virtualized large-library mode before full hydration, query distinct facets AND representative artwork directly from SQLite.
        if tracksSnapshot.isEmpty && appState.isVirtualizedLibraryMode && appState.libraryStats.totalTracks > 0 {
            let db = appState.database
            let sourceID = appState.virtualizedActiveSourceID
            computeTask = Task.detached(priority: .userInitiated) {
                let computed = (try? await db.fetchDistinctBrowserFacets(
                    fields: currentPanes,
                    sourceID: sourceID,
                    sourceNames: sourceNames
                )) ?? Array(repeating: [], count: currentPanes.count)
                let rawArtwork = (try? await db.fetchFacetRepresentativeArtwork(
                    fields: currentPanes,
                    sourceID: sourceID
                )) ?? Array(repeating: [:], count: currentPanes.count)
                let mappedArtwork: [[String: PaneArtworkRepresentative]] = rawArtwork.map { paneDict in
                    paneDict.mapValues { PaneArtworkRepresentative(hash: $0.hash, path: $0.path) }
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    cachedPaneItems = computed
                    cachedPaneArtwork = mappedArtwork
                }
            }
            return
        }

        if tracksSnapshot.count <= 4_000 {
            let computed = Self.computeCascadingPanes(
                tracks: tracksSnapshot,
                panes: currentPanes,
                selections: selections,
                destination: dest,
                sourceNames: sourceNames,
                virtualTags: vTags
            )
            cachedPaneItems = computed.items
            cachedPaneArtwork = computed.artwork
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
                cachedPaneItems = computed.items
                cachedPaneArtwork = computed.artwork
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
    ) -> (items: [[String]], artwork: [[String: PaneArtworkRepresentative]]) {
        let vEngine = VirtualTagEngine.shared
        let decadeDef = virtualTags.first(where: { $0.key == "decade" })

        var subset: [Track]
        if case .source(let sid) = destination {
            subset = tracks.filter { $0.sourceID == sid }
        } else {
            subset = tracks
        }

        var result: [[String]] = []
        var artworkResult: [[String: PaneArtworkRepresentative]] = []
        result.reserveCapacity(panes.count)
        artworkResult.reserveCapacity(panes.count)

        for field in panes {
            if Task.isCancelled { return ([], []) }
            let selected = selections[field]
            let hasSelection = (selected?.isEmpty == false)
            let captureArt = ColumnBrowserPane.supportsThumbnails(field)
            var uniqueByLower: [String: String] = [:]
            var artworkByKey: [String: PaneArtworkRepresentative] = [:]
            var nextSubset: [Track] = []
            if hasSelection {
                nextSubset.reserveCapacity(subset.count / 4)
            }
            let selectedLower: Set<String>? = selected.map { Set($0.map { $0.lowercased() }) }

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
                    // P2-16: case-fold genre keys so "indie rock" and "Indie Rock" merge cleanly
                    let key = (field == .genre) ? v.lowercased() : v
                    if let existing = uniqueByLower[key] {
                        // Prefer capitalized display label when merging case variants
                        if field == .genre, existing == existing.lowercased(), v != v.lowercased() {
                            uniqueByLower[key] = v
                        }
                    } else {
                        uniqueByLower[key] = v
                    }
                    if captureArt {
                        let existingArt = artworkByKey[key]
                        if existingArt == nil {
                            artworkByKey[key] = PaneArtworkRepresentative(hash: track.artworkHash, path: track.filePath)
                        } else if existingArt?.hash == nil, let h = track.artworkHash, !h.isEmpty {
                            artworkByKey[key] = PaneArtworkRepresentative(hash: h, path: track.filePath)
                        }
                    }
                    if !matched {
                        if field == .genre, let selectedLower, selectedLower.contains(key) {
                            matched = true
                        } else if let selected, selected.contains(v) {
                            matched = true
                        }
                    }
                }
                if matched {
                    nextSubset.append(track)
                }
            }

            result.append(uniqueByLower.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            if captureArt {
                var byDisplay: [String: PaneArtworkRepresentative] = [:]
                byDisplay.reserveCapacity(uniqueByLower.count)
                for (key, display) in uniqueByLower {
                    if let rep = artworkByKey[key] {
                        byDisplay[display] = rep
                    }
                }
                artworkResult.append(byDisplay)
            } else {
                artworkResult.append([:])
            }
            if hasSelection {
                subset = nextSubset
            }
        }

        return (result, artworkResult)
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
        guard panes.indices.contains(index), !keys.contains(newField.rawValue) else { return }
        let old = panes[index]
        appState.columnBrowserSelections.removeValue(forKey: old)
        appState.editWorkspace { $0.browserFacetKeys = keys.map { $0 == old.rawValue ? newField.rawValue : $0 } }
    }

    private func addPane(field: BrowserPaneField) {
        guard keys.count < 5, !keys.contains(field.rawValue) else { return }
        appState.editWorkspace { $0.browserFacetKeys.append(field.rawValue) }
    }

    private func removePane(at index: Int) {
        guard keys.count > 2, panes.indices.contains(index) else { return }
        let old = panes[index]
        appState.columnBrowserSelections.removeValue(forKey: old)
        appState.editWorkspace { $0.browserFacetKeys.removeAll { $0 == old.rawValue } }
    }
}

// MARK: - Single Pane

private struct ColumnBrowserPane: View {
    let paneIndex: Int
    let field: BrowserPaneField
    let canAdd: Bool
    let canRemove: Bool
    let items: [String]
    let artworkByValue: [String: ColumnBrowserView.PaneArtworkRepresentative]
    let presentation: StudioBrowserPresentation
    let thumbnailSize: StudioThumbnailSize
    let isLeftRail: Bool
    let selectedValues: Set<String>

    nonisolated static func supportsThumbnails(_ field: BrowserPaneField) -> Bool {
        switch field {
        case .artist, .albumArtist, .album, .genre: return true
        default: return false
        }
    }

    private var usesThumbnails: Bool {
        presentation == .thumbnails && Self.supportsThumbnails(field)
    }

    private var usesHorizontalThumbnailStrip: Bool {
        usesThumbnails && !isLeftRail
    }
    let isFocused: Bool
    let onSelectAll: () -> Void
    let onSelectItem: (String, Bool, [String]?) -> Void
    let onDoubleClickItem: (String) -> Void
    let onPlayCurrentSelection: () -> Void
    let onPlayNextItem: (String) -> Void
    let onQueueItem: (String) -> Void
    let onFocusAdjacentPane: (Int) -> Void
    let onChangeField: (BrowserPaneField) -> Void
    let onAddPane: (BrowserPaneField) -> Void
    let onRemovePane: () -> Void
    let onOpenGenreCleanup: () -> Void

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var anchorValue: String?
    @State private var filterText: String = ""
    @State private var isFilterVisible: Bool = false
    @State private var cachedFilteredItems: [String] = []
    @FocusState private var isFilterFieldFocused: Bool

    private var filteredItems: [String] {
        cachedFilteredItems
    }

    private func recomputeFilteredItems() {
        cachedFilteredItems = ColumnBrowserFilterEngine.filter(items, query: filterText)
    }

    private var genreCaseVariantGroupCount: Int {
        guard field == .genre else { return 0 }
        var groups: [String: Int] = [:]
        for item in filteredItems where !item.hasPrefix("(") {
            groups[item.lowercased(), default: 0] += 1
        }
        return groups.values.filter { $0 > 1 }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(isFocused ? palette.accent : Color.clear)
                .frame(height: 1.5)
            paneHeader
            if isFilterVisible || !filterText.isEmpty {
                paneFilterBar
            }
            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
            paneList
        }
        .background(palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ColumnBrowserView.paneAccessibilityLabel(for: field))
        .accessibilityIdentifier("columnBrowserPane.\(field.rawValue)")
        .focusable()
        .focusEffectDisabledIfAvailable()
        .onAppear {
            recomputeFilteredItems()
        }
        .onChange(of: items) { _, _ in
            recomputeFilteredItems()
        }
        .onChange(of: filterText) { _, _ in
            recomputeFilteredItems()
        }
        .onChange(of: field) { _, _ in
            clearPaneFilter()
            anchorValue = nil
            recomputeFilteredItems()
        }
        .onKeyPressIfAvailable(.upArrow) {
            if usesHorizontalThumbnailStrip {
                onFocusAdjacentPane(-1)
            } else {
                stepSelection(delta: -1)
            }
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            if usesHorizontalThumbnailStrip {
                onFocusAdjacentPane(1)
            } else {
                stepSelection(delta: 1)
            }
            return .handled
        }
        .onKeyPressIfAvailable(.leftArrow) {
            guard !isFilterFieldFocused else { return .ignored }
            if usesHorizontalThumbnailStrip {
                stepSelection(delta: -1)
            } else {
                onFocusAdjacentPane(-1)
            }
            return .handled
        }
        .onKeyPressIfAvailable(.rightArrow) {
            guard !isFilterFieldFocused else { return .ignored }
            if usesHorizontalThumbnailStrip {
                stepSelection(delta: 1)
            } else {
                onFocusAdjacentPane(1)
            }
            return .handled
        }
        .onKeyPressIfAvailable(.return) {
            guard !isFilterFieldFocused else { return .ignored }
            onPlayCurrentSelection()
            return .handled
        }
        .onKeyPressIfAvailable(.escape) {
            if isFilterVisible || !filterText.isEmpty {
                clearPaneFilter()
            } else {
                onSelectAll()
            }
            return .handled
        }
        .modifier(ColumnBrowserTypeToFilterModifier(
            onCharacterTyped: { ch in
                isFilterVisible = true
                filterText.append(ch)
                isFilterFieldFocused = true
            },
            onSelectAllFiltered: {
                let current = filteredItems
                guard !current.isEmpty else { return }
                onSelectItem(current[0], false, current)
            }
        ))
    }

    private func clearPaneFilter() {
        filterText = ""
        isFilterVisible = false
        isFilterFieldFocused = false
    }

    private var paneFilterBar: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryInk)
                .accessibilityHidden(true)

            TextField("Filter \(field.displayName)…", text: $filterText)
                .textFieldStyle(.plain)
                .font(SKTokens.captionFont(textSize))
                .focused($isFilterFieldFocused)
                .accessibilityLabel("Filter \(field.displayName)")
                .onKeyPressIfAvailable(.downArrow) {
                    isFilterFieldFocused = false
                    if let first = filteredItems.first {
                        anchorValue = first
                        onSelectItem(first, false, nil)
                    }
                    return .handled
                }
                .onKeyPressIfAvailable(.escape) {
                    clearPaneFilter()
                    return .handled
                }
                .onSubmit {
                    if let first = filteredItems.first {
                        anchorValue = first
                        onSelectItem(first, false, nil)
                    }
                }

            if !filterText.isEmpty {
                Button {
                    clearPaneFilter()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear \(field.displayName) filter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(palette.surface)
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
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("\(field.displayName) column pane field menu")

            Spacer(minLength: 4)

            Button {
                isFilterVisible.toggle()
                if isFilterVisible {
                    isFilterFieldFocused = true
                } else {
                    clearPaneFilter()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(filterText.isEmpty ? palette.tertiaryInk : palette.accent)
            }
            .buttonStyle(.plain)
            .help("Type to filter \(field.displayName)")
            .accessibilityLabel("Filter \(field.displayName)")

            Text("\(filteredItems.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .accessibilityLabel("\(filteredItems.count) \(field.displayName.lowercased()) \(filteredItems.count == 1 ? "item" : "items")")
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(palette.background)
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
            Group {
                if usesHorizontalThumbnailStrip {
                    thumbnailHorizontalStrip
                } else {
                    ScrollView {
                        LazyVStack(spacing: usesThumbnails ? 2 : 0) {
                            if usesThumbnails {
                                allThumbnailRailRow
                                    .id("__ALL__")
                                    .onTapGesture {
                                        anchorValue = nil
                                        onSelectAll()
                                    }
                            } else {
                                allRow
                                    .id("__ALL__")
                                    .onTapGesture {
                                        anchorValue = nil
                                        onSelectAll()
                                    }
                            }

                            ForEach(filteredItems, id: \.self) { item in
                                let selected = selectedValues.contains(item)
                                Group {
                                    if usesThumbnails {
                                        thumbnailRailRow(label: item, isSelected: selected)
                                    } else {
                                        paneRow(label: item, isSelected: selected)
                                    }
                                }
                                .id(item)
                                .onTapGesture {
                                    handleTap(on: item)
                                }
                                .contextMenu {
                                    paneItemContextMenu(for: item)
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
                                            .foregroundStyle(palette.secondaryInk)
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
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ColumnBrowserView.paneListAccessibilityLabel(for: field))
            .onChange(of: selectedValues) { _, newSel in
                if let first = newSel.first {
                    proxy.scrollTo(first, anchor: .center)
                }
            }
        }
    }

    private func handleTap(on item: String) {
        let event = NSApp.currentEvent
        if event?.clickCount == 2 {
            anchorValue = item
            onDoubleClickItem(item)
            return
        }
        let flags = event?.modifierFlags ?? []
        if flags.contains(.shift),
           let anchor = anchorValue,
           let anchorIdx = filteredItems.firstIndex(of: anchor),
           let targetIdx = filteredItems.firstIndex(of: item) {
            let lo = min(anchorIdx, targetIdx)
            let hi = max(anchorIdx, targetIdx)
            onSelectItem(item, false, Array(filteredItems[lo...hi]))
        } else {
            anchorValue = item
            let additive = flags.contains(.command)
            onSelectItem(item, additive, nil)
        }
    }

    @ViewBuilder
    private func paneItemContextMenu(for item: String) -> some View {
        Button("Play") {
            anchorValue = item
            onDoubleClickItem(item)
        }
        Button("Play Next") {
            anchorValue = item
            onPlayNextItem(item)
        }
        Button("Add to Queue") {
            anchorValue = item
            onQueueItem(item)
        }
    }

    private var thumbnailCornerRadius: CGFloat {
        let base = CGFloat(palette.resolved?.coverCorner.radiusPoints ?? 8)
        let thumbPt = CGFloat(thumbnailSize.points)
        if field == .artist || field == .albumArtist {
            return min(thumbPt / 2, max(6, base))
        }
        return min(10, base)
    }

    private var thumbnailHorizontalStrip: some View {
        let thumbPt = CGFloat(thumbnailSize.points)
        let cardWidth = max(62, thumbPt + 14)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 8) {
                allThumbnailTile(size: thumbPt, cardWidth: cardWidth)
                    .id("__ALL__")
                    .onTapGesture {
                        anchorValue = nil
                        onSelectAll()
                    }

                ForEach(filteredItems, id: \.self) { item in
                    let selected = selectedValues.contains(item)
                    thumbnailCard(label: item, isSelected: selected, size: thumbPt, cardWidth: cardWidth)
                        .id(item)
                        .onTapGesture { handleTap(on: item) }
                        .contextMenu { paneItemContextMenu(for: item) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .overlay(alignment: .trailing) {
            if filteredItems.count > 2 {
                LinearGradient(
                    colors: [palette.surface.opacity(0), palette.surface.opacity(0.92)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 24)
                .allowsHitTesting(false)
            }
        }
    }

    private func allThumbnailTile(size: CGFloat, cardWidth: CGFloat) -> some View {
        let isAllSelected = selectedValues.isEmpty
        return VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: thumbnailCornerRadius, style: .continuous)
                    .fill(isAllSelected ? selectedRowFill : palette.background)
                Image(systemName: field == .album ? "square.stack" : (field == .genre ? "tag" : "person.2"))
                    .font(.system(size: max(14, size * 0.34), weight: .medium))
                    .foregroundStyle(isAllSelected ? palette.accentText : palette.secondaryInk)
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: thumbnailCornerRadius, style: .continuous)
                    .stroke(isAllSelected ? palette.selectionBorder : palette.hairline, lineWidth: isAllSelected ? 2 : 0.75)
            )
            Text("All")
                .font(SKTokens.captionFont(textSize))
                .fontWeight(isAllSelected ? .semibold : .regular)
                .foregroundStyle(isAllSelected ? palette.ink : palette.secondaryInk)
                .lineLimit(1)
        }
        .frame(width: cardWidth)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ColumnBrowserView.allRowAccessibilityLabel(for: field, count: filteredItems.count))
        .accessibilityAddTraits(isAllSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func thumbnailCard(label: String, isSelected: Bool, size: CGFloat, cardWidth: CGFloat) -> some View {
        let rep = artworkByValue[label]
        return VStack(spacing: 4) {
            CachedArtworkView(
                hash: rep?.hash,
                fallbackPath: rep?.path,
                size: size,
                cornerRadius: thumbnailCornerRadius
            )
            .overlay(
                RoundedRectangle(cornerRadius: thumbnailCornerRadius, style: .continuous)
                    .stroke(isSelected ? palette.selectionBorder : palette.hairline.opacity(0.6), lineWidth: isSelected ? 2 : 0.75)
            )
            Text(highlightedLabel(for: label, isSelected: isSelected))
                .font(SKTokens.captionFont(textSize))
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? selectedRowForeground : palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: cardWidth)
        }
        .frame(width: cardWidth)
        .padding(.vertical, 2)
        .background(
            isSelected ? selectedRowFill.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(field.displayName)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var allThumbnailRailRow: some View {
        let isAllSelected = selectedValues.isEmpty
        let railThumb = CGFloat(thumbnailSize.points)
        return HStack(spacing: 8) {
            if isAllSelected && !usesNativeStudioSystemSelection {
                Capsule().fill(palette.selectionBorder).frame(width: 3, height: max(18, railThumb - 6))
            }
            ZStack {
                RoundedRectangle(cornerRadius: min(6, thumbnailCornerRadius), style: .continuous)
                    .fill(palette.background)
                Image(systemName: field == .album ? "square.stack" : (field == .genre ? "tag" : "person.2"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isAllSelected ? palette.accentText : palette.secondaryInk)
            }
            .frame(width: railThumb, height: railThumb)
            .overlay(
                RoundedRectangle(cornerRadius: min(6, thumbnailCornerRadius), style: .continuous)
                    .stroke(palette.hairline, lineWidth: 0.75)
            )
            Text("All \(field.displayName.lowercased())s")
                .font(SKTokens.bodyFont(textSize, weight: isAllSelected ? .medium : .regular))
                .foregroundStyle(isAllSelected ? selectedRowForeground : palette.ink)
                .lineLimit(1)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            isAllSelected ? selectedRowFill : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ColumnBrowserView.allRowAccessibilityLabel(for: field, count: filteredItems.count))
        .accessibilityAddTraits(isAllSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func thumbnailRailRow(label: String, isSelected: Bool) -> some View {
        let rep = artworkByValue[label]
        let railThumb = CGFloat(thumbnailSize.points)
        return HStack(spacing: 8) {
            if isSelected && !usesNativeStudioSystemSelection {
                Capsule().fill(palette.selectionBorder).frame(width: 3, height: max(18, railThumb - 6))
            }
            CachedArtworkView(
                hash: rep?.hash,
                fallbackPath: rep?.path,
                size: railThumb,
                cornerRadius: min(6, thumbnailCornerRadius)
            )
            Text(highlightedLabel(for: label, isSelected: isSelected))
                .font(SKTokens.bodyFont(textSize, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? selectedRowForeground : palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            isSelected ? selectedRowFill : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(field.displayName)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var usesNativeStudioSystemSelection: Bool {
        false
    }

    private var selectedRowFill: Color {
        if usesNativeStudioSystemSelection {
            return isFocused
                ? Color(nsColor: .selectedContentBackgroundColor)
                : Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        }
        return isFocused ? palette.selectionBackground : palette.selectionUnfocusedBackground
    }

    private var selectedRowForeground: Color {
        if isFocused && usesNativeStudioSystemSelection {
            return Color(nsColor: .alternateSelectedControlTextColor)
        }
        return palette.ink
    }

    private var allRow: some View {
        let isAllSelected = selectedValues.isEmpty
        return HStack(spacing: 6) {
            if isAllSelected && !usesNativeStudioSystemSelection {
                Capsule()
                    .fill(palette.selectionBorder)
                    .frame(width: 3, height: 14)
            }
            Text(field == .hiRes ? "All qualities" : "All \(field.displayName.lowercased())s").lineLimit(1)
                .font(SKTokens.bodyFont(textSize, weight: isAllSelected ? .medium : .regular))
                .foregroundStyle(isAllSelected ? selectedRowForeground : palette.ink)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, CGFloat(rowDensity.browserRowVerticalPadding))
        .background(
            isAllSelected ? selectedRowFill : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ColumnBrowserView.allRowAccessibilityLabel(for: field, count: filteredItems.count))
        .accessibilityAddTraits(isAllSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func highlightedLabel(for label: String, isSelected: Bool) -> AttributedString {
        var attributed = AttributedString(label)
        if !filterText.isEmpty,
           let range = ColumnBrowserFilterEngine.matchedRange(in: label, query: filterText),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].font = SKTokens.bodyFont(textSize, weight: .semibold)
            attributed[lower..<upper].backgroundColor = (isSelected && isFocused && usesNativeStudioSystemSelection)
                ? Color.white.opacity(0.22)
                : palette.accentSoftFill
        }
        return attributed
    }

    private func paneRow(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            if isSelected && !usesNativeStudioSystemSelection {
                Capsule()
                    .fill(palette.selectionBorder)
                    .frame(width: 3, height: 14)
            }
            Text(highlightedLabel(for: label, isSelected: isSelected))
                .font(SKTokens.bodyFont(textSize, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? selectedRowForeground : palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, CGFloat(rowDensity.browserRowVerticalPadding))
        .background(
            isSelected ? selectedRowFill : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(field.displayName)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func stepSelection(delta: Int) {
        let activeItems = filteredItems
        guard !activeItems.isEmpty else { return }
        if selectedValues.isEmpty {
            if delta > 0, let first = activeItems.first {
                anchorValue = first
                onSelectItem(first, false, nil)
            }
            return
        }
        let selectedIndices = activeItems.enumerated().compactMap { selectedValues.contains($0.element) ? $0.offset : nil }
        guard !selectedIndices.isEmpty else {
            if let first = activeItems.first {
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
        } else if nextIdx < activeItems.count {
            let nextItem = activeItems[nextIdx]
            anchorValue = nextItem
            onSelectItem(nextItem, false, nil)
        }
    }
}

private struct ColumnBrowserTypeToFilterModifier: ViewModifier {
    let onCharacterTyped: (String) -> Void
    let onSelectAllFiltered: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.onKeyPress(phases: .down) { press in
                if press.modifiers == .command, press.characters.lowercased() == "a" {
                    onSelectAllFiltered()
                    return .handled
                }
                guard press.modifiers.isEmpty || press.modifiers == .shift else {
                    return .ignored
                }
                let chars = press.characters
                guard chars.count == 1,
                      let scalar = chars.unicodeScalars.first,
                      CharacterSet.alphanumerics.contains(scalar) else {
                    return .ignored
                }
                onCharacterTyped(chars)
                return .handled
            }
        } else {
            content
        }
    }
}

private struct ExtraFacetPane: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var palette
    let key: String
    @State private var items: [String] = []
    private var field: String { String(key.split(separator: ":", maxSplits: 1).last ?? "") }
    private var selection: Set<String> { state.extraFacetSelections[key] ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field).font(.headline).lineLimit(1).padding(.horizontal, 8).padding(.top, 6)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(nil)
                    ForEach(items, id: \.self) { row($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.surface)
        .task(id: "\(key)|\(state.libraryDataRevision)|\(state.virtualizedActiveSourceID?.uuidString ?? "")") {
            let db = state.database
            let source = state.virtualizedActiveSourceID
            let tracks = state.allTracks
            let tags = state.virtualTags
            let virtualized = state.isVirtualizedLibraryMode
            var distinct = Set<String>()
            var offset = 0
            repeat {
                let batch: [Track]
                if tracks.isEmpty && virtualized {
                    batch = (try? await db.fetchAllTracks(limit: 512, offset: offset)) ?? []
                } else {
                    batch = Array(tracks.dropFirst(offset).prefix(512))
                }
                if Task.isCancelled { return }
                for t in batch where source == nil || t.sourceID == source {
                    distinct.formUnion(AppState.extraValues(key, t, tags))
                }
                offset += batch.count
                if batch.count < 512 { break }
                await Task.yield()
            } while !Task.isCancelled
            items = distinct.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    private func row(_ item: String?) -> some View {
        let selected = item.map { selection.contains($0) } ?? selection.isEmpty
        return Button {
            if let item {
                if NSEvent.modifierFlags.contains(.command) {
                    state.extraFacetSelections[key, default: []].formSymmetricDifference([item])
                } else { state.extraFacetSelections[key] = [item] }
            } else { state.extraFacetSelections.removeValue(forKey: key) }
        } label: {
            Text(item ?? "All \(field)").lineLimit(1).padding(.horizontal, 9).frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 23).background(selected ? palette.selectionUnfocusedBackground : Color.clear)
                .overlay(alignment: .leading) { if selected { Rectangle().fill(palette.selectionBorder).frame(width: 3) } }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
