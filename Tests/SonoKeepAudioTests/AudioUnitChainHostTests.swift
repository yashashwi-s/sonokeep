import AudioToolbox
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepAudio

final class AudioUnitChainHostTests: XCTestCase {

    // MARK: - C1: Dry Latency Compensation Delay Buffer

    func testStereoLatencyDelayBufferSampleAlignmentAndBounds() {
        let delay = StereoLatencyDelayBuffer()
        XCTAssertTrue(delay.configure(delaySamples: 4))
        XCTAssertEqual(delay.currentDelaySamples, 4)

        let inL: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        let inR: [Float] = [10, 20, 30, 40, 50, 60, 70, 80]
        var outL = [Float](repeating: -1, count: 8)
        var outR = [Float](repeating: -1, count: 8)

        inL.withUnsafeBufferPointer { lIn in
            inR.withUnsafeBufferPointer { rIn in
                outL.withUnsafeMutableBufferPointer { lOut in
                    outR.withUnsafeMutableBufferPointer { rOut in
                        delay.process(
                            inLeft: lIn.baseAddress!,
                            inRight: rIn.baseAddress!,
                            dryLeft: lOut.baseAddress!,
                            dryRight: rOut.baseAddress!,
                            frameCount: 8
                        )
                    }
                }
            }
        }

        XCTAssertEqual(outL, [0, 0, 0, 0, 1, 2, 3, 4])
        XCTAssertEqual(outR, [0, 0, 0, 0, 10, 20, 30, 40])

        // Exceeding maximum dry delay cap disables compensated wet/dry safely
        XCTAssertFalse(delay.configure(delaySamples: StereoLatencyDelayBuffer.maxSupportedLatencySamples + 1))
        XCTAssertEqual(delay.currentDelaySamples, 0)
    }

    // MARK: - C1: Validation, Failure Isolation, Recovery & Protected Bypass

    func testAudioUnitDescriptorValidationRejectsNonEffects() {
        let ok = AudioUnitChainHost.validateDescriptor(
            componentType: kAudioUnitType_Effect,
            name: "AUNewPitch",
            manufacturer: "Apple"
        )
        XCTAssertTrue(ok.isCompatible)

        let badType = AudioUnitChainHost.validateDescriptor(
            componentType: kAudioUnitType_Output,
            name: "DefaultOutput",
            manufacturer: "Apple"
        )
        XCTAssertFalse(badType.isCompatible)
        XCTAssertNotNil(badType.reason)
    }

    func testAudioUnitFailureIsolatesBrokenPluginWithoutStoppingPlaybackOrHealthySlots() async {
        let host = AudioUnitChainHost()
        let desc = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUPeakLimiter",
            manufacturerName: "Apple"
        )
        let brokenSlot = AudioUnitChainSlot(descriptor: desc, isBypassed: false, wetPercent: 100)
        let healthySlot = AudioUnitChainSlot(descriptor: desc, isBypassed: false, wetPercent: 100)

        let synced = await host.syncChain(
            from: AudioUnitChainPreferences(masterBypass: false, slots: [brokenSlot, healthySlot]),
            sampleRate: 44_100
        )
        XCTAssertEqual(synced.count, 2)
        XCTAssertTrue(host.isEffectivelyActive)

        // Deterministically simulate render failure on slot 1 only
        host.simulatedRenderFailureBySlotID[brokenSlot.id] = "Simulated third-party AU crash"
        var left = [Float](repeating: 0.25, count: 128)
        var right = [Float](repeating: -0.25, count: 128)
        left.withUnsafeMutableBufferPointer { lPtr in
            right.withUnsafeMutableBufferPointer { rPtr in
                host.processStereoInPlace(
                    left: lPtr.baseAddress!,
                    right: rPtr.baseAddress!,
                    frameCount: 128,
                    sampleRate: 44_100
                )
            }
        }

        // Audio remains finite and playback continues; broken slot is isolated & bypassed while slot 2 stays active!
        XCTAssertTrue(left.allSatisfy(\.isFinite))
        XCTAssertTrue(right.allSatisfy(\.isFinite))
        let after = host.currentSlots
        XCTAssertTrue(after[0].isBypassed)
        XCTAssertTrue(after[0].status.isFailed)
        XCTAssertFalse(after[1].isBypassed, "Slot 2 unexpectedly bypassed: \(after[1].status)")
        XCTAssertFalse(after[1].status.isFailed, "Slot 2 unexpectedly failed: \(after[1].status)")
        XCTAssertTrue(host.isEffectivelyActive)

        // Protected output bypass cleanly disables chain without altering saved slots
        host.setProtectedOutputBypass(true)
        XCTAssertFalse(host.isEffectivelyActive)
        XCTAssertEqual(host.totalLatencySamples, 0)
        host.setProtectedOutputBypass(false)
        XCTAssertTrue(host.isEffectivelyActive)

        // Retry after clearing failure restores slot 1 cleanly
        host.simulatedRenderFailureBySlotID.removeValue(forKey: brokenSlot.id)
        let retried = await host.retrySlot(id: brokenSlot.id, sampleRate: 44_100)
        XCTAssertNotNil(retried)
        XCTAssertEqual(retried?.isBypassed, false)
        XCTAssertEqual(retried?.status.isFailed, false)
    }

    func testLaunchRestoreQuarantinesFailedPluginsWithoutInstantiatingUntilRetry() async {
        let host = AudioUnitChainHost()
        let desc = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUPeakLimiter",
            manufacturerName: "Apple"
        )
        let crashedSlot = AudioUnitChainSlot(
            descriptor: desc,
            isBypassed: false,
            status: .failed(reason: "Previous crash"),
            failureCount: 1
        )
        let synced = await host.syncChain(
            from: AudioUnitChainPreferences(masterBypass: false, slots: [crashedSlot]),
            sampleRate: 44_100,
            isLaunchRestore: true
        )
        XCTAssertEqual(synced.count, 1)
        XCTAssertTrue(synced[0].isBypassed)
        // Crucial C1 crash-recovery invariant: crashed AU MUST NOT be instantiated at launch!
        XCTAssertFalse(host.isInstantiated(forSlotID: crashedSlot.id))

        // M3 regression: unrelated chain edits (adding another healthy slot & reordering) MUST preserve launch quarantine!
        let healthyDesc = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUPeakLimiter",
            manufacturerName: "Apple"
        )
        let healthySlot = AudioUnitChainSlot(descriptor: healthyDesc, isBypassed: false, wetPercent: 100)
        let afterUnrelatedEdit = await host.syncChain(
            from: AudioUnitChainPreferences(slots: [healthySlot, synced[0]]),
            sampleRate: 44_100,
            isLaunchRestore: false
        )
        XCTAssertEqual(afterUnrelatedEdit.count, 2)
        XCTAssertTrue(host.isInstantiated(forSlotID: healthySlot.id))
        XCTAssertFalse(host.isInstantiated(forSlotID: crashedSlot.id), "Unrelated chain edit must NEVER un-quarantine a crashed plugin")
        XCTAssertTrue(afterUnrelatedEdit[1].isBypassed)

        // Only explicit Retry instantiates the plugin again AND clears failureCount (M3)
        let recovered = await host.retrySlot(id: crashedSlot.id, sampleRate: 44_100)
        XCTAssertNotNil(recovered)
        XCTAssertFalse(recovered?.status.isFailed ?? true)
        XCTAssertEqual(recovered?.failureCount, 0, "Successful Retry must clear failureCount so next launch does not permanently re-quarantine")
        XCTAssertEqual(recovered?.isBypassed, false)
        XCTAssertTrue(host.isInstantiated(forSlotID: crashedSlot.id))

        // M3 regression: failure -> Retry -> save -> fresh relaunch must load recovered plugin cleanly!
        let relaunchedHost = AudioUnitChainHost()
        let relaunched = await relaunchedHost.syncChain(
            from: AudioUnitChainPreferences(slots: [recovered!]),
            sampleRate: 44_100,
            isLaunchRestore: true
        )
        XCTAssertEqual(relaunched.count, 1)
        XCTAssertFalse(relaunched[0].isBypassed, "Recovered slot must remain active after relaunch")
        XCTAssertTrue(relaunchedHost.isInstantiated(forSlotID: crashedSlot.id))
    }

    func testConcurrentRenderAndSampleRateReconfigurationIsSerializedSafely() async {
        let host = AudioUnitChainHost()
        let desc = AudioUnitComponentDescriptor(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            name: "AUPeakLimiter",
            manufacturerName: "Apple"
        )
        let slot = AudioUnitChainSlot(descriptor: desc, isBypassed: false, wetPercent: 50)
        _ = await host.syncChain(from: AudioUnitChainPreferences(slots: [slot]), sampleRate: 44_100)

        // H1 regression: concurrently hammer render, currentSlots/active/latency snapshots, prepareForStream, AND syncChain!
        let renderTask = Task.detached(priority: .userInitiated) {
            var l = [Float](repeating: 0.25, count: 256)
            var r = [Float](repeating: -0.25, count: 256)
            for _ in 0..<80 {
                l.withUnsafeMutableBufferPointer { lPtr in
                    r.withUnsafeMutableBufferPointer { rPtr in
                        host.processStereoInPlace(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: 256, sampleRate: 44_100)
                    }
                }
                if !l.allSatisfy(\.isFinite) || !r.allSatisfy(\.isFinite) {
                    return false
                }
            }
            return true
        }
        let readerTask = Task.detached(priority: .userInitiated) {
            for _ in 0..<120 {
                let snap = host.currentSlots
                _ = host.isEffectivelyActive
                _ = host.totalLatencySamples
                if snap.isEmpty { return false }
            }
            return true
        }
        for i in 0..<16 {
            host.prepareForStream(sampleRate: i.isMultiple(of: 2) ? 48_000 : 44_100)
            var updatedSlot = slot
            updatedSlot.wetPercent = i.isMultiple(of: 2) ? 35 : 75
            _ = await host.syncChain(
                from: AudioUnitChainPreferences(slots: [updatedSlot]),
                sampleRate: i.isMultiple(of: 2) ? 48_000 : 44_100
            )
        }
        let allFinite = await renderTask.value
        let allReadsValid = await readerTask.value
        XCTAssertTrue(allFinite)
        XCTAssertTrue(allReadsValid)
        XCTAssertFalse(host.currentSlots[0].status.isFailed)
    }

    // MARK: - C1 & C2: Signal Path Reflects Audio Units, Auto-EQ & Distinct Headphone Correction

    func testSignalPathShowsDistinctNodesForAutoEQHeadphoneAndAudioUnits() {
        let track = Track(
            filePath: "/Music/demo.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )

        let activeCtx = SignalPathContext(
            track: track,
            outputSampleRate: 96_000,
            eqActive: true,
            eqDescription: "Warm",
            autoEQRouteSummary: "Genre · Jazz · Warm",
            headphoneProfileName: "Sennheiser HD 650 (Oratory1990)",
            audioUnitsActiveCount: 2,
            audioUnitsLatencyMs: 3.4
        )
        let activePath = SignalPathBuilder.build(context: activeCtx)
        XCTAssertTrue(activePath.nodes.contains(where: { $0.title == "Equalizer" && $0.detail == "Genre · Jazz · Warm" }))
        XCTAssertTrue(activePath.nodes.contains(where: { $0.title == "Headphone Correction" && $0.detail.contains("HD 650") }))
        XCTAssertTrue(activePath.nodes.contains(where: { $0.title == "Audio Units" && $0.detail.contains("2 active effects") }))

        // Protected output bypasses Audio Units transparently
        let bypassedCtx = SignalPathContext(
            track: track,
            outputSampleRate: 96_000,
            eqActive: false,
            audioUnitsActiveCount: 0,
            audioUnitsBypassedReason: "Audio Units bypassed during Exclusive Output.",
            isExclusiveModeActive: true
        )
        let bypassedPath = SignalPathBuilder.build(context: bypassedCtx)
        XCTAssertTrue(bypassedPath.nodes.contains(where: {
            $0.title == "Audio Units Bypassed" && $0.detail == "Audio Units bypassed during Exclusive Output." && $0.isLosslessStep
        }))
    }
}
