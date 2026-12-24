import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

public struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    @AppStorage("sidebar.library.expanded") private var libraryExpanded = true
    @AppStorage("sidebar.listen.expanded") private var listenExpanded = true
    @AppStorage("sidebar.browse.expanded") private var browseExpanded = true
    @AppStorage("sidebar.playlists.expanded") private var playlistsExpanded = true
    @AppStorage("sidebar.smartPlaylists.expanded") private var smartPlaylistsExpanded = true
    @AppStorage("sidebar.devices.expanded") private var devicesExpanded = true
    @AppStorage("sidebar.tools.expanded") private var toolsExpanded = false
    @AppStorage("sidebar.sources.expanded") private var sourcesExpanded = true

    private enum PendingDestructiveAction: Identifiable {
        case deleteManualPlaylist(ManualPlaylist)
        case deleteSmartPlaylist(SmartPlaylist)
        case deletePlaylistFolder(PlaylistFolder)
        case removeSourceAndDeleteTracks(LibrarySource)

        var id: String {
            switch self {
            case .deleteManualPlaylist(let p): return "mp-\(p.id.uuidString)"
            case .deleteSmartPlaylist(let sp): return "sp-\(sp.id.uuidString)"
            case .deletePlaylistFolder(let f): return "pf-\(f.id.uuidString)"
            case .removeSourceAndDeleteTracks(let s): return "src-\(s.id.uuidString)"
            }
        }

        var title: String {
            switch self {
            case .deleteManualPlaylist(let p): return String(localized: "Delete Playlist “\(p.name)”?")
            case .deleteSmartPlaylist(let sp): return String(localized: "Delete Smart Playlist “\(sp.name)”?")
            case .deletePlaylistFolder(let f): return String(localized: "Delete Folder “\(f.name)”?")
            case .removeSourceAndDeleteTracks(let s): return String(localized: "Remove “\(s.name)” and Remove Tracks from Library?")
            }
        }

        var message: String {
            switch self {
            case .deleteManualPlaylist:
                return String(localized: "This deletes the playlist. Your audio files and library tracks will not be removed.")
            case .deleteSmartPlaylist:
                return String(localized: "This deletes the smart playlist rules. Your audio files and library tracks will not be removed.")
            case .deletePlaylistFolder:
                return String(localized: "This deletes the playlist folder. Playlists inside it will remain in your library.")
            case .removeSourceAndDeleteTracks:
                return String(localized: "This removes the source and removes all of its indexed track entries from SonoKeep’s library. Audio files on disk will not be deleted.")
            }
        }

        var confirmTitle: String {
            switch self {
            case .deleteManualPlaylist: return String(localized: "Delete Playlist")
            case .deleteSmartPlaylist: return String(localized: "Delete Smart Playlist")
            case .deletePlaylistFolder: return String(localized: "Delete Folder")
            case .removeSourceAndDeleteTracks: return String(localized: "Remove Source & Remove Tracks")
            }
        }
    }

    @State private var renamingPlaylist: ManualPlaylist?
    @State private var renameText: String = ""
    @State private var renamingSmartPlaylist: SmartPlaylist?
    @State private var smartRenameText: String = ""
    @State private var renamingFolder: PlaylistFolder?
    @State private var folderRenameText: String = ""
    @State private var pendingDestructiveAction: PendingDestructiveAction?

    public init() {}

    private func selectDestination(_ newValue: SidebarDestination) {
        if case .insights = newValue, case .insights = appState.destination {
            return
        }
        appState.destination = newValue
    }

    private var shouldShowInboxRow: Bool {
        appState.shouldShowInboxSidebarRow
    }

    private var shouldShowClassicalRow: Bool {
        if case .classical = appState.destination { return true }
        return appState.hasClassicalTracks
    }

    @Environment(\.colorSchemeContrast) private var contrast

    private func isDestinationSelected(_ destination: SidebarDestination) -> Bool {
        if case .insights = destination, case .insights = appState.destination {
            return true
        }
        return appState.destination == destination
    }

    @State private var narrow = true
    @State private var artworkExpanded = true

    private func visible(_ section: SidebarSectionID) -> Bool {
        guard appState.studioWorkspace.hideEmptySidebarSections else { return true }
        switch section {
        case .playlists: return !appState.manualPlaylists.isEmpty || !appState.playlistFolders.isEmpty
        case .smartPlaylists: return !appState.smartPlaylists.isEmpty
        case .sources: return !appState.sources.isEmpty
        default: return true
        }
    }

    @ViewBuilder private var artworkCard: some View {
        let mode = appState.studioWorkspace.sidebarArtworkMode
        if mode != .off, let track = appState.currentTrack {
            DisclosureGroup("Now Playing", isExpanded: $artworkExpanded) {
                VStack(alignment: .leading, spacing: 5) {
                    if mode == .sleeve {
                        CachedArtworkView(hash: track.artworkHash, fallbackPath: track.filePath,
                                          size: narrow ? 136 : 174, cornerRadius: palette.coverRadius)
                    }
                    HStack {
                        if mode == .compact {
                            CachedArtworkView(hash: track.artworkHash, fallbackPath: track.filePath, size: 36, cornerRadius: palette.coverRadius)
                        }
                        VStack(alignment: .leading) {
                            Text(track.displayTitle).fontWeight(.medium)
                            Text(track.artistDisplay).foregroundStyle(palette.secondaryInk)
                        }.lineLimit(1)
                    }
                }
            }.font(.caption).padding(10)
        }
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if shouldShowInboxRow {
                    inboxSection
                }
                ForEach(appState.preferences.sidebarConfig.visibleSections()) { sectionID in
                    if visible(sectionID) { sectionView(for: sectionID) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.width, initial: true) { _, width in narrow = width < 228 }
        })
        .background((palette.resolved?.surfaces.sidebar.color ?? palette.background).ignoresSafeArea())
        .onDeleteCommand {
            handleSidebarDeleteCommand()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                artworkCard
                sidebarBottomActionBar
            }
            .background(palette.resolved?.surfaces.sidebar.color ?? palette.background)
        }
        .sheet(item: $renamingPlaylist) { playlist in
            RenameItemSheet(
                title: String(localized: "Rename Playlist"),
                initialName: playlist.name,
                text: $renameText,
                onSave: { newName in
                    Task { await commitPlaylistRename(playlist, to: newName) }
                }
            )
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $renamingSmartPlaylist) { sp in
            RenameItemSheet(
                title: String(localized: "Rename Smart Playlist"),
                initialName: sp.name,
                text: $smartRenameText,
                onSave: { newName in
                    Task { await commitSmartPlaylistRename(sp, to: newName) }
                }
            )
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $renamingFolder) { folder in
            RenameItemSheet(
                title: String(localized: "Rename Playlist Folder"),
                initialName: folder.name,
                text: $folderRenameText,
                onSave: { newName in
                    Task { await commitFolderRename(folder, to: newName) }
                }
            )
            .skThemedPresentation(appState: appState)
        }
        .confirmationDialog(
            pendingDestructiveAction?.title ?? "",
            isPresented: Binding(
                get: { pendingDestructiveAction != nil },
                set: { if !$0 { pendingDestructiveAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = pendingDestructiveAction {
                Button(action.confirmTitle, role: .destructive) {
                    pendingDestructiveAction = nil
                    executeDestructiveAction(action)
                }
                Button("Cancel", role: .cancel) {
                    pendingDestructiveAction = nil
                }
            }
        } message: {
            if let action = pendingDestructiveAction {
                Text(action.message)
            }
        }
    }

    // MARK: - Native Collapsible Sections (Library → Listen → Browse → Playlists → Smart Playlists → Devices → Tools → Sources)

    private var sidebarBottomActionBar: some View {
        HStack(spacing: 6) {
            Menu {
                Button("New Playlist…") {
                    appState.activeSheet = .newManualPlaylist
                }
                Button("New Smart Playlist…") {
                    appState.activeSheet = .smartPlaylistEditor(nil)
                }
                Button("New Playlist Folder…") {
                    appState.activeSheet = .newPlaylistFolder
                }
                Divider()
                Button("Add Music Folder…") {
                    appState.activeSheet = .addSource
                }
            } label: {
                Label("Add", systemImage: "plus").labelStyle(.titleAndIcon)
                    .font(.system(size: 12, weight: .medium, design: palette.fontDesign))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add Playlist, Smart Playlist, Folder, or Music Folder")
            .accessibilityLabel("Add Playlist, Smart Playlist, Folder, or Music Folder")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
    }

    private var inboxSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarRow(.inbox, title: String(localized: "Inbox"), icon: "tray", badgeCount: appState.inboxAlbumCount)
                .accessibilityLabel(
                    appState.inboxAlbumCount > 0
                        ? "Inbox, \(countText(appState.inboxAlbumCount, "album"))"
                        : "Inbox"
                )
        }
    }

    // MARK: - Dynamic Section Dispatcher

    @ViewBuilder
    private func sectionView(for sectionID: SidebarSectionID) -> some View {
        switch sectionID {
        case .library:
            librarySection
        case .listen:
            listenSection
        case .browse:
            browseSection
        case .playlists:
            playlistsSection
        case .smartPlaylists:
            smartPlaylistsSection
        case .devices:
            devicesSection
        case .tools:
            toolsSection
        case .sources:
            sourcesSection
        }
    }

    private var sidebarConfig: SidebarCustomization {
        appState.preferences.sidebarConfig
    }

    @ViewBuilder
    private func sectionHeaderContextMenu(for sectionID: SidebarSectionID) -> some View {
        if sidebarConfig.canHideSection(sectionID) {
            Button("Hide “\(sectionID.displayName)” Section") {
                _ = appState.setSidebarSectionVisible(sectionID, visible: false)
            }
        }
        Button("Customize Sidebar…") {
            appState.isSidebarCustomizationSheetPresented = true
        }
    }

    @ViewBuilder
    private func collapsibleSidebarSection<SectionContent: View, MenuContent: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> SectionContent,
        @ViewBuilder headerContextMenu: () -> MenuContent
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) section")
            .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
            .contextMenu {
                headerContextMenu()
            }

            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: 2) {
                    content()
                }
            }
        }
    }

    private var librarySection: some View {
        collapsibleSidebarSection(String(localized: "Library"), isExpanded: $libraryExpanded) {
            ForEach(sidebarConfig.visibleItems(in: .library)) { item in
                configuredItemRow(item)
            }
        } headerContextMenu: {
            sectionHeaderContextMenu(for: .library)
        }
    }

    private var listenSection: some View {
        collapsibleSidebarSection(String(localized: "Listen"), isExpanded: $listenExpanded) {
            ForEach(sidebarConfig.visibleItems(in: .listen)) { item in
                configuredItemRow(item)
            }
        } headerContextMenu: {
            sectionHeaderContextMenu(for: .listen)
        }
    }

    private var livePortableDevices: [PairedDeviceDescriptor] {
        appState.pairedDevices.filter { !$0.kind.isComingSoon }
    }

    private var devicesSection: some View {
        collapsibleSidebarSection(String(localized: "Devices"), isExpanded: $devicesExpanded) {
            if livePortableDevices.isEmpty {
                sidebarRow(.devices, title: narrow ? String(localized: "Portable Sync") : String(localized: "Portable & Folder Sync"), icon: "externaldrive")
            } else {
                ForEach(livePortableDevices) { device in
                    sidebarRow(.device(device.id), title: device.name, icon: device.kind.systemImage)
                }
            }
        } headerContextMenu: {
            sectionHeaderContextMenu(for: .devices)
        }
    }

    private var playlistsSection: some View {
        collapsibleSidebarSection(String(localized: "Playlists"), isExpanded: $playlistsExpanded) {
            let rootFolders = appState.playlistFolders
                .filter { $0.parentFolderID == nil }
                .sorted { ($0.sortOrder, $0.name.lowercased()) < ($1.sortOrder, $1.name.lowercased()) }
            let rootPlaylists = appState.manualPlaylists
                .filter { $0.folderID == nil }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            ForEach(rootFolders) { folder in
                PlaylistFolderDisclosureRow(
                    folder: folder,
                    allFolders: appState.playlistFolders,
                    allPlaylists: appState.manualPlaylists,
                    onPlay: { playlist in Task { await playManualPlaylist(playlist) } },
                    onRenamePlaylist: { playlist in
                        renameText = playlist.name
                        renamingPlaylist = playlist
                    },
                    onExportM3U8: { playlist in exportPlaylistM3U8(playlist) },
                    onDeletePlaylist: { playlist in
                        pendingDestructiveAction = .deleteManualPlaylist(playlist)
                    },
                    onRenameFolder: { f in
                        folderRenameText = f.name
                        renamingFolder = f
                    },
                    onDeleteFolder: { f in
                        pendingDestructiveAction = .deletePlaylistFolder(f)
                    },
                    onCreatePlaylistInFolder: { f in
                        Task {
                            let existingIDs = Set(appState.manualPlaylists.map(\.id))
                            await appState.createManualPlaylist(name: String(localized: "Untitled Playlist"), folderID: f.id)
                            if let created = appState.manualPlaylists.first(where: { !existingIDs.contains($0.id) }) {
                                renameText = created.name
                                renamingPlaylist = created
                            }
                        }
                    }
                )
            }

            ForEach(rootPlaylists) { playlist in
                ManualPlaylistSidebarRow(
                    playlist: playlist,
                    onPlay: { Task { await playManualPlaylist(playlist) } },
                    onRename: {
                        renameText = playlist.name
                        renamingPlaylist = playlist
                    },
                    onExportM3U8: { exportPlaylistM3U8(playlist) },
                    onDelete: { pendingDestructiveAction = .deleteManualPlaylist(playlist) }
                )
            }
        } headerContextMenu: {
            Button("New Playlist…") {
                appState.activeSheet = .newManualPlaylist
            }
            Button("New Playlist Folder…") {
                appState.activeSheet = .newPlaylistFolder
            }
            Divider()
            sectionHeaderContextMenu(for: .playlists)
        }
    }

    private var smartPlaylistsSection: some View {
        collapsibleSidebarSection(String(localized: "Smart Playlists"), isExpanded: $smartPlaylistsExpanded) {
            ForEach(appState.smartPlaylists) { sp in
                let dest = SidebarDestination.smartPlaylist(sp.id)
                let selected = isDestinationSelected(dest)
                Button {
                    selectDestination(dest)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .font(.system(size: max(12, textSize.bodyFontSize - 0.5), weight: selected ? .medium : .regular))
                            .foregroundStyle(selected ? palette.accentText : palette.secondaryInk)
                            .frame(width: 16)
                        Text(sp.name)
                            .font(SKTokens.bodyFont(textSize, weight: selected ? .medium : .regular))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
                    .modifier(SidebarRowHoverHighlight(isSelected: selected))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onMiddleClick(enabled: appState.preferences.playbackGestures.middleClickOpensSidebarInNewTab) {
                    appState.handleSidebarMiddleClick(destination: dest)
                }
                .contextMenu {
                    Button("Open in New Tab  (Middle-click)") {
                        appState.openNewTab(destination: dest)
                    }
                    Divider()
                    Button("Play Smart Playlist") {
                        Task { await playSmartPlaylist(sp) }
                    }
                    Button("Play Next") {
                        Task {
                            let tracks = await resolveSmartPlaylistTracks(sp)
                            if !tracks.isEmpty { appState.playNext(tracks) }
                        }
                    }
                    Button("Add to Queue") {
                        Task {
                            let tracks = await resolveSmartPlaylistTracks(sp)
                            if !tracks.isEmpty { appState.appendToQueue(tracks) }
                        }
                    }
                    Divider()
                    Button("Edit Rules…") {
                        appState.activeSheet = .smartPlaylistEditor(sp)
                    }
                    Button("Rename…") {
                        smartRenameText = sp.name
                        renamingSmartPlaylist = sp
                    }
                    Button("Duplicate") {
                        Task { await duplicateSmartPlaylist(sp) }
                    }
                    Button("Export M3U8…") {
                        exportSmartPlaylistM3U8(sp)
                    }
                    Divider()
                    Button("Delete", role: .destructive) {
                        pendingDestructiveAction = .deleteSmartPlaylist(sp)
                    }
                }
                .accessibilityLabel("Smart Playlist \(sp.name)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } headerContextMenu: {
            Button("New Smart Playlist…") {
                appState.activeSheet = .smartPlaylistEditor(nil)
            }
            Divider()
            sectionHeaderContextMenu(for: .smartPlaylists)
        }
    }

    private var browseSection: some View {
        collapsibleSidebarSection(String(localized: "Browse"), isExpanded: $browseExpanded) {
            ForEach(sidebarConfig.visibleItems(in: .browse)) { item in
                configuredItemRow(item)
            }
        } headerContextMenu: {
            sectionHeaderContextMenu(for: .browse)
        }
    }

    private var toolsSection: some View {
        collapsibleSidebarSection(String(localized: "Tools"), isExpanded: $toolsExpanded) {
            ForEach(sidebarConfig.visibleItems(in: .tools)) { item in
                configuredItemRow(item)
            }
        } headerContextMenu: {
            sectionHeaderContextMenu(for: .tools)
        }
    }

    private var sourcesSection: some View {
        collapsibleSidebarSection(String(localized: "Sources"), isExpanded: $sourcesExpanded) {
            if appState.sources.isEmpty {
                Button {
                    appState.activeSheet = .addSource
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: max(12, textSize.bodyFontSize - 0.5)))
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 16)
                        Text("Add Music Folder…")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
                    .modifier(SidebarRowHoverHighlight(isSelected: false))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ForEach(appState.sources) { source in
                    let dest = SidebarDestination.source(source.id)
                    let selected = isDestinationSelected(dest)
                    Button {
                        selectDestination(dest)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(source.isOnline ? (selected ? palette.accentText : palette.ink) : palette.tertiaryInk)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Image(systemName: sourceIcon(for: source))
                                .font(.system(size: max(12, textSize.bodyFontSize - 0.5), weight: selected ? .medium : .regular))
                                .foregroundStyle(selected ? palette.accentText : palette.secondaryInk)
                                .frame(width: 16)
                            Text(source.name)
                                .font(SKTokens.bodyFont(textSize, weight: selected ? .medium : .regular))
                                .lineLimit(1)
                                .foregroundStyle(source.isOnline ? palette.ink : palette.secondaryInk)
                            Spacer(minLength: 4)
                            if source.isInbox {
                                Text("Inbox")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            if !source.isOnline {
                                Text("Offline")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
                        .modifier(SidebarRowHoverHighlight(isSelected: selected))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onMiddleClick(enabled: appState.preferences.playbackGestures.middleClickOpensSidebarInNewTab) {
                        appState.handleSidebarMiddleClick(destination: .source(source.id))
                    }
                    .help("\(source.rootPath) (\(source.isOnline ? String(localized: "Online") : String(localized: "Offline")))")
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Source \(source.name)")
                    .accessibilityValue(source.isOnline ? "Online" : "Offline")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .contextMenu {
                        Button("Open in New Tab  (Middle-click)") {
                            appState.openNewTab(destination: .source(source.id))
                        }
                        Divider()
                        if !source.isOnline {
                            Button("Reconnect Folder…") {
                                reconnectSourceFolder(source)
                            }
                            Divider()
                        }
                        Button("Rescan Source") {
                            Task { await appState.scanSource(source) }
                        }
                        .disabled(!source.isOnline)
                        Button("Reveal in Finder") {
                            FinderIntegration.revealInFinder(urls: [URL(fileURLWithPath: source.rootPath)])
                        }
                        .disabled(!source.isOnline)
                        Divider()
                        Button("Remove Source (Keep Tracks)") {
                            Task { await appState.removeSource(source, deleteTracks: false) }
                        }
                        Button("Remove Source & Remove Tracks from Library", role: .destructive) {
                            pendingDestructiveAction = .removeSourceAndDeleteTracks(source)
                        }
                    }
                }
            }
        } headerContextMenu: {
            Button("Add Music Folder…") {
                appState.activeSheet = .addSource
            }
            Divider()
            sectionHeaderContextMenu(for: .sources)
        }
    }

    // MARK: - Row Helper

    @ViewBuilder
    private func configuredItemRow(_ item: SidebarItemID) -> some View {
        switch item {
        case .home:
            sidebarRow(.home, title: item.displayName, icon: item.systemImage, itemID: item)
        case .allTracks:
            sidebarRow(.allTracks, title: item.displayName, icon: item.systemImage, itemID: item)
        case .recentlyAdded:
            sidebarRow(.recentlyAdded, title: item.displayName, icon: item.systemImage, itemID: item)
        case .albums:
            sidebarRow(.albums, title: item.displayName, icon: item.systemImage, itemID: item)
        case .artists:
            sidebarRow(.artists, title: item.displayName, icon: item.systemImage, itemID: item)
        case .genres:
            sidebarRow(.genres, title: item.displayName, icon: item.systemImage, itemID: item)
        case .classical:
            if shouldShowClassicalRow {
                sidebarRow(.classical, title: item.displayName, icon: item.systemImage, itemID: item)
            }
        case .radio:
            sidebarRow(.radio, title: item.displayName, icon: item.systemImage, itemID: item)
        case .insights:
            sidebarRow(.insights(.overview), title: item.displayName, icon: item.systemImage, itemID: item)
        case .folders:
            sidebarRow(.folders, title: item.displayName, icon: item.systemImage, itemID: item)
        case .yearsAndDecades:
            sidebarRow(.yearsAndDecades, title: item.displayName, icon: item.systemImage, itemID: item)
        case .hiResAndFormats:
            sidebarRow(.hiResAndFormats, title: item.displayName, icon: item.systemImage, itemID: item)
        case .tagWorkbench:
            sidebarRow(.tagWorkbench, title: item.displayName, icon: item.systemImage, itemID: item)
        case .libraryHealth:
            sidebarRow(
                .libraryHealth,
                title: item.displayName,
                icon: item.systemImage,
                badgeCount: appState.latestHealthReport?.issues.count ?? 0,
                itemID: item
            )
        case .duplicateFinder:
            sidebarRow(
                .duplicateFinder,
                title: item.displayName,
                icon: item.systemImage,
                badgeCount: appState.latestDuplicateGroups.count,
                itemID: item
            )
        case .importExport:
            sidebarRow(.importExport, title: item.displayName, icon: item.systemImage, itemID: item)
        case .genreCleanup:
            sidebarRow(.genreCleanup, title: item.displayName, icon: item.systemImage, itemID: item)
        case .virtualTags:
            sidebarRow(.virtualTags, title: item.displayName, icon: item.systemImage, itemID: item)
        case .cueAndConverter:
            sidebarRow(.cueAndConverter, title: item.displayName, icon: item.systemImage, itemID: item)
        }
    }

    private func sidebarRow(
        _ destination: SidebarDestination,
        title: String,
        icon: String,
        badgeCount: Int = 0,
        itemID: SidebarItemID? = nil
    ) -> some View {
        let selected = isDestinationSelected(destination)
        return Button {
            selectDestination(destination)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: max(12, textSize.bodyFontSize - 0.5), weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? palette.accentText : palette.secondaryInk)
                    .frame(width: 16)
                Text(title)
                    .font(SKTokens.bodyFont(textSize, weight: selected ? .semibold : .regular))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(SKTokens.monoCaption(textSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(selected ? palette.accentText : palette.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? palette.accentSoftFill : palette.ink.opacity(0.08))
                        )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
            .modifier(SidebarRowHoverHighlight(isSelected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onMiddleClick(enabled: appState.preferences.playbackGestures.middleClickOpensSidebarInNewTab) {
            appState.handleSidebarMiddleClick(destination: destination)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Open in New Tab  (Middle-click)") {
                appState.openNewTab(destination: destination)
            }
            Divider()
            if let itemID {
                Button("Hide from Sidebar") {
                    _ = appState.setSidebarItemVisible(itemID, visible: false)
                }
                .disabled(!sidebarConfig.canHideItem(itemID))
                Divider()
            }
            Button("Customize Sidebar…") {
                appState.isSidebarCustomizationSheetPresented = true
            }
        }
    }

    private func sourceIcon(for source: LibrarySource) -> String {
        if source.isNetwork { return "externaldrive.connected.to.line.below" }
        if source.isExternal { return "externaldrive" }
        return "folder"
    }

    // MARK: - Actions

    private func playManualPlaylist(_ playlist: ManualPlaylist) async {
        let tracks = await appState.resolveFullTracks(ids: playlist.trackIDs)
        await appState.playTracks(tracks)
    }

    private func resolveSmartPlaylistTracks(_ sp: SmartPlaylist) async -> [Track] {
        await appState.smartPlaylistTracks(sp)
    }

    private func playSmartPlaylist(_ sp: SmartPlaylist) async {
        let tracks = await resolveSmartPlaylistTracks(sp)
        await appState.playTracks(tracks)
    }

    private func duplicateSmartPlaylist(_ sp: SmartPlaylist) async {
        var copy = sp
        copy.id = UUID()
        copy.name = String(localized: "\(sp.name) Copy")
        copy.dateCreated = Date()
        copy.dateModified = Date()
        await appState.upsertSmartPlaylist(copy)
        appState.showToast(String(localized: "Smart Playlist Duplicated"), detail: copy.name)
    }

    private func commitPlaylistRename(_ playlist: ManualPlaylist, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await appState.renameManualPlaylist(id: playlist.id, to: trimmed)
        appState.showToast(String(localized: "Playlist Renamed"), detail: trimmed)
    }

    private func commitSmartPlaylistRename(_ sp: SmartPlaylist, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = sp
        updated.name = trimmed
        updated.dateModified = Date()
        await appState.upsertSmartPlaylist(updated)
        appState.showToast(String(localized: "Smart Playlist Renamed"), detail: trimmed)
    }

    private func handleSidebarDeleteCommand() {
        switch appState.destination {
        case .manualPlaylist(let id):
            if let playlist = appState.manualPlaylists.first(where: { $0.id == id }) {
                pendingDestructiveAction = .deleteManualPlaylist(playlist)
            }
        case .smartPlaylist(let id):
            if let sp = appState.smartPlaylists.first(where: { $0.id == id }) {
                pendingDestructiveAction = .deleteSmartPlaylist(sp)
            }
        default:
            break
        }
    }

    private func reconnectSourceFolder(_ source: LibrarySource) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Reconnect “\(source.name)”")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await appState.reconnectSource(source, to: url)
        }
    }

    private func exportSmartPlaylistM3U8(_ sp: SmartPlaylist) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Smart Playlist as M3U8")
        panel.nameFieldStringValue = "\(sp.name).m3u8"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8") ?? .plainText]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            let tracks = await resolveSmartPlaylistTracks(sp)
            do {
                try PlaylistFileIO.exportPlaylist(
                    name: sp.name,
                    tracks: tracks,
                    to: url,
                    format: .m3u8,
                    useRelativePaths: true
                )
                appState.showToast(String(localized: "Exported M3U8"), detail: url.lastPathComponent)
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    private func commitFolderRename(_ folder: PlaylistFolder, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await appState.renamePlaylistFolder(id: folder.id, to: trimmed)
    }

    private func executeDestructiveAction(_ action: PendingDestructiveAction) {
        switch action {
        case .deleteManualPlaylist(let playlist):
            Task { await appState.deleteManualPlaylist(id: playlist.id) }
        case .deleteSmartPlaylist(let sp):
            Task { await appState.deleteSmartPlaylist(id: sp.id) }
        case .deletePlaylistFolder(let folder):
            Task { await appState.deletePlaylistFolder(id: folder.id) }
        case .removeSourceAndDeleteTracks(let source):
            Task { await appState.removeSource(source, deleteTracks: true) }
        }
    }

    private func exportPlaylistM3U8(_ playlist: ManualPlaylist) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Playlist as M3U8")
        panel.nameFieldStringValue = "\(playlist.name).m3u8"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8") ?? .plainText]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            let tracks = await appState.resolveFullTracks(ids: playlist.trackIDs)
            do {
                try PlaylistFileIO.exportPlaylist(
                    name: playlist.name,
                    tracks: tracks,
                    to: url,
                    format: .m3u8,
                    useRelativePaths: true
                )
                appState.showToast(String(localized: "Exported M3U8"), detail: url.lastPathComponent)
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }
}

// MARK: - Nested Folder & Drop-Enabled Playlist Rows

private struct PlaylistFolderDisclosureRow: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let folder: PlaylistFolder
    let allFolders: [PlaylistFolder]
    let allPlaylists: [ManualPlaylist]
    let onPlay: (ManualPlaylist) -> Void
    let onRenamePlaylist: (ManualPlaylist) -> Void
    let onExportM3U8: (ManualPlaylist) -> Void
    let onDeletePlaylist: (ManualPlaylist) -> Void
    let onRenameFolder: (PlaylistFolder) -> Void
    let onDeleteFolder: (PlaylistFolder) -> Void
    let onCreatePlaylistInFolder: (PlaylistFolder) -> Void

    @State private var isExpanded = true

    var body: some View {
        let childFolders = allFolders
            .filter { $0.parentFolderID == folder.id }
            .sorted { ($0.sortOrder, $0.name.lowercased()) < ($1.sortOrder, $1.name.lowercased()) }
        let childPlaylists = allPlaylists
            .filter { $0.folderID == folder.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    Image(systemName: "folder")
                        .font(.system(size: max(12, textSize.bodyFontSize - 0.5)))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 16)
                    Text(folder.name)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
                .modifier(SidebarRowHoverHighlight(isSelected: false))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playlist Folder \(folder.name)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .contextMenu {
                Button("New Playlist in Folder") { onCreatePlaylistInFolder(folder) }
                Button("Rename Folder…") { onRenameFolder(folder) }
                Divider()
                Button("Delete Folder", role: .destructive) { onDeleteFolder(folder) }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(childFolders) { sub in
                        PlaylistFolderDisclosureRow(
                            folder: sub,
                            allFolders: allFolders,
                            allPlaylists: allPlaylists,
                            onPlay: onPlay,
                            onRenamePlaylist: onRenamePlaylist,
                            onExportM3U8: onExportM3U8,
                            onDeletePlaylist: onDeletePlaylist,
                            onRenameFolder: onRenameFolder,
                            onDeleteFolder: onDeleteFolder,
                            onCreatePlaylistInFolder: onCreatePlaylistInFolder
                        )
                    }
                    ForEach(childPlaylists) { playlist in
                        ManualPlaylistSidebarRow(
                            playlist: playlist,
                            onPlay: { onPlay(playlist) },
                            onRename: { onRenamePlaylist(playlist) },
                            onExportM3U8: { onExportM3U8(playlist) },
                            onDelete: { onDeletePlaylist(playlist) }
                        )
                    }
                }
                .padding(.leading, 14)
            }
        }
    }
}

private struct ManualPlaylistSidebarRow: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity
    @Environment(\.colorSchemeContrast) private var contrast

    let playlist: ManualPlaylist
    let onPlay: () -> Void
    let onRename: () -> Void
    let onExportM3U8: () -> Void
    let onDelete: () -> Void

    @State private var isDropTargeted = false

    private var isSelected: Bool {
        appState.destination == .manualPlaylist(playlist.id)
    }

    var body: some View {
        Button {
            appState.destination = .manualPlaylist(playlist.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "music.note.list")
                    .font(.system(size: max(12, textSize.bodyFontSize - 0.5), weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                    .frame(width: 16)
                Text(playlist.name)
                    .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding) + 3)
            .modifier(SidebarRowHoverHighlight(isSelected: isSelected, isDropTargeted: isDropTargeted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onMiddleClick(enabled: appState.preferences.playbackGestures.middleClickOpensSidebarInNewTab) {
            appState.handleSidebarMiddleClick(destination: .manualPlaylist(playlist.id))
        }
        .onDrop(of: [.sonoKeepTrackID, .fileURL, .utf8PlainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .contextMenu {
            Button("Open in New Tab  (Middle-click)") {
                appState.openNewTab(destination: .manualPlaylist(playlist.id))
            }
            Divider()
            Button("Play") { onPlay() }
            Button("Play Next") {
                Task {
                    let tracks = await appState.resolveFullTracks(ids: playlist.trackIDs)
                    if !tracks.isEmpty { appState.playNext(tracks) }
                }
            }
            Button("Add to Queue") {
                Task {
                    let tracks = await appState.resolveFullTracks(ids: playlist.trackIDs)
                    if !tracks.isEmpty { appState.appendToQueue(tracks) }
                }
            }
            Divider()
            Button("Rename…") { onRename() }
            if !appState.playlistFolders.isEmpty {
                Menu("Move to Folder") {
                    folderButton(String(localized: "Top Level"), nil)
                    Divider()
                    ForEach(appState.playlistFolders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { folder in
                        folderButton(folder.name, folder.id)
                    }
                }
            }
            Button("Export M3U8…") { onExportM3U8() }
            Divider()
            Button("Delete", role: .destructive) { onDelete() }
        }
        .accessibilityLabel("Playlist \(playlist.name), \(countText(playlist.trackIDs.count, "track"))")
        .accessibilityHint("Drop tracks here to add to playlist")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func folderButton(_ name: String, _ folderID: UUID?) -> some View {
        Button(name) { Task { await appState.moveManualPlaylist(id: playlist.id, toFolder: folderID) } }
            .disabled(playlist.folderID == folderID)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let targetPlaylistID = playlist.id
        let tracksSnapshot = appState.allTracks

        Task {
            var resolvedIDs: [UUID] = []
            var unmatchedFileURLs: [URL] = []
            var pathIndex: [String: UUID]?

            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.sonoKeepTrackID.identifier) {
                    if let str = await loadString(from: provider, typeID: UTType.sonoKeepTrackID.identifier),
                       let uuid = UUID(uuidString: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        resolvedIDs.append(uuid)
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                    if let str = await loadString(from: provider, typeID: UTType.utf8PlainText.identifier) {
                        if let album = AlbumDragPayload.album(in: str) {
                            let albumTracks = await appState.fetchTracksForAlbum(album: album.title, albumArtist: album.artist)
                            resolvedIDs.append(contentsOf: albumTracks.map(\.id))
                            continue
                        }
                        let lines = str.components(separatedBy: .newlines)
                        var matchedAny = false
                        for line in lines {
                            if let uuid = UUID(uuidString: line.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                resolvedIDs.append(uuid)
                                matchedAny = true
                            }
                        }
                        if matchedAny { continue }
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await loadFileURL(from: provider) {
                        if pathIndex == nil {
                            pathIndex = Dictionary(
                                tracksSnapshot.map { (URL(fileURLWithPath: $0.filePath).standardizedFileURL.path.lowercased(), $0.id) },
                                uniquingKeysWith: { first, _ in first }
                            )
                        }
                        let path = url.standardizedFileURL.path.lowercased()
                        if let matchID = pathIndex?[path] {
                            resolvedIDs.append(matchID)
                        } else {
                            unmatchedFileURLs.append(url)
                        }
                    }
                }
            }
            if !resolvedIDs.isEmpty {
                await appState.addTracks(resolvedIDs, toManualPlaylist: targetPlaylistID)
            }
            if !unmatchedFileURLs.isEmpty {
                await appState.importDroppedURLs(unmatchedFileURLs, targetPlaylistID: targetPlaylistID)
            }
        }
        return true
    }

    private func loadString(from provider: NSItemProvider, typeID: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
                if let data, let s = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: s)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct RenameItemSheet: View {
    @Environment(\.skPalette) private var palette
    let title: String
    let initialName: String
    @Binding var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.ink)
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit { saveAndDismiss() }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { saveAndDismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
        .background(palette.background)
        .onAppear {
            if text.isEmpty { text = initialName }
            isFieldFocused = true
        }
    }

    private func saveAndDismiss() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}

private struct SidebarRowHoverHighlight: ViewModifier {
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    let isSelected: Bool
    var isDropTargeted: Bool = false
    @State private var isHovered: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.selectionBackground
                            : (isHovered ? palette.ink.opacity(0.05) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isDropTargeted
                            ? palette.accentText
                            : (isSelected && contrast == .increased ? palette.selectionBorder : Color.clear),
                        lineWidth: isDropTargeted ? 1.5 : 1
                    )
            )
            .onHover { hovering in
                isHovered = hovering
            }
    }
}
