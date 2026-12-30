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

    /// A folder taken out of the library and added again: the same songs have new rows, and the plays before keep the old ones.
    func testPlaysOfSongsThatWereRemovedCountForTheSameSongAndArtist() {
        func song(_ title: String, artist: String, album: String, cover: String) -> Track {
            Track(filePath: "/m/\(title).flac", format: .flac, durationSeconds: 200, artworkHash: cover, title: title, artists: [artist],
                  album: album, albumArtists: ["Daft Punk"])
        }
        let here = song("Instant Crush", artist: "Daft Punk feat. Julian Casablancas", album: "Random Access Memories", cover: "ram")
        let other = song("Aerodynamic", artist: "Daft Punk", album: "Discovery", cover: "discovery")
        func plays(_ count: Int, id: UUID, title: String, artist: String, album: String) -> [PlayHistoryEntry] {
            (0..<count).map {
                PlayHistoryEntry(trackID: id, trackTitle: title, artistDisplay: artist, album: album,
                                 playedAt: Date(timeIntervalSince1970: 1_798_000_000 + Double($0) * 600), durationPlayedSeconds: 200, completed: true)
            }
        }
        let events = plays(3, id: here.id, title: here.title, artist: here.artistDisplay, album: here.album)
            + plays(4, id: UUID(), title: here.title, artist: here.artistDisplay, album: here.album)
            + plays(2, id: other.id, title: other.title, artist: other.artistDisplay, album: other.album)
            + plays(2, id: UUID(), title: "Get Lucky", artist: "Daft Punk feat. Pharrell Williams", album: here.album)
            + plays(1, id: UUID(), title: "Track 01", artist: "", album: "")
            + plays(1, id: UUID(), title: "Track 01", artist: "", album: "")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let nameless = Track(filePath: "/m/x.flac", title: "Track 01")
        let report = YearInReviewService().computeReport(year: 2026, playEvents: events, libraryTracks: [here, other, nameless], calendar: calendar)
        XCTAssertEqual(report.totalPlayCount, 13)
        XCTAssertEqual(report.topTracks.first?.trackID, here.id)
        XCTAssertEqual(report.topTracks.first?.playCount, 7, "The song stood in the list twice")
        XCTAssertEqual(report.topTracks.filter { $0.title == "Track 01" }.map(\.playCount), [1, 1], "Without an artist the title says nothing")
        XCTAssertEqual(report.topArtists.first?.artist, "Daft Punk")
        XCTAssertEqual(report.topArtists.first?.playCount, 11, "A guest made a second artist of them")
        XCTAssertEqual(report.topAlbums.first?.album, "Random Access Memories")
        XCTAssertEqual(report.topAlbums.first?.playCount, 9)
        XCTAssertEqual(report.topAlbums.count, 2)
    }

    /// All movements called "Allegro" became one song with the plays of all of them, after their folder was removed and added again.
    func testPlaysOfRemovedSongsAreNotGivenToAnotherSongOfTheSameName() {
        func song(_ title: String, number: Int, seconds: Double) -> Track {
            Track(filePath: "/m/\(title) \(number) \(seconds).flac", format: .flac, durationSeconds: seconds, title: title,
                  artists: ["Orchestra"], album: "Concertos", trackNumber: number)
        }
        let movements = [song("Allegro", number: 1, seconds: 240), song("Allegro", number: 3, seconds: 300), song("Allegro", number: 6, seconds: 210)]
        // The same song kept twice, as FLAC and as MP3.
        let copies = [song("Adagio", number: 2, seconds: 400), song("Adagio", number: 2, seconds: 400.05)]
        func plays(_ count: Int, of song: Track) -> [PlayHistoryEntry] {
            let removed = UUID()
            return (0..<count).map {
                PlayHistoryEntry(trackID: removed, trackTitle: song.title, artistDisplay: song.artistDisplay, album: song.album,
                                 playedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double($0) * 600), durationPlayedSeconds: 200, completed: true)
            }
        }
        let events = plays(5, of: movements[0]) + plays(4, of: movements[1]) + plays(3, of: movements[2]) + plays(2, of: copies[0])
        let report = YearInReviewService().computeReport(year: 2026, playEvents: events, libraryTracks: movements + copies)
        XCTAssertEqual(report.topTracks.map(\.playCount), [5, 4, 3, 2])
        XCTAssertEqual(report.topTracks.last?.trackID, copies[0].id)
        XCTAssertEqual(report.topAlbums.map(\.playCount), [14])
    }

    /// With the app open overnight, the minutes of yesterday stood there as "today" until something was played.
    func testTheHearingDoseOfYesterdayIsNotTheOneOfToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59)))
        let record = HearingDoseDailyRecord(dayKey: HearingDoseMath.dayKey(for: evening, calendar: calendar), listeningSeconds: 3_600,
                                            estimatedEquivalentSPLdB: 80, nioshDosePercent: 5, whoDosePercent: 10, updatedAt: evening)
        XCTAssertEqual(HearingDoseMath.todaysRecord(record, now: evening, calendar: calendar), record)
        XCTAssertNil(HearingDoseMath.todaysRecord(record, now: evening.addingTimeInterval(120), calendar: calendar))
        XCTAssertNil(HearingDoseMath.todaysRecord(nil, now: evening, calendar: calendar))
    }

    /// The picture of the year named the days with English letters in every language, and its rows begin with Monday.
    func testTheRowsOfTheHeatmapAreNamedInTheLanguageOfTheMac() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ja_JP")
        XCTAssertEqual(YearInReviewReport.weekdayLetters(calendar), ["月", "火", "水", "木", "金", "土", "日"])
        calendar.locale = Locale(identifier: "de_DE")
        XCTAssertEqual(YearInReviewReport.weekdayLetters(calendar), ["M", "D", "M", "D", "F", "S", "S"])
    }

    func testThePlaysAreComparedWithTheYearBefore() {
        let song = Track(filePath: "/a.flac", title: "A")
        func play(_ time: Double) -> PlayHistoryEntry {
            PlayHistoryEntry(trackID: song.id, trackTitle: "A", artistDisplay: "", album: "", playedAt: Date(timeIntervalSince1970: time),
                             durationPlayedSeconds: 100, completed: true)
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // The last second of 2026 and the first of 2027.
        let turn = 1_798_761_600.0
        let events = [play(turn - 1), play(turn), play(turn + 1), play(turn + 2)]
        func report(_ year: Int) -> YearInReviewReport {
            YearInReviewService().computeReport(year: year, playEvents: events, libraryTracks: [song], calendar: utc)
        }
        XCTAssertEqual(report(2026).totalPlayCount, 1)
        XCTAssertNil(report(2026).playCountDeltaText)
        XCTAssertEqual(report(2027).totalPlayCount, 3)
        XCTAssertEqual(report(2027).playCountDeltaText, "+200% vs 2026")
    }
}
