import AppKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Public SwiftUI Wrapper

public struct TrackTableView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity
    @Environment(\.skPalette) private var palette
    private let customTracks: [Track]?
    private let customTracksRevision: Int?
    private let pendingRevealTrackID: UUID?
    private let onRevealCompleted: (() -> Void)?

    /// C3: Returns the WCAG AA playing-row accent color (`palette.accentText`) for text and indicators
    /// on Braun Paper, Braun Graphite, Studio Mono, and any curated accent, falling back to system `.controlAccentColor` on Studio + System accent.
    public static func playingRowAccentColor(for palette: SKTokens.Palette) -> NSColor {
        if palette.resolved == nil && palette.accentColor == .system && palette.preset == .studio {
            return NSColor.controlAccentColor
        }
        return NSColor(palette.accentText)
    }

    public init(
        tracks: [Track]? = nil,
        customTracksRevision: Int? = nil,
        pendingRevealTrackID: UUID? = nil,
        onRevealCompleted: (() -> Void)? = nil
    ) {
        self.customTracks = tracks
        self.customTracksRevision = customTracksRevision
        self.pendingRevealTrackID = pendingRevealTrackID
        self.onRevealCompleted = onRevealCompleted
    }

    @State private var availableWidth: CGFloat = 0
    /// The width as it is right now; `availableWidth` follows in steps while a window or a panel moves.
    @State private var measuredWidth: CGFloat = 0
    @State private var alphabetState = TrackTableAlphabetState()
    @StateObject private var orderedSongs = OrderedSongs()

    /// Set for a page's own list that is too long to be sorted during the click.
    private var orderRequest: OrderedSongs.Request? {
        guard let customTracks, let customTracksRevision, OrderedSongs.isNeeded(for: customTracks) else { return nil }
        return OrderedSongs.Request(revision: customTracksRevision, count: customTracks.count, sort: appState.sortSpec, virtualTags: appState.virtualTags)
    }

    private var effectiveColumns: [TableColumnConfig] {
        var cols = appState.studioDraft?.columns ?? appState.activeLayout.columns
        if !cols.contains(where: { $0.id == "integrity" }) {
            let insertIdx = cols.firstIndex(where: { $0.id == "format" }).map { $0 + 1 } ?? cols.count
            cols.insert(
                TableColumnConfig(
                    id: "integrity",
                    title: String(localized: "Integrity"),
                    width: 132,
                    isVisible: appState.destination == .hiResAndFormats || appState.destination == .inbox
                ),
                at: insertIdx
            )
        }
        if availableWidth > 0 && !Self.hasUserSizedColumns(cols) {
            let visibleIndices = cols.indices.filter { cols[$0].isVisible }
            let spacingBudget = CGFloat(visibleIndices.count) * 6 + 12
            let totalVisible = visibleIndices.reduce(CGFloat(0)) { $0 + CGFloat(cols[$1].width) } + spacingBudget
            // With a mouse, macOS shows scroll bars that take room from the columns.
            let scrollBar = NSScroller.preferredScrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let roomForColumns = availableWidth - scrollBar
            if totalVisible > roomForColumns {
                let isCompact = availableWidth < 720
                let minWidths: [String: CGFloat] = isCompact
                    ? [
                        "title": 108,
                        "artist": 84,
                        "album": 84,
                        "albumArtist": 84,
                        "genre": 52,
                        "year": 44,
                        "rating": 78,
                        "composer": 76,
                        "work": 76,
                        "movement": 72,
                        "conductor": 72,
                        "format": 58,
                        "integrity": 84,
                        "duration": 54
                    ]
                    : [
                        "title": 136,
                        "artist": 100,
                        "album": 100,
                        "albumArtist": 100,
                        "genre": 70,
                        "composer": 92,
                        "work": 92,
                        "movement": 88,
                        "conductor": 88,
                        "format": 66,
                        "integrity": 96
                    ]
                var reducible: CGFloat = 0
                for idx in visibleIndices {
                    if let floorW = minWidths[cols[idx].id] {
                        reducible += max(0, CGFloat(cols[idx].width) - floorW)
                    }
                }
                if reducible > 0 {
                    let excess = totalVisible - roomForColumns
                    let ratio = min(1.0, excess / reducible)
                    for idx in visibleIndices {
                        if let floorW = minWidths[cols[idx].id] {
                            let slack = max(0, CGFloat(cols[idx].width) - floorW)
                            cols[idx].width = Double((CGFloat(cols[idx].width) - slack * ratio).rounded(.down))
                        }
                    }
                }
            }
        }
        return cols
    }

    private static let builtInColumnWidths = Dictionary(
        uniqueKeysWithValues: TableColumnConfig.defaults.map { ($0.id, $0.width) }
    )

    /// Auto-fit only applies to the widths the app ships with. Once someone sizes a column, the widths are theirs.
    internal static func hasUserSizedColumns(_ columns: [TableColumnConfig]) -> Bool {
        columns.contains { col in
            guard col.isVisible else { return false }
            let builtIn = builtInColumnWidths[col.id] ?? 110
            // Saving a layout raises widths under 40 to 40, which is not a user choice.
            return abs(col.width - builtIn) >= 1 && abs(col.width - max(40, builtIn)) >= 1
        }
    }

    private func ensureIntegrityColumnPersistedIfMissing() {
        var cols = appState.activeLayout.columns
        guard !cols.contains(where: { $0.id == "integrity" }) else { return }
        let insertIdx = cols.firstIndex(where: { $0.id == "format" }).map { $0 + 1 } ?? cols.count
        cols.insert(
            TableColumnConfig(
                id: "integrity",
                title: String(localized: "Integrity"),
                width: 132,
                isVisible: appState.destination == .hiResAndFormats || appState.destination == .inbox
            ),
            at: insertIdx
        )
        appState.updateActiveLayoutColumns(cols, actionName: String(localized: "Configure Columns"), recordUndo: false)
    }

    public static func isImportableFileOrFolder(
        _ url: URL,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) -> Bool {
        guard url.isFileURL else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue { return true }
        let ext = url.pathExtension.lowercased()
        return AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore)
            || AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore)
            || ext == "cue"
            || ["m3u", "m3u8", "pls", "xspf"].contains(ext)
    }

    internal static func virtualizedContextMenuTargetRowIndexes(
        clickedRow: Int,
        selectedRowIndexes: IndexSet
    ) -> IndexSet {
        if selectedRowIndexes.contains(clickedRow) && !selectedRowIndexes.isEmpty {
            return selectedRowIndexes
        }
        return IndexSet(integer: clickedRow)
    }

    /// Reloads an `NSTableView` while preserving the user's scroll position during live updates
    /// (such as incremental scan batches arriving in the background).
    /// M7: Anchors on the first visible track's UUID + intra-row pixel delta so rows inserted
    /// above the viewport keep visible tracks pinned in place, falling back to pixel offset
    /// only when empty or when the top track ID is unavailable/uncached.
    @MainActor
    internal static func reloadPreservingScrollOffset(
        tableView: NSTableView,
        preserveScroll: Bool,
        previousTrackIDForRow: ((Int) -> UUID?)? = nil,
        newRowIndexForTrackID: ((UUID) -> Int?)? = nil,
        performReload: () -> Void
    ) {
        let scrollView = tableView.enclosingScrollView
        let savedInsets = scrollView?.contentView.contentInsets ?? NSEdgeInsets()
        let savedOrigin = preserveScroll ? scrollView?.contentView.bounds.origin : nil

        var anchorTrackID: UUID? = nil
        var anchorIntraRowDeltaY: CGFloat = 0
        // At the very top the list stays at the top: during the first scan the songs coming in above would push it down.
        if preserveScroll,
           let savedOrigin,
           let scrollView,
           savedOrigin.y > 0.5 - savedInsets.top,
           let previousTrackIDForRow
        {
            var visibleDataRect = scrollView.contentView.bounds
            visibleDataRect.origin.y += savedInsets.top
            visibleDataRect.size.height = max(0, visibleDataRect.size.height - savedInsets.top - savedInsets.bottom)
            let visibleRange = tableView.rows(in: visibleDataRect)
            if visibleRange.length > 0 {
                let startRow = max(0, visibleRange.location)
                let endRow = min(tableView.numberOfRows, visibleRange.location + visibleRange.length)
                for row in startRow..<endRow {
                    if let tid = previousTrackIDForRow(row) {
                        anchorTrackID = tid
                        anchorIntraRowDeltaY = savedOrigin.y - tableView.rect(ofRow: row).origin.y
                        break
                    }
                }
            }
        }

        performReload()

        guard let scrollView else { return }
        let insets = scrollView.contentView.contentInsets
        let minY = -insets.top
        let minX = -insets.left

        guard preserveScroll, let savedOrigin else {
            let currentOrigin = scrollView.contentView.bounds.origin
            let topOrigin = NSPoint(x: minX, y: minY)
            if abs(currentOrigin.y - topOrigin.y) > 0.5 || abs(currentOrigin.x - topOrigin.x) > 0.5 {
                scrollView.contentView.scroll(to: topOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            return
        }

        let rowStride = max(1, tableView.rowHeight + tableView.intercellSpacing.height)
        let rowCount = tableView.numberOfRows
        let estimatedDocHeight = CGFloat(rowCount) * rowStride
        let docHeight: CGFloat
        if rowCount <= 0 {
            docHeight = 0
        } else {
            let lastRowMaxY = tableView.rect(ofRow: rowCount - 1).maxY
            docHeight = lastRowMaxY > 0 ? lastRowMaxY : estimatedDocHeight
        }
        let clipHeight = scrollView.contentView.bounds.height
        let visibleViewportHeight = max(0, clipHeight - insets.top - insets.bottom)
        let maxY = max(minY, minY + docHeight - visibleViewportHeight)

        let desiredY: CGFloat
        if let anchorTrackID,
           let newRow = newRowIndexForTrackID?(anchorTrackID),
           newRow >= 0,
           newRow < rowCount
        {
            let newRect = tableView.rect(ofRow: newRow)
            let rowOriginY = (newRect.height > 0 || newRow == 0) ? newRect.origin.y : (CGFloat(newRow) * rowStride)
            desiredY = rowOriginY + anchorIntraRowDeltaY
        } else {
            desiredY = savedOrigin.y
        }

        let clampedY = min(max(minY, desiredY), maxY)
        let targetOrigin = NSPoint(x: max(minX, savedOrigin.x), y: clampedY)
        if abs(scrollView.contentView.bounds.origin.y - targetOrigin.y) > 0.5
            || abs(scrollView.contentView.bounds.origin.x - targetOrigin.x) > 0.5 {
            scrollView.contentView.scroll(to: targetOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private struct AlphabetTaskKey: Equatable {
        let enabled: Bool
        let useVirtualized: Bool
        let sortSpec: TrackSortSpec
        let displayedRevision: Int
        let virtualizedRevision: Int
        let query: String
        let sourceID: UUID?
        let groupByField: String?
    }

    private nonisolated static func effectiveSortText(for track: Track, sortField: String) -> String {
        func firstNonEmpty(_ primary: String?, _ fallback: String) -> String {
            if let primary, !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return primary
            }
            return fallback
        }
        switch sortField {
        case "artist": return firstNonEmpty(track.sortArtist, track.artistDisplay)
        case "album": return firstNonEmpty(track.sortAlbum, track.album)
        case "albumArtist", "album_artist": return firstNonEmpty(track.sortAlbumArtist, track.albumArtistDisplay)
        case "composer": return firstNonEmpty(track.sortComposer, track.composerDisplay)
        case "genre": return track.genreDisplay
        case "work": return track.work ?? ""
        default: return firstNonEmpty(track.sortTitle, track.displayTitle)
        }
    }

    internal nonisolated static func inMemoryAlphabetAnchors(
        tracks: [Track],
        sortField: String,
        groupByField: String? = nil,
        locale: Locale = .current
    ) -> [AlphabetIndexAnchor] {
        guard !tracks.isEmpty else { return [] }
        if let groupByField, !groupByField.isEmpty {
            guard ["album", "artist", "composer", "work", "genre"].contains(groupByField) else {
                return []
            }
            var orderedKeys: [String] = []
            var titlesByKey: [String: String] = [:]
            var countsByKey: [String: Int] = [:]
            for track in tracks {
                let title: String = {
                    switch groupByField {
                    case "album": return track.album.isEmpty ? "(No Album)" : track.album
                    case "artist": return track.artistDisplay.isEmpty ? "(Unknown Artist)" : track.artistDisplay
                    case "composer": return track.composerDisplay.isEmpty ? "(No Composer)" : track.composerDisplay
                    case "work": return (track.work ?? "").isEmpty ? "(No Work)" : (track.work ?? "")
                    case "genre": return track.genreDisplay.isEmpty ? "(No Genre)" : track.genreDisplay
                    default: return track.album.isEmpty ? "(No Album)" : track.album
                    }
                }()
                let key = title.lowercased()
                if countsByKey[key] == nil {
                    orderedKeys.append(key)
                    titlesByKey[key] = title
                    countsByKey[key] = 1
                } else {
                    countsByKey[key, default: 0] += 1
                }
            }
            var seen = Set<String>()
            var anchors: [AlphabetIndexAnchor] = []
            var rowOffset = 0
            for key in orderedKeys {
                let title = titlesByKey[key] ?? ""
                let letter = LibraryDatabase.alphabetBucket(for: title, locale: locale)
                if seen.insert(letter).inserted {
                    anchors.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: rowOffset))
                }
                rowOffset += 1 + (countsByKey[key] ?? 0)
            }
            return anchors
        }

        guard ["title", "artist", "album", "albumArtist", "album_artist", "composer", "genre", "work"].contains(sortField) else {
            return []
        }
        var seen = Set<String>()
        var anchors: [AlphabetIndexAnchor] = []
        for (idx, track) in tracks.enumerated() {
            let value = effectiveSortText(for: track, sortField: sortField)
            let letter = LibraryDatabase.alphabetBucket(for: value, locale: locale)
            if seen.insert(letter).inserted {
                anchors.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return anchors
    }

    internal static func anchorLetter(forTopRow topRow: Int, in anchors: [AlphabetIndexAnchor]) -> String? {
        guard !anchors.isEmpty else { return nil }
        var lo = 0
        var hi = anchors.count - 1
        var best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if anchors[mid].firstRowIndex <= topRow {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return anchors[best].letter
    }

    public var body: some View {
        let useVirtualized = (customTracks == nil)
            && appState.supportsVirtualizedTableForCurrentDestination
            && (appState.activeLayout.groupByField?.isEmpty ?? true)
        let showIndexRail = (customTracks == nil) && appState.studioWorkspace.showAlphabetIndex
        let cols = effectiveColumns
        let request = orderRequest
        let ownSongs: [Track]? = request.map { orderedSongs.shown(customTracks ?? [], revision: $0.revision) } ?? customTracks
        let ownRevision: Int? = request.map { $0.revision &* 1_000_000 &+ (orderedSongs.revision == $0.revision ? orderedSongs.turn : 0) } ?? customTracksRevision
        let taskKey = AlphabetTaskKey(
            enabled: showIndexRail,
            useVirtualized: useVirtualized,
            sortSpec: useVirtualized ? appState.virtualizedActiveSortSpec : appState.sortSpec,
            displayedRevision: appState.displayedTracksRevision,
            virtualizedRevision: appState.virtualizedQueryRevision,
            query: appState.searchQuery,
            sourceID: appState.virtualizedActiveSourceID,
            groupByField: appState.activeLayout.groupByField
        )
        HStack(spacing: 0) {
            AppKitTrackTableRepresentable(
                appState: appState,
                tracks: ownSongs ?? appState.displayedTracks,
                displayedTracksRevision: appState.displayedTracksRevision,
                customTracksRevision: ownRevision,
                isSortedElsewhere: request != nil,
                isUsingAppStateDisplayedTracks: customTracks == nil,
                isVirtualizedMode: useVirtualized,
                virtualizedRowCount: appState.virtualizedRowCount,
                virtualizedQueryRevision: appState.virtualizedQueryRevision,
                virtualizedMarksRevision: appState.virtualizedMarksRevision,
                virtualizedQuery: appState.searchQuery,
                virtualizedSourceID: appState.virtualizedActiveSourceID,
                virtualizedSortSpec: appState.virtualizedActiveSortSpec,
                columns: cols,
                sortSpec: appState.sortSpec,
                groupByField: appState.activeLayout.groupByField,
                destination: appState.destination,
                selectedTrackIDs: appState.selectedTrackIDs,
                selectionRevision: appState.selectionRevision,
                currentTrackID: appState.currentTrack?.id,
                playbackStatus: appState.playbackStatus,
                virtualTags: appState.virtualTags,
                textSize: textSize,
                rowDensity: rowDensity,
                palette: palette,
                pendingRevealTrackID: pendingRevealTrackID,
                onRevealCompleted: onRevealCompleted,
                pendingJumpToRowIndex: appState.pendingJumpToRowIndex,
                onJumpCompleted: {
                    if appState.pendingJumpToRowIndex != nil {
                        appState.pendingJumpToRowIndex = nil
                    }
                },
                alphabetState: alphabetState
            )
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width, initial: true) { _, width in
                    let rounded = width.rounded()
                    measuredWidth = rounded
                    if availableWidth == 0 || abs(rounded - availableWidth) >= 8 {
                        availableWidth = rounded
                    }
                }
            })
            .overlay(alignment: .topTrailing) {
                if availableWidth > 0 && cols.filter(\.isVisible).reduce(0, { $0 + $1.width }) > availableWidth {
                    Image(systemName: "chevron.right").font(.caption.bold()).padding(4)
                        .foregroundStyle(palette.accentText).background(palette.surface)
                        .accessibilityLabel("More columns to the right").allowsHitTesting(false)
                }
            }

            TrackTableAlphabetRailHost(
                state: alphabetState,
                isEnabled: showIndexRail
            )
        }
        .task(id: appState.activeLayout.id) {
            ensureIntegrityColumnPersistedIfMissing()
        }
        .task(id: measuredWidth) {
            // The last few points, once nothing moves any more. Otherwise the columns stayed a little narrower than before.
            guard measuredWidth > 0, measuredWidth != availableWidth else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { availableWidth = measuredWidth }
        }
        .task(id: taskKey) {
            guard taskKey.enabled else {
                alphabetState.setAnchors([])
                return
            }
            if taskKey.useVirtualized {
                let fetched = (try? await appState.virtualizedTrackStore.alphabetIndexAnchors(
                    sort: taskKey.sortSpec,
                    query: taskKey.query,
                    sourceID: taskKey.sourceID,
                    virtualTags: appState.virtualTags
                )) ?? []
                guard !Task.isCancelled else { return }
                alphabetState.setAnchors(fetched)
            } else {
                let snapshot = appState.displayedTracks
                let field = taskKey.sortSpec.field
                let group = taskKey.groupByField
                if snapshot.count > 2_000 {
                    let computed = await Task.detached(priority: .userInitiated) {
                        Self.inMemoryAlphabetAnchors(tracks: snapshot, sortField: field, groupByField: group)
                    }.value
                    guard !Task.isCancelled else { return }
                    alphabetState.setAnchors(computed)
                } else {
                    alphabetState.setAnchors(Self.inMemoryAlphabetAnchors(
                        tracks: snapshot,
                        sortField: field,
                        groupByField: group
                    ))
                }
            }
        }
        .task(id: request) {
            guard let request, let customTracks else { return orderedSongs.close() }
            await orderedSongs.order(customTracks, for: request)
        }
        .onDisappear { orderedSongs.close() }
        .accessibilityLabel("Tracks table")
    }
}

/// Isolated observable model for the trailing alphabet rail so 120 Hz table scrolling
/// updates only the 20 pt scrubber without invalidating `TrackTableView.body` or `updateNSView`.
@MainActor
internal final class TrackTableAlphabetState: ObservableObject {
    @Published var anchors: [AlphabetIndexAnchor] = []
    @Published var activeLetter: String?
    var onJumpToRow: ((Int) -> Void)?

    func setAnchors(_ newAnchors: [AlphabetIndexAnchor]) {
        anchors = newAnchors
        if newAnchors.isEmpty {
            activeLetter = nil
        } else if let active = activeLetter, !newAnchors.contains(where: { $0.letter == active }) {
            activeLetter = newAnchors.first?.letter
        } else if activeLetter == nil {
            activeLetter = newAnchors.first?.letter
        }
    }

    func updateActiveLetter(forTopRow topRow: Int) {
        if let letter = TrackTableView.anchorLetter(forTopRow: topRow, in: anchors),
           activeLetter != letter {
            activeLetter = letter
        }
    }
}

private struct TrackTableAlphabetRailHost: View {
    @ObservedObject var state: TrackTableAlphabetState
    let isEnabled: Bool

    var body: some View {
        if isEnabled && !state.anchors.isEmpty {
            AlphabetIndexRail(
                anchors: state.anchors,
                activeLetter: state.activeLetter
            ) { anchor in
                if state.activeLetter != anchor.letter {
                    state.activeLetter = anchor.letter
                }
                state.onJumpToRow?(anchor.firstRowIndex)
            }
        }
    }
}

// MARK: - Unified Track Context Menu Descriptor (Shared by Normal & 10,000+ Virtualized Libraries)

public enum TrackContextMenuAction: Equatable, Hashable, Sendable {
    case play
    case playNext
    case addToQueue
    case restartTrack
    case startRadio
    case showSpectrogram
    case goToAlbum
    case goToArtist
    case showInFolderView
    case filterLibrary
    case openInNewTab
    case separator
    case rating
    case toggleLove
    case toggleSkipInAutomation
    case addToPlaylist
    case showInPlaylists
    case removeFromPlaylist
    case getInfo
    case editInline
    case openInTagWorkbench
    case autoTag
    case reloadTagsFromFile
    case showInFinder
    case quickLook
    case openWithApp
    case copyTrackInfo
    case copyFilePath
    case removeFromLibrary
}

public struct TrackContextMenuPlaylistOption: Equatable, Hashable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public struct TrackContextMenuDescriptorItem: Equatable, Hashable, Sendable {
    public let action: TrackContextMenuAction
    public let title: String
    public let symbolName: String?
    public let isEnabled: Bool

    public init(
        action: TrackContextMenuAction,
        title: String = "",
        symbolName: String? = nil,
        isEnabled: Bool = true
    ) {
        self.action = action
        self.title = title
        self.symbolName = symbolName
        self.isEnabled = isEnabled
    }
}

public struct TrackContextMenuContext: Equatable, Sendable {
    public let primaryTrackID: UUID
    public let primaryDisplayTitle: String
    public let primaryAlbum: String
    public let primaryArtist: String
    public let primaryAlbumArtist: String
    public let primaryComposer: String
    public let canShowInFolderView: Bool
    public let canRestartTrack: Bool
    public let isSingleNonCUETrack: Bool
    public let targetCount: Int
    public let uniformRating: Int?
    public let allLoved: Bool?
    public let allSkippedInAutomation: Bool?
    public let hasOnlineTarget: Bool
    public let manualPlaylistDestinationID: UUID?
    public let manualPlaylists: [TrackContextMenuPlaylistOption]
    public let visibleColumnIDs: Set<String>

    public init(
        primaryTrackID: UUID,
        primaryDisplayTitle: String,
        primaryAlbum: String,
        primaryArtist: String,
        primaryAlbumArtist: String,
        primaryComposer: String,
        canShowInFolderView: Bool,
        canRestartTrack: Bool,
        isSingleNonCUETrack: Bool,
        targetCount: Int,
        uniformRating: Int?,
        allLoved: Bool?,
        allSkippedInAutomation: Bool? = nil,
        hasOnlineTarget: Bool,
        manualPlaylistDestinationID: UUID?,
        manualPlaylists: [TrackContextMenuPlaylistOption],
        visibleColumnIDs: Set<String>
    ) {
        self.primaryTrackID = primaryTrackID
        self.primaryDisplayTitle = primaryDisplayTitle
        self.primaryAlbum = primaryAlbum
        self.primaryArtist = primaryArtist
        self.primaryAlbumArtist = primaryAlbumArtist
        self.primaryComposer = primaryComposer
        self.canShowInFolderView = canShowInFolderView
        self.canRestartTrack = canRestartTrack
        self.isSingleNonCUETrack = isSingleNonCUETrack
        self.targetCount = targetCount
        self.uniformRating = uniformRating
        self.allLoved = allLoved
        self.allSkippedInAutomation = allSkippedInAutomation
        self.hasOnlineTarget = hasOnlineTarget
        self.manualPlaylistDestinationID = manualPlaylistDestinationID
        self.manualPlaylists = manualPlaylists
        self.visibleColumnIDs = visibleColumnIDs
    }

    public var artistTarget: String {
        primaryAlbumArtist.isEmpty ? primaryArtist : primaryAlbumArtist
    }

    public var filterCandidates: [(label: String, value: String, scope: String)] {
        [
            (String(localized: "Artist"), primaryArtist, "artist"),
            (String(localized: "Album"), primaryAlbum, "album"),
            (String(localized: "Composer"), primaryComposer, "composer")
        ].filter { !$0.1.isEmpty }
    }

    public static func forTracks(
        primary: Track,
        targets: [Track],
        destination: SidebarDestination,
        manualPlaylists: [TrackContextMenuPlaylistOption],
        visibleColumnIDs: Set<String>,
        resumeThresholdMinutes: Int
    ) -> TrackContextMenuContext {
        let effectiveTargets = targets.isEmpty ? [primary] : targets
        let uniformRating: Int? = {
            guard let first = effectiveTargets.first else { return nil }
            return effectiveTargets.allSatisfy { $0.rating == first.rating } ? first.rating : nil
        }()
        let manualPlaylistID: UUID? = {
            if case .manualPlaylist(let id) = destination { return id }
            return nil
        }()
        return TrackContextMenuContext(
            primaryTrackID: primary.id,
            primaryDisplayTitle: primary.displayTitle,
            primaryAlbum: primary.album,
            primaryArtist: primary.primaryArtist,
            primaryAlbumArtist: primary.albumArtistDisplay,
            primaryComposer: primary.composers.first ?? "",
            canShowInFolderView: !primary.directoryPath.isEmpty,
            canRestartTrack: ResumePlaybackHelper.shouldResume(
                durationSeconds: primary.effectiveDurationSeconds,
                resumePositionSeconds: primary.resumePositionSeconds,
                thresholdMinutes: resumeThresholdMinutes
            ),
            isSingleNonCUETrack: effectiveTargets.count == 1
                && primary.cueSheetPath == nil
                && primary.cueTrackNumber == nil,
            targetCount: effectiveTargets.count,
            uniformRating: uniformRating,
            allLoved: effectiveTargets.allSatisfy(\.isLoved),
            allSkippedInAutomation: effectiveTargets.allSatisfy(\.isSkippedInAutomation),
            hasOnlineTarget: effectiveTargets.contains { !$0.isOffline },
            manualPlaylistDestinationID: manualPlaylistID,
            manualPlaylists: manualPlaylists,
            visibleColumnIDs: visibleColumnIDs
        )
    }

    public static func forVirtualizedSummary(
        primary: TrackRowSummary,
        targetCount: Int,
        destination: SidebarDestination,
        manualPlaylists: [TrackContextMenuPlaylistOption],
        visibleColumnIDs: Set<String>,
        resumeThresholdMinutes: Int,
        hasOnlineTarget: Bool? = nil
    ) -> TrackContextMenuContext {
        let effectiveCount = max(1, targetCount)
        let manualPlaylistID: UUID? = {
            if case .manualPlaylist(let id) = destination { return id }
            return nil
        }()
        return TrackContextMenuContext(
            primaryTrackID: primary.id,
            primaryDisplayTitle: primary.displayTitle,
            primaryAlbum: primary.album,
            primaryArtist: primary.artist,
            primaryAlbumArtist: primary.albumArtist,
            primaryComposer: "",
            canShowInFolderView: true,
            canRestartTrack: ResumePlaybackHelper.shouldResume(
                durationSeconds: primary.duration,
                resumePositionSeconds: primary.resumePositionSeconds,
                thresholdMinutes: resumeThresholdMinutes
            ),
            isSingleNonCUETrack: effectiveCount == 1,
            targetCount: effectiveCount,
            uniformRating: effectiveCount == 1 ? primary.rating : nil,
            allLoved: effectiveCount == 1 ? primary.loved : nil,
            allSkippedInAutomation: effectiveCount == 1 ? primary.isSkippedInAutomation : nil,
            hasOnlineTarget: hasOnlineTarget ?? (effectiveCount == 1 ? !primary.isOffline : true),
            manualPlaylistDestinationID: manualPlaylistID,
            manualPlaylists: manualPlaylists,
            visibleColumnIDs: visibleColumnIDs
        )
    }
}

public enum TrackContextMenuDescriptor {
    public static func build(context: TrackContextMenuContext) -> [TrackContextMenuDescriptorItem] {
        let plural = context.targetCount > 1 ? " (\(context.targetCount))" : ""
        var items: [TrackContextMenuDescriptorItem] = []

        // The same order as in SongPlacesMenu: play, playlists, go to, judge, inspect and edit, the file, remove.
        items.append(.init(action: .play, title: String(localized: "Play\(plural)"), symbolName: "play.fill"))
        items.append(.init(action: .playNext, title: String(localized: "Play Next"), symbolName: "text.insert"))
        items.append(.init(action: .addToQueue, title: String(localized: "Add to Queue"), symbolName: "text.badge.plus"))
        items.append(.init(action: .startRadio, title: String(localized: "Start Radio"), symbolName: "dot.radiowaves.left.and.right"))

        if context.canRestartTrack {
            items.append(.init(action: .restartTrack, title: String(localized: "Restart Track"), symbolName: "backward.end"))
        }

        items.append(.init(action: .separator))

        items.append(.init(action: .addToPlaylist, title: String(localized: "Add to Playlist"), symbolName: "music.note.list"))
        items.append(.init(action: .showInPlaylists, title: String(localized: "Show in Playlists"), symbolName: "checklist"))
        if context.manualPlaylistDestinationID != nil {
            items.append(.init(action: .removeFromPlaylist, title: String(localized: "Remove from Playlist\(plural)"), symbolName: "minus.circle"))
        }

        items.append(.init(action: .separator))

        if !context.primaryAlbum.isEmpty {
            items.append(.init(action: .goToAlbum, title: String(localized: "Go to Album"), symbolName: "square.stack"))
        }

        if !context.artistTarget.isEmpty {
            items.append(.init(action: .goToArtist, title: String(localized: "Go to Artist"), symbolName: "music.mic"))
        }

        if context.canShowInFolderView {
            items.append(.init(action: .showInFolderView, title: String(localized: "Show in Folder View"), symbolName: "folder"))
        }

        if !context.filterCandidates.isEmpty {
            items.append(.init(action: .filterLibrary, title: String(localized: "Filter by Metadata (Middle-click)…"), symbolName: "line.3.horizontal.decrease"))
        }

        items.append(.init(action: .openInNewTab, title: String(localized: "Open in New Tab"), symbolName: "plus.square.on.square"))

        items.append(.init(action: .separator))

        items.append(.init(action: .rating, title: String(localized: "Rating"), symbolName: nil))

        let loveTitle: String
        let loveSymbol: String
        if let allLoved = context.allLoved {
            loveTitle = allLoved ? String(localized: "Unlove") : String(localized: "Love")
            loveSymbol = allLoved ? "heart.slash" : "heart"
        } else {
            loveTitle = String(localized: "Toggle Love")
            loveSymbol = "heart"
        }
        items.append(.init(action: .toggleLove, title: loveTitle, symbolName: loveSymbol))

        let skipTitle: String
        if let allSkipped = context.allSkippedInAutomation {
            skipTitle = allSkipped ? String(localized: "Allow in Automation") : String(localized: "Skip in Automation")
        } else {
            skipTitle = String(localized: "Skip in Automation")
        }
        items.append(.init(action: .toggleSkipInAutomation, title: skipTitle, symbolName: "nosign"))

        items.append(.init(action: .separator))

        items.append(.init(action: .getInfo, title: String(localized: "Get Info"), symbolName: "info.circle"))
        if context.isSingleNonCUETrack {
            items.append(.init(action: .editInline, title: String(localized: "Edit Inline"), symbolName: "pencil"))
        }

        items.append(.init(action: .openInTagWorkbench, title: String(localized: "Open in Tag Workbench"), symbolName: "tag"))
        items.append(.init(action: .autoTag, title: String(localized: "Auto-Tag (MusicBrainz / Discogs)…"), symbolName: "magnifyingglass"))
        items.append(.init(action: .reloadTagsFromFile, title: String(localized: "Reload Tags from File"), symbolName: "arrow.clockwise", isEnabled: context.hasOnlineTarget))
        items.append(.init(action: .showSpectrogram, title: String(localized: "Show Spectrogram"), symbolName: "waveform.path.ecg"))

        items.append(.init(action: .separator))

        items.append(.init(action: .showInFinder, title: String(localized: "Reveal in Finder"), symbolName: "folder", isEnabled: context.hasOnlineTarget))
        items.append(.init(action: .quickLook, title: String(localized: "Quick Look"), symbolName: "eye", isEnabled: context.hasOnlineTarget))
        items.append(.init(action: .openWithApp, title: String(localized: "Send To / Open With…"), symbolName: "arrow.up.forward.app", isEnabled: context.hasOnlineTarget))
        items.append(.init(action: .copyTrackInfo, title: String(localized: "Copy Track Info"), symbolName: "list.clipboard"))
        items.append(.init(action: .copyFilePath, title: context.targetCount == 1 ? String(localized: "Copy File Path") : String(localized: "Copy File Paths"), symbolName: "doc.on.doc"))

        items.append(.init(action: .separator))

        items.append(.init(action: .removeFromLibrary, title: String(localized: "Remove from Library\(plural)…"), symbolName: "trash"))

        return items
    }
}

// MARK: - Drag-Out Pasteboard Writer (Finder / DAWs / Playlists)

private final class TrackPasteboardWriter: NSObject, NSPasteboardWriting {
    private let trackID: UUID
    /// Nil when there is no file to hand over: the drive is offline, or the row is not loaded.
    private let fileURL: URL?

    init(track: Track) {
        trackID = track.id
        fileURL = track.isOffline || track.filePath.isEmpty ? nil : URL(fileURLWithPath: track.filePath)
        super.init()
    }

    init(trackID: UUID, row: TrackRowSummary?) {
        self.trackID = trackID
        fileURL = row.flatMap { $0.isOffline || $0.filePath.isEmpty ? nil : URL(fileURLWithPath: $0.filePath) }
        super.init()
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        if fileURL != nil {
            return [.fileURL, .sonoKeepTrackID, .string]
        }
        return [.sonoKeepTrackID, .string]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL, let fileURL {
            return (fileURL as NSURL).pasteboardPropertyList(forType: .fileURL)
        }
        if type == .sonoKeepTrackID || type == .string {
            return trackID.uuidString
        }
        return nil
    }
}

// MARK: - Custom AppKit NSTableView (⌘Y Quick Look, Return Play, ⌥Return Inline Edit)

/// The colours and lettering of the column titles in the chosen look. The system's header stays white or grey in every look.
internal struct SongTableHeaderLook {
    let fill: NSColor
    let line: NSColor
    let ink: NSColor
    let lettering: NSFont

    fileprivate init(_ palette: SKTokens.Palette) {
        fill = palette.surfaceNSColor
        line = palette.hairlineNSColor
        ink = palette.inkNSColor
        lettering = palette.tableFont(size: NSFont.smallSystemFontSize, weight: .regular)
    }
}

/// The empty end of the header behind the last column, and the corner above the scroll bar. The system paints them its own way.
internal final class SongTableHeaderEnd: NSView {
    var look: SongTableHeaderLook? { didSet { needsDisplay = true } }
    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let look else { return }
        look.fill.setFill()
        bounds.fill()
        look.line.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }
}

/// The system blends what a header draws with what is behind it, which makes the titles' ground too light in dark looks.
internal final class SongTableHeader: NSTableHeaderView {
    override var allowsVibrancy: Bool { false }
}

/// Draws a column title in the look of its table. Only the inside of the cell is drawn here: as soon as a header cell brings
/// its own `draw(withFrame:in:)`, macOS 26 lays a soft scroll edge over the first row, and pictures of the window lose it.
/// Holds nothing of its own: AppKit copies header cells bit by bit while a column is dragged.
internal final class SongTableHeaderCell: NSTableHeaderCell {
    /// Titles leave room for the mark of the playing or loved song before them. Their header stands above the words.
    static func indent(of column: NSTableColumn) -> CGFloat { column.identifier.rawValue == "title" ? 20 : 0 }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        guard let header = view as? NSTableHeaderView, let look = (header.tableView as? SonoKeepNSTableView)?.headerLook else {
            return super.drawInterior(withFrame: frame, in: view)
        }
        let column = header.column(at: NSPoint(x: frame.midX, y: frame.midY))
        // The whole field of the column. While it is dragged, another column is at this place.
        var field = column >= 0 ? header.headerRect(ofColumn: column) : frame
        if !field.insetBy(dx: -1, dy: -1).contains(frame) || field.width > frame.width + 24 { field = frame }
        look.fill.setFill()
        field.fill()
        if isHighlighted {
            look.ink.withAlphaComponent(0.08).setFill()
            field.fill(using: .sourceOver)
        }
        look.line.setFill()
        NSRect(x: field.minX, y: field.maxY - 1, width: field.width, height: 1).fill(using: .sourceOver)
        guard column >= 0, let table = header.tableView else { return }
        NSRect(x: field.maxX - 1, y: field.minY + 6, width: 1, height: max(0, field.height - 12)).fill(using: .sourceOver)

        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: stringValue, attributes: [.font: look.lettering, .foregroundColor: look.ink, .paragraphStyle: style])
        var space = field.insetBy(dx: 7, dy: 0)
        let indent = min(Self.indent(of: table.tableColumns[column]), max(0, space.width - 40))
        space.origin.x += indent
        space.size.width -= indent
        if let arrow = table.indicatorImage(in: table.tableColumns[column]) {
            let size = arrow.size
            let tinted = arrow.withSymbolConfiguration(.init(paletteColors: [look.ink])) ?? arrow
            tinted.draw(in: NSRect(x: space.maxX - size.width, y: field.midY - size.height / 2, width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: 0.7, respectFlipped: true, hints: nil)
            space.size.width = max(0, space.width - size.width - 3)
        }
        let height = ceil(text.size().height)
        space.origin.y = field.midY - height / 2
        space.size.height = height
        text.draw(with: space, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

internal final class SonoKeepNSTableView: NSTableView {
    var headerLook: SongTableHeaderLook? {
        didSet {
            headerView?.needsDisplay = true
            headerEnd.look = headerLook
            (cornerView as? SongTableHeaderEnd)?.look = headerLook
        }
    }
    private let headerEnd = SongTableHeaderEnd()
    /// Called before every row is asked for again.
    var onReload: (() -> Void)?

    override func reloadData() { reloadData(reusing: true) }

    func reloadData(reusing: Bool) {
        onReload?()
        let old = reusing ? shownCells() : []
        super.reloadData()
        rowsLoaded = numberOfRows
        keepForReuse(old)
    }

    func forgetSpareCells() { spareCells = [:] }

    override func noteNumberOfRowsChanged() {
        super.noteNumberOfRowsChanged()
        rowsLoaded = numberOfRows
    }

    /// Cells of the rows a reload took away. AppKit would throw them away and every cell on screen would be made again,
    /// which takes longer than everything else a new order or a search does.
    private var spareCells: [NSUserInterfaceItemIdentifier: [NSView]] = [:]
    private var rowsLoaded = -1

    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        // AppKit keeps some of the old cells itself, those of a row that was edited for example. Each is given out once.
        if let view = super.makeView(withIdentifier: identifier, owner: owner) {
            if let place = spareCells[identifier]?.firstIndex(where: { $0 === view }) { spareCells[identifier]?.remove(at: place) }
            return view
        }
        while let view = spareCells[identifier]?.popLast() {
            guard view.superview == nil else { continue }
            view.prepareForReuse()
            return view
        }
        return nil
    }

    private func shownCells() -> [NSView] {
        var cells: [NSView] = []
        var known = Set<ObjectIdentifier>()
        enumerateAvailableRowViews { row, _ in
            for column in 0..<row.numberOfColumns {
                guard let cell = row.view(atColumn: column) as? NSTableCellView, cell.identifier != nil,
                      known.insert(ObjectIdentifier(cell)).inserted else { continue }
                cells.append(cell)
            }
        }
        return cells
    }

    private func keepForReuse(_ cells: [NSView]) {
        for cell in cells where cell.window == nil {
            guard let identifier = cell.identifier, spareCells[identifier, default: []].count < 1_500 else { continue }
            cell.removeFromSuperview()
            spareCells[identifier, default: []].append(cell)
        }
    }

    /// The same number of rows with other songs in them: a new order, another tab. The rows stay and only get new
    /// content, about ten times faster than `reloadData()`. Like there, nothing is selected afterwards.
    /// Not for lists with headings, whose rows are of two kinds. False when everything was loaded again.
    @discardableResult
    func reloadContent() -> Bool {
        var shown = IndexSet()
        enumerateAvailableRowViews { _, row in if row >= 0 { shown.insert(row) } }
        guard window != nil, numberOfColumns > 0, !shown.isEmpty, let last = shown.last, last < rowsLoaded,
              dataSource?.numberOfRows?(in: self) == rowsLoaded else {
            reloadData()
            return false
        }
        onReload?()
        if !selectedRowIndexes.isEmpty { deselectAll(nil) }
        reloadData(forRowIndexes: shown, columnIndexes: IndexSet(integersIn: 0..<numberOfColumns))
        return true
    }

    /// A left click ends the edit by itself, the other buttons do not. Rows that came or went meanwhile are only shown
    /// after it, so without this the click would reach another song than the one under the pointer.
    private func endEditBeforeClick() {
        if currentlyEditing { window?.makeFirstResponder(self) }
    }

    override func tile() {
        super.tile()
        guard let headerView else { return }
        if headerEnd.superview !== headerView { headerView.addSubview(headerEnd) }
        let last = tableColumns.lastIndex { !$0.isHidden }.map { headerView.headerRect(ofColumn: $0).maxX } ?? 0
        let end = NSRect(x: last, y: 0, width: max(0, headerView.bounds.width - last), height: headerView.bounds.height)
        headerEnd.isHidden = end.width < 1
        if headerEnd.frame != end { headerEnd.frame = end }
    }
    var onNameTyped: ((String) -> Void)?
    private var typedName = ""
    private var lastTypedAt = Date.distantPast
    var onQuickLookPressed: (() -> Void)?
    var onReturnPressed: (() -> Void)?
    var onOptionReturnPressed: (() -> Void)?
    var onDeletePressed: ((Bool) -> Void)?
    var onCopyRequested: (() -> Void)?
    var onCutRequested: (() -> Void)?
    var onPasteRequested: (() -> Void)?
    var canCopy: (() -> Bool)?
    var canCut: (() -> Bool)?
    var canPaste: (() -> Bool)?
    var canDelete: (() -> Bool)?
    var onContextMenuRequested: ((Int) -> NSMenu?)?
    var onMiddleClickCell: ((Int, String) -> Void)?
    var isGroupRow: ((Int) -> Bool)?
    var isEditingInline: (() -> Bool)?

    private var currentlyEditing: Bool {
        editedRow != -1 || (isEditingInline?() ?? false)
    }

    /// Whether the rows are those of a list of so many songs. Groups add rows of their own.
    func shows(_ songs: Int) -> Bool {
        numberOfRows == songs || (numberOfRows > songs && isGroupRow?(0) ?? false)
    }

    func selectFirstSongIfNoneIsSelected() {
        guard selectedRow < 0, window?.firstResponder === self,
              let first = (0..<min(2, numberOfRows)).first(where: { !(isGroupRow?($0) ?? false) }) else { return }
        selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        scrollRowToVisible(0)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else {
            return super.validateUserInterfaceItem(item)
        }
        switch action {
        case #selector(copy(_:)):
            return !currentlyEditing && (canCopy?() ?? false)
        case #selector(cut(_:)):
            return !currentlyEditing && (canCut?() ?? false)
        case #selector(paste(_:)):
            return !currentlyEditing && (canPaste?() ?? false)
        case #selector(delete(_:)):
            return !currentlyEditing && (canDelete?() ?? false)
        case #selector(selectAll(_:)):
            return !currentlyEditing && numberOfRows > 0
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard !currentlyEditing else { return }
        onCopyRequested?()
    }

    @objc func cut(_ sender: Any?) {
        guard !currentlyEditing else { return }
        onCutRequested?()
    }

    @objc func paste(_ sender: Any?) {
        guard !currentlyEditing else { return }
        onPasteRequested?()
    }

    @objc func delete(_ sender: Any?) {
        guard !currentlyEditing else { return }
        onDeletePressed?(false)
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 {
            endEditBeforeClick()
            let pt = convert(event.locationInWindow, from: nil)
            let clickedRow = row(at: pt)
            let clickedCol = column(at: pt)
            if clickedRow >= 0,
               clickedCol >= 0,
               clickedCol < tableColumns.count,
               !(isGroupRow?(clickedRow) ?? false) {
                let colID = tableColumns[clickedCol].identifier.rawValue
                if colID != "rating" {
                    onMiddleClickCell?(clickedRow, colID)
                    return
                }
            }
        }
        super.otherMouseUp(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘Y -> Quick Look when table has focus
        if !currentlyEditing,
           window?.firstResponder === self,
           flags == .command,
           event.charactersIgnoringModifiers?.lowercased() == "y" {
            onQuickLookPressed?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard !currentlyEditing else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // ⌘Y -> Quick Look preview of selected tracks
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "y" {
            onQuickLookPressed?()
            return
        }

        // ⇧Tab -> the sidebar, where Tab leads back to the songs
        if event.keyCode == 48, flags == .shift, SidebarKeyCatcher.inWindow(window)?.takeKeyboard() == true { return }

        // Return / Enter -> Play selected track; ⌥Return -> Inline edit selected track
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags.isEmpty {
                onReturnPressed?()
                return
            } else if flags == .option {
                onOptionReturnPressed?()
                return
            }
        }

        // Delete / Backspace -> Remove from Playlist (plain) or Remove from Library (⌘⌫)
        if (event.keyCode == 51 || event.keyCode == 117) && (flags.isEmpty || flags == .command) {
            onDeletePressed?(flags == .command)
            return
        }

        if flags.isSubset(of: .shift), let letters = event.characters, typeName(letters) { return }
        super.keyDown(with: event)
    }

    /// Typing a name finds the song. A name may contain spaces but does not start with one.
    private func typeName(_ letters: String) -> Bool {
        if Date().timeIntervalSince(lastTypedAt) > 1 { typedName = "" }
        guard !letters.isEmpty, letters.unicodeScalars.allSatisfy({ scalar in
            // The arrow and function keys are "letters" from F700 on.
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }), !(typedName.isEmpty && letters == " ") else { return false }
        lastTypedAt = Date()
        typedName += letters
        PageKeyboard.noteTyping(letters)
        onNameTyped?(typedName)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        endEditBeforeClick()
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0 else { return nil }
        if !(isGroupRow?(row) ?? false) && !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return onContextMenuRequested?(row)
    }

    // Native macOS Quick Look Responder Chain Support
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        QuickLookPreviewController.shared.beginControl(of: panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        QuickLookPreviewController.shared.endControl(of: panel)
    }
}

// MARK: - Custom Palette-Aware Row View (Harmonious Soft Accent Selection)

private final class SonoKeepTableRowView: NSTableRowView {
    var palette: SKTokens.Palette = SKTokens.palette(for: .studio) {
        didSet {
            if oldValue.resolved != palette.resolved || oldValue.preset != palette.preset || oldValue.accentColor != palette.accentColor {
                needsDisplay = true
            }
        }
    }

    var isPlayingTrackRow: Bool = false {
        didSet {
            if oldValue != isPlayingTrackRow {
                needsDisplay = true
            }
        }
    }

    private var usesNativeSystemSelection: Bool {
        palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system
    }

    override var isSelected: Bool {
        didSet {
            guard oldValue != isSelected else { return }
            refreshStarRatingCells()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isPlayingTrackRow = false
        striped = false
        refreshStarRatingCells()
    }

    private func refreshStarRatingCells() {
        for col in 0..<numberOfColumns {
            if let ratingCell = view(atColumn: col) as? StarRatingCellView {
                ratingCell.refreshSelectionAppearance()
            }
        }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        if !usesNativeSystemSelection {
            return .normal
        }
        return super.interiorBackgroundStyle
    }

    var striped = false { didSet { if oldValue != striped { needsDisplay = true } } }
    override func drawBackground(in dirtyRect: NSRect) {
        if striped, let r = palette.resolved, r.zebraStyle != .off, !isSelected, !isPlayingTrackRow {
            r.zebraRow.ns.setFill()
            bounds.fill()
            return
        }
        if isPlayingTrackRow && !isSelected && !isGroupRowStyle {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let wash = palette.accentSoftFillNSColor
                wash.setFill()
                let insetRect = bounds.insetBy(dx: 4, dy: 0.5)
                NSBezierPath(roundedRect: insetRect, xRadius: 4, yRadius: 4).fill()
            }
            return
        }
        super.drawBackground(in: dirtyRect)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        if usesNativeSystemSelection {
            super.drawSelection(in: dirtyRect)
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fillColor = isEmphasized
                ? palette.selectionBackgroundNSColor
                : palette.selectionUnfocusedBackgroundNSColor
            let insetRect = bounds.insetBy(dx: 4, dy: 0.5)
            fillColor.setFill()
            NSBezierPath(roundedRect: insetRect, xRadius: 4, yRadius: 4).fill()

            do {
                let indicatorColor = palette.resolved?.accent.ring.ns ?? TrackTableView.playingRowAccentColor(for: palette)
                indicatorColor.setFill()
                let barRect = NSRect(
                    x: insetRect.minX + 1.5,
                    y: insetRect.minY + 3.0,
                    width: 3,
                    height: max(4, insetRect.height - 6.0)
                )
                NSBezierPath(roundedRect: barRect, xRadius: 1.25, yRadius: 1.25).fill()
            }
        }
    }
}

// MARK: - Reusable Virtualized Cell Views

private final class TrackTextCellView: NSTableCellView {
    let iconView = NSImageView()
    let labelField = NSTextField()

    private var leadingWithIconConstraint: NSLayoutConstraint!
    private var leadingWithoutIconConstraint: NSLayoutConstraint!
    private var isReservingIconSlot: Bool = false
    private var isFirstColumnInset: Bool = false

    private var normalTextColor: NSColor = .labelColor
    private var normalIconTint: NSColor? = nil
    private var isSecondaryText: Bool = false
    private var isOfflineRow: Bool = false
    var editTextColor: NSColor = .controlTextColor

    private var lastAppliedBackgroundStyle: NSView.BackgroundStyle?
    private var lastAppliedEditable: Bool = false
    private var lastAppliedTextColor: NSColor?
    private var lastAppliedIconTint: NSColor?
    private var lastAppliedIconHidden: Bool = true

    private static let emphasizedOfflineColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75)
    private static let emphasizedSecondaryColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85)

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if oldValue != backgroundStyle {
                applyBackgroundStyle()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.isHidden = true

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.isBordered = false
        labelField.isBezeled = false
        labelField.drawsBackground = false
        labelField.isEditable = false
        labelField.isSelectable = false
        labelField.usesSingleLineMode = true
        labelField.lineBreakMode = .byTruncatingTail
        labelField.cell?.truncatesLastVisibleLine = true
        labelField.font = NSFont.systemFont(ofSize: 12)

        addSubview(iconView)
        addSubview(labelField)
        self.textField = labelField
        self.imageView = iconView

        leadingWithIconConstraint = labelField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4)
        leadingWithoutIconConstraint = labelField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Reserve the same 16 pt even when the title has no glyph.
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            leadingWithoutIconConstraint,
            labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func configureStyle(normalTextColor: NSColor, isSecondary: Bool, isOffline: Bool) {
        self.normalTextColor = normalTextColor
        self.isSecondaryText = isSecondary
        if self.isOfflineRow != isOffline {
            self.isOfflineRow = isOffline
            self.alphaValue = isOffline ? 0.45 : 1.0
        }
        applyBackgroundStyle()
    }

    func insetFirstColumn(_ first: Bool) {
        guard first != isFirstColumnInset else { return }
        isFirstColumnInset = first
        leadingWithoutIconConstraint.constant = first ? 10 : 4
    }

    func setIcon(_ image: NSImage?, tint: NSColor?, reserveSlot: Bool = false) {
        self.normalIconTint = tint
        let needsSlot = (image != nil) || reserveSlot
        if iconView.image !== image {
            iconView.image = image
        }
        let shouldHide = (image == nil)
        if iconView.isHidden != shouldHide {
            iconView.isHidden = shouldHide
        }
        if needsSlot != isReservingIconSlot {
            isReservingIconSlot = needsSlot
            if needsSlot {
                leadingWithoutIconConstraint.isActive = false
                leadingWithIconConstraint.isActive = true
            } else {
                leadingWithIconConstraint.isActive = false
                leadingWithoutIconConstraint.isActive = true
            }
        }
        applyBackgroundStyle()
    }

    func applyBackgroundStyle() {
        let editable = labelField.isEditable
        if editable {
            if !lastAppliedEditable || lastAppliedTextColor !== editTextColor {
                labelField.textColor = editTextColor
                lastAppliedTextColor = editTextColor
                lastAppliedEditable = true
            }
            return
        }
        let style = backgroundStyle
        let targetTextColor: NSColor
        let targetIconTint: NSColor?
        if style == .emphasized {
            if isOfflineRow {
                targetTextColor = Self.emphasizedOfflineColor
                targetIconTint = Self.emphasizedOfflineColor
            } else if isSecondaryText {
                targetTextColor = Self.emphasizedSecondaryColor
                targetIconTint = .alternateSelectedControlTextColor
            } else {
                targetTextColor = .alternateSelectedControlTextColor
                targetIconTint = .alternateSelectedControlTextColor
            }
        } else {
            targetTextColor = normalTextColor
            targetIconTint = normalIconTint
        }
        if lastAppliedEditable || lastAppliedBackgroundStyle != style || lastAppliedTextColor !== targetTextColor {
            labelField.textColor = targetTextColor
            lastAppliedTextColor = targetTextColor
        }
        let iconHidden = iconView.isHidden
        if !iconHidden {
            if lastAppliedEditable || lastAppliedBackgroundStyle != style || lastAppliedIconTint !== targetIconTint || lastAppliedIconHidden {
                iconView.contentTintColor = targetIconTint
                lastAppliedIconTint = targetIconTint
            }
        }
        lastAppliedIconHidden = iconHidden
        lastAppliedBackgroundStyle = style
        lastAppliedEditable = false
    }
}

internal final class StarRatingCellView: NSTableCellView {
    private static var glyphImageCache: [String: NSImage] = [:]
    private static let skippedIndicatorImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        return NSImage(systemSymbolName: "nosign", accessibilityDescription: String(localized: "Skipped in Automation"))?
            .withSymbolConfiguration(cfg)
    }()

    private static var cachedVoiceOverEnabled: Bool = {
        let initial = NSWorkspace.shared.isVoiceOverEnabled
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                StarRatingCellView.cachedVoiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled
            }
        }
        return initial
    }()

    private struct AppearanceSignature: Equatable {
        let displayRating: Int
        let isSkippedInAutomation: Bool
        let isEmphasized: Bool
        let showHollowStars: Bool
        let isHovering: Bool
        let isVoiceOverEnabled: Bool
        let glyph: StudioRatingGlyph
        let effectiveAppearanceName: NSAppearance.Name
        let palette: SKTokens.Palette
        let hoverAccentColor: NSColor?
    }

    var onRatingSelected: ((Int) -> Void)?
    private var currentRating: Int = 0
    private var hasConfiguredOnce: Bool = false
    private var isSkippedInAutomation: Bool = false
    private var isOfflineRow: Bool = false
    private var hoveredRating: Int? = nil
    private var hoverAccentColor: NSColor = .controlAccentColor
    private var currentPalette: SKTokens.Palette = SKTokens.palette(for: .studio)
    private var lastAppearanceSignature: AppearanceSignature?
    private var trackingAreaRef: NSTrackingArea?
    internal private(set) var appearanceRenderCountForTesting = 0

    private let stackView = NSStackView()
    private let skippedIndicatorView = NSImageView()
    internal private(set) var starButtons: [NSButton] = []

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if oldValue != backgroundStyle {
                applyStarAppearance()
            }
        }
    }

    private var isRowSelected: Bool {
        (superview as? NSTableRowView)?.isSelected ?? (backgroundStyle == .emphasized)
    }

    private var enclosingTableView: NSTableView? {
        var cursor = superview
        while let current = cursor {
            if let tv = current as? NSTableView { return tv }
            cursor = current.superview
        }
        return nil
    }

    private var shouldShowSelectionHollowStars: Bool {
        guard isRowSelected else { return false }
        if let tv = enclosingTableView, tv.selectedRowIndexes.count > 1 {
            return false
        }
        return true
    }

    func refreshSelectionAppearance() {
        applyStarAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hoveredRating = nil
        onRatingSelected = nil
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            hoveredRating = nil
            return
        }
        applyStarAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && hoveredRating != nil {
            hoveredRating = nil
            applyStarAppearance()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastAppearanceSignature = nil
        applyStarAppearance()
    }

    private func setup() {
        stackView.orientation = .horizontal
        stackView.spacing = 1
        stackView.alignment = .centerY
        stackView.detachesHiddenViews = false
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        for i in 1...5 {
            let btn = NSButton()
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.imagePosition = .imageOnly
            btn.tag = i
            btn.target = self
            btn.action = #selector(starClicked(_:))
            btn.setAccessibilityLabel(String(localized: "Rate \(countText(i, "star"))"))
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 13),
                btn.heightAnchor.constraint(equalToConstant: 13)
            ])
            starButtons.append(btn)
            stackView.addArrangedSubview(btn)
        }

        skippedIndicatorView.translatesAutoresizingMaskIntoConstraints = false
        skippedIndicatorView.isHidden = true
        skippedIndicatorView.image = Self.skippedIndicatorImage
        skippedIndicatorView.toolTip = String(localized: "Skipped in Shuffle and Auto-DJ. You can still play this track manually.")
        skippedIndicatorView.setAccessibilityLabel(String(localized: "Skipped in Automation"))
        NSLayoutConstraint.activate([
            skippedIndicatorView.widthAnchor.constraint(equalToConstant: 11),
            skippedIndicatorView.heightAnchor.constraint(equalToConstant: 11)
        ])
        stackView.addArrangedSubview(skippedIndicatorView)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Track rating"))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Prevent accidental pointer rating clicks on first click into an unselected row unless hovered, selected, or VoiceOver is active.
        guard isRowSelected || hoveredRating != nil || Self.cachedVoiceOverEnabled else {
            return nil
        }
        return super.hitTest(point)
    }

    private func halfStarRating(at pointInSelf: NSPoint) -> Int? {
        for btn in starButtons {
            let btnFrame = convert(btn.bounds, from: btn)
            if btnFrame.insetBy(dx: -1, dy: -4).contains(pointInSelf) {
                let localMidX = btnFrame.midX
                let isLeftHalf = pointInSelf.x < localMidX
                let full = btn.tag * 20
                return isLeftHalf ? (full - 10) : full
            }
        }
        return nil
    }

    private static weak var hoveredCell: StarRatingCellView?

    /// Scrolling moves a row out from under a still pointer, and no exit event is certain to follow.
    static func clearHoverIfPointerLeft() {
        guard let cell = hoveredCell, cell.hoveredRating != nil else { return }
        if let window = cell.window,
           cell.bounds.contains(cell.convert(window.mouseLocationOutsideOfEventStream, from: nil)) { return }
        cell.hoveredRating = nil
        cell.applyStarAppearance()
        hoveredCell = nil
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let matched = halfStarRating(at: pt)
        if matched != nil { Self.hoveredCell = self }
        if hoveredRating != matched {
            hoveredRating = matched
            applyStarAppearance()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredRating != nil {
            hoveredRating = nil
            applyStarAppearance()
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow
            onRatingSelected?(HalfStarRating.stepped(currentRating, deltaHalfStars: -1))
        case 124: // Right arrow
            onRatingSelected?(HalfStarRating.stepped(currentRating, deltaHalfStars: 1))
        case 51, 117: // Delete / Forward Delete
            onRatingSelected?(0)
        default:
            if let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let digit = Int(chars),
               (0...5).contains(digit) {
                onRatingSelected?(digit * 20)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    func configure(
        rating: Int,
        isSkippedInAutomation: Bool = false,
        isOffline: Bool,
        hoverAccent: NSColor = .controlAccentColor,
        palette: SKTokens.Palette = SKTokens.palette(for: .studio)
    ) {
        let ratingChanged = (!hasConfiguredOnce || self.currentRating != rating)
        self.hasConfiguredOnce = true
        self.currentRating = rating
        self.isSkippedInAutomation = isSkippedInAutomation
        if self.isOfflineRow != isOffline {
            self.isOfflineRow = isOffline
            self.alphaValue = isOffline ? 0.45 : 1.0
        }
        self.hoverAccentColor = hoverAccent
        self.currentPalette = palette
        self.hoveredRating = nil
        if ratingChanged {
            setAccessibilityValue(HalfStarRating.spokenAccessibilityValue(for: rating))
        }
        applyStarAppearance()
    }

    private static func rgbaCacheKey(for color: NSColor) -> String {
        let resolved = color.usingColorSpace(.sRGB) ?? color
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return "\(Int((r * 255).rounded())),\(Int((g * 255).rounded())),\(Int((b * 255).rounded())),\(Int((a * 255).rounded()))"
    }

    /// Renders a geometric half-step rating glyph image matching SwiftUI's `HalfStarRatingView` across all 4 glyph styles
    /// (`.stars`, `.dots`, `.hearts`, `.numbers`), using true left-half clipping for half-hearts and half-numbers instead of opacity.
    static func makeRatingGlyphImage(
        glyph: StudioRatingGlyph,
        starIndex: Int,
        fillState: Int,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        fillColor: NSColor,
        emptyColor: NSColor,
        precomputedFillKey: String? = nil,
        precomputedEmptyKey: String? = nil
    ) -> NSImage? {
        let effectiveIndex = (glyph == .numbers) ? starIndex : 0
        let fillKey = fillState > 0 ? (precomputedFillKey ?? rgbaCacheKey(for: fillColor)) : ""
        let emptyKey = (fillState == 0 || (fillState == 1 && (glyph == .hearts || glyph == .numbers)))
            ? (precomputedEmptyKey ?? rgbaCacheKey(for: emptyColor))
            : ""
        let cacheKey = "\(glyph.rawValue)|\(effectiveIndex)|\(fillState)|\(Int((pointSize * 10).rounded()))|\(Int((weight.rawValue * 100).rounded()))|\(fillKey)|\(emptyKey)"
        if let cached = glyphImageCache[cacheKey] {
            return cached
        }

        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let emptyName: String
        let filledName: String
        let nativeHalfName: String?

        switch glyph {
        case .dots:
            emptyName = "circle"
            filledName = "circle.fill"
            nativeHalfName = "circle.lefthalf.filled"
        case .hearts:
            emptyName = "heart"
            filledName = "heart.fill"
            nativeHalfName = nil
        case .numbers:
            emptyName = "\(starIndex).circle"
            filledName = "\(starIndex).circle.fill"
            nativeHalfName = nil
        case .stars:
            emptyName = "star"
            filledName = "star.fill"
            nativeHalfName = "star.leadinghalf.filled"
        }

        func tinted(_ symbol: NSImage, color: NSColor) -> NSImage {
            let out = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            out.isTemplate = false
            return out
        }

        let rendered: NSImage?
        if fillState == 2 {
            rendered = NSImage(systemSymbolName: filledName, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
                .map { tinted($0, color: fillColor) }
        } else if fillState == 0 {
            rendered = NSImage(systemSymbolName: emptyName, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
                .map { tinted($0, color: emptyColor) }
        } else if let halfName = nativeHalfName,
                  let img = NSImage(systemSymbolName: halfName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            rendered = tinted(img, color: fillColor)
        } else if let emptyImg = NSImage(systemSymbolName: emptyName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg),
                  let filledImg = NSImage(systemSymbolName: filledName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            // True geometric left-half clip over the empty outline glyph for hearts and numbers
            let canvasSize = NSSize(
                width: max(emptyImg.size.width, filledImg.size.width),
                height: max(emptyImg.size.height, filledImg.size.height)
            )
            let tintedEmpty = tinted(emptyImg, color: emptyColor)
            let tintedFilled = tinted(filledImg, color: fillColor)
            let composite = NSImage(size: canvasSize, flipped: false) { rect in
                let emptyRect = NSRect(
                    x: (rect.width - tintedEmpty.size.width) * 0.5,
                    y: (rect.height - tintedEmpty.size.height) * 0.5,
                    width: tintedEmpty.size.width,
                    height: tintedEmpty.size.height
                )
                tintedEmpty.draw(in: emptyRect)

                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: rect.width * 0.5, height: rect.height)).addClip()
                let filledRect = NSRect(
                    x: (rect.width - tintedFilled.size.width) * 0.5,
                    y: (rect.height - tintedFilled.size.height) * 0.5,
                    width: tintedFilled.size.width,
                    height: tintedFilled.size.height
                )
                tintedFilled.draw(in: filledRect)
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
            composite.isTemplate = false
            rendered = composite
        } else {
            rendered = nil
        }

        if let rendered {
            if glyphImageCache.count > 256 {
                glyphImageCache.removeAll(keepingCapacity: true)
            }
            glyphImageCache[cacheKey] = rendered
        }
        return rendered
    }

    private func applyStarAppearance() {
        let displayRating = hoveredRating ?? max(0, min(100, currentRating))
        let isEmphasized = (backgroundStyle == .emphasized)
        let isHovering = (hoveredRating != nil)
        let isVoiceOver = Self.cachedVoiceOverEnabled
        let showHollowStars = shouldShowSelectionHollowStars || isHovering || isVoiceOver
        let glyph = currentPalette.resolved?.ratingGlyph ?? .stars

        let signature = AppearanceSignature(
            displayRating: displayRating,
            isSkippedInAutomation: isSkippedInAutomation,
            isEmphasized: isEmphasized,
            showHollowStars: showHollowStars,
            isHovering: isHovering,
            isVoiceOverEnabled: isVoiceOver,
            glyph: glyph,
            effectiveAppearanceName: effectiveAppearance.name,
            palette: currentPalette,
            hoverAccentColor: isHovering ? hoverAccentColor : nil
        )
        guard signature != lastAppearanceSignature else { return }
        lastAppearanceSignature = signature
        appearanceRenderCountForTesting += 1

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fillColor: NSColor
            let emptyColor: NSColor
            if isEmphasized {
                fillColor = NSColor.alternateSelectedControlTextColor
                emptyColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.45)
            } else if isHovering {
                fillColor = hoverAccentColor
                emptyColor = currentPalette.inkNSColor.withAlphaComponent(0.36)
            } else {
                fillColor = currentPalette.secondaryInkNSColor
                emptyColor = currentPalette.inkNSColor.withAlphaComponent(0.36)
            }

            let resolvedFillKey = Self.rgbaCacheKey(for: fillColor)
            let resolvedEmptyKey = Self.rgbaCacheKey(for: emptyColor)

            for (idx, btn) in starButtons.enumerated() {
                let starNum = idx + 1
                let fillState = HalfStarRating.starFillState(for: displayRating, starIndex: starNum)
                let shouldHide = (fillState == 0) && !showHollowStars
                if btn.isHidden != shouldHide {
                    btn.isHidden = shouldHide
                }
                guard !shouldHide else { continue }
                let img = Self.makeRatingGlyphImage(
                    glyph: glyph,
                    starIndex: starNum,
                    fillState: fillState,
                    pointSize: 10,
                    weight: .regular,
                    fillColor: fillColor,
                    emptyColor: emptyColor,
                    precomputedFillKey: resolvedFillKey,
                    precomputedEmptyKey: resolvedEmptyKey
                )
                if btn.image !== img {
                    btn.image = img
                }
            }

            let hideSkipped = !isSkippedInAutomation
            if skippedIndicatorView.isHidden != hideSkipped {
                skippedIndicatorView.isHidden = hideSkipped
            }
            if isSkippedInAutomation {
                let targetTint: NSColor = isEmphasized ? .alternateSelectedControlTextColor : .systemRed
                if skippedIndicatorView.contentTintColor !== targetTint {
                    skippedIndicatorView.contentTintColor = targetTint
                }
            }
        }
    }

    /// V5: Allows star activation via VoiceOver (`AXPress`), keyboard focus, or programmatic click on unselected rows
    /// while still guarding accidental raw pointer clicks when neither selected nor hovered.
    static func shouldAcceptStarClick(
        isRowSelected: Bool,
        hoveredStar: Int?,
        clickedTag: Int,
        isVoiceOverEnabled: Bool,
        isPointerEvent: Bool
    ) -> Bool {
        if isRowSelected || hoveredStar == clickedTag {
            return true
        }
        return isVoiceOverEnabled || !isPointerEvent
    }

    @objc internal func starClicked(_ sender: NSButton) {
        let currentEvent = NSApp?.currentEvent
        let currentEventType = currentEvent?.type
        let isPointerEvent = (currentEventType == .leftMouseDown || currentEventType == .leftMouseUp)
        let hoveredStarTag = hoveredRating.map { Int(clamped: ceil(Double($0) / 20.0)) }
        guard Self.shouldAcceptStarClick(
            isRowSelected: isRowSelected,
            hoveredStar: hoveredStarTag,
            clickedTag: sender.tag,
            isVoiceOverEnabled: Self.cachedVoiceOverEnabled,
            isPointerEvent: isPointerEvent
        ) else {
            return
        }
        let candidateRating: Int
        if isPointerEvent, let event = currentEvent {
            let pt = convert(event.locationInWindow, from: nil)
            candidateRating = halfStarRating(at: pt) ?? (sender.tag * 20)
        } else {
            candidateRating = sender.tag * 20
        }
        let target = HalfStarRating.toggled(current: currentRating, target: candidateRating)
        onRatingSelected?(target)
    }
}

private final class GroupHeaderCellView: NSTableCellView {
    private let titleField = NSTextField()
    private let subtitleField = NSTextField()
    private let bottomHairline = NSView()
    private var currentPalette: SKTokens.Palette = SKTokens.palette(for: .studio)

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.isOpaque = true

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.isBordered = false
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.lineBreakMode = .byTruncatingTail
        titleField.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleField.textColor = .labelColor

        subtitleField.translatesAutoresizingMaskIntoConstraints = false
        subtitleField.isBordered = false
        subtitleField.isBezeled = false
        subtitleField.drawsBackground = false
        subtitleField.isEditable = false
        subtitleField.isSelectable = false
        subtitleField.alignment = .left
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        bottomHairline.translatesAutoresizingMaskIntoConstraints = false
        bottomHairline.wantsLayer = true

        addSubview(titleField)
        addSubview(subtitleField)
        addSubview(bottomHairline)

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),

            subtitleField.leadingAnchor.constraint(equalTo: titleField.trailingAnchor, constant: 8),
            subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            subtitleField.centerYAnchor.constraint(equalTo: centerYAnchor),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: 0.5)
        ])

        applyAppearanceColors()
    }

    override func updateLayer() {
        super.updateLayer()
        applyAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.isOpaque = true
            layer?.backgroundColor = currentPalette.backgroundNSColor.cgColor
            bottomHairline.layer?.backgroundColor = currentPalette.hairlineNSColor.cgColor
            titleField.textColor = currentPalette.inkNSColor
            subtitleField.textColor = currentPalette.secondaryInkNSColor
        }
    }

    func configure(title: String, subtitle: String, palette: SKTokens.Palette) {
        currentPalette = palette
        titleField.stringValue = title
        subtitleField.stringValue = subtitle.isEmpty ? "" : "· \(subtitle)"
        applyAppearanceColors()
    }
}

// MARK: - Integrity Column Cell View (Pure Lightweight AppKit, Zero NSHostingView)

private final class IntegrityCellView: NSTableCellView {
    private static var symbolImageCache: [String: NSImage] = [:]
    private static let cautionFillNSColor = NSColor(srgbRed: 196.0 / 255.0, green: 138.0 / 255.0, blue: 16.0 / 255.0, alpha: 0.12)

    private struct VisualSignature: Equatable {
        let verdict: SpectralVerdict
        let text: String
        let textSize: SKTextSize
        let preset: SKThemePreset
        let accentColor: SKAccentColor
        let resolved: ResolvedStudioPalette?
        let isEmphasized: Bool
    }

    private let pillView = NSView()
    private let symbolView = NSImageView()
    private let labelField = NSTextField()

    private var pillLeadingPadding: NSLayoutConstraint!
    private var pillTrailingPadding: NSLayoutConstraint!
    private var pillTopPadding: NSLayoutConstraint!
    private var pillBottomPadding: NSLayoutConstraint!
    private var labelLeadingWithSymbol: NSLayoutConstraint!
    private var labelLeadingNoSymbol: NSLayoutConstraint!

    private var isShowingSymbol: Bool = false
    private var isPillChrome: Bool = false
    private var lastSignature: VisualSignature?
    private var currentVerdict: SpectralVerdict = .unscanned
    private var currentSampleRateHz: Double?
    private var currentCutoffHz: Double?
    private var currentPalette: SKTokens.Palette = SKTokens.palette(for: .studio)
    private var currentTextSize: SKTextSize = .standard

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if oldValue != backgroundStyle {
                applyVisuals()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.wantsLayer = true
        pillView.layer?.masksToBounds = true

        symbolView.translatesAutoresizingMaskIntoConstraints = false
        symbolView.imageScaling = .scaleProportionallyDown
        symbolView.isHidden = true

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.isBordered = false
        labelField.isBezeled = false
        labelField.drawsBackground = false
        labelField.isEditable = false
        labelField.isSelectable = false
        labelField.usesSingleLineMode = true
        labelField.lineBreakMode = .byTruncatingTail
        labelField.cell?.truncatesLastVisibleLine = true

        addSubview(pillView)
        pillView.addSubview(symbolView)
        pillView.addSubview(labelField)
        self.textField = labelField
        self.imageView = symbolView

        pillLeadingPadding = symbolView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 0)
        pillTrailingPadding = labelField.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: 0)
        pillTopPadding = labelField.topAnchor.constraint(equalTo: pillView.topAnchor, constant: 0)
        pillBottomPadding = labelField.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: 0)
        labelLeadingWithSymbol = labelField.leadingAnchor.constraint(equalTo: symbolView.trailingAnchor, constant: 3)
        labelLeadingNoSymbol = labelField.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 0)

        NSLayoutConstraint.activate([
            pillView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            pillView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            pillView.centerYAnchor.constraint(equalTo: centerYAnchor),

            pillLeadingPadding,
            symbolView.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 11),
            symbolView.heightAnchor.constraint(equalToConstant: 11),

            labelLeadingNoSymbol,
            pillTrailingPadding,
            pillTopPadding,
            pillBottomPadding
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    override func layout() {
        super.layout()
        if isPillChrome {
            pillView.layer?.cornerRadius = pillView.bounds.height * 0.5
        } else if pillView.layer?.cornerRadius != 0 {
            pillView.layer?.cornerRadius = 0
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastSignature = nil
        applyVisuals()
    }

    func configure(
        verdict: SpectralVerdict,
        sampleRateHz: Double?,
        cutoffHz: Double?,
        palette: SKTokens.Palette,
        textSize: SKTextSize
    ) {
        currentVerdict = verdict
        currentSampleRateHz = sampleRateHz
        currentCutoffHz = cutoffHz
        currentPalette = palette
        currentTextSize = textSize
        applyVisuals()
    }

    private static func cachedSymbol(named name: String, pointSize: CGFloat) -> NSImage? {
        let key = "\(name)|\(Int((pointSize * 10).rounded()))"
        if let hit = symbolImageCache[key] { return hit }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        symbolImageCache[key] = img
        return img
    }

    private func applyVisuals() {
        let helper = SKIntegrityLabel(
            verdict: currentVerdict,
            sampleRateHz: currentSampleRateHz,
            cutoffHz: currentCutoffHz
        )
        let text = helper.displayText
        let isEmphasized = (backgroundStyle == .emphasized)
        let sig = VisualSignature(
            verdict: currentVerdict,
            text: text,
            textSize: currentTextSize,
            preset: currentPalette.preset,
            accentColor: currentPalette.accentColor,
            resolved: currentPalette.resolved,
            isEmphasized: isEmphasized
        )
        guard sig != lastSignature else { return }
        lastSignature = sig

        if labelField.stringValue != text {
            labelField.stringValue = text
        }
        setAccessibilityLabel(helper.accessibilitySummary)

        let captionPt = CGFloat(currentTextSize.captionFontSize)
        let weight: NSFont.Weight = currentVerdict.isSuspect ? .semibold : .regular
        let font: NSFont = currentPalette.resolvedCustomFonts.technical.isCustom
            ? currentPalette.technicalNSFont(size: captionPt)
            : NSFont.monospacedSystemFont(ofSize: captionPt, weight: weight)
        if labelField.font !== font {
            labelField.font = font
        }

        let symbolName: String?
        switch currentVerdict {
        case .verifiedHiRes: symbolName = "checkmark"
        case .inconclusive: symbolName = "questionmark.circle"
        case .upsampled44to48, .fakeHiRes: symbolName = "exclamationmark.triangle"
        case .fakeLossless: symbolName = "xmark"
        case .unscanned, .verifiedLossless, .lossy: symbolName = nil
        }

        let needsPill: Bool
        switch currentVerdict {
        case .inconclusive, .upsampled44to48, .fakeHiRes, .fakeLossless:
            needsPill = true
        case .unscanned, .verifiedLossless, .verifiedHiRes, .lossy:
            needsPill = false
        }

        let hasSymbol = (symbolName != nil)
        if hasSymbol != isShowingSymbol {
            isShowingSymbol = hasSymbol
            symbolView.isHidden = !hasSymbol
            if hasSymbol {
                labelLeadingNoSymbol.isActive = false
                labelLeadingWithSymbol.isActive = true
            } else {
                labelLeadingWithSymbol.isActive = false
                labelLeadingNoSymbol.isActive = true
            }
        }
        if let symbolName {
            let symPt = max(9.0, captionPt - 2.0)
            let img = Self.cachedSymbol(named: symbolName, pointSize: symPt)
            if symbolView.image !== img {
                symbolView.image = img
            }
        } else if symbolView.image != nil {
            symbolView.image = nil
        }

        if needsPill != isPillChrome {
            isPillChrome = needsPill
            let hPad: CGFloat = needsPill ? 6 : 0
            let vPad: CGFloat = needsPill ? 2 : 0
            pillLeadingPadding.constant = hPad
            labelLeadingNoSymbol.constant = hPad
            pillTrailingPadding.constant = -hPad
            pillTopPadding.constant = vPad
            pillBottomPadding.constant = -vPad
            needsLayout = true
        }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fg: NSColor
            var bgCG: CGColor? = nil
            var borderCG: CGColor? = nil
            var borderW: CGFloat = 0

            switch currentVerdict {
            case .unscanned:
                fg = isEmphasized
                    ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75)
                    : currentPalette.secondaryInkNSColor.withAlphaComponent(0.72)
            case .verifiedLossless, .lossy:
                fg = isEmphasized
                    ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85)
                    : currentPalette.secondaryInkNSColor
            case .verifiedHiRes:
                fg = isEmphasized
                    ? .alternateSelectedControlTextColor
                    : currentPalette.inkNSColor
            case .inconclusive:
                fg = isEmphasized
                    ? .alternateSelectedControlTextColor
                    : currentPalette.secondaryInkNSColor
                borderCG = (isEmphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.45) : currentPalette.hairlineNSColor).cgColor
                borderW = 0.75
            case .upsampled44to48, .fakeHiRes:
                fg = NSColor(currentPalette.cautionTextColor)
                bgCG = Self.cautionFillNSColor.cgColor
            case .fakeLossless:
                let crit = NSColor(currentPalette.criticalTextColor)
                fg = crit
                bgCG = crit.withAlphaComponent(0.10).cgColor
            }

            labelField.textColor = fg
            if hasSymbol {
                symbolView.contentTintColor = fg
            }
            pillView.layer?.backgroundColor = bgCG
            pillView.layer?.borderColor = borderCG
            pillView.layer?.borderWidth = borderW
            if needsPill {
                pillView.layer?.cornerRadius = pillView.bounds.height * 0.5
            } else {
                pillView.layer?.cornerRadius = 0
            }
        }
    }
}

// MARK: - NSViewRepresentable Bridge

internal struct AppKitTrackTableRepresentable: NSViewRepresentable {
    let appState: AppState
    let tracks: [Track]
    let displayedTracksRevision: Int
    var customTracksRevision: Int? = nil
    var isSortedElsewhere = false
    let isUsingAppStateDisplayedTracks: Bool
    let isVirtualizedMode: Bool
    let virtualizedRowCount: Int
    let virtualizedQueryRevision: Int
    var virtualizedMarksRevision: Int = 0
    let virtualizedQuery: String
    let virtualizedSourceID: UUID?
    let virtualizedSortSpec: TrackSortSpec
    let columns: [TableColumnConfig]
    let sortSpec: TrackSortSpec
    let groupByField: String?
    let destination: SidebarDestination
    let selectedTrackIDs: Set<UUID>
    let selectionRevision: Int
    let currentTrackID: UUID?
    let playbackStatus: PlaybackStatus
    let virtualTags: [VirtualTagDefinition]
    let textSize: SKTextSize
    let rowDensity: SKRowDensity
    let palette: SKTokens.Palette
    let pendingRevealTrackID: UUID?
    let onRevealCompleted: (() -> Void)?
    var pendingJumpToRowIndex: Int? = nil
    var onJumpCompleted: (() -> Void)? = nil
    var onVisibleTopRowChanged: ((Int) -> Void)? = nil
    var alphabetState: TrackTableAlphabetState? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        let tableBg = palette.surfaceNSColor
        scrollView.backgroundColor = tableBg
        context.coordinator.lastAppliedBackgroundPalette = palette

        let tableView = SonoKeepNSTableView()
        tableView.style = .plain
        tableView.backgroundColor = tableBg
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsColumnSelection = false
        tableView.allowsTypeSelect = false // The table reads typed names itself, with spaces in them.
        tableView.rowHeight = palette.effectiveTableRowHeight(density: rowDensity, textSize: textSize)
        tableView.intercellSpacing = NSSize(width: 6, height: 1)
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.gridStyleMask = []
        tableView.focusRingType = .none

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))

        tableView.setDraggingSourceOperationMask([.copy, .link], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.registerForDraggedTypes([.sonoKeepTrackID, .fileURL])

        tableView.headerView = SongTableHeader(frame: tableView.headerView?.frame ?? .zero)
        tableView.cornerView = SongTableHeaderEnd(frame: tableView.cornerView?.frame ?? .zero)
        tableView.headerLook = SongTableHeaderLook(palette)
        let headerMenu = NSMenu(title: String(localized: "Columns"))
        headerMenu.delegate = context.coordinator
        tableView.headerView?.menu = headerMenu

        tableView.isEditingInline = { [weak coord = context.coordinator] in
            coord?.isInlineEditing ?? false
        }
        tableView.onNameTyped = { [weak coord = context.coordinator] text in
            coord?.selectSong(startingWith: text)
        }
        tableView.onQuickLookPressed = { [weak coord = context.coordinator] in
            coord?.triggerQuickLookForSelection()
        }
        tableView.onReturnPressed = { [weak coord = context.coordinator] in
            coord?.playSelectedRow()
        }
        tableView.onOptionReturnPressed = { [weak coord = context.coordinator] in
            coord?.beginInlineEditForSelectedRow(preferredColumnID: nil)
        }
        tableView.onDeletePressed = { [weak coord = context.coordinator] commandHeld in
            coord?.handleDeleteKey(commandHeld: commandHeld)
        }
        tableView.onMiddleClickCell = { [weak coord = context.coordinator] row, colID in
            coord?.handleMiddleClickCell(row: row, columnID: colID)
        }
        tableView.onCopyRequested = { [weak coord = context.coordinator] in
            coord?.copySelectedTracksToPasteboard()
        }
        tableView.onCutRequested = { [weak coord = context.coordinator] in
            coord?.cutSelectedTracksFromPlaylist()
        }
        tableView.onPasteRequested = { [weak coord = context.coordinator] in
            coord?.pasteTracksFromPasteboard()
        }
        tableView.canCopy = { [weak coord = context.coordinator] in
            coord?.hasSelectedTracks ?? false
        }
        tableView.canCut = { [weak coord = context.coordinator] in
            coord?.canCutSelection ?? false
        }
        tableView.canPaste = { [weak coord = context.coordinator] in
            coord?.canPasteIntoCurrentDestination ?? false
        }
        tableView.canDelete = { [weak coord = context.coordinator] in
            coord?.hasSelectedTracks ?? false
        }
        tableView.onContextMenuRequested = { [weak coord = context.coordinator] row in
            coord?.buildContextMenu(clickedRow: row)
        }
        tableView.isGroupRow = { [weak coord = context.coordinator] row in
            coord?.isGroupRow(at: row) ?? false
        }

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        context.coordinator.attachScrollObserver(to: scrollView)

        DispatchQueue.main.async { [weak tableView] in
            guard let tableView, let win = tableView.window else { return }
            if win.firstResponder == nil || win.firstResponder === win {
                win.makeFirstResponder(tableView)
            }
        }

        context.coordinator.applyUpdate(
            tracks: tracks,
            displayedTracksRevision: displayedTracksRevision,
            isUsingAppStateDisplayedTracks: isUsingAppStateDisplayedTracks,
            isVirtualizedMode: isVirtualizedMode,
            virtualizedRowCount: virtualizedRowCount,
            virtualizedQueryRevision: virtualizedQueryRevision,
            virtualizedMarksRevision: virtualizedMarksRevision,
            virtualizedQuery: virtualizedQuery,
            virtualizedSourceID: virtualizedSourceID,
            virtualizedSortSpec: virtualizedSortSpec,
            columns: columns,
            sortSpec: sortSpec,
            groupByField: groupByField,
            destination: destination,
            selectedTrackIDs: selectedTrackIDs,
            selectionRevision: selectionRevision,
            currentTrackID: currentTrackID,
            playbackStatus: playbackStatus,
            virtualTags: virtualTags,
            textSize: textSize,
            rowDensity: rowDensity,
            palette: palette,
            pendingRevealTrackID: pendingRevealTrackID,
            onRevealCompleted: onRevealCompleted,
            pendingJumpToRowIndex: pendingJumpToRowIndex,
            onJumpCompleted: onJumpCompleted,
            onVisibleTopRowChanged: onVisibleTopRowChanged,
            alphabetState: alphabetState,
            customTracksRevision: customTracksRevision,
            isSortedElsewhere: isSortedElsewhere
        )

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let prevBgPalette = context.coordinator.lastAppliedBackgroundPalette
        let bgChanged = prevBgPalette == nil
            || palette.resolved != prevBgPalette?.resolved
            || palette.preset != prevBgPalette?.preset
            || palette.accentColor != prevBgPalette?.accentColor
        if bgChanged {
            let tableBg = palette.surfaceNSColor
            if nsView.backgroundColor != tableBg {
                nsView.backgroundColor = tableBg
            }
            if let tv = nsView.documentView as? NSTableView, tv.backgroundColor != tableBg {
                tv.backgroundColor = tableBg
            }
            (nsView.documentView as? SonoKeepNSTableView)?.headerLook = SongTableHeaderLook(palette)
            context.coordinator.lastAppliedBackgroundPalette = palette
        }
        if context.coordinator.appState !== appState {
            context.coordinator.appState = appState
            context.coordinator.invalidateSelectionSyncTracking()
        }
        context.coordinator.applyUpdate(
            tracks: tracks,
            displayedTracksRevision: displayedTracksRevision,
            isUsingAppStateDisplayedTracks: isUsingAppStateDisplayedTracks,
            isVirtualizedMode: isVirtualizedMode,
            virtualizedRowCount: virtualizedRowCount,
            virtualizedQueryRevision: virtualizedQueryRevision,
            virtualizedMarksRevision: virtualizedMarksRevision,
            virtualizedQuery: virtualizedQuery,
            virtualizedSourceID: virtualizedSourceID,
            virtualizedSortSpec: virtualizedSortSpec,
            columns: columns,
            sortSpec: sortSpec,
            groupByField: groupByField,
            destination: destination,
            selectedTrackIDs: selectedTrackIDs,
            selectionRevision: selectionRevision,
            currentTrackID: currentTrackID,
            playbackStatus: playbackStatus,
            virtualTags: virtualTags,
            textSize: textSize,
            rowDensity: rowDensity,
            palette: palette,
            pendingRevealTrackID: pendingRevealTrackID,
            onRevealCompleted: onRevealCompleted,
            pendingJumpToRowIndex: pendingJumpToRowIndex,
            onJumpCompleted: onJumpCompleted,
            onVisibleTopRowChanged: onVisibleTopRowChanged,
            alphabetState: alphabetState,
            customTracksRevision: customTracksRevision,
            isSortedElsewhere: isSortedElsewhere
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelPendingTasks()
    }

    // MARK: - AppKit Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
        typealias TableRow = SongTableRow
        typealias TableRows = SongTableRows

        var appState: AppState
        weak var tableView: SonoKeepNSTableView? {
            didSet {
                tableView?.onReload = { [weak self] in
                    self?.shownRows.removeAll(keepingCapacity: true)
                    self?.invalidateVirtualizedRowCache()
                }
            }
        }
        var lastAppliedBackgroundPalette: SKTokens.Palette?
        weak var alphabetState: TrackTableAlphabetState?

        private var tracks: [Track] = []
        private var rows = TableRows()
        /// Worked out when it is asked for: most pages are opened and left without it.
        private var knownRowIndexes: [UUID: Int]?
        private var trackRowIndexByID: [UUID: Int] {
            if let knownRowIndexes { return knownRowIndexes }
            let indexes = rows.rowByTrackID()
            knownRowIndexes = indexes
            return indexes
        }
        private var hasRepeatedTracks: Bool { trackRowIndexByID.count < tracks.count }
        /// A click on a column arrived before the list in its order: the table then starts at the top, not where the old first song went.
        private var awaitsNewOrder = false
        private var orderClickedAt = Date.distantPast
        /// Set once the old order came again: it may simply be the new one too, and then nothing more is to come.
        private var newOrderIsDue = Date.distantFuture
        var now: () -> Date = { Date() }
        private var isVirtualizedMode: Bool = false
        private var virtualizedRowCount: Int = 0
        private var lastVirtualizedRevision: Int = -1
        private var lastVirtualizedMarksRevision: Int = 0
        internal private(set) var virtualizedVisibleMarksReloadCountForTesting = 0
        private var virtualizedQuery: String = ""
        private var virtualizedSourceID: UUID? = nil
        private var virtualizedSortSpec: TrackSortSpec = TrackSortSpec()
        private var inFlightVirtualizedPages: Set<Int> = []
        internal var virtualizedPrefetchTasks: [Int: Task<Void, Never>] = [:]
        internal var virtualizedSelectionSyncTask: Task<Void, Never>?
        internal var virtualizedRevealTask: Task<Void, Never>?
        internal var pendingPlayTask: Task<Void, Never>?
        private var lastSyncedVirtualizedSelectionIDs: Set<UUID> = []
        private var lastSyncedSelectionRevision: Int? = nil
        private var lastSyncedSelectionAppStateID: ObjectIdentifier? = nil
        internal private(set) var selectionSyncCountForTesting = 0

        func invalidateSelectionSyncTracking() {
            lastSyncedSelectionRevision = nil
            lastSyncedSelectionAppStateID = nil
            lastSyncedVirtualizedSelectionIDs = []
        }
        private var lastTracksRevision: Int = -1
        private var lastCustomTracksRevision: Int? = nil
        private var lastTracksCount: Int = -1
        private var lastColumns: [TableColumnConfig] = []
        private var lastSortSpec: TrackSortSpec = TrackSortSpec()
        private var lastGroupByField: String?
        private var isSingleAlbumContext: Bool = false
        private var currentDestination: SidebarDestination = .allTracks
        private var currentTrackID: UUID?
        private var playbackStatus: PlaybackStatus = .stopped
        private var virtualTags: [VirtualTagDefinition] = []
        private var virtualTagByKey: [String: VirtualTagDefinition] = [:]
        private var currentTextSize: SKTextSize = .standard
        private var currentRowDensity: SKRowDensity = .standard
        private var currentPalette: SKTokens.Palette = SKTokens.palette(for: .studio)

        // Precomputed cell rendering caches (rebuilt only when palette/textSize/density/columns change)
        private var bodyRegularFont: NSFont = NSFont.systemFont(ofSize: 12, weight: .regular)
        private var bodySemiboldFont: NSFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        private var monoRegularFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        private var monoSemiboldFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        private var firstVisibleColID: String?
        private var playingIconImage: NSImage? = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: String(localized: "Now Playing"))
        private var pausedIconImage: NSImage? = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: String(localized: "Paused"))
        private var lovedIconImage: NSImage? = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: Track.lovedWord)
        private var offlineIconImage: NSImage? = NSImage(systemSymbolName: "externaldrive.badge.xmark", accessibilityDescription: String(localized: "Offline Drive"))
        private var accentNSColor: NSColor = .controlAccentColor
        private var inkNSColor: NSColor = .labelColor
        private var secondaryInkNSColor: NSColor = .secondaryLabelColor
        private var cachedRowHeight: CGFloat = 24
        private var delegateUsesVariableHeights: Bool = false

        // Per-row virtualized cache so 10-12 columns + rowViewForRow perform 1 lookup instead of 13
        private var cachedVirtualizedRowIndex: Int = -1
        private var cachedVirtualizedRowRevision: Int = -1
        private var cachedVirtualizedRowSummary: TrackRowSummary?
        /// What the drawn rows of a large library show. After a change the store holds the new list at once, the table still
        /// the old one until the new one is read, and a scan changes the list every few seconds.
        private var shownRows: [Int: TrackRowSummary] = [:]
        private var virtualizedDragSelection: (rows: IndexSet, revision: Int, resolvedCount: Int, ids: [Int: UUID]?)?

        private var isSyncingSelection = false
        private var isUpdatingColumns = false

        // Inline editing guards so updateNSView never tears down an active editor
        private(set) var isInlineEditing = false
        private var pendingReloadAfterEdit = false
        private var didCancelInlineEdit = false
        private var editingTrackID: UUID?
        private var editingTrackSnapshot: Track?
        private var editingRowIndex: Int?
        private var editingColumnID: String?
        private var editingOriginalText: String = ""

        private var columnResizePersistTask: Task<Void, Never>?
        private var pendingResizedColumns: [TableColumnConfig]?
        private var revealObserverToken: NotificationObserverToken?
        private var scrollBoundsObserverToken: NotificationObserverToken?
        private var pendingRevealTrackID: UUID?
        private var onRevealCompleted: (() -> Void)?
        private var pendingJumpToRowIndex: Int?
        private var onJumpCompleted: (() -> Void)?
        private var onVisibleTopRowChanged: ((Int) -> Void)?
        private var lastReportedVisibleTopRow: Int = -1
        private var lastAlphabetUpdateTime: CFAbsoluteTime = 0
        private var alphabetThrottleWorkItem: DispatchWorkItem?
        private var typedNameTask: Task<Void, Never>?
        private var draggedRows = IndexSet()
        private var pendingAlphabetTopRow: Int?

        private static let editableColumns: Set<String> = [
            "title", "artist", "album", "albumArtist", "genre", "year",
            "composer", "work", "movement", "conductor"
        ]

        private static let monospacedColumns: Set<String> = [
            "trackNumber", "year", "duration", "playCount", "bitrate", "sampleRate", "replayGain", "dynamicRange"
        ]

        private static let secondaryColumnIDs: Set<String> = [
            "duration", "bitrate", "sampleRate", "replayGain", "dynamicRange", "playCount", "dateAdded", "format"
        ]

        init(appState: AppState) {
            self.appState = appState
            super.init()
            rebuildRenderCaches()
            let token = NotificationCenter.default.addObserver(
                forName: Notification.Name("audio.sonokeep.revealCurrentTrack"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let stateID = note.userInfo?["stateID"] as? ObjectIdentifier
                let targetID = (note.userInfo?["trackID"] as? UUID) ?? (note.object as? UUID)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let stateID, stateID != ObjectIdentifier(self.appState) {
                        return
                    }
                    self.handleRevealNotification(trackID: targetID)
                }
            }
            self.revealObserverToken = NotificationObserverToken(token)
        }

        deinit {
            for task in virtualizedPrefetchTasks.values {
                task.cancel()
            }
            virtualizedSelectionSyncTask?.cancel()
            virtualizedRevealTask?.cancel()
            pendingPlayTask?.cancel()
            columnResizePersistTask?.cancel()
            typedNameTask?.cancel()
            groupingTask?.cancel()
            alphabetThrottleWorkItem?.cancel()
        }

        internal func cancelPendingTasks() {
            for task in virtualizedPrefetchTasks.values {
                task.cancel()
            }
            virtualizedPrefetchTasks.removeAll()
            inFlightVirtualizedPages.removeAll()
            virtualizedSelectionSyncTask?.cancel()
            virtualizedSelectionSyncTask = nil
            virtualizedRevealTask?.cancel()
            virtualizedRevealTask = nil
            // `pendingPlayTask` goes on: whoever starts a song and leaves the page at once still wants to hear it.
            columnResizePersistTask?.cancel()
            columnResizePersistTask = nil
            typedNameTask?.cancel()
            typedNameTask = nil
            groupingTask?.cancel()
            groupingTask = nil
            alphabetThrottleWorkItem?.cancel()
            alphabetThrottleWorkItem = nil
        }

        private func rebuildRenderCaches() {
            let bodyPt = CGFloat(currentTextSize.bodyFontSize)
            bodyRegularFont = currentPalette.tableFont(size: bodyPt, weight: .regular)
            bodySemiboldFont = currentPalette.tableFont(size: bodyPt, weight: .semibold)
            if currentPalette.resolvedCustomFonts.technical.isCustom {
                let techFont = currentPalette.technicalNSFont(size: bodyPt)
                monoRegularFont = techFont
                monoSemiboldFont = techFont
            } else {
                monoRegularFont = NSFont.monospacedDigitSystemFont(ofSize: bodyPt, weight: .regular)
                monoSemiboldFont = NSFont.monospacedDigitSystemFont(ofSize: bodyPt, weight: .semibold)
            }
            accentNSColor = TrackTableView.playingRowAccentColor(for: currentPalette)
            inkNSColor = currentPalette.inkNSColor
            secondaryInkNSColor = currentPalette.secondaryInkNSColor
            cachedRowHeight = currentPalette.effectiveTableRowHeight(density: currentRowDensity, textSize: currentTextSize)
        }

        private func refreshFirstVisibleColID(on tableView: NSTableView) {
            firstVisibleColID = tableView.tableColumns.first(where: { !$0.isHidden })?.identifier.rawValue
        }

        private func invalidateVirtualizedRowCache() {
            cachedVirtualizedRowIndex = -1
            cachedVirtualizedRowRevision = -1
            cachedVirtualizedRowSummary = nil
        }

        private func cachedVirtualizedSummary(at row: Int) -> TrackRowSummary? {
            if row == cachedVirtualizedRowIndex && lastVirtualizedRevision == cachedVirtualizedRowRevision {
                return cachedVirtualizedRowSummary
            }
            let summary = appState.virtualizedTrackStore.cachedRow(
                at: row,
                sort: virtualizedSortSpec,
                query: virtualizedQuery,
                sourceID: virtualizedSourceID
            )
            cachedVirtualizedRowIndex = row
            cachedVirtualizedRowRevision = lastVirtualizedRevision
            cachedVirtualizedRowSummary = summary
            return summary
        }

        /// The song a click on `row` means: the one that is drawn there.
        private func songShown(at row: Int) -> TrackRowSummary? {
            let read = cachedVirtualizedSummary(at: row)
            guard let shown = shownRows[row], shown.id != read?.id else { return read }
            return shown
        }

        private func rememberShown(_ summary: TrackRowSummary, at row: Int) {
            if shownRows.count > 2_000 { shownRows = shownRows.filter { abs($0.key - row) < 500 } }
            shownRows[row] = summary
        }

        func jumpToRowImmediately(_ row: Int) {
            guard let tableView else { return }
            pendingJumpToRowIndex = row
            attemptJumpToPendingRow(on: tableView)
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(NSTableViewDelegate.tableView(_:heightOfRow:)) {
                // Enable AppKit's O(1) uniform row-height fast path whenever ungrouped (no per-row height queries across 500k rows).
                return delegateUsesVariableHeights
            }
            return super.responds(to: aSelector)
        }

        func attachScrollObserver(to scrollView: NSScrollView) {
            scrollView.contentView.postsBoundsChangedNotifications = true
            let clipView = scrollView.contentView
            let token = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                // Notification is already delivered on the main thread (queue: .main); run inline with zero Task allocation.
                MainActor.assumeIsolated {
                    guard let self, let scrollView, let tableView = self.tableView else { return }
                    StarRatingCellView.clearHoverIfPointerLeft()
                    var visibleRect = scrollView.contentView.bounds
                    let insets = scrollView.contentView.contentInsets
                    visibleRect.origin.y += insets.top
                    visibleRect.size.height = max(0, visibleRect.size.height - insets.top - insets.bottom)
                    let range = tableView.rows(in: visibleRect)
                    guard range.length > 0 else { return }

                    // Cancel off-screen virtualized prefetches >2 pages outside visible viewport
                    if self.isVirtualizedMode && !self.virtualizedPrefetchTasks.isEmpty {
                        let pageSize = max(1, self.appState.virtualizedTrackStore.pageSize)
                        let visStartPage = max(0, range.location / pageSize)
                        let visEndPage = max(visStartPage, (range.location + max(0, range.length - 1)) / pageSize)
                        let keepLow = max(0, visStartPage - 2)
                        let keepHigh = visEndPage + 2
                        for (pIdx, task) in self.virtualizedPrefetchTasks where pIdx < keepLow || pIdx > keepHigh {
                            task.cancel()
                            self.virtualizedPrefetchTasks.removeValue(forKey: pIdx)
                            self.inFlightVirtualizedPages.remove(pIdx)
                        }
                    }

                    let topRow = max(0, range.location)
                    guard topRow != self.lastReportedVisibleTopRow else { return }
                    self.lastReportedVisibleTopRow = topRow

                    let now = CFAbsoluteTimeGetCurrent()
                    let elapsed = now - self.lastAlphabetUpdateTime
                    if elapsed >= 0.08 {
                        self.alphabetThrottleWorkItem?.cancel()
                        self.alphabetThrottleWorkItem = nil
                        self.pendingAlphabetTopRow = nil
                        self.lastAlphabetUpdateTime = now
                        self.emitVisibleTopRow(topRow)
                    } else {
                        self.pendingAlphabetTopRow = topRow
                        if self.alphabetThrottleWorkItem == nil {
                            let delay = max(0.01, 0.08 - elapsed)
                            let work = DispatchWorkItem { [weak self] in
                                guard let self else { return }
                                self.alphabetThrottleWorkItem = nil
                                self.lastAlphabetUpdateTime = CFAbsoluteTimeGetCurrent()
                                if let pendingRow = self.pendingAlphabetTopRow {
                                    self.pendingAlphabetTopRow = nil
                                    self.emitVisibleTopRow(pendingRow)
                                }
                            }
                            self.alphabetThrottleWorkItem = work
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                        }
                    }
                }
            }
            self.scrollBoundsObserverToken = NotificationObserverToken(token)
        }

        private func emitVisibleTopRow(_ topRow: Int) {
            alphabetState?.updateActiveLetter(forTopRow: topRow)
            onVisibleTopRowChanged?(topRow)
        }

        func isGroupRow(at row: Int) -> Bool {
            if isVirtualizedMode { return false }
            guard rows.indices.contains(row) else { return false }
            if rows.isHeader(row) {
                return true
            }
            return false
        }

        private func cancelVirtualizedPrefetches() {
            for task in virtualizedPrefetchTasks.values {
                task.cancel()
            }
            virtualizedPrefetchTasks.removeAll()
            inFlightVirtualizedPages.removeAll()
            virtualizedSelectionSyncTask?.cancel()
            virtualizedSelectionSyncTask = nil
            virtualizedRevealTask?.cancel()
            virtualizedRevealTask = nil
            invalidateVirtualizedRowCache()
            appState.cancelPendingSelectionResolution()
        }

        private func scheduleVirtualizedPageFetch(forRow row: Int) {
            guard isVirtualizedMode, row >= 0, row < virtualizedRowCount else { return }
            let store = appState.virtualizedTrackStore
            let pageIdx = row / store.pageSize
            let targetPages = [pageIdx, pageIdx + 1].filter { idx in
                let start = idx * store.pageSize
                return start < virtualizedRowCount && !inFlightVirtualizedPages.contains(idx)
            }
            guard !targetPages.isEmpty else { return }

            let capturedQuery = virtualizedQuery
            let capturedSort = virtualizedSortSpec
            let capturedSource = virtualizedSourceID
            let capturedRevision = lastVirtualizedRevision
            let capturedVTags = virtualTags

            for pIdx in targetPages {
                inFlightVirtualizedPages.insert(pIdx)
                virtualizedPrefetchTasks[pIdx] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer {
                        self.inFlightVirtualizedPages.remove(pIdx)
                        self.virtualizedPrefetchTasks.removeValue(forKey: pIdx)
                    }
                    _ = try? await store.prefetchPage(
                        pageIndex: pIdx,
                        sort: capturedSort,
                        query: capturedQuery,
                        sourceID: capturedSource,
                        virtualTags: capturedVTags
                    )
                    guard !Task.isCancelled, self.isVirtualizedMode, self.lastVirtualizedRevision == capturedRevision else { return }
                    if pIdx == 0 { self.refreshSingleAlbumContextOfPages() }
                    self.redrawVisibleRows(ofPage: pIdx)
                    // Own tags need the whole songs. They follow, so the other columns never wait for them.
                    var tags = self.shownOwnTags
                    while !tags.isEmpty {
                        let isRead = await store.readTagTexts(
                            tags, pageIndex: pIdx, sort: capturedSort, query: capturedQuery, sourceID: capturedSource
                        )
                        guard isRead, !Task.isCancelled, self.isVirtualizedMode, self.lastVirtualizedRevision == capturedRevision else { return }
                        self.redrawVisibleRows(ofPage: pIdx)
                        // Another column can have been switched on meanwhile.
                        let shown = self.shownOwnTags
                        tags = shown == tags ? [] : shown
                    }
                }
            }
        }

        private func redrawVisibleRows(ofPage page: Int) {
            guard let tv = tableView, tv.numberOfColumns > 0 else { return }
            let pageSize = appState.virtualizedTrackStore.pageSize
            let start = page * pageSize
            let end = min(start + pageSize, virtualizedRowCount)
            if cachedVirtualizedRowIndex >= start && cachedVirtualizedRowIndex < end {
                invalidateVirtualizedRowCache()
            }
            let visRange = tv.rows(in: tv.visibleRect)
            guard visRange.length > 0 else { return }
            let visStart = max(0, visRange.location)
            let visEnd = min(virtualizedRowCount, visRange.location + visRange.length)
            let reloadStart = max(start, visStart)
            let reloadEnd = min(end, visEnd)
            guard reloadStart < reloadEnd else { return }
            // It would take away the field somebody types in, with what is typed.
            guard !isInlineEditing, tv.editedRow == -1 else {
                pendingReloadAfterEdit = true
                return
            }
            tv.reloadData(
                forRowIndexes: IndexSet(integersIn: reloadStart..<reloadEnd),
                columnIndexes: IndexSet(integersIn: 0..<tv.numberOfColumns)
            )
            refreshVisibleRowViews(on: tv)
        }

        /// The own tags that have a column in the table.
        private var shownOwnTags: [VirtualTagDefinition] {
            tableView?.tableColumns.compactMap { column in
                let id = column.identifier.rawValue
                return id.hasPrefix("virtual:") ? virtualTagByKey[String(id.dropFirst("virtual:".count))] : nil
            } ?? []
        }

        /// Empty until the page has it; the page draws the row again then.
        private func ownTagText(for colID: String, row: Int) -> String {
            guard let tag = virtualTagByKey[String(colID.dropFirst("virtual:".count))] else { return "" }
            if let text = appState.virtualizedTrackStore.cachedTagText(
                tag, at: row, sort: virtualizedSortSpec, query: virtualizedQuery, sourceID: virtualizedSourceID
            ) { return text }
            scheduleVirtualizedPageFetch(forRow: row)
            return ""
        }

        /// A search or a small folder of a large library can show one album, and then its own track numbers.
        private func refreshSingleAlbumContextOfPages() {
            let store = appState.virtualizedTrackStore
            isSingleAlbumContext = false
            guard ["album", "trackNumber"].contains(lastSortSpec.field), virtualizedRowCount <= store.pageSize else { return }
            let albums = (0..<virtualizedRowCount).compactMap {
                store.cachedRow(at: $0, sort: virtualizedSortSpec, query: virtualizedQuery, sourceID: virtualizedSourceID)?.album
            }
            isSingleAlbumContext = albums.count == virtualizedRowCount && TrackNumberColumnPolicy.isSingleAlbum(albums)
        }

        // MARK: - Efficient Zero-Thrash Updates

        func applyUpdate(
            tracks newTracks: [Track],
            displayedTracksRevision newTracksRevision: Int,
            isUsingAppStateDisplayedTracks: Bool,
            isVirtualizedMode newVirtualizedMode: Bool,
            virtualizedRowCount newVirtualizedRowCount: Int,
            virtualizedQueryRevision newVirtualizedQueryRevision: Int,
            virtualizedMarksRevision newVirtualizedMarksRevision: Int = 0,
            virtualizedQuery newVirtualizedQuery: String,
            virtualizedSourceID newVirtualizedSourceID: UUID?,
            virtualizedSortSpec newVirtualizedSortSpec: TrackSortSpec,
            columns newColumns: [TableColumnConfig],
            sortSpec newSortSpec: TrackSortSpec,
            groupByField newGroupByField: String?,
            destination newDestination: SidebarDestination,
            selectedTrackIDs: Set<UUID>,
            selectionRevision newSelectionRevision: Int? = nil,
            currentTrackID newCurrentTrackID: UUID?,
            playbackStatus newStatus: PlaybackStatus,
            virtualTags newVirtualTags: [VirtualTagDefinition],
            textSize newTextSize: SKTextSize,
            rowDensity newRowDensity: SKRowDensity = .standard,
            palette newPalette: SKTokens.Palette,
            pendingRevealTrackID externalPendingRevealTrackID: UUID?,
            onRevealCompleted: (() -> Void)?,
            pendingJumpToRowIndex externalPendingJumpRow: Int? = nil,
            onJumpCompleted: (() -> Void)? = nil,
            onVisibleTopRowChanged: ((Int) -> Void)? = nil,
            alphabetState newAlphabetState: TrackTableAlphabetState? = nil,
            customTracksRevision: Int? = nil,
            isSortedElsewhere: Bool = false
        ) {
            guard let tableView else { return }

            // The rows of a long grouped list are put together away from the main thread. The table stays as it is until
            // then, and nothing of this update is applied before. A table that shows nothing yet does not wait.
            if let field = newGroupByField, !field.isEmpty, !newVirtualizedMode, tableView.numberOfRows > 0,
               isUsingAppStateDisplayedTracks || isSortedElsewhere, newTracks.count > LongLists.isLong,
               readyRows(for: newTracks, groupedBy: field) == nil {
                group(newTracks, by: field) { [weak self] in
                    self?.applyUpdate(
                        tracks: newTracks,
                        displayedTracksRevision: newTracksRevision,
                        isUsingAppStateDisplayedTracks: isUsingAppStateDisplayedTracks,
                        isVirtualizedMode: newVirtualizedMode,
                        virtualizedRowCount: newVirtualizedRowCount,
                        virtualizedQueryRevision: newVirtualizedQueryRevision,
                        virtualizedMarksRevision: newVirtualizedMarksRevision,
                        virtualizedQuery: newVirtualizedQuery,
                        virtualizedSourceID: newVirtualizedSourceID,
                        virtualizedSortSpec: newVirtualizedSortSpec,
                        columns: newColumns,
                        sortSpec: newSortSpec,
                        groupByField: newGroupByField,
                        destination: newDestination,
                        selectedTrackIDs: selectedTrackIDs,
                        selectionRevision: newSelectionRevision,
                        currentTrackID: newCurrentTrackID,
                        playbackStatus: newStatus,
                        virtualTags: newVirtualTags,
                        textSize: newTextSize,
                        rowDensity: newRowDensity,
                        palette: newPalette,
                        pendingRevealTrackID: externalPendingRevealTrackID,
                        onRevealCompleted: onRevealCompleted,
                        pendingJumpToRowIndex: externalPendingJumpRow,
                        onJumpCompleted: onJumpCompleted,
                        onVisibleTopRowChanged: onVisibleTopRowChanged,
                        alphabetState: newAlphabetState,
                        customTracksRevision: customTracksRevision,
                        isSortedElsewhere: isSortedElsewhere
                    )
                }
                return
            }
            stopGrouping()

            let isInitialLoad = (lastTracksCount == -1)
            let editingNow = isInlineEditing || tableView.editedRow != -1
            let rowMetricChanged = (newTextSize != currentTextSize)
                || (newRowDensity != currentRowDensity)
                || (newPalette.resolvedCustomFonts != currentPalette.resolvedCustomFonts)
            let paletteChanged = newPalette.resolved != currentPalette.resolved || (newPalette.preset != currentPalette.preset) || (newPalette.accentColor != currentPalette.accentColor)
            currentTextSize = newTextSize
            currentRowDensity = newRowDensity
            currentPalette = newPalette
            if isInitialLoad || rowMetricChanged || paletteChanged {
                rebuildRenderCaches()
            }
            if let newAlphabetState {
                self.alphabetState = newAlphabetState
                newAlphabetState.onJumpToRow = { [weak self] row in
                    self?.jumpToRowImmediately(row)
                }
            }
            var didReloadTable = false
            if rowMetricChanged && !editingNow {
                tableView.rowHeight = cachedRowHeight
                if !isVirtualizedMode && lastGroupByField != nil {
                    tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<max(1, tableView.numberOfRows)))
                }
                tableView.reloadData()
                didReloadTable = true
                refreshVisibleRowViews(on: tableView)
            } else if paletteChanged && !editingNow {
                let wasSyncing = isSyncingSelection
                isSyncingSelection = true
                reloadContent(of: tableView, mayKeepRows: !isInitialLoad)
                isSyncingSelection = wasSyncing
                didReloadTable = true
                refreshVisibleRowViews(on: tableView)
            }
            if let onRevealCompleted {
                self.onRevealCompleted = onRevealCompleted
            }
            if let externalPendingRevealTrackID {
                self.pendingRevealTrackID = externalPendingRevealTrackID
            }
            if let onJumpCompleted {
                self.onJumpCompleted = onJumpCompleted
            }
            if let onVisibleTopRowChanged {
                self.onVisibleTopRowChanged = onVisibleTopRowChanged
            }
            if let externalPendingJumpRow {
                self.pendingJumpToRowIndex = externalPendingJumpRow
            }

            let vtagsChanged = (newVirtualTags != self.virtualTags)
            if vtagsChanged {
                self.virtualTags = newVirtualTags
                self.virtualTagByKey = Dictionary(newVirtualTags.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            }

            // 1. Update columns only if visibility / order / width changed (never mid-edit or mid-user-resize)
            if newColumns != lastColumns && !editingNow && pendingResizedColumns == nil {
                syncColumns(newColumns, on: tableView)
                lastColumns = newColumns
            }

            // 2. Update sort indicator
            let sortChanged = (newSortSpec != lastSortSpec)
            if sortChanged {
                lastSortSpec = newSortSpec
                if !editingNow {
                    applySortIndicator(newSortSpec, on: tableView)
                }
            }

            let normalizedGroupBy = (newGroupByField?.isEmpty == false) ? newGroupByField : nil
            let groupByChanged = (normalizedGroupBy != lastGroupByField)
            if groupByChanged {
                lastGroupByField = normalizedGroupBy
            }
            let nextUsesVariableHeights = !newVirtualizedMode && (lastGroupByField != nil)
            if delegateUsesVariableHeights != nextUsesVariableHeights && !editingNow {
                // Update flag BEFORE re-binding delegate so AppKit's synchronous responds(to:) query reads the new mode.
                delegateUsesVariableHeights = nextUsesVariableHeights
                tableView.rowHeight = cachedRowHeight
                tableView.delegate = nil
                tableView.delegate = self
            }
            let destinationChanged = (newDestination != currentDestination)
            if destinationChanged {
                currentDestination = newDestination
            }

            let oldCurrentTrackID = self.currentTrackID
            let statusChanged = (newStatus != self.playbackStatus)
            self.currentTrackID = newCurrentTrackID
            self.playbackStatus = newStatus
            if (oldCurrentTrackID != newCurrentTrackID || statusChanged) && !editingNow {
                refreshVisibleRowViews(on: tableView)
            }

            // 3a. Virtualized 500k-scale mode: never build O(N) rows or trackByID dictionaries in RAM.
            if newVirtualizedMode {
                let modeChanged = !self.isVirtualizedMode
                let oldSort = self.virtualizedSortSpec
                let oldQuery = self.virtualizedQuery
                let oldSource = self.virtualizedSourceID
                let queryChanged = (newVirtualizedQueryRevision != lastVirtualizedRevision)
                    || (newVirtualizedRowCount != virtualizedRowCount)
                    || (newVirtualizedQuery != oldQuery)
                    || (newVirtualizedSourceID != oldSource)
                    || (newVirtualizedSortSpec != oldSort)
                    || modeChanged
                    || destinationChanged
                    || sortChanged
                    || vtagsChanged

                if modeChanged {
                    self.isVirtualizedMode = true
                    self.tracks.removeAll(keepingCapacity: false)
                    self.rows = TableRows()
                    self.knownRowIndexes = nil
                    self.lastTracksRevision = -1
                    self.lastCustomTracksRevision = nil
                    self.lastTracksCount = 0
                }

                let marksChanged = !modeChanged && (newVirtualizedMarksRevision != lastVirtualizedMarksRevision)
                self.lastVirtualizedMarksRevision = newVirtualizedMarksRevision

                if queryChanged {
                    cancelVirtualizedPrefetches()
                    self.virtualizedRowCount = newVirtualizedRowCount
                    self.lastVirtualizedRevision = newVirtualizedQueryRevision
                    self.virtualizedQuery = newVirtualizedQuery
                    self.virtualizedSourceID = newVirtualizedSourceID
                    self.virtualizedSortSpec = newVirtualizedSortSpec
                    refreshSingleAlbumContextOfPages()
                    if editingNow {
                        pendingReloadAfterEdit = true
                    } else {
                        let preserveScroll = !isInitialLoad && !modeChanged && !destinationChanged && !sortChanged
                        let store = appState.virtualizedTrackStore
                        isSyncingSelection = true
                        TrackTableView.reloadPreservingScrollOffset(
                            tableView: tableView,
                            preserveScroll: preserveScroll,
                            previousTrackIDForRow: { row in
                                store.cachedRow(at: row, sort: oldSort, query: oldQuery, sourceID: oldSource)?.id
                            },
                            newRowIndexForTrackID: { tid in
                                let center = max(0, tableView.rows(in: tableView.visibleRect).location)
                                let low = max(0, center - 100)
                                let high = min(newVirtualizedRowCount, center + 200)
                                for r in low..<high {
                                    if store.cachedRow(at: r, sort: newVirtualizedSortSpec, query: newVirtualizedQuery, sourceID: newVirtualizedSourceID)?.id == tid {
                                        return r
                                    }
                                }
                                return nil
                            }
                        ) {
                            reloadContent(of: tableView, mayKeepRows: !isInitialLoad && !modeChanged && !groupByChanged)
                        }
                        isSyncingSelection = false
                        lastSyncedVirtualizedSelectionIDs = []
                        lastSyncedSelectionRevision = nil
                    }
                } else if marksChanged && editingNow {
                    pendingReloadAfterEdit = true
                } else if (oldCurrentTrackID != newCurrentTrackID || statusChanged || marksChanged) && !editingNow && tableView.numberOfColumns > 0 {
                    if marksChanged {
                        virtualizedVisibleMarksReloadCountForTesting += 1
                        // It still holds the old rating of the row looked at last.
                        invalidateVirtualizedRowCache()
                    }
                    let visibleRange = tableView.rows(in: tableView.visibleRect)
                    if visibleRange.length > 0 {
                        let start = max(0, visibleRange.location)
                        let end = min(virtualizedRowCount, visibleRange.location + visibleRange.length)
                        if start < end {
                            tableView.reloadData(
                                forRowIndexes: IndexSet(integersIn: start..<end),
                                columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                            )
                        }
                    }
                }

                // H4: Never return before syncing selection onto the virtualized rows.
                if !editingNow {
                    let shouldClearMismatched = modeChanged
                        || destinationChanged
                        || sortChanged
                        || (newVirtualizedQuery != oldQuery)
                        || (newVirtualizedSourceID != oldSource)
                    // Select All in a large library takes a moment to read. A refresh in that moment must not put the
                    // old selection back.
                    if shouldClearMismatched || !appState.hasPendingSelectionResolution {
                        syncVirtualizedSelection(
                            selectedTrackIDs,
                            selectionRevision: newSelectionRevision,
                            on: tableView,
                            forceRemap: queryChanged || modeChanged || didReloadTable,
                            clearMismatchedSynchronously: shouldClearMismatched
                        )
                    }
                    if pendingRevealTrackID != nil {
                        attemptRevealPendingTrack(on: tableView)
                    }
                    if pendingJumpToRowIndex != nil {
                        attemptJumpToPendingRow(on: tableView)
                    }
                }
                return
            }
            var exitedVirtualizedMode = false
            if self.isVirtualizedMode {
                exitedVirtualizedMode = true
                cancelVirtualizedPrefetches()
                self.isVirtualizedMode = false
                self.virtualizedRowCount = 0
                self.lastVirtualizedRevision = -1
                self.lastSyncedVirtualizedSelectionIDs = []
                self.lastSyncedSelectionRevision = nil
                if !editingNow && !tableView.selectedRowIndexes.isEmpty {
                    isSyncingSelection = true
                    tableView.deselectAll(nil)
                    isSyncingSelection = false
                }
            }

            // 3b. Standard in-memory mode: detect whether track data actually changed without pointer-aliasing bugs
            let tracksChanged: Bool
            if isUsingAppStateDisplayedTracks {
                let sameRevision = (newTracksRevision == lastTracksRevision && newTracks.count == lastTracksCount)
                tracksChanged = !sameRevision || vtagsChanged
            } else if let customTracksRevision {
                let sameCustomRevision = (customTracksRevision == lastCustomTracksRevision && newTracks.count == lastTracksCount)
                tracksChanged = !sameCustomRevision || sortChanged || vtagsChanged
            } else {
                tracksChanged = (newTracks.count != lastTracksCount) || (newTracks != self.tracks) || sortChanged || vtagsChanged
            }

            let isOldList: Bool = isUsingAppStateDisplayedTracks
                ? newTracksRevision == lastTracksRevision
                : (isSortedElsewhere && customTracksRevision == lastCustomTracksRevision)
            let isOnlyClick = sortChanged && isOldList && !isInitialLoad && newTracks.count == lastTracksCount
            let bringsNewOrder = tracksChanged && awaitsNewOrder && !isOnlyClick && now() < newOrderIsDue
            if isOnlyClick {
                awaitsNewOrder = true
                orderClickedAt = now()
                newOrderIsDue = .distantFuture
            } else if tracksChanged {
                awaitsNewOrder = false
            }

            let previousSingleAlbumContext = self.isSingleAlbumContext
            let nextSingleAlbumContext = tracksChanged
                ? TrackNumberColumnPolicy.isSingleAlbum(tracks: newTracks)
                : previousSingleAlbumContext
            let singleAlbumContextChanged = (nextSingleAlbumContext != previousSingleAlbumContext)
            if singleAlbumContextChanged {
                self.isSingleAlbumContext = nextSingleAlbumContext
            }

            if tracksChanged || groupByChanged || destinationChanged || sortChanged || singleAlbumContextChanged {
                let effectiveTracks: [Track]
                if tracksChanged || sortChanged {
                    effectiveTracks = isUsingAppStateDisplayedTracks || isSortedElsewhere
                        ? newTracks
                        : appState.sortTracks(newTracks, by: newSortSpec)
                    self.tracks = effectiveTracks
                    self.lastTracksRevision = newTracksRevision
                    self.lastCustomTracksRevision = isUsingAppStateDisplayedTracks ? nil : customTracksRevision
                    self.lastTracksCount = newTracks.count
                    self.isSingleAlbumContext = TrackNumberColumnPolicy.isSingleAlbum(tracks: effectiveTracks)
                } else {
                    effectiveTracks = self.tracks
                }

                let previousRows = self.rows
                let rebuiltRows = buildRows(from: effectiveTracks, groupByField: normalizedGroupBy)
                self.rows = rebuiltRows

                self.knownRowIndexes = nil

                // The old order was only announced once more: the new one is still to come.
                if bringsNewOrder, now().timeIntervalSince(orderClickedAt) < 10, previousRows.hasSameOrder(as: rebuiltRows) {
                    awaitsNewOrder = true
                    newOrderIsDue = orderClickedAt.addingTimeInterval(10)
                }

                if editingNow {
                    pendingReloadAfterEdit = true
                } else if !isInitialLoad, !destinationChanged, !sortChanged, !groupByChanged,
                          !singleAlbumContextChanged, !vtagsChanged,
                          previousRows.hasSameOrder(as: rebuiltRows) {
                    // A rating, love or play count change: redraw only the rows whose content differs.
                    var dirtyRows = IndexSet()
                    tableView.enumerateAvailableRowViews { _, row in
                        guard rebuiltRows.indices.contains(row) else { return }
                        switch (previousRows[row], rebuiltRows[row]) {
                        case (.track(let old, _), .track(let new, _)):
                            let playingMarkMoved = (oldCurrentTrackID != newCurrentTrackID || statusChanged)
                                && (new.id == oldCurrentTrackID || new.id == newCurrentTrackID)
                            if playingMarkMoved || old != new { dirtyRows.insert(row) }
                        case (.groupHeader(_, let oldTitle, let oldSubtitle, _), .groupHeader(_, let newTitle, let newSubtitle, _)):
                            if oldTitle != newTitle || oldSubtitle != newSubtitle { dirtyRows.insert(row) }
                        default:
                            dirtyRows.insert(row)
                        }
                    }
                    if !dirtyRows.isEmpty && tableView.numberOfColumns > 0 {
                        tableView.reloadData(
                            forRowIndexes: dirtyRows,
                            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                        )
                    }
                } else {
                    let preserveScroll = !isInitialLoad && !destinationChanged && !sortChanged && !groupByChanged && !bringsNewOrder
                    isSyncingSelection = true
                    TrackTableView.reloadPreservingScrollOffset(
                        tableView: tableView,
                        preserveScroll: preserveScroll,
                        previousTrackIDForRow: { row in
                            guard previousRows.indices.contains(row),
                                  case .track(let track, _) = previousRows[row] else {
                                return nil
                            }
                            return track.id
                        },
                        newRowIndexForTrackID: { tid in
                            self.trackRowIndexByID[tid]
                        }
                    ) {
                        reloadContent(of: tableView, mayKeepRows: !isInitialLoad && !exitedVirtualizedMode && !groupByChanged)
                        didReloadTable = true
                    }
                    isSyncingSelection = false
                }
            } else if (oldCurrentTrackID != newCurrentTrackID || statusChanged) && !editingNow {
                var dirtyRows = IndexSet()
                if let oldID = oldCurrentTrackID, let idx = trackRowIndexByID[oldID] { dirtyRows.insert(idx) }
                if let newID = newCurrentTrackID, let idx = trackRowIndexByID[newID] { dirtyRows.insert(idx) }
                if !dirtyRows.isEmpty && tableView.numberOfColumns > 0 {
                    tableView.reloadData(
                        forRowIndexes: dirtyRows,
                        columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                    )
                }
            }

            // 4. Sync selection only when not editing
            if !editingNow {
                let appStateID = ObjectIdentifier(appState)
                let selectionRevisionChanged: Bool
                if let newSelectionRevision {
                    selectionRevisionChanged = (lastSyncedSelectionRevision != newSelectionRevision)
                        || (lastSyncedSelectionAppStateID != appStateID)
                } else {
                    selectionRevisionChanged = true
                }
                if isInitialLoad || didReloadTable || exitedVirtualizedMode || selectionRevisionChanged {
                    syncSelection(selectedTrackIDs, on: tableView)
                    if let newSelectionRevision {
                        lastSyncedSelectionRevision = newSelectionRevision
                        lastSyncedSelectionAppStateID = appStateID
                    }
                }
                if isInitialLoad,
                   selectedTrackIDs.count == 1,
                   let onlyID = selectedTrackIDs.first,
                   onlyID == newCurrentTrackID,
                   let rowIdx = trackRowIndexByID[onlyID] {
                    tableView.scrollRowToVisible(rowIdx)
                }
                if pendingRevealTrackID != nil {
                    attemptRevealPendingTrack(on: tableView)
                }
                if pendingJumpToRowIndex != nil {
                    attemptJumpToPendingRow(on: tableView)
                }
            }
        }

        private func shownTrack(_ id: UUID) -> Track? {
            guard let row = trackRowIndexByID[id], rows.indices.contains(row), case .track(let track, _) = rows[row] else { return nil }
            return track
        }

        /// Long grouped lists whose rows are being put together, and the newest update that waits for them.
        private var groupingTask: Task<Void, Never>?
        private var groupedList: (tracks: [Track], field: String)?
        private var waitingUpdate: (() -> Void)?

        private func readyRows(for tracks: [Track], groupedBy field: String) -> TableRows? {
            if rows.isFor(tracks, groupedBy: field) { return rows }
            return appState.groupedRows.rows(for: tracks, groupedBy: field)
        }

        private func buildRows(from tracks: [Track], groupByField: String?) -> TableRows {
            guard let groupByField else { return TableRows(tracks: tracks) }
            return readyRows(for: tracks, groupedBy: groupByField) ?? TableRows(tracks: tracks, groupedBy: groupByField)
        }

        private func stopGrouping() {
            groupingTask?.cancel()
            groupingTask = nil
            groupedList = nil
            waitingUpdate = nil
        }

        private func group(_ tracks: [Track], by field: String, then update: @escaping () -> Void) {
            waitingUpdate = update
            if let groupedList, groupedList.field == field, LongLists.isSame(groupedList.tracks, tracks) { return }
            groupingTask?.cancel()
            groupedList = (tracks, field)
            groupingTask = Task { @MainActor [weak self] in
                let rows = await Task.detached(priority: .userInitiated) {
                    TableRows(tracks: tracks, groupedBy: field)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.appState.groupedRows.keep(rows)
                let update = self.waitingUpdate
                self.stopGrouping()
                update?()
            }
        }

        private func handleRevealNotification(trackID: UUID?) {
            guard let targetID = trackID ?? appState.currentTrack?.id else { return }
            pendingRevealTrackID = targetID
            if let tableView {
                attemptRevealPendingTrack(on: tableView)
            }
        }

        private func attemptJumpToPendingRow(on tableView: NSTableView) {
            guard let targetRow = pendingJumpToRowIndex else { return }
            pendingJumpToRowIndex = nil
            let total = numberOfRows(in: tableView)
            guard total > 0 else {
                onJumpCompleted?()
                return
            }
            let clamped = max(0, min(total - 1, targetRow))
            if let scrollView = tableView.enclosingScrollView {
                let insets = scrollView.contentView.contentInsets
                let rowRect = tableView.rect(ofRow: clamped)
                let desiredY = rowRect.origin.y - insets.top
                let minY = -insets.top
                let docHeight = tableView.bounds.height
                let visibleHeight = max(0, scrollView.contentView.bounds.height - insets.top - insets.bottom)
                let maxY = max(minY, minY + docHeight - visibleHeight)
                let clampedY = min(max(minY, desiredY), maxY)
                scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: clampedY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            } else {
                tableView.scrollRowToVisible(clamped)
            }
            if let completion = onJumpCompleted {
                Task { @MainActor in completion() }
            }
        }

        private func attemptRevealPendingTrack(on tableView: NSTableView) {
            guard let targetID = pendingRevealTrackID else {
                return
            }
            if isVirtualizedMode {
                let store = appState.virtualizedTrackStore
                let capturedSort = virtualizedSortSpec
                let capturedQuery = virtualizedQuery
                let capturedSource = virtualizedSourceID
                let capturedVTags = virtualTags
                let capturedRevision = lastVirtualizedRevision
                virtualizedRevealTask?.cancel()
                virtualizedRevealTask = Task { @MainActor [weak self, weak tableView] in
                    let matched: IndexSet
                    do {
                        matched = try await store.rowIndexes(
                            forTrackIDs: [targetID],
                            sort: capturedSort,
                            query: capturedQuery,
                            sourceID: capturedSource,
                            virtualTags: capturedVTags
                        )
                    } catch {
                        return
                    }
                    guard !Task.isCancelled,
                          let self,
                          let tableView,
                          self.isVirtualizedMode,
                          self.lastVirtualizedRevision == capturedRevision,
                          let rowIdx = matched.first,
                          rowIdx >= 0,
                          rowIdx < self.virtualizedRowCount else {
                        return
                    }
                    if self.pendingRevealTrackID == targetID {
                        self.pendingRevealTrackID = nil
                    }
                    self.isSyncingSelection = true
                    tableView.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
                    self.isSyncingSelection = false
                    self.lastSyncedVirtualizedSelectionIDs = [targetID]
                    if self.appState.selectedTrackIDs != [targetID] {
                        self.appState.selectedTrackIDs = [targetID]
                    }
                    self.lastSyncedSelectionRevision = self.appState.selectionRevision
                    self.lastSyncedSelectionAppStateID = ObjectIdentifier(self.appState)
                    tableView.scrollRowToVisible(rowIdx)
                    if let completion = self.onRevealCompleted {
                        completion()
                    }
                }
                return
            }
            guard let rowIdx = trackRowIndexByID[targetID] else {
                return
            }
            pendingRevealTrackID = nil
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            isSyncingSelection = false
            if appState.selectedTrackIDs != [targetID] {
                appState.selectedTrackIDs = [targetID]
            }
            lastSyncedSelectionRevision = appState.selectionRevision
            lastSyncedSelectionAppStateID = ObjectIdentifier(appState)
            tableView.scrollRowToVisible(rowIdx)
            if let completion = onRevealCompleted {
                Task { @MainActor in
                    completion()
                }
            }
        }

        private func syncColumns(_ configs: [TableColumnConfig], on tableView: NSTableView) {
            isUpdatingColumns = true
            defer {
                isUpdatingColumns = false
                refreshFirstVisibleColID(on: tableView)
            }

            let visibleConfigs = configs.filter(\.isVisible)
            let desiredIDs = visibleConfigs.map(\.id)
            let currentIDs = tableView.tableColumns.map(\.identifier.rawValue)

            if desiredIDs != currentIDs {
                let desiredSet = Set(desiredIDs)
                for col in tableView.tableColumns.reversed() {
                    if !desiredSet.contains(col.identifier.rawValue) {
                        tableView.removeTableColumn(col)
                    }
                }
                var existingSet = Set(tableView.tableColumns.map(\.identifier.rawValue))
                for cfg in visibleConfigs where !existingSet.contains(cfg.id) {
                    let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(cfg.id))
                    col.headerCell = SongTableHeaderCell(textCell: cfg.displayTitle)
                    col.title = cfg.displayTitle
                    col.width = CGFloat(max(34.0, min(650.0, cfg.width)))
                    col.minWidth = 34
                    col.maxWidth = CGFloat(max(480, cfg.width))
                    col.resizingMask = .userResizingMask
                    col.headerCell.alignment = cfg.id == "duration" ? .right : .left
                    if cfg.id == "trackNumber" {
                        col.headerToolTip = String(localized: "Track Number / Position")
                    }
                    tableView.addTableColumn(col)
                    existingSet.insert(cfg.id)
                }
                for (targetIdx, targetID) in desiredIDs.enumerated() {
                    if let currentIdx = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == targetID }),
                       currentIdx != targetIdx {
                        tableView.moveColumn(currentIdx, toColumn: targetIdx)
                    }
                }
            }

            for (idx, cfg) in visibleConfigs.enumerated() where idx < tableView.tableColumns.count {
                let col = tableView.tableColumns[idx]
                if col.title != cfg.displayTitle {
                    col.title = cfg.displayTitle
                }
                col.minWidth = 34
                // Saved widths stop at 480, so a wider drag would spring back on release.
                col.maxWidth = CGFloat(max(480, cfg.width))
                let clampedWidth = max(34.0, min(650.0, cfg.width))
                if abs(Double(col.width) - clampedWidth) > 0.75 {
                    col.width = CGFloat(clampedWidth)
                }
            }
            applySortIndicator(lastSortSpec, on: tableView)
        }

        private func applySortIndicator(_ spec: TrackSortSpec, on tableView: NSTableView) {
            let arrowName = spec.ascending ? "chevron.up" : "chevron.down"
            let indicator = NSImage(systemSymbolName: arrowName, accessibilityDescription: spec.ascending ? String(localized: "Ascending") : String(localized: "Descending"))?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
            for col in tableView.tableColumns {
                if col.identifier.rawValue == spec.field {
                    tableView.setIndicatorImage(indicator, in: col)
                } else {
                    tableView.setIndicatorImage(nil, in: col)
                }
            }
        }

        private func syncSelection(_ desiredIDs: Set<UUID>, on tableView: NSTableView) {
            selectionSyncCountForTesting += 1
            guard !desiredIDs.isEmpty else {
                guard !tableView.selectedRowIndexes.isEmpty else { return }
                isSyncingSelection = true
                tableView.deselectAll(nil)
                isSyncingSelection = false
                return
            }
            // A playlist can hold a song twice. The id alone can't say which copy was picked, so keep the user's rows.
            if hasRepeatedTracks, selectedTrackIDsInTable() == desiredIDs { return }
            // In order: an index set takes long to build from thousands of rows in any order.
            var desiredIndexes = IndexSet()
            for row in desiredIDs.compactMap({ trackRowIndexByID[$0] }).sorted() { desiredIndexes.insert(row) }
            if desiredIndexes != tableView.selectedRowIndexes {
                isSyncingSelection = true
                tableView.selectRowIndexes(desiredIndexes, byExtendingSelection: false)
                isSyncingSelection = false
            }
        }

        /// H4: Syncs `selectedTrackIDs` onto virtualized `NSTableView` rows without leaving stale indices
        /// from a prior normal-mode or pre-scan dataset selected.
        internal func syncVirtualizedSelection(
            _ desiredIDs: Set<UUID>,
            selectionRevision: Int? = nil,
            on tableView: NSTableView,
            forceRemap: Bool = false,
            clearMismatchedSynchronously: Bool = false
        ) {
            let appStateID = ObjectIdentifier(appState)
            if !forceRemap {
                if let selectionRevision,
                   lastSyncedSelectionRevision == selectionRevision,
                   lastSyncedSelectionAppStateID == appStateID {
                    return
                }
                if selectionRevision == nil && desiredIDs == lastSyncedVirtualizedSelectionIDs {
                    return
                }
            }
            selectionSyncCountForTesting += 1
            virtualizedSelectionSyncTask?.cancel()
            virtualizedSelectionSyncTask = nil
            lastSyncedVirtualizedSelectionIDs = desiredIDs
            if let selectionRevision {
                lastSyncedSelectionRevision = selectionRevision
                lastSyncedSelectionAppStateID = appStateID
            }

            guard !desiredIDs.isEmpty else {
                if !tableView.selectedRowIndexes.isEmpty {
                    isSyncingSelection = true
                    tableView.deselectAll(nil)
                    isSyncingSelection = false
                }
                return
            }

            let store = appState.virtualizedTrackStore
            let capturedSort = virtualizedSortSpec
            let capturedQuery = virtualizedQuery
            let capturedSource = virtualizedSourceID
            let capturedVTags = virtualTags
            let capturedRevision = lastVirtualizedRevision

            // Fast path: if table's current selection already maps 1:1 to desiredIDs in cache, keep it steady.
            let currentSelected = tableView.selectedRowIndexes
            if currentSelected.count == desiredIDs.count {
                var allMatch = true
                for row in currentSelected {
                    guard let summary = store.cachedRow(at: row, sort: capturedSort, query: capturedQuery, sourceID: capturedSource),
                          desiredIDs.contains(summary.id) else {
                        allMatch = false
                        break
                    }
                }
                if allMatch {
                    return
                }
            }

            // Only clear synchronously on true mode/query/sort switches so in-place revision refreshes never flash selection.
            if clearMismatchedSynchronously && !tableView.selectedRowIndexes.isEmpty {
                isSyncingSelection = true
                tableView.deselectAll(nil)
                isSyncingSelection = false
            }

            virtualizedSelectionSyncTask = Task { @MainActor [weak self, weak tableView] in
                let remapped: IndexSet
                do {
                    remapped = try await store.rowIndexes(
                        forTrackIDs: desiredIDs,
                        sort: capturedSort,
                        query: capturedQuery,
                        sourceID: capturedSource,
                        virtualTags: capturedVTags
                    )
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      let self,
                      let tableView,
                      self.isVirtualizedMode,
                      self.lastVirtualizedRevision == capturedRevision,
                      self.appState.selectedTrackIDs == desiredIDs,
                      !self.isInlineEditing else {
                    return
                }
                self.isSyncingSelection = true
                tableView.selectRowIndexes(remapped, byExtendingSelection: false)
                self.isSyncingSelection = false
            }
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            isVirtualizedMode ? virtualizedRowCount : rows.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            if isVirtualizedMode { return virtualizedPasteboardWriter(forRow: row, in: tableView) }
            guard rows.indices.contains(row), case .track(let track, _) = rows[row] else { return nil }
            return TrackPasteboardWriter(track: track)
        }

        private func virtualizedPasteboardWriter(forRow row: Int, in tableView: NSTableView) -> TrackPasteboardWriter? {
            let selected = tableView.selectedRowIndexes
            let trackID: UUID?
            if selected.count > 1, selected.contains(row) {
                trackID = virtualizedDragIDs(for: selected)?[row]
            } else {
                trackID = songShown(at: row)?.id
            }
            guard let trackID else { return nil }
            if let track = appState.tracksByID[trackID] ?? appState.resolvedTrackCache[trackID] {
                return TrackPasteboardWriter(track: track)
            }
            let summary = songShown(at: row)
            return TrackPasteboardWriter(trackID: trackID, row: summary?.id == trackID ? summary : nil)
        }

        /// Track ids for every selected row, or nil if any row can't be identified yet, so a drag never
        /// leaves songs behind without saying so. Past 10,000 rows, building the drag itself would stall the app.
        private func virtualizedDragIDs(for selected: IndexSet) -> [Int: UUID]? {
            let resolved = appState.resolvedSelectedTracks
            if let cached = virtualizedDragSelection,
               cached.rows == selected,
               cached.revision == lastVirtualizedRevision,
               cached.resolvedCount == resolved.count {
                return cached.ids
            }
            var ids: [Int: UUID]?
            if selected.count <= 10_000 {
                // The resolved selection is in screen order, so it lines up with the selected rows.
                let isAligned = resolved.count == selected.count
                var found: [Int: UUID] = [:]
                found.reserveCapacity(selected.count)
                for (offset, row) in selected.enumerated() {
                    guard let id = songShown(at: row)?.id ?? (isAligned ? resolved[offset].id : nil) else { break }
                    found[row] = id
                }
                // Two rows with the same id means the resolved list no longer matches the table.
                if found.count == selected.count, Set(found.values).count == found.count { ids = found }
            }
            virtualizedDragSelection = (selected, lastVirtualizedRevision, resolved.count, ids)
            return ids
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: any NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            let pb = info.draggingPasteboard
            let isInternalDrag = (info.draggingSource as? NSTableView) === tableView

            // 1. Reorder tracks inside a manual playlist only when in playlist order (#), ungrouped, and unfiltered
            if isInternalDrag,
               case .manualPlaylist = currentDestination,
               lastGroupByField == nil,
               lastSortSpec.field == "trackNumber",
               !appState.hasActiveTrackFilters,
               pb.types?.contains(.sonoKeepTrackID) == true {
                tableView.setDropRow(row, dropOperation: .above)
                return .move
            }

            // 2. Songs from the table of another window, also those without a file at hand
            if !isInternalDrag, case .manualPlaylist = currentDestination, pb.types?.contains(.sonoKeepTrackID) == true {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }

            // 3. Drop audio files / folders / CUE / playlists from Finder onto the track table
            if !isInternalDrag,
               let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               urls.contains(where: Self.isImportableFileOrFolder) {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }

            return []
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: any NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let pb = info.draggingPasteboard
            let isInternalDrag = (info.draggingSource as? NSTableView) === tableView

            if isInternalDrag,
               case .manualPlaylist(let playlistID) = currentDestination,
               lastGroupByField == nil,
               lastSortSpec.field == "trackNumber",
               !appState.hasActiveTrackFilters {
                let shown = tracks.map(\.id)
                let order = appState.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs ?? shown
                guard let moved = Self.reordered(order, shown: shown, moving: draggedRows, to: row) else { return false }
                Task {
                    await appState.reorderManualPlaylistTracks(playlistID: playlistID, orderedTrackIDs: moved)
                }
                return true
            }

            if !isInternalDrag, case .manualPlaylist(let playlistID) = currentDestination {
                let songs = Self.draggedSongs(on: pb)
                if !songs.isEmpty {
                    Task { await appState.addTracks(songs, toManualPlaylist: playlistID) }
                    return true
                }
            }

            if !isInternalDrag,
               let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
                let valid = urls.filter(Self.isImportableFileOrFolder)
                guard !valid.isEmpty else { return false }
                let isOptionScratchDrop = NSEvent.modifierFlags.contains(.option)
                if isOptionScratchDrop {
                    Task {
                        await appState.playScratchURLsWithoutImporting(valid)
                    }
                    return true
                }
                let targetPlaylistID: UUID?
                if case .manualPlaylist(let pid) = currentDestination {
                    targetPlaylistID = pid
                } else {
                    targetPlaylistID = nil
                }
                Task {
                    await appState.importDroppedURLs(valid, targetPlaylistID: targetPlaylistID)
                }
                return true
            }

            return false
        }

        /// The library songs in a drag that began in a song table. Their files alone would not do: a track of a CUE sheet
        /// has the file of its whole album, and a song on a drive that is away has none.
        nonisolated static func draggedSongs(on pb: NSPasteboard) -> [UUID] {
            (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .sonoKeepTrackID).flatMap(UUID.init(uuidString:)) }
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            draggedRows = rowIndexes
        }

        /// The playlist after the rows are dropped in front of `row`. Only these rows move: another copy of the same song
        /// stays where it is, and so do songs of the playlist that the table does not show.
        /// Nil when the table shows another list than the playlist.
        nonisolated static func reordered(_ order: [UUID], shown: [UUID], moving rows: IndexSet, to row: Int) -> [UUID]? {
            var places: [Int] = [], next = 0
            places.reserveCapacity(shown.count)
            for id in shown {
                while next < order.count, order[next] != id { next += 1 }
                guard next < order.count else { return nil }
                places.append(next)
                next += 1
            }
            let moving = rows.filter(places.indices.contains).map { places[$0] }
            guard !moving.isEmpty else { return nil }
            let target = places.indices.contains(row) ? places[row] : (places.last ?? -1) + 1
            let leaving = Set(moving)
            func staying(_ range: Range<Int>) -> [UUID] { range.filter { !leaving.contains($0) }.map { order[$0] } }
            return staying(0..<target) + moving.map { order[$0] } + staying(target..<order.count)
        }

        private static func isImportableFileOrFolder(_ url: URL) -> Bool {
            TrackTableView.isImportableFileOrFolder(url)
        }

        // MARK: - NSTableViewDelegate (Virtualized Cells & Group Rows)

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            if isVirtualizedMode { return false }
            guard rows.indices.contains(row) else { return false }
            if rows.isHeader(row) {
                return true
            }
            return false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let base = cachedRowHeight
            if isVirtualizedMode { return base }
            guard rows.indices.contains(row) else { return base }
            if rows.isHeader(row) {
                return base + 4
            }
            return base
        }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
            if isVirtualizedMode {
                return proposedSelectionIndexes
            }
            if proposedSelectionIndexes.count == 1,
               let row = proposedSelectionIndexes.first,
               rows.indices.contains(row),
               case .groupHeader(_, _, _, let trackIDs) = rows[row] {
                var groupIndexes = IndexSet()
                for id in trackIDs {
                    if let idx = trackRowIndexByID[id] {
                        groupIndexes.insert(idx)
                    }
                }
                return groupIndexes
            }
            var filtered = IndexSet()
            for idx in proposedSelectionIndexes where rows.indices.contains(idx) && !rows.isHeader(idx) {
                filtered.insert(idx)
            }
            return filtered
        }

        private func isPlayingTrack(at row: Int) -> Bool {
            guard let currentTrackID, playbackStatus != .stopped else { return false }
            if isVirtualizedMode {
                return cachedVirtualizedSummary(at: row)?.id == currentTrackID
            }
            guard rows.indices.contains(row), case .track(let track, _) = rows[row] else {
                return false
            }
            return track.id == currentTrackID
        }

        private func reloadContent(of tableView: SonoKeepNSTableView, mayKeepRows: Bool) {
            guard mayKeepRows, !delegateUsesVariableHeights, lastGroupByField == nil || isVirtualizedMode else {
                return tableView.reloadData()
            }
            if tableView.reloadContent() { refreshVisibleRowViews(on: tableView) }
        }

        private func refreshVisibleRowViews(on tableView: NSTableView) {
            tableView.enumerateAvailableRowViews { rowView, row in
                if let skRow = rowView as? SonoKeepTableRowView {
                    skRow.palette = currentPalette
                    skRow.isPlayingTrackRow = isPlayingTrack(at: row)
                    skRow.needsDisplay = true
                }
            }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowID = NSUserInterfaceItemIdentifier("SonoKeepTableRow")
            let rowView = (tableView.makeView(withIdentifier: rowID, owner: self) as? SonoKeepTableRowView) ?? {
                let rv = SonoKeepTableRowView()
                rv.identifier = rowID
                return rv
            }()
            rowView.striped = row % 2 == 1
            rowView.palette = currentPalette
            rowView.isPlayingTrackRow = isPlayingTrack(at: row)
            return rowView
        }

        /// Selects the first song whose name starts with the typed text. A large library has only the rows around the
        /// visible ones in memory, so the database looks for it.
        func selectSong(startingWith text: String) {
            guard let tableView else { return }
            guard isVirtualizedMode else {
                let row = rows.indices.first { row in
                    let name = self.tableView(tableView, typeSelectStringFor: nil, row: row)
                    return name?.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                }
                if let row { show(row: row, in: tableView) }
                return
            }
            let store = appState.virtualizedTrackStore, revision = lastVirtualizedRevision
            let sort = virtualizedSortSpec, query = virtualizedQuery, source = virtualizedSourceID, tags = virtualTags
            typedNameTask?.cancel()
            typedNameTask = Task { @MainActor [weak self, weak tableView] in
                let found = try? await store.rowIndex(startingWith: text, sort: sort, query: query, sourceID: source, virtualTags: tags)
                guard let row = found, !Task.isCancelled, let self, let tableView, self.isVirtualizedMode,
                      self.lastVirtualizedRevision == revision else { return }
                self.show(row: row, in: tableView)
            }
        }

        private func show(row: Int, in tableView: NSTableView) {
            guard row < tableView.numberOfRows else { return }
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            let targetField: String
            if ["title", "artist", "album", "albumArtist", "composer", "work", "genre"].contains(lastSortSpec.field) {
                targetField = lastSortSpec.field
            } else {
                targetField = "title"
            }
            if isVirtualizedMode {
                guard let summary = cachedVirtualizedSummary(at: row) else { return nil }
                switch targetField {
                case "artist": return summary.artist
                case "album": return summary.album
                case "albumArtist": return summary.albumArtist
                case "composer": return summary.composer
                case "work": return summary.work
                case "genre": return summary.genre
                default: return summary.displayTitle
                }
            }
            guard rows.indices.contains(row), case .track(let track, _) = rows[row] else {
                return nil
            }
            switch targetField {
            case "artist": return track.artistDisplay
            case "album": return track.album
            case "albumArtist": return track.albumArtistDisplay
            case "composer": return track.composerDisplay
            case "work": return track.work ?? ""
            case "genre": return track.genreDisplay
            default: return track.displayTitle
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            if isVirtualizedMode {
                return virtualizedView(tableView: tableView, tableColumn: tableColumn, row: row)
            }
            guard rows.indices.contains(row) else { return nil }

            switch rows[row] {
            case .groupHeader(_, let title, let subtitle, _):
                // AppKit invokes viewFor(tableColumn: nil, row:) for isGroupRow == true
                let cellID = NSUserInterfaceItemIdentifier("GroupHeaderCell")
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? GroupHeaderCellView) ?? {
                    let v = GroupHeaderCellView()
                    v.identifier = cellID
                    return v
                }()
                cell.configure(title: title, subtitle: subtitle, palette: currentPalette)
                return cell

            case .track(let track, let displayIndex):
                guard let tableColumn else { return nil }
                let colID = tableColumn.identifier.rawValue

                if colID == "rating" {
                    let cellID = NSUserInterfaceItemIdentifier("StarRatingCell")
                    let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? StarRatingCellView) ?? {
                        let v = StarRatingCellView()
                        v.identifier = cellID
                        return v
                    }()
                    cell.configure(
                        rating: track.rating,
                        isSkippedInAutomation: track.isSkippedInAutomation,
                        isOffline: track.isOffline,
                        hoverAccent: accentNSColor,
                        palette: currentPalette
                    )
                    let trackID = track.id
                    cell.onRatingSelected = { [weak self] newRating in
                        guard let self else { return }
                        Task { await self.appState.setTrackRating(trackID: trackID, rating: newRating) }
                    }
                    return cell
                }

                if colID == "integrity" {
                    let cellID = NSUserInterfaceItemIdentifier("IntegrityCell")
                    let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? IntegrityCellView) ?? {
                        let v = IntegrityCellView()
                        v.identifier = cellID
                        return v
                    }()
                    cell.configure(
                        verdict: SpectralVerdict.resolved(from: track.spectralVerdict),
                        sampleRateHz: Double(track.sampleRate),
                        cutoffHz: track.effectiveCutoffHz,
                        palette: currentPalette,
                        textSize: currentTextSize
                    )
                    return cell
                }

                let cellID = NSUserInterfaceItemIdentifier("TrackTextCell")
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? TrackTextCellView) ?? {
                    let v = TrackTextCellView()
                    v.identifier = cellID
                    return v
                }()

                let isPlayingRow = track.id == currentTrackID && playbackStatus != .stopped
                let valueText = formattedValue(for: colID, track: track, displayIndex: displayIndex)

                cell.insetFirstColumn(firstVisibleColID == colID)
                if cell.labelField.stringValue != valueText {
                    cell.labelField.stringValue = valueText
                }
                let targetAlignment: NSTextAlignment = (colID == "duration") ? .right : .left
                if cell.labelField.alignment != targetAlignment {
                    cell.labelField.alignment = targetAlignment
                }
                if cell.labelField.isEditable {
                    cell.labelField.isEditable = false
                    cell.labelField.isSelectable = false
                    cell.labelField.isBezeled = false
                    cell.labelField.drawsBackground = false
                }

                let baseFont: NSFont
                if Self.monospacedColumns.contains(colID) {
                    baseFont = isPlayingRow ? monoSemiboldFont : monoRegularFont
                } else if colID == "title" {
                    baseFont = isPlayingRow ? bodySemiboldFont : bodyRegularFont
                } else {
                    baseFont = bodyRegularFont
                }
                if cell.labelField.font !== baseFont {
                    cell.labelField.font = baseFont
                }

                let isSecondaryCol = Self.secondaryColumnIDs.contains(colID)
                let normalColor: NSColor
                if track.isOffline {
                    normalColor = secondaryInkNSColor
                } else if isPlayingRow && (colID == "title" || colID == "trackNumber") {
                    normalColor = accentNSColor
                } else if isSecondaryCol {
                    normalColor = secondaryInkNSColor
                } else {
                    normalColor = inkNSColor
                }
                cell.configureStyle(
                    normalTextColor: normalColor,
                    isSecondary: isSecondaryCol,
                    isOffline: track.isOffline
                )

                // Minimal contextual symbols; title column reserves a fixed leading slot so all titles align cleanly.
                let isTitleCol = (colID == "title")
                if isTitleCol && isPlayingRow && !track.isOffline {
                    let icon = playbackStatus == .playing ? playingIconImage : pausedIconImage
                    cell.setIcon(icon, tint: accentNSColor, reserveSlot: true)
                    if cell.toolTip != nil { cell.toolTip = nil }
                } else if isTitleCol && track.isOffline {
                    cell.setIcon(offlineIconImage, tint: secondaryInkNSColor, reserveSlot: true)
                    let tip = String(localized: "Offline drive · file preserved in library (\(track.filePath))")
                    if cell.toolTip != tip { cell.toolTip = tip }
                } else if isTitleCol && track.isLoved {
                    cell.setIcon(lovedIconImage, tint: accentNSColor, reserveSlot: true)
                    if cell.toolTip != nil { cell.toolTip = nil }
                } else {
                    cell.setIcon(nil, tint: nil, reserveSlot: isTitleCol)
                    let tip: String? = isTitleCol ? track.filePath : nil
                    if cell.toolTip != tip { cell.toolTip = tip }
                }

                return cell
            }
        }

        private func virtualizedView(tableView: NSTableView, tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row >= 0, row < virtualizedRowCount else { return nil }
            let colID = tableColumn.identifier.rawValue
            let store = appState.virtualizedTrackStore
            guard let summary = cachedVirtualizedSummary(at: row) else {
                shownRows[row] = nil
                scheduleVirtualizedPageFetch(forRow: row)
                let cellID = NSUserInterfaceItemIdentifier("TrackTextCell")
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? TrackTextCellView) ?? {
                    let v = TrackTextCellView()
                    v.identifier = cellID
                    return v
                }()
                if !cell.labelField.stringValue.isEmpty {
                    cell.labelField.stringValue = ""
                }
                cell.setIcon(nil, tint: nil, reserveSlot: colID == "title")
                return cell
            }

            if tableColumn === tableView.tableColumns.first || !shownRows.keys.contains(row) { rememberShown(summary, at: row) }

            // Opportunistically prefetch next page when nearing the end of the current page
            if (row % store.pageSize) >= (store.pageSize - 40) {
                let nextPageRow = row + store.pageSize
                if nextPageRow < virtualizedRowCount,
                   store.cachedRow(at: nextPageRow, sort: virtualizedSortSpec, query: virtualizedQuery, sourceID: virtualizedSourceID) == nil {
                    scheduleVirtualizedPageFetch(forRow: nextPageRow)
                }
            }

            if colID == "rating" {
                let cellID = NSUserInterfaceItemIdentifier("StarRatingCell")
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? StarRatingCellView) ?? {
                    let v = StarRatingCellView()
                    v.identifier = cellID
                    return v
                }()
                cell.configure(
                    rating: summary.rating,
                    isSkippedInAutomation: summary.isSkippedInAutomation,
                    isOffline: summary.isOffline,
                    hoverAccent: accentNSColor,
                    palette: currentPalette
                )
                let trackID = summary.id
                cell.onRatingSelected = { [weak self] newRating in
                    guard let self else { return }
                    Task { await self.appState.setTrackRating(trackID: trackID, rating: newRating) }
                }
                return cell
            }

            if colID == "integrity" {
                let cellID = NSUserInterfaceItemIdentifier("IntegrityCell")
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? IntegrityCellView) ?? {
                    let v = IntegrityCellView()
                    v.identifier = cellID
                    return v
                }()
                cell.configure(
                    verdict: SpectralVerdict.resolved(from: summary.spectralVerdict),
                    sampleRateHz: Double(summary.sampleRate),
                    cutoffHz: summary.effectiveCutoffHz,
                    palette: currentPalette,
                    textSize: currentTextSize
                )
                return cell
            }

            let cellID = NSUserInterfaceItemIdentifier("TrackTextCell")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? TrackTextCellView) ?? {
                let v = TrackTextCellView()
                v.identifier = cellID
                return v
            }()

            let isPlayingRow = summary.id == currentTrackID && playbackStatus != .stopped
            let valueText = colID.hasPrefix("virtual:")
                ? ownTagText(for: colID, row: row)
                : formattedVirtualizedValue(for: colID, summary: summary, displayIndex: row + 1)
            cell.insetFirstColumn(firstVisibleColID == colID)
            if cell.labelField.stringValue != valueText {
                cell.labelField.stringValue = valueText
            }
            let targetAlignment: NSTextAlignment = (colID == "duration") ? .right : .left
            if cell.labelField.alignment != targetAlignment {
                cell.labelField.alignment = targetAlignment
            }
            if cell.labelField.isEditable {
                cell.labelField.isEditable = false
                cell.labelField.isSelectable = false
                cell.labelField.isBezeled = false
                cell.labelField.drawsBackground = false
            }

            let baseFont: NSFont
            if Self.monospacedColumns.contains(colID) {
                baseFont = isPlayingRow ? monoSemiboldFont : monoRegularFont
            } else if colID == "title" {
                baseFont = isPlayingRow ? bodySemiboldFont : bodyRegularFont
            } else {
                baseFont = bodyRegularFont
            }
            if cell.labelField.font !== baseFont {
                cell.labelField.font = baseFont
            }

            let isSecondaryCol = Self.secondaryColumnIDs.contains(colID)
            let normalColor: NSColor
            if summary.isOffline {
                normalColor = secondaryInkNSColor
            } else if isPlayingRow && (colID == "title" || colID == "trackNumber") {
                normalColor = accentNSColor
            } else if isSecondaryCol {
                normalColor = secondaryInkNSColor
            } else {
                normalColor = inkNSColor
            }
            cell.configureStyle(normalTextColor: normalColor, isSecondary: isSecondaryCol, isOffline: summary.isOffline)

            let isTitleCol = (colID == "title")
            if cell.toolTip != nil { cell.toolTip = nil }
            if isTitleCol && isPlayingRow && !summary.isOffline {
                let icon = playbackStatus == .playing ? playingIconImage : pausedIconImage
                cell.setIcon(icon, tint: accentNSColor, reserveSlot: true)
            } else if isTitleCol && summary.isOffline {
                cell.setIcon(offlineIconImage, tint: secondaryInkNSColor, reserveSlot: true)
            } else if isTitleCol && summary.loved {
                cell.setIcon(lovedIconImage, tint: accentNSColor, reserveSlot: true)
            } else {
                cell.setIcon(nil, tint: nil, reserveSlot: isTitleCol)
            }
            return cell
        }

        private func formattedVirtualizedValue(for colID: String, summary: TrackRowSummary, displayIndex: Int) -> String {
            switch colID {
            case "trackNumber":
                return TrackNumberColumnPolicy.formattedTrackNumber(
                    summary.trackNumber, disc: summary.discNumber, of: summary.discTotal,
                    displayIndex: displayIndex,
                    // A large library in the order of its albums has always shown the track numbers here.
                    useAlbumTrackNumbers: shouldUseAlbumTrackNumbers || lastSortSpec.field == "album"
                )
            case "title":
                if let badge = ResumePlaybackHelper.formattedRemainingBadge(
                    durationSeconds: summary.duration,
                    // The page was read before the song was heard, so a newer place comes from the player.
                    resumePositionSeconds: appState.musicRoot.placeInRecording(of: summary),
                    thresholdMinutes: appState.preferences.resumeThresholdMinutes
                ) {
                    return "\(summary.displayTitle)  \(badge)"
                }
                return summary.displayTitle
            case "artist": return summary.artist
            case "album": return summary.album
            case "albumArtist": return summary.albumArtist
            case "genre": return summary.genre.replacingOccurrences(of: "; ", with: " · ")
            case "year": return summary.year.map(String.init) ?? ""
            case "duration": return SonoKeepFormatters.duration(summary.duration)
            case "format": return summary.formatBadge
            case "playCount": return summary.playCount > 0 ? "\(summary.playCount)" : ""
            case "composer": return summary.composer
            case "work": return summary.work
            case "movement": return movementText(summary.movement, number: summary.movementNumber)
            case "conductor": return summary.conductor
            case "bitrate": return summary.bitrateKbps > 0 ? "\(summary.bitrateKbps) kbps" : ""
            case "sampleRate": return SonoKeepFormatters.sampleRate(summary.sampleRate, isDSD: summary.format.isDSD)
            case "replayGain": return SonoKeepFormatters.replayGain(summary.replayGainTrackDb ?? summary.replayGainAlbumDb)
            case "dynamicRange": return summary.dynamicRange.map { "DR\($0)" } ?? ""
            case "dateAdded": return summary.dateAdded.map { SonoKeepFormatters.dateShort($0) } ?? ""
            default: return ""
            }
        }

        private func refreshVisibleRatingCells(in tableView: NSTableView) {
            let ratingCol = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("rating"))
            guard ratingCol >= 0 else { return }
            // Includes the rows AppKit keeps ready just outside the visible area.
            tableView.enumerateAvailableRowViews { rowView, _ in
                guard ratingCol < rowView.numberOfColumns else { return }
                (rowView.view(atColumn: ratingCol) as? StarRatingCellView)?.refreshSelectionAppearance()
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            if let tableView {
                refreshVisibleRatingCells(in: tableView)
            }
            guard !isSyncingSelection, let tableView else { return }
            if isVirtualizedMode {
                let selectedIndexes = tableView.selectedRowIndexes
                if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible == true {
                    if selectedIndexes.isEmpty {
                        QuickLookPreviewController.shared.updateSelection(tracks: [])
                    } else {
                        withTableSelection { _, tracks in
                            QuickLookPreviewController.shared.updateSelection(tracks: tracks.filter { !$0.isOffline })
                        }
                    }
                }
                guard !selectedIndexes.isEmpty else {
                    appState.cancelPendingSelectionResolution()
                    lastSyncedVirtualizedSelectionIDs = []
                    if !appState.selectedTrackIDs.isEmpty {
                        appState.selectedTrackIDs = []
                    }
                    lastSyncedSelectionRevision = appState.selectionRevision
                    lastSyncedSelectionAppStateID = ObjectIdentifier(appState)
                    return
                }
                let store = appState.virtualizedTrackStore
                let capturedSort = virtualizedSortSpec
                let capturedQuery = virtualizedQuery
                let capturedSource = virtualizedSourceID
                let capturedVTags = virtualTags
                let capturedRevision = lastVirtualizedRevision

                let maxInlineCacheScan = store.pageSize * 8
                var ids = Set<UUID>()
                var hasUncachedRows = selectedIndexes.count > maxInlineCacheScan
                if !hasUncachedRows {
                    ids.reserveCapacity(selectedIndexes.count)
                    for row in selectedIndexes {
                        if let song = songShown(at: row) {
                            ids.insert(song.id)
                        } else {
                            hasUncachedRows = true
                            break
                        }
                    }
                }
                if !hasUncachedRows {
                    appState.cancelPendingSelectionResolution()
                    lastSyncedVirtualizedSelectionIDs = ids
                    if ids != appState.selectedTrackIDs {
                        appState.selectedTrackIDs = ids
                    }
                    lastSyncedSelectionRevision = appState.selectionRevision
                    lastSyncedSelectionAppStateID = ObjectIdentifier(appState)
                } else {
                    // Shift-click across uncached pages: resolve all selected row indexes asynchronously
                    // via an awaitable task on AppState so menu-bar Rate/Love waits for the full selection
                    // and never clears selection if store.trackIDs throws.
                    appState.beginPendingSelectionResolution { [weak self] in
                        let resolved: [UUID]
                        do {
                            resolved = try await store.trackIDs(
                                atRowIndexes: selectedIndexes,
                                sort: capturedSort,
                                query: capturedQuery,
                                sourceID: capturedSource,
                                virtualTags: capturedVTags
                            )
                        } catch {
                            return
                        }
                        guard !Task.isCancelled,
                              let self,
                              self.isVirtualizedMode,
                              self.virtualizedSortSpec == capturedSort,
                              self.virtualizedQuery == capturedQuery,
                              self.virtualizedSourceID == capturedSource,
                              let tv = self.tableView,
                              tv.selectedRowIndexes == selectedIndexes else {
                            return
                        }
                        let fullIDs = Set(resolved)
                        self.lastSyncedVirtualizedSelectionIDs = fullIDs
                        if fullIDs != self.appState.selectedTrackIDs {
                            self.appState.selectedTrackIDs = fullIDs
                        }
                        self.lastSyncedSelectionRevision = self.appState.selectionRevision
                        self.lastSyncedSelectionAppStateID = ObjectIdentifier(self.appState)
                        // The list was read again meanwhile (a scan, a saved play count): highlight these songs where they are now.
                        if self.lastVirtualizedRevision != capturedRevision {
                            self.syncVirtualizedSelection(fullIDs, selectionRevision: self.appState.selectionRevision, on: tv, forceRemap: true)
                        }
                    }
                }
                return
            }
            let ids = selectedTrackIDsInTable()
            if ids != appState.selectedTrackIDs {
                appState.selectedTrackIDs = ids
            }
            lastSyncedSelectionRevision = appState.selectionRevision
            lastSyncedSelectionAppStateID = ObjectIdentifier(appState)
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible == true {
                QuickLookPreviewController.shared.updateSelection(tracks: selectedTracksInTable())
            }
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            let field = tableColumn.identifier.rawValue
            if case .manualPlaylist = currentDestination, field == "trackNumber" {
                appState.sortSpec = TrackSortSpec(field: "trackNumber", ascending: true)
            } else if appState.sortSpec.field == field {
                appState.sortSpec = TrackSortSpec(field: field, ascending: !appState.sortSpec.ascending)
            } else {
                appState.sortSpec = TrackSortSpec(field: field, ascending: true)
            }
            appState.persistActiveLayoutEdits()
        }

        func tableViewColumnDidMove(_ notification: Notification) {
            guard !isUpdatingColumns, let tableView, appState.studioDraft == nil else { return }
            refreshFirstVisibleColID(on: tableView)
            let visibleIDs = tableView.tableColumns.map(\.identifier.rawValue)
            var byID = Dictionary(appState.activeLayout.columns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for cfg in lastColumns where byID[cfg.id] == nil {
                byID[cfg.id] = cfg
            }
            var reordered: [TableColumnConfig] = []
            reordered.reserveCapacity(byID.count)
            for id in visibleIDs {
                if let cfg = byID.removeValue(forKey: id) {
                    reordered.append(cfg)
                }
            }
            for oldCfg in appState.activeLayout.columns where byID[oldCfg.id] != nil {
                reordered.append(byID.removeValue(forKey: oldCfg.id)!)
            }
            for remaining in byID.values {
                reordered.append(remaining)
            }
            // Keep lastColumns synced with tableView's actual displayed widths so next updateNSView doesn't mismatch
            var syncedLast = reordered
            let widthByID = Dictionary(tableView.tableColumns.map { ($0.identifier.rawValue, Double($0.width)) }, uniquingKeysWith: { first, _ in first })
            for i in syncedLast.indices {
                if let w = widthByID[syncedLast[i].id] {
                    syncedLast[i].width = w
                }
            }
            lastColumns = syncedLast
            appState.updateActiveLayoutColumns(reordered, actionName: String(localized: "Reorder Columns"))
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard !isUpdatingColumns, appState.studioDraft == nil,
                  let col = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
            let colID = col.identifier.rawValue
            var updated = pendingResizedColumns ?? appState.activeLayout.columns
            if let idx = updated.firstIndex(where: { $0.id == colID }) {
                let newWidth = max(34, min(650, Double(col.width).rounded()))
                // Compare with the width on screen: auto-fit can show a column narrower than its saved width.
                let shownWidth = lastColumns.first(where: { $0.id == colID })?.width ?? updated[idx].width
                if abs(shownWidth - newWidth) >= 1.0 {
                    updated[idx].width = newWidth
                    pendingResizedColumns = updated
                    if let lastIdx = lastColumns.firstIndex(where: { $0.id == colID }) {
                        lastColumns[lastIdx].width = newWidth
                    }
                    scheduleColumnResizePersist()
                }
            }
        }

        private func scheduleColumnResizePersist() {
            columnResizePersistTask?.cancel()
            columnResizePersistTask = Task { @MainActor [weak self] in
                repeat {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { return }
                    // Holding still mid-drag is not the end of the drag.
                } while NSEvent.pressedMouseButtons & 1 != 0
                self?.commitPendingColumnResize()
            }
        }

        internal func commitPendingColumnResize() {
            columnResizePersistTask?.cancel()
            columnResizePersistTask = nil
            guard var resized = pendingResizedColumns else { return }
            pendingResizedColumns = nil
            if let tableView {
                // Save every visible column as shown, so columns that auto-fit had narrowed don't jump back.
                let shownWidths = Dictionary(
                    tableView.tableColumns.map { ($0.identifier.rawValue, Double($0.width).rounded()) }, uniquingKeysWith: { first, _ in first })
                for i in resized.indices {
                    if let shown = shownWidths[resized[i].id] { resized[i].width = shown }
                }
            }
            var syncedLast = lastColumns.isEmpty ? resized : lastColumns
            let resizedByID = Dictionary(resized.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for i in syncedLast.indices {
                if let match = resizedByID[syncedLast[i].id] {
                    syncedLast[i].width = match.width
                }
            }
            lastColumns = syncedLast
            appState.updateActiveLayoutColumns(resized, actionName: String(localized: "Resize Column"))
        }

        // MARK: - Double Click & Quick Look

        func playSelectedRow() {
            if isVirtualizedMode, let tableView {
                let row = tableView.selectedRow
                guard row >= 0 else { return }
                let shownID = songShown(at: row)?.id
                let sort = virtualizedSortSpec
                let query = virtualizedQuery
                let sourceID = virtualizedSourceID
                pendingPlayTask?.cancel()
                pendingPlayTask = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    var targetID = shownID
                    if targetID == nil {
                        // The list was scrolled far away from the selected song, or its rows are still being read.
                        let selected = await self.appState.awaitResolvedSelectedTrackIDs()
                        targetID = await self.appState.resolveOrderedTrackIDs(matching: selected).first
                    }
                    guard let targetID, !Task.isCancelled else { return }
                    await self.appState.playTrackFromVirtualizedTable(
                        id: targetID,
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                }
                return
            }
            guard let row = tableView?.selectedRowIndexes.first(where: { rows.indices.contains($0) && !rows.isHeader($0) }),
                  let context = rows.songs(playingFrom: row) else { return }
            pendingPlayTask?.cancel()
            pendingPlayTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.appState.playTrack(context.songs[context.place], inContext: context.songs, at: context.place)
            }
        }

        func handleMiddleClickCell(row: Int, columnID: String) {
            if isVirtualizedMode {
                guard row >= 0,
                      let summary = songShown(at: row) else { return }
                let targetID = summary.id
                Task { @MainActor in
                    if let full = await self.appState.resolveFullTrack(id: targetID) {
                        self.appState.handleTableCellMiddleClick(columnID: columnID, track: full)
                    }
                }
                return
            }
            guard rows.indices.contains(row) else { return }
            if case .track(let track, _) = rows[row] {
                appState.handleTableCellMiddleClick(columnID: columnID, track: track)
            }
        }

        @objc func handleDoubleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow
            if isVirtualizedMode {
                guard row >= 0,
                      let summary = songShown(at: row) else { return }
                let targetID = summary.id
                let sort = virtualizedSortSpec
                let query = virtualizedQuery
                let sourceID = virtualizedSourceID
                pendingPlayTask?.cancel()
                pendingPlayTask = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    await self.appState.handleVirtualizedTrackDoubleClick(
                        id: targetID,
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                }
                return
            }
            guard rows.indices.contains(row) else { return }
            switch rows[row] {
            case .groupHeader(_, _, _, let trackIDs):
                let groupTracks = trackIDs.compactMap { shownTrack($0) }
                guard !groupTracks.isEmpty else { return }
                pendingPlayTask?.cancel()
                pendingPlayTask = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    await self.appState.playTracks(groupTracks, startAt: 0)
                }
            case .track(let track, _):
                let context = rows.songs(playingFrom: row)
                pendingPlayTask?.cancel()
                pendingPlayTask = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    await self.appState.handleTrackDoubleClick(track, inContext: context?.songs, at: context?.place)
                }
            }
        }

        var hasSelectedTracks: Bool {
            if isVirtualizedMode { return (tableView?.numberOfSelectedRows ?? 0) > 0 }
            return hasSelectedSongRow
        }

        /// Every menu shortcut asks this, so it must not take all selected songs out of the list.
        private var hasSelectedSongRow: Bool {
            tableView?.selectedRowIndexes.contains { rows.indices.contains($0) && !rows.isHeader($0) } ?? false
        }

        /// AppKit commands arrive before an uncached shift-selection has necessarily
        /// reached AppState. Capture the table ordering and reject stale or partial reads.
        func withTableSelection(
            idsOnly: Bool = false,
            perform: @escaping @MainActor ([UUID], [Track]) -> Void
        ) {
            guard isVirtualizedMode else {
                let selection = selectedTracksInTable()
                if !selection.isEmpty { perform(selection.map(\.id), selection) }
                return
            }
            guard let indexes = tableView?.selectedRowIndexes, !indexes.isEmpty else { return }
            let sort = virtualizedSortSpec
            let query = virtualizedQuery
            let sourceID = virtualizedSourceID
            let tags = virtualTags
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let ids = try await appState.virtualizedTrackStore.trackIDs(
                        atRowIndexes: indexes, sort: sort, query: query,
                        sourceID: sourceID, virtualTags: tags
                    )
                    let needsTracks = !idsOnly || ids.count == 1
                    let selected = needsTracks ? await appState.resolveFullTracks(ids: ids) : []
                    let chosen = await appState.awaitResolvedSelectedTrackIDs()
                    guard isVirtualizedMode, virtualizedSortSpec == sort, virtualizedQuery == query,
                          virtualizedSourceID == sourceID
                    else { return }
                    // The list may have been read again meanwhile. Only ever act on exactly the selected songs.
                    guard ids.count == indexes.count, !needsTracks || ids.count == selected.count,
                          Set(ids) == chosen else {
                        appState.showToast(String(localized: "Selection changed"), detail: String(localized: "Select the tracks again."), isError: true)
                        return
                    }
                    perform(ids, selected)
                } catch {
                    appState.showToast(String(localized: "Couldn’t load selected tracks"), detail: error.plainText, isError: true)
                }
            }
        }

        var canCutSelection: Bool {
            guard case .manualPlaylist = currentDestination else { return false }
            return hasSelectedSongRow
        }

        var canPasteIntoCurrentDestination: Bool {
            guard case .manualPlaylist = currentDestination else { return false }
            let pb = NSPasteboard.general
            return pb.canReadItem(withDataConformingToTypes: [
                NSPasteboard.PasteboardType.sonoKeepTrackID.rawValue,
                NSPasteboard.PasteboardType.fileURL.rawValue
            ])
        }

        func copySelectedTracksToPasteboard(_ pb: NSPasteboard = .general) {
            let change = pb.changeCount
            withTableSelection { [weak self] _, selected in
                guard pb.changeCount == change else { return }
                if !Self.copy(selected, to: pb) {
                    self?.appState.showToast(String(localized: "Couldn’t copy tracks"), isError: true)
                }
            }
        }

        private static func copy(_ selected: [Track], to pb: NSPasteboard) -> Bool {
            guard !selected.isEmpty else { return false }
            pb.clearContents()

            var items: [NSPasteboardItem] = []
            for track in selected {
                let item = NSPasteboardItem()
                item.setString(track.id.uuidString, forType: .sonoKeepTrackID)
                if !track.isOffline && !track.filePath.isEmpty {
                    let urlStr = URL(fileURLWithPath: track.filePath).absoluteString
                    item.setString(urlStr, forType: .fileURL)
                }
                let tsv = "\(track.displayTitle)\t\(track.artistDisplay)\t\(track.album)"
                item.setString(tsv, forType: .string)
                items.append(item)
            }
            return pb.writeObjects(items)
        }

        func cutSelectedTracksFromPlaylist() {
            guard case .manualPlaylist(let playlistID) = currentDestination else { return }
            let selected = selectedTracksInTable()
            guard !selected.isEmpty else { return }
            guard Self.copy(selected, to: .general) else {
                appState.showToast(String(localized: "Couldn’t copy tracks"), detail: String(localized: "Your playlist is unchanged."), isError: true)
                return
            }
            removeSelectedCopies(fromManualPlaylist: playlistID)
        }

        /// The song that takes the place of the selected ones when they are removed, so Delete can be pressed again.
        private func songNextToSelection() -> UUID? {
            guard let tableView, let last = tableView.selectedRowIndexes.last else { return nil }
            let selected = tableView.selectedRowIndexes
            func song(_ row: Int) -> UUID? {
                if isVirtualizedMode { return songShown(at: row)?.id }
                guard rows.indices.contains(row), case .track(let track, _) = rows[row] else { return nil }
                return track.id
            }
            let below = (last + 1..<min(last + 3, max(last + 1, tableView.numberOfRows))).lazy.compactMap { song($0) }.first
            return below ?? stride(from: last, through: max(0, last - 200), by: -1).lazy.filter { !selected.contains($0) }.compactMap { song($0) }.first
        }

        private func selectAfterRemoving(_ next: UUID?) {
            guard let next, appState.selectedTrackIDs.isEmpty, tableView?.window?.firstResponder === tableView else { return }
            appState.selectedTrackIDs = [next]
        }

        /// Removes the selected rows only. Another copy of the same song elsewhere in the playlist stays.
        private func removeSelectedCopies(fromManualPlaylist playlistID: UUID) {
            guard let selectedRows = tableView?.selectedRowIndexes, !selectedRows.isEmpty else { return }
            var seen: [UUID: Int] = [:]
            var copies: [UUID: IndexSet] = [:]
            for (index, row) in rows.enumerated() {
                guard case .track(let track, _) = row else { continue }
                let copy = seen[track.id, default: 0]
                seen[track.id] = copy + 1
                if selectedRows.contains(index) { copies[track.id, default: IndexSet()].insert(copy) }
            }
            guard !copies.isEmpty else { return }
            let next = songNextToSelection()
            Task {
                await appState.removeTracks(copies, fromManualPlaylist: playlistID)
                selectAfterRemoving(next)
            }
        }

        func pasteTracksFromPasteboard() {
            guard case .manualPlaylist(let playlistID) = currentDestination else { return }
            let pb = NSPasteboard.general
            let entries = (pb.pasteboardItems ?? []).map { item in
                let id = item.string(forType: .sonoKeepTrackID).flatMap { UUID(uuidString: $0) }
                let url = item.string(forType: .fileURL).flatMap { URL(string: $0) }
                return (id: id, url: url)
            }
            Task {
                let ids = entries.compactMap(\.id)
                let existing = Set(await appState.resolveFullTracks(ids: ids).map(\.id))
                var local: [UUID] = []
                var external: [URL] = []
                for entry in entries {
                    if let id = entry.id, existing.contains(id) { local.append(id) }
                    else if let url = entry.url, url.isFileURL { external.append(url) }
                }
                if !local.isEmpty { await appState.addTracks(local, toManualPlaylist: playlistID) }
                if !external.isEmpty { await appState.importDroppedURLs(external, targetPlaylistID: playlistID) }
            }
        }

        func handleDeleteKey(commandHeld: Bool) {
            let destination = currentDestination
            if case .manualPlaylist(let playlistID) = destination, !commandHeld {
                removeSelectedCopies(fromManualPlaylist: playlistID)
                return
            }
            withTableSelection(idsOnly: true) { [weak self] orderedIDs, selected in
                guard let self, currentDestination == destination else { return }
                let ids = Set(orderedIDs)
                confirmAndRemoveFromLibrary(ids, singleTitle: selected.first?.displayTitle)
            }
        }

        private func confirmAndRemoveFromLibrary(_ ids: Set<UUID>, singleTitle: String?) {
            guard !ids.isEmpty else { return }
            let next = songNextToSelection()
            let remove: @MainActor () -> Void = { [weak self] in
                Task {
                    await self?.appState.removeTracksFromLibrary(ids)
                    self?.selectAfterRemoving(next)
                }
            }
            appState.askBeforeRemovingFromLibrary(count: ids.count, title: singleTitle, in: tableView?.window, then: remove)
        }

        func triggerQuickLookForSelection() {
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible == true {
                QuickLookPreviewController.shared.closePreviewPanel()
                return
            }
            withTableSelection { [weak self] _, tracks in
                let online = tracks.filter { !$0.isOffline && !$0.filePath.isEmpty }
                guard !online.isEmpty else {
                    self?.appState.showToast(String(localized: "No files available to preview"), detail: String(localized: "Reconnect the music folder and try again."))
                    return
                }
                QuickLookPreviewController.shared.showPreviewPanel(for: online)
            }
        }

        // MARK: - Inline Editing

        func beginInlineEditForSelectedRow(preferredColumnID: String?) {
            guard let tableView else { return }
            let row = tableView.selectedRow
            guard row >= 0 else { return }

            if isVirtualizedMode {
                guard let summary = songShown(at: row) else { return }
                Task { [weak self] in
                    guard let self, let full = await self.appState.resolveFullTrack(id: summary.id),
                          self.tableView?.selectedRow == row, self.isVirtualizedMode,
                          self.songShown(at: row)?.id == summary.id else { return }
                    self.startInlineEdit(row: row, track: full, preferredColumnID: preferredColumnID)
                }
                return
            }

            guard rows.indices.contains(row), case .track(let track, _) = rows[row] else { return }
            startInlineEdit(row: row, track: track, preferredColumnID: preferredColumnID)
        }

        private func startInlineEdit(row: Int, track: Track, preferredColumnID: String?) {
            guard let tableView else { return }
            if track.cueSheetPath != nil || track.cueTrackNumber != nil {
                NSSound.beep()
                appState.showToast(String(localized: "CUE Track"), detail: String(localized: "Edit CUE track tags in the Inspector (saved to library only)."))
                return
            }

            let targetColumnIndex: Int?
            if let preferredColumnID {
                // Never open a different field than the one asked for.
                targetColumnIndex = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == preferredColumnID })
            } else if let titleIdx = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "title" }) {
                targetColumnIndex = titleIdx
            } else {
                targetColumnIndex = tableView.tableColumns.firstIndex(where: { Self.editableColumns.contains($0.identifier.rawValue) })
            }

            guard let colIdx = targetColumnIndex else { return }
            let colID = tableView.tableColumns[colIdx].identifier.rawValue
            guard Self.editableColumns.contains(colID) else { return }

            tableView.scrollRowToVisible(row)
            tableView.scrollColumnToVisible(colIdx)

            guard let cell = tableView.view(atColumn: colIdx, row: row, makeIfNecessary: true) as? TrackTextCellView else {
                return
            }

            isInlineEditing = true
            pendingReloadAfterEdit = false
            didCancelInlineEdit = false
            editingTrackID = track.id
            editingTrackSnapshot = track
            editingRowIndex = row
            editingColumnID = colID
            editingOriginalText = rawEditableValue(for: colID, track: track)

            cell.labelField.stringValue = editingOriginalText
            cell.labelField.isEditable = true
            cell.labelField.isSelectable = true
            cell.labelField.isBezeled = true
            cell.labelField.bezelStyle = .squareBezel
            cell.labelField.drawsBackground = true
            cell.labelField.backgroundColor = currentPalette.surfaceNSColor
            cell.editTextColor = currentPalette.inkNSColor
            cell.labelField.textColor = currentPalette.inkNSColor
            cell.labelField.delegate = self

            tableView.editColumn(colIdx, row: row, with: nil, select: true)
            if tableView.editedRow == -1 && cell.labelField.currentEditor() == nil {
                tableView.window?.makeFirstResponder(cell.labelField)
                cell.labelField.currentEditor()?.selectAll(nil)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                didCancelInlineEdit = true
                control.stringValue = editingOriginalText
                if let tableView {
                    tableView.window?.makeFirstResponder(tableView)
                }
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            field.isEditable = false
            field.isSelectable = false
            field.isBezeled = false
            field.drawsBackground = false

            let canceled = didCancelInlineEdit
            didCancelInlineEdit = false
            isInlineEditing = false

            let trackID = editingTrackID
            let snapshotTrack = editingTrackSnapshot
            let editedRow = editingRowIndex
            let colID = editingColumnID
            let original = editingOriginalText
            editingTrackID = nil
            editingTrackSnapshot = nil
            editingRowIndex = nil
            editingColumnID = nil
            editingOriginalText = ""

            let shouldReloadAll = pendingReloadAfterEdit
            pendingReloadAfterEdit = false

            let newText = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

            if canceled || newText == original || trackID == nil || colID == nil {
                if shouldReloadAll, let tableView {
                    reloadAfterEdit(tableView)
                } else if let tableView, tableView.numberOfColumns > 0,
                          let row = (trackID.flatMap { trackRowIndexByID[$0] }) ?? editedRow,
                          row >= 0, row < tableView.numberOfRows {
                    tableView.reloadData(
                        forRowIndexes: IndexSet(integer: row),
                        columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                    )
                }
                if let tableView {
                    tableView.window?.makeFirstResponder(tableView)
                }
                return
            }

            guard let trackID, let colID, var updated = appState.tracksByID[trackID] ?? snapshotTrack else {
                if shouldReloadAll, let tableView {
                    reloadAfterEdit(tableView)
                }
                if let tableView { tableView.window?.makeFirstResponder(tableView) }
                return
            }

            let before = updated
            let opLabel: String
            switch colID {
            case "title":
                updated.title = newText
                opLabel = String(localized: "Edit Title")
            case "artist":
                updated.artists = splitMultiValue(newText)
                opLabel = String(localized: "Edit Artist")
            case "album":
                updated.album = newText
                opLabel = String(localized: "Edit Album")
            case "albumArtist":
                updated.albumArtists = splitMultiValue(newText)
                opLabel = String(localized: "Edit Album Artist")
            case "genre":
                updated.genres = splitMultiValue(newText)
                opLabel = String(localized: "Edit Genre")
            case "year":
                if newText.isEmpty {
                    updated.year = nil
                } else if let parsedYear = Int(newText), (1000...2999).contains(parsedYear) {
                    updated.year = parsedYear
                } else {
                    NSSound.beep()
                    if shouldReloadAll, let tableView {
                        reloadAfterEdit(tableView)
                    } else if let tableView, tableView.numberOfColumns > 0,
                              let row = trackRowIndexByID[trackID] ?? editedRow,
                              row >= 0, row < tableView.numberOfRows {
                        tableView.reloadData(
                            forRowIndexes: IndexSet(integer: row),
                            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                        )
                    }
                    if let tableView { tableView.window?.makeFirstResponder(tableView) }
                    return
                }
                opLabel = String(localized: "Edit Year")
            case "composer":
                updated.composers = splitMultiValue(newText)
                opLabel = String(localized: "Edit Composer")
            case "work":
                updated.work = newText.isEmpty ? nil : newText
                opLabel = String(localized: "Edit Work")
            case "movement":
                updated.movement = newText.isEmpty ? nil : newText
                opLabel = String(localized: "Edit Movement")
            case "conductor":
                updated.conductors = splitMultiValue(newText)
                opLabel = String(localized: "Edit Conductor")
            default:
                if shouldReloadAll, let tableView {
                    reloadAfterEdit(tableView)
                }
                if let tableView { tableView.window?.makeFirstResponder(tableView) }
                return
            }

            if shouldReloadAll, let tableView {
                reloadAfterEdit(tableView)
            }

            if let tableView {
                tableView.window?.makeFirstResponder(tableView)
            }

            Task {
                // In a large library `before` was read when the editing began. What was rated or edited since stays, and a
                // song that was removed since does not come back.
                guard let now = await appState.rowToEdit(before) else {
                    appState.showSongIsGone(before)
                    if let tableView { reloadAfterEdit(tableView) }
                    return
                }
                _ = await appState.requestTagEditCommit(
                    updatedTracks: [AppState.applyingTagChange(from: before, to: updated, onto: now)],
                    operationName: opLabel
                ) { [weak self] ok in
                    if !ok, let self, let tableView = self.tableView { self.reloadAfterEdit(tableView) }
                }
            }
        }

        /// Draws the rows that waited for the end of an edit, and highlights the selected songs where they are now.
        private func reloadAfterEdit(_ tableView: NSTableView) {
            // Somebody types in the next title already.
            guard !isInlineEditing else {
                pendingReloadAfterEdit = true
                return
            }
            invalidateSelectionSyncTracking()
            isSyncingSelection = true
            tableView.reloadData()
            isSyncingSelection = false
            if isVirtualizedMode {
                syncVirtualizedSelection(
                    appState.selectedTrackIDs, selectionRevision: appState.selectionRevision, on: tableView, forceRemap: true
                )
            } else {
                syncSelection(appState.selectedTrackIDs, on: tableView)
            }
        }

        private func splitMultiValue(_ text: String) -> [String] {
            text.components(separatedBy: CharacterSet(charactersIn: ";·"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        // MARK: - Column Header Right-Click Menu (Standard + Classical + Virtual Tags)

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard menu === tableView?.headerView?.menu else { return }
            menu.removeAllItems()

            let existingByID = Dictionary(appState.activeLayout.columns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            let standardIDs = TableColumnConfig.defaults.filter { !$0.isVirtualTag }
            let headerStandard = NSMenuItem(title: String(localized: "Columns"), action: nil, keyEquivalent: "")
            headerStandard.isEnabled = false
            menu.addItem(headerStandard)

            for def in standardIDs {
                let isVisible = existingByID[def.id]?.isVisible ?? def.isVisible
                let item = NSMenuItem(title: def.title, action: #selector(toggleColumnFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = def
                item.state = isVisible ? .on : .off
                menu.addItem(item)
            }

            if !appState.virtualTags.isEmpty {
                menu.addItem(.separator())
                let vHeader = NSMenuItem(title: String(localized: "Virtual Tags"), action: nil, keyEquivalent: "")
                vHeader.isEnabled = false
                menu.addItem(vHeader)

                for vtag in appState.virtualTags {
                    let colID = "virtual:\(vtag.key)"
                    let cfg = existingByID[colID] ?? TableColumnConfig(
                        id: colID,
                        title: vtag.displayName,
                        width: 110,
                        isVisible: false,
                        isVirtualTag: true
                    )
                    let item = NSMenuItem(title: vtag.displayName, action: #selector(toggleColumnFromMenu(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = cfg
                    item.state = (existingByID[colID]?.isVisible ?? false) ? .on : .off
                    menu.addItem(item)
                }
            }

            menu.addItem(.separator())
            let configureItem = NSMenuItem(
                title: String(localized: "Configure Columns…"),
                action: #selector(openConfigureColumnsSheet(_:)),
                keyEquivalent: ""
            )
            configureItem.target = self
            menu.addItem(configureItem)
        }

        @objc private func openConfigureColumnsSheet(_ sender: NSMenuItem) {
            appState.isColumnConfigSheetPresented = true
        }

        @objc private func toggleColumnFromMenu(_ sender: NSMenuItem) {
            guard let colConfig = sender.representedObject as? TableColumnConfig else { return }
            var cols = appState.activeLayout.columns
            if let idx = cols.firstIndex(where: { $0.id == colConfig.id }) {
                let visibleCount = cols.filter(\.isVisible).count
                if cols[idx].isVisible && visibleCount <= 1 { return }
                cols[idx].isVisible.toggle()
            } else {
                var inserted = colConfig
                inserted.isVisible = true
                cols.append(inserted)
            }
            appState.updateActiveLayoutColumns(cols, actionName: String(localized: "Toggle Column"))
        }

        // MARK: - Unified Row Context Menu (Normal + 10,000+ Virtualized)

        private struct TrackContextMenuResolver {
            let resolveTargetIDs: @MainActor () async -> [UUID]
            let resolveTargetTracks: @MainActor () async -> [Track]
            let resolvePrimaryTrack: @MainActor () async -> Track?
            let playSingle: @MainActor () async -> Void
        }

        func buildContextMenu(clickedRow: Int) -> NSMenu? {
            let playlistOptions = appState.manualPlaylists.map {
                TrackContextMenuPlaylistOption(id: $0.id, name: $0.name)
            }
            let visibleColumnIDs = Set(tableView?.tableColumns.map { $0.identifier.rawValue } ?? [])

            if isVirtualizedMode {
                guard clickedRow >= 0, let clickedSummary = songShown(at: clickedRow) else { return nil }

                let selectedRows = tableView?.selectedRowIndexes ?? IndexSet()
                let targetRowIndexes = TrackTableView.virtualizedContextMenuTargetRowIndexes(
                    clickedRow: clickedRow,
                    selectedRowIndexes: selectedRows
                )
                let useSelectedRows = selectedRows.contains(clickedRow) && !selectedRows.isEmpty
                let sort = virtualizedSortSpec
                let query = virtualizedQuery
                let sourceID = virtualizedSourceID
                let vTags = virtualTags
                let store = appState.virtualizedTrackStore

                // Read now, from tableView.selectedRowIndexes via store.trackIDs(atRowIndexes:), in exact screen order and
                // immune to Shift-click races. A scan can move the rows while the menu is open; the menu keeps its songs.
                let chosenIDs: Task<[UUID], Never>?
                if useSelectedRows, targetRowIndexes.count > 1 {
                    // What the user sees of the chosen songs, at this moment.
                    let seen = shownRows.filter { targetRowIndexes.contains($0.key) }.sorted { $0.key < $1.key }.map(\.value.id)
                    chosenIDs = Task<[UUID], Never> { [appState] () async -> [UUID] in
                        let ids = (try? await store.trackIDs(
                            atRowIndexes: targetRowIndexes,
                            sort: sort,
                            query: query,
                            sourceID: sourceID,
                            virtualTags: vTags
                        )) ?? []
                        // The list has changed and the table does not show it yet: then these are the neighbours of the
                        // selected songs, and the menu could remove them.
                        let selected = await appState.awaitResolvedSelectedTrackIDs()
                        guard !selected.isEmpty, Set(seen).isSubset(of: selected) else {
                            // Something else was selected since. The menu is still about the songs it was opened for.
                            return Set(seen).isSubset(of: ids) ? ids : seen
                        }
                        if Set(ids).isSubset(of: selected) { return ids }
                        return await appState.resolveOrderedTrackIDs(matching: selected)
                    }
                } else {
                    chosenIDs = nil
                }
                let resolveTargetIDs: @MainActor () async -> [UUID] = {
                    if let ids = await chosenIDs?.value, !ids.isEmpty { return ids }
                    return [clickedSummary.id]
                }

                let resolveTargetTracks: @MainActor () async -> [Track] = { [weak appState] in
                    guard let appState else { return [] }
                    let orderedIDs = await resolveTargetIDs()
                    return await appState.resolveFullTracks(ids: orderedIDs)
                }

                let resolvePrimaryTrack: @MainActor () async -> Track? = { [weak appState] in
                    guard let appState else { return nil }
                    if let full = await appState.resolveFullTrack(id: clickedSummary.id) {
                        return full
                    }
                    if let firstID = (await resolveTargetIDs()).first {
                        return await appState.resolveFullTrack(id: firstID)
                    }
                    return nil
                }

                let playSingle: @MainActor () async -> Void = { [weak appState] in
                    await appState?.playTrackFromVirtualizedTable(
                        id: clickedSummary.id,
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                }

                let context = TrackContextMenuContext.forVirtualizedSummary(
                    primary: clickedSummary,
                    targetCount: targetRowIndexes.count,
                    destination: currentDestination,
                    manualPlaylists: playlistOptions,
                    visibleColumnIDs: visibleColumnIDs,
                    resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
                )
                let resolver = TrackContextMenuResolver(
                    resolveTargetIDs: resolveTargetIDs,
                    resolveTargetTracks: resolveTargetTracks,
                    resolvePrimaryTrack: resolvePrimaryTrack,
                    playSingle: playSingle
                )
                return buildTrackContextMenu(context: context, resolver: resolver)
            }

            guard rows.indices.contains(clickedRow) else { return nil }

            if case .groupHeader(_, let groupTitle, _, let trackIDs) = rows[clickedRow] {
                let groupTracks = trackIDs.compactMap { shownTrack($0) }
                guard !groupTracks.isEmpty else { return nil }
                let groupMenu = NSMenu(title: String(localized: "Group Actions"))
                groupMenu.addItem(makeActionItem(String(localized: "Play Group"), symbol: "play.fill") { [weak self] in
                    guard let self else { return }
                    Task { await self.appState.playTracks(groupTracks, startAt: 0) }
                })
                groupMenu.addItem(makeActionItem(String(localized: "Play Next"), symbol: "text.insert") { [weak self] in
                    self?.appState.playNext(groupTracks)
                })
                groupMenu.addItem(makeActionItem(String(localized: "Queue Group"), symbol: "text.badge.plus") { [weak self] in
                    self?.appState.appendToQueue(groupTracks)
                })
                groupMenu.addItem(.separator())
                groupMenu.addItem(addToPlaylistItem(
                    String(localized: "Add to Playlist"), symbol: "music.note.list", playlists: playlistOptions, newName: groupTitle
                ) { trackIDs })
                groupMenu.addItem(.separator())
                groupMenu.addItem(makeActionItem(String(localized: "Select All in Group (\(groupTracks.count))"), symbol: "checkmark.circle") { [weak self] in
                    guard let self else { return }
                    self.appState.selectedTrackIDs = Set(trackIDs)
                    if let tableView = self.tableView {
                        self.syncSelection(self.appState.selectedTrackIDs, on: tableView)
                        self.lastSyncedSelectionRevision = self.appState.selectionRevision
                        self.lastSyncedSelectionAppStateID = ObjectIdentifier(self.appState)
                    }
                })
                return groupMenu
            }

            let targets = selectedTracksInTable()
            let clickedTrack: Track? = {
                if case .track(let t, _) = rows[clickedRow] { return t }
                return nil
            }()
            guard let primary = clickedTrack ?? targets.first else {
                return nil
            }
            let effectiveTargets = targets.isEmpty ? [primary] : targets
            let rowsNow = self.rows

            let context = TrackContextMenuContext.forTracks(
                primary: primary,
                targets: effectiveTargets,
                destination: currentDestination,
                manualPlaylists: playlistOptions,
                visibleColumnIDs: visibleColumnIDs,
                resumeThresholdMinutes: appState.preferences.resumeThresholdMinutes
            )
            let resolver = TrackContextMenuResolver(
                resolveTargetIDs: { effectiveTargets.map(\.id) },
                resolveTargetTracks: { effectiveTargets },
                resolvePrimaryTrack: { primary },
                playSingle: { [weak appState] in
                    let context = rowsNow.songs(playingFrom: clickedRow)
                    await appState?.playTrack(primary, inContext: context?.songs, at: context?.place)
                }
            )
            return buildTrackContextMenu(context: context, resolver: resolver)
        }

        private func buildTrackContextMenu(
            context: TrackContextMenuContext,
            resolver: TrackContextMenuResolver
        ) -> NSMenu {
            let descriptor = TrackContextMenuDescriptor.build(context: context)
            let menu = NSMenu(title: String(localized: "Track Actions"))
            // AppKit would otherwise re-enable every item that has a target and an action.
            menu.autoenablesItems = false

            for entry in descriptor {
                switch entry.action {
                case .separator:
                    menu.addItem(.separator())

                case .play:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if context.targetCount > 1 {
                                let tracks = await self.appState.songsUnlessStopped { await resolver.resolveTargetTracks() }
                                if !tracks.isEmpty {
                                    await self.appState.playTracks(tracks)
                                }
                            } else {
                                await resolver.playSingle()
                            }
                        }
                    })

                case .playNext:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            if !tracks.isEmpty {
                                self.appState.playNext(tracks)
                            }
                        }
                    })

                case .addToQueue:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            if !tracks.isEmpty {
                                self.appState.appendToQueue(tracks)
                            }
                        }
                    })

                case .restartTrack:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let primary = await resolver.resolvePrimaryTrack() {
                                await self.appState.restartTrack(primary)
                            }
                        }
                    })

                case .startRadio:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let primary = await resolver.resolvePrimaryTrack() {
                                self.appState.startRadio(from: primary)
                            }
                        }
                    })

                case .showSpectrogram:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let primary = await resolver.resolvePrimaryTrack() {
                                self.appState.openSpectrogram(for: primary)
                            }
                        }
                    })

                case .goToAlbum:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let primary = await resolver.resolvePrimaryTrack() {
                                self.appState.goToAlbum(for: primary)
                            }
                        }
                    })

                case .goToArtist:
                    let artistTarget = context.artistTarget, songArtist = context.primaryArtist
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        self?.appState.goToArtist(named: artistTarget, otherwise: songArtist)
                    })

                case .showInFolderView:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let primary = await resolver.resolvePrimaryTrack(),
                               !primary.directoryPath.isEmpty {
                                self.appState.showInFolderView(directoryPath: primary.directoryPath)
                            }
                        }
                    })

                case .filterLibrary:
                    let filterItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    if let sym = entry.symbolName {
                        filterItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                    }
                    let filterMenu = NSMenu(title: entry.title)
                    for candidate in context.filterCandidates {
                        filterMenu.addItem(makeActionItem(String(localized: "\(candidate.label): \(candidate.value)  (Middle-click)"), symbol: nil) { [weak self] in
                            guard let self else { return }
                            if let field = MetadataPivotField.fromTableColumnID(candidate.scope) {
                                self.appState.applyMetadataPivotFilter(field: field, value: candidate.value)
                            } else {
                                let escaped = self.escapedSearchValue(candidate.value)
                                self.appState.destination = .allTracks
                                self.appState.searchQuery = "\(candidate.scope):\"\(escaped)\""
                            }
                        })
                    }
                    filterItem.submenu = filterMenu
                    menu.addItem(filterItem)

                case .openInNewTab:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        if !context.primaryAlbum.isEmpty {
                            let escaped = self.escapedSearchValue(context.primaryAlbum)
                            self.appState.openNewTab(destination: .allTracks, title: context.primaryAlbum)
                            self.appState.searchQuery = "album:\"\(escaped)\""
                        } else if !context.primaryArtist.isEmpty {
                            let escaped = self.escapedSearchValue(context.primaryArtist)
                            self.appState.openNewTab(destination: .allTracks, title: context.primaryArtist)
                            self.appState.searchQuery = "artist:\"\(escaped)\""
                        } else {
                            self.appState.openNewTab(destination: self.appState.destination)
                        }
                    })

                case .rating:
                    let rateItem = NSMenuItem()
                    let menuAccent = TrackTableView.playingRowAccentColor(for: currentPalette)
                    let menuGlyph = currentPalette.resolved?.ratingGlyph ?? .stars
                    let ratingView = MenuStarRatingView(
                        currentRating: context.uniformRating ?? 0,
                        ratingGlyph: menuGlyph,
                        hoverAccent: menuAccent
                    ) { [weak self] newRating in
                        guard let self else { return }
                        Task {
                            let orderedIDs = await resolver.resolveTargetIDs()
                            if !orderedIDs.isEmpty {
                                await self.appState.setTracksRating(trackIDs: orderedIDs, rating: newRating)
                            }
                        }
                    }
                    rateItem.view = ratingView
                    menu.addItem(rateItem)

                case .toggleLove:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let knownAllLoved = context.allLoved {
                                let orderedIDs = await resolver.resolveTargetIDs()
                                if !orderedIDs.isEmpty {
                                    await self.appState.setTracksLoved(trackIDs: orderedIDs, isLoved: !knownAllLoved)
                                }
                            } else {
                                let resolved = await resolver.resolveTargetTracks()
                                guard !resolved.isEmpty else { return }
                                let nextState = !resolved.allSatisfy(\.isLoved)
                                await self.appState.setTracksLoved(trackIDs: resolved.map(\.id), isLoved: nextState)
                            }
                        }
                    })

                case .toggleSkipInAutomation:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            if let knownAllSkipped = context.allSkippedInAutomation {
                                let orderedIDs = await resolver.resolveTargetIDs()
                                if !orderedIDs.isEmpty {
                                    await self.appState.setTracksSkippedInAutomation(trackIDs: orderedIDs, isSkipped: !knownAllSkipped)
                                }
                            } else {
                                let resolved = await resolver.resolveTargetTracks()
                                guard !resolved.isEmpty else { return }
                                let nextState = !resolved.allSatisfy(\.isSkippedInAutomation)
                                await self.appState.setTracksSkippedInAutomation(trackIDs: resolved.map(\.id), isSkipped: nextState)
                            }
                        }
                    })

                case .addToPlaylist:
                    menu.addItem(addToPlaylistItem(
                        entry.title,
                        symbol: entry.symbolName,
                        playlists: context.manualPlaylists,
                        newName: context.primaryAlbum.isEmpty ? context.primaryDisplayTitle : context.primaryAlbum,
                        songs: resolver.resolveTargetIDs
                    ))

                case .showInPlaylists:
                    let showInItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    if let sym = entry.symbolName {
                        showInItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                    }
                    let showInMenu = NSMenu(title: entry.title)
                    showInMenu.autoenablesItems = false
                    let targetID = context.primaryTrackID
                    let allManual = appState.manualPlaylists
                    if allManual.isEmpty {
                        let empty = NSMenuItem(title: String(localized: "No Manual Playlists"), action: nil, keyEquivalent: "")
                        empty.isEnabled = false
                        showInMenu.addItem(empty)
                    } else {
                        let containing = allManual.filter { $0.trackIDs.contains(targetID) }
                        if containing.isEmpty {
                            let noneItem = NSMenuItem(title: String(localized: "Not in any manual playlist"), action: nil, keyEquivalent: "")
                            noneItem.isEnabled = false
                            showInMenu.addItem(noneItem)
                        } else {
                            for pl in allManual {
                                let contains = pl.trackIDs.contains(targetID)
                                guard contains else { continue }
                                let item = makeActionItem(pl.name, symbol: nil) { [weak self] in
                                    self?.appState.destination = .manualPlaylist(pl.id)
                                }
                                item.state = .on
                                showInMenu.addItem(item)
                            }
                        }
                    }
                    showInItem.submenu = showInMenu
                    menu.addItem(showInItem)

                case .removeFromPlaylist:
                    if let playlistID = context.manualPlaylistDestinationID {
                        let removePlaylistItem = makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                            self?.removeSelectedCopies(fromManualPlaylist: playlistID)
                        }
                        removePlaylistItem.keyEquivalent = String(UnicodeScalar(NSBackspaceCharacter)!)
                        removePlaylistItem.keyEquivalentModifierMask = []
                        menu.addItem(removePlaylistItem)
                    }

                case .getInfo:
                    let getInfoItem = makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let orderedIDs = await resolver.resolveTargetIDs()
                            guard !orderedIDs.isEmpty else { return }
                            self.appState.selectedTrackIDs = Set(orderedIDs)
                            self.appState.inspectorTab = .tags
                            self.appState.showInspector = true
                            self.appState.persistActiveLayoutEdits()
                        }
                    }
                    getInfoItem.keyEquivalent = "i"
                    getInfoItem.keyEquivalentModifierMask = .command
                    menu.addItem(getInfoItem)

                case .editInline:
                    let editItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    if let sym = entry.symbolName {
                        editItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                    }
                    let editMenu = NSMenu(title: entry.title)
                    editMenu.autoenablesItems = false
                    let inlineFields: [(String, String)] = [
                        (String(localized: "Title"), "title"),
                        (String(localized: "Artist"), "artist"),
                        (String(localized: "Album"), "album"),
                        (String(localized: "Genre"), "genre"),
                        (String(localized: "Year"), "year")
                    ]
                    for (title, colID) in inlineFields {
                        let hasCol = context.visibleColumnIDs.contains(colID)
                        let item = makeActionItem(String(localized: "Edit \(title)"), symbol: nil) { [weak self] in
                            self?.beginInlineEditForSelectedRow(preferredColumnID: colID)
                        }
                        item.isEnabled = hasCol
                        editMenu.addItem(item)
                    }
                    editItem.submenu = editMenu
                    menu.addItem(editItem)

                case .openInTagWorkbench:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let orderedIDs = await resolver.resolveTargetIDs()
                            guard !orderedIDs.isEmpty else { return }
                            self.appState.selectedTrackIDs = Set(orderedIDs)
                            self.appState.destination = .tagWorkbench
                        }
                    })

                case .autoTag:
                    menu.addItem(makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let orderedIDs = await resolver.resolveTargetIDs()
                            if !orderedIDs.isEmpty {
                                self.appState.activeSheet = .autoTagTracks(orderedIDs)
                            }
                        }
                    })

                case .reloadTagsFromFile:
                    let reloadItem = makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let orderedIDs = await resolver.resolveTargetIDs()
                            await self.appState.reloadTagsFromFiles(orderedIDs)
                        }
                    }
                    reloadItem.isEnabled = entry.isEnabled
                    menu.addItem(reloadItem)

                case .showInFinder:
                    let revealItem = makeActionItem(entry.title, symbol: entry.symbolName) {
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            let online = tracks.filter { !$0.isOffline }
                            if !online.isEmpty {
                                FinderIntegration.revealInFinder(tracks: online)
                            }
                        }
                    }
                    revealItem.isEnabled = entry.isEnabled
                    menu.addItem(revealItem)

                case .quickLook:
                    let qlItem = makeActionItem(entry.title, symbol: entry.symbolName) {
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            let online = tracks.filter { !$0.isOffline }
                            if !online.isEmpty {
                                QuickLookPreviewController.shared.showPreviewPanel(for: online)
                            }
                        }
                    }
                    qlItem.keyEquivalent = "y"
                    qlItem.keyEquivalentModifierMask = .command
                    qlItem.isEnabled = entry.isEnabled
                    menu.addItem(qlItem)

                case .openWithApp:
                    let openWithItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    if let sym = entry.symbolName {
                        openWithItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                    }
                    openWithItem.isEnabled = entry.isEnabled
                    let openWithMenu = NSMenu(title: entry.title)
                    openWithMenu.autoenablesItems = false
                    let lazyMenu = LazySubmenu { [weak self] menu in
                        self?.fillOpenWithMenu(menu, primaryTrackID: context.primaryTrackID, resolver: resolver)
                    }
                    openWithMenu.delegate = lazyMenu
                    openWithItem.representedObject = lazyMenu
                    openWithItem.submenu = openWithMenu
                    menu.addItem(openWithItem)

                case .copyTrackInfo:
                    let copyInfoItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    if let sym = entry.symbolName {
                        copyInfoItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                    }
                    let copyInfoMenu = NSMenu(title: entry.title)
                    for format in TrackCopyFormat.allCases {
                        let item = makeActionItem(format.displayName, symbol: nil) { [weak self] in
                            guard let self else { return }
                            Task {
                                let tracks = await resolver.resolveTargetTracks()
                                guard !tracks.isEmpty else { return }
                                self.appState.copyTrackInfo(tracks: tracks, format: format)
                            }
                        }
                        if format == .artistTitleSpec {
                            item.keyEquivalent = "c"
                            item.keyEquivalentModifierMask = [.command, .shift]
                        }
                        copyInfoMenu.addItem(item)
                    }
                    copyInfoItem.submenu = copyInfoMenu
                    menu.addItem(copyInfoItem)

                case .copyFilePath:
                    let copyPathTitle = entry.title
                    menu.addItem(makeActionItem(copyPathTitle, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            guard !tracks.isEmpty else { return }
                            let paths = tracks.map(\.filePath).joined(separator: "\n")
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(paths, forType: .string)
                            let detail = tracks.count == 1
                                ? URL(fileURLWithPath: tracks[0].filePath).lastPathComponent
                                : String(localized: "\(tracks.count) paths copied")
                            self.appState.showToast(copyPathTitle, detail: detail)
                        }
                    })

                case .removeFromLibrary:
                    let removeLibItem = makeActionItem(entry.title, symbol: entry.symbolName) { [weak self] in
                        guard let self else { return }
                        Task {
                            let tracks = await resolver.resolveTargetTracks()
                            if !tracks.isEmpty {
                                self.confirmAndRemoveFromLibrary(Set(tracks.map(\.id)), singleTitle: tracks.first?.displayTitle)
                            }
                        }
                    }
                    removeLibItem.keyEquivalent = String(UnicodeScalar(NSBackspaceCharacter)!)
                    removeLibItem.keyEquivalentModifierMask = [.command]
                    menu.addItem(removeLibItem)
                }
            }

            return menu
        }

        /// Asks the system for every app that opens the file and loads their icons, so it runs only when the submenu opens.
        private func fillOpenWithMenu(_ menu: NSMenu, primaryTrackID: UUID, resolver: TrackContextMenuResolver) {
            let primaryTrack = appState.queuedTrack(for: primaryTrackID)
            if let path = primaryTrack?.filePath, !path.isEmpty {
                let fileURL = URL(fileURLWithPath: path)
                let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: fileURL)
                    .sorted {
                        $0.deletingPathExtension().lastPathComponent
                            .localizedStandardCompare($1.deletingPathExtension().lastPathComponent) == .orderedAscending
                    }
                if appURLs.isEmpty {
                    let empty = NSMenuItem(title: String(localized: "No compatible applications found"), action: nil, keyEquivalent: "")
                    empty.isEnabled = false
                    menu.addItem(empty)
                } else {
                    for appURL in appURLs.prefix(16) {
                        let appName = appURL.deletingPathExtension().lastPathComponent
                        let item = makeActionItem(appName, symbol: nil) {
                            Task {
                                let tracks = await resolver.resolveTargetTracks()
                                let urls = tracks.filter { !$0.isOffline }.map { URL(fileURLWithPath: $0.filePath) }
                                guard !urls.isEmpty else { return }
                                let config = NSWorkspace.OpenConfiguration()
                                try? await NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config)
                            }
                        }
                        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                        icon.size = NSSize(width: 16, height: 16)
                        item.image = icon
                        menu.addItem(item)
                    }
                }
            } else {
                menu.addItem(makeActionItem(String(localized: "Open in Default Application"), symbol: "arrow.up.forward.app") {
                    Task {
                        let tracks = await resolver.resolveTargetTracks()
                        let urls = tracks.filter { !$0.isOffline }.map { URL(fileURLWithPath: $0.filePath) }
                        for u in urls {
                            NSWorkspace.shared.open(u)
                        }
                    }
                })
            }
        }

        /// "Add to Playlist" with all playlists and "New Playlist from Selection".
        private func addToPlaylistItem(
            _ title: String,
            symbol: String?,
            playlists: [TrackContextMenuPlaylistOption],
            newName: String,
            songs: @escaping @MainActor () async -> [UUID]
        ) -> NSMenuItem {
            let playlistItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let symbol {
                playlistItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            let playlistMenu = NSMenu(title: title)
            playlistMenu.autoenablesItems = false
            if playlists.isEmpty {
                let empty = NSMenuItem(title: String(localized: "No Manual Playlists"), action: nil, keyEquivalent: "")
                empty.isEnabled = false
                playlistMenu.addItem(empty)
            }
            for playlist in playlists {
                playlistMenu.addItem(makeActionItem(playlist.name, symbol: "music.note.list") { [weak self] in
                    guard let self else { return }
                    Task {
                        let orderedIDs = await songs()
                        if !orderedIDs.isEmpty {
                            await self.appState.addTracks(orderedIDs, toManualPlaylist: playlist.id)
                        }
                    }
                })
            }
            playlistMenu.addItem(.separator())
            playlistMenu.addItem(makeActionItem(String(localized: "New Playlist from Selection"), symbol: "plus") { [weak self] in
                guard let self else { return }
                Task {
                    let orderedIDs = await songs()
                    if !orderedIDs.isEmpty {
                        await self.appState.createManualPlaylist(name: newName, trackIDs: orderedIDs)
                    }
                }
            })
            playlistItem.submenu = playlistMenu
            return playlistItem
        }

        private func makeActionItem(_ title: String, symbol: String?, action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let closureBox = MenuActionBox(action: action)
            let item = NSMenuItem(title: title, action: #selector(runMenuActionBox(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = closureBox
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            return item
        }

        @objc private func runMenuActionBox(_ sender: NSMenuItem) {
            if let box = sender.representedObject as? MenuActionBox {
                box.action()
            }
        }

        private func presentFilePathAlert(for tracks: [Track]) {
            let paths = tracks.map(\.filePath)
            let alert = NSAlert()
            alert.messageText = tracks.count == 1 ? tracks[0].displayTitle : String(localized: "\(tracks.count) Selected Track Paths")
            alert.informativeText = paths.prefix(10).joined(separator: "\n") + (paths.count > 10 ? String(localized: "\n…and \(paths.count - 10) more") : "")
            alert.addButton(withTitle: tracks.count == 1 ? String(localized: "Copy Path") : String(localized: "Copy Paths"))
            alert.addButton(withTitle: String(localized: "Reveal in Finder"))
            alert.addButton(withTitle: String(localized: "Close"))
            let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                guard let self else { return }
                if response == .alertFirstButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
                    self.appState.showToast(String(localized: "Copied File Path"), detail: paths.first)
                } else if response == .alertSecondButtonReturn {
                    FinderIntegration.revealInFinder(tracks: tracks)
                }
            }
            if let window = tableView?.window {
                alert.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                handleResponse(alert.runModal())
            }
        }

        // MARK: - Formatting & Selection Helpers

        /// Zero-`Track`-copy selection ID extraction for ungrouped tables (and header-skipping for grouped tables).
        internal func selectedTrackIDsInTable() -> Set<UUID> {
            guard let tableView else { return [] }
            let selectedIndexes = tableView.selectedRowIndexes
            guard !selectedIndexes.isEmpty else { return [] }
            var ids = Set<UUID>()
            ids.reserveCapacity(selectedIndexes.count)
            if rows.field == nil {
                for idx in selectedIndexes where rows.tracks.indices.contains(idx) {
                    ids.insert(rows.tracks[idx].id)
                }
            } else {
                for idx in selectedIndexes where rows.indices.contains(idx) && !rows.isHeader(idx) {
                    if case .track(let track, _) = rows[idx] {
                        ids.insert(track.id)
                    }
                }
            }
            return ids
        }

        private func selectedTracksInTable() -> [Track] {
            guard let tableView else { return [] }
            return tableView.selectedRowIndexes.compactMap { idx in
                guard rows.indices.contains(idx), case .track(let track, _) = rows[idx] else {
                    return nil
                }
                return track
            }
        }

        private func escapedSearchValue(_ raw: String) -> String {
            raw.replacingOccurrences(of: "\"", with: "\\\"")
        }

        private func rawEditableValue(for colID: String, track: Track) -> String {
            switch colID {
            case "title": return track.title.isEmpty ? track.displayTitle : track.title
            case "artist": return track.artistDisplay
            case "album": return track.album
            case "albumArtist": return track.albumArtistDisplay
            case "genre": return track.genreDisplay
            case "year": return track.year.map(String.init) ?? ""
            case "composer": return track.composerDisplay
            case "work": return track.work ?? ""
            case "movement": return track.movement ?? ""
            case "conductor": return track.conductorDisplay
            default: return ""
            }
        }

        private var shouldUseAlbumTrackNumbers: Bool {
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: lastGroupByField,
                destination: currentDestination,
                sortField: lastSortSpec.field,
                isSingleAlbumContext: isSingleAlbumContext
            )
        }

        private func movementText(_ name: String, number: Int?) -> String {
            guard let number, !name.isEmpty else { return name }
            return "\(romanNumeral(number)). \(movementName(name, besideNumber: number))"
        }

        private func formattedValue(for colID: String, track: Track, displayIndex: Int) -> String {
            if colID.hasPrefix("virtual:") {
                let key = String(colID.dropFirst("virtual:".count))
                if let def = virtualTagByKey[key] {
                    return VirtualTagEngine.shared.evaluate(definition: def, for: track)
                }
                return ""
            }
            switch colID {
            case "trackNumber":
                return TrackNumberColumnPolicy.formattedTrackNumber(
                    for: track,
                    displayIndex: displayIndex,
                    useAlbumTrackNumbers: shouldUseAlbumTrackNumbers
                )
            case "title":
                if let badge = ResumePlaybackHelper.formattedRemainingBadge(
                    durationSeconds: track.effectiveDurationSeconds,
                    resumePositionSeconds: track.resumePositionSeconds,
                    thresholdMinutes: appState.preferences.resumeThresholdMinutes
                ) {
                    return "\(track.displayTitle)  \(badge)"
                }
                return track.displayTitle
            case "artist": return track.artistDisplay
            case "album": return track.album
            case "albumArtist": return track.albumArtistDisplay
            case "genre": return track.genres.isEmpty ? "" : track.genres.joined(separator: " · ")
            case "year": return track.year.map(String.init) ?? ""
            case "duration": return SonoKeepFormatters.duration(track.effectiveDurationSeconds)
            case "format": return track.formatBadge
            case "playCount": return track.playCount > 0 ? "\(track.playCount)" : ""
            case "composer": return track.composerDisplay
            case "work": return track.work ?? ""
            case "movement": return movementText(track.movement ?? "", number: track.movementNumber)
            case "conductor": return track.conductorDisplay
            case "bitrate": return track.bitrateKbps > 0 ? "\(track.bitrateKbps) kbps" : ""
            case "sampleRate": return SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)
            case "replayGain": return SonoKeepFormatters.replayGain(track.replayGainTrackDb ?? track.replayGainAlbumDb)
            case "dynamicRange": return track.dynamicRangeDR.map { "DR\($0)" } ?? ""
            case "dateAdded": return SonoKeepFormatters.dateShort(track.dateAdded)
            default: return ""
            }
        }
    }
}

private final class NotificationObserverToken {
    private let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) {
        self.token = token
    }
    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

/// Fills a submenu the first time it opens, so the right-click itself never waits for its contents.
@MainActor
private final class LazySubmenu: NSObject, NSMenuDelegate {
    private let fill: @MainActor (NSMenu) -> Void

    init(fill: @escaping @MainActor (NSMenu) -> Void) {
        self.fill = fill
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.items.isEmpty else { return }
        fill(menu)
    }

    // Without this, any key press while the menu is open would fill the submenu to look for shortcuts.
    func menuHasKeyEquivalent(
        _ menu: NSMenu,
        for event: NSEvent,
        target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        false
    }
}

private final class MenuActionBox: NSObject {
    let action: @MainActor () -> Void
    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }
}

/// Native inline 5-star rating row embedded directly inside track context menus (zero nested submenu).
@MainActor
private final class MenuStarRatingView: NSView {
    private let currentRating: Int
    private let ratingGlyph: StudioRatingGlyph
    private let hoverAccent: NSColor
    private let onSelectRating: @MainActor (Int) -> Void
    private var hoveredRating: Int?
    private var isHoveringClear: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    private let labelOriginX: CGFloat = 32
    private let starsStartX: CGFloat = 86
    private let starSlotWidth: CGFloat = 20
    private let clearOriginX: CGFloat = 192
    private let clearWidth: CGFloat = 20

    init(
        currentRating: Int,
        ratingGlyph: StudioRatingGlyph = .stars,
        hoverAccent: NSColor = .controlAccentColor,
        onSelectRating: @escaping @MainActor (Int) -> Void
    ) {
        self.currentRating = max(0, min(100, currentRating))
        self.ratingGlyph = ratingGlyph
        self.hoverAccent = hoverAccent
        self.onSelectRating = onSelectRating
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 28))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Rating"))
        setAccessibilityValue(HalfStarRating.spokenAccessibilityValue(for: self.currentRating))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func accessibilityChildren() -> [Any]? {
        var elements: [NSAccessibilityElement] = []
        for halfStep in 1...10 {
            let ratingPoints = halfStep * 10
            let halfWidth = starSlotWidth * 0.5
            let slotRect = NSRect(
                x: starsStartX + CGFloat(halfStep - 1) * halfWidth,
                y: 2,
                width: halfWidth,
                height: bounds.height - 4
            )
            let screenRect = window.map { $0.convertToScreen(convert(slotRect, to: nil)) } ?? slotRect
            let element = MenuStarAccessibilityElement(
                parent: self,
                frameInScreen: screenRect,
                label: String(localized: "Rate \(HalfStarRating.compactLabel(for: ratingPoints)) stars"),
                onPress: { [weak self] in
                    guard let self else { return }
                    let nextRating = HalfStarRating.toggled(current: self.currentRating, target: ratingPoints)
                    self.onSelectRating(nextRating)
                    self.enclosingMenuItem?.menu?.cancelTracking()
                }
            )
            elements.append(element)
        }
        if currentRating > 0 {
            let clearRect = NSRect(x: clearOriginX, y: 2, width: clearWidth, height: bounds.height - 4)
            let screenRect = window.map { $0.convertToScreen(convert(clearRect, to: nil)) } ?? clearRect
            let clearElement = MenuStarAccessibilityElement(
                parent: self,
                frameInScreen: screenRect,
                label: String(localized: "Clear Rating"),
                onPress: { [weak self] in
                    guard let self else { return }
                    self.onSelectRating(0)
                    self.enclosingMenuItem?.menu?.cancelTracking()
                }
            )
            elements.append(clearElement)
        }
        return elements
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Align "Rating" label cleanly with sibling menu item titles
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor
        ]
        let labelStr = NSAttributedString(string: String(localized: "Rating"), attributes: labelAttrs)
        let labelSize = labelStr.size()
        labelStr.draw(at: NSPoint(x: labelOriginX, y: (bounds.height - labelSize.height) * 0.5))

        let displayRating = hoveredRating ?? currentRating
        let activeFillColor: NSColor = hoveredRating != nil ? hoverAccent : .labelColor
        let emptyColor: NSColor = .tertiaryLabelColor

        for index in 1...5 {
            let state = HalfStarRating.starFillState(for: displayRating, starIndex: index)
            guard let img = StarRatingCellView.makeRatingGlyphImage(
                glyph: ratingGlyph,
                starIndex: index,
                fillState: state,
                pointSize: 12.5,
                weight: .medium,
                fillColor: activeFillColor,
                emptyColor: emptyColor
            ) else { continue }
            let slotX = starsStartX + CGFloat(index - 1) * starSlotWidth
            let drawRect = NSRect(
                x: slotX + (starSlotWidth - img.size.width) * 0.5,
                y: (bounds.height - img.size.height) * 0.5,
                width: img.size.width,
                height: img.size.height
            )
            img.draw(in: drawRect)
        }

        if currentRating > 0,
           let xBase = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Clear Rating"))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)) {
            let xImg = tintedSymbol(xBase, color: isHoveringClear ? .labelColor : .tertiaryLabelColor)
            let drawRect = NSRect(
                x: clearOriginX + (clearWidth - xImg.size.width) * 0.5,
                y: (bounds.height - xImg.size.height) * 0.5,
                width: xImg.size.width,
                height: xImg.size.height
            )
            xImg.draw(in: drawRect)
        }
    }

    private func tintedSymbol(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = NSImage(size: image.size)
        copy.lockFocus()
        color.set()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        rect.fill(using: .sourceAtop)
        copy.unlockFocus()
        copy.isTemplate = false
        return copy
    }

    private func hitTarget(at point: NSPoint) -> (rating: Int?, isClear: Bool) {
        if currentRating > 0 && point.x >= clearOriginX - 2 && point.x <= clearOriginX + clearWidth + 4 {
            return (nil, true)
        }
        let relX = point.x - starsStartX
        let totalW = starSlotWidth * 5
        if relX >= -4 && relX <= totalW + 4 {
            let fraction = Double(relX / totalW)
            return (HalfStarRating.rating(forNormalizedX: fraction), false)
        }
        return (nil, false)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let target = hitTarget(at: pt)
        if hoveredRating != target.rating || isHoveringClear != target.isClear {
            hoveredRating = target.rating
            isHoveringClear = target.isClear
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredRating != nil || isHoveringClear {
            hoveredRating = nil
            isHoveringClear = false
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let target = hitTarget(at: pt)
        if target.isClear {
            onSelectRating(0)
            enclosingMenuItem?.menu?.cancelTracking()
            return
        }
        if let rating = target.rating {
            let nextRating = HalfStarRating.toggled(current: currentRating, target: rating)
            onSelectRating(nextRating)
            enclosingMenuItem?.menu?.cancelTracking()
        }
    }
}

@MainActor
private final class MenuStarAccessibilityElement: NSAccessibilityElement {
    private let onPress: @MainActor () -> Void

    init(parent: NSView, frameInScreen: NSRect, label: String, onPress: @escaping @MainActor () -> Void) {
        self.onPress = onPress
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityFrame(frameInScreen)
    }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}

// MARK: - Track Number Column Policy

public enum TrackNumberColumnPolicy {
    /// Early-exit check: returns true iff tracks is non-empty, the first track has a non-empty trimmed album,
    /// and every track in the list matches that album case-insensitively.
    public static func isSingleAlbum(tracks: [Track]) -> Bool {
        isSingleAlbum(tracks.lazy.map(\.album))
    }

    static func isSingleAlbum(_ albums: some Collection<String>) -> Bool {
        guard let first = albums.first else { return false }
        let baseline = first.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseline.isEmpty else { return false }
        for album in albums.dropFirst() {
            let candidate = album.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.caseInsensitiveCompare(baseline) != .orderedSame {
                return false
            }
        }
        return true
    }

    public static func shouldUseAlbumTrackNumbers(
        groupByField: String?,
        destination: SidebarDestination,
        sortField: String,
        isSingleAlbumContext: Bool
    ) -> Bool {
        if let group = groupByField, !group.isEmpty {
            return group == "album"
        }
        switch destination {
        case .manualPlaylist, .recentlyAdded:
            return false
        default:
            return isSingleAlbumContext && (sortField == "album" || sortField == "trackNumber")
        }
    }

    public static func formattedTrackNumber(
        for track: Track,
        displayIndex: Int,
        useAlbumTrackNumbers: Bool
    ) -> String {
        formattedTrackNumber(
            track.trackNumber, disc: track.discNumber, of: track.discTotal,
            displayIndex: displayIndex, useAlbumTrackNumbers: useAlbumTrackNumbers
        )
    }

    static func formattedTrackNumber(
        _ number: Int?, disc: Int?, of discTotal: Int?, displayIndex: Int, useAlbumTrackNumbers: Bool
    ) -> String {
        if useAlbumTrackNumbers, let tn = number {
            if let dn = disc, (discTotal ?? 1) > 1 || dn > 1 {
                return "\(dn)-\(tn)"
            }
            return "\(tn)"
        }
        return "\(displayIndex)"
    }
}

fileprivate extension SKTokens.Palette {
    func tableFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if resolvedCustomFonts.body.isCustom {
            return bodyNSFont(size: size, bold: weight == .semibold || weight == .bold)
        }
        let design: NSFontDescriptor.SystemDesign
        switch resolved?.typography {
        case .editorialSerif: design = .serif
        case .technicalMono: design = .monospaced
        case .rounded: design = .rounded
        default: design = .default
        }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}
