import Foundation
import SonoKeepCore

public enum LyricsManager {

    /// Parses an LRC string into sorted `SyncedLyricLine` items and header metadata tags (`[ar:]`, `[ti:]`, `[al:]`, `[offset:]`).
    /// Honors the standard LRC `[offset:ms]` tag when computing timestamps.
    public static func parseLRC(_ text: String) -> (lines: [SyncedLyricLine], metadata: [String: String]) {
        var metadata: [String: String] = [:]

        let metaRegex = try? NSRegularExpression(pattern: #"^\[([a-zA-Z]+):(.*)\]$"#)
        let timeRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)

        var offsetSec: Double = 0.0

        // First pass: collect metadata tags including [offset:ms]
        let rawLines = text.components(separatedBy: .newlines)
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty {
                continue
            }
            if let m = metaRegex?.firstMatch(in: trimmed, range: fullRange) {
                let key = ns.substring(with: m.range(at: 1)).lowercased()
                let val = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                metadata[key] = val
                if key == "offset", let ms = Double(val), ms.isFinite {
                    // Per the LRC specification, a positive offset shifts lyrics earlier (subtracted from timestamps).
                    offsetSec = -ms / 1000.0
                }
            }
        }

        // Second pass: collect timestamped lyric lines with explicit insertion index for guaranteed stable sort
        var indexedLines: [(index: Int, line: SyncedLyricLine)] = []
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty else {
                continue
            }
            let lastMatch = tMatches.last!
            let lyricStart = lastMatch.range.location + lastMatch.range.length
            let lyricText = ns.substring(from: lyricStart).trimmingCharacters(in: .whitespaces)

            // Every time in front of a line gets its own copy of the timed words. A damaged line with thousands of both
            // would fill the memory, and so would its text once it is written out for every time. A line sung that often
            // keeps only its text, and no more of it than a line has.
            let textOnly = tMatches.count > 20
                ? String(SyncedLyricLine.parseEnhancedWords(from: lyricText, lineTimestamp: 0).plainText.prefix(200)) : nil

            for match in tMatches {
                let mins = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let secs = Double(ns.substring(with: match.range(at: 2))) ?? 0
                var frac: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fStr = ns.substring(with: match.range(at: 3))
                    let divisor = pow(10.0, Double(fStr.count))
                    frac = (Double(fStr) ?? 0) / divisor
                }
                let ts = max(0.0, mins * 60.0 + secs + frac + offsetSec)
                let enhanced = textOnly.map { (plainText: $0, words: [SyncedLyricWord]()) }
                    ?? SyncedLyricLine.parseEnhancedWords(from: lyricText, lineTimestamp: ts, offsetSeconds: offsetSec)
                indexedLines.append((indexedLines.count, SyncedLyricLine(timestampSeconds: ts, text: enhanced.plainText, words: enhanced.words)))
            }
        }

        let sortedLines = indexedLines.sorted { lhs, rhs in
            if lhs.line.timestampSeconds != rhs.line.timestampSeconds {
                return lhs.line.timestampSeconds < rhs.line.timestampSeconds
            }
            return lhs.index < rhs.index
        }.map(\.line)

        return (sortedLines, metadata)
    }

    /// Formats `SyncedLyricLine` items and optional header metadata into standard LRC text (`[mm:ss.xx]text`).
    public static func formatLRC(_ lines: [SyncedLyricLine], metadata: [String: String] = [:]) -> String {
        var out: [String] = []
        let orderedKeys = ["ti", "ar", "al", "au", "by", "re", "ve"]
        for key in orderedKeys {
            if let v = metadata[key], !v.isEmpty {
                out.append("[\(key):\(v)]")
            }
        }
        for key in metadata.keys.sorted() where !orderedKeys.contains(key) && key != "offset" {
            if let v = metadata[key], !v.isEmpty {
                out.append("[\(key):\(v)]")
            }
        }
        let sortedLines = lines.enumerated().sorted { lhs, rhs in
            if lhs.element.timestampSeconds != rhs.element.timestampSeconds {
                return lhs.element.timestampSeconds < rhs.element.timestampSeconds
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        for line in sortedLines {
            let body: String
            if !line.words.isEmpty {
                body = line.words.map { word in
                    "\(formatWordTimestamp(word.timestampSeconds))\(word.text)"
                }.joined()
            } else {
                body = line.text
            }
            out.append("\(formatLineTimestamp(line.timestampSeconds))\(body)")
        }
        return out.joined(separator: "\n")
    }

    private static func formatLineTimestamp(_ seconds: Double) -> String {
        let clamped = max(0.0, seconds)
        let totalCentis = Int(clamped: (clamped * 100.0).rounded())
        let mins = totalCentis / 6000
        let secs = (totalCentis % 6000) / 100
        let centis = totalCentis % 100
        return String(format: "[%02d:%02d.%02d]", mins, secs, centis)
    }

    private static func formatWordTimestamp(_ seconds: Double) -> String {
        let clamped = max(0.0, seconds)
        let totalCentis = Int(clamped: (clamped * 100.0).rounded())
        let mins = totalCentis / 6000
        let secs = (totalCentis % 6000) / 100
        let centis = totalCentis % 100
        return String(format: "<%02d:%02d.%02d>", mins, secs, centis)
    }

    /// Shifts every timestamp in an LRC string by `offsetSeconds` (positive delays lyrics, negative advances them; clamped >= 0).
    /// Preserves and shifts Enhanced LRC inline word timestamps (including trailing end-of-word markers) alongside line timestamps.
    public static func shiftLRC(_ lrcText: String, offsetSeconds: Double) -> String {
        let delta = offsetSeconds.isFinite ? offsetSeconds : 0.0
        var metadata: [String: String] = [:]

        let metaRegex = try? NSRegularExpression(pattern: #"^\[([a-zA-Z]+):(.*)\]$"#)
        let timeRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)

        var offsetSec: Double = 0.0
        let rawLines = lrcText.components(separatedBy: .newlines)

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty {
                continue
            }
            if let m = metaRegex?.firstMatch(in: trimmed, range: fullRange) {
                let key = ns.substring(with: m.range(at: 1)).lowercased()
                let val = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                metadata[key] = val
                if key == "offset", let ms = Double(val), ms.isFinite {
                    offsetSec = -ms / 1000.0
                }
            }
        }

        var indexedLines: [(index: Int, timestampSeconds: Double, body: String)] = []

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty else {
                continue
            }
            let lastMatch = tMatches.last!
            let lyricStart = lastMatch.range.location + lastMatch.range.length
            let lyricText = ns.substring(from: lyricStart).trimmingCharacters(in: .whitespaces)

            let shiftedBody: String
            if tMatches.count > 20 {
                shiftedBody = String(SyncedLyricLine.parseEnhancedWords(from: lyricText, lineTimestamp: 0).plainText.prefix(200))
            } else {
                let offsetApplied = offsetSec != 0
                    ? LRCBuilderEngine.shiftInlineWordTimestamps(in: lyricText, by: offsetSec)
                    : lyricText
                shiftedBody = delta != 0
                    ? LRCBuilderEngine.shiftInlineWordTimestamps(in: offsetApplied, by: delta)
                    : offsetApplied
            }

            for match in tMatches {
                let mins = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let secs = Double(ns.substring(with: match.range(at: 2))) ?? 0
                var frac: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fStr = ns.substring(with: match.range(at: 3))
                    let divisor = pow(10.0, Double(fStr.count))
                    frac = (Double(fStr) ?? 0) / divisor
                }
                let baseTS = max(0.0, mins * 60.0 + secs + frac + offsetSec)
                let shiftedTS = max(0.0, baseTS + delta)
                indexedLines.append((indexedLines.count, shiftedTS, shiftedBody))
            }
        }

        var out: [String] = []
        let orderedKeys = ["ti", "ar", "al", "au", "by", "re", "ve"]
        for key in orderedKeys {
            if let v = metadata[key], !v.isEmpty {
                out.append("[\(key):\(v)]")
            }
        }
        for key in metadata.keys.sorted() where !orderedKeys.contains(key) && key != "offset" {
            if let v = metadata[key], !v.isEmpty {
                out.append("[\(key):\(v)]")
            }
        }
        let sortedLines = indexedLines.sorted { lhs, rhs in
            if lhs.timestampSeconds != rhs.timestampSeconds {
                return lhs.timestampSeconds < rhs.timestampSeconds
            }
            return lhs.index < rhs.index
        }
        for line in sortedLines {
            out.append("\(formatLineTimestamp(line.timestampSeconds))\(line.body)")
        }
        return out.joined(separator: "\n")
    }

    /// Converts synced LRC text to clean plain-text lyrics without timestamps or LRC header tags.
    public static func stripTimestamps(from lrcText: String) -> String {
        let (lines, _) = parseLRC(lrcText)
        return lines.map(\.text).joined(separator: "\n")
    }

    /// Looks for `.lrc` and/or `.txt` sidecar files next to `audioURL`.
    public static func readSidecarLyrics(for audioURL: URL) -> LyricsData? {
        let baseURL = audioURL.deletingPathExtension()
        let lrcURL = baseURL.appendingPathExtension("lrc")
        let txtURL = baseURL.appendingPathExtension("txt")
        let fm = FileManager.default

        var synced: String?
        var plain: String?

        if fm.fileExists(atPath: lrcURL.path),
           let content = try? TextEncodingDetector.text(of: lrcURL),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            synced = content
        }
        if fm.fileExists(atPath: txtURL.path),
           let content = try? TextEncodingDetector.text(of: txtURL),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plain = content
        }

        if synced == nil && plain == nil { return nil }
        return LyricsData(
            plainText: plain ?? synced.map { stripTimestamps(from: $0) },
            syncedLRC: synced,
            language: "eng",
            source: synced != nil ? lrcURL.lastPathComponent : txtURL.lastPathComponent
        )
    }

    /// Writes lyrics to a sidecar `.lrc` (if synced lyrics are present) or `.txt` file beside `audioURL`.
    @discardableResult
    public static func writeSidecarLyrics(
        _ lyrics: LyricsData,
        for audioURL: URL,
        policy: TagWritePolicy = .canWriteTags
    ) throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused writing lyrics sidecar for '\(audioURL.lastPathComponent)' while in read-only mode"))
        }
        let baseURL = audioURL.deletingPathExtension()
        if let synced = lyrics.syncedLRC, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lrcURL = baseURL.appendingPathExtension("lrc")
            try synced.write(to: lrcURL, atomically: true, encoding: .utf8)
            return lrcURL
        }
        guard let plain = lyrics.plainText, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Cannot write empty lyrics sidecar"))
        }
        let txtURL = baseURL.appendingPathExtension("txt")
        try plain.write(to: txtURL, atomically: true, encoding: .utf8)
        return txtURL
    }

    /// Loads lyrics combining embedded audio file tags with sidecar `.lrc`/`.txt` fallback.
    public static func loadLyrics(for audioURL: URL, track: Track? = nil) -> LyricsData {
        var plain = track?.lyricsPlain
        var synced = track?.lyricsSyncedLRC
        var source: String? = (plain != nil || synced != nil) ? "embedded" : nil

        if plain == nil && synced == nil, let loaded = try? MetadataIO.readTrack(at: audioURL).track {
            plain = loaded.lyricsPlain
            synced = loaded.lyricsSyncedLRC
            if plain != nil || synced != nil { source = "embedded" }
        }

        if let sidecar = readSidecarLyrics(for: audioURL) {
            if synced == nil, let scSynced = sidecar.syncedLRC {
                synced = scSynced
                source = sidecar.source
            }
            if plain == nil, let scPlain = sidecar.plainText {
                plain = scPlain
                if source == nil { source = sidecar.source }
            }
        }

        return LyricsData(plainText: plain, syncedLRC: synced, language: "eng", source: source)
    }

    /// Embeds plain and/or synced lyrics directly into the audio file's tags via `SafeTagWriter`.
    public static func embedLyrics(
        _ lyrics: LyricsData,
        into url: URL,
        track: Track,
        policy: TagWritePolicy,
        writer: SafeTagWriter = SafeTagWriter()
    ) throws -> (track: Track, snapshot: TagSnapshot) {
        var updated = track
        updated.filePath = url.path
        updated.lyricsPlain = lyrics.plainText
        updated.lyricsSyncedLRC = lyrics.syncedLRC
        updated.hasLyricsFlag = lyrics.plainText != nil || lyrics.syncedLRC != nil

        let snap = try writer.writeTrack(
            updated,
            artworks: nil, // preserve existing embedded artwork
            policy: policy,
            operationName: String(localized: "Embed Lyrics")
        )
        return (updated, snap)
    }
}
