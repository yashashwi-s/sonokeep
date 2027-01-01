import Foundation
import SonoKeepCore

/// Transparent breakdown of how an `AutoTagCandidate` confidence score was computed.
public struct AutoTagScoreBreakdown: Codable, Sendable, Hashable {
    public let titleSimilarity: Double
    public let artistSimilarity: Double
    public let albumSimilarity: Double
    public let durationPenalty: Double
    public let trackNumberBonus: Double
    public let sourcePriorBonus: Double
    public let finalScore: Double

    public init(
        titleSimilarity: Double,
        artistSimilarity: Double,
        albumSimilarity: Double,
        durationPenalty: Double,
        trackNumberBonus: Double,
        sourcePriorBonus: Double,
        finalScore: Double
    ) {
        self.titleSimilarity = titleSimilarity
        self.artistSimilarity = artistSimilarity
        self.albumSimilarity = albumSimilarity
        self.durationPenalty = durationPenalty
        self.trackNumberBonus = trackNumberBonus
        self.sourcePriorBonus = sourcePriorBonus
        self.finalScore = finalScore
    }
}

/// Candidate paired with its transparent confidence breakdown.
public struct ScoredAutoTagCandidate: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { candidate.id }
    public var candidate: AutoTagCandidate
    public let breakdown: AutoTagScoreBreakdown

    public init(candidate: AutoTagCandidate, breakdown: AutoTagScoreBreakdown) {
        var updated = candidate
        updated.confidence = breakdown.finalScore
        self.candidate = updated
        self.breakdown = breakdown
    }
}

/// A single selectable field change for interactive auto-tag diff approval.
public struct SelectableTagDiffItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { entry.id }
    public var entry: TagDiffEntry
    public var isSelected: Bool

    public init(entry: TagDiffEntry, isSelected: Bool = true) {
        self.entry = entry
        self.isSelected = isSelected
    }
}

/// Field-level diff plan between a local `Track` and an `AutoTagCandidate`.
/// Users can toggle individual fields on/off before generating the final `TagDiffPreview` or applying changes.
public struct AutoTagDiffPlan: Codable, Sendable, Hashable {
    public let trackID: UUID
    public let candidate: AutoTagCandidate
    public var items: [SelectableTagDiffItem]

    public init(trackID: UUID, candidate: AutoTagCandidate, items: [SelectableTagDiffItem]) {
        self.trackID = trackID
        self.candidate = candidate
        self.items = items
    }

    public mutating func setSelected(_ selected: Bool, forField field: TagField, customKey: String? = nil) {
        for idx in items.indices {
            if items[idx].entry.field == field && items[idx].entry.customKey == customKey {
                items[idx].isSelected = selected
            }
        }
    }

    public mutating func setAllSelected(_ selected: Bool) {
        for idx in items.indices {
            items[idx].isSelected = selected
        }
    }

    public var selectedItems: [SelectableTagDiffItem] {
        items.filter(\.isSelected)
    }

    public func toTagDiffPreview(onlySelected: Bool = true) -> TagDiffPreview {
        let chosen = onlySelected ? selectedItems.map(\.entry) : items.map(\.entry)
        var warnings: [String] = []
        if candidate.confidence < 0.65 {
            warnings.append(String(localized: "Low confidence match (\(Int(clamped: (candidate.confidence * 100).rounded()))%). Review fields carefully."))
        }
        return TagDiffPreview(
            operationName: String(localized: "Auto-Tag from \(candidate.sourceName)"),
            entries: chosen,
            affectedTrackCount: chosen.isEmpty ? 0 : 1,
            warnings: warnings
        )
    }

    /// Returns a mutated copy of `track` with ONLY the selected diff fields applied.
    public func applySelected(to track: Track) -> Track {
        var updated = track
        for item in selectedItems {
            let entry = item.entry
            // A space typed behind a number would make it none, and the old one would be lost.
            let value = entry.newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch entry.field {
            case .title:
                updated.title = value
            case .artist:
                updated.artists = Self.splitMultiValue(value)
            case .album:
                updated.album = value
            case .albumArtist:
                updated.albumArtists = Self.splitMultiValue(value)
            case .genre:
                updated.genres = Self.splitMultiValue(value)
            case .year:
                updated.year = Int(value)
            case .releaseDate:
                updated.releaseDate = value
            case .trackNumber:
                updated.trackNumber = Int(value)
            case .trackTotal:
                updated.trackTotal = Int(value)
            case .discNumber:
                updated.discNumber = Int(value)
            case .discTotal:
                updated.discTotal = Int(value)
            case .recordLabel:
                updated.recordLabel = value
            case .catalogNumber:
                updated.catalogNumber = value
            case .barcode:
                updated.barcode = value
            case .isrc:
                updated.isrc = value
            case .custom:
                if let key = entry.customKey {
                    switch key {
                    case "MUSICBRAINZ_RECORDINGID":
                        updated.musicBrainzRecordingID = value
                    case "MUSICBRAINZ_RELEASEID":
                        updated.musicBrainzReleaseID = value
                    case "MUSICBRAINZ_ARTISTID":
                        updated.musicBrainzArtistID = value
                    case "DISCOGS_RELEASE_ID":
                        updated.discogsReleaseID = value
                    default:
                        updated.customFields[key] = Self.splitMultiValue(value)
                    }
                }
            default:
                break
            }
        }
        return updated
    }

    private static func splitMultiValue(_ value: String) -> [String] {
        value
            .components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Aggregates auto-tag lookup providers, scores candidates transparently, and produces selectable tag diffs.
public final class AutoTagMatcher: Sendable {
    private let musicBrainzClient: MusicBrainzClient?
    private let discogsClient: DiscogsClient?

    public init(
        musicBrainzClient: MusicBrainzClient? = nil,
        discogsClient: DiscogsClient? = nil
    ) {
        self.musicBrainzClient = musicBrainzClient
        self.discogsClient = discogsClient
    }

    // MARK: - String Similarity

    /// Normalizes a metadata string (diacritic-folded, lowercased, punctuation-stripped, whitespace-collapsed).
    public static func normalizeForComparison(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
            .lowercased()

        // Normalize common featuring notations so "feat." / "ft." compare consistently
        let replaced = folded
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "feat.", with: "feat")
            .replacingOccurrences(of: "ft.", with: "feat")

        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in replaced.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                scalars.append(" ")
                lastWasSpace = true
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// Exact Levenshtein edit distance between two strings (after normalization if desired).
    public static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        levenshteinDistance(Array(lhs), Array(rhs))
    }

    static func levenshteinDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost
                )
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// Normalized Levenshtein similarity in `0.0...1.0`.
    public static func normalizedLevenshteinSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let normA = normalizeForComparison(lhs)
        let normB = normalizeForComparison(rhs)
        if normA.isEmpty && normB.isEmpty { return 1.0 }
        if normA.isEmpty || normB.isEmpty { return 0.0 }
        if normA == normB { return 1.0 }
        let dist = levenshteinDistance(normA, normB)
        let maxLen = max(normA.count, normB.count)
        return max(0.0, min(1.0, 1.0 - (Double(dist) / Double(maxLen))))
    }

    // MARK: - Confidence Scoring

    /// Computes a transparent confidence breakdown in `0.0...1.0` for `candidate` against `track`.
    public func score(candidate: AutoTagCandidate, against track: Track) -> AutoTagScoreBreakdown {
        let trackTitle = track.displayTitle
        let candTitle = candidate.title ?? ""
        let titleSim = candTitle.isEmpty ? 0.0 : Self.normalizedLevenshteinSimilarity(trackTitle, candTitle)

        // Compare artist against both primaryArtist and full artistDisplay, taking the best score
        let candArtistJoined = candidate.artists.joined(separator: " ")
        let trackArtistCandidates = [track.primaryArtist, track.artistDisplay].filter { !$0.isEmpty }
        let candArtistCandidates = ([candArtistJoined] + candidate.artists).filter { !$0.isEmpty }
        let artistSim: Double
        if trackArtistCandidates.isEmpty || candArtistCandidates.isEmpty {
            artistSim = 0.0
        } else {
            var best = 0.0
            for ta in trackArtistCandidates {
                for ca in candArtistCandidates {
                    best = max(best, Self.normalizedLevenshteinSimilarity(ta, ca))
                }
            }
            artistSim = best
        }

        let hasTrackAlbum = !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasCandAlbum = !(candidate.album?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let albumSim: Double = (hasTrackAlbum && hasCandAlbum)
            ? Self.normalizedLevenshteinSimilarity(track.album, candidate.album ?? "")
            : 0.0

        // Dynamically weight title/artist/album depending on which metadata is present
        let baseSimilarity: Double
        if hasTrackAlbum && hasCandAlbum {
            baseSimilarity = (titleSim * 0.45) + (artistSim * 0.35) + (albumSim * 0.20)
        } else if !trackArtistCandidates.isEmpty && !candArtistCandidates.isEmpty {
            baseSimilarity = (titleSim * 0.58) + (artistSim * 0.42)
        } else {
            baseSimilarity = titleSim
        }

        // Duration delta penalty (0.0 for <= 2s delta, ramping smoothly up to 0.25 at >= 30s delta)
        let durationPenalty: Double
        let trackDur = track.effectiveDurationSeconds
        if trackDur > 0, let candDur = candidate.durationSeconds, candDur > 0 {
            let delta = abs(trackDur - candDur)
            if delta <= 2.0 {
                durationPenalty = 0.0
            } else {
                let normalizedDelta = min(1.0, (delta - 2.0) / 28.0)
                durationPenalty = normalizedDelta * 0.25
            }
        } else {
            durationPenalty = 0.0
        }

        // Track number (and optional disc number) match bonus / mild mismatch penalty
        var trackBonus = 0.0
        if let localTrackNum = track.trackNumber, let candTrackNum = candidate.trackNumber {
            if localTrackNum == candTrackNum {
                trackBonus += 0.08
                if let localDisc = track.discNumber, let candDisc = candidate.discNumber, localDisc == candDisc {
                    trackBonus += 0.02
                }
            } else {
                trackBonus -= 0.04
            }
        }

        // Source prior bonus: AcoustID acoustic fingerprint carries strong independent evidence
        let sourcePriorBonus: Double
        if candidate.sourceName.lowercased() == "acoustid" {
            sourcePriorBonus = max(0.0, min(1.0, candidate.confidence)) * 0.15
        } else {
            sourcePriorBonus = 0.0
        }

        let rawScore: Double
        if candidate.sourceName.lowercased() == "acoustid" && candTitle.isEmpty {
            rawScore = candidate.confidence - durationPenalty
        } else {
            rawScore = baseSimilarity - durationPenalty + trackBonus + sourcePriorBonus
        }

        let clamped = max(0.0, min(1.0, rawScore))
        return AutoTagScoreBreakdown(
            titleSimilarity: titleSim,
            artistSimilarity: artistSim,
            albumSimilarity: albumSim,
            durationPenalty: durationPenalty,
            trackNumberBonus: trackBonus,
            sourcePriorBonus: sourcePriorBonus,
            finalScore: clamped
        )
    }

    /// Combines, deduplicates, scores, and sorts candidates descending by confidence.
    public func combineAndRank(
        candidates: [AutoTagCandidate],
        for track: Track
    ) -> [ScoredAutoTagCandidate] {
        // Deduplicate by external IDs (merging complementary fields if duplicated)
        var mergedByKey: [String: AutoTagCandidate] = [:]
        var orderKeys: [String] = []

        for cand in candidates {
            let key = deduplicationKey(for: cand)
            if let existing = mergedByKey[key] {
                mergedByKey[key] = mergeCandidates(primary: existing, secondary: cand)
            } else {
                mergedByKey[key] = cand
                orderKeys.append(key)
            }
        }

        let scored = orderKeys.compactMap { mergedByKey[$0] }.map { cand -> ScoredAutoTagCandidate in
            let breakdown = score(candidate: cand, against: track)
            return ScoredAutoTagCandidate(candidate: cand, breakdown: breakdown)
        }

        return scored.sorted { Self.rank($0, for: track).lexicographicallyPrecedes(Self.rank($1, for: track)) }
    }

    /// Well known songs match dozens of editions equally well. The one of the song's own year comes first, then the album
    /// itself before collections and singles, then the oldest: nobody wants the year of a new pressing by default.
    private static func rank(_ match: ScoredAutoTagCandidate, for track: Track) -> [Double] {
        let candidate = match.candidate
        // 1959-08-17 as 19590817, and a year alone as 19599999: after the days of the same year.
        let digits = (candidate.releaseDate ?? candidate.year.map(String.init) ?? "").filter(\.isNumber).prefix(8)
        return [
            -(match.breakdown.finalScore * 1_000).rounded(),
            track.year != nil && candidate.year == track.year ? 0 : 1,
            candidate.isStudioAlbum == true ? 0 : 1,
            Double(digits + String(repeating: "9", count: 8 - digits.count)) ?? .infinity,
            candidate.sourceName == "Discogs" ? 1 : 0
        ]
    }

    /// Asks the chosen services about `query` at the same time and ranks their answers against `track`.
    /// Throws when nothing was found and a service couldn't be asked, so "no match" always means there is none.
    public func lookUp(
        _ query: Track,
        for track: Track,
        useMusicBrainz: Bool = true,
        useDiscogs: Bool = true,
        chromaprint: (fingerprint: String, durationSeconds: Int)? = nil,
        acoustIDAPIKey: String = "",
        discogsToken: String? = nil
    ) async throws -> [ScoredAutoTagCandidate] {
        let title = query.displayTitle
        let artist = query.primaryArtist.isEmpty ? nil : query.primaryArtist
        let album = query.album.isEmpty ? nil : query.album
        let isrc = query.isrc

        var answers: [Result<[AutoTagCandidate], Error>] = []
        await withTaskGroup(of: Result<[AutoTagCandidate], Error>.self) { group in
            func ask(_ lookup: @escaping @Sendable () async throws -> [AutoTagCandidate]) {
                group.addTask {
                    do { return .success(try await lookup()) } catch { return .failure(error) }
                }
            }
            if useMusicBrainz, let musicBrainzClient {
                ask { try await musicBrainzClient.searchRecordings(title: title, artist: artist, album: album, isrc: isrc, limit: 100) }
            }
            if let chromaprint, chromaprint.durationSeconds > 0, !acoustIDAPIKey.isEmpty, let musicBrainzClient {
                let (fingerprint, seconds) = chromaprint
                ask { try await musicBrainzClient.lookupAcoustID(fingerprint: fingerprint, durationSeconds: seconds, clientAPIKey: acoustIDAPIKey) }
            }
            if useDiscogs, let discogsClient {
                ask {
                    try await discogsClient.searchTrackCandidates(
                        title: title, artist: artist, album: album, maxReleaseExpansions: 2, token: discogsToken
                    )
                }
            }
            for await answer in group { answers.append(answer) }
        }

        let found = answers.flatMap { (try? $0.get()) ?? [] }
        if found.isEmpty {
            for case .failure(let error) in answers { throw error }
        }
        return Array(combineAndRank(candidates: found, for: track).prefix(50))
    }

    // MARK: - Field-Level Diff Generation

    /// Builds an interactive `AutoTagDiffPlan` with selectable field entries between `track` and `candidate`.
    public func buildDiffPlan(
        for track: Track,
        candidate: AutoTagCandidate,
        includedFields: Set<TagField>? = nil
    ) -> AutoTagDiffPlan {
        var items: [SelectableTagDiffItem] = []
        // The same album, only a newer edition: the song keeps its older year unless the listener ticks the new one.
        let isNewPressing = track.year.map { $0 < candidate.year ?? 0 } ?? false
            && Self.normalizeForComparison(track.album) == Self.normalizeForComparison(candidate.album ?? "")

        func appendIfChanged(
            field: TagField,
            customKey: String? = nil,
            oldValue: String,
            newValue: String?
        ) {
            guard let rawNew = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawNew.isEmpty else {
                return
            }
            let trimmedOld = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedOld != rawNew else { return }
            let entry = TagDiffEntry(
                trackID: track.id,
                trackDisplayTitle: track.displayTitle,
                filePath: track.filePath,
                field: field,
                customKey: customKey,
                oldValue: trimmedOld,
                newValue: rawNew
            )
            // "Jazz" says enough. The long list of a service replaces it only when the listener ticks it.
            let keepsGenre = field == .genre && !trimmedOld.isEmpty
            // "1959" says less than "1959-08-17".
            let keepsDate = field == .releaseDate && trimmedOld.hasPrefix(rawNew)
            let isSelected = includedFields.map { $0.contains(field) } ?? !(keepsGenre || keepsDate || isNewPressing && [.year, .releaseDate].contains(field))
            items.append(SelectableTagDiffItem(entry: entry, isSelected: isSelected))
        }

        appendIfChanged(field: .title, oldValue: track.title, newValue: candidate.title)
        appendIfChanged(
            field: .artist,
            oldValue: track.artistDisplay,
            newValue: candidate.artists.isEmpty ? nil : candidate.artists.joined(separator: "; ")
        )
        appendIfChanged(field: .album, oldValue: track.album, newValue: candidate.album)
        appendIfChanged(
            field: .albumArtist,
            oldValue: track.albumArtists.joined(separator: "; "),
            newValue: candidate.albumArtists.isEmpty ? nil : candidate.albumArtists.joined(separator: "; ")
        )
        appendIfChanged(
            field: .genre,
            oldValue: track.genreDisplay,
            newValue: candidate.genres.isEmpty ? nil : candidate.genres.joined(separator: "; ")
        )
        appendIfChanged(field: .year, oldValue: track.year.map(String.init) ?? "", newValue: candidate.year.map(String.init))
        appendIfChanged(field: .releaseDate, oldValue: track.releaseDate ?? "", newValue: candidate.releaseDate)
        appendIfChanged(field: .trackNumber, oldValue: track.trackNumber.map(String.init) ?? "", newValue: candidate.trackNumber.map(String.init))
        appendIfChanged(field: .trackTotal, oldValue: track.trackTotal.map(String.init) ?? "", newValue: candidate.trackTotal.map(String.init))
        appendIfChanged(field: .discNumber, oldValue: track.discNumber.map(String.init) ?? "", newValue: candidate.discNumber.map(String.init))
        appendIfChanged(field: .discTotal, oldValue: track.discTotal.map(String.init) ?? "", newValue: candidate.discTotal.map(String.init))
        appendIfChanged(field: .recordLabel, oldValue: track.recordLabel ?? "", newValue: candidate.recordLabel)
        appendIfChanged(field: .catalogNumber, oldValue: track.catalogNumber ?? "", newValue: candidate.catalogNumber)
        appendIfChanged(field: .barcode, oldValue: track.barcode ?? "", newValue: candidate.barcode)
        appendIfChanged(field: .isrc, oldValue: track.isrc ?? "", newValue: candidate.isrc)

        // External database IDs represented cleanly via `.custom` entries
        appendIfChanged(
            field: .custom,
            customKey: "MUSICBRAINZ_RECORDINGID",
            oldValue: track.musicBrainzRecordingID ?? "",
            newValue: candidate.musicBrainzRecordingID
        )
        appendIfChanged(
            field: .custom,
            customKey: "MUSICBRAINZ_RELEASEID",
            oldValue: track.musicBrainzReleaseID ?? "",
            newValue: candidate.musicBrainzReleaseID
        )
        appendIfChanged(
            field: .custom,
            customKey: "MUSICBRAINZ_ARTISTID",
            oldValue: track.musicBrainzArtistID ?? "",
            newValue: candidate.musicBrainzArtistID
        )
        appendIfChanged(
            field: .custom,
            customKey: "DISCOGS_RELEASE_ID",
            oldValue: track.discogsReleaseID ?? "",
            newValue: candidate.discogsReleaseID
        )

        return AutoTagDiffPlan(trackID: track.id, candidate: candidate, items: items)
    }

    /// Directly generates a `TagDiffPreview` between `track` and `candidate`.
    public func generateDiffPreview(
        for track: Track,
        candidate: AutoTagCandidate,
        includedFields: Set<TagField>? = nil
    ) -> TagDiffPreview {
        buildDiffPlan(for: track, candidate: candidate, includedFields: includedFields)
            .toTagDiffPreview(onlySelected: true)
    }

    // MARK: - Deduplication Helpers

    private func deduplicationKey(for candidate: AutoTagCandidate) -> String {
        if let recID = candidate.musicBrainzRecordingID, let relID = candidate.musicBrainzReleaseID {
            return "mb:\(recID):\(relID)"
        }
        if let discogsID = candidate.discogsReleaseID {
            return "dg:\(discogsID):\(candidate.discNumber ?? 0):\(candidate.trackNumber ?? 0):\(Self.normalizeForComparison(candidate.title ?? ""))"
        }
        return "\(candidate.sourceName.lowercased()):\(Self.normalizeForComparison(candidate.title ?? "")):\(Self.normalizeForComparison(candidate.artists.joined(separator: " "))):\(Self.normalizeForComparison(candidate.album ?? ""))"
    }

    private func mergeCandidates(primary: AutoTagCandidate, secondary: AutoTagCandidate) -> AutoTagCandidate {
        let base = primary.confidence >= secondary.confidence ? primary : secondary
        let other = primary.confidence >= secondary.confidence ? secondary : primary
        return AutoTagCandidate(
            id: base.id,
            sourceName: base.sourceName,
            confidence: max(base.confidence, other.confidence),
            title: base.title ?? other.title,
            artists: base.artists.isEmpty ? other.artists : base.artists,
            album: base.album ?? other.album,
            albumArtists: base.albumArtists.isEmpty ? other.albumArtists : base.albumArtists,
            genres: base.genres.isEmpty ? other.genres : base.genres,
            year: base.year ?? other.year,
            releaseDate: base.releaseDate ?? other.releaseDate,
            trackNumber: base.trackNumber ?? other.trackNumber,
            trackTotal: base.trackTotal ?? other.trackTotal,
            discNumber: base.discNumber ?? other.discNumber,
            discTotal: base.discTotal ?? other.discTotal,
            recordLabel: base.recordLabel ?? other.recordLabel,
            catalogNumber: base.catalogNumber ?? other.catalogNumber,
            barcode: base.barcode ?? other.barcode,
            isrc: base.isrc ?? other.isrc,
            musicBrainzRecordingID: base.musicBrainzRecordingID ?? other.musicBrainzRecordingID,
            musicBrainzReleaseID: base.musicBrainzReleaseID ?? other.musicBrainzReleaseID,
            musicBrainzArtistID: base.musicBrainzArtistID ?? other.musicBrainzArtistID,
            discogsReleaseID: base.discogsReleaseID ?? other.discogsReleaseID,
            coverArtURL: base.coverArtURL ?? other.coverArtURL,
            durationSeconds: base.durationSeconds ?? other.durationSeconds,
            isStudioAlbum: base.isStudioAlbum ?? other.isStudioAlbum
        )
    }
}
