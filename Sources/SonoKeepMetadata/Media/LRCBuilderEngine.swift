import Foundation
import SonoKeepCore

/// Single editable lyric line inside the Interactive `.lrc` Sync Studio.
public struct LRCSyncLine: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public var text: String
    /// Start timestamp in seconds (`nil` = unsynced / not stamped yet).
    public var timestampSeconds: Double?

    public init(id: UUID = UUID(), text: String, timestampSeconds: Double? = nil) {
        self.id = id
        self.text = text
        self.timestampSeconds = timestampSeconds
    }

    public var formattedTimestamp: String {
        guard let t = timestampSeconds else { return "--:--.--" }
        return LRCBuilderEngine.formatTimestamp(t)
    }
}

/// Interactive `.lrc` Synchronized Lyrics builder, parser, global offset shifter, and sidecar writer.
/// Always writes sidecar `.lrc` files beside the audio track without touching a single byte of the audio file.
public enum LRCBuilderEngine {

    /// Parses either plain unsynced lyrics OR an existing `.lrc` string into editable `LRCSyncLine` records.
    public static func parseLines(from rawText: String) -> [LRCSyncLine] {
        let rawLines = rawText.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var result: [LRCSyncLine] = []
        let tagPattern = try? NSRegularExpression(pattern: #"^\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)
        let metaPattern = try? NSRegularExpression(pattern: #"^\[(ti|ar|al|au|by|re|ve|la|id|lr|tool|offset|length|encoding):(.*)\]$"#, options: [.caseInsensitive])

        // First pass: collect [offset:ms] header tag (positive offset shifts lyrics earlier).
        var offsetSec = 0.0
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let metaPattern,
               let match = metaPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               let keyRange = Range(match.range(at: 1), in: trimmed),
               let valRange = Range(match.range(at: 2), in: trimmed),
               trimmed[keyRange].lowercased() == "offset" {
                let val = trimmed[valRange].trimmingCharacters(in: .whitespaces)
                if let ms = Double(val), ms.isFinite {
                    offsetSec = -ms / 1000.0
                }
            }
        }

        // Second pass: collect editable lyric lines and apply offsetSec to stamped timestamps.
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Skip LRC metadata header lines like [ti:...] when loading editable lyrics lines
            if let metaPattern,
               metaPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil {
                continue
            }

            // Support multi-timestamp LRC lines like `[00:12.34][01:02.10]Chorus line`
            var remainder = trimmed
            var extractedTimestamps: [Double] = []
            while let tagPattern,
                  let match = tagPattern.firstMatch(in: remainder, range: NSRange(remainder.startIndex..., in: remainder)),
                  let fullRange = Range(match.range, in: remainder),
                  let minRange = Range(match.range(at: 1), in: remainder),
                  let secRange = Range(match.range(at: 2), in: remainder) {
                let mins = Double(remainder[minRange]) ?? 0
                let secs = Double(remainder[secRange]) ?? 0
                var frac = 0.0
                if match.range(at: 3).location != NSNotFound,
                   let fracRange = Range(match.range(at: 3), in: remainder) {
                    let fracStr = String(remainder[fracRange])
                    let divisor = pow(10.0, Double(fracStr.count))
                    frac = (Double(fracStr) ?? 0) / divisor
                }
                extractedTimestamps.append(max(0, mins * 60.0 + secs + frac + offsetSec))
                remainder = String(remainder[fullRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            }

            if extractedTimestamps.isEmpty {
                result.append(LRCSyncLine(text: trimmed, timestampSeconds: nil))
            } else {
                let adjustedText = offsetSec == 0 ? remainder : shiftInlineWordTimestamps(in: remainder, by: offsetSec)
                for ts in extractedTimestamps {
                    result.append(LRCSyncLine(text: adjustedText, timestampSeconds: ts))
                }
            }
        }
        return result
    }

    /// Shifts every Enhanced LRC inline word timestamp (`<mm:ss.xx>` / `<mm:ss:xxx>`) in `text`
    /// by `deltaSeconds` (clamped >= 0, formatted as `<mm:ss.xx>`).
    public static func shiftInlineWordTimestamps(in text: String, by deltaSeconds: Double) -> String {
        guard deltaSeconds.isFinite, deltaSeconds != 0, text.contains("<"),
              let regex = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?>"#) else {
            return text
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var out = ""
        out.reserveCapacity(text.count)
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let mins = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let secs = Double(ns.substring(with: match.range(at: 2))) ?? 0
            var frac = 0.0
            if match.range(at: 3).location != NSNotFound {
                let fracStr = ns.substring(with: match.range(at: 3))
                frac = (Double(fracStr) ?? 0) / pow(10.0, Double(fracStr.count))
            }
            let shifted = max(0.0, mins * 60.0 + secs + frac + deltaSeconds)
            out += formatInlineWordTimestamp(shifted)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            out += ns.substring(from: cursor)
        }
        return out
    }

    private static func earliestInlineWordTimestamp(in text: String) -> Double? {
        guard text.contains("<"),
              let regex = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?>"#) else {
            return nil
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var earliest: Double?
        for match in matches {
            let mins = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let secs = Double(ns.substring(with: match.range(at: 2))) ?? 0
            var frac = 0.0
            if match.range(at: 3).location != NSNotFound {
                let fracStr = ns.substring(with: match.range(at: 3))
                frac = (Double(fracStr) ?? 0) / pow(10.0, Double(fracStr.count))
            }
            let ts = mins * 60.0 + secs + frac
            if let current = earliest {
                earliest = min(current, ts)
            } else {
                earliest = ts
            }
        }
        return earliest
    }

    private static func formatInlineWordTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let totalCentiseconds = Int(clamped: (clamped * 100.0).rounded())
        let mins = totalCentiseconds / 6000
        let secs = (totalCentiseconds % 6000) / 100
        let cs = totalCentiseconds % 100
        return String(format: "<%02d:%02d.%02d>", mins, secs, cs)
    }

    /// Stamps the given line with the current playback timestamp (clamped >= 0).
    /// Also shifts any Enhanced LRC inline word timestamps to stay aligned with the new line time.
    public static func stamp(lines: inout [LRCSyncLine], index: Int, atSeconds seconds: Double) {
        guard index >= 0 && index < lines.count, seconds.isFinite else { return }
        let newTime = max(0, seconds)
        let delta: Double?
        if let oldTime = lines[index].timestampSeconds {
            delta = newTime - oldTime
        } else if let earliestWord = earliestInlineWordTimestamp(in: lines[index].text) {
            delta = newTime - earliestWord
        } else {
            delta = nil
        }
        lines[index].timestampSeconds = newTime
        if let delta, delta != 0 {
            lines[index].text = shiftInlineWordTimestamps(in: lines[index].text, by: delta)
        }
    }

    /// Nudges a single line's timestamp by `deltaSeconds` (clamped >= 0).
    public static func nudgeLine(lines: inout [LRCSyncLine], index: Int, by deltaSeconds: Double) {
        guard index >= 0 && index < lines.count,
              deltaSeconds.isFinite,
              let current = lines[index].timestampSeconds else { return }
        lines[index].timestampSeconds = max(0, current + deltaSeconds)
        lines[index].text = shiftInlineWordTimestamps(in: lines[index].text, by: deltaSeconds)
    }

    /// Shifts every stamped line globally (fixes out-of-sync downloaded `.lrc` files in one tap).
    public static func shiftAll(lines: inout [LRCSyncLine], by deltaSeconds: Double) {
        guard deltaSeconds.isFinite else { return }
        for i in lines.indices {
            if let current = lines[i].timestampSeconds {
                lines[i].timestampSeconds = max(0, current + deltaSeconds)
                lines[i].text = shiftInlineWordTimestamps(in: lines[i].text, by: deltaSeconds)
            }
        }
    }

    /// Returns the active lyric index at the given playback time `seconds`.
    public static func activeLineIndex(in lines: [LRCSyncLine], atSeconds seconds: Double) -> Int? {
        var bestIndex: Int? = nil
        var bestTime: Double = -1
        for (i, line) in lines.enumerated() {
            guard let ts = line.timestampSeconds, ts <= seconds + 0.02 else { continue }
            if ts >= bestTime {
                bestTime = ts
                bestIndex = i
            }
        }
        return bestIndex
    }

    /// Formats seconds as standard LRC `[mm:ss.xx]`.
    public static func formatTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let totalCentiseconds = Int(clamped: (clamped * 100.0).rounded())
        let mins = totalCentiseconds / 6000
        let secs = (totalCentiseconds % 6000) / 100
        let cs = totalCentiseconds % 100
        return String(format: "[%02d:%02d.%02d]", mins, secs, cs)
    }

    /// Renders a clean, spec-compliant `.lrc` document ready for sidecar export.
    public static func renderLRC(
        lines: [LRCSyncLine],
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil
    ) -> String {
        var out: [String] = []
        if let title, !title.isEmpty { out.append("[ti:\(title)]") }
        if let artist, !artist.isEmpty { out.append("[ar:\(artist)]") }
        if let album, !album.isEmpty { out.append("[al:\(album)]") }
        out.append("[re:SonoKeep LRC Studio]")

        // A line without a time, such as a translation, stays behind the line it follows. Left out, it would be gone from the file.
        var timeBefore = 0.0
        let placed = lines.enumerated().map { index, line -> (time: Double, index: Int, line: LRCSyncLine) in
            timeBefore = line.timestampSeconds ?? timeBefore
            return (timeBefore, index, line)
        }.sorted { ($0.time, $0.index) < ($1.time, $1.index) }
        for (_, _, line) in placed {
            out.append((line.timestampSeconds.map(formatTimestamp) ?? "") + line.text)
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Returns the sidecar `.lrc` URL next to an audio file (`track.flac` -> `track.lrc`).
    public static func sidecarLRCURL(forAudioURL audioURL: URL) -> URL {
        audioURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    /// Writes the rendered `.lrc` sidecar atomically without modifying the audio file.
    @discardableResult
    public static func saveSidecarLRC(
        lines: [LRCSyncLine],
        forAudioURL audioURL: URL,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        policy: TagWritePolicy = .canWriteTags
    ) throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused writing lyrics sidecar for '\(audioURL.lastPathComponent)' while in read-only mode"))
        }
        let dest = sidecarLRCURL(forAudioURL: audioURL)
        let content = renderLRC(lines: lines, title: title, artist: artist, album: album)
        try Data(content.utf8).write(to: dest, options: .atomic)
        return dest
    }
}
