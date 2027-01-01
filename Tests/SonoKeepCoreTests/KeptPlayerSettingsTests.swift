import XCTest
@testable import SonoKeepCore

/// Shuffle, repeat, the volume and the output that come back after a restart.
final class KeptPlayerSettingsTests: XCTestCase {
    private func makeFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepKept-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent(KeptPlayerSettings.fileName)
    }

    func testEverythingComesBack() throws {
        let kept = KeptPlayerSettings(
            shuffleMode: .albums, repeatMode: .one, volume: 0.3, isMuted: true, chosenOutputUID: "DAC",
            volumesByOutput: ["DAC": 0.1, "Speakers": 1]
        )
        let file = try makeFile()
        try kept.encoded().write(to: file)
        XCTAssertEqual(KeptPlayerSettings.read(from: file), kept)
    }

    func testNothingKeptYet() throws {
        XCTAssertNil(KeptPlayerSettings.read(from: try makeFile()))
    }

    /// The volume in it is unknown then, and full level could be far louder than it was.
    func testAFileThatCannotBeReadBeginsCarefully() throws {
        let file = try makeFile()
        let whole = try KeptPlayerSettings(shuffleMode: .tracks, repeatMode: .all, volume: 1, volumesByOutput: ["DAC": 1]).encoded()
        let text = String(decoding: whole, as: UTF8.self)
        let newer = text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        XCTAssertNotEqual(newer, text)
        for data in [Data(), Data("no JSON".utf8), whole.prefix(whole.count / 2), Data(newer.utf8)] {
            try Data(data).write(to: file)
            let read = try XCTUnwrap(KeptPlayerSettings.read(from: file))
            XCTAssertEqual(read, KeptPlayerSettings(volume: KeptPlayerSettings.carefulVolume))
            XCTAssertEqual(read.startVolume(atOutput: "DAC"), KeptPlayerSettings.carefulVolume)
        }
    }

    func testTheQuietestVolumeWins() {
        var kept = KeptPlayerSettings(volume: 1, volumesByOutput: ["DAC": 1, "Headphones": 0.3])
        XCTAssertEqual(kept.startVolume(atOutput: "DAC"), 1)
        XCTAssertEqual(kept.startVolume(atOutput: "Headphones"), 0.3)
        // Never heard yet, or no output at all.
        XCTAssertEqual(kept.startVolume(atOutput: "New"), 0.5)
        XCTAssertEqual(kept.startVolume(atOutput: nil), 0.5)
        // Turned down since.
        kept.volume = 0.2
        for output in ["DAC", "Headphones", "New", nil] { XCTAssertEqual(kept.startVolume(atOutput: output), 0.2) }
        kept.volume = 7
        XCTAssertEqual(kept.startVolume(atOutput: "DAC"), 1)
        kept.volume = .nan
        XCTAssertEqual(kept.startVolume(atOutput: "DAC"), 0)
    }

    /// Only shuffle was switched on, and nothing was played yet.
    func testWithoutAnythingHeardTheVolumeStays() {
        XCTAssertEqual(KeptPlayerSettings(shuffleMode: .tracks).startVolume(atOutput: "Speakers"), 1)
    }

    func testAnOutputThatIsAwayStaysChosen() {
        let kept = KeptPlayerSettings(chosenOutputUID: "DAC")
        XCTAssertEqual(kept.output(among: ["Speakers", "DAC"]), "DAC")
        XCTAssertNil(kept.output(among: ["Speakers"]))
        XCTAssertEqual(kept.chosenOutputUID, "DAC")
        XCTAssertNil(KeptPlayerSettings().output(among: ["Speakers"]))
    }
}
