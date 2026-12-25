import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Things a person lost by accident: with Undo, with a name used twice, with one careless tap.
@MainActor
final class MobileAccidentalLossTests: XCTestCase {
    private func makePlayer() throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory,
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.loss.\(UUID().uuidString)")),
            enableSystemIntegration: false
        )
    }

    private func sound(_ preamp: Double) -> EQSettings {
        EQSettings(isEnabled: true, presetID: "custom", preampDb: preamp)
    }

    /// Two headphones, only the first with a sound of its own. Undo there took the sound of the second one back too.
    func testUndoForOneHeadphoneLeavesTheSoundOfTheOthersAlone() throws {
        let player = try makePlayer()
        player.updateEQSettings(sound(-1), for: .bluetooth)
        player.setUseDeviceEQOverride(true, forDeviceName: "First", fallbackRoute: .bluetooth)
        player.updateEQSettings(sound(-2), for: .bluetooth, deviceName: "First")
        player.updateEQSettings(sound(-5), for: .bluetooth, deviceName: "Second")

        player.undoLastEQChange(for: .bluetooth, deviceName: "First")
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth, deviceName: "First").preampDb, -1)
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth, deviceName: "Second").preampDb, -5)

        // The first change was the sound of its own. It goes, and the one of the route stays as it is now.
        player.undoLastEQChange(for: .bluetooth, deviceName: "First")
        XCTAssertFalse(player.hasDeviceEQOverride(for: "First"))
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth).preampDb, -5)

        player.undoLastEQChange(for: .bluetooth)
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth).preampDb, -1)
    }

    /// Saving under a name that is taken replaced the older preset without a word. The page asks when this finds one.
    func testAPresetNameThatIsTakenIsNoticed() throws {
        let player = try makePlayer()
        XCTAssertNil(player.customEQPreset(named: "Kitchen"))
        let kitchen = player.saveCustomEQPreset(name: "Kitchen", from: sound(-3))
        XCTAssertEqual(player.customEQPreset(named: " kitchen ")?.id, kitchen.id)
        XCTAssertNil(player.customEQPreset(named: "Kitchen 2"))

        XCTAssertNil(player.customEQPreset(named: " "))
        let unnamed = player.saveCustomEQPreset(name: "", from: sound(-4))
        XCTAssertEqual(player.customEQPreset(named: " ")?.id, unnamed.id)
    }
}
