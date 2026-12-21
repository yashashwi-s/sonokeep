import Foundation

// MARK: - Wave M Scene IV Rigid Gatefold Hinge Geometry

/// Discrete interaction state of a two-leaf gatefold sleeve around its spine.
public enum GatefoldHingeState: String, Codable, Sendable, CaseIterable, Hashable {
    case closed
    case opening
    case open
    case closing
}

/// Projected rigid-body geometry of the moving leaf around the fixed spine crease.
public struct GatefoldProjection: Codable, Sendable, Equatable, Hashable {
    /// Normalized opening fraction `u` in `0...1`.
    public let openFraction: Double
    /// Rigid hinge angle `pi * (1 - u)` in `[0, pi]` radians.
    public let hingeAngleRadians: Double
    /// `true` while front cover faces viewer (`u < 0.5`); mutually exclusive with `insideFaceVisible`.
    public let frontFaceVisible: Bool
    /// `true` once past edge-on (`u >= 0.5`); mutually exclusive with `frontFaceVisible` so text never mirrors.
    public let insideFaceVisible: Bool
    /// Non-negative projected width `leafWidth * |cos(hingeAngleRadians)|`.
    public let projectedLeafWidth: Double
    /// Signed horizontal coordinate of the outer leaf edge relative to the spine (`leafWidth * cos(hingeAngleRadians)`).
    public let projectedOuterEdgeOffset: Double
    /// Narrow contact shadow opacity proportional to `sin(pi * u)`, applied strictly inside the fold.
    public let contactShadowOpacity: Double
    /// Non-negative horizontal scale (`|cos(hingeAngleRadians)|`) for rendering the active face without mirroring.
    public let activeFaceScaleX: Double
    public let leafWidth: Double
    public let state: GatefoldHingeState

    public init(
        openFraction: Double,
        hingeAngleRadians: Double,
        frontFaceVisible: Bool,
        insideFaceVisible: Bool,
        projectedLeafWidth: Double,
        projectedOuterEdgeOffset: Double,
        contactShadowOpacity: Double,
        activeFaceScaleX: Double,
        leafWidth: Double,
        state: GatefoldHingeState
    ) {
        self.openFraction = openFraction
        self.hingeAngleRadians = hingeAngleRadians
        self.frontFaceVisible = frontFaceVisible
        self.insideFaceVisible = insideFaceVisible
        self.projectedLeafWidth = projectedLeafWidth
        self.projectedOuterEdgeOffset = projectedOuterEdgeOffset
        self.contactShadowOpacity = contactShadowOpacity
        self.activeFaceScaleX = activeFaceScaleX
        self.leafWidth = leafWidth
        self.state = state
    }
}

/// Pure rigid-leaf gatefold projection and release decision math.
///
/// - `u = clamp(drag / leafWidth, 0, 1)`
/// - Hinge angle `theta = pi * (1 - u)`
/// - Backface handoff at edge-on `u = 0.5` (never mirrors text)
/// - Contact shadow `sin(pi * u)` strictly inside the fold
/// - Release projects position 100 ms ahead against threshold `0.5`
public enum GatefoldLayout: Sendable {
    public static let handoffThreshold: Double = 0.5
    public static let releaseLookaheadSeconds: Double = 0.1

    public static func openFraction(dragDistance: Double, leafWidth: Double) -> Double {
        guard dragDistance.isFinite, leafWidth.isFinite, leafWidth > 0.0 else {
            return 0.0
        }
        return min(1.0, max(0.0, dragDistance / leafWidth))
    }

    public static func project(openFraction rawFraction: Double, leafWidth rawLeafWidth: Double) -> GatefoldProjection {
        let u = rawFraction.isFinite ? min(1.0, max(0.0, rawFraction)) : 0.0
        let width = (rawLeafWidth.isFinite && rawLeafWidth > 0.0) ? rawLeafWidth : 0.0
        let angle = Double.pi * (1.0 - u)
        let cosAngle = cos(angle)
        let scaleX = abs(cosAngle)
        let frontVisible = u < handoffThreshold
        let insideVisible = !frontVisible
        let shadow = min(1.0, max(0.0, sin(Double.pi * u)))
        let state = hingeState(openFraction: u, velocityFractionPerSecond: 0.0)

        return GatefoldProjection(
            openFraction: u,
            hingeAngleRadians: angle,
            frontFaceVisible: frontVisible,
            insideFaceVisible: insideVisible,
            projectedLeafWidth: width * scaleX,
            projectedOuterEdgeOffset: width * cosAngle,
            contactShadowOpacity: shadow,
            activeFaceScaleX: scaleX,
            leafWidth: width,
            state: state
        )
    }

    public static func project(dragDistance: Double, leafWidth: Double) -> GatefoldProjection {
        project(openFraction: openFraction(dragDistance: dragDistance, leafWidth: leafWidth), leafWidth: leafWidth)
    }

    /// Evaluates whether a release should settle open (`u -> 1`) by projecting the current position
    /// 100 ms forward using `velocityFractionPerSecond` and comparing against `0.5`.
    public static func shouldSettleOpen(
        openFraction rawFraction: Double,
        velocityFractionPerSecond: Double
    ) -> Bool {
        let u = rawFraction.isFinite ? min(1.0, max(0.0, rawFraction)) : 0.0
        let v = velocityFractionPerSecond.isFinite ? velocityFractionPerSecond : 0.0
        let projected = u + v * releaseLookaheadSeconds
        return projected >= handoffThreshold
    }

    /// Overload taking pointer velocity in points/second and `leafWidth` in points.
    public static func shouldSettleOpen(
        openFraction rawFraction: Double,
        velocityPointsPerSecond: Double,
        leafWidth: Double
    ) -> Bool {
        guard leafWidth.isFinite, leafWidth > 0.0, velocityPointsPerSecond.isFinite else {
            return shouldSettleOpen(openFraction: rawFraction, velocityFractionPerSecond: 0.0)
        }
        return shouldSettleOpen(
            openFraction: rawFraction,
            velocityFractionPerSecond: velocityPointsPerSecond / leafWidth
        )
    }

    public static func settleTargetFraction(
        openFraction: Double,
        velocityFractionPerSecond: Double
    ) -> Double {
        shouldSettleOpen(openFraction: openFraction, velocityFractionPerSecond: velocityFractionPerSecond) ? 1.0 : 0.0
    }

    public static func hingeState(
        openFraction rawFraction: Double,
        velocityFractionPerSecond: Double = 0.0
    ) -> GatefoldHingeState {
        let u = rawFraction.isFinite ? min(1.0, max(0.0, rawFraction)) : 0.0
        if u <= 1e-6 {
            return .closed
        }
        if u >= 1.0 - 1e-6 {
            return .open
        }
        if velocityFractionPerSecond.isFinite, velocityFractionPerSecond < -1e-6 {
            return .closing
        }
        return .opening
    }
}
