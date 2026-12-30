import SonoKeepCore
import SwiftUI

public enum MobileFolderBrowseMode: String, CaseIterable, Identifiable, Sendable {
    case hierarchical
    case flat

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hierarchical: return String(localized: "Folder by Folder")
        case .flat: return String(localized: "All in One List")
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
        case .trackCount: return String(localized: "Most Songs")
        case .date: return String(localized: "Recently Added")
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
        // A linked folder inside another one is in the tree twice.
        var seen = Set<String>()
        func collect(_ nodes: [MobileFolderNode]) {
            for node in nodes {
                if Task.isCancelled { return }
                if seen.insert(node.path).inserted { result.append(node) }
                collect(node.subfolders)
            }
        }
        collect(roots)
        return result
    }

    /// What a row stands for. In one list that is the folder alone, because the folders inside have rows of their own.
    nonisolated static func songCount(of folder: MobileFolderNode, in mode: MobileFolderBrowseMode) -> Int {
        mode == .flat ? folder.songs.count : folder.totalTrackCount
    }

    nonisolated static func tracks(of folder: MobileFolderNode, in mode: MobileFolderBrowseMode) -> [Track] {
        mode == .flat ? folder.tracks : folder.allTracksRecursive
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
                ? allFlat.filter { !$0.songs.isEmpty }
                : allFlat
            if query.isEmpty {
                base = nonEmpty
            } else {
                // The way from the top folder counts too, but not the system's own path to it, which all of them share.
                let tops = roots.map(\.path)
                base = nonEmpty.filter { folder in
                    let way = tops.first { folder.path.hasPrefix($0 + "/") }.map { folder.path.dropFirst($0.count) } ?? ""
                    return folder.name.localizedStandardContains(query) || way.localizedStandardContains(query)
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
                let lc = songCount(of: lhs, in: browseMode)
                let rc = songCount(of: rhs, in: browseMode)
                if lc != rc { return lc > rc }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .date:
            var latestByPath: [String: Date] = Dictionary(minimumCapacity: base.count)
            for folder in base {
                if Task.isCancelled { return [] }
                let sample = browseMode == .flat ? folder.songs : folder.allSongsRecursive
                var latest = Date.distantPast
                for item in sample where item.song.dateAdded > latest { latest = item.song.dateAdded }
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
                        description: Text("Choose “Folder by Folder” to open the folders inside.")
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
                    .songGroupMenu(store: store) { Self.tracks(of: folder, in: browseMode) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .searchable(text: $searchText, prompt: "Search folders")
        .navigationTitle("Folders")
        .opensSongPages(store: store)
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
                    Label("Folder View & Sort", systemImage: "arrow.up.arrow.down")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Folder layout and sort")
            }
        }
    }

    private func folderRowLabel(_ folder: MobileFolderNode) -> some View {
        let isAlone = browseMode == .flat || !searchText.isEmpty
        return MobileFolderRow(
            folder: folder,
            summary: isAlone ? store.folderSummary(folder, songCount: Self.songCount(of: folder, in: browseMode)) : folder.contentSummary
        )
    }
}

private extension MobileFolderNode {
    /// "3 folders · 120 songs"
    var contentSummary: String {
        let songs = MobileLibraryFormatting.songCountLabel(totalTrackCount)
        return subfolders.isEmpty ? songs : "\(countText(subfolders.count, "folder")) · \(songs)"
    }
}

/// A folder in a list, the same on the first page and inside another folder.
private struct MobileFolderRow: View {
    let folder: MobileFolderNode
    let summary: String
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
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
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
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
                                    MobileFolderRow(folder: child, summary: child.contentSummary)
                                }
                                .mobilePointerHover(.highlight)
                                .songGroupMenu(store: store) { child.allTracksRecursive }
                            }
                        }
                    }

                    if !current.songs.isEmpty {
                        Section("Files") {
                            ForEach(NumberedRows(current.songs)) { row in
                                let index = row.index
                                let track = row.item.song
                                MobileRichTrackRow(
                                    track: track,
                                    subtitle: [track.artistDisplay, track.formatBadge].filter { !$0.isEmpty }.joined(separator: " · "),
                                    showArtwork: true,
                                    isPlayingThis: store.nowPlayingTrackID == track.id,
                                    isPlaybackPlaying: store.isPlaybackPlaying,
                                    store: store,
                                    onPlay: { store.play(tracks: current.tracks, startingAt: index) },
                                    onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                    onEditTags: { tracksToEditTags = $0 },
                                    onRequestRemoval: { removal = $0 }
                                )
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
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
        .modifier(KeepsOpenPage(route: .folder(node.path)))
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
