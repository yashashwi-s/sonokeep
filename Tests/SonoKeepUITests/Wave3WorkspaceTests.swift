import AudioToolbox
import CryptoKit
import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepAudio
@testable import SonoKeepMetadata
@testable import SonoKeepSync
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

private actor Wave3AsyncTestGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func signalEntered() {
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for w in waiters { w.resume() }
    }

    func waitForEntered() async {
        if entered { return }
        await withCheckedContinuation { cont in
            if entered {
                cont.resume()
            } else {
                enteredWaiters.append(cont)
            }
        }
    }

    func waitForRelease() async {
        if released { return }
        await withCheckedContinuation { cont in
            if released {
                cont.resume()
            } else {
                releaseWaiters.append(cont)
            }
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for w in waiters { w.resume() }
    }
}

@MainActor
final class Wave3WorkspaceTests: XCTestCase {

    private func makeIsolatedDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDiskState(rootDir: URL) async -> AppState {
        let state = AppState(
            appDataDirectory: rootDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return state
    }

    private func makeTestFLAC(at url: URL, title: String = "Midnight Waltz", artists: [String] = ["Miles Davis", "Bill Evans"]) throws {
        var data = Data("fLaC".utf8)
        var streamInfo = Data(repeating: 0, count: 34)
        streamInfo[0] = 0x10; streamInfo[1] = 0x00
        streamInfo[2] = 0x10; streamInfo[3] = 0x00
        streamInfo[10] = 0x0A; streamInfo[11] = 0xC4; streamInfo[12] = 0x42; streamInfo[13] = 0xF0
        streamInfo[16] = 0xAC; streamInfo[17] = 0x44
        data.append(0x00)
        data.append(contentsOf: [0x00, 0x00, 0x22])
        data.append(streamInfo)

        func u32LE(_ v: UInt32) -> Data {
            Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
        }
        var vc = Data()
        let vendor = Data("libFLAC".utf8)
        vc.append(u32LE(UInt32(vendor.count)))
        vc.append(vendor)
        var items = ["TITLE=\(title)", "ALBUM=Quiet Sessions", "DISK_CUSTOM=OnDiskValue"]
        for a in artists { items.append("ARTIST=\(a)") }
        vc.append(u32LE(UInt32(items.count)))
        for item in items {
            let b = Data(item.utf8)
            vc.append(u32LE(UInt32(b.count)))
            vc.append(b)
        }
        data.append(0x84) // LAST, VORBIS_COMMENT
        data.append(UInt8((vc.count >> 16) & 0xFF))
        data.append(UInt8((vc.count >> 8) & 0xFF))
        data.append(UInt8(vc.count & 0xFF))
        data.append(vc)
        data.append(Data([0xFF, 0xF8, 0x69, 0x02, 0x00, 0x11, 0x22, 0x33]))
        try data.write(to: url, options: .atomic)
    }

    // MARK: - C1: Audio Units End-to-End Chain, Failure Isolation & Free Access

    func testC1AudioUnitsChainLifecycleAndFreeAvailability() async throws {
        let dir = try makeIsolatedDir(prefix: "Wave3-C1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        state.hasStudioPassEntitlement = false // Must be 100% free

        let desc1 = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUPeakLimiter",
            manufacturerName: "Apple"
        )
        let desc2 = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_Delay,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUDelay",
            manufacturerName: "Apple"
        )

        await state.addAudioUnit(desc1)
        await state.addAudioUnit(desc2)
        XCTAssertEqual(state.audioUnitSlots.count, 2)
        XCTAssertEqual(state.audioUnitSlots.map(\.descriptor.name), ["AUPeakLimiter", "AUDelay"])

        // Reorder chain
        await state.moveAudioUnits(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(state.audioUnitSlots.map(\.descriptor.name), ["AUDelay", "AUPeakLimiter"])

        // Wet/Dry & individual bypass
        let firstID = state.audioUnitSlots[0].id
        await state.setAudioUnitWetPercent(id: firstID, percent: 45)
        XCTAssertEqual(state.audioUnitSlots[0].wetPercent, 45, accuracy: 0.01)
        await state.toggleAudioUnitBypass(id: firstID)
        XCTAssertTrue(state.audioUnitSlots[0].isBypassed)

        // Master bypass & failure isolation -> Retry -> Remove
        state.setAudioUnitMasterBypass(true)
        XCTAssertTrue(state.audioUnitMasterBypass)
        XCTAssertFalse(state.playbackEngine.audioUnitHost.isEffectivelyActive)
        state.setAudioUnitMasterBypass(false)

        let secondID = state.audioUnitSlots[1].id
        state.playbackEngine.audioUnitHost.simulatedRenderFailureBySlotID[secondID] = "Simulated crash"
        var bufL = [Float](repeating: 0.1, count: 64)
        var bufR = [Float](repeating: 0.1, count: 64)
        bufL.withUnsafeMutableBufferPointer { l in
            bufR.withUnsafeMutableBufferPointer { r in
                state.playbackEngine.audioUnitHost.processStereoInPlace(left: l.baseAddress!, right: r.baseAddress!, frameCount: 64, sampleRate: 44_100)
            }
        }
        await eventually { state.audioUnitSlots[1].status.isFailed }
        XCTAssertTrue(state.audioUnitSlots[1].status.isFailed)
        XCTAssertTrue(state.audioUnitSlots[1].isBypassed)

        // Launch restore must keep failed plugin safely bypassed
        await state.syncAudioUnitsFromPreferences(isLaunchRestore: true)
        XCTAssertTrue(state.audioUnitSlots[1].isBypassed)

        // Retry recovers cleanly
        await state.retryAudioUnit(id: secondID)
        XCTAssertFalse(state.audioUnitSlots[1].status.isFailed)
        XCTAssertFalse(state.audioUnitSlots[1].isBypassed)

        await state.removeAudioUnit(id: firstID)
        XCTAssertEqual(state.audioUnitSlots.count, 1)
    }

    // MARK: - C2: Per-Device & Per-Genre Auto-EQ Routing Preserves Manual Preset

    func testC2AutoEQRoutingNeverOverwritesManualPresetAndKeepsHeadphoneCorrectionDistinct() async throws {
        let dir = try makeIsolatedDir(prefix: "Wave3-C2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        state.hasStudioPassEntitlement = false

        // Configure custom presets if needed and set preserved manual fallback
        let warm = EQPreset(id: "warm-test", name: "Warm Jazz", preampDb: 0, graphicGainsDb: [2, 1, 0, 0, 0, 0, 0, 0, 0, 0], isBuiltIn: false)
        let ref = EQPreset(id: "ref-test", name: "Studio Reference", preampDb: 0, graphicGainsDb: Array(repeating: 0, count: 10), isBuiltIn: false)
        let manualCustom = EQPreset(id: "manual-keep", name: "My Manual Curve", preampDb: -1, graphicGainsDb: [0, 0, 1, 0, 0, 0, 0, 0, 1, 2], isBuiltIn: false)
        state.saveEQPreset(warm)
        state.saveEQPreset(ref)
        state.saveEQPreset(manualCustom)
        state.setManualFallbackEQ(presetID: manualCustom.id, enabled: true)

        // Set a distinct Headphone Correction profile
        if let firstHP = state.headphoneProfiles.first {
            state.preferences.activeHeadphoneProfileID = firstHP.id
            state.playbackEngine.equalizer.headphoneProfile = firstHP
        }

        // Configure Priority 2 Genre rules
        state.addGenreEQRule(genreName: "Jazz", presetID: warm.id)
        state.addGenreEQRule(genreName: "Classical", presetID: ref.id)

        // Simulate device deferring to genre
        let usbDAC = AudioDeviceInfo(deviceID: 101, uid: "usb-dac-uid", name: "USB DAC", transportType: .usb, nominalSampleRate: 96_000, supportedSampleRates: [44_100, 96_000], supportsHogMode: true, isDefault: true)
        state.activeOutputDevice = usbDAC
        state.setDeviceEQRule(deviceUID: usbDAC.uid, deviceName: usbDAC.name, action: .deferToGenre)

        // Multi-genre track [Classical, Jazz]: Jazz is first in rule order so Jazz wins!
        state.currentTrack = Track(filePath: "/Music/multi.flac", format: .flac, title: "Crossroads", genres: ["Classical", "Jazz"])
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, warm.id)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Genre · Jazz · Warm Jazz")
        // Manual preset MUST stay untouched!
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, manualCustom.id)
        XCTAssertTrue(state.preferences.autoEQRouting.manualFallbackEQEnabled)

        // Reorder genre rules so Classical comes first
        state.moveGenreEQRules(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, ref.id)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Genre · Classical · Studio Reference")

        // Unmatched genre track -> reverts automatically to preserved Manual preset
        state.currentTrack = Track(filePath: "/Music/ambient.flac", format: .flac, title: "Drift", genres: ["Ambient"])
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, manualCustom.id)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Manual · My Manual Curve")

        // Priority 1 explicit Device rule overrides Genre & Manual without touching manual preset or Headphone Correction
        state.currentTrack = Track(filePath: "/Music/jazz.flac", format: .flac, title: "Blue", genres: ["Jazz"])
        state.setDeviceEQRule(deviceUID: usbDAC.uid, deviceName: usbDAC.name, action: .usePreset(ref.id))
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, ref.id)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Device · USB DAC · Studio Reference")
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, manualCustom.id)
        XCTAssertNotNil(state.playbackEngine.equalizer.headphoneProfile)

        // Round 2/3 regression: main Equalizer toggle responds immediately AND never mutates saved device rules (M4)!
        state.setDeviceEQRule(deviceUID: usbDAC.uid, deviceName: usbDAC.name, action: .disableEQ)
        XCTAssertFalse(state.activeAutoEQRoute.effectiveEQEnabled)
        state.setEqualizerMasterEnabled(true)
        let savedRule = state.preferences.autoEQRouting.deviceRules.first(where: { $0.deviceUID == usbDAC.uid })
        XCTAssertEqual(savedRule?.action, .disableEQ, "Master EQ toggle must NEVER overwrite a saved device rule")

        state.setDeviceEQRule(deviceUID: usbDAC.uid, deviceName: usbDAC.name, action: .usePreset(ref.id))
        state.setEqualizerMasterEnabled(false)
        XCTAssertFalse(state.activeAutoEQRoute.effectiveEQEnabled)
        XCTAssertFalse(state.playbackEngine.equalizer.isEnabled)
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, manualCustom.id)
        state.setEqualizerMasterEnabled(true)
        XCTAssertTrue(state.activeAutoEQRoute.effectiveEQEnabled)
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, ref.id)

        // H2 regression: ISOLATED single-property transitions (Exclusive ON -> Pause -> Resume -> Exclusive OFF -> DoP ON -> DoP OFF)
        // Enable bit-perfect on the DAC first while Exclusive & DoP are OFF
        state.playbackEngine.configureProtectedOutputForTesting(
            device: usbDAC,
            bitPerfectEnabled: true,
            isExclusiveModeActive: false,
            isDoPActive: false
        )
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Device · USB DAC · Studio Reference")
        XCTAssertTrue(state.activeAutoEQRoute.effectiveEQEnabled)

        // Isolated Exclusive ON
        state.playbackEngine.setExclusiveModeForTesting(true)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Bypassed · Exclusive Output")
        XCTAssertFalse(state.activeAutoEQRoute.effectiveEQEnabled)
        XCTAssertFalse(state.playbackEngine.equalizer.isEnabled)
        XCTAssertFalse(state.playbackEngine.audioUnitHost.isEffectivelyActive)

        // Pause and Resume while Exclusive ON must keep protected bypass active!
        state.playbackEngine.setStatusForTesting(.paused)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Bypassed · Exclusive Output")
        XCTAssertFalse(state.playbackEngine.equalizer.isEnabled)
        state.playbackEngine.setStatusForTesting(.playing)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Bypassed · Exclusive Output")
        XCTAssertFalse(state.playbackEngine.equalizer.isEnabled)

        // Isolated Exclusive OFF immediately restores Device rule!
        state.playbackEngine.setExclusiveModeForTesting(false)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Device · USB DAC · Studio Reference")
        XCTAssertTrue(state.activeAutoEQRoute.effectiveEQEnabled)
        XCTAssertTrue(state.playbackEngine.equalizer.isEnabled)

        // Isolated DoP ON immediately engages DSD/DoP bypass!
        state.playbackEngine.setDoPActiveForTesting(true)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Bypassed · DSD")
        XCTAssertFalse(state.activeAutoEQRoute.effectiveEQEnabled)
        XCTAssertFalse(state.playbackEngine.equalizer.isEnabled)

        // Isolated DoP OFF immediately restores Device rule!
        state.playbackEngine.setDoPActiveForTesting(false)
        XCTAssertEqual(state.activeAutoEQRoute.pillText, "Device · USB DAC · Studio Reference")
        XCTAssertTrue(state.activeAutoEQRoute.effectiveEQEnabled)

        // Round 2 regression: applyPreferencesToEngines respects device-specific Headphone Correction override!
        if state.headphoneProfiles.count >= 2 {
            let globalHP = state.headphoneProfiles[0]
            let deviceHP = state.headphoneProfiles[1]
            state.preferences.activeHeadphoneProfileID = globalHP.id
            var devSettings = PerDeviceAudioSettings(deviceUID: usbDAC.uid)
            devSettings.preferredHeadphoneProfileID = deviceHP.id
            state.preferences.perDeviceAudioSettings[usbDAC.uid] = devSettings
            await state.applyPreferencesToEngines()
            XCTAssertEqual(state.playbackEngine.equalizer.headphoneProfile?.id, deviceHP.id)
        }
    }

    // MARK: - C3: Raw Tag Inspector AppState Round-Trip & Undo

    /// Writing a big file on a network drive takes seconds. The row of before was saved afterwards, without the new heart.
    func testAHeartGivenWhileARawTagIsWrittenStays() async throws {
        let dir = try makeIsolatedDir(prefix: "RawTagHeart")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        let url = dir.appendingPathComponent("heart.flac")
        try makeTestFLAC(at: url)
        let song = Track(filePath: url.path, format: .flac, title: "Midnight Waltz")
        try await state.database.upsertTracks([song])
        await state.reloadTracksFromDatabase()
        state.preferences.tagWritePolicy = .canWriteTags
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.onBeforeSavingTagsForTesting = nil
            await state?.setTrackLoved(trackID: song.id, isLoved: true)
            await state?.setTrackRating(trackID: song.id, rating: 80)
        }
        _ = try await state.applyRawTagChanges(for: song, changes: [
            RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Midnight Waltz", afterValue: "New")
        ])
        XCTAssertNil(state.onBeforeSavingTagsForTesting, "the file was written")
        let written = try await state.database.fetchTracks(ids: [song.id]).first
        XCTAssertEqual(written?.title, "New")
        XCTAssertEqual(written?.isLoved, true)
        XCTAssertEqual(written?.rating, 80)
        XCTAssertEqual(state.tracksByID[song.id]?.isLoved, true)

        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        let undone = try await state.database.fetchTracks(ids: [song.id]).first
        XCTAssertEqual(undone?.title, "Midnight Waltz")
        XCTAssertEqual(undone?.isLoved, true)
        XCTAssertEqual(undone?.rating, 80)
    }

    func testC3RawTagInspectorReadOnlySafeWriteAndUndo() async throws {
        let dir = try makeIsolatedDir(prefix: "Wave3-C3")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        state.hasStudioPassEntitlement = false

        let flacURL = dir.appendingPathComponent("session.flac")
        try makeTestFLAC(at: flacURL)
        let originalSHA = SHA256.hash(data: try Data(contentsOf: flacURL)).map { String(format: "%02x", $0) }.joined()

        var track = Track(filePath: flacURL.path, format: .flac, title: "Midnight Waltz", artists: ["Miles Davis", "Bill Evans"], rating: 80, playCount: 7, isLoved: true)
        track.isSkippedInAutomation = true
        track.resumePositionSeconds = 95.0
        // H4 regression: real differing library-only comment, lyrics, artworkHash, individual customFields
        // (including deliberately deleted DISK_CUSTOM absent from customFields!), and cached contentSHA256!
        track.comment = "Library-Only Archival Liner Note"
        track.lyricsPlain = "Library-Only Custom Lyrics Line"
        track.hasLyricsFlag = true
        track.artworkHash = "custom-db-cover-hash-999"
        track.hasFrontCover = true
        track.customFields["ARCHIVIST_NOTE"] = ["First Japanese Pressing"]
        XCTAssertNil(track.customFields["DISK_CUSTOM"], "Simulate library-only deletion of on-disk custom field DISK_CUSTOM")
        track.contentSHA256 = "stale-pre-write-sha256-hash"
        track.userEditedFields = ["comment", "lyrics", "artwork", "customTags"]
        track.hasLegacyMetadataGuard = true
        try await state.database.upsertTracks([track])
        await state.reloadTracksFromDatabase()

        // Read-Only default rejects raw write
        state.preferences.tagWritePolicy = .neverModifyFiles
        let roReport = await state.inspectRawTags(for: track)
        XCTAssertFalse(roReport.canEditInSafeMode)
        XCTAssertEqual(roReport.frames.filter { $0.frameIdentifier == "ARTIST" }.count, 2)

        do {
            _ = try await state.applyRawTagChanges(for: track, changes: [
                RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Midnight Waltz", afterValue: "Should Fail")
            ])
            XCTFail("Read-Only mode must reject raw tag writes")
        } catch {
            // Expected
        }

        // Enable Safe Tag Writing -> write TITLE AND add REPLAYGAIN_TRACK_GAIN; unrelated library-only overrides + customFields MUST survive!
        state.preferences.tagWritePolicy = .canWriteTags
        // H5 regression: mismatched reviewed filePath must abort BEFORE touching disk!
        do {
            _ = try await state.applyRawTagChanges(
                for: track,
                changes: [RawTagStagedChange(kind: .add, frameIdentifier: "REPLAYGAIN_TRACK_GAIN", occurrenceIndex: 1, beforeValue: nil, afterValue: "-4.20 dB")],
                expectedFilePath: dir.appendingPathComponent("old-relocated-location.flac").path
            )
            XCTFail("Stale inspected filePath must reject raw tag commit")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("location changed"))
        }

        let updatedReport = try await state.applyRawTagChanges(for: track, changes: [
            RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Midnight Waltz", afterValue: "Midnight Waltz (Alt Take)"),
            RawTagStagedChange(kind: .add, frameIdentifier: "REPLAYGAIN_TRACK_GAIN", occurrenceIndex: 1, beforeValue: nil, afterValue: "-4.20 dB")
        ])
        XCTAssertEqual(updatedReport.frames.first(where: { $0.frameIdentifier == "TITLE" })?.rawValue, "Midnight Waltz (Alt Take)")
        let afterWriteTrack = try XCTUnwrap(state.tracksByID[track.id])
        XCTAssertEqual(afterWriteTrack.title, "Midnight Waltz (Alt Take)")
        XCTAssertEqual(afterWriteTrack.rating, 80)
        XCTAssertEqual(afterWriteTrack.playCount, 7)
        XCTAssertTrue(afterWriteTrack.isLoved)
        XCTAssertTrue(afterWriteTrack.isSkippedInAutomation)
        XCTAssertEqual(afterWriteTrack.resumePositionSeconds, 95.0)
        // H4: Unrelated library-only overrides AND individual customFields MUST survive ReplayGain raw addition, and stale SHA MUST clear!
        XCTAssertEqual(afterWriteTrack.comment, "Library-Only Archival Liner Note")
        XCTAssertEqual(afterWriteTrack.lyricsPlain, "Library-Only Custom Lyrics Line")
        XCTAssertEqual(afterWriteTrack.artworkHash, "custom-db-cover-hash-999")
        XCTAssertTrue(afterWriteTrack.hasFrontCover)
        XCTAssertEqual(afterWriteTrack.customFields["ARCHIVIST_NOTE"], ["First Japanese Pressing"], "Adding REPLAYGAIN_TRACK_GAIN must NEVER wipe unrelated library-only custom fields")
        XCTAssertNil(afterWriteTrack.customFields["DISK_CUSTOM"], "Adding REPLAYGAIN_TRACK_GAIN must NEVER resurrect a custom field deleted in Library Only mode")
        XCTAssertNil(afterWriteTrack.contentSHA256, "Whole-file contentSHA256 must be invalidated after disk bytes change")
        XCTAssertEqual(afterWriteTrack.userEditedFields, ["comment", "lyrics", "artwork", "customTags"])
        XCTAssertTrue(afterWriteTrack.hasLegacyMetadataGuard)

        // Undo via recorded rollback transaction restores original bytes AND preserves all library-only overrides & customFields!
        let tx = try XCTUnwrap(state.tagTransactions.first)
        let undone = await state.restoreTagTransaction(tx)
        XCTAssertTrue(undone)
        let restoredSHA = SHA256.hash(data: try Data(contentsOf: flacURL)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(restoredSHA, originalSHA)
        let afterUndoTrack = try XCTUnwrap(state.tracksByID[track.id])
        XCTAssertEqual(afterUndoTrack.rating, 80)
        XCTAssertEqual(afterUndoTrack.playCount, 7)
        XCTAssertTrue(afterUndoTrack.isSkippedInAutomation)
        XCTAssertEqual(afterUndoTrack.resumePositionSeconds, 95.0)
        XCTAssertEqual(afterUndoTrack.comment, "Library-Only Archival Liner Note")
        XCTAssertEqual(afterUndoTrack.lyricsPlain, "Library-Only Custom Lyrics Line")
        XCTAssertEqual(afterUndoTrack.artworkHash, "custom-db-cover-hash-999")
        XCTAssertEqual(afterUndoTrack.customFields["ARCHIVIST_NOTE"], ["First Japanese Pressing"])
        XCTAssertNil(afterUndoTrack.customFields["DISK_CUSTOM"], "Undo must ALSO keep library-only deleted custom field deleted")
        XCTAssertNil(afterUndoTrack.contentSHA256)

        // H5 regression: if a track was deleted from SQLite while its file still exists on disk,
        // `applyRawTagChanges` must reject immediately BEFORE mutating disk or resurrecting the row!
        try await state.database.deleteTracks(ids: [track.id])
        let preDeleteSHA = SHA256.hash(data: try Data(contentsOf: flacURL)).map { String(format: "%02x", $0) }.joined()
        do {
            _ = try await state.applyRawTagChanges(
                for: afterUndoTrack,
                changes: [RawTagStagedChange(kind: .add, frameIdentifier: "REPLAYGAIN_TRACK_GAIN", occurrenceIndex: 1, beforeValue: nil, afterValue: "-2.00 dB")]
            )
            XCTFail("Missing SQLite track row must abort raw tag commit before touching disk")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no longer exists"))
        }
        let postRejectedSHA = SHA256.hash(data: try Data(contentsOf: flacURL)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(postRejectedSHA, preDeleteSHA, "Rejected deleted-row raw tag write must leave audio file bytes untouched")
        let resurrected = try await state.database.fetchTracks(ids: [track.id])
        XCTAssertTrue(resurrected.isEmpty, "Rejected deleted-row raw tag write must NEVER resurrect the deleted SQLite row")
    }

    // MARK: - C4: Multi-Library Switching, Isolation, Active Playback Guard, Duplicate & Rollback

    func testC4MultiLibraryIsolationActivePlaybackGuardDuplicateAndRollback() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)
        state.hasStudioPassEntitlement = false

        // Populate Library A (Main) with distinct track, playlist, bookmark, and app-wide preference
        let trackA = Track(filePath: rootDir.appendingPathComponent("audio-a.flac").path, format: .flac, title: "Library A Track", artists: ["Artist A"], rating: 100)
        try await state.database.upsertTracks([trackA])
        await state.createManualPlaylist(name: "Main Playlist A", trackIDs: [trackA.id])
        try await state.database.upsertBookmark(TrackBookmark(trackID: trackA.id, trackPath: trackA.filePath, positionSeconds: 42, name: "Bookmark A"))
        await state.reloadTracksFromDatabase()
        await state.reloadBookmarksCaches()

        // App-wide setting: add a Genre EQ rule & theme preset
        state.preferences.themePreset = .braunGraphite
        state.addGenreEQRule(genreName: "Jazz", presetID: "flat")
        state.savePreferences()

        // Create Library B
        let libB = try state.createNewLibrary(name: "Studio Archive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.libraryCatalogFileURL.path))

        // Active playback guard: must NOT interrupt active playback without explicit stopActivePlayback: true
        state.currentTrack = trackA
        state.playbackStatus = .playing
        let deferred = await state.switchLibrary(to: libB, stopActivePlayback: false)
        XCTAssertFalse(deferred.succeeded)
        XCTAssertEqual(state.playbackStatus, .playing, "Active playback must never be stopped unprompted")
        XCTAssertEqual(state.pendingLibrarySwitchPrecheck?.isPlaybackActive, true)

        // Confirm stop playback and switch to Library B
        let switchedToB = await state.switchLibrary(to: libB, stopActivePlayback: true)
        XCTAssertTrue(switchedToB.succeeded)
        XCTAssertEqual(state.playbackStatus, .stopped)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Studio Archive")

        // Verify strict catalog isolation (zero Library A tracks, playlists, or bookmarks in Library B!)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertTrue(state.manualPlaylists.isEmpty)
        XCTAssertTrue(state.allBookmarks.isEmpty)

        // Verify app-wide settings persisted across libraries!
        XCTAssertEqual(state.preferences.themePreset, .braunGraphite)
        XCTAssertEqual(state.preferences.autoEQRouting.genreRules.first?.genreName, "Jazz")

        // Add distinct track in Library B
        let trackB = Track(filePath: rootDir.appendingPathComponent("audio-b.flac").path, format: .flac, title: "Archive Track B", artists: ["Artist B"])
        try await state.database.upsertTracks([trackB])
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.allTracks.count, 1)

        // Test Duplicate Library (catalog only; does not copy audio files)
        let mainEntry = try XCTUnwrap(state.libraryCatalog.first(where: { $0.name == "Main Library" }))
        let duplicated = try await state.duplicateLibrary(entry: mainEntry, newName: "Main Copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: duplicated.databaseFileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: duplicated.directoryPath).appendingPathComponent("audio-a.flac").path))

        // Test Rollback Recovery when destination library fails to open — H7 atomic check!
        // Populate queue & selection in Library B first and verify ALL of it survives an aborted switch untouched!
        state.queueManager.replaceQueue([trackB.id], startAt: 0, tracksByID: [trackB.id: trackB], preserveOrder: true)
        state.queueTrackIDs = [trackB.id]
        state.queueCurrentIndex = 0
        state.selectedTrackIDs = [trackB.id]
        let secondaryBeforeFail = state.makeSecondaryBrowserState()
        let brokenEntry = try state.createNewLibrary(name: "Broken Library")
        state.libraryOpenValidatorOverride = { url in
            if url.path == URL(fileURLWithPath: brokenEntry.directoryPath).standardizedFileURL.path {
                throw SonoKeepError.databaseError("Simulated corrupt database header")
            }
        }
        let failedOutcome = await state.switchLibrary(to: brokenEntry)
        XCTAssertFalse(failedOutcome.succeeded)
        XCTAssertTrue(failedOutcome.rolledBackToPrevious)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Studio Archive")
        XCTAssertEqual(state.allTracks.first?.title, "Archive Track B")
        XCTAssertEqual(state.queueManager.queue, [trackB.id], "Atomic rollback must keep PlayQueueManager intact")
        XCTAssertEqual(state.selectedTrackIDs, [trackB.id], "Atomic rollback must keep selection intact")
        XCTAssertEqual(secondaryBeforeFail.activeLibraryDirectory.standardizedFileURL.path, URL(fileURLWithPath: libB.directoryPath).standardizedFileURL.path)
        XCTAssertNotNil(state.librarySwitchRecoveryError)
        state.libraryOpenValidatorOverride = nil

        // Switch back to Main Library and confirm Library A data + isolated session (selection/queue/Auto-DJ) are intact!
        let backToMain = await state.switchLibrary(to: mainEntry)
        XCTAssertTrue(backToMain.succeeded)
        XCTAssertEqual(state.allTracks.map(\.title), ["Library A Track"])
        XCTAssertEqual(state.manualPlaylists.map(\.name), ["Main Playlist A"])
        XCTAssertEqual(state.allBookmarks.map(\.name), ["Bookmark A"])

        // M6 regression: missing destination library.sqlite MUST be rejected on BOTH switch AND backup (never silently created empty!)
        let emptyDir = try makeIsolatedDir(prefix: "Wave3-MissingDB")
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        let phantomEntry = LibraryCatalogEntry(name: "Phantom", directoryPath: emptyDir.path)
        let phantomPrecheck = state.precheckLibrarySwitch(to: phantomEntry)
        XCTAssertNotNil(phantomPrecheck.validationError)
        let phantomOutcome = await state.switchLibrary(to: phantomEntry)
        XCTAssertFalse(phantomOutcome.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: phantomEntry.databaseFileURL.path), "Switch must NEVER silently create library.sqlite")
        let backupDest = emptyDir.appendingPathComponent("should-not-create.sqlite")
        do {
            try await state.backupLibrary(entry: phantomEntry, to: backupDest)
            XCTFail("Backing up a library with missing library.sqlite must fail")
        } catch {
            // Expected
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: phantomEntry.databaseFileURL.path), "Backup must NEVER silently create library.sqlite")

        // H6 regression: production device sync operation APIs block switching cleanly + secondary window UndoManager is cleared on switch!
        state.beginDeviceSyncOperation()
        XCTAssertTrue(state.isSyncingDevices)
        XCTAssertTrue(state.precheckLibrarySwitch(to: libB).activeOperations.contains("Device sync in progress"))
        state.endDeviceSyncOperation()
        XCTAssertFalse(state.isSyncingDevices)

        state.setCompanionSyncActive(true)
        XCTAssertTrue(state.isSyncingDevices)
        XCTAssertTrue(state.precheckLibrarySwitch(to: libB).activeOperations.contains("Device sync in progress"))
        state.setCompanionSyncActive(false)
        XCTAssertFalse(state.isSyncingDevices)

        // M1 + H6 + H7 + H9 regression: Auto-DJ / weighted mixes + PlayQueueManager queue restore + secondary window drafts/DB/Undo + companion sync teardown!
        let mixA = WeightedMixPreset(name: "Library A Mix", sources: [])
        state.preferences.weightedMixPresets = [mixA]
        state.selectedTrackIDs = [trackA.id]
        state.queueManager.replaceQueue([trackA.id], startAt: 0, tracksByID: [trackA.id: trackA], preserveOrder: true)
        state.queueTrackIDs = [trackA.id]
        state.queueCurrentIndex = 0
        state.savePreferences()

        // H6: Instantiate retained iPhone sync controller for Library A DB & verify switch tears it down cleanly!
        let prevMainDB = state.database
        _ = state.iPhoneSyncController
        XCTAssertTrue(state.hasRetainedIPhoneSyncController(for: prevMainDB))

        let secondary = state.makeSecondaryBrowserState()
        // Secondary-window dirty draft MUST block unconfirmed library switch!
        secondary.hasUnsavedWorkbenchDrafts = true
        XCTAssertTrue(state.precheckLibrarySwitch(to: libB).hasUnsavedEdits, "Secondary window unsaved drafts must be detected by precheck")
        let blockedBySecondaryDraft = await state.switchLibrary(to: libB, discardUnsavedEdits: false)
        XCTAssertFalse(blockedBySecondaryDraft.succeeded)
        secondary.hasUnsavedWorkbenchDrafts = false

        // H7: Mutually exclusive writes, rating/loved edits, device syncs & concurrent switch rejection while `isSwitchingLibrary == true`
        state.isSwitchingLibrary = true
        XCTAssertFalse(state.beginWriteOperation(), "Writes must be refused while a library switch is in progress")
        XCTAssertFalse(state.beginDeviceSyncOperation(), "Device syncs must be refused while a library switch is in progress")
        state.setCompanionSyncActive(true)
        XCTAssertFalse(state.isSyncingDevices, "Companion sync activation must be ignored while switching libraries")
        await state.setTracksRating(trackIDs: [trackA.id], rating: 20)
        XCTAssertEqual(state.tracksByID[trackA.id]?.rating, 100, "Rating edits must be blocked during a library switch")
        let persistedRating = try await state.database.fetchTracks(ids: [trackA.id]).first?.rating
        XCTAssertEqual(persistedRating, 100, "SQLite rating must remain untouched during a library switch")
        await state.setTracksLoved(trackIDs: [trackA.id], isLoved: true)
        XCTAssertEqual(state.tracksByID[trackA.id]?.isLoved, false, "Loved edits must be blocked during a library switch")
        let overlappingSwitch = await state.switchLibrary(to: libB)
        XCTAssertFalse(overlappingSwitch.succeeded)
        state.isSwitchingLibrary = false

        let secondaryUndo = UndoManager()
        secondary.undoManager = secondaryUndo
        secondaryUndo.registerUndo(withTarget: secondary) { _ in }
        XCTAssertTrue(secondaryUndo.canUndo)
        XCTAssertEqual(secondary.activeLibraryDirectory.standardizedFileURL.path, state.activeLibraryDirectory.standardizedFileURL.path)

        let toBAgain = await state.switchLibrary(to: libB)
        XCTAssertTrue(toBAgain.succeeded)
        XCTAssertFalse(state.hasRetainedIPhoneSyncController(for: prevMainDB), "Previous library iPhone sync server must be torn down before closing DB")
        XCTAssertFalse(state.preferences.weightedMixPresets.contains(where: { $0.id == mixA.id }), "Library A weighted mixes must not leak into Library B")
        XCTAssertEqual(secondary.activeLibraryDirectory.standardizedFileURL.path, URL(fileURLWithPath: libB.directoryPath).standardizedFileURL.path)
        XCTAssertFalse(secondaryUndo.canUndo, "Secondary window UndoManager must be invalidated on library switch")
        // M1: Library B's PlayQueueManager must be genuinely repopulated (not empty!)
        XCTAssertEqual(state.queueManager.queue, [trackB.id], "Switching back to Library B must repopulate PlayQueueManager")
        XCTAssertEqual(state.queueManager.currentIndex, 0)

        // Switching back to Library A genuinely restores Library A's PlayQueueManager, selection, & weighted mix!
        let toAAgain = await state.switchLibrary(to: mainEntry)
        XCTAssertTrue(toAAgain.succeeded)
        XCTAssertTrue(state.selectedTrackIDs.contains(trackA.id))
        XCTAssertTrue(state.preferences.weightedMixPresets.contains(where: { $0.id == mixA.id }))
        XCTAssertEqual(state.queueManager.queue, [trackA.id])
        XCTAssertEqual(state.queueManager.currentIndex, 0)
    }

    func testC4CompanionSyncMutationPushDrainsBeforeClosingPreviousDatabaseAndNeverLeaksIntoDestination() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-SyncDrain")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)

        var trackA = Track(
            filePath: rootDir.appendingPathComponent("sync-a.flac").path,
            format: .flac,
            title: "Library A Track",
            artists: ["Artist A"],
            rating: 100
        )
        trackA.ratingUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try await state.database.upsertTracks([trackA])
        await state.reloadTracksFromDatabase()

        let mainEntry = try XCTUnwrap(state.libraryCatalog.first(where: { $0.name == "Main Library" }))
        let libB = try state.createNewLibrary(name: "Studio Archive")
        let switchedSetup = await state.switchLibrary(to: libB)
        XCTAssertTrue(switchedSetup.succeeded)
        let trackB = Track(
            filePath: rootDir.appendingPathComponent("sync-b.flac").path,
            format: .flac,
            title: "Archive Track B",
            artists: ["Artist B"],
            rating: 40
        )
        try await state.database.upsertTracks([trackB])
        await state.reloadTracksFromDatabase()

        let backToMain = await state.switchLibrary(to: mainEntry)
        XCTAssertTrue(backToMain.succeeded)

        let dbA = state.database
        let controllerA = state.iPhoneSyncController
        let serverA = controllerA.server
        let gate = Wave3AsyncTestGate()
        await serverA.setBeforeMutationPushCommitHookForTesting {
            await gate.signalEntered()
            await gate.waitForRelease()
        }

        let pushMsg = SyncMutationPushMessage(
            originDeviceID: "iphone-peer-drain",
            ratingUpdates: [
                SyncRatingUpdate(
                    trackID: trackA.id,
                    rating: 60,
                    updatedAt: Date(timeIntervalSince1970: 2_000),
                    originDeviceID: "iphone-peer-drain"
                )
            ]
        )

        var inFlightPushTask: Task<SyncMutationAckMessage, Error>?
        state.onBeforeSwitchTeardownForTesting = {
            inFlightPushTask = Task {
                try await serverA.handleMutationPush(pushMsg, fromPeerID: "iphone-peer-drain")
            }
            await gate.waitForEntered()
        }

        let switchTask = Task {
            await state.switchLibrary(to: libB)
        }

        // Wait until `handleMutationPush` is suspended mid-flight inside `withTrackedSyncActivity`
        // and `switchLibrary` is parked inside `teardownIPhoneSyncServer` -> `serverA.stop()`.
        await gate.waitForEntered()
        try? await Task.sleep(for: .milliseconds(60))

        XCTAssertTrue(state.isSwitchingLibrary, "Library switch must remain parked until in-flight sync RPC drains")
        XCTAssertEqual(state.activeLibraryEntry?.name, "Main Library", "Active library must NOT swap before sync RPC finishes")
        let midFlightDBRow = try await dbA.fetchTracks(ids: [trackA.id]).first
        XCTAssertEqual(midFlightDBRow?.rating, 100, "Outgoing Library A SQLite DB must still be open while RPC is draining")

        // H6b: Accessing `iPhoneSyncController` mid-teardown MUST return the retiring controller (never recreate a new one!)
        // and every startup/pairing path on it must stay inert!
        let midTeardownController = state.iPhoneSyncController
        XCTAssertTrue(midTeardownController === controllerA, "Must NEVER recreate a replacement controller during teardown")
        XCTAssertFalse(state.hasRetainedIPhoneSyncController(for: dbA))
        await midTeardownController.startServerIfNeeded(advertiseBonjour: false)
        await midTeardownController.startAutomaticallyIfPaired()
        await midTeardownController.startPairingSession()
        XCTAssertFalse(midTeardownController.isServerRunning, "Retiring controller must refuse restart mid-teardown")
        XCTAssertNil(midTeardownController.activePairingSession, "Retiring controller must refuse pairing mid-teardown")

        // Any NEW RPC arriving during shutdown drain must be rejected cleanly with a retryable error.
        do {
            _ = try await serverA.handleMutationPush(
                SyncMutationPushMessage(originDeviceID: "iphone-peer-drain"),
                fromPeerID: "iphone-peer-drain"
            )
            XCTFail("New RPC arriving during companion sync shutdown must be rejected")
        } catch {
            // Expected retryable shutdown rejection
        }

        // Release the suspended RPC and verify it commits cleanly against still-open `dbA`, then switch finishes into Library B!
        await gate.release()
        let ack = try await XCTUnwrap(inFlightPushTask).value
        XCTAssertEqual(ack.appliedCount, 1)

        let switchOutcome = await switchTask.value
        state.onBeforeSwitchTeardownForTesting = nil
        XCTAssertTrue(switchOutcome.succeeded)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Studio Archive")

        // Give any stale detached callbacks a window to fire and confirm ZERO Library A leaks into Library B!
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(state.allTracks.map(\.title), ["Archive Track B"])
        XCTAssertNil(state.tracksByID[trackA.id], "Library A track must NEVER leak into Library B")
        XCTAssertEqual(state.tracksByID[trackB.id]?.rating, 40)
        XCTAssertFalse(state.isSyncingDevices)
        XCTAssertFalse(state.hasRetainedIPhoneSyncController(for: dbA))

        // Post-teardown startup/pairing/RPC attempts on retired `controllerA`/`serverA` must stay rejected!
        await controllerA.startServerIfNeeded(advertiseBonjour: false)
        await controllerA.startPairingSession()
        XCTAssertFalse(controllerA.isServerRunning, "Retired controller must NEVER restart after library switch")
        XCTAssertNil(controllerA.activePairingSession)
        do {
            _ = try await serverA.handleMutationPush(
                SyncMutationPushMessage(originDeviceID: "iphone-peer-drain"),
                fromPeerID: "iphone-peer-drain"
            )
            XCTFail("Post-teardown RPC against stopped serverA must remain rejected")
        } catch {
            // Expected
        }

        // Reopen Main Library and confirm the drained mutation genuinely persisted in Library A before `dbA` closed!
        let verifyMain = await state.switchLibrary(to: mainEntry)
        XCTAssertTrue(verifyMain.succeeded)
        XCTAssertEqual(state.tracksByID[trackA.id]?.rating, 60, "Drained companion sync mutation must be persisted in Library A")
    }

    func testC4FileOrganizationWriteExclusionAndSwitchIsolation() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-Organize")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)
        state.preferences.tagWritePolicy = .canWriteTags

        let srcURL = rootDir.appendingPathComponent("raw-track.flac")
        let dstURL = rootDir.appendingPathComponent("Organized/raw-track.flac")
        try makeTestFLAC(at: srcURL)

        let trackA = Track(filePath: srcURL.path, format: .flac, title: "Organize Track A", artists: ["Artist A"])
        try await state.database.upsertTracks([trackA])
        await state.reloadTracksFromDatabase()

        let libB = try state.createNewLibrary(name: "Destination Archive")
        let move = FileMoveRecord(trackID: trackA.id, sourcePath: srcURL.path, destinationPath: dstURL.path)

        // H7: Must refuse organizing files while a library switch is already in progress.
        state.isSwitchingLibrary = true
        do {
            _ = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
            XCTFail("File organization must reject while a library switch is in progress")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("library switch"))
        }
        state.isSwitchingLibrary = false
        XCTAssertTrue(state.tagTransactions.isEmpty)

        // H7: While detached file moves are executing, write token MUST be held and block library switches!
        let moveStarted = DispatchSemaphore(value: 0)
        let allowMoveFinish = DispatchSemaphore(value: 0)
        let organizeTask = Task {
            try await state.executeFileOrganization(
                moves: [move],
                removeEmptySourceDirs: false,
                moveExecutor: { moves, removeEmpty, policy in
                    moveStarted.signal()
                    allowMoveFinish.wait()
                    return try FileOrganizer.executeMoves(
                        moves,
                        createDirectories: true,
                        removeEmptySourceDirs: removeEmpty,
                        policy: policy
                    )
                }
            )
        }

        // Wait on a GCD background queue so MainActor stays responsive with zero Swift 6 async-wait warnings.
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                moveStarted.wait()
                cont.resume()
            }
        }

        XCTAssertEqual(state.activeWriteOperationCount, 1, "File organization must hold write token while moves run")
        XCTAssertTrue(state.precheckLibrarySwitch(to: libB).activeOperations.contains("Tag write operation in progress"))
        let blockedSwitch = await state.switchLibrary(to: libB)
        XCTAssertFalse(blockedSwitch.succeeded, "Library switch must be blocked while file organization is moving files")

        allowMoveFinish.signal()
        let movedCount = try await organizeTask.value
        XCTAssertEqual(movedCount, 1)
        XCTAssertEqual(state.activeWriteOperationCount, 0)
        XCTAssertEqual(state.tracksByID[trackA.id]?.filePath, dstURL.path)
        XCTAssertEqual(state.tagTransactions.count, 1)

        // Switching to Library B now succeeds with zero leaked Library A tracks or move transactions.
        let switchedToB = await state.switchLibrary(to: libB)
        XCTAssertTrue(switchedToB.succeeded)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertTrue(state.tagTransactions.isEmpty)
    }

    func testC4DeferredFirstEditPolicyPromptBlocksSwitchClearsOnDiscardAndRejectsStaleGeneration() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-FirstEditPrompt")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)
        state.preferences.tagWritePolicy = .neverModifyFiles
        state.preferences.hasAnsweredFirstTagEditPrompt = false
        state.savePreferences()

        let trackA = Track(filePath: rootDir.appendingPathComponent("prompt-a.flac").path, format: .flac, title: "Original Title A", artists: ["Artist A"])
        try await state.database.upsertTracks([trackA])
        await state.reloadTracksFromDatabase()

        let libB = try state.createNewLibrary(name: "Clean Archive B")
        let secondary = state.makeSecondaryBrowserState()

        var editedTrackA = trackA
        editedTrackA.title = "Deferred Secondary Edit A"
        var completionOutcomes: [Bool] = []
        let stageOutcome = await secondary.requestTagEditCommit(
            updatedTracks: [editedTrackA],
            operationName: "Edit Title"
        ) { ok in
            completionOutcomes.append(ok)
        }
        XCTAssertEqual(stageOutcome, .awaitingPolicyChoice)
        XCTAssertNotNil(secondary.pendingFirstTagEditPrompt)

        // Deferred first-edit prompt in secondary window MUST trigger unsaved-edits precheck and block unconfirmed switch!
        XCTAssertTrue(state.precheckLibrarySwitch(to: libB).hasUnsavedEdits)
        let blocked = await state.switchLibrary(to: libB, discardUnsavedEdits: false)
        XCTAssertFalse(blocked.succeeded)
        XCTAssertNotNil(secondary.pendingFirstTagEditPrompt)

        // Confirmed discard & switch MUST clear secondary pending prompt & invoke its completion with `false`!
        let switched = await state.switchLibrary(to: libB, discardUnsavedEdits: true)
        XCTAssertTrue(switched.succeeded)
        XCTAssertNil(secondary.pendingFirstTagEditPrompt, "Confirmed discard must clear deferred first-edit prompt across secondary windows")
        XCTAssertEqual(completionOutcomes, [false], "Discarded first-edit prompt completion must receive false")
        XCTAssertTrue(state.allTracks.isEmpty)

        // Stale-generation resolution defense-in-depth: resolving a prompt carrying a previous library generation
        // must return false, leave preferences unanswered, and NEVER commit Library A tracks into Library B!
        let staleGen = state.activeLibraryGeneration &- 1
        secondary.pendingFirstTagEditPrompt = PendingFirstTagEditPrompt(
            updatedTracks: [editedTrackA],
            operationName: "Stale Commit",
            libraryGeneration: staleGen
        )
        let staleResolved = await secondary.resolveFirstTagEditPrompt(choice: .keepInSonoKeepOnly)
        XCTAssertFalse(staleResolved, "Resolving a stale-generation deferred policy prompt must be rejected")
        XCTAssertFalse(state.preferences.hasAnsweredFirstTagEditPrompt)
        XCTAssertNil(state.tracksByID[trackA.id], "Stale deferred prompt must NEVER commit Library A tracks into Library B")
        let dbBRows = try await state.database.fetchTracks(ids: [trackA.id])
        XCTAssertTrue(dbBRows.isEmpty)
    }

    func testC4LateSwitchFailureRestoresCompanionSyncEligibility() async throws {
        AppState.setIPhoneSyncPSKStoreForTesting(InMemorySyncPSKStore())
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }

        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-SyncRollback")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)
        let libB = try state.createNewLibrary(name: "Rollback Target")

        let dbA = state.database
        let initialController = state.iPhoneSyncController
        XCTAssertTrue(state.hasRetainedIPhoneSyncController(for: dbA))

        // Simulate a folder rescan starting right before companion sync teardown so teardown retires `dbA`
        // and THEN the post-teardown active-operations check fails and rolls back to `dbA`!
        state.onBeforeSwitchTeardownForTesting = {
            state.isScanning = true
        }
        let failedOutcome = await state.switchLibrary(to: libB)
        state.onBeforeSwitchTeardownForTesting = nil
        state.isScanning = false

        XCTAssertFalse(failedOutcome.succeeded)
        XCTAssertTrue(failedOutcome.rolledBackToPrevious)
        XCTAssertTrue(state.database === dbA)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Main Library")

        // H6b: Eligibility for `dbA` MUST be restored on rollback so Wi-Fi Sync works again (not permanently inert)!
        let recoveredController = state.iPhoneSyncController
        XCTAssertTrue(recoveredController !== initialController)
        XCTAssertTrue(state.hasRetainedIPhoneSyncController(for: dbA))
        await recoveredController.startServerIfNeeded(advertiseBonjour: false)
        XCTAssertTrue(recoveredController.isServerRunning, "Companion sync must remain startable after a failed library switch rolls back (err: \(recoveredController.statusError ?? "none"))")
        XCTAssertNotNil(recoveredController.syncPort)
        await recoveredController.stopServer()
    }

    func testC4InFlightFolderWatcherEventDoesNotPublishOutgoingTrackIntoDestination() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-WatcherIsolation")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let state = await makeDiskState(rootDir: rootDir)

        let source = LibrarySource(name: "Watch Root", rootPath: rootDir.path, watchEnabled: true, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = [source]

        let flacURL = rootDir.appendingPathComponent("watched-outgoing.flac")
        try makeTestFLAC(at: flacURL, title: "Outgoing Watched Track A")

        let libB = try state.createNewLibrary(name: "Clean Destination B")
        let gate = Wave3AsyncTestGate()
        state.onBeforeFileWatchPublishForTesting = {
            await gate.signalEntered()
            await gate.waitForRelease()
        }

        let watcherEventTask = Task {
            await state.handleFileWatchEvent(.added(url: flacURL, sourceID: source.id))
        }

        // Wait until off-main metadata parsing finishes and pauses right before DB write/UI publish.
        await gate.waitForEntered()

        // Switch from Library A to Library B while the watcher event is suspended mid-flight.
        let switched = await state.switchLibrary(to: libB)
        XCTAssertTrue(switched.succeeded)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Clean Destination B")

        // Resume the stale Library A watcher event and verify ZERO tracks leak into Library B!
        await gate.release()
        await watcherEventTask.value
        state.onBeforeFileWatchPublishForTesting = nil

        XCTAssertTrue(state.allTracks.isEmpty, "Stale outgoing folder watcher event must NEVER publish into destination library")
        XCTAssertEqual(state.libraryStats.totalTracks, 0)
        let dbBTracks = try await state.database.fetchAllTracks()
        XCTAssertTrue(dbBTracks.isEmpty, "Stale outgoing folder watcher event must NEVER write into destination SQLite DB")
    }

    func testC4StaleFolderWatcherProducerSuspendedBeforeStreamDispatchNeverEntersDestinationLibrary() async throws {
        let rootDir = try makeIsolatedDir(prefix: "Wave3-C4-WatcherProducerEpoch")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let watchDirA = rootDir.appendingPathComponent("NetworkShareA", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDirA, withIntermediateDirectories: true)
        let seedURL = watchDirA.appendingPathComponent("seed.flac")
        try makeTestFLAC(at: seedURL, title: "Seed A")

        let state = await makeDiskState(rootDir: rootDir)
        let sourceA = LibrarySource(name: "Net Watch A", rootPath: watchDirA.path, isNetwork: true, watchEnabled: true, lastScanDate: Date())
        try await state.database.upsertSource(sourceA)
        state.sources = [sourceA]
        state.startFolderWatchers()
        defer {
            state.folderWatcher.onBeforeNetworkReconcileDispatchForTesting = nil
            state.folderWatcher.onEvent = nil
            state.folderWatcher.stopAll()
        }

        // Wait deterministically for initial network baseline snapshot to finish.
        let baselineReady = await eventually { state.folderWatcher.isNetworkBaselineReadyForTesting(sourceID: sourceA.id) }
        XCTAssertTrue(baselineReady, "Network watcher baseline snapshot should become ready")

        // Create a brand-new FLAC on Library A's network share after baseline capture.
        let lateURL = watchDirA.appendingPathComponent("late-net-track.flac")
        try makeTestFLAC(at: lateURL, title: "Late Network Track A")

        let libB = try state.createNewLibrary(name: "Isolated Destination B")

        // Suspend Library A's network reconciliation producer AFTER snapshot diffing and RIGHT BEFORE stream dispatch!
        let reconcileEntered = DispatchSemaphore(value: 0)
        let allowReconcileDispatch = DispatchSemaphore(value: 0)
        let reconcileFinished = DispatchSemaphore(value: 0)
        let pendingEventsLock = NSLock()
        var capturedPendingEvents: [FileWatchEvent] = []
        state.folderWatcher.onBeforeNetworkReconcileDispatchForTesting = { pending in
            pendingEventsLock.lock()
            capturedPendingEvents = pending
            pendingEventsLock.unlock()
            reconcileEntered.signal()
            allowReconcileDispatch.wait()
        }

        let watcher = state.folderWatcher
        DispatchQueue.global(qos: .userInitiated).async {
            watcher.reconcileNetworkSourceNow(sourceID: sourceA.id)
            reconcileFinished.signal()
        }

        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                reconcileEntered.wait()
                cont.resume()
            }
        }

        // Verify the suspended reconciliation genuinely computed the `.added(lateURL, sourceA.id)` diff!
        pendingEventsLock.lock()
        let pendingCopy = capturedPendingEvents
        pendingEventsLock.unlock()
        let expectedStdPath = lateURL.standardizedFileURL.path
        let hasExpectedAdded = pendingCopy.contains { ev in
            if case .added(let url, let sid) = ev {
                return sid == sourceA.id && url.standardizedFileURL.path == expectedStdPath
            }
            return false
        }
        XCTAssertTrue(hasExpectedAdded, "Suspended reconciliation must hold the real pending `.added` event for late-net-track.flac")

        // Perform a full library switch from Library A -> Library B (runs `folderWatcher.stopAll()` and registers B's stream!).
        let switched = await state.switchLibrary(to: libB)
        XCTAssertTrue(switched.succeeded)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Isolated Destination B")

        let postSwitchEventLock = NSLock()
        var postSwitchEvents: [FileWatchEvent] = []
        state.folderWatcher.onEvent = { ev in
            postSwitchEventLock.lock()
            postSwitchEvents.append(ev)
            postSwitchEventLock.unlock()
        }

        // Release the suspended Library A producer, await its completion explicitly, and prove its stale `.added` event was dropped!
        allowReconcileDispatch.signal()
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                reconcileFinished.wait()
                cont.resume()
            }
        }
        await Task.yield()

        postSwitchEventLock.lock()
        let capturedPostSwitchCount = postSwitchEvents.count
        postSwitchEventLock.unlock()
        XCTAssertEqual(capturedPostSwitchCount, 0, "Stale outgoing network reconciliation must NEVER dispatch into Library B's stream")
        XCTAssertTrue(state.allTracks.isEmpty, "Library B must contain zero tracks from outgoing Library A producer")
        XCTAssertEqual(state.libraryStats.totalTracks, 0)
        let dbBTracks = try await state.database.fetchAllTracks()
        XCTAssertTrue(dbBTracks.isEmpty)

        // Defense-in-depth: even direct handler invocation with unknown outgoing `sourceA.id` on Library B must be rejected!
        await state.handleFileWatchEvent(.added(url: lateURL, sourceID: sourceA.id))
        XCTAssertTrue(state.allTracks.isEmpty, "Unknown sourceID watcher event must NEVER publish into active library")
        let dbBTracksAfterDirect = try await state.database.fetchAllTracks()
        XCTAssertTrue(dbBTracksAfterDirect.isEmpty)
    }

    func testWave3PopulatedVirtualizedLibrarySwitchPreservesAutomationExclusionsAndStaysFastWithoutHydrating() async throws {
        let dir = try makeIsolatedDir(prefix: "Wave3-VirtualizedDB")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        state.virtualizationThreshold = 200

        // Create and genuinely populate a real virtualized SQLite database (> virtualizationThreshold rows)
        // including real DB-backed `isSkippedInAutomation = true` tracks!
        let largeLib = try state.createNewLibrary(name: "Large Archive")
        let largeDB = try LibraryDatabase(url: largeLib.databaseFileURL)
        var batch: [Track] = []
        batch.reserveCapacity(1_000)
        var expectedSkippedIDs = Set<UUID>()
        for i in 0..<1_000 {
            var t = Track(
                filePath: "/Archive/Album\(i / 10)/Track-\(i).flac",
                format: .flac,
                title: "Archive Track \(i)",
                artists: ["Artist \(i % 25)"],
                album: "Album \(i / 10)",
                genres: i.isMultiple(of: 2) ? ["Jazz"] : ["Classical"]
            )
            if i < 5 {
                t.isSkippedInAutomation = true
                expectedSkippedIDs.insert(t.id)
            }
            batch.append(t)
        }
        try await largeDB.upsertTracks(batch)
        await largeDB.close()

        // Switch into the REAL populated virtualized library via `switchLibrary`
        let switched = await state.switchLibrary(to: largeLib)
        XCTAssertTrue(switched.succeeded)
        XCTAssertTrue(state.isVirtualizedLibraryMode, "1,000-track DB above threshold=200 must enter real virtualized mode")
        XCTAssertEqual(state.libraryStats.totalTracks, 1_000)
        XCTAssertTrue(state.allTracks.isEmpty, "Switching into a virtualized library must NOT hydrate allTracks into RAM")
        // M2 regression: DB-backed automation exclusions MUST survive virtualized library switch!
        XCTAssertEqual(state.skippedInAutomationTrackIDs, expectedSkippedIDs)

        state.addGenreEQRule(genreName: "Jazz", presetID: "flat")
        let t0 = CFAbsoluteTimeGetCurrent()
        for i in 0..<200 {
            state.currentTrack = batch[i]
        }
        state.updateActiveLibraryCatalogMetadata()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertLessThan(elapsedMs, timeLimit(250), "200 Auto-EQ route evaluations + catalog metadata refresh took \(elapsedMs) ms")
        XCTAssertEqual(state.activeLibraryEntry?.trackCount, 1_000)
        XCTAssertTrue(state.allTracks.isEmpty, "Wave 3 operations must NEVER hydrate a virtualized library")
    }

    func testWaveF4MacSyncedStudioProfilesLifecycleTombstonesUndoAndPreviewParity() async throws {
        let dir = try makeIsolatedDir(prefix: "WaveF4-StudioProfiles")
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = await makeDiskState(rootDir: dir)
        state.hasStudioPassEntitlement = false

        // 1. Free-tier Mac user saves current look as a cross-device Studio Profile (100% free)
        state.editLook {
            $0.skin = .paper
            $0.accentSource = .preset(.slateBlue)
        }
        let savedProfile = state.saveCurrentAsSyncedStudioProfile(named: "Warm Morning")
        XCTAssertEqual(savedProfile.name, "Warm Morning")
        XCTAssertEqual(savedProfile.sharedAppearance.skin, .paper)
        XCTAssertEqual(savedProfile.sharedAppearance.accentSource, .preset(.slateBlue))
        XCTAssertEqual(state.preferences.syncedStudioProfiles.count, 1)
        XCTAssertEqual(state.preferences.activeSyncedStudioProfileID, savedProfile.id)
        XCTAssertEqual(state.activeStudioProfileID, savedProfile.id)
        XCTAssertNotNil(savedProfile.macOverride)

        // 2. Renaming updates the profile name and bumps updatedAt
        let beforeRename = savedProfile.updatedAt
        try await Task.sleep(for: .milliseconds(15))
        XCTAssertTrue(state.renameSyncedStudioProfile(id: savedProfile.id, to: "Morning Paper"))
        XCTAssertEqual(state.preferences.syncedStudioProfiles.first?.name, "Morning Paper")
        XCTAssertGreaterThan(state.preferences.syncedStudioProfiles.first?.updatedAt ?? .distantPast, beforeRename)
        XCTAssertFalse(state.renameSyncedStudioProfile(id: savedProfile.id, to: "   "))

        // 3. Direct cosmetic divergence clears activeSyncedStudioProfileID (no stale highlight)
        state.editLook { $0.accentSource = .preset(.forest) }
        XCTAssertNil(state.preferences.activeSyncedStudioProfileID, "Manual cosmetic edit must clear active profile selection")
        XCTAssertNil(state.activeStudioProfileID)

        // 4. Re-applying a free profile commits immediately and restores activeSyncedStudioProfileID
        let updatedProfile = try XCTUnwrap(state.preferences.syncedStudioProfiles.first)
        state.applySyncedStudioProfile(updatedProfile)
        XCTAssertNil(state.studioDraft, "Free profile should commit immediately without entering locked preview")
        XCTAssertEqual(state.preferences.activeSyncedStudioProfileID, updatedProfile.id)
        XCTAssertEqual(state.studioAppearance.accentSource, .preset(.slateBlue))

        // 5. Applying a Studio Pass profile while unentitled enters reversible Live Preview cleanly
        var paidLook = StudioAppearancePreferences.default
        paidLook.skin = .vinyl
        paidLook.accentSource = .preset(.amber)
        let paidProfile = StudioProfileDocument(
            name: "Late Night Vinyl",
            sharedAppearance: paidLook,
            updatedAt: Date(),
            originDeviceID: "iphone"
        )
        state.preferences.syncedStudioProfiles.append(paidProfile)
        state.applySyncedStudioProfile(paidProfile)
        XCTAssertNotNil(state.studioDraft, "Studio Pass profile on unentitled Mac must open reversible Live Preview")
        XCTAssertTrue(state.studioLocked)
        XCTAssertEqual(state.activeStudioProfileID, paidProfile.id)
        state.revertStudioPreview()
        XCTAssertNil(state.studioDraft)
        XCTAssertEqual(state.preferences.activeSyncedStudioProfileID, updatedProfile.id)

        // 6. Deleting a profile records a tombstone, survives Undo, and blocks stale remote resurrection
        state.editLook { $0.skin = .graphite }
        XCTAssertEqual(state.studioAppearance.skin, .graphite)
        state.deleteSyncedStudioProfile(id: updatedProfile.id)
        XCTAssertFalse(state.preferences.syncedStudioProfiles.contains { $0.id == updatedProfile.id })
        XCTAssertNotNil(state.preferences.deletedSyncedStudioProfileTombstones[updatedProfile.id])

        // Undo the Graphite edit: must restore Paper look WITHOUT resurrecting deleted profile!
        state.undoStudio()
        XCTAssertEqual(state.studioAppearance.skin, .paper)
        XCTAssertFalse(state.preferences.syncedStudioProfiles.contains { $0.id == updatedProfile.id }, "Undo must NEVER resurrect a deleted Studio Profile")
        XCTAssertNotNil(state.preferences.deletedSyncedStudioProfileTombstones[updatedProfile.id], "Undo must preserve deletion tombstone")
        XCTAssertNil(state.preferences.activeSyncedStudioProfileID, "Undo must NOT re-select a deleted Studio Profile")

        // Stale remote Wi-Fi sync payload carrying the deleted profile must NOT resurrect it
        let staleRemote = SyncedStudioCustomisation(
            appearance: updatedProfile.sharedAppearance,
            updatedAt: Date().addingTimeInterval(-60),
            originDeviceID: "iphone-stale",
            activeProfileID: updatedProfile.id,
            profiles: [updatedProfile]
        )
        _ = state.applyRemoteStudioCustomisation(staleRemote)
        XCTAssertFalse(state.preferences.syncedStudioProfiles.contains { $0.id == updatedProfile.id }, "Tombstone must block stale remote profile resurrection")
    }
}
