import Foundation

// MARK: - Wave M Shared Selection & Workspace Routing Contract

/// Identifies a piece of music — optionally bounded to a half-open, track-relative media interval
/// (including CUE subtracks) and a specific edition — as its visual representation changes across surfaces.
public struct MusicSelection: Codable, Sendable, Equatable, Hashable {
    public let libraryID: UUID
    public let trackID: UUID
    /// Half-open, track-relative media seconds (`lowerBound..<upperBound`).
    public let mediaRange: Range<Double>?
    public let editionID: UUID?

    public init(
        libraryID: UUID,
        trackID: UUID,
        mediaRange: Range<Double>? = nil,
        editionID: UUID? = nil
    ) {
        self.libraryID = libraryID
        self.trackID = trackID
        self.mediaRange = mediaRange
        self.editionID = editionID
    }

    /// Length of `mediaRange` in seconds when present and finite.
    public var durationSeconds: Double? {
        guard let range = mediaRange,
              range.lowerBound.isFinite,
              range.upperBound.isFinite,
              range.upperBound >= range.lowerBound else {
            return nil
        }
        return range.upperBound - range.lowerBound
    }

    /// `true` when `mediaRange` is finite, non-negative, and strictly longer than zero.
    public var hasValidMediaRange: Bool {
        guard let range = mediaRange else { return false }
        return range.lowerBound.isFinite
            && range.upperBound.isFinite
            && range.lowerBound >= 0.0
            && range.upperBound > range.lowerBound
    }
}

/// Immutable authored route draft preserving explicit track order, pinned station indices,
/// and a monotonic generation counter for coalesced async cancellation.
public struct RouteDraft: Codable, Sendable, Equatable, Hashable {
    public let orderedIDs: [UUID]
    public let pinnedIndices: [Int]
    public let generation: UInt64

    public init(
        orderedIDs: [UUID],
        pinnedIndices: [Int] = [],
        generation: UInt64 = 0
    ) {
        self.orderedIDs = orderedIDs
        self.pinnedIndices = pinnedIndices
        self.generation = generation
    }
}

/// The four Wave M workspace surfaces sharing continuous selection identity.
public enum MusicSurface: String, Codable, Sendable, CaseIterable, Hashable {
    case map
    case bench
    case lines
    case rehearsal

    public var displayName: String {
        switch self {
        case .map: return String(localized: "Sound Map")
        case .bench: return String(localized: "Hold")
        case .lines: return String(localized: "Session Lines")
        case .rehearsal: return String(localized: "Rehearsal")
        }
    }
}

/// Value snapshot representing a navigation destination across Wave M surfaces.
public struct WorkspaceRoute: Codable, Sendable, Equatable, Hashable {
    public let surface: MusicSurface
    public let selection: MusicSelection?
    public let draft: RouteDraft?
    public let revision: UInt64

    public init(
        surface: MusicSurface,
        selection: MusicSelection? = nil,
        draft: RouteDraft? = nil,
        revision: UInt64 = 0
    ) {
        self.surface = surface
        self.selection = selection
        self.draft = draft
        self.revision = revision
    }
}

/// Explicit user commit action for an authored `RouteDraft`.
public enum RouteCommit: Sendable, Equatable, Hashable {
    case play
    case append
    case savePlaylist(name: String)
}

/// Scene-local navigation and audition router implemented separately by Mac and mobile hosts.
@MainActor
public protocol MusicRouting: AnyObject {
    func show(_ route: WorkspaceRoute)
    func returnToOrigin()
    func audition(_ selection: MusicSelection) async throws
    func commit(_ draft: RouteDraft, action: RouteCommit) async throws
}
