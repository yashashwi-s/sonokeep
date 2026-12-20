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
        case .steady: return "Steady"
        case .rise: return "Rise"
        case .arc: return "Arc"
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
        case .smooth: return "Smooth"
        case .workable: return "Workable"
        case .clash: return "Clash"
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
    public let transitions: [HarmonicTransition]
    public let shape: HarmonicFlowShape
    public let seed: UInt64
    /// Sum of transition and energy-contour scores the planner maximized.
    public let objectiveScore: Double

    public init(orderedTrackIDs: [UUID], transitions: [HarmonicTransition], shape: HarmonicFlowShape, seed: UInt64, objectiveScore: Double) {
        self.orderedTrackIDs = orderedTrackIDs
        self.transitions = transitions
        self.shape = shape
        self.seed = seed
        self.objectiveScore = objectiveScore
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
                qualifier = "same key"
            case .relative:
                qualifier = "relative"
            case .adjacentFifth:
                qualifier = (a.signedWheelSteps(to: b) ?? 1) > 0 ? "+1 fifth" : "−1 fifth"
            case .energyLift:
                qualifier = "+2 energy lift"
            case .clash:
                qualifier = "clash"
            }
            parts.append("\(a.camelotCode) → \(b.camelotCode) (\(qualifier))")
        } else {
            parts.append("key unknown")
        }
        if let fromBPM = from.bpm, let toBPM = to.bpm {
            var text = "\(Int(fromBPM.rounded())) → \(Int(toBPM.rounded())) BPM"
            switch tempo?.relation {
            case .halfTime: text += " (half-time)"
            case .doubleTime: text += " (double-time)"
            case .direct, .none: break
            }
            parts.append(text)
        } else {
            parts.append("BPM unknown")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Planning

    /// Orders `profiles` for harmonic flow.
    /// - Parameters:
    ///   - startingWith: optional fixed opening track (stays first after refinement).
    ///   - shape: energy contour target.
    ///   - seed: 2-opt seed. The same inputs and seed always give the same plan.
    public static func plan(
        profiles: [HarmonicTrackProfile],
        startingWith startTrackID: UUID? = nil,
        shape: HarmonicFlowShape = .steady,
        seed: UInt64 = HarmonicFlowPlanner.defaultSeed
    ) -> HarmonicFlowPlan {
        // De-duplicate while keeping first occurrence order.
        var seen = Set<UUID>()
        let unique = profiles.filter { seen.insert($0.trackID).inserted }
        let n = unique.count
        guard n > 0 else {
            return HarmonicFlowPlan(orderedTrackIDs: [], transitions: [], shape: shape, seed: seed, objectiveScore: 0)
        }

        let energies = unique.map(\.energy)
        let lowest = energies.min() ?? 0
        let highest = energies.max() ?? 1

        // Opening track: explicit start, else the lowest-energy track for rise/arc, else input order.
        let fixedStart: Int? = startTrackID.flatMap { id in unique.firstIndex { $0.trackID == id } }
        let openingIndex: Int = {
            if let fixedStart { return fixedStart }
            switch shape {
            case .steady:
                return 0
            case .rise, .arc:
                var best = 0
                for i in 1..<n where unique[i].energy < unique[best].energy - 1e-12 {
                    best = i
                }
                return best
            }
        }()
        let openingEnergy = unique[openingIndex].energy

        // Precompute the pairwise transition score matrix (harmonic + tempo).
        var pair = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in 0..<n where i != j {
                pair[i][j] = transition(from: unique[i], to: unique[j]).score
            }
        }

        func energyScore(index: Int, position: Int) -> Double {
            let target = shape.targetEnergy(position: position, count: n, opening: openingEnergy, lowest: lowest, highest: highest)
            return 1.0 - min(1.0, abs(unique[index].energy - target))
        }

        func stepScore(from i: Int, to j: Int, position: Int) -> Double {
            (keyWeight + tempoWeight) * pair[i][j] + energyWeight * energyScore(index: j, position: position)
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

        // 1. Greedy construction (ties break on input order).
        var order: [Int] = [openingIndex]
        order.reserveCapacity(n)
        var remaining = Array(0..<n).filter { $0 != openingIndex }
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

        // 2. Seeded 2-opt refinement (segment reversal), opening track pinned.
        var bestObjective = objective(order)
        if n >= 4 {
            var rng = SeededRandomGenerator(seed: seed)
            let firstMovable = 1
            let randomAttempts = min(4_000, n * n * 4)
            for _ in 0..<randomAttempts {
                let a = firstMovable + Int(rng.next() % UInt64(n - firstMovable))
                let b = firstMovable + Int(rng.next() % UInt64(n - firstMovable))
                let i = min(a, b), j = max(a, b)
                guard j > i else { continue }
                var candidate = order
                candidate[i...j].reverse()
                let value = objective(candidate)
                if value > bestObjective + 1e-9 {
                    order = candidate
                    bestObjective = value
                }
            }
            // Deterministic first-improvement sweeps until a local optimum (bounded for large sets).
            if n <= 120 {
                var improved = true
                var passes = 0
                while improved && passes < 8 {
                    improved = false
                    passes += 1
                    for i in firstMovable..<(n - 1) {
                        for j in (i + 1)..<n {
                            var candidate = order
                            candidate[i...j].reverse()
                            let value = objective(candidate)
                            if value > bestObjective + 1e-9 {
                                order = candidate
                                bestObjective = value
                                improved = true
                            }
                        }
                    }
                }
            }
        }

        var transitions: [HarmonicTransition] = []
        transitions.reserveCapacity(max(0, n - 1))
        if n > 1 {
            for p in 1..<n {
                transitions.append(transition(from: unique[order[p - 1]], to: unique[order[p]]))
            }
        }

        return HarmonicFlowPlan(
            orderedTrackIDs: order.map { unique[$0].trackID },
            transitions: transitions,
            shape: shape,
            seed: seed,
            objectiveScore: bestObjective
        )
    }
}
