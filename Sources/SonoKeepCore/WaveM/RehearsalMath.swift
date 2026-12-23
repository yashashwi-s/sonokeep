import Foundation

// MARK: - Wave M Scene IV ("Rehearsal") Practice Drive, Ramp & Wheel Math

/// Practice speed/pitch coupling mode.
/// - `tape`: single coupled resampling stage; pitch shifts strictly with `1200 * log2(rate)`.
/// - `lock`: independent tempo (`rate`) and reference tuning (`targetReferenceHz` + `fineTrimCents`).
public enum PracticeDriveMode: String, Codable, Sendable, CaseIterable, Hashable {
    case tape
    case lock
}

/// Source A4 reference pitch used when computing tuning ratios in `.lock` mode.
public enum SourcePitchReference: Codable, Sendable, Equatable, Hashable {
    case assumeA440
    case measured(hz: Double, provenance: String)
    case custom(hz: Double)

    /// Nominal reference frequency in Hz.
    public var hz: Double {
        switch self {
        case .assumeA440:
            return 440.0
        case .measured(let hz, _):
            return hz
        case .custom(let hz):
            return hz
        }
    }
}

/// Requested rehearsal speed and tuning parameters.
public struct PracticeDrive: Codable, Sendable, Equatable, Hashable {
    public var mode: PracticeDriveMode
    public var rate: Double
    public var sourceReference: SourcePitchReference
    public var targetReferenceHz: Double?
    public var fineTrimCents: Double

    public static let unity = PracticeDrive(
        mode: .lock,
        rate: 1.0,
        sourceReference: .assumeA440,
        targetReferenceHz: nil,
        fineTrimCents: 0.0
    )

    public init(
        mode: PracticeDriveMode = .lock,
        rate: Double = 1.0,
        sourceReference: SourcePitchReference = .assumeA440,
        targetReferenceHz: Double? = nil,
        fineTrimCents: Double = 0.0
    ) {
        self.mode = mode
        self.rate = rate
        self.sourceReference = sourceReference
        self.targetReferenceHz = targetReferenceHz
        self.fineTrimCents = fineTrimCents
    }
}

/// Resolved DSP stage ratios and exact effective media advance for a `PracticeDrive`.
public struct DriveRatios: Codable, Sendable, Equatable, Hashable {
    /// Coupled resampling factor `q` (source frames consumed per intermediate output frame).
    public let coupledResampleRatio: Double
    /// Independent time-stretch factor `r / q` applied by stereo WSOLA in `.lock` mode (`1.0` in `.tape`).
    public let stretchRatio: Double
    /// Total source media advance rate (`coupledResampleRatio * stretchRatio == rate`).
    public let effectiveMediaRate: Double
    /// Applied pitch shift in cents (`1200 * log2(coupledResampleRatio)`).
    public let appliedPitchCents: Double
    /// `true` ONLY for exact unit rate (`1.0`) and exact zero pitch shift (`0.0` cents) — never snaps 1¢ offsets.
    public let isUnity: Bool

    public init(
        coupledResampleRatio: Double,
        stretchRatio: Double,
        effectiveMediaRate: Double,
        appliedPitchCents: Double,
        isUnity: Bool
    ) {
        self.coupledResampleRatio = coupledResampleRatio
        self.stretchRatio = stretchRatio
        self.effectiveMediaRate = effectiveMediaRate
        self.appliedPitchCents = appliedPitchCents
        self.isUnity = isUnity
    }
}

/// Integer basis-point speed training ramp schedule (e.g. 7500 -> 10000 by 500 bps = 75%..100%).
public struct TrainingPlan: Codable, Sendable, Equatable, Hashable {
    public var startBasisPoints: Int
    public var stepBasisPoints: Int
    public var targetBasisPoints: Int
    public var repeatsPerStep: Int
    public var holdAtTarget: Bool
    public var allowTapePitchShift: Bool

    public init(
        startBasisPoints: Int = 7_500,
        stepBasisPoints: Int = 500,
        targetBasisPoints: Int = 10_000,
        repeatsPerStep: Int = 1,
        holdAtTarget: Bool = true,
        allowTapePitchShift: Bool = false
    ) {
        self.startBasisPoints = startBasisPoints
        self.stepBasisPoints = stepBasisPoints
        self.targetBasisPoints = targetBasisPoints
        self.repeatsPerStep = repeatsPerStep
        self.holdAtTarget = holdAtTarget
        self.allowTapePitchShift = allowTapePitchShift
    }
}

/// Exact sample-accurate pass wrap event emitted from the control plane after draining render markers.
public struct PassBoundary: Codable, Sendable, Equatable, Hashable {
    public let libraryGeneration: UInt64
    public let transportGeneration: UInt64
    public let passIndex: Int
    public let emittedFrame: UInt64
    public let sourceMediaSeconds: Double
    public let effectiveRate: Double

    public init(
        libraryGeneration: UInt64,
        transportGeneration: UInt64,
        passIndex: Int,
        emittedFrame: UInt64,
        sourceMediaSeconds: Double,
        effectiveRate: Double
    ) {
        self.libraryGeneration = libraryGeneration
        self.transportGeneration = transportGeneration
        self.passIndex = passIndex
        self.emittedFrame = emittedFrame
        self.sourceMediaSeconds = sourceMediaSeconds
        self.effectiveRate = effectiveRate
    }
}

/// Typed validation errors for rehearsal transport math.
public enum RehearsalMathError: Error, LocalizedError, Sendable, Equatable {
    case invalidRate(Double)
    case invalidReferenceHz(Double)
    case unsupportedStretchRatio(Double)
    case invalidTrainingPlan

    public var errorDescription: String? {
        switch self {
        case .invalidRate(let rate):
            return String(localized: "Unsupported playback rate: \(rate.formatted())")
        case .invalidReferenceHz(let hz):
            return String(localized: "Invalid reference pitch frequency: \(hz.formatted()) Hz")
        case .unsupportedStretchRatio(let ratio):
            return String(localized: "Unsupported time-stretch ratio: \(ratio.formatted())")
        case .invalidTrainingPlan:
            return String(localized: "Invalid speed training plan")
        }
    }
}

/// Pure, deterministic arithmetic for rehearsal speed/pitch ratios, integer training ramps,
/// caliper wheel coasting, and critically damped UI release.
public enum RehearsalMath: Sendable {
    public static let publicRateRange: ClosedRange<Double> = 0.5...2.0
    public static let internalStretchRatioRange: ClosedRange<Double> = 0.40...2.50
    public static let supportedReferenceHzRange: ClosedRange<Double> = 415.0...466.0
    public static let minimumBasisPoints: Int = 5_000
    public static let maximumBasisPoints: Int = 20_000
    public static let wheelDecayTimeConstantSeconds: Double = 0.13
    public static let maxWheelCoastDurationSeconds: Double = 0.35
    public static let defaultMaxWheelCoastTravelSeconds: Double = 2.0
    public static let defaultCriticalDampingOmega: Double = 32.0

    /// Exact semitone speed ratio `2^(semitones / 12)` (asymmetric between positive and negative steps).
    public static func semitoneRate(semitones: Int) -> Double {
        pow(2.0, Double(semitones) / 12.0)
    }

    /// Resolves `PracticeDrive` into exact resampler + WSOLA stage ratios.
    ///
    /// - Tape mode ignores `targetReferenceHz` and `fineTrimCents`: `q = rate`, `stretch = 1.0`,
    ///   `pitchCents = 1200 * log2(rate)`.
    /// - Lock mode computes `q = (targetHz / sourceHz) * 2^(trimCents / 1200)` (with `targetHz / sourceHz = 1`
    ///   when `targetReferenceHz == nil`) and `stretch = rate / q`, validated against `0.40...2.50`.
    /// - `isUnity` is true ONLY for exact zero correction and exact unit rate (`1.0`).
    public static func ratios(for drive: PracticeDrive) throws -> DriveRatios {
        guard drive.rate.isFinite, publicRateRange.contains(drive.rate) else {
            throw RehearsalMathError.invalidRate(drive.rate)
        }

        switch drive.mode {
        case .tape:
            let isUnity = (drive.rate == 1.0)
            let pitchCents = isUnity ? 0.0 : (1_200.0 * log2(drive.rate))
            return DriveRatios(
                coupledResampleRatio: drive.rate,
                stretchRatio: 1.0,
                effectiveMediaRate: drive.rate,
                appliedPitchCents: pitchCents,
                isUnity: isUnity
            )

        case .lock:
            let sourceHz = drive.sourceReference.hz
            guard sourceHz.isFinite, supportedReferenceHzRange.contains(sourceHz) else {
                throw RehearsalMathError.invalidReferenceHz(sourceHz)
            }

            let referenceRatio: Double
            let hasReferenceShift: Bool
            if let targetHz = drive.targetReferenceHz {
                guard targetHz.isFinite, supportedReferenceHzRange.contains(targetHz) else {
                    throw RehearsalMathError.invalidReferenceHz(targetHz)
                }
                if targetHz == sourceHz {
                    referenceRatio = 1.0
                    hasReferenceShift = false
                } else {
                    referenceRatio = targetHz / sourceHz
                    hasReferenceShift = true
                }
            } else {
                referenceRatio = 1.0
                hasReferenceShift = false
            }

            guard drive.fineTrimCents.isFinite else {
                throw RehearsalMathError.unsupportedStretchRatio(.nan)
            }
            let hasTrimShift = (drive.fineTrimCents != 0.0)
            let trimRatio = hasTrimShift ? pow(2.0, drive.fineTrimCents / 1_200.0) : 1.0
            let q = referenceRatio * trimRatio
            guard q.isFinite, q > 0.0 else {
                throw RehearsalMathError.unsupportedStretchRatio(.nan)
            }

            let stretch = drive.rate / q
            guard stretch.isFinite, internalStretchRatioRange.contains(stretch) else {
                throw RehearsalMathError.unsupportedStretchRatio(stretch)
            }

            let isExactZeroPitch = !hasReferenceShift && !hasTrimShift
            let isUnity = (drive.rate == 1.0) && isExactZeroPitch
            let pitchCents = isExactZeroPitch ? 0.0 : (1_200.0 * log2(q))

            return DriveRatios(
                coupledResampleRatio: isExactZeroPitch ? 1.0 : q,
                stretchRatio: isUnity ? 1.0 : stretch,
                effectiveMediaRate: drive.rate,
                appliedPitchCents: pitchCents,
                isUnity: isUnity
            )
        }
    }

    /// Validates a `TrainingPlan`'s basis points, step sign/magnitude, and repeat count.
    public static func validate(_ plan: TrainingPlan) throws {
        guard (minimumBasisPoints...maximumBasisPoints).contains(plan.startBasisPoints),
              (minimumBasisPoints...maximumBasisPoints).contains(plan.targetBasisPoints),
              plan.repeatsPerStep >= 1 else {
            throw RehearsalMathError.invalidTrainingPlan
        }
        if plan.startBasisPoints != plan.targetBasisPoints {
            guard plan.stepBasisPoints > 0 else {
                throw RehearsalMathError.invalidTrainingPlan
            }
        } else if plan.stepBasisPoints < 0 {
            throw RehearsalMathError.invalidTrainingPlan
        }
    }

    /// Exact integer-basis-point rate for 0-based `pass` (`pass = 0` starts at `startBasisPoints`).
    /// Ascending plans clamp at `min(target, start + step * floor(pass / repeatsPerStep))`;
    /// descending plans clamp symmetrically at `max(target, start - step * floor(pass / repeatsPerStep))`.
    public static func rate(pass: Int, plan: TrainingPlan) -> Double {
        let clampedPass = max(0, pass)
        let repeats = max(1, plan.repeatsPerStep)
        let stepIndex = Int64(clampedPass / repeats)
        let stepMag = Int64(abs(plan.stepBasisPoints))
        let start = Int64(plan.startBasisPoints)
        let target = Int64(plan.targetBasisPoints)

        let bps: Int64
        if start <= target {
            let delta = stepMag.multipliedReportingOverflow(by: stepIndex)
            let advanced = delta.overflow ? target : start.addingReportingOverflow(delta.partialValue).partialValue
            bps = min(target, delta.overflow ? target : advanced)
        } else {
            let delta = stepMag.multipliedReportingOverflow(by: stepIndex)
            let reduced = delta.overflow ? target : start.subtractingReportingOverflow(delta.partialValue).partialValue
            bps = max(target, delta.overflow ? target : reduced)
        }
        return Double(bps) / 10_000.0
    }

    /// Total number of distinct engraved speed steps from `startBasisPoints` through `targetBasisPoints` inclusive.
    /// For example, 7500 -> 10000 by 500 yields 6 steps: 75, 80, 85, 90, 95, 100%.
    public static func totalSteps(for plan: TrainingPlan) -> Int {
        let delta = abs(plan.targetBasisPoints - plan.startBasisPoints)
        guard delta > 0 else { return 1 }
        let step = abs(plan.stepBasisPoints)
        guard step > 0 else { return 1 }
        return ((delta + step - 1) / step) + 1
    }

    /// Closed-form integral of free playhead caliper-wheel coasting:
    /// `integral_0^T v0 * exp(-t / 0.13) dt`, capped at `T <= 0.35 s` and `|travel| <= maxTravelSeconds`.
    public static func integrateWheelCoast(
        initialVelocity: Double,
        elapsedSeconds: Double,
        maxTravelSeconds: Double = defaultMaxWheelCoastTravelSeconds
    ) -> Double {
        guard initialVelocity.isFinite,
              elapsedSeconds.isFinite,
              maxTravelSeconds.isFinite,
              elapsedSeconds > 0.0,
              maxTravelSeconds > 0.0 else {
            return 0.0
        }
        let clampedTime = min(maxWheelCoastDurationSeconds, elapsedSeconds)
        let tau = wheelDecayTimeConstantSeconds
        let rawTravel = initialVelocity * tau * (1.0 - exp(-clampedTime / tau))
        return max(-maxTravelSeconds, min(maxTravelSeconds, rawTravel))
    }

    /// Critically damped release curve relative to destination (`0`):
    /// `x(t) = (x0 + (v0 + omega * x0) * t) * exp(-omega * t)` with default `omega = 32 s^-1`.
    public static func criticallyDampedOffset(
        initialOffset: Double,
        initialVelocity: Double,
        elapsedSeconds: Double,
        omega: Double = defaultCriticalDampingOmega
    ) -> Double {
        guard initialOffset.isFinite,
              initialVelocity.isFinite,
              elapsedSeconds.isFinite,
              omega.isFinite,
              omega > 0.0 else {
            return 0.0
        }
        let t = max(0.0, elapsedSeconds)
        return (initialOffset + (initialVelocity + omega * initialOffset) * t) * exp(-omega * t)
    }
}
