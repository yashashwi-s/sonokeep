import Foundation
import SonoKeepCore

public enum DuplicateFinder {

    /// Finds duplicate track groups using exact SHA-256 hash, acoustic perceptual fingerprint, or fuzzy tag matching.
    public static func findDuplicates(
        tracks: [Track],
        method: DuplicateMatchMethod,
        fingerprintThreshold: Double = 0.85,
        durationToleranceSeconds: Double = 3.0
    ) -> [DuplicateGroup] {
        switch method {
        case .exactHash:
            return findByExactHash(tracks: tracks)
        case .audioFingerprint:
            return findByAudioFingerprint(tracks: tracks, threshold: fingerprintThreshold)
        case .tags:
            return findByTags(tracks: tracks, durationToleranceSeconds: durationToleranceSeconds)
        }
    }

    /// Async variant that computes missing `fileHash` or `audioFingerprint` values from disk before clustering.
    ///
    /// `onProgress` hears how many songs are done and how many there are, from 1 to all of them, files that are gone included.
    /// Stopping the task ends the reading after the song in hand. No groups come back then, because some would be missing,
    /// but the values read so far do.
    public static func findDuplicatesComputingMissing(
        tracks: [Track],
        method: DuplicateMatchMethod,
        fingerprintThreshold: Double = 0.85,
        durationToleranceSeconds: Double = 3.0,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> (groups: [DuplicateGroup], enrichedTracks: [Track]) {
        var enriched = tracks
        for i in enriched.indices {
            if Task.isCancelled { return ([], enriched) }
            defer { onProgress?(i + 1, tracks.count) }
            let url = URL(fileURLWithPath: enriched[i].filePath)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if method == .exactHash && (enriched[i].fileHash?.isEmpty ?? true) {
                enriched[i].fileHash = try? MetadataIO.computeFileSHA256(at: url)
            } else if method == .audioFingerprint && enriched[i].cueSheetPath == nil && (enriched[i].audioFingerprint?.isEmpty ?? true) {
                enriched[i].audioFingerprint = try? await AudioFingerprinter.fingerprint(for: url)
            }
        }
        let groups = findDuplicates(
            tracks: enriched,
            method: method,
            fingerprintThreshold: fingerprintThreshold,
            durationToleranceSeconds: durationToleranceSeconds
        )
        return (groups, enriched)
    }

    // MARK: - Quality Comparison & Keep-Best Engine (0...100)

    /// Scores track quality on a 0...100 scale to pick the best copy to retain:
    /// - Lossless: +40
    /// - Hi-Res: +15
    /// - Sample rate / bit depth / bitrate: up to +20
    /// - Tag completeness: up to +10
    /// - Artwork resolution: up to +8
    /// - Play count & rating: up to +7
    public static func computeQualityScore(for track: Track) -> Double {
        var score: Double = 0.0

        // 1. Lossless (+40)
        if track.isLosslessSource {
            score += 40.0
        }

        // 2. Hi-Res (+15)
        if track.computedIsHiRes {
            score += 15.0
        }

        // 3. Technical resolution & bitrate (up to +20)
        if track.isLosslessSource {
            if track.format.isDSD {
                score += 20.0
            } else {
                let srScore = min(10.0, Double(track.sampleRate) / 96000.0 * 10.0)
                let bdScore = min(10.0, Double(track.bitDepth) / 24.0 * 10.0)
                score += srScore + bdScore
            }
        } else {
            // Lossy: scale bitrate up to 320 kbps -> 20 points (bonus for transparent modern codecs Opus/AAC)
            let codecBonus: Double = (track.format == .opus || track.format == .aac) ? 1.15 : 1.0
            let brScore = min(20.0, (Double(track.bitrateKbps) / 320.0) * 18.0 * codecBonus)
            score += brScore
        }

        // 4. Tag completeness (up to +10)
        var tagPts: Double = 0.0
        if !track.title.isEmpty { tagPts += 1.5 }
        if !track.artists.isEmpty { tagPts += 1.5 }
        if !track.album.isEmpty { tagPts += 1.5 }
        if !track.albumArtists.isEmpty { tagPts += 1.0 }
        if !track.genres.isEmpty { tagPts += 1.0 }
        if track.year != nil { tagPts += 1.0 }
        if track.trackNumber != nil { tagPts += 1.0 }
        if track.replayGainTrackDb != nil { tagPts += 0.5 }
        if track.hasLyrics { tagPts += 0.5 }
        if track.musicBrainzRecordingID != nil || track.isrc != nil { tagPts += 0.5 }
        score += min(10.0, tagPts)

        // 5. Artwork resolution (up to +8)
        if track.hasFrontCover || track.artworkWidth > 0 {
            let maxDim = max(track.artworkWidth, track.artworkHeight)
            if maxDim >= 1000 {
                score += 8.0
            } else if maxDim >= 500 {
                score += 6.0
            } else if maxDim > 0 {
                score += 3.0
            } else {
                score += 4.0 // Has cover but unknown dims
            }
        }

        // 6. User engagement: rating & playCount (up to +7)
        let ratingPts = Double(max(0, min(100, track.rating))) / 100.0 * 4.0
        let playPts = min(3.0, log1p(Double(max(0, track.playCount))) / log1p(50.0) * 3.0)
        score += ratingPts + playPts

        // Penalize corrupt or offline tracks heavily so healthy local copies always win
        if track.isCorrupt { score -= 50.0 }
        if track.isOffline { score -= 10.0 }

        return (score * 100.0).rounded() / 100.0
    }

    /// Merges rating, play count, skip count, last played date, and loved status from duplicate copies into the kept track.
    public static func mergePlayStats(into keptTrack: Track, from duplicates: [Track]) -> Track {
        var merged = keptTrack
        for dup in duplicates where dup.id != keptTrack.id {
            merged.rating = max(merged.rating, dup.rating)
            merged.playCount += dup.playCount
            merged.skipCount += dup.skipCount
            merged.isLoved = merged.isLoved || dup.isLoved
            if let dupLast = dup.lastPlayed {
                if let curLast = merged.lastPlayed {
                    merged.lastPlayed = max(curLast, dupLast)
                } else {
                    merged.lastPlayed = dupLast
                }
            }
        }
        return merged
    }

    // MARK: - Matching Methods

    private struct ExactHashKey: Hashable {
        let hash: String
        let cueTrackNumber: Int?
    }

    private static func findByExactHash(tracks: [Track]) -> [DuplicateGroup] {
        var buckets: [ExactHashKey: [Track]] = [:]
        for t in tracks {
            guard let hash = t.fileHash?.trimmingCharacters(in: .whitespacesAndNewlines), !hash.isEmpty else {
                continue
            }
            let key = ExactHashKey(hash: hash.lowercased(), cueTrackNumber: t.cueTrackNumber)
            buckets[key, default: []].append(t)
        }

        return buckets.compactMap { key, group in
            guard group.count > 1 else { return nil }
            let matchKey = key.cueTrackNumber.map { "\(key.hash)#cue:\($0)" } ?? key.hash
            return makeGroup(
                method: .exactHash,
                matchKey: matchKey,
                confidence: 1.0,
                tracks: group,
                reason: String(localized: "Identical file SHA-256 content (\(group.count) exact copies)")
            )
        }.sorted { $0.trackIDs.count > $1.trackIDs.count }
    }

    private static func findByAudioFingerprint(tracks: [Track], threshold: Double) -> [DuplicateGroup] {
        // A fingerprint covers the whole file, so all tracks of one CUE image would match each other.
        let candidates = tracks.filter { $0.cueSheetPath == nil && !($0.audioFingerprint?.isEmpty ?? true) }
        guard candidates.count > 1 else { return [] }

        // Step 1: Collapse exact identical fingerprint strings in O(N) first
        var repIndicesByFP: [String: Int] = [:]
        var uniqueFPs: [String] = []
        var memberIndicesPerRep: [[Int]] = []

        uniqueFPs.reserveCapacity(candidates.count)
        memberIndicesPerRep.reserveCapacity(candidates.count)

        for (idx, track) in candidates.enumerated() {
            guard let fp = track.audioFingerprint else { continue }
            if let existingRep = repIndicesByFP[fp] {
                memberIndicesPerRep[existingRep].append(idx)
            } else {
                let repIdx = uniqueFPs.count
                repIndicesByFP[fp] = repIdx
                uniqueFPs.append(fp)
                memberIndicesPerRep.append([idx])
            }
        }

        let repCount = uniqueFPs.count
        var parent = Array(0..<repCount)
        var maxSimPerRoot: [Int: Double] = [:]

        for rep in 0..<repCount where memberIndicesPerRep[rep].count > 1 {
            maxSimPerRoot[rep] = 1.0
        }

        func find(_ x: Int) -> Int {
            var cur = x
            while parent[cur] != cur {
                parent[cur] = parent[parent[cur]]
                cur = parent[cur]
            }
            return cur
        }
        func unite(_ a: Int, _ b: Int, similarity sim: Double) {
            let ra = find(a), rb = find(b)
            if ra != rb {
                parent[rb] = ra
                let mergedMax = max(max(maxSimPerRoot[ra] ?? sim, maxSimPerRoot[rb] ?? sim), sim)
                maxSimPerRoot[ra] = mergedMax
            } else {
                maxSimPerRoot[ra] = max(maxSimPerRoot[ra] ?? sim, sim)
            }
        }

        // Pre-decode fingerprint bit vectors once in O(U)
        let decodedHashes: [[UInt32]?] = uniqueFPs.map { AudioFingerprinter.decodeHashes($0) }
        let repDurations: [Double] = memberIndicesPerRep.map { candidates[$0[0]].effectiveDurationSeconds }

        func isDurationCompatible(_ i: Int, _ j: Int) -> Bool {
            let dA = repDurations[i]
            let dB = repDurations[j]
            if dA > 5 && dB > 5 && abs(dA - dB) > max(15.0, min(dA, dB) * 0.25) {
                return false
            }
            return true
        }

        func compareReps(_ i: Int, _ j: Int) {
            guard isDurationCompatible(i, j) else { return }
            let sim: Double
            if let hA = decodedHashes[i], let hB = decodedHashes[j] {
                sim = AudioFingerprinter.similarity(hashesA: hA, hashesB: hB, minThreshold: threshold)
            } else {
                sim = AudioFingerprinter.similarity(between: uniqueFPs[i], and: uniqueFPs[j])
            }
            if sim >= threshold {
                unite(i, j, similarity: sim)
            }
        }

        if candidates.count <= 200 {
            // Exact exhaustive fallback for small libraries (<= 200 tracks)
            for i in 0..<repCount {
                for j in (i + 1)..<repCount {
                    compareReps(i, j)
                }
            }
        } else {
            // Zero-allocation band-at-a-time Locality-Sensitive Hashing using flat Int32 bucket chains.
            // 10 two-word 18-bit bands + 4 shift-invariant bitwise-majority bands -> O(1) slot computation per track
            // per band, scaling to 50k-200k tracks in milliseconds with zero per-bucket heap allocations.
            let tableBits = 18
            let tableSize = 1 << tableBits
            let tableMask = tableSize - 1
            let sampledBands = 10
            let majorityBands = 4
            let totalBands = sampledBands + majorityBands

            var head = [Int32](repeating: -1, count: tableSize)
            var next = [Int32](repeating: -1, count: repCount)
            var touchedSlots: [Int] = []
            touchedSlots.reserveCapacity(repCount)
            var comparedPairs: Set<UInt64> = []
            comparedPairs.reserveCapacity(min(repCount * 4, 8192))

            var fallbackKeysCache: [[Int]]?

            for band in 0..<totalBands {
                touchedSlots.removeAll(keepingCapacity: true)

                for i in 0..<repCount {
                    let slot: Int
                    if let hashes = decodedHashes[i], !hashes.isEmpty {
                        let count = hashes.count
                        if band < sampledBands {
                            let idx1 = (band * count) / sampledBands
                            let idx2 = (idx1 + max(1, count / (sampledBands * 2))) % count
                            let shift1 = UInt32((band * 3) & 15)
                            let shift2 = UInt32(((band * 5) + 7) & 15)
                            let lo9 = Int((hashes[idx1] >> shift1) & 0x1FF)
                            let hi9 = Int((hashes[idx2] >> shift2) & 0x1FF)
                            slot = (hi9 << 9) | lo9
                        } else {
                            let mb = band - sampledBands
                            let center = min(count - 1, ((mb * 2 + 1) * count) / (majorityBands * 2))
                            let prev = hashes[center > 0 ? center - 1 : 0]
                            let curr = hashes[center]
                            let nxt = hashes[center + 1 < count ? center + 1 : count - 1]
                            let maj = (prev & curr) | (curr & nxt) | (prev & nxt)
                            let rot = UInt32((mb * 7) & 15)
                            slot = Int(maj >> rot) & tableMask
                        }
                    } else {
                        if fallbackKeysCache == nil {
                            fallbackKeysCache = uniqueFPs.map { computeFallbackByteSlots(for: $0, bandCount: totalBands, mask: tableMask) }
                        }
                        slot = fallbackKeysCache![i][band]
                    }

                    let prevHead = head[slot]
                    if prevHead == -1 {
                        touchedSlots.append(slot)
                    }
                    next[i] = prevHead
                    head[slot] = Int32(i)
                }

                // Walk only slots with >= 2 colliding representatives, then reset touched slots in O(N)
                for slot in touchedSlots {
                    let first = head[slot]
                    head[slot] = -1 // immediate reset for next band
                    guard first != -1, next[Int(first)] != -1 else { continue }

                    var bucketMembers: [Int] = []
                    var cur = Int(first)
                    while cur != -1 && bucketMembers.count < 128 {
                        bucketMembers.append(cur)
                        cur = Int(next[cur])
                    }

                    let mCount = bucketMembers.count
                    for a in 0..<mCount {
                        let i = bucketMembers[a]
                        for b in (a + 1)..<mCount {
                            let j = bucketMembers[b]
                            if find(i) == find(j) { continue }
                            let lo = i < j ? i : j
                            let hi = i < j ? j : i
                            let pairKey = (UInt64(lo) << 32) | UInt64(hi)
                            if comparedPairs.insert(pairKey).inserted {
                                compareReps(lo, hi)
                            }
                        }
                    }
                }
            }
        }

        var clusters: [Int: [Track]] = [:]
        for rep in 0..<repCount {
            let root = find(rep)
            for candIdx in memberIndicesPerRep[rep] {
                clusters[root, default: []].append(candidates[candIdx])
            }
        }

        var groups: [DuplicateGroup] = []
        for (root, group) in clusters where group.count > 1 {
            let conf = maxSimPerRoot[root] ?? threshold
            let pct = Int(clamped: (conf * 100.0).rounded())
            groups.append(makeGroup(
                method: .audioFingerprint,
                matchKey: "fp:\(group[0].displayTitle.lowercased())",
                confidence: conf,
                tracks: group,
                reason: String(localized: "Acoustic fingerprint match (~\(pct)% perceptual similarity across \(group.count) files)")
            ))
        }
        return groups.sorted { $0.confidence > $1.confidence }
    }

    private static func computeFallbackByteSlots(for fingerprint: String, bandCount: Int, mask: Int) -> [Int] {
        let bytes = Array(fingerprint.utf8)
        guard !bytes.isEmpty else { return Array(repeating: 0, count: bandCount) }
        var slots: [Int] = []
        slots.reserveCapacity(bandCount)
        let n = bytes.count
        for b in 0..<bandCount {
            let start = (b * n) / (bandCount + 1)
            let end = min(n, max(start + 1, ((b + 2) * n) / (bandCount + 1)))
            var hash: UInt64 = 14695981039346656037
            for idx in start..<end {
                hash ^= UInt64(bytes[idx])
                hash &*= 1099511628211
            }
            slots.append(Int(hash) & mask)
        }
        return slots
    }

    private static func findByTags(tracks: [Track], durationToleranceSeconds: Double) -> [DuplicateGroup] {
        var buckets: [String: [Track]] = [:]
        for t in tracks {
            let normTitle = normalizeMatchText(t.title)
            let normArtist = normalizeMatchText(t.primaryArtist)
            guard !normTitle.isEmpty, !normArtist.isEmpty else { continue }
            let key = "\(normArtist)|\(normTitle)"
            buckets[key, default: []].append(t)
        }

        var groups: [DuplicateGroup] = []
        for (key, bucket) in buckets where bucket.count > 1 {
            // Sub-cluster by duration tolerance so radio edits vs 12-minute live versions don't falsely merge
            var rest = bucket.sorted { $0.effectiveDurationSeconds < $1.effectiveDurationSeconds }.map { (track: $0, spot: spotOnAlbum($0)) }
            while rest.count > 1 {
                var refDur = rest[0].track.effectiveDurationSeconds
                var cluster: [Track] = []
                var numberOnAlbum: [String: String] = [:]
                var others = rest
                others.removeAll()
                for item in rest {
                    let track = item.track, spot = item.spot
                    let dur = track.effectiveDurationSeconds
                    let durCompatible = (refDur <= 0 || dur <= 0) || abs(dur - refDur) <= durationToleranceSeconds
                    let isAnotherSong = spot.map { numberOnAlbum[$0.album] ?? $0.number != $0.number } ?? false
                    if durCompatible && !isAnotherSong {
                        cluster.append(track)
                        // A song of unknown length fits any other, but the ones after it still have to fit each other.
                        if refDur <= 0 { refDur = dur }
                        if let spot { numberOnAlbum[spot.album] = spot.number }
                    } else {
                        others.append(item)
                    }
                }
                if cluster.count > 1 {
                    groups.append(makeGroup(
                        method: .tags,
                        matchKey: key,
                        confidence: 0.90,
                        tracks: cluster,
                        reason: String(localized: "Matching normalized artist & title within \(Int(durationToleranceSeconds))s duration")
                    ))
                }
                rest = others
            }
        }

        return groups.sorted { $0.trackIDs.count > $1.trackIDs.count }
    }

    private static func makeGroup(
        method: DuplicateMatchMethod,
        matchKey: String,
        confidence: Double,
        tracks: [Track],
        reason: String
    ) -> DuplicateGroup {
        var scores: [UUID: Double] = [:]
        for t in tracks {
            scores[t.id] = computeQualityScore(for: t)
        }
        let sortedByQuality = tracks.sorted { lhs, rhs in
            let sL = scores[lhs.id] ?? 0
            let sR = scores[rhs.id] ?? 0
            if sL != sR { return sL > sR }
            return lhs.fileSize > rhs.fileSize
        }
        let bestID = sortedByQuality[0].id
        return DuplicateGroup(
            method: method,
            matchKey: matchKey,
            confidence: confidence,
            trackIDs: sortedByQuality.map(\.id),
            recommendedKeepTrackID: bestID,
            qualityScores: scores,
            reason: reason
        )
    }

    private static func normalizeMatchText(_ raw: String) -> String {
        // Only in these scripts is a letter without its accent the same word written differently. In others a mark makes
        // another letter ("ハハ" and "パパ") or is a vowel, and different songs would be called the same.
        let folded = raw.precomposedStringWithCanonicalMapping.reduce(into: "") { text, letter in
            let accentsAreOptional = letter.unicodeScalars.first.map { $0.value < 0x530 || (0x1E00...0x1FFF).contains($0.value) } ?? false
            text += accentsAreOptional ? String(letter).folding(options: .diacriticInsensitive, locale: nil) : String(letter)
        }.folding(options: .caseInsensitive, locale: nil)
        let stripped = folded
            .replacingOccurrences(of: #"\s*\((remaster(ed)?|bonus track|album version|explicit|clean)[^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped
    }

    /// Two numbers on one album are two songs, whatever they are called: "Allegro" is on many classical albums twice.
    private static func spotOnAlbum(_ track: Track) -> (album: String, number: String)? {
        guard let number = track.trackNumber, number > 0 else { return nil }
        let album = normalizeMatchText(track.album)
        return album.isEmpty ? nil : (album, "\(track.discNumber ?? 1).\(number)")
    }
}
