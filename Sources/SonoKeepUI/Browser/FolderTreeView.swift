import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

public struct FolderTreeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var pageWidth: CGFloat = 0

    private struct FolderOutlineItem: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let path: String
        let trackCount: Int
        let isOffline: Bool
        let children: [FolderOutlineItem]?

        init(from node: FolderTreeNode) {
            self.id = node.path
            self.name = node.name
            self.path = node.path
            self.trackCount = node.trackCount
            self.isOffline = node.isOffline
            let mapped = node.children.map(FolderOutlineItem.init(from:))
            self.children = mapped.isEmpty ? nil : mapped
        }

        init(from node: FolderTreeNode, overrideChildren: [FolderOutlineItem]) {
            self.id = node.path
            self.name = node.name
            self.path = node.path
            self.trackCount = node.trackCount
            self.isOffline = node.isOffline
            self.children = overrideChildren.isEmpty ? nil : overrideChildren
        }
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

    @State private var baseOutlineRoots: [FolderOutlineItem] = []
    @State private var filteredOutlineRoots: [FolderOutlineItem] = []
    @State private var activeFolderTracks: [Track] = []
    @State private var activeFolderTracksRevision: Int = 0
    @State private var activeFolderDuration: Double = 0
    @State private var filterTask: Task<Void, Never>?
    @State private var treeTask: Task<Void, Never>?
    @State private var playTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    private var resolvedActivePath: String? {
        if let sel = selectedFolderPath, Self.findNode(path: sel, in: filteredOutlineRoots) != nil {
            return sel
        }
        return filteredOutlineRoots.first?.path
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

                if !hasLoadedOnce || (filteredOutlineRoots.isEmpty && appState.isHydratingLargeLibrary) {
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
                } else if filteredOutlineRoots.isEmpty {
                    let isFiltered = !folderFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    VStack(spacing: 8) {
                        Image(systemName: isFiltered ? "magnifyingglass" : "folder")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(isFiltered || appState.searchHidesAllSongs ? "No Matching Folders" : "No Folders Indexed")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                        if isFiltered {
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
                    List(selection: Binding(
                        get: { activePath },
                        set: { selectedFolderPath = $0 }
                    )) {
                        OutlineGroup(filteredOutlineRoots, children: \.children) { node in
                            let isSelected = activePath == node.path
                            let useCustomSelection = !(palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system)
                            HStack(spacing: 6) {
                                Image(systemName: node.isOffline ? "externaldrive.badge.xmark" : "folder")
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 15)
                                Text(node.name)
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(node.isOffline ? palette.secondaryInk : palette.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(node.trackCount)")
                                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .opacity(node.isOffline ? 0.6 : 1.0)
                            .listRowBackground(
                                isSelected && useCustomSelection
                                    ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground)
                                    : nil
                            )
                            .tag(node.path)
                            .contextMenu {
                                Button("Play Folder") {
                                    collectFolderTracksAsync(in: node.path) { t in
                                        playTracksGuarded(t)
                                    }
                                }
                                Button("Play Next") {
                                    collectFolderTracksAsync(in: node.path) { t in
                                        appState.playNext(t)
                                    }
                                }
                                Button("Add Folder to Queue") {
                                    collectFolderTracksAsync(in: node.path) { t in
                                        appState.appendToQueue(t)
                                    }
                                }
                                Divider()
                                Button("Reveal in Finder") {
                                    FinderIntegration.revealInFinder(urls: [URL(fileURLWithPath: node.path)])
                                }
                                .disabled(node.isOffline)
                                Button("Open Folder Tracks in Tag Workbench") {
                                    collectFolderTracksAsync(in: node.path) { t in
                                        appState.selectedTrackIDs = Set(t.map(\.id))
                                        appState.destination = .tagWorkbench
                                    }
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(node.name), \(countText(node.trackCount, "track"))\(node.isOffline ? ", " + String(localized: "Offline") : "")")
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                }
            }
            .modifier(ListPaneWidth(page: pageWidth, ideal: 280, most: 400))
        } songs: {
            // Right Pane: Folder Track List
            if let activePath {
                let folderURL = URL(fileURLWithPath: activePath)
                let activeNodeIsOffline = Self.findNode(path: activePath, in: filteredOutlineRoots)?.isOffline ?? false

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
                let isFiltered = !folderFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                VStack(spacing: 8) {
                    Image(systemName: isFiltered ? "magnifyingglass" : "folder")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text(isFiltered ? "No Matching Folders" : "Select a Folder")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    if isFiltered {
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
            rebuildFolderTree()
            if let pending = appState.pendingFolderPath {
                selectedFolderPath = pending
                appState.pendingFolderPath = nil
            }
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
                if Self.findNode(path: newPath, in: filteredOutlineRoots) == nil,
                   Self.findNode(path: newPath, in: baseOutlineRoots) != nil {
                    folderFilter = ""
                }
            }
        }
        .onChange(of: tracksToken) { _, _ in
            rebuildFolderTree()
        }
        .onChange(of: appState.isListReady) { _, _ in
            rebuildFolderTree()
        }
        .onChange(of: appState.sources.count) { _, _ in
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
            filterTask?.cancel()
            filterTask = nil
            treeTask?.cancel()
            treeTask = nil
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
                .toggleStyle(.checkbox)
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
        treeTask?.cancel()
        treeTask = nil

        // Until the list belongs to this page, it can still be that of a playlist, or empty.
        guard appState.isListReady else { return }
        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            baseOutlineRoots = appState.folderTree.map(FolderOutlineItem.init(from:))
            hasLoadedOnce = true
            applyFolderFilter()
            return
        }

        let sources = appState.sources
        treeTask = Task.detached(priority: .userInitiated) {
            let roots = LibraryDatabase.buildFolderTree(from: tracks, sources: sources).map(FolderOutlineItem.init(from:))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                baseOutlineRoots = roots
                hasLoadedOnce = true
                applyFolderFilter()
                rebuildActiveFolderTracks()
            }
        }
    }

    private func applyFolderFilter() {
        let needle = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            filteredOutlineRoots = baseOutlineRoots
        } else {
            filteredOutlineRoots = baseOutlineRoots.compactMap { Self.filterTree($0, matching: needle) }
        }
        // A chosen folder that a filter or a search hides stays chosen, and comes back with the next change of the list.
        // Until then `resolvedActivePath` shows the first folder there is.
    }

    private static func filterTree(_ node: FolderOutlineItem, matching needle: String) -> FolderOutlineItem? {
        let matchesSelf = node.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil ||
            node.path.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        let filteredChildren = node.children?.compactMap { filterTree($0, matching: needle) } ?? []
        if matchesSelf {
            return node
        }
        if !filteredChildren.isEmpty {
            return FolderOutlineItem(
                from: FolderTreeNode(
                    name: node.name,
                    path: node.path,
                    trackCount: node.trackCount,
                    isOffline: node.isOffline,
                    children: []
                ),
                overrideChildren: filteredChildren
            )
        }
        return nil
    }

    private func rebuildActiveFolderTracks() {
        filterTask?.cancel()
        filterTask = nil

        guard let path = resolvedActivePath else {
            activeFolderTracks = []
            activeFolderTracksRevision &+= 1
            activeFolderDuration = 0
            return
        }

        let tracks = appState.displayedTracks
        let recursive = includeSubfolders

        if tracks.count <= 4_000 {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            activeFolderTracks = matched
            activeFolderTracksRevision &+= 1
            activeFolderDuration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            return
        }

        filterTask = Task.detached(priority: .userInitiated) {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            let duration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                LongLists.letGo(activeFolderTracks)
                activeFolderTracks = matched
                activeFolderTracksRevision &+= 1
                activeFolderDuration = duration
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

    private static func findNode(path: String, in roots: [FolderOutlineItem]) -> FolderOutlineItem? {
        for node in roots {
            if node.path == path { return node }
            if let children = node.children, let found = findNode(path: path, in: children) {
                return found
            }
        }
        return nil
    }

    private nonisolated static func collectTracks(in folderPath: String, recursive: Bool, from tracks: [Track]) -> [Track] {
        let normalizedRoot = folderPath.hasSuffix("/") ? String(folderPath.dropLast()) : folderPath
        let prefix = normalizedRoot + "/"
        return tracks.filter { track in
            let dir = track.directoryPath
            let normDir = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
            if recursive {
                return normDir == normalizedRoot || normDir.hasPrefix(prefix)
            }
            return normDir == normalizedRoot
        }
    }
}
