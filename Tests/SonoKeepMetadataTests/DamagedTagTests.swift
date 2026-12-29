import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Tags with damage that made reading them take minutes, or that belong to a kind of file few programs write.
final class DamagedTagTests: XCTestCase {
    private func all(_ parts: Data...) -> Data { parts.reduce(Data(), +) }

    private func frame(_ id: String, _ payload: Data) -> Data {
        let size = UInt32(payload.count)
        return all(Data(id.utf8), TestAudioFixtures.uint32BE(size), Data([0, 0]), payload)
    }

    private func song(_ frames: Data) -> Data {
        let size = frames.count
        let sizeBytes = Data([21, 14, 7, 0].map { (shift: Int) in UInt8(size >> shift & 0x7F) })
        let sound = all(Data([0xFF, 0xFB, 0x90, 0x64]), Data(count: 413))
        return all(Data("ID3".utf8), Data([3, 0, 0]), sizeBytes, frames, Data((0..<50).map { _ in sound }.joined()))
    }

    /// An unfinished download can have megabytes of zeros in its tag. Every zero was one more value, and all that followed
    /// was copied for each of them: the scan of the library stood still at this song.
    func testMegabytesOfZerosInATagAreReadAtOnce() throws {
        let title = frame("TIT2", all(Data([0]), Data("Title".utf8)))
        let zeros = Data(count: 1_500_000)
        let cases: [(String, Data)] = [
            ("text", frame("TPE1", all(Data([0]), zeros))),
            ("wide text", frame("TPE1", all(Data([1, 0xFF, 0xFE]), zeros))),
            ("own field", frame("TXXX", all(Data([3]), zeros))),
            ("lyrics with times", frame("SYLT", all(Data([0, 0x65, 0x6E, 0x67, 2, 1]), zeros)))
        ]
        for (name, damaged) in cases {
            let start = Date()
            let track = try MetadataIO.readTrack(data: song(all(damaged, title)), at: URL(fileURLWithPath: "/song.mp3")).track
            XCTAssertLessThan(-start.timeIntervalSinceNow, 20, name)
            XCTAssertEqual(track.title, "Title", name)
            XCTAssertFalse(track.isCorrupt, name)
        }
    }

    /// The place for the sample rate in an MP4 holds no more than 65,535. A FLAC of 96 kHz in one was shown with 44.1 kHz.
    func testAnMP4KnowsSampleRatesAbove65535() throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.flac96InMP4, options: .ignoreUnknownCharacters))
        let track = try MetadataIO.readTrack(data: data, at: URL(fileURLWithPath: "/song.m4a")).track
        XCTAssertEqual(track.format, .flac)
        XCTAssertEqual(track.sampleRate, 96_000)
        XCTAssertEqual(track.bitDepth, 32)
        XCTAssertTrue(track.isHiRes)
        XCTAssertEqual(track.durationSeconds, 0.02, accuracy: 0.001)
    }

    private static let flac96InMP4 = """
        AAAAHGZ0eXBpc29tAAACAGlzb21pc28ybXA0MQAAAAhmcmVlAAACRW1kYXT/+HsOAAd/wE8AAQAAAHYA6wFhAdYCSwLAAzTmtWrxvdpnwPhn30B+8YNc
        ABwsmQpJkw5MOZhkNJhJkzMOSYeEmSZLDMwzDmTMOck5M5mkmT0kwszycnPJQzMpPKSczmSmUzJlMJ4UJSTmHJSaT5NDDhknJJOTJkzJk0JJM8MyTMkn
        JIhOZOZhSGecklnJZNCZOTTJyk5TMyhmUmZnJkpk8hSknChNJ6Tk9JmZKSZOEoZQmZDMmTMmZMKTmSeTMyHSGSwnJkpmZMz8mTNIZOeeczzmc5nKHJzS
        aGeTzCmfMKTCkyknMwpJzMJZKZIcknJkzJmTCmThnJnMmczOHhSTyHmSknmSkmk8k8zKTknmcllz8z5yeZPIcwpk5KEslJnMk8zJwzCklMyZJmTJwmEy
        TkmZMzJknmTOZPhzk2TyZzJZlJlMnnPMymTnDzklk4cPJShzMMyaSTMznM5KSZM5OQ5JOYZmZMnOTOSkyTMOkM5JyUOZSGeSUJzQ85ScpMymkOXOZlJ5
        SS55wlMymUmcykyeTmTMh5ySHlCZknJyZJwpmYckw8mZM4ZhmcwyyShYeTKThyHJJyFKSnk/JznM5yF8ySmeZ8ngWTOTMoaZJk+EycJyFnJyGcmHJhmZ
        hTMOZmTnDOSaGHkoWQ5JDk5JDmZw85LCmFmaZzmczlDkzyTmZpIacJZOcMzOZkknOZDTkyTJMmZJkzJkzJhScmQ5CmSckyhmSTKHKHMPJmUPJmWE4Z0n
        yc5nM5QwDPEAAAKobW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAABQAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAA
        AAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAfd0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAABQAAAAAAAAAAAAA
        AAEBAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAAUAAAAAAABAAAA
        AAFvbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAF3AAAAB4BVxAAAAAAALWhkbHIAAAAAAAAAAHNvdW4AAAAAAAAAAAAAAABTb3VuZEhhbmRsZXIAAAAB
        Gm1pbmYAAAAQc21oZAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAA3nN0YmwAAAB6c3RzZAAAAAAAAAABAAAAamZM
        YUMAAAAAAAAAAQAAAAAAAAAAAAEAIAAAAAAAAAAAAAAAMmRmTGEAAAAAgAAAIiAAIAAAAj0AAj0XcAHwAAAHgCC36Wn42Bth7OnGe6ESyf4AAAAUYnRy
        dAAAAAAAA39QAAN/UAAAABhzdHRzAAAAAAAAAAEAAAABAAAHgAAAABxzdHNjAAAAAAAAAAEAAAABAAAAAQAAAAEAAAAUc3RzegAAAAAAAAI9AAAAAQAA
        ABRzdGNvAAAAAAAAAAEAAAAsAAAAPXVkdGEAAAA1bWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAIaWxzdA==
        """

    func testListsOfValuesAreStillSplitTheSameWay() throws {
        func wide(_ text: String) -> Data { text.data(using: .utf16LittleEndian)! }
        let mark = Data([0xFF, 0xFE])
        let cases: [(String, Data, [String])] = [
            ("one", all(Data([0]), Data("A".utf8)), ["A"]),
            ("ended", all(Data([0]), Data("A\0".utf8)), ["A"]),
            ("two", all(Data([3]), Data("Ä\0B\0\0".utf8)), ["Ä", "B"]),
            ("gap", all(Data([0]), Data("A\0\0B".utf8)), ["A", "B"]),
            ("wide", all(Data([1]), mark, wide("Ā\0B\0")), ["Ā", "B"]),
            ("two marks", all(Data([1]), mark, wide("Ā\0"), mark, wide("B")), ["Ā", "B"]),
            ("big end", Data([2, 0x01, 0x00, 0, 0, 0, 0x42]), ["Ā", "B"])
        ]
        for (name, payload, artists) in cases {
            let data = song(frame("TPE1", payload))
            XCTAssertEqual(try MetadataIO.readTrack(data: data, at: URL(fileURLWithPath: "/song.mp3")).track.artists, artists, name)
        }
    }
}
