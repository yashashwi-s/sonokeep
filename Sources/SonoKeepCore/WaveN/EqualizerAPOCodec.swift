import Foundation

// MARK: - EqualizerAPO / Peace / AutoEQ / Squiglink Codec

/// Result of parsing an EqualizerAPO, Peace, AutoEQ, or Squiglink `.txt` parametric EQ profile.
public struct EqualizerAPOParsedProfile: Sendable, Hashable {
    public var name: String
    public var preampDb: Double
    public var bands: [EQBand]
    /// What the file asks for and the equalizer does not do, in words for the listener.
    public var warnings: [String]

    /// The first warnings, one to a line, short enough for a message.
    public var warningText: String {
        (warnings.prefix(4) + (warnings.count > 4 ? ["…"] : [])).joined(separator: "\n")
    }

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
///
/// The reference for what a line means is Equalizer APO itself (`BiQuadFilterFactory.cpp`, `BiQuadFilter.cpp` and the
/// configuration reference in its wiki). What this equalizer cannot do is left out and named in `warnings`.
public enum EqualizerAPOCodec: Sendable {
    /// The equalizer has room for this many bands next to its ten sliders.
    public static let maxBands = 182
    /// Filters whose shape depends on the sample rate are worked out for this one, Windows' usual rate.
    private static let referenceRate = 48_000.0

    /// What a file does to one side.
    private struct Side {
        var preampDb: Double?
        var bands: [EQBand] = []
        var graphicCurves: [[CurvePoint]] = []

        var sound: [String] {
            ["\(preampDb ?? 0)", "\(graphicCurves)"] + bands.filter(\.isEnabled).map {
                "\($0.filterType) \($0.frequencyHz) \($0.gainDb) \($0.q)"
            }
        }
    }

    private struct CurvePoint {
        var hz: Double
        var db: Double
    }

    /// Commands that change the sound in a way a list of filters cannot.
    private static let unsupportedCommands: Set<String> = [
        "include", "convolution", "copy", "delay", "if", "vstplugin", "loudnesscorrection"
    ]

    /// Reads `Preamp:`, `Filter:` and `GraphicEQ:` lines as Equalizer APO does for a stereo output: preamps and all
    /// filters add up, `Channel:`, `Device:` and `Stage:` choose what the lines after them apply to.
    /// Decimal commas, `kHz`, comments and a `# Profile:` / `# Name:` header are understood too.
    public static func parse(_ text: String, defaultName: String = "Imported Profile") -> EqualizerAPOParsedProfile {
        var resolvedName = defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName.isEmpty { resolvedName = "Imported Profile" }

        var sides = [Side(), Side()]
        var selected = [true, true]
        var firstDevice: String?
        var isDeviceSelected = true
        var hasSkippedDevice = false
        var isStageSelected = true
        var openConditions = 0
        var warnings: [String] = []

        let lines = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{2212}", with: "-")
            // "1 000 Hz" with the space that must not break a line.
            .replacingOccurrences(of: #"(?<=\d)[\u00A0\u202F](?=\d{3})"#, with: "", options: .regularExpression)
            .components(separatedBy: .newlines)
        for rawLine in lines {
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
            let line = String(trimmedRaw.prefix { $0 != "#" }).trimmingCharacters(in: .whitespacesAndNewlines)
            // Lines without a colon are headings, such as "Filter Settings file" from Room EQ Wizard.
            guard let colon = line.firstIndex(of: ":") else { continue }
            let command = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let isFilter = command.hasPrefix("filter")
            let changesSound = isFilter || command == "preamp" || command == "graphiceq"

            if command == "device" {
                if firstDevice == nil, value.lowercased() != "all" { firstDevice = value }
                isDeviceSelected = value.lowercased() == "all" || value == firstDevice
                continue
            }
            guard isDeviceSelected else {
                if changesSound { hasSkippedDevice = true }
                continue
            }
            if command == "endif" { openConditions = max(0, openConditions - 1) }
            if command == "if" { openConditions += 1 }
            if command == "channel" {
                let names = value.uppercased().split { $0.isWhitespace || $0 == "," }
                selected = [["ALL", "L", "1"], ["ALL", "R", "2"]].map { side in names.contains { side.contains(String($0)) } }
                continue
            }
            if command == "stage" {
                // "capture" is for microphones.
                isStageSelected = value.lowercased().contains("mix")
                continue
            }
            guard isStageSelected, selected[0] || selected[1] else { continue }
            if unsupportedCommands.contains(command) || (changesSound && (openConditions > 0 || value.contains("`"))) {
                warnings.append(leftOut(line))
                continue
            }

            if command == "preamp" {
                guard let gain = parseDecimal(value) else {
                    warnings.append(leftOut(line))
                    continue
                }
                for i in sides.indices where selected[i] { sides[i].preampDb = (sides[i].preampDb ?? 0) + gain }
            } else if command == "graphiceq" {
                var points: [CurvePoint] = []
                for entry in value.split(separator: ";") {
                    let parts = entry.split(whereSeparator: { $0.isWhitespace })
                    guard !parts.isEmpty else { continue }
                    if parts.count >= 2, let hz = parseDecimal(String(parts[0])), (1...1_000_000).contains(hz), let db = parseDecimal(String(parts[1])) {
                        points.append(CurvePoint(hz: hz, db: limited(db, to: -24...24, "dB", in: "GraphicEQ: \(entry)", &warnings)))
                    } else {
                        warnings.append(leftOut("GraphicEQ: \(entry)"))
                    }
                }
                guard !points.isEmpty else { continue }
                points.sort { $0.hz < $1.hz }
                for i in sides.indices where selected[i] { sides[i].graphicCurves.append(points) }
            } else if isFilter {
                switch parseFilterBody(value, line: line, warnings: &warnings) {
                case .band(let band):
                    for i in sides.indices where selected[i] { sides[i].bands.append(band) }
                case .ignored:
                    break
                case .unusable:
                    warnings.append(leftOut(line))
                }
            }
        }

        let used = sides[0].bands.isEmpty && sides[0].graphicCurves.isEmpty ? 1 : 0
        if sides[0].sound != sides[1].sound {
            warnings.append(used == 0
                ? String(localized: "The file has different settings for left and right. The equalizer treats both sides alike and uses the ones for the left.")
                : String(localized: "The file has different settings for left and right. The equalizer treats both sides alike and uses the ones for the right."))
        }
        if hasSkippedDevice, let firstDevice {
            warnings.append(String(localized: "The file has settings for several devices. Only those for “\(firstDevice)” are used."))
        }
        var side = sides[used]
        var preamp = side.preampDb ?? 0
        if !side.graphicCurves.isEmpty {
            let graphic = graphicBands(side.graphicCurves)
            side.bands += graphic.bands
            // Without a preamp in the file a graphic curve must not play louder than full scale.
            if side.preampDb == nil { preamp = -max(0, graphic.highestDb) }
            preamp += graphic.levelDb
        }
        if side.bands.count > maxBands {
            warnings.append(String(localized: "The file has \(side.bands.count) filters. Only the first \(maxBands) are used."))
        }

        return EqualizerAPOParsedProfile(
            name: resolvedName,
            preampDb: limited(preamp, to: -24...24, "dB", in: "Preamp", &warnings),
            bands: Array(side.bands.prefix(maxBands)),
            warnings: warnings
        )
    }

    /// Filters for the sum of the `GraphicEQ:` curves: straight lines between the points on a logarithmic frequency
    /// scale, level outside them. The level of the treble goes into the preamp, because filters close to half the sample rate
    /// cannot hold a level and the end of the curve would be up to 13 dB off.
    private static func graphicBands(_ curves: [[CurvePoint]]) -> (bands: [EQBand], levelDb: Double, highestDb: Double) {
        func height(of points: [CurvePoint], at hz: Double) -> Double {
            guard let next = points.firstIndex(where: { $0.hz >= hz }) else { return points[points.count - 1].db }
            guard next > 0 else { return points[0].db }
            let (low, high) = (points[next - 1], points[next])
            return low.db + (high.db - low.db) * log(hz / low.hz) / log(high.hz / low.hz)
        }

        let count = 61
        let octaves = log2(1_000.0) / Double(count - 1)
        let frequencies = (0..<count).map { 20.0 * pow(2.0, octaves * Double($0)) }
        let q = pow(2.0, octaves) / (pow(4.0, octaves) - 1.0)
        var bands = frequencies.map { EQBand(frequencyHz: $0, q: q) }
        let halfStep = pow(2.0, octaves / 2.0)
        bands[0] = EQBand(frequencyHz: frequencies[0] * halfStep, q: 0.7071, filterType: .lowShelf)
        bands[count - 1] = EQBand(frequencyHz: frequencies[count - 1] / halfStep, q: 0.7071, filterType: .highShelf)

        let wanted = frequencies.map { hz in curves.reduce(0.0) { $0 + height(of: $1, at: hz) } }
        let treble = wanted.suffix(7)
        let level = treble.reduce(0, +) / Double(treble.count)
        let gains = EQPlotGeometry.gainsMatchingCurve(
            bands: bands, targetsDb: wanted.map { $0 - level }, at: frequencies, sampleRate: referenceRate)
        for i in bands.indices { bands[i].gainDb = gains[i] }
        let audible = bands.filter { abs($0.gainDb) >= 0.005 }
        // A point of the file may lie between two of these frequencies.
        let highest = curves.count == 1 ? curves[0].map(\.db).max() : wanted.max()
        return (audible.isEmpty ? [bands[0]] : audible, level, highest ?? 0)
    }

    private static func leftOut(_ line: String) -> String {
        String(localized: "Left out, because it cannot be used here: “\(String(line.prefix(80)))”")
    }

    /// Keeps `value` in `range` and says so when that changes it.
    private static func limited(
        _ value: Double, to range: ClosedRange<Double>, _ unit: String, in line: String, _ warnings: inout [String]
    ) -> Double {
        guard value < range.lowerBound || value > range.upperBound else { return value }
        let result = min(range.upperBound, max(range.lowerBound, value))
        let (was, now) = (shownNumber("%g \(unit)", value), shownNumber("%g \(unit)", result))
        warnings.append(String(localized: "“\(String(line.prefix(80)))”: \(was) is out of range, \(now) is used."))
        return result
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
            let qStr = formatDecimal(max(0.05, band.q.isFinite ? band.q : 0.7071), decimals: 4)

            if EQPlotGeometry.supportsGainAdjustment(band.filterType) {
                let gainStr = formatDecimal(band.gainDb.isFinite ? band.gainDb : 0.0, decimals: 4)
                lines.append("Filter \(idx + 1): \(state) \(code) Fc \(freqStr) Hz Gain \(gainStr) dB Q \(qStr)")
            } else {
                lines.append("Filter \(idx + 1): \(state) \(code) Fc \(freqStr) Hz Q \(qStr)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Internal Helpers

    private enum FilterParseOutcome {
        case band(EQBand)
        case ignored
        case unusable
    }

    private static func parseFilterBody(_ body: String, line: String, warnings: inout [String]) -> FilterParseOutcome {
        let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var idx = 0
        let stateToken = tokens.first?.uppercased()
        let isEnabled = stateToken != "OFF"
        if stateToken == "ON" || stateToken == "OFF" { idx += 1 }
        let unusable: FilterParseOutcome = isEnabled ? .unusable : .ignored
        guard idx < tokens.count else { return unusable }

        let rawType = tokens[idx].uppercased()
        idx += 1

        let filterType: EQFilterType
        switch rawType {
        case "NONE":
            return .ignored
        case "PK", "PEQ", "MODAL":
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
            return unusable
        }

        // The steepness of a shelf: `LS 6dB Fc ...`, `LSC 10.8 dB Fc ...`
        var slopeDbPerOctave: Double?
        if idx < tokens.count, let slope = parseDecimal(tokens[idx]) {
            if slope > 0 { slopeDbPerOctave = slope }
            idx += 1
        }

        var frequencyHz: Double? = nil
        var gainDb: Double? = nil
        var qValue: Double? = nil
        var bwOctaves: Double? = nil

        while idx + 1 < tokens.count {
            let value = tokens[idx + 1]
            switch tokens[idx].lowercased() {
            case "fc":
                let unit = idx + 2 < tokens.count ? tokens[idx + 2].lowercased() : ""
                frequencyHz = parseFrequency(value, isKilohertz: unit == "khz" || value.lowercased().hasSuffix("khz"))
                idx += 2
            case "gain":
                gainDb = parseDecimal(value)
                idx += 2
            case "q":
                qValue = parseDecimal(value)
                idx += 2
            case "oct":
                // `BW Oct <value>`
                bwOctaves = parseDecimal(value)
                idx += 2
            case "bw":
                bwOctaves = parseDecimal(value)
                idx += 1
            default:
                idx += 1
            }
        }

        guard var fc = frequencyHz, fc > 0 else { return unusable }
        let usesGain = EQPlotGeometry.supportsGainAdjustment(filterType)
        if usesGain, gainDb == nil { return unusable }
        let gain = usesGain ? limited(gainDb ?? 0, to: -24...24, "dB", in: line, &warnings) : 0.0

        let resolvedQ: Double
        if filterType == .lowShelf || filterType == .highShelf {
            let a = pow(10.0, gain / 40.0)
            let slope: Double // 1 for 12 dB per octave
            if let slopeDbPerOctave {
                slope = slopeDbPerOctave / 12.0
                resolvedQ = 1.0 / sqrt(max(1e-4, (a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0))
            } else if let q = qValue, q > 0 {
                slope = 1.0 / max(1e-4, (1.0 / (q * q) - 2.0) / (a + 1.0 / a) + 1.0)
                resolvedQ = q
            } else {
                slope = 0.9
                resolvedQ = 1.0 / sqrt((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0)
            }
            // `LS` and `HS` with a steepness or a Q give the corner, everything else the middle of the slope.
            if rawType == "LS" || rawType == "HS", slopeDbPerOctave != nil || (qValue ?? 0) > 0 {
                let toCentre = pow(10.0, abs(gain) / 80.0 / slope)
                fc = filterType == .lowShelf ? fc * toCentre : fc / toCentre
            }
        } else if let bw = bwOctaves, bw > 0 {
            let w = 2.0 * Double.pi * min(fc, referenceRate * 0.45) / referenceRate
            resolvedQ = 1.0 / (2.0 * sinh(M_LN2 / 2.0 * bw * w / sin(w)))
        } else if let q = qValue, q > 0 {
            resolvedQ = q
        } else {
            switch filterType {
            case .notch: resolvedQ = 30.0
            case .lowPass, .highPass, .bandPass: resolvedQ = 0.5.squareRoot()
            default: return unusable
            }
        }

        return .band(EQBand(
            frequencyHz: limited(fc, to: 10...20_000, "Hz", in: line, &warnings),
            gainDb: gain,
            q: limited(resolvedQ, to: 0.05...100, "Q", in: line, &warnings),
            filterType: filterType,
            isEnabled: isEnabled
        ))
    }

    /// Room EQ Wizard writes "1,000 Hz". Like Equalizer APO: exactly three digits after a comma or point are thousands.
    private static func parseFrequency(_ token: String, isKilohertz: Bool) -> Double? {
        var parts = token.trimmingCharacters(in: .letters).split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
        guard let last = parts.last else { return nil }
        if !isKilohertz, parts.count == 2, last.count == 3, let joined = Double(parts.joined()), joined <= 24_000 { return joined }
        guard parts.count > 1 else { return parseDecimal(token).map { isKilohertz ? $0 * 1_000.0 : $0 } }
        parts.removeLast()
        return usable(Double(parts.joined() + "." + last)).map { isKilohertz ? $0 * 1_000.0 : $0 }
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

    /// The number at the start of "-4.5dB" or "-4,5 dB".
    private static func parseDecimal(_ text: String) -> Double? {
        var number = String(text.prefix { !$0.isWhitespace }).replacingOccurrences(of: ",", with: ".")
        while let last = number.last, last.isLetter || last == "/" { number.removeLast() }
        return usable(Double(number))
    }

    /// Sums and powers of numbers like 1e308 or 1e-320 are no numbers any more, and would silence the music.
    private static func usable(_ value: Double?) -> Double? {
        guard let value, abs(value) <= 1e9 else { return nil }
        return abs(value) < 1e-9 ? 0 : value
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
