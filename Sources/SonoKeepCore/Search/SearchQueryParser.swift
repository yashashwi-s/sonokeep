import Foundation

// MARK: - Search Query AST Types

public enum SearchNumericConstraint: Sendable, Hashable {
    case equal(Double)
    case notEqual(Double)
    case greaterThan(Double)
    case greaterThanOrEqual(Double)
    case lessThan(Double)
    case lessThanOrEqual(Double)
    case range(Double, Double)

    public func matches(_ value: Double) -> Bool {
        switch self {
        case .equal(let target):
            return abs(value - target) < 1e-9
        case .notEqual(let target):
            return abs(value - target) >= 1e-9
        case .greaterThan(let target):
            return value > target
        case .greaterThanOrEqual(let target):
            return value >= target
        case .lessThan(let target):
            return value < target
        case .lessThanOrEqual(let target):
            return value <= target
        case .range(let low, let high):
            return value >= low && value <= high
        }
    }
}

public struct SearchRegex: Sendable, Hashable {
    public let pattern: String
    public let caseInsensitive: Bool
    public let multiline: Bool
    public let dotMatchesNewlines: Bool

    public init(
        pattern: String,
        caseInsensitive: Bool = true,
        multiline: Bool = false,
        dotMatchesNewlines: Bool = false
    ) {
        self.pattern = pattern
        self.caseInsensitive = caseInsensitive
        self.multiline = multiline
        self.dotMatchesNewlines = dotMatchesNewlines
    }

    public static let maxSafePatternLength = 256
    public static let maxSafeInputUTF16Length = 4096

    /// Static ReDoS guard rejecting overly long patterns, backreferences, and nested quantifiers
    /// (such as `(a+)+`, `([a-zA-Z]+)*`, `(a|aa)+`) that trigger catastrophic NFA backtracking.
    public static func isSafePattern(_ pattern: String) -> Bool {
        guard !pattern.isEmpty, pattern.count <= maxSafePatternLength else { return false }
        let chars = Array(pattern)
        let n = chars.count
        var i = 0
        var inCharClass = false

        struct GroupFrame {
            var hasQuantifier = false
            var hasAlternation = false
        }
        var stack: [GroupFrame] = []

        func readQuantifierIsUnboundedOrRepeating(at idx: Int) -> (isQuantifier: Bool, isRepeating: Bool, nextIdx: Int) {
            guard idx < n else { return (false, false, idx) }
            let c = chars[idx]
            if c == "+" || c == "*" {
                var next = idx + 1
                if next < n && (chars[next] == "?" || chars[next] == "+") { next += 1 }
                return (true, true, next)
            }
            if c == "?" {
                var next = idx + 1
                if next < n && (chars[next] == "?" || chars[next] == "+") { next += 1 }
                return (true, false, next)
            }
            if c == "{" {
                var j = idx + 1
                var sawDigit = false
                var num1 = 0
                var sawComma = false
                var num2: Int? = nil
                while j < n && chars[j].isASCII && chars[j].isNumber {
                    sawDigit = true
                    num1 = min(10_000, num1 * 10 + Int(chars[j].asciiValue! - 48))
                    j += 1
                }
                if sawDigit && j < n && chars[j] == "," {
                    sawComma = true
                    j += 1
                    var val2 = 0
                    var sawSecond = false
                    while j < n && chars[j].isASCII && chars[j].isNumber {
                        sawSecond = true
                        val2 = min(10_000, val2 * 10 + Int(chars[j].asciiValue! - 48))
                        j += 1
                    }
                    if sawSecond { num2 = val2 }
                }
                if sawDigit && j < n && chars[j] == "}" {
                    var next = j + 1
                    if next < n && (chars[next] == "?" || chars[next] == "+") { next += 1 }
                    let repeats = sawComma ? (num2 == nil || (num2 ?? 0) > 1) : (num1 > 1)
                    return (true, repeats, next)
                }
            }
            return (false, false, idx)
        }

        while i < n {
            let c = chars[i]
            if c == "\\" {
                guard i + 1 < n else { return false }
                let nextChar = chars[i + 1]
                // Reject numbered backreferences (\1..\9) outside character classes.
                if !inCharClass, nextChar >= "1", nextChar <= "9" {
                    return false
                }
                i += 2
                continue
            }
            if inCharClass {
                if c == "]" { inCharClass = false }
                i += 1
                continue
            }
            switch c {
            case "[":
                inCharClass = true
                i += 1
                if i < n && chars[i] == "^" { i += 1 }
                if i < n && chars[i] == "]" { i += 1 }
            case "(":
                stack.append(GroupFrame())
                i += 1
            case "|":
                if !stack.isEmpty {
                    stack[stack.count - 1].hasAlternation = true
                }
                i += 1
            case ")":
                guard let closed = stack.popLast() else {
                    i += 1
                    continue
                }
                i += 1
                let q = readQuantifierIsUnboundedOrRepeating(at: i)
                if q.isQuantifier {
                    if q.isRepeating && (closed.hasQuantifier || closed.hasAlternation) {
                        return false
                    }
                    if !stack.isEmpty {
                        if q.isRepeating || closed.hasQuantifier {
                            stack[stack.count - 1].hasQuantifier = true
                        }
                        if closed.hasAlternation {
                            stack[stack.count - 1].hasAlternation = true
                        }
                    }
                    i = q.nextIdx
                } else if !stack.isEmpty {
                    if closed.hasQuantifier {
                        stack[stack.count - 1].hasQuantifier = true
                    }
                    if closed.hasAlternation {
                        stack[stack.count - 1].hasAlternation = true
                    }
                }
            default:
                let q = readQuantifierIsUnboundedOrRepeating(at: i)
                if q.isQuantifier {
                    if q.isRepeating && !stack.isEmpty {
                        stack[stack.count - 1].hasQuantifier = true
                    }
                    i = q.nextIdx
                } else {
                    i += 1
                }
            }
        }
        return true
    }

    public func compiled() throws -> NSRegularExpression {
        guard Self.isSafePattern(pattern) else {
            throw SonoKeepError.invalidQuery("Unsafe or overly complex regular expression: \(pattern)")
        }
        var options: NSRegularExpression.Options = []
        if caseInsensitive { options.insert(.caseInsensitive) }
        if multiline { options.insert(.anchorsMatchLines) }
        if dotMatchesNewlines { options.insert(.dotMatchesLineSeparators) }
        return try NSRegularExpression(pattern: pattern, options: options)
    }

    public func matches(_ text: String) -> Bool {
        guard let regex = SearchRegexCache.shared.regex(for: self) else { return false }
        let utf16Length = (text as NSString).length
        let boundedLength = min(utf16Length, Self.maxSafeInputUTF16Length)
        let range = NSRange(location: 0, length: boundedLength)
        return regex.firstMatch(in: text, range: range) != nil
    }
}

private final class SearchRegexCache: @unchecked Sendable {
    private enum CachedEntry {
        case compiled(NSRegularExpression)
        case invalid
    }

    static let shared = SearchRegexCache()
    private let lock = NSLock()
    private var cache: [SearchRegex: CachedEntry] = [:]

    func regex(for spec: SearchRegex) -> NSRegularExpression? {
        lock.lock()
        if let existing = cache[spec] {
            lock.unlock()
            switch existing {
            case .compiled(let regex): return regex
            case .invalid: return nil
            }
        }
        lock.unlock()

        let compiled = try? spec.compiled()
        lock.lock()
        if cache.count > 256 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[spec] = compiled.map(CachedEntry.compiled) ?? .invalid
        lock.unlock()
        return compiled
    }
}

public enum SearchTextMatcher: Sendable, Hashable {
    case contains(String)
    case regex(SearchRegex)

    public func matches(_ text: String) -> Bool {
        switch self {
        case .contains(let needle):
            if needle.isEmpty { return true }
            return PlainText.isFound(needle, in: text)
        case .regex(let spec):
            return spec.matches(text)
        }
    }

    public func matchesAny(_ values: [String]) -> Bool {
        if values.isEmpty {
            if case .contains(let needle) = self, needle.isEmpty { return true }
            return false
        }
        for value in values {
            if matches(value) { return true }
        }
        if values.count > 1 {
            return matches(values.joined(separator: "; "))
        }
        return false
    }
}

public enum SearchHasAttribute: String, Sendable, Hashable, CaseIterable {
    case artwork
    case lyrics
    case replayGain = "replaygain"
    case frontCover = "frontcover"
    case backCover = "backcover"
    case booklet
}

/// Relative-date / play-state constraint for `added:` and `played:` search filters.
/// Age constraints compare elapsed seconds (`referenceDate - trackDate`).
public enum SearchRelativeDateConstraint: Sendable, Hashable {
    case never
    case any
    case age(SearchNumericConstraint)
}

public enum SearchField: Sendable, Hashable {
    case title
    case artist
    case album
    case albumArtist
    case genre
    case composer
    case work
    case movement
    case conductor
    case performer
    case orchestra
    case year
    case originalYear
    case decade
    case dateAdded
    case lastPlayed
    case format
    case bitrate
    case sampleRate
    case bitDepth
    case rating
    case plays
    case skips
    case bpm
    case duration
    case dynamicRange
    case integrity
    case path
    case source
    case label
    case comment
    case grouping
    case mood
    case style
    case hiRes
    case lossless
    case offline
    case corrupt
    case loved
    case compilation
    case cue
    case has
    case virtual(key: String)
    case custom(key: String)
}

public enum SearchTerm: Sendable, Hashable {
    case freeText(String, isPhrase: Bool)
    case freeRegex(SearchRegex)
    case textField(SearchField, SearchTextMatcher)
    case numericField(SearchField, SearchNumericConstraint)
    case relativeDateField(SearchField, SearchRelativeDateConstraint)
    case boolField(SearchField, Bool)
    case hasAttribute(SearchHasAttribute)
    case virtualTag(key: String, matcher: SearchTextMatcher, numeric: SearchNumericConstraint?)
    case customField(key: String, matcher: SearchTextMatcher, numeric: SearchNumericConstraint?)
}

public indirect enum SearchExpression: Sendable, Hashable {
    case term(SearchTerm)
    case not(SearchExpression)
    case and([SearchExpression])
    case or([SearchExpression])
}

/// Optional SQL pre-filter hint extracted from top-level positive conjuncts of a `SearchQuery`.
public enum SearchSQLPrefilter: Sendable, Hashable {
    case year(SearchNumericConstraint)
    case originalYear(SearchNumericConstraint)
    case rating(SearchNumericConstraint)
    case plays(SearchNumericConstraint)
    case skips(SearchNumericConstraint)
    case bitrate(SearchNumericConstraint)
    case sampleRate(SearchNumericConstraint)
    case bitDepth(SearchNumericConstraint)
    case bpm(SearchNumericConstraint)
    case duration(SearchNumericConstraint)
    case dynamicRange(SearchNumericConstraint)
    case isHiRes(Bool)
    case isLossless(Bool)
    case isOffline(Bool)
    case isCorrupt(Bool)
    case isLoved(Bool)
    case isCompilation(Bool)
    case hasArtwork(Bool)
    case hasLyrics(Bool)
    case hasReplayGain(Bool)
    case formats([String])
}

/// Column scope for SQL `LIKE` pre-filtering on CJK / non-FTS fallback queries.
public enum SearchSQLLikeScope: Sendable, Hashable {
    case anyText
    case title
    case artist
    case album
    case albumArtist
    case genre
    case composer
    case work
    case movement
    case conductor
    case performer
    case orchestra
    case comment
    case grouping
    case label
    case mood
    case style
    case path
    case customField
}

/// Sound SQL `LIKE` pre-filter AST extracted from positive CJK text terms when FTS5 cannot be used.
public indirect enum SearchSQLLikePrefilter: Sendable, Hashable {
    case match(scope: SearchSQLLikeScope, needle: String)
    case and([SearchSQLLikePrefilter])
    case or([SearchSQLLikePrefilter])
}

// MARK: - Parsed Search Query

public struct SearchQuery: Sendable, Hashable {
    public let rawQuery: String
    public let root: SearchExpression?

    public init(rawQuery: String, root: SearchExpression?) {
        self.rawQuery = rawQuery
        self.root = root
    }

    public var isEmpty: Bool { root == nil }

    /// True for an empty query and for plain words, which only look at a track's text.
    public var isFreeTextOnly: Bool {
        guard let root else { return true }
        return Self.isFreeTextOnly(root)
    }

    private static func isFreeTextOnly(_ expression: SearchExpression) -> Bool {
        switch expression {
        case .term(.freeText), .term(.freeRegex): return true
        case .term: return false
        case .not(let inner): return isFreeTextOnly(inner)
        case .and(let items), .or(let items): return items.allSatisfy(isFreeTextOnly)
        }
    }

    /// Returns true if any predicate in this query references a `virtual:<key>:<val>` tag.
    public var referencesVirtualTags: Bool { !virtualTagKeys.isEmpty }

    /// The custom tags this query asks for, in lower case. A search works out only these for each song.
    public var virtualTagKeys: Set<String> {
        root.map(Self.virtualTagKeys) ?? []
    }

    /// Returns true if any predicate in this query references `source:` or free-text/free-regex terms.
    public var referencesSourcesOrFreeText: Bool {
        guard let root else { return false }
        return Self.expressionReferencesSourcesOrFreeText(root)
    }

    /// Returns true if any free-text or text-field token contains CJK characters where FTS5 unicode61 might not split mid-word.
    public var containsCJKTextTerms: Bool {
        guard let root else { return false }
        return Self.expressionContainsCJK(root)
    }

    /// Returns true if the query contains positive free-text or text-field terms that prefix-only FTS5
    /// matching could miss (such as mid-word substrings or source names).
    public var mayMissPrefixFTS: Bool {
        guard let root else { return false }
        return Self.expressionMayMissPrefixFTS(root)
    }

    /// Returns true when every predicate in this query is faithfully enforced by SQLite FTS5 + SQL prefilters
    /// without requiring Swift-side regex, negation, CJK, or virtual-tag post-verification.
    public var isPureFTSAndSQLFilterable: Bool {
        guard let root else { return true }
        return !containsCJKTextTerms && isExpressionPureFTSAndSQL(root)
    }

    private func isExpressionPureFTSAndSQL(_ expr: SearchExpression) -> Bool {
        switch expr {
        case .not:
            return false
        case .and(let items):
            return !items.isEmpty && items.allSatisfy(isExpressionPureFTSAndSQL)
        case .or(let items):
            // Only pure when every OR branch is pure FTS (SQL prefilters only apply to top-level ANDs).
            return !items.isEmpty && items.allSatisfy(isExpressionPureFTSOnly)
        case .term(let term):
            return isTermPureFTSAndSQL(term)
        }
    }

    private func isExpressionPureFTSOnly(_ expr: SearchExpression) -> Bool {
        switch expr {
        case .term(let term):
            switch term {
            case .freeText:
                return isExactInFTS(term)
            case .textField(let field, .contains):
                return field != .format && field != .albumArtist && field != .source && isExactInFTS(term)
            default:
                return false
            }
        case .and(let items), .or(let items):
            return !items.isEmpty && items.allSatisfy(isExpressionPureFTSOnly)
        case .not:
            return false
        }
    }

    /// The word index drops every sign and space: "C/" finds "Café" there, and "Love Blue" finds "Love-Blue".
    /// Only one word of letters and digits needs no second look at the songs.
    private func isExactInFTS(_ term: SearchTerm) -> Bool {
        let text: String
        switch term {
        case .freeText(let raw, _), .textField(_, .contains(let raw)): text = raw
        default: return false
        }
        return text.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) && ftsForTerm(term) != nil
    }

    private func isTermPureFTSAndSQL(_ term: SearchTerm) -> Bool {
        switch term {
        case .freeText:
            return isExactInFTS(term)
        case .freeRegex, .virtualTag, .customField, .relativeDateField:
            return false
        case .textField(let field, let matcher):
            guard case .contains(let raw) = matcher else { return false }
            if field == .format {
                let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if ["lossless", "lossy", "dsd", "wav"].contains(lower) { return true }
                if let fmt = AudioFormat(rawValue: lower), fmt != .unknown { return true }
                return false
            }
            if field == .albumArtist || field == .source {
                return false
            }
            return isExactInFTS(term)
        case .numericField(let field, _):
            switch field {
            case .year, .decade, .originalYear, .rating, .plays, .skips,
                 .bitrate, .sampleRate, .bitDepth, .bpm, .duration, .dynamicRange:
                return true
            default:
                return false
            }
        case .boolField(let field, _):
            switch field {
            case .hiRes, .lossless, .offline, .corrupt, .loved, .compilation:
                return true
            default:
                return false
            }
        case .hasAttribute(let attr):
            switch attr {
            case .artwork, .lyrics, .replayGain:
                return true
            case .frontCover, .backCover, .booklet:
                return false
            }
        }
    }

    /// Exact in-memory evaluator supporting all field scopes, ranges, regexes, boolean logic, relative dates, and virtual tags.
    public func matches(
        track: Track,
        virtualTags: [String: String] = [:],
        sourceName: String? = nil,
        referenceDate: Date = Date()
    ) -> Bool {
        guard let root else { return true }
        return evaluate(root, track: track, virtualTags: virtualTags, sourceName: sourceName, referenceDate: referenceDate)
    }

    /// Extracts an FTS5 `MATCH` query from positive free-text / text-field terms for fast SQLite pre-filtering.
    /// Returns `nil` if the query cannot be safely pre-filtered via FTS5 without false negatives.
    public func ftsMatchQuery() -> String? {
        guard let root else { return nil }
        return buildFTS(root, allowPrefix: true)
    }

    /// Extracts top-level positive SQL column constraints for fast indexed pre-filtering in `LibraryDatabase`.
    public func sqlPrefilters() -> [SearchSQLPrefilter] {
        guard let root else { return [] }
        var hints: [SearchSQLPrefilter] = []
        collectSQLPrefilters(root, into: &hints)
        return hints
    }

    /// M3: Extracts a sound SQL `LIKE` pre-filter tree for positive CJK text terms when FTS5 is bypassed.
    /// Returns `nil` when no safe SQL `LIKE` pre-filter can be extracted without risking false negatives.
    public func sqlLikePrefilter() -> SearchSQLLikePrefilter? {
        guard let root else { return nil }
        return buildSQLLikePrefilter(root)
    }

    /// Converts this parsed instant-search query into an equivalent `SmartPlaylist`.
    public func toSmartPlaylist(name: String) -> SmartPlaylist {
        let group: SmartRuleGroup
        if let root {
            let converted = convertToRuleNode(root, negated: false)
            switch converted {
            case .group(let g):
                group = g
            case .predicate(let p):
                group = SmartRuleGroup(matchMode: .all, children: [.predicate(p)])
            }
        } else {
            group = SmartRuleGroup(matchMode: .all, children: [])
        }
        return SmartPlaylist(name: name, rootGroup: group)
    }

    // MARK: - Evaluation

    private func evaluate(
        _ expr: SearchExpression,
        track: Track,
        virtualTags: [String: String],
        sourceName: String?,
        referenceDate: Date
    ) -> Bool {
        switch expr {
        case .term(let term):
            return evaluateTerm(term, track: track, virtualTags: virtualTags, sourceName: sourceName, referenceDate: referenceDate)
        case .not(let inner):
            return !evaluate(inner, track: track, virtualTags: virtualTags, sourceName: sourceName, referenceDate: referenceDate)
        case .and(let items):
            return items.allSatisfy { evaluate($0, track: track, virtualTags: virtualTags, sourceName: sourceName, referenceDate: referenceDate) }
        case .or(let items):
            return items.contains { evaluate($0, track: track, virtualTags: virtualTags, sourceName: sourceName, referenceDate: referenceDate) }
        }
    }

    private func evaluateTerm(
        _ term: SearchTerm,
        track: Track,
        virtualTags: [String: String],
        sourceName: String?,
        referenceDate: Date
    ) -> Bool {
        switch term {
        case .freeText(let text, _):
            let matcher = SearchTextMatcher.contains(text)
            return matchesFreeText(matcher, track: track, sourceName: sourceName)

        case .freeRegex(let spec):
            let matcher = SearchTextMatcher.regex(spec)
            return matchesFreeText(matcher, track: track, sourceName: sourceName)

        case .textField(let field, let matcher):
            switch field {
            case .title:
                return matcher.matches(track.title) || matcher.matches(track.displayTitle)
            case .artist:
                return matcher.matchesAny(track.artists)
            case .album:
                return matcher.matches(track.album)
            case .albumArtist:
                if !track.albumArtists.isEmpty {
                    return matcher.matchesAny(track.albumArtists)
                }
                return matcher.matchesAny(track.artists)
            case .genre:
                return matcher.matchesAny(track.genres)
            case .composer:
                return matcher.matchesAny(track.composers)
            case .work:
                return matcher.matches(track.work ?? "")
            case .movement:
                return matcher.matches(track.movement ?? "")
            case .conductor:
                return matcher.matchesAny(track.conductors)
            case .performer:
                return matcher.matchesAny(track.performers)
            case .orchestra:
                return matcher.matches(track.orchestra ?? "")
            case .format:
                return matchesFormat(matcher, track: track)
            case .integrity:
                return matchesIntegrity(matcher, track: track)
            case .path:
                return matcher.matches(track.filePath)
            case .source:
                if let sourceName, matcher.matches(sourceName) {
                    return true
                }
                // Nobody sees the number of a folder, so two of its letters are no match. The whole number is.
                guard case .contains(let text) = matcher, let sourceID = track.sourceID else { return false }
                return UUID(uuidString: text) == sourceID
            case .label:
                return matcher.matches(track.recordLabel ?? "")
            case .comment:
                return matcher.matches(track.comment ?? "")
            case .grouping:
                return matcher.matches(track.grouping ?? "")
            case .mood:
                return matcher.matchesAny(track.moods)
            case .style:
                return matcher.matchesAny(track.styles)
            default:
                return false
            }

        case .numericField(let field, let constraint):
            switch field {
            case .year, .decade:
                guard let y = track.year else { return false }
                return constraint.matches(Double(y))
            case .originalYear:
                guard let y = track.originalYear else { return false }
                return constraint.matches(Double(y))
            case .bitrate:
                return constraint.matches(Double(track.bitrateKbps))
            case .sampleRate:
                return constraint.matches(Double(track.sampleRate))
            case .bitDepth:
                return constraint.matches(Double(track.bitDepth))
            case .rating:
                return constraint.matches(Double(track.rating))
            case .plays:
                return constraint.matches(Double(track.playCount))
            case .skips:
                return constraint.matches(Double(track.skipCount))
            case .bpm:
                guard let bpm = track.bpm else { return false }
                return constraint.matches(Double(bpm))
            case .duration:
                return constraint.matches(track.effectiveDurationSeconds)
            case .dynamicRange:
                guard let dr = track.dynamicRangeDR else { return false }
                return constraint.matches(Double(dr))
            default:
                return false
            }

        case .relativeDateField(let field, let constraint):
            switch field {
            case .dateAdded:
                switch constraint {
                case .never:
                    return false
                case .any:
                    return true
                case .age(let ageConstraint):
                    let elapsed = referenceDate.timeIntervalSince(track.dateAdded)
                    return ageConstraint.matches(elapsed)
                }
            case .lastPlayed:
                switch constraint {
                case .never:
                    return track.lastPlayed == nil && track.playCount == 0
                case .any:
                    return track.lastPlayed != nil || track.playCount > 0
                case .age(let ageConstraint):
                    guard let lastPlayed = track.lastPlayed else { return false }
                    let elapsed = referenceDate.timeIntervalSince(lastPlayed)
                    return ageConstraint.matches(elapsed)
                }
            default:
                return false
            }

        case .boolField(let field, let expected):
            let effectiveLossless = track.isLossless || track.format.isLossless
            let effectiveHiRes = track.computedIsHiRes || (effectiveLossless && (track.sampleRate > 48000 || track.bitDepth > 16))
            switch field {
            case .hiRes:
                return effectiveHiRes == expected
            case .lossless:
                return effectiveLossless == expected
            case .offline:
                return track.isOffline == expected
            case .corrupt:
                return track.isCorrupt == expected
            case .loved:
                return track.isLoved == expected
            case .compilation:
                return track.isCompilation == expected
            case .cue:
                let isCue = (track.cueSheetPath?.isEmpty == false) || track.cueTrackNumber != nil
                return isCue == expected
            default:
                return false
            }

        case .hasAttribute(let attr):
            switch attr {
            case .artwork:
                return track.hasFrontCover || track.artworkHash != nil
            case .lyrics:
                return track.hasLyrics
            case .replayGain:
                return track.replayGainTrackDb != nil || track.replayGainAlbumDb != nil
            case .frontCover:
                return track.hasFrontCover
            case .backCover:
                return track.hasBackCover
            case .booklet:
                return track.hasBooklet
            }

        case .virtualTag(let key, let matcher, let numeric):
            let resolved: String
            if let exact = virtualTags[key] {
                resolved = exact
            } else if let ci = virtualTags.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value {
                resolved = ci
            } else if let builtIn = VirtualTagDefinition.builtIns.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                resolved = VirtualTagEngine.shared.evaluate(definition: builtIn, for: track)
            } else {
                resolved = ""
            }
            if let numeric, let val = Double(resolved.trimmingCharacters(in: .whitespaces)) {
                return numeric.matches(val)
            }
            return matcher.matches(resolved)

        case .customField(let key, let matcher, let numeric):
            let values: [String]
            if let exact = track.customFields[key] {
                values = exact
            } else if let ci = track.customFields.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value {
                values = ci
            } else {
                values = []
            }
            if let numeric {
                for v in values {
                    if let num = Double(v.trimmingCharacters(in: .whitespaces)), numeric.matches(num) {
                        return true
                    }
                }
            }
            return matcher.matchesAny(values)
        }
    }

    private func matchesFormat(_ matcher: SearchTextMatcher, track: Track) -> Bool {
        if case .contains(let needle) = matcher {
            let lower = needle.lowercased()
            if lower == "dsd" {
                return track.format.isDSD
            }
            if lower == "lossless" {
                return track.isLossless || track.format.isLossless
            }
            if lower == "lossy" {
                return !(track.isLossless || track.format.isLossless)
            }
        }
        if matcher.matches(track.format.rawValue) { return true }
        if matcher.matches(track.format.displayName) { return true }
        if !track.codecName.isEmpty && matcher.matches(track.codecName) { return true }
        return false
    }

    private func matchesIntegrity(_ matcher: SearchTextMatcher, track: Track) -> Bool {
        let verdict = SpectralVerdict.resolved(from: track.spectralVerdict)
        if case .contains(let needle) = matcher {
            return verdict.matchesFilterToken(needle)
        }
        return matcher.matches(verdict.rawValue)
            || matcher.matches(verdict.badgeLabel(sampleRateHz: Double(track.sampleRate), cutoffHz: track.effectiveCutoffHz))
    }

    private func matchesFreeText(_ matcher: SearchTextMatcher, track: Track, sourceName: String?) -> Bool {
        if matcher.matches(track.title) { return true }
        if matcher.matches(track.displayTitle) { return true }
        if matcher.matchesAny(track.artists) { return true }
        if matcher.matches(track.album) { return true }
        if matcher.matchesAny(track.albumArtists) { return true }
        if matcher.matchesAny(track.genres) { return true }
        if matcher.matchesAny(track.composers) { return true }
        if let work = track.work, matcher.matches(work) { return true }
        if let movement = track.movement, matcher.matches(movement) { return true }
        if matcher.matchesAny(track.conductors) { return true }
        if matcher.matchesAny(track.performers) { return true }
        if let orchestra = track.orchestra, matcher.matches(orchestra) { return true }
        if let comment = track.comment, matcher.matches(comment) { return true }
        if let grouping = track.grouping, matcher.matches(grouping) { return true }
        if let label = track.recordLabel, matcher.matches(label) { return true }
        if matcher.matchesAny(track.moods) { return true }
        if matcher.matchesAny(track.styles) { return true }
        if matcher.matches(track.filePath) { return true }
        if let sourceName, matcher.matches(sourceName) { return true }
        for (_, values) in track.customFields {
            if matcher.matchesAny(values) { return true }
        }
        return false
    }

    // MARK: - FTS5 Query Extraction

    private func buildFTS(_ expr: SearchExpression, allowPrefix: Bool = true) -> String? {
        switch expr {
        case .not:
            return nil
        case .and(let items):
            let parts = items.compactMap { buildFTS($0, allowPrefix: allowPrefix) }
            guard !parts.isEmpty else { return nil }
            if parts.count == 1 { return parts[0] }
            return "(" + parts.joined(separator: " AND ") + ")"
        case .or(let items):
            // Only safe if EVERY branch has an FTS pre-filter; otherwise FTS would drop matching rows.
            var parts: [String] = []
            for item in items {
                guard let part = buildFTS(item, allowPrefix: allowPrefix) else { return nil }
                parts.append(part)
            }
            guard !parts.isEmpty else { return nil }
            if parts.count == 1 { return parts[0] }
            return "(" + parts.joined(separator: " OR ") + ")"
        case .term(let term):
            return ftsForTerm(term, allowPrefix: allowPrefix)
        }
    }

    private func ftsForTerm(_ term: SearchTerm, allowPrefix: Bool = true) -> String? {
        switch term {
        case .freeText(let text, let isPhrase):
            return formatFTSToken(text, column: nil, isPhrase: isPhrase, allowPrefix: allowPrefix)
        case .textField(let field, let matcher):
            guard case .contains(let text) = matcher else { return nil }
            let column: String?
            switch field {
            case .title: column = "title"
            case .artist: column = "artists"
            case .album: column = "album"
            case .albumArtist: column = nil // albumArtist falls back to artists when empty
            case .genre: column = "genres"
            case .composer: column = "composers"
            case .work: column = "work"
            case .movement: column = "movement"
            case .conductor: column = "conductors"
            case .performer: column = "performers"
            case .orchestra: column = "orchestra"
            case .comment: column = "comment"
            case .grouping: column = "grouping"
            case .label: column = "record_label"
            case .mood: column = "moods"
            case .style: column = "styles"
            case .path: column = "file_path"
            default:
                return nil
            }
            return formatFTSToken(text, column: column, isPhrase: text.contains(" "), allowPrefix: allowPrefix)
        case .customField(_, let matcher, let numeric):
            guard numeric == nil, case .contains(let text) = matcher else { return nil }
            return formatFTSToken(text, column: "custom_values", isPhrase: text.contains(" "), allowPrefix: allowPrefix)
        default:
            return nil
        }
    }

    private func formatFTSToken(_ raw: String, column: String?, isPhrase: Bool, allowPrefix: Bool = true) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Ensure at least one alphanumeric unicode scalar so FTS5 never gets an empty token.
        let hasTokenChar = trimmed.unicodeScalars.contains {
            CharacterSet.alphanumerics.contains($0)
        }
        guard hasTokenChar else { return nil }

        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        let prefix = column.map { "\($0):" } ?? ""
        if isPhrase {
            return "\(prefix)\"\(escaped)\""
        }
        // Single-term prefix match in FTS5 (only when allowPrefix && token has no whitespace)
        if allowPrefix && !trimmed.contains(where: { $0.isWhitespace }) {
            return "\(prefix)\"\(escaped)\"*"
        }
        return "\(prefix)\"\(escaped)\""
    }

    // MARK: - SQL Pre-filter Extraction

    private func collectSQLPrefilters(_ expr: SearchExpression, into hints: inout [SearchSQLPrefilter]) {
        switch expr {
        case .and(let items):
            for item in items {
                collectSQLPrefilters(item, into: &hints)
            }
        case .term(let term):
            switch term {
            case .numericField(let field, let c):
                switch field {
                case .year, .decade: hints.append(.year(c))
                case .originalYear: hints.append(.originalYear(c))
                case .rating: hints.append(.rating(c))
                case .plays: hints.append(.plays(c))
                case .skips: hints.append(.skips(c))
                case .bitrate: hints.append(.bitrate(c))
                case .sampleRate: hints.append(.sampleRate(c))
                case .bitDepth: hints.append(.bitDepth(c))
                case .bpm: hints.append(.bpm(c))
                case .duration: hints.append(.duration(c))
                case .dynamicRange: hints.append(.dynamicRange(c))
                default: break
                }
            case .boolField(let field, let flag):
                switch field {
                case .hiRes: hints.append(.isHiRes(flag))
                case .lossless: hints.append(.isLossless(flag))
                case .offline: hints.append(.isOffline(flag))
                case .corrupt: hints.append(.isCorrupt(flag))
                case .loved: hints.append(.isLoved(flag))
                case .compilation: hints.append(.isCompilation(flag))
                default: break
                }
            case .textField(.format, .contains(let raw)):
                let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch lower {
                case "lossless":
                    hints.append(.isLossless(true))
                case "lossy":
                    hints.append(.isLossless(false))
                case "dsd":
                    hints.append(.formats(["dsf", "dff"]))
                case "wav":
                    hints.append(.formats(["wav", "wavpack"]))
                default:
                    if let fmt = AudioFormat(rawValue: lower), fmt != .unknown {
                        hints.append(.formats([fmt.rawValue]))
                    }
                }
            case .hasAttribute(.artwork):
                hints.append(.hasArtwork(true))
            case .hasAttribute(.lyrics):
                hints.append(.hasLyrics(true))
            case .hasAttribute(.replayGain):
                hints.append(.hasReplayGain(true))
            default:
                break
            }
        case .not, .or:
            break
        }
    }

    // MARK: - SmartPlaylist Conversion (with De Morgan's Law)

    private func convertToRuleNode(_ expr: SearchExpression, negated: Bool) -> SmartRuleNode {
        switch expr {
        case .not(let inner):
            return convertToRuleNode(inner, negated: !negated)
        case .and(let items):
            let mode: RuleMatchMode = negated ? .any : .all
            let children = items.map { convertToRuleNode($0, negated: negated) }
            return .group(SmartRuleGroup(matchMode: mode, children: children))
        case .or(let items):
            let mode: RuleMatchMode = negated ? .all : .any
            let children = items.map { convertToRuleNode($0, negated: negated) }
            return .group(SmartRuleGroup(matchMode: mode, children: children))
        case .term(let term):
            return convertTermToRuleNode(term, negated: negated)
        }
    }

    private func convertTermToRuleNode(_ term: SearchTerm, negated: Bool) -> SmartRuleNode {
        switch term {
        case .freeText(let text, _):
            return .predicate(SmartRulePredicate(
                field: .anyText,
                op: negated ? .notContains : .contains,
                value: text
            ))

        case .freeRegex(let regex):
            return .predicate(SmartRulePredicate(
                field: .anyText,
                op: negated ? .regexNotMatches : .regexMatches,
                value: formatRegexForSmartRule(regex)
            ))

        case .textField(.format, .contains(let text)) where ["lossless", "lossy"].contains(text.lowercased()):
            // No format has one of these names, so the rule asks for the quality itself.
            let wantsLossless = (text.lowercased() == "lossless") != negated
            return .predicate(SmartRulePredicate(field: .isLossless, op: wantsLossless ? .isTrue : .isFalse))

        case .textField(.albumArtist, let matcher):
            // Songs without an album artist are found by their artist, as in the search.
            let fallback = SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .albumArtist, op: .isEmpty)),
                convertTextMatcher(field: .artist, fieldKey: nil, matcher: matcher, negated: false)
            ])
            return .group(SmartRuleGroup(matchMode: negated ? .none : .any, children: [
                convertTextMatcher(field: .albumArtist, fieldKey: nil, matcher: matcher, negated: false), .group(fallback)
            ]))

        case .textField(let field, let matcher):
            let smartField = mapToSmartField(field)
            return convertTextMatcher(field: smartField, fieldKey: nil, matcher: matcher, negated: negated)

        case .numericField(let field, let constraint):
            let smartField = mapToSmartField(field)
            switch field {
            case .year, .decade, .originalYear, .bpm, .dynamicRange:
                // Songs without this value match none of these searches, and all of the opposite ones.
                var rule = convertNumericConstraint(field: smartField, fieldKey: nil, constraint: constraint, negated: false)
                if case .notEqual = constraint {
                    rule = .group(SmartRuleGroup(matchMode: .all, children: [
                        .predicate(SmartRulePredicate(field: smartField, op: .isNotEmpty)), rule
                    ]))
                }
                return negated ? .group(SmartRuleGroup(matchMode: .none, children: [rule])) : rule
            default:
                return convertNumericConstraint(field: smartField, fieldKey: nil, constraint: constraint, negated: negated)
            }

        case .relativeDateField(.lastPlayed, .never), .relativeDateField(.lastPlayed, .any):
            // Imported songs can have a play count without a date.
            if (term == .relativeDateField(.lastPlayed, .never)) != negated {
                return .group(SmartRuleGroup(matchMode: .all, children: [
                    .predicate(SmartRulePredicate(field: .lastPlayed, op: .isEmpty)),
                    .predicate(SmartRulePredicate(field: .playCount, op: .equals, value: "0"))
                ]))
            }
            return .group(SmartRuleGroup(matchMode: .any, children: [
                .predicate(SmartRulePredicate(field: .lastPlayed, op: .isNotEmpty)),
                .predicate(SmartRulePredicate(field: .playCount, op: .greaterThan, value: "0"))
            ]))

        case .relativeDateField(let field, let constraint):
            let smartField = mapToSmartField(field)
            switch constraint {
            case .never:
                return .predicate(SmartRulePredicate(field: smartField, op: negated ? .isNotEmpty : .isEmpty))
            case .any:
                return .predicate(SmartRulePredicate(field: smartField, op: negated ? .isEmpty : .isNotEmpty))
            case .age(let ageConstraint):
                func fmtDays(_ seconds: Double) -> String {
                    let days = seconds / 86_400.0
                    if days.rounded(.towardZero) == days && abs(days) < 1e12 {
                        return String(Int64(days))
                    }
                    return String(format: "%.4f", days)
                }
                switch ageConstraint {
                case .lessThan(let s), .lessThanOrEqual(let s):
                    return .predicate(SmartRulePredicate(
                        field: smartField,
                        op: negated ? .notInLastDays : .inLastDays,
                        value: fmtDays(s)
                    ))
                case .greaterThan(let s), .greaterThanOrEqual(let s):
                    if field == .lastPlayed {
                        // "played:>30d" is about songs that were played. "Not in the last 30 days" alone lists the others too.
                        let playedBefore = SmartRuleGroup(matchMode: .all, children: [
                            .predicate(SmartRulePredicate(field: smartField, op: .isNotEmpty)),
                            .predicate(SmartRulePredicate(field: smartField, op: .notInLastDays, value: fmtDays(s)))
                        ])
                        return .group(negated ? SmartRuleGroup(matchMode: .none, children: [.group(playedBefore)]) : playedBefore)
                    }
                    return .predicate(SmartRulePredicate(
                        field: smartField,
                        op: negated ? .inLastDays : .notInLastDays,
                        value: fmtDays(s)
                    ))
                case .range(let lo, let hi):
                    let inner = SmartRuleGroup(matchMode: .all, children: [
                        .predicate(SmartRulePredicate(field: smartField, op: .notInLastDays, value: fmtDays(lo))),
                        .predicate(SmartRulePredicate(field: smartField, op: .inLastDays, value: fmtDays(hi)))
                    ])
                    return negated ? .group(SmartRuleGroup(matchMode: .none, children: [.group(inner)])) : .group(inner)
                case .equal(let s):
                    return .predicate(SmartRulePredicate(
                        field: smartField,
                        op: negated ? .notInLastDays : .inLastDays,
                        value: fmtDays(s)
                    ))
                case .notEqual(let s):
                    return .predicate(SmartRulePredicate(
                        field: smartField,
                        op: negated ? .inLastDays : .notInLastDays,
                        value: fmtDays(s)
                    ))
                }
            }

        case .boolField(let field, let flag):
            let smartField = mapToSmartField(field)
            let effectiveFlag = negated ? !flag : flag
            return .predicate(SmartRulePredicate(
                field: smartField,
                op: effectiveFlag ? .isTrue : .isFalse
            ))

        case .hasAttribute(let attr):
            let op: SmartRuleOperator = negated ? .isFalse : .isTrue
            switch attr {
            case .artwork, .frontCover, .backCover, .booklet:
                return .predicate(SmartRulePredicate(field: .hasArtwork, op: op))
            case .lyrics:
                return .predicate(SmartRulePredicate(field: .hasLyrics, op: op))
            case .replayGain:
                return .predicate(SmartRulePredicate(field: .hasReplayGain, op: op))
            }

        case .virtualTag(let key, let matcher, let numeric):
            if let numeric { return convertLabelNumber(field: .virtualTag, fieldKey: key, constraint: numeric, negated: negated) }
            return convertTextMatcher(field: .virtualTag, fieldKey: key, matcher: matcher, negated: negated)

        case .customField(let key, let matcher, let numeric):
            if case .equal = numeric { return convertTextMatcher(field: .customField, fieldKey: key, matcher: matcher, negated: negated) }
            if let numeric { return convertLabelNumber(field: .customField, fieldKey: key, constraint: numeric, negated: negated) }
            return convertTextMatcher(field: .customField, fieldKey: key, matcher: matcher, negated: negated)
        }
    }

    private func convertTextMatcher(
        field: SmartRuleField,
        fieldKey: String?,
        matcher: SearchTextMatcher,
        negated: Bool
    ) -> SmartRuleNode {
        switch matcher {
        case .contains(let text):
            return .predicate(SmartRulePredicate(
                field: field,
                fieldKey: fieldKey,
                op: negated ? .notContains : .contains,
                value: text
            ))
        case .regex(let spec):
            return .predicate(SmartRulePredicate(
                field: field,
                fieldKey: fieldKey,
                op: negated ? .regexNotMatches : .regexMatches,
                value: formatRegexForSmartRule(spec)
            ))
        }
    }

    /// Numbers in custom tags and fields. Songs without one match none of these searches, and all of the opposite ones.
    private func convertLabelNumber(field: SmartRuleField, fieldKey: String, constraint: SearchNumericConstraint, negated: Bool) -> SmartRuleNode {
        var rule = convertNumericConstraint(field: field, fieldKey: fieldKey, constraint: constraint, negated: false)
        if case .notEqual(let value) = constraint {
            rule = .group(SmartRuleGroup(matchMode: .any, children: [
                convertNumericConstraint(field: field, fieldKey: fieldKey, constraint: .lessThan(value), negated: false),
                convertNumericConstraint(field: field, fieldKey: fieldKey, constraint: .greaterThan(value), negated: false)
            ]))
        }
        return negated ? .group(SmartRuleGroup(matchMode: .none, children: [rule])) : rule
    }

    private func convertNumericConstraint(
        field: SmartRuleField,
        fieldKey: String?,
        constraint: SearchNumericConstraint,
        negated: Bool
    ) -> SmartRuleNode {
        func fmt(_ d: Double) -> String {
            if d.rounded(.towardZero) == d && abs(d) < 1e15 {
                return String(Int64(d))
            }
            return String(d)
        }

        switch constraint {
        case .equal(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .notEquals : .equals, value: fmt(v)))
        case .notEqual(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .equals : .notEquals, value: fmt(v)))
        case .greaterThan(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .lessThanOrEqual : .greaterThan, value: fmt(v)))
        case .greaterThanOrEqual(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .lessThan : .greaterThanOrEqual, value: fmt(v)))
        case .lessThan(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .greaterThanOrEqual : .lessThan, value: fmt(v)))
        case .lessThanOrEqual(let v):
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: negated ? .greaterThan : .lessThanOrEqual, value: fmt(v)))
        case .range(let low, let high):
            if negated {
                return .group(SmartRuleGroup(matchMode: .any, children: [
                    .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: .lessThan, value: fmt(low))),
                    .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: .greaterThan, value: fmt(high)))
                ]))
            }
            return .predicate(SmartRulePredicate(field: field, fieldKey: fieldKey, op: .between, value: fmt(low), secondaryValue: fmt(high)))
        }
    }

    private func formatRegexForSmartRule(_ spec: SearchRegex) -> String {
        var flags = ""
        if spec.caseInsensitive { flags.append("i") }
        if spec.multiline { flags.append("m") }
        if spec.dotMatchesNewlines { flags.append("s") }
        if !flags.isEmpty {
            return "(?\(flags))\(spec.pattern)"
        }
        return spec.pattern
    }

    private func mapToSmartField(_ field: SearchField) -> SmartRuleField {
        switch field {
        case .title: return .title
        case .artist: return .artist
        case .album: return .album
        case .albumArtist: return .albumArtist
        case .genre: return .genre
        case .composer: return .composer
        case .work: return .work
        case .movement: return .movement
        case .conductor: return .conductor
        case .performer: return .performer
        case .orchestra: return .anyText
        case .year, .decade: return .year
        case .originalYear: return .originalYear
        case .dateAdded: return .dateAdded
        case .lastPlayed: return .lastPlayed
        case .format: return .format
        case .bitrate: return .bitrate
        case .sampleRate: return .sampleRate
        case .bitDepth: return .bitDepth
        case .rating: return .rating
        case .plays: return .playCount
        case .skips: return .skipCount
        case .bpm: return .bpm
        case .duration: return .duration
        case .dynamicRange: return .dynamicRange
        case .integrity: return .integrity
        case .path: return .filePath
        case .source: return .sourceName
        case .label: return .recordLabel
        case .comment: return .comment
        case .grouping: return .grouping
        case .mood: return .mood
        case .style: return .style
        case .hiRes: return .isHiRes
        case .lossless: return .isLossless
        case .offline: return .isOffline
        case .corrupt: return .isCorrupt
        case .loved: return .isLoved
        case .compilation: return .isCompilation
        case .cue: return .filePath
        case .has: return .hasArtwork
        case .virtual: return .virtualTag
        case .custom: return .customField
        }
    }

    // MARK: - AST Helpers

    private static func virtualTagKeys(_ expr: SearchExpression) -> Set<String> {
        switch expr {
        case .term(.virtualTag(let key, _, _)):
            return [key.lowercased()]
        case .term:
            return []
        case .not(let inner):
            return virtualTagKeys(inner)
        case .and(let items), .or(let items):
            return items.reduce(into: []) { $0.formUnion(virtualTagKeys($1)) }
        }
    }

    private static func expressionReferencesSourcesOrFreeText(_ expr: SearchExpression) -> Bool {
        switch expr {
        case .term(let term):
            switch term {
            case .freeText, .freeRegex, .textField(.source, _):
                return true
            default:
                return false
            }
        case .not(let inner):
            return expressionReferencesSourcesOrFreeText(inner)
        case .and(let items), .or(let items):
            return items.contains { expressionReferencesSourcesOrFreeText($0) }
        }
    }

    private static func expressionContainsCJK(_ expr: SearchExpression) -> Bool {
        switch expr {
        case .not(let inner):
            return expressionContainsCJK(inner)
        case .and(let items), .or(let items):
            return items.contains { expressionContainsCJK($0) }
        case .term(let term):
            switch term {
            case .freeText(let text, _):
                return containsCJKScalar(text)
            case .textField(_, .contains(let text)), .customField(_, .contains(let text), _):
                return containsCJKScalar(text)
            default:
                return false
            }
        }
    }

    private static func expressionMayMissPrefixFTS(_ expr: SearchExpression) -> Bool {
        switch expr {
        case .not:
            return false
        case .and(let items), .or(let items):
            return items.contains { expressionMayMissPrefixFTS($0) }
        case .term(let term):
            switch term {
            case .freeText(let text, _):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .textField(_, .contains(let text)), .customField(_, .contains(let text), _):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default:
                return false
            }
        }
    }

    private static func isCJKScalar(_ v: UInt32) -> Bool {
        (0x3040...0x30FF).contains(v) || // Hiragana & Katakana
        (0x3400...0x4DBF).contains(v) || // CJK Extension A
        (0x4E00...0x9FFF).contains(v) || // CJK Unified Ideographs
        (0xAC00...0xD7AF).contains(v) || // Hangul Syllables
        (0xF900...0xFAFF).contains(v)    // CJK Compatibility Ideographs
    }

    private static func containsCJKScalar(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if isCJKScalar(scalar.value) {
                return true
            }
        }
        return false
    }

    private static func isSafeForSQLLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, containsCJKScalar(trimmed) else { return false }
        // CJK scripts are caseless and ASCII is case-insensitive in SQLite LIKE.
        // Skip terms containing non-CJK, non-ASCII cased/diacritic scalars to avoid false negatives.
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if v >= 0x80 && !isCJKScalar(v) {
                let isCJKPunct = (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
                if !isCJKPunct {
                    return false
                }
            }
        }
        return true
    }

    private func buildSQLLikePrefilter(_ expr: SearchExpression) -> SearchSQLLikePrefilter? {
        switch expr {
        case .not:
            return nil
        case .and(let items):
            let parts = items.compactMap(buildSQLLikePrefilter)
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : .and(parts)
        case .or(let items):
            var parts: [SearchSQLLikePrefilter] = []
            parts.reserveCapacity(items.count)
            for item in items {
                guard let part = buildSQLLikePrefilter(item) else { return nil }
                parts.append(part)
            }
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : .or(parts)
        case .term(let term):
            switch term {
            case .freeText(let text, _):
                guard Self.isSafeForSQLLike(text) else { return nil }
                return .match(scope: .anyText, needle: text.trimmingCharacters(in: .whitespacesAndNewlines))
            case .textField(let field, .contains(let text)):
                guard Self.isSafeForSQLLike(text) else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let scope: SearchSQLLikeScope
                switch field {
                case .title: scope = .title
                case .artist: scope = .artist
                case .album: scope = .album
                case .albumArtist: scope = .albumArtist
                case .genre: scope = .genre
                case .composer: scope = .composer
                case .work: scope = .work
                case .movement: scope = .movement
                case .conductor: scope = .conductor
                case .performer: scope = .performer
                case .orchestra: scope = .orchestra
                case .comment: scope = .comment
                case .grouping: scope = .grouping
                case .label: scope = .label
                case .mood: scope = .mood
                case .style: scope = .style
                case .path: scope = .path
                default:
                    return nil
                }
                return .match(scope: scope, needle: trimmed)
            case .customField(_, .contains(let text), let numeric):
                guard numeric == nil, Self.isSafeForSQLLike(text) else { return nil }
                return .match(scope: .customField, needle: text.trimmingCharacters(in: .whitespacesAndNewlines))
            default:
                return nil
            }
        }
    }
}

// MARK: - Search Query Parser

public enum SearchQueryParser {

    /// Parses an instant search query gracefully (tolerant of partial typing like unclosed quotes/parens).
    public static func parse(_ rawQuery: String) -> SearchQuery {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SearchQuery(rawQuery: rawQuery, root: nil)
        }
        let tokens = tokenize(trimmed, strict: false)
        var parser = RecursiveParser(tokens: tokens, strict: false)
        let root = (try? parser.parse()) ?? nil
        return SearchQuery(rawQuery: rawQuery, root: root)
    }

    /// Strictly parses a search query, throwing `SonoKeepError.invalidQuery` on syntax or regex errors.
    public static func parseStrict(_ rawQuery: String) throws -> SearchQuery {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SearchQuery(rawQuery: rawQuery, root: nil)
        }
        let tokens = try tokenizeStrict(trimmed)
        var parser = RecursiveParser(tokens: tokens, strict: true)
        let root = try parser.parse()
        return SearchQuery(rawQuery: rawQuery, root: root)
    }

    // MARK: - Tokenizer

    private enum Token: Equatable {
        case leftParen
        case rightParen
        case andOp
        case orOp
        case notOp
        case minusPrefix
        case word(String)
        case phrase(String)
        case regex(SearchRegex)
    }

    private static func tokenize(_ input: String, strict: Bool) -> [Token] {
        (try? tokenizeImpl(input, strict: strict)) ?? []
    }

    private static func tokenizeStrict(_ input: String) throws -> [Token] {
        try tokenizeImpl(input, strict: true)
    }

    private static func tokenizeImpl(_ input: String, strict: Bool) throws -> [Token] {
        let chars = Array(input)
        var i = 0
        var tokens: [Token] = []

        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace {
                i += 1
            }
            guard i < chars.count else { break }
            let c = chars[i]

            if c == "(" {
                tokens.append(.leftParen)
                i += 1
                continue
            }
            if c == ")" {
                tokens.append(.rightParen)
                i += 1
                continue
            }
            if c == "-" && i + 1 < chars.count && !chars[i + 1].isWhitespace {
                tokens.append(.minusPrefix)
                i += 1
                continue
            }
            if c == "\"" {
                let (phrase, nextIndex) = try readQuoted(chars: chars, from: i, strict: strict)
                i = nextIndex
                if !phrase.isEmpty {
                    tokens.append(.phrase(phrase))
                }
                continue
            }
            if isCurlyQuote(c) {
                let (phrase, nextIndex) = readCurlyQuoted(chars: chars, from: i)
                i = nextIndex
                if !phrase.isEmpty {
                    tokens.append(.phrase(phrase))
                }
                continue
            }
            if c == "/" {
                if let (regex, nextIndex) = try tryReadRegex(chars: chars, from: i, strict: strict) {
                    tokens.append(.regex(regex))
                    i = nextIndex
                    continue
                }
            }

            // Read word / field:value (allowing embedded quoted strings or regexes after colon!)
            let (rawWord, nextIndex) = try readAtom(chars: chars, from: i, strict: strict)
            i = nextIndex

            switch rawWord {
            case "AND":
                tokens.append(.andOp)
            case "OR":
                tokens.append(.orOp)
            case "NOT":
                tokens.append(.notOp)
            case "-", "\u{2013}", "\u{2014}":
                // "Artist - Title", as people copy it: the dash between the words is not a word to look for.
                break
            default:
                if !rawWord.isEmpty {
                    tokens.append(.word(rawWord))
                }
            }
        }

        return tokens
    }

    /// The keyboard of an iPhone and text copied from a page have “these” quotation marks.
    private static func isCurlyQuote(_ character: Character) -> Bool {
        character == "\u{201C}" || character == "\u{201D}" || character == "\u{201E}"
    }

    private static func readCurlyQuoted(chars: [Character], from start: Int) -> (String, Int) {
        var i = start + 1
        var out = ""
        while i < chars.count {
            if isCurlyQuote(chars[i]) { return (out, i + 1) }
            out.append(chars[i])
            i += 1
        }
        return (out, i)
    }

    private static func readQuoted(chars: [Character], from start: Int, strict: Bool) throws -> (String, Int) {
        var i = start + 1
        var out = ""
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                return (out, i + 1)
            }
            if ch == "\\" && i + 1 < chars.count {
                out.append(chars[i + 1])
                i += 2
            } else {
                out.append(ch)
                i += 1
            }
        }
        if strict {
            throw SonoKeepError.invalidQuery("Unterminated quoted phrase")
        }
        return (out, i)
    }

    /// Reads `/pattern/[ims]*` ONLY when the closing `/` + flags ends at whitespace, `)`, or EOF.
    private static func tryReadRegex(chars: [Character], from start: Int, strict: Bool) throws -> (SearchRegex, Int)? {
        guard start < chars.count && chars[start] == "/" else { return nil }
        var i = start + 1
        var pattern = ""
        var foundClose = false

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count {
                if chars[i + 1] == "/" {
                    pattern.append("/")
                } else {
                    pattern.append(ch)
                    pattern.append(chars[i + 1])
                }
                i += 2
                continue
            }
            if ch == "/" {
                // Check if what follows is valid regex flags followed by delimiter/EOF
                var flagIdx = i + 1
                var ci = true
                var ml = false
                var dm = false
                var validFlags = true
                while flagIdx < chars.count && !chars[flagIdx].isWhitespace && chars[flagIdx] != ")" {
                    switch chars[flagIdx] {
                    case "i": ci = true
                    case "m": ml = true
                    case "s": dm = true
                    default: validFlags = false
                    }
                    flagIdx += 1
                }
                if validFlags && !pattern.isEmpty {
                    foundClose = true
                    let spec = SearchRegex(
                        pattern: pattern,
                        caseInsensitive: ci,
                        multiline: ml,
                        dotMatchesNewlines: dm
                    )
                    if strict {
                        do {
                            _ = try spec.compiled()
                        } catch {
                            throw SonoKeepError.invalidQuery("Invalid regex '/\(pattern)/': \(error.localizedDescription)")
                        }
                    }
                    return (spec, flagIdx)
                }
                // Otherwise keep reading (e.g. a file path with multiple slashes)
                pattern.append(ch)
                i += 1
            } else {
                pattern.append(ch)
                i += 1
            }
        }

        _ = foundClose
        return nil
    }

    /// Reads an atom such as `jazz`, `artist:"Miles Davis"`, `title:/^symphony\s+no/i`, `virtual:hi_res:"Hi-Res"`.
    private static func readAtom(chars: [Character], from start: Int, strict: Bool) throws -> (String, Int) {
        var i = start
        var out = ""
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace || ch == ")" || ch == "(" {
                break
            }
            if ch == "\"" {
                // Embedded quoted value after a colon (e.g., album:"Kind of Blue")
                out.append(ch)
                i += 1
                while i < chars.count {
                    let qch = chars[i]
                    if qch == "\\" && i + 1 < chars.count {
                        out.append(qch)
                        out.append(chars[i + 1])
                        i += 2
                    } else if qch == "\"" {
                        out.append(qch)
                        i += 1
                        break
                    } else {
                        out.append(qch)
                        i += 1
                    }
                }
                continue
            }
            if out.hasSuffix(":"), isCurlyQuote(ch) {
                let (phrase, nextIndex) = readCurlyQuoted(chars: chars, from: i)
                let escaped = phrase.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                out.append("\"\(escaped)\"")
                i = nextIndex
                continue
            }
            if ch == "/" && out.hasSuffix(":") {
                // Potential regex literal after colon, e.g., title:/^symphony\s+no/i (may contain spaces!)
                if let (_, nextIdx) = try tryReadRegex(chars: chars, from: i, strict: strict) {
                    out.append(String(chars[i..<nextIdx]))
                    i = nextIdx
                    break
                }
            }
            out.append(ch)
            i += 1
        }
        return (out, i)
    }

    // MARK: - Recursive Descent Boolean Parser

    private struct RecursiveParser {
        let tokens: [Token]
        let strict: Bool
        var pos: Int = 0
        private var depth = 0

        init(tokens: [Token], strict: Bool) {
            self.tokens = tokens
            self.strict = strict
        }

        mutating func parse() throws -> SearchExpression? {
            guard !tokens.isEmpty else { return nil }
            let expr = try parseOr()
            if strict && pos < tokens.count {
                throw SonoKeepError.invalidQuery("Unexpected trailing token in search query")
            }
            return expr
        }

        private mutating func parseOr() throws -> SearchExpression? {
            guard var lhs = try parseAnd() else { return nil }
            var branches: [SearchExpression] = [lhs]
            while pos < tokens.count && tokens[pos] == .orOp {
                pos += 1
                if let rhs = try parseAnd() {
                    branches.append(rhs)
                } else if strict {
                    throw SonoKeepError.invalidQuery("Expected expression after OR")
                }
            }
            if branches.count == 1 {
                lhs = branches[0]
                return lhs
            }
            return .or(branches)
        }

        private mutating func parseAnd() throws -> SearchExpression? {
            var items: [SearchExpression] = []
            while pos < tokens.count {
                let tok = tokens[pos]
                if tok == .orOp || tok == .rightParen {
                    break
                }
                if tok == .andOp {
                    pos += 1
                    if strict && (items.isEmpty || pos >= tokens.count) {
                        throw SonoKeepError.invalidQuery("Misplaced AND operator")
                    }
                    continue
                }
                if let item = try parseUnary() {
                    items.append(item)
                } else {
                    break
                }
            }
            if items.isEmpty { return nil }
            if items.count == 1 { return items[0] }
            return .and(items)
        }

        private mutating func parseUnary() throws -> SearchExpression? {
            guard pos < tokens.count else { return nil }
            // Each level needs room on the stack, and pasted text can hold thousands of brackets.
            guard depth < 100 else {
                throw SonoKeepError.invalidQuery("Too many nested parentheses")
            }
            depth += 1
            defer { depth -= 1 }
            let tok = tokens[pos]
            if tok == .notOp || tok == .minusPrefix {
                pos += 1
                guard let inner = try parseUnary() else {
                    if strict {
                        throw SonoKeepError.invalidQuery("Expected term after NOT / '-'")
                    }
                    return nil
                }
                return .not(inner)
            }
            return try parsePrimary()
        }

        private mutating func parsePrimary() throws -> SearchExpression? {
            guard pos < tokens.count else { return nil }
            let tok = tokens[pos]
            switch tok {
            case .leftParen:
                pos += 1
                let inner = try parseOr()
                if pos < tokens.count && tokens[pos] == .rightParen {
                    pos += 1
                } else if strict {
                    throw SonoKeepError.invalidQuery("Unclosed parenthesis '('")
                }
                return inner
            case .rightParen:
                if strict {
                    throw SonoKeepError.invalidQuery("Unexpected ')'")
                }
                pos += 1
                return nil
            case .phrase(let text):
                pos += 1
                return .term(.freeText(text, isPhrase: true))
            case .regex(let spec):
                pos += 1
                return .term(.freeRegex(spec))
            case .word(let raw):
                pos += 1
                return try parseWordTerm(raw, strict: strict)
            case .andOp, .orOp, .notOp, .minusPrefix:
                return nil
            }
        }
    }

    // MARK: - Field / Term Parsing

    private static func parseWordTerm(_ raw: String, strict: Bool) throws -> SearchExpression {
        // Check for field:value syntax
        if let colonIdx = raw.firstIndex(of: ":") {
            let prefix = String(raw[..<colonIdx]).lowercased()
            let remainder = String(raw[raw.index(after: colonIdx)...])

            if prefix == "virtual" || prefix == "custom" {
                if let secondColon = remainder.firstIndex(of: ":") {
                    let key = String(remainder[..<secondColon])
                    let rawVal = String(remainder[remainder.index(after: secondColon)...])
                    if !key.isEmpty {
                        let (matcher, numeric) = try parseFieldValue(rawVal, allowNumeric: true, strict: strict)
                        if prefix == "virtual" {
                            return .term(.virtualTag(key: key, matcher: matcher, numeric: numeric))
                        } else {
                            return .term(.customField(key: key, matcher: matcher, numeric: numeric))
                        }
                    }
                }
            }

            if prefix == "is" {
                let flag = stripOuterQuotes(remainder).lowercased()
                switch flag {
                case "hires", "hi_res", "hi-res": return .term(.boolField(.hiRes, true))
                case "lossless": return .term(.boolField(.lossless, true))
                case "loved": return .term(.boolField(.loved, true))
                case "offline": return .term(.boolField(.offline, true))
                case "corrupt": return .term(.boolField(.corrupt, true))
                case "compilation": return .term(.boolField(.compilation, true))
                case "cue": return .term(.boolField(.cue, true))
                default: break
                }
            }

            if let field = mapFieldPrefix(prefix) {
                if let term = try buildScopedTerm(field: field, rawValue: remainder, strict: strict) {
                    return .term(term)
                }
            }
        }

        return .term(.freeText(raw, isPhrase: false))
    }

    private static func mapFieldPrefix(_ prefix: String) -> SearchField? {
        switch prefix {
        case "title": return .title
        case "artist": return .artist
        case "album": return .album
        case "albumartist", "album_artist": return .albumArtist
        case "genre": return .genre
        case "composer": return .composer
        case "work": return .work
        case "movement": return .movement
        case "conductor": return .conductor
        case "performer": return .performer
        case "orchestra": return .orchestra
        case "year": return .year
        case "originalyear", "original_year": return .originalYear
        case "decade": return .decade
        case "added", "dateadded", "date_added": return .dateAdded
        case "played", "lastplayed", "last_played": return .lastPlayed
        case "format": return .format
        case "bitrate": return .bitrate
        case "samplerate", "sample_rate": return .sampleRate
        case "bitdepth", "bit_depth": return .bitDepth
        case "rating": return .rating
        case "plays", "playcount", "play_count": return .plays
        case "skips", "skipped", "skipcount", "skip_count": return .skips
        case "bpm": return .bpm
        case "duration": return .duration
        case "dr", "dynamicrange", "dynamic_range": return .dynamicRange
        case "integrity", "spectral", "spectral_verdict": return .integrity
        case "path", "filepath", "file_path": return .path
        case "source": return .source
        case "label", "recordlabel", "record_label": return .label
        case "comment": return .comment
        case "grouping": return .grouping
        case "mood": return .mood
        case "style": return .style
        case "hires", "hi_res", "is_hires": return .hiRes
        case "lossless", "is_lossless": return .lossless
        case "offline", "is_offline": return .offline
        case "corrupt", "is_corrupt": return .corrupt
        case "loved", "is_loved": return .loved
        case "compilation", "is_compilation": return .compilation
        case "cue", "iscue", "is_cue": return .cue
        case "has": return .has
        default:
            return nil
        }
    }

    private static func buildScopedTerm(field: SearchField, rawValue: String, strict: Bool) throws -> SearchTerm? {
        let value = stripOuterQuotes(rawValue)
        if value.isEmpty && !strict {
            // Live typing e.g. `artist:` - ignore empty partial filter rather than matching nothing
            return .freeText("", isPhrase: false)
        }

        switch field {
        // Text fields
        case .title, .artist, .album, .albumArtist, .genre, .composer, .work, .movement,
             .conductor, .performer, .orchestra, .format, .integrity, .path, .source, .label, .comment, .grouping, .mood, .style:
            let (matcher, _) = try parseFieldValue(rawValue, allowNumeric: false, strict: strict)
            return .textField(field, matcher)

        // Numeric fields
        case .year, .originalYear, .bitrate, .sampleRate, .bitDepth, .rating, .plays, .skips, .bpm, .duration, .dynamicRange:
            if let constraint = parseNumericConstraint(value, field: field) {
                return .numericField(field, constraint)
            }
            if strict {
                throw SonoKeepError.invalidQuery("Invalid numeric filter value '\(value)'")
            }
            return .freeText(value, isPhrase: false)

        // Decade shorthand: e.g. 1970s or 1970 -> 1970..1979
        case .decade:
            if let constraint = parseDecadeConstraint(value) {
                return .numericField(.decade, constraint)
            }
            if strict {
                throw SonoKeepError.invalidQuery("Invalid decade value '\(value)'")
            }
            return .freeText(value, isPhrase: false)

        // Relative date & play-state filters (`added:<7d`, `added:>30d`, `added:<24h`, `played:<7d`, `played:>90d`, `played:never`)
        case .dateAdded, .lastPlayed:
            if let rel = parseRelativeDateConstraint(value) {
                return .relativeDateField(field, rel)
            }
            if strict {
                throw SonoKeepError.invalidQuery("Invalid relative date filter '\(value)'")
            }
            return .freeText(value, isPhrase: false)

        // Boolean fields
        case .hiRes, .lossless, .offline, .corrupt, .loved, .compilation, .cue:
            if let boolVal = parseBoolValue(value) {
                return .boolField(field, boolVal)
            }
            if strict {
                throw SonoKeepError.invalidQuery("Invalid boolean value '\(value)'")
            }
            return .boolField(field, true)

        // has: attributes
        case .has:
            switch value.lowercased() {
            case "artwork", "cover", "art": return .hasAttribute(.artwork)
            case "lyrics", "lyric": return .hasAttribute(.lyrics)
            case "replaygain", "rg": return .hasAttribute(.replayGain)
            case "frontcover", "front": return .hasAttribute(.frontCover)
            case "backcover", "back": return .hasAttribute(.backCover)
            case "booklet": return .hasAttribute(.booklet)
            default:
                if strict {
                    throw SonoKeepError.invalidQuery("Unknown 'has:' attribute '\(value)'")
                }
                return .freeText("has:\(value)", isPhrase: false)
            }

        case .virtual, .custom:
            return nil
        }
    }

    private static func parseFieldValue(
        _ rawValue: String,
        allowNumeric: Bool,
        strict: Bool
    ) throws -> (SearchTextMatcher, SearchNumericConstraint?) {
        let chars = Array(rawValue)
        if chars.first == "/", let (regex, endIdx) = try tryReadRegex(chars: chars, from: 0, strict: strict), endIdx == chars.count {
            return (.regex(regex), nil)
        }
        let unquoted = stripOuterQuotes(rawValue)
        let numeric: SearchNumericConstraint?
        if allowNumeric && !rawValue.hasPrefix("\"") {
            // Only treat as numeric constraint if it starts with comparison op or contains '..'
            if unquoted.hasPrefix(">=") || unquoted.hasPrefix("<=") || unquoted.hasPrefix("!=") ||
               unquoted.hasPrefix(">") || unquoted.hasPrefix("<") || unquoted.contains("..") {
                numeric = parseNumericConstraint(unquoted, field: .year)
            } else {
                numeric = nil
            }
        } else {
            numeric = nil
        }
        return (.contains(unquoted), numeric)
    }

    private static func stripOuterQuotes(_ s: String) -> String {
        guard s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") else {
            if s.hasPrefix("\"") {
                return String(s.dropFirst())
            }
            return s
        }
        let inner = String(s.dropFirst().dropLast())
        return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func parseBoolValue(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: return nil
        }
    }

    private static func parseDecadeConstraint(_ raw: String) -> SearchNumericConstraint? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if cleaned.contains("..") {
            let parts = cleaned.components(separatedBy: "..")
            if parts.count == 2,
               let a = parseDecadeBase(parts[0]),
               let b = parseDecadeBase(parts[1]) {
                return .range(Double(min(a, b)), Double(max(a, b) + 9))
            }
        }
        if let base = parseDecadeBase(cleaned) {
            return .range(Double(base), Double(base + 9))
        }
        return nil
    }

    private static func parseDecadeBase(_ text: String) -> Int? {
        let stripped = text.hasSuffix("s") ? String(text.dropLast()) : text
        guard let num = Int(stripped), num >= 1000 && num <= 3000 else { return nil }
        return (num / 10) * 10
    }

    private static func parseNumericConstraint(_ raw: String, field: SearchField) -> SearchNumericConstraint? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }

        // Range syntax: low..high
        if let rangeMarker = s.range(of: "..") {
            let leftStr = String(s[..<rangeMarker.lowerBound])
            let rightStr = String(s[rangeMarker.upperBound...])
            if let low = parseNumericScalar(leftStr, field: field),
               let high = parseNumericScalar(rightStr, field: field) {
                return .range(min(low, high), max(low, high))
            }
            return nil
        }

        if s.hasPrefix(">="), let v = parseNumericScalar(String(s.dropFirst(2)), field: field) {
            return .greaterThanOrEqual(v)
        }
        if s.hasPrefix("<="), let v = parseNumericScalar(String(s.dropFirst(2)), field: field) {
            return .lessThanOrEqual(v)
        }
        if s.hasPrefix("!="), let v = parseNumericScalar(String(s.dropFirst(2)), field: field) {
            return .notEqual(v)
        }
        if s.hasPrefix(">"), let v = parseNumericScalar(String(s.dropFirst(1)), field: field) {
            return .greaterThan(v)
        }
        if s.hasPrefix("<"), let v = parseNumericScalar(String(s.dropFirst(1)), field: field) {
            return .lessThan(v)
        }
        if s.hasPrefix("="), let v = parseNumericScalar(String(s.dropFirst(1)), field: field) {
            return .equal(v)
        }
        if let v = parseNumericScalar(s, field: field) {
            return .equal(v)
        }
        return nil
    }

    private static func parseRelativeDateConstraint(_ raw: String) -> SearchRelativeDateConstraint? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        switch s {
        case "never", "none", "unplayed", "false", "no", "0":
            return .never
        case "ever", "any", "yes", "true":
            return .any
        default:
            break
        }

        if let rangeMarker = s.range(of: "..") {
            let leftStr = String(s[..<rangeMarker.lowerBound])
            let rightStr = String(s[rangeMarker.upperBound...])
            if let lo = parseRelativeAgeSeconds(leftStr),
               let hi = parseRelativeAgeSeconds(rightStr) {
                return .age(.range(min(lo, hi), max(lo, hi)))
            }
            return nil
        }

        if s.hasPrefix(">="), let v = parseRelativeAgeSeconds(String(s.dropFirst(2))) {
            return .age(.greaterThanOrEqual(v))
        }
        if s.hasPrefix("<="), let v = parseRelativeAgeSeconds(String(s.dropFirst(2))) {
            return .age(.lessThanOrEqual(v))
        }
        if s.hasPrefix("!="), let v = parseRelativeAgeSeconds(String(s.dropFirst(2))) {
            return .age(.notEqual(v))
        }
        if s.hasPrefix(">"), let v = parseRelativeAgeSeconds(String(s.dropFirst(1))) {
            return .age(.greaterThan(v))
        }
        if s.hasPrefix("<"), let v = parseRelativeAgeSeconds(String(s.dropFirst(1))) {
            return .age(.lessThan(v))
        }
        if s.hasPrefix("="), let v = parseRelativeAgeSeconds(String(s.dropFirst(1))) {
            return .age(.equal(v))
        }
        if let v = parseRelativeAgeSeconds(s) {
            return .age(.lessThanOrEqual(v))
        }
        return nil
    }

    private static func parseRelativeAgeSeconds(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        let units: [(suffix: String, multiplier: Double)] = [
            ("months", 30.0 * 86_400.0),
            ("month", 30.0 * 86_400.0),
            ("years", 365.0 * 86_400.0),
            ("year", 365.0 * 86_400.0),
            ("weeks", 7.0 * 86_400.0),
            ("week", 7.0 * 86_400.0),
            ("days", 86_400.0),
            ("day", 86_400.0),
            ("hours", 3_600.0),
            ("hour", 3_600.0),
            ("mins", 60.0),
            ("min", 60.0),
            ("secs", 1.0),
            ("sec", 1.0),
            ("hrs", 3_600.0),
            ("hr", 3_600.0),
            ("wks", 7.0 * 86_400.0),
            ("wk", 7.0 * 86_400.0),
            ("yrs", 365.0 * 86_400.0),
            ("yr", 365.0 * 86_400.0),
            ("mo", 30.0 * 86_400.0),
            ("d", 86_400.0),
            ("h", 3_600.0),
            ("w", 7.0 * 86_400.0),
            ("y", 365.0 * 86_400.0),
            ("m", 60.0),
            ("s", 1.0)
        ]
        for (suffix, mult) in units {
            if s.hasSuffix(suffix) {
                let numPart = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if let val = Double(numPart), val.isFinite, val >= 0 {
                    return val * mult
                }
                return nil
            }
        }
        if let val = Double(s), val.isFinite, val >= 0 {
            return val * 86_400.0
        }
        return nil
    }

    private static func parseNumericScalar(_ raw: String, field: SearchField) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }

        switch field {
        case .rating:
            guard let num = Double(s), num >= 0 else { return nil }
            // Seamlessly convert 0...5 star shorthand to 0...100 rating scale
            if num <= 5.0 {
                return num * 20.0
            }
            return num

        case .sampleRate:
            if s.hasSuffix("khz"), let num = Double(s.dropLast(3)) {
                return num * 1000.0
            }
            if s.hasSuffix("k"), let num = Double(s.dropLast(1)) {
                return num * 1000.0
            }
            if s.hasSuffix("hz"), let num = Double(s.dropLast(2)) {
                return num
            }
            return Double(s)

        case .bitrate:
            if s.hasSuffix("kbps"), let num = Double(s.dropLast(4)) {
                return num
            }
            if s.hasSuffix("k"), let num = Double(s.dropLast(1)) {
                return num
            }
            return Double(s)

        case .bitDepth:
            if s.hasSuffix("bit"), let num = Double(s.dropLast(3)) {
                return num
            }
            return Double(s)

        case .duration:
            if s.contains(":") {
                let parts = s.components(separatedBy: ":")
                if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) {
                    return m * 60.0 + sec
                }
                if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) {
                    return h * 3600.0 + m * 60.0 + sec
                }
            }
            if s.hasSuffix("m"), let num = Double(s.dropLast(1)) {
                return num * 60.0
            }
            if s.hasSuffix("s"), let num = Double(s.dropLast(1)) {
                return num
            }
            return Double(s)

        case .dynamicRange:
            if s.hasPrefix("dr"), let num = Double(s.dropFirst(2)) {
                return num
            }
            return Double(s)

        default:
            return Double(s)
        }
    }
}
