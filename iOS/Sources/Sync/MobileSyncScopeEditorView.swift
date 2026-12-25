import SwiftUI
import SonoKeepCore
import SonoKeepSync

/// Bidirectional sync scope editor allowing the user to pick albums, artists, playlists,
/// smart playlists, Most Played count, Recently Added count, space limit, and Save space (AAC 256)
/// directly on iPhone or iPad. Changes sync with Mac via `scopeUpdate` / `scopeGet` LWW.
public struct MobileSyncScopeEditorView: View {
    @ObservedObject private var syncManager: MobileSyncManager
    public let isPresentedAsSheet: Bool
    public let peerID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draftScope: SyncScopeConfiguration
    @State private var initialLoadedScope: SyncScopeConfiguration
    @State private var spaceLimitGB: Double
    @State private var isSpaceLimited: Bool
    @State private var isSaving: Bool = false
    @State private var availableBytes: Int64?

    private static let countOptions: [Int] = [25, 50, 100, 250, 500]
    private static let presetLimitGBs: [Int] = [8, 16, 32, 64, 128]
    private static let bytesPerGB: Int64 = 1_000_000_000

    public init(
        syncManager: MobileSyncManager,
        isPresentedAsSheet: Bool = false,
        peerID: String? = nil
    ) {
        self.syncManager = syncManager
        self.isPresentedAsSheet = isPresentedAsSheet
        self.peerID = peerID
        let initial = syncManager.scope(forPeerID: peerID)
        _draftScope = State(initialValue: initial)
        _initialLoadedScope = State(initialValue: initial)
        if let limitBytes = initial.spaceLimitBytes, limitBytes > 0 {
            let gb = max(1.0, min(512.0, Double(limitBytes) / Double(Self.bytesPerGB)))
            _spaceLimitGB = State(initialValue: gb.rounded())
            _isSpaceLimited = State(initialValue: true)
        } else {
            _spaceLimitGB = State(initialValue: 32.0)
            _isSpaceLimited = State(initialValue: false)
        }
    }

    private var hasChanges: Bool { draftScope != initialLoadedScope }

    public var body: some View {
        MobileForm {
            libraryScopeSection

            if !draftScope.syncEntireLibrary {
                collectionsSection
                specificItemsSection
            }

            spaceLimitSection
            formatSection
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Sync Scope")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        // Going back would throw the choice away without a word. Cancel and Save say what happens.
        .navigationBarBackButtonHidden(hasChanges && !isPresentedAsSheet)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            if isPresentedAsSheet || hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await saveScope() }
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Save")
                    }
                }
                .disabled(isSaving)
            }
        }
        .mobilePresentationSizingPage()
        .task {
            let scheduler = syncManager.scheduler
            async let volumeBytes: Int64? = Task.detached(priority: .utility) {
                scheduler.currentVolumeAvailableBytes()
            }.value
            await syncManager.refreshScopeCatalog()
            availableBytes = await volumeBytes
            syncUntouchedDraftFromManager()
        }
        .onChange(of: syncManager.scope) { _, _ in
            syncUntouchedDraftFromManager()
        }
    }

    private func syncUntouchedDraftFromManager() {
        let latest = syncManager.scope(forPeerID: peerID)
        guard draftScope == initialLoadedScope, latest != initialLoadedScope else { return }
        draftScope = latest
        initialLoadedScope = latest
        if let limitBytes = latest.spaceLimitBytes, limitBytes > 0 {
            let gb = max(1.0, min(512.0, Double(limitBytes) / Double(Self.bytesPerGB)))
            spaceLimitGB = gb.rounded()
            isSpaceLimited = true
        } else {
            spaceLimitGB = 32.0
            isSpaceLimited = false
        }
    }

    // MARK: - Sections

    private var libraryScopeSection: some View {
        Section {
            Toggle("Sync Entire Library", isOn: $draftScope.syncEntireLibrary)
        } footer: {
            Text("Edit what this device holds from either your Mac or this device. The most recent change applies automatically.")
        }
    }

    private var collectionsSection: some View {
        Section("Automatic Collections") {
            Toggle(
                "Most Played",
                isOn: Binding(
                    get: { (draftScope.includeMostPlayedCount ?? 0) > 0 },
                    set: { enabled in
                        draftScope.includeMostPlayedCount = enabled ? (draftScope.includeMostPlayedCount ?? 100) : nil
                    }
                )
            )
            if let mostPlayed = draftScope.includeMostPlayedCount, mostPlayed > 0 {
                Picker("Most Played Count", selection: Binding(
                    get: { mostPlayed },
                    set: { draftScope.includeMostPlayedCount = $0 }
                )) {
                    ForEach(Self.countOptions, id: \.self) { count in
                        Text("\(count) songs").tag(count)
                    }
                }
            }

            Toggle(
                "Recently Added",
                isOn: Binding(
                    get: { (draftScope.includeRecentlyAddedCount ?? 0) > 0 },
                    set: { enabled in
                        draftScope.includeRecentlyAddedCount = enabled ? (draftScope.includeRecentlyAddedCount ?? 100) : nil
                    }
                )
            )
            if let recentlyAdded = draftScope.includeRecentlyAddedCount, recentlyAdded > 0 {
                Picker("Recently Added Count", selection: Binding(
                    get: { recentlyAdded },
                    set: { draftScope.includeRecentlyAddedCount = $0 }
                )) {
                    ForEach(Self.countOptions, id: \.self) { count in
                        Text("\(count) songs").tag(count)
                    }
                }
            }
        }
    }

    private var specificItemsSection: some View {
        Section("Selected Music") {
            NavigationLink {
                ScopeAlbumPickerView(
                    albums: syncManager.availableAlbumsForScope,
                    selectedKeys: $draftScope.albumKeys
                )
            } label: {
                LabeledContent("Albums") {
                    Text(selectionCountLabel(draftScope.albumKeys.count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            NavigationLink {
                ScopeArtistPickerView(
                    artists: syncManager.availableArtistsForScope,
                    selectedArtists: $draftScope.artistNames
                )
            } label: {
                LabeledContent("Artists") {
                    Text(selectionCountLabel(draftScope.artistNames.count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            NavigationLink {
                ScopeManualPlaylistPickerView(
                    playlists: syncManager.availableManualPlaylistsForScope,
                    selectedIDs: $draftScope.manualPlaylistIDs
                )
            } label: {
                LabeledContent("Playlists") {
                    Text(selectionCountLabel(draftScope.manualPlaylistIDs.count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            NavigationLink {
                ScopeSmartPlaylistPickerView(
                    playlists: syncManager.availableSmartPlaylistsForScope,
                    selectedIDs: $draftScope.smartPlaylistIDs
                )
            } label: {
                LabeledContent("Smart Playlists") {
                    Text(selectionCountLabel(draftScope.smartPlaylistIDs.count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private var spaceLimitSection: some View {
        Section {
            Toggle("Limit Sync Space", isOn: $isSpaceLimited)
                .onChange(of: isSpaceLimited) { _, limited in
                    draftScope.spaceLimitBytes = limited ? Int64(spaceLimitGB) * Self.bytesPerGB : nil
                }

            if isSpaceLimited {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Maximum Space")
                        Spacer()
                        Text("\(Int(spaceLimitGB)) GB")
                            .font(.body.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    Slider(value: $spaceLimitGB, in: 1...512, step: 1) {
                        Text("Maximum Space in GB")
                    }
                    .onChange(of: spaceLimitGB) { _, newGB in
                        draftScope.spaceLimitBytes = Int64(newGB) * Self.bytesPerGB
                    }
                    .accessibilityValue("\(Int(spaceLimitGB)) gigabytes")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.presetLimitGBs, id: \.self) { preset in
                                let isPresetSelected = Int(spaceLimitGB) == preset
                                Button {
                                    spaceLimitGB = Double(preset)
                                    draftScope.spaceLimitBytes = Int64(preset) * Self.bytesPerGB
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    Text("\(preset) GB")
                                        .frame(minHeight: 28)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .tint(isPresetSelected ? palette.accentColor : palette.secondaryInk)
                                .mobilePointerHover(.highlight)
                                .accessibilityAddTraits(isPresetSelected ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                LabeledContent("Space Limit", value: String(localized: "Unlimited"))
            }

            if let availableBytes {
                LabeledContent("Available on Device") {
                    Text(formattedBytes(availableBytes))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Storage Limit")
        } footer: {
            Text("If storage runs low while syncing, SonoKeep pauses safely and tells you how much space to free.")
        }
    }

    private var formatSection: some View {
        Section {
            Toggle("Save Space (AAC 256)", isOn: $draftScope.saveSpaceTranscodeAAC256)
        } header: {
            Text("Audio Format")
        } footer: {
            Text("Your Mac sends lossless songs as smaller copies (AAC, 256 kbps). The originals on your Mac stay as they are. Songs that are already compressed, such as MP3, are sent unchanged.")
        }
    }

    // MARK: - Actions & Formatting

    private func saveScope() async {
        isSaving = true
        var finalScope = draftScope
        finalScope.spaceLimitBytes = isSpaceLimited ? Int64(spaceLimitGB) * Self.bytesPerGB : nil
        let manager = syncManager
        let macToTell = await manager.saveScope(finalScope, forPeerID: peerID)
        isSaving = false
        dismiss()
        // The Mac may be asleep. Nobody has to wait for that.
        if let macToTell {
            Task { await manager.sendScope(finalScope, toPeerID: macToTell) }
        }
    }

    private func selectionCountLabel(_ count: Int) -> String {
        count == 0 ? String(localized: "None") : String(localized: "\(count) selected")
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        fileSizeText(bytes)
    }
}

// MARK: - Multi-Select Subviews

/// The albums that match what was typed. The page is drawn again at every tap on an album, and going through all of
/// them each time made the check mark wait.
final class ScopeAlbumMatches {
    private var known: (albums: [GroupedAlbum], query: String, found: [GroupedAlbum])?

    func albums(_ albums: [GroupedAlbum], matching typed: String) -> [GroupedAlbum] {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return albums }
        if let known, known.query == query, known.albums == albums {
            // The same array again compares at once the next time.
            self.known?.albums = albums
            return known.found
        }
        let found = albums.filter {
            $0.title.localizedStandardContains(query)
                || $0.albumArtist.localizedStandardContains(query)
        }
        known = (albums, query, found)
        return found
    }
}

/// The artists of the library and the chosen ones it does not know, in order. Sorting thousands of names takes longer
/// than a frame, so it only happens when a name came or went, not at every tap and every letter.
final class ScopeArtistNames {
    private var library: (artists: [String], names: Set<String>)?
    private var sorted: (others: Set<String>, names: [String])?
    private var matches: (query: String, names: [String])?

    func names(in artists: [String], chosen: Set<String>, matching typed: String) -> [String] {
        let all = sortedNames(artists, chosen: chosen)
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        if let matches, matches.query == query { return matches.names }
        let found = all.filter { $0.localizedStandardContains(query) }
        matches = (query, found)
        return found
    }

    private func sortedNames(_ artists: [String], chosen: Set<String>) -> [String] {
        let known: Set<String>
        if let library, library.artists == artists {
            known = library.names
            self.library?.artists = artists
        } else {
            known = Set(artists)
            library = (artists, known)
            sorted = nil
        }
        let others = chosen.subtracting(known)
        if let sorted, sorted.others == others { return sorted.names }
        // They arrive in order, and sorting names that are in order already is quick.
        let base = known.count == artists.count ? artists : Array(known)
        let names = (base + Array(others)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        sorted = (others, names)
        matches = nil
        return names
    }
}

private struct ScopeAlbumPickerView: View {
    let albums: [GroupedAlbum]
    @Binding var selectedKeys: Set<String>
    @State private var query: String = ""
    @State private var matches = ScopeAlbumMatches()
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        let filteredAlbums = matches.albums(albums, matching: query)
        MobileList {
            if filteredAlbums.isEmpty, !albums.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if filteredAlbums.isEmpty {
                ContentUnavailableView(
                    "No Albums Available",
                    systemImage: "square.stack",
                    description: Text("Sync with your Mac or import music to choose specific albums.")
                )
            } else {
                ForEach(filteredAlbums) { album in
                    let isSelected = selectedKeys.contains(album.id)
                    Button {
                        if isSelected {
                            selectedKeys.remove(album.id)
                        } else {
                            selectedKeys.insert(album.id)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title.shownName)
                                    .foregroundStyle(Color.primary)
                                Text(album.albumArtist.shownName)
                                    .font(.footnote)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer(minLength: 8)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Albums")
        .iPadNowPlayingToolbarItem()
        .searchable(text: $query, prompt: "Filter albums")
    }
}

private struct ScopeArtistPickerView: View {
    let artists: [String]
    @Binding var selectedArtists: Set<String>
    @State private var query: String = ""
    @State private var customArtistName: String = ""
    @State private var names = ScopeArtistNames()
    @Environment(\.mobileThemePalette) private var palette

    private func addCustomArtist() {
        let cleaned = customArtistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        selectedArtists.insert(cleaned)
        customArtistName = ""
    }

    var body: some View {
        let allDisplayArtists = names.names(in: artists, chosen: selectedArtists, matching: query)
        MobileList {
            Section("Add Artist Name") {
                HStack(spacing: 12) {
                    TextField("Artist name on Mac", text: $customArtistName)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(addCustomArtist)

                    Button {
                        addCustomArtist()
                    } label: {
                        Text("Add")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .mobilePointerHover(.highlight)
                    .disabled(customArtistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("Artists") {
                if allDisplayArtists.isEmpty, !query.isEmpty, !artists.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if allDisplayArtists.isEmpty {
                    Text("No artists loaded yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(allDisplayArtists, id: \.self) { artist in
                        let isSelected = selectedArtists.contains(artist)
                        Button {
                            if isSelected {
                                selectedArtists.remove(artist)
                            } else {
                                selectedArtists.insert(artist)
                            }
                        } label: {
                            HStack {
                                Text(artist)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(palette.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Artists")
        .iPadNowPlayingToolbarItem()
        .searchable(text: $query, prompt: "Filter artists")
    }
}

private struct ScopeManualPlaylistPickerView: View {
    let playlists: [ManualPlaylist]
    @Binding var selectedIDs: Set<UUID>
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        MobileList {
            if playlists.isEmpty {
                ContentUnavailableView(
                    "No Playlists",
                    systemImage: "list.bullet",
                    description: Text("Manual playlists synced from your Mac will appear here.")
                )
            } else {
                ForEach(playlists) { playlist in
                    let isSelected = selectedIDs.contains(playlist.id)
                    Button {
                        if isSelected {
                            selectedIDs.remove(playlist.id)
                        } else {
                            selectedIDs.insert(playlist.id)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name)
                                    .foregroundStyle(Color.primary)
                                Text(MobileLibraryFormatting.songCountLabel(playlist.trackIDs.count))
                                    .font(.footnote)
                                    .foregroundStyle(Color.secondary)
                                    .monospacedDigit()
                            }
                            Spacer(minLength: 8)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Playlists")
        .iPadNowPlayingToolbarItem()
    }
}

private struct ScopeSmartPlaylistPickerView: View {
    let playlists: [SmartPlaylist]
    @Binding var selectedIDs: Set<UUID>
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        MobileList {
            if playlists.isEmpty {
                ContentUnavailableView(
                    "No Smart Playlists",
                    systemImage: "gearshape.2",
                    description: Text("Smart playlists synced from your Mac will appear here.")
                )
            } else {
                ForEach(playlists) { playlist in
                    let isSelected = selectedIDs.contains(playlist.id)
                    Button {
                        if isSelected {
                            selectedIDs.remove(playlist.id)
                        } else {
                            selectedIDs.insert(playlist.id)
                        }
                    } label: {
                        HStack {
                            Text(playlist.name)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Smart Playlists")
        .iPadNowPlayingToolbarItem()
    }
}
