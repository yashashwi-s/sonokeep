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
    }

    public func encodeJSON() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> PortableSetupBundle {
        guard data.count <= Self.maxBytes else {
            throw PortableBundleError.payloadTooLarge(maxBytes: Self.maxBytes)
        }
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
