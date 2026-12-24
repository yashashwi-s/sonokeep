import Foundation
import SonoKeepCore

/// Physical form factor of a measured headphone or in-ear monitor in the offline AutoEQ catalog.
public enum AutoEQFormFactor: String, Codable, Sendable, CaseIterable, Identifiable {
    case overEar = "over-ear"
    case inEar = "in-ear"
    case earbud = "earbud"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .overEar: return String(localized: "Over-Ear")
        case .inEar: return String(localized: "In-Ear (IEM)")
        case .earbud: return String(localized: "Earbud")
        }
    }

    public var shortLabel: String {
        switch self {
        case .overEar: return String(localized: "Over-Ear")
        case .inEar: return String(localized: "IEM")
        case .earbud: return String(localized: "Earbud")
        }
    }
}

/// Lightweight index row representing one measured parametric EQ preset in the offline AutoEQ catalog.
/// Band arrays are materialized on demand via `toHeadphoneProfile()` to keep steady-state memory small.
public struct AutoEQCatalogEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let manufacturer: String
    public let formFactor: AutoEQFormFactor
    public let source: String
    public let preampDb: Double
    fileprivate let bandsRaw: String
    fileprivate let searchKey: String
    fileprivate let compactNameKey: String

    public init(
        id: String,
        name: String,
        manufacturer: String,
        formFactor: AutoEQFormFactor,
        source: String,
        preampDb: Double,
        bandsRaw: String
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.formFactor = formFactor
        self.source = source
        self.preampDb = preampDb
        self.bandsRaw = bandsRaw
        self.searchKey = "\(name) \(manufacturer) \(source)".lowercased()
        self.compactNameKey = AutoEQCatalog.normalizeForMatching(name)
    }

    public var bandCount: Int {
        guard !bandsRaw.isEmpty else { return 0 }
        var count = 1
        for byte in bandsRaw.utf8 where byte == 59 { // ';'
            count += 1
        }
        return count
    }

    /// Materializes the full `HeadphoneProfile` with parametric biquad `EQBand` filters.
    public func toHeadphoneProfile() -> HeadphoneProfile {
        var bands: [EQBand] = []
        bands.reserveCapacity(10)
        for token in bandsRaw.split(separator: ";") {
            let parts = token.split(separator: ",")
            guard parts.count == 4,
                  let fc = Double(parts[1]),
                  let gain = Double(parts[2]),
                  let q = Double(parts[3]),
                  fc > 0 else {
                continue
            }
            let filterType: EQFilterType
            switch parts[0] {
            case "L": filterType = .lowShelf
            case "H": filterType = .highShelf
            case "LP": filterType = .lowPass
            case "HP": filterType = .highPass
            default: filterType = .peaking
            }
            bands.append(EQBand(frequencyHz: fc, gainDb: gain, q: max(0.1, q), filterType: filterType))
        }
        return HeadphoneProfile(
            id: id,
            name: name,
            manufacturer: manufacturer,
            preampDb: preampDb,
            bands: bands,
            source: "AutoEQ · \(source)"
        )
    }
}

/// Thread-safe, zero-network offline catalog of 8,800+ MIT-licensed AutoEQ parametric headphone and IEM profiles.
/// Lazily decompressed on first lookup so app launch incurs zero CPU or memory overhead until EQ is opened.
public final class AutoEQCatalog: @unchecked Sendable {
    public static let shared = AutoEQCatalog()

    private let lock = NSLock()
    /// Held while the file is read, so that two callers at the same time do not both read all of it.
    private let loadLock = NSLock()
    private var isLoaded = false
    private(set) var fullLoads = 0
    private var storedEntries: [AutoEQCatalogEntry] = []
    private var entriesByID: [String: AutoEQCatalogEntry] = [:]
    private var resolvedCache: [String: HeadphoneProfile] = [:]

    init() {}

    /// Total number of offline AutoEQ profiles bundled in this build.
    public var count: Int {
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        return storedEntries.count
    }

    /// All catalog entries ordered by measurement rig quality and model name.
    public var entries: [AutoEQCatalogEntry] {
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        return storedEntries
    }

    /// Returns a catalog entry by its stable ID in O(1) time.
    public func entry(id: String) -> AutoEQCatalogEntry? {
        guard id.hasPrefix("autoeq:") else { return nil }
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        return entriesByID[id]
    }

    /// Resolves and caches a full `HeadphoneProfile` by its AutoEQ catalog ID.
    public func profile(id: String) -> HeadphoneProfile? {
        guard id.hasPrefix("autoeq:") else { return nil }
        lock.lock()
        let cached = resolvedCache[id]
        let loaded = isLoaded
        lock.unlock()
        if let cached { return cached }

        // At launch only the headphones in use are wanted: read their line and leave the other 8,849 alone.
        guard let entry = (loaded ? nil : Self.loadBundledEntry(id: id)) ?? self.entry(id: id) else { return nil }

        let built = entry.toHeadphoneProfile()
        lock.lock()
        defer { lock.unlock() }
        // Two callers at once must get the same bands, or the equalizer takes the second for a change.
        if let earlier = resolvedCache[id] { return earlier }
        resolvedCache[id] = built
        return built
    }

    /// Fast multi-token offline search across model name, manufacturer, and measurement source.
    /// Exact and prefix model matches rank above substring matches; ties preserve measurement quality priority.
    public func search(
        query: String,
        formFactor: AutoEQFormFactor? = nil,
        limit: Int = 80
    ) -> [AutoEQCatalogEntry] {
        ensureLoaded()
        let maxCount = max(1, limit)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        lock.lock()
        let snapshot = storedEntries
        lock.unlock()

        if trimmed.isEmpty {
            if let formFactor {
                var results: [AutoEQCatalogEntry] = []
                results.reserveCapacity(min(maxCount, 64))
                for entry in snapshot where entry.formFactor == formFactor {
                    results.append(entry)
                    if results.count >= maxCount { break }
                }
                return results
            }
            return Array(snapshot.prefix(maxCount))
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" }).map(String.init)
        let normalizedQuery = Self.normalizeForMatching(trimmed)

        var scored: [(score: Int, order: Int, entry: AutoEQCatalogEntry)] = []
        scored.reserveCapacity(min(maxCount * 2, 256))

        for (index, entry) in snapshot.enumerated() {
            if let formFactor, entry.formFactor != formFactor {
                continue
            }

            var allMatched = true
            for token in tokens {
                if !entry.searchKey.contains(token) && !entry.compactNameKey.contains(token) {
                    allMatched = false
                    break
                }
            }
            guard allMatched else { continue }

            let lowerName = entry.name.lowercased()
            let score: Int
            if lowerName == trimmed || entry.compactNameKey == normalizedQuery {
                score = 0
            } else if lowerName.hasPrefix(trimmed) || (!normalizedQuery.isEmpty && entry.compactNameKey.hasPrefix(normalizedQuery)) {
                score = 1
            } else if lowerName.contains(trimmed) {
                score = 2
            } else {
                score = 3
            }
            scored.append((score, index, entry))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.order < rhs.order
        }
        return scored.prefix(maxCount).map(\.entry)
    }

    /// Suggests the best offline AutoEQ measurement matching a connected macOS/iOS audio output device name
    /// (e.g., `"Alex’s AirPods Pro"`, `"WH-1000XM5"`, `"Sennheiser HD 650"`).
    /// Returns `nil` for generic speakers, HDMI/DisplayPort sinks, virtual loopback devices, or ambiguous names.
    public func bestMatch(forOutputDeviceName deviceName: String) -> AutoEQCatalogEntry? {
        let cleaned = Self.stripOutputDeviceBoilerplate(deviceName)
        let normalized = Self.normalizeForMatching(cleaned)
        guard normalized.count >= 4 else { return nil }

        let lowered = deviceName.lowercased()
        for blocked in Self.ignoredOutputSubstrings where lowered.contains(blocked) {
            return nil
        }

        let tokens = cleaned.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 && !Self.ignoredOutputTokens.contains($0) }
        guard !tokens.isEmpty else { return nil }

        // Require either >= 2 meaningful tokens OR a single distinctive model token containing a digit (e.g. "WH1000XM5", "HD650").
        if tokens.count == 1 {
            let single = tokens[0]
            let hasDigit = single.contains(where: \.isNumber)
            guard single.count >= 5 && hasDigit else { return nil }
        }

        let candidates = search(query: tokens.joined(separator: " "), limit: 25)
        guard !candidates.isEmpty else { return nil }

        // Prefer entries whose normalized model name is an exact match or tight containment match.
        if let exact = candidates.first(where: { $0.compactNameKey == normalized || $0.compactNameKey == "apple\(normalized)" }) {
            return exact
        }
        if let tight = candidates.first(where: {
            $0.compactNameKey.contains(normalized) || normalized.contains($0.compactNameKey)
        }) {
            return tight
        }
        return candidates.first
    }

    // MARK: - Loading & Decompression

    private func ensureLoaded() {
        loadLock.lock()
        defer { loadLock.unlock() }
        lock.lock()
        if isLoaded {
            lock.unlock()
            return
        }
        lock.unlock()

        let parsed = Self.loadBundledEntries()

        lock.lock()
        fullLoads += 1
        if !isLoaded {
            storedEntries = parsed
            var map: [String: AutoEQCatalogEntry] = [:]
            map.reserveCapacity(parsed.count)
            for entry in parsed {
                map[entry.id] = entry
            }
            entriesByID = map
            isLoaded = true
        }
        lock.unlock()
    }

    private static func loadBundledEntries() -> [AutoEQCatalogEntry] {
        guard let text = loadBundledText().flatMap({ String(data: $0, encoding: .utf8) }) else { return [] }

        var entries: [AutoEQCatalogEntry] = []
        entries.reserveCapacity(9000)

        text.enumerateLines { line, _ in
            if let entry = parseLine(line) { entries.append(entry) }
        }
        return entries
    }

    /// One entry straight from the file. Every line starts with its ID and a tab.
    private static func loadBundledEntry(id: String) -> AutoEQCatalogEntry? {
        guard let text = loadBundledText() else { return nil }
        let lineStart = Array("\n\(id)\t".utf8)
        let line = text.withUnsafeBytes { bytes -> Data? in
            guard let base = bytes.baseAddress else { return nil }
            var start = 0
            if !bytes.starts(with: lineStart.dropFirst()) {
                guard let found = memmem(base, bytes.count, lineStart, lineStart.count) else { return nil }
                start = base.distance(to: UnsafeRawPointer(found)) + 1
            }
            return Data(bytes[start...].prefix { $0 != 10 })
        }
        return line.flatMap { String(data: $0, encoding: .utf8) }.flatMap(parseLine)
    }

    private static func loadBundledText() -> Data? {
        locateCatalogResource().flatMap { try? Data(contentsOf: $0) }.flatMap(decompressZlib)
    }

    private static func parseLine(_ line: String) -> AutoEQCatalogEntry? {
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard cols.count >= 7, let preamp = Double(cols[5]) else { return nil }
        return AutoEQCatalogEntry(
            id: String(cols[0]),
            name: String(cols[1]),
            manufacturer: String(cols[2]),
            formFactor: AutoEQFormFactor(rawValue: String(cols[3])) ?? .overEar,
            source: String(cols[4]),
            preampDb: preamp,
            bandsRaw: String(cols[6])
        )
    }

    private static func locateCatalogResource() -> URL? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: AutoEQCatalog.self)
        #endif
        if let url = bundle.url(forResource: "autoeq-catalog", withExtension: "tsv.zlib", subdirectory: "Resources") {
            return url
        }
        if let url = bundle.url(forResource: "autoeq-catalog", withExtension: "tsv.zlib") {
            return url
        }
        // Fallback for nested SwiftPM resource bundles inside packaged macOS/iOS apps
        for candidate in Bundle.allBundles {
            if let url = candidate.url(forResource: "autoeq-catalog", withExtension: "tsv.zlib", subdirectory: "Resources") {
                return url
            }
            if let url = candidate.url(forResource: "autoeq-catalog", withExtension: "tsv.zlib") {
                return url
            }
        }
        return nil
    }

    /// Decompresses an RFC 1950 zlib stream (2-byte header + raw deflate payload + 4-byte Adler-32 trailer)
    /// using Apple's native Foundation `NSData.decompressed(using: .zlib)` (which consumes raw RFC 1951 deflate).
    internal static func decompressZlib(_ data: Data) -> Data? {
        guard data.count > 6 else { return nil }
        let rawDeflate = data.subdata(in: 2..<(data.count - 4))
        if let inflated = try? (rawDeflate as NSData).decompressed(using: .zlib) as Data {
            return inflated
        }
        // Fallback in case raw deflate was passed directly without RFC 1950 header/trailer
        return try? (data as NSData).decompressed(using: .zlib) as Data
    }

    // MARK: - String Normalization

    internal static func normalizeForMatching(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func stripOutputDeviceBoilerplate(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading owner possessive, e.g. "Alex's AirPods Pro" or "Alex’s AirPods Max"
        for marker in ["’s ", "'s "] {
            if let range = s.range(of: marker) {
                let tail = String(s[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty {
                    s = tail
                }
            }
        }
        // Strip trailing transport/profile labels
        let suffixes = [
            "(hands-free)", "hands-free", "(stereo)", "bluetooth", "usb audio",
            "usb-c", "dac", "headphones", "headset", "audio"
        ]
        var lower = s.lowercased()
        for suffix in suffixes {
            if lower.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                lower = s.lowercased()
            }
        }
        return s
    }

    private static let ignoredOutputSubstrings: [String] = [
        "macbook", "imac", "mac mini", "mac studio", "mac pro", "built-in",
        "external headphones", "speakers", "speaker", "receiver", "carplay",
        "hdmi", "displayport", "studio display", "pro display", "airplay",
        "homepod", "apple tv", "aggregate", "multi-output", "blackhole",
        "loopback", "soundflower", "virtual", "iphone", "ipad"
    ]

    private static let ignoredOutputTokens: Set<String> = [
        "usb", "audio", "bluetooth", "wireless", "stereo", "output", "device",
        "headphone", "headphones", "headset", "earphones", "le", "anc"
    ]
}
