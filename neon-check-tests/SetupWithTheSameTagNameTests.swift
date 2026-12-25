import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For number 70, older than Neon's work.
/// Both Macs have an own tag with the same key, each made by hand and so with an ID of its own. The database allows a key
/// only once, and the import stopped there: shortcuts and mixes of the backup were not restored.
/// The tests leave open which of the two tags keeps the key.
@MainActor
final class SetupWithTheSameTagNameTests: XCTestCase {
    private let own = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "genre")
    private let mix = WeightedMixPreset(name: "From the other Mac", sources: WeightedMixPreset.defaultStarter().sources)

    private func makeState() async -> AppState {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        await state.upsertVirtualTag(own)
        XCTAssertTrue(state.virtualTags.contains(own))
        XCTAssertFalse(state.preferences.shortcutAssignments.isEmpty)
        return state
    }

    private func backup(from state: AppState) throws -> Data {
        var setup = state.exportPortableSetupBundle()
        setup.virtualTags = VirtualTagDefinition.builtIns + [
            VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "album"),
            VirtualTagDefinition(key: "after_shelf", displayName: "After", expression: "title")
        ]
        setup.shortcutAssignments = [:]
        setup.weightedMixPresets = [mix]
        return try setup.encodeJSON()
    }

    /// Red now: the import throws in the middle.
    func testTheRestOfTheSetupIsRestored() async throws {
        let state = await makeState()
        do {
            _ = try await state.importPortableSetupData(backup(from: state))
        } catch {
            XCTFail("The import stopped: \(error)")
        }
        XCTAssertTrue(state.preferences.shortcutAssignments.isEmpty, "Shortcuts")
        XCTAssertEqual(state.preferences.weightedMixPresets.map(\.id), [mix.id], "Mixes")
        XCTAssertTrue(state.virtualTags.contains { $0.key == "shelf" })
        XCTAssertTrue(state.virtualTags.contains { $0.key == "after_shelf" }, "The tag that follows in the backup")
        let stored = try await state.database.fetchVirtualTags()
        XCTAssertEqual(Set(stored), Set(state.virtualTags))
    }

    /// Red now, because the import fails. After the repair Undo meets the same key again, the other way round.
    func testUndoBringsTheOwnTagBack() async throws {
        let state = await makeState()
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let shortcuts = state.preferences.shortcutAssignments

        _ = try await state.importPortableSetupData(backup(from: state))
        undo.undo()
        let isBack = await eventually {
            state.preferences.shortcutAssignments == shortcuts && !state.virtualTags.contains { $0.key == "after_shelf" }
        }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.virtualTags.filter { $0.key == "shelf" }.map(\.expression), [own.expression])
    }
}
