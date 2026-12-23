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
    /// The day it was picked for, `yyyy-MM-dd` in the person's own time zone.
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

/// Offline discovery from the person's own library: a path between two songs, a trip through the years, the album of
/// the day, deep cuts, and the mood pad. Works from tags, and from on-device sound analysis where there is one.
///
/// Everything here reads the whole library, so call it away from the main thread.
public enum SonicJourneyEngine {

    // MARK: - 1. Sonic Journey (Track A -> Track B Stepping-Stone Path)

    /// The songs near the route that are searched for a path. Keeps a journey through a huge library quick.
    private static let corridorSize = 320

    /// Finds the smoothest path from `start` to `destination` through `library`.
    /// Minimizes the sum of the squared distances between neighbours, which prefers several small steps to one jump.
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

        var builder = ProfileBuilder(vectors: vectorsByTrackID)
        let startProfile = builder.profile(for: start)
        let destinationProfile = builder.profile(for: destination)

        let eligible = library.filter { !$0.isSkippedInAutomation && $0.id != start.id && $0.id != destination.id }
        let candidates: [(track: Track, profile: Profile)]
        if eligible.count <= corridorSize {
            candidates = eligible.map { ($0, builder.profile(for: $0)) }
        } else {
            var detours: [(index: Int, detour: Double)] = []
            detours.reserveCapacity(eligible.count)
            var profiles: [Profile] = []
            profiles.reserveCapacity(eligible.count)
            for (index, track) in eligible.enumerated() {
                let profile = builder.profile(for: track)
                profiles.append(profile)
                detours.append((index, startProfile.distance(to: profile) + profile.distance(to: destinationProfile)))
            }
            candidates = detours
                .sorted { ($0.detour, $0.index) < ($1.detour, $1.index) }
                .prefix(corridorSize)
                .map { (eligible[$0.index], profiles[$0.index]) }
        }

        let nodes = [(track: start, profile: startProfile)] + candidates + [(track: destination, profile: destinationProfile)]
        let n = nodes.count
        let startIdx = 0
        let destIdx = n - 1
        let maxEdges = max(2, min(10, maxIntermediateHops + 1))

        // Shortest path for every number of steps up to `maxEdges`.
        var dist = Array(repeating: Array(repeating: Double.infinity, count: n), count: maxEdges + 1)
        var prev = Array(repeating: Array(repeating: -1, count: n), count: maxEdges + 1)
        dist[0][startIdx] = 0.0

        var dMat = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = nodes[i].profile.distance(to: nodes[j].profile)
                dMat[i][j] = d
                dMat[j][i] = d
            }
        }

        for hop in 1...maxEdges {
            for u in 0..<n where dist[hop - 1][u].isFinite {
                for v in 0..<n where v != u {
                    // Two songs in a row by the same artist cost a little, so journeys stay varied.
                    let sameArtistPenalty: Double = (u != startIdx && v != destIdx && nodes[u].profile.artist == nodes[v].profile.artist) ? 0.08 : 0.0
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

        // At least one song in between when there is one to choose from.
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
            let tid = nodes[idx].track.id
            if seen.insert(tid).inserted {
                uniqueIndices.append(idx)
            }
        }

        var steps: [SonicJourneyStep] = []
        for (pos, nodeIdx) in uniqueIndices.enumerated() {
            let track = nodes[nodeIdx].track
            if pos == 0 {
                steps.append(SonicJourneyStep(track: track, stepIndex: 0, smoothnessFromPrevious: 1.0, bridgeReason: String(localized: "Journey Start")))
            } else {
                let prevNode = nodes[uniqueIndices[pos - 1]].track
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

    /// A trip through all the years in the library, in order. When there are more songs than `limit`, every period
    /// gets its share instead of the oldest (or newest) years filling the mix.
    public static func buildTimeTravelMix(
        in library: [Track],
        ascending: Bool = true,
        startYear: Int? = nil,
        endYear: Int? = nil,
        maxPerArtist: Int = 2,
        limit: Int = 40
    ) -> [Track] {
        guard limit > 0 else { return [] }
        let dated = library.filter { t in
            guard !t.isSkippedInAutomation, let y = t.year, y >= 1900, y <= 2100 else { return false }
            if let s = startYear, y < s { return false }
            if let e = endYear, y > e { return false }
            return true
        }
        func isBetter(_ a: Track, _ b: Track) -> Bool {
            if a.rating != b.rating { return a.rating > b.rating }
            if a.isLoved != b.isLoved { return a.isLoved }
            if a.playCount != b.playCount { return a.playCount > b.playCount }
            return (a.title, a.id.uuidString) < (b.title, b.id.uuidString)
        }

        // The best songs of each artist, by year.
        var artistCounts: [String: Int] = [:]
        var byYear: [Int: [Track]] = [:]
        for track in dated.sorted(by: isBetter) {
            let key = track.primaryArtist.lowercased()
            let count = artistCounts[key, default: 0]
            if count >= max(1, maxPerArtist) { continue }
            artistCounts[key] = count + 1
            byYear[track.year ?? 0, default: []].append(track)
        }

        let years = byYear.keys.sorted()
        var chosen: [Track] = []
        if years.count > limit {
            for i in 0..<limit {
                let year = years[limit == 1 ? 0 : i * (years.count - 1) / (limit - 1)]
                if let best = byYear[year]?.first { chosen.append(best) }
            }
        } else {
            var round = 0
            while chosen.count < limit {
                let next = years.compactMap { year in byYear[year].flatMap { $0.count > round ? $0[round] : nil } }
                if next.isEmpty { break }
                let room = limit - chosen.count
                if next.count <= room {
                    chosen += next
                } else {
                    chosen += (0..<room).map { next[$0 * next.count / room] }
                }
                round += 1
            }
        }
        return chosen.sorted { a, b in
            let ya = a.year ?? 0
            let yb = b.year ?? 0
            if ya != yb { return ascending ? ya < yb : ya > yb }
            return isBetter(a, b)
        }
    }

    // MARK: - 3. Deterministic Album-of-the-Day Spotlight

    /// Picks one album for the day. It stays the same from midnight to midnight where the person is, also while they
    /// play it and when albums are added.
    public static func albumOfTheDay(in library: [Track], date: Date = Date(), timeZone: TimeZone = .current) -> AlbumOfTheDaySpotlight? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let dateKey = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        let midnight = calendar.startOfDay(for: date)

        var grouped: [String: [Track]] = [:]
        for track in library where !track.isSkippedInAutomation {
            guard !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            grouped[AlbumGrouper.canonicalAlbumKey(for: track), default: []].append(track)
        }

        // Prefer complete albums (>= 4 tracks), falling back to any album if library is tiny
        let complete = grouped.filter { $0.value.count >= 4 }
        let pool = complete.isEmpty ? grouped : complete
        guard !pool.isEmpty else { return nil }

        // What was played today doesn't count, or the album would change as soon as it is played.
        func isUnheard(_ tracks: [Track]) -> Bool {
            tracks.allSatisfy { $0.playCount == 0 || ($0.playCount <= 3 && ($0.lastPlayed ?? .distantPast) >= midnight) }
        }

        // Every album draws a number for the day. Adding albums only changes the pick when a new one draws the highest.
        let drawn = pool
            .map { (key: $0.key, tracks: $0.value, number: fnv1a64("\(dateKey)|\($0.key)")) }
            .sorted { ($0.number, $0.key) > ($1.number, $1.key) }
            .prefix(8)
        let pick = drawn.first { isUnheard($0.tracks) } ?? drawn[0]
        let chosenTracks = pick.tracks.sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 0, $1.title)
        }
        let rep = chosenTracks[0]

        let reason: String
        if complete.isEmpty {
            reason = String(localized: "Daily listening pick from your collection")
        } else if isUnheard(chosenTracks) {
            reason = String(localized: "Unheard complete album (\(countText(chosenTracks.count, "track"))) waiting in your archive")
        } else if rep.isLossless {
            reason = String(localized: "Rediscover this lossless record (\(countText(chosenTracks.count, "track")) · \(rep.format.displayName))")
        } else {
            reason = String(localized: "Daily listening pick from your collection (\(countText(chosenTracks.count, "track")))")
        }

        return AlbumOfTheDaySpotlight(
            dateKey: dateKey,
            albumTitle: rep.album,
            albumArtist: AlbumGrouper.resolvedAlbumArtist(for: rep),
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
            albumTracks[AlbumGrouper.canonicalAlbumKey(for: t), default: []].append(t)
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
                return (a.0.title, a.0.id.uuidString) < (b.0.title, b.0.id.uuidString)
            }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: - 5. 2D Mood / Energy × Warmth Pad

    /// Maps a track onto normalized 2D coordinates:
    /// - `energy` (`0.0` Calm/Ambient -> `1.0` Energetic/Intense)
    /// - `warmth` (`0.0` Acoustic/Warm/Organic -> `1.0` Bright/Electronic/Crisp)
    public static func moodCoordinates(for track: Track) -> (energy: Double, warmth: Double) {
        var words = MoodWords()
        return words.coordinates(for: track)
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
        var words = MoodWords()
        // Distances in steps of 1/10,000: songs less than that apart are equally close, and most of a genre is.
        var songs: [(index: Int, steps: Int)] = []
        songs.reserveCapacity(library.count)
        for index in library.indices where !library[index].isSkippedInAutomation {
            let c = words.coordinates(for: library[index])
            let de = c.energy - te
            let dw = c.warmth - tw
            songs.append((index, Int((sqrt(de * de + dw * dw) * 10_000).rounded())))
        }
        songs.sort { $0.steps < $1.steps }
        guard limit > 0, let farthest = songs.prefix(limit).last?.steps else { return [] }
        return songs
            .prefix { $0.steps <= farthest }
            .map { (track: library[$0.index], steps: $0.steps) }
            .sorted { a, b in
                if a.steps != b.steps { return a.steps < b.steps }
                if a.track.rating != b.track.rating { return a.track.rating > b.track.rating }
                return a.track.id.uuidString < b.track.id.uuidString
            }
            .prefix(limit)
            .map(\.track)
    }

    /// A mix for a mood that is another one every time: drawn from the closest songs, at most a few per artist.
    public static func moodMix(
        in library: [Track],
        targetEnergy: Double,
        targetWarmth: Double,
        limit: Int = 35
    ) -> [Track] {
        // A quarter of a small library at most, or the mood wouldn't matter any more.
        let reach = max(limit, min(limit * 4, library.count / 4))
        let closest = moodQuadrantTracks(in: library, targetEnergy: targetEnergy, targetWarmth: targetWarmth, limit: reach)
        var perArtist: [String: Int] = [:]
        var mix: [Track] = []
        var rest: [Track] = []
        for track in closest.shuffled() {
            let artist = track.primaryArtist.lowercased()
            if perArtist[artist, default: 0] < 4 {
                perArtist[artist, default: 0] += 1
                mix.append(track)
            } else {
                rest.append(track)
            }
        }
        return Array((mix + rest).prefix(limit))
    }

    // MARK: - Distance between two tracks

    public static func pairwiseDistance(
        _ a: Track,
        _ b: Track,
        vectors: [UUID: [Float]] = [:]
    ) -> Double {
        var builder = ProfileBuilder(vectors: vectors)
        let first = builder.profile(for: a)
        return first.distance(to: builder.profile(for: b))
    }

    /// Finds the mood of genre, mood and style words. A library has thousands of songs but few different words,
    /// so each word is only looked at once.
    private struct MoodWords {
        private static let highEnergy = ["metal", "punk", "rock", "drum and bass", "techno", "house", "edm", "energetic", "upbeat", "intense", "fast", "dance", "hip-hop", "hard"]
        private static let lowEnergy = ["ambient", "classical", "chill", "acoustic", "calm", "sleep", "ballad", "slow", "lullaby", "meditative", "downtempo", "solo piano", "lofi"]
        private static let organic = ["jazz", "acoustic", "folk", "classical", "blues", "soul", "bossa", "warm", "strings", "orchestral", "singer-songwriter", "country"]
        private static let electronic = ["electronic", "synth", "techno", "edm", "cyber", "industrial", "trance", "house", "idm", "electro", "hyperpop", "bright"]

        private var known: [String: (energy: Double, warmth: Double)] = [:]

        private mutating func pull(of word: String) -> (energy: Double, warmth: Double) {
            if let found = known[word] { return found }
            let token = word.lowercased()
            var energy = 0.0
            var warmth = 0.0
            if Self.highEnergy.contains(where: token.contains) { energy += 0.22 }
            if Self.lowEnergy.contains(where: token.contains) { energy -= 0.24 }
            if Self.organic.contains(where: token.contains) { warmth -= 0.24 }
            if Self.electronic.contains(where: token.contains) { warmth += 0.24 }
            known[word] = (energy, warmth)
            return (energy, warmth)
        }

        mutating func coordinates(for track: Track) -> (energy: Double, warmth: Double) {
            var energy = 0.5
            var warmth = 0.5
            if let bpm = track.bpm, bpm > 40, bpm < 220 {
                energy = max(0.05, min(0.98, (Double(bpm) - 60.0) / 110.0))
            }
            var seen: [String] = []
            for word in track.genres + track.moods + track.styles where !seen.contains(word) {
                seen.append(word)
                let pull = pull(of: word)
                energy += pull.energy
                warmth += pull.warmth
            }
            return (max(0.05, min(0.98, energy)), max(0.05, min(0.98, warmth)))
        }
    }

    /// What two tracks are compared by, worked out once per track.
    private struct Profile {
        let artist: Int
        let genres: [Int]
        let energy: Double
        let warmth: Double
        let year: Int?
        let bpm: Int?
        let vector: [Float]
        let vectorLength: Double

        func distance(to other: Profile) -> Double {
            let tags = tagDistance(to: other)
            guard !vector.isEmpty, vector.count == other.vector.count else { return tags }
            let lengths = vectorLength * other.vectorLength
            var sound = 0.5
            if lengths > 1e-9 {
                var dot = 0.0
                for i in vector.indices { dot += Double(vector[i]) * Double(other.vector[i]) }
                sound = max(0.0, min(1.0, (1.0 - dot / lengths) * 0.5))
            }
            return 0.65 * sound + 0.35 * tags
        }

        private func tagDistance(to other: Profile) -> Double {
            // Mood is always known (weight 0.30).
            var total = min(1.0, hypot(energy - other.energy, warmth - other.warmth) / 1.4142) * 0.30
            var weight = 0.30
            if !genres.isEmpty || !other.genres.isEmpty {
                let shared = genres.filter(other.genres.contains).count
                let all = genres.count + other.genres.count - shared
                total += (1.0 - Double(shared) / Double(max(1, all))) * 0.35
                weight += 0.35
            }
            if let year, let otherYear = other.year {
                total += min(1.0, Double(abs(year - otherYear)) / 40.0) * 0.20
                weight += 0.20
            }
            if let bpm, let otherBPM = other.bpm {
                total += min(1.0, Double(abs(bpm - otherBPM)) / 80.0) * 0.15
                weight += 0.15
            }
            return total / weight
        }
    }

    private struct ProfileBuilder {
        let vectors: [UUID: [Float]]
        private var words = MoodWords()
        private var numbers: [String: Int] = [:]

        init(vectors: [UUID: [Float]]) {
            self.vectors = vectors
        }

        private mutating func number(for text: String) -> Int {
            if let known = numbers[text] { return known }
            let lower = text.lowercased()
            let number = numbers[lower] ?? numbers.count
            numbers[lower] = number
            numbers[text] = number
            return number
        }

        mutating func profile(for track: Track) -> Profile {
            let mood = words.coordinates(for: track)
            var genres: [Int] = []
            for genre in track.genres where !genre.isEmpty {
                let number = number(for: genre)
                if !genres.contains(number) { genres.append(number) }
            }
            let vector = vectors[track.id] ?? []
            return Profile(
                artist: number(for: track.primaryArtist),
                genres: genres,
                energy: mood.energy,
                warmth: mood.warmth,
                year: track.year.flatMap { $0 > 1900 ? $0 : nil },
                bpm: track.bpm.flatMap { $0 > 30 ? $0 : nil },
                vector: vector,
                vectorLength: sqrt(vector.reduce(0.0) { $0 + Double($1) * Double($1) })
            )
        }
    }

    private static func describeBridge(from a: Track, to b: Track) -> String {
        var notes: [String] = []
        let earlier = Set(a.genres.map { $0.lowercased() })
        if let shared = b.genres.first(where: { !$0.isEmpty && earlier.contains($0.lowercased()) }) {
            notes.append(shared)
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
        // The last characters of similar texts only reach the low bits. Mix them through before comparing.
        hash ^= hash >> 33
        hash = hash &* 0xFF51_AFD7_ED55_8CCD
        hash ^= hash >> 33
        return hash
    }
}
