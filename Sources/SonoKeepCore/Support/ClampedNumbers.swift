import Foundation

public extension FixedWidthInteger {
    /// The nearest number this type can hold, and 0 for "not a number".
    ///
    /// The plain initialisers stop the app when the value does not fit. Numbers that come from tags, playlists,
    /// other apps or typed text can be anything ("nan", "inf", "1e99"), so convert them with this one.
    @inlinable
    init<Value: BinaryFloatingPoint>(clamped value: Value) {
        if let exact = Self(exactly: value.rounded(.towardZero)) {
            self = exact
        } else if value.isNaN {
            self = 0
        } else {
            self = value < 0 ? .min : .max
        }
    }
}

public extension Track {
    /// Longest length that is believable for one file. Anything above it comes from a damaged header.
    private static var longestBelievableSeconds: Double { 366 * 24 * 60 * 60 }

    static func believableSeconds(_ value: Double?) -> Double? {
        value.flatMap { $0 >= 0 && $0 <= longestBelievableSeconds ? $0 : nil }
    }

    /// Removes numbers no real song has, such as a length of a million years or a play count that no tag can store.
    /// A damaged file would otherwise carry them into the library, where adding to them or saving them stops the app.
    mutating func removeImpossibleNumbers() {
        func whole(_ value: Int, upTo limit: Int) -> Int { value >= 0 && value <= limit ? value : 0 }
        func optional(_ value: Int?, upTo limit: Int) -> Int? {
            value.flatMap { $0 >= 0 && $0 <= limit ? $0 : nil }
        }
        func within(_ range: ClosedRange<Double>, _ value: Double?) -> Double? {
            value.flatMap { range.contains($0) ? $0 : nil }
        }
        durationSeconds = Self.believableSeconds(durationSeconds) ?? 0
        sampleRate = whole(sampleRate, upTo: 100_000_000)
        bitDepth = whole(bitDepth, upTo: 64)
        channels = whole(channels, upTo: 1_024)
        bitrateKbps = whole(bitrateKbps, upTo: 10_000_000)
        fileSize = fileSize >= 0 && fileSize <= 1 << 50 ? fileSize : 0

        cueStartSeconds = Self.believableSeconds(cueStartSeconds)
        cueEndSeconds = Self.believableSeconds(cueEndSeconds)
        resumePositionSeconds = Self.believableSeconds(resumePositionSeconds)

        replayGainTrackDb = within(-60...60, replayGainTrackDb)
        replayGainAlbumDb = within(-60...60, replayGainAlbumDb)
        replayGainTrackPeak = replayGainTrackPeak.flatMap { $0 > 0 && $0 <= 16 ? $0 : nil }
        replayGainAlbumPeak = replayGainAlbumPeak.flatMap { $0 > 0 && $0 <= 16 ? $0 : nil }

        rating = min(100, max(0, rating))
        playCount = min(Int(Int32.max), max(0, playCount))
        skipCount = min(Int(Int32.max), max(0, skipCount))
        playCountSyncedBaseline = min(Int(Int32.max), max(0, playCountSyncedBaseline))
        artworkWidth = whole(artworkWidth, upTo: 1_000_000)
        artworkHeight = whole(artworkHeight, upTo: 1_000_000)
        year = year.flatMap { (1000...2100).contains($0) ? $0 : nil }
        originalYear = originalYear.flatMap { (1000...2100).contains($0) ? $0 : nil }
        bpm = bpm.flatMap { (1...999).contains($0) ? $0 : nil }
        dynamicRangeDR = optional(dynamicRangeDR, upTo: 1_000)
        trackNumber = trackNumber.flatMap { (1...9_999).contains($0) ? $0 : nil }
        trackTotal = trackTotal.flatMap { (1...9_999).contains($0) ? $0 : nil }
        discNumber = discNumber.flatMap { (1...999).contains($0) ? $0 : nil }
        discTotal = discTotal.flatMap { (1...999).contains($0) ? $0 : nil }
        movementNumber = movementNumber.flatMap { (1...999).contains($0) ? $0 : nil }
        movementTotal = movementTotal.flatMap { (1...999).contains($0) ? $0 : nil }
    }
}
