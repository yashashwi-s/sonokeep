import Foundation
import SonoKeepCore

public struct GenreStat: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var count: Int
    public var trackIDs: [UUID]

    public init(name: String, count: Int, trackIDs: [UUID]) {
        self.name = name
        self.count = count
        self.trackIDs = trackIDs
    }
}

public struct GenreSuggestion: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(sourceGenre)->\(suggestedTargets.joined(separator: ";"))" }
    public var sourceGenre: String
    public var suggestedTargets: [String]
    public var reason: String
    public var affectedCount: Int

    public init(sourceGenre: String, suggestedTargets: [String], reason: String, affectedCount: Int) {
        self.sourceGenre = sourceGenre
        self.suggestedTargets = suggestedTargets
        self.reason = reason
        self.affectedCount = affectedCount
    }
}

public enum GenreCleanupEngine {

    private static let canonicalAliases: [String: String] = [
        "electronica": "Electronic",
        "hiphop": "Hip-Hop",
        "hip hop": "Hip-Hop",
        "hip-hop": "Hip-Hop",
        "rap & hip-hop": "Hip-Hop",
        "hip-hop/rap": "Hip-Hop",
        "r&b": "R&B",
        "r & b": "R&B",
        "rnb": "R&B",
        "r'n'b": "R&B",
        "rhythm and blues": "R&B",
        "rhythm & blues": "R&B",
        "drum and bass": "Drum & Bass",
        "drum n bass": "Drum & Bass",
        "drum 'n' bass": "Drum & Bass",
        "dnb": "Drum & Bass",
        "d&b": "Drum & Bass",
        "alt rock": "Alternative Rock",
        "alt-rock": "Alternative Rock",
        "alt. rock": "Alternative Rock",
        "alternative rock": "Alternative Rock",
        "indie rock": "Indie Rock",
        "indie-rock": "Indie Rock",
        "post rock": "Post-Rock",
        "post-rock": "Post-Rock",
        "post punk": "Post-Punk",
        "post-punk": "Post-Punk",
        "trip hop": "Trip-Hop",
        "trip-hop": "Trip-Hop",
        "lo fi": "Lo-Fi",
        "lofi": "Lo-Fi",
        "lo-fi": "Lo-Fi",
        "synth pop": "Synthpop",
        "synth-pop": "Synthpop",
        "soundtracks": "Soundtrack",
        "ost": "Soundtrack",
        "film score": "Soundtrack",
        "rock & roll": "Rock & Roll",
        "rock and roll": "Rock & Roll",
        "rock'n'roll": "Rock & Roll",
        "prog rock": "Progressive Rock",
        "prog-rock": "Progressive Rock",
        "psychedelic rock": "Psychedelic Rock",
        "psych rock": "Psychedelic Rock",
        "heavy metal": "Heavy Metal",
        "black metal": "Black Metal",
        "death metal": "Death Metal",
        "classic rock": "Classic Rock",
        "hard rock": "Hard Rock",
        "singer/songwriter": "Singer-Songwriter",
        "singer songwriter": "Singer-Songwriter"
    ]

    /// Preserved compound genre names that must NOT be auto-split on "/" or "&".
    private static let atomicCompoundGenres: Set<String> = [
        "r&b", "drum & bass", "rock & roll", "rhythm & blues",
        "singer-songwriter", "singer/songwriter", "hip-hop/rap",
        "folk, world, & country", "folk, world & country"
    ]

    public static func analyzeGenres(tracks: [Track]) -> [GenreStat] {
        var bucket: [String: [UUID]] = [:]
        for track in tracks {
            for genre in track.genres {
                let g = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !g.isEmpty else { continue }
                bucket[g, default: []].append(track.id)
            }
        }
        return bucket.map { GenreStat(name: $0.key, count: $0.value.count, trackIDs: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    public static func suggestCleanups(tracks: [Track]) -> [GenreSuggestion] {
        let stats = analyzeGenres(tracks: tracks)
        var suggestions: [GenreSuggestion] = []
        var alreadySuggested: Set<String> = []

        // 1. Compound delimiter splits (e.g. "Rock/Pop", "Jazz; Soul", "Ambient, Electronic")
        let splitDelimiters = ["/", ";", ",", "|"]
        for stat in stats {
            let lower = stat.name.lowercased()
            if atomicCompoundGenres.contains(lower) { continue }
            for delim in splitDelimiters where stat.name.contains(delim) {
                let parts = stat.name.components(separatedBy: delim)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count >= 2 {
                    let normalized = parts.map { canonicalAliases[$0.lowercased()] ?? $0 }
                    suggestions.append(GenreSuggestion(
                        sourceGenre: stat.name,
                        suggestedTargets: normalized,
                        reason: String(localized: "Compound genre separated by '\(delim)'"),
                        affectedCount: stat.count
                    ))
                    alreadySuggested.insert(stat.name)
                    break
                }
            }
        }

        // 2. Known canonical alias matches (e.g. "Electronica" -> "Electronic", "R & B" -> "R&B", "hip hop" -> "Hip-Hop")
        for stat in stats where !alreadySuggested.contains(stat.name) {
            let key = normalizeKey(stat.name)
            if let canonical = canonicalAliases[stat.name.lowercased()] ?? canonicalAliases[key],
               canonical != stat.name {
                suggestions.append(GenreSuggestion(
                    sourceGenre: stat.name,
                    suggestedTargets: [canonical],
                    reason: String(localized: "Standard alias / formatting normalization"),
                    affectedCount: stat.count
                ))
                alreadySuggested.insert(stat.name)
            }
        }

        // 3. Case / spacing / hyphen variant clusters within the library itself
        var clusters: [String: [GenreStat]] = [:]
        for stat in stats where !alreadySuggested.contains(stat.name) {
            let k = compactClusterKey(stat.name)
            clusters[k, default: []].append(stat)
        }

        for (_, cluster) in clusters where cluster.count > 1 {
            // Highest count variant (stats already sorted by count desc) becomes canonical
            let canonical = cluster[0].name
            for variant in cluster.dropFirst() {
                suggestions.append(GenreSuggestion(
                    sourceGenre: variant.name,
                    suggestedTargets: [canonical],
                    reason: String(localized: "Variant of '\(canonical)' (case/spacing/hyphen mismatch)"),
                    affectedCount: variant.count
                ))
                alreadySuggested.insert(variant.name)
            }
        }

        return suggestions.sorted { lhs, rhs in
            if lhs.affectedCount != rhs.affectedCount { return lhs.affectedCount > rhs.affectedCount }
            return lhs.sourceGenre < rhs.sourceGenre
        }
    }

    public static func previewMerge(
        tracks: [Track],
        mapping: [String: String],
        caseInsensitive: Bool = true
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var lookup: [String: String] = [:]
        for (src, dst) in mapping {
            let key = caseInsensitive ? src.lowercased() : src
            lookup[key] = dst.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var updated = tracks
        for i in updated.indices {
            var newGenres: [String] = []
            for g in updated[i].genres {
                let key = caseInsensitive ? g.lowercased() : g
                let mapped = lookup[key] ?? g
                if !mapped.isEmpty {
                    TagParseHelpers.appendUnique(mapped, to: &newGenres)
                }
            }
            updated[i].genres = newGenres
        }

        let preview = TagWorkbench.buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Merge Genres"))
        return (updated, preview)
    }

    public static func previewSplitDelimiters(
        tracks: [Track],
        delimiters: [String] = ["/", ";", ",", "|"]
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks
        for i in updated.indices {
            var newGenres: [String] = []
            for g in updated[i].genres {
                if atomicCompoundGenres.contains(g.lowercased()) {
                    TagParseHelpers.appendUnique(g, to: &newGenres)
                    continue
                }
                var pieces = [g]
                for delim in delimiters where !delim.isEmpty {
                    pieces = pieces.flatMap { $0.components(separatedBy: delim) }
                }
                for p in pieces {
                    let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        TagParseHelpers.appendUnique(trimmed, to: &newGenres)
                    }
                }
            }
            updated[i].genres = newGenres
        }

        let preview = TagWorkbench.buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Split Compound Genres"))
        return (updated, preview)
    }

    private static func normalizeKey(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compactClusterKey(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"[\s\-_]+"#, with: "", options: .regularExpression)
    }
}
