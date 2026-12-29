import AppIntents
import Foundation
import SonoKeepCore

// MARK: - Intent Errors

public enum SonoKeepIntentError: Error, CustomLocalizedStringResourceConvertible, Sendable {
    case libraryUnavailable
    case notFound(String)

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .libraryUnavailable:
            return "Could not open your SonoKeep library."
        case .notFound(let message):
            return "\(message)"
        }
    }
}

/// The reason playback gave, or a plain sentence about what was asked for.
private func playbackProblem(_ fallback: String) async -> SonoKeepIntentError {
    let reason = await MainActor.run { MobileIntentRouter.shared.lastCommandError }
    return .notFound(reason ?? fallback)
}

/// Starts the app's player if Siri or Shortcuts woke the app. Until the device was unlocked once after a restart,
/// the library can't be read, and an action must not claim that it worked.
private func openPlayer() async throws {
    let isReady = await MainActor.run {
        let container = MobileAppContainer.shared
        if container.databaseOpenError != nil { container.retryDurableDatabaseAccess() }
        return MobileIntentRouter.shared.hasAttachedPlaybackController
    }
    guard isReady else { throw SonoKeepIntentError.libraryUnavailable }
}

/// The heart and bookmarks belong to songs. While the radio plays, they would change the song paused before it.
private func requireNoRadio() async throws {
    let (isRadioOn, isRadioPaused) = await MainActor.run {
        (MobileIntentRouter.shared.isRadioOnAir, MobileIntentRouter.shared.isRadioPaused)
    }
    if isRadioPaused {
        throw SonoKeepIntentError.notFound(
            String(localized: "A radio station is paused. This works only with songs. Play a song first.")
        )
    }
    guard isRadioOn else { return }
    throw SonoKeepIntentError.notFound(String(localized: "The radio is playing. This works only with songs from your library."))
}

/// Shortcuts asks again for every letter typed, and grouping a big library takes a while. The answer is kept until
/// the library changes.
private actor IntentAlbumList {
    static let shared = IntentAlbumList()

    private struct Stamp: Equatable {
        let database: ObjectIdentifier
        let lastChange: Int64
        let songs: Int
    }

    private var stamp: Stamp?
    private var readAt = Date.distantPast
    private var albums: [AlbumAppEntity] = []
    private var reading: (stamp: Stamp, task: Task<[AlbumAppEntity], any Error>)?

    func albums(in db: LibraryDatabase) async throws -> [AlbumAppEntity] {
        let now = Stamp(
            database: ObjectIdentifier(db), lastChange: try await db.latestChangeLogSeq(), songs: try await db.fetchTrackCount()
        )
        if stamp == now, Date().timeIntervalSince(readAt) < 120 { return albums }
        if let reading, reading.stamp == now { return try await reading.task.value }
        let task = Task { () -> [AlbumAppEntity] in
            try await db.fetchGroupedAlbums(includeOffline: false).map { AlbumAppEntity(album: $0) }
        }
        reading = (now, task)
        defer { if reading?.stamp == now { reading = nil } }
        let loaded = try await task.value
        albums = loaded
        stamp = now
        readAt = Date()
        return loaded
    }
}

/// The albums as the open app shows them, or read from the library while it is still loading.
private func currentAlbums() async throws -> [AlbumAppEntity] {
    let shown = await MainActor.run { () -> [GroupedAlbum]? in
        guard let library = MobileAppContainer.shared.libraryStore, library.hasCompletedInitialLoad else { return nil }
        return library.groupedAlbums
    }
    if let shown {
        return shown.filter { $0.tracks.contains { !$0.isOffline } }.map { AlbumAppEntity(album: $0) }
    }
    let db = try await MainActor.run { try MobileIntentRouter.shared.resolveDatabase() }
    return try await IntentAlbumList.shared.albums(in: db)
}

// MARK: - Shared Fuzzy Query Helper

private enum IntentFuzzyRanking {
    static func rank<T>(
        items: [T],
        query: String,
        primaryText: (T) -> String,
        secondaryText: (T) -> String = { _ in "" },
        limit: Int = 25
    ) -> [T] {
        let normQuery = FuzzySearchMatcher.normalize(query, stripLeadingThe: true)
        let queryTokens = FuzzySearchMatcher.tokenize(normQuery)
        guard !queryTokens.isEmpty else {
            return Array(items.prefix(limit))
        }
        let queryTokenBytes = queryTokens.map { Array($0.utf8) }

        var scored: [(item: T, score: Double)] = []
        scored.reserveCapacity(min(items.count, limit * 2))

        for item in items {
            let primary = primaryText(item)
            let secondary = secondaryText(item)

            let normPrimary = FuzzySearchMatcher.normalize(primary, stripLeadingThe: true)
            let primaryTokens = FuzzySearchMatcher.tokenize(normPrimary).map { Array($0.utf8) }
            var bestScore = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: normPrimary,
                candidateTokens: primaryTokens
            ).map { $0 + 60.0 }

            if bestScore == nil, !secondary.isEmpty {
                let combined = FuzzySearchMatcher.normalize("\(primary) \(secondary)", stripLeadingThe: false)
                let combinedTokens = FuzzySearchMatcher.tokenize(combined).map { Array($0.utf8) }
                bestScore = FuzzySearchMatcher.scoreMatch(
                    normalizedQuery: normQuery,
                    queryTokenBytes: queryTokenBytes,
                    candidateNormalized: combined,
                    candidateTokens: combinedTokens
                )
            }

            if let score = bestScore {
                scored.append((item, score))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return primaryText(lhs.item).localizedStandardCompare(primaryText(rhs.item)) == .orderedAscending
        }
        return scored.prefix(limit).map(\.item)
    }
}

/// Siri knows only the names suggested here, and an app can teach it at most a thousand phrases. A name counts once for
/// every phrase it is part of, up to three in some languages. Of a bigger library, the names played most are taken.
enum SiriNameBudget {
    static let albums = 120
    static let artists = 120
    static let playlists = 60

    /// Keeps the order of `all`.
    static func names<T>(from all: [T], limit: Int, plays: (T) -> Int) -> [T] {
        guard all.count > limit else { return all }
        let counts = all.map(plays)
        let ranked = all.indices.sorted { counts[$0] == counts[$1] ? $0 < $1 : counts[$0] > counts[$1] }
        return ranked.prefix(limit).sorted().map { all[$0] }
    }
}

// MARK: - Album Entity & Query

public struct AlbumAppEntity: AppEntity, Sendable, Hashable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Album")
    }

    public static var defaultQuery = AlbumEntityQuery()

    public let id: String
    public let title: String
    public let artist: String
    public let trackCount: Int
    public let year: Int?
    var plays = 0

    public init(id: String, title: String, artist: String, trackCount: Int, year: Int? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.trackCount = trackCount
        self.year = year
    }

    init(album: GroupedAlbum) {
        self.init(
            id: album.id, title: album.title, artist: album.albumArtist, trackCount: album.trackCount, year: album.year
        )
        plays = album.tracks.reduce(0) { $0 + $1.playCount }
    }

    public var displayRepresentation: DisplayRepresentation {
        let subtitleText: String
        if let year {
            subtitleText = "\(artist) · \(year)"
        } else {
            subtitleText = artist
        }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(subtitleText)",
            image: .init(systemName: "square.stack")
        )
    }
}

public struct AlbumEntityQuery: EnumerableEntityQuery, EntityStringQuery, Sendable {
    public init() {}

    public func allEntities() async throws -> [AlbumAppEntity] {
        let all = try await loadAlbums()
        return Array(all.prefix(250))
    }

    public func entities(for identifiers: [String]) async throws -> [AlbumAppEntity] {
        let wanted = Set(identifiers)
        guard !wanted.isEmpty else { return [] }
        let all = try await loadAlbums()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    public func entities(matching string: String) async throws -> [AlbumAppEntity] {
        let all = try await loadAlbums()
        return IntentFuzzyRanking.rank(
            items: all,
            query: string,
            primaryText: \.title,
            secondaryText: \.artist,
            limit: 25
        )
    }

    public func suggestedEntities() async throws -> [AlbumAppEntity] {
        let all = try await loadAlbums()
        return SiriNameBudget.names(from: all, limit: SiriNameBudget.albums, plays: \.plays)
    }

    private func loadAlbums() async throws -> [AlbumAppEntity] {
        try await currentAlbums()
    }
}

// MARK: - Playlist Entity & Query

public struct PlaylistAppEntity: AppEntity, Sendable, Hashable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Playlist")
    }

    public static var defaultQuery = PlaylistEntityQuery()

    public let id: String
    public let playlistID: UUID
    public let name: String
    public let isSmart: Bool
    public let subtitleText: String

    public init(playlistID: UUID, name: String, isSmart: Bool, subtitleText: String) {
        self.id = "\(isSmart ? "smart" : "manual"):\(playlistID.uuidString)"
        self.playlistID = playlistID
        self.name = name
        self.isSmart = isSmart
        self.subtitleText = subtitleText
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(subtitleText)",
            image: .init(systemName: isSmart ? "gearshape.2" : "music.note.list")
        )
    }
}

public struct PlaylistEntityQuery: EnumerableEntityQuery, EntityStringQuery, Sendable {
    public init() {}

    public func allEntities() async throws -> [PlaylistAppEntity] {
        let all = try await loadPlaylists()
        return Array(all.prefix(250))
    }

    public func entities(for identifiers: [String]) async throws -> [PlaylistAppEntity] {
        guard !identifiers.isEmpty else { return [] }
        let all = try await loadPlaylists()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    public func entities(matching string: String) async throws -> [PlaylistAppEntity] {
        let all = try await loadPlaylists()
        return IntentFuzzyRanking.rank(
            items: all,
            query: string,
            primaryText: \.name,
            limit: 25
        )
    }

    public func suggestedEntities() async throws -> [PlaylistAppEntity] {
        let all = try await loadPlaylists()
        return Array(all.prefix(SiriNameBudget.playlists))
    }

    private func loadPlaylists() async throws -> [PlaylistAppEntity] {
        let db = try await MainActor.run { try MobileIntentRouter.shared.resolveDatabase() }
        let manual = try await db.fetchManualPlaylists()
        let smart = try await db.fetchSmartPlaylists()

        let manualEntities = manual.map { playlist -> PlaylistAppEntity in
            return PlaylistAppEntity(
                playlistID: playlist.id,
                name: playlist.name,
                isSmart: false,
                subtitleText: countText(playlist.trackIDs.count, "song")
            )
        }
        let smartEntities = smart.map { playlist in
            PlaylistAppEntity(
                playlistID: playlist.id,
                name: playlist.name,
                isSmart: true,
                subtitleText: String(localized: "Smart Playlist")
            )
        }
        return (manualEntities + smartEntities).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - Artist Entity & Query

public struct ArtistAppEntity: AppEntity, Sendable, Hashable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Artist")
    }

    public static var defaultQuery = ArtistEntityQuery()

    public let id: String
    public let name: String
    public let trackCount: Int
    public let albumCount: Int
    var plays = 0

    public init(id: String, name: String, trackCount: Int, albumCount: Int) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
        self.albumCount = albumCount
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(countText(albumCount, "album")) · \(countText(trackCount, "song"))",
            image: .init(systemName: "music.mic")
        )
    }
}

public struct ArtistEntityQuery: EnumerableEntityQuery, EntityStringQuery, Sendable {
    public init() {}

    public func allEntities() async throws -> [ArtistAppEntity] {
        let all = try await loadArtists()
        return Array(all.prefix(250))
    }

    public func entities(for identifiers: [String]) async throws -> [ArtistAppEntity] {
        guard !identifiers.isEmpty else { return [] }
        let all = try await loadArtists()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    public func entities(matching string: String) async throws -> [ArtistAppEntity] {
        let all = try await loadArtists()
        return IntentFuzzyRanking.rank(
            items: all,
            query: string,
            primaryText: \.name,
            limit: 25
        )
    }

    public func suggestedEntities() async throws -> [ArtistAppEntity] {
        let all = try await loadArtists()
        return SiriNameBudget.names(from: all, limit: SiriNameBudget.artists, plays: \.plays)
    }

    private func loadArtists() async throws -> [ArtistAppEntity] {
        let albums = try await currentAlbums()

        var byKey: [String: (name: String, tracks: Int, albums: Int, plays: Int)] = [:]
        for album in albums {
            let key = AlbumGrouper.normalizeGroupingToken(album.artist)
            guard !key.isEmpty else { continue }
            if let existing = byKey[key] {
                byKey[key] = (
                    existing.name, existing.tracks + album.trackCount, existing.albums + 1, existing.plays + album.plays
                )
            } else {
                byKey[key] = (album.artist, album.trackCount, 1, album.plays)
            }
        }

        return byKey.map { key, value -> ArtistAppEntity in
            var artist = ArtistAppEntity(
                id: key,
                name: value.name,
                trackCount: value.tracks,
                albumCount: value.albums
            )
            artist.plays = value.plays
            return artist
        }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - Saved Queue Entity & Query

public struct SavedQueueAppEntity: AppEntity, Sendable, Hashable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Saved Queue")
    }

    public static var defaultQuery = SavedQueueEntityQuery()

    public let id: UUID
    public let name: String
    public let trackCount: Int

    public init(id: UUID, name: String, trackCount: Int) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(countText(trackCount, "song"))",
            image: .init(systemName: "list.bullet.rectangle")
        )
    }
}

public struct SavedQueueEntityQuery: EnumerableEntityQuery, EntityStringQuery, Sendable {
    public init() {}

    public func allEntities() async throws -> [SavedQueueAppEntity] {
        let all = try await loadQueues()
        return Array(all.prefix(100))
    }

    public func entities(for identifiers: [UUID]) async throws -> [SavedQueueAppEntity] {
        guard !identifiers.isEmpty else { return [] }
        let all = try await loadQueues()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    public func entities(matching string: String) async throws -> [SavedQueueAppEntity] {
        let all = try await loadQueues()
        return IntentFuzzyRanking.rank(
            items: all,
            query: string,
            primaryText: \.name,
            limit: 25
        )
    }

    public func suggestedEntities() async throws -> [SavedQueueAppEntity] {
        let all = try await loadQueues()
        return Array(all.prefix(25))
    }

    private func loadQueues() async throws -> [SavedQueueAppEntity] {
        let db = try await MainActor.run { try MobileIntentRouter.shared.resolveDatabase() }
        let saved = try await db.fetchSavedQueues()
        return saved.map { queue in
            SavedQueueAppEntity(
                id: queue.id,
                name: queue.name,
                trackCount: queue.trackIDs.count
            )
        }
    }
}

// MARK: - Playback App Intents

public struct PlayAlbumIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play Album in SonoKeep"
    public static var description = IntentDescription("Plays an album from your local SonoKeep library.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Album", requestValueDialog: "Which album would you like to play?")
    public var album: AlbumAppEntity

    public init() {}

    public init(album: AlbumAppEntity) {
        self.album = album
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$album) in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        let played = await MobileIntentRouter.shared.playAlbum(albumKey: album.id)
        guard played else {
            throw await playbackProblem(String(localized: "No playable tracks found for \(album.title)."))
        }
        return .result(dialog: "Playing \(album.title).")
    }
}

public struct PlayPlaylistIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play Playlist in SonoKeep"
    public static var description = IntentDescription("Plays a manual or smart playlist from your SonoKeep library.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Playlist", requestValueDialog: "Which playlist would you like to play?")
    public var playlist: PlaylistAppEntity

    public init() {}

    public init(playlist: PlaylistAppEntity) {
        self.playlist = playlist
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist) in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        let played = await MobileIntentRouter.shared.playPlaylist(
            id: playlist.playlistID,
            isSmart: playlist.isSmart
        )
        guard played else {
            throw await playbackProblem(String(localized: "No playable tracks found in \(playlist.name)."))
        }
        return .result(dialog: "Playing \(playlist.name).")
    }
}

public struct PlayArtistIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play Artist in SonoKeep"
    public static var description = IntentDescription("Plays songs by an artist in your SonoKeep library.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Artist", requestValueDialog: "Which artist would you like to play?")
    public var artist: ArtistAppEntity

    public init() {}

    public init(artist: ArtistAppEntity) {
        self.artist = artist
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$artist) in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        let played = await MobileIntentRouter.shared.playArtist(name: artist.name)
        guard played else {
            throw await playbackProblem(String(localized: "No playable tracks found for \(artist.name)."))
        }
        return .result(dialog: "Playing \(artist.name).")
    }
}

public struct TogglePlaybackIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play or Pause SonoKeep"
    public static var description = IntentDescription("Toggles playback in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Play or pause SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        guard let isPlaying = await MobileIntentRouter.shared.togglePlayPauseAndWait() else {
            throw await playbackProblem(String(localized: "Nothing is currently playing in SonoKeep."))
        }
        return .result(dialog: isPlaying ? "Playing SonoKeep." : "Paused SonoKeep.")
    }
}

public struct SwitchSavedQueueIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Switch Queue in SonoKeep"
    public static var description = IntentDescription("Switches playback to one of your saved queues in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Saved Queue", requestValueDialog: "Which saved queue would you like to switch to?")
    public var savedQueue: SavedQueueAppEntity

    public init() {}

    public init(savedQueue: SavedQueueAppEntity) {
        self.savedQueue = savedQueue
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Switch queue to \(\.$savedQueue) in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        let switched = await MobileIntentRouter.shared.switchSavedQueue(id: savedQueue.id)
        guard switched else {
            throw await playbackProblem(String(localized: "Saved queue \(savedQueue.name) was not found."))
        }
        return .result(dialog: "Switched to \(savedQueue.name).")
    }
}

// MARK: - Wave N Action Button & Shortcuts Power Intents

public struct BookmarkCurrentTrackIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Bookmark Current Song in SonoKeep"
    public static var description = IntentDescription("Drops a timestamped bookmark at the current playback position in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Note")
    public var note: String?

    public init() {}

    public init(note: String? = nil) {
        self.note = note
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Bookmark current song in SonoKeep") {
            \.$note
        }
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        try await requireNoRadio()
        let added = await MobileIntentRouter.shared.bookmarkCurrentTrack(note: note)
        guard added else {
            throw await playbackProblem(String(localized: "Nothing is currently playing in SonoKeep."))
        }
        return .result(dialog: "Bookmark added in SonoKeep.")
    }
}

public struct ToggleLoveCurrentTrackIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Love Current Song in SonoKeep"
    public static var description = IntentDescription("Toggles the Loved status on the currently playing song in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Toggle Loved on current song in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        try await requireNoRadio()
        let ok = await MobileIntentRouter.shared.toggleLoveCurrentTrack()
        guard ok else {
            throw await playbackProblem(String(localized: "Nothing is currently playing in SonoKeep."))
        }
        let isLoved = await MainActor.run {
            MobileIntentRouter.shared.currentQueueSnapshot().isLoved
        }
        return .result(dialog: isLoved ? "Loved current song in SonoKeep." : "Removed current song from Loved.")
    }
}

public struct StartSleepTimerIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Start Sleep Timer in SonoKeep"
    public static var description = IntentDescription("Starts a SonoKeep sleep timer that smoothly fades out and pauses playback.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 180))
    public var minutes: Int

    public init() {
        self.minutes = 30
    }

    public init(minutes: Int) {
        self.minutes = max(1, min(180, minutes))
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Start \(\.$minutes)-minute sleep timer in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let clamped = max(1, min(180, minutes))
        try await openPlayer()
        _ = await MainActor.run {
            MobileIntentRouter.shared.startSleepTimer(minutes: clamped)
        }
        return .result(dialog: "SonoKeep sleep timer set for \(clamped) minutes.")
    }
}

public struct ToggleEQBypassIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Toggle EQ Bypass in SonoKeep"
    public static var description = IntentDescription("Bypasses or re-enables SonoKeep's active equalizer for instant A/B comparison.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Toggle EQ bypass in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await openPlayer()
        let bypassed = await MainActor.run {
            MobileIntentRouter.shared.toggleEQBypass()
        }
        if let bypassed {
            return .result(dialog: bypassed ? "Equalizer bypassed in SonoKeep." : "Equalizer enabled in SonoKeep.")
        }
        return .result(dialog: "Toggled equalizer bypass in SonoKeep.")
    }
}

public struct GetCurrentTrackInfoIntent: AppIntent {
    public static var title: LocalizedStringResource = "Get Current Song Info in SonoKeep"
    public static var description = IntentDescription("Returns the title, artist, album, format, and position of the song playing in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Get current song info in SonoKeep")
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await openPlayer()
        let playback = await MainActor.run {
            MobileAppContainer.shared.playbackController
        }
        await playback.restoreLastSessionIfNeeded()
        let summary = await MainActor.run {
            MobileIntentRouter.shared.currentTrackInfoSummary()
        }
        if let summary {
            return .result(value: summary, dialog: "\(summary)")
        }
        return .result(value: "", dialog: "Nothing is currently playing in SonoKeep.")
    }
}
