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

    /// The heading in the app's language. A name the user gave a column stays as written.
    public var displayTitle: String {
        Self.defaults.contains { $0.id == id && $0.title == title } ? NSLocalizedString(title, comment: "") : title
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

public enum BuiltInLayoutKind: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case classic     // "Classic"             ^⌘1
    case songs       // "Songs" (Browser)     ^⌘2
    case albums      // "Albums" (Gallery)    ^⌘3
    case nowPlaying  // "Now Playing" (Focus) ^⌘4

    public var id: String { rawValue }

    public var shortcutDigit: Int {
        switch self {
        case .classic: return 1
        case .songs: return 2
        case .albums: return 3
        case .nowPlaying: return 4
        }
    }

    public var defaultSortOrder: Int {
        shortcutDigit
    }

    public var displayName: String {
        switch self {
        case .classic: return String(localized: "Classic")
        case .songs: return String(localized: "Songs")
        case .albums: return String(localized: "Albums")
        case .nowPlaying: return String(localized: "Now Playing")
        }
    }

    public var roleSubtitle: String {
        switch self {
        case .classic: return String(localized: "Collector")
        case .songs: return String(localized: "Browser")
        case .albums: return String(localized: "Gallery")
        case .nowPlaying: return String(localized: "Focus")
        }
    }

    public var canonicalID: UUID {
        switch self {
        case .classic: return WorkspaceLayout.classicID
        case .songs: return WorkspaceLayout.songsID
        case .albums: return WorkspaceLayout.albumsID
        case .nowPlaying: return WorkspaceLayout.nowPlayingID
        }
    }

    public var legacyPreset: SKLayoutPreset {
        switch self {
        case .classic: return .classic
        case .songs: return .browser
        case .albums: return .gallery
        case .nowPlaying: return .focus
        }
    }

    public init(legacyPreset: SKLayoutPreset) {
        switch legacyPreset {
        case .classic: self = .classic
        case .browser: self = .songs
        case .gallery: self = .albums
        case .focus: self = .nowPlaying
        }
    }
}

public enum WorkspaceDestinationKind: String, Codable, Sendable, Hashable {
    case albums
    case allTracks
    case artists
    case classical
    case tagWorkbench
    case preserveCurrent

    public var legacyDefaultViewMode: String {
        switch self {
        case .albums: return "albums"
        case .artists: return "artists"
        case .classical: return "classical"
        case .tagWorkbench: return "workbench"
        case .allTracks, .preserveCurrent: return "tracks"
        }
    }

    public init(legacyDefaultViewMode: String) {
        switch legacyDefaultViewMode {
        case "albums": self = .albums
        case "artists": self = .artists
        case "classical": self = .classical
        case "workbench": self = .tagWorkbench
        default: self = .allTracks
        }
    }
}

public enum WorkspacePresentationMode: String, Codable, Sendable, Hashable {
    case standard
    case gallery
    case nowPlaying
}

/// Top-level workspace density preset letting newcomers start in a calm, Swinsian/Doppler-simple view
/// while keeping full MusicBee/archivist Workbench & Studio power one click away.
public enum WorkspaceComplexityPreset: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case standard
    case studio

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Calm (Standard)")
        case .studio: return String(localized: "Studio & Power")
        }
    }

    public var subtitle: String {
        switch self {
        case .standard:
            return String(localized: "Focused library, playlists, and listening without workbench clutter. All tools stay in Command Palette (⌘K).")
        case .studio:
            return String(localized: "Full sidebar with Workbench, Smart Playlists, Browse facets, and Studio layout controls.")
        }
    }
}

public enum RightPanelMode: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case none
    case queue
    case lyrics
    case artworkInspector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return String(localized: "None")
        case .queue: return String(localized: "Queue")
        case .lyrics: return String(localized: "Lyrics")
        case .artworkInspector: return String(localized: "Artwork & Inspector")
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .none: return String(localized: "None")
        case .queue: return String(localized: "Queue")
        case .lyrics: return String(localized: "Lyrics")
        case .artworkInspector: return String(localized: "Inspector")
        }
    }

    public var systemImage: String {
        switch self {
        case .none: return "sidebar.trailing"
        case .queue: return "list.bullet"
        case .lyrics: return "quote.bubble"
        case .artworkInspector: return "info.circle"
        }
    }
}

public typealias SavedLayout = WorkspaceLayout

public struct WorkspaceLayout: Codable, Sendable, Hashable, Identifiable {
    public static let songsID = UUID(uuidString: "00000000-0000-0000-0000-000000000201")!
    public static let legacyClassicalCollectorID = UUID(uuidString: "00000000-0000-0000-0000-000000000202")!
    public static let legacyTagWorkbenchID = UUID(uuidString: "00000000-0000-0000-0000-000000000203")!
    public static let albumsID = UUID(uuidString: "00000000-0000-0000-0000-000000000204")!
    public static let classicID = UUID(uuidString: "00000000-0000-0000-0000-000000000205")!
    public static let nowPlayingID = UUID(uuidString: "00000000-0000-0000-0000-000000000206")!

    public var id: UUID
    public var name: String
    public var builtInKind: BuiltInLayoutKind?
    public var sortOrder: Int
    public var primaryDestination: WorkspaceDestinationKind
    public var presentationMode: WorkspacePresentationMode
    public var showSidebar: Bool
    public var showColumnBrowser: Bool
    public var columnBrowserPanes: [BrowserPaneField]
    public var rightPanel: RightPanelMode
    public var inspectorTabRawValue: String
    public var groupByField: String?
    public var sortColumnID: String
    public var sortAscending: Bool
    public var columns: [TableColumnConfig]
    public var studioExtensions: StudioWorkspaceExtensions?

    /// Returns explicit Studio layout extensions or a clean derived default from legacy layout properties.
    public var effectiveStudioExtensions: StudioWorkspaceExtensions {
        if let studioExtensions {
            return studioExtensions
        }
        let viewMode: StudioLibraryViewMode = {
            if presentationMode == .gallery || primaryDestination == .albums {
                return .albums
            }
            return .tracks
        }()
        let slots: [StudioRightPanelSlot] = {
            switch rightPanel {
            case .none: return []
            case .queue: return [StudioRightPanelSlot(content: .upNext, source: .playing)]
            case .lyrics: return [StudioRightPanelSlot(content: .liveLyrics, source: .playing)]
            case .artworkInspector: return [StudioRightPanelSlot(content: .inspector, source: .selection)]
            }
        }()
        return StudioWorkspaceExtensions(
            viewMode: viewMode,
            sidebarArtworkMode: .off,
            browserPlacement: .top,
            browserFacetKeys: columnBrowserPanes.map(\.rawValue),
            rightPanelSlots: slots
        )
    }

    public var isBuiltIn: Bool {
        builtInKind != nil
    }

    /// The name in the app's language. A name the user gave stays as written.
    public var displayName: String {
        builtInKind?.displayName ?? name
    }

    /// Hidden columns for the user's own tags are only offered in the list, they change nothing.
    public var hasDefaultColumns: Bool {
        let defaults = TableColumnConfig.defaults
        let known = Set(defaults.map(\.id))
        return columns.filter { $0.isVisible || known.contains($0.id) } == defaults
    }

    /// This layout with the columns, the player, the status bar and the other options of another version of it.
    /// The page, the side panels and their sizes stay.
    public func takingOptions(from other: WorkspaceLayout) -> WorkspaceLayout {
        var next = self
        next.columns = other.columns
        next.columnBrowserPanes = other.columnBrowserPanes
        guard studioExtensions != nil || other.studioExtensions != nil else { return next }
        let own = effectiveStudioExtensions
        var options = other.effectiveStudioExtensions
        options.viewMode = own.viewMode
        options.rightPanelSlots = own.rightPanelSlots
        options.rightPanelSplitFraction = own.rightPanelSplitFraction
        next.studioExtensions = options
        return next
    }

    /// Version 1.0 had one size of the album covers for the whole app, now each layout has its own. Takes that size over,
    /// unless this layout has options of its own.
    public func takingAlbumCoverSize(_ points: Double) -> WorkspaceLayout {
        guard studioExtensions == nil, presentationMode != .nowPlaying else { return self }
        var options = effectiveStudioExtensions
        let size = min(max(points, 96), 320)
        guard size != options.albumCoverZoomPoints else { return self }
        options.albumCoverZoomPoints = size
        var next = self
        next.studioExtensions = options
        return next
    }

    /// Version 1.0 had one list of songs for Classic, Browser, Gallery and Focus, now each layout has its own. Takes over the
    /// columns, their order, groups and sorting from the layout that had them, unless this layout has any of its own.
    func takingSongList(of other: WorkspaceLayout) -> WorkspaceLayout {
        let canonical = Self.canonicalBuiltIn(for: builtInKind ?? .songs)
        guard columns == TableColumnConfig.defaults, !other.columns.isEmpty, groupByField == canonical.groupByField,
              sortColumnID == canonical.sortColumnID, sortAscending == canonical.sortAscending else { return self }
        var next = self
        next.columns = other.columns
        next.groupByField = other.groupByField
        next.sortColumnID = other.sortColumnID
        next.sortAscending = other.sortAscending
        if columnBrowserPanes == canonical.columnBrowserPanes,
           other.columnBrowserPanes != Self.canonicalBuiltIn(for: .songs).columnBrowserPanes {
            next.columnBrowserPanes = other.columnBrowserPanes
        }
        return next
    }

    public var showInspector: Bool {
        get { rightPanel == .artworkInspector }
        set {
            if newValue {
                rightPanel = .artworkInspector
            } else if rightPanel == .artworkInspector {
                rightPanel = .none
            }
        }
    }

    public var defaultViewMode: String {
        get { primaryDestination.legacyDefaultViewMode }
        set { primaryDestination = WorkspaceDestinationKind(legacyDefaultViewMode: newValue) }
    }

    public var isModifiedFromDefault: Bool {
        guard let kind = builtInKind else { return false }
        let canonical = WorkspaceLayout.canonicalBuiltIn(for: kind)
        return primaryDestination != canonical.primaryDestination
            || presentationMode != canonical.presentationMode
            || showSidebar != canonical.showSidebar
            || showColumnBrowser != canonical.showColumnBrowser
            || columnBrowserPanes != canonical.columnBrowserPanes
            || rightPanel != canonical.rightPanel
            || inspectorTabRawValue != canonical.inspectorTabRawValue
            || groupByField != canonical.groupByField
            || sortColumnID != canonical.sortColumnID
            || sortAscending != canonical.sortAscending
            || !hasDefaultColumns
            || (studioExtensions != nil && studioExtensions != canonical.effectiveStudioExtensions)
    }

    public var summaryDescription: String {
        var parts: [String] = []
        switch presentationMode {
        case .nowPlaying:
            parts.append(String(localized: "Full canvas"))
        case .gallery:
            parts.append(String(localized: "Album grid"))
        case .standard:
            if showColumnBrowser {
                parts.append(String(localized: "Columns · Table"))
            } else {
                parts.append(String(localized: "Table"))
            }
        }
        if rightPanel != .none {
            parts.append(rightPanel.shortDisplayName)
        }
        return parts.joined(separator: " · ")
    }

    public init(
        id: UUID = UUID(),
        name: String,
        builtInKind: BuiltInLayoutKind? = nil,
        sortOrder: Int = 100,
        primaryDestination: WorkspaceDestinationKind = .allTracks,
        presentationMode: WorkspacePresentationMode = .standard,
        showSidebar: Bool = true,
        showColumnBrowser: Bool = true,
        columnBrowserPanes: [BrowserPaneField] = [.genre, .albumArtist, .album],
        rightPanel: RightPanelMode = .none,
        inspectorTabRawValue: String = "Tags",
        groupByField: String? = nil,
        sortColumnID: String = "album",
        sortAscending: Bool = true,
        columns: [TableColumnConfig] = TableColumnConfig.defaults,
        studioExtensions: StudioWorkspaceExtensions? = nil
    ) {
        self.id = id
        self.name = name
        self.builtInKind = builtInKind
        self.sortOrder = sortOrder
        self.primaryDestination = primaryDestination
        self.presentationMode = presentationMode
        self.showSidebar = showSidebar
        self.showColumnBrowser = showColumnBrowser
        self.columnBrowserPanes = columnBrowserPanes
        self.rightPanel = rightPanel
        self.inspectorTabRawValue = inspectorTabRawValue
        self.groupByField = groupByField
        self.sortColumnID = sortColumnID
        self.sortAscending = sortAscending
        self.columns = columns
        self.studioExtensions = studioExtensions
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case builtInKind
        case sortOrder
        case primaryDestination
        case presentationMode
        case showSidebar
        case showColumnBrowser
        case columnBrowserPanes
        case rightPanel
        case inspectorTabRawValue
        case groupByField
        case sortColumnID
        case sortAscending
        case columns
        case studioExtensions
        // Legacy v1-v4 keys decoded for zero-loss migration
        case showInspector
        case defaultViewMode
        case isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        let legacyIsBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false

        let decodedKind: BuiltInLayoutKind?
        if let explicitKind = try c.decodeIfPresent(BuiltInLayoutKind.self, forKey: .builtInKind) {
            decodedKind = explicitKind
        } else if legacyIsBuiltIn {
            switch id {
            case Self.classicID: decodedKind = .classic
            case Self.songsID: decodedKind = .songs
            case Self.albumsID: decodedKind = .albums
            case Self.nowPlayingID: decodedKind = .nowPlaying
            default: decodedKind = nil
            }
        } else {
            decodedKind = nil
        }

        let sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
            ?? decodedKind?.defaultSortOrder
            ?? 100

        let primaryDestination: WorkspaceDestinationKind
        if let explicitDest = try c.decodeIfPresent(WorkspaceDestinationKind.self, forKey: .primaryDestination) {
            primaryDestination = explicitDest
        } else if let legacyViewMode = try c.decodeIfPresent(String.self, forKey: .defaultViewMode) {
            primaryDestination = WorkspaceDestinationKind(legacyDefaultViewMode: legacyViewMode)
        } else if let decodedKind {
            primaryDestination = Self.canonicalBuiltIn(for: decodedKind).primaryDestination
        } else {
            primaryDestination = .allTracks
        }

        let presentationMode: WorkspacePresentationMode
        if let explicitMode = try c.decodeIfPresent(WorkspacePresentationMode.self, forKey: .presentationMode) {
            presentationMode = explicitMode
        } else if decodedKind == .nowPlaying {
            presentationMode = .nowPlaying
        } else if decodedKind == .albums || primaryDestination == .albums {
            presentationMode = .gallery
        } else {
            presentationMode = .standard
        }

        let showSidebar = try c.decodeIfPresent(Bool.self, forKey: .showSidebar) ?? (presentationMode != .nowPlaying)
        let showColumnBrowser = try c.decodeIfPresent(Bool.self, forKey: .showColumnBrowser) ?? true
        let columnBrowserPanes = try c.decodeIfPresent([BrowserPaneField].self, forKey: .columnBrowserPanes)
            ?? [.genre, .albumArtist, .album]

        let rightPanel: RightPanelMode
        if let explicitPanel = try c.decodeIfPresent(RightPanelMode.self, forKey: .rightPanel) {
            rightPanel = explicitPanel
        } else if let legacyShowInspector = try c.decodeIfPresent(Bool.self, forKey: .showInspector) {
            rightPanel = legacyShowInspector ? .artworkInspector : .none
        } else if let decodedKind {
            rightPanel = Self.canonicalBuiltIn(for: decodedKind).rightPanel
        } else {
            rightPanel = .none
        }

        let inspectorTabRawValue = try c.decodeIfPresent(String.self, forKey: .inspectorTabRawValue) ?? "Tags"
        let groupByField = try c.decodeIfPresent(String.self, forKey: .groupByField)
        let sortColumnID = try c.decodeIfPresent(String.self, forKey: .sortColumnID) ?? "album"
        let sortAscending = try c.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? true
        let columns = try c.decodeIfPresent([TableColumnConfig].self, forKey: .columns) ?? TableColumnConfig.defaults
        let studioExtensions = try c.decodeIfPresent(StudioWorkspaceExtensions.self, forKey: .studioExtensions)

        self.id = id
        self.name = name
        self.builtInKind = decodedKind
        self.sortOrder = sortOrder
        self.primaryDestination = primaryDestination
        self.presentationMode = presentationMode
        self.showSidebar = showSidebar
        self.showColumnBrowser = showColumnBrowser
        self.columnBrowserPanes = columnBrowserPanes
        self.rightPanel = rightPanel
        self.inspectorTabRawValue = inspectorTabRawValue
        self.groupByField = groupByField
        self.sortColumnID = sortColumnID
        self.sortAscending = sortAscending
        self.columns = columns
        self.studioExtensions = studioExtensions
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(builtInKind, forKey: .builtInKind)
        try c.encode(sortOrder, forKey: .sortOrder)
        try c.encode(primaryDestination, forKey: .primaryDestination)
        try c.encode(presentationMode, forKey: .presentationMode)
        try c.encode(showSidebar, forKey: .showSidebar)
        try c.encode(showColumnBrowser, forKey: .showColumnBrowser)
        try c.encode(columnBrowserPanes, forKey: .columnBrowserPanes)
        try c.encode(rightPanel, forKey: .rightPanel)
        try c.encode(inspectorTabRawValue, forKey: .inspectorTabRawValue)
        try c.encodeIfPresent(groupByField, forKey: .groupByField)
        try c.encode(sortColumnID, forKey: .sortColumnID)
        try c.encode(sortAscending, forKey: .sortAscending)
        try c.encode(columns, forKey: .columns)
        try c.encodeIfPresent(studioExtensions, forKey: .studioExtensions)
        // Also emit compatibility fields for resilient downgrade/inspection
        try c.encode(showInspector, forKey: .showInspector)
        try c.encode(defaultViewMode, forKey: .defaultViewMode)
        try c.encode(isBuiltIn, forKey: .isBuiltIn)
    }

    public static func canonicalBuiltIn(for kind: BuiltInLayoutKind) -> WorkspaceLayout {
        switch kind {
        case .classic:
            return WorkspaceLayout(
                id: classicID,
                name: "Classic",
                builtInKind: .classic,
                sortOrder: 1,
                primaryDestination: .allTracks,
                presentationMode: .standard,
                showSidebar: true,
                showColumnBrowser: false,
                columnBrowserPanes: [.genre, .albumArtist, .album],
                rightPanel: .artworkInspector,
                inspectorTabRawValue: "Tags",
                groupByField: nil,
                sortColumnID: "album",
                sortAscending: true,
                columns: TableColumnConfig.defaults
            )
        case .songs:
            return WorkspaceLayout(
                id: songsID,
                name: "Songs",
                builtInKind: .songs,
                sortOrder: 2,
                primaryDestination: .allTracks,
                presentationMode: .standard,
                showSidebar: true,
                showColumnBrowser: true,
                columnBrowserPanes: [.genre, .albumArtist, .album],
                rightPanel: .none,
                inspectorTabRawValue: "Tags",
                groupByField: nil,
                sortColumnID: "album",
                sortAscending: true,
                columns: TableColumnConfig.defaults
            )
        case .albums:
            return WorkspaceLayout(
                id: albumsID,
                name: "Albums",
                builtInKind: .albums,
                sortOrder: 3,
                primaryDestination: .albums,
                presentationMode: .gallery,
                showSidebar: true,
                showColumnBrowser: false,
                columnBrowserPanes: [.decade, .genre, .albumArtist],
                rightPanel: .queue,
                inspectorTabRawValue: "Tags",
                groupByField: nil,
                sortColumnID: "album",
                sortAscending: true,
                columns: TableColumnConfig.defaults
            )
        case .nowPlaying:
            return WorkspaceLayout(
                id: nowPlayingID,
                name: "Now Playing",
                builtInKind: .nowPlaying,
                sortOrder: 4,
                primaryDestination: .preserveCurrent,
                presentationMode: .nowPlaying,
                showSidebar: false,
                showColumnBrowser: false,
                columnBrowserPanes: [.genre, .albumArtist, .album],
                rightPanel: .queue,
                inspectorTabRawValue: "Lyrics",
                groupByField: nil,
                sortColumnID: "album",
                sortAscending: true,
                columns: TableColumnConfig.defaults
            )
        }
    }

    public static let builtIns: [WorkspaceLayout] = BuiltInLayoutKind.allCases.map { canonicalBuiltIn(for: $0) }

    /// Legacy 1.0.x canonical definitions used during v4 -> v5 migration to detect user customizations.
    public static let legacyClassicalCollectorDefault = WorkspaceLayout(
        id: legacyClassicalCollectorID,
        name: "Classical Collector",
        builtInKind: nil,
        sortOrder: 100,
        primaryDestination: .allTracks,
        presentationMode: .standard,
        showSidebar: true,
        showColumnBrowser: true,
        columnBrowserPanes: [.composer, .work, .conductor, .album],
        rightPanel: .none,
        groupByField: "work",
        sortColumnID: "composer",
        sortAscending: true,
        columns: TableColumnConfig.defaults.map { col in
            var c = col
            if ["composer", "work", "movement", "conductor"].contains(col.id) { c.isVisible = true }
            return c
        }
    )

    public static let legacyTagWorkbenchDefault = WorkspaceLayout(
        id: legacyTagWorkbenchID,
        name: "Tag Workbench",
        builtInKind: nil,
        sortOrder: 100,
        primaryDestination: .tagWorkbench,
        presentationMode: .standard,
        showSidebar: true,
        showColumnBrowser: false,
        columnBrowserPanes: [.format, .albumArtist, .album],
        rightPanel: .artworkInspector,
        groupByField: nil,
        sortColumnID: "album",
        sortAscending: true,
        columns: TableColumnConfig.defaults.map { col in
            var c = col
            if ["albumArtist", "bitrate", "sampleRate", "replayGain", "virtual:hi_res"].contains(col.id) { c.isVisible = true }
            return c
        }
    )

    /// Returns true if a legacy Build 4 Classical Collector or Tag Workbench row differs from its 1.0.x default.
    public func isModifiedFromLegacyBuiltInDefault() -> Bool {
        let baseline: WorkspaceLayout
        switch id {
        case Self.legacyClassicalCollectorID:
            baseline = Self.legacyClassicalCollectorDefault
        case Self.legacyTagWorkbenchID:
            baseline = Self.legacyTagWorkbenchDefault
        default:
            return false
        }
        // Account for 1.0.0 pre-inspector-migration where Classical Collector originally shipped with showInspector = true
        let panelUnmodified: Bool
        if id == Self.legacyClassicalCollectorID {
            panelUnmodified = (rightPanel == .none || rightPanel == .artworkInspector)
        } else {
            panelUnmodified = (rightPanel == baseline.rightPanel)
        }
        return name != baseline.name
            || showColumnBrowser != baseline.showColumnBrowser
            || columnBrowserPanes != baseline.columnBrowserPanes
            || !panelUnmodified
            || primaryDestination != baseline.primaryDestination
            || groupByField != baseline.groupByField
            || sortColumnID != baseline.sortColumnID
            || sortAscending != baseline.sortAscending
            || columns != baseline.columns
    }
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
        case .braunPaper: return String(localized: "Paper")
        case .braunGraphite: return String(localized: "Graphite Dark")
        case .studio: return String(localized: "Studio")
        case .studioMono: return String(localized: "Studio Mono")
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
        case .compact: return String(localized: "Compact")
        case .standard: return String(localized: "Standard")
        case .large: return String(localized: "Large")
        case .extraLarge: return String(localized: "Extra Large")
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

public enum SKRowDensity: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case compact
    case standard
    case comfortable

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return String(localized: "Compact")
        case .standard: return String(localized: "Standard")
        case .comfortable: return String(localized: "Comfortable")
        }
    }

    /// Combines density vertical padding with text size so Large / Extra Large text never clips.
    public func tableRowHeight(for textSize: SKTextSize) -> Double {
        let basePad: Double
        switch self {
        case .compact: basePad = 7
        case .standard: basePad = 13
        case .comfortable: basePad = 21
        }
        return textSize.bodyFontSize + basePad
    }

    public var sidebarRowVerticalPadding: Double {
        switch self {
        case .compact: return 0
        case .standard: return 2
        case .comfortable: return 5
        }
    }

    public var browserRowVerticalPadding: Double {
        switch self {
        case .compact: return 1.5
        case .standard: return 3.5
        case .comfortable: return 6.5
        }
    }

    public var queueRowVerticalPadding: Double {
        switch self {
        case .compact: return 2
        case .standard: return 5
        case .comfortable: return 8
        }
    }
}

public enum SKAccentColor: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case system
    case vermilion
    case slateBlue
    case forest
    case graphite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return String(localized: "System")
        case .vermilion: return String(localized: "Vermilion")
        case .slateBlue: return String(localized: "Slate Blue")
        case .forest: return String(localized: "Forest")
        case .graphite: return String(localized: "Graphite")
        }
    }

    public static func defaultAccent(for preset: SKThemePreset) -> SKAccentColor {
        switch preset {
        case .studio, .studioMono: return .system
        case .braunPaper, .braunGraphite: return .vermilion
        }
    }
}

public enum SidebarSectionID: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case library
    case listen
    case browse
    case playlists
    case smartPlaylists
    case devices
    case tools
    case sources

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .library: return String(localized: "Library")
        case .listen: return String(localized: "Listen")
        case .browse: return String(localized: "Browse")
        case .playlists: return String(localized: "Playlists")
        case .smartPlaylists: return String(localized: "Smart Playlists")
        case .devices: return String(localized: "Devices")
        case .tools: return String(localized: "Tools")
        case .sources: return String(localized: "Sources")
        }
    }

    public var defaultItems: [SidebarItemID] {
        switch self {
        case .library:
            return [.home, .allTracks, .recentlyAdded, .albums, .artists, .genres, .classical]
        case .listen:
            return [.radio, .insights]
        case .browse:
            return [.folders, .yearsAndDecades, .hiResAndFormats]
        case .tools:
            return [.tagWorkbench, .libraryHealth, .duplicateFinder, .importExport, .genreCleanup, .virtualTags, .cueAndConverter]
        case .playlists, .smartPlaylists, .devices, .sources:
            return []
        }
    }
}

public enum SidebarItemID: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    // Library
    case home
    case allTracks
    case recentlyAdded
    case albums
    case artists
    case genres
    case classical
    // Listen
    case radio
    case insights
    // Browse
    case folders
    case yearsAndDecades
    case hiResAndFormats
    // Tools
    case tagWorkbench
    case libraryHealth
    case duplicateFinder
    case importExport
    case genreCleanup
    case virtualTags
    case cueAndConverter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .home: return String(localized: "Home")
        case .allTracks: return String(localized: "All Tracks")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .albums: return String(localized: "Albums")
        case .artists: return String(localized: "Artists")
        case .genres: return String(localized: "Genres")
        case .classical: return String(localized: "Classical")
        case .radio: return String(localized: "Radio")
        case .insights: return String(localized: "Insights")
        case .folders: return String(localized: "Folders")
        case .yearsAndDecades: return String(localized: "Years & Decades")
        case .hiResAndFormats: return String(localized: "Formats & Hi-Res")
        case .tagWorkbench: return String(localized: "Tag Workbench")
        case .libraryHealth: return String(localized: "Library Health")
        case .duplicateFinder: return String(localized: "Duplicates")
        case .importExport: return String(localized: "Import & Export")
        case .genreCleanup: return String(localized: "Genre Cleanup")
        case .virtualTags: return String(localized: "Virtual Tags")
        case .cueAndConverter: return String(localized: "CUE & Convert")
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .allTracks: return "music.note.list"
        case .recentlyAdded: return "clock"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .genres: return "guitars"
        case .classical: return "music.quarternote.3"
        case .radio: return "dot.radiowaves.left.and.right"
        case .insights: return "chart.bar.xaxis"
        case .folders: return "folder"
        case .yearsAndDecades: return "calendar"
        case .hiResAndFormats: return "hifispeaker"
        case .tagWorkbench: return "tag"
        case .libraryHealth: return "checkmark.seal"
        case .duplicateFinder: return "doc.on.doc"
        case .importExport: return "arrow.left.arrow.right.square"
        case .genreCleanup: return "text.badge.checkmark"
        case .virtualTags: return "tag.square"
        case .cueAndConverter: return "arrow.triangle.2.circlepath"
        }
    }

    public var section: SidebarSectionID {
        switch self {
        case .home, .allTracks, .recentlyAdded, .albums, .artists, .genres, .classical:
            return .library
        case .radio, .insights:
            return .listen
        case .folders, .yearsAndDecades, .hiResAndFormats:
            return .browse
        case .tagWorkbench, .libraryHealth, .duplicateFinder, .importExport, .genreCleanup, .virtualTags, .cueAndConverter:
            return .tools
        }
    }

    public var isPrimaryLibraryGuardrailItem: Bool {
        self == .allTracks || self == .albums
    }
}

public struct SidebarCustomization: Codable, Sendable, Hashable {
    public var sectionOrder: [SidebarSectionID]
    public var hiddenSections: Set<SidebarSectionID>
    public var itemOrderBySection: [SidebarSectionID: [SidebarItemID]]
    public var hiddenItems: Set<SidebarItemID>

    public static let `default` = SidebarCustomization()

    public init(
        sectionOrder: [SidebarSectionID] = SidebarSectionID.allCases,
        hiddenSections: Set<SidebarSectionID> = [],
        itemOrderBySection: [SidebarSectionID: [SidebarItemID]] = Self.defaultItemOrderBySection,
        hiddenItems: Set<SidebarItemID> = []
    ) {
        self.sectionOrder = sectionOrder
        self.hiddenSections = hiddenSections
        self.itemOrderBySection = itemOrderBySection
        self.hiddenItems = hiddenItems
        self.normalize()
    }

    public static var defaultItemOrderBySection: [SidebarSectionID: [SidebarItemID]] {
        var map: [SidebarSectionID: [SidebarItemID]] = [:]
        for section in SidebarSectionID.allCases where !section.defaultItems.isEmpty {
            map[section] = section.defaultItems
        }
        return map
    }

    public func orderedSections() -> [SidebarSectionID] {
        var seen = Set<SidebarSectionID>()
        var result: [SidebarSectionID] = []
        for s in sectionOrder where seen.insert(s).inserted {
            result.append(s)
        }
        for s in SidebarSectionID.allCases where seen.insert(s).inserted {
            result.append(s)
        }
        return result
    }

    public func visibleSections() -> [SidebarSectionID] {
        orderedSections().filter { !hiddenSections.contains($0) }
    }

    public func orderedItems(in section: SidebarSectionID) -> [SidebarItemID] {
        let canonical = section.defaultItems
        guard !canonical.isEmpty else { return [] }
        let allowed = Set(canonical)
        var seen = Set<SidebarItemID>()
        var result: [SidebarItemID] = []
        for item in (itemOrderBySection[section] ?? canonical) where allowed.contains(item) && seen.insert(item).inserted {
            result.append(item)
        }
        for item in canonical where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    public func visibleItems(in section: SidebarSectionID) -> [SidebarItemID] {
        orderedItems(in: section).filter { !hiddenItems.contains($0) }
    }

    public func isSectionVisible(_ section: SidebarSectionID) -> Bool {
        !hiddenSections.contains(section)
    }

    public func isItemVisible(_ item: SidebarItemID) -> Bool {
        !hiddenItems.contains(item)
    }

    public func canHideSection(_ section: SidebarSectionID) -> Bool {
        section != .library
    }

    /// Guardrail: at least one primary Library item (`All Tracks` or `Albums`) must remain visible.
    public func canHideItem(_ item: SidebarItemID) -> Bool {
        guard item.isPrimaryLibraryGuardrailItem else { return true }
        let other: SidebarItemID = (item == .allTracks) ? .albums : .allTracks
        return !hiddenItems.contains(other)
    }

    @discardableResult
    public mutating func setSectionVisible(_ section: SidebarSectionID, visible: Bool) -> Bool {
        if !visible && !canHideSection(section) {
            return false
        }
        if visible {
            hiddenSections.remove(section)
        } else {
            hiddenSections.insert(section)
        }
        return true
    }

    @discardableResult
    public mutating func setItemVisible(_ item: SidebarItemID, visible: Bool) -> Bool {
        if !visible && !canHideItem(item) {
            return false
        }
        if visible {
            hiddenItems.remove(item)
        } else {
            hiddenItems.insert(item)
        }
        normalize()
        return true
    }

    public mutating func moveSections(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = orderedSections()
        let moving = source.sorted().compactMap { list.indices.contains($0) ? list[$0] : nil }
        for idx in source.sorted(by: >) where list.indices.contains(idx) {
            list.remove(at: idx)
        }
        let adjustedDest = min(max(0, destination - source.filter { $0 < destination }.count), list.count)
        list.insert(contentsOf: moving, at: adjustedDest)
        sectionOrder = list
    }

    public mutating func moveItems(in section: SidebarSectionID, fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = orderedItems(in: section)
        guard !list.isEmpty else { return }
        let moving = source.sorted().compactMap { list.indices.contains($0) ? list[$0] : nil }
        for idx in source.sorted(by: >) where list.indices.contains(idx) {
            list.remove(at: idx)
        }
        let adjustedDest = min(max(0, destination - source.filter { $0 < destination }.count), list.count)
        list.insert(contentsOf: moving, at: adjustedDest)
        itemOrderBySection[section] = list
    }

    public mutating func normalize() {
        sectionOrder = orderedSections()
        hiddenSections.remove(.library)
        for section in SidebarSectionID.allCases where !section.defaultItems.isEmpty {
            itemOrderBySection[section] = orderedItems(in: section)
        }
        if hiddenItems.contains(.allTracks) && hiddenItems.contains(.albums) {
            hiddenItems.remove(.allTracks)
        }
    }

    public var isDefault: Bool {
        var normalizedSelf = self
        normalizedSelf.normalize()
        return normalizedSelf == SidebarCustomization.default
    }

    private enum CodingKeys: String, CodingKey {
        case sectionOrder
        case hiddenSections
        case itemOrderBySection
        case hiddenItems
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sectionOrder = try c.decodeIfPresent([SidebarSectionID].self, forKey: .sectionOrder) ?? SidebarSectionID.allCases
        self.hiddenSections = try c.decodeIfPresent(Set<SidebarSectionID>.self, forKey: .hiddenSections) ?? []
        self.itemOrderBySection = try c.decodeIfPresent([SidebarSectionID: [SidebarItemID]].self, forKey: .itemOrderBySection)
            ?? Self.defaultItemOrderBySection
        self.hiddenItems = try c.decodeIfPresent(Set<SidebarItemID>.self, forKey: .hiddenItems) ?? []
        self.normalize()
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
        case .classic: return String(localized: "Classic")
        case .browser: return String(localized: "Browser")
        case .gallery: return String(localized: "Gallery")
        case .focus: return String(localized: "Focus")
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
    public var confirmBeforeRemovingFromLibrary: Bool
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
    public var accentColor: SKAccentColor
    public var textSize: SKTextSize
    public var rowDensity: SKRowDensity
    public var sidebarConfig: SidebarCustomization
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
    public var studioAppearance: StudioAppearancePreferences?
    public var studioListening: StudioListeningPreferences?
    // Wave 2 Power Controls & Playback Mastery (ALL FREE)
    public var playbackGestures: PlaybackGesturePreferences
    public var autoDJRules: AutoDJRules
    public var weightedMixPresets: [WeightedMixPreset]
    public var shortcutAssignments: [String: ShortcutAssignment]
    public var hasMigratedLegacyGlobalHotkeys: Bool
    public var playbackSpeedRate: Double
    public var preservePitchOnSpeedChange: Bool
    /// Wave 3 (C1, free): Ordered Audio Units effect chain and master bypass.
    public var audioUnitChain: AudioUnitChainPreferences
    /// Wave 3 (C2, free): Per-device and per-genre Auto-EQ routing with separate manual fallback.
    public var autoEQRouting: AutoEQRoutingPreferences
    /// Timestamp of the last Studio Appearance edit, used for LWW two-way SKS2 customisation sync.
    public var studioAppearanceUpdatedAt: Date?
    /// Wave M5: Versioned cross-device Studio Profiles synced over SKS2 Wi-Fi between Mac, iPhone, and iPad.
    public var syncedStudioProfiles: [StudioProfileDocument]
    public var deletedSyncedStudioProfileTombstones: [UUID: Date]
    public var activeSyncedStudioProfileID: UUID?
    public var syncedStudioArtworkFrame: StudioArtworkFrameStyle
    public var syncedStudioWidgetSkin: StudioWidgetSkinStyle
    /// Pause macOS playback when the active headphones or USB DAC disconnect instead of resuming on built-in speakers.
    public var pauseOnOutputDeviceDisconnect: Bool
    /// Renders a subtle translucent circular progress ring and play/pause glyph over the macOS Dock icon during playback.
    public var dockProgressBadgeEnabled: Bool
    /// Top-level workspace complexity preset (Calm Standard vs full Studio & Power).
    public var workspaceComplexityMode: WorkspaceComplexityPreset
    /// Enables the floating non-activating Quick Peek Now-Playing HUD near the cursor.
    public var quickPeekHUDEnabled: Bool
    /// Wave 4: Real-time partitioned FFT room/headphone impulse-response convolution.
    public var convolutionSettings: ConvolutionSettings
    /// Wave 4: Stereo channel matrix, polarity flip, M/S width, and Roon-style headroom management.
    public var stereoMatrixSettings: StereoMatrixSettings
    /// Wave 4: Plexamp-inspired loudness-aware Sweet Fades and Silence Trimmer configuration.
    public var transitionIntelligence: TransitionIntelligenceSettings
    /// Opt-in: automatically start SonoKeep Remote Control LAN server on app launch (strictly off by default).
    public var remoteControlAutoStartEnabled: Bool
    /// Preferred TCP port for SonoKeep Remote Control LAN server.
    public var remoteControlPort: UInt16

    /// Resolves unified Studio appearance preferences, migrating legacy `themePreset` / `accentColor` on demand.
    public var effectiveStudioAppearance: StudioAppearancePreferences {
        if let studioAppearance {
            return studioAppearance
        }
        let migratedTheme = StudioSkinID.migrated(freeTheme: themePreset)
        let migratedAccent = StudioAccentSource.migrated(themePreset: themePreset, freeAccent: accentColor)
        return StudioAppearancePreferences(
            skin: migratedTheme.skin,
            scheme: migratedTheme.scheme,
            accentSource: migratedAccent,
            lastFreeSkin: migratedTheme.skin,
            lastFreeAccent: migratedAccent
        )
    }

    public var effectiveStudioListening: StudioListeningPreferences {
        studioListening ?? .default
    }

    public init(
        hasCompletedOnboarding: Bool = false,
        hasChosenStartingView: Bool = false,
        hasAnsweredFirstTagEditPrompt: Bool = false,
        confirmBeforeRemovingFromLibrary: Bool = true,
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
        activeLayoutID: UUID = WorkspaceLayout.songsID,
        hasMigratedBuiltInInspectorDefaults: Bool = false,
        id3WriteVersion: ID3WriteVersionPreference = .preserveExisting,
        allowExternalURLMutations: Bool = false,
        themePreset: SKThemePreset = .studio,
        accentColor: SKAccentColor? = nil,
        textSize: SKTextSize = .standard,
        rowDensity: SKRowDensity = .standard,
        sidebarConfig: SidebarCustomization = .default,
        activeLayoutPreset: SKLayoutPreset = .browser,
        resumeThresholdMinutes: Int = 15,
        ripVerificationEnabled: Bool = false,
        inboxWatchFolders: [String] = [],
        organizationRuleTemplate: String = "{albumartist}/{year} - {album}/{disc}{track:02} {title}",
        dismissedOnThisDayDateKey: String? = nil,
        lastDestinationKey: String? = nil,
        lastShowColumnBrowser: Bool? = nil,
        lastShowInspector: Bool? = nil,
        lastSortSpec: TrackSortSpec? = nil,
        studioAppearance: StudioAppearancePreferences? = nil,
        studioListening: StudioListeningPreferences? = nil,
        playbackGestures: PlaybackGesturePreferences = PlaybackGesturePreferences(),
        autoDJRules: AutoDJRules = .default,
        weightedMixPresets: [WeightedMixPreset] = [WeightedMixPreset.defaultStarter()],
        shortcutAssignments: [String: ShortcutAssignment] = Dictionary(uniqueKeysWithValues: SonoKeepCommandID.defaultShortcutAssignments.map { ($0.key.rawValue, $0.value) }),
        hasMigratedLegacyGlobalHotkeys: Bool = false,
        playbackSpeedRate: Double = 1.0,
        preservePitchOnSpeedChange: Bool = true,
        audioUnitChain: AudioUnitChainPreferences = .empty,
        autoEQRouting: AutoEQRoutingPreferences = .empty,
        studioAppearanceUpdatedAt: Date? = nil,
        syncedStudioProfiles: [StudioProfileDocument] = [],
        deletedSyncedStudioProfileTombstones: [UUID: Date] = [:],
        activeSyncedStudioProfileID: UUID? = nil,
        syncedStudioArtworkFrame: StudioArtworkFrameStyle = .clean,
        syncedStudioWidgetSkin: StudioWidgetSkinStyle = .standard,
        pauseOnOutputDeviceDisconnect: Bool = true,
        dockProgressBadgeEnabled: Bool = true,
        workspaceComplexityMode: WorkspaceComplexityPreset = .studio,
        quickPeekHUDEnabled: Bool = true,
        convolutionSettings: ConvolutionSettings = ConvolutionSettings(),
        stereoMatrixSettings: StereoMatrixSettings = StereoMatrixSettings(),
        transitionIntelligence: TransitionIntelligenceSettings = TransitionIntelligenceSettings(),
        remoteControlAutoStartEnabled: Bool = false,
        remoteControlPort: UInt16 = 45340
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.hasChosenStartingView = hasChosenStartingView
        self.hasAnsweredFirstTagEditPrompt = hasAnsweredFirstTagEditPrompt
        self.confirmBeforeRemovingFromLibrary = confirmBeforeRemovingFromLibrary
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
        self.accentColor = accentColor ?? SKAccentColor.defaultAccent(for: themePreset)
        self.textSize = textSize
        self.rowDensity = rowDensity
        var normalizedSidebar = sidebarConfig
        normalizedSidebar.normalize()
        self.sidebarConfig = normalizedSidebar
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
        self.studioAppearance = studioAppearance
        self.studioListening = studioListening
        self.playbackGestures = playbackGestures
        self.autoDJRules = autoDJRules
        self.weightedMixPresets = weightedMixPresets
        self.shortcutAssignments = shortcutAssignments
        self.hasMigratedLegacyGlobalHotkeys = hasMigratedLegacyGlobalHotkeys
        self.playbackSpeedRate = max(0.5, min(2.0, playbackSpeedRate))
        self.preservePitchOnSpeedChange = preservePitchOnSpeedChange
        self.audioUnitChain = audioUnitChain
        self.autoEQRouting = autoEQRouting
        self.studioAppearanceUpdatedAt = studioAppearanceUpdatedAt
        self.syncedStudioProfiles = syncedStudioProfiles
        self.deletedSyncedStudioProfileTombstones = deletedSyncedStudioProfileTombstones
        self.activeSyncedStudioProfileID = activeSyncedStudioProfileID
        self.syncedStudioArtworkFrame = syncedStudioArtworkFrame
        self.syncedStudioWidgetSkin = syncedStudioWidgetSkin
        self.pauseOnOutputDeviceDisconnect = pauseOnOutputDeviceDisconnect
        self.dockProgressBadgeEnabled = dockProgressBadgeEnabled
        self.workspaceComplexityMode = workspaceComplexityMode
        self.quickPeekHUDEnabled = quickPeekHUDEnabled
        self.convolutionSettings = convolutionSettings
        self.stereoMatrixSettings = stereoMatrixSettings
        self.transitionIntelligence = transitionIntelligence
        self.remoteControlAutoStartEnabled = remoteControlAutoStartEnabled
        self.remoteControlPort = remoteControlPort
    }

    private enum CodingKeys: String, CodingKey {
        case hasCompletedOnboarding
        case hasChosenStartingView
        case hasAnsweredFirstTagEditPrompt
        case confirmBeforeRemovingFromLibrary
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
        case accentColor
        case textSize
        case rowDensity
        case sidebarConfig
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
        case studioAppearance
        case studioListening
        case playbackGestures
        case autoDJRules
        case weightedMixPresets
        case shortcutAssignments
        case hasMigratedLegacyGlobalHotkeys
        case playbackSpeedRate
        case preservePitchOnSpeedChange
        case audioUnitChain
        case autoEQRouting
        case studioAppearanceUpdatedAt
        case syncedStudioProfiles
        case deletedSyncedStudioProfileTombstones
        case activeSyncedStudioProfileID
        case syncedStudioArtworkFrame
        case syncedStudioWidgetSkin
        case pauseOnOutputDeviceDisconnect
        case dockProgressBadgeEnabled
        case workspaceComplexityMode
        case quickPeekHUDEnabled
        case convolutionSettings
        case stereoMatrixSettings
        case transitionIntelligence
        case remoteControlAutoStartEnabled
        case remoteControlPort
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
        self.confirmBeforeRemovingFromLibrary = try c.decodeIfPresent(Bool.self, forKey: .confirmBeforeRemovingFromLibrary) ?? defaults.confirmBeforeRemovingFromLibrary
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
        self.accentColor = try c.decodeIfPresent(SKAccentColor.self, forKey: .accentColor)
            ?? SKAccentColor.defaultAccent(for: self.themePreset)
        self.textSize = try c.decodeIfPresent(SKTextSize.self, forKey: .textSize) ?? defaults.textSize
        self.rowDensity = try c.decodeIfPresent(SKRowDensity.self, forKey: .rowDensity) ?? defaults.rowDensity
        var decodedSidebar = try c.decodeIfPresent(SidebarCustomization.self, forKey: .sidebarConfig) ?? .default
        decodedSidebar.normalize()
        self.sidebarConfig = decodedSidebar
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
        self.studioAppearance = try c.decodeIfPresent(StudioAppearancePreferences.self, forKey: .studioAppearance)
        self.studioListening = try c.decodeIfPresent(StudioListeningPreferences.self, forKey: .studioListening)
        self.playbackGestures = try c.decodeIfPresent(PlaybackGesturePreferences.self, forKey: .playbackGestures) ?? defaults.playbackGestures
        self.autoDJRules = try c.decodeIfPresent(AutoDJRules.self, forKey: .autoDJRules) ?? defaults.autoDJRules
        self.weightedMixPresets = try c.decodeIfPresent([WeightedMixPreset].self, forKey: .weightedMixPresets) ?? defaults.weightedMixPresets
        self.shortcutAssignments = try c.decodeIfPresent([String: ShortcutAssignment].self, forKey: .shortcutAssignments) ?? defaults.shortcutAssignments
        self.hasMigratedLegacyGlobalHotkeys = try c.decodeIfPresent(Bool.self, forKey: .hasMigratedLegacyGlobalHotkeys) ?? false
        self.playbackSpeedRate = max(0.5, min(2.0, try c.decodeIfPresent(Double.self, forKey: .playbackSpeedRate) ?? 1.0))
        self.preservePitchOnSpeedChange = try c.decodeIfPresent(Bool.self, forKey: .preservePitchOnSpeedChange) ?? true
        self.audioUnitChain = try c.decodeIfPresent(AudioUnitChainPreferences.self, forKey: .audioUnitChain) ?? .empty
        if let decodedRouting = try c.decodeIfPresent(AutoEQRoutingPreferences.self, forKey: .autoEQRouting) {
            self.autoEQRouting = decodedRouting
        } else {
            self.autoEQRouting = AutoEQRoutingPreferences(
                deviceRules: [],
                genreRules: [],
                manualFallbackPresetID: self.selectedEQPresetID,
                manualFallbackEQEnabled: self.eqEnabled
            )
        }
        self.studioAppearanceUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .studioAppearanceUpdatedAt)
        self.syncedStudioProfiles = try c.decodeIfPresent([StudioProfileDocument].self, forKey: .syncedStudioProfiles) ?? []
        self.deletedSyncedStudioProfileTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .deletedSyncedStudioProfileTombstones) ?? [:]
        self.activeSyncedStudioProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeSyncedStudioProfileID)
        self.syncedStudioArtworkFrame = try c.decodeIfPresent(StudioArtworkFrameStyle.self, forKey: .syncedStudioArtworkFrame) ?? .clean
        self.syncedStudioWidgetSkin = try c.decodeIfPresent(StudioWidgetSkinStyle.self, forKey: .syncedStudioWidgetSkin) ?? .standard
        self.pauseOnOutputDeviceDisconnect = try c.decodeIfPresent(Bool.self, forKey: .pauseOnOutputDeviceDisconnect) ?? true
        self.dockProgressBadgeEnabled = try c.decodeIfPresent(Bool.self, forKey: .dockProgressBadgeEnabled) ?? true
        self.workspaceComplexityMode = try c.decodeIfPresent(WorkspaceComplexityPreset.self, forKey: .workspaceComplexityMode) ?? .studio
        self.quickPeekHUDEnabled = try c.decodeIfPresent(Bool.self, forKey: .quickPeekHUDEnabled) ?? true
        self.convolutionSettings = try c.decodeIfPresent(ConvolutionSettings.self, forKey: .convolutionSettings) ?? ConvolutionSettings()
        self.stereoMatrixSettings = try c.decodeIfPresent(StereoMatrixSettings.self, forKey: .stereoMatrixSettings) ?? StereoMatrixSettings()
        self.transitionIntelligence = try c.decodeIfPresent(TransitionIntelligenceSettings.self, forKey: .transitionIntelligence) ?? TransitionIntelligenceSettings()
        self.remoteControlAutoStartEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteControlAutoStartEnabled) ?? false
        self.remoteControlPort = try c.decodeIfPresent(UInt16.self, forKey: .remoteControlPort) ?? 45340
    }
}
