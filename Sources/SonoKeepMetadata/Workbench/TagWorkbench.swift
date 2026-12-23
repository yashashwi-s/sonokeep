import Foundation
import SonoKeepCore

public enum CaseStyle: String, Codable, CaseIterable, Sendable, Hashable {
    case titleCase
    case sentenceCase
    case upperCase
    case lowerCase
}

public enum MultiValueOperation: Codable, Sendable, Hashable {
    case replace([String])
    case add([String])
    case remove([String])
}

public struct BatchTagChange: Codable, Sendable, Hashable {
    public var title: String?
    public var artists: MultiValueOperation?
    public var album: String?
    public var albumArtists: MultiValueOperation?
    public var genres: MultiValueOperation?
    public var composers: MultiValueOperation?
    public var work: String?
    public var movement: String?
    public var movementNumber: Int?
    public var movementTotal: Int?
    public var conductors: MultiValueOperation?
    public var performers: MultiValueOperation?
    public var orchestra: String?
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var year: Int?
    public var originalYear: Int?
    public var releaseDate: String?
    public var comment: String?
    public var grouping: String?
    public var copyright: String?
    public var isrc: String?
    public var barcode: String?
    public var catalogNumber: String?
    public var recordLabel: String?
    public var bpm: Int?
    public var musicalKey: String?
    public var isCompilation: Bool?
    public var isGapless: Bool?
    public var sortTitle: String?
    public var sortArtist: String?
    public var sortAlbum: String?
    public var sortAlbumArtist: String?
    public var sortComposer: String?
    public var moods: MultiValueOperation?
    public var styles: MultiValueOperation?
    public var rating: Int?
    public var customFields: [String: MultiValueOperation]

    public init(
        title: String? = nil,
        artists: MultiValueOperation? = nil,
        album: String? = nil,
        albumArtists: MultiValueOperation? = nil,
        genres: MultiValueOperation? = nil,
        composers: MultiValueOperation? = nil,
        work: String? = nil,
        movement: String? = nil,
        movementNumber: Int? = nil,
        movementTotal: Int? = nil,
        conductors: MultiValueOperation? = nil,
        performers: MultiValueOperation? = nil,
        orchestra: String? = nil,
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        year: Int? = nil,
        originalYear: Int? = nil,
        releaseDate: String? = nil,
        comment: String? = nil,
        grouping: String? = nil,
        copyright: String? = nil,
        isrc: String? = nil,
        barcode: String? = nil,
        catalogNumber: String? = nil,
        recordLabel: String? = nil,
        bpm: Int? = nil,
        musicalKey: String? = nil,
        isCompilation: Bool? = nil,
        isGapless: Bool? = nil,
        sortTitle: String? = nil,
        sortArtist: String? = nil,
        sortAlbum: String? = nil,
        sortAlbumArtist: String? = nil,
        sortComposer: String? = nil,
        moods: MultiValueOperation? = nil,
        styles: MultiValueOperation? = nil,
        rating: Int? = nil,
        customFields: [String: MultiValueOperation] = [:]
    ) {
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtists = albumArtists
        self.genres = genres
        self.composers = composers
        self.work = work
        self.movement = movement
        self.movementNumber = movementNumber
        self.movementTotal = movementTotal
        self.conductors = conductors
        self.performers = performers
        self.orchestra = orchestra
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.year = year
        self.originalYear = originalYear
        self.releaseDate = releaseDate
        self.comment = comment
        self.grouping = grouping
        self.copyright = copyright
        self.isrc = isrc
        self.barcode = barcode
        self.catalogNumber = catalogNumber
        self.recordLabel = recordLabel
        self.bpm = bpm
        self.musicalKey = musicalKey
        self.isCompilation = isCompilation
        self.isGapless = isGapless
        self.sortTitle = sortTitle
        self.sortArtist = sortArtist
        self.sortAlbum = sortAlbum
        self.sortAlbumArtist = sortAlbumArtist
        self.sortComposer = sortComposer
        self.moods = moods
        self.styles = styles
        self.rating = rating
        self.customFields = customFields
    }
}

public enum TagWorkbench {

    // MARK: - 1. Batch Edit

    public static func batchEdit(
        tracks: [Track],
        changes: BatchTagChange,
        operationName: String = String(localized: "Batch Tag Edit")
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated: [Track] = []
        updated.reserveCapacity(tracks.count)

        for orig in tracks {
            var t = orig
            if let v = changes.title { t.title = v }
            if let op = changes.artists { t.artists = applyMulti(op, to: t.artists) }
            if let v = changes.album { t.album = v }
            if let op = changes.albumArtists { t.albumArtists = applyMulti(op, to: t.albumArtists) }
            if let op = changes.genres { t.genres = applyMulti(op, to: t.genres) }
            if let op = changes.composers { t.composers = applyMulti(op, to: t.composers) }
            if let v = changes.work { t.work = v.isEmpty ? nil : v }
            if let v = changes.movement { t.movement = v.isEmpty ? nil : v }
            if let v = changes.movementNumber { t.movementNumber = v }
            if let v = changes.movementTotal { t.movementTotal = v }
            if let op = changes.conductors { t.conductors = applyMulti(op, to: t.conductors) }
            if let op = changes.performers { t.performers = applyMulti(op, to: t.performers) }
            if let v = changes.orchestra { t.orchestra = v.isEmpty ? nil : v }
            if let v = changes.trackNumber { t.trackNumber = v }
            if let v = changes.trackTotal { t.trackTotal = v }
            if let v = changes.discNumber { t.discNumber = v }
            if let v = changes.discTotal { t.discTotal = v }
            if let v = changes.year { t.year = v }
            if let v = changes.originalYear { t.originalYear = v }
            if let v = changes.releaseDate { t.releaseDate = v.isEmpty ? nil : v }
            if let v = changes.comment { t.comment = v.isEmpty ? nil : v }
            if let v = changes.grouping { t.grouping = v.isEmpty ? nil : v }
            if let v = changes.copyright { t.copyright = v.isEmpty ? nil : v }
            if let v = changes.isrc { t.isrc = v.isEmpty ? nil : v }
            if let v = changes.barcode { t.barcode = v.isEmpty ? nil : v }
            if let v = changes.catalogNumber { t.catalogNumber = v.isEmpty ? nil : v }
            if let v = changes.recordLabel { t.recordLabel = v.isEmpty ? nil : v }
            if let v = changes.bpm { t.bpm = v }
            if let v = changes.musicalKey { t.musicalKey = v.isEmpty ? nil : v }
            if let v = changes.isCompilation { t.isCompilation = v }
            if let v = changes.isGapless { t.isGapless = v }
            if let v = changes.sortTitle { t.sortTitle = v.isEmpty ? nil : v }
            if let v = changes.sortArtist { t.sortArtist = v.isEmpty ? nil : v }
            if let v = changes.sortAlbum { t.sortAlbum = v.isEmpty ? nil : v }
            if let v = changes.sortAlbumArtist { t.sortAlbumArtist = v.isEmpty ? nil : v }
            if let v = changes.sortComposer { t.sortComposer = v.isEmpty ? nil : v }
            if let op = changes.moods { t.moods = applyMulti(op, to: t.moods) }
            if let op = changes.styles { t.styles = applyMulti(op, to: t.styles) }
            if let v = changes.rating { t.rating = max(0, min(100, v)) }

            for (key, op) in changes.customFields {
                let res = applyMulti(op, to: t.customFields[key] ?? [])
                if res.isEmpty {
                    t.customFields.removeValue(forKey: key)
                } else {
                    t.customFields[key] = res
                }
            }

            updated.append(t)
        }

        let preview = buildDiffPreview(before: tracks, after: updated, operationName: operationName)
        return (updated, preview)
    }

    // MARK: - 2. Regex Find & Replace

    public static func regexFindReplace(
        tracks: [Track],
        fields: [TagField],
        pattern: String,
        replacement: String,
        caseSensitive: Bool = false,
        customKey: String? = nil
    ) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            throw SonoKeepError.invalidExpression("Invalid regex pattern '\(pattern)': \(error.localizedDescription)")
        }

        return transformFields(
            tracks: tracks,
            fields: fields,
            customKey: customKey,
            operationName: String(localized: "Regex Replace '\(pattern)'")
        ) { value in
            let range = NSRange(location: 0, length: (value as NSString).length)
            return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: replacement)
        }
    }

    // MARK: - 3. Case Normalization (Smart Music Title Case, Sentence, Upper, Lower)

    private static let smallTitleWords: Set<String> = [
        "a", "an", "and", "as", "at", "but", "by", "for", "from",
        "in", "into", "nor", "of", "on", "or", "over", "per",
        "so", "the", "to", "up", "via", "with", "yet",
        "feat.", "ft.", "vs.", "vs", "de", "la", "le", "van", "von"
    ]

    private static let musicAcronyms: Set<String> = [
        "DJ", "MC", "UK", "USA", "EP", "LP", "CD", "DVD", "TV",
        "NYC", "BPM", "VIP", "EDM", "IDM", "OST", "BBC", "MTV",
        "FM", "R&B", "HI-RES", "DSD", "FLAC", "ALAC", "WAV"
    ]

    /// Acronyms that collide with common words ("la", "am", "us") — preserve only when already written uppercase.
    private static let caseSensitiveAcronyms: Set<String> = [
        "LA", "AM", "US"
    ]

    private static let romanNumerals: Set<String> = [
        "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII"
    ]

    public static func normalizeStringCase(_ input: String, style: CaseStyle) -> String {
        guard !input.isEmpty else { return input }
        switch style {
        case .upperCase:
            return input.localizedUppercase
        case .lowerCase:
            return input.localizedLowercase
        case .sentenceCase:
            let isShouting = !input.contains(where: \.isLowercase)
            var capitalizeNext = true
            return input.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
                if !isShouting, isSpelledOnPurpose(word) {
                    capitalizeNext = word.last.map { ".!?".contains($0) } ?? false
                    return String(word)
                }
                var result = ""
                for ch in String(word).localizedLowercase {
                    if capitalizeNext && ch.isLetter {
                        result.append(contentsOf: String(ch).localizedUppercase)
                        capitalizeNext = false
                    } else {
                        result.append(ch)
                        if ch == "." || ch == "!" || ch == "?" { capitalizeNext = true }
                    }
                }
                return result
            }.joined(separator: " ")
        case .titleCase:
            return smartMusicTitleCase(input)
        }
    }

    /// "McCartney", "AC/DC", "R.E.M.", "O'Brien" and "iPhone" have a capital inside. In a text that isn't written in
    /// capitals throughout, somebody meant it.
    private static func isSpelledOnPurpose(_ word: some StringProtocol) -> Bool {
        var previous: Character?
        for letter in word {
            if letter.isUppercase, let previous, previous.isLetter || previous.isNumber || ".'’".contains(previous) { return true }
            if letter == "/" || letter == "-", let previous, previous.isUppercase, word.count <= 5 { return true }
            previous = letter
        }
        return false
    }

    private static func smartMusicTitleCase(_ input: String) -> String {
        let isShouting = !input.contains(where: \.isLowercase)
        // Split preserving whitespace sequences
        let rawTokens = input.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var nonEmptyIndices: [Int] = []
        for (i, tok) in rawTokens.enumerated() where !tok.isEmpty {
            nonEmptyIndices.append(i)
        }
        let firstWordIdx = nonEmptyIndices.first ?? 0
        let lastWordIdx = nonEmptyIndices.last ?? max(0, rawTokens.count - 1)

        var outTokens = rawTokens
        var forceCapNext = true

        for i in 0..<rawTokens.count {
            let token = rawTokens[i]
            guard !token.isEmpty else { continue }
            let isEdge = (i == firstWordIdx || i == lastWordIdx || forceCapNext)
            forceCapNext = false

            // Extract leading/trailing wrapper punctuation (e.g., "(feat.", "[live]", "\"hello\"")
            var lead = ""
            var trail = ""
            var core = token

            let leadPunct: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘"]
            let trailPunct: Set<Character> = [")", "]", "}", "\"", "'", "”", "’", ",", ":", ";", "!", "?"]

            while let first = core.first, leadPunct.contains(first) {
                lead.append(first)
                core.removeFirst()
            }
            while let last = core.last, trailPunct.contains(last) {
                trail.insert(last, at: trail.startIndex)
                core.removeLast()
            }

            let isStartOfBracket = !lead.isEmpty
            let endsWithBoundary = trail.contains(":") || core == "-" || core == "–" || core == "—" || core == "/"
            if endsWithBoundary { forceCapNext = true }

            let transformedCore = !isShouting && isSpelledOnPurpose(core)
                ? core
                : titleCaseCoreWord(core, forceCapitalize: isEdge || isStartOfBracket)
            outTokens[i] = lead + transformedCore + trail
        }

        return outTokens.joined(separator: " ")
    }

    private static func titleCaseCoreWord(_ word: String, forceCapitalize: Bool) -> String {
        guard !word.isEmpty else { return word }

        // Handle hyphenated or slash-joined compounds (e.g. "post-rock", "lo-fi", "rock/pop")
        if word.contains("-") && word != "-" {
            let parts = word.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            let upperWhole = word.uppercased()
            if musicAcronyms.contains(upperWhole) { return upperWhole }
            return parts.enumerated().map { idx, part in
                titleCaseCoreWord(part, forceCapitalize: forceCapitalize || idx > 0)
            }.joined(separator: "-")
        }
        if word.contains("/") && word != "/" {
            let parts = word.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.map { titleCaseCoreWord($0, forceCapitalize: true) }.joined(separator: "/")
        }

        let upper = word.uppercased()
        let lower = word.lowercased()

        // Preserve known music acronyms (DJ, MC, UK, EP, LP, R&B, etc.)
        if musicAcronyms.contains(upper) {
            return upper
        }
        if caseSensitiveAcronyms.contains(word) {
            return word
        }

        // Preserve Roman numerals (I through XII) — note single "I" is always capitalized in English too!
        if romanNumerals.contains(upper) {
            // Avoid turning normal lowercase "i" in non-numeral contexts? "I" in English is also uppercase!
            return upper
        }

        // Handle contractions/apostrophes like "don't", "i'm", "'n'"
        if lower == "'n'" || lower == "n'" {
            return lower
        }

        // Small words stay lowercase unless first/last/after colon/opening bracket
        if !forceCapitalize && smallTitleWords.contains(lower) {
            return lower
        }

        // Standard capitalization: capitalize first letter only, leave apostrophe suffixes lowercase (Don't, Rock'n'Roll)
        var chars = Array(lower)
        for idx in chars.indices {
            if chars[idx].isLetter {
                let up = String(chars[idx]).localizedUppercase
                chars.replaceSubrange(idx...idx, with: Array(up))
                break
            }
        }
        return String(chars)
    }

    public static func normalizeCase(
        tracks: [Track],
        fields: [TagField],
        style: CaseStyle,
        customKey: String? = nil
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        transformFields(
            tracks: tracks,
            fields: fields,
            customKey: customKey,
            operationName: String(localized: "Normalize Case (\(style.rawValue))")
        ) { value in
            normalizeStringCase(value, style: style)
        }
    }

    // MARK: - 4. Trim & Normalize Unicode (NFC, strip zero-width, collapse spaces)

    public static func cleanString(_ value: String) -> String {
        let zeroWidthScalars: Set<UInt32> = [0x200B, 0xFEFF, 0x00AD, 0x2060]
        var filtered = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            if zeroWidthScalars.contains(scalar.value) { continue }
            // Joiners change how Hindi, Persian and other words are written, and hold emoji together. After a Latin
            // letter they are only dirt.
            if scalar.value == 0x200C || scalar.value == 0x200D, filtered.last.map({ $0.value < 0x0590 }) ?? true { continue }
            if scalar.value == 0x00A0 { // NBSP -> normal space
                filtered.append(UnicodeScalar(0x20)!)
            } else {
                filtered.append(scalar)
            }
        }
        let nfc = String(filtered).precomposedStringWithCanonicalMapping
        // Collapse repeated horizontal whitespace while preserving intentional newlines (e.g. lyrics/comments)
        let lines = nfc.components(separatedBy: .newlines).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func trimAndNormalizeUnicode(
        tracks: [Track],
        fields: [TagField],
        customKey: String? = nil
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        transformFields(
            tracks: tracks,
            fields: fields,
            customKey: customKey,
            operationName: String(localized: "Trim & Normalize Unicode")
        ) { value in
            cleanString(value)
        }
    }

    // MARK: - 5. Auto-Number Tracks & Discs

    public static func autoNumber(
        tracks: [Track],
        startTrack: Int = 1,
        resetPerDisc: Bool = true,
        setTrackTotals: Bool = true,
        setDiscNumbers: Bool = false
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks

        if resetPerDisc {
            // Group indices by discNumber (defaulting nil -> 1) preserving appearance order
            var discOrder: [Int] = []
            var discBuckets: [Int: [Int]] = [:]
            for (idx, track) in tracks.enumerated() {
                let d = track.discNumber ?? 1
                if discBuckets[d] == nil {
                    discOrder.append(d)
                    discBuckets[d] = []
                }
                discBuckets[d]?.append(idx)
            }
            let totalDiscs = discOrder.count
            for (discPos, discNum) in discOrder.enumerated() {
                guard let indices = discBuckets[discNum] else { continue }
                let totalInDisc = indices.count + (startTrack - 1)
                for (offset, trackIdx) in indices.enumerated() {
                    updated[trackIdx].trackNumber = startTrack + offset
                    if setTrackTotals {
                        updated[trackIdx].trackTotal = totalInDisc
                    }
                    if setDiscNumbers {
                        updated[trackIdx].discNumber = discPos + 1
                        updated[trackIdx].discTotal = totalDiscs
                    }
                }
            }
        } else {
            let total = tracks.count + (startTrack - 1)
            let highestDisc = max(1, tracks.compactMap(\.discNumber).max() ?? 1)
            for idx in updated.indices {
                updated[idx].trackNumber = startTrack + idx
                if setTrackTotals {
                    updated[idx].trackTotal = total
                }
                if setDiscNumbers {
                    if updated[idx].discNumber == nil { updated[idx].discNumber = 1 }
                    updated[idx].discTotal = highestDisc
                }
            }
        }

        let preview = buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Auto-Number Tracks"))
        return (updated, preview)
    }

    // MARK: - 6. Split Artist - Title

    public static func splitArtistTitle(
        tracks: [Track],
        delimiter: String? = nil,
        useRegex: Bool = false,
        swap: Bool = false
    ) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        let regex: NSRegularExpression?
        if useRegex, let delimiter {
            do {
                regex = try NSRegularExpression(pattern: delimiter)
            } catch {
                throw SonoKeepError.invalidExpression("Invalid split regex '\(delimiter)': \(error.localizedDescription)")
            }
        } else {
            regex = nil
        }

        let defaultDelimiters = [" - ", " – ", " — "]
        var updated = tracks

        for i in updated.indices {
            let rawTitle = updated[i].title
            var left: String?
            var right: String?

            if let regex {
                let ns = rawTitle as NSString
                let range = NSRange(location: 0, length: ns.length)
                if let match = regex.firstMatch(in: rawTitle, range: range) {
                    left = ns.substring(to: match.range.location)
                    right = ns.substring(from: match.range.location + match.range.length)
                }
            } else if let delimiter, !delimiter.isEmpty {
                if let r = rawTitle.range(of: delimiter) {
                    left = String(rawTitle[..<r.lowerBound])
                    right = String(rawTitle[r.upperBound...])
                }
            } else {
                for d in defaultDelimiters {
                    if let r = rawTitle.range(of: d) {
                        left = String(rawTitle[..<r.lowerBound])
                        right = String(rawTitle[r.upperBound...])
                        break
                    }
                }
            }

            if let l = left?.trimmingCharacters(in: .whitespacesAndNewlines),
               let r = right?.trimmingCharacters(in: .whitespacesAndNewlines),
               !l.isEmpty, !r.isEmpty {
                let artistVal = swap ? r : l
                let titleVal = swap ? l : r
                updated[i].artists = [artistVal]
                updated[i].title = titleVal
            } else if swap && !updated[i].artists.isEmpty && !updated[i].title.isEmpty {
                // If no delimiter in title and swap requested, swap existing Artist <-> Title
                let oldArtist = updated[i].artistDisplay
                let oldTitle = updated[i].title
                updated[i].artists = [oldTitle]
                updated[i].title = oldArtist
            }
        }

        let preview = buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Split Artist / Title"))
        return (updated, preview)
    }

    // MARK: - 7. Copy or Format Field via Template Engine

    private static let templateTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"%([a-zA-Z0-9_]+)(?::([^%]+))?%"#
    )

    /// Evaluates a format template supporting `%token%` and `%token:modifier%`.
    /// When `evaluateConditionalBlocks` is `true` (e.g. file-organizer path patterns), any bracketed block `[...]`
    /// containing one or more `%token%` placeholders is omitted in its entirety if any direct `%token%` inside it
    /// resolves to an empty string (e.g. `"[%year% - ]%album%"`).
    /// When `evaluateConditionalBlocks` is `false` (default for tag-action templates), literal square brackets
    /// such as `"%artist% [%year%]"` are preserved verbatim.
    public static func formatTemplate(
        _ template: String,
        for track: Track,
        evaluateConditionalBlocks: Bool = false
    ) -> String {
        guard template.contains("%") else { return template }
        if !evaluateConditionalBlocks {
            return expandDirectTokens(in: template, track: track).text
        }
        let chars = Array(template)
        var cursor = 0
        return evaluateTemplateSegment(chars: chars, cursor: &cursor, stopAtCloseBracket: false, track: track).output
    }

    private static func evaluateTemplateSegment(
        chars: [Character],
        cursor: inout Int,
        stopAtCloseBracket: Bool,
        track: Track
    ) -> (output: String, hadDirectToken: Bool, hadEmptyDirectToken: Bool, closedByBracket: Bool) {
        var buffer = ""
        var hadDirectToken = false
        var hadEmptyDirectToken = false

        func flushLiteralAndTokens(_ literal: String) {
            guard !literal.isEmpty else { return }
            let expanded = expandDirectTokens(in: literal, track: track)
            if expanded.tokenCount > 0 {
                hadDirectToken = true
                if expanded.anyEmpty {
                    hadEmptyDirectToken = true
                }
            }
            buffer.append(expanded.text)
        }

        var currentText = ""
        while cursor < chars.count {
            let ch = chars[cursor]
            if ch == "]" && stopAtCloseBracket {
                flushLiteralAndTokens(currentText)
                cursor += 1
                return (buffer, hadDirectToken, hadEmptyDirectToken, true)
            }
            if ch == "[" {
                flushLiteralAndTokens(currentText)
                currentText = ""
                let savedCursor = cursor
                cursor += 1
                let inner = evaluateTemplateSegment(chars: chars, cursor: &cursor, stopAtCloseBracket: true, track: track)
                if inner.closedByBracket {
                    if inner.hadDirectToken {
                        // Conditional block: omit entirely if any direct token inside was empty.
                        if !inner.hadEmptyDirectToken {
                            buffer.append(inner.output)
                        }
                    } else {
                        // Literal bracket text containing no direct tokens (e.g. "[Live]" or wrapper around nested blocks).
                        // If the original substring had no tokens at all, keep literal `[...]`; otherwise keep inner output.
                        let rawInterior = String(chars[(savedCursor + 1)..<(cursor - 1)])
                        if rawInterior.contains("%") {
                            buffer.append(inner.output)
                        } else {
                            buffer.append("[\(inner.output)]")
                        }
                    }
                } else {
                    // Unmatched '[': treat as literal '[' followed by evaluated remainder.
                    buffer.append("[")
                    buffer.append(inner.output)
                }
                continue
            }
            currentText.append(ch)
            cursor += 1
        }

        flushLiteralAndTokens(currentText)
        return (buffer, hadDirectToken, hadEmptyDirectToken, false)
    }

    private static func expandDirectTokens(
        in segment: String,
        track: Track
    ) -> (text: String, tokenCount: Int, anyEmpty: Bool) {
        guard segment.contains("%"), let regex = templateTokenRegex else {
            return (segment, 0, false)
        }
        let ns = segment as NSString
        let matches = regex.matches(in: segment, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return (segment, 0, false)
        }

        var result = segment
        var anyEmpty = false
        for match in matches.reversed() {
            let tokenName = ns.substring(with: match.range(at: 1)).lowercased()
            let modifier: String? = match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2))
                : nil

            let resolved = resolveTemplateToken(name: tokenName, modifier: modifier, track: track)
            if resolved.isEmpty {
                anyEmpty = true
            }
            if let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: resolved)
            }
        }
        return (result, matches.count, anyEmpty)
    }

    private static func resolveTemplateToken(name: String, modifier: String?, track: Track) -> String {
        func formatInt(_ value: Int?, mod: String?) -> String {
            guard let value else { return "" }
            if let mod, mod.hasSuffix("d") {
                let widthStr = mod.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "0"))
                let zeroPad = mod.hasPrefix("0")
                if let width = Int(widthStr), width > 0 {
                    return String(format: zeroPad ? "%0\(width)d" : "%\(width)d", value)
                }
            }
            return "\(value)"
        }

        switch name {
        case "title": return track.title
        case "artist": return track.artistDisplay
        case "albumartist": return track.albumArtistDisplay
        case "album": return track.album
        case "genre": return track.genreDisplay
        case "composer": return track.composerDisplay
        case "conductor": return track.conductorDisplay
        case "performer": return track.performerDisplay
        case "orchestra": return track.orchestra ?? ""
        case "work": return track.work ?? ""
        case "movement": return track.movement ?? ""
        case "movementnumber": return formatInt(track.movementNumber, mod: modifier)
        case "movementtotal": return formatInt(track.movementTotal, mod: modifier)
        case "year": return formatInt(track.year, mod: modifier)
        case "originalyear": return formatInt(track.originalYear, mod: modifier)
        case "releasedate": return track.releaseDate ?? (track.year.map { "\($0)" } ?? "")
        case "track", "tracknumber": return formatInt(track.trackNumber, mod: modifier)
        case "tracktotal": return formatInt(track.trackTotal, mod: modifier)
        case "disc", "discnumber": return formatInt(track.discNumber, mod: modifier)
        case "disctotal": return formatInt(track.discTotal, mod: modifier)
        case "grouping": return track.grouping ?? ""
        case "comment": return track.comment ?? ""
        case "label", "recordlabel": return track.recordLabel ?? ""
        case "catalognumber": return track.catalogNumber ?? ""
        case "bpm": return formatInt(track.bpm, mod: modifier)
        case "key", "musicalkey": return track.musicalKey ?? ""
        case "format": return track.format.displayName
        case "filename": return URL(fileURLWithPath: track.filePath).deletingPathExtension().lastPathComponent
        case "directory": return URL(fileURLWithPath: track.filePath).deletingLastPathComponent().lastPathComponent
        case "custom":
            if let key = modifier {
                if let exact = track.customFields[key] { return exact.joined(separator: "; ") }
                if let ci = track.customFields.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                    return ci.value.joined(separator: "; ")
                }
            }
            return ""
        default:
            return ""
        }
    }

    public static func copyOrFormatField(
        tracks: [Track],
        template: String,
        targetField: TagField,
        customKey: String? = nil
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks
        for i in updated.indices {
            let formatted = formatTemplate(template, for: updated[i])
            setField(targetField, customKey: customKey, value: formatted, on: &updated[i])
        }
        let preview = buildDiffPreview(
            before: tracks,
            after: updated,
            operationName: String(localized: "Format \(targetField.rawValue) from '\(template)'")
        )
        return (updated, preview)
    }

    // MARK: - 8. Generate Sort Tags

    private static let leadingArticles: [String] = [
        "The ", "A ", "An ",
        "Les ", "La ", "Le ", "L'",
        "Der ", "Die ", "Das ", "Ein ", "Eine ",
        "El ", "Los ", "Las ",
        "Il ", "Lo ", "Gli "
    ]

    private static let nameParticles: Set<String> = [
        "van", "von", "de", "del", "della", "di", "du", "la", "le", "da", "dos", "das", "st.", "saint"
    ]

    public static func makeSortValue(_ value: String, invertPersonName: Bool) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Check leading articles (case-insensitive)
        for article in leadingArticles {
            if trimmed.lowercased().hasPrefix(article.lowercased()), trimmed.count > article.count {
                let remainder = String(trimmed.dropFirst(article.count)).trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    let cleanArticle = article.trimmingCharacters(in: .whitespaces)
                    return "\(remainder), \(cleanArticle)"
                }
            }
        }

        if invertPersonName {
            // Avoid inverting band/orchestra names containing keywords or already comma-inverted
            if trimmed.contains(",") || trimmed.contains("&") { return trimmed }
            let bandWords: Set<String> = ["orchestra", "quartet", "trio", "ensemble", "philharmonic", "symphony", "band", "choir", "chorus", "duo", "group", "collective", "project", "records", "various", "artists"]
            let words = trimmed.split(separator: " ").map(String.init)
            guard words.count >= 2 && words.count <= 4 else { return trimmed }
            if words.contains(where: { bandWords.contains($0.lowercased()) }) { return trimmed }

            // Include noble particle with surname or first names? Standard classical: "Beethoven, Ludwig van"
            let last = words.last!
            let rest = words.dropLast().joined(separator: " ")
            return "\(last), \(rest)"
        }

        return trimmed
    }

    public static func generateSortTags(
        tracks: [Track],
        invertPersonNames: Bool = false
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks
        for i in updated.indices {
            if !updated[i].title.isEmpty {
                let sortT = makeSortValue(updated[i].title, invertPersonName: false)
                if sortT != updated[i].title { updated[i].sortTitle = sortT }
            }
            if !updated[i].album.isEmpty {
                let sortAlb = makeSortValue(updated[i].album, invertPersonName: false)
                if sortAlb != updated[i].album { updated[i].sortAlbum = sortAlb }
            }
            if let primaryArtist = updated[i].artists.first, !primaryArtist.isEmpty {
                let sortArt = makeSortValue(primaryArtist, invertPersonName: invertPersonNames)
                if sortArt != primaryArtist { updated[i].sortArtist = sortArt }
            }
            if let primaryAA = updated[i].albumArtists.first, !primaryAA.isEmpty {
                let sortAA = makeSortValue(primaryAA, invertPersonName: invertPersonNames)
                if sortAA != primaryAA { updated[i].sortAlbumArtist = sortAA }
            }
            if let primaryComposer = updated[i].composers.first, !primaryComposer.isEmpty {
                let sortComp = makeSortValue(primaryComposer, invertPersonName: invertPersonNames)
                if sortComp != primaryComposer { updated[i].sortComposer = sortComp }
            }
        }

        let preview = buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Generate Sort Tags"))
        return (updated, preview)
    }

    // MARK: - 9. Tag from Filename / Path Pattern

    public static func tagFromFilename(
        tracks: [Track],
        pattern: String
    ) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        // Parse placeholders in pattern into a regex with capturing groups
        let tokenRegex = try NSRegularExpression(pattern: #"%([a-zA-Z0-9_]+)%"#)
        let nsPattern = pattern as NSString
        let matches = tokenRegex.matches(in: pattern, range: NSRange(location: 0, length: nsPattern.length))

        guard !matches.isEmpty else {
            throw SonoKeepError.invalidExpression(String(localized: "Filename pattern must contain at least one placeholder like %title% or %artist%"))
        }

        var regexStr = "^"
        var captureTokens: [String] = []
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let literal = nsPattern.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                regexStr += NSRegularExpression.escapedPattern(for: literal)
            }
            let token = nsPattern.substring(with: match.range(at: 1)).lowercased()
            captureTokens.append(token)
            switch token {
            case "year", "originalyear":
                regexStr += #"(\d{4})"#
            case "track", "tracknumber", "disc", "discnumber", "bpm":
                regexStr += #"(\d+)"#
            case "dummy":
                regexStr += #"([^/]*?)"#
            default:
                regexStr += #"([^/]+?)"#
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsPattern.length {
            let tail = nsPattern.substring(from: cursor)
            regexStr += NSRegularExpression.escapedPattern(for: tail)
        }
        regexStr += "$"

        let compiledRegex = try NSRegularExpression(pattern: regexStr)
        let segmentCount = pattern.split(separator: "/").count

        var updated = tracks
        var warnings: [String] = []

        for i in updated.indices {
            let url = URL(fileURLWithPath: updated[i].filePath)
            let pathWithoutExt = url.deletingPathExtension().path
            let components = pathWithoutExt.split(separator: "/").map(String.init)
            let relevantComponents = components.suffix(segmentCount)
            let subject = relevantComponents.joined(separator: "/")

            let nsSubject = subject as NSString
            guard let match = compiledRegex.firstMatch(in: subject, range: NSRange(location: 0, length: nsSubject.length)) else {
                warnings.append(String(localized: "No pattern match for '\(subject)'"))
                continue
            }

            for (idx, token) in captureTokens.enumerated() {
                let groupRange = match.range(at: idx + 1)
                guard groupRange.location != NSNotFound else { continue }
                let captured = nsSubject.substring(with: groupRange).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !captured.isEmpty else { continue }

                switch token {
                case "title": updated[i].title = captured
                case "artist": updated[i].artists = TagParseHelpers.splitMultiValues(captured)
                case "albumartist": updated[i].albumArtists = TagParseHelpers.splitMultiValues(captured)
                case "album": updated[i].album = captured
                case "genre": updated[i].genres = TagParseHelpers.splitMultiValues(captured)
                case "composer": updated[i].composers = TagParseHelpers.splitMultiValues(captured)
                case "conductor": updated[i].conductors = TagParseHelpers.splitMultiValues(captured)
                case "work": updated[i].work = captured
                case "movement": updated[i].movement = captured
                case "year": if let y = Int(captured) { updated[i].year = y }
                case "originalyear": if let y = Int(captured) { updated[i].originalYear = y }
                case "track", "tracknumber": if let n = Int(captured) { updated[i].trackNumber = n }
                case "disc", "discnumber": if let n = Int(captured) { updated[i].discNumber = n }
                case "bpm": if let b = Int(captured) { updated[i].bpm = b }
                case "dummy": break
                default: break
                }
            }
        }

        var preview = buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Tag from Filename '\(pattern)'"))
        preview.warnings = warnings
        return (updated, preview)
    }

    // MARK: - Field Access & Diff Computation

    private static func applyMulti(_ op: MultiValueOperation, to current: [String]) -> [String] {
        switch op {
        case .replace(let newVals):
            return newVals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        case .add(let additions):
            var result = current
            TagParseHelpers.appendUnique(additions, to: &result)
            return result
        case .remove(let removals):
            let remSet = Set(removals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            return current.filter { !remSet.contains($0.lowercased()) }
        }
    }

    private static func transformFields(
        tracks: [Track],
        fields: [TagField],
        customKey: String?,
        operationName: String,
        transform: (String) -> String
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks
        for i in updated.indices {
            for field in fields {
                switch field {
                case .title: updated[i].title = transform(updated[i].title)
                case .artist: updated[i].artists = updated[i].artists.map(transform).filter { !$0.isEmpty }
                case .album: updated[i].album = transform(updated[i].album)
                case .albumArtist: updated[i].albumArtists = updated[i].albumArtists.map(transform).filter { !$0.isEmpty }
                case .genre: updated[i].genres = updated[i].genres.map(transform).filter { !$0.isEmpty }
                case .composer: updated[i].composers = updated[i].composers.map(transform).filter { !$0.isEmpty }
                case .work: updated[i].work = updated[i].work.map(transform)
                case .movement: updated[i].movement = updated[i].movement.map(transform)
                case .conductor: updated[i].conductors = updated[i].conductors.map(transform).filter { !$0.isEmpty }
                case .performer: updated[i].performers = updated[i].performers.map(transform).filter { !$0.isEmpty }
                case .orchestra: updated[i].orchestra = updated[i].orchestra.map(transform)
                case .comment: updated[i].comment = updated[i].comment.map(transform)
                case .grouping: updated[i].grouping = updated[i].grouping.map(transform)
                case .copyright: updated[i].copyright = updated[i].copyright.map(transform)
                case .recordLabel: updated[i].recordLabel = updated[i].recordLabel.map(transform)
                case .mood: updated[i].moods = updated[i].moods.map(transform).filter { !$0.isEmpty }
                case .style: updated[i].styles = updated[i].styles.map(transform).filter { !$0.isEmpty }
                case .sortTitle: updated[i].sortTitle = updated[i].sortTitle.map(transform)
                case .sortArtist: updated[i].sortArtist = updated[i].sortArtist.map(transform)
                case .sortAlbum: updated[i].sortAlbum = updated[i].sortAlbum.map(transform)
                case .sortAlbumArtist: updated[i].sortAlbumArtist = updated[i].sortAlbumArtist.map(transform)
                case .sortComposer: updated[i].sortComposer = updated[i].sortComposer.map(transform)
                case .lyricsPlain: updated[i].lyricsPlain = updated[i].lyricsPlain.map(transform)
                case .lyricsSynced: updated[i].lyricsSyncedLRC = updated[i].lyricsSyncedLRC.map(transform)
                case .custom:
                    if let key = customKey, let vals = updated[i].customFields[key] {
                        updated[i].customFields[key] = vals.map(transform).filter { !$0.isEmpty }
                    }
                default:
                    break
                }
            }
        }
        let preview = buildDiffPreview(before: tracks, after: updated, operationName: operationName)
        return (updated, preview)
    }

    public static func setField(_ field: TagField, customKey: String? = nil, value: String, on track: inout Track) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .title: track.title = value
        case .artist: track.artists = TagParseHelpers.splitMultiValues(value)
        case .album: track.album = value
        case .albumArtist: track.albumArtists = TagParseHelpers.splitMultiValues(value)
        case .genre: track.genres = TagParseHelpers.splitMultiValues(value)
        case .composer: track.composers = TagParseHelpers.splitMultiValues(value)
        case .work: track.work = trimmed.isEmpty ? nil : trimmed
        case .movement: track.movement = trimmed.isEmpty ? nil : trimmed
        case .movementNumber: track.movementNumber = Int(trimmed)
        case .movementTotal: track.movementTotal = Int(trimmed)
        case .conductor: track.conductors = TagParseHelpers.splitMultiValues(value)
        case .performer: track.performers = TagParseHelpers.splitMultiValues(value)
        case .orchestra: track.orchestra = trimmed.isEmpty ? nil : trimmed
        case .trackNumber: track.trackNumber = Int(trimmed)
        case .trackTotal: track.trackTotal = Int(trimmed)
        case .discNumber: track.discNumber = Int(trimmed)
        case .discTotal: track.discTotal = Int(trimmed)
        case .year: track.year = Int(trimmed)
        case .originalYear: track.originalYear = Int(trimmed)
        case .releaseDate: track.releaseDate = trimmed.isEmpty ? nil : trimmed
        case .comment: track.comment = value.isEmpty ? nil : value
        case .grouping: track.grouping = trimmed.isEmpty ? nil : trimmed
        case .copyright: track.copyright = trimmed.isEmpty ? nil : trimmed
        case .isrc: track.isrc = trimmed.isEmpty ? nil : trimmed
        case .barcode: track.barcode = trimmed.isEmpty ? nil : trimmed
        case .catalogNumber: track.catalogNumber = trimmed.isEmpty ? nil : trimmed
        case .recordLabel: track.recordLabel = trimmed.isEmpty ? nil : trimmed
        case .bpm: track.bpm = Int(trimmed)
        case .musicalKey: track.musicalKey = trimmed.isEmpty ? nil : trimmed
        case .mood: track.moods = TagParseHelpers.splitMultiValues(value)
        case .style: track.styles = TagParseHelpers.splitMultiValues(value)
        case .sortTitle: track.sortTitle = trimmed.isEmpty ? nil : trimmed
        case .sortArtist: track.sortArtist = trimmed.isEmpty ? nil : trimmed
        case .sortAlbum: track.sortAlbum = trimmed.isEmpty ? nil : trimmed
        case .sortAlbumArtist: track.sortAlbumArtist = trimmed.isEmpty ? nil : trimmed
        case .sortComposer: track.sortComposer = trimmed.isEmpty ? nil : trimmed
        case .lyricsPlain:
            track.lyricsPlain = value.isEmpty ? nil : value
            track.hasLyricsFlag = (track.lyricsPlain != nil || track.lyricsSyncedLRC != nil)
        case .lyricsSynced:
            track.lyricsSyncedLRC = value.isEmpty ? nil : value
            track.hasLyricsFlag = (track.lyricsPlain != nil || track.lyricsSyncedLRC != nil)
        case .rating: if let r = Int(trimmed) { track.rating = max(0, min(100, r)) }
        case .playCount: if let p = Int(trimmed) { track.playCount = max(0, p) }
        case .compilation: track.isCompilation = TagParseHelpers.parseBoolFlag(trimmed)
        case .custom:
            if let key = customKey, !key.isEmpty {
                let vals = TagParseHelpers.splitMultiValues(value)
                if vals.isEmpty {
                    track.customFields.removeValue(forKey: key)
                } else {
                    track.customFields[key] = vals
                }
            }
        }
    }

    public static func getFieldDisplay(_ field: TagField, customKey: String? = nil, on track: Track) -> String {
        switch field {
        case .title: return track.title
        case .artist: return track.artistDisplay
        case .album: return track.album
        case .albumArtist: return track.albumArtists.joined(separator: "; ")
        case .genre: return track.genreDisplay
        case .composer: return track.composerDisplay
        case .work: return track.work ?? ""
        case .movement: return track.movement ?? ""
        case .movementNumber: return track.movementNumber.map(String.init) ?? ""
        case .movementTotal: return track.movementTotal.map(String.init) ?? ""
        case .conductor: return track.conductorDisplay
        case .performer: return track.performerDisplay
        case .orchestra: return track.orchestra ?? ""
        case .trackNumber: return track.trackNumber.map(String.init) ?? ""
        case .trackTotal: return track.trackTotal.map(String.init) ?? ""
        case .discNumber: return track.discNumber.map(String.init) ?? ""
        case .discTotal: return track.discTotal.map(String.init) ?? ""
        case .year: return track.year.map(String.init) ?? ""
        case .originalYear: return track.originalYear.map(String.init) ?? ""
        case .releaseDate: return track.releaseDate ?? ""
        case .comment: return track.comment ?? ""
        case .grouping: return track.grouping ?? ""
        case .copyright: return track.copyright ?? ""
        case .isrc: return track.isrc ?? ""
        case .barcode: return track.barcode ?? ""
        case .catalogNumber: return track.catalogNumber ?? ""
        case .recordLabel: return track.recordLabel ?? ""
        case .bpm: return track.bpm.map(String.init) ?? ""
        case .musicalKey: return track.musicalKey ?? ""
        case .mood: return track.moods.joined(separator: "; ")
        case .style: return track.styles.joined(separator: "; ")
        case .sortTitle: return track.sortTitle ?? ""
        case .sortArtist: return track.sortArtist ?? ""
        case .sortAlbum: return track.sortAlbum ?? ""
        case .sortAlbumArtist: return track.sortAlbumArtist ?? ""
        case .sortComposer: return track.sortComposer ?? ""
        case .lyricsPlain: return track.lyricsPlain ?? ""
        case .lyricsSynced: return track.lyricsSyncedLRC ?? ""
        case .rating: return "\(track.rating)"
        case .playCount: return "\(track.playCount)"
        case .compilation: return track.isCompilation ? "Yes" : "No"
        case .custom:
            if let key = customKey {
                return (track.customFields[key] ?? []).joined(separator: "; ")
            }
            return ""
        }
    }

    public static func buildDiffPreview(
        before: [Track],
        after: [Track],
        operationName: String
    ) -> TagDiffPreview {
        var entries: [TagDiffEntry] = []
        let standardFields = TagField.allCases.filter { $0 != .custom }

        for (oldTrack, newTrack) in zip(before, after) {
            for field in standardFields {
                let oldVal = getFieldDisplay(field, on: oldTrack)
                let newVal = getFieldDisplay(field, on: newTrack)
                if oldVal != newVal {
                    entries.append(TagDiffEntry(
                        trackID: oldTrack.id,
                        trackDisplayTitle: oldTrack.displayTitle,
                        filePath: oldTrack.filePath,
                        field: field,
                        oldValue: oldVal,
                        newValue: newVal
                    ))
                }
            }
            let allCustomKeys = Set(oldTrack.customFields.keys).union(newTrack.customFields.keys).sorted()
            for key in allCustomKeys {
                let oldVal = (oldTrack.customFields[key] ?? []).joined(separator: "; ")
                let newVal = (newTrack.customFields[key] ?? []).joined(separator: "; ")
                if oldVal != newVal {
                    entries.append(TagDiffEntry(
                        trackID: oldTrack.id,
                        trackDisplayTitle: oldTrack.displayTitle,
                        filePath: oldTrack.filePath,
                        field: .custom,
                        customKey: key,
                        oldValue: oldVal,
                        newValue: newVal
                    ))
                }
            }
        }

        return TagDiffPreview(operationName: operationName, entries: entries)
    }
}
