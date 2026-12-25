import Foundation

// MARK: - Customizable Mobile Home Sections (Marvis-Grade Builder, 100% Free)

/// Sections available on the customizable iPhone/iPad Home screen.
public enum HomeSectionKind: Codable, Sendable, Hashable, Identifiable {
    case continueListening
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed
    case loved
    case unplayedAlbums
    case rediscover
    case favoriteArtists
    case hiResAudio
    case availableOffline
    case bookmarks
    case thisTimeLastYear
    case smartPlaylist(UUID)
    case genre(String)
    case savedQueues
    case albums

    public var id: String {
        switch self {
        case .continueListening: return "continueListening"
        case .recentlyAdded: return "recentlyAdded"
        case .recentlyPlayed: return "recentlyPlayed"
        case .mostPlayed: return "mostPlayed"
        case .loved: return "loved"
        case .unplayedAlbums: return "unplayedAlbums"
        case .rediscover: return "rediscover"
        case .favoriteArtists: return "favoriteArtists"
        case .hiResAudio: return "hiResAudio"
        case .availableOffline: return "availableOffline"
        case .bookmarks: return "bookmarks"
        case .thisTimeLastYear: return "thisTimeLastYear"
        case .smartPlaylist(let id): return "smartPlaylist:\(id.uuidString)"
        case .genre(let name): return "genre:\(name.lowercased())"
        case .savedQueues: return "savedQueues"
        case .albums: return "albums"
        }
    }

    public var defaultTitle: String {
        switch self {
        case .continueListening: return String(localized: "Continue Listening")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .recentlyPlayed: return String(localized: "Recently Played")
        case .mostPlayed: return String(localized: "Most Played")
        case .loved: return String(localized: "Loved")
        case .unplayedAlbums: return String(localized: "Unplayed Albums")
        case .rediscover: return String(localized: "Rediscover")
        case .favoriteArtists: return String(localized: "Favorite Artists")
        case .hiResAudio: return String(localized: "Hi-Res Audio")
        case .availableOffline: return String(localized: "Available Offline")
        case .bookmarks: return String(localized: "Bookmarks")
        case .thisTimeLastYear: return String(localized: "This Time Last Year")
        case .smartPlaylist: return String(localized: "Smart Playlist")
        case .genre(let name): return name
        case .savedQueues: return String(localized: "Saved Queues")
        case .albums: return String(localized: "Albums")
        }
    }

    public var systemImage: String {
        switch self {
        case .continueListening: return "play.circle"
        case .recentlyAdded: return "clock"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .mostPlayed: return "chart.bar"
        case .loved: return "heart"
        case .unplayedAlbums: return "square.stack"
        case .rediscover: return "arrow.counterclockwise"
        case .favoriteArtists: return "music.mic"
        case .hiResAudio: return "waveform"
        case .availableOffline: return "arrow.down.circle"
        case .bookmarks: return "bookmark"
        case .thisTimeLastYear: return "calendar.badge.clock"
        case .smartPlaylist: return "gearshape.2"
        case .genre: return "guitars"
        case .savedQueues: return "list.bullet.rectangle"
        case .albums: return "square.stack"
        }
    }

    /// All built-in (non-parametric) Home section kinds available in the Home builder.
    public static let allBuiltInKinds: [HomeSectionKind] = [
        .continueListening,
        .recentlyAdded,
        .albums,
        .recentlyPlayed,
        .mostPlayed,
        .loved,
        .unplayedAlbums,
        .rediscover,
        .favoriteArtists,
        .hiResAudio,
        .availableOffline,
        .bookmarks,
        .savedQueues,
        .thisTimeLastYear
    ]
}

/// Sort override for an individual Home screen section (Marvis-grade per-section customization).
public enum HomeSectionSortMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case `default`
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed
    case titleAscending
    case yearDescending
    case leastPlayed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return String(localized: "Default")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .recentlyPlayed: return String(localized: "Recently Played")
        case .mostPlayed: return String(localized: "Most Played")
        case .titleAscending: return String(localized: "Title (A–Z)")
        case .yearDescending: return String(localized: "Newest Year")
        case .leastPlayed: return String(localized: "Least Played")
        }
    }
}

/// Per-section rules, limits, and filters for the customizable mobile Home screen (100% Free).
public struct HomeSectionFilterRule: Codable, Sendable, Hashable {
    public var limit: Int
    public var sort: HomeSectionSortMode
    public var excludePlayedWithinDays: Int?
    public var losslessOnly: Bool
    public var hiResOnly: Bool
    public var lovedOnly: Bool
    public var hideIfEmpty: Bool

    public static let `default` = HomeSectionFilterRule()

    public init(
        limit: Int = 16,
        sort: HomeSectionSortMode = .default,
        excludePlayedWithinDays: Int? = nil,
        losslessOnly: Bool = false,
        hiResOnly: Bool = false,
        lovedOnly: Bool = false,
        hideIfEmpty: Bool = true
    ) {
        self.limit = max(4, min(60, limit))
        self.sort = sort
        self.excludePlayedWithinDays = excludePlayedWithinDays.map { max(1, min(365, $0)) }
        self.losslessOnly = losslessOnly
        self.hiResOnly = hiResOnly
        self.lovedOnly = lovedOnly
        self.hideIfEmpty = hideIfEmpty
    }

    public var hasCustomFilters: Bool {
        sort != .default
            || excludePlayedWithinDays != nil
            || losslessOnly
            || hiResOnly
            || lovedOnly
            || limit != 16
    }
}

/// Curated 100%-free Home layout presets for fast one-tap personalization.
public enum HomeLayoutPreset: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case essentials
    case collector
    case discovery
    case classical
    case powerLibrary

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .essentials: return String(localized: "Essentials")
        case .collector: return String(localized: "Collector")
        case .discovery: return String(localized: "Discovery")
        case .classical: return String(localized: "Classical & Liner Notes")
        case .powerLibrary: return String(localized: "Power Library")
        }
    }

    public var subtitle: String {
        switch self {
        case .essentials: return String(localized: "Continue Listening, Recently Added, Albums, Loved & Saved Queues")
        case .collector: return String(localized: "Hi-Res Audio, Unplayed Albums, Recently Added, Lossless Focus")
        case .discovery: return String(localized: "Rediscover, Unplayed Albums, This Time Last Year & Favorite Artists")
        case .classical: return String(localized: "Continue Listening, Bookmarks, Albums & Long-Form Sessions")
        case .powerLibrary: return String(localized: "Saved Queues, Recently Played, Most Played, Available Offline & Smart Shelves")
        }
    }
}

public struct HomeSectionItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { kind.id }
    public var kind: HomeSectionKind
    public var isVisible: Bool
    public var customTitle: String?
    public var rule: HomeSectionFilterRule

    enum CodingKeys: String, CodingKey {
        case kind, isVisible, customTitle, rule
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        return kind.defaultTitle
    }

    public init(
        kind: HomeSectionKind,
        isVisible: Bool = true,
        customTitle: String? = nil,
        rule: HomeSectionFilterRule = .default
    ) {
        self.kind = kind
        self.isVisible = isVisible
        self.customTitle = customTitle
        self.rule = rule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decode(HomeSectionKind.self, forKey: .kind)
        self.isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        self.customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        self.rule = try c.decodeIfPresent(HomeSectionFilterRule.self, forKey: .rule) ?? .default
    }
}

/// Ordered, user-customizable Home screen section layout for iPhone and iPad.
public struct HomeSectionConfig: Codable, Sendable, Hashable {
    public var sections: [HomeSectionItem]

    public static let `default` = HomeSectionConfig(sections: [
        HomeSectionItem(kind: .continueListening, isVisible: true),
        HomeSectionItem(kind: .recentlyAdded, isVisible: true),
        HomeSectionItem(kind: .albums, isVisible: true),
        HomeSectionItem(kind: .loved, isVisible: true),
        HomeSectionItem(kind: .mostPlayed, isVisible: true),
        HomeSectionItem(kind: .savedQueues, isVisible: true),
        HomeSectionItem(kind: .thisTimeLastYear, isVisible: true)
    ])

    public static func preset(_ preset: HomeLayoutPreset) -> HomeSectionConfig {
        switch preset {
        case .essentials:
            return .default
        case .collector:
            return HomeSectionConfig(sections: [
                HomeSectionItem(kind: .hiResAudio, isVisible: true, rule: HomeSectionFilterRule(limit: 20, sort: .recentlyAdded, hiResOnly: true)),
                HomeSectionItem(kind: .unplayedAlbums, isVisible: true, rule: HomeSectionFilterRule(limit: 16, sort: .recentlyAdded, losslessOnly: true)),
                HomeSectionItem(kind: .recentlyAdded, isVisible: true, rule: HomeSectionFilterRule(limit: 20)),
                HomeSectionItem(kind: .albums, isVisible: true, rule: HomeSectionFilterRule(limit: 20, sort: .yearDescending)),
                HomeSectionItem(kind: .favoriteArtists, isVisible: true),
                HomeSectionItem(kind: .availableOffline, isVisible: true)
            ])
        case .discovery:
            return HomeSectionConfig(sections: [
                HomeSectionItem(kind: .rediscover, isVisible: true, rule: HomeSectionFilterRule(limit: 16, excludePlayedWithinDays: 60)),
                HomeSectionItem(kind: .unplayedAlbums, isVisible: true, rule: HomeSectionFilterRule(limit: 16)),
                HomeSectionItem(kind: .thisTimeLastYear, isVisible: true),
                HomeSectionItem(kind: .favoriteArtists, isVisible: true),
                HomeSectionItem(kind: .loved, isVisible: true),
                HomeSectionItem(kind: .recentlyPlayed, isVisible: true)
            ])
        case .classical:
            return HomeSectionConfig(sections: [
                HomeSectionItem(kind: .continueListening, isVisible: true),
                HomeSectionItem(kind: .bookmarks, isVisible: true),
                HomeSectionItem(kind: .albums, isVisible: true, rule: HomeSectionFilterRule(limit: 24, sort: .titleAscending)),
                HomeSectionItem(kind: .hiResAudio, isVisible: true),
                HomeSectionItem(kind: .savedQueues, isVisible: true),
                HomeSectionItem(kind: .recentlyAdded, isVisible: true)
            ])
        case .powerLibrary:
            return HomeSectionConfig(sections: [
                HomeSectionItem(kind: .savedQueues, isVisible: true),
                HomeSectionItem(kind: .continueListening, isVisible: true),
                HomeSectionItem(kind: .recentlyPlayed, isVisible: true, rule: HomeSectionFilterRule(limit: 24)),
                HomeSectionItem(kind: .mostPlayed, isVisible: true, rule: HomeSectionFilterRule(limit: 24)),
                HomeSectionItem(kind: .availableOffline, isVisible: true),
                HomeSectionItem(kind: .bookmarks, isVisible: true),
                HomeSectionItem(kind: .recentlyAdded, isVisible: true)
            ])
        }
    }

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

// MARK: - Per-Route & Per-Device EQ (USB DAC, AirPods, Wired, CarPlay, AirPlay, Bluetooth, Speaker)

/// Output route categories for automatic per-route EQ switching on iOS and iPadOS.
public enum AudioOutputRouteKind: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case usbDAC
    case airPods
    case wiredHeadphones
    case carPlay
    case airPlay
    case bluetooth
    case speaker

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .usbDAC: return String(localized: "USB DAC")
        case .airPods: return String(localized: "AirPods")
        case .wiredHeadphones: return String(localized: "Wired Headphones")
        case .carPlay: return "CarPlay"
        case .airPlay: return String(localized: "AirPlay")
        case .bluetooth: return "Bluetooth"
        case .speaker: return String(localized: "Speaker")
        }
    }

    public var systemImage: String {
        switch self {
        case .usbDAC: return "cable.connector"
        case .airPods: return "airpodspro"
        case .wiredHeadphones: return "headphones"
        case .carPlay: return "car.fill"
        case .airPlay: return "airplayaudio"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .speaker: return "speaker.wave.2.fill"
        }
    }

    /// True when the transport path can carry wired/lossless headphones or external DACs
    /// where AutoEQ headphone compensation and BS2B crossfeed are meaningful.
    public var supportsHeadphoneDSP: Bool {
        switch self {
        case .usbDAC, .wiredHeadphones, .airPods, .bluetooth:
            return true
        case .speaker, .carPlay, .airPlay:
            return false
        }
    }

    /// True when the transport typically uses lossy wireless compression (Bluetooth AAC/SBC).
    /// iOS does not tell what is sent over these ways, so nothing is claimed about them.
    public var hidesTransportQuality: Bool { self == .airPlay || self == .carPlay }

    public var isLossyWirelessTransport: Bool {
        switch self {
        case .airPods, .bluetooth:
            return true
        case .usbDAC, .wiredHeadphones, .carPlay, .airPlay, .speaker:
            return false
        }
    }
}

/// Complete EQ + DSP configuration remembered independently for each output route or specific device name.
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

    public var isEffectivelyActive: Bool {
        isEnabled || headphoneProfileID != nil || crossfeedPreset != .off
    }
}

/// Maps each `AudioOutputRouteKind` — and optionally individual connected device names
/// (e.g., "Sennheiser HD 650 DAC", "AirPods Pro 2") — to its saved `EQSettings`.
public struct PerRouteEQStore: Codable, Sendable, Hashable {
    public var settingsByRoute: [AudioOutputRouteKind: EQSettings]
    public var settingsByDeviceName: [String: EQSettings]

    enum CodingKeys: String, CodingKey {
        case settingsByRoute
        case settingsByDeviceName
    }

    public init(
        settingsByRoute: [AudioOutputRouteKind: EQSettings] = [:],
        settingsByDeviceName: [String: EQSettings] = [:]
    ) {
        self.settingsByRoute = settingsByRoute
        self.settingsByDeviceName = settingsByDeviceName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.settingsByRoute = try container.decodeIfPresent([AudioOutputRouteKind: EQSettings].self, forKey: .settingsByRoute) ?? [:]
        self.settingsByDeviceName = try container.decodeIfPresent([String: EQSettings].self, forKey: .settingsByDeviceName) ?? [:]
    }

    public static func normalizedDeviceKey(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Resolves settings for a route category, preferring an explicit per-device override when present.
    public func settings(for route: AudioOutputRouteKind, deviceName: String? = nil) -> EQSettings {
        if let key = Self.normalizedDeviceKey(deviceName), let deviceSpecific = settingsByDeviceName[key] {
            return deviceSpecific
        }
        return settingsByRoute[route] ?? .flat
    }

    public func hasDeviceOverride(for deviceName: String?) -> Bool {
        guard let key = Self.normalizedDeviceKey(deviceName) else { return false }
        return settingsByDeviceName[key] != nil
    }

    public var savedDeviceProfileNames: [String] {
        settingsByDeviceName.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public mutating func setSettings(_ settings: EQSettings, for route: AudioOutputRouteKind) {
        settingsByRoute[route] = settings
    }

    public mutating func setSettings(_ settings: EQSettings, forDeviceName deviceName: String) {
        guard let key = Self.normalizedDeviceKey(deviceName) else { return }
        settingsByDeviceName[key] = settings
    }

    public mutating func removeDeviceOverride(forDeviceName deviceName: String) {
        guard let key = Self.normalizedDeviceKey(deviceName) else { return }
        settingsByDeviceName.removeValue(forKey: key)
    }

    public mutating func reset(for route: AudioOutputRouteKind) {
        settingsByRoute.removeValue(forKey: route)
    }

    public mutating func resetAll() {
        settingsByRoute.removeAll()
        settingsByDeviceName.removeAll()
    }
}

// MARK: - Flagship Now Playing Gestures, Sleep Modes & Honest Signal Path Models

/// Customizable artwork interaction actions on iPhone and iPad Now Playing (100% Free).
public enum MobileArtworkGestureAction: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case none
    case nextPreviousTrack
    case playPause
    case loveTrack
    case toggleLyrics
    case showSignalPath
    case addBookmark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return String(localized: "Off")
        case .nextPreviousTrack: return String(localized: "Previous / Next Song")
        case .playPause: return String(localized: "Play / Pause")
        case .loveTrack: return String(localized: "Love Song")
        case .toggleLyrics: return String(localized: "Show / Hide Lyrics")
        case .showSignalPath: return String(localized: "Signal Path")
        case .addBookmark: return String(localized: "Add Bookmark")
        }
    }
}

/// User-configurable gesture bindings for the Now Playing stage (100% Free).
public struct MobileGesturePreferences: Codable, Sendable, Hashable {
    public var swipeHorizontalAction: MobileArtworkGestureAction
    public var doubleTapAction: MobileArtworkGestureAction
    public var longPressAction: MobileArtworkGestureAction
    public var swipeUpForQueuePeek: Bool

    public static let `default` = MobileGesturePreferences()

    public init(
        swipeHorizontalAction: MobileArtworkGestureAction = .nextPreviousTrack,
        doubleTapAction: MobileArtworkGestureAction = .loveTrack,
        longPressAction: MobileArtworkGestureAction = .addBookmark,
        swipeUpForQueuePeek: Bool = true
    ) {
        self.swipeHorizontalAction = swipeHorizontalAction
        self.doubleTapAction = doubleTapAction
        self.longPressAction = longPressAction
        self.swipeUpForQueuePeek = swipeUpForQueuePeek
    }
}

/// Active Sleep Timer mode supporting timed countdowns as well as song, album, and queue boundaries.
public enum MobileSleepTimerMode: String, Codable, Sendable, Hashable {
    case off
    case timed
    case endOfSong
    case endOfAlbum
    case endOfQueue

    public var shortLabel: String {
        switch self {
        case .off: return String(localized: "Off")
        case .timed: return String(localized: "Timer")
        case .endOfSong: return String(localized: "End of song")
        case .endOfAlbum: return String(localized: "End of album")
        case .endOfQueue: return String(localized: "End of queue")
        }
    }
}

/// Honest audiophile verdict summarizing the live mobile audio chain.
public enum MobileSignalPathVerdict: String, Codable, Sendable, Hashable {
    case losslessDirect
    case losslessProcessed
    case dsdToPCM
    case resampled
    case lossyWireless
    case lossySource
    /// Unchanged by the app, but the rest of the way (AirPlay, CarPlay) is hidden from it.
    case unconfirmed

    public var displayName: String {
        switch self {
        case .losslessDirect: return String(localized: "Lossless")
        case .losslessProcessed: return String(localized: "Lossless + DSP")
        case .dsdToPCM: return String(localized: "DSD → PCM")
        case .resampled: return String(localized: "Resampled")
        case .lossyWireless: return String(localized: "Bluetooth Wireless")
        case .lossySource: return String(localized: "Lossy Source")
        case .unconfirmed: return String(localized: "Not confirmed")
        }
    }

    public var summaryExplanation: String {
        switch self {
        case .losslessDirect:
            return String(localized: "SonoKeep hands the music to iOS unchanged. iOS may still mix in other sounds, change the volume or adapt the sound to the speaker.")
        case .losslessProcessed:
            return String(localized: "The file is lossless, but SonoKeep changes the sound on its way. The list shows how.")
        case .dsdToPCM:
            return String(localized: "SonoKeep converts DSD to PCM on this device, so it is no longer the original 1-bit stream.")
        case .resampled:
            return String(localized: "Sample rate converted to match the active hardware output rate.")
        case .lossyWireless:
            return String(localized: "iOS compresses audio over Bluetooth (AAC/SBC) regardless of lossless source files.")
        case .lossySource:
            return String(localized: "Playing a lossy-compressed source file.")
        case .unconfirmed:
            return String(localized: "SonoKeep changes nothing, but cannot see what happens to the sound on the way over AirPlay or CarPlay.")
        }
    }
}

/// One stage in the 6-stage Signal Path breakdown sheet.
public struct MobileSignalPathStage: Identifiable, Sendable, Equatable, Hashable {
    public enum QualityTier: String, Sendable, Hashable {
        case lossless
        case enhanced
        case converted
        case lossy
        case unknown
    }

    public let id: String
    public let title: String
    public let detail: String
    public let subtitle: String?
    public let symbolName: String
    public let tier: QualityTier

    public init(
        id: String,
        title: String,
        detail: String,
        subtitle: String? = nil,
        symbolName: String,
        tier: QualityTier
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.tier = tier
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
        case .amber: return String(localized: "Amber")
        case .cobalt: return String(localized: "Cobalt")
        case .rosewood: return String(localized: "Rosewood")
        case .sage: return String(localized: "Sage")
        case .copper: return String(localized: "Copper")
        case .plum: return String(localized: "Plum")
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
        case .midnightOLED: return String(localized: "Midnight OLED")
        case .warmVinyl: return String(localized: "Warm Vinyl")
        case .nordicFrost: return String(localized: "Nordic Frost")
        case .sepiaTape: return String(localized: "Sepia Tape")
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
        case .standard: return String(localized: "Default")
        case .braunDial: return String(localized: "Studio Dial")
        case .reelToReel: return String(localized: "Reel to Reel")
        case .monochrome: return String(localized: "Monochrome")
        case .vermilionSquare: return String(localized: "Vermilion Dial")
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
        case .standard: return String(localized: "Standard")
        case .vinylDisc: return String(localized: "Turntable")
        case .technicalConsole: return String(localized: "Technical")
        case .fullBleedArtwork: return String(localized: "Full Bleed")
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

    /// Stands for the songs that "most played", "recently added", smart playlists or a space limit select right now. A
    /// song can get in because another one got out, or because time has passed. It has not changed then, so no list of
    /// changes names it. `nil` when no such choice is made.
    public func selectionMark(for trackIDs: some Sequence<UUID>, limitLeftSongsOut: Bool = false) -> String? {
        let choosesByRank = !syncEntireLibrary && (!smartPlaylistIDs.isEmpty
            || (includeMostPlayedCount ?? 0) > 0 || (includeRecentlyAddedCount ?? 0) > 0)
        guard choosesByRank || limitLeftSongsOut else { return (spaceLimitBytes ?? 0) > 0 ? "everything fits" : nil }
        // Added up, so the order of the songs does not matter.
        var count = 0, sums: (UInt64, UInt64) = (0, 0)
        for id in trackIDs {
            count += 1
            withUnsafeBytes(of: id.uuid) { bytes in
                sums.0 &+= Self.mixed(UInt64(littleEndian: bytes.loadUnaligned(as: UInt64.self)))
                sums.1 &+= Self.mixed(UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
            }
        }
        return "\(count)-\(String(sums.0, radix: 16))-\(String(sums.1, radix: 16))"
    }

    private static func mixed(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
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

// MARK: - Supported Mobile Formats (Pure-Swift DSD-to-PCM Enabled; Explicit WMA Refusal)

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
/// Supports FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, and pure-Swift DSD64/128/256-to-PCM (`.dsf`, `.dff`).
/// Explicitly refuses WMA (`.wma`) with a clear one-line reason.
public enum SupportedMobileFormats {
    public static let supportedFormats: Set<AudioFormat> = [
        .flac, .alac, .aac, .mp3, .wav, .aiff, .ogg, .opus, .wavpack, .ape, .dsf, .dff
    ]

    public static let refusedFormats: Set<AudioFormat> = [
        .wma
    ]

    public static let supportedExtensions: Set<String> = [
        "flac", "alac", "m4a", "mp4", "aac", "mp3", "wav", "wave",
        "aif", "aiff", "aifc", "ogg", "oga", "opus", "wv", "ape", "dsf", "dff"
    ]

    public static let refusedExtensions: Set<String> = [
        "wma", "m4p"
    ]

    public static let dsdRefusalReason =
        "DSD files (.dsf, .dff) are decoded to high-resolution PCM on device."

    public static let wmaRefusalReason =
        String(localized: "WMA files (.wma) are not supported on iPhone and iPad.")

    /// Old iTunes Store purchases. Their file looks like any other M4A until it is played.
    public static let protectedRefusalReason =
        String(localized: "Songs with copy protection (.m4p) can only be played in the Music app.")

    public static let unknownRefusalReason =
        String(localized: "This audio format is not supported on iPhone and iPad.")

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
        case .wma:
            return .refused(format: format, reason: wmaRefusalReason)
        default:
            return .refused(format: format, reason: unknownRefusalReason)
        }
    }

    public static func evaluate(fileExtension ext: String) -> MobileFormatSupportDecision {
        let cleaned = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        if cleaned == "m4p" { return .refused(format: .aac, reason: protectedRefusalReason) }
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

/// Per-queue shuffle, repeat, and original-order metadata persisted alongside `SavedQueue` (fixes H11).
public struct SavedQueueSessionState: Codable, Sendable, Hashable {
    public var isShuffleEnabled: Bool
    public var repeatMode: RepeatMode
    public var originalPositions: [Int]?

    public init(
        isShuffleEnabled: Bool = false,
        repeatMode: RepeatMode = .off,
        originalPositions: [Int]? = nil
    ) {
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        self.originalPositions = originalPositions
    }
}

/// Explicit insertion target for adding tracks into a manual playlist (fixes M16).
public enum PlaylistInsertPosition: Sendable, Hashable {
    case top
    case bottom
    case atIndex(Int)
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
