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

    /// Whether plain letters stand in the order of the alphabet and count one by one. In Croatian "lj" is a letter after "l",
    /// in Czech "ch" is one after "h", and in Turkish "I" and "i" are two letters. So each pair of letters is asked for.
    static func isAlphabetPlain(by compare: (String, String) -> ComparisonResult) -> Bool {
        func isRising(_ names: [String]) -> Bool {
            zip(names, names.dropFirst()).allSatisfy { compare($0, $1) == .orderedAscending }
        }
        let small = (UInt8(ascii: "a")...UInt8(ascii: "z")).map { String(UnicodeScalar($0)) }, large = small.map { $0.uppercased() }
        return isRising(["0", "1", "2", "9", "10", "a", "a0", "a2", "a10", "ab"]) && isRising(["9", "A"])
            // In Greenlandic "K'" is a letter that stands at "q".
            && (small + large).allSatisfy { isRising([$0 + "'z", $0 + "0"]) && isRising(["'" + $0, "0"]) }
            && zip(small, large).allSatisfy { isRising([$0 + "a", $1 + "b"]) && isRising([$1 + "a", $0 + "b"]) }
            && [(small, small), (large, small), (large, large)].allSatisfy { first, second in
                isRising(first.flatMap { letter in [letter] + second.map { letter + $0 } })
            }
    }
    private static let hasPlainAlphabet = isAlphabetPlain(by: { $0.localizedStandardCompare($1) })

    /// The order of two names as `compare` has it, if the first difference is between plain letters or numbers, or nil when only
    /// the system knows. SQLite asks this many times for each song it saves, and asking the system takes several times longer.
    static func plainOrder(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>, isPlainAlphabet: Bool? = nil) -> Int32? {
        func isDigit(_ byte: UInt8) -> Bool { byte &- 0x30 < 10 }
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) &- 0x61 < 26 }
        // An accent of its own may follow.
        func isPlain(_ name: UnsafeBufferPointer<UInt8>, _ index: Int) -> Bool {
            (isDigit(name[index]) || isLetter(name[index])) && (index + 1 == name.count || name[index + 1] < 0x80)
        }
        guard isPlainAlphabet ?? hasPlainAlphabet else { return nil }
        let end = min(a.count, b.count)
        var index = 0
        while index < end {
            let x = a[index], y = b[index]
            if isDigit(x), isDigit(y) {
                var endA = index, endB = index
                while endA < a.count, isDigit(a[endA]) { endA += 1 }
                while endB < b.count, isDigit(b[endB]) { endB += 1 }
                guard isPlain(a, endA - 1), isPlain(b, endB - 1) else { return nil }
                if let other = (index..<min(endA, endB)).first(where: { a[$0] != b[$0] }) ?? (endA == endB ? nil : min(endA, endB)) {
                    // "010" is more than "9" and "007" is the same as "7", and very long ones are no numbers to every system.
                    guard endA == endB || x != 0x30 && y != 0x30, max(endA, endB) - index <= 18 else { return nil }
                    return (endA == endB ? a[other] < b[other] : endA < endB) ? -1 : 1
                }
                index = endA
            } else if x == y, 0x20..<0x7F ~= x {
                index += 1
            } else if isLetter(x), isLetter(y), x | 0x20 == y | 0x20 {
                index += 1
            } else {
                guard isPlain(a, index), isPlain(b, index) else { return nil }
                // Digits come before letters, and a small letter and a large one are the same here.
                return (isDigit(x) ? x : x | 0x20) < (isDigit(y) ? y : y | 0x20) ? -1 : 1
            }
        }
        if a.count < b.count, isPlain(b, end) { return -1 }
        if b.count < a.count, isPlain(a, end) { return 1 }
        return nil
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
