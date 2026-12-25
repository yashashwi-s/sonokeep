import SonoKeepCore
import SonoKeepIntegrations
import SwiftUI

public struct MobileOpenSubsonicView: View {
    @Environment(\.mobileOpenSubsonicStore) private var servers
    @Environment(\.mobilePlaybackController) private var playback

    public init() {}

    public var body: some View {
        Group {
            if let servers {
                ServerBrowser(servers: servers, playback: playback)
            } else {
                ContentUnavailableView("Servers Unavailable", systemImage: "server.rack")
            }
        }
        .navigationTitle("OpenSubsonic Servers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ServerBrowser: View {
    enum Tab: String, CaseIterable {
        case albums = "Albums"
        case artists = "Artists"
        case playlists = "Playlists"
        case search = "Search"
    }

    enum AlbumOrder: String, CaseIterable {
        case newest = "Newest"
        case name = "Name"
        case frequent = "Frequent"
        case recent = "Recent"
        case random = "Random"
        case starred = "Starred"

        var listType: String { self == .name ? "alphabeticalByName" : rawValue.lowercased() }
        var title: String { String(localized: String.LocalizationValue(rawValue)) }
    }

    struct SongList: Identifiable, Hashable {
        let id = UUID()
        let title: String
        var artist = ""
        var coverArtID: String?
        let songs: [OpenSubsonicSong]
        let profileID: UUID
    }

    @ObservedObject var servers: MobileOpenSubsonicStore
    let playback: MobilePlaybackController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var adding = false
    @State private var editing: MobileOpenSubsonicServerProfile?
    @State private var deleting: MobileOpenSubsonicServerProfile?
    @State private var clearing = false
    @State private var tab: Tab = .albums
    @State private var order: AlbumOrder = .newest
    @State private var loadedOrder: AlbumOrder?
    @State private var query = ""
    @State private var searchedQuery = ""
    @State private var loadingDetail = false
    @State private var detail: SongList?
    @State private var detailError: String?
    @State private var request: Task<Void, Never>?

    private var busy: Bool {
        servers.isConnecting || servers.isLoadingCatalog || loadingDetail
    }

    var body: some View {
        MobileList {
            serverSection
            if let profile = servers.activeProfile {
                catalogControls(profile)
                if busy { busyRow }
                if let message = detailError ?? servers.lastError {
                    Section {
                        Text(message)
                        Button("Dismiss") {
                            detailError = nil
                            servers.clearError()
                        }
                    }
                }
                catalogResults
                offlineSection(profile)
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .task { await servers.loadSavedCatalog() }
        .sheet(isPresented: $adding) {
            ServerSheet(servers: servers).mobileSheetTheme()
        }
        .sheet(item: $editing) { profile in
            ServerSheet(servers: servers, editing: profile).mobileSheetTheme()
        }
        .navigationDestination(item: $detail) { list in
            ServerSongList(servers: servers, playback: playback, list: list)
        }
        .onChange(of: servers.activeProfileID) { _, _ in
            query = ""
            searchedQuery = ""
            detailError = nil
            detail = nil
            clearing = false // the question was about the other server
            loadedOrder = nil
            tab = .albums
            order = .newest
        }
        .onChange(of: order) { _, next in
            // Before the first connection nothing is asked of the server without a tap on Connect.
            guard isCatalogLive, !busy, next != loadedOrder, let profile = servers.activeProfile else { return }
            loadCatalog(of: profile)
        }
        .confirmationDialog("Delete this server?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { profile in
            Button("Delete Server", role: .destructive) {
                servers.deleteProfile(profile.id)
                ServerDownloads.remove(profileID: profile.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its password and the music downloaded from it are removed from this device. Nothing changes on the server.")
        }
        .confirmationDialog("Delete all saved music from this server?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Delete Music", role: .destructive) {
                let targetProfileID = servers.activeProfile?.id
                servers.clearOfflineCache()
                if let targetProfileID {
                    ServerDownloads.remove(profileID: targetProfileID)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes offline copies for the selected server from this device. Other saved servers and remote files stay intact.")
        }
    }

    private var busyRow: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("Contacting server")
                if servers.loadedAlbumCount > 0 {
                    Text(countText(servers.loadedAlbumCount, "album"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Stop") {
                if loadingDetail { request?.cancel() } else { servers.stopCatalogRequest() }
            }
                .buttonStyle(.bordered)
        }
        .frame(minHeight: 44)
    }

    private var serverSection: some View {
        Section {
            ForEach(servers.profiles) { profile in
                let selected = servers.activeProfile?.id == profile.id
                Button {
                    guard !selected else { return }
                    servers.selectProfile(profile.id)
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.name).font(.headline)
                            Text(URL(string: profile.serverURL)?.host ?? profile.name)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .swipeActions(allowsFullSwipe: false) {
                    Button("Delete") { deleting = profile }.tint(.red)
                    Button("Edit") { editing = profile }
                }
                .contextMenu {
                    Button { editing = profile } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { deleting = profile } label: { Label("Delete", systemImage: "trash") }
                }
            }
            Button { adding = true } label: {
                Label("Add Server", systemImage: "plus.circle").frame(minHeight: 44)
            }
        } header: {
            Text("Saved Servers")
        } footer: {
            Text("Choose a server, then connect to see its music.")
        }
        .disabled(busy)
    }

    private func catalogControls(_ profile: MobileOpenSubsonicServerProfile) -> some View {
        Section {
            MobileFilterChips(options: Tab.allCases, selection: $tab)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            if tab == .search {
                TextField("Search \(profile.name)", text: $query)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { search(query) }
                Button { search(query) } label: {
                    Label("Search Server", systemImage: "magnifyingglass").frame(minHeight: 44)
                }
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                if tab == .albums {
                    Picker("Album order", selection: $order) {
                        ForEach(AlbumOrder.allCases, id: \.self) { value in
                            Text(LocalizedStringKey(value.rawValue)).tag(value)
                        }
                    }
                }
                Button { loadCatalog(of: profile) } label: {
                    Label(isCatalogLive ? "Refresh Catalog" : "Connect & Load Catalog",
                          systemImage: "arrow.clockwise")
                        .frame(minHeight: 44)
                }
            }
            if let status = servers.serverStatusMessage {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text(profile.name)
        }
        .disabled(busy)
    }

    /// Also after a look at another page, when this one starts anew but the server is still in use.
    private var isCatalogLive: Bool {
        loadedOrder != nil
            || (servers.isServerInUse && !servers.isUsingOfflineCatalogSnapshot && !servers.albums.isEmpty)
    }

    private func loadCatalog(of profile: MobileOpenSubsonicServerProfile) {
        let selectedOrder = order
        detailError = nil
        servers.startCatalogRequest {
            guard await servers.testConnection(for: profile),
                  servers.activeProfile?.id == profile.id else { return }
            await servers.loadCatalog(albumListType: selectedOrder.listType)
            if servers.lastError == nil, !Task.isCancelled { loadedOrder = selectedOrder }
        }
    }

    @ViewBuilder
    private var catalogResults: some View {
        switch tab {
        case .albums:
            if !servers.albums.isEmpty || loadedOrder != nil {
                albumRows(servers.albums, title: servers.isUsingOfflineCatalogSnapshot ? String(localized: "Saved Catalog") : (loadedOrder?.title ?? String(localized: "Albums")))
            }
        case .artists:
            if !servers.artists.isEmpty || loadedOrder != nil { artistRows(servers.artists) }
        case .playlists:
            if !servers.playlists.isEmpty || loadedOrder != nil {
                Section("Playlists") {
                    if servers.playlists.isEmpty { Text("No playlists").foregroundStyle(.secondary) }
                    ForEach(servers.playlists) { playlist in
                        Button {
                            openSongs(title: playlist.name) {
                                try await servers.fetchPlaylistDetail(playlistID: playlist.id).songs
                            }
                        } label: {
                            catalogLabel(playlist.name, subtitle: MobileLibraryFormatting.songCountLabel(playlist.songCount),
                                         icon: "music.note.list")
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
            }
        case .search:
            if let results = servers.searchResult, !searchedQuery.isEmpty {
                if results.artists.isEmpty && results.albums.isEmpty && results.songs.isEmpty {
                    ContentUnavailableView.search(text: searchedQuery)
                }
                if !results.songs.isEmpty, let id = servers.activeProfile?.id {
                    Section("Songs") {
                        ServerSongRows(servers: servers, playback: playback, songs: results.songs, profileID: id)
                    }
                }
                if !results.albums.isEmpty { albumRows(results.albums, title: String(localized: "Albums")) }
                if !results.artists.isEmpty { artistRows(results.artists) }
            }
        }
    }

    private func albumRows(_ albums: [OpenSubsonicAlbum], title: String) -> some View {
        Section {
            if albums.isEmpty { Text("No albums").foregroundStyle(.secondary) }
            ForEach(albums) { album in
                Button {
                    openSongs(title: album.name, artist: album.artist, coverArtID: album.coverArt) {
                        try await servers.fetchAlbumDetail(albumID: album.id).songs
                    }
                } label: {
                    catalogLabel(album.name, subtitle: album.artist, icon: "square.stack", coverArtID: album.coverArt)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        } header: {
            Text(title)
        }
    }

    private func artistRows(_ artists: [OpenSubsonicArtist]) -> some View {
        Section("Artists") {
            if artists.isEmpty { Text("No artists").foregroundStyle(.secondary) }
            ForEach(artists) { artist in
                Button { search(artist.name) } label: {
                    catalogLabel(artist.name, subtitle: countText(artist.albumCount, "album"), icon: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Searches this server for the artist")
                .disabled(busy)
            }
        }
    }

    private func catalogLabel(_ title: String, subtitle: String, icon: String, coverArtID: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let coverArtID {
                ServerCover(servers: servers, coverArtID: coverArtID, size: 48, placeholder: icon)
            } else {
                Image(systemName: icon).foregroundStyle(.secondary).mobileIconColumn(24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func search(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty else { return }
        tab = .search
        query = text
        searchedQuery = ""
        detailError = nil
        servers.startCatalogRequest {
            await servers.searchServer(query: text)
            if servers.lastError == nil, !Task.isCancelled { searchedQuery = text }
        }
    }

    private func openSongs(title: String, artist: String = "", coverArtID: String? = nil, load: @escaping @MainActor () async throws -> [OpenSubsonicSong]) {
        guard !busy, let id = servers.activeProfile?.id else { return }
        loadingDetail = true
        detailError = nil
        servers.clearError()
        request = Task {
            defer { loadingDetail = false }
            do {
                let songs = try await load()
                guard id == servers.activeProfile?.id, !Task.isCancelled else { return }
                detail = SongList(title: title, artist: artist, coverArtID: coverArtID, songs: songs, profileID: id)
            } catch {
                guard !Task.isCancelled else { return }
                detailError = MobileOpenSubsonicStore.plainMessage(error, fallback: String(localized: "Couldn’t load songs."))
            }
        }
    }

    private func offlineSection(_ profile: MobileOpenSubsonicServerProfile) -> some View {
        Section("Quality & Downloads") {
            Picker("Wi-Fi Quality", selection: Binding(
                get: { profile.wifiTranscodeProfile },
                set: { next in
                    servers.updateTranscodeProfiles(wifi: next, cellular: profile.cellularTranscodeProfile, for: profile.id)
                }
            )) {
                ForEach(OpenSubsonicTranscodeProfile.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }

            Picker("Cellular Quality", selection: Binding(
                get: { profile.cellularTranscodeProfile },
                set: { next in
                    servers.updateTranscodeProfiles(wifi: profile.wifiTranscodeProfile, cellular: next, for: profile.id)
                }
            )) {
                ForEach(OpenSubsonicTranscodeProfile.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }

            NavigationLink {
                ServerDownloadsView(servers: servers, playback: playback, profileID: profile.id)
            } label: {
                Label("Downloads", systemImage: "arrow.down.circle").frame(minHeight: 44)
            }
            // The songs that are on their way open a page of their own, and it would come up over this one.
            .disabled(loadingDetail)

            let pinnedText = fileSizeText(servers.pinnedCacheBytes)
            let rollingText = fileSizeText(servers.rollingCacheBytes)
            let budget = ByteCountFormatter.string(fromByteCount: Int64(profile.maxOfflineCacheMB) * 1_048_576,
                                                   countStyle: .memory)
            VStack(alignment: .leading, spacing: 3) {
                Text("Downloads: \(pinnedText) · \(MobileLibraryFormatting.songCountLabel(servers.pinnedSongIDs.count))")
                    .font(.caption.monospacedDigit())
                Text("Kept automatically: \(rollingText) of \(budget)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let snapshotDate = servers.offlineCatalogUpdatedAt {
                    Text("Catalog saved \(snapshotDate.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)

            Button("Delete Automatically Kept Music") {
                servers.clearOfflineCache(includePinned: false)
            }
            .disabled(servers.rollingCacheBytes == 0 || !servers.downloadingSongIDs.isEmpty)

            Button("Delete All Saved Music", role: .destructive) { clearing = true }
                .disabled(servers.offlineCacheBytes == 0 || !servers.downloadingSongIDs.isEmpty)
        }
    }
}

/// A cover from the server. It is fetched once the server is in use and kept for listening offline.
private struct ServerCover: View {
    @ObservedObject var servers: MobileOpenSubsonicStore
    let coverArtID: String?
    let size: CGFloat
    var placeholder = "music.note"
    @State private var key: String?

    var body: some View {
        ZStack {
            if let key {
                MobileArtworkImage(artworkHash: key, size: size, cornerRadius: 6)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                Image(systemName: placeholder).font(.system(size: size * 0.36)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: "\(coverArtID ?? "")|\(servers.isServerInUse)") {
            key = await servers.fetchCover(forID: coverArtID)
        }
    }
}

/// Adds a server, or changes one that is saved.
private struct ServerSheet: View {
    @ObservedObject var servers: MobileOpenSubsonicStore
    private let editing: MobileOpenSubsonicServerProfile?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    @State private var username: String
    @State private var password = ""
    @State private var budget: Int
    @State private var testing = false
    @State private var status: String?

    init(servers: MobileOpenSubsonicStore, editing: MobileOpenSubsonicServerProfile? = nil) {
        self.servers = servers
        self.editing = editing
        _name = State(initialValue: editing?.name ?? "")
        _address = State(initialValue: editing?.serverURL ?? "")
        _username = State(initialValue: editing?.username ?? "")
        _budget = State(initialValue: max(512, editing?.maxOfflineCacheMB ?? 2048))
    }

    private var url: URL? {
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        return components.url
    }

    private var hasEdits: Bool {
        name != (editing?.name ?? "") || address != (editing?.serverURL ?? "")
            || username != (editing?.username ?? "") || !password.isEmpty
            || budget != max(512, editing?.maxOfflineCacheMB ?? 2048)
    }

    var body: some View {
        NavigationStack {
            MobileForm {
                Section {
                    TextField("Name", text: $name)
                    TextField("Server URL", text: $address, prompt: Text("https://music.example.com"))
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("Username", text: $username)
                        .textContentType(.username).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("Password", text: $password).textContentType(.password)
                } footer: {
                    if !address.isEmpty && url == nil {
                        Text("Enter only the address of the server, for example https://music.example.com. The user name and password have their own fields.")
                    } else if let parsed = url, parsed.scheme?.lowercased() == "http" {
                        if MobileOpenSubsonicStore.isLocalNetworkHost(parsed.host) {
                            Label("Unencrypted HTTP is only recommended on a trusted local network. Use HTTPS whenever possible.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.cautionInk)
                        } else {
                            Label("iOS allows unencrypted addresses only on your own network. Use an address that begins with https.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.criticalInk)
                        }
                    } else if editing != nil {
                        Text("Leave the password empty to keep the saved one.")
                    } else {
                        Text("Works with Navidrome, Jellyfin, Gonic and other Subsonic servers. The password is saved in Keychain when you tap Save.")
                    }
                }
                Section {
                    Stepper(value: $budget, in: 512...32768, step: 512) {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(budget) * 1_048_576, countStyle: .memory))
                            .monospacedDigit()
                    }
                } header: {
                    Text("Space for Automatically Kept Music")
                } footer: {
                    Text("Songs you play stay on this device until this space is full, then the oldest go first. Downloads don’t count.")
                }
                Section {
                    Button { test() } label: {
                        Label("Test Connection", systemImage: "network").frame(minHeight: 44)
                    }
                    .disabled(url == nil)
                    if testing { ProgressView("Testing connection") }
                    if let status { Text(status).font(.callout) }
                }
            }
            .mobileGroupedListSurface()
            .disabled(testing)
            .onChange(of: address) { _, _ in status = nil }
            .onChange(of: username) { _, _ in status = nil }
            .onChange(of: password) { _, _ in status = nil }
            .navigationTitle(editing == nil ? LocalizedStringKey("Add Server") : LocalizedStringKey("Edit Server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let url else { return }
                        do {
                            let profile = try servers.addOrUpdateProfile(existingID: editing?.id, name: name, serverURL: url.absoluteString,
                                username: username, password: password, maxOfflineCacheMB: budget)
                            servers.selectProfile(profile.id)
                            dismiss()
                        } catch {
                            status = UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn’t save server."))
                        }
                    }
                    .disabled(testing || url == nil)
                }
            }
        }
        // Pulling the form to scroll it closes it easily, and everything typed would be gone.
        .interactiveDismissDisabled(hasEdits)
    }

    private var savedPassword: String {
        editing.flatMap { KeychainCredentialStore.load(key: $0.keychainPasswordKey) } ?? ""
    }

    private func test() {
        guard let url else { return }
        testing = true
        status = nil
        // A draft ping must not select a new profile or write credentials on Cancel.
        let client = OpenSubsonicClient(baseURL: url, username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                       password: password.isEmpty ? savedPassword : password)
        Task {
            defer { testing = false }
            do {
                let reply = try await client.ping()
                status = String(localized: "Connected · \(reply.serverType ?? "OpenSubsonic") · API \(reply.version)")
            } catch {
                status = MobileOpenSubsonicStore.plainMessage(error, fallback: String(localized: "Couldn’t connect to this server."))
            }
        }
    }
}

private struct ServerSongList: View {
    @ObservedObject var servers: MobileOpenSubsonicStore
    let playback: MobilePlaybackController?
    let list: ServerBrowser.SongList
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var failure: String?

    private var missing: [OpenSubsonicSong] {
        var seen = Set<String>()
        return list.songs.filter { !(servers.isSongPinned($0.id) && servers.isSongCachedOffline($0.id)) && seen.insert($0.id).inserted }
    }

    var body: some View {
        MobileList {
            if list.songs.isEmpty {
                ContentUnavailableView("No Songs", systemImage: "music.note")
            } else {
                Section { header }
                Section {
                    ServerSongRows(servers: servers, playback: playback, songs: list.songs, profileID: list.profileID)
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(list.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Server Music", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .onChange(of: servers.listDownload == nil) { _, ended in
            guard ended, missing.isEmpty else { return }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        }
    }

    private var isDownloadingThisList: Bool {
        servers.listDownload.map { $0.songIDs == list.songs.map(\.id) } ?? false
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 14) {
            ServerCover(servers: servers, coverArtID: list.coverArtID ?? list.songs.first?.coverArt, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(list.title).font(.headline)
                if !list.artist.isEmpty { Text(list.artist).font(.subheadline).foregroundStyle(.secondary) }
                let seconds = MobileOpenSubsonicStore.totalSeconds(of: list.songs)
                Text("\(MobileLibraryFormatting.songCountLabel(list.songs.count)) · \(MobileLibraryFormatting.totalDurationSummary(seconds))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        Button {
            guard let playback else { return }
            Task {
                await servers.playSongs(list.songs, startingAt: 0, via: playback)
                failure = servers.lastError
            }
        } label: {
            Label("Play", systemImage: "play.fill").frame(minHeight: 44)
        }
        .disabled(playback == nil || servers.activeProfile?.id != list.profileID)
        if let failed = servers.listDownloadFailure, failed.songIDs == list.songs.map(\.id) {
            Label(failed.message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
        }
        if isDownloadingThisList {
            ServerListDownloadRow(servers: servers)
        } else if missing.isEmpty {
            Label("Downloaded", systemImage: "checkmark.circle").foregroundStyle(.secondary).frame(minHeight: 44)
        } else {
            Button { downloadAll() } label: {
                Label("Download All", systemImage: "arrow.down.circle").frame(minHeight: 44)
            }
            .disabled(servers.activeProfile?.id != list.profileID || servers.listDownload != nil)
        }
    }

    private func downloadAll() {
        let servers = servers
        let profileID = list.profileID
        servers.downloadList(list.songs, missing: missing) { song in
            ServerDownloads.record(song, profileID: profileID, paths: servers.cachedSongPathsByID)
        }
    }
}

/// How far "Download All" has come, with a way to end it.
private struct ServerListDownloadRow: View {
    @ObservedObject var servers: MobileOpenSubsonicStore

    var body: some View {
        if let download = servers.listDownload {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("Downloading \(min(download.total, download.done + 1)) of \(download.total)").monospacedDigit()
                    Spacer(minLength: 8)
                    Button("Stop") { servers.stopListDownload() }
                        .buttonStyle(.bordered)
                }
                ProgressView(value: Double(download.done), total: Double(max(1, download.total)))
                Text("When you leave SonoKeep, iOS can pause this. It goes on when you come back.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}

private struct ServerSongRows: View {
    @ObservedObject var servers: MobileOpenSubsonicStore
    let playback: MobilePlaybackController?
    let songs: [OpenSubsonicSong]
    let profileID: UUID
    var offlineOnly = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var message: String?
    @State private var downloadedIDs: Set<String> = []
    @State private var knowsDownloads = false
    @State private var presence = PagePresence()

    var body: some View {
        // Playlist entries may reference the same recording more than once.
        ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
            let cached = servers.isSongCachedOffline(song.id)
            let stoppable = servers.stoppableSongIDs.contains(song.id)
            let downloading = stoppable || servers.downloadingSongIDs.contains(song.id)
            HStack(spacing: 10) {
                Button {
                    guard let playback, servers.activeProfile?.id == profileID else { return }
                    Task {
                        if offlineOnly {
                            // The other downloads follow the one that was tapped.
                            let tracks = songs.compactMap { entry in
                                servers.cachedFileURL(forSongID: entry.id).map { servers.makeTrack(from: entry, localURL: $0) }
                            }
                            guard let file = servers.cachedFileURL(forSongID: song.id),
                                  let start = tracks.firstIndex(where: { $0.filePath == file.path }) else {
                                message = String(localized: "This download is no longer available.")
                                return
                            }
                            await servers.playDownloads(tracks, startingAt: start, via: playback)
                        } else {
                            await servers.playSongs(songs, startingAt: index, via: playback)
                            message = servers.lastError
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.title).font(.body.weight(.medium))
                        if !song.artist.isEmpty { Text(song.artist).font(.subheadline) }
                        Text(quality(song)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(playback == nil || downloading)
                .accessibilityHint(offlineOnly ? "Plays this download" : "Plays from this song")
                if stoppable {
                    ProgressView()
                    Button { servers.stopSongDownload(song.id) } label: {
                        Image(systemName: "stop.circle").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop")
                } else if downloading {
                    ProgressView().frame(width: 44, height: 44)
                        .accessibilityLabel("Downloading \(song.title)")
                } else if servers.isSongPinned(song.id) {
                    Button {
                        servers.unpinSong(song.id, removeFile: false)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Image(systemName: "pin.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Unpin \(song.title) from permanent offline cache")
                } else if offlineOnly || (cached && downloadedIDs.contains(song.id)) {
                    Button { download(song) } label: {
                        Image(systemName: "arrow.down.circle.fill").frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Pin \(song.title) permanently offline")
                } else {
                    // A prefetched song may already have audio but no entry in Downloads.
                    Button { download(song) } label: {
                        Image(systemName: cached ? "arrow.down.circle.fill" : "arrow.down.circle").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(cached ? "Pin \(song.title) permanently offline" : "Pin and download \(song.title) offline")
                }
            }
            .disabled(servers.activeProfile?.id != profileID)
        }
        .onAppear {
            // This runs for every row that scrolls in, and reading the list of downloads takes a while when it is long.
            guard !offlineOnly, !knowsDownloads else { return }
            knowsDownloads = true
            downloadedIDs = Set(ServerDownloads.songs(profileID: profileID).map(\.id))
        }
        .keepsTrack(in: presence)
        .alert("Server Music", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func quality(_ song: OpenSubsonicSong) -> String {
        var parts = [(song.suffix ?? song.contentType ?? "Audio").uppercased()]
        if let rate = song.samplingRate, rate > 0 {
            parts.append("\((Double(rate) / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz")
        }
        if let depth = song.bitDepth, depth > 0 { parts.append("\(depth)-bit") }
        if let bitrate = song.bitRate, bitrate > 0 { parts.append("\(bitrate) kbps") }
        parts.append(MobileLibraryFormatting.trackDuration(Double(song.duration)))
        return parts.joined(separator: " · ")
    }

    private func download(_ song: OpenSubsonicSong) {
        guard servers.activeProfile?.id == profileID else { return }
        servers.downloadSong(song) { problem in
            if let problem {
                let text = MobileOpenSubsonicStore.plainMessage(problem, fallback: String(localized: "Couldn’t download this song."))
                sayAboutDownload(text, of: song)
                return
            }
            guard servers.isSongCachedOffline(song.id) else {
                let text = String(localized: "The song couldn’t be kept on this device. Check the free storage, then try again.")
                sayAboutDownload(text, of: song)
                return
            }
            ServerDownloads.record(song, profileID: profileID, paths: servers.cachedSongPathsByID)
            downloadedIDs.insert(song.id)
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        }
    }

    /// The download goes on when its page was left, and then an alert here would never show.
    private func sayAboutDownload(_ text: String, of song: OpenSubsonicSong) {
        if presence.isLeft {
            MobileIntentRouter.shared.say(text, title: song.title)
        } else {
            message = text
        }
    }
}

// The store owns the audio files and evicts them by budget. Keep only the display
// metadata for explicit downloads so browsing them never needs a server request.
private enum ServerDownloads {
    private static let key = "audio.sonokeep.mobile.opensubsonic.downloads.v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard
    }

    private struct Entry: Codable {
        let song: OpenSubsonicSong
        let profileID: UUID
    }

    private static var entries: [Entry] {
        get {
            let store = defaults
            if let data = store.data(forKey: key) {
                return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
            }
            // Migrate legacy standard defaults into App Group defaults on first read.
            if let legacy = UserDefaults.standard.data(forKey: key) {
                store.set(legacy, forKey: key)
                return (try? JSONDecoder().decode([Entry].self, from: legacy)) ?? []
            }
            return []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: key)
            }
        }
    }

    static func record(_ song: OpenSubsonicSong, profileID: UUID, paths: [String: String]) {
        // Filter only entries belonging to the active profile; preserve all other profiles' records.
        let remaining = entries.filter { entry in
            if entry.profileID != profileID { return true }
            return paths[entry.song.id] != nil && entry.song.id != song.id
        }
        entries = [Entry(song: song, profileID: profileID)] + remaining
    }

    static func songs(profileID: UUID) -> [OpenSubsonicSong] {
        entries.filter { $0.profileID == profileID }.map(\.song)
    }

    static func remove(profileID: UUID) {
        entries = entries.filter { $0.profileID != profileID }
    }

    static func clear() {
        defaults.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }
}

private struct ServerDownloadsView: View {
    @ObservedObject var servers: MobileOpenSubsonicStore
    let playback: MobilePlaybackController?
    let profileID: UUID
    @State private var downloads: [OpenSubsonicSong] = []

    var body: some View {
        let songs = downloads.filter { servers.cachedSongPathsByID[$0.id] != nil }
        MobileList {
            if servers.listDownload != nil {
                Section { ServerListDownloadRow(servers: servers) }
            } else if let failed = servers.listDownloadFailure {
                Section { Text(failed.message).font(.footnote).foregroundStyle(.secondary) }
            }
            if songs.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                    description: Text("Use the download button beside a song to keep an offline copy."))
            } else {
                ServerSongRows(servers: servers, playback: playback, songs: songs, profileID: profileID,
                               offlineOnly: true)
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { downloads = ServerDownloads.songs(profileID: profileID) }
        .onChange(of: servers.listDownload) { _, _ in downloads = ServerDownloads.songs(profileID: profileID) }
    }
}
