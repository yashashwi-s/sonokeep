import Foundation
import SonoKeepCore

public enum SidebarDestination: Hashable, Sendable {
    // Library browsing
    case home
    case allTracks
    case inbox
    case albums
    case artists
    case genres
    case classical
    case folders
    case yearsAndDecades
    case hiResAndFormats
    case recentlyAdded

    // Workbench & Tools
    case tagWorkbench
    case libraryHealth
    case duplicateFinder
    case genreCleanup
    case virtualTags
    case cueAndConverter
    case importExport
    case eqAndDSP

    // Listen & Devices (v2)
    case radio
    case insights(InsightsTab)
    case devices
    case device(UUID)

    // Queue & Listening
    case playQueue
    case theater

    // Playlists & Sources
    case manualPlaylist(UUID)
    case smartPlaylist(UUID)
    case source(UUID)

    /// Pages whose list is the whole library, so they all show the same songs in the same order.
    var listsWholeLibrary: Bool {
        switch self {
        case .inbox, .recentlyAdded, .source, .manualPlaylist, .smartPlaylist: return false
        default: return true
        }
    }

    public var title: String {
        switch self {
        case .home: return String(localized: "Home")
        case .allTracks: return String(localized: "All Tracks")
        case .inbox: return String(localized: "Inbox")
        case .albums: return String(localized: "Albums")
        case .artists: return String(localized: "Artists")
        case .genres: return String(localized: "Genres")
        case .classical: return String(localized: "Classical")
        case .folders: return String(localized: "Folders")
        case .yearsAndDecades: return String(localized: "Years & Decades")
        case .hiResAndFormats: return String(localized: "Formats & Hi-Res")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .radio: return String(localized: "Radio")
        case .insights(let tab): return tab == .yearInReview ? String(localized: "Year in Review") : String(localized: "Insights")
        case .devices, .device: return String(localized: "Devices")
        case .tagWorkbench: return String(localized: "Tag Workbench")
        case .libraryHealth: return String(localized: "Library Health")
        case .duplicateFinder: return String(localized: "Duplicates")
        case .genreCleanup: return String(localized: "Genre Cleanup")
        case .virtualTags: return String(localized: "Virtual Tags")
        case .cueAndConverter: return String(localized: "CUE & Convert")
        case .importExport: return String(localized: "Import & Export")
        case .eqAndDSP: return String(localized: "EQ & Audio DSP")
        case .playQueue: return String(localized: "Queue & History")
        case .theater: return String(localized: "Theater")
        case .manualPlaylist: return String(localized: "Playlist")
        case .smartPlaylist: return String(localized: "Smart Playlist")
        case .source: return String(localized: "Source")
        }
    }

    public var supportsColumnBrowser: Bool {
        switch self {
        case .allTracks, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
            return true
        default:
            return false
        }
    }

    /// Pages with the search field, and the filter bar below it.
    var supportsFilterBar: Bool {
        switch self {
        case .allTracks, .recentlyAdded, .albums, .manualPlaylist, .smartPlaylist, .source, .yearsAndDecades, .hiResAndFormats:
            return true
        default:
            return false
        }
    }

    public var isLibraryOrBrowseDestination: Bool {
        switch self {
        case .home, .allTracks, .recentlyAdded, .albums, .artists, .genres, .classical,
             .folders, .yearsAndDecades, .hiResAndFormats:
            return true
        default:
            return false
        }
    }

    public var persistenceKey: String {
        switch self {
        case .home: return "home"
        case .allTracks: return "allTracks"
        case .inbox: return "inbox"
        case .albums: return "albums"
        case .artists: return "artists"
        case .genres: return "genres"
        case .classical: return "classical"
        case .folders: return "folders"
        case .yearsAndDecades: return "yearsAndDecades"
        case .hiResAndFormats: return "hiResAndFormats"
        case .recentlyAdded: return "recentlyAdded"
        case .tagWorkbench: return "tagWorkbench"
        case .libraryHealth: return "libraryHealth"
        case .duplicateFinder: return "duplicateFinder"
        case .genreCleanup: return "genreCleanup"
        case .virtualTags: return "virtualTags"
        case .cueAndConverter: return "cueAndConverter"
        case .importExport: return "importExport"
        case .eqAndDSP: return "eqAndDSP"
        case .radio: return "radio"
        case .insights(.overview): return "insights:overview"
        case .insights(.yearInReview): return "insights:yearInReview"
        case .devices: return "devices"
        case .device(let id): return "device:\(id.uuidString)"
        case .playQueue: return "playQueue"
        case .theater: return "theater"
        case .manualPlaylist(let id): return "manualPlaylist:\(id.uuidString)"
        case .smartPlaylist(let id): return "smartPlaylist:\(id.uuidString)"
        case .source(let id): return "source:\(id.uuidString)"
        }
    }

    public init?(persistenceKey: String) {
        switch persistenceKey {
        case "home": self = .home
        case "allTracks": self = .allTracks
        case "inbox": self = .inbox
        case "albums": self = .albums
        case "artists": self = .artists
        case "genres": self = .genres
        case "classical": self = .classical
        case "folders": self = .folders
        case "yearsAndDecades": self = .yearsAndDecades
        case "hiResAndFormats": self = .hiResAndFormats
        case "recentlyAdded": self = .recentlyAdded
        case "tagWorkbench": self = .tagWorkbench
        case "libraryHealth": self = .libraryHealth
        case "duplicateFinder": self = .duplicateFinder
        case "genreCleanup": self = .genreCleanup
        case "virtualTags": self = .virtualTags
        case "cueAndConverter": self = .cueAndConverter
        case "importExport": self = .importExport
        case "eqAndDSP": self = .eqAndDSP
        case "radio": self = .radio
        case "insights:overview": self = .insights(.overview)
        case "insights:yearInReview": self = .insights(.yearInReview)
        case "devices": self = .devices
        case "playQueue": self = .playQueue
        case "theater": self = .theater
        default:
            if let raw = persistenceKey.split(separator: ":", maxSplits: 1).dropFirst().first,
               let uuid = UUID(uuidString: String(raw)) {
                if persistenceKey.hasPrefix("manualPlaylist:") {
                    self = .manualPlaylist(uuid)
                    return
                }
                if persistenceKey.hasPrefix("smartPlaylist:") {
                    self = .smartPlaylist(uuid)
                    return
                }
                if persistenceKey.hasPrefix("source:") {
                    self = .source(uuid)
                    return
                }
                if persistenceKey.hasPrefix("device:") {
                    self = .device(uuid)
                    return
                }
            }
            return nil
        }
    }
}

public enum InspectorTab: String, CaseIterable, Hashable, Sendable, Identifiable {
    case tags = "Tags"
    case artwork = "Artwork"
    case lyrics = "Lyrics"
    case details = "Details"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tags: return String(localized: "Tags")
        case .artwork: return String(localized: "Artwork")
        case .lyrics: return String(localized: "Lyrics")
        case .details: return String(localized: "Details")
        }
    }
}

public enum WorkbenchToolTab: String, CaseIterable, Hashable, Sendable, Identifiable {
    case actionGroups = "Action Groups"
    case findReplace = "Find & Replace"
    case caseAndTrim = "Case & Trim"
    case splitAndNumber = "Split & Number"
    case copyAndSort = "Copy & Sort Tags"
    case filenameAndMove = "Filename & Move"
    case autoTag = "Auto-Tag"
    case replayGain = "Loudness & DR"
    case rawTags = "Raw Tags"
    case snapshots = "Snapshots & Undo"

    public var id: String { rawValue }
}

/// foobar2000 / MusicBee-style tabbed workspace tab.
public struct WorkspaceTab: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var destination: SidebarDestination
    public var searchQuery: String
    public var focusFilter: FocusFilterState
    public var columnBrowserSelections: [BrowserPaneField: Set<String>]
    public var metadataPivotFilters: [MetadataPivotFilter]
    public var extraFacetSelections: [String: Set<String>]

    public init(
        id: UUID = UUID(),
        title: String = String(localized: "All Tracks"),
        destination: SidebarDestination = .allTracks,
        searchQuery: String = "",
        focusFilter: FocusFilterState = FocusFilterState(),
        columnBrowserSelections: [BrowserPaneField: Set<String>] = [:],
        metadataPivotFilters: [MetadataPivotFilter] = [],
        extraFacetSelections: [String: Set<String>] = [:]
    ) {
        self.id = id
        self.title = title
        self.destination = destination
        self.searchQuery = searchQuery
        self.focusFilter = focusFilter
        self.columnBrowserSelections = columnBrowserSelections
        self.metadataPivotFilters = metadataPivotFilters
        self.extraFacetSelections = extraFacetSelections
    }
}

/// Roon-style composable visual Focus facet filter (zero query syntax memorization).
public struct FocusFilterState: Hashable, Sendable, Codable {
    public var formats: Set<AudioFormat> = []
    public var excludedFormats: Set<AudioFormat> = []
    public var onlyHiRes: Bool = false
    public var onlyLossless: Bool = false
    public var onlyUnplayed: Bool = false
    public var onlyLoved: Bool = false
    public var minRatingStars: Int = 0 // 0 = any, 1..5
    public var minDR: Int = 0 // 0 = any, e.g. 10 = DR10+
    public var missingArtworkOnly: Bool = false
    public var hideSuspectFiles: Bool = false
    public var decades: Set<Int> = [] // e.g. 1970, 1980
    public var excludedDecades: Set<Int> = []
    public var genres: Set<String> = []
    public var excludedGenres: Set<String> = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case formats, excludedFormats, onlyHiRes, onlyLossless, onlyUnplayed, onlyLoved, minRatingStars, minDR
        case missingArtworkOnly, hideSuspectFiles, decades, excludedDecades, genres, excludedGenres
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formats = try c.decodeIfPresent(Set<AudioFormat>.self, forKey: .formats) ?? []
        excludedFormats = try c.decodeIfPresent(Set<AudioFormat>.self, forKey: .excludedFormats) ?? []
        onlyHiRes = try c.decodeIfPresent(Bool.self, forKey: .onlyHiRes) ?? false
        onlyLossless = try c.decodeIfPresent(Bool.self, forKey: .onlyLossless) ?? false
        onlyUnplayed = try c.decodeIfPresent(Bool.self, forKey: .onlyUnplayed) ?? false
        onlyLoved = try c.decodeIfPresent(Bool.self, forKey: .onlyLoved) ?? false
        minRatingStars = try c.decodeIfPresent(Int.self, forKey: .minRatingStars) ?? 0
        minDR = try c.decodeIfPresent(Int.self, forKey: .minDR) ?? 0
        missingArtworkOnly = try c.decodeIfPresent(Bool.self, forKey: .missingArtworkOnly) ?? false
        hideSuspectFiles = try c.decodeIfPresent(Bool.self, forKey: .hideSuspectFiles) ?? false
        decades = try c.decodeIfPresent(Set<Int>.self, forKey: .decades) ?? []
        excludedDecades = try c.decodeIfPresent(Set<Int>.self, forKey: .excludedDecades) ?? []
        genres = try c.decodeIfPresent(Set<String>.self, forKey: .genres) ?? []
        excludedGenres = try c.decodeIfPresent(Set<String>.self, forKey: .excludedGenres) ?? []
    }

    public var isActive: Bool {
        !formats.isEmpty || !excludedFormats.isEmpty || onlyHiRes || onlyLossless || onlyUnplayed || onlyLoved ||
        minRatingStars > 0 || minDR > 0 || missingArtworkOnly || hideSuspectFiles || !decades.isEmpty ||
        !excludedDecades.isEmpty || !genres.isEmpty || !excludedGenres.isEmpty
    }

    public mutating func clear() {
        self = FocusFilterState()
    }

    public func matches(_ track: Track) -> Bool {
        if !formats.isEmpty && !formats.contains(track.format) { return false }
        if !excludedFormats.isEmpty && excludedFormats.contains(track.format) { return false }
        if onlyHiRes && !track.computedIsHiRes { return false }
        if onlyLossless && !(track.isLossless || track.format.isLossless) { return false }
        if onlyUnplayed && track.playCount > 0 { return false }
        if onlyLoved && !track.isLoved { return false }
        if minRatingStars > 0 && track.rating < minRatingStars * 20 { return false }
        if minDR > 0 && (track.dynamicRangeDR ?? 0) < minDR { return false }
        if missingArtworkOnly && (track.hasFrontCover || track.artworkHash != nil) { return false }
        if hideSuspectFiles && SpectralVerdict.resolved(from: track.spectralVerdict).isSuspect { return false }
        if !decades.isEmpty {
            guard let y = track.year, decades.contains((y / 10) * 10) else { return false }
        }
        if !excludedDecades.isEmpty, let y = track.year, excludedDecades.contains((y / 10) * 10) {
            return false
        }
        if !genres.isEmpty {
            let lowerSet = Set(track.genres.map { $0.lowercased() })
            if !genres.contains(where: { lowerSet.contains($0.lowercased()) }) { return false }
        }
        if !excludedGenres.isEmpty {
            let lowerSet = Set(track.genres.map { $0.lowercased() })
            if excludedGenres.contains(where: { lowerSet.contains($0.lowercased()) }) { return false }
        }
        return true
    }

    public func toSmartPlaylist(name: String) -> SmartPlaylist {
        var nodes: [SmartRuleNode] = []
        if !formats.isEmpty {
            let fmtNodes = formats.map { SmartRuleNode.predicate(SmartRulePredicate(field: .format, op: .equals, value: $0.rawValue)) }
            nodes.append(fmtNodes.count == 1 ? fmtNodes[0] : .group(SmartRuleGroup(matchMode: .any, children: fmtNodes)))
        }
        for exFmt in excludedFormats.sorted(by: { $0.rawValue < $1.rawValue }) {
            nodes.append(.predicate(SmartRulePredicate(field: .format, op: .notEquals, value: exFmt.rawValue)))
        }
        if onlyHiRes { nodes.append(.predicate(SmartRulePredicate(field: .isHiRes, op: .isTrue))) }
        if onlyLossless { nodes.append(.predicate(SmartRulePredicate(field: .isLossless, op: .isTrue))) }
        if onlyUnplayed { nodes.append(.predicate(SmartRulePredicate(field: .playCount, op: .equals, value: "0"))) }
        if onlyLoved { nodes.append(.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue))) }
        if minRatingStars > 0 { nodes.append(.predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "\(minRatingStars * 20)"))) }
        if minDR > 0 { nodes.append(.predicate(SmartRulePredicate(field: .dynamicRange, op: .greaterThanOrEqual, value: "\(minDR)"))) }
        if missingArtworkOnly { nodes.append(.predicate(SmartRulePredicate(field: .hasArtwork, op: .isFalse))) }
        if hideSuspectFiles { nodes.append(.predicate(SmartRulePredicate(field: .integrity, op: .notEquals, value: "suspect"))) }
        if !decades.isEmpty {
            let decNodes = decades.sorted().map { d in
                SmartRuleNode.predicate(SmartRulePredicate(field: .year, op: .between, value: "\(d)", secondaryValue: "\(d + 9)"))
            }
            nodes.append(decNodes.count == 1 ? decNodes[0] : .group(SmartRuleGroup(matchMode: .any, children: decNodes)))
        }
        for exDecade in excludedDecades.sorted() {
            nodes.append(.group(SmartRuleGroup(matchMode: .any, children: [
                .predicate(SmartRulePredicate(field: .year, op: .lessThan, value: "\(exDecade)")),
                .predicate(SmartRulePredicate(field: .year, op: .greaterThan, value: "\(exDecade + 9)"))
            ])))
        }
        if !genres.isEmpty {
            let gNodes = genres.sorted().map { SmartRuleNode.predicate(SmartRulePredicate(field: .genre, op: .equals, value: $0)) }
            nodes.append(gNodes.count == 1 ? gNodes[0] : .group(SmartRuleGroup(matchMode: .any, children: gNodes)))
        }
        for ex in excludedGenres.sorted() {
            nodes.append(.predicate(SmartRulePredicate(field: .genre, op: .notEquals, value: ex)))
        }
        return SmartPlaylist(name: name, rootGroup: SmartRuleGroup(matchMode: .all, children: nodes))
    }
}

/// Smart playlist rules for the Column Browser and metadata filters, so a saved list matches the one on screen.
enum ActiveFilterRules {
    static func nodes(
        columns: [BrowserPaneField: Set<String>],
        extras: [String: Set<String>],
        pivots: [MetadataPivotFilter],
        virtualTags: [VirtualTagDefinition]
    ) -> [SmartRuleNode] {
        var nodes: [SmartRuleNode] = []
        for (field, values) in columns.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where !values.isEmpty {
            nodes.append(anyOf(values.sorted().map { column(field, value: $0, virtualTags: virtualTags) }))
        }
        for (key, values) in extras.sorted(by: { $0.key < $1.key }) where !values.isEmpty {
            let name = String(key.split(separator: ":", maxSplits: 1).last ?? "")
            let field: SmartRuleField = key.hasPrefix("virtual:") ? .virtualTag : .customField
            nodes.append(anyOf(values.sorted().map { rule(field, key: name, equals: $0) }))
        }
        for pivot in pivots where !pivot.value.isEmpty {
            nodes.append(metadata(pivot))
        }
        return nodes
    }

    private static func anyOf(_ nodes: [SmartRuleNode]) -> SmartRuleNode {
        nodes.count == 1 ? nodes[0] : .group(SmartRuleGroup(matchMode: .any, children: nodes))
    }

    private static func allOf(_ nodes: [SmartRuleNode]) -> SmartRuleNode {
        .group(SmartRuleGroup(matchMode: .all, children: nodes))
    }

    /// What the list of an own field or a virtual tag is called, for a key such as "virtual:decade".
    static func name(ofExtra key: String, virtualTags: [VirtualTagDefinition]) -> String {
        let field = String(key.split(separator: ":", maxSplits: 1).last ?? "")
        if key.hasPrefix("virtual:"), let tag = virtualTags.first(where: { $0.key == field }) { return tag.displayName }
        return field.isEmpty ? key : field
    }

    /// The word a list shows for a value. The app's own words, such as "(No Genre)" and "1970s", are translated.
    static func shownValue(_ value: String) -> String {
        if value.count == 5, value.hasSuffix("0s"), let decade = Int(value.dropLast()) { return decadeText(decade) }
        return value.hasPrefix("(") || ["Hi-Res", "CD Lossless", "Lossy"].contains(value) ? NSLocalizedString(value, comment: "") : value
    }

    /// `missing` is the row the Column Browser shows for songs without a value, such as "(No Genre)".
    private static func rule(
        _ field: SmartRuleField,
        key: String? = nil,
        equals value: String,
        missing: String = ""
    ) -> SmartRuleNode {
        let isMissing = value.isEmpty || value == missing
        return .predicate(SmartRulePredicate(
            field: field,
            fieldKey: key,
            op: isMissing ? .isEmpty : .equals,
            value: isMissing ? "" : value
        ))
    }

    /// The app shows the track artist when a song has no album artist, so the rule falls back the same way.
    private static func albumArtist(_ value: String, missing: String = "") -> SmartRuleNode {
        let fallback = allOf([rule(.albumArtist, equals: ""), rule(.artist, equals: value, missing: missing)])
        return value == missing ? fallback : anyOf([rule(.albumArtist, equals: value), fallback])
    }

    private static func column(
        _ field: BrowserPaneField,
        value: String,
        virtualTags: [VirtualTagDefinition]
    ) -> SmartRuleNode {
        switch field {
        case .genre: return rule(.genre, equals: value, missing: "(No Genre)")
        case .albumArtist: return albumArtist(value, missing: "(Unknown Artist)")
        case .artist: return rule(.artist, equals: value, missing: "(Unknown Artist)")
        case .album: return rule(.album, equals: value, missing: "(No Album)")
        case .composer: return rule(.composer, equals: value, missing: "(No Composer)")
        case .work: return rule(.work, equals: value, missing: "(No Work)")
        case .conductor: return rule(.conductor, equals: value, missing: "(No Conductor)")
        case .year: return rule(.year, equals: value, missing: "(Unknown Year)")
        case .decade:
            if let tag = virtualTags.first(where: { $0.key == "decade" }) {
                return rule(.virtualTag, key: tag.key, equals: value)
            }
            guard let start = Int(value.dropLast()) else { return rule(.year, equals: "") }
            return .predicate(SmartRulePredicate(field: .year, op: .between, value: "\(start)", secondaryValue: "\(start + 9)"))
        case .format: return rule(.format, equals: value)
        case .hiRes:
            let hiRes = SmartRulePredicate(field: .isHiRes, op: value == "Hi-Res" ? .isTrue : .isFalse)
            guard value != "Hi-Res" else { return .predicate(hiRes) }
            let lossless = SmartRulePredicate(field: .isLossless, op: value == "CD Lossless" ? .isTrue : .isFalse)
            return allOf([.predicate(hiRes), .predicate(lossless)])
        case .recordLabel: return rule(.recordLabel, equals: value, missing: "(No Label)")
        case .source: return rule(.sourceName, equals: value, missing: "(Unassigned)")
        }
    }

    private static func metadata(_ pivot: MetadataPivotFilter) -> SmartRuleNode {
        switch pivot.field {
        case .artist: return rule(.artist, equals: pivot.value)
        case .albumArtist: return albumArtist(pivot.value)
        case .album: return rule(.album, equals: pivot.value)
        case .genre: return rule(.genre, equals: pivot.value)
        case .composer: return rule(.composer, equals: pivot.value)
        case .year: return rule(.year, equals: pivot.value)
        case .recordLabel: return rule(.recordLabel, equals: pivot.value)
        case .grouping: return rule(.grouping, equals: pivot.value)
        }
    }
}

public struct ToastNotification: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String?
    public var isError: Bool
    public var actionTitle: String?
    public var symbol: String?

    /// The message bar puts a button to the settings beside it.
    static let turnOnTagWriting = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String? = nil,
        isError: Bool = false,
        actionTitle: String? = nil,
        symbol: String? = nil
    ) {
        self.symbol = symbol
        self.id = id
        self.title = title
        self.detail = detail
        self.isError = isError
        self.actionTitle = actionTitle
    }
}

public struct CommandPaletteItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var category: String
    public var systemImage: String
    public var shortcutHint: String?

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        category: String,
        systemImage: String,
        shortcutHint: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.systemImage = systemImage
        self.shortcutHint = shortcutHint
    }
}

public enum StartingViewChoice: String, CaseIterable, Sendable, Hashable, Identifiable {
    case albums
    case songs

    public var id: String { rawValue }
}

public struct ScanStreamingConfiguration: Sendable, Equatable {
    public var firstBatchSize: Int
    public var subsequentBatchSize: Int
    public var uiRefreshThrottleSeconds: TimeInterval

    public init(
        firstBatchSize: Int = 24,
        subsequentBatchSize: Int = 200,
        uiRefreshThrottleSeconds: TimeInterval = 0.9
    ) {
        self.firstBatchSize = max(1, firstBatchSize)
        self.subsequentBatchSize = max(1, subsequentBatchSize)
        self.uiRefreshThrottleSeconds = max(0, uiRefreshThrottleSeconds)
    }

    public static let standard = ScanStreamingConfiguration()
}

public enum ActiveSheet: Identifiable, Equatable {
    case onboarding
    case startingViewPicker
    case smartPlaylistEditor(SmartPlaylist?)
    case newManualPlaylist
    case newPlaylistFolder
    case addSource
    case autoTagTracks([UUID])
    case saveLayout
    case reportBug
    case spectrogram(Track)
    case importWizard(step: ImportWizardStep, source: ImportSourceKind, fileURL: URL?)
    case yearInReviewExport(report: YearInReviewReport)

    public var id: String {
        switch self {
        case .onboarding: return "onboarding"
        case .startingViewPicker: return "starting-view-picker"
        case .smartPlaylistEditor(let sp): return "smart-\(sp?.id.uuidString ?? "new")"
        case .newManualPlaylist: return "new-playlist"
        case .newPlaylistFolder: return "new-folder"
        case .addSource: return "add-source"
        case .autoTagTracks(let ids): return "autotag-\(ids.count)"
        case .saveLayout: return "save-layout"
        case .reportBug: return "report-bug"
        case .spectrogram(let track): return "spectrogram-\(track.id.uuidString)"
        case .importWizard(let step, let source, _): return "import-wizard-\(source.rawValue)-\(step.rawValue)"
        case .yearInReviewExport(let report): return "yir-export-\(report.year)"
        }
    }
}
