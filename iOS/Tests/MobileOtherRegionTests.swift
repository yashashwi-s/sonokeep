import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Devices that are set up for another language, region or keyboard.
@MainActor
final class MobileOtherRegionTests: XCTestCase {
    // MARK: - Typed numbers

    func testDigitsOfOtherScriptsCountAsNumbers() {
        XCTAssertEqual("٤٥٣٤٠".withPlainDigits, "45340", "Arabic")
        XCTAssertEqual("۱۲۳".withPlainDigits, "123", "Persian")
        XCTAssertEqual("१२".withPlainDigits, "12", "Hindi")
        XCTAssertEqual("１９９９".withPlainDigits, "1999", "Full width, from a Japanese keyboard")
        XCTAssertEqual("123".withPlainDigits, "123")
        XCTAssertEqual("五 ½ 9 名前".withPlainDigits, "五 ½ 9 名前", "Only digits change")
    }

    func testASmartRuleTakesADecimalComma() {
        func canSave(_ value: String) -> Bool {
            let rule = SmartRulePredicate(field: .bpm, op: .greaterThan, value: value)
            return SmartRuleRows.canSave(SmartRuleGroup(children: [.predicate(rule)]))
        }
        let german = Locale(identifier: "de_DE")
        XCTAssertFalse(canSave("120,5"))
        XCTAssertEqual("120,5".asStoredNumber(locale: german), "120.5")
        XCTAssertTrue(canSave("120,5".asStoredNumber(locale: german)))
        XCTAssertTrue(canSave("١٢٠٫٥".asStoredNumber(locale: german)))
        XCTAssertEqual("1,200".asStoredNumber(locale: Locale(identifier: "en_US")), "1,200", "There the comma is not a decimal one")
    }

    // MARK: - Searching

    /// Search finds "Björk" for "bjork"; the search fields of the pages have to do the same.
    func testPagesFindNamesTypedWithoutTheirAccents() {
        let songs = [
            Track(filePath: "/Music/1.flac", format: .flac, title: "Jóga", artists: ["Björk"], album: "Homogenic"),
            Track(filePath: "/Music/2.flac", format: .flac, title: "Halo", artists: ["Beyoncé"], album: "Für Elise")
        ]
        let albums = AlbumGrouper.group(tracks: songs)
        func found(_ words: String) -> [String] {
            AlbumGridQuery(filter: .all, sort: .title, version: 0, search: words).compute(from: albums).map(\.title)
        }
        XCTAssertEqual(found("bjork"), ["Homogenic"])
        XCTAssertEqual(found("BJÖRK"), ["Homogenic"])
        XCTAssertEqual(found("fur elise"), ["Für Elise"])
        XCTAssertEqual(found("bjorn"), [])
        XCTAssertEqual(ScopeAlbumMatches().albums(albums, matching: "beyonce").map(\.title), ["Für Elise"])
        XCTAssertEqual(ScopeArtistNames().names(in: ["Björk", "Beyoncé"], chosen: [], matching: "bjork"), ["Björk"])
    }

    func testSearchFindsTheEndOfALongTitleWithoutSpaces() {
        let titles = ["君の知らない物語", "月亮代表我的心", "봄날은간다그리고우리", "Harbor Night"]
        let index = FuzzyLibrarySearchIndex(
            tracks: titles.map { Track(filePath: "/Music/\($0).flac", format: .flac, title: $0, artists: ["A"], album: "B") }
        )
        for (words, title) in [("物語", titles[0]), ("的心", titles[1]), ("우리", titles[2]), ("harbr", titles[3])] {
            XCTAssertEqual(index.search(query: words).songs.map(\.title), [title], words)
        }
    }

    func testLyricsAreFoundInTheMiddleOfAPhraseWithoutSpaces() async throws {
        let database = try LibraryDatabase(inMemory: true)
        defer { database.closeSynchronously() }
        try await database.upsertTracks([
            Track(filePath: "/Music/1.flac", format: .flac,
                  lyricsPlain: "一行目\nさくら舞い散る夜の桜が綺麗だから", title: "Japanese"),
            Track(filePath: "/Music/2.flac", format: .flac, lyricsPlain: "我爱你中国 明天", title: "Chinese"),
            Track(filePath: "/Music/3.flac", format: .flac, lyricsPlain: "Lanterns fade", title: "English")
        ])
        for (words, title) in [("桜", "Japanese"), ("綺麗", "Japanese"), ("中国", "Chinese"), ("lanterns", "English")] {
            let found = try await database.searchLyricsMatches(query: words)
            XCTAssertEqual(found.map(\.title), [title], words)
        }
        let nothing = try await database.searchLyricsMatches(query: "100%桜")
        XCTAssertTrue(nothing.isEmpty)
    }

    // MARK: - Days

    /// In these places the clock goes forward at midnight, so one day of the spring starts at 1:00.
    func testAStreakGoesOnOverTheDayWhenTheClockChangesAtMidnight() throws {
        for (zone, month, day) in [("America/Santiago", 8, 30), ("Africa/Cairo", 4, 15), ("Europe/Berlin", 3, 20)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let plays = try (0..<20).map { offset in
                let playedAt = calendar.date(from: DateComponents(year: 2026, month: month, day: day + offset, hour: 15))
                return PlayHistoryEntry(
                    trackID: UUID(), trackTitle: "Song", artistDisplay: "Artist", album: "Album",
                    playedAt: try XCTUnwrap(playedAt), durationPlayedSeconds: 100, completed: true
                )
            }
            let last = try XCTUnwrap(plays.last?.playedAt)
            let journal = ListeningJournalService.summarize(plays, referenceDate: last, calendar: calendar)
            XCTAssertEqual(journal.currentStreakDays, 20, zone)
            XCTAssertEqual(journal.longestStreakDays, 20, zone)
            let review = YearInReviewService().computeReport(year: 2026, playEvents: plays, libraryTracks: [], calendar: calendar)
            XCTAssertEqual(review.longestStreakDays, 20, zone)

            let withoutOneDay = plays.filter { $0.id != plays[5].id }
            let gap = ListeningJournalService.summarize(withoutOneDay, referenceDate: last, calendar: calendar)
            XCTAssertEqual(gap.currentStreakDays, 14, zone)
            XCTAssertEqual(gap.longestStreakDays, 14, zone)
        }
    }
}
