import Foundation

// MARK: - Wave 1: Transport Placement, Tabbed Panels, Metadata Templates, Browser Modes, Fonts, Inheritance & Docking

public enum StudioTransportPlacement: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case bottom
    case top

    public var id: String { rawValue }
    public var isStudioPass: Bool { false }
    public var displayName: String { self == .bottom ? String(localized: "Bottom") : String(localized: "Top") }
    public var systemImage: String { self == .bottom ? "dock.arrow.down.rectangle" : "dock.arrow.up.rectangle" }
}

/// Individual tab hosted inside a right-panel slot (1 tab = classic single pane; 2+ tabs = compact tabbed strip).
public struct StudioRightPanelTab: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var content: StudioRightPanelModule
    public var source: StudioPanelSource

    public init(id: UUID = UUID(), content: StudioRightPanelModule, source: StudioPanelSource = .playing) {
        self.id = id
        self.content = content
        self.source = Self.canonicalSource(for: content, requested: source)
    }

    public static func canonicalSource(for content: StudioRightPanelModule, requested: StudioPanelSource) -> StudioPanelSource {
        switch content {
        case .upNext, .meters: return .playing
        case .inspector: return .selection
        case .artwork, .trackInfo, .liveLyrics: return requested
        }
    }
}

public enum StudioBrowserPresentation: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case text
    case thumbnails

    public var id: String { rawValue }
    public var isStudioPass: Bool { false }
    public var displayName: String { self == .text ? String(localized: "Text") : String(localized: "Thumbnails") }
}

public enum StudioThumbnailSize: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case small
    case medium
    case large

    public var id: String { rawValue }
    public var points: Double {
        switch self {
        case .small: return 40.0
        case .medium: return 56.0
        case .large: return 72.0
        }
    }

    public var displayName: String {
        switch self {
        case .small: return String(localized: "Small (40 pt)")
        case .medium: return String(localized: "Medium (56 pt)")
        case .large: return String(localized: "Large (72 pt)")
        }
    }
}

public enum StudioTransportTemplatePreset: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case audiophile
    case classical
    case minimal
    case custom

    public var id: String { rawValue }
    public var isStudioPass: Bool { false }

    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .audiophile: return String(localized: "Audiophile")
        case .classical: return String(localized: "Classical")
        case .minimal: return String(localized: "Minimal")
        case .custom: return String(localized: "Custom")
        }
    }
}

/// Bounded safe metadata token for the transport deck's two-line header.
/// Rejects arbitrary scripts/expressions and cleans missing separators automatically.
public enum StudioTransportToken: Codable, Sendable, Hashable, Identifiable {
    case title
    case artist
    case album
    case albumArtist
    case year
    case genre
    case composer
    case work
    case movement
    case conductor
    case format
    case sampleRate
    case bitDepth
    case dynamicRange
    case bpm
    case musicalKey
    case grouping
    case playCount
    case rating
    case customField(String)
    case virtualTag(String)
    case separator(String)

    public var id: String {
        switch self {
        case .title: return "title"
        case .artist: return "artist"
        case .album: return "album"
        case .albumArtist: return "albumArtist"
        case .year: return "year"
        case .genre: return "genre"
        case .composer: return "composer"
        case .work: return "work"
        case .movement: return "movement"
        case .conductor: return "conductor"
        case .format: return "format"
        case .sampleRate: return "sampleRate"
        case .bitDepth: return "bitDepth"
        case .dynamicRange: return "dynamicRange"
        case .bpm: return "bpm"
        case .musicalKey: return "musicalKey"
        case .grouping: return "grouping"
        case .playCount: return "playCount"
        case .rating: return "rating"
        case .customField(let key): return "custom:\(key)"
        case .virtualTag(let key): return "virtual:\(key)"
        case .separator(let text): return "sep:\(text)"
        }
    }

    public var displayName: String {
        switch self {
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .year: return String(localized: "Year")
        case .genre: return String(localized: "Genre")
        case .composer: return String(localized: "Composer")
        case .work: return String(localized: "Work")
        case .movement: return String(localized: "Movement")
        case .conductor: return String(localized: "Conductor")
        case .format: return String(localized: "Format")
        case .sampleRate: return String(localized: "Sample Rate")
        case .bitDepth: return String(localized: "Bit Depth")
        case .dynamicRange: return String(localized: "DR Score")
        case .bpm: return String(localized: "BPM")
        case .musicalKey: return String(localized: "Key")
        case .grouping: return String(localized: "Grouping")
        case .playCount: return String(localized: "Play Count")
        case .rating: return String(localized: "Rating")
        case .customField(let key): return String(localized: "Custom: \(key)")
        case .virtualTag(let key): return String(localized: "Virtual: \(key)")
        case .separator(let text): return String(localized: "Separator (\(text))")
        }
    }

    public var isTechnicalField: Bool {
        switch self {
        case .format, .sampleRate, .bitDepth, .dynamicRange: return true
        default: return false
        }
    }

    public var isSeparator: Bool {
        if case .separator = self { return true }
        return false
    }

    public static var standardFieldCatalog: [StudioTransportToken] {
        [
            .title, .artist, .album, .albumArtist, .year, .genre,
            .composer, .work, .movement, .conductor,
            .format, .sampleRate, .bitDepth, .dynamicRange,
            .bpm, .musicalKey, .grouping, .playCount, .rating
        ]
    }
}

public struct ResolvedTransportMetadata: Sendable, Equatable {
    public let line1: String
    public let line2: String
    public let includesTechnicalBadge: Bool
}

/// Two-line transport metadata configuration with curated presets and bounded custom token lists.
public struct StudioTransportMetadataTemplate: Codable, Sendable, Hashable {
    public static let maxTokensPerLine = 8

    public var preset: StudioTransportTemplatePreset
    public var line1Tokens: [StudioTransportToken]
    public var line2Tokens: [StudioTransportToken]

    public static let `default` = StudioTransportMetadataTemplate.forPreset(.standard)

    public init(
        preset: StudioTransportTemplatePreset = .standard,
        line1Tokens: [StudioTransportToken]? = nil,
        line2Tokens: [StudioTransportToken]? = nil
    ) {
        self.preset = preset
        let fallback = Self.defaultTokens(for: preset)
        self.line1Tokens = Self.sanitized(line1Tokens ?? fallback.line1)
        self.line2Tokens = Self.sanitized(line2Tokens ?? fallback.line2)
    }

    private enum CodingKeys: String, CodingKey {
        case preset, line1Tokens, line2Tokens
    }

    /// Preserves raw decoded arrays so `validate()` can strictly reject oversized or malformed imported templates.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = try c.decodeIfPresent(StudioTransportTemplatePreset.self, forKey: .preset) ?? .standard
        let fallback = Self.defaultTokens(for: decodedPreset)
        self.preset = decodedPreset
        self.line1Tokens = try c.decodeIfPresent([StudioTransportToken].self, forKey: .line1Tokens) ?? fallback.line1
        self.line2Tokens = try c.decodeIfPresent([StudioTransportToken].self, forKey: .line2Tokens) ?? fallback.line2
    }

    /// Shared validation predicate for custom metadata field keys (used by both document validation and Studio UI).
    public static func isValidCustomFieldKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "${}<>;`")
        return !trimmed.isEmpty
            && trimmed.count <= 48
            && trimmed.rangeOfCharacter(from: forbidden) == nil
    }

    public func validate() throws {
        func checkLine(_ tokens: [StudioTransportToken], field: String) throws {
            guard tokens.count <= Self.maxTokensPerLine else {
                throw StudioDocumentError.invalidField(field: field, reason: String(localized: "At most \(Self.maxTokensPerLine) tokens allowed per line."))
            }
            for token in tokens {
                switch token {
                case .customField(let key):
                    guard Self.isValidCustomFieldKey(key) else {
                        throw StudioDocumentError.invalidField(field: field, reason: String(localized: "Invalid custom field key '\(key)'."))
                    }
                case .virtualTag(let key):
                    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed.count <= 48 else {
                        throw StudioDocumentError.invalidField(field: field, reason: String(localized: "Invalid virtual tag key '\(key)'."))
                    }
                case .separator(let raw):
                    guard !raw.isEmpty, raw.count <= 4, Self.allowedSeparators.contains(raw) else {
                        throw StudioDocumentError.invalidField(field: field, reason: String(localized: "Unsupported separator '\(raw)'."))
                    }
                default:
                    break
                }
            }
        }
        try checkLine(line1Tokens, field: "transportMetadata.line1Tokens")
        try checkLine(line2Tokens, field: "transportMetadata.line2Tokens")
    }

    public static let allowedSeparators: Set<String> = [" · ", " - ", " / ", " | ", ", ", " "]

    public static func forPreset(_ preset: StudioTransportTemplatePreset) -> StudioTransportMetadataTemplate {
        let pair = defaultTokens(for: preset)
        return StudioTransportMetadataTemplate(preset: preset, line1Tokens: pair.line1, line2Tokens: pair.line2)
    }

    public static func defaultTokens(for preset: StudioTransportTemplatePreset) -> (line1: [StudioTransportToken], line2: [StudioTransportToken]) {
        switch preset {
        case .standard:
            return ([.title], [.artist, .album])
        case .audiophile:
            return ([.title], [.artist, .format, .bitDepth, .sampleRate, .dynamicRange])
        case .classical:
            return ([.work, .movement], [.composer, .conductor])
        case .minimal:
            return ([.title], [.artist])
        case .custom:
            return ([.title], [.artist, .album])
        }
    }

    public static func sanitized(_ tokens: [StudioTransportToken]) -> [StudioTransportToken] {
        Array(tokens.prefix(maxTokensPerLine)).compactMap { token in
            switch token {
            case .customField(let key):
                let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty || clean.count > 48 ? nil : .customField(clean)
            case .virtualTag(let key):
                let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty || clean.count > 48 ? nil : .virtualTag(clean)
            case .separator(let raw):
                let clean = String(raw.prefix(4))
                return clean.isEmpty ? nil : .separator(clean)
            default:
                return token
            }
        }
    }

    public var isStudioPass: Bool {
        preset != .standard
            || line1Tokens != Self.defaultTokens(for: .standard).line1
            || line2Tokens != Self.defaultTokens(for: .standard).line2
    }

    /// Evaluates both lines once per track/template change (never on playback progress ticks).
    public func resolve(for track: Track, virtualTags: [VirtualTagDefinition] = []) -> ResolvedTransportMetadata {
        let activeLine1 = preset == .custom ? line1Tokens : Self.defaultTokens(for: preset).line1
        let activeLine2 = preset == .custom ? line2Tokens : Self.defaultTokens(for: preset).line2
        let resolvedLine1 = renderLine(activeLine1, track: track, virtualTags: virtualTags)
        let resolvedLine2 = renderLine(activeLine2, track: track, virtualTags: virtualTags)
        let finalLine1 = resolvedLine1.isEmpty ? track.displayTitle : resolvedLine1
        let includesTech = (activeLine1 + activeLine2).contains(where: \.isTechnicalField)
        return ResolvedTransportMetadata(
            line1: finalLine1,
            line2: resolvedLine2,
            includesTechnicalBadge: includesTech
        )
    }

    private func renderLine(_ tokens: [StudioTransportToken], track: Track, virtualTags: [VirtualTagDefinition]) -> String {
        var segments: [(value: String, explicitSeparatorBefore: String?)] = []
        var pendingSeparator: String?
        for token in tokens {
            if case .separator(let sep) = token {
                pendingSeparator = sep
                continue
            }
            let val = value(for: token, track: track, virtualTags: virtualTags)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else {
                pendingSeparator = nil
                continue
            }
            segments.append((val, pendingSeparator))
            pendingSeparator = nil
        }
        guard !segments.isEmpty else { return "" }
        var out = segments[0].value
        for seg in segments.dropFirst() {
            let sep = seg.explicitSeparatorBefore ?? " · "
            out += sep + seg.value
        }
        return out
    }

    private func value(for token: StudioTransportToken, track: Track, virtualTags: [VirtualTagDefinition]) -> String {
        switch token {
        case .title: return track.displayTitle
        case .artist: return track.artistDisplay
        case .album: return track.album
        case .albumArtist: return track.albumArtistDisplay
        case .year: return track.year.map(String.init) ?? ""
        case .genre: return track.genreDisplay
        case .composer: return track.composerDisplay
        case .work: return track.work ?? ""
        case .movement: return track.movement ?? ""
        case .conductor: return track.conductorDisplay
        case .format: return track.format.displayName
        case .sampleRate:
            guard track.sampleRate > 0 else { return "" }
            if track.sampleRate >= 1_000_000 {
                return String(format: "%.1f MHz", Double(track.sampleRate) / 1_000_000.0)
            }
            let khz = Double(track.sampleRate) / 1000.0
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        case .bitDepth:
            return track.storedBitDepth.map { "\($0)-bit" } ?? ""
        case .dynamicRange:
            return track.dynamicRangeDR.map { "DR\($0)" } ?? ""
        case .bpm:
            return track.bpm.map { "\($0) BPM" } ?? ""
        case .musicalKey:
            return track.musicalKey ?? ""
        case .grouping:
            return track.grouping ?? ""
        case .playCount:
            return track.playCount > 0 ? "\(track.playCount) plays" : ""
        case .rating:
            guard track.rating > 0 else { return "" }
            let stars = Double(track.rating) / 20.0
            return stars.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(stars))★" : String(format: "%.1f★", stars)
        case .customField(let key):
            return track.customFields[key]?.joined(separator: ", ") ?? ""
        case .virtualTag(let key):
            guard let def = virtualTags.first(where: { $0.key == key }) else { return "" }
            return VirtualTagEngine.shared.evaluate(definition: def, for: track)
        case .separator:
            return ""
        }
    }
}

// MARK: - Installed Custom Fonts

public enum StudioFontWeightChoice: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case regular
    case medium
    case semibold
    case bold

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .regular: return String(localized: "Regular")
        case .medium: return String(localized: "Medium")
        case .semibold: return String(localized: "Semibold")
        case .bold: return String(localized: "Bold")
        }
    }
}

public struct StudioFontRoleSpec: Codable, Sendable, Hashable {
    /// `nil` means System Default (uses the skin's curated typography style).
    public var familyName: String?
    public var weight: StudioFontWeightChoice

    public static let systemDefault = StudioFontRoleSpec(familyName: nil, weight: .regular)

    public init(familyName: String? = nil, weight: StudioFontWeightChoice = .regular) {
        let trimmed = familyName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.familyName = (trimmed?.isEmpty == false) ? String(trimmed!.prefix(80)) : nil
        self.weight = weight
    }

    public var isCustom: Bool {
        familyName != nil
    }
}

public struct StudioCustomFonts: Codable, Sendable, Hashable {
    public var headings: StudioFontRoleSpec
    public var body: StudioFontRoleSpec
    public var technical: StudioFontRoleSpec

    public static let `default` = StudioCustomFonts()

    public init(
        headings: StudioFontRoleSpec = .init(familyName: nil, weight: .semibold),
        body: StudioFontRoleSpec = .init(familyName: nil, weight: .regular),
        technical: StudioFontRoleSpec = .init(familyName: nil, weight: .regular)
    ) {
        self.headings = headings
        self.body = body
        self.technical = technical
    }

    public var isCustom: Bool {
        headings.isCustom || body.isCustom || technical.isCustom
    }
}

// MARK: - Parent Theme Inheritance & Sparse Token Overrides

public struct StudioThemeColorOverrideSet: Codable, Sendable, Hashable {
    public var canvasHex: String?
    public var surfaceHex: String?
    public var sidebarHex: String?
    public var accentHex: String?

    public static let empty = StudioThemeColorOverrideSet()

    public init(
        canvasHex: String? = nil,
        surfaceHex: String? = nil,
        sidebarHex: String? = nil,
        accentHex: String? = nil
    ) {
        self.canvasHex = Self.normalizeHex(canvasHex)
        self.surfaceHex = Self.normalizeHex(surfaceHex)
        self.sidebarHex = Self.normalizeHex(sidebarHex)
        self.accentHex = Self.normalizeHex(accentHex)
    }

    private static func normalizeHex(_ raw: String?) -> String? {
        guard let raw, let parsed = StudioSRGB(hex: raw) else { return nil }
        return parsed.hexString
    }

    public var isEmpty: Bool {
        canvasHex == nil && surfaceHex == nil && sidebarHex == nil && accentHex == nil
    }

    public var overrideCount: Int {
        [canvasHex, surfaceHex, sidebarHex, accentHex].compactMap { $0 }.count
    }
}

public struct StudioThemeInheritanceOverrides: Codable, Sendable, Hashable {
    public var light: StudioThemeColorOverrideSet
    public var dark: StudioThemeColorOverrideSet

    public static let empty = StudioThemeInheritanceOverrides()

    public init(
        light: StudioThemeColorOverrideSet = .empty,
        dark: StudioThemeColorOverrideSet = .empty
    ) {
        self.light = light
        self.dark = dark
    }

    public var isEmpty: Bool { light.isEmpty && dark.isEmpty }
    public var totalOverrideCount: Int { light.overrideCount + dark.overrideCount }

    public func overrides(isDark: Bool) -> StudioThemeColorOverrideSet {
        isDark ? dark : light
    }
}

// MARK: - Secondary Player Modes

public enum StudioMiniPlayerDock: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case floating
    case topEdge
    case bottomEdge

    public var id: String { rawValue }
    /// Screen-edge docking is a functional window-ergonomics control and always free.
    public var isStudioPass: Bool { false }

    public var displayName: String {
        switch self {
        case .floating: return String(localized: "Floating")
        case .topEdge: return String(localized: "Top Edge")
        case .bottomEdge: return String(localized: "Bottom Edge")
        }
    }
}

public enum StudioTheaterPresentation: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case window
    case workspaceTab

    public var id: String { rawValue }
    public var isStudioPass: Bool { self == .workspaceTab }

    public var displayName: String {
        switch self {
        case .window: return String(localized: "Full Window")
        case .workspaceTab: return String(localized: "Workspace Tab")
        }
    }
}
