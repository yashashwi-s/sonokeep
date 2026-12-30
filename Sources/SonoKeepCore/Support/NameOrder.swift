import Foundation

/// The order of names, as the system has it, without its contradictions. macOS puts "Groß a" before "Große", that before "Grosser", and
/// that before "Groß a" (seen on macOS 26, in every language). An index in such an order loses its entries, and SQLite then calls a
/// healthy library malformed. This happens only with signs that the system compares as two letters or as another sign, so these
/// are written out first.
public enum NameOrder {
    /// Counts the changes of this order. Indexes that were made in an earlier one are made anew, see `sortIndexesForThisSystem`.
    static let version = 3

    /// In Danish, Norwegian, Swedish and Icelandic these are letters of their own and stand after "z".
    private static let isAEOwnLetter = "æ".localizedStandardCompare("z") == .orderedDescending
    private static let isOEOwnLetter = "œ".localizedStandardCompare("z") == .orderedDescending

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let first = writtenOut(a), second = writtenOut(b)
        guard first != nil || second != nil else { return a.localizedStandardCompare(b) }
        let result = (first ?? a).localizedStandardCompare(second ?? b)
        // "Groß" and "Gross" stand beside each other but stay two names.
        guard result == .orderedSame, !a.utf8.elementsEqual(b.utf8) else { return result }
        return a.utf8.lexicographicallyPrecedes(b.utf8) ? .orderedAscending : .orderedDescending
    }

    /// The name with these signs written out, or nil when it has none of them, as nearly all names.
    static func writtenOut(_ name: String) -> String? {
        var name = name
        return name.withUTF8 { bytes in
            var result: [UInt8] = [], copied = 0, index = 0
            while index < bytes.count {
                guard bytes[index] >= 0xC3, let (letters, length) = letters(at: index, in: bytes) else {
                    index += 1
                    continue
                }
                result.append(contentsOf: bytes[copied..<index])
                result.append(contentsOf: letters)
                index += length
                copied = index
            }
            guard copied > 0 else { return nil }
            result.append(contentsOf: bytes[copied...])
            return String(decoding: result, as: UTF8.self)
        }
    }

    private static func letters(at index: Int, in bytes: UnsafeBufferPointer<UInt8>) -> (letters: [UInt8], length: Int)? {
        guard index + 1 < bytes.count else { return nil }
        let next = bytes[index + 1]
        switch (bytes[index], next) {
        case (0xC3, 0x9F): return (Array("ss".utf8), 2) // ß
        case (0xC3, 0xA6) where !isAEOwnLetter: return (Array("ae".utf8), 2) // æ
        case (0xC3, 0x86) where !isAEOwnLetter: return (Array("AE".utf8), 2) // Æ
        case (0xC5, 0x93) where !isOEOwnLetter: return (Array("oe".utf8), 2) // œ
        case (0xC5, 0x92) where !isOEOwnLetter: return (Array("OE".utf8), 2) // Œ
        case (0xE1, 0xBA) where index + 2 < bytes.count && bytes[index + 2] == 0x9E: return (Array("SS".utf8), 3) // ẞ
        case (0xEF, 0xBC) where index + 2 < bytes.count && 0x90...0x99 ~= bytes[index + 2]: return ([bytes[index + 2] - 0x60], 3) // ０ to ９
        default: return nil
        }
    }
}
