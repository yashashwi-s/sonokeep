import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class OnboardingAndFirstTagEditPromptTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-OnboardingFirstEdit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Deliverable 1: One-screen Onboarding

    func testOnboardingIsSingleScreenWithoutFileSafetyStep() {
        XCTAssertEqual(OnboardingSetupCopy.title, "Where's your music now?")
        XCTAssertFalse(OnboardingSetupCopy.hasFileSafetyStep)
        XCTAssertEqual(OnboardingSetupCopy.stepCount, 1)
        XCTAssertEqual(
            OnboardingSetupCopy.appleMusicNotice,
            "Subscription downloads and copy-protected songs can't be played here."
        )
        XCTAssertEqual(
            OnboardingSetupCopy.readOnlyFooterLine,
            "Your music files stay read-only unless you choose to write tags."
        )

        let choices = OnboardingSetupChoice.allCases
        XCTAssertEqual(choices, [.appleMusic, .anotherPlayer, .folder])
        XCTAssertEqual(choices.map(\.title), ["Apple Music", "Another player", "A folder"])
    }

    // MARK: - Deliverable 3: First-Edit Tag Policy Prompt

    func testAppPreferencesPersistsHasAnsweredFirstTagEditPromptAndDecodesLegacyJSON() throws {
        let defaultPrefs = AppPreferences()
        XCTAssertFalse(defaultPrefs.hasAnsweredFirstTagEditPrompt)
        XCTAssertEqual(defaultPrefs.tagWritePolicy, .neverModifyFiles)

        // M2: 1.0 upgraders who already completed onboarding migrate to true so they are not surprised.
        let legacyUpgraderJSON = #"{"hasCompletedOnboarding":true,"tagWritePolicy":"neverModifyFiles"}"#.data(using: .utf8)!
        let decodedUpgrader = try JSONDecoder().decode(AppPreferences.self, from: legacyUpgraderJSON)
        XCTAssertTrue(decodedUpgrader.hasAnsweredFirstTagEditPrompt)

        // Fresh/un-onboarded legacy JSON without key still defaults to false.
        let legacyFreshJSON = #"{"hasCompletedOnboarding":false,"tagWritePolicy":"neverModifyFiles"}"#.data(using: .utf8)!
        let decodedFresh = try JSONDecoder().decode(AppPreferences.self, from: legacyFreshJSON)
        XCTAssertFalse(decodedFresh.hasAnsweredFirstTagEditPrompt)

        // Explicit false is always respected even when hasCompletedOnboarding is true.
        let explicitFalseJSON = #"{"hasCompletedOnboarding":true,"hasAnsweredFirstTagEditPrompt":false,"tagWritePolicy":"neverModifyFiles"}"#.data(using: .utf8)!
        let decodedExplicitFalse = try JSONDecoder().decode(AppPreferences.self, from: explicitFalseJSON)
        XCTAssertFalse(decodedExplicitFalse.hasAnsweredFirstTagEditPrompt)

        var updated = defaultPrefs
        updated.hasAnsweredFirstTagEditPrompt = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppPreferences.self, from: encoded)
        XCTAssertTrue(roundTripped.hasAnsweredFirstTagEditPrompt)
    }

    func testFirstTagEditPromptFiresOnceAndKeepInSonoKeepLeavesDiskFileUntouched() async throws {
        let folder = tempDir.appendingPathComponent("ReadOnlyFirstEdit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Calm.wav")
        try writeMinimalWAV(to: wavURL, title: "Original Title", artist: "Artist", album: "Album")
        let beforeBytes = try Data(contentsOf: wavURL)

        let state = AppState(
            appDataDirectory: tempDir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        await state.addSource(url: folder, name: "Music", mode: .nonDestructive)
        let track = try XCTUnwrap(state.allTracks.first)

        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles)
        XCTAssertFalse(state.preferences.hasAnsweredFirstTagEditPrompt)
        XCTAssertTrue(state.shouldPromptForFirstTagEdit)

        // First edit triggers the prompt and pauses before committing
        var edited = track
        edited.title = "Edited In SonoKeep"
        var completionCalledWith: Bool?
        let outcome = await state.requestTagEditCommit(
            updatedTracks: [edited],
            operationName: "Edit Title"
        ) { ok in
            completionCalledWith = ok
        }

        XCTAssertEqual(outcome, .awaitingPolicyChoice)
        XCTAssertNotNil(state.pendingFirstTagEditPrompt)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Original Title")
        XCTAssertNil(completionCalledWith)

        // User chooses "Keep in SonoKeep Only"
        let committed = await state.resolveFirstTagEditPrompt(choice: .keepInSonoKeepOnly)
        XCTAssertTrue(committed)
        XCTAssertNil(state.pendingFirstTagEditPrompt)
        XCTAssertEqual(completionCalledWith, true)
        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles)
        XCTAssertTrue(state.preferences.hasAnsweredFirstTagEditPrompt)
        XCTAssertFalse(state.shouldPromptForFirstTagEdit)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Edited In SonoKeep")

        // Disk file bytes must be 100% untouched
        let afterBytes = try Data(contentsOf: wavURL)
        XCTAssertEqual(afterBytes, beforeBytes)

        // Second edit must NOT prompt again
        var secondEdit = try XCTUnwrap(state.tracksByID[track.id])
        secondEdit.title = "Second Edit No Nag"
        let secondOutcome = await state.requestTagEditCommit(
            updatedTracks: [secondEdit],
            operationName: "Second Edit"
        )
        XCTAssertEqual(secondOutcome, .committed(true))
        XCTAssertNil(state.pendingFirstTagEditPrompt)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Second Edit No Nag")
    }

    func testFirstTagEditPromptTurnOnSafeTagWritingWritesToDiskWithBackupAndDoesNotNagAgain() async throws {
        let folder = tempDir.appendingPathComponent("SafeWriteFirstEdit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Write.wav")
        try writeMinimalWAV(to: wavURL, title: "Disk Original", artist: "Artist", album: "Album")

        let state = AppState(
            appDataDirectory: tempDir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        await state.addSource(url: folder, name: "Music", mode: .nonDestructive)
        let track = try XCTUnwrap(state.allTracks.first)

        var edited = track
        edited.title = "Written Safely"
        let outcome = await state.requestTagEditCommit(
            updatedTracks: [edited],
            operationName: "Edit Title"
        )
        XCTAssertEqual(outcome, .awaitingPolicyChoice)
        XCTAssertNotNil(state.pendingFirstTagEditPrompt)

        let committed = await state.resolveFirstTagEditPrompt(choice: .turnOnSafeTagWriting)
        XCTAssertTrue(committed)
        XCTAssertEqual(state.preferences.tagWritePolicy, .canWriteTags)
        XCTAssertTrue(state.preferences.hasAnsweredFirstTagEditPrompt)
        XCTAssertFalse(state.shouldPromptForFirstTagEdit)

        let latestTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertTrue(latestTx.modifiedFilesOnDisk)
        XCTAssertEqual(latestTx.writePolicyAtCommit, .canWriteTags)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Written Safely")

        // Verify disk file actually updated
        let reread = try MetadataIO.readTrack(at: wavURL)
        XCTAssertEqual(reread.track.title, "Written Safely")

        // Subsequent edit commits immediately without prompting
        var thirdEdit = try XCTUnwrap(state.tracksByID[track.id])
        thirdEdit.title = "Third Edit Direct"
        let thirdOutcome = await state.requestTagEditCommit(
            updatedTracks: [thirdEdit],
            operationName: "Third Edit"
        )
        XCTAssertEqual(thirdOutcome, .committed(true))
        XCTAssertNil(state.pendingFirstTagEditPrompt)
    }

    func testFirstTagEditPromptCancelDoesNotCommitAndPromptsAgainOnNextAttempt() async throws {
        let folder = tempDir.appendingPathComponent("CancelFirstEdit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Cancel.wav")
        try writeMinimalWAV(to: wavURL, title: "Unchanged", artist: "Artist", album: "Album")

        let state = AppState(
            appDataDirectory: tempDir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        await state.addSource(url: folder, name: "Music", mode: .nonDestructive)
        let track = try XCTUnwrap(state.allTracks.first)

        var edited = track
        edited.title = "Cancelled Edit"
        let firstOutcome = await state.requestTagEditCommit(
            updatedTracks: [edited],
            operationName: "Cancel Test"
        )
        XCTAssertEqual(firstOutcome, .awaitingPolicyChoice)

        let resolved = await state.resolveFirstTagEditPrompt(choice: .cancel)
        XCTAssertFalse(resolved)
        XCTAssertFalse(state.preferences.hasAnsweredFirstTagEditPrompt)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Unchanged")
        XCTAssertTrue(state.shouldPromptForFirstTagEdit)
    }

    func testFirstTagEditPromptCopyAndImmediateCommitWhenAlreadyInSafeTagWritingMode() async throws {
        XCTAssertEqual(
            FirstTagEditPromptCopy.message,
            "Your library is currently read-only. Keep edits inside SonoKeep only, or turn on Safe Tag Writing to update the files with automatic undo backups?"
        )
        XCTAssertEqual(FirstTagEditPromptCopy.keepInSonoKeepLabel, "Keep in SonoKeep Only")
        XCTAssertEqual(FirstTagEditPromptCopy.turnOnSafeTagWritingLabel, "Turn On Safe Tag Writing")

        let folder = tempDir.appendingPathComponent("AlreadyWritable", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Direct.wav")
        try writeMinimalWAV(to: wavURL, title: "Before", artist: "Artist", album: "Album")

        let state = AppState(
            appDataDirectory: tempDir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .canWriteTags
        state.preferences.hasAnsweredFirstTagEditPrompt = false
        await state.addSource(url: folder, name: "Music", mode: .nonDestructive)
        let track = try XCTUnwrap(state.allTracks.first)

        XCTAssertFalse(state.shouldPromptForFirstTagEdit)
        var edited = track
        edited.title = "After"
        let outcome = await state.requestTagEditCommit(
            updatedTracks: [edited],
            operationName: "Direct Write"
        )
        XCTAssertEqual(outcome, .committed(true))
        XCTAssertNil(state.pendingFirstTagEditPrompt)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "After")
    }

    // MARK: - Minimal WAV fixture helper

    private func writeMinimalWAV(to url: URL, title: String, artist: String, album: String) throws {
        try TestFixtures.writeTaggedWAV(to: url, title: title, artist: artist, album: album, durationSeconds: 0.05)
    }
}
