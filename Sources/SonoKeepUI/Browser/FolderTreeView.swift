import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

public struct FolderTreeView: View {
    @EnvironmentObject private var appState: AppState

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

    @State private var baseOutlineRoots: [FolderOutlineItem] = []
    @State private var filteredOutlineRoots: [FolderOutlineItem] = []
    @State private var activeFolderTracks: [Track] = []
    @State private var activeFolderDuration: Double = 0
    @State private var filterTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    private var resolvedActivePath: String? {
        selectedFolderPath ?? filteredOutlineRoots.first?.path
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

        HSplitView {
            // Left Pane: Folder Outline Tree
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter folders…", text: $folderFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !folderFilter.isEmpty {
                        Button { folderFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                if filteredOutlineRoots.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("No Folders Indexed")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: Binding(
                        get: { activePath },
                        set: { selectedFolderPath = $0 }
                    )) {
                        OutlineGroup(filteredOutlineRoots, children: \.children) { node in
                            HStack(spacing: 6) {
                                Image(systemName: node.isOffline ? "externaldrive.badge.xmark" : "folder")
                                    .font(Font.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 15)
                                Text(node.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(node.isOffline ? .secondary : .primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(node.trackCount)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .opacity(node.isOffline ? 0.6 : 1.0)
                            .tag(node.path)
                            .contextMenu {
                                Button("Play Folder") {
                                    let t = Self.collectTracks(in: node.path, recursive: true, from: appState.displayedTracks)
                                    Task { await appState.playTracks(t) }
                                }
                                Button("Add Folder to Queue") {
                                    appState.appendToQueue(Self.collectTracks(in: node.path, recursive: true, from: appState.displayedTracks))
                                }
                                Divider()
                                Button("Reveal in Finder") {
                                    FinderIntegration.revealInFinder(urls: [URL(fileURLWithPath: node.path)])
                                }
                                Button("Open Folder Tracks in Tag Workbench") {
                                    let t = Self.collectTracks(in: node.path, recursive: true, from: appState.displayedTracks)
                                    appState.selectedTrackIDs = Set(t.map(\.id))
                                    appState.destination = .tagWorkbench
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(node.name), \(node.trackCount) tracks\(node.isOffline ? ", offline" : "")")
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 225, idealWidth: 280, maxWidth: 400)

            // Right Pane: Folder Track List
            if let activePath {
                let folderURL = URL(fileURLWithPath: activePath)

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(folderURL.lastPathComponent.isEmpty ? activePath : folderURL.lastPathComponent)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(activePath)
                                .font(Font.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Text("\(activeFolderTracks.count) track\(activeFolderTracks.count == 1 ? "" : "s") · \(SonoKeepFormatters.longDuration(activeFolderDuration))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)

                        Toggle("Subfolders", isOn: $includeSubfolders)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .font(Font.subheadline)

                        Button {
                            Task { await appState.playTracks(activeFolderTracks) }
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(activeFolderTracks.isEmpty)

                        Button {
                            FinderIntegration.revealInFinder(urls: [folderURL])
                        } label: {
                            Label("Reveal in Finder", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .windowBackgroundColor))

                    Divider()
                    TrackTableView(tracks: activeFolderTracks)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Select a Folder")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            rebuildFolderTree()
            if let pending = appState.pendingFolderPath {
                selectedFolderPath = pending
                appState.pendingFolderPath = nil
            }
            rebuildActiveFolderTracks()
        }
        .onChange(of: appState.pendingFolderPath) { _, newPath in
            if let newPath {
                selectedFolderPath = newPath
                appState.pendingFolderPath = nil
            }
        }
        .onChange(of: tracksToken) { _, _ in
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
            filterTask?.cancel()
            filterTask = nil
        }
    }

    // MARK: - Cached Tree & Track Filtering

    private func rebuildFolderTree() {
        baseOutlineRoots = appState.folderTree.map(FolderOutlineItem.init(from:))
        applyFolderFilter()
    }

    private func applyFolderFilter() {
        let needle = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            filteredOutlineRoots = baseOutlineRoots
        } else {
            filteredOutlineRoots = baseOutlineRoots.compactMap { Self.filterTree($0, matching: needle) }
        }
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
            activeFolderDuration = 0
            return
        }

        let tracks = appState.displayedTracks
        let recursive = includeSubfolders

        if tracks.count <= 4_000 {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            activeFolderTracks = matched
            activeFolderDuration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            return
        }

        filterTask = Task.detached(priority: .userInitiated) {
            let matched = Self.collectTracks(in: path, recursive: recursive, from: tracks)
            let duration = matched.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                activeFolderTracks = matched
                activeFolderDuration = duration
            }
        }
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
