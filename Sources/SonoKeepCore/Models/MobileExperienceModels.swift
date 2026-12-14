import Foundation

// MARK: - Customizable Mobile Home Sections

/// Sections available on the customizable iPhone/iPad Home screen.
public enum HomeSectionKind: Codable, Sendable, Hashable, Identifiable {
    case recentlyAdded
    case mostPlayed
    case loved
    case thisTimeLastYear
    case smartPlaylist(UUID)
    case genre(String)
    case savedQueues
    case albums

    public var id: String {
        switch self {
        case .recentlyAdded: return "recentlyAdded"
        case .mostPlayed: return "mostPlayed"
        case .loved: return "loved"
        case .thisTimeLastYear: return "thisTimeLastYear"
        case .smartPlaylist(let id): return "smartPlaylist:\(id.uuidString)"
        case .genre(let name): return "genre:\(name.lowercased())"
        case .savedQueues: return "savedQueues"
        case .albums: return "albums"
        }
    }

    public var defaultTitle: String {
        switch self {
        case .recentlyAdded: return "Recently Added"
        case .mostPlayed: return "Most Played"
        case .loved: return "Loved"
        case .thisTimeLastYear: return "This Time Last Year"
        case .smartPlaylist: return "Smart Playlist"
        case .genre(let name): return name
        case .savedQueues: return "Saved Queues"
        case .albums: return "Albums"
        }
    }

    public var systemImage: String {
        switch self {
        case .recentlyAdded: return "clock"
        case .mostPlayed: return "chart.bar"
        case .loved: return "heart"
        case .thisTimeLastYear: return "calendar.badge.clock"
        case .smartPlaylist: return "gearshape.2"
        case .genre: return "guitars"
        case .savedQueues: return "list.bullet.rectangle"
        case .albums: return "square.stack"
        }
    }
}

public struct HomeSectionItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { kind.id }
    public var kind: HomeSectionKind
    public var isVisible: Bool
    public var customTitle: String?

    public var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        return kind.defaultTitle
    }

    public init(
        kind: HomeSectionKind,
        isVisible: Bool = true,
        customTitle: String? = nil
    ) {
        self.kind = kind
        self.isVisible = isVisible
        self.customTitle = customTitle
    }
}

/// Ordered, user-customizable Home screen section layout for iPhone and iPad.
public struct HomeSectionConfig: Codable, Sendable, Hashable {
    public var sections: [HomeSectionItem]

    public static let `default` = HomeSectionConfig(sections: [
        HomeSectionItem(kind: .recentlyAdded, isVisible: true),
        HomeSectionItem(kind: .albums, isVisible: true),
        HomeSectionItem(kind: .loved, isVisible: true),
        HomeSectionItem(kind: .mostPlayed, isVisible: true),
        HomeSectionItem(kind: .savedQueues, isVisible: true),
        HomeSectionItem(kind: .thisTimeLastYear, isVisible: true)
    ])

    public init(sections: [HomeSectionItem] = HomeSectionConfig.default.sections) {
        self.sections = Self.deduplicated(sections)
    }

    public var visibleSections: [HomeSectionItem] {
        sections.filter(\.isVisible)
    }

    public mutating func setVisible(_ kind: HomeSectionKind, visible: Bool) {
        if let idx = sections.firstIndex(where: { $0.kind == kind }) {
            sections[idx].isVisible = visible
        } else if visible {
            sections.append(HomeSectionItem(kind: kind, isVisible: true))
        }
    }

    public mutating func addSmartPlaylist(id: UUID, title: String? = nil) {
        let kind = HomeSectionKind.smartPlaylist(id)
        if let idx = sections.firstIndex(where: { $0.kind == kind }) {
            sections[idx].isVisible = true
            if let title { sections[idx].customTitle = title }
        } else {
            sections.append(HomeSectionItem(kind: kind, isVisible: true, customTitle: title))
        }
    }

    public mutating func addGenre(_ genre: String) {
        let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let kind = HomeSectionKind.genre(trimmed)
        if let idx = sections.firstIndex(where: { $0.kind.id == kind.id }) {
            sections[idx].isVisible = true
        } else {
            sections.append(HomeSectionItem(kind: kind, isVisible: true))
        }
    }

    public mutating func remove(kind: HomeSectionKind) {
        sections.removeAll { $0.kind.id == kind.id }
    }

    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().compactMap { sections.indices.contains($0) ? sections[$0] : nil }
        for idx in source.sorted(by: >) where sections.indices.contains(idx) {
            sections.remove(at: idx)
        }
        let adjusted = min(max(0, destination - source.filter { $0 < destination }.count), sections.count)
        sections.insert(contentsOf: moving, at: adjusted)
    }

    private static func deduplicated(_ items: [HomeSectionItem]) -> [HomeSectionItem] {
        var seen = Set<String>()
        var result: [HomeSectionItem] = []
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }
}

// MARK: - Per-Route EQ (AirPods, Wired, CarPlay, Bluetooth, Speaker)

/// Output route categories for automatic per-route EQ switching on iOS and iPadOS.
public enum AudioOutputRouteKind: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case airPods
    case wiredHeadphones
    case carPlay
    case bluetooth
    case speaker

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .airPods: return "AirPods"
        case .wiredHeadphones: return "Wired Headphones"
        case .carPlay: return "CarPlay"
        case .bluetooth: return "Bluetooth"
        case .speaker: return "Speaker"
        }
    }

    public var systemImage: String {
        switch self {
        case .airPods: return "airpodspro"
        case .wiredHeadphones: return "headphones"
        case .carPlay: return "car.fill"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .speaker: return "speaker.wave.2.fill"
        }
    }
}

/// Complete EQ + DSP configuration remembered independently for each output route.
public struct EQSettings: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    public var presetID: String
    public var preampDb: Double
    /// 10-band graphic EQ gains (31, 62, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz).
    public var graphicGainsDb: [Double]
    public var parametricBands: [EQBand]
    public var headphoneProfileID: String?
    public var crossfeedPreset: CrossfeedPreset

    public static let flat = EQSettings()

    public init(
        isEnabled: Bool = false,
        presetID: String = "flat",
        preampDb: Double = 0.0,
        graphicGainsDb: [Double] = Array(repeating: 0.0, count: 10),
        parametricBands: [EQBand] = [],
        headphoneProfileID: String? = nil,
        crossfeedPreset: CrossfeedPreset = .off
    ) {
        self.isEnabled = isEnabled
        self.presetID = presetID
        self.preampDb = max(-24.0, min(24.0, preampDb))
        if graphicGainsDb.count == 10 {
            self.graphicGainsDb = graphicGainsDb.map { max(-24.0, min(24.0, $0)) }
        } else {
            var padded = Array(graphicGainsDb.prefix(10)).map { max(-24.0, min(24.0, $0)) }
            while padded.count < 10 { padded.append(0.0) }
            self.graphicGainsDb = padded
        }
        self.parametricBands = parametricBands
        self.headphoneProfileID = headphoneProfileID
        self.crossfeedPreset = crossfeedPreset
    }
}

/// Maps each `AudioOutputRouteKind` to its saved `EQSettings`.
public struct PerRouteEQStore: Codable, Sendable, Hashable {
    public var settingsByRoute: [AudioOutputRouteKind: EQSettings]

    public init(settingsByRoute: [AudioOutputRouteKind: EQSettings] = [:]) {
        self.settingsByRoute = settingsByRoute
    }

    public func settings(for route: AudioOutputRouteKind) -> EQSettings {
        settingsByRoute[route] ?? .flat
    }

    public mutating func setSettings(_ settings: EQSettings, for route: AudioOutputRouteKind) {
        settingsByRoute[route] = settings
    }

    public mutating func reset(for route: AudioOutputRouteKind) {
        settingsByRoute.removeValue(forKey: route)
    }

    public mutating func resetAll() {
        settingsByRoute.removeAll()
    }
}

// MARK: - Supporter Cosmetics (Zero Functional Feature Gating)

/// Optional one-time Family Sharing Studio Pass cosmetics metadata (`$19.99` non-consumable, Universal across Mac, iPhone, and iPad).
public enum SupporterProduct {
    public static let productID = "audio.sonokeep.supporter"
    public static let displayName = "SonoKeep Studio Pass"
    public static let referencePriceUSD: Decimal = Decimal(string: "19.99")!
    public static let isFamilyShareable = true
}

/// StoreKit 2 entitlement snapshot for optional Supporter cosmetics.
public struct SupporterEntitlement: Codable, Sendable, Hashable {
    public var isSupporter: Bool
    public var purchasedAt: Date?
    public var transactionID: String?
    public var isFamilyShared: Bool

    public static let free = SupporterEntitlement(isSupporter: false)

    public init(
        isSupporter: Bool = false,
        purchasedAt: Date? = nil,
        transactionID: String? = nil,
        isFamilyShared: Bool = false
    ) {
        self.isSupporter = isSupporter
        self.purchasedAt = purchasedAt
        self.transactionID = transactionID
        self.isFamilyShared = isFamilyShared
    }
}

/// All functional capabilities in SonoKeep Mobile. Every case is permanently free.
public enum MobileFunctionalFeature: String, CaseIterable, Sendable, Hashable {
    case losslessPlayback
    case gaplessAndCrossfade
    case tenBandAndParametricEQ
    case perRouteEQ
    case replayGain
    case wifiMacSync
    case twoWayStatsAndTagSync
    case smartPlaylists
    case fuzzySearch
    case savedQueues
    case lyricsViewer
    case sleepTimer
    case carPlay
    case widgetsAndLiveActivities
    case localFilesAndShareImport
}

/// Extra Supporter-only accent colors beyond the 5 free Mac-matched accents.
public enum SupporterAccentColor: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case amber
    case cobalt
    case rosewood
    case sage
    case copper
    case plum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .amber: return "Amber"
        case .cobalt: return "Cobalt"
        case .rosewood: return "Rosewood"
        case .sage: return "Sage"
        case .copper: return "Copper"
        case .plum: return "Plum"
        }
    }
}

/// Extra Supporter-only themes beyond the free themes.
public enum SupporterThemePreset: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case midnightOLED
    case warmVinyl
    case nordicFrost
    case sepiaTape

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .midnightOLED: return "Midnight OLED"
        case .warmVinyl: return "Warm Vinyl"
        case .nordicFrost: return "Nordic Frost"
        case .sepiaTape: return "Sepia Tape"
        }
    }
}

/// Alternate home-screen app icons (default is free; alternates are Supporter cosmetics).
public enum AlternateAppIcon: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case braunDial
    case reelToReel
    case monochrome
    case vermilionSquare

    public var id: String { rawValue }

    public var isSupporterOnly: Bool {
        self != .standard
    }

    public var displayName: String {
        switch self {
        case .standard: return "Default"
        case .braunDial: return "Studio Dial"
        case .reelToReel: return "Reel to Reel"
        case .monochrome: return "Monochrome"
        case .vermilionSquare: return "Vermilion Dial"
        }
    }

    public var iconName: String? {
        self == .standard ? nil : "AppIcon-\(rawValue)"
    }
}

/// Now Playing visual presentation styles (standard is free; alternates are Supporter cosmetics).
public enum NowPlayingStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case vinylDisc
    case technicalConsole
    case fullBleedArtwork

    public var id: String { rawValue }

    public var isSupporterOnly: Bool {
        self != .standard
    }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .vinylDisc: return "Turntable"
        case .technicalConsole: return "Technical"
        case .fullBleedArtwork: return "Full Bleed"
        }
    }
}

/// Shared cosmetic appearance preferences for iPhone & iPad.
///
/// The 5 free accents match macOS (`SKAccentColor`: System, Vermilion, Slate Blue, Forest, Graphite).
/// Optional Supporter unlocks cosmetics only: extra themes, extra accents, alternate app icons,
/// and Now Playing styles. Zero functional features are ever gated.
public struct CosmeticPreferences: Codable, Sendable, Hashable {
    public static let freeAccents: [SKAccentColor] = SKAccentColor.allCases // 5 accents matching Mac

    public var freeTheme: SKThemePreset
    public var freeAccent: SKAccentColor
    public var supporterTheme: SupporterThemePreset?
    public var supporterAccent: SupporterAccentColor?
    public var appIcon: AlternateAppIcon
    public var nowPlayingStyle: NowPlayingStyle

    public init(
        freeTheme: SKThemePreset = .studio,
        freeAccent: SKAccentColor = .system,
        supporterTheme: SupporterThemePreset? = nil,
        supporterAccent: SupporterAccentColor? = nil,
        appIcon: AlternateAppIcon = .standard,
        nowPlayingStyle: NowPlayingStyle = .standard
    ) {
        self.freeTheme = freeTheme
        self.freeAccent = freeAccent
        self.supporterTheme = supporterTheme
        self.supporterAccent = supporterAccent
        self.appIcon = appIcon
        self.nowPlayingStyle = nowPlayingStyle
    }

    /// Structural guarantee: every functional feature is always free regardless of Supporter status.
    public static func isFeatureFree(_ feature: MobileFunctionalFeature) -> Bool {
        true
    }

    public func activeSupporterTheme(entitlement: SupporterEntitlement) -> SupporterThemePreset? {
        entitlement.isSupporter ? supporterTheme : nil
    }

    public func activeSupporterAccent(entitlement: SupporterEntitlement) -> SupporterAccentColor? {
        entitlement.isSupporter ? supporterAccent : nil
    }

    public func effectiveAppIcon(entitlement: SupporterEntitlement) -> AlternateAppIcon {
        if appIcon.isSupporterOnly && !entitlement.isSupporter {
            return .standard
        }
        return appIcon
    }

    public func effectiveNowPlayingStyle(entitlement: SupporterEntitlement) -> NowPlayingStyle {
        if nowPlayingStyle.isSupporterOnly && !entitlement.isSupporter {
            return .standard
        }
        return nowPlayingStyle
    }
}

// MARK: - Sync Scope Configuration

/// Per-device selective Wi-Fi sync scope negotiated between iPhone/iPad and Mac.
public struct SyncScopeConfiguration: Codable, Sendable, Hashable {
    public var syncEntireLibrary: Bool
    public var albumKeys: Set<String>
    public var artistNames: Set<String>
    public var manualPlaylistIDs: Set<UUID>
    public var smartPlaylistIDs: Set<UUID>
    public var includeMostPlayedCount: Int?
    public var includeRecentlyAddedCount: Int?
    public var spaceLimitBytes: Int64?
    public var saveSpaceTranscodeAAC256: Bool
    public var keepScreenAwakeWhileSyncing: Bool
    public var allowOvernightChargingTopUp: Bool

    public init(
        syncEntireLibrary: Bool = false,
        albumKeys: Set<String> = [],
        artistNames: Set<String> = [],
        manualPlaylistIDs: Set<UUID> = [],
        smartPlaylistIDs: Set<UUID> = [],
        includeMostPlayedCount: Int? = nil,
        includeRecentlyAddedCount: Int? = nil,
        spaceLimitBytes: Int64? = nil,
        saveSpaceTranscodeAAC256: Bool = false,
        keepScreenAwakeWhileSyncing: Bool = true,
        allowOvernightChargingTopUp: Bool = false
    ) {
        self.syncEntireLibrary = syncEntireLibrary
        self.albumKeys = albumKeys
        self.artistNames = artistNames
        self.manualPlaylistIDs = manualPlaylistIDs
        self.smartPlaylistIDs = smartPlaylistIDs
        self.includeMostPlayedCount = includeMostPlayedCount
        self.includeRecentlyAddedCount = includeRecentlyAddedCount
        self.spaceLimitBytes = spaceLimitBytes
        self.saveSpaceTranscodeAAC256 = saveSpaceTranscodeAAC256
        self.keepScreenAwakeWhileSyncing = keepScreenAwakeWhileSyncing
        self.allowOvernightChargingTopUp = allowOvernightChargingTopUp
    }

    /// Evaluates whether `track` is selected by this scope configuration.
    public func includes(
        track: Track,
        manualPlaylistTrackIDs: Set<UUID> = [],
        smartPlaylistTrackIDs: Set<UUID> = [],
        mostPlayedTrackIDs: Set<UUID> = [],
        recentlyAddedTrackIDs: Set<UUID> = []
    ) -> Bool {
        guard SupportedMobileFormats.isSupported(format: track.format) else {
            return false
        }
        if syncEntireLibrary { return true }
        if manualPlaylistTrackIDs.contains(track.id) { return true }
        if smartPlaylistTrackIDs.contains(track.id) { return true }
        if mostPlayedTrackIDs.contains(track.id) { return true }
        if recentlyAddedTrackIDs.contains(track.id) { return true }
        if !albumKeys.isEmpty {
            let key = AlbumGrouper.canonicalAlbumKey(for: track)
            if albumKeys.contains(key) { return true }
        }
        if !artistNames.isEmpty {
            let normalizedArtists = Set(artistNames.map { AlbumGrouper.normalizeGroupingToken($0) })
            let albumArtist = AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track))
            if normalizedArtists.contains(albumArtist) { return true }
            if track.artists.contains(where: { normalizedArtists.contains(AlbumGrouper.normalizeGroupingToken($0)) }) {
                return true
            }
        }
        return false
    }
}

// MARK: - Supported Mobile Formats (Explicit DSD & WMA Refusal)

public enum MobileFormatSupportDecision: Sendable, Hashable {
    case supported(AudioFormat)
    case refused(format: AudioFormat, reason: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }

    public var refusalReason: String? {
        if case .refused(_, let reason) = self { return reason }
        return nil
    }
}

/// Authoritative format support table for SonoKeep on iPhone and iPad.
/// Supports FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, and APE.
/// Explicitly refuses DSD (`.dsf`, `.dff`) and WMA (`.wma`) with a clear one-line reason.
public enum SupportedMobileFormats {
    public static let supportedFormats: Set<AudioFormat> = [
        .flac, .alac, .aac, .mp3, .wav, .aiff, .ogg, .opus, .wavpack, .ape
    ]

    public static let refusedFormats: Set<AudioFormat> = [
        .dsf, .dff, .wma
    ]

    public static let supportedExtensions: Set<String> = [
        "flac", "alac", "m4a", "mp4", "aac", "mp3", "wav", "wave",
        "aif", "aiff", "aifc", "ogg", "oga", "opus", "wv", "ape"
    ]

    public static let refusedExtensions: Set<String> = [
        "dsf", "dff", "wma"
    ]

    public static let dsdRefusalReason =
        "DSD files (.dsf, .dff) are not supported on iPhone and iPad. Keep them on Mac or convert to FLAC or ALAC."

    public static let wmaRefusalReason =
        "WMA files (.wma) are not supported on iPhone and iPad."

    public static let unknownRefusalReason =
        "This audio format is not supported on iPhone and iPad."

    public static func isSupported(format: AudioFormat) -> Bool {
        supportedFormats.contains(format)
    }

    public static func isSupported(fileExtension ext: String) -> Bool {
        supportedExtensions.contains(ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased())
    }

    public static func evaluate(format: AudioFormat) -> MobileFormatSupportDecision {
        if supportedFormats.contains(format) {
            return .supported(format)
        }
        switch format {
        case .dsf, .dff:
            return .refused(format: format, reason: dsdRefusalReason)
        case .wma:
            return .refused(format: format, reason: wmaRefusalReason)
        default:
            return .refused(format: format, reason: unknownRefusalReason)
        }
    }

    public static func evaluate(fileExtension ext: String) -> MobileFormatSupportDecision {
        let cleaned = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let format = AudioFormat.from(fileExtension: cleaned)
        return evaluate(format: format)
    }
}

// MARK: - Schema v6 Database Records (Change Log, Sync Peers, Saved Queues, Listening Stats)

public enum ChangeLogEntityType: String, Codable, Sendable, Hashable {
    case track
    case manualPlaylist
    case smartPlaylist
    case artwork
}

public enum ChangeLogOperation: String, Codable, Sendable, Hashable {
    case upsert
    case delete
    case rating
    case loved
    case playDelta
    case tagEdit
    case playlistMutation
}

/// Compact row stored in `change_log` so delta sync at 50,000+ tracks queries `WHERE seq > ?` in milliseconds.
public struct ChangeLogEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64 { seq }
    public var seq: Int64
    public var entityType: ChangeLogEntityType
    public var entityID: String
    public var op: ChangeLogOperation
    public var payloadJSON: String
    public var originDeviceID: String
    public var updatedAt: Date

    public init(
        seq: Int64 = 0,
        entityType: ChangeLogEntityType,
        entityID: String,
        op: ChangeLogOperation,
        payloadJSON: String = "{}",
        originDeviceID: String = "local",
        updatedAt: Date = Date()
    ) {
        self.seq = seq
        self.entityType = entityType
        self.entityID = entityID
        self.op = op
        self.payloadJSON = payloadJSON
        self.originDeviceID = originDeviceID
        self.updatedAt = updatedAt
    }
}

/// Paired Mac/iOS sync peer persisted in `sync_peers`.
public struct SyncPeerRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String { peerID }
    public var peerID: String
    public var displayName: String
    public var deviceModel: String
    public var lastInSeq: Int64
    public var lastOutSeq: Int64
    public var appliedBatchIDs: [UUID]
    public var scope: SyncScopeConfiguration
    public var pairedAt: Date
    public var lastSyncAt: Date?

    public init(
        peerID: String,
        displayName: String,
        deviceModel: String = "",
        lastInSeq: Int64 = 0,
        lastOutSeq: Int64 = 0,
        appliedBatchIDs: [UUID] = [],
        scope: SyncScopeConfiguration = SyncScopeConfiguration(),
        pairedAt: Date = Date(),
        lastSyncAt: Date? = nil
    ) {
        self.peerID = peerID
        self.displayName = displayName
        self.deviceModel = deviceModel
        self.lastInSeq = lastInSeq
        self.lastOutSeq = lastOutSeq
        self.appliedBatchIDs = appliedBatchIDs
        self.scope = scope
        self.pairedAt = pairedAt
        self.lastSyncAt = lastSyncAt
    }
}

/// Musicolet-style saved playback queue persisted in `saved_queues`.
public struct SavedQueue: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var trackIDs: [UUID]
    public var currentIndex: Int
    public var currentPositionSeconds: Double
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        trackIDs: [UUID] = [],
        currentIndex: Int = 0,
        currentPositionSeconds: Double = 0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.trackIDs = trackIDs
        self.currentIndex = max(0, currentIndex)
        self.currentPositionSeconds = max(0, currentPositionSeconds)
        self.updatedAt = updatedAt
    }
}

/// Aggregated on-device listening history statistics computed from `play_history`.
public struct ListeningStatsSummary: Codable, Sendable, Hashable {
    public struct TrackPlayRank: Codable, Sendable, Hashable, Identifiable {
        public var id: UUID { trackID }
        public let trackID: UUID
        public let title: String
        public let artist: String
        public let playCount: Int
        public let totalDurationSeconds: Double

        public init(trackID: UUID, title: String, artist: String, playCount: Int, totalDurationSeconds: Double) {
            self.trackID = trackID
            self.title = title
            self.artist = artist
            self.playCount = playCount
            self.totalDurationSeconds = totalDurationSeconds
        }
    }

    public struct ArtistPlayRank: Codable, Sendable, Hashable, Identifiable {
        public var id: String { artist }
        public let artist: String
        public let playCount: Int
        public let totalDurationSeconds: Double

        public init(artist: String, playCount: Int, totalDurationSeconds: Double) {
            self.artist = artist
            self.playCount = playCount
            self.totalDurationSeconds = totalDurationSeconds
        }
    }

    public let totalPlays: Int
    public let totalDurationSeconds: Double
    public let uniqueTrackCount: Int
    public let topTracks: [TrackPlayRank]
    public let topArtists: [ArtistPlayRank]

    public init(
        totalPlays: Int = 0,
        totalDurationSeconds: Double = 0,
        uniqueTrackCount: Int = 0,
        topTracks: [TrackPlayRank] = [],
        topArtists: [ArtistPlayRank] = []
    ) {
        self.totalPlays = totalPlays
        self.totalDurationSeconds = totalDurationSeconds
        self.uniqueTrackCount = uniqueTrackCount
        self.topTracks = topTracks
        self.topArtists = topArtists
    }
}
