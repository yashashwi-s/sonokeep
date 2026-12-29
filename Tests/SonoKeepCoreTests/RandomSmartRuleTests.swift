import XCTest
@testable import SonoKeepCore

/// Every rule of a smart playlist against a plain count: numbers, texts, switches, days in other time zones, and groups in
/// groups. Once with the songs as they are and once with the rows a large library reads from its file.
///
/// `SONOKEEP_RULES_ROUNDS` runs more rounds.
final class RandomSmartRuleTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 1 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func pick<T>(_ values: [T]) -> T { values[below(values.count)] }
    }

    /// The clocks change at midnight in the last four, and Lord Howe moves them by half an hour.
    private static let zones = ["UTC", "Europe/Berlin", "America/New_York", "Asia/Kolkata", "Pacific/Kiritimati", "Australia/Lord_Howe",
                                "America/Sao_Paulo", "Africa/Cairo", "Asia/Beirut", "America/Havana"]
    private static let changes = ["2018-11-04", "2018-02-18", "2024-04-26", "2024-10-31", "2024-03-31", "2024-10-27", "2024-03-10", "2024-11-03", "2024-01-01", "2023-12-31"]
    private static let words = ["Love", "Blue", "Café", "cafe\u{301}", "Über", "O'Brien", "50% off", "AC/DC", "夜に駆ける", "Группа", "back\\slash", "7", "17"]

    private var savedZone: TimeZone!
    override func setUp() { savedZone = NSTimeZone.default }
    override func tearDown() { NSTimeZone.default = savedZone }

    private var rounds: Range<Int> { 0..<(ProcessInfo.processInfo.environment["SONOKEEP_RULES_ROUNDS"].flatMap(Int.init) ?? 40) }

    private func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    private func day(_ text: String, zone: TimeZone) -> DateComponents {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return DateComponents(timeZone: zone, year: parts[0], month: parts[1], day: parts[2])
    }

    private func written(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func song(_ index: Int, zone: TimeZone, _ random: inout Random) -> Track {
        func text(_ random: inout Random) -> String { (0...random.below(2)).map { _ in random.pick(Self.words) }.joined(separator: " ") }
        func list(_ random: inout Random) -> [String] { (0..<random.below(3)).map { _ in text(&random) } }
        func maybe<T>(_ value: T, _ random: inout Random) -> T? { random.chance(35) ? nil : value }
        func date(_ random: inout Random) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            // Around midnight, where a wrong hour shows.
            return calendar.date(from: day(random.pick(Self.changes), zone: zone))!
                .addingTimeInterval(Double(random.pick([-86_400, -3_601, -1, 0, 1, 3_599, 3_600, 40_000, 82_799, 82_800, 86_399, 86_400, 90_000])))
        }
        var track = Track(filePath: "/disk/\(random.pick(Self.words.filter { !$0.contains("/") }))/\(index).flac", format: random.pick([.flac, .mp3, .dsf]))
        track.title = text(&random)
        (track.artists, track.genres, track.albumArtists) = (list(&random), list(&random), list(&random))
        track.album = random.chance(10) ? "" : text(&random)
        (track.comment, track.grouping, track.recordLabel) = (maybe(text(&random), &random), maybe(text(&random), &random), maybe(text(&random), &random))
        (track.year, track.originalYear) = (maybe(1995 + random.below(8), &random), maybe(1995 + random.below(8), &random))
        (track.trackNumber, track.discNumber) = (maybe(random.below(8), &random), maybe(random.below(4), &random))
        (track.bpm, track.dynamicRangeDR) = (maybe(90 + random.below(8), &random), maybe(random.below(20), &random))
        (track.rating, track.playCount, track.skipCount) = (random.below(11) * 10, random.below(5), random.below(5))
        track.durationSeconds = random.pick([0, 59.5, 60, 180, 180.4, 181])
        (track.bitrateKbps, track.sampleRate, track.bitDepth) = (random.pick([0, 128, 320, 900]), random.pick([44_100, 96_000]), random.pick([1, 16, 24]))
        (track.isLoved, track.isCompilation, track.isOffline, track.isCorrupt) = (random.chance(50), random.chance(50), random.chance(20), random.chance(20))
        track.isSkippedInAutomation = random.chance(30)
        track.lyricsPlain = random.pick([nil, "words"])
        track.replayGainTrackDb = maybe(-7, &random)
        if random.chance(50) { track.customFields["Mix"] = [random.pick(["7", "17", "Live", "Café"])] }
        (track.dateAdded, track.dateModified, track.lastPlayed) = (date(&random), date(&random), maybe(date(&random), &random))
        return track
    }

    /// A rule, and what it means in plain words.
    private func rule(zone: TimeZone, now: Date, _ random: inout Random) -> (SmartRulePredicate, (Track) -> Bool) {
        switch random.below(4) {
        case 0:
            let numbers: [(SmartRuleField, (Track) -> Double?)] = [
                (.year, { $0.year.map(Double.init) }), (.originalYear, { $0.originalYear.map(Double.init) }), (.trackNumber, { $0.trackNumber.map(Double.init) }),
                (.discNumber, { $0.discNumber.map(Double.init) }), (.bpm, { $0.bpm.map(Double.init) }), (.rating, { Double($0.rating) }),
                (.playCount, { Double($0.playCount) }), (.skipCount, { Double($0.skipCount) }), (.duration, { $0.durationSeconds }),
                (.bitrate, { Double($0.bitrateKbps) }), (.sampleRate, { Double($0.sampleRate) }), (.bitDepth, { Double($0.bitDepth) }),
                (.dynamicRange, { $0.dynamicRangeDR.map(Double.init) })
            ]
            let (field, read) = random.pick(numbers)
            func value(_ random: inout Random) -> Double {
                switch field {
                case .year, .originalYear: Double(1995 + random.below(8))
                case .bpm: Double(90 + random.below(8))
                case .rating: Double(random.below(11) * 10)
                case .duration: random.pick([0, 60, 180, 181])
                case .bitrate: random.pick([0, 128, 320])
                case .sampleRate: random.pick([44_100, 48_000, 96_000])
                default: Double(random.below(9))
                }
            }
            let a = value(&random), b = value(&random)
            let op = random.pick([SmartRuleOperator.equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between, .isEmpty, .isNotEmpty])
            let made = SmartRulePredicate(field: field, op: op, value: String(Int(a)), secondaryValue: op == .between ? String(Int(b)) : nil)
            return (made, { track in
                let number = read(track)
                switch op {
                case .isEmpty: return number == nil
                case .isNotEmpty: return number != nil
                case .notEquals: return number != a
                default: break
                }
                guard let number else { return false }
                switch op {
                case .equals: return number == a
                case .greaterThan: return number > a
                case .greaterThanOrEqual: return number >= a
                case .lessThan: return number < a
                case .lessThanOrEqual: return number <= a
                default: return number >= min(a, b) && number <= max(a, b)
                }
            })
        case 1:
            let texts: [(SmartRuleField, String?, (Track) -> [String])] = [
                (.title, nil, { [$0.title] }), (.artist, nil, { $0.artists }), (.album, nil, { [$0.album] }), (.albumArtist, nil, { $0.albumArtists }),
                (.genre, nil, { $0.genres }), (.comment, nil, { [$0.comment ?? ""] }), (.grouping, nil, { [$0.grouping ?? ""] }),
                (.recordLabel, nil, { [$0.recordLabel ?? ""] }), (.filePath, nil, { [$0.filePath] }), (.customField, "mix", { $0.customFields["Mix"] ?? [] })
            ]
            let (field, key, read) = random.pick(texts)
            let word = random.pick(Self.words)
            let value = random.chance(30) ? word.uppercased() : word
            let op = random.pick([SmartRuleOperator.equals, .notEquals, .contains, .notContains, .startsWith, .endsWith, .isEmpty, .isNotEmpty])
            return (SmartRulePredicate(field: field, fieldKey: key, op: op, value: value), { [self] track in
                let parts = read(track).filter { !$0.isEmpty }.map(fold), wanted = fold(value)
                let all = parts + (parts.count > 1 ? [parts.joined(separator: "; ")] : [])
                switch op {
                case .equals: return all.contains(wanted)
                case .notEquals: return !all.contains(wanted)
                case .contains: return all.contains { $0.contains(wanted) }
                case .notContains: return !all.contains { $0.contains(wanted) }
                case .startsWith: return parts.contains { $0.hasPrefix(wanted) }
                case .endsWith: return parts.contains { $0.hasSuffix(wanted) }
                case .isEmpty: return parts.isEmpty
                default: return !parts.isEmpty
                }
            })
        case 2:
            let switches: [(SmartRuleField, (Track) -> Bool)] = [
                (.isLoved, { $0.isLoved }), (.isSkippedInAutomation, { $0.isSkippedInAutomation }), (.isCompilation, { $0.isCompilation }),
                (.isOffline, { $0.isOffline }), (.isCorrupt, { $0.isCorrupt }), (.hasLyrics, { $0.lyricsPlain == "words" || $0.hasLyricsFlag == true }),
                (.hasReplayGain, { $0.replayGainTrackDb != nil }), (.isLossless, { $0.format != .mp3 }), (.hasArtwork, { _ in false })
            ]
            let (field, read) = random.pick(switches)
            let isTrue = random.chance(50)
            return (SmartRulePredicate(field: field, op: isTrue ? .isTrue : .isFalse), { read($0) == isTrue })
        default:
            let dates: [(SmartRuleField, (Track) -> Date?)] = [(.dateAdded, { $0.dateAdded }), (.dateModified, { $0.dateModified }), (.lastPlayed, { $0.lastPlayed })]
            let (field, read) = random.pick(dates)
            if random.chance(25) {
                let days = 1 + random.below(400)
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let cutoff = calendar.date(byAdding: .day, value: -days, to: now)!
                let isInside = random.chance(50)
                return (SmartRulePredicate(field: field, op: isInside ? .inLastDays : .notInLastDays, value: "\(days)"), { track in
                    guard let date = read(track) else { return !isInside }
                    return isInside ? date >= cutoff && date <= now.addingTimeInterval(60) : date < cutoff
                })
            }
            // The day in the calendar on the wall, compared as text.
            func typed(_ random: inout Random) -> String { random.chance(25) ? random.pick(["2018", "2023", "2024"]) : random.pick(Self.changes) }
            let a = typed(&random), b = typed(&random)
            let op = random.pick([SmartRuleOperator.equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between, .isEmpty, .isNotEmpty])
            return (SmartRulePredicate(field: field, op: op, value: a, secondaryValue: op == .between ? b : nil), { [self] track in
                let text = read(track).map { written($0, zone: zone) }
                switch op {
                case .isEmpty: return text == nil
                case .isNotEmpty: return text != nil
                case .notEquals: return text.map { !$0.hasPrefix(a) } ?? true
                default: break
                }
                guard let text else { return false }
                func first(_ typed: String) -> String { typed.count == 4 ? typed + "-01-01" : typed }
                func last(_ typed: String) -> String { typed.count == 4 ? typed + "-12-31" : typed }
                switch op {
                case .equals: return text.hasPrefix(a)
                case .greaterThan: return text > last(a)
                case .greaterThanOrEqual: return text >= first(a)
                case .lessThan: return text < first(a)
                case .lessThanOrEqual: return text <= last(a)
                default:
                    let (low, high) = first(a) <= first(b) ? (a, b) : (b, a)
                    return text >= first(low) && text <= last(high)
                }
            })
        }
    }

    private func group(depth: Int, zone: TimeZone, now: Date, _ random: inout Random) -> (SmartRuleGroup, (Track) -> Bool) {
        var children: [SmartRuleNode] = []
        var meanings: [(Track) -> Bool] = []
        for _ in 0..<random.below(4) {
            if depth < 3, random.chance(30) {
                let (inner, meaning) = group(depth: depth + 1, zone: zone, now: now, &random)
                children.append(.group(inner))
                meanings.append(meaning)
            } else {
                let (predicate, meaning) = rule(zone: zone, now: now, &random)
                children.append(.predicate(predicate))
                meanings.append(meaning)
            }
        }
        let mode = random.pick(RuleMatchMode.allCases)
        let asked = meanings
        return (SmartRuleGroup(matchMode: mode, children: children), { track in
            guard !asked.isEmpty else { return true }
            let hits = asked.filter { $0(track) }.count
            switch mode {
            case .all: return hits == asked.count
            case .any: return hits > 0
            case .none: return hits == 0
            }
        })
    }

    func testEveryRuleListsWhatAPlainCountDoes() async throws {
        var problems: [String: String] = [:]
        for round in rounds {
            var random = Random(round)
            let zone = try XCTUnwrap(TimeZone(identifier: Self.zones[round % Self.zones.count]))
            NSTimeZone.default = zone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let now = calendar.date(from: day(random.pick(Self.changes), zone: zone))!.addingTimeInterval(Double(random.below(200_000)))
            let songs = (0..<60).map { song($0, zone: zone, &random) }
            let database = try LibraryDatabase(inMemory: true)
            try await database.upsertTracks(songs)
            let rows = try await database.fetchAllTracks()
            XCTAssertEqual(rows.count, songs.count)
            for number in 0..<60 {
                let isSingle = number < 40
                let rules: SmartRuleGroup
                let meaning: (Track) -> Bool
                if isSingle {
                    let (predicate, means) = rule(zone: zone, now: now, &random)
                    (rules, meaning) = (SmartRuleGroup(children: [.predicate(predicate)]), means)
                } else {
                    (rules, meaning) = group(depth: 0, zone: zone, now: now, &random)
                }
                var playlist = SmartPlaylist(name: "Rules", rootGroup: rules)
                playlist.excludeOffline = false
                let expected = Set(songs.filter(meaning).map(\.id))
                for (source, tracks) in [("memory", songs), ("file", rows)] {
                    let listed = Set(SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks, referenceDate: now).map(\.id))
                    guard listed != expected else { continue }
                    var name = "group"
                    if case .predicate(let predicate)? = rules.children.first, isSingle { name = "\(predicate.field) \(predicate.op) “\(predicate.value)” \(predicate.secondaryValue ?? "")" }
                    let example = songs.first { listed.symmetricDifference(expected).contains($0.id) }
                    if problems["\(name.prefix(24))"] == nil {
                        problems["\(name.prefix(24))"] = "\(source) \(zone.identifier) round \(round): \(name): \(listed.subtracting(expected).count) too many, "
                            + "\(expected.subtracting(listed).count) missing, such as added \(example?.dateAdded.description ?? "") \(example?.title ?? "")"
                    }
                }
            }
            await database.close()
        }
        XCTAssertTrue(problems.isEmpty, "\(problems.count): " + problems.values.sorted().prefix(12).joined(separator: " ¦ "))
    }

    /// In Cairo the clocks went from midnight to one o'clock on 26 April 2024.
    func testARuleWithADayThatBeginsAtOneOClockFindsItsSongs() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Africa/Cairo"))
        NSTimeZone.default = zone
        let begin = Date(timeIntervalSince1970: 1_714_082_400) // 25 April, 22:00 UTC
        func finds(_ op: SmartRuleOperator, _ date: Date) -> Bool {
            var track = Track(filePath: "/a.flac", title: "A")
            track.dateAdded = date
            return SmartPlaylistEvaluator().matches(predicate: SmartRulePredicate(field: .dateAdded, op: op, value: "2024-04-26"), track: track)
        }
        XCTAssertTrue(finds(.equals, begin))
        XCTAssertFalse(finds(.equals, begin.addingTimeInterval(-1)))
        XCTAssertTrue(finds(.equals, begin.addingTimeInterval(23 * 3_600 - 1)))
        XCTAssertFalse(finds(.equals, begin.addingTimeInterval(23 * 3_600)), "The day has 23 hours")
        XCTAssertTrue(finds(.greaterThan, begin.addingTimeInterval(23 * 3_600)))
    }
}
