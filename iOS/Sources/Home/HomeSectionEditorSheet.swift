import SonoKeepCore
import SwiftUI

/// Modal editor letting users add, remove, toggle, and reorder Home screen sections.
public struct HomeSectionEditorSheet: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var draftConfig: HomeSectionConfig
    @State private var showingSmartPlaylistPicker = false
    @State private var showingGenrePicker = false

    public init(store: MobileLibraryStore) {
        self.store = store
        _draftConfig = State(initialValue: store.homeConfig)
    }

    private static let builtInKinds: [HomeSectionKind] = [
        .recentlyAdded,
        .albums,
        .mostPlayed,
        .loved,
        .thisTimeLastYear,
        .savedQueues
    ]

    public var body: some View {
        NavigationStack {
            List {
                activeSectionsGroup
                addBuiltInSectionsGroup
                addCustomSectionsGroup
                resetSectionGroup
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        store.updateHomeConfig(draftConfig)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingSmartPlaylistPicker) {
                smartPlaylistPickerSheet
            }
            .sheet(isPresented: $showingGenrePicker) {
                genrePickerSheet
            }
        }
    }

    // MARK: - Active Sections

    private var activeSectionsGroup: some View {
        Section {
            ForEach($draftConfig.sections) { $item in
                HStack(spacing: 12) {
                    Image(systemName: item.kind.systemImage)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)

                    Text(sectionTitle(for: item))
                        .lineLimit(2)

                    Spacer()

                    Toggle("", isOn: $item.isVisible)
                        .labelsHidden()
                        .accessibilityLabel("Show \(sectionTitle(for: item)) on Home")
                }
                .accessibilityElement(children: .combine)
            }
            .onMove { source, destination in
                draftConfig.move(fromOffsets: source, toOffset: destination)
            }
        } header: {
            Text("Home Sections")
        } footer: {
            Text("Drag rows to reorder or toggle visibility. Empty sections stay hidden automatically until they have content.")
        }
    }

    // MARK: - Add Missing Built-In Sections

    @ViewBuilder
    private var addBuiltInSectionsGroup: some View {
        let missingBuiltIns = Self.builtInKinds.filter { kind in
            !draftConfig.sections.contains(where: { $0.kind.id == kind.id })
        }
        if !missingBuiltIns.isEmpty {
            Section("Add Standard Section") {
                ForEach(missingBuiltIns) { kind in
                    Button {
                        draftConfig.setVisible(kind, visible: true)
                    } label: {
                        Label(kind.defaultTitle, systemImage: kind.systemImage)
                    }
                }
            }
        }
    }

    // MARK: - Add Smart Playlist or Genre

    private var addCustomSectionsGroup: some View {
        Section {
            let smartDisabled = store.smartPlaylists.isEmpty
            Button {
                showingSmartPlaylistPicker = true
            } label: {
                Label("Add Smart Playlist Section", systemImage: "gearshape.2")
                    .foregroundStyle(smartDisabled ? Color.secondary : Color.accentColor)
            }
            .disabled(smartDisabled)

            let genreDisabled = store.genres.isEmpty
            Button {
                showingGenrePicker = true
            } label: {
                Label("Add Genre Section", systemImage: "guitars")
                    .foregroundStyle(genreDisabled ? Color.secondary : Color.accentColor)
            }
            .disabled(genreDisabled)
        } header: {
            Text("Pin Smart Playlist or Genre")
        } footer: {
            if store.smartPlaylists.isEmpty {
                Text("Create a smart playlist in Library first to pin it to Home.")
            }
        }
    }

    private var resetSectionGroup: some View {
        Section {
            Button("Reset to Default Layout") {
                draftConfig = .default
            }
        }
    }

    // MARK: - Pickers

    private var smartPlaylistPickerSheet: some View {
        NavigationStack {
            List {
                if store.smartPlaylists.isEmpty {
                    ContentUnavailableView(
                        "No Smart Playlists",
                        systemImage: "gearshape.2",
                        description: Text("Create a smart playlist in Library to pin it to Home.")
                    )
                } else {
                    ForEach(store.smartPlaylists) { playlist in
                        let alreadyAdded = draftConfig.sections.contains {
                            $0.kind == .smartPlaylist(playlist.id) && $0.isVisible
                        }
                        Button {
                            draftConfig.addSmartPlaylist(id: playlist.id, title: playlist.name)
                            showingSmartPlaylistPicker = false
                        } label: {
                            HStack {
                                Label(playlist.name, systemImage: "gearshape.2")
                                    .foregroundStyle(.primary)
                                Spacer()
                                if alreadyAdded {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Smart Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        showingSmartPlaylistPicker = false
                    }
                }
            }
        }
    }

    private var genrePickerSheet: some View {
        NavigationStack {
            List {
                if store.genres.isEmpty {
                    ContentUnavailableView(
                        "No Genres",
                        systemImage: "guitars",
                        description: Text("Genres appear once tracks have genre tags.")
                    )
                } else {
                    ForEach(store.genres) { genre in
                        let alreadyAdded = draftConfig.sections.contains {
                            $0.kind.id == HomeSectionKind.genre(genre.name).id && $0.isVisible
                        }
                        Button {
                            draftConfig.addGenre(genre.name)
                            showingGenrePicker = false
                        } label: {
                            HStack {
                                Text(genre.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(MobileLibraryFormatting.songCountLabel(genre.tracks.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if alreadyAdded {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Genres")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        showingGenrePicker = false
                    }
                }
            }
        }
    }

    private func sectionTitle(for item: HomeSectionItem) -> String {
        if case .smartPlaylist(let id) = item.kind, let live = store.smartPlaylist(by: id) {
            return live.name
        }
        return item.displayTitle
    }
}
