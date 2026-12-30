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
        return items.filter { item in
            if matches(item: item, query: trimmed) { return true }
            // "(No Genre)" is shown in the language of the app.
            let shown = ActiveFilterRules.shownValue(item)
            return shown != item && matches(item: shown, query: trimmed)
        }
    }
}

public struct ColumnBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @FocusState private var focusedPaneIndex: Int?

    struct PaneArtworkRepresentative: Equatable, Sendable {
        let hash: String?
        let path: String?
    }

    @State private var cachedPaneItems: [[String]] = []
    @State private var cachedPaneArtwork: [[String: PaneArtworkRepresentative]] = []
    @State private var cachedPaneFields: [BrowserPaneField] = []
    @State private var cachedArtworkIncluded: Bool = false
    @State private var effectivePresentation: StudioBrowserPresentation = .text
    /// The entries for the present songs and choices are still being looked up. That work must not be stopped for a new look only.
    @State private var itemsAreStale = false
    @State private var computeTask: Task<Void, Never>?
    @State private var actionTask: Task<Void, Never>?

    public init() {}

    public static func paneAccessibilityLabel(for field: BrowserPaneField) -> String {
        String(localized: "\(field.displayName) column browser")
    }

    public static func paneListAccessibilityLabel(for field: BrowserPaneField) -> String {
        String(localized: "\(field.displayName) list")
    }

    public static func allRowAccessibilityLabel(for field: BrowserPaneField, count: Int) -> String {
        String(localized: "All \(field.displayName) (\(countText(count, "item")))")
    }

    private var keys: [String] { appState.studioWorkspace.browserFacetKeys }
    private var panes: [BrowserPaneField] { keys.compactMap(BrowserPaneField.init(rawValue:)) }
    private var activeFieldSet: Set<BrowserPaneField> { Set(panes) }
    private var left: Bool { appState.studioWorkspace.browserPlacement == .left }

    struct CacheKey: Equatable {
        let tracksToken: TrackCollectionToken
        let keys: [String]
        let selections: [BrowserPaneField: Set<String>]
        let extraSelections: [String: Set<String>]
        let destination: SidebarDestination
        let sourceCount: Int
        let virtualTagCount: Int
        let browserPresentation: StudioBrowserPresentation
        /// A large library does not keep its songs in memory, so nothing else here says that a scan or an edit changed them.
        var songFactsRevision = 0
    }

    @MainActor static func cacheKey(for appState: AppState) -> CacheKey {
        CacheKey(
            tracksToken: TrackCollectionToken(tracks: appState.allTracks, revisionHint: appState.tagTransactions.count),
            keys: appState.studioWorkspace.browserFacetKeys,
            selections: appState.columnBrowserSelections,
            extraSelections: appState.extraFacetSelections,
            destination: appState.destination,
            sourceCount: appState.sources.count,
            virtualTagCount: appState.virtualTags.count,
            browserPresentation: appState.studioWorkspace.browserPresentation,
            songFactsRevision: appState.songFactsRevision
        )
    }

    static func isPresentationOnlyChange(from old: CacheKey, to new: CacheKey) -> Bool {
        old.tracksToken == new.tracksToken
            && old.keys == new.keys
            && old.selections == new.selections
            && old.extraSelections == new.extraSelections
            && old.destination == new.destination
            && old.sourceCount == new.sourceCount
            && old.virtualTagCount == new.virtualTagCount
            && old.songFactsRevision == new.songFactsRevision
            && old.browserPresentation != new.browserPresentation
    }

    public var body: some View {
        let layout = left ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 1))
        layout {
            ForEach(Array(keys.enumerated()), id: \.element) { keyIdx, key in
                if let field = BrowserPaneField(rawValue: key), let paneIndex = panes.firstIndex(of: field) {
                    builtInPane(paneIndex, keyIndex: keyIdx, field)
                } else {
                    ExtraFacetPane(
                        key: key,
                        canRemove: keys.count > 2,
                        onSelectionMutated: {
                            clearDownstreamFacets(afterKeyIndex: keyIdx)
                        },
                        onRemovePane: {
                            removeExtraPane(key: key)
                        }
                    )
                }
            }
        }
        .background(palette.hairline)
        .background(palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Column Browser")
        .accessibilityIdentifier("columnBrowser")
        .onAppear {
            effectivePresentation = appState.studioWorkspace.browserPresentation
            itemsAreStale = true
            recomputeCachedPanes()
        }
        .onChange(of: Self.cacheKey(for: appState)) { oldKey, newKey in
            if Self.isPresentationOnlyChange(from: oldKey, to: newKey) {
                if newKey.browserPresentation == .text, !itemsAreStale {
                    // Cancel any in-flight thumbnail load so it cannot flip presentation back to `.thumbnails`.
                    computeTask?.cancel()
                    computeTask = nil
                    // Keep warm covers cached so switching back to thumbnails is instant without recomputing.
                    effectivePresentation = .text
                    return
                }
                if cachedArtworkIncluded && cachedPaneFields == panes && cachedPaneArtwork.count == panes.count {
                    effectivePresentation = .thumbnails
                    return
                }
                // Keep `.text` visible while representative covers load so blank cover cards never flash.
            } else {
                itemsAreStale = true
            }
            recomputeCachedPanes(afterAMoment: oldKey.songFactsRevision != newKey.songFactsRevision)
        }
        .onDisappear {
            computeTask?.cancel()
            computeTask = nil
            actionTask?.cancel()
            actionTask = nil
        }
    }

    private func resolveTracksForFacetAction() async -> [Track] {
        if let pendingFilter = appState.filterTask {
            await pendingFilter.value
        }
        guard !Task.isCancelled else { return [] }
        if !appState.displayedTracks.isEmpty {
            return appState.displayedTracks
        }
        if appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 {
            await appState.ensureAllTracksHydratedIfNeeded()
            if let pendingFilter = appState.filterTask {
                await pendingFilter.value
            }
            guard !Task.isCancelled else { return [] }
            return appState.displayedTracks
        }
        return []
    }

    private func runFacetAction(plays: Bool = false, _ operation: @escaping @MainActor ([Track]) async -> Void) {
        actionTask?.cancel()
        actionTask = Task { @MainActor in
            let tracks = plays ? await appState.songsUnlessStopped { await resolveTracksForFacetAction() }
                : await resolveTracksForFacetAction()
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            await operation(tracks)
        }
    }

    private func builtInPane(_ paneIndex: Int, keyIndex: Int, _ field: BrowserPaneField) -> some View {
        let items = cachedPaneItems.indices.contains(paneIndex) ? cachedPaneItems[paneIndex] : []
        let artworkMap = cachedPaneArtwork.indices.contains(paneIndex) ? cachedPaneArtwork[paneIndex] : [:]
        return ColumnBrowserPane(
            paneIndex: paneIndex,
            field: field,
            activeFields: activeFieldSet,
            canAdd: keys.count < 5,
            canRemove: keys.count > 2,
            items: items,
            artworkByValue: artworkMap,
            presentation: effectivePresentation,
            thumbnailSize: appState.studioWorkspace.thumbnailSize,
            isLeftRail: left,
            selectedValues: appState.columnBrowserSelections[field] ?? [],
            isFocused: focusedPaneIndex == paneIndex,
            onSelectAll: {
                focusedPaneIndex = paneIndex
                clearPaneAndDownstream(fromKeyIndex: keyIndex)
            },
            onSelectItem: { value, isAdditive, rangeValues in
                focusedPaneIndex = paneIndex
                handleItemSelect(
                    keyIndex: keyIndex,
                    field: field,
                    value: value,
                    additive: isAdditive,
                    rangeValues: rangeValues
                )
            },
            onDoubleClickItem: { value in
                focusedPaneIndex = paneIndex
                handleItemSelect(keyIndex: keyIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                runFacetAction(plays: true) { tracks in
                    await appState.playTracks(tracks)
                }
            },
            onPlayCurrentSelection: {
                runFacetAction(plays: true) { tracks in
                    await appState.playTracks(tracks)
                }
            },
            onPlayNextItem: { value in
                focusedPaneIndex = paneIndex
                handleItemSelect(keyIndex: keyIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                runFacetAction { tracks in
                    appState.playNext(tracks)
                }
            },
            onQueueItem: { value in
                focusedPaneIndex = paneIndex
                handleItemSelect(keyIndex: keyIndex, field: field, value: value, additive: false, rangeValues: nil, toggleOffIfSingle: false)
                runFacetAction { tracks in
                    appState.appendToQueue(tracks)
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

    /// `afterAMoment`: a scan reports new songs again and again, and a large library is read anew for each report.
    private func recomputeCachedPanes(afterAMoment waits: Bool = false) {
        computeTask?.cancel()
        computeTask = nil

        let currentKeys = keys
        let currentPanes = panes
        let selections = appState.columnBrowserSelections
        let extraSelections = appState.extraFacetSelections
        let dest = appState.destination
        let sourceNames = Dictionary(appState.sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let vTags = appState.virtualTags
        let tracksSnapshot = appState.allTracks
        let targetPresentation = appState.studioWorkspace.browserPresentation
        let includeArtwork = targetPresentation == .thumbnails
        if targetPresentation == .text {
            effectivePresentation = .text
            cachedArtworkIncluded = false
        }
        let hasUpstreamSelections = selections.values.contains { !$0.isEmpty }
            || extraSelections.values.contains { !$0.isEmpty }

        // P0-1 & M7: In virtualized large-library mode before full hydration, query distinct facets (and representative artwork
        // only in `.thumbnails` presentation) directly from SQLite. When upstream selections are active before hydration finishes,
        // reuse the shared single-pass `appState.allTracks` hydration instead of O(N²) `LIMIT ... OFFSET` loops.
        if tracksSnapshot.isEmpty && appState.isVirtualizedLibraryMode && appState.libraryStats.totalTracks > 0 {
            let db = appState.database
            let sourceID = appState.virtualizedActiveSourceID
            if !hasUpstreamSelections {
                computeTask = Task.detached(priority: .userInitiated) {
                    if waits {
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled else { return }
                    }
                    let computed = (try? await db.fetchDistinctBrowserFacets(
                        fields: currentPanes,
                        sourceID: sourceID,
                        sourceNames: sourceNames
                    )) ?? Array(repeating: [], count: currentPanes.count)
                    let mappedArtwork: [[String: PaneArtworkRepresentative]]
                    if includeArtwork {
                        let rawArtwork = (try? await db.fetchFacetRepresentativeArtwork(
                            fields: currentPanes,
                            sourceID: sourceID
                        )) ?? Array(repeating: [:], count: currentPanes.count)
                        mappedArtwork = rawArtwork.map { paneDict in
                            paneDict.mapValues { PaneArtworkRepresentative(hash: $0.hash, path: $0.path) }
                        }
                    } else {
                        mappedArtwork = Array(repeating: [:], count: currentPanes.count)
                    }
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        cachedPaneItems = computed
                        itemsAreStale = false
                        cachedPaneArtwork = mappedArtwork
                        cachedPaneFields = currentPanes
                        cachedArtworkIncluded = includeArtwork
                        effectivePresentation = targetPresentation
                    }
                }
            } else {
                computeTask = Task { @MainActor in
                    await appState.ensureAllTracksHydratedIfNeeded()
                    guard !Task.isCancelled else { return }
                    let hydratedTracks = appState.allTracks
                    guard !hydratedTracks.isEmpty else {
                        effectivePresentation = targetPresentation
                        return
                    }
                    let computed = await Task.detached(priority: .userInitiated) {
                        Self.computeCascadingPanes(
                            tracks: hydratedTracks,
                            keys: currentKeys,
                            panes: currentPanes,
                            selections: selections,
                            extraSelections: extraSelections,
                            destination: dest,
                            sourceNames: sourceNames,
                            virtualTags: vTags,
                            includeArtwork: includeArtwork
                        )
                    }.value
                    guard !Task.isCancelled else { return }
                    cachedPaneItems = computed.items
                    itemsAreStale = false
                    cachedPaneArtwork = computed.artwork
                    cachedPaneFields = currentPanes
                    cachedArtworkIncluded = includeArtwork
                    effectivePresentation = targetPresentation
                }
            }
            return
        }

        // Only a new set of panes may hold up the window. Other updates follow every rating, play and skip.
        if tracksSnapshot.count <= 4_000, cachedPaneFields != currentPanes {
            let computed = Self.computeCascadingPanes(
                tracks: tracksSnapshot,
                keys: currentKeys,
                panes: currentPanes,
                selections: selections,
                extraSelections: extraSelections,
                destination: dest,
                sourceNames: sourceNames,
                virtualTags: vTags,
                includeArtwork: includeArtwork
            )
            cachedPaneItems = computed.items
            itemsAreStale = false
            cachedPaneArtwork = computed.artwork
            cachedPaneFields = currentPanes
            cachedArtworkIncluded = includeArtwork
            effectivePresentation = targetPresentation
            return
        }

        computeTask = Task.detached(priority: .userInitiated) {
            let computed = Self.computeCascadingPanes(
                tracks: tracksSnapshot,
                keys: currentKeys,
                panes: currentPanes,
                selections: selections,
                extraSelections: extraSelections,
                destination: dest,
                sourceNames: sourceNames,
                virtualTags: vTags,
                includeArtwork: includeArtwork
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                cachedPaneItems = computed.items
                itemsAreStale = false
                cachedPaneArtwork = computed.artwork
                cachedPaneFields = currentPanes
                cachedArtworkIncluded = includeArtwork
                effectivePresentation = targetPresentation
            }
        }
    }

    nonisolated static func computeCascadingPanes(
        tracks: [Track],
        keys: [String],
        panes: [BrowserPaneField],
        selections: [BrowserPaneField: Set<String>],
        extraSelections: [String: Set<String>],
        destination: SidebarDestination,
        sourceNames: [UUID: String],
        virtualTags: [VirtualTagDefinition],
        includeArtwork: Bool = true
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

        for key in keys {
            if Task.isCancelled { return ([], []) }
            guard let field = BrowserPaneField(rawValue: key) else {
                // ExtraFacetPane cascades its active selection onto all downstream panes.
                if let extraSelected = extraSelections[key], !extraSelected.isEmpty {
                    subset = subset.filter { track in
                        !extraSelected.isDisjoint(with: AppState.extraValues(key, track, virtualTags))
                    }
                }
                continue
            }
            let selected = selections[field]
            let hasSelection = (selected?.isEmpty == false)
            let captureArt = includeArtwork && ColumnBrowserPane.supportsThumbnails(field)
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
                    let lowerKey = (field == .genre) ? v.lowercased() : v
                    if let existing = uniqueByLower[lowerKey] {
                        // Prefer capitalized display label when merging case variants
                        if field == .genre, existing == existing.lowercased(), v != v.lowercased() {
                            uniqueByLower[lowerKey] = v
                        }
                    } else {
                        uniqueByLower[lowerKey] = v
                    }
                    if captureArt {
                        let existingArt = artworkByKey[lowerKey]
                        if existingArt == nil {
                            artworkByKey[lowerKey] = PaneArtworkRepresentative(hash: track.artworkHash, path: track.filePath)
                        } else if existingArt?.hash == nil, let h = track.artworkHash, !h.isEmpty {
                            artworkByKey[lowerKey] = PaneArtworkRepresentative(hash: h, path: track.filePath)
                        }
                    }
                    if !matched {
                        if field == .genre, let selectedLower, selectedLower.contains(lowerKey) {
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
                for (lowerKey, display) in uniqueByLower {
                    if let rep = artworkByKey[lowerKey] {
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
            return [track.year.map { "\(($0 / 10) * 10)s" } ?? String(localized: "Unknown")]
        case .format: return [track.format.displayName]
        case .hiRes: return [track.computedIsHiRes ? "Hi-Res" : (track.isLossless ? "CD Lossless" : "Lossy")]
        case .recordLabel: return [track.recordLabel?.isEmpty == false ? track.recordLabel! : "(No Label)"]
        case .source: return [track.sourceID.flatMap { sourceNames[$0] } ?? "(Unassigned)"]
        }
    }

    // MARK: - Cascading Selection & Pane Configuration

    private func handleItemSelect(
        keyIndex: Int,
        field: BrowserPaneField,
        value: String,
        additive: Bool,
        rangeValues: [String]? = nil,
        toggleOffIfSingle: Bool = true
    ) {
        var nextBuiltIn = appState.columnBrowserSelections
        if let rangeValues, !rangeValues.isEmpty {
            nextBuiltIn[field] = Set(rangeValues)
        } else if additive {
            var current = nextBuiltIn[field] ?? []
            if current.contains(value) {
                current.remove(value)
            } else {
                current.insert(value)
            }
            if current.isEmpty {
                nextBuiltIn.removeValue(forKey: field)
            } else {
                nextBuiltIn[field] = current
            }
        } else {
            let current = nextBuiltIn[field] ?? []
            if toggleOffIfSingle && current.contains(value) && current.count == 1 {
                nextBuiltIn.removeValue(forKey: field)
            } else {
                nextBuiltIn[field] = [value]
            }
        }

        var nextExtras = appState.extraFacetSelections
        let currentKeys = keys
        if keyIndex + 1 < currentKeys.count {
            for nextIdx in (keyIndex + 1)..<currentKeys.count {
                let downstreamKey = currentKeys[nextIdx]
                if let downstreamField = BrowserPaneField(rawValue: downstreamKey) {
                    nextBuiltIn.removeValue(forKey: downstreamField)
                } else {
                    nextExtras.removeValue(forKey: downstreamKey)
                }
            }
        }

        if appState.extraFacetSelections != nextExtras {
            appState.extraFacetSelections = nextExtras
        }
        if appState.columnBrowserSelections != nextBuiltIn {
            appState.columnBrowserSelections = nextBuiltIn
        } else {
            appState.recomputeDisplayedTracks()
        }
    }

    private func clearPaneAndDownstream(fromKeyIndex startIndex: Int) {
        var nextBuiltIn = appState.columnBrowserSelections
        var nextExtras = appState.extraFacetSelections
        let currentKeys = keys
        if startIndex < currentKeys.count {
            for idx in startIndex..<currentKeys.count {
                let k = currentKeys[idx]
                if let f = BrowserPaneField(rawValue: k) {
                    nextBuiltIn.removeValue(forKey: f)
                } else {
                    nextExtras.removeValue(forKey: k)
                }
            }
        }
        if appState.extraFacetSelections != nextExtras {
            appState.extraFacetSelections = nextExtras
        }
        if appState.columnBrowserSelections != nextBuiltIn {
            appState.columnBrowserSelections = nextBuiltIn
        } else {
            appState.recomputeDisplayedTracks()
        }
    }

    private func clearDownstreamFacets(afterKeyIndex keyIndex: Int) {
        let currentKeys = keys
        guard keyIndex + 1 < currentKeys.count else { return }
        var nextBuiltIn = appState.columnBrowserSelections
        var nextExtras = appState.extraFacetSelections
        for idx in (keyIndex + 1)..<currentKeys.count {
            let k = currentKeys[idx]
            if let f = BrowserPaneField(rawValue: k) {
                nextBuiltIn.removeValue(forKey: f)
            } else {
                nextExtras.removeValue(forKey: k)
            }
        }
        if appState.extraFacetSelections != nextExtras {
            appState.extraFacetSelections = nextExtras
        }
        if appState.columnBrowserSelections != nextBuiltIn {
            appState.columnBrowserSelections = nextBuiltIn
        }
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

    private func removeExtraPane(key: String) {
        guard keys.count > 2 else { return }
        appState.extraFacetSelections.removeValue(forKey: key)
        appState.editWorkspace { $0.browserFacetKeys.removeAll { $0 == key } }
    }
}

// MARK: - Single Pane

private struct ColumnBrowserPane: View {
    let paneIndex: Int
    let field: BrowserPaneField
    let activeFields: Set<BrowserPaneField>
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
    @State private var cachedGenreCaseVariantGroupCount: Int = 0
    @FocusState private var isFilterFieldFocused: Bool

    private var filteredItems: [String] {
        cachedFilteredItems
    }

    private func recomputeFilteredItems() {
        let filtered = ColumnBrowserFilterEngine.filter(items, query: filterText)
        cachedFilteredItems = filtered
        if field == .genre {
            var groups: [String: Int] = [:]
            groups.reserveCapacity(filtered.count)
            for item in filtered where !item.hasPrefix("(") {
                groups[item.lowercased(), default: 0] += 1
            }
            cachedGenreCaseVariantGroupCount = groups.values.reduce(0) { $0 + ($1 > 1 ? 1 : 0) }
        } else {
            cachedGenreCaseVariantGroupCount = 0
        }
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
            guard !isFilterFieldFocused else { return .ignored }
            if usesHorizontalThumbnailStrip {
                onFocusAdjacentPane(-1)
            } else {
                stepSelection(delta: -1)
            }
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            guard !isFilterFieldFocused else { return .ignored }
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
            isFilterFieldFocused: isFilterFieldFocused,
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
                    ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                        Button {
                            onChangeField(candidate)
                        } label: {
                            if candidate == field {
                                Label(candidate.displayName, systemImage: "checkmark")
                            } else {
                                Text(candidate.displayName)
                            }
                        }
                        .disabled(activeFields.contains(candidate) && candidate != field)
                    }
                }
                if canAdd {
                    Divider()
                    Menu("Add Pane") {
                        ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                            Button(candidate.displayName) {
                                onAddPane(candidate)
                            }
                            .disabled(activeFields.contains(candidate))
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
            .menuStyle(.button).buttonStyle(.plain)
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
                .accessibilityLabel(Text(verbatim: "\(field.displayName), \(countText(filteredItems.count, "item"))"))
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(palette.background)
        .contextMenu {
            Menu("Change Field") {
                ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                    Button {
                        onChangeField(candidate)
                    } label: {
                        if candidate == field {
                            Label(candidate.displayName, systemImage: "checkmark")
                        } else {
                            Text(candidate.displayName)
                        }
                    }
                    .disabled(activeFields.contains(candidate) && candidate != field)
                }
            }
            if canAdd {
                Menu("Add Pane") {
                    ForEach(BrowserPaneField.allCases, id: \.self) { candidate in
                        Button(candidate.displayName) {
                            onAddPane(candidate)
                        }
                        .disabled(activeFields.contains(candidate))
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

                            let variantCount = cachedGenreCaseVariantGroupCount
                            if variantCount > 0 {
                                Button {
                                    onOpenGenreCleanup()
                                } label: {
                                    HStack {
                                        Text("\(countText(variantCount, "case variant")) · Clean Up…")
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
                                .accessibilityLabel("Clean up \(countText(variantCount, "genre case variant"))")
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
            highlightedLabel(for: label, isSelected: isSelected)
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
            Text(verbatim: field.allTitle)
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
            highlightedLabel(for: label, isSelected: isSelected)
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
            Text(verbatim: field.allTitle).lineLimit(1)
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

    private func highlightedLabel(for value: String, isSelected: Bool) -> Text {
        let label = ActiveFilterRules.shownValue(value)
        if filterText.isEmpty {
            return Text(label)
        }
        var attributed = AttributedString(label)
        if let range = ColumnBrowserFilterEngine.matchedRange(in: label, query: filterText),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].font = SKTokens.bodyFont(textSize, weight: .semibold)
            attributed[lower..<upper].backgroundColor = (isSelected && isFocused && usesNativeStudioSystemSelection)
                ? Color.white.opacity(0.22)
                : palette.accentSoftFill
        }
        return Text(attributed)
    }

    private func paneRow(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            if isSelected && !usesNativeStudioSystemSelection {
                Capsule()
                    .fill(palette.selectionBorder)
                    .frame(width: 3, height: 14)
            }
            highlightedLabel(for: label, isSelected: isSelected)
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
    let isFilterFieldFocused: Bool
    let onCharacterTyped: (String) -> Void
    let onSelectAllFiltered: () -> Void

    func body(content: Content) -> some View {
        content.onKeyPress(phases: .down) { press in
            guard !isFilterFieldFocused else {
                return .ignored
            }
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
    }
}

private struct ExtraFacetPane: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity
    @Environment(\.colorSchemeContrast) private var contrast
    let key: String
    let canRemove: Bool
    let onSelectionMutated: () -> Void
    let onRemovePane: () -> Void
    @State private var items: [String] = []
    private var field: String { String(key.split(separator: ":", maxSplits: 1).last ?? "") }
    private var displayName: String { ActiveFilterRules.name(ofExtra: key, virtualTags: state.virtualTags) }
    private var selection: Set<String> { state.extraFacetSelections[key] ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Menu {
                    if canRemove {
                        Button("Remove Pane", role: .destructive) {
                            onRemovePane()
                        }
                    } else {
                        Text(displayName)
                    }
                } label: {
                    Text(displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("\(displayName) column pane menu")

                Spacer(minLength: 4)

                Text("\(items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(palette.background)
            .contextMenu {
                if canRemove {
                    Button("Remove Pane", role: .destructive) {
                        onRemovePane()
                    }
                }
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(nil)
                    ForEach(items, id: \.self) { row($0) }
                }
                .padding(.vertical, 2)
            }
        }
        .frame(minWidth: 62, maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.surface)
        .task(id: "\(key)|\(state.libraryDataRevision)|\(state.allTracks.count)|\(state.virtualizedActiveSourceID?.uuidString ?? "")|\(state.virtualTags.count)|\(state.virtualTags.first(where: { $0.key == field })?.expression ?? "")") {
            let source = state.virtualizedActiveSourceID
            let tags = state.virtualTags
            let facetKey = key
            if state.allTracks.isEmpty && state.isVirtualizedLibraryMode && state.libraryStats.totalTracks > 0 {
                // Query only the distinct facet values directly from SQLite without hydrating all tracks into RAM.
                let db = state.database
                let sorted = await Task.detached(priority: .userInitiated) {
                    (try? await db.fetchDistinctExtraFacetValues(
                        fieldKey: facetKey,
                        virtualTags: tags,
                        sourceID: source
                    )) ?? []
                }.value
                guard !Task.isCancelled else { return }
                items = sorted
                return
            }
            let tracks = state.allTracks
            let sorted = await Task.detached(priority: .userInitiated) {
                var distinct = Set<String>()
                let name = String(facetKey.split(separator: ":", maxSplits: 1).last ?? "")
                let matchedVirtualDef = facetKey.hasPrefix("virtual:")
                    ? tags.first(where: { $0.key == name })
                    : nil
                let compiledVirtual = matchedVirtualDef.flatMap { try? VirtualTagEngine.shared.compile($0) }
                for t in tracks {
                    if Task.isCancelled { return [String]() }
                    if let source, t.sourceID != source { continue }
                    if let compiledVirtual {
                        distinct.insert(compiledVirtual.evaluate(for: t))
                    } else if let matchedVirtualDef {
                        distinct.insert(VirtualTagEngine.shared.evaluate(definition: matchedVirtualDef, for: t))
                    } else if let values = t.customFields[name] {
                        distinct.formUnion(values)
                    }
                }
                return distinct.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }.value
            guard !Task.isCancelled else { return }
            items = sorted
        }
    }

    private func row(_ item: String?) -> some View {
        let selected = item.map { selection.contains($0) } ?? selection.isEmpty
        return Button {
            if let item {
                if NSEvent.modifierFlags.contains(.command) {
                    var current = state.extraFacetSelections[key] ?? []
                    current.formSymmetricDifference([item])
                    if current.isEmpty {
                        state.extraFacetSelections.removeValue(forKey: key)
                    } else {
                        state.extraFacetSelections[key] = current
                    }
                } else if selection.contains(item) && selection.count == 1 {
                    state.extraFacetSelections.removeValue(forKey: key)
                } else {
                    state.extraFacetSelections[key] = [item]
                }
            } else {
                state.extraFacetSelections.removeValue(forKey: key)
            }
            onSelectionMutated()
        } label: {
            HStack(spacing: 6) {
                if selected {
                    Capsule()
                        .fill(palette.selectionBorder)
                        .frame(width: 3, height: 14)
                }
                Text(item.map(ActiveFilterRules.shownValue) ?? String(localized: "All \(displayName)"))
                    .font(SKTokens.bodyFont(textSize, weight: selected ? .medium : .regular))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, CGFloat(rowDensity.browserRowVerticalPadding))
            .background(
                selected ? palette.selectionUnfocusedBackground : Color.clear,
                in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
            )
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }
}
