import SonoKeepCore
import SwiftUI

/// Hierarchical folder browser built from track file paths and linked `LibrarySource` folders.
public struct FoldersBrowserView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if store.folders.isEmpty {
                ContentUnavailableView(
                    "No Folders",
                    systemImage: "folder",
                    description: Text("Folders appear once local audio files are imported or linked.")
                )
            } else {
                List(store.folders) { folder in
                    NavigationLink {
                        FolderNodeDetailView(node: folder, store: store)
                    } label: {
                        folderRowLabel(folder)
                    }
                    .mobilePointerHover(.highlight)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .navigationTitle("Folders")
    }

    private func folderRowLabel(_ folder: MobileFolderNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: folder.isLinkedSource ? "folder.badge.gearshape" : "folder")
                .font(.title3)
                .foregroundStyle(palette.accentColor)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.body)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                let subfolderSummary = folder.subfolders.isEmpty
                    ? MobileLibraryFormatting.songCountLabel(folder.totalTrackCount)
                    : "\(folder.subfolders.count) \(folder.subfolders.count == 1 ? "folder" : "folders") · \(MobileLibraryFormatting.songCountLabel(folder.totalTrackCount))"
                Text(subfolderSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                let allRecursive = current.allTracksRecursive
                List {
                    if !allRecursive.isEmpty {
                        Section {
                            MobilePlayShuffleBar(
                                playTitle: "Play Folder",
                                regularMaxWidth: 380,
                                onPlay: { store.play(tracks: allRecursive, startingAt: 0) },
                                onShuffle: { store.play(tracks: allRecursive.shuffled(), startingAt: 0) }
                            )
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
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
                                            .frame(width: 26)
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
                            }
                        }
                    }

                    if !current.tracks.isEmpty {
                        Section("Files") {
                            ForEach(Array(current.tracks.enumerated()), id: \.element.id) { index, track in
                                MobileRichTrackRow(
                                    track: track,
                                    subtitle: "\(track.artistDisplay) · \(track.formatBadge)",
                                    showArtwork: true,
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
        .confirmSongRemoval($removal, store: store)
    }
}
