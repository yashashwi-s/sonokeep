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
            case .deleteManualPlaylist(let p): return "Delete Playlist “\(p.name)”?"
            case .deleteSmartPlaylist(let sp): return "Delete Smart Playlist “\(sp.name)”?"
            case .deletePlaylistFolder(let f): return "Delete Folder “\(f.name)”?"
            case .removeSourceAndDeleteTracks(let s): return "Remove “\(s.name)” and Delete Library Tracks?"
            }
        }

        var message: String {
            switch self {
            case .deleteManualPlaylist:
                return "This deletes the playlist. Your audio files and library tracks will not be removed."
            case .deleteSmartPlaylist:
                return "This deletes the smart playlist rules. Your audio files and library tracks will not be removed."
            case .deletePlaylistFolder:
                return "This deletes the playlist folder. Playlists inside it will remain in your library."
            case .removeSourceAndDeleteTracks:
                return "This removes the source and deletes all of its indexed track entries from SonoKeep’s library. Audio files on disk will not be deleted."
            }
        }

        var confirmTitle: String {
            switch self {
            case .deleteManualPlaylist: return "Delete Playlist"
            case .deleteSmartPlaylist: return "Delete Smart Playlist"
            case .deletePlaylistFolder: return "Delete Folder"
            case .removeSourceAndDeleteTracks: return "Remove Source & Tracks"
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

    private var selectionBinding: Binding<SidebarDestination?> {
        Binding(
            get: {
                // P1-5: highlight the single Insights sidebar row for both Overview and Year in Review
                if case .insights = appState.destination {
                    return .insights(.overview)
                }
                return appState.destination
            },
            set: { newValue in
                if let newValue {
                    if case .insights = newValue, case .insights = appState.destination {
                        return
                    }
                    appState.destination = newValue
                }
            }
        )
    }

    private var shouldShowInboxRow: Bool {
        appState.shouldShowInboxSidebarRow
    }

    private var shouldShowClassicalRow: Bool {
        if case .classical = appState.destination { return true }
        return appState.hasClassicalTracks
    }

    public var body: some View {
        List(selection: selectionBinding) {
            if shouldShowInboxRow {
                inboxSection
            }
            ForEach(appState.preferences.sidebarConfig.visibleSections()) { sectionID in
                sectionView(for: sectionID)
            }
        }
        .listStyle(.sidebar)
        .listItemTint(.monochrome)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .onDeleteCommand {
            handleSidebarDeleteCommand()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [palette.background.opacity(0), palette.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 12)
                .allowsHitTesting(false)
                Divider()
                sidebarBottomActionBar
            }
            .background(
                VStack(spacing: 0) {
                    Color.clear.frame(height: 12)
                    palette.background
                }
            )
        }
        .sheet(item: $renamingPlaylist) { playlist in
            RenameItemSheet(
                title: "Rename Playlist",
                initialName: playlist.name,
                text: $renameText,
                onSave: { newName in
                    Task { await commitPlaylistRename(playlist, to: newName) }
                }
            )
        }
        .sheet(item: $renamingSmartPlaylist) { sp in
            RenameItemSheet(
                title: "Rename Smart Playlist",
                initialName: sp.name,
                text: $smartRenameText,
                onSave: { newName in
                    Task { await commitSmartPlaylistRename(sp, to: newName) }
                }
            )
        }
        .sheet(item: $renamingFolder) { folder in
            RenameItemSheet(
                title: "Rename Playlist Folder",
                initialName: folder.name,
                text: $folderRenameText,
                onSave: { newName in
                    Task { await commitFolderRename(folder, to: newName) }
                }
            )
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

    // MARK: - Sections (Library → Playlists → Smart Playlists → Browse → Tools → Sources)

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
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add Playlist, Smart Playlist, Folder, or Music Folder")
            .accessibilityLabel("Add Playlist, Smart Playlist, Folder, or Music Folder")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }

    private func collapsibleSectionHeader(_ title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            if reduceMotion {
                isExpanded.wrappedValue.toggle()
            } else {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.wrappedValue.toggle()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isExpanded.wrappedValue)
                    .accessibilityHidden(true)
            }
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
        .accessibilityHint("Click to expand or collapse section")
    }

    private var inboxSection: some View {
        Section {
            sidebarRow(.inbox, title: "Inbox", icon: "tray", badgeCount: appState.inboxAlbumCount)
                .accessibilityLabel(
                    appState.inboxAlbumCount > 0
                        ? "Inbox, \(appState.inboxAlbumCount) \(appState.inboxAlbumCount == 1 ? "album" : "albums")"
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

    private var librarySection: some View {
        Section {
            if libraryExpanded {
                ForEach(sidebarConfig.visibleItems(in: .library)) { item in
                    configuredItemRow(item)
                }
            }
        } header: {
            collapsibleSectionHeader("Library", isExpanded: $libraryExpanded)
                .contextMenu {
                    sectionHeaderContextMenu(for: .library)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    private var listenSection: some View {
        Section {
            if listenExpanded {
                ForEach(sidebarConfig.visibleItems(in: .listen)) { item in
                    configuredItemRow(item)
                }
            }
        } header: {
            collapsibleSectionHeader("Listen", isExpanded: $listenExpanded)
                .contextMenu {
                    sectionHeaderContextMenu(for: .listen)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    private var livePortableDevices: [PairedDeviceDescriptor] {
        appState.pairedDevices.filter { !$0.kind.isComingSoon }
    }

    private var devicesSection: some View {
        Section {
            if devicesExpanded {
                if livePortableDevices.isEmpty {
                    sidebarRow(.devices, title: "Portable & Folder Sync", icon: "externaldrive")
                } else {
                    ForEach(livePortableDevices) { device in
                        sidebarRow(.device(device.id), title: device.name, icon: device.kind.systemImage)
                    }
                }
            }
        } header: {
            collapsibleSectionHeader("Devices", isExpanded: $devicesExpanded)
                .contextMenu {
                    sectionHeaderContextMenu(for: .devices)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    private var playlistsSection: some View {
        Section {
            if playlistsExpanded {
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
                                await appState.createManualPlaylist(name: "Untitled Playlist", folderID: f.id)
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
            }
        } header: {
            collapsibleSectionHeader("Playlists", isExpanded: $playlistsExpanded)
                .contextMenu {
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
        .sectionNonCollapsibleIfAvailable()
    }

    private var smartPlaylistsSection: some View {
        Section {
            if smartPlaylistsExpanded {
                ForEach(appState.smartPlaylists) { sp in
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        Text(sp.name)
                            .lineLimit(1)
                    }
                    .tag(SidebarDestination.smartPlaylist(sp.id))
                    .contextMenu {
                        Button("Play Smart Playlist") {
                            Task { await playSmartPlaylist(sp) }
                        }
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
                }
            }
        } header: {
            collapsibleSectionHeader("Smart Playlists", isExpanded: $smartPlaylistsExpanded)
                .contextMenu {
                    Button("New Smart Playlist…") {
                        appState.activeSheet = .smartPlaylistEditor(nil)
                    }
                    Divider()
                    sectionHeaderContextMenu(for: .smartPlaylists)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    private var browseSection: some View {
        Section {
            if browseExpanded {
                ForEach(sidebarConfig.visibleItems(in: .browse)) { item in
                    configuredItemRow(item)
                }
            }
        } header: {
            collapsibleSectionHeader("Browse", isExpanded: $browseExpanded)
                .contextMenu {
                    sectionHeaderContextMenu(for: .browse)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    private var toolsSection: some View {
        Section {
            if toolsExpanded {
                ForEach(sidebarConfig.visibleItems(in: .tools)) { item in
                    configuredItemRow(item)
                }
            }
        } header: {
            collapsibleSectionHeader("Tools", isExpanded: $toolsExpanded)
                .contextMenu {
                    sectionHeaderContextMenu(for: .tools)
                }
        }
        .sectionNonCollapsibleIfAvailable()
        .listItemTint(.monochrome)
    }

    private var sourcesSection: some View {
        Section {
            if sourcesExpanded {
                if appState.sources.isEmpty {
                    Button {
                        appState.activeSheet = .addSource
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.badge.plus")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text("Add Music Folder…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(appState.sources) { source in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(source.isOnline ? palette.ink : palette.tertiaryInk)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Image(systemName: sourceIcon(for: source))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(source.name)
                                .font(SKTokens.bodyFont(textSize))
                                .lineLimit(1)
                                .foregroundStyle(source.isOnline ? .primary : .secondary)
                            Spacer(minLength: 4)
                            if source.isInbox {
                                Text("Inbox")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !source.isOnline {
                                Text("Offline")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(SidebarDestination.source(source.id))
                        .help("\(source.rootPath) (\(source.isOnline ? "Online" : "Offline"))")
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Source \(source.name)")
                        .accessibilityValue(source.isOnline ? "Online" : "Offline")
                        .contextMenu {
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
                            Button("Remove Source & Delete Tracks", role: .destructive) {
                                pendingDestructiveAction = .removeSourceAndDeleteTracks(source)
                            }
                        }
                    }
                }
            }
        } header: {
            collapsibleSectionHeader("Sources", isExpanded: $sourcesExpanded)
                .contextMenu {
                    Button("Add Music Folder…") {
                        appState.activeSheet = .addSource
                    }
                    Divider()
                    sectionHeaderContextMenu(for: .sources)
                }
        }
        .sectionNonCollapsibleIfAvailable()
    }

    // MARK: - Row Helper

    @ViewBuilder
    private func configuredItemRow(_ item: SidebarItemID) -> some View {
        switch item {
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
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(title)
                .font(SKTokens.bodyFont(textSize))
                .lineLimit(1)
        }
        .padding(.vertical, CGFloat(rowDensity.sidebarRowVerticalPadding))
        .badge(badgeCount)
        .tag(destination)
        .contextMenu {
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
        let tracks = playlist.trackIDs.compactMap { appState.tracksByID[$0] }
        await appState.playTracks(tracks)
    }

    private func playSmartPlaylist(_ sp: SmartPlaylist) async {
        let sourceNames = Dictionary(uniqueKeysWithValues: appState.sources.map { ($0.id, $0.name) })
        let tracks = appState.smartPlaylistEvaluator.evaluate(
            sp,
            tracks: appState.allTracks,
            virtualTagDefinitions: appState.virtualTags,
            sourceNames: sourceNames
        )
        await appState.playTracks(tracks)
    }

    private func duplicateSmartPlaylist(_ sp: SmartPlaylist) async {
        var copy = sp
        copy.id = UUID()
        copy.name = "\(sp.name) Copy"
        copy.dateCreated = Date()
        copy.dateModified = Date()
        await appState.upsertSmartPlaylist(copy)
        appState.showToast("Smart Playlist Duplicated", detail: copy.name)
    }

    private func commitPlaylistRename(_ playlist: ManualPlaylist, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = playlist
        updated.name = trimmed
        updated.dateModified = Date()
        try? await appState.database.upsertManualPlaylist(updated)
        appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
        appState.showToast("Playlist Renamed", detail: trimmed)
    }

    private func commitSmartPlaylistRename(_ sp: SmartPlaylist, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = sp
        updated.name = trimmed
        updated.dateModified = Date()
        await appState.upsertSmartPlaylist(updated)
        appState.showToast("Smart Playlist Renamed", detail: trimmed)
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
        panel.title = "Reconnect “\(source.name)”"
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
        panel.title = "Export Smart Playlist as M3U8"
        panel.nameFieldStringValue = "\(sp.name).m3u8"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8") ?? .plainText]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let sourceNames = Dictionary(uniqueKeysWithValues: appState.sources.map { ($0.id, $0.name) })
        let tracks = appState.smartPlaylistEvaluator.evaluate(
            sp,
            tracks: appState.allTracks,
            virtualTagDefinitions: appState.virtualTags,
            sourceNames: sourceNames
        )
        do {
            try PlaylistFileIO.exportPlaylist(
                name: sp.name,
                tracks: tracks,
                to: url,
                format: .m3u8,
                useRelativePaths: true
            )
            appState.showToast("Exported M3U8", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func commitFolderRename(_ folder: PlaylistFolder, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = folder
        updated.name = trimmed
        try? await appState.database.upsertPlaylistFolder(updated)
        appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
    }

    private func executeDestructiveAction(_ action: PendingDestructiveAction) {
        switch action {
        case .deleteManualPlaylist(let playlist):
            Task { await appState.deleteManualPlaylist(id: playlist.id) }
        case .deleteSmartPlaylist(let sp):
            Task { await appState.deleteSmartPlaylist(id: sp.id) }
        case .deletePlaylistFolder(let folder):
            Task { await deletePlaylistFolder(folder) }
        case .removeSourceAndDeleteTracks(let source):
            Task { await appState.removeSource(source, deleteTracks: true) }
        }
    }

    private func deletePlaylistFolder(_ folder: PlaylistFolder) async {
        try? await appState.database.deletePlaylistFolder(id: folder.id)
        appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
        appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
    }

    private func exportPlaylistM3U8(_ playlist: ManualPlaylist) {
        let panel = NSSavePanel()
        panel.title = "Export Playlist as M3U8"
        panel.nameFieldStringValue = "\(playlist.name).m3u8"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8") ?? .plainText]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let tracks = playlist.trackIDs.compactMap { appState.tracksByID[$0] }
        do {
            try PlaylistFileIO.exportPlaylist(
                name: playlist.name,
                tracks: tracks,
                to: url,
                format: .m3u8,
                useRelativePaths: true
            )
            appState.showToast("Exported M3U8", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }
}

// MARK: - Nested Folder & Drop-Enabled Playlist Rows

private struct PlaylistFolderDisclosureRow: View {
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

        DisclosureGroup(isExpanded: $isExpanded) {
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
        } label: {
            Label(folder.name, systemImage: "folder")
                .lineLimit(1)
                .listItemTint(.monochrome)
                .contextMenu {
                    Button("New Playlist in Folder") { onCreatePlaylistInFolder(folder) }
                    Button("Rename Folder…") { onRenameFolder(folder) }
                    Divider()
                    Button("Delete Folder", role: .destructive) { onDeleteFolder(folder) }
                }
        }
    }
}

private struct ManualPlaylistSidebarRow: View {
    @EnvironmentObject private var appState: AppState

    let playlist: ManualPlaylist
    let onPlay: () -> Void
    let onRename: () -> Void
    let onExportM3U8: () -> Void
    let onDelete: () -> Void

    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(playlist.name)
                .lineLimit(1)
        }
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: isDropTargeted ? 1.5 : 0)
            )
            .tag(SidebarDestination.manualPlaylist(playlist.id))
            .onDrop(of: [.sonoKeepTrackID, .fileURL, .utf8PlainText], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }
            .contextMenu {
                Button("Play") { onPlay() }
                Button("Play Next") {
                    Task {
                        let tracks = await appState.resolveFullTracks(ids: playlist.trackIDs)
                        if !tracks.isEmpty { appState.playNext(tracks) }
                    }
                }
                Divider()
                Button("Rename…") { onRename() }
                Button("Export M3U8…") { onExportM3U8() }
                Divider()
                Button("Delete", role: .destructive) { onDelete() }
            }
            .accessibilityLabel("Playlist \(playlist.name), \(playlist.trackIDs.count) tracks")
            .accessibilityHint("Drop tracks here to add to playlist")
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
        .onAppear {
            if text.isEmpty { text = initialName }
            isFieldFocused = true
        }
    }

    private func saveAndDismiss() {
        onSave(text)
        dismiss()
    }
}
