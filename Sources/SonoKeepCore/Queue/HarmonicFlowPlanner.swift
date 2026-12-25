import Foundation

// MARK: - Wave L2 Harmonic Flow Planner ("Crate & Flow")

/// Energy contour the planner aims for across the ordered set.
public enum HarmonicFlowShape: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    /// Hold the opening track's energy.
    case steady
    /// Climb from the lowest to the highest energy.
    case rise
    /// Climb to a peak in the middle, then come back down.
    case arc

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .steady: return String(localized: "Steady")
        case .rise: return String(localized: "Rise")
        case .arc: return String(localized: "Arc")
        }
    }

    /// Target energy at `position` of `count`, mapped into `[lowest, highest]`.
    public func targetEnergy(position: Int, count: Int, opening: Double, lowest: Double, highest: Double) -> Double {
        guard count > 1 else { return opening }
        let t = Double(max(0, min(count - 1, position))) / Double(count - 1)
        let span = highest - lowest
        switch self {
        case .steady:
            return opening
        case .rise:
            return lowest + span * t
        case .arc:
            return lowest + span * (1.0 - abs(2.0 * t - 1.0))
        }
    }
}

/// Per-track inputs for the planner (from `track_harmonic_analysis`, tags, and `sonic_features.energy`).
public struct HarmonicTrackProfile: Codable, Sendable, Hashable, Identifiable {
    public var trackID: UUID
    public var key: HarmonicKey?
    public var keyConfidence: Double
    public var tuningCents: Double
    public var bpm: Double?
    public var bpmConfidence: Double
    /// Normalized energy `0...1`.
    public var energy: Double

    public var id: UUID { trackID }

    public init(
        trackID: UUID,
        key: HarmonicKey?,
        keyConfidence: Double = 1.0,
        tuningCents: Double = 0,
        bpm: Double? = nil,
        bpmConfidence: Double = 1.0,
        energy: Double = 0.5
    ) {
        self.trackID = trackID
        self.key = key
        self.keyConfidence = keyConfidence.isFinite ? min(1, max(0, keyConfidence)) : 0
        self.tuningCents = tuningCents.isFinite ? tuningCents : 0
        self.bpm = bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.bpmConfidence = bpmConfidence.isFinite ? min(1, max(0, bpmConfidence)) : 0
        self.energy = energy.isFinite ? min(1, max(0, energy)) : 0.5
    }

    /// Builds a profile from library tags (key and BPM tags) when no analysis exists yet.
    public init(track: Track, energy: Double = 0.5) {
        self.init(
            trackID: track.id,
            key: track.musicalKey.flatMap(HarmonicKey.parse),
            keyConfidence: 1.0,
            bpm: track.bpm.map(Double.init),
            bpmConfidence: 1.0,
            energy: energy
        )
    }

    /// Builds a profile from a stored on-device analysis.
    public init(analysis: TrackHarmonicAnalysis, energy: Double = 0.5) {
        self.init(
            trackID: analysis.trackID,
            key: analysis.key,
            keyConfidence: analysis.confidence,
            tuningCents: analysis.tuningCents,
            bpm: analysis.bpm,
            bpmConfidence: analysis.bpmConfidence,
            energy: energy
        )
    }
}

/// Printed transition mark on the flow strip.
public enum HarmonicTransitionGrade: String, Codable, Sendable, Hashable, CaseIterable {
    case smooth
    case workable
    case clash

    /// Printed glyph: `✓`, `~`, or `✕`.
    public var glyph: String {
        switch self {
        case .smooth: return "✓"
        case .workable: return "~"
        case .clash: return "✕"
        }
    }

    public var displayName: String {
        switch self {
        case .smooth: return String(localized: "Smooth")
        case .workable: return String(localized: "Workable")
        case .clash: return String(localized: "Clash")
        }
    }
}

/// Tempo relationship between two tracks (direct, half-time, or double-time).
public enum HarmonicTempoRelation: String, Codable, Sendable, Hashable {
    case direct
    case halfTime
    case doubleTime
}

/// One graded transition between neighbouring tracks.
public struct HarmonicTransition: Codable, Sendable, Hashable {
    public let fromTrackID: UUID
    public let toTrackID: UUID
    public let grade: HarmonicTransitionGrade
    public let keyCompatibility: HarmonicCompatibility?
    public let tempoRelation: HarmonicTempoRelation?
    /// Relative tempo deviation after half/double-time folding (`0.02` = 2%).
    public let tempoDeviation: Double?
    /// Harmonic + tempo score in `0...1` (energy contour excluded).
    public let score: Double
    /// Human-readable reason, for example `"8A → 9A (+1 fifth), 122 → 124 BPM"`.
    public let reason: String

    public init(
        fromTrackID: UUID,
        toTrackID: UUID,
        grade: HarmonicTransitionGrade,
        keyCompatibility: HarmonicCompatibility?,
        tempoRelation: HarmonicTempoRelation?,
        tempoDeviation: Double?,
        score: Double,
        reason: String
    ) {
        self.fromTrackID = fromTrackID
        self.toTrackID = toTrackID
        self.grade = grade
        self.keyCompatibility = keyCompatibility
        self.tempoRelation = tempoRelation
        self.tempoDeviation = tempoDeviation
        self.score = score
        self.reason = reason
    }
}

/// Result of `HarmonicFlowPlanner.plan(profiles:startingWith:shape:seed:)`.
public struct HarmonicFlowPlan: Codable, Sendable, Hashable {
    public let orderedTrackIDs: [UUID]
    /// Permutation of input profile indices (`0..<profiles.count`) in planned order.
    public let orderedIndices: [Int]
    public let transitions: [HarmonicTransition]
    public let shape: HarmonicFlowShape
    public let seed: UInt64
    /// Sum of transition and energy-contour scores the planner maximized.
    public let objectiveScore: Double

    public init(
        orderedTrackIDs: [UUID],
        orderedIndices: [Int]? = nil,
        transitions: [HarmonicTransition],
        shape: HarmonicFlowShape,
        seed: UInt64,
        objectiveScore: Double
    ) {
        self.orderedTrackIDs = orderedTrackIDs
        if let orderedIndices, orderedIndices.count == orderedTrackIDs.count {
            self.orderedIndices = orderedIndices
        } else {
            self.orderedIndices = Array(0..<orderedTrackIDs.count)
        }
        self.transitions = transitions
        self.shape = shape
        self.seed = seed
        self.objectiveScore = objectiveScore
    }

    private enum CodingKeys: String, CodingKey {
        case orderedTrackIDs
        case orderedIndices
        case transitions
        case shape
        case seed
        case objectiveScore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let orderedTrackIDs = try container.decode([UUID].self, forKey: .orderedTrackIDs)
        let decodedIndices = try container.decodeIfPresent([Int].self, forKey: .orderedIndices)
        let transitions = try container.decode([HarmonicTransition].self, forKey: .transitions)
        let shape = try container.decode(HarmonicFlowShape.self, forKey: .shape)
        let seed = try container.decode(UInt64.self, forKey: .seed)
        let objectiveScore = try container.decode(Double.self, forKey: .objectiveScore)
        self.init(
            orderedTrackIDs: orderedTrackIDs,
            orderedIndices: decodedIndices,
            transitions: transitions,
            shape: shape,
            seed: seed,
            objectiveScore: objectiveScore
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(orderedTrackIDs, forKey: .orderedTrackIDs)
        try container.encode(orderedIndices, forKey: .orderedIndices)
        try container.encode(transitions, forKey: .transitions)
        try container.encode(shape, forKey: .shape)
        try container.encode(seed, forKey: .seed)
        try container.encode(objectiveScore, forKey: .objectiveScore)
    }

    public var smoothCount: Int { transitions.filter { $0.grade == .smooth }.count }
    public var workableCount: Int { transitions.filter { $0.grade == .workable }.count }
    public var clashCount: Int { transitions.filter { $0.grade == .clash }.count }
}

/// Deterministic harmonic sequencer: greedy construction followed by seeded 2-opt refinement.
/// Equal inputs and seed always give an identical plan. No system randomness is used.
public enum HarmonicFlowPlanner {
    /// Tempo deviation still treated as a smooth blend (±6%).
    public static let smoothTempoTolerance: Double = 0.06
    /// Tempo deviation still workable with pitch/tempo riding (±12%).
    public static let workableTempoTolerance: Double = 0.12

    public static let keyWeight: Double = 0.5
    public static let tempoWeight: Double = 0.3
    public static let energyWeight: Double = 0.2

    /// Default seed so unseeded calls are still reproducible.
    public static let defaultSeed: UInt64 = 0x5EED_F10E

    // MARK: Transition scoring

    /// Tempo relation and folded deviation between `from` and `to` BPM (`nil` when either is unknown).
    public static func tempoRelation(fromBPM: Double?, toBPM: Double?) -> (relation: HarmonicTempoRelation, deviation: Double)? {
        guard let a = fromBPM, let b = toBPM, a > 0, b > 0 else { return nil }
        let candidates: [(HarmonicTempoRelation, Double)] = [
            (.direct, abs(b / a - 1.0)),
            (.halfTime, abs((b * 2.0) / a - 1.0)),
            (.doubleTime, abs((b / 2.0) / a - 1.0))
        ]
        var best = candidates[0]
        for candidate in candidates.dropFirst() where candidate.1 < best.1 - 1e-12 {
            best = candidate
        }
        return (best.0, best.1)
    }

    /// Grades and explains the transition `from → to`.
    public static func transition(from: HarmonicTrackProfile, to: HarmonicTrackProfile) -> HarmonicTransition {
        let compat: HarmonicCompatibility? = {
            guard let a = from.key, let b = to.key else { return nil }
            return a.compatibility(with: b)
        }()
        let tempo = tempoRelation(fromBPM: from.bpm, toBPM: to.bpm)

        let keyScore = compat?.score ?? 0.5
        let tempoScore: Double = {
            guard let tempo else { return 0.5 }
            if tempo.deviation <= smoothTempoTolerance {
                return 1.0 - 0.5 * (tempo.deviation / smoothTempoTolerance)
            }
            if tempo.deviation <= workableTempoTolerance {
                return 0.25
            }
            return 0.0
        }()
        let score = (keyWeight * keyScore + tempoWeight * tempoScore) / (keyWeight + tempoWeight)

        let grade: HarmonicTransitionGrade
        let keyClash = compat == .clash
        let tempoClash = (tempo?.deviation ?? 0) > workableTempoTolerance
        if keyClash || tempoClash {
            grade = .clash
        } else if let compat, compat.isHarmonicMatch, tempo.map({ $0.deviation <= smoothTempoTolerance }) ?? true {
            grade = .smooth
        } else {
            grade = .workable
        }

        return HarmonicTransition(
            fromTrackID: from.trackID,
            toTrackID: to.trackID,
            grade: grade,
            keyCompatibility: compat,
            tempoRelation: tempo?.relation,
            tempoDeviation: tempo?.deviation,
            score: score,
            reason: reason(from: from, to: to, compatibility: compat, tempo: tempo)
        )
    }

    /// Reason string, for example `"8A → 9A (+1 fifth), 122 → 124 BPM"`.
    public static func reason(
        from: HarmonicTrackProfile,
        to: HarmonicTrackProfile,
        compatibility: HarmonicCompatibility?,
        tempo: (relation: HarmonicTempoRelation, deviation: Double)?
    ) -> String {
        var parts: [String] = []
        if let a = from.key, let b = to.key, let compatibility {
            let qualifier: String
            switch compatibility {
            case .exact:
                qualifier = String(localized: "same key")
            case .relative:
                qualifier = String(localized: "relative")
            case .adjacentFifth:
                qualifier = (a.signedWheelSteps(to: b) ?? 1) > 0 ? String(localized: "+1 fifth") : String(localized: "−1 fifth")
            case .energyLift:
                qualifier = String(localized: "+2 energy lift")
            case .clash:
                qualifier = String(localized: "clash")
            }
            parts.append("\(a.camelotCode) → \(b.camelotCode) (\(qualifier))")
        } else {
            parts.append(String(localized: "key unknown"))
        }
        if let fromBPM = from.bpm, let toBPM = to.bpm {
            var text = String(localized: "\(Int(fromBPM.rounded())) → \(Int(toBPM.rounded())) BPM")
            switch tempo?.relation {
            case .halfTime: text += String(localized: " (half-time)")
            case .doubleTime: text += String(localized: " (double-time)")
            case .direct, .none: break
            }
            parts.append(text)
        } else {
            parts.append(String(localized: "BPM unknown"))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Planning

    private static let exactThreshold: Int = 256
    private static let largeGreedyCandidateBudget: Int = 64
    private static let largeTwoOptWindow: Int = 32
    private static let unknownKeyBucket: Int = 24
    private static let totalKeyBuckets: Int = 25

    /// Numeric harmonic + tempo transition score in `0...1` computed on-the-fly with zero allocations.
    /// Matches `transition(from:to:).score` identically.
    private static func transitionScore(from: HarmonicTrackProfile, to: HarmonicTrackProfile) -> Double {
        let keyScore: Double
        if let a = from.key, let b = to.key {
            keyScore = a.compatibility(with: b).score
        } else {
            keyScore = 0.5
        }
        let tempoScore: Double
        if let a = from.bpm, let b = to.bpm, a > 0, b > 0 {
            var deviation = abs(b / a - 1.0)
            let dHalf = abs((b * 2.0) / a - 1.0)
            if dHalf < deviation - 1e-12 { deviation = dHalf }
            let dDouble = abs((b / 2.0) / a - 1.0)
            if dDouble < deviation - 1e-12 { deviation = dDouble }

            if deviation <= smoothTempoTolerance {
                tempoScore = 1.0 - 0.5 * (deviation / smoothTempoTolerance)
            } else if deviation <= workableTempoTolerance {
                tempoScore = 0.25
            } else {
                tempoScore = 0.0
            }
        } else {
            tempoScore = 0.5
        }
        return (keyWeight * keyScore + tempoWeight * tempoScore) / (keyWeight + tempoWeight)
    }

    /// Orders `profiles` for harmonic flow while preserving every input occurrence (including duplicates)
    /// in O(N) memory.
    /// - Parameters:
    ///   - startingWith: optional fixed opening track (first matching occurrence stays first after refinement).
    ///   - shape: energy contour target.
    ///   - seed: 2-opt seed. The same inputs and seed always give the same plan.
    public static func plan(
        profiles: [HarmonicTrackProfile],
        startingWith startTrackID: UUID? = nil,
        shape: HarmonicFlowShape = .steady,
        seed: UInt64 = HarmonicFlowPlanner.defaultSeed
    ) -> HarmonicFlowPlan {
        let n = profiles.count
        guard n > 0 else {
            return HarmonicFlowPlan(
                orderedTrackIDs: [],
                orderedIndices: [],
                transitions: [],
                shape: shape,
                seed: seed,
                objectiveScore: 0
            )
        }

        var lowest = profiles[0].energy
        var highest = profiles[0].energy
        for i in 1..<n {
            let e = profiles[i].energy
            if e < lowest { lowest = e }
            if e > highest { highest = e }
        }

        // Opening track: explicit start (first occurrence), else lowest-energy track for rise/arc, else index 0.
        let fixedStart: Int? = startTrackID.flatMap { id in profiles.firstIndex { $0.trackID == id } }
        let openingIndex: Int = {
            if let fixedStart { return fixedStart }
            switch shape {
            case .steady:
                return 0
            case .rise, .arc:
                var best = 0
                for i in 1..<n where profiles[i].energy < profiles[best].energy - 1e-12 {
                    best = i
                }
                return best
            }
        }()
        let openingEnergy = profiles[openingIndex].energy
        let pairWeight = keyWeight + tempoWeight

        func energyScore(index: Int, position: Int) -> Double {
            let target = shape.targetEnergy(position: position, count: n, opening: openingEnergy, lowest: lowest, highest: highest)
            return 1.0 - min(1.0, abs(profiles[index].energy - target))
        }

        func stepScore(from i: Int, to j: Int, position: Int) -> Double {
            pairWeight * transitionScore(from: profiles[i], to: profiles[j]) + energyWeight * energyScore(index: j, position: position)
        }

        func objective(_ order: [Int]) -> Double {
            guard !order.isEmpty else { return 0 }
            var total = energyWeight * energyScore(index: order[0], position: 0)
            if order.count > 1 {
                for p in 1..<order.count {
                    total += stepScore(from: order[p - 1], to: order[p], position: p)
                }
            }
            return total
        }

        // Exact objective delta for reversing order[i...j] (1 <= i < j < n) in O(j - i) with zero allocations.
        func reversalDelta(_ order: [Int], i: Int, j: Int) -> Double {
            var oldVal = pairWeight * transitionScore(from: profiles[order[i - 1]], to: profiles[order[i]])
            var newVal = pairWeight * transitionScore(from: profiles[order[i - 1]], to: profiles[order[j]])
            if j + 1 < n {
                oldVal += pairWeight * transitionScore(from: profiles[order[j]], to: profiles[order[j + 1]])
                newVal += pairWeight * transitionScore(from: profiles[order[i]], to: profiles[order[j + 1]])
            }
            for k in i..<j {
                oldVal += pairWeight * transitionScore(from: profiles[order[k]], to: profiles[order[k + 1]])
                newVal += pairWeight * transitionScore(from: profiles[order[k + 1]], to: profiles[order[k]])
            }
            for p in i...j {
                oldVal += energyWeight * energyScore(index: order[p], position: p)
                newVal += energyWeight * energyScore(index: order[i + j - p], position: p)
            }
            return newVal - oldVal
        }

        // 1. Greedy construction by occurrence index (strictly O(N) memory, no dense transition matrix).
        var order: [Int] = []
        order.reserveCapacity(n)
        order.append(openingIndex)

        if n <= exactThreshold {
            // Exact on-the-fly greedy (ties break on input occurrence order).
            var remaining: [Int] = []
            remaining.reserveCapacity(max(0, n - 1))
            for idx in 0..<n where idx != openingIndex {
                remaining.append(idx)
            }
            while !remaining.isEmpty {
                let last = order[order.count - 1]
                let position = order.count
                var bestSlot = 0
                var bestScore = -Double.infinity
                for (slot, candidate) in remaining.enumerated() {
                    let s = stepScore(from: last, to: candidate, position: position)
                    if s > bestScore + 1e-12 {
                        bestScore = s
                        bestSlot = slot
                    }
                }
                order.append(remaining.remove(at: bestSlot))
            }
        } else {
            // Deterministic bounded-candidate key-bucketed greedy for large queues (O(N) memory and time).
            var buckets = [[Int]](repeating: [], count: totalKeyBuckets)
            for idx in 0..<n where idx != openingIndex {
                let bucketIndex = profiles[idx].key?.keyIndex ?? unknownKeyBucket
                buckets[bucketIndex].append(idx)
            }

            var visitedBucket = [Bool](repeating: false, count: totalKeyBuckets)
            var preferredBuckets: [Int] = []
            preferredBuckets.reserveCapacity(6)

            for position in 1..<n {
                let last = order[position - 1]
                let lastKey = profiles[last].key

                for b in 0..<totalKeyBuckets { visitedBucket[b] = false }
                preferredBuckets.removeAll(keepingCapacity: true)

                func addPreferred(_ b: Int) {
                    if !visitedBucket[b] && !buckets[b].isEmpty {
                        visitedBucket[b] = true
                        preferredBuckets.append(b)
                    }
                }

                if let k = lastKey {
                    addPreferred(k.keyIndex)
                    addPreferred(k.relative.keyIndex)
                    addPreferred(k.movedAroundWheel(by: 1).keyIndex)
                    addPreferred(k.movedAroundWheel(by: -1).keyIndex)
                    addPreferred(unknownKeyBucket)
                    addPreferred(k.movedAroundWheel(by: 2).keyIndex)
                }

                var bestBucket = -1
                var bestSlot = -1
                var bestCandidate = Int.max
                var bestScore = -Double.infinity
                var evaluated = 0

                func inspectBucket(_ b: Int, quota: Int) {
                    let count = buckets[b].count
                    guard count > 0, quota > 0 else { return }
                    if count <= quota {
                        for slot in 0..<count {
                            let candidate = buckets[b][slot]
                            let s = stepScore(from: last, to: candidate, position: position)
                            evaluated += 1
                            if s > bestScore + 1e-12 || (abs(s - bestScore) <= 1e-12 && candidate < bestCandidate) {
                                bestScore = s
                                bestCandidate = candidate
                                bestBucket = b
                                bestSlot = slot
                            }
                        }
                    } else {
                        for k in 0..<quota {
                            let slot = (k * count) / quota
                            let candidate = buckets[b][slot]
                            let s = stepScore(from: last, to: candidate, position: position)
                            evaluated += 1
                            if s > bestScore + 1e-12 || (abs(s - bestScore) <= 1e-12 && candidate < bestCandidate) {
                                bestScore = s
                                bestCandidate = candidate
                                bestBucket = b
                                bestSlot = slot
                            }
                        }
                    }
                }

                let prefCount = preferredBuckets.count
                if prefCount > 0 {
                    let perPrefQuota = max(8, largeGreedyCandidateBudget / prefCount)
                    for b in preferredBuckets {
                        let remainingBudget = largeGreedyCandidateBudget - evaluated
                        guard remainingBudget > 0 else { break }
                        inspectBucket(b, quota: min(perPrefQuota, remainingBudget))
                    }
                }

                if evaluated < largeGreedyCandidateBudget {
                    var otherNonEmpty = 0
                    for b in 0..<totalKeyBuckets where !visitedBucket[b] && !buckets[b].isEmpty {
                        otherNonEmpty += 1
                    }
                    if otherNonEmpty > 0 {
                        let remainingBudget = largeGreedyCandidateBudget - evaluated
                        let perOtherQuota = max(1, remainingBudget / otherNonEmpty)
                        for b in 0..<totalKeyBuckets where !visitedBucket[b] && !buckets[b].isEmpty {
                            let budgetLeft = largeGreedyCandidateBudget - evaluated
                            if budgetLeft <= 0 && bestBucket >= 0 { break }
                            inspectBucket(b, quota: max(1, min(perOtherQuota, max(1, budgetLeft))))
                        }
                    }
                }

                if bestBucket < 0 {
                    for b in 0..<totalKeyBuckets where !buckets[b].isEmpty {
                        bestBucket = b
                        bestSlot = 0
                        break
                    }
                }

                let chosen = buckets[bestBucket][bestSlot]
                let lastSlot = buckets[bestBucket].count - 1
                if bestSlot != lastSlot {
                    buckets[bestBucket][bestSlot] = buckets[bestBucket][lastSlot]
                }
                buckets[bestBucket].removeLast()
                order.append(chosen)
            }
        }

        // 2. Seeded 2-opt refinement (in-place segment reversal, opening track pinned).
        if n >= 4 {
            var rng = SeededRandomGenerator(seed: seed)
            let firstMovable = 1
            if n <= exactThreshold {
                let randomAttempts = min(4_000, n * n * 4)
                for _ in 0..<randomAttempts {
                    let a = firstMovable + Int(rng.next() % UInt64(n - firstMovable))
                    let b = firstMovable + Int(rng.next() % UInt64(n - firstMovable))
                    let i = min(a, b), j = max(a, b)
                    guard j > i else { continue }
                    if reversalDelta(order, i: i, j: j) > 1e-9 {
                        order[i...j].reverse()
                    }
                }
                // Deterministic first-improvement sweeps until a local optimum (bounded for small/medium sets).
                if n <= 120 {
                    var improved = true
                    var passes = 0
                    while improved && passes < 8 {
                        improved = false
                        passes += 1
                        for i in firstMovable..<(n - 1) {
                            for j in (i + 1)..<n {
                                if reversalDelta(order, i: i, j: j) > 1e-9 {
                                    order[i...j].reverse()
                                    improved = true
                                }
                            }
                        }
                    }
                }
            } else {
                // Window-bounded seeded 2-opt for large queues.
                let randomAttempts = min(2_000, n * 2)
                let movableSpan = UInt64(n - firstMovable - 1)
                for _ in 0..<randomAttempts {
                    let i = firstMovable + Int(rng.next() % movableSpan)
                    let maxSpan = min(largeTwoOptWindow, n - 1 - i)
                    let span = 1 + Int(rng.next() % UInt64(maxSpan))
                    let j = i + span
                    if reversalDelta(order, i: i, j: j) > 1e-9 {
                        order[i...j].reverse()
                    }
                }
                // Single bounded local sliding-window pass.
                for i in firstMovable..<(n - 1) {
                    let upper = min(n - 1, i + 4)
                    for j in (i + 1)...upper {
                        if reversalDelta(order, i: i, j: j) > 1e-9 {
                            order[i...j].reverse()
                        }
                    }
                }
            }
        }

        let bestObjective = objective(order)

        var transitions: [HarmonicTransition] = []
        transitions.reserveCapacity(max(0, n - 1))
        if n > 1 {
            for p in 1..<n {
                transitions.append(transition(from: profiles[order[p - 1]], to: profiles[order[p]]))
            }
        }

        return HarmonicFlowPlan(
            orderedTrackIDs: order.map { profiles[$0].trackID },
            orderedIndices: order,
            transitions: transitions,
            shape: shape,
            seed: seed,
            objectiveScore: bestObjective
        )
    }
}
