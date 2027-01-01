import Foundation

/// Quick answers for text made of ordinary ASCII signs, where ignoring case and accents only means ignoring A or a.
/// Nil means the text has other signs (accents, other scripts, line breaks) and Foundation has to compare.
enum PlainText {
    /// Same answer as `text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil`.
    static func contains(_ text: String, _ needle: String) -> Bool? {
        withPlainBytes(text) { text in
            withPlainBytes(needle) { needle in needle.isEmpty ? nil : contains(text, needle) }
        }
    }

    /// Whether the text has the needle in it, ignoring case and accents. Music tags write "Don’t" where the keyboard
    /// writes "Don't", so both apostrophes count as the same sign.
    static func isFound(_ needle: String, in text: String) -> Bool {
        if let answer = contains(text, needle) { return answer }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        guard needle.unicodeScalars.contains(where: isApostrophe) else { return text.range(of: needle, options: options) != nil }
        return straightApostrophes(text).range(of: straightApostrophes(needle), options: options) != nil
    }

    private static func isApostrophe(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "'" || scalar == "\u{2018}" || scalar == "\u{2019}"
    }

    private static func straightApostrophes(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { scalars.append(isApostrophe(scalar) ? "'" : scalar) }
        return String(scalars)
    }

    /// The same for bytes as SQLite holds them and a needle from `lowercasedBytes`.
    static func contains(_ text: UnsafeBufferPointer<UInt8>, lowercased needle: [UInt8]) -> Bool? {
        guard isPlain(text) else { return nil }
        return needle.withUnsafeBufferPointer { contains(text, $0) }
    }

    /// Nil when the text is empty or has other than ordinary signs.
    static func lowercasedBytes(_ text: String) -> [UInt8]? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.withUnsafeBufferPointer(isPlain) else { return nil }
        return bytes.map(lower)
    }

    /// Same answer as `text.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame`.
    static func equals(_ text: String, _ other: String) -> Bool? {
        withPlainBytes(text) { text in
            withPlainBytes(other) { other in
                text.count == other.count && !text.indices.contains { lower(text[$0]) != lower(other[$0]) }
            }
        }
    }

    /// Whether the text has nothing but ordinary signs, no space at either end and no two spaces in a row.
    static func isTidy(_ text: String) -> Bool {
        withPlainBytes(text) { bytes in
            var previous = UInt8(ascii: " ")
            for byte in bytes {
                if byte == UInt8(ascii: " "), previous == byte { return false }
                previous = byte
            }
            return bytes.isEmpty || previous != UInt8(ascii: " ")
        } ?? false
    }

    /// Whether the text has nothing but spaces and line breaks.
    static func isBlank(_ text: String) -> Bool {
        if let first = text.utf8.first, first > 0x20, first < 0x7F { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func contains(_ text: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        guard text.count >= needle.count else { return false }
        let first = lower(needle[0])
        for start in 0...(text.count - needle.count) where lower(text[start]) == first {
            var length = 1
            while length < needle.count, lower(text[start + length]) == lower(needle[length]) { length += 1 }
            if length == needle.count { return true }
        }
        return false
    }

    private static func withPlainBytes<T>(_ text: String, _ body: (UnsafeBufferPointer<UInt8>) -> T?) -> T? {
        text.utf8.withContiguousStorageIfAvailable { bytes -> T? in
            isPlain(bytes) ? body(bytes) : nil
        } ?? nil
    }

    private static func isPlain(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var isPlain = true
        for byte in bytes { isPlain = isPlain && byte >= 0x20 && byte < 0x7F }
        return isPlain
    }

    @inline(__always)
    private static func lower(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }
}
