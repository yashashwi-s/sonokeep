import SonoKeepCore
import SwiftUI

/// Modal editor letting users add, remove, toggle, and reorder Home screen sections.
public struct HomeSectionEditorSheet: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette

    @Environment(\.mobileStudio) private var studio
    @State private var draftConfig: HomeSectionConfig
    @State private var draftSmart: SmartShelfVisibility = .automatic
    @State private var draftShelf: StudioHomeShelfStyle = .standard
    @State private var initialSmart: SmartShelfVisibility = .automatic
    @State private var initialShelf: StudioHomeShelfStyle = .standard
    @State private var loadedStudioShelves = false
    @State private var showingSmartPlaylistPicker = false
    @State private var showingGenrePicker = false
    @State private var showingDiscardConfirmation = false
    @State private var showingResetConfirmation = false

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

    private var hasUnsavedChanges: Bool {
        draftConfig != store.homeConfig
            || draftSmart != initialSmart
            || draftShelf != initialShelf
    }

    private func isCustomSection(_ kind: HomeSectionKind) -> Bool {
        switch kind {
        case .smartPlaylist, .genre:
            return true
        case .recentlyAdded, .albums, .mostPlayed, .loved, .thisTimeLastYear, .savedQueues:
            return false
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Home shelves") {
                    Picker("Smart Playlists", selection: $draftSmart) {
                        ForEach(SmartShelfVisibility.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Album cards", selection: $draftShelf) {
                        ForEach(StudioHomeShelfStyle.allCases) { Text($0.displayName + ($0.isStudioPass ? " · Studio Pass" : "")).tag($0) }
                    }
                }
                activeSectionsGroup
                addBuiltInSectionsGroup
                addCustomSectionsGroup
                resetSectionGroup
            }
            .mobileGroupedListSurface()
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasUnsavedChanges {
                            showingDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        store.updateHomeConfig(draftConfig)
                        if draftSmart != initialSmart || draftShelf != initialShelf {
                            studio.edit {
                                $0.smart = draftSmart
                                $0.shelf = draftShelf
                            }
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingSmartPlaylistPicker) {
                smartPlaylistPickerSheet
                    .mobileSheetTheme()
            }
            .sheet(isPresented: $showingGenrePicker) {
                genrePickerSheet
                    .mobileSheetTheme()
            }
            .confirmationDialog(
                "Discard changes to Home?",
                isPresented: $showingDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your changes to Home sections have not been saved.")
            }
            .confirmationDialog(
                "Reset Home to default layout?",
                isPresented: $showingResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset Layout", role: .destructive) {
                    draftConfig = .default
                    draftSmart = .automatic
                    draftShelf = .standard
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your custom section order and pinned sections will be replaced with the default layout.")
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .onAppear {
            if !loadedStudioShelves {
                draftSmart = studio.value.smart
                draftShelf = studio.value.shelf
                initialSmart = studio.value.smart
                initialShelf = studio.value.shelf
                loadedStudioShelves = true
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    // MARK: - Active Sections

    private var activeSectionsGroup: some View {
        Section {
            ForEach($draftConfig.sections) { $item in
                Toggle(isOn: $item.isVisible) {
                    Label {
                        Text(sectionTitle(for: item))
                            .lineLimit(2)
                    } icon: {
                        Image(systemName: item.kind.systemImage)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .deleteDisabled(!isCustomSection(item.kind))
                .accessibilityLabel("Show \(sectionTitle(for: item)) on Home")
            }
            .onMove { source, destination in
                draftConfig.move(fromOffsets: source, toOffset: destination)
            }
            .onDelete { offsets in
                for index in offsets.sorted(by: >)
                    where draftConfig.sections.indices.contains(index)
                    && isCustomSection(draftConfig.sections[index].kind) {
                    draftConfig.sections.remove(at: index)
                }
            }
        } header: {
            Text("Home Sections")
        } footer: {
            Text("Drag rows to reorder, toggle visibility, or remove pinned smart playlists and genres. Empty sections stay hidden automatically until they have content.")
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
                        Label {
                            Text(kind.defaultTitle)
                        } icon: {
                            Image(systemName: kind.systemImage)
                                .foregroundStyle(palette.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .mobilePointerHover(.highlight)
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
                Label {
                    Text("Add Smart Playlist Section")
                } icon: {
                    Image(systemName: "gearshape.2")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(smartDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Add Smart Playlist Section")
            .mobilePointerHover(.highlight)
            .disabled(smartDisabled)

            let genreDisabled = store.genres.isEmpty
            Button {
                showingGenrePicker = true
            } label: {
                Label {
                    Text("Add Genre Section")
                } icon: {
                    Image(systemName: "guitars")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(genreDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Add Genre Section")
            .mobilePointerHover(.highlight)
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
                showingResetConfirmation = true
            }
            .disabled(draftConfig == .default)
            .mobilePointerHover(.highlight)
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
                                Label {
                                    Text(playlist.name)
                                        .foregroundStyle(.primary)
                                } icon: {
                                    Image(systemName: "gearshape.2")
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                                Spacer()
                                if alreadyAdded {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(palette.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityAddTraits(alreadyAdded ? .isSelected : [])
                        .accessibilityValue(alreadyAdded ? "Pinned" : "")
                    }
                }
            }
            .mobileGroupedListSurface()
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
        .mobilePresentationSizingForm()
    }

    private var genrePickerSheet: some View {
        NavigationStack {
            List {
                if store.genres.isEmpty {
                    ContentUnavailableView(
                        "No Genres",
                        systemImage: "guitars",
                        description: Text("Genres appear once songs have genre tags.")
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
                                        .foregroundStyle(palette.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityAddTraits(alreadyAdded ? .isSelected : [])
                        .accessibilityValue(alreadyAdded ? "Pinned" : "")
                    }
                }
            }
            .mobileGroupedListSurface()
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
        .mobilePresentationSizingForm()
    }

    private func sectionTitle(for item: HomeSectionItem) -> String {
        if case .smartPlaylist(let id) = item.kind, let live = store.smartPlaylist(by: id) {
            return live.name
        }
        return item.displayTitle
    }
}
