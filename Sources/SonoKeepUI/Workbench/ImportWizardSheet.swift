import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Import Wizard Models & Pure Dry-Run Engine (Opus Spec §9.3)

public enum ImportWizardStep: Int, CaseIterable, Sendable, Hashable, Identifiable {
    case source = 0
    case changes = 1
    case options = 2
    case apply = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .source: return String(localized: "Source")
        case .changes: return String(localized: "Changes")
        case .options: return String(localized: "Options")
        case .apply: return String(localized: "Apply")
        }
    }
}

public enum ImportSourceKind: String, CaseIterable, Sendable, Hashable, Identifiable {
    case appleMusic
    case musicBee
    case foobar2000
    case swinsian

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic: return String(localized: "Apple Music")
        case .musicBee: return "MusicBee"
        case .foobar2000: return "foobar2000"
        case .swinsian: return "Swinsian 3"
        }
    }

    public var subtitle: String {
        switch self {
        case .appleMusic: return String(localized: "Library.xml with incremental diff and playlists")
        case .musicBee: return String(localized: "MusicBee XML library and .m3u8/.xspf playlists")
        case .foobar2000: return String(localized: "Binary .fpl playlists and foo_playcount XML stats")
        case .swinsian: return String(localized: "Read-only Swinsian 3 Library.sqlite database")
        }
    }

    public var allowedExtensions: [String] {
        switch self {
        case .appleMusic: return ["xml"]
        case .musicBee: return ["xml"]
        case .foobar2000: return ["fpl", "m3u8", "m3u", "xspf", "xml"]
        case .swinsian: return ["sqlite", "db"]
        }
    }
}

public struct ImportFieldDiff: Identifiable, Sendable, Hashable {
    public var id: String { "\(filePath)-\(fieldName)-\(newValue)" }
    public let trackTitle: String
    public let filePath: String
    public let fieldName: String
    public let oldValue: String
    public let newValue: String

    public init(trackTitle: String, filePath: String, fieldName: String, oldValue: String, newValue: String) {
        self.trackTitle = trackTitle
        self.filePath = filePath
        self.fieldName = fieldName
        self.oldValue = oldValue
        self.newValue = newValue
    }
}

public struct ImportDryRunSummary: Sendable, Hashable {
    public let source: ImportSourceKind
    public let sourceURL: URL
    public let addedTrackCount: Int
    public let changedTrackCount: Int
    public let removedTrackCount: Int
    public let addedPlaylistCount: Int
    public let updatedPlaylistCount: Int
    public let protectedArtworkCount: Int
    public let skippedConflictCount: Int
    public let fieldDiffs: [ImportFieldDiff]
    public let warnings: [String]
    public let incomingTracks: [Track]
    public let incomingManualPlaylists: [ManualPlaylist]
    public let incomingSmartPlaylists: [SmartPlaylist]
    public let incomingFolders: [PlaylistFolder]
    public let computedAt: Date

    public var totalChangeCount: Int {
        addedTrackCount + changedTrackCount + removedTrackCount + addedPlaylistCount + updatedPlaylistCount
    }

    public init(
        source: ImportSourceKind,
        sourceURL: URL,
        addedTrackCount: Int,
        changedTrackCount: Int,
        removedTrackCount: Int,
        addedPlaylistCount: Int,
        updatedPlaylistCount: Int,
        protectedArtworkCount: Int,
        skippedConflictCount: Int,
        fieldDiffs: [ImportFieldDiff],
        warnings: [String],
        incomingTracks: [Track] = [],
        incomingManualPlaylists: [ManualPlaylist] = [],
        incomingSmartPlaylists: [SmartPlaylist] = [],
        incomingFolders: [PlaylistFolder] = [],
        computedAt: Date = Date()
    ) {
        self.source = source
        self.sourceURL = sourceURL
        self.addedTrackCount = addedTrackCount
        self.changedTrackCount = changedTrackCount
        self.removedTrackCount = removedTrackCount
        self.addedPlaylistCount = addedPlaylistCount
        self.updatedPlaylistCount = updatedPlaylistCount
        self.protectedArtworkCount = protectedArtworkCount
        self.skippedConflictCount = skippedConflictCount
        self.fieldDiffs = fieldDiffs
        self.warnings = warnings
        self.incomingTracks = incomingTracks
        self.incomingManualPlaylists = incomingManualPlaylists
        self.incomingSmartPlaylists = incomingSmartPlaylists
        self.incomingFolders = incomingFolders
        self.computedAt = computedAt
    }
}

/// Pure, testable state controller for the 4-step Import Wizard (Source -> Changes -> Options -> Apply).
/// Enforces the non-toggleable artwork guarantee (`overwriteArtworkConsent == false`).
public struct ImportWizardStateMachine: Sendable, Hashable {
    public var step: ImportWizardStep
    public var source: ImportSourceKind
    public var primaryFileURL: URL?
    public var auxiliaryFileURLs: [URL]
    public var remapFromPrefix: String
    public var remapToPrefix: String
    /// Fixed guarantee per Opus Spec §9.3: manual artwork is NEVER overwritten.
    public let overwriteArtworkConsent: Bool = false
    /// Separate toggle: "Tags edited in SonoKeep take priority".
    public var sonoKeepTagsTakePriority: Bool
    public var playCountMergeMode: PlayCountMergeMode
    public var dryRunSummary: ImportDryRunSummary?

    public init(
        initialStep: ImportWizardStep = .source,
        source: ImportSourceKind = .appleMusic,
        primaryFileURL: URL? = nil,
        auxiliaryFileURLs: [URL] = [],
        remapFromPrefix: String = "",
        remapToPrefix: String = "",
        sonoKeepTagsTakePriority: Bool = true,
        playCountMergeMode: PlayCountMergeMode = .takeMaximum,
        dryRunSummary: ImportDryRunSummary? = nil
    ) {
        self.step = initialStep
        self.source = source
        self.primaryFileURL = primaryFileURL
        self.auxiliaryFileURLs = auxiliaryFileURLs
        self.remapFromPrefix = remapFromPrefix
        self.remapToPrefix = remapToPrefix
        self.sonoKeepTagsTakePriority = sonoKeepTagsTakePriority
        self.playCountMergeMode = playCountMergeMode
        self.dryRunSummary = dryRunSummary
    }

    public var effectiveConflictPolicy: IncrementalConflictPolicy {
        sonoKeepTagsTakePriority ? .preserveLocal : .preferIncoming
    }

    public var effectiveIncrementalOptions: AppleMusicIncrementalOptions {
        var rules: [PathRemappingRule] = []
        let from = remapFromPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = remapToPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !from.isEmpty && !to.isEmpty {
            rules.append(PathRemappingRule(from: from, to: to))
        }
        return AppleMusicIncrementalOptions(
            overwriteArtworkConsent: false, // NEVER overwritten
            conflictPolicy: effectiveConflictPolicy,
            playCountMergeMode: playCountMergeMode,
            pathRemappings: rules
        )
    }

    public var canAdvance: Bool {
        switch step {
        case .source: return primaryFileURL != nil
        case .changes: return dryRunSummary != nil
        case .options: return dryRunSummary != nil
        case .apply: return false
        }
    }

    public mutating func advance() {
        guard canAdvance, let next = ImportWizardStep(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    public mutating func goBack() {
        guard let prev = ImportWizardStep(rawValue: step.rawValue - 1) else { return }
        step = prev
    }
}

public enum ImportWizardEngine {
    /// Runs a non-destructive dry-run diff for any supported source (Apple Music, MusicBee, foobar2000, Swinsian).
    public static func runDryRun(
        source: ImportSourceKind,
        primaryURL: URL,
        auxiliaryURLs: [URL] = [],
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) throws -> ImportDryRunSummary {
        // Strictly enforce manual artwork protection
        var enforcedOptions = options
        enforcedOptions.overwriteArtworkConsent = false
        let tupleRemappings = enforcedOptions.pathRemappings.map { ($0.from, $0.to) }

        switch source {
        case .appleMusic:
            let data = try Data(contentsOf: primaryURL)
            let imported = try ITunesLibraryImporter.importLibrary(
                data: data,
                sourceID: enforcedOptions.sourceID,
                pathRemappings: tupleRemappings
            )
            let diff = AppleMusicIncrementalImporter.computeDiff(
                importedLibrary: imported,
                existingTracks: existingTracks,
                existingManualPlaylists: existingManualPlaylists,
                existingSmartPlaylists: existingSmartPlaylists,
                existingFolders: existingFolders,
                options: enforcedOptions
            )
            let fieldDiffs = buildFieldDiffs(from: diff, incomingTracks: imported.tracks, existingTracks: existingTracks)
            let removedCount = countRemovedTracks(incoming: imported.tracks, existing: existingTracks)
            return ImportDryRunSummary(
                source: .appleMusic,
                sourceURL: primaryURL,
                addedTrackCount: diff.newTracks.count,
                changedTrackCount: diff.changedRatingsAndPlayCounts.count,
                removedTrackCount: removedCount,
                addedPlaylistCount: diff.newPlaylists.count + diff.newSmartPlaylists.count,
                updatedPlaylistCount: diff.updatedPlaylists.count + diff.updatedSmartPlaylists.count,
                protectedArtworkCount: diff.protectedArtworkTrackIDs.count,
                skippedConflictCount: diff.skippedLocalConflicts.count,
                fieldDiffs: fieldDiffs,
                warnings: diff.warnings,
                incomingTracks: imported.tracks,
                incomingManualPlaylists: imported.manualPlaylists,
                incomingSmartPlaylists: imported.smartPlaylists,
                incomingFolders: imported.folders,
                computedAt: diff.computedAt
            )

        case .musicBee:
            let mbResult = try MusicBeeImporter.importLibrary(
                from: primaryURL,
                sourceID: enforcedOptions.sourceID,
                pathRemappings: tupleRemappings,
                additionalPlaylistURLs: auxiliaryURLs
            )
            return buildGenericDryRun(
                source: .musicBee,
                sourceURL: primaryURL,
                incomingTracks: mbResult.tracks,
                incomingManualPlaylists: mbResult.manualPlaylists,
                incomingSmartPlaylists: mbResult.smartPlaylists,
                incomingFolders: mbResult.folders,
                warnings: mbResult.warnings,
                existingTracks: existingTracks,
                existingManualPlaylists: existingManualPlaylists,
                options: enforcedOptions
            )

        case .foobar2000:
            let ext = primaryURL.pathExtension.lowercased()
            var incomingTracks: [Track] = []
            var incomingPlaylists: [ManualPlaylist] = []
            var warnings: [String] = []
            var fieldDiffs: [ImportFieldDiff] = []

            if ext == "xml" {
                let stats = try Foobar2000Importer.importPlaybackStatistics(
                    from: primaryURL,
                    pathRemappings: tupleRemappings
                )
                let strategy: FoobarStatsMergeStrategy = enforcedOptions.playCountMergeMode == .preferIncoming ? .preferFoobar : .takeMaximum
                let mergeResult = Foobar2000Importer.applyPlaybackStatistics(stats, to: existingTracks, strategy: strategy)
                for (oldT, newT) in zip(existingTracks, mergeResult.updatedTracks) where oldT != newT {
                    if oldT.playCount != newT.playCount {
                        fieldDiffs.append(ImportFieldDiff(
                            trackTitle: oldT.displayTitle,
                            filePath: oldT.filePath,
                            fieldName: String(localized: "Play Count"),
                            oldValue: "\(oldT.playCount)",
                            newValue: "\(newT.playCount)"
                        ))
                    }
                    if oldT.rating != newT.rating {
                        fieldDiffs.append(ImportFieldDiff(
                            trackTitle: oldT.displayTitle,
                            filePath: oldT.filePath,
                            fieldName: String(localized: "Rating"),
                            oldValue: "\(oldT.rating)",
                            newValue: "\(newT.rating)"
                        ))
                    }
                }
                if !mergeResult.unmatchedPaths.isEmpty {
                    warnings.append(String(localized: "\(mergeResult.unmatchedPaths.count) foo_playcount entries did not match library paths."))
                }
                return ImportDryRunSummary(
                    source: .foobar2000,
                    sourceURL: primaryURL,
                    addedTrackCount: 0,
                    changedTrackCount: mergeResult.updatedCount,
                    removedTrackCount: 0,
                    addedPlaylistCount: 0,
                    updatedPlaylistCount: 0,
                    protectedArtworkCount: existingTracks.filter(AppleMusicIncrementalImporter.hasExistingArtwork).count,
                    skippedConflictCount: 0,
                    fieldDiffs: fieldDiffs,
                    warnings: warnings,
                    incomingTracks: mergeResult.updatedTracks
                )
            } else {
                let pathLookup = Dictionary(existingTracks.map { (CanonicalPath.key($0.filePath), $0.id) }, uniquingKeysWith: { first, _ in first })
                let fbResult = try Foobar2000Importer.importPlaylist(
                    from: primaryURL,
                    sourceID: enforcedOptions.sourceID,
                    pathRemappings: tupleRemappings,
                    existingTracksByPath: pathLookup
                )
                incomingTracks = fbResult.tracks
                incomingPlaylists = fbResult.manualPlaylists
                warnings.append(contentsOf: fbResult.warnings)

                // Optional foo_playcount auxiliary XML
                for auxURL in auxiliaryURLs where auxURL.pathExtension.lowercased() == "xml" {
                    let stats = try Foobar2000Importer.importPlaybackStatistics(from: auxURL, pathRemappings: tupleRemappings)
                    let merged = Foobar2000Importer.applyPlaybackStatistics(stats, to: incomingTracks)
                    incomingTracks = merged.updatedTracks
                }

                return buildGenericDryRun(
                    source: .foobar2000,
                    sourceURL: primaryURL,
                    incomingTracks: incomingTracks,
                    incomingManualPlaylists: incomingPlaylists,
                    incomingSmartPlaylists: [],
                    incomingFolders: [],
                    warnings: warnings,
                    existingTracks: existingTracks,
                    existingManualPlaylists: existingManualPlaylists,
                    options: enforcedOptions
                )
            }

        case .swinsian:
            let swResult = try SwinsianImporter.importLibrary(
                from: primaryURL,
                sourceID: enforcedOptions.sourceID,
                pathRemappings: tupleRemappings
            )
            return buildGenericDryRun(
                source: .swinsian,
                sourceURL: primaryURL,
                incomingTracks: swResult.tracks,
                incomingManualPlaylists: swResult.manualPlaylists,
                incomingSmartPlaylists: [],
                incomingFolders: [],
                warnings: swResult.warnings,
                existingTracks: existingTracks,
                existingManualPlaylists: existingManualPlaylists,
                options: enforcedOptions
            )
        }
    }

    public struct GenericImportMergeResult: Sendable {
        public let addedTracks: [Track]
        public let updatedTracks: [Track]
        public let remappedManualPlaylists: [ManualPlaylist]
        public let addedPlaylistCount: Int
        public let updatedPlaylistCount: Int
        public let protectedArtworkCount: Int
    }

    public static func mergeNonAppleMusicImport(
        incomingTracks: [Track],
        incomingManualPlaylists: [ManualPlaylist],
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist],
        options: AppleMusicIncrementalOptions
    ) -> GenericImportMergeResult {
        var existingByPath: [String: Track] = [:]
        existingByPath.reserveCapacity(existingTracks.count)
        for track in existingTracks {
            let key = CanonicalPath.key(track.filePath)
            if existingByPath[key] == nil {
                existingByPath[key] = track
            }
        }

        var idRemap: [UUID: UUID] = [:]
        idRemap.reserveCapacity(incomingTracks.count)

        var addedTracks: [Track] = []
        var updatedTracks: [Track] = []
        var seenNewPathKeys = Set<String>()
        var updatedExistingIDs = Set<UUID>()
        var protectedArtworkCount = 0

        for incoming in incomingTracks {
            let key = CanonicalPath.key(incoming.filePath)
            if let existing = existingByPath[key] {
                idRemap[incoming.id] = existing.id
                guard updatedExistingIDs.insert(existing.id).inserted else { continue }

                let hadExistingArtwork = AppleMusicIncrementalImporter.hasExistingArtwork(existing)
                if hadExistingArtwork {
                    protectedArtworkCount += 1
                }

                var merged = existing
                switch options.playCountMergeMode {
                case .takeMaximum:
                    merged.playCount = max(existing.playCount, incoming.playCount)
                case .preferIncoming:
                    merged.playCount = incoming.playCount
                case .preserveLocal:
                    break
                }

                if let incLastPlayed = incoming.lastPlayed {
                    switch options.playCountMergeMode {
                    case .takeMaximum:
                        if let curLastPlayed = existing.lastPlayed {
                            merged.lastPlayed = max(curLastPlayed, incLastPlayed)
                        } else {
                            merged.lastPlayed = incLastPlayed
                        }
                    case .preferIncoming:
                        merged.lastPlayed = incLastPlayed
                    case .preserveLocal:
                        break
                    }
                }

                if incoming.rating > 0 {
                    if options.conflictPolicy == .preferIncoming || existing.rating == 0 {
                        merged.rating = incoming.rating
                    }
                }
                if options.conflictPolicy == .preferIncoming {
                    merged.isLoved = incoming.isLoved
                } else if incoming.isLoved {
                    merged.isLoved = true
                }

                if options.conflictPolicy == .preferIncoming {
                    if !incoming.title.isEmpty { merged.title = incoming.title }
                    if !incoming.artists.isEmpty { merged.artists = incoming.artists }
                    if !incoming.album.isEmpty { merged.album = incoming.album }
                    if !incoming.albumArtists.isEmpty { merged.albumArtists = incoming.albumArtists }
                    if !incoming.genres.isEmpty { merged.genres = incoming.genres }
                    if let y = incoming.year { merged.year = y }
                    if let tn = incoming.trackNumber { merged.trackNumber = tn }
                    if let tt = incoming.trackTotal { merged.trackTotal = tt }
                    if let dn = incoming.discNumber { merged.discNumber = dn }
                    if let dt = incoming.discTotal { merged.discTotal = dt }
                    if let c = incoming.comment, !c.isEmpty { merged.comment = c }
                    if let g = incoming.grouping, !g.isEmpty { merged.grouping = g }
                    if !incoming.composers.isEmpty { merged.composers = incoming.composers }
                    if let w = incoming.work, !w.isEmpty { merged.work = w }
                    if let m = incoming.movement, !m.isEmpty { merged.movement = m }
                    if !incoming.conductors.isEmpty { merged.conductors = incoming.conductors }
                    if !incoming.performers.isEmpty { merged.performers = incoming.performers }
                    if let orch = incoming.orchestra, !orch.isEmpty { merged.orchestra = orch }
                    if let lbl = incoming.recordLabel, !lbl.isEmpty { merged.recordLabel = lbl }
                    if let bpm = incoming.bpm { merged.bpm = bpm }
                    if let mk = incoming.musicalKey, !mk.isEmpty { merged.musicalKey = mk }
                }

                // Strictly preserve existing manual/embedded artwork regardless of conflictPolicy.
                if hadExistingArtwork {
                    merged.artworkHash = existing.artworkHash
                    merged.hasFrontCover = existing.hasFrontCover
                    merged.artworkWidth = existing.artworkWidth
                    merged.artworkHeight = existing.artworkHeight
                } else if let incHash = incoming.artworkHash, !incHash.isEmpty {
                    merged.artworkHash = incHash
                    merged.hasFrontCover = incoming.hasFrontCover
                    merged.artworkWidth = incoming.artworkWidth
                    merged.artworkHeight = incoming.artworkHeight
                }

                if merged != existing {
                    updatedTracks.append(merged)
                }
            } else {
                if seenNewPathKeys.insert(key).inserted {
                    idRemap[incoming.id] = incoming.id
                    addedTracks.append(incoming)
                } else if let firstAdded = addedTracks.first(where: { CanonicalPath.key($0.filePath) == key }) {
                    idRemap[incoming.id] = firstAdded.id
                }
            }
        }

        let existingPlaylistsByLowerName = Dictionary(
            existingManualPlaylists.map { ($0.name.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var remappedPlaylists: [ManualPlaylist] = []
        var addedPlaylistCount = 0
        var updatedPlaylistCount = 0

        for incomingPlaylist in incomingManualPlaylists {
            var seenInPlaylist = Set<UUID>()
            let remappedIDs = incomingPlaylist.trackIDs.compactMap { rawID -> UUID? in
                let mapped = idRemap[rawID] ?? rawID
                return seenInPlaylist.insert(mapped).inserted ? mapped : nil
            }
            if var matched = existingPlaylistsByLowerName[incomingPlaylist.name.lowercased()] {
                matched.trackIDs = remappedIDs
                matched.dateModified = Date()
                remappedPlaylists.append(matched)
                updatedPlaylistCount += 1
            } else {
                var fresh = incomingPlaylist
                fresh.trackIDs = remappedIDs
                remappedPlaylists.append(fresh)
                addedPlaylistCount += 1
            }
        }

        return GenericImportMergeResult(
            addedTracks: addedTracks,
            updatedTracks: updatedTracks,
            remappedManualPlaylists: remappedPlaylists,
            addedPlaylistCount: addedPlaylistCount,
            updatedPlaylistCount: updatedPlaylistCount,
            protectedArtworkCount: protectedArtworkCount
        )
    }

    private static func buildGenericDryRun(
        source: ImportSourceKind,
        sourceURL: URL,
        incomingTracks: [Track],
        incomingManualPlaylists: [ManualPlaylist],
        incomingSmartPlaylists: [SmartPlaylist],
        incomingFolders: [PlaylistFolder],
        warnings: [String],
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist],
        options: AppleMusicIncrementalOptions
    ) -> ImportDryRunSummary {
        let existingByPath = Dictionary(existingTracks.map { (CanonicalPath.key($0.filePath), $0) }, uniquingKeysWith: { first, _ in first })
        let existingPlaylistNames = Set(existingManualPlaylists.map { $0.name.lowercased() })

        var addedCount = 0
        var changedCount = 0
        var protectedArtworkCount = 0
        var diffs: [ImportFieldDiff] = []

        for incoming in incomingTracks {
            let key = CanonicalPath.key(incoming.filePath)
            guard let existing = existingByPath[key] else {
                addedCount += 1
                continue
            }

            if AppleMusicIncrementalImporter.hasExistingArtwork(existing) {
                protectedArtworkCount += 1
            }

            var trackChanged = false
            if incoming.rating != existing.rating && incoming.rating > 0 {
                trackChanged = true
                diffs.append(ImportFieldDiff(
                    trackTitle: existing.displayTitle,
                    filePath: existing.filePath,
                    fieldName: String(localized: "Rating"),
                    oldValue: "\(existing.rating)",
                    newValue: "\(incoming.rating)"
                ))
            }
            let nextPlays: Int
            switch options.playCountMergeMode {
            case .preferIncoming:
                nextPlays = incoming.playCount
            case .takeMaximum:
                nextPlays = max(existing.playCount, incoming.playCount)
            case .preserveLocal:
                nextPlays = existing.playCount
            }
            if nextPlays != existing.playCount {
                trackChanged = true
                diffs.append(ImportFieldDiff(
                    trackTitle: existing.displayTitle,
                    filePath: existing.filePath,
                    fieldName: String(localized: "Play Count"),
                    oldValue: "\(existing.playCount)",
                    newValue: "\(nextPlays)"
                ))
            }
            if options.conflictPolicy == .preferIncoming {
                if !incoming.title.isEmpty && incoming.title != existing.title {
                    trackChanged = true
                    diffs.append(ImportFieldDiff(
                        trackTitle: existing.displayTitle,
                        filePath: existing.filePath,
                        fieldName: String(localized: "Title"),
                        oldValue: existing.title,
                        newValue: incoming.title
                    ))
                }
                if !incoming.album.isEmpty && incoming.album != existing.album {
                    trackChanged = true
                    diffs.append(ImportFieldDiff(
                        trackTitle: existing.displayTitle,
                        filePath: existing.filePath,
                        fieldName: String(localized: "Album"),
                        oldValue: existing.album,
                        newValue: incoming.album
                    ))
                }
            }
            if trackChanged {
                changedCount += 1
            }
        }

        let newPlaylists = incomingManualPlaylists.filter { !existingPlaylistNames.contains($0.name.lowercased()) }.count
        let updatedPlaylists = incomingManualPlaylists.count - newPlaylists
        let removedCount = countRemovedTracks(incoming: incomingTracks, existing: existingTracks)

        return ImportDryRunSummary(
            source: source,
            sourceURL: sourceURL,
            addedTrackCount: addedCount,
            changedTrackCount: changedCount,
            removedTrackCount: removedCount,
            addedPlaylistCount: newPlaylists + incomingSmartPlaylists.count,
            updatedPlaylistCount: updatedPlaylists,
            protectedArtworkCount: protectedArtworkCount,
            skippedConflictCount: 0,
            fieldDiffs: diffs,
            warnings: warnings,
            incomingTracks: incomingTracks,
            incomingManualPlaylists: incomingManualPlaylists,
            incomingSmartPlaylists: incomingSmartPlaylists,
            incomingFolders: incomingFolders
        )
    }

    private static func buildFieldDiffs(
        from diff: IncrementalImportDiff,
        incomingTracks: [Track],
        existingTracks: [Track]
    ) -> [ImportFieldDiff] {
        var out: [ImportFieldDiff] = []
        for ch in diff.changedRatingsAndPlayCounts {
            if ch.oldRating != ch.newRating {
                out.append(ImportFieldDiff(
                    trackTitle: ch.title,
                    filePath: ch.filePath,
                    fieldName: String(localized: "Rating"),
                    oldValue: "\(ch.oldRating)",
                    newValue: "\(ch.newRating)"
                ))
            }
            if ch.oldPlayCount != ch.newPlayCount {
                out.append(ImportFieldDiff(
                    trackTitle: ch.title,
                    filePath: ch.filePath,
                    fieldName: String(localized: "Play Count"),
                    oldValue: "\(ch.oldPlayCount)",
                    newValue: "\(ch.newPlayCount)"
                ))
            }
            if ch.oldIsLoved != ch.newIsLoved {
                out.append(ImportFieldDiff(
                    trackTitle: ch.title,
                    filePath: ch.filePath,
                    fieldName: String(localized: "Loved"),
                    oldValue: ch.oldIsLoved ? String(localized: "Yes") : String(localized: "No"),
                    newValue: ch.newIsLoved ? String(localized: "Yes") : String(localized: "No")
                ))
            }
        }
        return out
    }

    private static func countRemovedTracks(incoming: [Track], existing: [Track]) -> Int {
        guard !incoming.isEmpty && !existing.isEmpty else { return 0 }
        let incomingKeys = Set(incoming.map { CanonicalPath.key($0.filePath) })
        // Only count tracks missing from source if at least one track overlapped (same source library)
        let overlap = existing.contains { incomingKeys.contains(CanonicalPath.key($0.filePath)) }
        guard overlap else { return 0 }
        return existing.filter { !incomingKeys.contains(CanonicalPath.key($0.filePath)) }.count
    }
}

// MARK: - 4-Step Import Wizard Sheet (Opus Spec §9.3)

public struct ImportWizardSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var state: ImportWizardStateMachine
    @State private var isRunningDryRun: Bool = false
    @State private var isApplyingImport: Bool = false
    @State private var applyCompletedMessage: String?
    @State private var errorMessage: String?
    @State private var expandedFieldDiffPaths: Set<String> = []

    public init(
        initialStep: ImportWizardStep = .source,
        initialSource: ImportSourceKind = .appleMusic,
        initialFileURL: URL? = nil
    ) {
        self._state = State(initialValue: ImportWizardStateMachine(
            initialStep: initialStep,
            source: initialSource,
            primaryFileURL: initialFileURL
        ))
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            stepperHeader
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    if let errorMessage {
                        WorkbenchNoticeBar(message: errorMessage, isError: true) {
                            self.errorMessage = nil
                        }
                    }

                    switch state.step {
                    case .source:
                        sourceStepView
                    case .changes:
                        changesStepView
                    case .options:
                        optionsStepView
                    case .apply:
                        applyStepView
                    }
                }
                .padding(SKTokens.space16)
            }

            Divider()
            footerNavigationBar
        }
        .frame(minWidth: 640, idealWidth: 700, minHeight: 480, idealHeight: 540)
        .background(palette.background)
        .tint(palette.buttonTint)
        .onAppear {
            // If opened directly on Step 2 (Re-import Changes), trigger dry-run immediately
            if state.step == .changes && state.dryRunSummary == nil {
                if state.primaryFileURL == nil && state.source == .appleMusic {
                    state.primaryFileURL = AppleMusicImportBookmarkStore.shared.resolveLastImportedXMLURL()?.url
                }
                if state.primaryFileURL != nil {
                    Task { await executeDryRun() }
                }
            }
        }
    }

    // MARK: - 4-Step Header

    private var stepperHeader: some View {
        HStack(spacing: SKTokens.space12) {
            ForEach(ImportWizardStep.allCases) { step in
                let isCurrent = step == state.step
                let isDone = step.rawValue < state.step.rawValue

                HStack(spacing: SKTokens.space4) {
                    Text("\(step.rawValue + 1).")
                        .font(SKTokens.monoCaption(textSize, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isCurrent ? palette.accent : (isDone ? palette.ink : palette.tertiaryInk))
                    Text(step.title)
                        .font(SKTokens.bodyFont(textSize, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? palette.ink : (isDone ? palette.secondaryInk : palette.tertiaryInk))
                }

                if step != .apply {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
            }

            Spacer()
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - Step 1: Source

    private var sourceStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Choose an external library or playlist export to preview before importing.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: SKTokens.space12) {
                ForEach(ImportSourceKind.allCases) { kind in
                    let isSelected = state.source == kind
                    Button {
                        state.source = kind
                        state.primaryFileURL = nil
                        state.auxiliaryFileURLs = []
                        state.dryRunSummary = nil
                        errorMessage = nil
                    } label: {
                        VStack(alignment: .leading, spacing: SKTokens.space4) {
                            HStack {
                                Text(kind.displayName)
                                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption)
                                        .foregroundStyle(palette.accent)
                                }
                            }
                            Text(kind.subtitle)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(SKTokens.space12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                                .stroke(isSelected ? palette.accent : palette.hairline, lineWidth: isSelected ? 1.5 : hairline)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // File picker card
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(spacing: SKTokens.space8) {
                    Button("Choose \(state.source.displayName) File…") {
                        pickPrimarySourceFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if state.source == .swinsian && FileManager.default.fileExists(atPath: SwinsianImporter.defaultLibraryURL.path) {
                        Button("Use Default Swinsian Library") {
                            state.primaryFileURL = SwinsianImporter.defaultLibraryURL
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if state.source == .musicBee || state.source == .foobar2000 {
                        Button(state.source == .musicBee ? "Add Playlists (.m3u8/.xspf)…" : "Add foo_playcount XML…") {
                            pickAuxiliaryFiles()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()
                }

                if let url = state.primaryFileURL {
                    Text(url.path)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.path)
                } else {
                    Text("No source file selected yet.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }

                if !state.auxiliaryFileURLs.isEmpty {
                    Text("Additional files: \(state.auxiliaryFileURLs.map(\.lastPathComponent).joined(separator: ", "))")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                Divider()

                // Optional Windows -> macOS path remapping
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    Text("OPTIONAL PATH REMAPPING (WINDOWS TO MACOS)")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)

                    HStack(spacing: SKTokens.space8) {
                        TextField("From (e.g. C:\\Music)", text: $state.remapFromPrefix)
                            .textFieldStyle(.roundedBorder)
                            .font(SKTokens.monoCaption(textSize))
                        Text("→")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                        TextField("To (e.g. /Volumes/Music)", text: $state.remapToPrefix)
                            .textFieldStyle(.roundedBorder)
                            .font(SKTokens.monoCaption(textSize))
                    }
                }
            }
            .skCard(padding: SKTokens.space12)
        }
    }

    // MARK: - Step 2: Changes (Dry-Run Diff)

    private var changesStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            if isRunningDryRun {
                HStack(spacing: SKTokens.space8) {
                    ProgressView().controlSize(.small)
                    Text("Computing dry-run diff from \(state.source.displayName)…")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.vertical, SKTokens.space24)
            } else if let summary = state.dryRunSummary {
                // Counts strip: Added / Changed / Removed + Playlists + Protected Art
                HStack(spacing: SKTokens.space16) {
                    countMetric(String(localized: "Added"), value: summary.addedTrackCount)
                    countMetric(String(localized: "Changed"), value: summary.changedTrackCount)
                    countMetric(String(localized: "Removed"), value: summary.removedTrackCount)
                    Divider().frame(height: 28)
                    countMetric(String(localized: "New Playlists"), value: summary.addedPlaylistCount)
                    countMetric(String(localized: "Protected Art"), value: summary.protectedArtworkCount)
                    Spacer()
                }
                .skCard(padding: SKTokens.space12)

                // Expandable per-field diffs grouped by track
                if summary.fieldDiffs.isEmpty {
                    Text(summary.addedTrackCount > 0
                        ? "\(summary.addedTrackCount) new tracks ready to add with no conflicting field edits."
                        : "No track metadata or play-stat differences detected.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    let grouped = Dictionary(grouping: summary.fieldDiffs, by: \.filePath)
                    let sortedPaths = grouped.keys.sorted()

                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("PER-FIELD DIFFS (\(summary.fieldDiffs.count))")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)

                        ForEach(sortedPaths.prefix(40), id: \.self) { path in
                            let diffs = grouped[path] ?? []
                            let isExpanded = expandedFieldDiffPaths.contains(path)
                            let title = diffs.first?.trackTitle ?? URL(fileURLWithPath: path).lastPathComponent

                            VStack(alignment: .leading, spacing: SKTokens.space4) {
                                Button {
                                    if isExpanded {
                                        expandedFieldDiffPaths.remove(path)
                                    } else {
                                        expandedFieldDiffPaths.insert(path)
                                    }
                                } label: {
                                    HStack(spacing: SKTokens.space8) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                        Text(title)
                                            .font(SKTokens.captionFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(countText(diffs.count, "field"))
                                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    .frame(minHeight: 24)
                                }
                                .buttonStyle(.plain)

                                if isExpanded {
                                    ForEach(diffs) { d in
                                        HStack(spacing: SKTokens.space8) {
                                            Text(d.fieldName)
                                                .font(SKTokens.captionFont(textSize))
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 88, alignment: .leading)
                                            Text(d.oldValue.isEmpty ? String(localized: "(empty)") : d.oldValue)
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.tertiaryInk)
                                                .strikethrough(!d.oldValue.isEmpty)
                                            Text("→")
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.tertiaryInk)
                                            Text(d.newValue.isEmpty ? String(localized: "(empty)") : d.newValue)
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.ink)
                                            Spacer()
                                        }
                                        .padding(.leading, SKTokens.space16)
                                    }
                                }
                                Divider()
                            }
                        }

                        if sortedPaths.count > 40 {
                            Text("Showing first 40 of \(sortedPaths.count) tracks.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .padding(.top, 2)
                        }
                    }
                    .skCard(padding: SKTokens.space12)
                }

                if !summary.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: SKTokens.space4) {
                        Text("WARNINGS (\(summary.warnings.count))")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.cautionTextColor)
                        ForEach(summary.warnings.prefix(5), id: \.self) { warning in
                            Text(warning)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        if summary.warnings.count > 5 {
                            Text("Showing first 5 of \(summary.warnings.count) warnings.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }
                    .skCard(padding: SKTokens.space12)
                }
            } else {
                Text("Select a source file in Step 1 to run a dry-run diff.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
    }

    private func countMetric(_ label: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(SKTokens.bodyFont(textSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
    }

    // MARK: - Step 3: Options (Fixed Non-Toggleable Artwork Lock + Tag Priority Toggle)

    private var optionsStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            // Fixed non-toggleable lock row per Opus Spec §9.3
            HStack(spacing: SKTokens.space8) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(palette.ink)
                Text("Manual artwork is never overwritten.")
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                Spacer()
            }
            .padding(SKTokens.space12)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Locked guarantee: Manual artwork is never overwritten.")

            // Separate toggle: Tags edited in SonoKeep take priority
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                Toggle("Tags edited in SonoKeep take priority", isOn: $state.sonoKeepTagsTakePriority)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .onChange(of: state.sonoKeepTagsTakePriority) { _, _ in
                        Task { await executeDryRun() }
                    }

                Text("When enabled, tracks modified in SonoKeep keep their local text tags while still merging ratings and play counts.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                Divider()

                HStack(spacing: SKTokens.space12) {
                    Text("Play count merge:")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)

                    Picker("Play count merge", selection: $state.playCountMergeMode) {
                        Text("Keep highest").tag(PlayCountMergeMode.takeMaximum)
                        Text("Prefer incoming").tag(PlayCountMergeMode.preferIncoming)
                        Text("Keep SonoKeep").tag(PlayCountMergeMode.preserveLocal)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 300)
                    .onChange(of: state.playCountMergeMode) { _, _ in
                        Task { await executeDryRun() }
                    }
                }
            }
            .skCard(padding: SKTokens.space12)
        }
    }

    // MARK: - Step 4: Apply

    private var applyStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            if isApplyingImport {
                HStack(spacing: SKTokens.space8) {
                    ProgressView().controlSize(.small)
                    Text("Applying \(state.source.displayName) import into your library…")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.vertical, SKTokens.space24)
            } else if let applyCompletedMessage {
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: "checkmark")
                            .foregroundStyle(palette.ink)
                        Text("Import complete")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                    }
                    Text(applyCompletedMessage)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .skCard(padding: SKTokens.space16)
            }
        }
    }

    // MARK: - Footer Navigation (One Primary Button per Step)

    private var footerNavigationBar: some View {
        HStack(spacing: SKTokens.space8) {
            if state.step != .apply || (errorMessage != nil && !isApplyingImport) {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }

            if state.step == .changes || state.step == .options || (state.step == .apply && errorMessage != nil && !isApplyingImport) {
                Button("Back") {
                    errorMessage = nil
                    state.goBack()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRunningDryRun || isApplyingImport)
            }

            Spacer()

            switch state.step {
            case .source:
                Button("Preview Changes") {
                    state.step = .changes
                    Task { await executeDryRun() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.primaryFileURL == nil || isRunningDryRun)

            case .changes:
                Button("Continue to Options") {
                    state.advance()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.dryRunSummary == nil || isRunningDryRun)

            case .options:
                Button("Apply Import") {
                    state.advance()
                    Task { await commitImport() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.dryRunSummary == nil || isApplyingImport)

            case .apply:
                if errorMessage != nil && !isApplyingImport {
                    Button("Retry") {
                        Task { await commitImport() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplyingImport)
                }
            }
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - File Picking, Dry-Run, & Commit

    private func pickPrimarySourceFile() {
        if let url = NativeFilePanels.chooseFile(
            title: String(localized: "Choose \(state.source.displayName) Export"),
            allowedExtensions: state.source.allowedExtensions
        ) {
            state.primaryFileURL = url
            state.dryRunSummary = nil
            errorMessage = nil
        }
    }

    private func pickAuxiliaryFiles() {
        let exts = state.source == .musicBee ? ["m3u8", "m3u", "xspf"] : ["xml"]
        let urls = NativeFilePanels.chooseMultipleFiles(
            title: state.source == .musicBee ? String(localized: "Choose Playlists") : String(localized: "Choose foo_playcount XML"),
            allowedExtensions: exts
        )
        if !urls.isEmpty {
            state.auxiliaryFileURLs = urls
        }
    }

    /// Every library row to match an import against. `allTracks` is empty in a large library, which would make
    /// every imported track look new.
    static func tracksToMatch(in appState: AppState) async throws -> [Track] {
        try await appState.database.fetchAllTracks()
    }

    private func executeDryRun() async {
        guard let url = state.primaryFileURL else { return }
        isRunningDryRun = true
        errorMessage = nil
        defer { isRunningDryRun = false }

        let source = state.source
        let aux = state.auxiliaryFileURLs
        let existingManual = appState.manualPlaylists
        let existingSmart = appState.smartPlaylists
        let existingFolders = appState.playlistFolders
        let opts = state.effectiveIncrementalOptions

        do {
            let existingTracks = try await Self.tracksToMatch(in: appState)
            let summary = try await Task.detached(priority: .userInitiated) {
                try ImportWizardEngine.runDryRun(
                    source: source,
                    primaryURL: url,
                    auxiliaryURLs: aux,
                    existingTracks: existingTracks,
                    existingManualPlaylists: existingManual,
                    existingSmartPlaylists: existingSmart,
                    existingFolders: existingFolders,
                    options: opts
                )
            }.value
            state.dryRunSummary = summary
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not compute import preview."))
        }
    }

    private func commitImport() async {
        guard let url = state.primaryFileURL, let summary = state.dryRunSummary else { return }
        isApplyingImport = true
        errorMessage = nil
        applyCompletedMessage = nil
        defer { isApplyingImport = false }

        let existingManual = appState.manualPlaylists
        let existingSmart = appState.smartPlaylists
        let existingFolders = appState.playlistFolders
        let options = state.effectiveIncrementalOptions

        do {
            let existingTracks = try await Self.tracksToMatch(in: appState)
            if state.source == .appleMusic {
                let applyRes = try await Task.detached(priority: .userInitiated) {
                    try AppleMusicIncrementalImporter.reimportChanges(
                        from: url,
                        existingTracks: existingTracks,
                        existingManualPlaylists: existingManual,
                        existingSmartPlaylists: existingSmart,
                        existingFolders: existingFolders,
                        options: options,
                        bookmarkStore: .shared
                    )
                }.value
                let changed = applyRes.addedTracks + applyRes.updatedTracks
                if !changed.isEmpty {
                    try await appState.database.upsertTracks(changed)
                }
                for folder in applyRes.diff.newFolders {
                    try? await appState.database.upsertPlaylistFolder(folder)
                }
                for pl in applyRes.diff.newPlaylists {
                    try? await appState.database.upsertManualPlaylist(pl)
                }
                for upd in applyRes.diff.updatedPlaylists {
                    try? await appState.database.upsertManualPlaylist(upd.resultingPlaylist)
                }
                for sp in applyRes.diff.newSmartPlaylists {
                    try? await appState.database.upsertSmartPlaylist(sp)
                }
                appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
                appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
                appState.smartPlaylists = (try? await appState.database.fetchSmartPlaylists()) ?? appState.smartPlaylists
                await appState.reloadTracksFromDatabase()
                applyCompletedMessage = String(localized: "Added \(countText(applyRes.addedTracks.count, "track")), updated \(countText(applyRes.updatedTracks.count, "track")), and kept \(countText(applyRes.artworkProtectionsEnforced, "cover")) you had chosen yourself.")
            } else {
                let merged = await Task.detached(priority: .userInitiated) {
                    ImportWizardEngine.mergeNonAppleMusicImport(
                        incomingTracks: summary.incomingTracks,
                        incomingManualPlaylists: summary.incomingManualPlaylists,
                        existingTracks: existingTracks,
                        existingManualPlaylists: existingManual,
                        options: options
                    )
                }.value
                let changed = merged.addedTracks + merged.updatedTracks
                if !changed.isEmpty {
                    try await appState.database.upsertTracks(changed)
                }
                for folder in summary.incomingFolders {
                    try? await appState.database.upsertPlaylistFolder(folder)
                }
                for pl in merged.remappedManualPlaylists {
                    try? await appState.database.upsertManualPlaylist(pl)
                }
                for sp in summary.incomingSmartPlaylists {
                    try? await appState.database.upsertSmartPlaylist(sp)
                }
                appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
                appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
                appState.smartPlaylists = (try? await appState.database.fetchSmartPlaylists()) ?? appState.smartPlaylists
                await appState.reloadTracksFromDatabase()
                let addedCount = merged.addedTracks.count
                let updatedCount = merged.updatedTracks.count
                let playlistTotal = merged.addedPlaylistCount + merged.updatedPlaylistCount + summary.incomingSmartPlaylists.count
                let addedLabel = addedCount == 1 ? String(localized: "new track") : String(localized: "new tracks")
                let updatedLabel = updatedCount == 1 ? "track" : "tracks"
                let plLabel = playlistTotal == 1 ? "playlist" : "playlists"
                applyCompletedMessage = String(localized: "Imported \(addedCount) \(addedLabel), updated \(updatedCount) \(updatedLabel), and imported \(playlistTotal) \(plLabel). Manual artwork was preserved.")
            }
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not complete the library import."))
        }
    }
}

// MARK: - Re-import Source Card View (Opus Spec §9.3)

public struct ReimportSourceCardView: View {
    public let source: ImportSourceKind
    public let lastImportedAt: Date?
    public let pendingChangeCount: Int?
    public let sourceURL: URL?
    public var onReimportChanges: (() -> Void)?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var showWizardSheet: Bool = false

    public init(
        source: ImportSourceKind,
        lastImportedAt: Date?,
        pendingChangeCount: Int? = nil,
        sourceURL: URL? = nil,
        onReimportChanges: (() -> Void)? = nil
    ) {
        self.source = source
        self.lastImportedAt = lastImportedAt
        self.pendingChangeCount = pendingChangeCount
        self.sourceURL = sourceURL
        self.onReimportChanges = onReimportChanges
    }

    private var statusSummaryLine: String {
        var parts: [String] = [source.displayName]
        if let lastImportedAt {
            parts.append(String(localized: "last imported \(WorkbenchFormatters.relativeDate(lastImportedAt))"))
        } else {
            parts.append(String(localized: "not imported yet"))
        }
        if let count = pendingChangeCount {
            parts.append(countText(count, "change"))
        }
        return parts.joined(separator: " · ")
    }

    public var body: some View {
        HStack(spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(statusSummaryLine)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                if let sourceURL {
                    Text(sourceURL.path)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(sourceURL.path)
                }
            }

            Spacer()

            Button("Re-import Changes") {
                if let onReimportChanges {
                    onReimportChanges()
                } else {
                    showWizardSheet = true
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .skCard(padding: SKTokens.space12)
        .sheet(isPresented: $showWizardSheet) {
            ImportWizardSheet(
                initialStep: .changes,
                initialSource: source,
                initialFileURL: sourceURL
            )
        }
    }
}
