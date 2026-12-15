#if os(macOS)
import CoreSpotlight
import Foundation
import SonoKeepCore
import UniformTypeIdentifiers

/// Protocol abstracting `CSSearchableIndex` operations so Spotlight indexing can be cleanly tested offline.
public protocol SpotlightIndexBacking: Sendable {
    func indexSearchableItems(_ items: [CSSearchableItem]) async throws
    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws
    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws
}

/// Default CoreSpotlight backing wrapping `CSSearchableIndex`.
public final class SystemSpotlightIndexBacking: SpotlightIndexBacking, @unchecked Sendable {
    private let index: CSSearchableIndex

    public init(index: CSSearchableIndex = .default()) {
        self.index = index
    }

    public init(name: String) {
        self.index = CSSearchableIndex(name: name)
    }

    public func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await index.indexSearchableItems(items)
    }

    public func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await index.deleteSearchableItems(withIdentifiers: identifiers)
    }

    public func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await index.deleteSearchableItems(withDomainIdentifiers: domainIdentifiers)
    }
}

/// Indexes local library tracks into macOS Spotlight (`CoreSpotlight`) under
/// `audio.sonokeep.track.<uuid>` and resolves Spotlight continuation activities back to Track UUIDs
/// (including legacy `com.musicbee.mac.track.<uuid>` items).
public final class SpotlightIndexer: Sendable {
    public static let domainIdentifier = "audio.sonokeep.tracks"
    public static let itemIdentifierPrefix = "audio.sonokeep.track."
    public static let legacyDomainIdentifier = "com.musicbee.mac.tracks"
    public static let legacyItemIdentifierPrefix = "com.musicbee.mac.track."

    private let backing: any SpotlightIndexBacking

    public init(backing: any SpotlightIndexBacking = SystemSpotlightIndexBacking()) {
        self.backing = backing
    }

    public convenience init(indexName: String) {
        self.init(backing: SystemSpotlightIndexBacking(name: indexName))
    }

    // MARK: - Identifier Mapping & Activity Resolution

    public static func uniqueIdentifier(for trackID: UUID) -> String {
        "\(itemIdentifierPrefix)\(trackID.uuidString)"
    }

    public func uniqueIdentifier(for trackID: UUID) -> String {
        Self.uniqueIdentifier(for: trackID)
    }

    /// Parses a Spotlight unique identifier (`audio.sonokeep.track.<uuid>` or legacy `com.musicbee.mac.track.<uuid>`) back into a `Track` UUID.
    public static func extractTrackID(from uniqueIdentifier: String) -> UUID? {
        if uniqueIdentifier.hasPrefix(itemIdentifierPrefix) {
            let suffix = String(uniqueIdentifier.dropFirst(itemIdentifierPrefix.count))
            return UUID(uuidString: suffix)
        }
        if uniqueIdentifier.hasPrefix(legacyItemIdentifierPrefix) {
            let suffix = String(uniqueIdentifier.dropFirst(legacyItemIdentifierPrefix.count))
            return UUID(uuidString: suffix)
        }
        return nil
    }

    /// Extracts a `Track` UUID from a Spotlight continuation `NSUserActivity`.
    public static func extractTrackID(from userActivity: NSUserActivity) -> UUID? {
        guard userActivity.activityType == CSSearchableItemActionType else {
            return nil
        }
        guard let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else {
            return nil
        }
        return extractTrackID(from: identifier)
    }

    // MARK: - Searchable Item Construction

    /// Builds a `CSSearchableItem` with full audio metadata attributes for a `Track`.
    public func makeSearchableItem(for track: Track, thumbnailData: Data? = nil) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .audio)
        attributes.title = track.displayTitle
        attributes.displayName = track.displayTitle

        if !track.artistDisplay.isEmpty {
            attributes.artist = track.artistDisplay
        }
        if !track.album.isEmpty {
            attributes.album = track.album
        }
        if !track.composerDisplay.isEmpty {
            attributes.composer = track.composerDisplay
        }
        if !track.genreDisplay.isEmpty {
            attributes.musicalGenre = track.genreDisplay
        }
        if track.effectiveDurationSeconds > 0 {
            attributes.duration = NSNumber(value: track.effectiveDurationSeconds)
        }
        attributes.playCount = NSNumber(value: track.playCount)

        if track.rating > 0 {
            attributes.rating = NSNumber(value: track.starRating)
        }
        if let trackNum = track.trackNumber {
            attributes.audioTrackNumber = NSNumber(value: trackNum)
        }
        if track.sampleRate > 0 {
            attributes.audioSampleRate = NSNumber(value: track.sampleRate)
        }
        if track.bitrateKbps > 0 {
            attributes.audioBitRate = NSNumber(value: track.bitrateKbps * 1000)
        }
        if !track.filePath.isEmpty {
            attributes.contentURL = URL(fileURLWithPath: track.filePath)
        }

        var summaryParts: [String] = []
        if !track.artistDisplay.isEmpty { summaryParts.append(track.artistDisplay) }
        if !track.album.isEmpty { summaryParts.append(track.album) }
        if !track.formatBadge.isEmpty { summaryParts.append("(\(track.formatBadge))") }
        attributes.contentDescription = summaryParts.joined(separator: " - ")

        var keywords: [String] = []
        keywords.append(contentsOf: track.artists)
        keywords.append(contentsOf: track.albumArtists)
        keywords.append(contentsOf: track.genres)
        keywords.append(contentsOf: track.composers)
        keywords.append(contentsOf: track.conductors)
        keywords.append(contentsOf: track.performers)
        if !track.album.isEmpty { keywords.append(track.album) }
        if let work = track.work, !work.isEmpty { keywords.append(work) }
        if let movement = track.movement, !movement.isEmpty { keywords.append(movement) }
        if let label = track.recordLabel, !label.isEmpty { keywords.append(label) }
        if track.format != .unknown { keywords.append(track.format.displayName) }
        if track.computedIsHiRes { keywords.append("Hi-Res") }
        if track.isLossless { keywords.append("Lossless") }
        attributes.keywords = Array(Set(keywords.filter { !$0.isEmpty })).sorted()

        if let thumbnailData, !thumbnailData.isEmpty {
            attributes.thumbnailData = thumbnailData
        }

        let item = CSSearchableItem(
            uniqueIdentifier: uniqueIdentifier(for: track.id),
            domainIdentifier: Self.domainIdentifier,
            attributeSet: attributes
        )
        item.expirationDate = .distantFuture
        return item
    }

    // MARK: - Batch Upsert, Delete, and Full Re-index

    /// Upserts tracks into Spotlight in bounded batches.
    public func indexTracks(
        _ tracks: [Track],
        batchSize: Int = 250,
        thumbnailProvider: (@Sendable (Track) -> Data?)? = nil
    ) async throws {
        guard !tracks.isEmpty else { return }
        let chunkSize = max(1, batchSize)
        var startIndex = 0
        while startIndex < tracks.count {
            try Task.checkCancellation()
            let endIndex = min(startIndex + chunkSize, tracks.count)
            let batch = tracks[startIndex..<endIndex].map { track in
                makeSearchableItem(for: track, thumbnailData: thumbnailProvider?(track))
            }
            try await backing.indexSearchableItems(batch)
            startIndex = endIndex
        }
    }

    /// Removes specific tracks from Spotlight by UUID.
    public func deleteTracks(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        let identifiers = ids.map { uniqueIdentifier(for: $0) }
        try await backing.deleteSearchableItems(withIdentifiers: identifiers)
    }

    /// Deletes all MusicBee track entries from Spotlight.
    public func deleteAllIndexedTracks() async throws {
        try await backing.deleteSearchableItems(withDomainIdentifiers: [Self.domainIdentifier])
    }

    /// Performs a clean full re-index by wiping the MusicBee track domain and re-indexing all tracks in batches.
    public func reindexAll(
        _ tracks: [Track],
        batchSize: Int = 250,
        thumbnailProvider: (@Sendable (Track) -> Data?)? = nil
    ) async throws {
        try await deleteAllIndexedTracks()
        try await indexTracks(tracks, batchSize: batchSize, thumbnailProvider: thumbnailProvider)
    }
}
#endif
