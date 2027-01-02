import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import os
import SonoKeepCore

// MARK: - Binary Reader & Writer

internal struct BinaryReader {
    let data: Data
    private(set) var offset: Int

    init(data: Data, offset: Int = 0) {
        self.data = data
        self.offset = offset
    }

    var count: Int { data.count }
    var remaining: Int { max(0, data.count - offset) }
    var isAtEnd: Bool { offset >= data.count }

    mutating func seek(to newOffset: Int) throws {
        guard newOffset >= 0 && newOffset <= data.count else {
            throw SonoKeepError.tagParseFailure("Seek out of bounds: \(newOffset) (size \(data.count))")
        }
        offset = newOffset
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0 && offset >= 0 && offset <= data.count && count <= data.count - offset else {
            throw SonoKeepError.tagParseFailure("Skip out of bounds: \(count) at offset \(offset)")
        }
        offset += count
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0 && offset >= 0 && offset <= data.count && count <= data.count - offset else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading \(count) bytes at offset \(offset)")
        }
        let start = data.startIndex + offset
        let slice = data[start ..< (start + count)]
        offset += count
        return Data(slice)
    }

    mutating func readUInt8() throws -> UInt8 {
        guard offset + 1 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt8 at \(offset)")
        }
        let val = data[data.startIndex + offset]
        offset += 1
        return val
    }

    mutating func readUInt16BE() throws -> UInt16 {
        guard offset + 2 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt16BE at \(offset)")
        }
        let i = data.startIndex + offset
        let val = (UInt16(data[i]) << 8) | UInt16(data[i + 1])
        offset += 2
        return val
    }

    mutating func readUInt16LE() throws -> UInt16 {
        guard offset + 2 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt16LE at \(offset)")
        }
        let i = data.startIndex + offset
        let val = UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
        offset += 2
        return val
    }

    mutating func readUInt24BE() throws -> UInt32 {
        guard offset + 3 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt24BE at \(offset)")
        }
        let i = data.startIndex + offset
        let val = (UInt32(data[i]) << 16) | (UInt32(data[i + 1]) << 8) | UInt32(data[i + 2])
        offset += 3
        return val
    }

    mutating func readUInt32BE() throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt32BE at \(offset)")
        }
        let i = data.startIndex + offset
        let val = (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
        offset += 4
        return val
    }

    mutating func readUInt32LE() throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw SonoKeepError.tagParseFailure("Unexpected EOF reading UInt32LE at \(offset)")
        }
        let i = data.startIndex + offset
        let val = UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
        offset += 4
        return val
    }

    mutating func readUInt64BE() throws -> UInt64 {
        let hi = UInt64(try readUInt32BE())
        let lo = UInt64(try readUInt32BE())
        return (hi << 32) | lo
    }

    mutating func readUInt64LE() throws -> UInt64 {
        let lo = UInt64(try readUInt32LE())
        let hi = UInt64(try readUInt32LE())
        return (hi << 32) | lo
    }

    mutating func readSyncsafe32() throws -> UInt32 {
        let raw = try readUInt32BE()
        return ((raw & 0x7F000000) >> 3)
            | ((raw & 0x007F0000) >> 2)
            | ((raw & 0x00007F00) >> 1)
            | (raw & 0x0000007F)
    }

    mutating func readASCII(_ count: Int) throws -> String {
        let bytes = try readBytes(count)
        return String(decoding: bytes, as: UTF8.self)
    }
}

internal enum BinaryEncode {
    static func uint16BE(_ v: UInt16) -> Data {
        Data([UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }

    static func uint16LE(_ v: UInt16) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }

    static func uint24BE(_ v: UInt32) -> Data {
        Data([UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }

    static func uint32BE(_ v: UInt32) -> Data {
        Data([
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ])
    }

    static func uint32LE(_ v: UInt32) -> Data {
        Data([
            UInt8(v & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 24) & 0xFF)
        ])
    }

    static func uint64BE(_ v: UInt64) -> Data {
        var d = Data(capacity: 8)
        for shift in stride(from: 56, through: 0, by: -8) {
            d.append(UInt8((v >> shift) & 0xFF))
        }
        return d
    }

    static func uint64LE(_ v: UInt64) -> Data {
        var d = Data(capacity: 8)
        for shift in stride(from: 0, through: 56, by: 8) {
            d.append(UInt8((v >> shift) & 0xFF))
        }
        return d
    }

    static func syncsafe32(_ v: UInt32) -> Data {
        Data([
            UInt8((v >> 21) & 0x7F),
            UInt8((v >> 14) & 0x7F),
            UInt8((v >> 7) & 0x7F),
            UInt8(v & 0x7F)
        ])
    }
}

// MARK: - Image Inspection & SHA-256

internal enum ImageInspectHelper {
    static func dimensionsAndMime(for data: Data, fallbackMime: String = "image/jpeg") -> (width: Int, height: Int, mime: String) {
        let detectedMime = detectMimeType(data) ?? fallbackMime
        if let known = rememberedFacts(of: data) { return (known.width, known.height, detectedMime) }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return (0, 0, detectedMime)
        }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (width, height, detectedMime)
    }

    static func detectMimeType(_ data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return "image/jpeg" }
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return "image/png" }
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return "image/gif" }
        if data.count >= 12 && b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 {
            let webp = String(decoding: data[(data.startIndex + 8)..<(data.startIndex + 12)], as: UTF8.self)
            if webp == "WEBP" { return "image/webp" }
        }
        if b0 == 0x42 && b1 == 0x4D { return "image/bmp" }
        return nil
    }

    static func sha256Hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: data).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    /// Size and checksum of a picture.
    struct Facts: Equatable {
        var width: Int
        var height: Int
        var sha256: String
    }

    private static let recentPictures = OSAllocatedUnfairLock(initialState: [(picture: Data, facts: Facts)]())

    /// Every song of an album holds the same cover, which can have several megabytes. Seeing that it is the same one takes
    /// a fraction of the time of measuring it again, so the last two pictures are remembered.
    static func facts(of picture: Data) -> Facts {
        if let known = rememberedFacts(of: picture) { return known }
        let size = dimensionsAndMime(for: picture)
        let facts = Facts(width: size.width, height: size.height, sha256: sha256Hex(picture))
        if picture.count <= 16 * 1024 * 1024 {
            recentPictures.withLock { $0 = [(picture, facts)] + $0.prefix(1) }
        }
        return facts
    }

    private static func rememberedFacts(of picture: Data) -> Facts? {
        recentPictures.withLock { $0 }.first { $0.picture == picture }?.facts
    }

    static func applyArtworkSummary(artworks: [EmbeddedArtwork], to track: inout Track) {
        track.hasFrontCover = artworks.contains { $0.kind == .frontCover }
        track.hasBackCover = artworks.contains { $0.kind == .backCover }
        track.hasBooklet = artworks.contains { $0.kind == .booklet }

        if let primary = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first {
            let info = facts(of: primary.data)
            track.artworkWidth = primary.width > 0 ? primary.width : info.width
            track.artworkHeight = primary.height > 0 ? primary.height : info.height
            track.artworkHash = info.sha256
            if !track.hasFrontCover && artworks.count == 1 && primary.kind == .other {
                track.hasFrontCover = true
            }
        } else {
            track.artworkWidth = 0
            track.artworkHeight = 0
            track.artworkHash = nil
        }
    }
}

// MARK: - String & Number Parsing Helpers

internal enum TagParseHelpers {
    /// A play or skip count as a tag states it, or nil when no song can have it. Some taggers leave random bytes
    /// where the count belongs, which read as billions of plays and would lead every list of most played songs.
    static func believableCount(_ count: Int?) -> Int? {
        guard let count, (0...1_000_000).contains(count) else { return nil }
        return count
    }

    static func believableTrackNumber(_ n: Int?) -> Int? {
        guard let n, (1...9_999).contains(n) else { return nil }
        return n
    }

    static func believableDiscOrMovementNumber(_ n: Int?) -> Int? {
        guard let n, (1...999).contains(n) else { return nil }
        return n
    }

    /// A believable tempo in beats per minute (1...999), or nil when zero, negative, non-finite, or >= 1000.
    /// Above 999 BPM (~16.7 Hz) pulses cross the pitch-fusion threshold and cease to be a musical beat.
    static func believableBPM(_ raw: String) -> Int? {
        guard let d = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite else { return nil }
        return believableBPM(Int(clamped: d.rounded()))
    }

    static func believableBPM(_ bpm: Int?) -> Int? {
        guard let bpm, (1...999).contains(bpm) else { return nil }
        return bpm
    }

    static func parsePair(_ raw: String) -> (Int?, Int?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }
        // "/12" is a total without a number.
        let parts = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let first = parts.first.flatMap { Int($0) }
        let second = parts.count > 1 ? Int(parts[1]) : nil
        return (first, second)
    }

    static func parseTrackPair(_ raw: String) -> (Int?, Int?) {
        let (n, total) = parsePair(raw)
        return (believableTrackNumber(n), believableTrackNumber(total))
    }

    static func parseDiscOrMovementPair(_ raw: String) -> (Int?, Int?) {
        let (n, total) = parsePair(raw)
        return (believableDiscOrMovementNumber(n), believableDiscOrMovementNumber(total))
    }

    /// True for track/disc values with text but no number the app can show, such as vinyl-style "A1".
    static func isUnreadableNumber(_ raw: String) -> Bool {
        let (number, total) = parsePair(raw)
        return number == nil && total == nil
            && !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Parses a believable four-digit year (1000...2100) from a year or date string such as "1685", "1999-05-14",
    /// or "20240512". Rejects non-date digit runs like "2999999" and impossible years like "0000" or "2999".
    static func parseYear(from raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count >= 4, bytes[0...3].allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        if bytes.count >= 5 && (0x30...0x39).contains(bytes[4]) {
            guard bytes.count == 8,
                  bytes[4...7].allSatisfy({ (0x30...0x39).contains($0) }),
                  let month = Int(String(bytes: bytes[4...5], encoding: .ascii) ?? ""),
                  let day = Int(String(bytes: bytes[6...7], encoding: .ascii) ?? ""),
                  (1...12).contains(month), (1...31).contains(day) else {
                return nil
            }
        }
        guard let y = Int(String(bytes: bytes[0...3], encoding: .ascii) ?? ""),
              (1000...2100).contains(y) else {
            return nil
        }
        return y
    }

    static func parseReplayGainDb(_ raw: String) -> Double? {
        guard raw.utf8.count < 1_000 else { return nil }
        let cleaned = raw
            .lowercased()
            .replacingOccurrences(of: "db", with: "")
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let gain = Double(cleaned), gain.isFinite, (-60.0...60.0).contains(gain) else { return nil }
        return gain
    }

    /// A believable ReplayGain peak amplitude (0 < peak <= 16), matching ReplayGainProcessor.
    static func parseReplayGainPeak(_ raw: String) -> Double? {
        guard raw.utf8.count < 1_000 else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let peak = Double(cleaned), peak.isFinite, peak > 0, peak <= 16.0 else { return nil }
        return peak
    }

    static func formatReplayGainDb(_ value: Double) -> String {
        String(format: "%+.2f dB", value)
    }

    static func formatReplayGainPeak(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    static func parseBoolFlag(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "1" || lower == "true" || lower == "yes"
    }

    static func splitMultiValues(_ raw: String, allowSemicolon: Bool = true) -> [String] {
        if raw.contains("\0") {
            return raw.split(separator: "\0").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if allowSemicolon && raw.contains(";") {
            return raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    /// No field has more values than this. A damaged tag can, and comparing each with all others held up the scan for minutes.
    static let mostValues = 10_000

    static func appendUnique(_ value: String, to array: inout [String]) {
        guard array.count < mostValues else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !array.contains(trimmed) {
            array.append(trimmed)
        }
    }

    static func appendUnique(_ values: [String], to array: inout [String]) {
        for v in values {
            appendUnique(v, to: &array)
        }
    }

    /// Parse rating string supporting 0..100, 0..5 stars, 0..1 FMPS floats, or 0..255 POPM values.
    /// Values outside 0...255 (or non-finite strings such as "inf" or "nan") are not real ratings.
    static func parseRatingString(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(trimmed), d.isFinite, d >= 0, d <= 255 else { return nil }
        if d == 0 { return 0 }
        if d <= 1.0 && trimmed.contains(".") {
            return min(100, max(0, Int(clamped: (d * 100.0).rounded())))
        }
        if d <= 5.0 {
            return min(100, max(0, Int(clamped: (d * 20.0).rounded())))
        }
        if d <= 100.0 {
            return Int(clamped: d.rounded())
        }
        // 0..255 POPM scale
        return popmToRating(UInt8(min(255, max(0, Int(clamped: d.rounded())))))
    }

    /// Parse FMPS_RATING strictly on the 0.0...1.0 scale (so `"1"` -> 100, `"0.8"` -> 80, `"0"` -> 0).
    static func parseFMPSRatingString(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(trimmed), d.isFinite, d >= 0, d <= 255 else { return nil }
        if d == 0 { return 0 }
        if d <= 1.0 {
            return min(100, max(0, Int(clamped: (d * 100.0).rounded())))
        }
        return parseRatingString(trimmed)
    }

    /// Standard ID3v2 POPM (0..255) <-> 0..100 mapping (WMP/MusicBee convention).
    static func popmToRating(_ popm: UInt8) -> Int {
        switch popm {
        case 0: return 0
        // The values MusicBee and MediaMonkey write for half stars.
        case 13: return 10
        case 54: return 30
        case 118: return 50
        case 186: return 70
        case 242: return 90
        case 1...31: return 20
        case 32...95: return 40
        case 96...159: return 60
        case 160...223: return 80
        default: return 100
        }
    }

    static func ratingToPopm(_ rating: Int) -> UInt8 {
        let clamped = max(0, min(100, rating))
        switch clamped {
        case 0: return 0
        case 10: return 13
        case 30: return 54
        case 50: return 118
        case 70: return 186
        case 90: return 242
        case 1...20: return 1
        case 21...40: return 64
        case 41...60: return 128
        case 61...80: return 196
        default: return 255
        }
    }
}

// MARK: - External Tool Discovery (ffmpeg / ffprobe / fpcalc)

public enum ExternalToolLocator {
    private static let searchDirs = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    public static func locate(_ executableName: String) -> URL? {
        #if MAC_APP_STORE
        return nil
        #else
        let fm = FileManager.default
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(executableName)
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        for dir in searchDirs {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(executableName)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
        #endif
    }

    public static var ffmpegURL: URL? {
        #if MAC_APP_STORE
        return nil
        #else
        if let bookmarked = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL {
            return bookmarked
        }
        return locate("ffmpeg")
        #endif
    }
    public static var ffprobeURL: URL? {
        #if MAC_APP_STORE
        return nil
        #else
        return locate("ffprobe")
        #endif
    }
    public static var fpcalcURL: URL? {
        #if MAC_APP_STORE
        return nil
        #else
        return locate("fpcalc")
        #endif
    }

    @discardableResult
    internal static func runProcess(
        executable: URL,
        arguments: [String]
    ) throws -> (exitCode: Int32, stdout: Data, stderr: Data) {
        #if MAC_APP_STORE || !os(macOS)
        throw SonoKeepError.unsupportedFormat(String(localized: "External command-line tools are not available in this build."))
        #else
        let process = Process()
        process.executableURL = executable
        if executable.lastPathComponent == "ffmpeg" && !arguments.contains("-nostdin") {
            process.arguments = ["-nostdin"] + arguments
        } else {
            process.arguments = arguments
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        // Drain stdout & stderr concurrently to avoid pipe deadlocks on large output.
        var stdoutData = Data()
        var stderrData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return (process.terminationStatus, stdoutData, stderrData)
        #endif
    }
}
