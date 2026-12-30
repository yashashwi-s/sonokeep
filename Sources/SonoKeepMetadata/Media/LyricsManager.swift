import Foundation
import SonoKeepCore

public enum LyricsManager {

    /// Parses an LRC string into sorted `SyncedLyricLine` items and header metadata tags (`[ar:]`, `[ti:]`, `[al:]`, `[offset:]`).
    /// Honors the standard LRC `[offset:ms]` tag when computing timestamps.
    public static func parseLRC(_ text: String) -> (lines: [SyncedLyricLine], metadata: [String: String]) {
        parse(text, keepsUntimed: false)
    }

    /// With `keepsUntimed`, a line without a time stands behind the line it follows in the text.
    private static func parse(_ text: String, keepsUntimed: Bool) -> (lines: [SyncedLyricLine], metadata: [String: String]) {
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
        var timeBefore = 0.0
        var isAboveFirstTime = true
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty else {
                if keepsUntimed, !isHeader(trimmed, isAboveFirstTime: isAboveFirstTime) {
                    indexedLines.append((indexedLines.count, SyncedLyricLine(timestampSeconds: timeBefore, text: trimmed)))
                }
                continue
            }
            isAboveFirstTime = false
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
                if match === tMatches[0] { timeBefore = ts }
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
    /// A line without a time stays behind the line it follows; a text without any time stays as it is.
    public static func shiftLRC(_ lrcText: String, offsetSeconds: Double) -> String {
        let delta = offsetSeconds.isFinite ? offsetSeconds : 0.0
        var metadata: [String: String] = [:]

        let metaRegex = try? NSRegularExpression(pattern: #"^\[([a-zA-Z]+):(.*)\]$"#)
        let timeRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)

        var offsetSec: Double = 0.0
        let rawLines = lrcText.components(separatedBy: .newlines)
        var isAboveFirstTime = true

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty {
                isAboveFirstTime = false
                continue
            }
            if isHeader(trimmed, isAboveFirstTime: isAboveFirstTime), let m = metaRegex?.firstMatch(in: trimmed, range: fullRange) {
                let key = ns.substring(with: m.range(at: 1)).lowercased()
                let val = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                metadata[key] = val
                if key == "offset", let ms = Double(val), ms.isFinite {
                    offsetSec = -ms / 1000.0
                }
            }
        }

        var indexedLines: [(index: Int, timestampSeconds: Double, body: String, isTimed: Bool)] = []
        var timeBefore = 0.0
        isAboveFirstTime = true

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let tMatches = timeRegex?.matches(in: trimmed, range: fullRange), !tMatches.isEmpty else {
                if !isHeader(trimmed, isAboveFirstTime: isAboveFirstTime) {
                    indexedLines.append((indexedLines.count, timeBefore, trimmed, false))
                }
                continue
            }
            isAboveFirstTime = false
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
                if match === tMatches[0] { timeBefore = shiftedTS }
                indexedLines.append((indexedLines.count, shiftedTS, shiftedBody, true))
            }
        }
        guard indexedLines.contains(where: \.isTimed) else { return lrcText }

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
            out.append(line.isTimed ? "\(formatLineTimestamp(line.timestampSeconds))\(line.body)" : line.body)
        }
        return out.joined(separator: "\n")
    }

    /// The same lyrics, to be shown `seconds` earlier. Only the `[offset:]` line changes, so this is quick enough for every second.
    public static func addingOffset(_ seconds: Double, to lrcText: String) -> String {
        guard seconds != 0, seconds.isFinite else { return lrcText }
        let own = lrcText.components(separatedBy: .newlines).compactMap { line -> Double? in
            let line = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard line.hasPrefix("[offset:"), line.hasSuffix("]"),
                  let ms = Double(line.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)), ms.isFinite else { return nil }
            return ms
        }.last ?? 0
        return lrcText + "\n[offset:\(Int(clamped: (own + seconds * 1000).rounded()))]"
    }

    /// Converts synced LRC text to clean plain-text lyrics without timestamps or LRC header tags. Lines without a time are kept.
    public static func stripTimestamps(from lrcText: String) -> String {
        guard parseLRC(lrcText).lines.isEmpty else {
            return parse(lrcText, keepsUntimed: true).lines.map(\.text).joined(separator: "\n")
        }
        return lrcText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !isHeader($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "[ar:Artist]", but not "[Chorus: both]". Above the first line with a time also "[total:270000]" and the like, which many
    /// downloaded files have.
    private static func isHeader(_ line: String, isAboveFirstTime: Bool = false) -> Bool {
        if isAboveFirstTime, line.range(of: #"^\[[a-zA-Z]+:.*\]$"#, options: .regularExpression) != nil { return true }
        return line.range(of: #"^\[(ti|ar|al|au|by|re|ve|la|id|lr|tool|offset|length|encoding):.*\]$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Words without a single time that stand where the timed ones belong, as in an `.lrc` file that is only text, or text pasted
    /// into the editor for timed lyrics. They would be shown nowhere, so they count as plain lyrics when there are no others.
    public static func untimedAsPlain(_ lyrics: LyricsData) -> LyricsData {
        func isBlank(_ text: String?) -> Bool { text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
        guard let synced = lyrics.syncedLRC, !isBlank(synced), isBlank(lyrics.plainText), parseLRC(synced).lines.isEmpty else { return lyrics }
        let text = stripTimestamps(from: synced)
        guard !isBlank(text) else { return lyrics }
        var result = lyrics
        result.plainText = text
        result.syncedLRC = nil
        return result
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
        let source = synced != nil ? lrcURL.lastPathComponent : txtURL.lastPathComponent
        let lyrics = untimedAsPlain(LyricsData(plainText: plain, syncedLRC: synced, language: "eng", source: source))
        return LyricsData(
            plainText: lyrics.plainText ?? synced.map { stripTimestamps(from: $0) },
            syncedLRC: lyrics.syncedLRC,
            language: "eng",
            source: source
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

        return untimedAsPlain(LyricsData(plainText: plain, syncedLRC: synced, language: "eng", source: source))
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
