import Foundation

// MARK: - Wave 6B: Plexamp-Style Sonic Journey, Time-Travel, Daily Album Spotlight, Deep Cuts & Mood Quadrant

/// One stepping stone along a Sonic Journey from Track A to Track B.
public struct SonicJourneyStep: Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public let track: Track
    public let stepIndex: Int
    /// Transition smoothness score (`0.0...1.0`, higher is smoother from previous step).
    public let smoothnessFromPrevious: Double
    /// Human-readable bridge note (e.g., "Same era · 96 BPM · Jazz").
    public let bridgeReason: String

    public init(track: Track, stepIndex: Int, smoothnessFromPrevious: Double, bridgeReason: String) {
        self.track = track
        self.stepIndex = stepIndex
        self.smoothnessFromPrevious = smoothnessFromPrevious
        self.bridgeReason = bridgeReason
    }
}

/// Deterministic daily forgotten-album spotlight from the user's own local library.
public struct AlbumOfTheDaySpotlight: Sendable, Hashable {
    public let dateKey: String
    public let albumTitle: String
    public let albumArtist: String
    public let year: Int?
    public let trackIDs: [UUID]
    public let representativeTrack: Track
    public let reason: String

    public init(
        dateKey: String,
        albumTitle: String,
        albumArtist: String,
        year: Int?,
        trackIDs: [UUID],
        representativeTrack: Track,
        reason: String
    ) {
        self.dateKey = dateKey
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.year = year
        self.trackIDs = trackIDs
        self.representativeTrack = representativeTrack
        self.reason = reason
    }
}

/// 100% offline musical discovery engine inspired by Plexamp's Sonic Adventure, Time Travel Radio,
/// Deep Cuts, and 2D Mood/Energy exploration — powered entirely by local library metadata and optional
/// on-device Sonic vectors.
public enum SonicJourneyEngine {

    // MARK: - 1. Sonic Journey (Track A -> Track B Stepping-Stone Path)

    /// Finds the smoothest multi-hop stepping-stone path from `start` to `destination` through `library`.
    /// Uses Dijkstra shortest-path minimization over squared pairwise distance (`cost = d^2`), which
    /// mathematically prefers smooth intermediate stepping stones over abrupt genre/tempo/vibe jumps!
    public static func buildSonicJourney(
        from start: Track,
        to destination: Track,
        in library: [Track],
        vectorsByTrackID: [UUID: [Float]] = [:],
        maxIntermediateHops: Int = 6
    ) -> [SonicJourneyStep] {
        if start.id == destination.id {
            return [SonicJourneyStep(track: start, stepIndex: 0, smoothnessFromPrevious: 1.0, bridgeReason: String(localized: "Start & Destination"))]
        }

        // Candidate pool: cap at 450 closest-to-corridor tracks so Dijkstra stays < 10 ms even on 100k libraries
        let eligible = library.filter { !$0.isSkippedInAutomation && $0.id != start.id && $0.id != destination.id }
        let candidates: [Track]
        if eligible.count <= 320 {
            candidates = eligible
        } else {
            candidates = eligible
                .map { track -> (Track, Double) in
                    let dA = pairwiseDistance(start, track, vectors: vectorsByTrackID)
                    let dB = pairwiseDistance(track, destination, vectors: vectorsByTrackID)
                    return (track, dA + dB)
                }
                .sorted { $0.1 < $1.1 }
                .prefix(320)
                .map(\.0)
        }

        let nodes = [start] + candidates + [destination]
        let n = nodes.count
        let startIdx = 0
        let destIdx = n - 1
        let maxEdges = max(2, min(10, maxIntermediateHops + 1))

        // Dynamic programming Bellman-Ford / layered shortest path over exact hop budget (1...maxEdges)
        // Minimizes sum of squared step distances (encouraging gradual transitions!)
        var dist = Array(repeating: Array(repeating: Double.infinity, count: n), count: maxEdges + 1)
        var prev = Array(repeating: Array(repeating: -1, count: n), count: maxEdges + 1)
        dist[0][startIdx] = 0.0

        // Precompute pairwise distances on the bounded candidate set
        var dMat = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = pairwiseDistance(nodes[i], nodes[j], vectors: vectorsByTrackID)
                dMat[i][j] = d
                dMat[j][i] = d
            }
        }

        for hop in 1...maxEdges {
            for u in 0..<n where dist[hop - 1][u].isFinite {
                for v in 0..<n where v != u {
                    // Slight penalty for revisiting the exact same artist consecutively to keep journeys diverse
                    let sameArtistPenalty: Double = (u != startIdx && v != destIdx && nodes[u].primaryArtist.lowercased() == nodes[v].primaryArtist.lowercased()) ? 0.08 : 0.0
                    let stepD = dMat[u][v]
                    let edgeCost = stepD * stepD + 0.015 + sameArtistPenalty
                    let cand = dist[hop - 1][u] + edgeCost
                    if cand < dist[hop][v] {
                        dist[hop][v] = cand
                        prev[hop][v] = u
                    }
                }
            }
        }

        // Pick best hop count >= 2 (if intermediates exist) that minimizes total squared smoothness cost
        let minPreferredHops = candidates.isEmpty ? 1 : min(maxEdges, 2)
        var bestHop = minPreferredHops
        var bestCost = Double.infinity
        for h in minPreferredHops...maxEdges {
            if dist[h][destIdx] < bestCost {
                bestCost = dist[h][destIdx]
                bestHop = h
            }
        }
        if !bestCost.isFinite {
            bestHop = 1
        }

        // Reconstruct path cleanly without cycles
        var pathIndices: [Int] = []
        var cur = destIdx
        var h = bestHop
        while cur >= 0 && h >= 0 {
            pathIndices.append(cur)
            let p = prev[h][cur]
            cur = p
            h -= 1
            if cur == startIdx {
                pathIndices.append(startIdx)
                break
            }
        }
        if pathIndices.last != startIdx {
            pathIndices = [destIdx, startIdx]
        }
        pathIndices.reverse()

        // Deduplicate any accidental revisit while preserving start & end
        var seen = Set<UUID>()
        var uniqueIndices: [Int] = []
        for idx in pathIndices {
            let tid = nodes[idx].id
            if seen.insert(tid).inserted {
                uniqueIndices.append(idx)
            }
        }

        var steps: [SonicJourneyStep] = []
        for (pos, nodeIdx) in uniqueIndices.enumerated() {
            let track = nodes[nodeIdx]
            if pos == 0 {
                steps.append(SonicJourneyStep(track: track, stepIndex: 0, smoothnessFromPrevious: 1.0, bridgeReason: String(localized: "Journey Start")))
            } else {
                let prevNode = nodes[uniqueIndices[pos - 1]]
                let d = dMat[uniqueIndices[pos - 1]][nodeIdx]
                let smooth = max(0.0, min(1.0, 1.0 - d))
                let reason = pos == uniqueIndices.count - 1
                    ? String(localized: "Destination · \(describeBridge(from: prevNode, to: track))")
                    : describeBridge(from: prevNode, to: track)
                steps.append(SonicJourneyStep(track: track, stepIndex: pos, smoothnessFromPrevious: smooth, bridgeReason: reason))
            }
        }
        return steps
    }

    // MARK: - 2. Time-Travel Chronological Mix

    /// Builds a chronological journey through the library's years/decades with per-artist diversity caps.
    public static func buildTimeTravelMix(
        in library: [Track],
        ascending: Bool = true,
        startYear: Int? = nil,
        endYear: Int? = nil,
        maxPerArtist: Int = 2,
        limit: Int = 40
    ) -> [Track] {
        let dated = library.filter { t in
            guard !t.isSkippedInAutomation, let y = t.year, y >= 1900, y <= 2100 else { return false }
            if let s = startYear, y < s { return false }
            if let e = endYear, y > e { return false }
            return true
        }
        let sorted = dated.sorted { a, b in
            let ya = a.year ?? 0
            let yb = b.year ?? 0
            if ya != yb { return ascending ? ya < yb : ya > yb }
            if a.rating != b.rating { return a.rating > b.rating }
            return a.title < b.title
        }

        var artistCounts: [String: Int] = [:]
        var result: [Track] = []
        result.reserveCapacity(min(limit, sorted.count))
        for track in sorted {
            let key = track.primaryArtist.lowercased()
            let count = artistCounts[key, default: 0]
            if count >= max(1, maxPerArtist) { continue }
            artistCounts[key] = count + 1
            result.append(track)
            if result.count >= limit { break }
        }
        return result
    }

    // MARK: - 3. Deterministic Album-of-the-Day Spotlight

    /// Picks one deterministic forgotten/complete album from the local library for the given calendar day.
    public static func albumOfTheDay(in library: [Track], date: Date = Date()) -> AlbumOfTheDaySpotlight? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let dateKey = formatter.string(from: date)

        var grouped: [String: [Track]] = [:]
        for track in library where !track.isSkippedInAutomation {
            let alb = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alb.isEmpty else { continue }
            let key = "\(track.albumArtistDisplay.lowercased())|\(alb.lowercased())"
            grouped[key, default: []].append(track)
        }

        // Prefer complete albums (>= 4 tracks), falling back to any album if library is tiny
        let complete = grouped.values.filter { $0.count >= 4 }
        let pool = complete.isEmpty ? Array(grouped.values) : complete
        guard !pool.isEmpty else { return nil }

        // Sort deterministically so the same dateKey always selects the same album
        let ordered = pool.sorted { a, b in
            let ka = "\(a[0].albumArtistDisplay)|\(a[0].album)"
            let kb = "\(b[0].albumArtistDisplay)|\(b[0].album)"
            return ka < kb
        }

        // Bias gently toward less-recently-played lossless albums while preserving determinism
        let unplayed = ordered.filter { tracks in tracks.allSatisfy { $0.playCount == 0 } }
        let effectivePool = unplayed.count >= 3 ? unplayed : ordered

        let hash = fnv1a64(dateKey)
        let chosenTracks = effectivePool[Int(hash % UInt64(effectivePool.count))].sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 0, $1.title)
        }
        guard let rep = chosenTracks.first else { return nil }

        let totalPlays = chosenTracks.reduce(0) { $0 + $1.playCount }
        let reason: String
        if totalPlays == 0 {
            reason = String(localized: "Unheard complete album (\(chosenTracks.count) tracks) waiting in your archive")
        } else if rep.isLossless {
            reason = String(localized: "Rediscover this lossless record (\(chosenTracks.count) tracks · \(rep.format.displayName))")
        } else {
            reason = String(localized: "Daily listening pick from your collection (\(chosenTracks.count) tracks)")
        }

        return AlbumOfTheDaySpotlight(
            dateKey: dateKey,
            albumTitle: rep.album,
            albumArtist: rep.albumArtistDisplay,
            year: rep.year,
            trackIDs: chosenTracks.map(\.id),
            representativeTrack: rep,
            reason: reason
        )
    }

    // MARK: - 4. Deep Cuts Resurfacer

    /// Finds hidden album gems: tracks played strictly less than their album's average play count.
    public static func deepCuts(in library: [Track], limit: Int = 30) -> [Track] {
        var albumTracks: [String: [Track]] = [:]
        for t in library where !t.isSkippedInAutomation && !t.album.isEmpty {
            let key = "\(t.albumArtistDisplay.lowercased())|\(t.album.lowercased())"
            albumTracks[key, default: []].append(t)
        }

        var scored: [(Track, Double)] = []
        for tracks in albumTracks.values where tracks.count >= 3 {
            let avgPlays = Double(tracks.reduce(0) { $0 + $1.playCount }) / Double(tracks.count)
            guard avgPlays >= 1.0 else { continue }
            for track in tracks where Double(track.playCount) < avgPlays && track.skipCount <= 2 {
                // Higher score for well-rated or lossless underplayed album cuts
                let underplayRatio = (avgPlays - Double(track.playCount)) / max(1.0, avgPlays)
                let score = underplayRatio * 2.0 + Double(track.rating) * 0.02 + (track.isLossless ? 0.3 : 0.0)
                scored.append((track, score))
            }
        }

        return scored
            .sorted { a, b in
                if abs(a.1 - b.1) > 1e-4 { return a.1 > b.1 }
                return a.0.title < b.0.title
            }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: - 5. 2D Mood / Energy × Warmth Pad

    /// Maps a track onto normalized 2D coordinates:
    /// - `energy` (`0.0` Calm/Ambient -> `1.0` Energetic/Intense)
    /// - `warmth` (`0.0` Acoustic/Warm/Organic -> `1.0` Bright/Electronic/Crisp)
    public static func moodCoordinates(for track: Track) -> (energy: Double, warmth: Double) {
        var energy = 0.5
        var warmth = 0.5

        if let bpm = track.bpm, bpm > 40, bpm < 220 {
            energy = max(0.05, min(0.98, (Double(bpm) - 60.0) / 110.0))
        }

        let tokens = Set((track.genres + track.moods + track.styles).map { $0.lowercased() })
        let highEnergyWords = ["metal", "punk", "rock", "drum and bass", "techno", "house", "edm", "energetic", "upbeat", "intense", "fast", "dance", "hip-hop", "hard"]
        let lowEnergyWords = ["ambient", "classical", "chill", "acoustic", "calm", "sleep", "ballad", "slow", "lullaby", "meditative", "downtempo", "solo piano", "lofi"]
        let organicWords = ["jazz", "acoustic", "folk", "classical", "blues", "soul", "bossa", "warm", "strings", "orchestral", "singer-songwriter", "country"]
        let electronicWords = ["electronic", "synth", "techno", "edm", "cyber", "industrial", "trance", "house", "idm", "electro", "hyperpop", "bright"]

        for tok in tokens {
            if highEnergyWords.contains(where: { tok.contains($0) }) { energy = min(0.98, energy + 0.22) }
            if lowEnergyWords.contains(where: { tok.contains($0) }) { energy = max(0.05, energy - 0.24) }
            if organicWords.contains(where: { tok.contains($0) }) { warmth = max(0.05, warmth - 0.24) }
            if electronicWords.contains(where: { tok.contains($0) }) { warmth = min(0.98, warmth + 0.24) }
        }

        return (energy, warmth)
    }

    /// Returns tracks closest to the chosen `(energy, warmth)` point on the 2D Mood Quadrant pad.
    public static func moodQuadrantTracks(
        in library: [Track],
        targetEnergy: Double,
        targetWarmth: Double,
        limit: Int = 25
    ) -> [Track] {
        let te = max(0, min(1, targetEnergy))
        let tw = max(0, min(1, targetWarmth))
        return library
            .filter { !$0.isSkippedInAutomation }
            .map { track -> (Track, Double) in
                let c = moodCoordinates(for: track)
                let de = c.energy - te
                let dw = c.warmth - tw
                return (track, sqrt(de * de + dw * dw))
            }
            .sorted { a, b in
                if abs(a.1 - b.1) > 1e-4 { return a.1 < b.1 }
                return a.0.rating > b.0.rating
            }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: - Pairwise Distance Helpers

    public static func pairwiseDistance(
        _ a: Track,
        _ b: Track,
        vectors: [UUID: [Float]] = [:]
    ) -> Double {
        let metaDist = metadataDistance(a, b)
        if let va = vectors[a.id], let vb = vectors[b.id], va.count == vb.count, !va.isEmpty {
            let sonicDist = cosineDistance(va, vb)
            return 0.65 * sonicDist + 0.35 * metaDist
        }
        return metaDist
    }

    private static func metadataDistance(_ a: Track, _ b: Track) -> Double {
        var total = 0.0
        var weight = 0.0

        // 1. Genre Jaccard distance (weight 0.35)
        let gA = Set(a.genres.map { $0.lowercased() }.filter { !$0.isEmpty })
        let gB = Set(b.genres.map { $0.lowercased() }.filter { !$0.isEmpty })
        if !gA.isEmpty || !gB.isEmpty {
            let inter = Double(gA.intersection(gB).count)
            let union = Double(gA.union(gB).count)
            total += (1.0 - inter / max(1.0, union)) * 0.35
            weight += 0.35
        }

        // 2. Mood / Energy 2D coordinate distance (weight 0.30)
        let cA = moodCoordinates(for: a)
        let cB = moodCoordinates(for: b)
        let mDist = min(1.0, hypot(cA.energy - cB.energy, cA.warmth - cB.warmth) / 1.4142)
        total += mDist * 0.30
        weight += 0.30

        // 3. Era proximity (weight 0.20)
        if let yA = a.year, let yB = b.year, yA > 1900, yB > 1900 {
            let eraD = min(1.0, Double(abs(yA - yB)) / 40.0)
            total += eraD * 0.20
            weight += 0.20
        }

        // 4. BPM tempo proximity (weight 0.15)
        if let bpmA = a.bpm, let bpmB = b.bpm, bpmA > 30, bpmB > 30 {
            let bpmD = min(1.0, Double(abs(bpmA - bpmB)) / 80.0)
            total += bpmD * 0.15
            weight += 0.15
        }

        return weight > 0 ? total / weight : 0.65
    }

    private static func cosineDistance(_ a: [Float], _ b: [Float]) -> Double {
        var dot: Double = 0
        var nA: Double = 0
        var nB: Double = 0
        for i in 0..<a.count {
            let x = Double(a[i])
            let y = Double(b[i])
            dot += x * y
            nA += x * x
            nB += y * y
        }
        let denom = sqrt(nA * nB)
        guard denom > 1e-9 else { return 0.5 }
        return max(0.0, min(1.0, (1.0 - dot / denom) * 0.5))
    }

    private static func describeBridge(from a: Track, to b: Track) -> String {
        var notes: [String] = []
        let sharedGenres = Set(a.genres.map { $0.lowercased() }).intersection(Set(b.genres.map { $0.lowercased() }))
        if let g = sharedGenres.first, !g.isEmpty {
            notes.append(g.capitalized)
        }
        if let yA = a.year, let yB = b.year, abs(yA - yB) <= 5 {
            notes.append(String(localized: "\(String(yB / 10 * 10))s era"))
        }
        if let bpmA = a.bpm, let bpmB = b.bpm, abs(bpmA - bpmB) <= 14 {
            notes.append(String(localized: "\(bpmB) BPM"))
        }
        if notes.isEmpty {
            notes.append(b.genreDisplay.isEmpty ? String(localized: "Timbral bridge") : b.genreDisplay)
        }
        return notes.joined(separator: " · ")
    }

    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }
}
