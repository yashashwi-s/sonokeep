import Foundation

/// Generates radio-style smart mixes from an `AutoDJSeed` over the user's library.
public struct AutoDJEngine: Sendable {
    public init() {}

    // MARK: - Public API

    /// Generates an ordered list of up to `count` tracks matching the requested `AutoDJSeed`.
    public func generateMix(
        seed: AutoDJSeed,
        library: [Track],
        count: Int = 25,
        recentHistoryTrackIDs: Set<UUID> = [],
        excludeOffline: Bool = true,
        skipMarkedTracks: Bool = true,
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil
    ) -> [Track] {
        guard count > 0, !library.isEmpty else { return [] }

        let eligible = library.filter { track in
            !track.isCorrupt
                && (!excludeOffline || !track.isOffline)
                && (!skipMarkedTracks || !track.isSkippedInAutomation)
        }
        guard !eligible.isEmpty else { return [] }

        var rng = SeededRandomGenerator(seed: randomSeed ?? UInt64.random(in: 1...UInt64.max))

        switch seed {
        case .track(let seedTrackID):
            return generateTrackRadio(
                seedTrackID: seedTrackID,
                library: library,
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )

        case .artist(let artistName):
            return generateArtistRadio(
                artistName: artistName,
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )

        case .album(let albumName, let albumArtist):
            return generateAlbumRadio(
                albumName: albumName,
                albumArtist: albumArtist,
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )

        case .neverPlayed:
            return generateNeverPlayed(
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )

        case .forgottenFavorites:
            return generateForgottenFavorites(
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                referenceDate: referenceDate,
                rng: &rng
            )

        case .hiResDiscovery:
            return generateHiResDiscovery(
                eligible: eligible,
                count: count,
                recentHistory: recentHistoryTrackIDs,
                rng: &rng
            )
        }
    }

    /// Convenience wrapper returning only track UUIDs for direct insertion into `PlayQueueManager`.
    public func generateQueueIDs(
        seed: AutoDJSeed,
        library: [Track],
        count: Int = 25,
        recentHistoryTrackIDs: Set<UUID> = [],
        excludeOffline: Bool = true,
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil
    ) -> [UUID] {
        generateMix(
            seed: seed,
            library: library,
            count: count,
            recentHistoryTrackIDs: recentHistoryTrackIDs,
            excludeOffline: excludeOffline,
            referenceDate: referenceDate,
            randomSeed: randomSeed
        ).map(\.id)
    }

    // MARK: - Seed Strategies

    private func generateTrackRadio(
        seedTrackID: UUID,
        library: [Track],
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        guard let seedTrack = library.first(where: { $0.id == seedTrackID }) else {
            return []
        }

        let seedProfile = SonicProfile.from(tracks: [seedTrack])
        let freshCandidates = eligible.filter { $0.id != seedTrackID && !recentHistory.contains($0.id) }
        let candidates = freshCandidates.isEmpty
            ? eligible.filter { $0.id != seedTrackID }
            : freshCandidates

        let scored: [(track: Track, score: Double)] = candidates.map { candidate in
            var s = similarityScore(candidate: candidate, profile: seedProfile)
            // Small freshness jitter (0...2.5 pts) so repeated mixes stay lively
            s += randomUnit(&rng) * 2.5
            // Affinity tie-breaker
            s += Double(candidate.rating) / 40.0 + (candidate.isLoved ? 2.0 : 0.0)
            if recentHistory.contains(candidate.id) {
                s -= 40.0
            }
            return (candidate, s)
        }

        return selectDiverse(
            scored: scored,
            count: count,
            artistPenalty: 14.0,
            consecutiveArtistPenalty: 22.0,
            albumPenalty: 10.0
        )
    }

    private func generateArtistRadio(
        artistName: String,
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        let normalizedTarget = normalizeToken(artistName)
        guard !normalizedTarget.isEmpty else { return [] }

        let targetTracks = eligible.filter { trackMatchesArtist($0, normalizedArtist: normalizedTarget) }
        guard !targetTracks.isEmpty else { return [] }

        let profile = SonicProfile.from(tracks: targetTracks)
        let targetIDs = Set(targetTracks.map(\.id))

        let targetFresh = targetTracks.filter { !recentHistory.contains($0.id) }
        let targetPool = targetFresh.isEmpty ? targetTracks : targetFresh

        let otherTracks = eligible.filter { !targetIDs.contains($0.id) && !recentHistory.contains($0.id) }
        let relatedPool = otherTracks.isEmpty ? eligible.filter { !targetIDs.contains($0.id) } : otherTracks

        let scoredTarget: [(track: Track, score: Double)] = targetPool.map { t in
            let affinity = Double(t.rating) / 20.0 + (t.isLoved ? 2.5 : 0.0) + min(Double(t.playCount), 20.0) * 0.1
            return (t, 20.0 + affinity + randomUnit(&rng) * 6.0)
        }

        let scoredRelated: [(track: Track, score: Double)] = relatedPool.map { t in
            var s = similarityScore(candidate: t, profile: profile)
            s += Double(t.rating) / 40.0 + (t.isLoved ? 1.5 : 0.0) + randomUnit(&rng) * 3.0
            return (t, s)
        }

        let targetQuota = relatedPool.isEmpty ? count : max(1, min(targetPool.count, Int((Double(count) * 0.45).rounded())))
        let relatedQuota = max(0, count - targetQuota)

        let pickedTarget = selectDiverse(
            scored: scoredTarget,
            count: targetQuota,
            artistPenalty: 0.0,
            consecutiveArtistPenalty: 0.0,
            albumPenalty: 8.0
        )
        let pickedRelated = selectDiverse(
            scored: scoredRelated,
            count: relatedQuota,
            artistPenalty: 14.0,
            consecutiveArtistPenalty: 22.0,
            albumPenalty: 10.0
        )

        // Interleave target artist and related artists smoothly
        var result: [Track] = []
        result.reserveCapacity(pickedTarget.count + pickedRelated.count)
        var ti = 0
        var ri = 0
        while result.count < count && (ti < pickedTarget.count || ri < pickedRelated.count) {
            if ti < pickedTarget.count {
                result.append(pickedTarget[ti])
                ti += 1
            }
            if result.count < count && ri < pickedRelated.count {
                result.append(pickedRelated[ri])
                ri += 1
            }
            if result.count < count && ri < pickedRelated.count && (pickedRelated.count - ri) > (pickedTarget.count - ti) {
                result.append(pickedRelated[ri])
                ri += 1
            }
        }
        return result
    }

    private func generateAlbumRadio(
        albumName: String,
        albumArtist: String,
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        let normAlbum = normalizeToken(albumName)
        let normArtist = normalizeToken(albumArtist)
        guard !normAlbum.isEmpty else { return [] }

        let albumTracks = eligible.filter { track in
            normalizeToken(track.album) == normAlbum &&
            (normArtist.isEmpty || trackMatchesArtist(track, normalizedArtist: normArtist))
        }
        guard !albumTracks.isEmpty else { return [] }

        let profile = SonicProfile.from(tracks: albumTracks)
        let albumIDs = Set(albumTracks.map(\.id))

        let seedOrdered = albumTracks.sorted { a, b in
            let d1 = a.discNumber ?? 1
            let d2 = b.discNumber ?? 1
            if d1 != d2 { return d1 < d2 }
            return (a.trackNumber ?? Int.max) < (b.trackNumber ?? Int.max)
        }

        let seedFresh = seedOrdered.filter { !recentHistory.contains($0.id) }
        let seedPool = seedFresh.isEmpty ? seedOrdered : seedFresh

        let otherFresh = eligible.filter { !albumIDs.contains($0.id) && !recentHistory.contains($0.id) }
        let adjacentPool = otherFresh.isEmpty ? eligible.filter { !albumIDs.contains($0.id) } : otherFresh

        let seedQuota = adjacentPool.isEmpty ? count : max(1, min(seedPool.count, Int((Double(count) * 0.4).rounded())))
        let adjacentQuota = max(0, count - seedQuota)

        let pickedSeed = Array(seedPool.prefix(seedQuota))
        let scoredAdjacent: [(track: Track, score: Double)] = adjacentPool.map { t in
            var s = similarityScore(candidate: t, profile: profile)
            s += Double(t.rating) / 40.0 + (t.isLoved ? 1.5 : 0.0) + randomUnit(&rng) * 3.0
            return (t, s)
        }
        let pickedAdjacent = selectDiverse(
            scored: scoredAdjacent,
            count: adjacentQuota,
            artistPenalty: 12.0,
            consecutiveArtistPenalty: 20.0,
            albumPenalty: 9.0
        )

        var result: [Track] = []
        result.reserveCapacity(pickedSeed.count + pickedAdjacent.count)
        var si = 0
        var ai = 0
        while result.count < count && (si < pickedSeed.count || ai < pickedAdjacent.count) {
            if si < pickedSeed.count {
                result.append(pickedSeed[si])
                si += 1
            }
            if result.count < count && ai < pickedAdjacent.count {
                result.append(pickedAdjacent[ai])
                ai += 1
            }
            if result.count < count && ai < pickedAdjacent.count && (pickedAdjacent.count - ai) > (pickedSeed.count - si) {
                result.append(pickedAdjacent[ai])
                ai += 1
            }
        }
        return result
    }

    private func generateNeverPlayed(
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        let unplayed = eligible.filter { $0.playCount == 0 && !recentHistory.contains($0.id) }
        guard !unplayed.isEmpty else { return [] }

        let scored: [(track: Track, score: Double)] = unplayed.map { track in
            var s = 10.0 + randomUnit(&rng) * 15.0
            if track.skipCount > 0 { s -= Double(track.skipCount) * 3.0 }
            if track.rating > 0 { s += Double(track.rating) / 25.0 }
            if track.isLoved { s += 3.0 }
            return (track, s)
        }

        return selectDiverse(
            scored: scored,
            count: count,
            artistPenalty: 18.0,
            consecutiveArtistPenalty: 30.0,
            albumPenalty: 12.0
        )
    }

    private func generateForgottenFavorites(
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        referenceDate: Date,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        let candidates = eligible.filter { track in
            (track.rating >= 60 || track.playCount >= 5 || track.isLoved) && !recentHistory.contains(track.id)
        }
        guard !candidates.isEmpty else { return [] }

        let scored: [(track: Track, score: Double)] = candidates.map { track in
            let stalenessDays: Double
            if let lastPlayed = track.lastPlayed {
                stalenessDays = max(0.0, referenceDate.timeIntervalSince(lastPlayed) / 86400.0)
            } else {
                // High rating / loved track without a recorded lastPlayed timestamp
                stalenessDays = 365.0
            }

            let affinity = (Double(track.rating) / 20.0)
                + min(Double(track.playCount), 50.0) * 0.25
                + (track.isLoved ? 2.5 : 0.0)

            var score = log2(1.0 + stalenessDays) * affinity
            if stalenessDays < 7.0 {
                // Heavily demote recently played tracks in Forgotten Favorites
                score *= 0.15
            }
            score += randomUnit(&rng) * 1.5
            return (track, score)
        }

        return selectDiverse(
            scored: scored,
            count: count,
            artistPenalty: 10.0,
            consecutiveArtistPenalty: 18.0,
            albumPenalty: 8.0
        )
    }

    private func generateHiResDiscovery(
        eligible: [Track],
        count: Int,
        recentHistory: Set<UUID>,
        rng: inout SeededRandomGenerator
    ) -> [Track] {
        let candidates = eligible.filter { track in
            let lossless = track.isLossless || track.format.isLossless
            let hiRes = track.computedIsHiRes || (lossless && (track.sampleRate > 48000 || track.bitDepth > 16))
            return (hiRes || lossless) && !recentHistory.contains(track.id)
        }
        guard !candidates.isEmpty else { return [] }

        let scored: [(track: Track, score: Double)] = candidates.map { track in
            let lossless = track.isLossless || track.format.isLossless
            let hiRes = track.computedIsHiRes || (lossless && (track.sampleRate > 48000 || track.bitDepth > 16))
            var score: Double = 0
            if track.format.isDSD || track.sampleRate >= 176400 {
                score += 32.0
            } else if hiRes {
                score += 24.0
            } else if lossless {
                score += 12.0
            }
            // Discovery boost for lower play counts
            score += max(0.0, 8.0 - Double(track.playCount) * 0.8)
            score += Double(track.rating) / 25.0 + (track.isLoved ? 2.0 : 0.0)
            score += randomUnit(&rng) * 6.0
            return (track, score)
        }

        return selectDiverse(
            scored: scored,
            count: count,
            artistPenalty: 16.0,
            consecutiveArtistPenalty: 28.0,
            albumPenalty: 12.0
        )
    }

    // MARK: - Sonic & Metadata Similarity Model

    private struct SonicProfile {
        let genres: Set<String>
        let styles: Set<String>
        let moods: Set<String>
        let artists: Set<String>
        let composers: Set<String>
        let labels: Set<String>
        let avgYear: Double?
        let avgBPM: Double?
        let camelotKeys: [CamelotKey]

        static func from(tracks: [Track]) -> SonicProfile {
            var genres = Set<String>()
            var styles = Set<String>()
            var moods = Set<String>()
            var artists = Set<String>()
            var composers = Set<String>()
            var labels = Set<String>()
            var years: [Double] = []
            var bpms: [Double] = []
            var keys: [CamelotKey] = []

            for t in tracks {
                for g in t.genres { let n = normalizeTokenStatic(g); if !n.isEmpty { genres.insert(n) } }
                for s in t.styles { let n = normalizeTokenStatic(s); if !n.isEmpty { styles.insert(n) } }
                for m in t.moods { let n = normalizeTokenStatic(m); if !n.isEmpty { moods.insert(n) } }
                for a in t.artists { let n = normalizeTokenStatic(a); if !n.isEmpty { artists.insert(n) } }
                for a in t.albumArtists { let n = normalizeTokenStatic(a); if !n.isEmpty { artists.insert(n) } }
                for c in t.composers { let n = normalizeTokenStatic(c); if !n.isEmpty { composers.insert(n) } }
                if let label = t.recordLabel { let n = normalizeTokenStatic(label); if !n.isEmpty { labels.insert(n) } }
                if let y = t.year, y > 0 { years.append(Double(y)) }
                if let bpm = t.bpm, bpm > 0 { bpms.append(Double(bpm)) }
                if let keyStr = t.musicalKey, let ck = CamelotKey.parse(keyStr) {
                    keys.append(ck)
                }
            }

            let avgYear = years.isEmpty ? nil : years.reduce(0, +) / Double(years.count)
            let avgBPM = bpms.isEmpty ? nil : bpms.reduce(0, +) / Double(bpms.count)
            return SonicProfile(
                genres: genres,
                styles: styles,
                moods: moods,
                artists: artists,
                composers: composers,
                labels: labels,
                avgYear: avgYear,
                avgBPM: avgBPM,
                camelotKeys: keys
            )
        }
    }

    private func similarityScore(candidate: Track, profile: SonicProfile) -> Double {
        var score: Double = 0.0

        if !profile.genres.isEmpty && !candidate.genres.isEmpty {
            score += jaccardOverlap(profileSet: profile.genres, candidateValues: candidate.genres) * 32.0
        }

        if !profile.styles.isEmpty && !candidate.styles.isEmpty {
            score += jaccardOverlap(profileSet: profile.styles, candidateValues: candidate.styles) * 20.0
        }

        if !profile.moods.isEmpty && !candidate.moods.isEmpty {
            score += jaccardOverlap(profileSet: profile.moods, candidateValues: candidate.moods) * 16.0
        }

        if !profile.artists.isEmpty {
            let matchesArtist = candidate.artists.contains { raw in
                let norm = normalizeToken(raw)
                return !norm.isEmpty && profile.artists.contains(norm)
            } || candidate.albumArtists.contains { raw in
                let norm = normalizeToken(raw)
                return !norm.isEmpty && profile.artists.contains(norm)
            }
            if matchesArtist {
                score += 12.0
            }
        }

        if !profile.composers.isEmpty && !candidate.composers.isEmpty {
            let matchesComposer = candidate.composers.contains { raw in
                let norm = normalizeToken(raw)
                return !norm.isEmpty && profile.composers.contains(norm)
            }
            if matchesComposer {
                score += 16.0
            }
        }

        if !profile.labels.isEmpty, let label = candidate.recordLabel {
            let normLabel = normalizeToken(label)
            if !normLabel.isEmpty && profile.labels.contains(normLabel) {
                score += 5.0
            }
        }

        if let seedYear = profile.avgYear, let candYear = candidate.year, candYear > 0 {
            let delta = abs(seedYear - Double(candYear))
            score += max(0.0, 15.0 - delta * 0.75)
        }

        if let seedBPM = profile.avgBPM, let candBPM = candidate.bpm, candBPM > 0 {
            let cb = Double(candBPM)
            // Account for double-time and half-time harmonic BPM matches
            let directDelta = abs(seedBPM - cb)
            let halfDelta = abs(seedBPM - cb * 0.5)
            let doubleDelta = abs(seedBPM - cb * 2.0)
            let bestDelta = min(directDelta, min(halfDelta, doubleDelta))
            score += max(0.0, 12.0 - bestDelta * 0.3)
        }

        if !profile.camelotKeys.isEmpty,
           let keyStr = candidate.musicalKey,
           let candKey = CamelotKey.parse(keyStr) {
            var bestKeyScore = 0.0
            for pk in profile.camelotKeys {
                let s = candKey.compatibilityScore(with: pk)
                if s > bestKeyScore {
                    bestKeyScore = s
                }
            }
            score += bestKeyScore
        }

        return score
    }

    private func jaccardOverlap(profileSet: Set<String>, candidateValues: [String]) -> Double {
        guard !profileSet.isEmpty && !candidateValues.isEmpty else { return 0.0 }
        if candidateValues.count == 1 {
            let norm = normalizeToken(candidateValues[0])
            guard !norm.isEmpty, profileSet.contains(norm) else { return 0.0 }
            return 1.0 / Double(profileSet.count)
        }
        var inter = 0
        var uniqueCand = 0
        var seen: [String] = []
        seen.reserveCapacity(candidateValues.count)
        for raw in candidateValues {
            let norm = normalizeToken(raw)
            guard !norm.isEmpty else { continue }
            if !seen.contains(norm) {
                seen.append(norm)
                uniqueCand += 1
                if profileSet.contains(norm) {
                    inter += 1
                }
            }
        }
        guard inter > 0 else { return 0.0 }
        let unionCount = profileSet.count + uniqueCand - inter
        return Double(inter) / Double(unionCount)
    }

    // MARK: - Diversity-Aware Greedy Reranking

    private struct TopKEntry {
        let index: Int
        let score: Double
        let uuid: uuid_t
    }

    private static func compareUUIDLess(_ a: uuid_t, _ b: uuid_t) -> Bool {
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        if a.3 != b.3 { return a.3 < b.3 }
        if a.4 != b.4 { return a.4 < b.4 }
        if a.5 != b.5 { return a.5 < b.5 }
        if a.6 != b.6 { return a.6 < b.6 }
        if a.7 != b.7 { return a.7 < b.7 }
        if a.8 != b.8 { return a.8 < b.8 }
        if a.9 != b.9 { return a.9 < b.9 }
        if a.10 != b.10 { return a.10 < b.10 }
        if a.11 != b.11 { return a.11 < b.11 }
        if a.12 != b.12 { return a.12 < b.12 }
        if a.13 != b.13 { return a.13 < b.13 }
        if a.14 != b.14 { return a.14 < b.14 }
        return a.15 < b.15
    }

    /// Returns true if `lhs` ranks ahead of `rhs` (higher score, or smaller UUID on ties).
    private static func isBetterCandidate(_ lhs: TopKEntry, _ rhs: TopKEntry) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return compareUUIDLess(lhs.uuid, rhs.uuid)
    }

    private func topKIndices(
        from scored: [(track: Track, score: Double)],
        limit: Int
    ) -> [Int] {
        guard limit > 0, !scored.isEmpty else { return [] }
        if scored.count <= limit {
            var entries: [TopKEntry] = []
            entries.reserveCapacity(scored.count)
            for idx in 0..<scored.count {
                entries.append(TopKEntry(index: idx, score: scored[idx].score, uuid: scored[idx].track.id.uuid))
            }
            entries.sort { Self.isBetterCandidate($0, $1) }
            return entries.map(\.index)
        }

        // Bounded min-heap where heap[0] is the worst among the top `limit` entries seen so far.
        var heap: [TopKEntry] = []
        heap.reserveCapacity(limit)

        func siftUp(_ startIdx: Int) {
            var child = startIdx
            while child > 0 {
                let parent = (child - 1) >> 1
                // Keep worse element closer to root (so root is minimum/worst)
                if Self.isBetterCandidate(heap[parent], heap[child]) {
                    heap.swapAt(parent, child)
                    child = parent
                } else {
                    break
                }
            }
        }

        func siftDown(_ startIdx: Int) {
            var parent = startIdx
            let n = heap.count
            while true {
                let left = (parent << 1) + 1
                if left >= n { break }
                let right = left + 1
                var worst = left
                if right < n && Self.isBetterCandidate(heap[worst], heap[right]) {
                    worst = right
                }
                if Self.isBetterCandidate(heap[parent], heap[worst]) {
                    heap.swapAt(parent, worst)
                    parent = worst
                } else {
                    break
                }
            }
        }

        for idx in 0..<scored.count {
            let entry = TopKEntry(index: idx, score: scored[idx].score, uuid: scored[idx].track.id.uuid)
            if heap.count < limit {
                heap.append(entry)
                siftUp(heap.count - 1)
            } else if Self.isBetterCandidate(entry, heap[0]) {
                heap[0] = entry
                siftDown(0)
            }
        }

        heap.sort { Self.isBetterCandidate($0, $1) }
        return heap.map(\.index)
    }

    private func selectDiverse(
        scored: [(track: Track, score: Double)],
        count: Int,
        artistPenalty: Double,
        consecutiveArtistPenalty: Double,
        albumPenalty: Double
    ) -> [Track] {
        guard count > 0, !scored.isEmpty else { return [] }

        // Keep top window via O(N log K) bounded heap selection instead of sorting all 200k tracks
        let poolLimit = max(count * 8, 200)
        let topIndices = topKIndices(from: scored, limit: poolLimit)

        struct PoolItem {
            let track: Track
            let score: Double
            let artistKey: String
            let albumKey: String
        }

        var pool: [PoolItem] = []
        pool.reserveCapacity(topIndices.count)
        for idx in topIndices {
            let item = scored[idx]
            let artistRaw = item.track.primaryArtist.isEmpty ? item.track.albumArtistDisplay : item.track.primaryArtist
            pool.append(PoolItem(
                track: item.track,
                score: item.score,
                artistKey: normalizeToken(artistRaw),
                albumKey: normalizeToken(item.track.album)
            ))
        }

        var selected: [Track] = []
        selected.reserveCapacity(min(count, pool.count))
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        var lastArtistKey: String?

        while selected.count < count && !pool.isEmpty {
            var bestIdx = 0
            var bestAdjusted = -Double.infinity

            for i in 0..<pool.count {
                let item = pool[i]
                var adjusted = item.score
                if !item.artistKey.isEmpty {
                    let priorCount = artistCounts[item.artistKey] ?? 0
                    adjusted -= Double(priorCount) * artistPenalty
                    if item.artistKey == lastArtistKey {
                        adjusted -= consecutiveArtistPenalty
                    }
                }
                if !item.albumKey.isEmpty {
                    let priorAlbum = albumCounts[item.albumKey] ?? 0
                    adjusted -= Double(priorAlbum) * albumPenalty
                }

                if adjusted > bestAdjusted {
                    bestAdjusted = adjusted
                    bestIdx = i
                }
            }

            let chosen = pool.remove(at: bestIdx)
            selected.append(chosen.track)

            if !chosen.artistKey.isEmpty {
                artistCounts[chosen.artistKey, default: 0] += 1
                lastArtistKey = chosen.artistKey
            } else {
                lastArtistKey = nil
            }
            if !chosen.albumKey.isEmpty {
                albumCounts[chosen.albumKey, default: 0] += 1
            }
        }

        return selected
    }

    // MARK: - Helpers

    private func trackMatchesArtist(_ track: Track, normalizedArtist: String) -> Bool {
        if track.artists.contains(where: { normalizeToken($0) == normalizedArtist }) { return true }
        if track.albumArtists.contains(where: { normalizeToken($0) == normalizedArtist }) { return true }
        return false
    }

    private func normalizeToken(_ s: String) -> String {
        Self.normalizeTokenStatic(s)
    }

    private static func normalizeTokenStatic(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func randomUnit(_ rng: inout SeededRandomGenerator) -> Double {
        Double(rng.next() & 0x001F_FFFF_FFFF_FFFF) / Double(0x0020_0000_0000_0000)
    }
}

// MARK: - Harmonic Key (Camelot Wheel) Compatibility

private struct CamelotKey: Equatable {
    let number: Int // 1...12
    let isMajor: Bool // true = B, false = A

    func compatibilityScore(with other: CamelotKey) -> Double {
        if self == other {
            return 10.0
        }
        // Relative major/minor (same number, A <-> B)
        if self.number == other.number {
            return 7.5
        }
        // Adjacent fifth (+1 or -1 mod 12 on same mode)
        let diff = (self.number - other.number + 12) % 12
        if self.isMajor == other.isMajor && (diff == 1 || diff == 11) {
            return 7.0
        }
        return 0.0
    }

    private static let table: [String: CamelotKey] = [
        "C": CamelotKey(number: 8, isMajor: true),
        "G": CamelotKey(number: 9, isMajor: true),
        "D": CamelotKey(number: 10, isMajor: true),
        "A": CamelotKey(number: 11, isMajor: true),
        "E": CamelotKey(number: 12, isMajor: true),
        "B": CamelotKey(number: 1, isMajor: true),
        "CB": CamelotKey(number: 1, isMajor: true),
        "F#": CamelotKey(number: 2, isMajor: true),
        "GB": CamelotKey(number: 2, isMajor: true),
        "C#": CamelotKey(number: 3, isMajor: true),
        "DB": CamelotKey(number: 3, isMajor: true),
        "AB": CamelotKey(number: 4, isMajor: true),
        "G#": CamelotKey(number: 4, isMajor: true),
        "EB": CamelotKey(number: 5, isMajor: true),
        "D#": CamelotKey(number: 5, isMajor: true),
        "BB": CamelotKey(number: 6, isMajor: true),
        "A#": CamelotKey(number: 6, isMajor: true),
        "F": CamelotKey(number: 7, isMajor: true),

        "AM": CamelotKey(number: 8, isMajor: false),
        "EM": CamelotKey(number: 9, isMajor: false),
        "BM": CamelotKey(number: 10, isMajor: false),
        "F#M": CamelotKey(number: 11, isMajor: false),
        "GBM": CamelotKey(number: 11, isMajor: false),
        "C#M": CamelotKey(number: 12, isMajor: false),
        "DBM": CamelotKey(number: 12, isMajor: false),
        "G#M": CamelotKey(number: 1, isMajor: false),
        "ABM": CamelotKey(number: 1, isMajor: false),
        "D#M": CamelotKey(number: 2, isMajor: false),
        "EBM": CamelotKey(number: 2, isMajor: false),
        "BBM": CamelotKey(number: 3, isMajor: false),
        "A#M": CamelotKey(number: 3, isMajor: false),
        "FM": CamelotKey(number: 4, isMajor: false),
        "CM": CamelotKey(number: 5, isMajor: false),
        "GM": CamelotKey(number: 6, isMajor: false),
        "DM": CamelotKey(number: 7, isMajor: false)
    ]

    static func parse(_ raw: String) -> CamelotKey? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "MAJOR", with: "")
            .replacingOccurrences(of: "MAJ", with: "")
            .replacingOccurrences(of: "MINOR", with: "M")
            .replacingOccurrences(of: "MIN", with: "M")

        // Camelot notation: 1A...12B
        if let last = s.last, last == "A" || last == "B",
           let num = Int(s.dropLast()), (1...12).contains(num) {
            return CamelotKey(number: num, isMajor: last == "B")
        }

        // Standard pitch notation
        return Self.table[s]
    }
}

// MARK: - Wave 2 (B4): Rule-Enforced Continuous Auto-DJ & Weighted Playlist Mixer

/// Result returned by rule-enforced Auto-DJ and Weighted Playlist Mixer generation (B4).
public struct AutoDJMixResult: Sendable {
    public let tracks: [Track]
    public let warnings: [String]
    public let constraintNote: String?
    public let emptyReason: String?

    public init(
        tracks: [Track],
        warnings: [String] = [],
        constraintNote: String? = nil,
        emptyReason: String? = nil
    ) {
        self.tracks = tracks
        self.warnings = warnings
        self.constraintNote = constraintNote
        self.emptyReason = emptyReason
    }
}

extension AutoDJEngine {

    /// Resolves a built-in Auto-DJ rule pool from `library` (before exclusion filters).
    public static func tracksForBuiltInRule(
        _ rule: AutoDJBuiltInRule,
        in library: [Track],
        referenceDate: Date = Date()
    ) -> [Track] {
        switch rule {
        case .fiveStarFavorites:
            return library.filter { $0.rating >= 90 || $0.isLoved }
        case .recentlyAdded:
            let cutoff = referenceDate.addingTimeInterval(-30 * 24 * 3600)
            let recent = library.filter { $0.dateAdded >= cutoff }
            return recent.isEmpty ? Array(library.sorted { $0.dateAdded > $1.dateAdded }.prefix(200)) : recent
        case .neverPlayed:
            return library.filter { $0.playCount == 0 }
        case .forgottenFavorites:
            let cutoff = referenceDate.addingTimeInterval(-60 * 24 * 3600)
            return library.filter { ($0.rating >= 80 || $0.isLoved || $0.playCount >= 3) && ($0.lastPlayed == nil || $0.lastPlayed! < cutoff) }
        case .hiResDiscovery:
            return library.filter { $0.computedIsHiRes || $0.isLossless || $0.format.isLossless }
        case .allLibrary:
            return library
        }
    }

    /// Strict eligibility predicate for `AutoDJRules`. Never silently relaxes rules.
    private static func isTrackEligible(
        _ track: Track,
        rules: AutoDJRules,
        excludedIDs: Set<UUID>,
        excludeOffline: Bool,
        referenceDate: Date
    ) -> Bool {
        guard !track.isCorrupt else { return false }
        if excludeOffline && track.isOffline { return false }
        if excludedIDs.contains(track.id) { return false }
        if rules.skipMarkedTracks && track.isSkippedInAutomation { return false }
        if rules.minRating > 0 && track.rating < rules.minRating { return false }
        if rules.recentlyPlayedHours > 0, let lp = track.lastPlayed {
            let cutoff = referenceDate.addingTimeInterval(-Double(rules.recentlyPlayedHours) * 3600.0)
            if lp >= cutoff { return false }
        }
        return true
    }

    private static func primaryNormalizedArtist(for track: Track) -> String {
        let raw = track.artists.first ?? track.artistDisplay
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Generates an Auto-DJ mix strictly obeying `AutoDJRules` (skip marked tracks, minimum rating,
    /// recently-played window, and hard artist separation). Never silently loosens rules when empty.
    public func generateMixWithRules(
        seed: AutoDJSeed,
        rules: AutoDJRules,
        library: [Track],
        count: Int? = nil,
        excludedTrackIDs: Set<UUID> = [],
        recentArtistNames: [String] = [],
        excludeOffline: Bool = true,
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil
    ) -> AutoDJMixResult {
        let targetCount = max(1, count ?? rules.refillBatchSize)
        guard !library.isEmpty else {
            return AutoDJMixResult(tracks: [], emptyReason: "Your library has no tracks.")
        }

        let strictlyEligible = library.filter {
            Self.isTrackEligible(
                $0,
                rules: rules,
                excludedIDs: excludedTrackIDs,
                excludeOffline: excludeOffline,
                referenceDate: referenceDate
            )
        }
        guard !strictlyEligible.isEmpty else {
            return AutoDJMixResult(
                tracks: [],
                emptyReason: "No matching tracks meet the active Auto-DJ rules."
            )
        }

        // Preserve seed context even if seed track itself was played recently
        var seedPool = strictlyEligible
        if case .track(let sid) = seed,
           !strictlyEligible.contains(where: { $0.id == sid }),
           let seedTrack = library.first(where: { $0.id == sid }) {
            seedPool.append(seedTrack)
        }

        let candidates = generateMix(
            seed: seed,
            library: seedPool,
            count: min(strictlyEligible.count, max(targetCount * 3, 60)),
            recentHistoryTrackIDs: excludedTrackIDs,
            excludeOffline: excludeOffline,
            referenceDate: referenceDate,
            randomSeed: randomSeed
        ).filter { track in
            Self.isTrackEligible(
                track,
                rules: rules,
                excludedIDs: excludedTrackIDs,
                excludeOffline: excludeOffline,
                referenceDate: referenceDate
            )
        }

        // Enforce strict artist separation across recent queue tail + newly chosen tracks
        let sep = rules.artistSeparation
        var recentArtists = recentArtistNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var picked: [Track] = []
        var usedIDs = excludedTrackIDs
        for track in candidates {
            guard picked.count < targetCount else { break }
            guard !usedIDs.contains(track.id) else { continue }
            let artist = Self.primaryNormalizedArtist(for: track)
            if sep > 0 && !artist.isEmpty {
                let tail = recentArtists.suffix(sep)
                if tail.contains(artist) { continue }
            }
            picked.append(track)
            usedIDs.insert(track.id)
            if !artist.isEmpty { recentArtists.append(artist) }
        }

        if picked.isEmpty {
            return AutoDJMixResult(
                tracks: [],
                emptyReason: "No matching tracks satisfy rating, recency, and artist separation rules."
            )
        }

        let note: String? = picked.count < targetCount
            ? "Added \(picked.count) of \(targetCount) requested tracks under current Auto-DJ exclusions."
            : nil
        return AutoDJMixResult(tracks: picked, constraintNote: note)
    }

    /// Generates a weighted playlist mix from multiple named pools (manual playlists, smart playlists,
    /// or built-in rules) with strict deduplication across overlapping sources, hard `AutoDJRules`
    /// enforcement, unavailable/empty source warnings, and clear constraint explanations (B4).
    public func generateWeightedMix(
        preset: WeightedMixPreset,
        rules: AutoDJRules,
        sourcePools: [UUID: (label: String, isAvailable: Bool, tracks: [Track])],
        count: Int? = nil,
        excludedTrackIDs: Set<UUID> = [],
        recentArtistNames: [String] = [],
        excludeOffline: Bool = true,
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil
    ) -> AutoDJMixResult {
        let targetCount = max(1, count ?? rules.refillBatchSize)
        var rng = SeededRandomGenerator(seed: randomSeed ?? UInt64.random(in: 1...UInt64.max))
        var warnings: [String] = []

        struct ActiveLane {
            let source: WeightedMixSource
            let label: String
            var candidates: [Track]
            var cursor: Int = 0
            let quota: Int
            var pickedCount: Int = 0
        }

        let activeSources = preset.sources.filter { $0.weightPercent > 0 }
        guard !activeSources.isEmpty else {
            return AutoDJMixResult(tracks: [], warnings: ["Add at least one source with weight above 0%."], emptyReason: "No matching tracks")
        }

        let weightTotal = max(1, activeSources.reduce(0) { $0 + $1.weightPercent })
        // Largest-remainder quotas summing to targetCount
        var rawQuotas: [(index: Int, floorQ: Int, frac: Double)] = []
        var quotaSum = 0
        for (i, src) in activeSources.enumerated() {
            let exact = Double(src.weightPercent) * Double(targetCount) / Double(weightTotal)
            let fl = Int(floor(exact))
            rawQuotas.append((i, fl, exact - Double(fl)))
            quotaSum += fl
        }
        var quotas = rawQuotas.map(\.floorQ)
        var rem = targetCount - quotaSum
        for item in rawQuotas.sorted(by: { $0.frac > $1.frac }) where rem > 0 {
            quotas[item.index] += 1
            rem -= 1
        }

        var lanes: [ActiveLane] = []
        for (idx, src) in activeSources.enumerated() {
            guard let pool = sourcePools[src.id] else {
                warnings.append("One selected source is no longer available.")
                continue
            }
            if !pool.isAvailable {
                warnings.append("\"\(pool.label)\" is unavailable.")
                continue
            }
            var filtered = pool.tracks.filter {
                Self.isTrackEligible(
                    $0,
                    rules: rules,
                    excludedIDs: excludedTrackIDs,
                    excludeOffline: excludeOffline,
                    referenceDate: referenceDate
                )
            }
            if filtered.isEmpty {
                warnings.append("\"\(pool.label)\" has no eligible tracks under current rules.")
                continue
            }
            filtered.shuffle(using: &rng)
            lanes.append(ActiveLane(source: src, label: pool.label, candidates: filtered, quota: quotas[idx]))
        }

        guard !lanes.isEmpty else {
            return AutoDJMixResult(
                tracks: [],
                warnings: warnings,
                emptyReason: "No matching tracks across selected mix sources."
            )
        }

        // Weighted Deficit Round-Robin interleaving with global deduplication & artist separation
        let sep = rules.artistSeparation
        var recentArtists = recentArtistNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var usedIDs = excludedTrackIDs
        var picked: [Track] = []
        picked.reserveCapacity(targetCount)

        func nextCandidate(in laneIndex: Int) -> Track? {
            var c = lanes[laneIndex].cursor
            let list = lanes[laneIndex].candidates
            while c < list.count {
                let candidate = list[c]
                c += 1
                if usedIDs.contains(candidate.id) { continue }
                let artist = Self.primaryNormalizedArtist(for: candidate)
                if sep > 0 && !artist.isEmpty && recentArtists.suffix(sep).contains(artist) {
                    continue
                }
                lanes[laneIndex].cursor = c
                return candidate
            }
            lanes[laneIndex].cursor = c
            return nil
        }

        var progressed = true
        while picked.count < targetCount && progressed {
            progressed = false
            // Order lanes by highest remaining deficit ratio so proportions stay smooth from track 1
            let orderedLaneIndices = lanes.indices.sorted { a, b in
                let remA = lanes[a].quota - lanes[a].pickedCount
                let remB = lanes[b].quota - lanes[b].pickedCount
                if remA != remB { return remA > remB }
                return lanes[a].source.weightPercent > lanes[b].source.weightPercent
            }
            for li in orderedLaneIndices {
                guard picked.count < targetCount else { break }
                guard lanes[li].pickedCount < lanes[li].quota else { continue }
                if let track = nextCandidate(in: li) {
                    picked.append(track)
                    usedIDs.insert(track.id)
                    let artist = Self.primaryNormalizedArtist(for: track)
                    if !artist.isEmpty { recentArtists.append(artist) }
                    lanes[li].pickedCount += 1
                    progressed = true
                }
            }
        }

        // Fill remaining slots from any lane that still has eligible non-duplicate candidates
        var overflowed = false
        if picked.count < targetCount {
            var anyAdded = true
            while picked.count < targetCount && anyAdded {
                anyAdded = false
                for li in lanes.indices {
                    guard picked.count < targetCount else { break }
                    if let track = nextCandidate(in: li) {
                        picked.append(track)
                        usedIDs.insert(track.id)
                        let artist = Self.primaryNormalizedArtist(for: track)
                        if !artist.isEmpty { recentArtists.append(artist) }
                        lanes[li].pickedCount += 1
                        overflowed = true
                        anyAdded = true
                    }
                }
            }
        }

        if picked.isEmpty {
            return AutoDJMixResult(
                tracks: [],
                warnings: warnings,
                emptyReason: "No matching tracks satisfy rating, recency, and artist separation rules."
            )
        }

        let missedQuotas = lanes.filter { $0.pickedCount < $0.quota }
        var constraintNote: String? = nil
        if !missedQuotas.isEmpty || overflowed || picked.count < targetCount {
            let shortNames = missedQuotas.map(\.label).joined(separator: ", ")
            if !shortNames.isEmpty {
                constraintNote = "Eligibility rules or source size limited \(shortNames); remaining slots used other eligible sources without duplicates."
            } else if picked.count < targetCount {
                constraintNote = "Only \(picked.count) of \(targetCount) tracks matched current Auto-DJ rules."
            }
        }

        return AutoDJMixResult(
            tracks: picked,
            warnings: warnings,
            constraintNote: constraintNote
        )
    }
}
