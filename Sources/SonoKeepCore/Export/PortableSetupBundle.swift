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
        try Self.validateAppearance(studioAppearance)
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
            throw PortableBundleError.tooManyItems(field: "shortcuts", max: Self.maxShortcuts)
        }
        guard weightedMixPresets.count <= Self.maxWeightedMixPresets else {
            throw PortableBundleError.tooManyItems(field: "weighted mixes", max: Self.maxWeightedMixPresets)
        }

        var seenLayoutIDs = Set<UUID>()
        for layout in savedLayouts {
            guard seenLayoutIDs.insert(layout.id).inserted else {
                throw StudioDocumentError.invalidField(field: "savedLayouts", reason: "Duplicate layout ID '\(layout.id)'.")
            }
            try Self.validateLayout(layout)
        }

        var seenSmartIDs = Set<UUID>()
        for playlist in smartPlaylists {
            guard seenSmartIDs.insert(playlist.id).inserted else {
                throw StudioDocumentError.invalidField(field: "smartPlaylists", reason: "Duplicate smart playlist ID '\(playlist.id)'.")
            }
            try Self.validateSmartRuleGroup(playlist.rootGroup, depth: 0)
        }

        var seenVirtualTagIDs = Set<UUID>()
        var seenVirtualTagKeys = Set<String>()
        for tag in virtualTags {
            guard seenVirtualTagIDs.insert(tag.id).inserted else {
                throw StudioDocumentError.invalidField(field: "virtualTags", reason: "Duplicate virtual tag ID '\(tag.id)'.")
            }
            let key = tag.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.count <= 80, seenVirtualTagKeys.insert(key.lowercased()).inserted else {
                throw StudioDocumentError.invalidField(field: "virtualTags", reason: "Invalid or duplicate virtual tag key '\(tag.key)'.")
            }
            if case .failure(let err) = VirtualTagEngine.shared.validate(expression: tag.expression) {
                throw StudioDocumentError.invalidField(field: "virtualTags.\(key)", reason: err.localizedDescription)
            }
        }

        var seenMixIDs = Set<UUID>()
        for preset in weightedMixPresets {
            guard seenMixIDs.insert(preset.id).inserted else {
                throw StudioDocumentError.invalidField(field: "weightedMixPresets", reason: "Duplicate mix preset ID '\(preset.id)'.")
            }
            guard preset.sources.count <= Self.maxWeightedMixSources else {
                throw PortableBundleError.tooManyItems(field: "weighted mix sources", max: Self.maxWeightedMixSources)
            }
        }
    }

    private static func validateAppearance(_ appearance: StudioAppearancePreferences) throws {
        if case .custom(let hex) = appearance.accentSource, StudioSRGB(hex: hex) == nil {
            throw PortableBundleError.invalidTheme("Invalid custom accent hex '\(hex)'.")
        }
        for (label, set) in [
            ("studioAppearance.themeOverrides.light", appearance.themeOverrides.light),
            ("studioAppearance.themeOverrides.dark", appearance.themeOverrides.dark)
        ] {
            for hex in [set.canvasHex, set.surfaceHex, set.sidebarHex, set.accentHex].compactMap({ $0 }) {
                if StudioSRGB(hex: hex) == nil {
                    throw PortableBundleError.invalidTheme("Invalid sRGB hex '\(hex)' in \(label).")
                }
            }
        }
    }

    private static func validateLayout(_ layout: WorkspaceLayout) throws {
        guard layout.columns.count <= 64 else {
            throw StudioDocumentError.invalidField(field: "savedLayouts.columns", reason: "Maximum 64 columns allowed.")
        }
        var seenCols = Set<String>()
        for col in layout.columns {
            guard !col.id.isEmpty, seenCols.insert(col.id).inserted else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.columns", reason: "Duplicate or empty column ID '\(col.id)'.")
            }
            guard col.width.isFinite, col.width >= 24, col.width <= 1200 else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.columns.\(col.id).width", reason: "Width must be between 24 and 1200 pt.")
            }
        }
        if let extensions = layout.studioExtensions {
            guard (2...5).contains(extensions.browserFacetKeys.count),
                  Set(extensions.browserFacetKeys).count == extensions.browserFacetKeys.count,
                  extensions.browserFacetKeys.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.browserFacetKeys", reason: "Must contain 2 to 5 distinct non-empty facets.")
            }
            guard extensions.rightPanelSlots.count <= 2 else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "At most 2 right panels are allowed.")
            }
            var totalInspectors = 0
            var seenSlotIDs = Set<UUID>()
            for slot in extensions.rightPanelSlots {
                guard seenSlotIDs.insert(slot.id).inserted else {
                    throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "Duplicate panel slot ID.")
                }
                guard !slot.tabs.isEmpty else {
                    throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "Panel slot must contain at least one tab.")
                }
                var seenTabIDs = Set<UUID>()
                var seenModules = Set<StudioRightPanelModule>()
                for tab in slot.tabs {
                    guard seenTabIDs.insert(tab.id).inserted else {
                        throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "Duplicate tab ID in panel slot.")
                    }
                    guard seenModules.insert(tab.content).inserted else {
                        throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "Duplicate module in panel slot.")
                    }
                    if tab.content == .inspector { totalInspectors += 1 }
                }
            }
            guard totalInspectors <= 1 else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSlots", reason: "At most one Inspector module is allowed.")
            }
            try extensions.transportMetadata.validate()
            guard extensions.pinnedToolbarCommands.count <= 4,
                  Set(extensions.pinnedToolbarCommands).count == extensions.pinnedToolbarCommands.count,
                  extensions.pinnedToolbarCommands.allSatisfy(\.isToolbarQuickActionEligible) else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.pinnedToolbarCommands", reason: "Up to 4 unique eligible toolbar commands are allowed.")
            }
            guard extensions.rightPanelSplitFraction.isFinite,
                  (0.25...0.75).contains(extensions.rightPanelSplitFraction) else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.rightPanelSplitFraction", reason: "Split must be 0.25 to 0.75.")
            }
            guard extensions.albumCoverZoomPoints.isFinite,
                  (96.0...320.0).contains(extensions.albumCoverZoomPoints) else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.albumCoverZoomPoints", reason: "Cover zoom must be 96 to 320 pt.")
            }
            guard extensions.albumCaptionTemplate.detailTokens.count <= 3 else {
                throw StudioDocumentError.invalidField(field: "savedLayouts.albumCaptionTemplate", reason: "At most 3 detail tokens allowed.")
            }
        }
    }

    private static func validateSmartRuleGroup(_ group: SmartRuleGroup, depth: Int) throws {
        guard depth <= maxSmartRuleNestingDepth else {
            throw StudioDocumentError.invalidField(field: "smartPlaylists.rootGroup", reason: "Smart playlist rule nesting exceeds maximum depth (\(maxSmartRuleNestingDepth)).")
        }
        for child in group.children {
            if case .group(let nested) = child {
                try validateSmartRuleGroup(nested, depth: depth + 1)
            }
        }
    }

    public func encodeJSON() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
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
        return bundle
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
