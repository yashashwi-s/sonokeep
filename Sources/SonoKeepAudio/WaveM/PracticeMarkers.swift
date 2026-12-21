import Foundation
import SonoKeepCore

@MainActor public protocol RehearsalTransport: AnyObject {
    func applyDrive(_ drive: PracticeDrive) async throws -> DriveRatios
    func arm(loop: TrackPracticeLoop, plan: TrainingPlan?) async throws
    func disarm() async
    func boundaries() -> AsyncStream<PassBoundary>
}

/// Reference-free marker. The decoder reserves space before releasing any of
/// the corresponding PCM. The render thread only forwards these POD values.
public struct PracticeLoopMarker: Sendable, Equatable {
    public var libraryGeneration: UInt64 = 0
    public var transportGeneration: UInt64 = 0
    public var trackID: UUID
    public var passIndex: Int = 0
    public var emittedFrame: UInt64 = 0
    public var sourceMediaSeconds: Double = 0
    public var effectiveRate: Double = 1

    public init(
        libraryGeneration: UInt64 = 0,
        transportGeneration: UInt64 = 0,
        trackID: UUID,
        passIndex: Int = 0,
        emittedFrame: UInt64 = 0,
        sourceMediaSeconds: Double = 0,
        effectiveRate: Double = 1
    ) {
        self.libraryGeneration = libraryGeneration
        self.transportGeneration = transportGeneration
        self.trackID = trackID
        self.passIndex = passIndex
        self.emittedFrame = emittedFrame
        self.sourceMediaSeconds = sourceMediaSeconds
        self.effectiveRate = effectiveRate
    }

    static let empty = PracticeLoopMarker(trackID: UUID())
    var boundary: PassBoundary {
        PassBoundary(libraryGeneration: libraryGeneration, transportGeneration: transportGeneration,
                     passIndex: passIndex, emittedFrame: emittedFrame, sourceMediaSeconds: sourceMediaSeconds,
                     effectiveRate: effectiveRate)
    }
}

struct PracticeSession: Sendable {
    var drive = PracticeDrive.unity
    var loop: TrackPracticeLoop?
    var plan: TrainingPlan?
    var generation: UInt64 = 0
    var pass = 0
    var active: Bool { drive != .unity || loop != nil }
    var current: PracticeDrive {
        var value = drive
        if let plan { value.rate = RehearsalMath.rate(pass: pass, plan: plan) }
        return value
    }
}

/// Planning and audible progress are intentionally separate. A seek discards
/// the in-flight decoder object. A partial A→B never advances the plan.
final class PracticePassProcessor {
    private var session: PracticeSession
    private var pipeline: PracticeRatePipeline
    private let sampleRate: Double
    private let generation: UInt64
    private let trackID: UUID
    private var complete: Bool
    private var origin: Double
    private var needsMarker = true

    var currentEffectiveRate: Double { pipeline.ratios.effectiveMediaRate }

    init(session: PracticeSession, trackID: UUID, sampleRate: Double, generation: UInt64, start: Double) throws {
        self.session = session
        self.sampleRate = sampleRate
        self.generation = generation
        self.trackID = trackID
        origin = start
        complete = abs((session.loop?.startSeconds ?? start) - start) < max(0.5 / sampleRate, 0.001)
        pipeline = try PracticeRatePipeline(drive: session.current, sampleRate: sampleRate, fadeBoundaries: session.loop != nil)
    }

    func process(left: [Float], right: [Float], count: Int, wraps: [Int], eof: Bool,
                 emit: (StereoExcerpt, PracticeLoopMarker?) throws -> Void) throws {
        var start = 0
        for i in 0...wraps.count {
            let wrapped = i < wraps.count
            let stop = wrapped ? wraps[i] : count
            guard stop >= start, stop <= count else { throw BenchError.uncertain }
            let pcm = pipeline.process(left[start..<stop], right[start..<stop], final: wrapped || eof)
            if !pcm.left.isEmpty {
                let marker = needsMarker ? PracticeLoopMarker(libraryGeneration: session.generation,
                    transportGeneration: generation, trackID: trackID, passIndex: session.pass,
                    sourceMediaSeconds: origin, effectiveRate: pipeline.ratios.effectiveMediaRate) : nil
                try emit(pcm, marker)
                needsMarker = false
            }
            if wrapped {
                if complete { session.pass += 1 }
                complete = true
                needsMarker = true
                origin = session.loop?.startSeconds ?? 0
                pipeline = try PracticeRatePipeline(drive: session.current, sampleRate: sampleRate,
                                                    budget: pipeline.frameBudget, fadeBoundaries: true)
            }
            start = stop
        }
    }
}

@MainActor public final class PracticeRampController {
    private(set) var session = PracticeSession()
    private var continuations = [UUID: AsyncStream<PassBoundary>.Continuation]()
    public init() {}
    deinit { for c in continuations.values { c.finish() } }
    public var drive: PracticeDrive { session.current }
    public var isArmed: Bool { session.loop != nil }
    public var passIndex: Int { session.pass }

    public func apply(_ drive: PracticeDrive) throws -> DriveRatios {
        guard drive.mode != .lock || (drive.rate <= 1.5 && abs(drive.fineTrimCents) <= 50) else {
            throw BenchError.unsupported
        }
        let ratios = try RehearsalMath.ratios(for: drive)
        session.drive = drive
        session.plan = nil
        session.pass = 0
        session.generation &+= 1
        return ratios
    }

    public func arm(loop: TrackPracticeLoop, plan: TrainingPlan?, track: Track) throws {
        guard track.id == loop.trackID,
              loop.startSeconds.isFinite, loop.endSeconds.isFinite,
              loop.startSeconds >= 0,
              loop.durationSeconds >= TrackPracticeLoop.minimumLoopDurationSeconds,
              track.effectiveDurationSeconds <= 0 ||
              loop.endSeconds <= track.effectiveDurationSeconds + 0.001 else { throw BenchError.uncertain }
        if let plan {
            try RehearsalMath.validate(plan)
            guard session.drive.mode == .lock ? max(plan.startBasisPoints, plan.targetBasisPoints) <= 15000 :
                    plan.allowTapePitchShift else { throw RehearsalMathError.invalidTrainingPlan }
        }
        session.pass = 0
        session.loop = loop
        session.plan = plan
        session.generation &+= 1
    }

    public func disarm() {
        session.loop = nil
        session.plan = nil
        session.pass = 0
        session.generation &+= 1
    }

    public func resetAll() {
        session = PracticeSession(generation: session.generation &+ 1)
    }
    public func boundaries() -> AsyncStream<PassBoundary> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(128)) { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    @discardableResult
    func drain(_ ring: LockFreePODRing<PracticeLoopMarker>, generation: UInt64, trackID: UUID?) -> Bool {
        var changed = false
        while let marker = ring.pop() {
            if consumeMarker(marker, generation: generation, trackID: trackID) {
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    func drain(_ queue: MobileLockFreePODQueue<PracticeLoopMarker>, generation: UInt64, trackID: UUID?) -> Bool {
        var changed = false
        while let marker = queue.pop() {
            if consumeMarker(marker, generation: generation, trackID: trackID) {
                changed = true
            }
        }
        return changed
    }

    private func consumeMarker(_ marker: PracticeLoopMarker, generation: UInt64, trackID: UUID?) -> Bool {
        guard marker.transportGeneration == generation, marker.trackID == trackID,
              marker.libraryGeneration == session.generation, session.loop != nil else { return false }
        session.pass = marker.passIndex
        for c in continuations.values { c.yield(marker.boundary) }
        return true
    }
}
