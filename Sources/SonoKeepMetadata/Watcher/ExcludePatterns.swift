import Foundation
import SonoKeepCore

/// The exclude patterns of a source, with a quick look first: a pattern can only fit a path that contains its longest piece
/// of plain text. Hardly any file is excluded, so a scan is spared nearly all of the regular expressions.
struct ExcludePatterns {
    private struct Pattern {
        let glob: String
        let isAnyDepth: Bool
        /// Must be in a path of plain ASCII, in any letter case. Nil when the pattern has to be tried.
        let piece: [UInt8]?
        /// Must be in any path. Without letters, because of characters such as "ſ" that count as another letter.
        let signs: [UInt8]?
    }

    private let patterns: [Pattern]

    init(_ filter: SourceFilter) {
        var globs: [(glob: String, isAnyDepth: Bool)] = []
        for pattern in filter.excludePatterns where !pattern.isEmpty {
            globs.append((pattern, false))
            // Patterns like "*/.Trashes/*" or "*/ExcludeMe/*" apply at any depth.
            if pattern.hasPrefix("*/") && !pattern.hasPrefix("**/") { globs.append(("**/" + pattern.dropFirst(2), true)) }
        }
        patterns = globs.map { glob, isAnyDepth in
            let bytes = Array(glob.utf8)
            guard bytes.allSatisfy({ $0 < 0x80 }) else { return Pattern(glob: glob, isAnyDepth: isAnyDepth, piece: nil, signs: nil) }
            let lowered = bytes.map(Self.lowered)
            return Pattern(
                glob: glob,
                isAnyDepth: isAnyDepth,
                piece: Self.longest(lowered.split { $0 == UInt8(ascii: "*") || $0 == UInt8(ascii: "?") }),
                signs: Self.longest(lowered.split { $0 == UInt8(ascii: "*") || $0 == UInt8(ascii: "?") || (0x61...0x7A).contains($0) })
            )
        }
    }

    /// For CUE sheets only the patterns that apply at any depth count.
    func matches(_ path: String, isCue: Bool = false) -> Bool {
        guard !patterns.isEmpty else { return false }
        var isASCII = true
        let bytes = path.utf8.map { byte -> UInt8 in
            if byte >= 0x80 { isASCII = false }
            return Self.lowered(byte)
        }
        return patterns.contains { pattern in
            if isCue && !pattern.isAnyDepth { return false }
            if let needed = isASCII ? pattern.piece : pattern.signs, !Self.contains(needed, in: bytes) { return false }
            return SourceFilter.globMatch(pattern: pattern.glob, text: path)
        }
    }

    private static func lowered(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }

    private static func longest(_ pieces: [ArraySlice<UInt8>]) -> [UInt8]? {
        pieces.max { $0.count < $1.count }.map(Array.init)
    }

    private static func contains(_ piece: [UInt8], in bytes: [UInt8]) -> Bool {
        guard piece.count <= bytes.count, let first = piece.first else { return piece.isEmpty }
        return bytes.withUnsafeBufferPointer { text in
            piece.withUnsafeBufferPointer { wanted in
                for start in 0...(text.count - wanted.count) where text[start] == first {
                    if memcmp(text.baseAddress! + start, wanted.baseAddress!, wanted.count) == 0 { return true }
                }
                return false
            }
        }
    }
}
