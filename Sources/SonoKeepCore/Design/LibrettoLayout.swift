import Foundation

public struct LibrettoWordSegment: Identifiable, Sendable, Hashable {
    public let id: Int
    public let text: String
    public let timestampSeconds: Double
}

public struct LibrettoLine: Identifiable, Sendable, Hashable {
    /// Stable source index, including blank separators. Timestamps can repeat.
    public let id: Int
    public let text: String
    public let timestampSeconds: Double?
    public let words: [LibrettoWordSegment]
    public let usesDiscreteInk: Bool

    public init(_ line: SyncedLyricLine, id: Int = 0) {
        self.id = id
        text = line.text
        timestampSeconds = line.timestampSeconds
        words = line.words.enumerated().map { index, word in
            LibrettoWordSegment(id: index, text: word.text, timestampSeconds: word.timestampSeconds)
        }
        // Conservative fallback for mixed scripts and bidirectional controls. Native text layout
        // still shapes the complete string. No manual reversal or grapheme slicing.
        usesDiscreteInk = line.text.unicodeScalars.contains {
            switch $0.value {
            case 0x0590...0x08FF, 0x200F, 0x202B, 0x202E, 0x2067, 0x2068,
                 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EEFF:
                return true
            default: return false
            }
        } || line.words.isEmpty || zip(line.words, line.words.dropFirst()).contains {
            $0.timestampSeconds >= $1.timestampSeconds
        }
    }

    fileprivate init(plainText: String, id: Int) {
        self.id = id
        text = plainText
        timestampSeconds = nil
        words = []
        usesDiscreteInk = true
    }
}

public struct LibrettoStanza: Identifiable, Sendable, Hashable {
    public let id: Int
    public let lines: [LibrettoLine]
}

public enum LibrettoLayout {
    public static func stanzas(for lyrics: LyricsData) -> [LibrettoStanza] {
        stanzas(lines: lyrics.parsedSyncedLines, plainText: lyrics.plainText)
    }

    public static func stanzas(lines: [SyncedLyricLine], plainText: String? = nil) -> [LibrettoStanza] {
        let source: [LibrettoLine]
        if lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            source = lines.enumerated().map { LibrettoLine($0.element, id: $0.offset) }
        } else {
            source = (plainText ?? "").replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines).enumerated().map { LibrettoLine(plainText: $0.element, id: $0.offset) }
        }
        return source.split { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .enumerated().map { LibrettoStanza(id: $0.offset, lines: Array($0.element)) }
    }
}

public enum LibrettoInkProgress {
    /// Supply playback time in the same offset-adjusted timebase as the parsed lyrics.
    /// For standard LRC index zero represents the entire line. Plain text has no active ink.
    public static func wordFillFraction(
        wordIndex: Int, in line: LibrettoLine, at time: Double, nextLineStart: Double? = nil
    ) -> Double {
        guard time.isFinite, let lineStart = line.timestampSeconds, time >= lineStart else { return 0 }
        guard !line.words.isEmpty else { return wordIndex == 0 ? 1 : 0 }
        guard line.words.indices.contains(wordIndex) else { return 0 }
        let start = line.words[wordIndex].timestampSeconds
        guard start.isFinite, time >= start else { return 0 }
        guard !line.usesDiscreteInk else { return 1 }
        let end = wordIndex + 1 < line.words.count ? line.words[wordIndex + 1].timestampSeconds : nextLineStart
        guard let end, end.isFinite, end > start else { return 1 }
        return min(1, max(0, (time - start) / (end - start)))
    }
}
