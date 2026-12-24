import Foundation
import SonoKeepCore

// MARK: - Quality-Aware Duplicate Ranking Models

/// Detailed per-axis score breakdown explaining why a duplicate copy ranked where it did.
public struct QualityScoreBreakdown: Codable, Sendable, Hashable {
    public let integrityScore: Double
    public let formatScore: Double
    public let resolutionOrBitrateScore: Double
    public let dynamicRangeScore: Double
    public let tagCompletenessScore: Double
    public let artworkScore: Double
    public let engagementScore: Double
    public let healthPenalty: Double

    public var totalScore: Double {
        let raw = integrityScore
            + formatScore
            + resolutionOrBitrateScore
            + dynamicRangeScore
            + tagCompletenessScore
            + artworkScore
            + engagementScore
            + healthPenalty
        return (raw * 100.0).rounded() / 100.0
    }

    public init(
        integrityScore: Double,
        formatScore: Double,
        resolutionOrBitrateScore: Double,
        dynamicRangeScore: Double,
        tagCompletenessScore: Double,
        artworkScore: Double,
        engagementScore: Double,
        healthPenalty: Double
    ) {
        self.integrityScore = integrityScore
        self.formatScore = formatScore
        self.resolutionOrBitrateScore = resolutionOrBitrateScore
        self.dynamicRangeScore = dynamicRangeScore
        self.tagCompletenessScore = tagCompletenessScore
        self.artworkScore = artworkScore
        self.engagementScore = engagementScore
        self.healthPenalty = healthPenalty
    }
}

/// Ranked evaluation of a single track copy within a duplicate cluster.
public struct RankedDuplicateCopy: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let rank: Int
    public let isRecommendedKeep: Bool
    public let totalScore: Double
    public let verdict: SpectralVerdict
    public let breakdown: QualityScoreBreakdown
    /// Plain-language quality strengths and facts for this copy (e.g. `"Genuine lossless (FLAC 16/44.1)"`, `"Dynamic master (DR 12)"`).
    public let qualityReasons: [String]
    /// Actionable quality warnings for this copy (e.g. `"Flagged as fake lossless (lossy transcode)"`, `"Heavily compressed master (DR 5)"`).
    public let warnings: [String]

    public init(
        trackID: UUID,
        rank: Int,
        isRecommendedKeep: Bool,
        totalScore: Double,
        verdict: SpectralVerdict,
        breakdown: QualityScoreBreakdown,
        qualityReasons: [String],
        warnings: [String]
    ) {
        self.trackID = trackID
        self.rank = rank
        self.isRecommendedKeep = isRecommendedKeep
        self.totalScore = totalScore
        self.verdict = verdict
        self.breakdown = breakdown
        self.qualityReasons = qualityReasons
        self.warnings = warnings
    }
}

/// Quality-ranked duplicate group with an explicit recommended keep track and per-copy reasoning.
public struct RankedDuplicateGroup: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let recommendedKeepTrackID: UUID
    public let rankedCopies: [RankedDuplicateCopy]
    /// Concise comparison explaining the keep decision (e.g. `"Keep: genuine lossless (DR 12). Copy 2 is flagged as fake lossless."`).
    public let summaryReason: String

    public init(
        id: UUID = UUID(),
        recommendedKeepTrackID: UUID,
        rankedCopies: [RankedDuplicateCopy],
        summaryReason: String
    ) {
        self.id = id
        self.recommendedKeepTrackID = recommendedKeepTrackID
        self.rankedCopies = rankedCopies
        self.summaryReason = summaryReason
    }

    public func copy(for trackID: UUID) -> RankedDuplicateCopy? {
        rankedCopies.first(where: { $0.trackID == trackID })
    }
}

// MARK: - Quality-Aware Duplicate Ranker

/// Ranks duplicate track copies across spectral integrity (`SpectralVerdict`), format (lossless > lossy),
/// real sample rate & bit depth, bitrate, DR14 dynamic range score, tag completeness, artwork resolution,
/// and play stats.
///
/// Guarantees:
/// - Genuine lossless / hi-res copies always outrank `fakeLossless`, `fakeHiRes`, and `upsampled44to48`.
/// - A fake hi-res or upsampled 24/96 copy never outranks a genuine 16/44.1 lossless copy.
/// - Among equivalent genuine lossless copies, higher DR14 dynamic range masters outrank brickwalled copies.
public enum DuplicateQualityRanker {

    /// Ranks an existing `DuplicateGroup` by looking up member tracks and optional spectral verdicts.
    public static func rank(
        group: DuplicateGroup,
        tracksByID: [UUID: Track],
        verdictsByTrackID: [UUID: SpectralVerdict] = [:]
    ) -> RankedDuplicateGroup? {
        let members = group.trackIDs.compactMap { tracksByID[$0] }
        guard !members.isEmpty else { return nil }
        return rank(tracks: members, verdictsByTrackID: verdictsByTrackID, groupID: group.id)
    }

    private struct EvaluatedCopy {
        let track: Track
        let verdict: SpectralVerdict
        let breakdown: QualityScoreBreakdown
        let reasons: [String]
        let warnings: [String]
    }

    /// Ranks a list of duplicate `Track` copies and selects the single best copy to keep.
    public static func rank(
        tracks: [Track],
        verdictsByTrackID: [UUID: SpectralVerdict] = [:],
        groupID: UUID = UUID()
    ) -> RankedDuplicateGroup? {
        guard !tracks.isEmpty else { return nil }

        let evaluated: [EvaluatedCopy] = tracks.map { track in
            let verdict = resolveVerdict(for: track, explicit: verdictsByTrackID[track.id])
            let (breakdown, reasons, warnings) = evaluate(track: track, verdict: verdict)
            return EvaluatedCopy(
                track: track,
                verdict: verdict,
                breakdown: breakdown,
                reasons: reasons,
                warnings: warnings
            )
        }

        // Opus §8 / P0-14: strict lexicographic comparison by tier so a fake hi-res
        // or upsampled copy can NEVER outrank a genuine verified lossless copy.
        let sorted = evaluated.sorted { lhs, rhs in
            // A copy that cannot be played, or cannot be reached right now, is never the one to keep.
            if lhs.track.isCorrupt != rhs.track.isCorrupt { return !lhs.track.isCorrupt }
            if lhs.track.isOffline != rhs.track.isOffline { return !lhs.track.isOffline }
            let lTier = integrityTierRank(verdict: lhs.verdict, track: lhs.track)
            let rTier = integrityTierRank(verdict: rhs.verdict, track: rhs.track)
            if lTier != rTier { return lTier > rTier }

            let lLossless = lhs.track.isLosslessSource && lhs.verdict != .fakeLossless
            let rLossless = rhs.track.isLosslessSource && rhs.verdict != .fakeLossless
            if lLossless != rLossless { return lLossless && !rLossless }

            let lRes = realResolutionScore(track: lhs.track, verdict: lhs.verdict)
            let rRes = realResolutionScore(track: rhs.track, verdict: rhs.verdict)
            if lRes != rRes { return lRes > rRes }

            let lDR = lhs.track.dynamicRangeDR ?? 0
            let rDR = rhs.track.dynamicRangeDR ?? 0
            if lDR != rDR { return lDR > rDR }

            if lhs.breakdown.tagCompletenessScore != rhs.breakdown.tagCompletenessScore {
                return lhs.breakdown.tagCompletenessScore > rhs.breakdown.tagCompletenessScore
            }

            if lhs.breakdown.artworkScore != rhs.breakdown.artworkScore {
                return lhs.breakdown.artworkScore > rhs.breakdown.artworkScore
            }

            if lhs.breakdown.engagementScore != rhs.breakdown.engagementScore {
                return lhs.breakdown.engagementScore > rhs.breakdown.engagementScore
            }

            if lhs.track.fileSize != rhs.track.fileSize {
                return lhs.track.fileSize > rhs.track.fileSize
            }
            return lhs.track.id.uuidString < rhs.track.id.uuidString
        }

        let keep = sorted[0]
        let rankedCopies: [RankedDuplicateCopy] = sorted.enumerated().map { idx, item in
            RankedDuplicateCopy(
                trackID: item.track.id,
                rank: idx + 1,
                isRecommendedKeep: idx == 0,
                totalScore: item.breakdown.totalScore,
                verdict: item.verdict,
                breakdown: item.breakdown,
                qualityReasons: item.reasons,
                warnings: item.warnings
            )
        }

        let summary = buildSummaryReason(keep: keep, others: Array(sorted.dropFirst()))
        return RankedDuplicateGroup(
            id: groupID,
            recommendedKeepTrackID: keep.track.id,
            rankedCopies: rankedCopies,
            summaryReason: summary
        )
    }

    /// Strict integrity tier (higher is better):
    /// verifiedHiRes/verifiedLossless > unscanned/inconclusive lossless > upsampled/fakeHiRes > lossy > fakeLossless.
    private static func integrityTierRank(verdict: SpectralVerdict, track: Track) -> Int {
        let isLosslessContainer = track.isLosslessSource
        switch verdict {
        case .verifiedHiRes, .verifiedLossless:
            return 5
        case .unscanned, .inconclusive:
            return isLosslessContainer ? 4 : 2
        case .upsampled44to48, .fakeHiRes:
            return 3
        case .lossy:
            return 2
        case .fakeLossless:
            return 1
        }
    }

    /// Real effective resolution score: caps upsampled/fakeHiRes to its true source rate
    /// (44.1 kHz / 16-bit) so inflated container headers never outrank genuine audio.
    private static func realResolutionScore(track: Track, verdict: SpectralVerdict) -> Int64 {
        let isLosslessContainer = track.isLosslessSource
        if !isLosslessContainer || verdict == .lossy || verdict == .fakeLossless {
            return Int64(max(0, track.bitrateKbps))
        }
        if verdict == .upsampled44to48 || verdict == .fakeHiRes {
            let realSR = min(44_100, Int((track.effectiveCutoffHz ?? 22_050) * 2.0))
            return Int64(max(8_000, realSR)) * 16
        }
        let sr = Int64(max(8_000, track.sampleRate))
        let bd = Int64(max(16, track.bitDepth))
        return sr * bd
    }

    /// Evaluates a single track copy and returns its structured score breakdown, strengths, and warnings.
    public static func evaluate(
        track: Track,
        verdict explicitVerdict: SpectralVerdict? = nil
    ) -> (breakdown: QualityScoreBreakdown, reasons: [String], warnings: [String]) {
        let verdict = resolveVerdict(for: track, explicit: explicitVerdict)
        let isLosslessContainer = track.isLosslessSource

        var reasons: [String] = []
        var warnings: [String] = []

        // 1. Spectral Integrity Score (strictly dominates fake vs genuine decisions)
        let integrityScore: Double
        switch verdict {
        case .verifiedHiRes:
            integrityScore = 55.0
            reasons.append(String(localized: "Hi-res content found (\(formatResolution(track)))"))
        case .verifiedLossless:
            integrityScore = 50.0
            reasons.append(String(localized: "No sign of lossy encoding (\(formatResolution(track)))"))
        case .unscanned:
            integrityScore = isLosslessContainer ? 42.0 : 0.0
            if isLosslessContainer {
                reasons.append(String(localized: "Lossless container (\(track.format.displayName), spectral check pending)"))
            }
        case .inconclusive:
            integrityScore = isLosslessContainer ? 40.0 : 0.0
            if isLosslessContainer {
                reasons.append(String(localized: "Lossless container (\(track.format.displayName), spectrum inconclusive)"))
            }
        case .upsampled44to48:
            integrityScore = 16.0
            if let cut = track.effectiveCutoffHz, cut > 0 {
                let cutStr = String(format: "%.1f kHz", cut / 1000.0)
                warnings.append(String(localized: "Probably upsampled from 44.1 kHz (the sound stops at \(cutStr))"))
            } else {
                warnings.append(String(localized: "Probably upsampled from 44.1 kHz (the sound stops below 22.05 kHz)"))
            }
        case .fakeHiRes:
            integrityScore = 14.0
            warnings.append(String(localized: "Probably upsampled: the sound stops at the limit of a CD"))
        case .fakeLossless:
            integrityScore = -25.0
            warnings.append(String(localized: "Probably a lossy file saved as \(track.format.displayName)"))
        case .lossy:
            integrityScore = 0.0
            if track.bitrateKbps > 0 {
                reasons.append(String(localized: "Lossy \(track.format.displayName) at \(track.bitrateKbps) kbps"))
            } else {
                reasons.append(String(localized: "Lossy \(track.format.displayName)"))
            }
        }

        // 2. Format Score (Lossless > Lossy; modern transparent lossy codecs get a modest boost)
        let formatScore: Double
        if isLosslessContainer {
            if verdict == .fakeLossless {
                // Bloated container over lossy audio receives no lossless format advantage
                formatScore = 0.0
            } else {
                formatScore = 20.0
            }
        } else {
            switch track.format {
            case .opus: formatScore = 5.0
            case .aac: formatScore = 4.0
            case .ogg: formatScore = 3.0
            case .mp3: formatScore = 2.0
            case .wma: formatScore = 1.0
            default: formatScore = 0.0
            }
        }

        // 3. Real Resolution / Bitrate Score (up to +16)
        let resolutionOrBitrateScore: Double
        if isLosslessContainer {
            if verdict == .fakeLossless {
                resolutionOrBitrateScore = 0.0
            } else if verdict == .fakeHiRes || verdict == .upsampled44to48 {
                // Cap effective resolution credit to CD quality (44.1kHz / 16-bit) so fake hi-res never gains from inflated headers
                let effSR = min(Double(track.sampleRate), 44_100.0)
                let effBD = min(Double(track.bitDepth), 16.0)
                resolutionOrBitrateScore = (effSR / 192_000.0) * 8.0 + (effBD / 24.0) * 6.0
            } else if track.format.isDSD {
                resolutionOrBitrateScore = 15.0
                reasons.append(String(localized: "Native \(track.formatBadge)"))
            } else {
                let srPts = min(9.0, (Double(max(0, track.sampleRate)) / 192_000.0) * 9.0)
                let bdPts = min(7.0, (Double(max(0, track.bitDepth)) / 24.0) * 7.0)
                resolutionOrBitrateScore = srPts + bdPts
                if track.sampleRate >= 88_200 || track.bitDepth >= 24 {
                    if verdict != .verifiedHiRes && verdict != .verifiedLossless {
                        reasons.append(String(localized: "High-resolution PCM (\(formatResolution(track)))"))
                    } else {
                        reasons.append(String(localized: "High-resolution PCM"))
                    }
                }
            }
        } else {
            let br = Double(max(0, track.bitrateKbps))
            resolutionOrBitrateScore = min(14.0, (br / 320.0) * 14.0)
            // Opus and AAC need fewer bits than MP3 for the same sound.
            let enough: Double = track.format == .opus ? 96 : track.format == .aac || track.format == .ogg ? 128 : 192
            if br > 0 && br < enough {
                warnings.append(String(localized: "Low lossy bitrate (\(track.bitrateKbps) kbps)"))
            }
        }

        // 4. Dynamic Range (DR14) Score (decisive tie-breaker among equal-integrity copies: -6 to +16)
        let dynamicRangeScore: Double
        if let dr = track.dynamicRangeDR, dr > 0 {
            let clamped = max(0.0, min(1.0, Double(dr - 4) / 10.0))
            if dr <= 6 {
                dynamicRangeScore = clamped * 16.0 - 6.0
                warnings.append(String(localized: "Heavily compressed / brickwalled master (DR \(dr))"))
            } else if dr >= 11 {
                dynamicRangeScore = clamped * 16.0
                reasons.append(String(localized: "Dynamic master (DR \(dr))"))
            } else {
                dynamicRangeScore = clamped * 16.0
                reasons.append(String(localized: "Dynamic range DR \(dr)"))
            }
        } else {
            dynamicRangeScore = 0.0
        }

        // 5. Tag Completeness (up to +8)
        var tagPts = 0.0
        var missingCount = 0
        if !track.title.isEmpty { tagPts += 1.2 } else { missingCount += 1 }
        if !track.artists.isEmpty { tagPts += 1.2 } else { missingCount += 1 }
        if !track.album.isEmpty { tagPts += 1.2 } else { missingCount += 1 }
        if !track.albumArtists.isEmpty { tagPts += 0.8 }
        if !track.genres.isEmpty { tagPts += 0.8 }
        if track.year != nil { tagPts += 0.8 }
        if track.trackNumber != nil { tagPts += 0.8 }
        if track.replayGainTrackDb != nil { tagPts += 0.4 }
        if track.hasLyrics { tagPts += 0.4 }
        if track.musicBrainzRecordingID != nil || track.isrc != nil { tagPts += 0.4 }
        let tagCompletenessScore = min(8.0, tagPts)
        if tagCompletenessScore >= 6.8 {
            reasons.append(String(localized: "Complete metadata tags"))
        } else if missingCount > 0 {
            warnings.append(String(localized: "Missing \(countText(missingCount, "core tag"))"))
        }

        // 6. Artwork Resolution (up to +6)
        let artworkScore: Double
        if track.hasFrontCover || track.artworkWidth > 0 {
            let maxDim = max(track.artworkWidth, track.artworkHeight)
            if maxDim >= 1000 {
                artworkScore = 6.0
                reasons.append(String(localized: "High-res artwork (\(String(maxDim))px)"))
            } else if maxDim >= 500 {
                artworkScore = 4.0
            } else if maxDim > 0 {
                artworkScore = 2.0
            } else {
                artworkScore = 3.0
            }
        } else {
            artworkScore = 0.0
        }

        // 7. User Engagement (rating & play count, up to +5)
        let ratingPts = Double(max(0, min(100, track.rating))) / 100.0 * 3.0
        let playPts = min(2.0, log1p(Double(max(0, track.playCount))) / log1p(50.0) * 2.0)
        let engagementScore = ratingPts + playPts

        // 8. File Health Penalties
        var healthPenalty = 0.0
        if track.isCorrupt {
            healthPenalty -= 80.0
            warnings.append(track.corruptionReason.map { String(localized: "Corrupt audio file (\($0))") }
                ?? String(localized: "Corrupt audio file"))
        }
        if track.isOffline {
            healthPenalty -= 15.0
            warnings.append(String(localized: "File currently offline"))
        }

        let breakdown = QualityScoreBreakdown(
            integrityScore: integrityScore,
            formatScore: formatScore,
            resolutionOrBitrateScore: resolutionOrBitrateScore,
            dynamicRangeScore: dynamicRangeScore,
            tagCompletenessScore: tagCompletenessScore,
            artworkScore: artworkScore,
            engagementScore: engagementScore,
            healthPenalty: healthPenalty
        )

        return (breakdown, reasons, warnings)
    }

    // MARK: - Helpers

    private static func resolveVerdict(for track: Track, explicit: SpectralVerdict?) -> SpectralVerdict {
        if let explicit, explicit != .unscanned {
            return explicit
        }
        if let raw = track.spectralVerdict, let persisted = SpectralVerdict(rawValue: raw), persisted != .unscanned {
            return persisted
        }
        if !track.isLosslessSource {
            return .lossy
        }
        return .unscanned
    }

    private static func formatResolution(_ track: Track) -> String {
        if track.format.isDSD {
            return track.formatBadge
        }
        let khz = track.sampleRate % 1000 == 0
            ? "\(track.sampleRate / 1000) kHz"
            : String(format: "%.1f kHz", Double(track.sampleRate) / 1000.0)
        if track.bitDepth > 0 {
            return "\(track.format.displayName) \(track.bitDepth)-bit/\(khz)"
        }
        return "\(track.format.displayName) \(khz)"
    }

    private static func buildSummaryReason(
        keep: EvaluatedCopy,
        others: [EvaluatedCopy]
    ) -> String {
        let maxOtherDR = others.compactMap { $0.track.dynamicRangeDR }.max() ?? 0
        let keepDR = keep.track.dynamicRangeDR ?? 0
        let filteredKeepReasons = keep.reasons.filter { reason in
            if reason == String(localized: "Dynamic master (DR \(keepDR))") && maxOtherDR > keepDR {
                return false
            }
            return true
        }
        let keepParts = filteredKeepReasons.prefix(2)
        var summary = keepParts.isEmpty
            ? String(localized: "Keep: \(keep.track.formatBadge).")
            : String(localized: "Keep: \(keepParts.joined(separator: ", ")).")

        if let firstOther = others.first {
            if let primaryWarning = firstOther.warnings.first {
                summary += String(localized: " Copy 2: \(primaryWarning.prefix(1).lowercased() + primaryWarning.dropFirst()).")
            } else if let keepDR = keep.track.dynamicRangeDR,
                      let otherDR = firstOther.track.dynamicRangeDR,
                      keepDR > otherDR {
                summary += String(localized: " Higher dynamic range (DR \(keepDR) vs DR \(otherDR)).")
            } else if keep.track.isLosslessSource &&
                      !firstOther.track.isLosslessSource {
                summary += String(localized: " Lossless copy preferred over lossy \(firstOther.track.format.displayName).")
            }
        }
        return summary
    }
}
