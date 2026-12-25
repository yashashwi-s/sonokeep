import Foundation

/// A pre-compiled, validated virtual tag expression that can be evaluated lock-free across large track collections.
public struct CompiledVirtualTag: @unchecked Sendable {
    public let key: String
    public let expression: String
    fileprivate let ast: VirtualTagEngine.Expr
    fileprivate let staticRegexes: [String: NSRegularExpression]

    /// Evaluates this compiled expression for `track` without acquiring any locks. Returns `""` on runtime error.
    public func evaluate(for track: Track) -> String {
        (try? evaluateThrowing(for: track)) ?? ""
    }

    /// Evaluates this compiled expression for `track` without acquiring any locks, throwing on runtime error.
    public func evaluateThrowing(for track: Track) throws -> String {
        try VirtualTagEngine.eval(ast, track: track, staticRegexes: staticRegexes, fallbackEngine: nil).asString
    }
}

/// Compiles, validates, and evaluates MusicBee virtual tag expressions against `Track` values.
public final class VirtualTagEngine: @unchecked Sendable {
    public static let shared = VirtualTagEngine()

    private let cacheLock = NSLock()
    private var compiledCache: [String: CompiledVirtualTag] = [:]
    private var regexCache: [String: NSRegularExpression] = [:]

    public init() {}

    // MARK: - Public API

    /// Compiles and validates a `VirtualTagDefinition` once for lock-free batch evaluation across tracks.
    public func compile(_ definition: VirtualTagDefinition) throws -> CompiledVirtualTag {
        try compile(expression: definition.expression, key: definition.key)
    }

    /// Compiles and validates an expression once for lock-free batch evaluation across tracks.
    public func compile(expression: String, key: String = "") throws -> CompiledVirtualTag {
        let cached = try compiledTag(for: expression)
        if cached.key == key {
            return cached
        }
        return CompiledVirtualTag(
            key: key,
            expression: cached.expression,
            ast: cached.ast,
            staticRegexes: cached.staticRegexes
        )
    }

    /// Evaluates a pre-compiled virtual tag for `track` with zero lock acquisitions.
    public func evaluate(_ compiled: CompiledVirtualTag, for track: Track) -> String {
        compiled.evaluate(for: track)
    }

    /// Evaluates a `VirtualTagDefinition` for the given track. Returns `""` if evaluation fails.
    public func evaluate(definition: VirtualTagDefinition, for track: Track) -> String {
        (try? evaluate(expression: definition.expression, for: track)) ?? ""
    }

    /// Evaluates an arbitrary virtual tag expression for the given track.
    public func evaluate(expression: String, for track: Track) throws -> String {
        let compiled = try compiledTag(for: expression)
        let value = try Self.eval(compiled.ast, track: track, staticRegexes: compiled.staticRegexes, fallbackEngine: self)
        return value.asString
    }

    /// Evaluates all provided virtual tag definitions for a track, keyed by `definition.key`.
    public func evaluateAll(definitions: [VirtualTagDefinition], for track: Track) -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(definitions.count)
        for definition in definitions {
            result[definition.key] = evaluate(definition: definition, for: track)
        }
        return result
    }

    /// Validates syntax, identifiers, function names, arity, and static regex patterns in an expression.
    public func validate(expression: String) -> Result<Void, SonoKeepError> {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidExpression("Expression cannot be empty"))
        }
        do {
            let ast = try parseExpression(trimmed)
            var regexes: [String: NSRegularExpression] = [:]
            try validateAST(ast, staticRegexes: &regexes)
            return .success(())
        } catch let err as SonoKeepError {
            return .failure(err)
        } catch {
            return .failure(.invalidExpression(error.localizedDescription))
        }
    }

    // MARK: - AST & Compilation Cache

    private func compiledTag(for expression: String) throws -> CompiledVirtualTag {
        cacheLock.lock()
        if let cached = compiledCache[expression] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let ast = try parseExpression(expression)
        var staticRegexes: [String: NSRegularExpression] = [:]
        try validateAST(ast, staticRegexes: &staticRegexes)
        let compiled = CompiledVirtualTag(
            key: "",
            expression: expression,
            ast: ast,
            staticRegexes: staticRegexes
        )

        cacheLock.lock()
        if compiledCache.count > 512 {
            compiledCache.removeAll(keepingCapacity: true)
        }
        compiledCache[expression] = compiled
        cacheLock.unlock()
        return compiled
    }

    private func compiledRegex(pattern: String) throws -> NSRegularExpression {
        cacheLock.lock()
        if let cached = regexCache[pattern] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        do {
            let regex = try NSRegularExpression(pattern: pattern, options: [])
            cacheLock.lock()
            if regexCache.count > 256 {
                regexCache.removeAll(keepingCapacity: true)
            }
            regexCache[pattern] = regex
            cacheLock.unlock()
            return regex
        } catch {
            throw SonoKeepError.invalidExpression("Invalid regular expression '\(pattern)': \(error.localizedDescription)")
        }
    }

    private func parseExpression(_ source: String) throws -> Expr {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SonoKeepError.invalidExpression("Expression cannot be empty")
        }
        var lexer = Lexer(trimmed)
        let tokens = try lexer.tokenize()
        var parser = Parser(tokens: tokens)
        let expr = try parser.parse()
        return expr
    }

    // MARK: - Value Representation

    fileprivate enum Value: Equatable, Sendable {
        case string(String)
        case number(Double)
        case bool(Bool)

        var asString: String {
            switch self {
            case .string(let s):
                return s
            case .bool(let b):
                return b ? "true" : "false"
            case .number(let n):
                if n.isNaN || !n.isFinite {
                    return "0"
                }
                if n.rounded(.towardZero) == n && abs(n) < 1e15 {
                    return String(Int64(n))
                }
                return String(n)
            }
        }

        var asNumber: Double {
            switch self {
            case .number(let n):
                return n
            case .bool(let b):
                return b ? 1.0 : 0.0
            case .string(let s):
                return Double(s.trimmingCharacters(in: .whitespaces)) ?? 0.0
            }
        }

        var asBool: Bool {
            switch self {
            case .bool(let b):
                return b
            case .number(let n):
                return n != 0.0 && !n.isNaN
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { return false }
                let lower = trimmed.lowercased()
                return lower != "false" && lower != "0"
            }
        }

        var isEmptyForCoalesce: Bool {
            switch self {
            case .string(let s):
                return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .number, .bool:
                return false
            }
        }
    }

    // MARK: - AST Nodes

    fileprivate enum UnaryOp: Sendable {
        case not
        case negate
        case plus
    }

    fileprivate enum BinaryOp: Sendable {
        case add, subtract, multiply, divide, modulo
        case equal, notEqual
        case less, lessOrEqual, greater, greaterOrEqual
        case and, or
    }

    fileprivate indirect enum Expr: Sendable {
        case literal(Value)
        case identifier(String)
        case unary(UnaryOp, Expr)
        case binary(BinaryOp, Expr, Expr)
        case call(String, [Expr])
    }

    // MARK: - Known Identifiers & Functions

    private static let knownIdentifiers: Set<String> = [
        "title", "display_title", "artist", "album", "album_artist", "albumartist",
        "genre", "composer", "work", "movement", "conductor", "performer", "orchestra",
        "year", "original_year", "track_number", "disc_number", "bpm", "musical_key",
        "rating", "star_rating", "play_count", "skip_count", "duration",
        "format", "codec", "bitrate", "sample_rate", "bit_depth", "channels", "file_size",
        "is_lossless", "is_hires", "is_dsd", "is_offline", "is_corrupt", "is_loved",
        "is_compilation", "has_artwork", "has_lyrics", "has_replaygain",
        "dr", "dynamic_range", "plr", "peak_to_loudness_ratio",
        "file_path", "record_label", "grouping", "comment", "mood", "style"
    ]

    private static let maxDepth = 100

    /// Converts a finite `Double` to `Int` by truncation, clamping finite out-of-range values
    /// to `Int.min...Int.max`. Returns `nil` for NaN and ±Infinity.
    private static func clampedInt(from value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let truncated = value.rounded(.towardZero)
        if let exact = Int(exactly: truncated) {
            return exact
        }
        return truncated < 0 ? Int.min : Int.max
    }

    private func validateAST(
        _ expr: Expr,
        staticRegexes: inout [String: NSRegularExpression],
        depth: Int = 0
    ) throws {
        guard depth <= Self.maxDepth else {
            throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(Self.maxDepth)")
        }
        switch expr {
        case .literal:
            return
        case .identifier(let raw):
            let key = raw.lowercased()
            guard Self.knownIdentifiers.contains(key) else {
                throw SonoKeepError.invalidExpression("Unknown identifier '\(raw)'")
            }
        case .unary(_, let inner):
            try validateAST(inner, staticRegexes: &staticRegexes, depth: depth + 1)
        case .binary(_, let lhs, let rhs):
            try validateAST(lhs, staticRegexes: &staticRegexes, depth: depth + 1)
            try validateAST(rhs, staticRegexes: &staticRegexes, depth: depth + 1)
        case .call(let rawName, let args):
            let name = rawName.lowercased()
            switch name {
            case "if":
                guard args.count == 3 else {
                    throw SonoKeepError.invalidExpression("Function 'if' expects 3 arguments, got \(args.count)")
                }
            case "coalesce", "concat":
                guard !args.isEmpty else {
                    throw SonoKeepError.invalidExpression("Function '\(rawName)' expects at least 1 argument")
                }
            case "floor", "ceil", "round", "lower", "upper", "trim", "len", "custom", "abs":
                guard args.count == 1 else {
                    throw SonoKeepError.invalidExpression("Function '\(rawName)' expects 1 argument, got \(args.count)")
                }
            case "contains", "startswith", "endswith":
                guard args.count == 2 else {
                    throw SonoKeepError.invalidExpression("Function '\(rawName)' expects 2 arguments, got \(args.count)")
                }
            case "regex":
                guard args.count == 2 || args.count == 3 else {
                    throw SonoKeepError.invalidExpression("Function 'regex' expects 2 or 3 arguments, got \(args.count)")
                }
                if case .literal(.string(let pattern)) = args[1] {
                    staticRegexes[pattern] = try compiledRegex(pattern: pattern)
                }
            case "replace", "split":
                guard args.count == 3 else {
                    throw SonoKeepError.invalidExpression("Function '\(rawName)' expects 3 arguments, got \(args.count)")
                }
            case "substr":
                guard args.count == 2 || args.count == 3 else {
                    throw SonoKeepError.invalidExpression("Function 'substr' expects 2 or 3 arguments, got \(args.count)")
                }
            case "min", "max":
                guard args.count >= 2 else {
                    throw SonoKeepError.invalidExpression("Function '\(rawName)' expects at least 2 arguments")
                }
            default:
                throw SonoKeepError.invalidExpression("Unknown function '\(rawName)'")
            }
            for arg in args {
                try validateAST(arg, staticRegexes: &staticRegexes, depth: depth + 1)
            }
        }
    }

    // MARK: - Evaluator

    fileprivate static func eval(
        _ expr: Expr,
        track: Track,
        staticRegexes: [String: NSRegularExpression],
        fallbackEngine: VirtualTagEngine?,
        depth: Int = 0
    ) throws -> Value {
        guard depth <= maxDepth else {
            throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(maxDepth)")
        }
        switch expr {
        case .literal(let v):
            return v
        case .identifier(let raw):
            return resolveIdentifier(raw.lowercased(), track: track)
        case .unary(let op, let inner):
            let v = try eval(inner, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
            switch op {
            case .not:
                return .bool(!v.asBool)
            case .negate:
                return .number(-v.asNumber)
            case .plus:
                return .number(v.asNumber)
            }
        case .binary(let op, let lhsExpr, let rhsExpr):
            switch op {
            case .and:
                let lhs = try eval(lhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
                if !lhs.asBool { return .bool(false) }
                let rhs = try eval(rhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
                return .bool(rhs.asBool)
            case .or:
                let lhs = try eval(lhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
                if lhs.asBool { return .bool(true) }
                let rhs = try eval(rhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
                return .bool(rhs.asBool)
            default:
                break
            }

            let lhs = try eval(lhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
            let rhs = try eval(rhsExpr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth + 1)
            switch op {
            case .add:
                if case .string = lhs {
                    return .string(lhs.asString + rhs.asString)
                }
                if case .string = rhs {
                    return .string(lhs.asString + rhs.asString)
                }
                return .number(lhs.asNumber + rhs.asNumber)
            case .subtract:
                return .number(lhs.asNumber - rhs.asNumber)
            case .multiply:
                return .number(lhs.asNumber * rhs.asNumber)
            case .divide:
                let divisor = rhs.asNumber
                guard divisor != 0 else {
                    throw SonoKeepError.invalidExpression("Division by zero")
                }
                return .number(lhs.asNumber / divisor)
            case .modulo:
                let divisor = rhs.asNumber
                guard divisor != 0 else {
                    throw SonoKeepError.invalidExpression("Modulo by zero")
                }
                return .number(lhs.asNumber.truncatingRemainder(dividingBy: divisor))
            case .equal:
                return .bool(valuesEqual(lhs, rhs))
            case .notEqual:
                return .bool(!valuesEqual(lhs, rhs))
            case .less:
                return .bool(compareValues(lhs, rhs) == .orderedAscending)
            case .lessOrEqual:
                let cmp = compareValues(lhs, rhs)
                return .bool(cmp == .orderedAscending || cmp == .orderedSame)
            case .greater:
                return .bool(compareValues(lhs, rhs) == .orderedDescending)
            case .greaterOrEqual:
                let cmp = compareValues(lhs, rhs)
                return .bool(cmp == .orderedDescending || cmp == .orderedSame)
            case .and, .or:
                return .bool(false)
            }
        case .call(let rawName, let args):
            return try evalCall(
                rawName.lowercased(),
                args: args,
                track: track,
                staticRegexes: staticRegexes,
                fallbackEngine: fallbackEngine,
                depth: depth + 1
            )
        }
    }

    private static func valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool {
        switch (lhs, rhs) {
        case (.number(let a), .number(let b)):
            return a == b
        case (.bool(let a), .bool(let b)):
            return a == b
        case (.string(let a), .string(let b)):
            return a == b
        case (.number(let a), .string(let b)):
            if let num = Double(b.trimmingCharacters(in: .whitespaces)) {
                return a == num
            }
            return lhs.asString == b
        case (.string(let a), .number(let b)):
            if let num = Double(a.trimmingCharacters(in: .whitespaces)) {
                return num == b
            }
            return a == rhs.asString
        case (.bool(let a), _):
            return a == rhs.asBool
        case (_, .bool(let b)):
            return lhs.asBool == b
        }
    }

    private static func compareValues(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        if case .string(let a) = lhs, case .string(let b) = rhs {
            return a.localizedStandardCompare(b)
        }
        let a = lhs.asNumber
        let b = rhs.asNumber
        if a < b { return .orderedAscending }
        if a > b { return .orderedDescending }
        return .orderedSame
    }

    private static func resolveIdentifier(_ key: String, track: Track) -> Value {
        let effectiveLossless = track.isLossless || track.format.isLossless
        let effectiveHiRes = track.computedIsHiRes || (effectiveLossless && (track.sampleRate > 48000 || track.bitDepth > 16))
        switch key {
        case "title":
            return .string(track.title)
        case "display_title":
            return .string(track.displayTitle)
        case "artist":
            return .string(track.artistDisplay)
        case "album":
            return .string(track.album)
        case "album_artist", "albumartist":
            return .string(track.albumArtists.joined(separator: "; "))
        case "genre":
            return .string(track.genreDisplay)
        case "composer":
            return .string(track.composerDisplay)
        case "work":
            return .string(track.work ?? "")
        case "movement":
            return .string(track.movement ?? "")
        case "conductor":
            return .string(track.conductorDisplay)
        case "performer":
            return .string(track.performerDisplay)
        case "orchestra":
            return .string(track.orchestra ?? "")
        case "year":
            return .number(Double(track.year ?? 0))
        case "original_year":
            return .number(Double(track.originalYear ?? 0))
        case "track_number":
            return .number(Double(track.trackNumber ?? 0))
        case "disc_number":
            return .number(Double(track.discNumber ?? 0))
        case "bpm":
            return .number(Double(track.bpm ?? 0))
        case "musical_key":
            return .string(track.musicalKey ?? "")
        case "rating":
            return .number(Double(track.rating))
        case "star_rating":
            return .number(track.starRating)
        case "play_count":
            return .number(Double(track.playCount))
        case "skip_count":
            return .number(Double(track.skipCount))
        case "duration":
            return .number(track.effectiveDurationSeconds)
        case "format":
            return .string(track.format.displayName)
        case "codec":
            return .string(track.codecName)
        case "bitrate":
            return .number(Double(track.bitrateKbps))
        case "sample_rate":
            return .number(Double(track.sampleRate))
        case "bit_depth":
            return .number(Double(track.bitDepth))
        case "channels":
            return .number(Double(track.channels))
        case "file_size":
            return .number(Double(track.fileSize))
        case "is_lossless":
            return .bool(effectiveLossless)
        case "is_hires":
            return .bool(effectiveHiRes)
        case "is_dsd":
            return .bool(track.format.isDSD)
        case "is_offline":
            return .bool(track.isOffline)
        case "is_corrupt":
            return .bool(track.isCorrupt)
        case "is_loved":
            return .bool(track.isLoved)
        case "is_compilation":
            return .bool(track.isCompilation)
        case "has_artwork":
            return .bool(track.hasFrontCover || track.artworkHash != nil)
        case "has_lyrics":
            return .bool(track.hasLyrics)
        case "has_replaygain":
            return .bool(track.replayGainTrackDb != nil || track.replayGainAlbumDb != nil)
        case "dr", "dynamic_range":
            return .number(Double(track.dynamicRangeDR ?? 0))
        case "plr", "peak_to_loudness_ratio":
            return .number(track.peakToLoudnessRatio ?? 0.0)
        case "file_path":
            return .string(track.filePath)
        case "record_label":
            return .string(track.recordLabel ?? "")
        case "grouping":
            return .string(track.grouping ?? "")
        case "comment":
            return .string(track.comment ?? "")
        case "mood":
            return .string(track.moods.joined(separator: "; "))
        case "style":
            return .string(track.styles.joined(separator: "; "))
        default:
            return .string("")
        }
    }

    private static func evalCall(
        _ name: String,
        args: [Expr],
        track: Track,
        staticRegexes: [String: NSRegularExpression],
        fallbackEngine: VirtualTagEngine?,
        depth: Int
    ) throws -> Value {
        func evalArg(_ expr: Expr) throws -> Value {
            try eval(expr, track: track, staticRegexes: staticRegexes, fallbackEngine: fallbackEngine, depth: depth)
        }

        switch name {
        case "if":
            let cond = try evalArg(args[0])
            return cond.asBool ? try evalArg(args[1]) : try evalArg(args[2])

        case "coalesce":
            for arg in args {
                let value = try evalArg(arg)
                if !value.isEmptyForCoalesce {
                    return value
                }
            }
            return .string("")

        case "concat":
            var output = ""
            for arg in args {
                output += try evalArg(arg).asString
            }
            return .string(output)

        case "floor":
            return .number(Foundation.floor(try evalArg(args[0]).asNumber))

        case "ceil":
            return .number(Foundation.ceil(try evalArg(args[0]).asNumber))

        case "round":
            return .number(Foundation.round(try evalArg(args[0]).asNumber))

        case "abs":
            return .number(Swift.abs(try evalArg(args[0]).asNumber))

        case "min":
            var best = try evalArg(args[0]).asNumber
            for arg in args.dropFirst() {
                best = Swift.min(best, try evalArg(arg).asNumber)
            }
            return .number(best)

        case "max":
            var best = try evalArg(args[0]).asNumber
            for arg in args.dropFirst() {
                best = Swift.max(best, try evalArg(arg).asNumber)
            }
            return .number(best)

        case "lower":
            return .string(try evalArg(args[0]).asString.lowercased())

        case "upper":
            return .string(try evalArg(args[0]).asString.uppercased())

        case "trim":
            return .string(try evalArg(args[0]).asString.trimmingCharacters(in: .whitespacesAndNewlines))

        case "contains":
            let s = try evalArg(args[0]).asString
            let sub = try evalArg(args[1]).asString
            return .bool(sub.isEmpty || s.contains(sub))

        case "startswith":
            let s = try evalArg(args[0]).asString
            let prefix = try evalArg(args[1]).asString
            return .bool(s.hasPrefix(prefix))

        case "endswith":
            let s = try evalArg(args[0]).asString
            let suffix = try evalArg(args[1]).asString
            return .bool(s.hasSuffix(suffix))

        case "regex":
            let s = try evalArg(args[0]).asString
            let pattern = try evalArg(args[1]).asString
            let regex: NSRegularExpression
            if let precompiled = staticRegexes[pattern] {
                regex = precompiled
            } else if let fallbackEngine {
                regex = try fallbackEngine.compiledRegex(pattern: pattern)
            } else {
                do {
                    regex = try NSRegularExpression(pattern: pattern, options: [])
                } catch {
                    throw SonoKeepError.invalidExpression("Invalid regular expression '\(pattern)': \(error.localizedDescription)")
                }
            }
            let nsString = s as NSString
            let range = NSRange(location: 0, length: nsString.length)
            if args.count == 3 {
                guard let groupIdx = clampedInt(from: try evalArg(args[2]).asNumber),
                      let match = regex.firstMatch(in: s, range: range),
                      groupIdx >= 0, groupIdx < match.numberOfRanges else {
                    return .string("")
                }
                let groupRange = match.range(at: groupIdx)
                guard groupRange.location != NSNotFound else { return .string("") }
                return .string(nsString.substring(with: groupRange))
            }
            return .bool(regex.firstMatch(in: s, range: range) != nil)

        case "replace":
            let s = try evalArg(args[0]).asString
            let old = try evalArg(args[1]).asString
            let new = try evalArg(args[2]).asString
            if old.isEmpty { return .string(s) }
            return .string(s.replacingOccurrences(of: old, with: new))

        case "split":
            let s = try evalArg(args[0]).asString
            let delim = try evalArg(args[1]).asString
            guard let idx = clampedInt(from: try evalArg(args[2]).asNumber) else {
                return .string("")
            }
            let parts = delim.isEmpty ? s.map(String.init) : s.components(separatedBy: delim)
            let resolvedIdx = idx < 0 ? (parts.count + idx) : idx
            guard resolvedIdx >= 0 && resolvedIdx < parts.count else {
                return .string("")
            }
            return .string(parts[resolvedIdx])

        case "substr":
            let s = try evalArg(args[0]).asString
            guard let rawStart = clampedInt(from: try evalArg(args[1]).asNumber) else {
                return .string("")
            }
            let start = max(0, rawStart)
            let count = s.count
            guard start < count else { return .string("") }
            let startIdx = s.index(s.startIndex, offsetBy: start)
            if args.count == 3 {
                guard let rawLength = clampedInt(from: try evalArg(args[2]).asNumber) else {
                    return .string("")
                }
                let maxLength = count - start
                let length = min(max(0, rawLength), maxLength)
                let endIdx = s.index(startIdx, offsetBy: length)
                return .string(String(s[startIdx..<endIdx]))
            }
            return .string(String(s[startIdx...]))

        case "len":
            let s = try evalArg(args[0]).asString
            return .number(Double(s.count))

        case "custom":
            let key = try evalArg(args[0]).asString
            if let values = track.customFields[key] {
                return .string(values.joined(separator: "; "))
            }
            let lowerKey = key.lowercased()
            if let match = track.customFields.first(where: { $0.key.lowercased() == lowerKey }) {
                return .string(match.value.joined(separator: "; "))
            }
            return .string("")

        default:
            throw SonoKeepError.invalidExpression("Unknown function '\(name)'")
        }
    }

    // MARK: - Lexer

    private enum TokenKind: Equatable {
        case number(Double)
        case string(String)
        case bool(Bool)
        case identifier(String)
        case plus, minus, star, slash, percent
        case equalEqual, bangEqual, less, lessEqual, greater, greaterEqual
        case andAnd, orOr, bang
        case leftParen, rightParen, comma
        case eof
    }

    private struct Token {
        let kind: TokenKind
        let position: Int
    }

    private struct Lexer {
        private let chars: [Character]
        private var index: Int = 0

        init(_ input: String) {
            self.chars = Array(input)
        }

        mutating func tokenize() throws -> [Token] {
            var tokens: [Token] = []
            while index < chars.count {
                skipWhitespace()
                guard index < chars.count else { break }
                let start = index
                let ch = chars[index]

                switch ch {
                case "(":
                    index += 1
                    tokens.append(Token(kind: .leftParen, position: start))
                case ")":
                    index += 1
                    tokens.append(Token(kind: .rightParen, position: start))
                case ",":
                    index += 1
                    tokens.append(Token(kind: .comma, position: start))
                case "+":
                    index += 1
                    tokens.append(Token(kind: .plus, position: start))
                case "-":
                    index += 1
                    tokens.append(Token(kind: .minus, position: start))
                case "*":
                    index += 1
                    tokens.append(Token(kind: .star, position: start))
                case "/":
                    index += 1
                    tokens.append(Token(kind: .slash, position: start))
                case "%":
                    index += 1
                    tokens.append(Token(kind: .percent, position: start))
                case "=":
                    if peek(1) == "=" {
                        index += 2
                        tokens.append(Token(kind: .equalEqual, position: start))
                    } else {
                        throw SonoKeepError.invalidExpression("Unexpected '=' at position \(start); did you mean '=='?")
                    }
                case "!":
                    if peek(1) == "=" {
                        index += 2
                        tokens.append(Token(kind: .bangEqual, position: start))
                    } else {
                        index += 1
                        tokens.append(Token(kind: .bang, position: start))
                    }
                case "<":
                    if peek(1) == "=" {
                        index += 2
                        tokens.append(Token(kind: .lessEqual, position: start))
                    } else {
                        index += 1
                        tokens.append(Token(kind: .less, position: start))
                    }
                case ">":
                    if peek(1) == "=" {
                        index += 2
                        tokens.append(Token(kind: .greaterEqual, position: start))
                    } else {
                        index += 1
                        tokens.append(Token(kind: .greater, position: start))
                    }
                case "&":
                    if peek(1) == "&" {
                        index += 2
                        tokens.append(Token(kind: .andAnd, position: start))
                    } else {
                        throw SonoKeepError.invalidExpression("Unexpected '&' at position \(start); did you mean '&&'?")
                    }
                case "|":
                    if peek(1) == "|" {
                        index += 2
                        tokens.append(Token(kind: .orOr, position: start))
                    } else {
                        throw SonoKeepError.invalidExpression("Unexpected '|' at position \(start); did you mean '||'?")
                    }
                case "\"", "'":
                    let str = try readString(quote: ch, startPos: start)
                    tokens.append(Token(kind: .string(str), position: start))
                default:
                    if ch.isNumber || (ch == "." && (peek(1)?.isNumber ?? false)) {
                        let num = try readNumber(startPos: start)
                        tokens.append(Token(kind: .number(num), position: start))
                    } else if isIdentStart(ch) {
                        let ident = readIdentifier()
                        switch ident.lowercased() {
                        case "true":
                            tokens.append(Token(kind: .bool(true), position: start))
                        case "false":
                            tokens.append(Token(kind: .bool(false), position: start))
                        default:
                            tokens.append(Token(kind: .identifier(ident), position: start))
                        }
                    } else {
                        throw SonoKeepError.invalidExpression("Unexpected character '\(ch)' at position \(start)")
                    }
                }
            }
            tokens.append(Token(kind: .eof, position: index))
            return tokens
        }

        private func peek(_ offset: Int) -> Character? {
            let target = index + offset
            return target < chars.count ? chars[target] : nil
        }

        private mutating func skipWhitespace() {
            while index < chars.count && chars[index].isWhitespace {
                index += 1
            }
        }

        private func isIdentStart(_ ch: Character) -> Bool {
            ch.isLetter || ch == "_"
        }

        private func isIdentContinue(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == "_"
        }

        private mutating func readIdentifier() -> String {
            let start = index
            while index < chars.count && isIdentContinue(chars[index]) {
                index += 1
            }
            return String(chars[start..<index])
        }

        private mutating func readNumber(startPos: Int) throws -> Double {
            let start = index
            var sawDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    index += 1
                } else if c == "." && !sawDot {
                    sawDot = true
                    index += 1
                } else {
                    break
                }
            }
            let text = String(chars[start..<index])
            guard let num = Double(text) else {
                throw SonoKeepError.invalidExpression("Invalid number literal '\(text)' at position \(startPos)")
            }
            return num
        }

        private mutating func readString(quote: Character, startPos: Int) throws -> String {
            index += 1 // consume opening quote
            var result = ""
            while index < chars.count {
                let c = chars[index]
                if c == quote {
                    index += 1
                    return result
                }
                if c == "\\" {
                    index += 1
                    guard index < chars.count else {
                        throw SonoKeepError.invalidExpression("Unterminated escape sequence at position \(index)")
                    }
                    let escaped = chars[index]
                    index += 1
                    switch escaped {
                    case "\"": result.append("\"")
                    case "'": result.append("'")
                    case "\\": result.append("\\")
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    default: result.append(escaped)
                    }
                } else {
                    result.append(c)
                    index += 1
                }
            }
            throw SonoKeepError.invalidExpression("Unterminated string literal starting at position \(startPos)")
        }
    }

    // MARK: - Recursive Descent Parser

    private struct Parser {
        private let tokens: [Token]
        private var pos: Int = 0
        private var depth: Int = 0

        init(tokens: [Token]) {
            self.tokens = tokens
        }

        private var current: Token {
            tokens[min(pos, tokens.count - 1)]
        }

        mutating func parse() throws -> Expr {
            let expr = try parseOr()
            guard current.kind == .eof else {
                throw SonoKeepError.invalidExpression("Unexpected token at position \(current.position)")
            }
            return expr
        }

        private mutating func parseOr() throws -> Expr {
            var expr = try parseAnd()
            while current.kind == .orOr {
                pos += 1
                let rhs = try parseAnd()
                expr = .binary(.or, expr, rhs)
            }
            return expr
        }

        private mutating func parseAnd() throws -> Expr {
            var expr = try parseEquality()
            while current.kind == .andAnd {
                pos += 1
                let rhs = try parseEquality()
                expr = .binary(.and, expr, rhs)
            }
            return expr
        }

        private mutating func parseEquality() throws -> Expr {
            var expr = try parseComparison()
            while true {
                switch current.kind {
                case .equalEqual:
                    pos += 1
                    expr = .binary(.equal, expr, try parseComparison())
                case .bangEqual:
                    pos += 1
                    expr = .binary(.notEqual, expr, try parseComparison())
                default:
                    return expr
                }
            }
        }

        private mutating func parseComparison() throws -> Expr {
            var expr = try parseAdditive()
            while true {
                switch current.kind {
                case .less:
                    pos += 1
                    expr = .binary(.less, expr, try parseAdditive())
                case .lessEqual:
                    pos += 1
                    expr = .binary(.lessOrEqual, expr, try parseAdditive())
                case .greater:
                    pos += 1
                    expr = .binary(.greater, expr, try parseAdditive())
                case .greaterEqual:
                    pos += 1
                    expr = .binary(.greaterOrEqual, expr, try parseAdditive())
                default:
                    return expr
                }
            }
        }

        private mutating func parseAdditive() throws -> Expr {
            var expr = try parseMultiplicative()
            while true {
                switch current.kind {
                case .plus:
                    pos += 1
                    expr = .binary(.add, expr, try parseMultiplicative())
                case .minus:
                    pos += 1
                    expr = .binary(.subtract, expr, try parseMultiplicative())
                default:
                    return expr
                }
            }
        }

        private mutating func parseMultiplicative() throws -> Expr {
            var expr = try parseUnary()
            while true {
                switch current.kind {
                case .star:
                    pos += 1
                    expr = .binary(.multiply, expr, try parseUnary())
                case .slash:
                    pos += 1
                    expr = .binary(.divide, expr, try parseUnary())
                case .percent:
                    pos += 1
                    expr = .binary(.modulo, expr, try parseUnary())
                default:
                    return expr
                }
            }
        }

        private mutating func parseUnary() throws -> Expr {
            switch current.kind {
            case .bang:
                guard depth < VirtualTagEngine.maxDepth else {
                    throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(VirtualTagEngine.maxDepth)")
                }
                pos += 1
                depth += 1
                defer { depth -= 1 }
                return .unary(.not, try parseUnary())
            case .minus:
                guard depth < VirtualTagEngine.maxDepth else {
                    throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(VirtualTagEngine.maxDepth)")
                }
                pos += 1
                depth += 1
                defer { depth -= 1 }
                return .unary(.negate, try parseUnary())
            case .plus:
                guard depth < VirtualTagEngine.maxDepth else {
                    throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(VirtualTagEngine.maxDepth)")
                }
                pos += 1
                depth += 1
                defer { depth -= 1 }
                return .unary(.plus, try parseUnary())
            default:
                return try parsePrimary()
            }
        }

        private mutating func parsePrimary() throws -> Expr {
            let token = current
            switch token.kind {
            case .number(let n):
                pos += 1
                return .literal(.number(n))
            case .string(let s):
                pos += 1
                return .literal(.string(s))
            case .bool(let b):
                pos += 1
                return .literal(.bool(b))
            case .identifier(let name):
                pos += 1
                if current.kind == .leftParen {
                    guard depth < VirtualTagEngine.maxDepth else {
                        throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(VirtualTagEngine.maxDepth)")
                    }
                    pos += 1
                    depth += 1
                    defer { depth -= 1 }
                    var args: [Expr] = []
                    if current.kind != .rightParen {
                        while true {
                            args.append(try parseOr())
                            if current.kind == .comma {
                                pos += 1
                            } else {
                                break
                            }
                        }
                    }
                    guard current.kind == .rightParen else {
                        throw SonoKeepError.invalidExpression("Expected ')' after arguments to '\(name)' at position \(current.position)")
                    }
                    pos += 1
                    return .call(name, args)
                }
                return .identifier(name)
            case .leftParen:
                guard depth < VirtualTagEngine.maxDepth else {
                    throw SonoKeepError.invalidExpression("Expression exceeds maximum nesting depth of \(VirtualTagEngine.maxDepth)")
                }
                pos += 1
                depth += 1
                defer { depth -= 1 }
                let inner = try parseOr()
                guard current.kind == .rightParen else {
                    throw SonoKeepError.invalidExpression("Expected ')' at position \(current.position)")
                }
                pos += 1
                return inner
            default:
                throw SonoKeepError.invalidExpression("Unexpected token at position \(token.position)")
            }
        }
    }
}
