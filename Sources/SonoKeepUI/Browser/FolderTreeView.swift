import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

public struct FolderTreeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var pageWidth: CGFloat = 0

    internal final class FolderOutlineNode: Sendable {
        let id: String
        let name: String
        let path: String
        let trackCount: Int
        let isOffline: Bool
        let children: [FolderOutlineNode]

        init(from node: FolderTreeNode) {
            self.id = node.path
            self.name = node.name
            self.path = node.path
            self.trackCount = node.trackCount
            self.isOffline = node.isOffline
            self.children = node.children.map(FolderOutlineNode.init(from:))
        }

        init(
            name: String,
            path: String,
            trackCount: Int,
            isOffline: Bool,
            children: [FolderOutlineNode]
        ) {
            self.id = path
            self.name = name
            self.path = path
            self.trackCount = trackCount
            self.isOffline = isOffline
            self.children = children
        }
    }

    internal struct IndexedOutlineTree: Sendable {
        let roots: [FolderOutlineNode]
        let nodesByPath: [String: FolderOutlineNode]
        let parentByPath: [String: String]

        static let empty = IndexedOutlineTree(roots: [], nodesByPath: [:], parentByPath: [:])

        nonisolated static func build(from roots: [FolderOutlineNode]) -> IndexedOutlineTree {
            var nodesByPath: [String: FolderOutlineNode] = [:]
            var parentByPath: [String: String] = [:]
            func visit(_ node: FolderOutlineNode, parentPath: String?) {
                nodesByPath[node.path] = node
                if let parentPath {
                    parentByPath[node.path] = parentPath
                }
                for child in node.children {
                    visit(child, parentPath: node.path)
                }
            }
            for root in roots {
                visit(root, parentPath: nil)
            }
            return IndexedOutlineTree(roots: roots, nodesByPath: nodesByPath, parentByPath: parentByPath)
        }
    }

    private struct TreeBuildKey: Equatable {
        let token: TrackCollectionToken
        let sourcesCount: Int
    }

    private struct FolderTracksKey: Equatable {
        let token: TrackCollectionToken
        let path: String?
        let includeSubfolders: Bool
    }

    @State private var folderFilter: String = ""
    @State private var selectedFolderPath: String?
    @State private var includeSubfolders: Bool = true
    @State private var hasLoadedOnce: Bool = false

    @State private var baseTree: IndexedOutlineTree = .empty
    @State private var filteredTree: IndexedOutlineTree = .empty
    @State private var outlineRevision: Int = 0
    @State private var activeFolderTracks: [Track] = []
    @State private var activeFolderTracksRevision: Int = 0
    @State private var activeFolderDuration: Double = 0
    @State private var filterTask: Task<Void, Never>?
    @State private var treeTask: Task<Void, Never>?
    @State private var playTask: Task<Void, Never>?
    @State private var lastBuiltTreeKey: TreeBuildKey?
    @State private var inFlightTreeKey: TreeBuildKey?
    @State private var lastLoadedTracksKey: FolderTracksKey?
    @State private var inFlightTracksKey: FolderTracksKey?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    private var treeBuildKey: TreeBuildKey {
        TreeBuildKey(token: tracksToken, sourcesCount: appState.sources.count)
    }

    private var resolvedActivePath: String? {
        if let sel = selectedFolderPath, filteredTree.nodesByPath[sel] != nil {
            return sel
        }
        return filteredTree.roots.first?.path
    }

    private var folderTracksKey: FolderTracksKey {
        FolderTracksKey(
            token: tracksToken,
            path: resolvedActivePath,
            includeSubfolders: includeSubfolders
        )
    }

    public var body: some View {
        let activePath = resolvedActivePath
        let isFilterActive = !folderFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        ListAndSongs {
            // Left Pane: Folder Outline Tree
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryInk)
                        .accessibilityHidden(true)
                    TextField("Filter folders…", text: $folderFilter)
                        .textFieldStyle(.plain)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    if !folderFilter.isEmpty {
                        Button { folderFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear folder filter")
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth()))
                .padding(8)
                .background(palette.background)

                Divider()

                if !hasLoadedOnce || (filteredTree.roots.isEmpty && appState.isHydratingLargeLibrary) {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading folders…")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .shownAfterAMoment()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.surface)
                } else if filteredTree.roots.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: isFilterActive ? "magnifyingglass" : "folder")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(isFilterActive || appState.searchHidesAllSongs ? "No Matching Folders" : "No Folders Indexed")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                        if isFilterActive {
                            Button("Clear Filter") {
                                folderFilter = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.surface)
                } else {
                    FolderOutlineViewRepresentable(
                        tree: filteredTree,
                        treeRevision: outlineRevision,
                        selectedPath: activePath,
                        isFilterActive: isFilterActive,
                        palette: palette,
                        textSize: textSize,
                        onSelectPath: { newPath in
                            selectedFolderPath = newPath
                        },
                        onPlayFolder: { path in
                            collectFolderTracksAsync(in: path) { t in
                                playTracksGuarded(t)
                            }
                        },
                        onPlayNext: { path in
                            collectFolderTracksAsync(in: path) { t in
                                appState.playNext(t)
                            }
                        },
                        onQueueFolder: { path in
                            collectFolderTracksAsync(in: path) { t in
                                appState.appendToQueue(t)
                            }
                        },
                        onRevealInFinder: { path in
                            FinderIntegration.revealInFinder(urls: [URL(fileURLWithPath: path)])
                        },
                        onOpenInTagWorkbench: { path in
                            collectFolderTracksAsync(in: path) { t in
                                appState.selectedTrackIDs = Set(t.map(\.id))
                                appState.destination = .tagWorkbench
                            }
                        }
                    )
                }
            }
            .modifier(ListPaneWidth(page: pageWidth, ideal: 280, most: 400))
        } songs: {
            // Right Pane: Folder Track List
            if let activePath {
                let folderURL = URL(fileURLWithPath: activePath)
                let activeNodeIsOffline = filteredTree.nodesByPath[activePath]?.isOffline ?? false

                VStack(spacing: 0) {
                    folderDetailHeader(
                        activePath: activePath,
                        folderURL: folderURL,
                        isOffline: activeNodeIsOffline
                    )

                    Divider()
                    TrackTableView(tracks: activeFolderTracks, customTracksRevision: activeFolderTracksRevision)
                }
                // With a width of its own, the headers cannot push the page out of a small window. With the right panel open,
                // the system asks for about 200 points more than the panes need, so list and songs together may ask for 350.
                .frame(minWidth: 180, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if !hasLoadedOnce || appState.isHydratingLargeLibrary {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Loading folders…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .shownAfterAMoment()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else if appState.searchHidesAllSongs {
                NothingFoundView().background(palette.background)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: isFilterActive ? "magnifyingglass" : "folder")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text(isFilterActive ? "No Matching Folders" : "Select a Folder")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    if isFilterActive {
                        Button("Clear Filter") {
                            folderFilter = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onAppear {
            if let pending = appState.pendingFolderPath {
                selectedFolderPath = pending
                appState.pendingFolderPath = nil
            }
            rebuildFolderTree()
            rebuildActiveFolderTracks()
        }
        .task {
            if appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 {
                await appState.ensureAllTracksHydratedIfNeeded()
                guard !Task.isCancelled else { return }
                rebuildFolderTree()
                rebuildActiveFolderTracks()
            }
        }
        .onChange(of: appState.pendingFolderPath) { _, newPath in
            if let newPath {
                selectedFolderPath = newPath
                appState.pendingFolderPath = nil
                if filteredTree.nodesByPath[newPath] == nil,
                   baseTree.nodesByPath[newPath] != nil {
                    folderFilter = ""
                }
            }
        }
        .onChange(of: treeBuildKey) { _, _ in
            rebuildFolderTree()
        }
        .onChange(of: appState.isListReady) { _, _ in
            rebuildFolderTree()
        }
        .onChange(of: folderFilter) { _, _ in
            applyFolderFilter()
        }
        .onChange(of: folderTracksKey) { _, _ in
            rebuildActiveFolderTracks()
        }
        .onDisappear {
            LongLists.letGo(activeFolderTracks)
            if baseTree.nodesByPath.count > 200 {
                LongLists.letGo(baseTree)
            }
            if filteredTree.nodesByPath.count > 200 {
                LongLists.letGo(filteredTree)
            }
            filterTask?.cancel()
            filterTask = nil
            inFlightTracksKey = nil
            treeTask?.cancel()
            treeTask = nil
            inFlightTreeKey = nil
            playTask?.cancel()
            playTask = nil
        }
    }

    private func playTracksGuarded(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        playTask?.cancel()
        playTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await appState.playTracks(tracks)
        }
    }

    private func folderDetailHeader(activePath: String, folderURL: URL, isOffline: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                folderTitleBlock(activePath: activePath, folderURL: folderURL, isOffline: isOffline)
                Spacer(minLength: 8)
                folderActionsBlock(folderURL: folderURL, isOffline: isOffline)
            }
            VStack(alignment: .leading, spacing: 6) {
                folderTitleBlock(activePath: activePath, folderURL: folderURL, isOffline: isOffline)
                folderActionsBlock(folderURL: folderURL, isOffline: isOffline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                folderTitleBlock(activePath: activePath, folderURL: folderURL, isOffline: isOffline)
                folderTotals
                folderButtons(folderURL: folderURL, isOffline: isOffline).labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.background)
        .measuredOnce()
    }

    private func folderTitleBlock(activePath: String, folderURL: URL, isOffline: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isOffline ? "externaldrive.badge.xmark" : "folder")
                .font(.system(size: 15))
                .foregroundStyle(palette.secondaryInk)

            VStack(alignment: .leading, spacing: 1) {
                Text(folderURL.lastPathComponent.isEmpty ? activePath : folderURL.lastPathComponent)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(activePath)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func folderActionsBlock(folderURL: URL, isOffline: Bool) -> some View {
        HStack(spacing: 8) {
            folderTotals
            folderButtons(folderURL: folderURL, isOffline: isOffline)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var folderTotals: some View {
        Text("\(countText(activeFolderTracks.count, "track")) · \(SonoKeepFormatters.longDuration(activeFolderDuration))")
            .font(SKTokens.captionFont(textSize).monospacedDigit())
            .foregroundStyle(palette.secondaryInk)
            .lineLimit(1)
    }

    private func folderButtons(folderURL: URL, isOffline: Bool) -> some View {
        HStack(spacing: 8) {
            Toggle("Subfolders", isOn: $includeSubfolders)
                .accentCheckbox()
                .controlSize(.small)
                .font(SKTokens.captionFont(textSize))

            Button {
                playTracksGuarded(activeFolderTracks)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .help("Play")
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)
            .disabled(activeFolderTracks.isEmpty)

            Button {
                FinderIntegration.revealInFinder(urls: [folderURL])
            } label: {
                Label("Reveal in Finder", systemImage: "arrow.up.forward.app")
            }
            .help("Reveal in Finder")
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isOffline)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Cached Tree & Track Filtering

    private func rebuildFolderTree() {
        // Until the list belongs to this page, it can still be that of a playlist, or empty.
        guard appState.isListReady else { return }

        let key = treeBuildKey
        if hasLoadedOnce, lastBuiltTreeKey == key { return }
        if treeTask != nil, inFlightTreeKey == key { return }

        treeTask?.cancel()
        treeTask = nil

        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            let roots = appState.folderTree.map(FolderOutlineNode.init(from:))
            let built = IndexedOutlineTree.build(from: roots)
            let oldBase = baseTree
            baseTree = built
            if oldBase.nodesByPath.count > 200 { LongLists.letGo(oldBase) }
            hasLoadedOnce = true
            lastBuiltTreeKey = key
            inFlightTreeKey = nil
            applyFolderFilter()
            return
        }

        let sources = appState.sources
        inFlightTreeKey = key
        treeTask = Task.detached(priority: .userInitiated) {
            let roots = LibraryDatabase.buildFolderTree(from: tracks, sources: sources).map(FolderOutlineNode.init(from:))
            let built = IndexedOutlineTree.build(from: roots)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                let oldBase = baseTree
                baseTree = built
                if oldBase.nodesByPath.count > 200 { LongLists.letGo(oldBase) }
                hasLoadedOnce = true
                lastBuiltTreeKey = key
                inFlightTreeKey = nil
                treeTask = nil
                applyFolderFilter()
                rebuildActiveFolderTracks()
            }
        }
    }

    private func applyFolderFilter() {
        let needle = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldFiltered = filteredTree
        if needle.isEmpty {
            filteredTree = baseTree
        } else {
            let roots = baseTree.roots.compactMap { Self.filterTree($0, matching: needle) }
            filteredTree = IndexedOutlineTree.build(from: roots)
        }
        if oldFiltered.nodesByPath.count > 200, oldFiltered.roots.first !== baseTree.roots.first {
            LongLists.letGo(oldFiltered)
        }
        outlineRevision &+= 1
        // A chosen folder that a filter or a search hides stays chosen, and comes back with the next change of the list.
        // Until then `resolvedActivePath` shows the first folder there is.
    }

    private nonisolated static func filterTree(_ node: FolderOutlineNode, matching needle: String) -> FolderOutlineNode? {
        let matchesSelf = node.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil ||
            node.path.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        let filteredChildren = node.children.compactMap { filterTree($0, matching: needle) }
        if matchesSelf {
            return node
        }
        if !filteredChildren.isEmpty {
            return FolderOutlineNode(
                name: node.name,
                path: node.path,
                trackCount: node.trackCount,
                isOffline: node.isOffline,
                children: filteredChildren
            )
        }
        return nil
    }

    private func rebuildActiveFolderTracks() {
        let key = folderTracksKey
        if lastLoadedTracksKey == key { return }
        if filterTask != nil, inFlightTracksKey == key { return }

        filterTask?.cancel()
        filterTask = nil

        guard let path = key.path else {
            LongLists.letGo(activeFolderTracks)
            activeFolderTracks = []
            activeFolderTracksRevision &+= 1
            activeFolderDuration = 0
            lastLoadedTracksKey = key
            inFlightTracksKey = nil
            return
        }

        let tracks = appState.displayedTracks
        let recursive = key.includeSubfolders

        if tracks.count <= 4_000 {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            activeFolderTracks = matched
            activeFolderTracksRevision &+= 1
            activeFolderDuration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            lastLoadedTracksKey = key
            inFlightTracksKey = nil
            return
        }

        inFlightTracksKey = key
        filterTask = Task.detached(priority: .userInitiated) {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            let duration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                LongLists.letGo(activeFolderTracks)
                activeFolderTracks = matched
                activeFolderTracksRevision &+= 1
                activeFolderDuration = duration
                lastLoadedTracksKey = key
                inFlightTracksKey = nil
                filterTask = nil
            }
        }
    }

    private func collectFolderTracksAsync(in path: String, completion: @escaping @MainActor ([Track]) -> Void) {
        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            completion(Self.collectTracks(in: path, recursive: true, from: tracks))
            return
        }
        Task.detached(priority: .userInitiated) {
            let matched = Self.collectTracks(in: path, recursive: true, from: tracks)
            await MainActor.run {
                completion(matched)
            }
        }
    }

    private nonisolated static func normalizedDirectorySubstring(of filePath: String) -> Substring? {
        guard filePath.utf8.first == 0x2F, filePath.utf8.last != 0x2F else { return nil }
        guard !filePath.contains("//"),
              !filePath.contains("/./"),
              !filePath.contains("/../"),
              !filePath.hasSuffix("/."),
              !filePath.hasSuffix("/..") else {
            return nil
        }
        guard let cut = filePath.utf8.lastIndex(of: 0x2F) else { return nil }
        if cut == filePath.startIndex {
            return filePath[...cut]
        }
        return filePath[..<cut]
    }

    internal nonisolated static func collectTracks(in folderPath: String, recursive: Bool, from tracks: [Track]) -> [Track] {
        let normalizedRoot: String
        if folderPath.count > 1 && folderPath.hasSuffix("/") {
            normalizedRoot = String(folderPath.dropLast())
        } else {
            normalizedRoot = folderPath
        }
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"

        var matched: [Track] = []
        matched.reserveCapacity(min(tracks.count, 512))
        var allMatched = true

        for track in tracks {
            let isMatch: Bool
            if let fastDir = normalizedDirectorySubstring(of: track.filePath) {
                if recursive {
                    isMatch = (fastDir == normalizedRoot) || fastDir.hasPrefix(prefix)
                } else {
                    isMatch = (fastDir == normalizedRoot)
                }
            } else {
                let dir = track.directoryPath
                let normDir = (dir.count > 1 && dir.hasSuffix("/")) ? String(dir.dropLast()) : dir
                if recursive {
                    isMatch = (normDir == normalizedRoot) || normDir.hasPrefix(prefix)
                } else {
                    isMatch = (normDir == normalizedRoot)
                }
            }
            if isMatch {
                matched.append(track)
            } else {
                allMatched = false
            }
        }

        // Reuse the input array directly when every track matched (zero 50k copy/dealloc churn).
        return allMatched ? tracks : matched
    }
}

// MARK: - Virtualized AppKit NSOutlineView for Large Folder Trees

private struct FolderOutlineViewRepresentable: NSViewRepresentable {
    let tree: FolderTreeView.IndexedOutlineTree
    let treeRevision: Int
    let selectedPath: String?
    let isFilterActive: Bool
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectPath: (String?) -> Void
    let onPlayFolder: (String) -> Void
    let onPlayNext: (String) -> Void
    let onQueueFolder: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onOpenInTagWorkbench: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.surfaceNSColor

        let outlineView = FolderNSOutlineView()
        outlineView.style = .inset
        outlineView.headerView = nil
        outlineView.floatsGroupRows = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.selectionHighlightStyle = .regular
        outlineView.indentationPerLevel = 14
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.backgroundColor = palette.surfaceNSColor
        outlineView.setAccessibilityLabel(String(localized: "Folders"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        column.minWidth = 80
        column.maxWidth = 10_000
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        outlineView.menu = menu

        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        context.coordinator.outlineView = outlineView

        scrollView.documentView = outlineView
        context.coordinator.apply(self, scrollView: scrollView, outlineView: outlineView, isInitial: true)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let outlineView = nsView.documentView as? FolderNSOutlineView else { return }
        context.coordinator.apply(self, scrollView: nsView, outlineView: outlineView, isInitial: false)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        if let outlineView = nsView.documentView as? NSOutlineView {
            outlineView.dataSource = nil
            outlineView.delegate = nil
            outlineView.menu = nil
        }
        if coordinator.tree.nodesByPath.count > 200 {
            LongLists.letGo(coordinator.tree)
        }
        coordinator.tree = .empty
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        var parent: FolderOutlineViewRepresentable
        var tree: FolderTreeView.IndexedOutlineTree = .empty
        weak var outlineView: FolderNSOutlineView?

        private var lastTreeRevision: Int = -1
        private var lastPalette: SKTokens.Palette?
        private var lastTextSize: SKTextSize?
        private var lastSelectedPath: String?
        private var isSyncingSelection = false
        private var expandedPaths: Set<String> = []
        private var menuTargetNode: FolderTreeView.FolderOutlineNode?

        private var bodyFont: NSFont = NSFont.systemFont(ofSize: 13)
        private var countFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        private var folderIcon: NSImage?
        private var offlineIcon: NSImage?

        init(parent: FolderOutlineViewRepresentable) {
            self.parent = parent
            super.init()
            rebuildFontsAndIcons(palette: parent.palette, textSize: parent.textSize)
        }

        private func rebuildFontsAndIcons(palette: SKTokens.Palette, textSize: SKTextSize) {
            let bodyPt = CGFloat(textSize.bodyFontSize)
            let captionPt = CGFloat(textSize.captionFontSize)
            bodyFont = palette.folderListFont(size: bodyPt, weight: .regular)
            countFont = palette.folderCountFont(size: captionPt)
            let symConfig = NSImage.SymbolConfiguration(pointSize: bodyPt, weight: .regular)
            folderIcon = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?
                .withSymbolConfiguration(symConfig)
            offlineIcon = NSImage(systemSymbolName: "externaldrive.badge.xmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(symConfig)
        }

        private func computedRowHeight() -> CGFloat {
            let lineHeight = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading)
            return max(22, lineHeight + 6)
        }

        func apply(
            _ newParent: FolderOutlineViewRepresentable,
            scrollView: NSScrollView,
            outlineView: FolderNSOutlineView,
            isInitial: Bool
        ) {
            self.parent = newParent

            let paletteChanged = (lastPalette != newParent.palette)
            let textSizeChanged = (lastTextSize != newParent.textSize)
            let treeChanged = (newParent.treeRevision != lastTreeRevision) || isInitial

            if isInitial || paletteChanged || textSizeChanged {
                rebuildFontsAndIcons(palette: newParent.palette, textSize: newParent.textSize)
                let bg = newParent.palette.surfaceNSColor
                if scrollView.backgroundColor != bg {
                    scrollView.backgroundColor = bg
                }
                if outlineView.backgroundColor != bg {
                    outlineView.backgroundColor = bg
                }
                let targetHeight = computedRowHeight()
                if abs(outlineView.rowHeight - targetHeight) > 0.5 {
                    outlineView.rowHeight = targetHeight
                }
                lastPalette = newParent.palette
                lastTextSize = newParent.textSize
            }

            if treeChanged {
                let oldTree = self.tree
                self.tree = newParent.tree
                if oldTree.nodesByPath.count > 200, oldTree.roots.first !== newParent.tree.roots.first {
                    LongLists.letGo(oldTree)
                }
                lastTreeRevision = newParent.treeRevision

                isSyncingSelection = true
                outlineView.reloadData()
                restoreExpansionState(on: outlineView, expandAllMatching: newParent.isFilterActive)
                syncSelection(to: newParent.selectedPath, on: outlineView)
                isSyncingSelection = false
                lastSelectedPath = newParent.selectedPath
                return
            }

            if paletteChanged || textSizeChanged {
                refreshVisibleRows(on: outlineView)
            }

            if newParent.selectedPath != lastSelectedPath {
                isSyncingSelection = true
                syncSelection(to: newParent.selectedPath, on: outlineView)
                isSyncingSelection = false
                lastSelectedPath = newParent.selectedPath
            }
        }

        private func restoreExpansionState(on outlineView: NSOutlineView, expandAllMatching: Bool) {
            if expandAllMatching {
                // Only expand ancestor folders that hold filtered descendants, bounded to avoid slow expansion on huge filters.
                var expandedCount = 0
                func expandFiltered(_ node: FolderTreeView.FolderOutlineNode) {
                    guard !node.children.isEmpty, expandedCount < 120 else { return }
                    outlineView.expandItem(node)
                    expandedCount += 1
                    for child in node.children {
                        expandFiltered(child)
                    }
                }
                for root in tree.roots {
                    expandFiltered(root)
                }
                return
            }

            guard !expandedPaths.isEmpty else { return }
            func expandRemembered(_ node: FolderTreeView.FolderOutlineNode) {
                if expandedPaths.contains(node.path) {
                    outlineView.expandItem(node)
                    for child in node.children {
                        expandRemembered(child)
                    }
                }
            }
            for root in tree.roots {
                expandRemembered(root)
            }
        }

        private func syncSelection(to path: String?, on outlineView: NSOutlineView) {
            guard let path, let target = tree.nodesByPath[path] else {
                if outlineView.selectedRow != -1 {
                    outlineView.deselectAll(nil)
                }
                return
            }
            var row = outlineView.row(forItem: target)
            if row < 0 {
                // Expand ancestors so a programmatically selected nested folder (e.g. Show in Folder View) becomes visible.
                var ancestors: [FolderTreeView.FolderOutlineNode] = []
                var cursor = tree.parentByPath[path]
                while let parentPath = cursor, let parentNode = tree.nodesByPath[parentPath] {
                    ancestors.append(parentNode)
                    cursor = tree.parentByPath[parentPath]
                }
                for ancestor in ancestors.reversed() {
                    outlineView.expandItem(ancestor)
                    expandedPaths.insert(ancestor.path)
                }
                row = outlineView.row(forItem: target)
            }
            if row >= 0 {
                if outlineView.selectedRow != row {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
            }
        }

        private func refreshVisibleRows(on outlineView: NSOutlineView) {
            let palette = parent.palette
            outlineView.enumerateAvailableRowViews { rowView, row in
                if let customRow = rowView as? FolderOutlineRowView {
                    customRow.palette = palette
                }
                if let cell = rowView.view(atColumn: 0) as? FolderOutlineCellView,
                   let node = outlineView.item(atRow: row) as? FolderTreeView.FolderOutlineNode {
                    cell.configure(
                        node: node,
                        icon: node.isOffline ? self.offlineIcon : self.folderIcon,
                        bodyFont: self.bodyFont,
                        countFont: self.countFont,
                        palette: palette
                    )
                }
            }
        }

        // MARK: NSOutlineViewDataSource

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? FolderTreeView.FolderOutlineNode else {
                return tree.roots.count
            }
            return node.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? FolderTreeView.FolderOutlineNode else {
                return tree.roots[index]
            }
            return node.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? FolderTreeView.FolderOutlineNode else { return false }
            return !node.children.isEmpty
        }

        // MARK: NSOutlineViewDelegate

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("FolderOutlineRow")
            let rowView = (outlineView.makeView(withIdentifier: id, owner: nil) as? FolderOutlineRowView) ?? {
                let rv = FolderOutlineRowView()
                rv.identifier = id
                return rv
            }()
            rowView.palette = parent.palette
            return rowView
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FolderTreeView.FolderOutlineNode else { return nil }
            let id = NSUserInterfaceItemIdentifier("FolderOutlineCell")
            let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? FolderOutlineCellView) ?? {
                let c = FolderOutlineCellView()
                c.identifier = id
                return c
            }()
            cell.configure(
                node: node,
                icon: node.isOffline ? offlineIcon : folderIcon,
                bodyFont: bodyFont,
                countFont: countFont,
                palette: parent.palette
            )
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let outlineView else { return }
            let row = outlineView.selectedRow
            let path = (row >= 0 ? (outlineView.item(atRow: row) as? FolderTreeView.FolderOutlineNode)?.path : nil)
            lastSelectedPath = path
            parent.onSelectPath(path)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !isSyncingSelection,
                  let node = notification.userInfo?["NSObject"] as? FolderTreeView.FolderOutlineNode else { return }
            expandedPaths.insert(node.path)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !isSyncingSelection,
                  let node = notification.userInfo?["NSObject"] as? FolderTreeView.FolderOutlineNode else { return }
            expandedPaths.remove(node.path)
        }

        // MARK: NSMenuDelegate

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menuTargetNode = nil
            guard let outlineView else { return }
            let targetRow: Int
            if outlineView.clickedRow >= 0 {
                targetRow = outlineView.clickedRow
            } else if outlineView.contextMenuRow >= 0 {
                targetRow = outlineView.contextMenuRow
            } else {
                targetRow = outlineView.selectedRow
            }
            outlineView.contextMenuRow = -1
            guard targetRow >= 0,
                  let node = outlineView.item(atRow: targetRow) as? FolderTreeView.FolderOutlineNode else {
                return
            }
            menuTargetNode = node

            let playItem = NSMenuItem(
                title: String(localized: "Play Folder"),
                action: #selector(menuPlayFolder),
                keyEquivalent: ""
            )
            playItem.target = self
            menu.addItem(playItem)

            let playNextItem = NSMenuItem(
                title: String(localized: "Play Next"),
                action: #selector(menuPlayNext),
                keyEquivalent: ""
            )
            playNextItem.target = self
            menu.addItem(playNextItem)

            let queueItem = NSMenuItem(
                title: String(localized: "Add Folder to Queue"),
                action: #selector(menuQueueFolder),
                keyEquivalent: ""
            )
            queueItem.target = self
            menu.addItem(queueItem)

            menu.addItem(.separator())

            let revealItem = NSMenuItem(
                title: String(localized: "Reveal in Finder"),
                action: #selector(menuRevealInFinder),
                keyEquivalent: ""
            )
            revealItem.target = self
            revealItem.isEnabled = !node.isOffline
            menu.addItem(revealItem)

            let workbenchItem = NSMenuItem(
                title: String(localized: "Open Folder Tracks in Tag Workbench"),
                action: #selector(menuOpenInTagWorkbench),
                keyEquivalent: ""
            )
            workbenchItem.target = self
            menu.addItem(workbenchItem)
        }

        @objc private func menuPlayFolder() {
            guard let path = menuTargetNode?.path else { return }
            parent.onPlayFolder(path)
        }

        @objc private func menuPlayNext() {
            guard let path = menuTargetNode?.path else { return }
            parent.onPlayNext(path)
        }

        @objc private func menuQueueFolder() {
            guard let path = menuTargetNode?.path else { return }
            parent.onQueueFolder(path)
        }

        @objc private func menuRevealInFinder() {
            guard let node = menuTargetNode, !node.isOffline else { return }
            parent.onRevealInFinder(node.path)
        }

        @objc private func menuOpenInTagWorkbench() {
            guard let path = menuTargetNode?.path else { return }
            parent.onOpenInTagWorkbench(path)
        }
    }
}

private final class FolderNSOutlineView: NSOutlineView {
    var contextMenuRow: Int = -1

    override func menu(for event: NSEvent) -> NSMenu? {
        let localPoint = convert(event.locationInWindow, from: nil)
        let row = self.row(at: localPoint)
        guard row >= 0 else {
            contextMenuRow = -1
            return nil
        }
        contextMenuRow = row
        return super.menu(for: event)
    }
}

private final class FolderOutlineRowView: NSTableRowView {
    var palette: SKTokens.Palette = SKTokens.palette(for: .studio) {
        didSet {
            if oldValue != palette {
                needsDisplay = true
            }
        }
    }

    private var usesNativeSystemSelection: Bool {
        palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        if !usesNativeSystemSelection {
            return .normal
        }
        return super.interiorBackgroundStyle
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        if usesNativeSystemSelection {
            super.drawSelection(in: dirtyRect)
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = isEmphasized
                ? palette.selectionBackgroundNSColor
                : palette.selectionUnfocusedBackgroundNSColor
            fill.setFill()
            let rect = bounds.insetBy(dx: 0, dy: 0.5)
            NSBezierPath(roundedRect: rect, xRadius: SKTokens.controlRadius, yRadius: SKTokens.controlRadius).fill()
        }
    }
}

private final class FolderOutlineCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let countField = NSTextField(labelWithString: "")
    private var currentPalette: SKTokens.Palette = SKTokens.palette(for: .studio)
    private var isOfflineNode: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setAccessibilityElement(false)

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.lineBreakMode = .byTruncatingTail
        nameField.maximumNumberOfLines = 1
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        countField.translatesAutoresizingMaskIntoConstraints = false
        countField.lineBreakMode = .byClipping
        countField.maximumNumberOfLines = 1
        countField.alignment = .right
        countField.setContentCompressionResistancePriority(.required, for: .horizontal)
        countField.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(nameField)
        addSubview(countField)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),

            countField.leadingAnchor.constraint(greaterThanOrEqualTo: nameField.trailingAnchor, constant: 4),
            countField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            countField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        alphaValue = 1.0
        isOfflineNode = false
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if oldValue != backgroundStyle {
                applyColors()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func configure(
        node: FolderTreeView.FolderOutlineNode,
        icon: NSImage?,
        bodyFont: NSFont,
        countFont: NSFont,
        palette: SKTokens.Palette
    ) {
        currentPalette = palette
        isOfflineNode = node.isOffline

        iconView.image = icon
        nameField.stringValue = node.name
        nameField.font = bodyFont
        countField.stringValue = "\(node.trackCount)"
        countField.font = countFont
        alphaValue = node.isOffline ? 0.6 : 1.0

        setAccessibilityElement(true)
        setAccessibilityLabel(
            "\(node.name), \(countText(node.trackCount, "track"))\(node.isOffline ? ", " + String(localized: "Offline") : "")"
        )

        applyColors()
    }

    private func applyColors() {
        if backgroundStyle == .emphasized {
            iconView.contentTintColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85)
            nameField.textColor = isOfflineNode
                ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75)
                : NSColor.alternateSelectedControlTextColor
            countField.textColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85)
        } else {
            iconView.contentTintColor = currentPalette.secondaryInkNSColor
            nameField.textColor = isOfflineNode ? currentPalette.secondaryInkNSColor : currentPalette.inkNSColor
            countField.textColor = currentPalette.secondaryInkNSColor
        }
    }
}

private extension SKTokens.Palette {
    func folderListFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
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

    func folderCountFont(size: CGFloat) -> NSFont {
        if resolvedCustomFonts.technical.isCustom {
            return technicalNSFont(size: size)
        }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }
}
