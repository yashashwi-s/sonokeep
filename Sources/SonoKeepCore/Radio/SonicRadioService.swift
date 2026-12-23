import Foundation
import Accelerate

// MARK: - Radio Mode & Smart Library-Size Fallback

/// Explicit explanation for why Radio selected metadata mode instead of on-device Sonic vectors.
public enum MetadataFallbackReason: String, Codable, Sendable, Hashable {
    /// Library has fewer than 10,000 tracks, where metadata affinity produces stronger variety than vector clustering.
    case libraryUnderThreshold
    /// Library meets the 10,000-track threshold, but too few tracks have analyzed Sonic vectors yet (or the seed lacks one).
    case insufficientVectors
    /// Preset operates purely on listening history/metadata (e.g. Forgotten Favorites, Never Played).
    case presetIsMetadataDriven
}

/// Transparent indicator of which radio engine generated the queue.
public enum RadioMode: Codable, Sendable, Equatable, Hashable {
    case sonic(analyzedCount: Int, totalLibraryCount: Int)
    case metadata(reason: MetadataFallbackReason, analyzedCount: Int, totalLibraryCount: Int)

    public var isSonic: Bool {
        if case .sonic = self { return true }
        return false
    }

    /// Compact badge text matching SonoKeep v2 Radio header semantics.
    public var badgeText: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        switch self {
        case .sonic(let analyzed, _):
            let formatted = formatter.string(from: NSNumber(value: analyzed)) ?? "\(analyzed)"
            return String(localized: "SONIC · on-device · \(formatted) analyzed")
        case .metadata(let reason, let analyzed, let total):
            switch reason {
            case .libraryUnderThreshold:
                return String(localized: "METADATA RADIO · library under 10k tracks")
            case .insufficientVectors:
                let pct = total > 0 ? Int((Double(analyzed) / Double(total) * 100.0).rounded()) : 0
                return String(localized: "METADATA RADIO · analysis \(pct)%")
            case .presetIsMetadataDriven:
                return String(localized: "METADATA RADIO · history mix")
            }
        }
    }

    /// Two-line human explanation shown in the mode badge popover.
    public var explanationText: String {
        switch self {
        case .sonic(let analyzed, _):
            return String(localized: "Matching tracks by on-device 24-dim acoustic vectors (\(analyzed) analyzed) with smooth timbral transitions. Computed 100% locally.")
        case .metadata(let reason, let analyzed, let total):
            switch reason {
            case .libraryUnderThreshold:
                return String(localized: "Using metadata affinity (genre, era, artist, composer, and rating) because your library has \(total) tracks (Sonic mode engages at 10,000+ analyzed tracks).")
            case .insufficientVectors:
                return String(localized: "Using metadata affinity while on-device Sonic analysis completes (\(analyzed) of \(total) tracks analyzed).")
            case .presetIsMetadataDriven:
                return String(localized: "Using your local play history, ratings, and release dates to curate this station.")
            }
        }
    }
}

// MARK: - Smart Radio Presets & Discovery Level

public enum RadioPreset: String, Codable, CaseIterable, Sendable, Hashable {
    case sonicMix
    case similarArtists
    case forgottenFavorites
    case neverPlayed

    public var displayName: String {
        switch self {
        case .sonicMix: return String(localized: "Sonic Mix")
        case .similarArtists: return String(localized: "Similar Artists")
        case .forgottenFavorites: return String(localized: "Forgotten Favorites")
        case .neverPlayed: return String(localized: "Never Played")
        }
    }

    public var subtitle: String {
        switch self {
        case .sonicMix: return String(localized: "Timbre flow")
        case .similarArtists: return String(localized: "Adjacent catalog")
        case .forgottenFavorites: return String(localized: "Rediscover gems")
        case .neverPlayed: return String(localized: "Unheard tracks")
        }
    }
}

public enum RadioDiscoveryLevel: String, Codable, CaseIterable, Sendable, Hashable {
    case familiar
    case balanced
    case discover

    public var displayName: String {
        switch self {
        case .familiar: return String(localized: "Familiar")
        case .balanced: return String(localized: "Balanced")
        case .discover: return String(localized: "Discover")
        }
    }
}

// MARK: - Queue Items & Results

public struct SonicRadioQueueItem: Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public let track: Track
    public let score: Double
    /// Cosine similarity in `[0, 1]` when scored with Sonic vectors, or `nil` in pure metadata mode.
    public let sonicSimilarity: Double?
    /// Short caption explaining why this track was chosen (e.g. `"Similar tempo & timbre"` or `"Last played Mar 2023"`).
    public let reason: String

    public init(track: Track, score: Double, sonicSimilarity: Double? = nil, reason: String) {
        self.track = track
        self.score = score
        self.sonicSimilarity = sonicSimilarity
        self.reason = reason
    }
}

public struct SonicRadioResult: Sendable {
    public let mode: RadioMode
    public let preset: RadioPreset
    public let discovery: RadioDiscoveryLevel
    public let seedTrackID: UUID?
    public let items: [SonicRadioQueueItem]

    public var tracks: [Track] { items.map(\.track) }
    public var trackIDs: [UUID] { items.map(\.track.id) }

    public init(
        mode: RadioMode,
        preset: RadioPreset,
        discovery: RadioDiscoveryLevel,
        seedTrackID: UUID?,
        items: [SonicRadioQueueItem]
    ) {
        self.mode = mode
        self.preset = preset
        self.discovery = discovery
        self.seedTrackID = seedTrackID
        self.items = items
    }
}

// MARK: - On-Device Sonic Radio Service

/// On-device Sonic Radio & Smart Mix engine with automatic library-size fallback:
/// - `>= 10,000` tracks with analyzed `SonicFeatureVector`s -> **Sonic mode** (vDSP cosine similarity + smooth transition ordering).
/// - `< 10,000` tracks (or insufficient analyzed vectors) -> **Metadata mode** (blending genre, era/decade, artist/composer affinity, rating, and forgotten favorites).
public struct SonicRadioService: Sendable {

    /// Default library size threshold where on-device Sonic vector radio activates.
    public static let sonicLibraryThreshold: Int = 10_000

    /// Minimum days unplayed for a track to qualify as a Forgotten Favorite (180+ days).
    public static let forgottenFavoritesStaleDays: Double = 180.0

    public let sonicThreshold: Int

    public init(sonicThreshold: Int = SonicRadioService.sonicLibraryThreshold) {
        self.sonicThreshold = max(1, sonicThreshold)
    }

    /// Resolves whether a given library + vector map should run in `.sonic` or `.metadata` mode.
    public func resolveMode(
        totalLibraryCount: Int,
        analyzedVectorsCount: Int,
        preset: RadioPreset = .sonicMix,
        seedHasVector: Bool = true
    ) -> RadioMode {
        if preset == .forgottenFavorites || preset == .neverPlayed {
            return .metadata(
                reason: .presetIsMetadataDriven,
                analyzedCount: analyzedVectorsCount,
                totalLibraryCount: totalLibraryCount
            )
        }
        guard totalLibraryCount >= sonicThreshold else {
            return .metadata(
                reason: .libraryUnderThreshold,
                analyzedCount: analyzedVectorsCount,
                totalLibraryCount: totalLibraryCount
            )
        }
        guard analyzedVectorsCount >= sonicThreshold && seedHasVector else {
            return .metadata(
                reason: .insufficientVectors,
                analyzedCount: analyzedVectorsCount,
                totalLibraryCount: totalLibraryCount
            )
        }
        return .sonic(analyzedCount: analyzedVectorsCount, totalLibraryCount: totalLibraryCount)
    }

    /// Generates a radio queue for any preset, automatically selecting Sonic vs Metadata mode.
    public func generateQueue(
        preset: RadioPreset,
        seedTrack: Track? = nil,
        library: [Track],
        vectorsByTrackID: [UUID: SonicFeatureVector] = [:],
        count: Int = 25,
        discovery: RadioDiscoveryLevel = .balanced,
        recentHistoryTrackIDs: Set<UUID> = [],
        dislikedTrackIDs: Set<UUID> = [],
        excludeOffline: Bool = true,
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil
    ) -> SonicRadioResult {
        let analyzedCount = vectorsByTrackID.count
        let seedHasVector: Bool = {
            guard let seed = seedTrack else { return false }
            return vectorsByTrackID[seed.id]?.isNonZero == true
        }()

        let mode = resolveMode(
            totalLibraryCount: library.count,
            analyzedVectorsCount: analyzedCount,
            preset: preset,
            seedHasVector: preset == .similarArtists ? (seedHasVector || hasArtistVectors(seedTrack: seedTrack, library: library, vectors: vectorsByTrackID)) : seedHasVector
        )

        guard count > 0, !library.isEmpty else {
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seedTrack?.id, items: [])
        }

        let eligible = library.filter { track in
            !track.isCorrupt &&
            (!excludeOffline || !track.isOffline) &&
            !dislikedTrackIDs.contains(track.id)
        }
        guard !eligible.isEmpty else {
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seedTrack?.id, items: [])
        }

        var rng = LocalSeededRNG(seed: randomSeed ?? UInt64.random(in: 1...UInt64.max))

        switch preset {
        case .forgottenFavorites:
            let items = generateForgottenFavorites(
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                referenceDate: referenceDate,
                rng: &rng
            )
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seedTrack?.id, items: items)

        case .neverPlayed:
            let items = generateNeverPlayed(
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seedTrack?.id, items: items)

        case .sonicMix:
            guard let seed = seedTrack else {
                return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: nil, items: [])
            }
            let items: [SonicRadioQueueItem]
            if mode.isSonic, let seedVec = vectorsByTrackID[seed.id] {
                items = generateSonicVectorMix(
                    seed: seed,
                    seedVector: seedVec,
                    eligible: eligible,
                    vectors: vectorsByTrackID,
                    count: count,
                    discovery: discovery,
                    recentHistory: recentHistoryTrackIDs,
                    dislikedTrackIDs: dislikedTrackIDs,
                    libraryByID: nil,
                    rng: &rng
                )
            } else {
                items = generateMetadataMix(
                    seed: seed,
                    eligible: eligible,
                    count: count,
                    discovery: discovery,
                    recentHistory: recentHistoryTrackIDs,
                    referenceDate: referenceDate,
                    rng: &rng
                )
            }
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seed.id, items: items)

        case .similarArtists:
            guard let seed = seedTrack else {
                return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: nil, items: [])
            }
            let items = generateSimilarArtistsMix(
                seed: seed,
                mode: mode,
                eligible: eligible,
                vectors: vectorsByTrackID,
                count: count,
                discovery: discovery,
                recentHistory: recentHistoryTrackIDs,
                referenceDate: referenceDate,
                rng: &rng
            )
            return SonicRadioResult(mode: mode, preset: preset, discovery: discovery, seedTrackID: seed.id, items: items)
        }
    }

    // MARK: - Sonic Vector Mix (Cosine Similarity + Smooth Transition Ordering)

    private func generateSonicVectorMix(
        seed: Track,
        seedVector: SonicFeatureVector,
        eligible: [Track],
        vectors: [UUID: SonicFeatureVector],
        count: Int,
        discovery: RadioDiscoveryLevel,
        recentHistory: Set<UUID>,
        dislikedTrackIDs: Set<UUID>,
        libraryByID: [UUID: Track]?,
        rng: inout LocalSeededRNG
    ) -> [SonicRadioQueueItem] {
        // Compute disliked centroid if user dismissed tracks in this station
        let dislikedVectors: [SonicFeatureVector] = dislikedTrackIDs.compactMap { vectors[$0] }
        let dislikedCentroid = SonicFeatureVector.centroid(of: dislikedVectors)

        let seedArtist = normalizeToken(seed.primaryArtist)
        let seedGenreSet = Set(seed.genres.map(normalizeToken).filter { !$0.isEmpty })

        // Maintain bounded top-K heap for fast O(N log K) selection across 10k–200k+ tracks
        let poolLimit = max(count * 6, 160)
        var scoredPool: [(track: Track, vector: SonicFeatureVector, score: Double, similarity: Double)] = []
        scoredPool.reserveCapacity(min(eligible.count, poolLimit + 1))

        // Fast threshold tracking once pool is full
        var minPoolScore = -Double.infinity

        for candidate in eligible {
            guard candidate.id != seed.id else { continue }
            guard let candVec = vectors[candidate.id], candVec.isNonZero else { continue }

            let rawCos = Double(seedVector.cosineSimilarity(to: candVec))
            let sim01 = max(0.0, min(1.0, (rawCos + 1.0) * 0.5))

            var score = rawCos * 100.0

            // Down-weight tracks close to disliked tracks
            if let dislikedC = dislikedCentroid {
                let badSim = Double(candVec.cosineSimilarity(to: dislikedC))
                if badSim > 0.7 {
                    score -= (badSim - 0.7) * 50.0
                }
            }

            // Discovery control weighting
            switch discovery {
            case .familiar:
                score += Double(candidate.rating) / 16.0
                score += min(Double(candidate.playCount), 30.0) * 0.25
                if candidate.isLoved { score += 4.0 }
                if !seedArtist.isEmpty && normalizeToken(candidate.primaryArtist) == seedArtist {
                    score += 4.0
                }
            case .balanced:
                score += Double(candidate.rating) / 35.0
                if candidate.isLoved { score += 2.0 }
                score += rng.unitDouble() * 2.5
            case .discover:
                // Favor unplayed or rarely played sonic neighbors from different artists
                score += max(0.0, 6.0 - Double(candidate.playCount) * 0.7)
                if !seedArtist.isEmpty && normalizeToken(candidate.primaryArtist) == seedArtist {
                    score -= 10.0
                }
                score += rng.unitDouble() * 4.0
            }

            // Gentle genre corroboration tie-breaker
            if !seedGenreSet.isEmpty && candidate.genres.contains(where: { seedGenreSet.contains(normalizeToken($0)) }) {
                score += 2.5
            }

            if recentHistory.contains(candidate.id) {
                score -= 35.0
            }

            if scoredPool.count < poolLimit {
                scoredPool.append((candidate, candVec, score, sim01))
                if scoredPool.count == poolLimit {
                    scoredPool.sort { $0.score > $1.score }
                    minPoolScore = scoredPool.last?.score ?? -Double.infinity
                }
            } else if score > minPoolScore {
                // Insert into sorted bounded pool
                var insertIdx = scoredPool.count - 1
                while insertIdx > 0 && scoredPool[insertIdx - 1].score < score {
                    insertIdx -= 1
                }
                scoredPool.insert((candidate, candVec, score, sim01), at: insertIdx)
                scoredPool.removeLast()
                minPoolScore = scoredPool.last?.score ?? -Double.infinity
            }
        }

        if scoredPool.count < poolLimit {
            scoredPool.sort { $0.score > $1.score }
        }
        guard !scoredPool.isEmpty else { return [] }

        // Smooth transition ordering: greedily chain from the seed vector using both
        // seed affinity (score) and step-to-step cosine smoothness, with artist/album diversity penalties.
        return orderWithSmoothTransitions(
            startVector: seedVector,
            candidates: scoredPool,
            count: count
        )
    }

    private func orderWithSmoothTransitions(
        startVector: SonicFeatureVector,
        candidates: [(track: Track, vector: SonicFeatureVector, score: Double, similarity: Double)],
        count: Int
    ) -> [SonicRadioQueueItem] {
        var remaining = candidates
        var result: [SonicRadioQueueItem] = []
        result.reserveCapacity(min(count, remaining.count))

        var currentVec = startVector
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        var lastArtistKey: String?

        while result.count < count && !remaining.isEmpty {
            var bestIdx = 0
            var bestCombined = -Double.infinity
            var bestStepSim = 0.0

            for i in 0..<remaining.count {
                let cand = remaining[i]
                let stepCos = Double(currentVec.cosineSimilarity(to: cand.vector))
                let artistKey = normalizeToken(cand.track.primaryArtist)
                let albumKey = normalizeToken(cand.track.album)

                // Blend base seed relevance (60%) + smooth transition from previous track (40%)
                var combined = cand.score * 0.65 + stepCos * 40.0
                if !artistKey.isEmpty {
                    combined -= Double(artistCounts[artistKey] ?? 0) * 14.0
                    if artistKey == lastArtistKey {
                        combined -= 24.0
                    }
                }
                if !albumKey.isEmpty {
                    combined -= Double(albumCounts[albumKey] ?? 0) * 10.0
                }

                if combined > bestCombined {
                    bestCombined = combined
                    bestIdx = i
                    bestStepSim = max(0.0, min(1.0, (stepCos + 1.0) * 0.5))
                }
            }

            let chosen = remaining.remove(at: bestIdx)
            let reason = describeSonicReason(seedSimilarity: chosen.similarity, transitionSimilarity: bestStepSim, track: chosen.track)
            result.append(SonicRadioQueueItem(
                track: chosen.track,
                score: chosen.score,
                sonicSimilarity: chosen.similarity,
                reason: reason
            ))

            currentVec = chosen.vector
            let artistKey = normalizeToken(chosen.track.primaryArtist)
            let albumKey = normalizeToken(chosen.track.album)
            if !artistKey.isEmpty {
                artistCounts[artistKey, default: 0] += 1
                lastArtistKey = artistKey
            } else {
                lastArtistKey = nil
            }
            if !albumKey.isEmpty {
                albumCounts[albumKey, default: 0] += 1
            }
        }

        return result
    }

    // MARK: - Metadata Fallback Mix (< 10,000 tracks or unanalyzed)

    private func generateMetadataMix(
        seed: Track,
        eligible: [Track],
        count: Int,
        discovery: RadioDiscoveryLevel,
        recentHistory: Set<UUID>,
        referenceDate: Date,
        rng: inout LocalSeededRNG
    ) -> [SonicRadioQueueItem] {
        let seedGenres = Set(seed.genres.map(normalizeToken).filter { !$0.isEmpty })
        let seedStyles = Set(seed.styles.map(normalizeToken).filter { !$0.isEmpty })
        let seedMoods = Set(seed.moods.map(normalizeToken).filter { !$0.isEmpty })
        let seedArtists = Set((seed.artists + seed.albumArtists).map(normalizeToken).filter { !$0.isEmpty })
        let seedComposers = Set(seed.composers.map(normalizeToken).filter { !$0.isEmpty })
        let seedYear = seed.year ?? seed.originalYear
        let seedDecade = seedYear.map { ($0 / 10) * 10 }

        var scored: [(track: Track, score: Double, reason: String)] = []
        scored.reserveCapacity(eligible.count)

        for cand in eligible {
            guard cand.id != seed.id else { continue }

            var score = 0.0
            var matchedReasons: [(weight: Double, text: String)] = []

            // 1. Genre overlap
            if !seedGenres.isEmpty && !cand.genres.isEmpty {
                let overlap = jaccard(seedGenres, cand.genres)
                if overlap > 0 {
                    let pts = overlap * 32.0
                    score += pts
                    if let firstGenre = cand.genres.first(where: { seedGenres.contains(normalizeToken($0)) }) {
                        matchedReasons.append((pts, firstGenre))
                    }
                }
            }

            // 2. Style & mood overlap
            if !seedStyles.isEmpty && !cand.styles.isEmpty {
                let pts = jaccard(seedStyles, cand.styles) * 16.0
                if pts > 0 {
                    score += pts
                    matchedReasons.append((pts, String(localized: "Similar style")))
                }
            }
            if !seedMoods.isEmpty && !cand.moods.isEmpty {
                let pts = jaccard(seedMoods, cand.moods) * 14.0
                if pts > 0 {
                    score += pts
                    matchedReasons.append((pts, String(localized: "Matching mood")))
                }
            }

            // 3. Era / Decade affinity
            if let sYear = seedYear, let cYear = cand.year ?? cand.originalYear, cYear > 0 {
                let delta = abs(sYear - cYear)
                let pts = max(0.0, 16.0 - Double(delta) * 0.8)
                if pts > 0 {
                    score += pts
                    if let dec = seedDecade, (cYear / 10) * 10 == dec {
                        matchedReasons.append((pts, String(localized: "\(String(dec))s era")))
                    } else if delta <= 5 {
                        matchedReasons.append((pts, String(localized: "Same era (\(String(cYear)))")))
                    }
                }
            }

            // 4. Artist & composer affinity
            let matchesArtist = (cand.artists + cand.albumArtists).contains { seedArtists.contains(normalizeToken($0)) }
            if matchesArtist {
                let pts: Double = discovery == .discover ? 2.0 : 14.0
                score += pts
                matchedReasons.append((pts, String(localized: "Same artist")))
            }
            if !seedComposers.isEmpty && cand.composers.contains(where: { seedComposers.contains(normalizeToken($0)) }) {
                score += 18.0
                matchedReasons.append((18.0, String(localized: "Same composer")))
            }

            // 5. Rating & forgotten favorite boost
            let ratingPts = (Double(max(0, min(100, cand.rating))) / 20.0) * (discovery == .familiar ? 3.0 : 1.5)
            score += ratingPts
            if cand.isLoved { score += 3.0 }

            if (cand.isLoved || cand.rating >= 80), let last = cand.lastPlayed {
                let staleDays = referenceDate.timeIntervalSince(last) / 86400.0
                if staleDays >= Self.forgottenFavoritesStaleDays {
                    score += 8.0
                    matchedReasons.append((8.0, String(localized: "Forgotten favorite")))
                }
            }

            if discovery == .discover {
                score += max(0.0, 6.0 - Double(cand.playCount) * 0.6)
            } else if discovery == .familiar {
                score += min(6.0, Double(cand.playCount) * 0.25)
            }

            score += rng.unitDouble() * 3.0
            if recentHistory.contains(cand.id) {
                score -= 35.0
            }

            let topReasons = matchedReasons
                .sorted { $0.weight > $1.weight }
                .prefix(2)
                .map(\.text)
            let reason = topReasons.isEmpty ? String(localized: "Library metadata match") : topReasons.joined(separator: " · ")
            scored.append((cand, score, reason))
        }

        return selectDiverseMetadata(scored: scored, count: count)
    }

    // MARK: - Similar Artists Preset

    private func generateSimilarArtistsMix(
        seed: Track,
        mode: RadioMode,
        eligible: [Track],
        vectors: [UUID: SonicFeatureVector],
        count: Int,
        discovery: RadioDiscoveryLevel,
        recentHistory: Set<UUID>,
        referenceDate: Date,
        rng: inout LocalSeededRNG
    ) -> [SonicRadioQueueItem] {
        let seedArtistNorm = normalizeToken(seed.primaryArtist)
        let sameArtistTracks = eligible.filter {
            $0.id != seed.id && !seedArtistNorm.isEmpty &&
            ($0.artists.contains { normalizeToken($0) == seedArtistNorm } ||
             $0.albumArtists.contains { normalizeToken($0) == seedArtistNorm })
        }
        let otherArtistTracks = eligible.filter {
            $0.id != seed.id && (seedArtistNorm.isEmpty ||
            !($0.artists.contains { normalizeToken($0) == seedArtistNorm } ||
              $0.albumArtists.contains { normalizeToken($0) == seedArtistNorm }))
        }

        // Compute artist centroid vector if in Sonic mode
        let targetQuota: Int = {
            switch discovery {
            case .familiar: return max(1, Int((Double(count) * 0.45).rounded()))
            case .balanced: return max(1, Int((Double(count) * 0.30).rounded()))
            case .discover: return max(0, Int((Double(count) * 0.15).rounded()))
            }
        }()

        let seedTarget = min(sameArtistTracks.count, otherArtistTracks.isEmpty ? count : targetQuota)
        let relatedTarget = max(0, count - seedTarget)

        let pickedSame: [SonicRadioQueueItem] = sameArtistTracks
            .map { t -> (Track, Double) in
                let s = Double(t.rating) / 20.0 + (t.isLoved ? 3.0 : 0.0) + rng.unitDouble() * 5.0 - (recentHistory.contains(t.id) ? 30.0 : 0.0)
                return (t, s)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(seedTarget)
            .map { SonicRadioQueueItem(track: $0.0, score: $0.1, sonicSimilarity: nil, reason: String(localized: "By \(seed.primaryArtist)")) }

        let pickedRelated: [SonicRadioQueueItem]
        if mode.isSonic {
            let artistVectors = ([seed] + sameArtistTracks).compactMap { vectors[$0.id] }
            if let centroid = SonicFeatureVector.centroid(of: artistVectors) {
                pickedRelated = generateSonicVectorMix(
                    seed: seed,
                    seedVector: centroid,
                    eligible: otherArtistTracks,
                    vectors: vectors,
                    count: relatedTarget,
                    discovery: discovery,
                    recentHistory: recentHistory,
                    dislikedTrackIDs: [],
                    libraryByID: nil,
                    rng: &rng
                )
            } else {
                pickedRelated = generateMetadataMix(
                    seed: seed,
                    eligible: otherArtistTracks,
                    count: relatedTarget,
                    discovery: discovery,
                    recentHistory: recentHistory,
                    referenceDate: referenceDate,
                    rng: &rng
                )
            }
        } else {
            pickedRelated = generateMetadataMix(
                seed: seed,
                eligible: otherArtistTracks,
                count: relatedTarget,
                discovery: discovery,
                recentHistory: recentHistory,
                referenceDate: referenceDate,
                rng: &rng
            )
        }

        // Interleave seed artist and similar artists cleanly
        var interleaved: [SonicRadioQueueItem] = []
        interleaved.reserveCapacity(pickedSame.count + pickedRelated.count)
        var si = 0
        var ri = 0
        while interleaved.count < count && (si < pickedSame.count || ri < pickedRelated.count) {
            if ri < pickedRelated.count {
                interleaved.append(pickedRelated[ri]); ri += 1
            }
            if interleaved.count < count && ri < pickedRelated.count && (pickedRelated.count - ri) > (pickedSame.count - si) {
                interleaved.append(pickedRelated[ri]); ri += 1
            }
            if interleaved.count < count && si < pickedSame.count {
                interleaved.append(pickedSame[si]); si += 1
            }
        }
        return interleaved
    }

    // MARK: - Forgotten Favorites & Never Played Presets

    private func generateForgottenFavorites(
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        referenceDate: Date,
        rng: inout LocalSeededRNG
    ) -> [SonicRadioQueueItem] {
        let monthYearFormatter = DateFormatter()
        monthYearFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthYearFormatter.dateFormat = "MMM yyyy"

        // Loved or 4+ stars (rating >= 80) or heavily played (10+ plays), unplayed for 180+ days
        let strictCandidates = eligible.filter { track in
            guard !recentHistory.contains(track.id) else { return false }
            let isFavorite = track.isLoved || track.rating >= 80 || track.playCount >= 10
            guard isFavorite else { return false }
            if let last = track.lastPlayed {
                let staleDays = referenceDate.timeIntervalSince(last) / 86400.0
                return staleDays >= Self.forgottenFavoritesStaleDays
            }
            return true
        }

        guard !strictCandidates.isEmpty else { return [] }

        let scored: [(track: Track, score: Double, reason: String)] = strictCandidates.map { track in
            let staleDays: Double
            let reason: String
            if let last = track.lastPlayed {
                staleDays = max(Self.forgottenFavoritesStaleDays, referenceDate.timeIntervalSince(last) / 86400.0)
                reason = String(localized: "Last played \(monthYearFormatter.string(from: last))")
            } else {
                staleDays = 365.0
                reason = track.isLoved ? String(localized: "Loved · unplayed recently") : String(localized: "Rated \(Int(track.starRating.rounded()))★")
            }
            let affinity = (Double(track.rating) / 20.0) + (track.isLoved ? 3.0 : 0.0) + min(Double(track.playCount), 50.0) * 0.2
            let score = log2(1.0 + staleDays) * affinity + rng.unitDouble() * 1.5
            return (track, score, reason)
        }

        return selectDiverseMetadata(scored: scored, count: count)
    }

    private func generateNeverPlayed(
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout LocalSeededRNG
    ) -> [SonicRadioQueueItem] {
        let unplayed = eligible.filter { $0.playCount == 0 && !recentHistory.contains($0.id) }
        guard !unplayed.isEmpty else { return [] }

        let scored: [(track: Track, score: Double, reason: String)] = unplayed.map { track in
            var score = 10.0 + rng.unitDouble() * 15.0
            if track.skipCount > 0 { score -= Double(track.skipCount) * 3.0 }
            if track.rating > 0 { score += Double(track.rating) / 20.0 }
            if track.isLoved { score += 3.0 }
            if track.computedIsHiRes { score += 1.5 }
            return (track, score, String(localized: "Never played"))
        }

        return selectDiverseMetadata(scored: scored, count: count)
    }

    // MARK: - Helpers

    private func hasArtistVectors(seedTrack: Track?, library: [Track], vectors: [UUID: SonicFeatureVector]) -> Bool {
        guard let seed = seedTrack else { return false }
        let artistNorm = normalizeToken(seed.primaryArtist)
        guard !artistNorm.isEmpty else { return false }
        return library.contains { t in
            vectors[t.id]?.isNonZero == true &&
            (t.artists.contains { normalizeToken($0) == artistNorm } || t.albumArtists.contains { normalizeToken($0) == artistNorm })
        }
    }

    private func selectDiverseMetadata(
        scored: [(track: Track, score: Double, reason: String)],
        count: Int
    ) -> [SonicRadioQueueItem] {
        guard count > 0, !scored.isEmpty else { return [] }
        let poolLimit = max(count * 8, 200)
        var pool = Array(scored.sorted { $0.score > $1.score }.prefix(poolLimit))

        var selected: [SonicRadioQueueItem] = []
        selected.reserveCapacity(min(count, pool.count))
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        var lastArtist: String?

        while selected.count < count && !pool.isEmpty {
            var bestIdx = 0
            var bestAdj = -Double.infinity

            for i in 0..<pool.count {
                let item = pool[i]
                let aKey = normalizeToken(item.track.primaryArtist)
                let albKey = normalizeToken(item.track.album)
                var adj = item.score
                if !aKey.isEmpty {
                    adj -= Double(artistCounts[aKey] ?? 0) * 14.0
                    if aKey == lastArtist { adj -= 24.0 }
                }
                if !albKey.isEmpty {
                    adj -= Double(albumCounts[albKey] ?? 0) * 10.0
                }
                if adj > bestAdj {
                    bestAdj = adj
                    bestIdx = i
                }
            }

            let chosen = pool.remove(at: bestIdx)
            selected.append(SonicRadioQueueItem(
                track: chosen.track,
                score: chosen.score,
                sonicSimilarity: nil,
                reason: chosen.reason
            ))

            let aKey = normalizeToken(chosen.track.primaryArtist)
            let albKey = normalizeToken(chosen.track.album)
            if !aKey.isEmpty {
                artistCounts[aKey, default: 0] += 1
                lastArtist = aKey
            } else {
                lastArtist = nil
            }
            if !albKey.isEmpty {
                albumCounts[albKey, default: 0] += 1
            }
        }

        return selected
    }

    private func describeSonicReason(seedSimilarity: Double, transitionSimilarity: Double, track: Track) -> String {
        let pct = Int((seedSimilarity * 100.0).rounded())
        if transitionSimilarity >= 0.90 {
            return String(localized: "Smooth timbre & tempo transition (\(pct)% match)")
        }
        if seedSimilarity >= 0.85 {
            return String(localized: "Close sonic match (\(pct)%)")
        }
        if let genre = track.genres.first, !genre.isEmpty {
            return String(localized: "Similar texture · \(genre)")
        }
        return String(localized: "On-device sonic match (\(pct)%)")
    }

    private func jaccard(_ profileSet: Set<String>, _ values: [String]) -> Double {
        let candSet = Set(values.map(normalizeToken).filter { !$0.isEmpty })
        guard !profileSet.isEmpty, !candSet.isEmpty else { return 0 }
        let inter = profileSet.intersection(candSet).count
        guard inter > 0 else { return 0 }
        let unionCount = profileSet.count + candSet.count - inter
        return Double(inter) / Double(unionCount)
    }

    private func normalizeToken(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct LocalSeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unitDouble() -> Double {
        Double(next() & 0x001F_FFFF_FFFF_FFFF) / Double(0x0020_0000_0000_0000)
    }
}
