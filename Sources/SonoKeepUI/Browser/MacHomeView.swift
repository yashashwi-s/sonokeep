import SwiftUI
import SonoKeepCore

/// Customizable "Home / Listen Now" hub for SonoKeep on macOS.
/// 100% local, zero-network editorial listening front page with time-of-day greeting,
/// Continue Listening hero, Instant Local Mixes, and reorderable/toggleable local shelves.
public struct MacHomeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public enum ShelfID: String, CaseIterable, Identifiable, Codable {
        case continueListening
        case instantMixes
        case pinnedPlaylists
        case jumpBackIn
        case unfinishedAlbums
        case forgottenGems
        case recentlyAdded
        case heavyRotation
        case onThisDay
        case hiResShowcase

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .continueListening: return String(localized: "Continue Listening")
            case .instantMixes: return String(localized: "Instant Local Mixes")
            case .pinnedPlaylists: return String(localized: "Playlists & Smart Mixes")
            case .jumpBackIn: return String(localized: "Jump Back In")
            case .unfinishedAlbums: return String(localized: "Albums You Haven’t Finished")
            case .forgottenGems: return String(localized: "Forgotten Gems")
            case .recentlyAdded: return String(localized: "Recently Added")
            case .heavyRotation: return String(localized: "Heavy Rotation")
            case .onThisDay: return String(localized: "On This Day")
            case .hiResShowcase: return String(localized: "Hi-Res & Lossless Albums")
            }
        }

        public var systemImage: String {
            switch self {
            case .continueListening: return "play.circle.fill"
            case .instantMixes: return "shuffle"
            case .pinnedPlaylists: return "music.note.list"
            case .jumpBackIn: return "clock.arrow.circlepath"
            case .unfinishedAlbums: return "bookmark.circle"
            case .forgottenGems: return "diamond"
            case .recentlyAdded: return "plus.circle"
            case .heavyRotation: return "flame"
            case .onThisDay: return "calendar"
            case .hiResShowcase: return "hifispeaker"
            }
        }
    }

    private struct AlbumCardModel: Identifiable {
        let id: String
        let title: String
        let artist: String
        let subtitle: String
        let tracks: [Track]
        let artworkHash: String?
        let fallbackPath: String?
        let isHiRes: Bool
    }

    @AppStorage("sonokeep.macHome.shelfOrder.v1") private var storedShelfOrder: String = ShelfID.allCases.map(\.rawValue).joined(separator: ",")
    @AppStorage("sonokeep.macHome.hiddenShelves.v1") private var storedHiddenShelves: String = ""

    @State private var showCustomizePopover: Bool = false
    @State private var hasLoadedOnce: Bool = false
    @State private var isAllMusicAway = false
    @State private var resumableTrack: Track?
    @State private var heroAlbumTracks: [Track] = []
    @State private var heroAlbumTrackSourceID: UUID?
    @State private var jumpBackInAlbums: [AlbumCardModel] = []
    @State private var unfinishedAlbums: [AlbumCardModel] = []
    @State private var forgottenGemAlbums: [AlbumCardModel] = []
    @State private var recentlyAddedAlbums: [AlbumCardModel] = []
    @State private var heavyRotationAlbums: [AlbumCardModel] = []
    @State private var onThisDayAlbums: [AlbumCardModel] = []
    @State private var hiResAlbums: [AlbumCardModel] = []
    @State private var recomputeTask: Task<Void, Never>?
    @State private var heroRecomputeTask: Task<Void, Never>?
    @State private var playTask: Task<Void, Never>?

    public init() {}

    private var orderedShelves: [ShelfID] {
        let parsed = storedShelfOrder.split(separator: ",").compactMap { ShelfID(rawValue: String($0)) }
        var seen = Set<ShelfID>()
        var result: [ShelfID] = []
        for s in parsed where seen.insert(s).inserted { result.append(s) }
        for s in ShelfID.allCases where seen.insert(s).inserted { result.append(s) }
        return result
    }

    private var hiddenShelfSet: Set<ShelfID> {
        Set(storedHiddenShelves.split(separator: ",").compactMap { ShelfID(rawValue: String($0)) })
    }

    private var visibleShelves: [ShelfID] {
        let hidden = hiddenShelfSet
        let order = orderedShelves
        var visible = order.filter { !hidden.contains($0) }
        // Only adapt the stock order once shelves have loaded so initial order never teleports.
        if hasLoadedOnce, order == ShelfID.allCases, appState.currentTrack == nil, resumableTrack == nil,
           jumpBackInAlbums.isEmpty, let index = visible.firstIndex(of: .recentlyAdded) {
            visible.remove(at: index)
            visible.insert(.recentlyAdded, at: 0)
        }
        return visible
    }

    private var timeOfDayGreeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return String(localized: "Good morning")
        case 12..<17: return String(localized: "Good afternoon")
        case 17..<22: return String(localized: "Good evening")
        default: return String(localized: "Late-night listening")
        }
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                headerBanner

                if appState.shouldShowEmptyLibrary {
                    emptyHint
                } else if appState.allTracks.isEmpty || !hasLoadedOnce {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Preparing your local shelves…")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else if isAllMusicAway {
                    SonoKeepUnavailableView(
                        String(localized: "Offline"),
                        systemImage: "externaldrive.badge.xmark",
                        description: Text("Reconnect the music folder and try again.")
                    )
                    .padding(.vertical, 48)
                } else if visibleShelves.isEmpty {
                    allShelvesHiddenHint
                } else {
                    ForEach(visibleShelves) { shelf in
                        shelfView(for: shelf)
                    }
                }
            }
            .padding(24)
        }
        .background(palette.background)
        .onAppear { recomputeShelves() }
        .onChange(of: appState.preferences.resumeThresholdMinutes) { _, _ in recomputeShelves() }
        .onChange(of: appState.libraryDataRevision) { _, _ in recomputeShelves() }
        .onChange(of: appState.allTracks.count) { _, _ in recomputeShelves() }
        .onChange(of: appState.currentTrack?.id) { _, _ in recomputeHeroAlbumTracks() }
        .onDisappear {
            recomputeTask?.cancel()
            recomputeTask = nil
            heroRecomputeTask?.cancel()
            heroRecomputeTask = nil
            playTask?.cancel()
            playTask = nil
        }
    }

    // MARK: - Editorial Header

    private var headerBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 14) {
                headerWords.fixedSize()
                Spacer(minLength: 0)
                headerButtons.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                headerWords
                headerButtons.fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                headerWords
                headerButtons.labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var headerWords: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(timeOfDayGreeting)
                .font(palette.headingFont(size: textSize.bodyFontSize + 15))
                .foregroundStyle(palette.ink)
            Text(headerSubtitle)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
    }

    private var headerButtons: some View {
        HStack(spacing: 8) {
            Button {
                appState.toggleWorkspaceComplexityMode()
            } label: {
                Label(
                    appState.preferences.workspaceComplexityMode == .standard ? "Calm Mode" : "Studio Mode",
                    systemImage: appState.preferences.workspaceComplexityMode == .standard ? "leaf" : "slider.horizontal.3"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Switch between distraction-free Calm Mode and full Studio & Power Mode")

            Button {
                showCustomizePopover.toggle()
            } label: {
                Label("Customize Home", systemImage: "rectangle.stack")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Customize Home")
            .popover(isPresented: $showCustomizePopover, arrowEdge: .bottom) {
                customizeShelvesPopover
                    .skThemedPresentation(appState: appState)
            }
        }
    }

    private var headerSubtitle: String {
        let count = max(appState.libraryStats.totalTracks, appState.allTracks.count)
        let albums = appState.libraryStats.totalAlbums
        if count == 0 {
            return String(localized: "Add your local music folder to build a private, offline listening sanctuary.")
        }
        return String(localized: "\(count) local tracks across \(albums) albums · 100% offline & private")
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.house")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.tertiaryInk)
            Text("Ready for your local collection")
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text("Import a music folder or load the sample library to populate your personalized shelves.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            HStack(spacing: 10) {
                Button("Add Music Folder…") {
                    appState.activeSheet = .addSource
                }
                .prominentButton()
                Button("Load Sample Library") {
                    Task { await appState.loadDemoLibrary() }
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var allShelvesHiddenHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(palette.tertiaryInk)
            Text("All Home Shelves Are Hidden")
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text("Restore the default shelves or choose which shelves to display in Customize Home.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            Button("Restore Default Shelves") {
                storedShelfOrder = ShelfID.allCases.map(\.rawValue).joined(separator: ",")
                storedHiddenShelves = ""
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - Shelf Router

    @ViewBuilder
    private func shelfView(for shelf: ShelfID) -> some View {
        switch shelf {
        case .continueListening:
            continueListeningHero
        case .instantMixes:
            instantMixesStrip
        case .pinnedPlaylists:
            pinnedPlaylistsShelf
        case .jumpBackIn:
            if !jumpBackInAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Pick up right where you left off"), albums: jumpBackInAlbums)
            }
        case .unfinishedAlbums:
            if !unfinishedAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Albums with tracks waiting for you"), albums: unfinishedAlbums)
            }
        case .forgottenGems:
            if !forgottenGemAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Loved records you haven’t spun lately"), albums: forgottenGemAlbums)
            }
        case .recentlyAdded:
            if !recentlyAddedAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Fresh additions to your collection"), albums: recentlyAddedAlbums)
            }
        case .heavyRotation:
            if !heavyRotationAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Your most-played albums"), albums: heavyRotationAlbums)
            }
        case .onThisDay:
            if !onThisDayAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "Anniversaries & memories from this date"), albums: onThisDayAlbums)
            }
        case .hiResShowcase:
            if !hiResAlbums.isEmpty {
                albumShelf(title: shelf.title, subtitle: String(localized: "24-bit albums, high sample rates and DSD"), albums: hiResAlbums)
            }
        }
    }

    // MARK: - Continue Listening Hero

    @ViewBuilder
    private var continueListeningHero: some View {
        if let track = appState.currentTrack ?? resumableTrack {
            let isCurrent = appState.currentTrack?.id == track.id
            let isPlayingNow = isCurrent && appState.playbackStatus == .playing
            let albumTracks = (heroAlbumTrackSourceID == track.id && !heroAlbumTracks.isEmpty) ? heroAlbumTracks : [track]
            HStack(spacing: 16) {
                CachedArtworkView(
                    hash: track.artworkHash,
                    fallbackPath: track.filePath,
                    size: 112,
                    cornerRadius: max(8, palette.coverRadius)
                )
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text(isCurrent ? (isPlayingNow ? "NOW PLAYING" : "PAUSED") : "CONTINUE LISTENING")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    let heroHeading = track.album.isEmpty
                        ? (track.artistDisplay.isEmpty ? track.displayTitle : track.artistDisplay)
                        : track.album
                    Text(heroHeading)
                        .font(palette.headingFont(size: textSize.bodyFontSize + 5))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(track.displayTitle).lineLimit(1)
                        if isCurrent {
                            HomeElapsedTime(progress: appState.playbackProgress)
                        } else if let position = track.resumePositionSeconds {
                            Text(SonoKeepFormatters.duration(position)).monospacedDigit().fixedSize()
                        }
                    }
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                    // In a small window the two buttons after the first one show their symbols only.
                    ViewThatFits(in: .horizontal) {
                        heroButtons(track, albumTracks: albumTracks, isCurrent: isCurrent, isPlayingNow: isPlayingNow, words: true).fixedSize()
                        heroButtons(track, albumTracks: albumTracks, isCurrent: isCurrent, isPlayingNow: isPlayingNow, words: false)
                    }
                    .padding(.top, 4)
                }

                Spacer()
            }
            .padding(16)
            .background(palette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
            )
        }
    }

    private func heroButtons(_ track: Track, albumTracks: [Track], isCurrent: Bool, isPlayingNow: Bool, words: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                appState.togglePlayPause(ofShown: track, inContext: albumTracks)
            } label: {
                Label(isPlayingNow ? "Pause" : "Resume", systemImage: isPlayingNow ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

            if albumTracks.count > 1 {
                Button {
                    Task { await appState.playTracks(albumTracks) }
                } label: {
                    heroLabel("Play Album", "square.stack", words: words)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                appState.startRadio(from: track)
            } label: {
                heroLabel("Sonic Radio", "dot.radiowaves.left.and.right", words: words)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder private func heroLabel(_ title: LocalizedStringKey, _ symbol: String, words: Bool) -> some View {
        if words {
            Label(title, systemImage: symbol)
        } else {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).help(Text(title))
        }
    }

    // MARK: - Instant Local Mixes Strip

    private var instantMixesStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Instant Local Mixes")
                .font(.headline)
                .foregroundStyle(palette.ink)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 185, maximum: 320), spacing: 12, alignment: .top)],
                spacing: 12
            ) {
                mixTile(
                    title: timeOfDayMixTitle,
                    subtitle: String(localized: "Tuned to the hour · local mood & tempo"),
                    icon: timeOfDayMixIcon
                ) {
                    startTimeOfDayMix()
                }
                mixTile(
                    title: String(localized: "Rediscover"),
                    subtitle: String(localized: "Loved & high-rated deep cuts"),
                    icon: "diamond"
                ) {
                    startRediscoverMix()
                }
                mixTile(
                    title: String(localized: "Heavy Rotation"),
                    subtitle: String(localized: "Your top-played local favorites"),
                    icon: "flame"
                ) {
                    startHeavyRotationMix()
                }
                mixTile(
                    title: String(localized: "Hi-Res Showcase"),
                    subtitle: String(localized: "24-bit lossless & DSD tracks"),
                    icon: "hifispeaker"
                ) {
                    startHiResMix()
                }
            }
        }
    }

    private var timeOfDayMixTitle: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return String(localized: "Morning Focus")
        case 11..<17: return String(localized: "Afternoon Energy")
        case 17..<22: return String(localized: "Evening Unwind")
        default: return String(localized: "Late-Night Chill")
        }
    }

    private var timeOfDayMixIcon: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "sunrise"
        case 11..<17: return "sun.max"
        case 17..<22: return "sunset"
        default: return "moon.stars"
        }
    }

    private func mixTile(title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(palette.accent)
                    Spacer()
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(palette.secondaryInk)
                }
                // Symbols differ in height by a point or two, which would shift the words of tiles beside each other.
                .frame(height: 20)
                Text(title)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                // Always as high as two lines, so the tiles beside each other are equally high.
                Text(subtitle)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(subtitle)")
    }

    // MARK: - Horizontal Album Shelf

    private func albumShelf(title: String, subtitle: String, albums: [AlbumCardModel]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Text(subtitle)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { card in
                        albumCard(card)
                    }
                }
            }
        }
    }

    private func open(_ card: AlbumCardModel) {
        if let first = card.tracks.first, !first.album.isEmpty {
            appState.goToAlbum(for: first)
        } else {
            Task { await appState.playTracks(card.tracks) }
        }
    }

    private func albumCard(_ card: AlbumCardModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                CachedArtworkView(
                    hash: card.artworkHash,
                    fallbackPath: card.fallbackPath,
                    size: 148,
                    cornerRadius: max(6, palette.coverRadius)
                )

                Button {
                    Task { await appState.playTracks(card.tracks) }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel("Play \(card.title)")
            }

            Text(card.title)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
                .lineLimit(1)

            Text(card.artist)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)

            if !card.subtitle.isEmpty {
                Text(card.subtitle)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(card.isHiRes ? palette.accent : palette.tertiaryInk)
                    .lineLimit(1)
            }
        }
        .frame(width: 148, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { open(card) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(card.title), \(card.artist)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(card) }
        .accessibilityAction(named: "Play Album") { Task { await appState.playTracks(card.tracks) } }
        .contextMenu {
            if let first = card.tracks.first, !first.album.isEmpty {
                Button("Open Album") { appState.goToAlbum(for: first) }
            }
            Button("Play Album") { Task { await appState.playTracks(card.tracks) } }
            Button("Play Next") { appState.playNext(card.tracks) }
            Button("Add to Queue") { appState.appendToQueue(card.tracks) }
            Divider()
            AlbumPlacesMenu(
                album: card.title, artist: card.tracks.first.map { SongPlacesMenu.artist(of: $0) } ?? "", appState: appState
            ) { card.tracks }
            Divider()
            RevealAlbumButton(appState: appState) { card.tracks }
        }
    }

    // MARK: - Pinned Playlists & Smart Mixes Shelf (D3)

    @ViewBuilder
    private var pinnedPlaylistsShelf: some View {
        let manual = Array(appState.manualPlaylists.prefix(8))
        let smart = Array(appState.smartPlaylists.prefix(8))
        if !manual.isEmpty || !smart.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Playlists & Smart Mixes")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text("Jump straight into your manual collections and rule-based smart playlists")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(manual) { playlist in
                            Button {
                                appState.destination = .manualPlaylist(playlist.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .frame(width: 34, height: 34)
                                        .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Text("\(countText(playlist.trackIDs.count, "track")) · Playlist")
                                            .font(SKTokens.captionFont(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(minWidth: 190, alignment: .leading)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Open Playlist") { appState.destination = .manualPlaylist(playlist.id) }
                                Button("Play Now") {
                                    playTask?.cancel()
                                    playTask = Task {
                                        let resolved = await appState.songsUnlessStopped {
                                            await appState.resolveFullTracks(ids: playlist.trackIDs)
                                        }.filter { !$0.isOffline }
                                        guard !Task.isCancelled, !resolved.isEmpty else { return }
                                        await appState.playTracks(resolved)
                                    }
                                }
                            }
                        }

                        ForEach(smart) { sp in
                            Button {
                                appState.destination = .smartPlaylist(sp.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "wand.and.stars")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .frame(width: 34, height: 34)
                                        .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sp.name)
                                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Text("Smart Playlist")
                                            .font(SKTokens.captionFont(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(minWidth: 190, alignment: .leading)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    }
            }
        }
    }

    // MARK: - Customize Shelves Popover

    private var customizeShelvesPopover: some View {
        let shelves = orderedShelves
        let hidden = hiddenShelfSet
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Customize Home Shelves")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                Spacer()
                Button("Reset") {
                    storedShelfOrder = ShelfID.allCases.map(\.rawValue).joined(separator: ",")
                    storedHiddenShelves = ""
                }
                .controlSize(.mini)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(shelves.enumerated()), id: \.element.id) { idx, shelf in
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(
                            get: { !hidden.contains(shelf) },
                            set: { show in
                                var next = hidden
                                if show { next.remove(shelf) } else { next.insert(shelf) }
                                storedHiddenShelves = next.map(\.rawValue).sorted().joined(separator: ",")
                            }
                        )) {
                            Label(shelf.title, systemImage: shelf.systemImage)
                                .font(SKTokens.captionFont(textSize))
                        }
                        .toggleStyle(.checkbox)

                        Spacer()

                        Button {
                            moveShelf(from: idx, delta: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(idx == 0)
                        .accessibilityLabel("Move \(shelf.title) up")

                        Button {
                            moveShelf(from: idx, delta: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(idx == shelves.count - 1)
                        .accessibilityLabel("Move \(shelf.title) down")
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(palette.background)
        .foregroundStyle(palette.ink)
    }

    private func moveShelf(from idx: Int, delta: Int) {
        var order = orderedShelves
        let target = idx + delta
        guard order.indices.contains(idx), order.indices.contains(target) else { return }
        order.swapAt(idx, target)
        storedShelfOrder = order.map(\.rawValue).joined(separator: ",")
    }

    // MARK: - Mix Actions

    private func startTimeOfDayMix() {
        let hour = Calendar.current.component(.hour, from: Date())
        let (targetEnergy, targetWarmth): (Double, Double) = {
            switch hour {
            case 5..<11: return (0.55, 0.35)
            case 11..<17: return (0.78, 0.60)
            case 17..<22: return (0.42, 0.30)
            default: return (0.22, 0.25)
            }
        }()
        let library = appState.allTracks
        let title = timeOfDayMixTitle
        Task {
            let tracks = await Task.detached(priority: .userInitiated) {
                SonicJourneyEngine.moodMix(
                    in: library.filter { !$0.isOffline && !$0.isCorrupt },
                    targetEnergy: targetEnergy,
                    targetWarmth: targetWarmth,
                    limit: 35
                )
            }.value
            guard !tracks.isEmpty else {
                appState.showToast(title, detail: String(localized: "Add tracks to your library first."))
                return
            }
            appState.showToast(String(localized: "\(title) Started"), detail: String(localized: "\(countText(tracks.count, "track")) queued"))
            await appState.playTracks(tracks)
        }
    }

    private func startRediscoverMix() {
        startMix { library in
            let online = library.filter { !$0.isOffline }
            let cutoff = Date().addingTimeInterval(-30 * 86_400)
            var candidates = online.filter { t in
                let stale = (t.lastPlayed == nil || t.lastPlayed! < cutoff)
                return stale && (t.isLoved || t.rating >= 60 || t.playCount >= 2)
            }
            if candidates.count < 10 {
                candidates = SonicJourneyEngine.deepCuts(in: online, limit: 35)
            }
            if candidates.isEmpty {
                candidates = Array(online.shuffled().prefix(30))
            }
            return Array(candidates.shuffled().prefix(35))
        } started: { picks in
            appState.showToast(String(localized: "Rediscover Mix Started"), detail: String(localized: "\(picks.count) local gems"))
        }
    }

    /// Chooses the songs away from the main thread, because it looks at the whole library.
    private func startMix(
        _ choose: @escaping @Sendable ([Track]) -> [Track],
        started: @escaping @MainActor ([Track]) -> Void,
        nothing: @escaping @MainActor () -> Void = {}
    ) {
        let library = appState.allTracks
        Task {
            let picks = await Task.detached(priority: .userInitiated) { choose(library) }.value
            guard !picks.isEmpty else { return nothing() }
            started(picks)
            await appState.playTracks(picks)
        }
    }

    private func startHeavyRotationMix() {
        startMix { library in
            let tracks = library
                .filter { !$0.isOffline && $0.playCount > 0 }
                .sorted { ($0.playCount, $0.rating) > ($1.playCount, $1.rating) }
                .prefix(40)
            return Array(tracks.isEmpty ? library.filter { !$0.isOffline }.prefix(30) : tracks)
        } started: { picks in
            appState.showToast(String(localized: "Heavy Rotation Started"), detail: String(localized: "\(countText(picks.count, "track")) queued"))
        }
    }

    private func startHiResMix() {
        startMix { library in
            let hiRes = library.filter { !$0.isOffline && ($0.computedIsHiRes || $0.format.isDSD) }
            let pool = hiRes.isEmpty ? library.filter { !$0.isOffline && $0.isLossless } : hiRes
            return Array(pool.shuffled().prefix(35))
        } started: { picks in
            appState.showToast(String(localized: "Hi-Res Showcase Started"), detail: countText(picks.count, "track"))
        } nothing: {
            appState.showToast(String(localized: "Hi-Res Showcase"), detail: String(localized: "No lossless or Hi-Res tracks found in this library."))
        }
    }

    // MARK: - Off-Main-Thread Shelf Aggregation

    nonisolated private static func sortAlbumTracks(_ tracks: [Track]) -> [Track] {
        tracks.sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? Int.max, $0.displayTitle)
                < ($1.discNumber ?? 1, $1.trackNumber ?? Int.max, $1.displayTitle)
        }
    }

    nonisolated private static func computeHeroAlbumTracks(for heroTrack: Track?, in tracks: [Track]) -> [Track] {
        guard let heroTrack else { return [] }
        let heroAlbumKey = AlbumGrouper.normalizeGroupingToken(heroTrack.album)
        if heroAlbumKey.isEmpty {
            return [heroTrack]
        }
        let heroArtistKey = AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: heroTrack))
        let matched = tracks.filter { candidate in
            !candidate.isOffline
                && AlbumGrouper.normalizeGroupingToken(candidate.album) == heroAlbumKey
                && AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: candidate)) == heroArtistKey
        }
        return matched.isEmpty ? [heroTrack] : sortAlbumTracks(matched)
    }

    /// Recomputes only the Continue Listening hero album tracks when `currentTrack?.id` changes,
    /// avoiding rebuilding all 7 Home shelves on every track transition.
    private func recomputeHeroAlbumTracks() {
        heroRecomputeTask?.cancel()
        let heroTrack = appState.currentTrack ?? resumableTrack
        guard let heroTrack else {
            heroAlbumTracks = []
            heroAlbumTrackSourceID = nil
            return
        }
        let library = appState.allTracks
        guard library.indices.contains(where: { !library[$0].isOffline }) else {
            heroAlbumTracks = [heroTrack]
            heroAlbumTrackSourceID = heroTrack.id
            return
        }
        heroRecomputeTask = Task.detached(priority: .userInitiated) {
            let computed = Self.computeHeroAlbumTracks(for: heroTrack, in: library)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                heroAlbumTracks = computed
                heroAlbumTrackSourceID = heroTrack.id
            }
        }
    }

    private func recomputeShelves() {
        recomputeTask?.cancel()
        heroRecomputeTask?.cancel()
        let threshold = appState.preferences.resumeThresholdMinutes
        let currentTrackSnapshot = appState.currentTrack
        let library = appState.allTracks
        guard library.indices.contains(where: { !library[$0].isOffline }) else {
            resumableTrack = nil
            heroAlbumTracks = currentTrackSnapshot.map { [$0] } ?? []
            heroAlbumTrackSourceID = currentTrackSnapshot?.id
            jumpBackInAlbums = []
            unfinishedAlbums = []
            forgottenGemAlbums = []
            recentlyAddedAlbums = []
            heavyRotationAlbums = []
            onThisDayAlbums = []
            hiResAlbums = []
            // With all music on a drive that is away there is nothing to prepare either.
            if !library.isEmpty || !appState.isHydratingLargeLibrary {
                hasLoadedOnce = true
            }
            isAllMusicAway = !library.isEmpty
            return
        }

        isAllMusicAway = false
        recomputeTask = Task.detached(priority: .userInitiated) {
            let snapshot = library.filter { !$0.isOffline }
            let now = Date()
            let cal = Calendar.gregorianHere
            let todayMonth = cal.component(.month, from: now)
            let todayDay = cal.component(.day, from: now)

            var albums: [String: [Track]] = [:]
            albums.reserveCapacity(min(2048, snapshot.count / 6 + 1))
            for track in snapshot {
                let alb = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                let art = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(art.lowercased())|\(alb.isEmpty ? track.displayTitle.lowercased() : alb.lowercased())"
                albums[key, default: []].append(track)
            }
            // Always in the same order. Otherwise albums with equal plays, stars or sample rates change places, and other ones
            // come onto the shelves, after every song that was played.
            let grouped = albums.sorted { $0.key < $1.key }

            func makeCard(key: String, tracks: [Track], subtitle: String) -> AlbumCardModel {
                let sorted = Self.sortAlbumTracks(tracks)
                let rep = sorted[0]
                let art = GroupedNames.shown(rep.albumArtistDisplay.isEmpty ? "Unknown Artist" : rep.albumArtistDisplay)
                let title = rep.album.isEmpty ? rep.displayTitle : rep.album
                let hiRes = sorted.contains { $0.computedIsHiRes || $0.format.isDSD }
                return AlbumCardModel(
                    id: key,
                    title: title,
                    artist: art,
                    subtitle: subtitle,
                    tracks: sorted,
                    artworkHash: sorted.first(where: { $0.artworkHash != nil })?.artworkHash,
                    fallbackPath: rep.filePath,
                    isHiRes: hiRes
                )
            }

            let relFormatter = RelativeDateTimeFormatter()
            relFormatter.unitsStyle = .short

            let resume = snapshot.lazy.filter {
                ResumePlaybackHelper.shouldResume(durationSeconds: $0.effectiveDurationSeconds,
                                                  resumePositionSeconds: $0.resumePositionSeconds,
                                                  thresholdMinutes: threshold)
            }.max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }

            // Precompute Continue Listening hero album tracks off-main matching BOTH normalized album AND resolvedAlbumArtist
            let heroTrack = currentTrackSnapshot ?? resume
            let computedHeroTracks = Self.computeHeroAlbumTracks(for: heroTrack, in: snapshot)

            // 1. Jump Back In (recently played)
            let recentPlayed = grouped.compactMap { key, tracks -> (Date, AlbumCardModel)? in
                guard let latest = tracks.compactMap(\.lastPlayed).max() else { return nil }
                let label = String(localized: "Played \(relFormatter.localizedString(for: latest, relativeTo: now))")
                return (latest, makeCard(key: key, tracks: tracks, subtitle: label))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            // 2. Unfinished Albums (has resume position OR 1..<count tracks played)
            let unfinished = grouped.compactMap { key, tracks -> (Date, AlbumCardModel)? in
                guard tracks.count >= 2 else { return nil }
                let playedTracks = tracks.filter { $0.playCount > 0 }.count
                let hasResume = tracks.contains { ($0.resumePositionSeconds ?? 0) > 15 }
                guard hasResume || (playedTracks > 0 && playedTracks < tracks.count) else { return nil }
                let latest = tracks.compactMap(\.lastPlayed).max() ?? tracks.map(\.dateAdded).max() ?? .distantPast
                let sub = hasResume ? String(localized: "Resume in progress") : String(localized: "\(playedTracks) of \(tracks.count) tracks played")
                return (latest, makeCard(key: key, tracks: tracks, subtitle: sub))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            // 3. Forgotten Gems (loved or rated >= 3★ or played >= 2x, not played in 30+ days)
            let thirtyDaysAgo = now.addingTimeInterval(-30 * 86_400)
            let forgotten = grouped.compactMap { key, tracks -> (Double, AlbumCardModel)? in
                let maxRating = tracks.map(\.rating).max() ?? 0
                let anyLoved = tracks.contains(where: \.isLoved)
                let totalPlays = tracks.reduce(0) { $0 + $1.playCount }
                let latestPlayed = tracks.compactMap(\.lastPlayed).max()
                let isStale = (latestPlayed == nil) || (latestPlayed! < thirtyDaysAgo)
                guard isStale, (anyLoved || maxRating >= 60 || totalPlays >= 2) else { return nil }
                let reason: String
                if let lp = latestPlayed {
                    reason = String(localized: "Last played \(relFormatter.localizedString(for: lp, relativeTo: now))")
                } else if anyLoved {
                    reason = String(localized: "Loved · ready to spin")
                } else {
                    reason = String(localized: "Rated \(maxRating / 20)★ · unplayed")
                }
                let score = Double(maxRating) + (anyLoved ? 40 : 0) + Double(min(totalPlays, 20))
                return (score, makeCard(key: key, tracks: tracks, subtitle: reason))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            // 4. Recently Added
            let recentAdded = grouped.compactMap { key, tracks -> (Date, AlbumCardModel)? in
                guard let added = tracks.map(\.dateAdded).max() else { return nil }
                return (added, makeCard(key: key, tracks: tracks, subtitle: String(localized: "Added \(relFormatter.localizedString(for: added, relativeTo: now))")))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            // 5. Heavy Rotation
            let heavy = grouped.compactMap { key, tracks -> (Int, AlbumCardModel)? in
                let total = tracks.reduce(0) { $0 + $1.playCount }
                guard total > 0 else { return nil }
                return (total, makeCard(key: key, tracks: tracks, subtitle: countText(total, "play")))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            // 6. On This Day
            let onThisDay = grouped.compactMap { key, tracks -> AlbumCardModel? in
                let matchedDate = tracks.compactMap(\.lastPlayed).first { d in
                    cal.component(.month, from: d) == todayMonth && cal.component(.day, from: d) == todayDay && !cal.isDateInToday(d)
                }
                guard let d = matchedDate else { return nil }
                let yr = cal.component(.year, from: d)
                return makeCard(key: key, tracks: tracks, subtitle: String(localized: "Played on this day in \(String(yr))"))
            }.prefix(12)

            // 7. Hi-Res Showcase
            let hiRes = grouped.compactMap { key, tracks -> (Int, AlbumCardModel)? in
                guard let best = tracks.first(where: { $0.computedIsHiRes || $0.format.isDSD }) else { return nil }
                let badge = best.format.isDSD
                    ? best.format.displayName
                    : "\(best.bitDepth)-bit / \(SonoKeepFormatters.sampleRate(best.sampleRate, isDSD: false))"
                return (best.sampleRate, makeCard(key: key, tracks: tracks, subtitle: badge))
            }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)

            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                resumableTrack = resume
                let liveHero = appState.currentTrack ?? resume
                if liveHero?.id == heroTrack?.id {
                    heroRecomputeTask?.cancel()
                    heroAlbumTracks = computedHeroTracks
                    heroAlbumTrackSourceID = heroTrack?.id
                } else {
                    recomputeHeroAlbumTracks()
                }
                jumpBackInAlbums = Array(recentPlayed)
                unfinishedAlbums = Array(unfinished)
                forgottenGemAlbums = Array(forgotten)
                recentlyAddedAlbums = Array(recentAdded)
                heavyRotationAlbums = Array(heavy)
                onThisDayAlbums = Array(onThisDay)
                hiResAlbums = Array(hiRes)
                hasLoadedOnce = true
            }
        }
    }
}

/// Keep playback ticks local to the readout instead of rebuilding every shelf.
private struct HomeElapsedTime: View {
    @ObservedObject var progress: PlaybackProgressState

    var body: some View {
        Text(SonoKeepFormatters.duration(progress.currentTimeSeconds))
            .monospacedDigit()
            .fixedSize()
    }
}
