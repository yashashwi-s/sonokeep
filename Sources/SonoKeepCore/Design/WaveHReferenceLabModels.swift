import Foundation

// MARK: - Wave H Reference Lab: Cassette Deck geometry, spectrogram history and stereo vector points

// MARK: Stereo vector (goniometer) point

/// One goniometer sample in the 45°-rotated mid/side plane, clamped to `-1...1` on both axes.
/// `x` is side, `(L - R) / √2`; `y` is mid, `(L + R) / √2`. Mono plots on the vertical axis.
public struct StereoVectorPoint: Sendable, Hashable, Codable {
    public var x: Float
    public var y: Float

    public static let origin = StereoVectorPoint(x: 0, y: 0)

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }

    /// Rotates one left/right sample pair by 45° and clamps it. Non-finite input plots at the origin.
    @inline(__always)
    public init(left: Float, right: Float) {
        let l = left.isFinite ? left : 0
        let r = right.isFinite ? right : 0
        x = Self.clamp((l - r) * 0.70710678)
        y = Self.clamp((l + r) * 0.70710678)
    }

    @inline(__always)
    private static func clamp(_ value: Float) -> Float { min(1, max(-1, value)) }
}

// MARK: Cassette tape formulation

public enum CassetteTapeType: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    /// IEC Type I ferric. Used for lossy sources.
    case typeINormal
    /// IEC Type II chrome. Used for lossless CD-resolution sources.
    case typeIIChrome
    /// IEC Type IV metal. Used for hi-res PCM (24-bit or above, or above 48 kHz) and DSD.
    case typeIVMetal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .typeINormal: return String(localized: "Type I · Normal")
        case .typeIIChrome: return String(localized: "Type II · Chrome")
        case .typeIVMetal: return String(localized: "Type IV · Metal")
        }
    }

    /// Short label for the shell window, e.g. `METAL`.
    public var shellLabel: String {
        switch self {
        case .typeINormal: return "NORMAL"
        case .typeIIChrome: return "CrO₂"
        case .typeIVMetal: return "METAL"
        }
    }

    /// Playback equalisation time constant printed on the shell.
    public var equalizationLabel: String {
        switch self {
        case .typeINormal: return "120 µs"
        case .typeIIChrome, .typeIVMetal: return "70 µs"
        }
    }

    /// Classifies the source. DSD and hi-res PCM give metal, other lossless gives chrome, lossy gives normal.
    public static func classify(track: Track) -> CassetteTapeType {
        classify(format: track.format, sampleRate: track.sampleRate, bitDepth: track.bitDepth,
                 isLossless: track.isLossless)
    }

    public static func classify(format: AudioFormat, sampleRate: Int, bitDepth: Int, isLossless: Bool = false) -> CassetteTapeType {
        if format.isDSD { return .typeIVMetal }
        guard format.isLossless || isLossless else { return .typeINormal }
        if bitDepth >= 24 || sampleRate > 48_000 { return .typeIVMetal }
        return .typeIIChrome
    }
}

// MARK: Cassette side and length designation

public enum CassetteSide: String, Codable, CaseIterable, Sendable, Hashable {
    case a, b

    /// Odd discs (and untagged tracks) play Side A, even discs play Side B.
    public static func forDisc(_ discNumber: Int?) -> CassetteSide {
        guard let discNumber, discNumber > 0 else { return .a }
        return discNumber % 2 == 0 ? .b : .a
    }

    public var label: String { self == .a ? String(localized: "Side A") : String(localized: "Side B") }
    public var letter: String { self == .a ? "A" : "B" }
}

public enum CassetteDesignation: String, Codable, CaseIterable, Sendable, Hashable {
    case c60, c90, c120

    public var label: String {
        switch self {
        case .c60: return "C-60"
        case .c90: return "C-90"
        case .c120: return "C-120"
        }
    }

    public var totalMinutes: Int {
        switch self {
        case .c60: return 60
        case .c90: return 90
        case .c120: return 120
        }
    }

    public var minutesPerSide: Int { totalMinutes / 2 }

    /// Shortest standard length holding the programme. Unknown or non-positive runtime gives C-90.
    public static func forProgram(seconds: Double) -> CassetteDesignation {
        guard seconds.isFinite, seconds > 0 else { return .c90 }
        if seconds <= 60 * 60 { return .c60 }
        if seconds <= 90 * 60 { return .c90 }
        return .c120
    }
}

// MARK: Cassette shell transport state

/// Exact transport geometry of the two tape packs and their six-tooth drive sprockets.
///
/// Tape area is conserved: `supplyRadius² + takeupRadius² == hubRadius² + maxPackRadius²` at every instant.
/// Tape runs at constant linear speed, so each hub turns at `tapeSpeed / packRadius`.
/// Sprocket angles are the closed-form integral of that rate, so they are continuous and monotonic.
public struct CassetteShellState: Sendable, Hashable {
    /// IEC compact cassette speed, 1⅞ ips.
    public static let tapeSpeedMillimetersPerSecond = 47.625
    public static let defaultHubRadius = 11.0
    public static let defaultMaxPackRadius = 27.0
    public static let sprocketTeeth = 6
    /// Angle between adjacent sprocket teeth (60°), in radians.
    public static let toothPitch = 2 * Double.pi / Double(sprocketTeeth)

    public let hubRadius: Double
    public let maxPackRadius: Double
    public let elapsedSeconds: Double
    public let durationSeconds: Double
    /// `0...1`. Zero when the duration is unknown.
    public let progress: Double
    /// Supply (left) pack radius in millimetres, `hubRadius...maxPackRadius`.
    public let supplyRadius: Double
    /// Take-up (right) pack radius in millimetres, `hubRadius...maxPackRadius`.
    public let takeupRadius: Double
    /// Cumulative clockwise rotation of each hub in radians. Unwrapped.
    public let supplySprocketAngle: Double
    public let takeupSprocketAngle: Double

    public init(
        elapsedSeconds: Double,
        durationSeconds: Double,
        hubRadius: Double = CassetteShellState.defaultHubRadius,
        maxPackRadius: Double = CassetteShellState.defaultMaxPackRadius
    ) {
        let hub = hubRadius.isFinite && hubRadius > 0 ? hubRadius : Self.defaultHubRadius
        let maxR = maxPackRadius.isFinite && maxPackRadius > hub ? maxPackRadius : max(hub * 2, Self.defaultMaxPackRadius)
        let duration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0
        let rawElapsed = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
        let v = Self.tapeSpeedMillimetersPerSecond

        self.hubRadius = hub
        self.maxPackRadius = maxR
        self.durationSeconds = duration

        guard duration > 0 else {
            // Unknown length (live stream): packs hold their start positions, hubs still turn.
            self.elapsedSeconds = rawElapsed
            progress = 0
            supplyRadius = maxR
            takeupRadius = hub
            supplySprocketAngle = v * rawElapsed / maxR
            takeupSprocketAngle = v * rawElapsed / hub
            return
        }

        let t = min(rawElapsed, duration)
        let span = maxR * maxR - hub * hub
        let p = t / duration
        let k = span / duration
        let supply = (maxR * maxR - span * p).squareRoot()
        let takeup = (hub * hub + span * p).squareRoot()

        self.elapsedSeconds = t
        progress = p
        supplyRadius = min(maxR, max(hub, supply))
        takeupRadius = min(maxR, max(hub, takeup))
        // ∫ v / √(R² − k·t) dt and ∫ v / √(h² + k·t) dt.
        supplySprocketAngle = 2 * v / k * (maxR - supply)
        takeupSprocketAngle = 2 * v / k * (takeup - hub)
    }

    /// `0...1` pack fill relative to `maxPackRadius`, convenient for drawing.
    public var supplyRadiusFraction: Double { supplyRadius / maxPackRadius }
    public var takeupRadiusFraction: Double { takeupRadius / maxPackRadius }
    public var hubRadiusFraction: Double { hubRadius / maxPackRadius }

    /// Rotation modulo one tooth pitch (`0..<π/3`). A six-tooth sprocket looks identical at angle and angle mod 60°.
    public var supplyToothPhase: Double { Self.toothPhase(supplySprocketAngle) }
    public var takeupToothPhase: Double { Self.toothPhase(takeupSprocketAngle) }

    /// Hub angular velocity in radians per second at the current instant.
    public var supplyAngularVelocity: Double { durationSeconds > 0 && elapsedSeconds >= durationSeconds ? 0 : Self.tapeSpeedMillimetersPerSecond / supplyRadius }
    public var takeupAngularVelocity: Double { durationSeconds > 0 && elapsedSeconds >= durationSeconds ? 0 : Self.tapeSpeedMillimetersPerSecond / takeupRadius }

    public static func toothPhase(_ angle: Double) -> Double {
        guard angle.isFinite else { return 0 }
        let phase = angle.truncatingRemainder(dividingBy: toothPitch)
        return phase < 0 ? phase + toothPitch : phase
    }
}

// MARK: Cassette deck geometry

/// Pure, deterministic description of the Cassette Deck stage for one track at one instant.
public struct CassetteDeckGeometry: Sendable, Hashable {
    public let tapeType: CassetteTapeType
    public let side: CassetteSide
    public let designation: CassetteDesignation
    public let shell: CassetteShellState

    public init(
        tapeType: CassetteTapeType,
        side: CassetteSide,
        designation: CassetteDesignation,
        elapsedSeconds: Double,
        durationSeconds: Double,
        hubRadius: Double = CassetteShellState.defaultHubRadius,
        maxPackRadius: Double = CassetteShellState.defaultMaxPackRadius
    ) {
        self.tapeType = tapeType
        self.side = side
        self.designation = designation
        shell = CassetteShellState(elapsedSeconds: elapsedSeconds, durationSeconds: durationSeconds,
                                   hubRadius: hubRadius, maxPackRadius: maxPackRadius)
    }

    /// Builds the stage for a track. `programSeconds` is the album runtime when known; otherwise the track duration
    /// picks the tape length. Packs always travel across the current track's duration.
    public init(track: Track, elapsedSeconds: Double, programSeconds: Double? = nil) {
        let program = programSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? track.durationSeconds
        self.init(
            tapeType: CassetteTapeType.classify(track: track),
            side: CassetteSide.forDisc(track.discNumber),
            designation: CassetteDesignation.forProgram(seconds: program),
            elapsedSeconds: elapsedSeconds,
            durationSeconds: track.durationSeconds
        )
    }

    /// e.g. `C-90 · Type II · Chrome`.
    public var tapeLabel: String { "\(designation.label) · \(tapeType.displayName)" }

    /// e.g. `Side A · 01:05 / 04:00`, or `Side A · 01:05` when the duration is unknown.
    public var runtimeLabel: String {
        let elapsed = Self.formatCounter(shell.elapsedSeconds)
        guard shell.durationSeconds > 0 else { return "\(side.label) · \(elapsed)" }
        return "\(side.label) · \(elapsed) / \(Self.formatCounter(shell.durationSeconds))"
    }

    /// `mm:ss`, or `h:mm:ss` from one hour. Negative and non-finite values show `00:00`.
    public static func formatCounter(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(clamped: seconds.rounded(.down))) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: Spectrogram history

public struct LiveSpectrogramPaletteStop: Sendable, Hashable {
    /// `0...1` magnitude at which `hex` applies. Interpolate linearly between stops.
    public let position: Float
    public let hex: String

    public init(position: Float, hex: String) {
        self.position = position
        self.hex = hex
    }
}

public enum LiveSpectrogramPalette: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case analyticalMonochrome
    case thermalMastering
    case cobaltLaboratory

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .analyticalMonochrome }

    public var displayName: String {
        switch self {
        case .analyticalMonochrome: return String(localized: "Analytical Monochrome")
        case .thermalMastering: return String(localized: "Thermal Mastering")
        case .cobaltLaboratory: return String(localized: "Cobalt Laboratory")
        }
    }

    /// Ascending colour stops from silence (0) to full scale (1).
    public var stops: [LiveSpectrogramPaletteStop] {
        switch self {
        case .analyticalMonochrome:
            return [.init(position: 0, hex: "#0B0B0C"), .init(position: 0.5, hex: "#6E6E70"),
                    .init(position: 1, hex: "#F4F4F1")]
        case .thermalMastering:
            return [.init(position: 0, hex: "#07060D"), .init(position: 0.3, hex: "#4A1270"),
                    .init(position: 0.6, hex: "#D2442C"), .init(position: 0.85, hex: "#F6A623"),
                    .init(position: 1, hex: "#FFF4C2")]
        case .cobaltLaboratory:
            return [.init(position: 0, hex: "#03070F"), .init(position: 0.4, hex: "#0F3B7A"),
                    .init(position: 0.75, hex: "#2E8BE6"), .init(position: 1, hex: "#DDF1FF")]
        }
    }

    /// Paid palettes fall back to Analytical Monochrome without Studio Pass.
    public func resolved(hasStudioPass: Bool) -> LiveSpectrogramPalette {
        hasStudioPass || !isStudioPass ? self : .analyticalMonochrome
    }
}

/// Fixed-capacity sliding history of spectrum rows for a scrolling spectrogram.
/// Storage is one flat preallocated array; appending never grows it.
public struct SpectrogramHistoryBuffer: Sendable, Hashable {
    public static let defaultBandCount = 48
    public static let defaultMaxFrames = 64

    public let bandCount: Int
    public let maxFrames: Int
    public private(set) var count: Int = 0
    private var head: Int = 0 // Next row to write.
    private var storage: [Float]

    public init(maxFrames: Int = SpectrogramHistoryBuffer.defaultMaxFrames,
                bandCount: Int = SpectrogramHistoryBuffer.defaultBandCount) {
        self.maxFrames = max(1, maxFrames)
        self.bandCount = max(1, bandCount)
        storage = Array(repeating: 0, count: self.maxFrames * self.bandCount)
    }

    public var isEmpty: Bool { count == 0 }
    public var isFull: Bool { count == maxFrames }

    /// Appends one row, evicting the oldest when full. Values are clamped to `0...1`; non-finite values become 0.
    /// Short rows are zero-padded and long rows truncated to `bandCount`.
    public mutating func append(bands: [Float]) {
        let base = head * bandCount
        let n = min(bands.count, bandCount)
        for i in 0..<bandCount {
            let v = i < n ? bands[i] : 0
            storage[base + i] = v.isFinite ? min(1, max(0, v)) : 0
        }
        head = (head + 1) % maxFrames
        count = min(maxFrames, count + 1)
    }

    /// Row `index` in age order, 0 being the oldest retained row.
    public func frame(at index: Int) -> [Float] {
        precondition(index >= 0 && index < count, "SpectrogramHistoryBuffer index out of range")
        let row = (head - count + index + maxFrames) % maxFrames
        return Array(storage[(row * bandCount)..<((row + 1) * bandCount)])
    }

    /// Retained rows, oldest first, newest last.
    public var orderedFrames: [[Float]] { (0..<count).map(frame(at:)) }

    public var latest: [Float]? { count == 0 ? nil : frame(at: count - 1) }

    public mutating func reset() {
        for i in storage.indices { storage[i] = 0 }
        head = 0
        count = 0
    }
}
