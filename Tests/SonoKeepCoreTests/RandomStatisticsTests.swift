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
        days.filter { !days.contains($0 - 1) }.map { first in (0...).first { !days.contains(first + $0) } ?? 0 }.max() ?? 0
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
            XCTAssertEqual(journal.totalListeningSeconds, past.reduce(0) { $0 + $1.durationPlayedSeconds }, label)
            let hours = Dictionary(grouping: past) { parts($0.playedAt).hour! }.mapValues(\.count)
            XCTAssertEqual(journal.peakHourOfDay, hours.filter { $0.value == hours.values.max() }.keys.min(), label)
            XCTAssertEqual(ListeningJournalService.groupByDay(past, calendar: calendar).map(\.entries.count).reduce(0, +), past.count, label)

            for year in [2023, 2024] {
                let report = YearInReviewService().computeReport(year: year, playEvents: plays, libraryTracks: songs, calendar: calendar)
                let heard = plays.filter { $0.completed && parts($0.playedAt).year == year }
                func seconds(_ play: PlayHistoryEntry) -> Double {
                    play.durationPlayedSeconds > 0 ? play.durationPlayedSeconds : songs.first { $0.id == play.trackID }!.durationSeconds
                }
                XCTAssertEqual(report.totalPlayCount, heard.count, label)
                XCTAssertEqual(report.totalListeningSeconds, heard.reduce(0) { $0 + seconds($1) }, accuracy: 0.001, label)
                XCTAssertEqual(report.monthlyPlayCounts, (1...12).map { month in heard.filter { parts($0.playedAt).month == month }.count }, label)
                XCTAssertEqual(report.longestStreakDays, longestRun(Set(heard.map { dayNumber(parts($0.playedAt)) })), label)
                XCTAssertEqual(report.peakListeningHeatmap, (0..<7).map { row in (0..<24).map { hour in
                    heard.filter { (parts($0.playedAt).weekday! + 5) % 7 == row && parts($0.playedAt).hour == hour }.count
                } }, label)
                let bySong = Dictionary(grouping: heard, by: \.trackID).mapValues(\.count)
                XCTAssertEqual(report.topTracks.map(\.playCount), Array(bySong.values.sorted(by: >).prefix(10)), label)
                let byArtist = Dictionary(grouping: heard, by: \.artistDisplay).mapValues { $0.reduce(0) { $0 + seconds($1) } }
                XCTAssertEqual(report.topArtists.map(\.listeningSeconds), Array(byArtist.values.sorted(by: >).prefix(5)), label)
                XCTAssertEqual(report.newAlbumsAddedCount, Set(songs.filter { !$0.album.isEmpty && parts($0.dateAdded).year == year }.map { $0.artists[0] + $0.album }).count, label)
                let lossless = heard.filter { play in songs.first { $0.id == play.trackID }!.format == .flac }.count
                XCTAssertEqual(report.purity.losslessPlayCount, lossless, label)
                let ranges = heard.compactMap { play in songs.first { $0.id == play.trackID }!.dynamicRangeDR }
                XCTAssertEqual(report.averageDR14 ?? -1, ranges.isEmpty ? -1 : Double(ranges.reduce(0, +)) / Double(ranges.count), accuracy: 0.0001, label)
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }
}
