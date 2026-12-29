import Foundation

public enum PortableBundleError: Error, LocalizedError, Sendable, Equatable {
    case payloadTooLarge(maxBytes: Int)
    case invalidKind(expected: String, actual: String)
    case unsupportedSchemaVersion(Int)
    case invalidTheme(String)
    case tooManyItems(field: String, max: Int)

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge(let maxBytes):
            return String(localized: "File exceeds the maximum allowed size (\(maxBytes / 1024) KiB).")
        case .invalidKind(let expected, let actual):
            return String(localized: "Unrecognized file format (expected \(expected), found \(actual)).")
        case .unsupportedSchemaVersion(let v):
            return String(localized: "This file requires a newer version of SonoKeep (schema v\(v)).")
        case .invalidTheme(let reason):
            return String(localized: "Invalid theme specification: \(reason)")
        case .tooManyItems(let field, let max):
            return String(localized: "File contains too many \(field) entries (maximum \(max)).")
        }
    }
}

/// Summary of what was restored when importing a `.sksetup` Portable Workstation Setup bundle.
public struct PortableSetupImportSummary: Sendable, Equatable {
    public let layoutsImported: Int
    public let smartPlaylistsImported: Int
    public let virtualTagsImported: Int
    public let shortcutsRestored: Int
    public let appliedStudioAppearance: Bool

    public init(
        layoutsImported: Int,
        smartPlaylistsImported: Int,
        virtualTagsImported: Int,
        shortcutsRestored: Int,
        appliedStudioAppearance: Bool
    ) {
        self.layoutsImported = layoutsImported
        self.smartPlaylistsImported = smartPlaylistsImported
        self.virtualTagsImported = virtualTagsImported
        self.shortcutsRestored = shortcutsRestored
        self.appliedStudioAppearance = appliedStudioAppearance
    }
}

/// Single-file portable workstation setup (`.sksetup`) capturing Studio themes, panel layouts,
/// smart playlists, virtual tags, keyboard shortcuts, Auto-DJ rules, and workspace ergonomics.
/// Deliberately excludes all API tokens, credentials, and private filesystem paths so it is safe to back up or share.
public struct PortableSetupBundle: Codable, Sendable, Hashable {
    public static let kindIdentifier = "sonokeepsetup"
    public static let currentSchemaVersion = 1
    public static let maxBytes = 4 * 1024 * 1024
    public static let maxLayouts = 500
    public static let maxSmartPlaylists = 500
    public static let maxVirtualTags = 200
    public static let maxShortcuts = 500
    public static let maxWeightedMixPresets = 100
    public static let maxWeightedMixSources = 50
    public static let maxColumnsPerLayout = 512
    public static let maxSmartRuleNestingDepth = 32

    public var kind: String
    public var schemaVersion: Int
    public var appVersion: String
    public var exportedAt: Date
    public var themeDocument: StudioThemeDocument
    public var studioAppearance: StudioAppearancePreferences
    public var savedLayouts: [WorkspaceLayout]
    public var smartPlaylists: [SmartPlaylist]
    public var virtualTags: [VirtualTagDefinition]
    public var shortcutAssignments: [String: ShortcutAssignment]
    public var autoDJRules: AutoDJRules
    public var weightedMixPresets: [WeightedMixPreset]
    public var sidebarConfig: SidebarCustomization
    public var workspaceComplexityMode: WorkspaceComplexityPreset
    public var dockProgressBadgeEnabled: Bool
    public var quickPeekHUDEnabled: Bool
    public var pauseOnOutputDeviceDisconnect: Bool
    // Missing in files written before version 1.1; an import leaves these settings alone then.
    public var textSize: SKTextSize?
    public var rowDensity: SKRowDensity?
    public var artworkFrame: StudioArtworkFrameStyle?
    public var studioListening: StudioListeningPreferences?

    public init(
        appVersion: String = "1.1.0",
        exportedAt: Date = Date(),
        themeDocument: StudioThemeDocument,
        studioAppearance: StudioAppearancePreferences,
        savedLayouts: [WorkspaceLayout],
        smartPlaylists: [SmartPlaylist],
        virtualTags: [VirtualTagDefinition],
        shortcutAssignments: [String: ShortcutAssignment],
        autoDJRules: AutoDJRules,
        weightedMixPresets: [WeightedMixPreset],
        sidebarConfig: SidebarCustomization,
        workspaceComplexityMode: WorkspaceComplexityPreset,
        dockProgressBadgeEnabled: Bool,
        quickPeekHUDEnabled: Bool,
        pauseOnOutputDeviceDisconnect: Bool,
        textSize: SKTextSize? = nil,
        rowDensity: SKRowDensity? = nil,
        artworkFrame: StudioArtworkFrameStyle? = nil,
        studioListening: StudioListeningPreferences? = nil
    ) {
        self.kind = Self.kindIdentifier
        self.schemaVersion = Self.currentSchemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.themeDocument = themeDocument
        self.studioAppearance = studioAppearance
        self.savedLayouts = savedLayouts
        self.smartPlaylists = smartPlaylists
        self.virtualTags = virtualTags
        self.shortcutAssignments = shortcutAssignments
        self.autoDJRules = autoDJRules
        self.weightedMixPresets = weightedMixPresets
        self.sidebarConfig = sidebarConfig
        self.workspaceComplexityMode = workspaceComplexityMode
        self.dockProgressBadgeEnabled = dockProgressBadgeEnabled
        self.quickPeekHUDEnabled = quickPeekHUDEnabled
        self.pauseOnOutputDeviceDisconnect = pauseOnOutputDeviceDisconnect
        self.textSize = textSize
        self.rowDensity = rowDensity
        self.artworkFrame = artworkFrame
        self.studioListening = studioListening
    }

    public func validate() throws {
        guard kind == Self.kindIdentifier else {
            throw PortableBundleError.invalidKind(expected: Self.kindIdentifier, actual: kind)
        }
        guard schemaVersion >= 1 && schemaVersion <= Self.currentSchemaVersion else {
            throw PortableBundleError.unsupportedSchemaVersion(schemaVersion)
        }
        do {
            try themeDocument.validate()
        } catch {
            throw PortableBundleError.invalidTheme(error.localizedDescription)
        }
        guard savedLayouts.count <= Self.maxLayouts else {
            throw PortableBundleError.tooManyItems(field: String(localized: "workspace layouts"), max: Self.maxLayouts)
        }
        guard smartPlaylists.count <= Self.maxSmartPlaylists else {
            throw PortableBundleError.tooManyItems(field: String(localized: "smart playlists"), max: Self.maxSmartPlaylists)
        }
        guard virtualTags.count <= Self.maxVirtualTags else {
            throw PortableBundleError.tooManyItems(field: String(localized: "virtual tags"), max: Self.maxVirtualTags)
        }
        guard shortcutAssignments.count <= Self.maxShortcuts else {
            throw PortableBundleError.tooManyItems(field: String(localized: "Shortcuts"), max: Self.maxShortcuts)
        }
        guard weightedMixPresets.count <= Self.maxWeightedMixPresets else {
            throw PortableBundleError.tooManyItems(field: String(localized: "Weighted Mixer"), max: Self.maxWeightedMixPresets)
        }
    }

    /// Repairs or drops individual odd/corrupt sub-items without refusing a user's backup.
    public func sanitized() -> PortableSetupBundle {
        var copy = self
        copy.studioAppearance = Self.sanitizeAppearance(studioAppearance)

        var seenLayoutIDs = Set<UUID>()
        copy.savedLayouts = savedLayouts.compactMap { layout in
            guard seenLayoutIDs.insert(layout.id).inserted else { return nil }
            return Self.sanitizeLayout(layout)
        }

        var seenSmartIDs = Set<UUID>()
        copy.smartPlaylists = smartPlaylists.compactMap { playlist in
            guard seenSmartIDs.insert(playlist.id).inserted else { return nil }
            var cleaned = playlist
            cleaned.rootGroup = Self.sanitizeSmartRuleGroup(playlist.rootGroup, depth: 0)
            return cleaned
        }

        var seenVirtualTagIDs = Set<UUID>()
        copy.virtualTags = virtualTags.filter { tag in
            guard seenVirtualTagIDs.insert(tag.id).inserted else { return false }
            return !tag.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var seenMixIDs = Set<UUID>()
        copy.weightedMixPresets = weightedMixPresets.compactMap { preset in
            guard seenMixIDs.insert(preset.id).inserted else { return nil }
            var cleaned = preset
            if cleaned.sources.count > Self.maxWeightedMixSources {
                cleaned.sources = Array(cleaned.sources.prefix(Self.maxWeightedMixSources))
            }
            return cleaned
        }
        return copy
    }

    private static func sanitizeAppearance(_ appearance: StudioAppearancePreferences) -> StudioAppearancePreferences {
        var cleaned = appearance
        if case .custom(let hex) = cleaned.accentSource, StudioSRGB(hex: hex) == nil {
            cleaned.accentSource = .system
        }
        func sanitizeOverrideSet(_ set: inout StudioThemeColorOverrideSet) {
            if let hex = set.canvasHex, StudioSRGB(hex: hex) == nil { set.canvasHex = nil }
            if let hex = set.surfaceHex, StudioSRGB(hex: hex) == nil { set.surfaceHex = nil }
            if let hex = set.sidebarHex, StudioSRGB(hex: hex) == nil { set.sidebarHex = nil }
            if let hex = set.accentHex, StudioSRGB(hex: hex) == nil { set.accentHex = nil }
        }
        sanitizeOverrideSet(&cleaned.themeOverrides.light)
        sanitizeOverrideSet(&cleaned.themeOverrides.dark)
        return cleaned
    }

    private static func sanitizeLayout(_ layout: WorkspaceLayout) -> WorkspaceLayout {
        var cleaned = layout
        var seenCols = Set<String>()
        var sanitizedColumns: [TableColumnConfig] = []
        for var col in layout.columns {
            guard !col.id.isEmpty, seenCols.insert(col.id).inserted else { continue }
            col.width = col.width.isFinite ? min(max(col.width, 24), 1200) : 110
            sanitizedColumns.append(col)
        }
        if sanitizedColumns.count > Self.maxColumnsPerLayout {
            var remainingHidden = max(0, Self.maxColumnsPerLayout - sanitizedColumns.filter(\.isVisible).count)
            var keptVisible = 0
            sanitizedColumns = sanitizedColumns.filter { col in
                if col.isVisible {
                    guard keptVisible < Self.maxColumnsPerLayout else { return false }
                    keptVisible += 1
                    return true
                } else {
                    guard remainingHidden > 0 else { return false }
                    remainingHidden -= 1
                    return true
                }
            }
        }
        cleaned.columns = sanitizedColumns

        if var ext = layout.studioExtensions {
            ext.browserFacetKeys = StudioWorkspaceExtensions.normalizedFacets(ext.browserFacetKeys)
            ext.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(ext.rightPanelSlots)
            ext.pinnedToolbarCommands = StudioWorkspaceExtensions.normalizedToolbarCommands(ext.pinnedToolbarCommands)
            ext.rightPanelSplitFraction = ext.rightPanelSplitFraction.isFinite
                ? min(max(ext.rightPanelSplitFraction, 0.25), 0.75)
                : 0.44
            ext.albumCoverZoomPoints = ext.albumCoverZoomPoints.isFinite
                ? min(max(ext.albumCoverZoomPoints, 96.0), 320.0)
                : 160.0
            if ext.albumCaptionTemplate.detailTokens.count > 3 {
                ext.albumCaptionTemplate.detailTokens = Array(ext.albumCaptionTemplate.detailTokens.prefix(3))
            }
            ext.transportMetadata = sanitizeTransportMetadata(ext.transportMetadata)
            cleaned.studioExtensions = ext
        }
        return cleaned
    }

    private static func sanitizeTransportMetadata(_ template: StudioTransportMetadataTemplate) -> StudioTransportMetadataTemplate {
        func sanitizeLine(_ tokens: [StudioTransportToken]) -> [StudioTransportToken] {
            var result: [StudioTransportToken] = []
            for token in tokens {
                guard result.count < StudioTransportMetadataTemplate.maxTokensPerLine else { break }
                switch token {
                case .customField(let key):
                    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if StudioTransportMetadataTemplate.isValidCustomFieldKey(trimmed) {
                        result.append(.customField(trimmed))
                    }
                case .virtualTag(let key):
                    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        result.append(.virtualTag(trimmed))
                    }
                case .separator(let raw):
                    if StudioTransportMetadataTemplate.allowedSeparators.contains(raw) {
                        result.append(.separator(raw))
                    }
                default:
                    result.append(token)
                }
            }
            return result
        }
        var cleaned = template
        cleaned.line1Tokens = sanitizeLine(template.line1Tokens)
        cleaned.line2Tokens = sanitizeLine(template.line2Tokens)
        return cleaned
    }

    private static func sanitizeSmartRuleGroup(_ group: SmartRuleGroup, depth: Int) -> SmartRuleGroup {
        var cleaned = group
        if depth >= maxSmartRuleNestingDepth {
            cleaned.children = group.children.filter {
                if case .predicate = $0 { return true }
                return false
            }
            return cleaned
        }
        cleaned.children = group.children.map { child in
            switch child {
            case .predicate:
                return child
            case .group(let nested):
                return .group(sanitizeSmartRuleGroup(nested, depth: depth + 1))
            }
        }
        return cleaned
    }

    public func encodeJSON() throws -> Data {
        try validate()
        let cleaned = sanitized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(cleaned)
    }

    internal static func validateJSONTextBytes(_ data: Data) throws {
        guard String(data: data, encoding: .utf8) != nil else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Portable setup file is not valid UTF-8 JSON.")
            )
        }
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                } else if byte < 0x20 {
                    throw DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "JSON string contains an unescaped control character.")
                    )
                }
            } else if byte == 0x22 {
                inString = true
            } else if byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: [], debugDescription: "JSON contains an illegal control character.")
                )
            }
        }
        guard !inString else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Unterminated JSON string.")
            )
        }
        // Validate escapes, \uXXXX hex sequences, surrogates, and structure before JSONDecoder
        // (works around a Swift 6 FoundationEssentials JSONDecoder crash on malformed object keys).
        _ = try JSONSerialization.jsonObject(with: data, options: [])
    }

    public static func decodeJSON(_ data: Data) throws -> PortableSetupBundle {
        guard data.count <= Self.maxBytes else {
            throw PortableBundleError.payloadTooLarge(maxBytes: Self.maxBytes)
        }
        try validateJSONTextBytes(data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(PortableSetupBundle.self, from: data)
        try bundle.validate()
        return bundle.sanitized()
    }
}

/// Community-shareable `.sktheme` skin package wrapping a validated `StudioThemeDocument`
/// with optional author credit and description notes for GitHub Discussions / Reddit sharing.
public struct ShareableSkinBundle: Codable, Sendable, Hashable {
    public static let kindIdentifier = "sonokeepskin"
    public static let currentSchemaVersion = 1
    public static let maxBytes = 256 * 1024

    public var kind: String
    public var schemaVersion: Int
    public var exportedAt: Date
    public var author: String?
    public var description: String?
    public var theme: StudioThemeDocument

    public init(
        theme: StudioThemeDocument,
        author: String? = nil,
        description: String? = nil,
        exportedAt: Date = Date()
    ) {
        self.kind = Self.kindIdentifier
        self.schemaVersion = Self.currentSchemaVersion
        self.exportedAt = exportedAt
        self.author = author.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        self.description = description.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280)) }
        self.theme = theme
    }

    private enum CodingKeys: String, CodingKey {
        case kind, schemaVersion, exportedAt, author, description, theme
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decode(String.self, forKey: .kind)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        self.author = try c.decodeIfPresent(String.self, forKey: .author).map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        }
        self.description = try c.decodeIfPresent(String.self, forKey: .description).map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
        }
        self.theme = try c.decode(StudioThemeDocument.self, forKey: .theme)
    }

    public func validate() throws {
        guard kind == Self.kindIdentifier else {
            throw PortableBundleError.invalidKind(expected: Self.kindIdentifier, actual: kind)
        }
        guard schemaVersion >= 1 && schemaVersion <= Self.currentSchemaVersion else {
            throw PortableBundleError.unsupportedSchemaVersion(schemaVersion)
        }
        do {
            try theme.validate()
        } catch {
            throw PortableBundleError.invalidTheme(error.localizedDescription)
        }
    }

    public func encodeJSON() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Accepts either a full `ShareableSkinBundle` (`.sktheme`) or a raw legacy `StudioThemeDocument` JSON.
    public static func decodeJSON(_ data: Data) throws -> ShareableSkinBundle {
        guard data.count <= Self.maxBytes else {
            throw PortableBundleError.payloadTooLarge(maxBytes: Self.maxBytes)
        }
        try PortableSetupBundle.validateJSONTextBytes(data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let bundle = try? decoder.decode(ShareableSkinBundle.self, from: data) {
            try bundle.validate()
            return bundle
        }
        let rawTheme = try decoder.decode(StudioThemeDocument.self, from: data)
        let wrapped = ShareableSkinBundle(theme: rawTheme)
        try wrapped.validate()
        return wrapped
    }
}
