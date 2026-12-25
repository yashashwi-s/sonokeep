import Foundation

// MARK: - EqualizerAPO / Peace / AutoEQ / Squiglink Codec

/// Result of parsing an EqualizerAPO, Peace, AutoEQ, or Squiglink `.txt` parametric EQ profile.
public struct EqualizerAPOParsedProfile: Sendable, Hashable {
    public var name: String
    public var preampDb: Double
    public var bands: [EQBand]
    public var warnings: [String]

    public init(
        name: String,
        preampDb: Double = 0.0,
        bands: [EQBand] = [],
        warnings: [String] = []
    ) {
        self.name = name
        self.preampDb = preampDb
        self.bands = bands
        self.warnings = warnings
    }
}

/// Pure, zero-dependency parser and exporter for EqualizerAPO / Peace / AutoEQ / Squiglink `.txt` files.
public enum EqualizerAPOCodec: Sendable {

    /// Parses EqualizerAPO / Peace / AutoEQ / Squiglink `.txt` profiles, handling:
    /// - `#` comments (full-line and inline) and `# Profile:` / `# Name:` headers
    /// - `Preamp: -6.4 dB` (including decimal comma `-6,4 dB`)
    /// - `Filter [N]: ON/OFF PK/LSC/LS/HSC/HS/LP/LPQ/HP/HPQ/NO/BP/AP Fc ... Hz [Gain ... dB] [Q ... | BW Oct ...]`
    /// - `GraphicEQ: f1 g1; f2 g2; ...` fallback when no parametric `Filter` lines are present
    public static func parse(_ text: String, defaultName: String = "Imported Profile") -> EqualizerAPOParsedProfile {
        var resolvedName = defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName.isEmpty { resolvedName = "Imported Profile" }

        var preampDb: Double? = nil
        var bands: [EQBand] = []
        var graphicPairs: [(Double, Double)] = []
        var warnings: [String] = []

        let lines = text.components(separatedBy: .newlines)
        for (lineIndex, rawLine) in lines.enumerated() {
            let lineNumber = lineIndex + 1
            let trimmedRaw = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRaw.isEmpty else { continue }

            // Check explicit profile name comment header (`# Profile: ...` or `# Name: ...`)
            if trimmedRaw.hasPrefix("#") {
                let commentBody = String(trimmedRaw.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let extracted = extractMetadataName(from: commentBody) {
                    resolvedName = extracted
                }
                continue
            }

            // Strip inline `#` comment
            let effectiveLine: String
            if let hashIdx = trimmedRaw.firstIndex(of: "#") {
                effectiveLine = String(trimmedRaw[..<hashIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                effectiveLine = trimmedRaw
            }
            guard !effectiveLine.isEmpty else { continue }

            let lower = effectiveLine.lowercased()

            // Preamp directive
            if lower.hasPrefix("preamp:") {
                let rhs = String(effectiveLine.dropFirst("preamp:".count)).trimmingCharacters(in: .whitespaces)
                if let parsed = parseLeadingDecimal(rhs) {
                    preampDb = max(-36.0, min(24.0, parsed))
                } else {
                    warnings.append("Line \(lineNumber): could not parse Preamp value '\(rhs)'.")
                }
                continue
            }

            // GraphicEQ directive (AutoEQ fallback)
            if lower.hasPrefix("graphiceq:") {
                let rhs = String(effectiveLine.dropFirst("graphiceq:".count))
                for entry in rhs.split(separator: ";") {
                    let parts = entry.split(whereSeparator: { $0.isWhitespace })
                    if parts.count >= 2,
                       let f = parseDecimal(String(parts[0])), (1...1_000_000).contains(f),
                       let g = parseDecimal(String(parts[1])) {
                        graphicPairs.append((f, g))
                    }
                }
                continue
            }

            // Filter directive (`Filter 1: ...` or `Filter: ...`)
            if lower.hasPrefix("filter") {
                guard let colonIdx = effectiveLine.firstIndex(of: ":") else {
                    warnings.append("Line \(lineNumber): malformed Filter line missing ':'.")
                    continue
                }
                let body = String(effectiveLine[effectiveLine.index(after: colonIdx)...])
                    .trimmingCharacters(in: .whitespaces)
                switch parseFilterBody(body, lineNumber: lineNumber) {
                case .band(let band):
                    bands.append(band)
                case .ignored:
                    break
                case .warning(let msg):
                    warnings.append(msg)
                }
                continue
            }
        }

        // Convert GraphicEQ pairs if no parametric Filter bands were found
        if bands.isEmpty && !graphicPairs.isEmpty {
            let sortedPairs = EQPlotGeometry.thinned(graphicPairs.sorted { $0.0 < $1.0 })
            for idx in 0..<sortedPairs.count {
                let (freq, gain) = sortedPairs[idx]
                let bwOctaves: Double
                if sortedPairs.count == 1 {
                    bwOctaves = 1.0
                } else if idx == 0 {
                    bwOctaves = max(0.1, log2(sortedPairs[1].0 / freq))
                } else if idx == sortedPairs.count - 1 {
                    bwOctaves = max(0.1, log2(freq / sortedPairs[idx - 1].0))
                } else {
                    let lo = log2(freq / sortedPairs[idx - 1].0)
                    let hi = log2(sortedPairs[idx + 1].0 / freq)
                    bwOctaves = max(0.1, 0.5 * (lo + hi))
                }
                let twoPowBW = pow(2.0, bwOctaves)
                let q = sqrt(twoPowBW) / max(1e-4, twoPowBW - 1.0)
                bands.append(EQBand(
                    frequencyHz: min(20_000.0, max(10.0, freq)),
                    gainDb: max(-24.0, min(24.0, gain)),
                    q: min(max(q, 0.4), 12.0),
                    filterType: .peaking,
                    isEnabled: true
                ))
            }
            let fittedGains = EQPlotGeometry.gainsMatchingCurve(bands: bands, targetsDb: bands.map(\.gainDb))
            for i in bands.indices { bands[i].gainDb = fittedGains[i] }
            if preampDb == nil {
                let maxBoost = sortedPairs.map(\.1).max() ?? 0.0
                if maxBoost > 0 {
                    preampDb = -maxBoost
                }
            }
        }

        return EqualizerAPOParsedProfile(
            name: resolvedName,
            preampDb: preampDb ?? 0.0,
            bands: bands,
            warnings: warnings
        )
    }

    /// Exports an EQ profile as clean, POSIX-formatted, round-trippable EqualizerAPO `.txt`.
    public static func export(name: String, preampDb: Double, bands: [EQBand]) -> String {
        let cleanName = name
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = []
        if !cleanName.isEmpty {
            lines.append("# Profile: \(cleanName)")
        }
        let safePreamp = preampDb.isFinite ? preampDb : 0.0
        lines.append("Preamp: \(formatDecimal(safePreamp, decimals: 2)) dB")

        for (idx, band) in bands.enumerated() {
            let state = band.isEnabled ? "ON" : "OFF"
            let code = apoCode(for: band.filterType)
            let freqStr = formatFrequency(band.frequencyHz)
            let qStr = formatDecimal(max(0.05, band.q.isFinite ? band.q : 0.7071), decimals: 3)

            if EQPlotGeometry.supportsGainAdjustment(band.filterType) {
                let gainStr = formatDecimal(band.gainDb.isFinite ? band.gainDb : 0.0, decimals: 2)
                lines.append("Filter \(idx + 1): \(state) \(code) Fc \(freqStr) Hz Gain \(gainStr) dB Q \(qStr)")
            } else {
                lines.append("Filter \(idx + 1): \(state) \(code) Fc \(freqStr) Hz Q \(qStr)")
            }
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Internal Helpers

    private enum FilterParseOutcome {
        case band(EQBand)
        case ignored
        case warning(String)
    }

    private static func parseFilterBody(_ body: String, lineNumber: Int) -> FilterParseOutcome {
        let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else {
            return .warning("Line \(lineNumber): incomplete Filter definition '\(body)'.")
        }

        var idx = 0
        let stateToken = tokens[idx].uppercased()
        let isEnabled: Bool
        if stateToken == "ON" {
            isEnabled = true
            idx += 1
        } else if stateToken == "OFF" {
            isEnabled = false
            idx += 1
        } else {
            isEnabled = true
        }

        guard idx < tokens.count else {
            return .warning("Line \(lineNumber): missing filter type.")
        }

        let rawType = tokens[idx].uppercased()
        idx += 1

        if rawType == "NONE" {
            return .ignored
        }

        let filterType: EQFilterType
        switch rawType {
        case "PK", "PEQ":
            filterType = .peaking
        case "LSC", "LS", "LSCQ", "LSQ":
            filterType = .lowShelf
        case "HSC", "HS", "HSCQ", "HSQ":
            filterType = .highShelf
        case "LP", "LPQ":
            filterType = .lowPass
        case "HP", "HPQ":
            filterType = .highPass
        case "NO", "NOTCH", "BR":
            filterType = .notch
        case "BP", "BPF":
            filterType = .bandPass
        case "AP", "APF":
            filterType = .allPass
        default:
            return .warning("Line \(lineNumber): unsupported filter type '\(rawType)'.")
        }

        // Handle optional EqualizerAPO shelf slope token like `LS 6dB Fc ...` or `LS 12dB Fc ...`
        if idx < tokens.count {
            let maybeSlope = tokens[idx].lowercased()
            if (maybeSlope.hasSuffix("db") || maybeSlope.hasSuffix("db/oct")) && maybeSlope != "db" {
                idx += 1
            }
        }

        var frequencyHz: Double? = nil
        var gainDb: Double = 0.0
        var qValue: Double? = nil
        var bwOctaves: Double? = nil

        // Labelled: a plain `break` leaves only the `switch`, and a line that ends in "Gain" would be read for ever.
        values: while idx < tokens.count {
            let key = tokens[idx].lowercased()
            switch key {
            case "fc":
                guard idx + 1 < tokens.count else { break values }
                if let val = parseDecimal(tokens[idx + 1]) {
                    var hz = val
                    if idx + 2 < tokens.count {
                        let unit = tokens[idx + 2].lowercased()
                        if unit == "khz" {
                            hz *= 1_000.0
                            idx += 1
                        } else if unit == "hz" {
                            idx += 1
                        }
                    }
                    frequencyHz = hz
                }
                idx += 2

            case "gain":
                guard idx + 1 < tokens.count else { break values }
                if let val = parseDecimal(tokens[idx + 1]) {
                    gainDb = val
                    if idx + 2 < tokens.count && tokens[idx + 2].lowercased() == "db" {
                        idx += 1
                    }
                }
                idx += 2

            case "q":
                guard idx + 1 < tokens.count else { break values }
                if let val = parseDecimal(tokens[idx + 1]) {
                    qValue = val
                }
                idx += 2

            case "bw":
                // `BW Oct <value>`
                if idx + 2 < tokens.count && tokens[idx + 1].lowercased() == "oct",
                   let val = parseDecimal(tokens[idx + 2]) {
                    bwOctaves = val
                    idx += 3
                } else if idx + 1 < tokens.count, let val = parseDecimal(tokens[idx + 1]) {
                    bwOctaves = val
                    idx += 2
                } else {
                    idx += 1
                }

            default:
                idx += 1
            }
        }

        guard let fc = frequencyHz, fc.isFinite, fc > 0 else {
            return .warning("Line \(lineNumber): missing or invalid Fc frequency in '\(body)'.")
        }

        let resolvedQ: Double
        if let q = qValue, q.isFinite, q > 0 {
            resolvedQ = max(0.05, min(24.0, q))
        } else if let bw = bwOctaves, bw.isFinite, bw > 0 {
            let twoPowBW = pow(2.0, bw)
            let converted = sqrt(twoPowBW) / max(1e-6, twoPowBW - 1.0)
            resolvedQ = max(0.05, min(24.0, converted))
        } else {
            resolvedQ = 0.7071
        }

        let clampedFreq = min(20_000.0, max(10.0, fc))
        let clampedGain = EQPlotGeometry.supportsGainAdjustment(filterType)
            ? max(-24.0, min(24.0, gainDb))
            : 0.0

        return .band(EQBand(
            frequencyHz: clampedFreq,
            gainDb: clampedGain,
            q: resolvedQ,
            filterType: filterType,
            isEnabled: isEnabled
        ))
    }

    private static func extractMetadataName(from commentBody: String) -> String? {
        let lower = commentBody.lowercased()
        for prefix in ["profile:", "name:"] {
            if lower.hasPrefix(prefix) {
                let candidate = String(commentBody.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func parseLeadingDecimal(_ text: String) -> Double? {
        let token = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? text
        // Strip trailing unit characters such as "dB" attached directly (e.g. "-4.5dB")
        var cleaned = token.replacingOccurrences(of: ",", with: ".")
        while let last = cleaned.last, last.isLetter {
            cleaned.removeLast()
        }
        return Double(cleaned)
    }

    private static func parseDecimal(_ token: String) -> Double? {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        while let last = cleaned.last, last.isLetter {
            cleaned.removeLast()
        }
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else {
            return nil
        }
        return value
    }

    private static func apoCode(for filterType: EQFilterType) -> String {
        switch filterType {
        case .peaking: return "PK"
        case .lowShelf: return "LSC"
        case .highShelf: return "HSC"
        case .lowPass: return "LP"
        case .highPass: return "HP"
        case .notch: return "NO"
        case .bandPass: return "BP"
        case .allPass: return "AP"
        }
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func formatFrequency(_ hz: Double) -> String {
        let safe = hz.isFinite ? max(1.0, hz) : 1_000.0
        if abs(safe - safe.rounded()) < 1e-3 {
            return String(format: "%.0f", locale: posixLocale, safe.rounded())
        }
        return formatDecimal(safe, decimals: 2)
    }

    private static func formatDecimal(_ value: Double, decimals: Int) -> String {
        let normalized = abs(value) < 1e-9 ? 0.0 : value
        let raw = String(format: "%.\(decimals)f", locale: posixLocale, normalized)
        if !raw.contains(".") { return raw }
        var trimmed = raw
        while trimmed.hasSuffix("0") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix(".") {
            trimmed.append("0")
        }
        return trimmed
    }
}
