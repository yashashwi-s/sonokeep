import XCTest
@testable import SonoKeepCore

final class Wave3AudiophileCoreTests: XCTestCase {

    // MARK: - C1: Audio Units Models & Safe Launch Restore

    func testAudioUnitLaunchRestoreBypassesFailedAndPreviouslyErroredSlots() {
        let desc = AudioUnitComponentDescriptor(
            componentType: 0x61756678,
            componentSubType: 0x64656C79,
            componentManufacturer: 0x6170706C,
            name: "AUDelay",
            manufacturerName: "Apple",
            isV3: true,
            isOutOfProcessCapable: true
        )

        let healthy = AudioUnitChainSlot(descriptor: desc, isBypassed: false, wetPercent: 50, latencySamples: 128, latencySeconds: 0.0029, status: .active, failureCount: 0)
        let restoredHealthy = healthy.restoredSafelyForLaunch()
        XCTAssertFalse(restoredHealthy.isBypassed)
        XCTAssertEqual(restoredHealthy.status, .active)

        let crashed = AudioUnitChainSlot(descriptor: desc, isBypassed: false, status: .failed(reason: "Crash during render"), failureCount: 1)
        let restoredCrashed = crashed.restoredSafelyForLaunch()
        XCTAssertTrue(restoredCrashed.isBypassed)
        XCTAssertTrue(restoredCrashed.status.isFailed)

        let flaky = AudioUnitChainSlot(descriptor: desc, isBypassed: false, status: .active, failureCount: 2)
        let restoredFlaky = flaky.restoredSafelyForLaunch()
        XCTAssertTrue(restoredFlaky.isBypassed)
        XCTAssertEqual(restoredFlaky.status, .bypassed)
    }

    func testAudioUnitChainPreferencesTotalsIgnoreBypassedFailedAndMasterBypass() {
        let desc = AudioUnitComponentDescriptor(
            componentType: 0x61756678,
            componentSubType: 0x64656C79,
            componentManufacturer: 0x6170706C,
            name: "AUDelay",
            manufacturerName: "Apple"
        )
        let s1 = AudioUnitChainSlot(descriptor: desc, isBypassed: false, latencySamples: 256, latencySeconds: 0.005, status: .active)
        let s2 = AudioUnitChainSlot(descriptor: desc, isBypassed: true, latencySamples: 512, latencySeconds: 0.010, status: .bypassed)
        let s3 = AudioUnitChainSlot(descriptor: desc, isBypassed: false, latencySamples: 1024, latencySeconds: 0.020, status: .failed(reason: "Err"))
        var prefs = AudioUnitChainPreferences(masterBypass: false, slots: [s1, s2, s3])

        XCTAssertEqual(prefs.activeSlotCount, 1)
        XCTAssertEqual(prefs.totalLatencySamples, 256)
        XCTAssertEqual(prefs.totalLatencyMilliseconds, 5.0, accuracy: 0.001)

        prefs.masterBypass = true
        XCTAssertEqual(prefs.activeSlotCount, 0)
        XCTAssertEqual(prefs.totalLatencySamples, 0)
        XCTAssertEqual(prefs.totalLatencyMilliseconds, 0.0, accuracy: 0.001)
    }

    func testLegacyAppPreferencesDecodeSeedsManualFallbackAutoEQ() throws {
        // Simulate pre-Wave-3 JSON lacking audioUnitChain & autoEQRouting keys
        var legacy = AppPreferences()
        legacy.eqEnabled = true
        legacy.selectedEQPresetID = "warm"
        let fullData = try JSONEncoder().encode(legacy)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        obj.removeValue(forKey: "audioUnitChain")
        obj.removeValue(forKey: "autoEQRouting")
        let strippedData = try JSONSerialization.data(withJSONObject: obj)

        let decoded = try JSONDecoder().decode(AppPreferences.self, from: strippedData)
        XCTAssertTrue(decoded.audioUnitChain.slots.isEmpty)
        XCTAssertFalse(decoded.audioUnitChain.masterBypass)
        XCTAssertEqual(decoded.autoEQRouting.manualFallbackPresetID, "warm")
        XCTAssertTrue(decoded.autoEQRouting.manualFallbackEQEnabled)
    }

    // MARK: - C2: Auto-EQ Priority Resolver

    func testAutoEQRoutingPriorityOrderAndMultiGenreFirstMatch() {
        let presets: [EQPreset] = [
            EQPreset(id: "flat", name: "Flat", isBuiltIn: true),
            EQPreset(id: "warm", name: "Warm", isBuiltIn: true),
            EQPreset(id: "ref", name: "Reference", isBuiltIn: true),
            EQPreset(id: "bass", name: "Bass Boost", isBuiltIn: true)
        ]

        var routing = AutoEQRoutingPreferences(
            deviceRules: [
                DeviceEQProfileRule(deviceUID: "dac-1", deviceName: "USB DAC", action: .usePreset("ref")),
                DeviceEQProfileRule(deviceUID: "spkr-1", deviceName: "Desk Monitors", action: .disableEQ),
                DeviceEQProfileRule(deviceUID: "hp-1", deviceName: "Open-Back", action: .deferToGenre)
            ],
            genreRules: [
                GenreEQRule(genreName: "Jazz", presetID: "warm", isEnabled: true),
                GenreEQRule(genreName: "Electronic", presetID: "bass", isEnabled: true)
            ],
            manualFallbackPresetID: "flat",
            manualFallbackEQEnabled: true
        )

        // Priority 1: Explicit device preset beats genre & manual
        let rDevice = AutoEQRoutingResolver.resolve(
            deviceUID: "dac-1",
            deviceName: "USB DAC",
            trackGenres: ["Jazz", "Electronic"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: false
        )
        XCTAssertEqual(rDevice.effectiveEQEnabled, true)
        XCTAssertEqual(rDevice.effectivePresetID, "ref")
        XCTAssertEqual(rDevice.pillText, "Device · USB DAC · Reference")

        // Priority 1: Explicit device disable EQ beats genre & manual
        let rDisabled = AutoEQRoutingResolver.resolve(
            deviceUID: "spkr-1",
            deviceName: "Desk Monitors",
            trackGenres: ["Jazz"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: false
        )
        XCTAssertFalse(rDisabled.effectiveEQEnabled)
        XCTAssertEqual(rDisabled.pillText, "Device · Desk Monitors · Off")

        // Priority 2: Defer-to-Genre falls through to first matching enabled genre rule for multi-genre track
        let rMulti1 = AutoEQRoutingResolver.resolve(
            deviceUID: "hp-1",
            deviceName: "Open-Back",
            trackGenres: ["Electronic", "Jazz"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: false
        )
        XCTAssertTrue(rMulti1.effectiveEQEnabled)
        XCTAssertEqual(rMulti1.effectivePresetID, "warm")
        XCTAssertEqual(rMulti1.pillText, "Genre · Jazz · Warm")

        // Reordering genre rules reverses the multi-genre winner deterministically
        routing.genreRules.swapAt(0, 1)
        let rMulti2 = AutoEQRoutingResolver.resolve(
            deviceUID: "hp-1",
            deviceName: "Open-Back",
            trackGenres: ["Electronic", "Jazz"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: false
        )
        XCTAssertEqual(rMulti2.effectivePresetID, "bass")
        XCTAssertEqual(rMulti2.pillText, "Genre · Electronic · Bass Boost")

        // Priority 3: Unmatched genre falls back to preserved manual preset
        let rManual = AutoEQRoutingResolver.resolve(
            deviceUID: "hp-1",
            deviceName: "Open-Back",
            trackGenres: ["Classical"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: false
        )
        XCTAssertTrue(rManual.effectiveEQEnabled)
        XCTAssertEqual(rManual.effectivePresetID, "flat")
        XCTAssertEqual(rManual.pillText, "Manual · Flat")

        // Protected Output Bypass (DSD / Exclusive) overrides everything while preserving rules
        let rProtected = AutoEQRoutingResolver.resolve(
            deviceUID: "dac-1",
            deviceName: "USB DAC",
            trackGenres: ["Jazz"],
            presets: presets,
            routing: routing,
            isProtectedBypassed: true,
            protectedShortReason: "DSD"
        )
        XCTAssertFalse(rProtected.effectiveEQEnabled)
        XCTAssertEqual(rProtected.pillText, "Bypassed · DSD")
    }

    // MARK: - C3 & C4 Models

    func testRawTagRoundTripSupportAndReportExport() {
        XCTAssertTrue(RawTagContainerKind.vorbisFLAC.supportsSafeRawRoundTrip)
        XCTAssertTrue(RawTagContainerKind.id3v23.supportsSafeRawRoundTrip)
        XCTAssertTrue(RawTagContainerKind.id3v24.supportsSafeRawRoundTrip)
        XCTAssertTrue(RawTagContainerKind.mp4.supportsSafeRawRoundTrip)
        XCTAssertTrue(RawTagContainerKind.vorbisOgg.supportsSafeRawRoundTrip)
        XCTAssertTrue(RawTagContainerKind.apev2.supportsSafeRawRoundTrip)
        XCTAssertFalse(RawTagContainerKind.id3v22.supportsSafeRawRoundTrip)
        XCTAssertFalse(RawTagContainerKind.riffInfo.supportsSafeRawRoundTrip)
        XCTAssertFalse(RawTagContainerKind.id3v1.supportsSafeRawRoundTrip)
        XCTAssertFalse(RawTagContainerKind.unsupported.supportsSafeRawRoundTrip)

        let frame = RawTagInspectorFrame(
            container: .vorbisFLAC,
            containerVersionLabel: "Vorbis Comment",
            frameIdentifier: "ARTIST",
            meaning: "Artist",
            occurrenceIndex: 2,
            duplicateCount: 2,
            rawValue: "Bill Evans",
            encodingLabel: "UTF-8",
            binaryPayloadByteCount: 17,
            isEditable: false
        )
        XCTAssertEqual(frame.displayIdentifierWithOccurrence, "ARTIST (#2)")
        let report = RawTagInspectionReport(
            filePath: "/Music/track.flac",
            containerKind: .vorbisFLAC,
            containerSummary: "FLAC Vorbis Comment",
            frames: [frame],
            canEditInSafeMode: false,
            readOnlyReason: "Read-Only Library Mode is active."
        )
        let exported = report.exportTextReport()
        XCTAssertTrue(exported.contains("ARTIST\t2/2\tArtist\tUTF-8\t17\tBill Evans"))
    }

    func testLibrarySwitchPrecheckReadinessFlags() {
        let entry = LibraryCatalogEntry(name: "Archive", directoryPath: "/tmp/archive")
        let clean = LibrarySwitchPrecheck(destination: entry)
        XCTAssertTrue(clean.canSwitchImmediately)

        let playing = LibrarySwitchPrecheck(destination: entry, isPlaybackActive: true)
        XCTAssertFalse(playing.canSwitchImmediately)

        let unsaved = LibrarySwitchPrecheck(destination: entry, hasUnsavedEdits: true)
        XCTAssertFalse(unsaved.canSwitchImmediately)

        let scanning = LibrarySwitchPrecheck(destination: entry, activeOperations: ["Folder scan in progress"])
        XCTAssertFalse(scanning.canSwitchImmediately)
    }
}
