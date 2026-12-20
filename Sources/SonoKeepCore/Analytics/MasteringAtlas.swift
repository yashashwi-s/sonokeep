import Foundation

// MARK: - Wave L1 Mastering Atlas (library-wide loudness-war chart, honest statistics)

/// One album dot on the Mastering Atlas.
public struct MasteringAtlasAlbumPoint: Codable, Sendable, Hashable, Identifiable {
    /// Canonical album key (`"<artist>|<album>"`, as produced by `AlbumGrouper`).
    public var albumKey: String
    public var title: String
    public var artist: String
    /// `originalYear ?? year`; `nil` when untagged (counted as measured, not plotted on the year axis).
    public var year: Int?
    /// Median track DR14 of the album.
    public var medianDR: Double
    /// Median track integrated loudness (LUFS) when ReplayGain data exists.
    public var medianLUFS: Double?
    /// Number of measured tracks behind the medians.
    public var trackCount: Int

    public var id: String { albumKey }

    public init(albumKey: String, title: String, artist: String, year: Int?, medianDR: Double, medianLUFS: Double? = nil, trackCount: Int) {
        self.albumKey = albumKey
        self.title = title
        self.artist = artist
        self.year = year
        self.medianDR = medianDR
        self.medianLUFS = medianLUFS
        self.trackCount = trackCount
    }
}

/// Per-year median hairline and interquartile band.
public struct MasteringAtlasYearBand: Codable, Sendable, Hashable, Identifiable {
    public var year: Int
    public var albumCount: Int
    public var medianDR: Double
    public var q1DR: Double
    public var q3DR: Double
    public var medianLUFS: Double?

    public var id: Int { year }

    public init(year: Int, albumCount: Int, medianDR: Double, q1DR: Double, q3DR: Double, medianLUFS: Double?) {
        self.year = year
        self.albumCount = albumCount
        self.medianDR = medianDR
        self.q1DR = q1DR
        self.q3DR = q3DR
        self.medianLUFS = medianLUFS
    }

    public var interquartileRange: Double { q3DR - q1DR }
}

/// Complete Atlas payload.
public struct MasteringAtlasSummary: Codable, Sendable, Hashable {
    /// Below this DR coverage the UI offers "Measure missing (n)".
    public static let measurementPromptCoverageThreshold: Double = 0.6

    public var points: [MasteringAtlasAlbumPoint]
    public var yearBands: [MasteringAtlasYearBand]
    public var measuredAlbumCount: Int
    public var totalAlbumCount: Int
    /// `measuredAlbumCount / totalAlbumCount` in `0...1`.
    public var coverageRatio: Double
    /// Online tracks without a DR measurement.
    public var missingTrackCount: Int

    public init(points: [MasteringAtlasAlbumPoint], yearBands: [MasteringAtlasYearBand], measuredAlbumCount: Int, totalAlbumCount: Int, coverageRatio: Double, missingTrackCount: Int) {
        self.points = points
        self.yearBands = yearBands
        self.measuredAlbumCount = measuredAlbumCount
        self.totalAlbumCount = totalAlbumCount
        self.coverageRatio = coverageRatio
        self.missingTrackCount = missingTrackCount
    }

    public static let empty = MasteringAtlasSummary(points: [], yearBands: [], measuredAlbumCount: 0, totalAlbumCount: 0, coverageRatio: 0, missingTrackCount: 0)

    public var shouldOfferMeasurement: Bool {
        missingTrackCount > 0 && coverageRatio < Self.measurementPromptCoverageThreshold
    }

    /// Plotted span of years, or `nil` when no point has a year.
    public var yearSpan: ClosedRange<Int>? {
        guard let lo = yearBands.first?.year, let hi = yearBands.last?.year else { return nil }
        return lo...hi
    }
}

/// Pure deterministic aggregator. Uses exact linear-interpolated quantiles (type 7) and no smoothing.
public enum MasteringAtlasBuilder {
    public static func build(points rawPoints: [MasteringAtlasAlbumPoint], totalAlbumCount: Int, missingTrackCount: Int) -> MasteringAtlasSummary {
        let valid = rawPoints.filter { $0.medianDR.isFinite && $0.medianDR > 0 && $0.trackCount > 0 }
        let points = valid.sorted { lhs, rhs in
            let ly = lhs.year ?? Int.max
            let ry = rhs.year ?? Int.max
            if ly != ry { return ly < ry }
            if lhs.artist != rhs.artist { return lhs.artist < rhs.artist }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.albumKey < rhs.albumKey
        }

        var byYear: [Int: [MasteringAtlasAlbumPoint]] = [:]
        for point in points {
            guard let year = point.year, year > 0 else { continue }
            byYear[year, default: []].append(point)
        }

        let bands: [MasteringAtlasYearBand] = byYear.keys.sorted().compactMap { year in
            let group = byYear[year] ?? []
            let drs = group.map(\.medianDR).sorted()
            guard let median = quantile(sorted: drs, 0.5),
                  let q1 = quantile(sorted: drs, 0.25),
                  let q3 = quantile(sorted: drs, 0.75) else { return nil }
            let lufs = group.compactMap(\.medianLUFS).filter(\.isFinite).sorted()
            return MasteringAtlasYearBand(
                year: year,
                albumCount: group.count,
                medianDR: median,
                q1DR: q1,
                q3DR: q3,
                medianLUFS: quantile(sorted: lufs, 0.5)
            )
        }

        let measured = points.count
        let total = max(totalAlbumCount, measured)
        return MasteringAtlasSummary(
            points: points,
            yearBands: bands,
            measuredAlbumCount: measured,
            totalAlbumCount: total,
            coverageRatio: total > 0 ? min(1.0, Double(measured) / Double(total)) : 0,
            missingTrackCount: max(0, missingTrackCount)
        )
    }

    /// Linear-interpolated quantile of an ascending array (`h = (n − 1)·p`), or `nil` when empty.
    public static func quantile(sorted values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        guard values.count > 1 else { return values[0] }
        let clamped = min(1, max(0, p))
        let h = Double(values.count - 1) * clamped
        let lo = Int(h.rounded(.down))
        let hi = min(values.count - 1, lo + 1)
        let fraction = h - Double(lo)
        return values[lo] + (values[hi] - values[lo]) * fraction
    }

    /// Median of an unsorted array.
    public static func median(_ values: [Double]) -> Double? {
        quantile(sorted: values.filter(\.isFinite).sorted(), 0.5)
    }

    /// Integrated loudness implied by a ReplayGain 2.0 track gain (`−18 LUFS` reference).
    public static func lufs(fromReplayGainDb gainDb: Double) -> Double {
        -18.0 - gainDb
    }
}
