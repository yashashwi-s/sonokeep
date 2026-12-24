import SonoKeepCore
import SwiftUI

public enum MobileFolderBrowseMode: String, CaseIterable, Identifiable, Sendable {
    case hierarchical
    case flat

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hierarchical: return String(localized: "Hierarchical")
        case .flat: return String(localized: "Flat / Linear")
        }
    }

    public var systemImage: String {
        switch self {
        case .hierarchical: return "list.bullet.indent"
        case .flat: return "list.bullet"
        }
    }
}

public enum MobileFolderSortOption: String, CaseIterable, Identifiable, Sendable {
    case name
    case trackCount
    case date

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .trackCount: return String(localized: "Track Count")
        case .date: return String(localized: "Date Added")
        }
    }
}

/// Hierarchical & Flat folder browser built from track file paths and linked `LibrarySource` folders.
public struct FoldersBrowserView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("audio.sonokeep.folders.browseMode.v1") private var browseModeRaw: String = MobileFolderBrowseMode.hierarchical.rawValue
    @AppStorage("audio.sonokeep.folders.sortOption.v1") private var sortOptionRaw: String = MobileFolderSortOption.name.rawValue
    @State private var searchText: String = ""
    @State private var cachedFolders: [MobileFolderNode] = []
    @State private var hasComputedFolders = false

    private struct FolderQueryKey: Equatable {
        let browseMode: MobileFolderBrowseMode
        let sortOption: MobileFolderSortOption
        let searchText: String
        let version: Int
    }

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var browseMode: MobileFolderBrowseMode {
        get { MobileFolderBrowseMode(rawValue: browseModeRaw) ?? .hierarchical }
        nonmutating set { browseModeRaw = newValue.rawValue }
    }

    private var sortOption: MobileFolderSortOption {
        get { MobileFolderSortOption(rawValue: sortOptionRaw) ?? .name }
        nonmutating set { sortOptionRaw = newValue.rawValue }
    }

    private var folderQueryKey: FolderQueryKey {
        FolderQueryKey(
            browseMode: browseMode,
            sortOption: sortOption,
            searchText: searchText,
            version: store.searchIndexVersion
        )
    }

    private nonisolated static func flattenFolders(_ roots: [MobileFolderNode]) -> [MobileFolderNode] {
        var result: [MobileFolderNode] = []
        func collect(_ nodes: [MobileFolderNode]) {
            for node in nodes {
                if Task.isCancelled { return }
                result.append(node)
                collect(node.subfolders)
            }
        }
        collect(roots)
        return result
    }

    private nonisolated static func computeFolders(
        roots: [MobileFolderNode],
        browseMode: MobileFolderBrowseMode,
        sortOption: MobileFolderSortOption,
        searchText: String
    ) -> [MobileFolderNode] {
        guard !Task.isCancelled else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [MobileFolderNode]
        if browseMode == .flat || !query.isEmpty {
            let allFlat = flattenFolders(roots)
            guard !Task.isCancelled else { return [] }
            let nonEmpty = browseMode == .flat
                ? allFlat.filter { !$0.tracks.isEmpty }
                : allFlat
            if query.isEmpty {
                base = nonEmpty
            } else {
                // The way from the top folder counts too, but not the system's own path to it, which all of them share.
                let tops = roots.map(\.path)
                base = nonEmpty.filter { folder in
                    let way = tops.first { folder.path.hasPrefix($0 + "/") }.map { folder.path.dropFirst($0.count) } ?? ""
                    return folder.name.localizedCaseInsensitiveContains(query) || way.localizedCaseInsensitiveContains(query)
                }
            }
        } else {
            base = roots
        }
        guard !Task.isCancelled else { return [] }

        switch sortOption {
        case .name:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .trackCount:
            return base.sorted { lhs, rhs in
                let lc = browseMode == .flat ? lhs.tracks.count : lhs.totalTrackCount
                let rc = browseMode == .flat ? rhs.tracks.count : rhs.totalTrackCount
                if lc != rc { return lc > rc }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .date:
            var latestByPath: [String: Date] = Dictionary(minimumCapacity: base.count)
            for folder in base {
                if Task.isCancelled { return [] }
                let sample = browseMode == .flat ? folder.tracks : folder.allTracksRecursive
                var latest = Date.distantPast
                for track in sample where track.dateAdded > latest { latest = track.dateAdded }
                latestByPath[folder.path] = latest
            }
            return base.sorted { lhs, rhs in
                let ld = latestByPath[lhs.path] ?? .distantPast
                let rd = latestByPath[rhs.path] ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public var body: some View {
        let visible = cachedFolders
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if store.folders.isEmpty {
                ContentUnavailableView(
                    "No Folders",
                    systemImage: "folder",
                    description: Text("Folders appear once local audio files are imported or linked.")
                )
            } else if visible.isEmpty && hasComputedFolders {
                if !trimmedSearch.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView(
                        "No Folders With Songs",
                        systemImage: "folder",
                        description: Text("No folders directly contain songs in Flat mode. Switch to Hierarchical view to browse subfolders.")
                    )
                }
            } else {
                List(visible) { folder in
                    NavigationLink {
                        FolderNodeDetailView(node: folder, store: store)
                    } label: {
                        folderRowLabel(folder)
                    }
                    .listRowBackground(MobileRowSurface(palette.canvasBackground))
                    .mobilePointerHover(.highlight)
                    .songGroupMenu(store: store) { folder.allTracksRecursive }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .searchable(text: $searchText, prompt: "Search folders")
        .navigationTitle("Folders")
        .task(id: folderQueryKey) {
            let key = folderQueryKey
            if !key.searchText.isEmpty && hasComputedFolders {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            let roots = store.folders
            let worker = Task.detached(priority: .userInitiated) {
                Self.computeFolders(
                    roots: roots,
                    browseMode: key.browseMode,
                    sortOption: key.sortOption,
                    searchText: key.searchText
                )
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            cachedFolders = computed
            hasComputedFolders = true
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Browse Mode", selection: Binding(
                        get: { browseMode },
                        set: { browseMode = $0 }
                    )) {
                        ForEach(MobileFolderBrowseMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    Divider()
                    Picker("Sort By", selection: Binding(
                        get: { sortOption },
                        set: { sortOption = $0 }
                    )) {
                        ForEach(MobileFolderSortOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Label("Folder View & Sort", systemImage: browseMode == .flat ? "list.bullet" : "line.3.horizontal.decrease.circle")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Folder layout and sort")
            }
        }
    }

    private func folderRowLabel(_ folder: MobileFolderNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: folder.isLinkedSource ? "folder.badge.gearshape" : "folder")
                .font(.title3)
                .foregroundStyle(palette.accentColor)
                .mobileIconColumn(28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.body)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if browseMode == .flat || !searchText.isEmpty {
                    Text(store.folderSummary(folder, songCount: folder.tracks.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                } else {
                    let subfolderSummary = folder.subfolders.isEmpty
                        ? MobileLibraryFormatting.songCountLabel(folder.totalTrackCount)
                        : "\(countText(folder.subfolders.count, "folder")) · \(MobileLibraryFormatting.songCountLabel(folder.totalTrackCount))"
                    Text(subfolderSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Detail screen for a single directory in the hierarchical folder tree.
public struct FolderNodeDetailView: View {
    public let node: MobileFolderNode
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?
    @State private var keyedTrackID: UUID?

    public init(node: MobileFolderNode, store: MobileLibraryStore) {
        self.node = node
        self.store = store
    }

    private var liveNode: MobileFolderNode? {
        store.folder(byPath: node.path)
    }

    public var body: some View {
        Group {
            if let current = liveNode {
                MobileList {
                    if current.totalTrackCount > 0 {
                        Section {
                            MobilePlayShuffleBar(
                                playTitle: "Play Folder",
                                regularMaxWidth: 380,
                                onPlay: {
                                    let tracks = current.allTracksRecursive
                                    guard !tracks.isEmpty else { return }
                                    store.play(tracks: tracks, startingAt: 0)
                                },
                                onShuffle: {
                                    let tracks = current.allTracksRecursive
                                    guard !tracks.isEmpty else { return }
                                    store.play(tracks: tracks.shuffled(), startingAt: 0)
                                }
                            )
                            .mobilePlayBarRow()
                        }
                    }

                    if !current.subfolders.isEmpty {
                        Section("Folders") {
                            ForEach(current.subfolders) { child in
                                NavigationLink {
                                    FolderNodeDetailView(node: child, store: store)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder")
                                            .foregroundStyle(palette.accentColor)
                                            .mobileIconColumn(26)
                                            .accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(child.name)
                                                .font(.body)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            Text(MobileLibraryFormatting.songCountLabel(child.totalTrackCount))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .mobilePointerHover(.highlight)
                                .songGroupMenu(store: store) { child.allTracksRecursive }
                            }
                        }
                    }

                    if !current.tracks.isEmpty {
                        Section("Files") {
                            ForEach(NumberedRows(current.tracks)) { row in
                                let index = row.index
                                let track = row.item
                                MobileRichTrackRow(
                                    track: track,
                                    subtitle: "\(track.artistDisplay) · \(track.formatBadge)",
                                    showArtwork: true,
                                    isPlayingThis: store.nowPlayingTrackID == track.id,
                                    isPlaybackPlaying: store.isPlaybackPlaying,
                                    store: store,
                                    onPlay: { store.play(tracks: current.tracks, startingAt: index) },
                                    onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                    onEditTags: { tracksToEditTags = $0 },
                                    onRequestRemoval: { removal = $0 }
                                )
                                .mobileRowKeyChoice(keyedTrackID == track.id)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileRowKeys($keyedTrackID, start: store.nowPlayingTrackID, ids: { current.tracks.map(\.id) }) { row in
                    store.play(tracks: current.tracks, startingAt: row)
                }
                .mobileGroupedListSurface()
                .navigationTitle(current.name)
            } else {
                ContentUnavailableView(
                    "Folder Not Found",
                    systemImage: "folder",
                    description: Text("This folder no longer contains any songs in your library.")
                )
                .navigationTitle(node.name)
            }
        }
        .iPadNowPlayingToolbarItem()
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
            }
        }
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
    }
}
