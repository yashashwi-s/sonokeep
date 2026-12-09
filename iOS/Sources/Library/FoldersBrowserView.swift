import SonoKeepCore
import SwiftUI

/// Hierarchical folder browser built from track file paths and linked `LibrarySource` folders.
public struct FoldersBrowserView: View {
    @ObservedObject private var store: MobileLibraryStore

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
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Folders")
    }

    private func folderRowLabel(_ folder: MobileFolderNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: folder.isLinkedSource ? "folder.badge.gearshape" : "folder")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.body)
                    .lineLimit(1)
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

    public init(node: MobileFolderNode, store: MobileLibraryStore) {
        self.node = node
        self.store = store
    }

    public var body: some View {
        let allRecursive = node.allTracksRecursive

        List {
            if !allRecursive.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Button {
                            store.play(tracks: allRecursive, startingAt: 0)
                        } label: {
                            Label("Play Folder", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            store.play(tracks: allRecursive.shuffled(), startingAt: 0)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            }

            if !node.subfolders.isEmpty {
                Section("Folders") {
                    ForEach(node.subfolders) { child in
                        NavigationLink {
                            FolderNodeDetailView(node: child, store: store)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder")
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 26)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(child.name)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(MobileLibraryFormatting.songCountLabel(child.totalTrackCount))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !node.tracks.isEmpty {
                Section("Files") {
                    ForEach(Array(node.tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            store.play(tracks: node.tracks, startingAt: index)
                        } label: {
                            HStack(spacing: 12) {
                                MobileArtworkImage(
                                    artworkHash: track.artworkHash,
                                    trackFilePath: track.filePath,
                                    size: 42,
                                    cornerRadius: 6,
                                    cache: store.artworkCache
                                )
                                .frame(width: 42, height: 42)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(track.artistDisplay) · \(track.formatBadge)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(node.name)
    }
}
