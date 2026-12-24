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

    /// Whether a stored text could contain `needle`, which is plain itself and has no quote, slash or backslash. The
    /// answer is also yes for text that only Foundation can compare, and for JSON with escaped signs.
    static func mayContain(_ text: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        var isPlain = true
        for byte in text { isPlain = isPlain && byte >= 0x20 && byte < 0x7F && byte != UInt8(ascii: "\\") }
        return !isPlain || needle.isEmpty || contains(text, needle)
    }

    /// Whether `mayContain` can look for this text.
    static func isSearchable(_ needle: String) -> Bool {
        !needle.isEmpty && needle.utf8.allSatisfy {
            $0 >= 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "\"") && $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "\\")
        }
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
            var isPlain = true
            for byte in bytes { isPlain = isPlain && byte >= 0x20 && byte < 0x7F }
            return isPlain ? body(bytes) : nil
        } ?? nil
    }

    @inline(__always)
    private static func lower(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }
}
