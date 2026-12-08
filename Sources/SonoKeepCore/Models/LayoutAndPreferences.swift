import Foundation

public enum BrowserPaneField: String, Codable, CaseIterable, Sendable, Hashable {
    case genre
    case albumArtist
    case artist
    case album
    case composer
    case work
    case conductor
    case year
    case decade
    case format
    case hiRes
    case recordLabel
    case source
}

public struct TableColumnConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var width: Double
    public var isVisible: Bool
    public var isVirtualTag: Bool

    public init(
        id: String,
        title: String,
        width: Double = 140,
        isVisible: Bool = true,
        isVirtualTag: Bool = false
    ) {
        self.id = id
        self.title = title
        self.width = width
        self.isVisible = isVisible
        self.isVirtualTag = isVirtualTag
    }

    public static let defaults: [TableColumnConfig] = [
        TableColumnConfig(id: "trackNumber", title: "#", width: 34, isVisible: true),
        TableColumnConfig(id: "title", title: "Title", width: 236, isVisible: true),
        TableColumnConfig(id: "artist", title: "Artist", width: 132, isVisible: true),
        TableColumnConfig(id: "album", title: "Album", width: 138, isVisible: true),
        TableColumnConfig(id: "albumArtist", title: "Album Artist", width: 140, isVisible: false),
        TableColumnConfig(id: "genre", title: "Genre", width: 88, isVisible: true),
        TableColumnConfig(id: "year", title: "Year", width: 48, isVisible: true),
        TableColumnConfig(id: "duration", title: "Time", width: 52, isVisible: true),
        TableColumnConfig(id: "format", title: "Format", width: 98, isVisible: true),
        TableColumnConfig(id: "integrity", title: "Integrity", width: 132, isVisible: false),
        TableColumnConfig(id: "rating", title: "Rating", width: 88, isVisible: true),
        TableColumnConfig(id: "playCount", title: "Plays", width: 50, isVisible: false),
        TableColumnConfig(id: "composer", title: "Composer", width: 140, isVisible: false),
        TableColumnConfig(id: "work", title: "Work", width: 170, isVisible: false),
        TableColumnConfig(id: "movement", title: "Movement", width: 150, isVisible: false),
        TableColumnConfig(id: "conductor", title: "Conductor", width: 130, isVisible: false),
        TableColumnConfig(id: "bitrate", title: "Bitrate", width: 74, isVisible: false),
        TableColumnConfig(id: "sampleRate", title: "Sample Rate", width: 84, isVisible: false),
        TableColumnConfig(id: "replayGain", title: "RG Gain", width: 72, isVisible: false),
        TableColumnConfig(id: "dynamicRange", title: "DR", width: 46, isVisible: false),
        TableColumnConfig(id: "dateAdded", title: "Date Added", width: 110, isVisible: false),
        TableColumnConfig(id: "virtual:decade", title: "Decade", width: 72, isVisible: false, isVirtualTag: true),
        TableColumnConfig(id: "virtual:hi_res", title: "Quality", width: 92, isVisible: false, isVirtualTag: true)
    ]
}

public struct SavedLayout: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var showColumnBrowser: Bool
    public var columnBrowserPanes: [BrowserPaneField]
    public var showInspector: Bool
    public var defaultViewMode: String // "tracks", "albums", "artists", "classical", "workbench"
    public var groupByField: String?
    public var sortColumnID: String
    public var sortAscending: Bool
    public var columns: [TableColumnConfig]
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        showColumnBrowser: Bool = true,
        columnBrowserPanes: [BrowserPaneField] = [.genre, .albumArtist, .album],
        showInspector: Bool = true,
        defaultViewMode: String = "tracks",
        groupByField: String? = nil,
        sortColumnID: String = "album",
        sortAscending: Bool = true,
        columns: [TableColumnConfig] = TableColumnConfig.defaults,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.showColumnBrowser = showColumnBrowser
        self.columnBrowserPanes = columnBrowserPanes
        self.showInspector = showInspector
        self.defaultViewMode = defaultViewMode
        self.groupByField = groupByField
        self.sortColumnID = sortColumnID
        self.sortAscending = sortAscending
        self.columns = columns
        self.isBuiltIn = isBuiltIn
    }

    public static let builtIns: [SavedLayout] = [
        SavedLayout(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000201")!,
            name: "Standard Browser",
            showColumnBrowser: true,
            columnBrowserPanes: [.genre, .albumArtist, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            isBuiltIn: true
        ),
        SavedLayout(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000202")!,
            name: "Classical Collector",
            showColumnBrowser: true,
            columnBrowserPanes: [.composer, .work, .conductor, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            groupByField: "work",
            sortColumnID: "composer",
            columns: TableColumnConfig.defaults.map { col in
                var c = col
                if ["composer", "work", "movement", "conductor"].contains(col.id) { c.isVisible = true }
                return c
            },
            isBuiltIn: true
        ),
        SavedLayout(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000203")!,
            name: "Tag Workbench",
            showColumnBrowser: false,
            columnBrowserPanes: [.format, .albumArtist, .album],
            showInspector: true,
            defaultViewMode: "workbench",
            columns: TableColumnConfig.defaults.map { col in
                var c = col
                if ["albumArtist", "bitrate", "sampleRate", "replayGain", "virtual:hi_res"].contains(col.id) { c.isVisible = true }
                return c
            },
            isBuiltIn: true
        ),
        SavedLayout(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000204")!,
            name: "Album Gallery",
            showColumnBrowser: false,
            columnBrowserPanes: [.decade, .genre, .albumArtist],
            showInspector: false,
            defaultViewMode: "albums",
            isBuiltIn: true
        )
    ]
}

public enum ScrobbleServiceKind: String, Codable, CaseIterable, Sendable, Hashable {
    case lastFM
    case listenBrainz
}

public struct ScrobbleQueueItem: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var service: ScrobbleServiceKind
    public var trackID: UUID?
    public var artist: String
    public var title: String
    public var album: String?
    public var albumArtist: String?
    public var durationSeconds: Double
    public var playedAt: Date
    public var musicBrainzRecordingID: String?
    public var retryCount: Int
    public var lastError: String?

    public init(
        id: UUID = UUID(),
        service: ScrobbleServiceKind,
        trackID: UUID? = nil,
        artist: String,
        title: String,
        album: String? = nil,
        albumArtist: String? = nil,
        durationSeconds: Double,
        playedAt: Date = Date(),
        musicBrainzRecordingID: String? = nil,
        retryCount: Int = 0,
        lastError: String? = nil
    ) {
        self.id = id
        self.service = service
        self.trackID = trackID
        self.artist = artist
        self.title = title
        self.album = album
        self.albumArtist = albumArtist
        self.durationSeconds = durationSeconds
        self.playedAt = playedAt
        self.musicBrainzRecordingID = musicBrainzRecordingID
        self.retryCount = retryCount
        self.lastError = lastError
    }
}

/// Extension point for future Android / MTP / Wireless Device Sync.
public struct PlayStatChangeEvent: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var trackID: UUID
    public var fileHash: String?
    public var rating: Int
    public var playCountDelta: Int
    public var skipCountDelta: Int
    public var lastPlayed: Date?
    public var recordedAt: Date

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        fileHash: String? = nil,
        rating: Int,
        playCountDelta: Int = 0,
        skipCountDelta: Int = 0,
        lastPlayed: Date? = nil,
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.trackID = trackID
        self.fileHash = fileHash
        self.rating = rating
        self.playCountDelta = playCountDelta
        self.skipCountDelta = skipCountDelta
        self.lastPlayed = lastPlayed
        self.recordedAt = recordedAt
    }
}

public struct DeviceSyncProfileStub: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var deviceName: String
    public var targetFormat: AudioFormat
    public var targetBitrateKbps: Int
    public var folderTemplate: String
    public var maxArtworkDimension: Int
    public var fat32SafeFilenames: Bool
    public var syncPlayStatsBack: Bool

    public init(
        id: UUID = UUID(),
        deviceName: String,
        targetFormat: AudioFormat = .opus,
        targetBitrateKbps: Int = 192,
        folderTemplate: String = "%albumartist%/%album%/%track:02d% %title%",
        maxArtworkDimension: Int = 600,
        fat32SafeFilenames: Bool = true,
        syncPlayStatsBack: Bool = true
    ) {
        self.id = id
        self.deviceName = deviceName
        self.targetFormat = targetFormat
        self.targetBitrateKbps = targetBitrateKbps
        self.folderTemplate = folderTemplate
        self.maxArtworkDimension = maxArtworkDimension
        self.fat32SafeFilenames = fat32SafeFilenames
        self.syncPlayStatsBack = syncPlayStatsBack
    }
}

public enum ID3WriteVersionPreference: String, Codable, Sendable, CaseIterable, Hashable {
    case preserveExisting
    case v23
    case v24
}

public enum SKThemePreset: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case studio
    case braunPaper
    case braunGraphite
    case studioMono

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .braunPaper: return "Paper"
        case .braunGraphite: return "Graphite"
        case .studio: return "Studio"
        case .studioMono: return "Studio Mono"
        }
    }
}

public enum SKTextSize: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case compact
    case standard
    case large
    case extraLarge

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    public var bodyFontSize: Double {
        switch self {
        case .compact: return 11
        case .standard: return 13
        case .large: return 15
        case .extraLarge: return 17
        }
    }

    public var tableRowHeight: Double {
        switch self {
        case .compact: return 20
        case .standard: return 24
        case .large: return 28
        case .extraLarge: return 34
        }
    }

    public var captionFontSize: Double {
        max(10, bodyFontSize - 2)
    }

    public var nextLarger: SKTextSize {
        switch self {
        case .compact: return .standard
        case .standard: return .large
        case .large, .extraLarge: return .extraLarge
        }
    }

    public var nextSmaller: SKTextSize {
        switch self {
        case .compact, .standard: return .compact
        case .large: return .standard
        case .extraLarge: return .large
        }
    }
}

public enum SKLayoutPreset: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case classic
    case browser
    case gallery
    case focus

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "Classic"
        case .browser: return "Browser"
        case .gallery: return "Gallery"
        case .focus: return "Focus"
        }
    }

    public var shortcutDigit: Int {
        switch self {
        case .classic: return 1
        case .browser: return 2
        case .gallery: return 3
        case .focus: return 4
        }
    }
}

public struct AppPreferences: Codable, Sendable, Hashable {
    public var hasCompletedOnboarding: Bool
    public var hasChosenStartingView: Bool
    public var hasAnsweredFirstTagEditPrompt: Bool
    public var tagWritePolicy: TagWritePolicy
    public var writeRatingsAndPlayCountsToTags: Bool
    public var crossfadeSeconds: Double
    public var pauseFadeMilliseconds: Double
    public var replayGain: ReplayGainSettings
    public var selectedEQPresetID: String
    public var eqEnabled: Bool
    public var activeHeadphoneProfileID: String?
    public var crossfeedPreset: CrossfeedPreset
    public var perDeviceAudioSettings: [String: PerDeviceAudioSettings]
    public var spotlightIndexingEnabled: Bool
    public var menuBarMiniPlayerEnabled: Bool
    public var globalHotkeysEnabled: Bool
    public var lastFMEnabled: Bool
    public var lastFMUsername: String
    public var lastFMSessionKey: String
    public var lastFMAPIKey: String
    public var lastFMAPISecret: String
    public var listenBrainzEnabled: Bool
    public var listenBrainzToken: String
    public var discordPresenceEnabled: Bool
    public var discordApplicationID: String
    public var discogsPersonalToken: String
    public var autoBackupIntervalHours: Int
    public var lowResArtworkThresholdPx: Int
    public var activeLayoutID: UUID
    public var hasMigratedBuiltInInspectorDefaults: Bool
    public var id3WriteVersion: ID3WriteVersionPreference
    public var allowExternalURLMutations: Bool
    public var themePreset: SKThemePreset
    public var textSize: SKTextSize
    public var activeLayoutPreset: SKLayoutPreset
    public var resumeThresholdMinutes: Int
    public var ripVerificationEnabled: Bool
    public var inboxWatchFolders: [String]
    public var organizationRuleTemplate: String
    public var dismissedOnThisDayDateKey: String?
    public var lastDestinationKey: String?
    public var lastShowColumnBrowser: Bool?
    public var lastShowInspector: Bool?
    public var lastSortSpec: TrackSortSpec?

    public init(
        hasCompletedOnboarding: Bool = false,
        hasChosenStartingView: Bool = false,
        hasAnsweredFirstTagEditPrompt: Bool = false,
        tagWritePolicy: TagWritePolicy = .neverModifyFiles,
        writeRatingsAndPlayCountsToTags: Bool = false,
        crossfadeSeconds: Double = 0.0,
        pauseFadeMilliseconds: Double = 35.0,
        replayGain: ReplayGainSettings = ReplayGainSettings(),
        selectedEQPresetID: String = "flat",
        eqEnabled: Bool = false,
        activeHeadphoneProfileID: String? = nil,
        crossfeedPreset: CrossfeedPreset = .off,
        perDeviceAudioSettings: [String: PerDeviceAudioSettings] = [:],
        spotlightIndexingEnabled: Bool = true,
        menuBarMiniPlayerEnabled: Bool = true,
        globalHotkeysEnabled: Bool = true,
        lastFMEnabled: Bool = false,
        lastFMUsername: String = "",
        lastFMSessionKey: String = "",
        lastFMAPIKey: String = "",
        lastFMAPISecret: String = "",
        listenBrainzEnabled: Bool = false,
        listenBrainzToken: String = "",
        discordPresenceEnabled: Bool = false,
        discordApplicationID: String = "",
        discogsPersonalToken: String = "",
        autoBackupIntervalHours: Int = 24,
        lowResArtworkThresholdPx: Int = 500,
        activeLayoutID: UUID = SavedLayout.builtIns[0].id,
        hasMigratedBuiltInInspectorDefaults: Bool = false,
        id3WriteVersion: ID3WriteVersionPreference = .preserveExisting,
        allowExternalURLMutations: Bool = false,
        themePreset: SKThemePreset = .studio,
        textSize: SKTextSize = .standard,
        activeLayoutPreset: SKLayoutPreset = .browser,
        resumeThresholdMinutes: Int = 15,
        ripVerificationEnabled: Bool = false,
        inboxWatchFolders: [String] = [],
        organizationRuleTemplate: String = "{albumartist}/{year} - {album}/{disc}{track:02} {title}",
        dismissedOnThisDayDateKey: String? = nil,
        lastDestinationKey: String? = nil,
        lastShowColumnBrowser: Bool? = nil,
        lastShowInspector: Bool? = nil,
        lastSortSpec: TrackSortSpec? = nil
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.hasChosenStartingView = hasChosenStartingView
        self.hasAnsweredFirstTagEditPrompt = hasAnsweredFirstTagEditPrompt
        self.tagWritePolicy = tagWritePolicy
        self.writeRatingsAndPlayCountsToTags = writeRatingsAndPlayCountsToTags
        self.crossfadeSeconds = crossfadeSeconds
        self.pauseFadeMilliseconds = pauseFadeMilliseconds
        self.replayGain = replayGain
        self.selectedEQPresetID = selectedEQPresetID
        self.eqEnabled = eqEnabled
        self.activeHeadphoneProfileID = activeHeadphoneProfileID
        self.crossfeedPreset = crossfeedPreset
        self.perDeviceAudioSettings = perDeviceAudioSettings
        self.spotlightIndexingEnabled = spotlightIndexingEnabled
        self.menuBarMiniPlayerEnabled = menuBarMiniPlayerEnabled
        self.globalHotkeysEnabled = globalHotkeysEnabled
        self.lastFMEnabled = lastFMEnabled
        self.lastFMUsername = lastFMUsername
        self.lastFMSessionKey = lastFMSessionKey
        self.lastFMAPIKey = lastFMAPIKey
        self.lastFMAPISecret = lastFMAPISecret
        self.listenBrainzEnabled = listenBrainzEnabled
        self.listenBrainzToken = listenBrainzToken
        self.discordPresenceEnabled = discordPresenceEnabled
        self.discordApplicationID = discordApplicationID
        self.discogsPersonalToken = discogsPersonalToken
        self.autoBackupIntervalHours = autoBackupIntervalHours
        self.lowResArtworkThresholdPx = lowResArtworkThresholdPx
        self.activeLayoutID = activeLayoutID
        self.hasMigratedBuiltInInspectorDefaults = hasMigratedBuiltInInspectorDefaults
        self.id3WriteVersion = id3WriteVersion
        self.allowExternalURLMutations = allowExternalURLMutations
        self.themePreset = themePreset
        self.textSize = textSize
        self.activeLayoutPreset = activeLayoutPreset
        self.resumeThresholdMinutes = resumeThresholdMinutes
        self.ripVerificationEnabled = ripVerificationEnabled
        self.inboxWatchFolders = inboxWatchFolders
        self.organizationRuleTemplate = organizationRuleTemplate
        self.dismissedOnThisDayDateKey = dismissedOnThisDayDateKey
        self.lastDestinationKey = lastDestinationKey
        self.lastShowColumnBrowser = lastShowColumnBrowser
        self.lastShowInspector = lastShowInspector
        self.lastSortSpec = lastSortSpec
    }

    private enum CodingKeys: String, CodingKey {
        case hasCompletedOnboarding
        case hasChosenStartingView
        case hasAnsweredFirstTagEditPrompt
        case tagWritePolicy
        case writeRatingsAndPlayCountsToTags
        case crossfadeSeconds
        case pauseFadeMilliseconds
        case replayGain
        case selectedEQPresetID
        case eqEnabled
        case activeHeadphoneProfileID
        case crossfeedPreset
        case perDeviceAudioSettings
        case spotlightIndexingEnabled
        case menuBarMiniPlayerEnabled
        case globalHotkeysEnabled
        case lastFMEnabled
        case lastFMUsername
        case lastFMSessionKey
        case lastFMAPIKey
        case lastFMAPISecret
        case listenBrainzEnabled
        case listenBrainzToken
        case discordPresenceEnabled
        case discordApplicationID
        case discogsPersonalToken
        case autoBackupIntervalHours
        case lowResArtworkThresholdPx
        case activeLayoutID
        case hasMigratedBuiltInInspectorDefaults
        case id3WriteVersion
        case allowExternalURLMutations
        case themePreset
        case textSize
        case activeLayoutPreset
        case resumeThresholdMinutes
        case ripVerificationEnabled
        case inboxWatchFolders
        case organizationRuleTemplate
        case dismissedOnThisDayDateKey
        case lastDestinationKey
        case lastShowColumnBrowser
        case lastShowInspector
        case lastSortSpec
    }

    public init(from decoder: Decoder) throws {
        let defaults = AppPreferences()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? defaults.hasCompletedOnboarding
        if let explicitStartingViewChoice = try c.decodeIfPresent(Bool.self, forKey: .hasChosenStartingView) {
            self.hasChosenStartingView = explicitStartingViewChoice
        } else {
            // Migrate existing 1.0 users who already completed onboarding so they are not re-prompted.
            self.hasChosenStartingView = self.hasCompletedOnboarding
        }
        self.tagWritePolicy = try c.decodeIfPresent(TagWritePolicy.self, forKey: .tagWritePolicy) ?? defaults.tagWritePolicy
        if let explicitFirstEditChoice = try c.decodeIfPresent(Bool.self, forKey: .hasAnsweredFirstTagEditPrompt) {
            self.hasAnsweredFirstTagEditPrompt = explicitFirstEditChoice
        } else {
            // Migrate existing 1.0 upgraders (who already completed onboarding or enabled tag writing)
            // so they are not surprised by the new first-edit prompt.
            self.hasAnsweredFirstTagEditPrompt = self.hasCompletedOnboarding || (self.tagWritePolicy != .neverModifyFiles)
        }
        self.writeRatingsAndPlayCountsToTags = try c.decodeIfPresent(Bool.self, forKey: .writeRatingsAndPlayCountsToTags) ?? defaults.writeRatingsAndPlayCountsToTags
        self.crossfadeSeconds = try c.decodeIfPresent(Double.self, forKey: .crossfadeSeconds) ?? defaults.crossfadeSeconds
        self.pauseFadeMilliseconds = try c.decodeIfPresent(Double.self, forKey: .pauseFadeMilliseconds) ?? defaults.pauseFadeMilliseconds
        self.replayGain = try c.decodeIfPresent(ReplayGainSettings.self, forKey: .replayGain) ?? defaults.replayGain
        self.selectedEQPresetID = try c.decodeIfPresent(String.self, forKey: .selectedEQPresetID) ?? defaults.selectedEQPresetID
        self.eqEnabled = try c.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? defaults.eqEnabled
        self.activeHeadphoneProfileID = try c.decodeIfPresent(String.self, forKey: .activeHeadphoneProfileID)
        self.crossfeedPreset = try c.decodeIfPresent(CrossfeedPreset.self, forKey: .crossfeedPreset) ?? defaults.crossfeedPreset
        self.perDeviceAudioSettings = try c.decodeIfPresent([String: PerDeviceAudioSettings].self, forKey: .perDeviceAudioSettings) ?? defaults.perDeviceAudioSettings
        self.spotlightIndexingEnabled = try c.decodeIfPresent(Bool.self, forKey: .spotlightIndexingEnabled) ?? defaults.spotlightIndexingEnabled
        self.menuBarMiniPlayerEnabled = try c.decodeIfPresent(Bool.self, forKey: .menuBarMiniPlayerEnabled) ?? defaults.menuBarMiniPlayerEnabled
        self.globalHotkeysEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotkeysEnabled) ?? defaults.globalHotkeysEnabled
        self.lastFMEnabled = try c.decodeIfPresent(Bool.self, forKey: .lastFMEnabled) ?? defaults.lastFMEnabled
        self.lastFMUsername = try c.decodeIfPresent(String.self, forKey: .lastFMUsername) ?? defaults.lastFMUsername
        self.lastFMSessionKey = try c.decodeIfPresent(String.self, forKey: .lastFMSessionKey) ?? defaults.lastFMSessionKey
        self.lastFMAPIKey = try c.decodeIfPresent(String.self, forKey: .lastFMAPIKey) ?? defaults.lastFMAPIKey
        self.lastFMAPISecret = try c.decodeIfPresent(String.self, forKey: .lastFMAPISecret) ?? defaults.lastFMAPISecret
        self.listenBrainzEnabled = try c.decodeIfPresent(Bool.self, forKey: .listenBrainzEnabled) ?? defaults.listenBrainzEnabled
        self.listenBrainzToken = try c.decodeIfPresent(String.self, forKey: .listenBrainzToken) ?? defaults.listenBrainzToken
        self.discordPresenceEnabled = try c.decodeIfPresent(Bool.self, forKey: .discordPresenceEnabled) ?? defaults.discordPresenceEnabled
        self.discordApplicationID = try c.decodeIfPresent(String.self, forKey: .discordApplicationID) ?? defaults.discordApplicationID
        self.discogsPersonalToken = try c.decodeIfPresent(String.self, forKey: .discogsPersonalToken) ?? defaults.discogsPersonalToken
        self.autoBackupIntervalHours = try c.decodeIfPresent(Int.self, forKey: .autoBackupIntervalHours) ?? defaults.autoBackupIntervalHours
        self.lowResArtworkThresholdPx = try c.decodeIfPresent(Int.self, forKey: .lowResArtworkThresholdPx) ?? defaults.lowResArtworkThresholdPx
        self.activeLayoutID = try c.decodeIfPresent(UUID.self, forKey: .activeLayoutID) ?? defaults.activeLayoutID
        self.hasMigratedBuiltInInspectorDefaults = try c.decodeIfPresent(Bool.self, forKey: .hasMigratedBuiltInInspectorDefaults) ?? defaults.hasMigratedBuiltInInspectorDefaults
        self.id3WriteVersion = try c.decodeIfPresent(ID3WriteVersionPreference.self, forKey: .id3WriteVersion) ?? defaults.id3WriteVersion
        self.allowExternalURLMutations = try c.decodeIfPresent(Bool.self, forKey: .allowExternalURLMutations) ?? defaults.allowExternalURLMutations
        self.themePreset = try c.decodeIfPresent(SKThemePreset.self, forKey: .themePreset) ?? defaults.themePreset
        self.textSize = try c.decodeIfPresent(SKTextSize.self, forKey: .textSize) ?? defaults.textSize
        self.activeLayoutPreset = try c.decodeIfPresent(SKLayoutPreset.self, forKey: .activeLayoutPreset) ?? defaults.activeLayoutPreset
        self.resumeThresholdMinutes = try c.decodeIfPresent(Int.self, forKey: .resumeThresholdMinutes) ?? defaults.resumeThresholdMinutes
        self.ripVerificationEnabled = try c.decodeIfPresent(Bool.self, forKey: .ripVerificationEnabled) ?? defaults.ripVerificationEnabled
        self.inboxWatchFolders = try c.decodeIfPresent([String].self, forKey: .inboxWatchFolders) ?? defaults.inboxWatchFolders
        self.organizationRuleTemplate = try c.decodeIfPresent(String.self, forKey: .organizationRuleTemplate) ?? defaults.organizationRuleTemplate
        self.dismissedOnThisDayDateKey = try c.decodeIfPresent(String.self, forKey: .dismissedOnThisDayDateKey)
        self.lastDestinationKey = try c.decodeIfPresent(String.self, forKey: .lastDestinationKey)
        self.lastShowColumnBrowser = try c.decodeIfPresent(Bool.self, forKey: .lastShowColumnBrowser)
        self.lastShowInspector = try c.decodeIfPresent(Bool.self, forKey: .lastShowInspector)
        self.lastSortSpec = try c.decodeIfPresent(TrackSortSpec.self, forKey: .lastSortSpec)
    }
}
