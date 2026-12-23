import Foundation

public enum TextEncodingDetector {
    /// Reads a text file somebody else's program wrote: a CUE sheet, a playlist, lyrics, an equalizer preset.
    public static func text(of url: URL) throws -> String {
        decode(try Data(contentsOf: url))
    }

    /// Decodes raw text bytes from CUE sheets and playlist files, handling UTF-8 BOM,
    /// UTF-16 LE/BE (with BOM or NUL-byte heuristic), valid UTF-8, Chinese, Korean, Japanese, Windows-1251 (Cyrillic),
    /// Windows-1252, and ISO-8859-1 fallback.
    public static func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        // 1. UTF-8 BOM (EF BB BF)
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            let body = Data(data.dropFirst(3))
            if let s = String(data: body, encoding: .utf8) {
                return s
            }
        }

        // 2. UTF-16 BOM
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if b0 == 0xFF && b1 == 0xFE {
                let body = Data(data.dropFirst(2))
                if let s = String(data: body, encoding: .utf16LittleEndian) {
                    return s
                }
            } else if b0 == 0xFE && b1 == 0xFF {
                let body = Data(data.dropFirst(2))
                if let s = String(data: body, encoding: .utf16BigEndian) {
                    return s
                }
            }
        }

        // 3. BOM-less UTF-16 NUL-byte heuristic
        if data.count >= 4 {
            let sampleLen = min(data.count, 512) & ~1
            let pairCount = sampleLen / 2
            if pairCount >= 2 {
                var evenNuls = 0
                var oddNuls = 0
                for p in 0..<pairCount {
                    if data[data.startIndex + p * 2] == 0x00 { evenNuls += 1 }
                    if data[data.startIndex + p * 2 + 1] == 0x00 { oddNuls += 1 }
                }
                let oddRatio = Double(oddNuls) / Double(pairCount)
                let evenRatio = Double(evenNuls) / Double(pairCount)
                if oddRatio >= 0.25 && evenRatio < 0.05,
                   let s = String(data: data, encoding: .utf16LittleEndian) {
                    return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
                }
                if evenRatio >= 0.25 && oddRatio < 0.05,
                   let s = String(data: data, encoding: .utf16BigEndian) {
                    return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
                }
            }
        }

        // 4. Valid strict UTF-8
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }

        // 5. Chinese, Korean, Japanese and Russian
        if let encoding = nonWesternEncoding(of: data), let text = String(data: data, encoding: encoding) {
            return text
        }

        // 6. Windows-1252 (Western European)
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252
        }

        // 7. ISO-8859-1 fallback
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }

        return String(decoding: data, as: UTF8.self)
    }

    /// The encoding of text that is neither Unicode nor in a Western language, or nil when it reads as Western.
    static func nonWesternEncoding(of data: Data) -> String.Encoding? {
        if holdsShiftJISKana(data), String(data: data, encoding: .shiftJIS) != nil { return .shiftJIS }
        guard !readsAsWestern(data) else { return nil }
        if let encoding = eastAsianEncoding(of: data), String(data: data, encoding: encoding) != nil { return encoding }
        if let text = String(data: data, encoding: .shiftJIS), looksLikeShiftJIS(data: data, decoded: text) { return .shiftJIS }
        if looksLikeCP1251(data: data), String(data: data, encoding: .windowsCP1251) != nil { return .windowsCP1251 }
        return nil
    }

    /// Western words have at least as many plain letters as accents, as in "CORAÇÃO" or "Don’t". Words in Chinese,
    /// Japanese, Korean and Russian have hardly any.
    static func readsAsWestern(_ data: Data) -> Bool {
        let (plain, high, highBytesDiffer) = accentedWords(in: data)
        // One sign on its own or repeated, such as "°" or "····", is no word either.
        return plain >= high || !highBytesDiffer
    }

    /// Letters and accents in the words that have accents.
    static func accentedWords(in data: Data) -> (plain: Int, high: Int, highBytesDiffer: Bool) {
        var plain = 0, high = 0
        var wordPlain = 0, wordHigh = 0
        var firstHigh: UInt8?
        var highBytesDiffer = false
        func isPlainLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
        for byte in data {
            if byte >= 0x80 {
                wordHigh += 1
                if let firstHigh { if byte != firstHigh { highBytesDiffer = true } } else { firstHigh = byte }
            } else if isPlainLetter(byte) {
                wordPlain += 1
            } else {
                if wordHigh > 0 { plain += wordPlain; high += wordHigh }
                wordPlain = 0
                wordHigh = 0
            }
        }
        if wordHigh > 0 { plain += wordPlain; high += wordHigh }
        return (plain, high, highBytesDiffer)
    }

    /// Two or more Japanese syllables in Shift-JIS. Their first byte does not occur in Western text.
    private static func holdsShiftJISKana(_ data: Data) -> Bool {
        var previous: UInt8 = 0
        var count = 0
        for byte in data {
            if (previous == 0x82 && (0x9F...0xF1).contains(byte)) || (previous == 0x83 && (0x40...0x96).contains(byte)) {
                count += 1
                if count == 2 { return true }
                previous = 0
            } else {
                previous = byte
            }
        }
        return false
    }

    /// The encodings in use before UTF-8 in China, Taiwan, Korea and on Japanese Unix systems. All of them write a
    /// character as two bytes from the same range, so the bytes that come up most tell them apart.
    private static func eastAsianEncoding(of data: Data) -> String.Encoding? {
        var pairs = 0, shiftJISLeads = 0, lowTrails = 0, kana = 0, traditionalLeads = 0
        var letters = 0, frequentLetters = 0, hangulLetters = 0, frequentHangul = 0, cyrillicCapitals = 0
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            let lead = bytes[i]
            guard lead >= 0x80 else { i += 1; continue }
            // An accent before a space, a quote or the end of the line: not a two-byte character.
            guard i + 1 < bytes.count, lead != 0x80, lead != 0xFF, bytes[i + 1] >= 0x40, bytes[i + 1] != 0x7F, bytes[i + 1] != 0xFF else {
                return nil
            }
            let trail = bytes[i + 1]
            pairs += 1
            if lead <= 0xA0 { shiftJISLeads += 1 }
            if trail < 0xA1 { lowTrails += 1 }
            if (0xA4...0xA5).contains(lead), trail >= 0xA1 { kana += 1 }
            if (0xA4...0xC6).contains(lead) { traditionalLeads += 1 }
            if (0xB0...0xF7).contains(lead), trail >= 0xA1 {
                letters += 1
                if lead <= 0xD7 { frequentLetters += 1 }
                if lead <= 0xC8 { hangulLetters += 1 }
                if lead >= 0xC0, (0xC0...0xDF).contains(trail) { cyrillicCapitals += 1 }
                if commonHangul.contains(UInt16(lead) << 8 | UInt16(trail)) { frequentHangul += 1 }
            }
            i += 2
        }
        guard pairs >= 2 else { return nil }
        func share(_ count: Int, of total: Int) -> Double { Double(count) / Double(max(1, total)) }
        guard share(shiftJISLeads, of: pairs) < 0.1 else { return nil }

        if share(lowTrails, of: pairs) >= 0.15 {
            guard pairs >= (reads("zh-Hant", "zh-TW", "zh-HK") ? 2 : 4), share(traditionalLeads, of: pairs) >= 0.7 else { return nil }
            return encoding(.dosChineseTrad)
        }
        if share(kana, of: pairs) >= 0.15 { return .japaneseEUC }
        guard letters >= 2, share(letters, of: pairs) >= 0.5, share(frequentLetters, of: letters) >= 0.85 else { return nil }
        // Words in Russian capitals keep to one part of the range.
        if share(cyrillicCapitals, of: letters) > 0.75, letters >= 4 || reads("ru", "uk", "be", "bg", "sr", "mk") { return nil }
        if frequentHangul >= 2, share(frequentHangul, of: letters) >= 0.2, share(hangulLetters, of: letters) >= 0.85 {
            return encoding(.dosKorean)
        }
        if hangulLetters == letters {
            // Chinese uses the characters after that part of the range all the time, but a few words may do without.
            if letters >= 8 || reads("ko") { return encoding(.dosKorean) }
        }
        return encoding(.GB_18030_2000)
    }

    /// Syllables that every Korean text is full of. The same bytes are rare characters in Chinese.
    private static let commonHangul: Set<UInt16> = Set("이는다의가에을사랑아지고기리스그인하은너내한자대도시오정로수어해김박트드날더만라보여일서부마주신".compactMap { syllable in
        guard let bytes = String(syllable).data(using: encoding(.dosKorean)), bytes.count == 2 else { return nil }
        return UInt16(bytes[bytes.startIndex]) << 8 | UInt16(bytes[bytes.startIndex + 1])
    })

    private static func reads(_ languages: String...) -> Bool {
        Locale.preferredLanguages.contains { language in languages.contains { language.hasPrefix($0) } }
    }

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    private static func looksLikeShiftJIS(data: Data, decoded: String) -> Bool {
        var cjkCount = 0
        // Half-width syllables take one byte each, in the range that also holds the Russian capitals.
        var halfWidth = 0, halfWidthOutsideCapitals = 0, halfWidthRun = 0, longestHalfWidthRun = 0
        for scalar in decoded.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) { return true }
            if (0xFF66...0xFF9F).contains(v) {
                halfWidth += 1
                // The Russian marks « » № Ё share the range below the capitals.
                if v < 0xFF80, ![0xFF68, 0xFF6B, 0xFF79, 0xFF7B].contains(v) { halfWidthOutsideCapitals += 1 }
                halfWidthRun += 1
                longestHalfWidthRun = max(longestHalfWidthRun, halfWidthRun)
            } else {
                halfWidthRun = 0
            }
            if (0x4E00...0x9FFF).contains(v) || (0x3000...0x303F).contains(v) {
                cjkCount += 1
            }
        }
        if longestHalfWidthRun >= 3, halfWidthOutsideCapitals * 7 >= halfWidth { return true }

        // Check for valid Shift-JIS lead bytes in 0x81...0x9F paired with valid trail bytes (not Cyrillic 0xC0...0xFF)
        var i = data.startIndex
        var validLowLeadPairs = 0
        while i < data.endIndex {
            let b = data[i]
            if (0x81...0x9F).contains(b), data.index(after: i) < data.endIndex {
                let next = data[data.index(after: i)]
                if ((0x40...0x7E).contains(next) || (0x80...0xFC).contains(next)) {
                    validLowLeadPairs += 1
                    i = data.index(i, offsetBy: 2)
                    continue
                }
            }
            i = data.index(after: i)
        }
        return validLowLeadPairs > 0 && cjkCount > 0
    }

    private static func looksLikeCP1251(data: Data) -> Bool {
        var currentRun = 0
        var maxRun = 0
        var cyrillicByteCount = 0
        var highByteCount = 0
        for b in data {
            if b >= 0x80 {
                highByteCount += 1
            }
            if b >= 0xC0 || b == 0xA8 || b == 0xB8 {
                cyrillicByteCount += 1
                currentRun += 1
                if currentRun > maxRun { maxRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        guard highByteCount > 0 else { return false }
        return maxRun >= 3 && Double(cyrillicByteCount) / Double(highByteCount) >= 0.75
    }
}
