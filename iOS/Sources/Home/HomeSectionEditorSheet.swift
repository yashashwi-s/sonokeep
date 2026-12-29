import SonoKeepCore
import SwiftUI

/// Modal editor letting users add, remove, toggle, and reorder Home screen sections.
public struct HomeSectionEditorSheet: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette

    @Environment(\.mobileStudio) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draftConfig: HomeSectionConfig
    @State private var draftCustomization: MobileHomeCustomizationStore
    @State private var draftSmart: SmartShelfVisibility = .automatic
    @State private var draftShelf: StudioHomeShelfStyle = .standard
    @State private var initialSmart: SmartShelfVisibility = .automatic
    @State private var initialShelf: StudioHomeShelfStyle = .standard
    @State private var loadedStudioShelves = false
    @State private var showingSmartPlaylistPicker = false
    @State private var showingGenrePicker = false
    @State private var showingManualPlaylistPicker = false
    @State private var showingFolderPicker = false
    @State private var showingDiscardConfirmation = false
    @State private var showingResetConfirmation = false

    public init(store: MobileLibraryStore) {
        self.store = store
        _draftConfig = State(initialValue: store.homeConfig)
        _draftCustomization = State(initialValue: store.homeCustomization)
    }

    private var hasUnsavedChanges: Bool {
        draftConfig != store.homeConfig
            || draftCustomization != store.homeCustomization
            || draftSmart != initialSmart
            || draftShelf != initialShelf
    }

    private func presentationBinding(for sectionID: String) -> Binding<MobileHomeSectionPresentation> {
        Binding(
            get: { draftCustomization.presentation(for: sectionID) },
            set: { draftCustomization.presentationsBySectionID[sectionID] = $0 }
        )
    }

    private func isCustomSection(_ kind: HomeSectionKind) -> Bool {
        switch kind {
        case .smartPlaylist, .genre:
            return true
        case .continueListening, .recentlyAdded, .recentlyPlayed, .albums, .mostPlayed, .loved,
             .unplayedAlbums, .rediscover, .favoriteArtists, .hiResAudio, .availableOffline,
             .bookmarks, .thisTimeLastYear, .savedQueues:
            return false
        }
    }

    public var body: some View {
        NavigationStack {
            MobileList {
                starterLayouts
                Section("Home shelves") {
                    Picker("Smart Playlists", selection: $draftSmart) {
                        ForEach(SmartShelfVisibility.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue.capitalized)).tag($0) }
                    }
                    Picker("Album cards", selection: $draftShelf) {
                        ForEach(StudioHomeShelfStyle.allCases) {
                            Text($0.displayName + (!studio.owned && $0.isStudioPass ? " · Studio Pass" : "")).tag($0)
                        }
                    }
                }
                activeSectionsGroup
                if !draftCustomization.pinnedSections.isEmpty {
                    pinnedExtrasGroup
                }
                addBuiltInSectionsGroup
                addCustomSectionsGroup
                resetSectionGroup
            }
            .mobileGroupedListSurface()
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
                        store.updateHomeCustomization(draftCustomization)
                        if draftSmart != initialSmart {
                            studio.edit { $0.smart = draftSmart }
                        }
                        if draftShelf != initialShelf {
                            studio.edit({ $0.shelf = draftShelf }, label: draftShelf.displayName)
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
            .sheet(isPresented: $showingManualPlaylistPicker) {
                manualPlaylistPickerSheet
                    .mobileSheetTheme()
            }
            .sheet(isPresented: $showingFolderPicker) {
                folderPickerSheet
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
                    draftCustomization = MobileHomeCustomizationStore()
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

    private var starterLayouts: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(HomeLayoutPreset.allCases) { preset in
                        let config = HomeSectionConfig.preset(preset)
                        let selected = draftConfig == config
                        Button {
                            draftConfig = config
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(preset.displayName, systemImage: selected ? "checkmark.circle.fill" : "rectangle.stack")
                                    .font(.headline)
                                Text(preset.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: dynamicTypeSize.isAccessibilitySize ? 240 : 196, alignment: .leading)
                            .padding(12)
                            .background(selected ? palette.accentColor.opacity(0.14) : palette.surfaceBackground,
                                        in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Starter Layouts")
        } footer: {
            Text("Choose a layout to replace the sections in this draft. Tap Done to save.")
        }
    }

    // MARK: - Active Sections

    private var activeSectionsGroup: some View {
        Section {
            ForEach($draftConfig.sections) { $item in
                let pres = draftCustomization.presentation(for: item.id)
                HStack {
                    NavigationLink {
                        HomeSectionRuleEditorView(
                            item: $item,
                            presentation: presentationBinding(for: item.id)
                        )
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(sectionTitle(for: item))
                                let schedule = pres.timeOfDayRule == .always ? "" : " · \(pres.timeOfDayRule.displayName)"
                                Group {
                                    if item.kind.hasDisplayStyles {
                                        Text("\(item.rule.limit) items · \(pres.displayStyle.displayName)\(schedule)")
                                    } else {
                                        Text(countText(item.rule.limit, "item") + schedule)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: item.kind.systemImage).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit section rules and style")
                    Toggle("Show \(sectionTitle(for: item)) on Home", isOn: $item.isVisible)
                        .labelsHidden()
                        .frame(minWidth: 44, minHeight: 44)
                }
                .deleteDisabled(!isCustomSection(item.kind))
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
            HStack {
                Text("Home Sections")
                Spacer()
                EditButton().textCase(nil).buttonStyle(MobileTextButtonStyle())
            }
        } footer: {
            Text("Tap a section to edit its rules. Use Edit to reorder sections or remove pinned playlists and genres.")
        }
    }

    // MARK: - Add Missing Built-In Sections

    @ViewBuilder
    private var addBuiltInSectionsGroup: some View {
        let missingBuiltIns = HomeSectionKind.allBuiltInKinds.filter { kind in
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

    // MARK: - Pinned Playlists & Folders

    private var pinnedExtrasGroup: some View {
        Section {
            ForEach($draftCustomization.pinnedSections) { $pinned in
                HStack {
                    NavigationLink {
                        PinnedHomeSectionEditorView(section: $pinned)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name(of: pinned))
                                let schedule = pinned.timeOfDayRule == .always ? "" : " · \(pinned.timeOfDayRule.displayName)"
                                Text("\(pinned.displayStyle.displayName)\(schedule)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: pinnedIcon(for: pinned.source))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Toggle("Show \(pinned.title) on Home", isOn: $pinned.isVisible)
                        .labelsHidden()
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .onMove { source, destination in
                draftCustomization.pinnedSections.move(fromOffsets: source, toOffset: destination)
            }
            .onDelete { offsets in
                draftCustomization.pinnedSections.remove(atOffsets: offsets)
            }
        } header: {
            Text("Pinned Playlists & Folders")
        } footer: {
            Text("Tap a pinned playlist or folder to change its display style or time-of-day schedule.")
        }
    }

    private func name(of pinned: MobilePinnedHomeSection) -> String {
        switch pinned.source {
        case .manualPlaylist(let id): return pinned.shownTitle(named: store.manualPlaylist(by: id)?.name ?? "")
        case .folder(_, let title): return pinned.shownTitle(named: title)
        }
    }

    private func pinnedIcon(for source: MobilePinnedHomeSource) -> String {
        switch source {
        case .manualPlaylist: return "music.note.list"
        case .folder: return "folder"
        }
    }

    // MARK: - Add Smart Playlist, Manual Playlist, Folder, or Genre

    private var addCustomSectionsGroup: some View {
        Section {
            let smartDisabled = store.smartPlaylists.isEmpty
            Button {
                showingSmartPlaylistPicker = true
            } label: {
                Label {
                    Text("Pin Smart Playlist")
                } icon: {
                    Image(systemName: "gearshape.2")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(smartDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Pin Smart Playlist")
            .mobilePointerHover(.highlight)
            .disabled(smartDisabled)

            let manualDisabled = store.manualPlaylists.isEmpty
            Button {
                showingManualPlaylistPicker = true
            } label: {
                Label {
                    Text("Pin Playlist")
                } icon: {
                    Image(systemName: "music.note.list")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(manualDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Pin Playlist")
            .mobilePointerHover(.highlight)
            .disabled(manualDisabled)

            let folderDisabled = store.folders.isEmpty // not every folder inside: the page is drawn at each letter
            Button {
                showingFolderPicker = true
            } label: {
                Label {
                    Text("Pin Folder")
                } icon: {
                    Image(systemName: "folder")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(folderDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Pin Folder")
            .mobilePointerHover(.highlight)
            .disabled(folderDisabled)

            let genreDisabled = store.genres.isEmpty
            Button {
                showingGenrePicker = true
            } label: {
                Label {
                    Text("Pin Genre")
                } icon: {
                    Image(systemName: "guitars")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(genreDisabled ? Color.secondary : palette.accentColor)
            }
            .accessibilityLabel("Pin Genre")
            .mobilePointerHover(.highlight)
            .disabled(genreDisabled)
        } header: {
            Text("Pin Playlists, Folders & Genres")
        } footer: {
            // One grey button is enough to ask why.
            if store.smartPlaylists.isEmpty || store.manualPlaylists.isEmpty || store.folders.isEmpty {
                Text("Create a playlist or import folders in Library to pin them directly to Home.")
            } else if store.genres.isEmpty {
                Text("Genres appear once songs have genre tags.")
            }
        }
    }

    private var resetSectionGroup: some View {
        Section {
            Button("Reset to Default Layout") {
                showingResetConfirmation = true
            }
            .disabled(
                draftConfig == .default
                    && draftCustomization == MobileHomeCustomizationStore()
                    && draftSmart == .automatic
                    && draftShelf == .standard
            )
            .mobilePointerHover(.highlight)
        }
    }

    // MARK: - Pickers

    private var smartPlaylistPickerSheet: some View {
        NavigationStack {
            MobileList {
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
                                        .foregroundStyle(Color.primary)
                                } icon: {
                                    Image(systemName: "gearshape.2")
                                        .foregroundStyle(Color.secondary)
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
            MobileList {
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
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                Text(MobileLibraryFormatting.songCountLabel(genre.songs.count))
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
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

    private var manualPlaylistPickerSheet: some View {
        NavigationStack {
            MobileList {
                if store.manualPlaylists.isEmpty {
                    ContentUnavailableView(
                        "No Playlists",
                        systemImage: "music.note.list",
                        description: Text("Create a playlist in Library to pin it to Home.")
                    )
                } else {
                    ForEach(store.manualPlaylists) { playlist in
                        let source = MobilePinnedHomeSource.manualPlaylist(playlist.id)
                        let alreadyAdded = draftCustomization.pinnedSections.contains { $0.id == source.stableID }
                        Button {
                            if !alreadyAdded {
                                draftCustomization.pinnedSections.append(
                                    MobilePinnedHomeSection(source: source, title: playlist.name)
                                )
                            }
                            showingManualPlaylistPicker = false
                        } label: {
                            HStack {
                                Label {
                                    Text(playlist.name).foregroundStyle(Color.primary)
                                } icon: {
                                    Image(systemName: "music.note.list").foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                if alreadyAdded {
                                    Image(systemName: "checkmark").foregroundStyle(palette.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .mobilePointerHover(.highlight)
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Pin Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showingManualPlaylistPicker = false }
                }
            }
        }
        .mobilePresentationSizingForm()
    }

    private var folderPickerSheet: some View {
        let allFolders = store.allFlattenedFolders()
        return NavigationStack {
            MobileList {
                if allFolders.isEmpty {
                    ContentUnavailableView(
                        "No Folders",
                        systemImage: "folder",
                        description: Text("Import or link folders in Library to pin them to Home.")
                    )
                } else {
                    ForEach(allFolders) { folder in
                        let source = MobilePinnedHomeSource.folder(path: folder.path, title: folder.name)
                        let alreadyAdded = draftCustomization.pinnedSections.contains { $0.id == source.stableID }
                        Button {
                            if !alreadyAdded {
                                draftCustomization.pinnedSections.append(
                                    MobilePinnedHomeSection(source: source, title: folder.name)
                                )
                            }
                            showingFolderPicker = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).foregroundStyle(Color.primary)
                                    Text(store.folderSummary(folder, songCount: folder.totalTrackCount))
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if alreadyAdded {
                                    Image(systemName: "checkmark").foregroundStyle(palette.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .mobilePointerHover(.highlight)
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Pin Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showingFolderPicker = false }
                }
            }
        }
        .mobilePresentationSizingForm()
    }

    private func sectionTitle(for item: HomeSectionItem) -> String {
        if item.customTitle == nil, case .smartPlaylist(let id) = item.kind, let live = store.smartPlaylist(by: id) {
            return live.name
        }
        return item.displayTitle
    }
}

extension HomeSectionKind {
    /// Artists, bookmarks and queues are always rows. Offering a style for them would change nothing on Home.
    var hasDisplayStyles: Bool {
        switch self {
        case .favoriteArtists, .bookmarks, .savedQueues: return false
        default: return true
        }
    }
}

private struct HomeSectionRuleEditorView: View {
    @Binding var item: HomeSectionItem
    @Binding var presentation: MobileHomeSectionPresentation

    var body: some View {
        MobileForm {
            Section("Custom Title") {
                TextField(item.kind.defaultTitle, text: Binding(
                    get: { item.customTitle ?? "" },
                    set: { item.customTitle = $0.isEmpty ? nil : $0 }
                ))
            }
            Section("Presentation & Schedule") {
                if item.kind.hasDisplayStyles {
                    Picker("Display Style", selection: $presentation.displayStyle) {
                        ForEach(MobileHomeSectionDisplayStyle.allCases) { style in
                            Label(style.displayName, systemImage: style.systemImage).tag(style)
                        }
                    }
                }
                Picker("Show During", selection: $presentation.timeOfDayRule) {
                    ForEach(MobileHomeTimeOfDayRule.allCases) { rule in
                        Label(rule.displayName, systemImage: rule.systemImage).tag(rule)
                    }
                }
            }
            Section("Display") {
                Stepper("Item Limit · \(item.rule.limit)", value: $item.rule.limit, in: 4...40, step: 4)
                Picker("Sort", selection: $item.rule.sort) {
                    ForEach(HomeSectionSortMode.allCases) { sort in
                        Text(sort.displayName).tag(sort)
                    }
                }
                Toggle("Hide If Empty", isOn: $item.rule.hideIfEmpty)
            }
            Section("Filters") {
                Picker("Exclude Played Within", selection: $item.rule.excludePlayedWithinDays) {
                    Text("Off").tag(nil as Int?)
                    ForEach([7, 30, 60, 90], id: \.self) { days in
                        Text("\(days) days").tag(Optional(days))
                    }
                }
                Toggle("Lossless Only", isOn: $item.rule.losslessOnly)
                Toggle("Hi-Res Only", isOn: $item.rule.hiResOnly)
                Toggle("Loved Only", isOn: $item.rule.lovedOnly)
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(item.kind.defaultTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PinnedHomeSectionEditorView: View {
    @Binding var section: MobilePinnedHomeSection

    var body: some View {
        MobileForm {
            Section("Title") {
                TextField("Section Title", text: $section.title)
            }
            Section("Presentation & Schedule") {
                Picker("Display Style", selection: $section.displayStyle) {
                    ForEach(MobileHomeSectionDisplayStyle.allCases) { style in
                        Label(style.displayName, systemImage: style.systemImage).tag(style)
                    }
                }
                Picker("Show During", selection: $section.timeOfDayRule) {
                    ForEach(MobileHomeTimeOfDayRule.allCases) { rule in
                        Label(rule.displayName, systemImage: rule.systemImage).tag(rule)
                    }
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
