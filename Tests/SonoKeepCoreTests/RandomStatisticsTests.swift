import XCTest
@testable import SonoKeepCore

/// The numbers of the listening journal and of the year in review against a plain count, in time zones where the clocks
/// change, at midnight in some of them.
final class RandomStatisticsTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 5 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
    }

    private static let zones = ["UTC", "Europe/Berlin", "Africa/Cairo", "America/Havana", "Australia/Lord_Howe", "Pacific/Kiritimati", "America/Sao_Paulo"]

    /// Days since 1 March of year 0, without any calendar of the system.
    private func dayNumber(_ parts: DateComponents) -> Int {
        let y = parts.year! - (parts.month! <= 2 ? 1 : 0), m = (parts.month! + 9) % 12
        return 365 * y + y / 4 - y / 100 + y / 400 + (m * 306 + 5) / 10 + parts.day! - 1
    }

    private func longestRun(_ days: Set<Int>) -> Int {
        var best = 0
        for first in days where !days.contains(first - 1) {
            var length = 1
            while days.contains(first + length) { length += 1 }
            best = max(best, length)
        }
        return best
    }

    func testTheNumbersAreThoseOfAPlainCount() throws {
        for round in 0..<140 {
            var random = Random(round)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: Self.zones[round % Self.zones.count]))
            let songs = (0..<12).map { n -> Track in
                var song = Track(filePath: "/\(n).flac", format: n % 3 == 0 ? .mp3 : .flac, durationSeconds: Double(100 + n), title: "Song \(n)",
                                 artists: ["Artist \(n % 4)"], album: n == 11 ? "" : "Album \(n % 5)", albumArtists: ["Artist \(n % 4)"])
                song.isLossless = song.format == .flac
                song.dynamicRangeDR = n % 2 == 0 ? n + 3 : nil
                song.dateAdded = Date(timeIntervalSince1970: 1_704_067_200 + Double(random.below(800) - 400) * 86_400)
                return song
            }
            // Dense around the end of April and the turn of the year.
            let start = [1_713_900_000.0, 1_703_900_000, 1_709_900_000, 1_729_900_000][random.below(4)]
            let plays = (0..<(5 + random.below(80))).map { _ -> PlayHistoryEntry in
                let song = songs[random.below(songs.count)]
                return PlayHistoryEntry(trackID: song.id, trackTitle: song.title, artistDisplay: song.artistDisplay, album: song.album,
                                        playedAt: Date(timeIntervalSince1970: start + Double(random.below(20 * 86_400))),
                                        durationPlayedSeconds: Double(random.below(4) * 50), completed: random.below(5) > 0)
            }
            let label = "round \(round) \(calendar.timeZone.identifier)"
            func parts(_ date: Date) -> DateComponents { calendar.dateComponents([.year, .month, .day, .hour, .weekday], from: date) }

            let now = Date(timeIntervalSince1970: start + Double(random.below(21 * 86_400)))
            let past = plays.filter { $0.playedAt <= now }
            let journal = ListeningJournalService.summarize(past, referenceDate: now, calendar: calendar)
            let days = Set(past.map { dayNumber(parts($0.playedAt)) })
            XCTAssertEqual(journal.activeDaysCount, days.count, label)
            XCTAssertEqual(journal.longestStreakDays, longestRun(days), label)
            let today = dayNumber(parts(now))
            var streak = 0
            var day = days.contains(today) ? today : today - 1
            while days.contains(day) { (streak, day) = (streak + 1, day - 1) }
            XCTAssertEqual(journal.currentStreakDays, streak, label)
            XCTAssertEqual(journal.totalListeningSeconds, past.map { $0.durationPlayedSeconds }.reduce(0, +), label)
            var hours = [Int](repeating: 0, count: 24)
            for play in past { hours[parts(play.playedAt).hour!] += 1 }
            XCTAssertEqual(journal.peakHourOfDay, past.isEmpty ? nil : hours.firstIndex(of: hours.max()!), label)
            let grouped = ListeningJournalService.groupByDay(past, calendar: calendar)
            XCTAssertEqual(grouped.map { $0.entries.count }.reduce(0, +), past.count, label)

            for year in [2023, 2024] {
                let report = YearInReviewService().computeReport(year: year, playEvents: plays, libraryTracks: songs, calendar: calendar)
                let heard = plays.filter { $0.completed && parts($0.playedAt).year == year }
                func seconds(_ play: PlayHistoryEntry) -> Double {
                    play.durationPlayedSeconds > 0 ? play.durationPlayedSeconds : songs.first { $0.id == play.trackID }!.durationSeconds
                }
                XCTAssertEqual(report.totalPlayCount, heard.count, label)
                XCTAssertEqual(report.totalListeningSeconds, heard.map(seconds).reduce(0, +), accuracy: 0.001, label)
                var months = [Int](repeating: 0, count: 12)
                var heat = [[Int]](repeating: [Int](repeating: 0, count: 24), count: 7)
                var bySong: [UUID: Int] = [:]
                var byArtist: [String: Double] = [:]
                var lossless = 0
                var ranges: [Double] = []
                for play in heard {
                    let when = parts(play.playedAt)
                    months[when.month! - 1] += 1
                    heat[(when.weekday! + 5) % 7][when.hour!] += 1
                    bySong[play.trackID, default: 0] += 1
                    byArtist[play.artistDisplay, default: 0] += seconds(play)
                    let song = songs.first { $0.id == play.trackID }!
                    if song.format == .flac { lossless += 1 }
                    if let range = song.dynamicRangeDR { ranges.append(Double(range)) }
                }
                XCTAssertEqual(report.monthlyPlayCounts, months, label)
                XCTAssertEqual(report.peakListeningHeatmap, heat, label)
                XCTAssertEqual(report.longestStreakDays, longestRun(Set(heard.map { dayNumber(parts($0.playedAt)) })), label)
                XCTAssertEqual(report.topTracks.map { $0.playCount }, Array(bySong.values.sorted(by: >).prefix(10)), label)
                XCTAssertEqual(report.topArtists.map { $0.listeningSeconds }, Array(byArtist.values.sorted(by: >).prefix(5)), label)
                let added = songs.filter { !$0.album.isEmpty && parts($0.dateAdded).year == year }
                XCTAssertEqual(report.newAlbumsAddedCount, Set(added.map { $0.artists[0] + $0.album }).count, label)
                XCTAssertEqual(report.purity.losslessPlayCount, lossless, label)
                let average = ranges.isEmpty ? -1 : ranges.reduce(0, +) / Double(ranges.count)
                XCTAssertEqual(report.averageDR14 ?? -1, average, accuracy: 0.0001, label)
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }
}
