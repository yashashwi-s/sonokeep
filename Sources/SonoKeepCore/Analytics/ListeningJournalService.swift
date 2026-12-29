import Foundation

// MARK: - Wave 8C: Local Listening Journal, Streaks & Last.fm-Compatible CSV/JSON Archive

/// Grouped listening events for a single calendar day.
public struct ListeningJournalDaySection: Sendable, Hashable, Identifiable {
    public var id: String { dateKey }
    public let dateKey: String
    public let displayTitle: String
    public let entries: [PlayHistoryEntry]
    public let totalDurationSeconds: Double

    public init(dateKey: String, displayTitle: String, entries: [PlayHistoryEntry], totalDurationSeconds: Double) {
        self.dateKey = dateKey
        self.displayTitle = displayTitle
        self.entries = entries
        self.totalDurationSeconds = totalDurationSeconds
    }
}

/// High-level listening streaks & habits summary derived purely from local `PlayHistoryEntry` history.
public struct ListeningJournalSummary: Sendable, Equatable {
    public let totalPlays: Int
    public let completedPlays: Int
    public let skippedPlays: Int
    public let totalListeningSeconds: Double
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let peakHourOfDay: Int?
    public let topArtist: String?
    public let topAlbum: String?
    public let activeDaysCount: Int

    public init(
        totalPlays: Int,
        completedPlays: Int? = nil,
        skippedPlays: Int = 0,
        totalListeningSeconds: Double,
        currentStreakDays: Int,
        longestStreakDays: Int,
        peakHourOfDay: Int?,
        topArtist: String?,
        topAlbum: String?,
        activeDaysCount: Int
    ) {
        self.totalPlays = totalPlays
        self.completedPlays = completedPlays ?? max(0, totalPlays - skippedPlays)
        self.skippedPlays = skippedPlays
        self.totalListeningSeconds = totalListeningSeconds
        self.currentStreakDays = currentStreakDays
        self.longestStreakDays = longestStreakDays
        self.peakHourOfDay = peakHourOfDay
        self.topArtist = topArtist
        self.topAlbum = topAlbum
        self.activeDaysCount = activeDaysCount
    }
}

/// Local Listening Journal analytics, day grouping, streak tracker, and CSV/JSON archive serializer.
public enum ListeningJournalService {

    /// Groups play history entries into reverse-chronological calendar day sections.
    public static func groupByDay(
        _ entries: [PlayHistoryEntry],
        calendar: Calendar = .current
    ) -> [ListeningJournalDaySection] {
        let keyFormatter = DateFormatter()
        keyFormatter.calendar = calendar
        keyFormatter.locale = Locale(identifier: "en_US_POSIX")
        keyFormatter.dateFormat = "yyyy-MM-dd"

        let titleFormatter = DateFormatter()
        titleFormatter.calendar = calendar
        titleFormatter.dateStyle = .medium
        titleFormatter.timeStyle = .none

        var buckets: [String: (date: Date, entries: [PlayHistoryEntry])] = [:]
        for entry in entries {
            let dayStart = calendar.startOfDay(for: entry.playedAt)
            let key = keyFormatter.string(from: dayStart)
            var current = buckets[key] ?? (dayStart, [])
            current.entries.append(entry)
            buckets[key] = current
        }

        return buckets
            .sorted { $0.key > $1.key }
            .map { key, value in
                let sortedEntries = value.entries.sorted { $0.playedAt > $1.playedAt }
                let totalDur = sortedEntries.reduce(0.0) { $0 + max(0, $1.durationPlayedSeconds) }
                let title: String
                if calendar.isDateInToday(value.date) {
                    title = String(localized: "Today")
                } else if calendar.isDateInYesterday(value.date) {
                    title = String(localized: "Yesterday")
                } else {
                    title = titleFormatter.string(from: value.date)
                }
                return ListeningJournalDaySection(
                    dateKey: key,
                    displayTitle: title,
                    entries: sortedEntries,
                    totalDurationSeconds: totalDur
                )
            }
    }

    /// In Chile, Egypt or Lebanon the clock goes forward at midnight. That day starts at 1:00 and has 23 hours, so days
    /// are found by their own beginning and not by the hours between them.
    static func startOfDay(_ days: Int, after day: Date, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: day).map { calendar.startOfDay(for: $0) }
    }

    /// Computes listening streaks, peak listening hour, and top artist/album from local history.
    public static func summarize(
        _ entries: [PlayHistoryEntry],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ListeningJournalSummary {
        guard !entries.isEmpty else {
            return ListeningJournalSummary(
                totalPlays: 0,
                totalListeningSeconds: 0,
                currentStreakDays: 0,
                longestStreakDays: 0,
                peakHourOfDay: nil,
                topArtist: nil,
                topAlbum: nil,
                activeDaysCount: 0
            )
        }

        let totalSec = entries.reduce(0.0) { $0 + max(0, $1.durationPlayedSeconds) }

        // Distinct active day starts (sorted ascending)
        let uniqueDays = Array(Set(entries.map { calendar.startOfDay(for: $0.playedAt) })).sorted()

        var longest = 1
        var run = 1
        if uniqueDays.count >= 2 {
            for i in 1..<uniqueDays.count {
                if startOfDay(1, after: uniqueDays[i - 1], calendar: calendar) == uniqueDays[i] {
                    run += 1
                    longest = max(longest, run)
                } else {
                    run = 1
                }
            }
        }

        // Current streak counts backward from today (or yesterday if not yet listened today)
        let todayStart = calendar.startOfDay(for: referenceDate)
        let daySet = Set(uniqueDays)
        var currentStreak = 0
        var probeDay: Date?
        if daySet.contains(todayStart) {
            probeDay = todayStart
        } else if let yesterday = startOfDay(-1, after: todayStart, calendar: calendar), daySet.contains(yesterday) {
            probeDay = yesterday
        }
        while let day = probeDay, daySet.contains(day) {
            currentStreak += 1
            probeDay = startOfDay(-1, after: day, calendar: calendar)
        }

        // Peak hour of day (0...23)
        var hourCounts: [Int: Int] = [:]
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        for e in entries {
            let h = calendar.component(.hour, from: e.playedAt)
            hourCounts[h, default: 0] += 1
            let a = e.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            if !a.isEmpty { artistCounts[a, default: 0] += 1 }
            let alb = e.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if !alb.isEmpty { albumCounts[alb, default: 0] += 1 }
        }

        // Of several with the same number the first one, or the page would name another one every time.
        let peakHour = hourCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        let topArtist = artistCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        let topAlbum = albumCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key

        let completedCount = entries.reduce(0) { $0 + ($1.completed ? 1 : 0) }
        let skippedCount = entries.count - completedCount

        return ListeningJournalSummary(
            totalPlays: entries.count,
            completedPlays: completedCount,
            skippedPlays: skippedCount,
            totalListeningSeconds: totalSec,
            currentStreakDays: currentStreak,
            longestStreakDays: longest,
            peakHourOfDay: peakHour,
            topArtist: topArtist,
            topAlbum: topAlbum,
            activeDaysCount: uniqueDays.count
        )
    }

    // MARK: - Last.fm-Compatible CSV & JSON Archive Export / Import

    /// Exports local play history as an RFC 4180 CSV archive (`artist,album,track,played_at_iso8601,duration_seconds,completed`).
    public static func exportCSV(_ entries: [PlayHistoryEntry]) -> String {
        let iso = ISO8601DateFormatter()
        var lines: [String] = ["artist,album,track,played_at_iso8601,duration_seconds,completed"]
        for e in entries.sorted(by: { $0.playedAt > $1.playedAt }) {
            let row = [
                csvEscape(e.artistDisplay),
                csvEscape(e.album),
                csvEscape(e.trackTitle),
                iso.string(from: e.playedAt),
                String(format: "%.1f", max(0, e.durationPlayedSeconds)),
                e.completed ? "true" : "false"
            ].joined(separator: ",")
            lines.append(row)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Parses an exported SonoKeep / Last.fm RFC 4180 CSV listening archive back into `PlayHistoryEntry` records,
    /// preserving quoted embedded newlines, commas, and escaped double quotes.
    public static func importCSV(_ csvText: String) -> [PlayHistoryEntry] {
        let iso = ISO8601DateFormatter()
        let rows = parseCSVRecords(csvText)

        var results: [PlayHistoryEntry] = []
        for (idx, cols) in rows.enumerated() {
            if cols.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            if idx == 0,
               let first = cols.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               first == "artist" {
                continue
            }
            guard cols.count >= 4 else { continue }
            let artist = cols[0]
            let album = cols[1]
            let title = cols[2]
            let playedAt = iso.date(from: cols[3].trimmingCharacters(in: .whitespacesAndNewlines)) ?? Date()
            let dur = cols.count >= 5 ? (Double(cols[4].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) : 0
            let completed = cols.count >= 6
                ? (cols[5].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "false")
                : true
            results.append(PlayHistoryEntry(
                trackID: UUID(),
                trackTitle: title,
                artistDisplay: artist,
                album: album,
                playedAt: playedAt,
                durationPlayedSeconds: dur,
                completed: completed
            ))
        }
        return results
    }

    public static func exportJSON(_ entries: [PlayHistoryEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries)
    }

    private static func csvEscape(_ s: String) -> String {
        // Spreadsheets run a cell that starts with = + - @ as a formula. A tab in front keeps an album called "=" text.
        guard let first = s.unicodeScalars.first, "=+-@".unicodeScalars.contains(first) else { return RFC4180CSV.escape(s) }
        let escaped = RFC4180CSV.escape("\t" + s)
        return escaped.hasPrefix("\"") ? escaped : "\"\(escaped)\""
    }

    /// Stateful RFC 4180 CSV parser supporting quoted multiline fields and `""` quote escaping.
    private static func parseCSVRecords(_ text: String) -> [[String]] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(normalized)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }
}
