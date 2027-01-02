import Foundation
import Accelerate

// MARK: - Spectral Integrity Verdict

/// Result classification of spectral integrity analysis for an audio track.
public enum SpectralVerdict: String, Codable, CaseIterable, Sendable, Hashable {
    /// Sample rate > 48 kHz with genuine sustained ultrasonic energy above 22.5 kHz.
    case verifiedHiRes
    /// 44.1 / 48 kHz lossless reaching near Nyquist without a lossy brickwall shelf.
    case verifiedLossless
    /// 48 kHz lossless stream exhibiting a sharp spectral energy cliff at 22.05 kHz (44.1 -> 48 kHz upsample).
    case upsampled44to48
    /// 88.2 / 96 / 192 kHz lossless stream whose genuine spectral energy stops below ~22.5 kHz.
    case fakeHiRes
    /// Lossless container (FLAC/ALAC/WAV/AIFF/etc.) exhibiting a lossy MP3/AAC brickwall cutoff (~16–20.5 kHz) or spectral holes.
    case fakeLossless
    /// Inherently lossy codec (MP3, AAC, Ogg Vorbis, Opus, WMA).
    case lossy
    /// Silent, ultra-short, or acoustically dark recording where spectral cutoff cannot be determined reliably.
    case inconclusive
    /// Not yet analyzed.
    case unscanned

    /// Whether the file is flagged as suspect (upsampled, fake hi-res, or fake lossless transcode).
    public var isSuspect: Bool {
        switch self {
        case .upsampled44to48, .fakeHiRes, .fakeLossless:
            return true
        case .verifiedHiRes, .verifiedLossless, .lossy, .inconclusive, .unscanned:
            return false
        }
    }

    /// Whether the file passed spectral integrity verification as genuine lossless or hi-res.
    public var isVerifiedLosslessOrHiRes: Bool {
        self == .verifiedHiRes || self == .verifiedLossless
    }

    /// Severity sort order (higher = more severe issue, suitable for sorting Integrity column by severity).
    public var severityRank: Int {
        switch self {
        case .fakeLossless: return 6
        case .fakeHiRes: return 5
        case .upsampled44to48: return 4
        case .inconclusive: return 3
        case .lossy: return 2
        case .unscanned: return 1
        case .verifiedLossless: return 0
        case .verifiedHiRes: return -1
        }
    }

    /// Resolves an optional persisted raw string to a `SpectralVerdict`, defaulting to `.unscanned`.
    public static func resolved(from raw: String?) -> SpectralVerdict {
        guard let raw, !raw.isEmpty, let parsed = SpectralVerdict(rawValue: raw) else {
            return .unscanned
        }
        return parsed
    }

    /// Matches search tokens and Smart Playlist values (`suspect`, `upsampled`, `lossy`,
    /// `hires`, `lossless`, `inconclusive`, `unscanned`, `fakehires`, `fakelossless`, or raw case names).
    public func matchesFilterToken(_ rawToken: String) -> Bool {
        let normalized = rawToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !normalized.isEmpty else { return true }
        if rawValue.lowercased() == normalized {
            return true
        }
        switch normalized {
        case "suspect", "flagged", "fake":
            return isSuspect
        case "upsampled", "upsample":
            return self == .upsampled44to48 || self == .fakeHiRes
        case "upsampled44", "upsampled441", "44to48", "441to48":
            return self == .upsampled44to48
        case "fakehires":
            return self == .fakeHiRes
        case "fakelossless", "lossyorigin":
            return self == .fakeLossless
        case "lossy":
            return self == .fakeLossless || self == .lossy
        case "hires", "truehires", "verifiedhires":
            return self == .verifiedHiRes
        case "lossless", "verifiedlossless":
            return self == .verifiedLossless
        case "verified", "clean", "genuine":
            return isVerifiedLosslessOrHiRes
        case "inconclusive", "check":
            return self == .inconclusive
        case "unscanned", "none", "unknown":
            return self == .unscanned
        default:
            return false
        }
    }

    /// Compact monochrome/accessible badge label following SonoKeep v2 design semantics.
    public func badgeLabel(sampleRateHz: Double? = nil, cutoffHz: Double? = nil) -> String {
        switch self {
        case .unscanned:
            return "-"
        case .verifiedLossless:
            return "LOSSLESS"
        case .verifiedHiRes:
            if let sr = sampleRateHz, sr > 48_000 {
                let khz = sr / 1000.0
                if abs(khz - khz.rounded()) < 0.05 {
                    return String(localized: "HI-RES ✓ \(Int(clamped: khz.rounded()))k")
                }
                return String(localized: "HI-RES") + shownNumber(" ✓ %.1fk", khz)
            }
            return String(localized: "HI-RES") + " ✓"
        case .inconclusive:
            return "? CHECK"
        case .upsampled44to48:
            return String(localized: "⚠ POSSIBLY UPSAMPLED")
        case .fakeHiRes:
            if let cutoff = cutoffHz, cutoff > 0 {
                return String(localized: "⚠ POSSIBLY UPSAMPLED · \(shownNumber("%.1f", cutoff / 1000.0)) kHz")
            }
            return String(localized: "⚠ POSSIBLY UPSAMPLED")
        case .fakeLossless:
            if let cutoff = cutoffHz, cutoff > 0 {
                return String(localized: "⚠ PROBABLY LOSSY · \(shownNumber("%.1f", cutoff / 1000.0)) kHz")
            }
            return String(localized: "⚠ PROBABLY LOSSY")
        case .lossy:
            if let cutoff = cutoffHz, cutoff > 0 {
                return String(localized: "LOSSY") + shownNumber(" · %.1f kHz", cutoff / 1000.0)
            }
            return String(localized: "LOSSY")
        }
    }
}

// MARK: - Compact 24-Dimensional Sonic Feature Vector (96 bytes)

/// Compact L2-normalized 24-dimensional acoustic feature vector (96 bytes as `24 * Float32`)
/// extracted on-device via Apple Accelerate (`vDSP`) for fast cosine-similarity Sonic Radio.
///
/// Layout:
/// - `[0...11]`:  12 MFCCs (timbral envelope)
/// - `[12]`:      Spectral centroid (normalized to Nyquist)
/// - `[13]`:      Spectral rolloff 85% (normalized to Nyquist)
/// - `[14]`:      Spectral flatness (tonality vs noise)
/// - `[15]`:      Zero-crossing rate
/// - `[16]`:      Dynamic crest / DR proxy
/// - `[17]`:      Bass energy ratio (20–250 Hz)
/// - `[18]`:      Low-mid energy ratio (250–1000 Hz)
/// - `[19]`:      High-mid energy ratio (1000–4000 Hz)
/// - `[20]`:      Treble energy ratio (4000 Hz–Nyquist)
/// - `[21]`:      Spectral flux (percussive/transient activity)
/// - `[22]`:      Normalized RMS energy
/// - `[23]`:      Onset tempo estimate (normalized 60–180 BPM)
public struct SonicFeatureVector: Codable, Sendable, Hashable {
    public static let dimension: Int = 24
    public static let byteCount: Int = 24 * MemoryLayout<Float>.size // 96 bytes

    public let values: [Float]

    /// Creates an L2-normalized 24-dimensional unit vector from raw feature values.
    /// Non-finite inputs are clamped to 0; if the input norm is near zero, returns a zero vector.
    public init(rawValues: [Float]) {
        var padded = [Float](repeating: 0, count: Self.dimension)
        let copyCount = min(rawValues.count, Self.dimension)
        for i in 0..<copyCount {
            let v = rawValues[i]
            padded[i] = v.isFinite ? v : 0
        }
        var sumSq: Float = 0
        vDSP_svesq(padded, 1, &sumSq, vDSP_Length(Self.dimension))
        if sumSq > 1e-12 {
            var invNorm = 1.0 / sqrt(sumSq)
            var normalized = [Float](repeating: 0, count: Self.dimension)
            vDSP_vsmul(padded, 1, &invNorm, &normalized, 1, vDSP_Length(Self.dimension))
            self.values = normalized
        } else {
            self.values = padded
        }
    }

    /// Creates a feature vector directly from an already-normalized 24-element array.
    internal init(normalizedValues: [Float]) {
        precondition(normalizedValues.count == Self.dimension)
        self.values = normalizedValues
    }

    /// Decodes a compact 96-byte little-endian Float32 representation.
    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        var floats = [Float](repeating: 0, count: Self.dimension)
        bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            for i in 0..<Self.dimension {
                let bits = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                let val = Float(bitPattern: UInt32(littleEndian: bits))
                floats[i] = val.isFinite ? val : 0
            }
        }
        self.init(rawValues: floats)
    }

    /// Encodes the vector into exactly 96 little-endian bytes (`24 * Float32`).
    public func toBytes() -> Data {
        var data = Data(capacity: Self.byteCount)
        for value in values {
            var le = value.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// L2 Euclidean norm (1.0 for any non-zero feature vector).
    public var l2Norm: Float {
        var sumSq: Float = 0
        vDSP_svesq(values, 1, &sumSq, vDSP_Length(Self.dimension))
        return sqrt(sumSq)
    }

    /// Whether the vector contains non-zero acoustic information.
    public var isNonZero: Bool {
        l2Norm > 1e-5
    }

    /// Fast `vDSP_dotpr`-accelerated cosine similarity in `[-1, 1]` between two L2 unit vectors.
    public func cosineSimilarity(to other: SonicFeatureVector) -> Float {
        var dot: Float = 0
        vDSP_dotpr(self.values, 1, other.values, 1, &dot, vDSP_Length(Self.dimension))
        return max(-1.0, min(1.0, dot))
    }

    /// Computes the L2-normalized centroid (mean direction) of multiple sonic feature vectors.
    public static func centroid(of vectors: [SonicFeatureVector]) -> SonicFeatureVector? {
        guard !vectors.isEmpty else { return nil }
        var sum = [Float](repeating: 0, count: dimension)
        for vec in vectors {
            vDSP_vadd(sum, 1, vec.values, 1, &sum, 1, vDSP_Length(dimension))
        }
        let result = SonicFeatureVector(rawValues: sum)
        return result.isNonZero ? result : nil
    }
}
