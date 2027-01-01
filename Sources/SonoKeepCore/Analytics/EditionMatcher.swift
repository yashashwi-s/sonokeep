import Foundation

// MARK: - Wave L1 Edition Matching (matcher-only title normalization + tiered candidates)

/// Matcher-only title normalizer that strips edition suffixes such as `"(2014 Remaster)"`,
/// `"[Deluxe Edition]"`, `"(24-96)"`, or `" - 2011 Remaster"`.
///
/// Only trailing bracketed groups and trailing dash suffixes whose text names an edition are
/// removed, so real titles such as `"Remaster"`, `"Deluxe"`, or `"Mono"` stay intact. The result is
/// never empty: if stripping would remove everything, the original title is kept.
/// `AlbumGrouper` deliberately does **not** use this (editions must stay separate albums).
public enum EditionTitleNormalizer {
    private static let bracketSuffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]\s*$"#,
        options: []
    )

    private static let dashSuffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s+[-–—]\s+([^-–—]+?)\s*$"#,
        options: []
    )

    private static let discogsArtistNumberRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*\(\d+\)\s*$"#,
        options: []
    )

    private static let editionKeywordRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:re-?master(?:ed)?|deluxe|edition|anniversary|expanded|mono|stereo|mfsl|mofi|mobile\s+fidelity|sacd|hdcd|shm-cd|xrcd|vinyl(?:\s+rip)?|needle[\s-]?drop|bonus\s+track|hi[\s-]?res|(?:16|24|32)[\s-]?bit|(?:44(?:\.1)?|48|88(?:\.2)?|96|176(?:\.4)?|192|352(?:\.8)?|384)\s?khz|(?:16|24|32)\s?[-/]\s?(?:44(?:\.1)?|48|88(?:\.2)?|96|176(?:\.4)?|192|352(?:\.8)?|384))\b"#,
        options: [.caseInsensitive]
    )

    /// `true` when `text` (the inside of a suffix) names an edition rather than a version or a title.
    public static func isEditionQualifier(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = editionKeywordRegex else { return false }
        let ns = trimmed as NSString
        return regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// Removes trailing edition suffixes and returns the display-cased base title plus the removed
    /// qualifiers (outermost last), for example `("Help!", ["Remastered", "Deluxe Edition"])`.
    public static func split(_ raw: String) -> (base: String, qualifiers: [String]) {
        let original = AlbumGrouper.cleanDisplayString(raw)
        var current = original
        var removed: [String] = []
        for _ in 0..<6 {
            guard let (base, qualifier) = stripOnce(current) else { break }
            let trimmedBase = base.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:,")))
            guard !trimmedBase.isEmpty else { break }
            current = trimmedBase
            removed.insert(qualifier, at: 0)
        }
        return (current.isEmpty ? original : current, removed)
    }

    /// Display-cased title with edition suffixes removed.
    public static func strippedTitle(_ raw: String) -> String {
        split(raw).base
    }

    /// Edition qualifier text that was removed, for example `"2014 Remaster"`, or `nil`.
    public static func editionQualifier(_ raw: String) -> String? {
        let qualifiers = split(raw).qualifiers
        return qualifiers.isEmpty ? nil : qualifiers.joined(separator: " · ")
    }

    /// Matching key: edition suffixes removed, Unicode NFC, case and diacritics folded, whitespace collapsed.
    public static func normalize(_ raw: String) -> String {
        foldedKey(strippedTitle(raw))
    }

    /// Case/diacritic-folded, whitespace-collapsed key without edition stripping.
    public static func foldedKey(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
        let collapsed = folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:"))
    }

    /// Normalized artist key for edition matching (Discogs `"Name (2)"` numbering and `*` removed).
    public static func normalizeArtist(_ raw: String) -> String {
        var s = AlbumGrouper.cleanDisplayString(raw)
        if let regex = discogsArtistNumberRegex {
            let ns = s as NSString
            s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        while s.hasSuffix("*") { s.removeLast() }
        var key = foldedKey(s).replacingOccurrences(of: " & ", with: " and ")
        if key.hasPrefix("the ") { key.removeFirst(4) }
        return key
    }

    private static func stripOnce(_ title: String) -> (base: String, qualifier: String)? {
        let ns = title as NSString
        let full = NSRange(location: 0, length: ns.length)
        for regex in [bracketSuffixRegex, dashSuffixRegex].compactMap({ $0 }) {
            guard let match = regex.firstMatch(in: title, range: full),
                  match.range.location > 0,
                  match.numberOfRanges > 1,
                  match.range(at: 1).location != NSNotFound else { continue }
            let inner = ns.substring(with: match.range(at: 1))
            guard isEditionQualifier(inner) else { continue }
            let base = ns.substring(to: match.range.location)
            return (base, inner.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}

/// Candidate tier, strongest first (`recordingID > isrc > fingerprint > normalizedTitleAndDuration`).
public enum EditionMatchConfidence: Int, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case recordingID = 0
    case isrc = 1
    case fingerprint = 2
    case normalizedTitleAndDuration = 3

    public static func < (lhs: EditionMatchConfidence, rhs: EditionMatchConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .recordingID: return String(localized: "Same recording (MusicBrainz)")
        case .isrc: return String(localized: "Same ISRC")
        case .fingerprint: return String(localized: "Audio fingerprint")
        case .normalizedTitleAndDuration: return String(localized: "Title and duration")
        }
    }
}

/// Another local file that is probably a different edition of the same recording.
public struct EditionCandidate: Sendable, Hashable, Identifiable {
    public let track: Track
    public let confidence: EditionMatchConfidence
    /// Fingerprint similarity in `0...1` when computed.
    public let fingerprintSimilarity: Double?
    /// `candidate − reference` duration in seconds.
    public let durationDeltaSeconds: Double

    public var id: UUID { track.id }

    public init(track: Track, confidence: EditionMatchConfidence, fingerprintSimilarity: Double?, durationDeltaSeconds: Double) {
        self.track = track
        self.confidence = confidence
        self.fingerprintSimilarity = fingerprintSimilarity
        self.durationDeltaSeconds = durationDeltaSeconds
    }
}

/// Pure, deterministic edition matching for tracks and albums.
public enum EditionMatcher {
    public static let fingerprintSimilarityThreshold: Double = 0.80
    public static let titleDurationToleranceSeconds: Double = 4.0
    /// Position pairs with different titles are only accepted when durations agree this closely.
    public static let positionDurationToleranceSeconds: Double = 6.0

    public typealias FingerprintSimilarity = @Sendable (_ reference: Track, _ candidate: Track) -> Double?

    /// Finds other editions of `reference` in `library`, best first.
    /// - Parameter fingerprintSimilarity: optional scorer (for example `AudioFingerprinter.similarity`).
    ///   Without it, identical non-empty `audioFingerprint` strings count as similarity `1.0`.
    public static func findCandidates(
        for reference: Track,
        in library: [Track],
        fingerprintSimilarity: FingerprintSimilarity? = nil,
        similarityThreshold: Double = EditionMatcher.fingerprintSimilarityThreshold
    ) -> [EditionCandidate] {
        let refRecording = normalizedIdentifier(reference.musicBrainzRecordingID)
        let refISRC = normalizedISRC(reference.isrc)
        let refTitle = EditionTitleNormalizer.normalize(reference.title)
        let refArtist = artistKey(reference)
        let refDuration = reference.effectiveDurationSeconds

        var results: [EditionCandidate] = []
        for candidate in library where candidate.id != reference.id {
            let delta = candidate.effectiveDurationSeconds - refDuration
            var similarity: Double?
            let tier: EditionMatchConfidence?

            if let refRecording, refRecording == normalizedIdentifier(candidate.musicBrainzRecordingID) {
                tier = .recordingID
            } else if let refISRC, refISRC == normalizedISRC(candidate.isrc) {
                tier = .isrc
            } else if let score = similarityScore(reference, candidate, scorer: fingerprintSimilarity), score >= similarityThreshold {
                similarity = score
                tier = .fingerprint
            } else if refDuration > 0, candidate.effectiveDurationSeconds > 0,
                      abs(delta) <= titleDurationToleranceSeconds,
                      !refTitle.isEmpty, !refArtist.isEmpty,
                      refArtist == artistKey(candidate),
                      refTitle == EditionTitleNormalizer.normalize(candidate.title) {
                tier = .normalizedTitleAndDuration
            } else {
                tier = nil
            }

            guard let tier else { continue }
            if similarity == nil, tier != .fingerprint {
                similarity = similarityScore(reference, candidate, scorer: fingerprintSimilarity)
            }
            results.append(EditionCandidate(track: candidate, confidence: tier, fingerprintSimilarity: similarity, durationDeltaSeconds: delta))
        }

        return results.sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence < rhs.confidence }
            let ls = lhs.fingerprintSimilarity ?? -1
            let rs = rhs.fingerprintSimilarity ?? -1
            if ls != rs { return ls > rs }
            let ld = abs(lhs.durationDeltaSeconds)
            let rd = abs(rhs.durationDeltaSeconds)
            if ld != rd { return ld < rd }
            return lhs.track.id.uuidString < rhs.track.id.uuidString
        }
    }

    /// The first of `tracks` that has another edition in `library`: the first one for which `findCandidates` finds anything.
    /// Goes through the library once, and not once for every song of the album.
    public static func firstWithAnotherEdition(among tracks: [Track], in library: [Track]) -> Track? {
        // The places of the songs by everything that can make two songs the same recording.
        var byRecording: [String: [Int]] = [:]
        var byISRC: [String: [Int]] = [:]
        var byFingerprint: [String: [Int]] = [:]
        var byArtist: [String: [Int]] = [:]
        let titles = tracks.map { EditionTitleNormalizer.normalize($0.title) }
        let durations = tracks.map(\.effectiveDurationSeconds)
        for (place, track) in tracks.enumerated() {
            if let key = normalizedIdentifier(track.musicBrainzRecordingID) { byRecording[key, default: []].append(place) }
            if let key = normalizedISRC(track.isrc) { byISRC[key, default: []].append(place) }
            if let key = track.audioFingerprint, !key.isEmpty { byFingerprint[key, default: []].append(place) }
            let artist = artistKey(track)
            if durations[place] > 0, !titles[place].isEmpty, !artist.isEmpty { byArtist[artist, default: []].append(place) }
        }

        var first = tracks.count
        var placesByArtistName: [String: [Int]] = [:]
        for candidate in library {
            if first == 0 || Task.isCancelled { break }
            func look(_ places: [Int]?, _ isSame: (Int) -> Bool = { _ in true }) {
                guard let place = places?.first(where: { $0 < first && tracks[$0].id != candidate.id && isSame($0) }) else { return }
                first = place
            }
            if !byRecording.isEmpty, let key = normalizedIdentifier(candidate.musicBrainzRecordingID) { look(byRecording[key]) }
            if !byISRC.isEmpty, let key = normalizedISRC(candidate.isrc) { look(byISRC[key]) }
            if !byFingerprint.isEmpty, let key = candidate.audioFingerprint { look(byFingerprint[key]) }

            let duration = candidate.effectiveDurationSeconds
            guard !byArtist.isEmpty, duration > 0 else { continue }
            let name = candidate.primaryArtist.isEmpty ? candidate.albumArtistDisplay : candidate.primaryArtist
            let places: [Int]
            if let known = placesByArtistName[name] {
                places = known
            } else {
                places = byArtist[EditionTitleNormalizer.normalizeArtist(name)] ?? []
                placesByArtistName[name] = places
            }
            guard !places.isEmpty else { continue }
            var title: String?
            look(places) { place in
                guard abs(duration - durations[place]) <= titleDurationToleranceSeconds else { return false }
                let known = title ?? EditionTitleNormalizer.normalize(candidate.title)
                title = known
                return known == titles[place]
            }
        }
        return tracks.indices.contains(first) ? tracks[first] : nil
    }

    /// Pairs tracks of two album editions by recording ID, then disc/track position, then
    /// normalized title. Bonus tracks without a partner are listed in `unpairedFromA/B`.
    public static func pairAlbums(editionA: [Track], editionB: [Track]) -> AlbumEditionPairing {
        let orderedA = playOrder(editionA)
        let orderedB = playOrder(editionB)
        var pairedA = Set<UUID>()
        var pairedB = Set<UUID>()
        var rows: [AlbumEditionPairRow] = []

        func record(_ a: Track, _ b: Track, _ method: AlbumEditionPairingMethod) {
            pairedA.insert(a.id)
            pairedB.insert(b.id)
            rows.append(AlbumEditionPairRow(
                trackA: a.id,
                trackB: b.id,
                method: method,
                discNumber: a.discNumber,
                trackNumber: a.cueTrackNumber ?? a.trackNumber,
                title: EditionTitleNormalizer.strippedTitle(a.title)
            ))
        }

        // 1. MusicBrainz recording ID (first unpaired B in play order wins).
        for a in orderedA {
            guard let rid = normalizedIdentifier(a.musicBrainzRecordingID) else { continue }
            if let b = orderedB.first(where: { !pairedB.contains($0.id) && normalizedIdentifier($0.musicBrainzRecordingID) == rid }) {
                record(a, b, .recordingID)
            }
        }

        // 2. Disc/track position, guarded against reordered editions.
        for a in orderedA where !pairedA.contains(a.id) {
            guard let position = position(of: a) else { continue }
            guard let b = orderedB.first(where: { !pairedB.contains($0.id) && Self.position(of: $0) == position }) else { continue }
            let titleA = EditionTitleNormalizer.normalize(a.title)
            let titleB = EditionTitleNormalizer.normalize(b.title)
            let titlesAgree = titleA.isEmpty || titleB.isEmpty || titleA == titleB
            let durationsAgree = a.effectiveDurationSeconds > 0 && b.effectiveDurationSeconds > 0
                && abs(a.effectiveDurationSeconds - b.effectiveDurationSeconds) <= positionDurationToleranceSeconds
            if titlesAgree || durationsAgree {
                record(a, b, .discTrackPosition)
            }
        }

        // 3. Normalized title.
        for a in orderedA where !pairedA.contains(a.id) {
            let key = EditionTitleNormalizer.normalize(a.title)
            guard !key.isEmpty else { continue }
            if let b = orderedB.first(where: { !pairedB.contains($0.id) && EditionTitleNormalizer.normalize($0.title) == key }) {
                record(a, b, .normalizedTitle)
            }
        }

        let orderIndexA = Dictionary(orderedA.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows.sort { (orderIndexA[$0.trackA] ?? Int.max) < (orderIndexA[$1.trackA] ?? Int.max) }
        return AlbumEditionPairing(
            rows: rows,
            unpairedFromA: orderedA.filter { !pairedA.contains($0.id) }.map(\.id),
            unpairedFromB: orderedB.filter { !pairedB.contains($0.id) }.map(\.id)
        )
    }

    // MARK: Helpers

    /// Disc/track play order (CUE track number first), stable on input order.
    public static func playOrder(_ tracks: [Track]) -> [Track] {
        tracks.enumerated().sorted { lhs, rhs in
            let ld = lhs.element.discNumber ?? 1
            let rd = rhs.element.discNumber ?? 1
            if ld != rd { return ld < rd }
            let lt = lhs.element.cueTrackNumber ?? lhs.element.trackNumber ?? Int.max
            let rt = rhs.element.cueTrackNumber ?? rhs.element.trackNumber ?? Int.max
            if lt != rt { return lt < rt }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func position(of track: Track) -> String? {
        guard let number = track.cueTrackNumber ?? track.trackNumber, number > 0 else { return nil }
        return "\(track.discNumber ?? 1)-\(number)"
    }

    private static func artistKey(_ track: Track) -> String {
        let primary = track.primaryArtist.isEmpty ? track.albumArtistDisplay : track.primaryArtist
        return EditionTitleNormalizer.normalizeArtist(primary)
    }

    static func normalizedIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        return cleaned.count >= 12 ? cleaned : nil
    }

    private static func similarityScore(_ reference: Track, _ candidate: Track, scorer: FingerprintSimilarity?) -> Double? {
        if let scorer {
            return scorer(reference, candidate).flatMap { $0.isFinite ? $0 : nil }
        }
        guard let a = reference.audioFingerprint, let b = candidate.audioFingerprint, !a.isEmpty, a == b else {
            return nil
        }
        return 1.0
    }
}
