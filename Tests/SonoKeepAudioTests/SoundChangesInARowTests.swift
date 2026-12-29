import AudioToolbox
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Changes that follow each other quickly, meet a stream that has just started, or come with broken samples.
final class SoundChangesInARowTests: XCTestCase {
    private static let rate = 48_000.0
    private static let block = 64

    /// A 200 Hz tone sent through `process` block by block; `before` runs ahead of the block with that number.
    private func tone(blocks: Int, before: (Int) -> Void, process: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void) -> [Float] {
        var result: [Float] = []
        for block in 0..<blocks {
            before(block)
            var left = [Float](repeating: 0, count: Self.block)
            for i in left.indices {
                let turns = 200 * Double(block * Self.block + i) / Self.rate
                left[i] = Float(0.25 * sin(2 * Double.pi * turns))
            }
            var right = left
            process(&left, &right, Self.block)
            result += left
        }
        return result
    }

    /// The sharpest corner in the sound. The tone alone has 0.0002, a jump has its own height.
    private func sharpestCorner(_ samples: [Float], from start: Int = 2) -> Float {
        var sharpest: Float = 0
        for i in max(2, start)..<samples.count {
            let corner = samples[i] - 2 * samples[i - 1] + samples[i - 2]
            sharpest = max(sharpest, abs(corner))
        }
        return sharpest
    }

    func testAnEqualizerChangedAgainWhileItIsSwitchedOffDoesNotTick() {
        let equalizer = EqualizerDSP(sampleRate: Self.rate)
        equalizer.updateConfiguration(
            enabled: true, preampDb: -3, graphicGainsDb: [], parametricBands: [EQBand(frequencyHz: 300, gainDb: 12, q: 0.7, filterType: .lowShelf)],
            headphoneProfile: nil
        )
        equalizer.resetImmediate()
        let sound = tone(blocks: 100, before: { block in
            if block == 50 { equalizer.isEnabled = false }
            if block == 54 { equalizer.preampDb = -4 }
        }, process: equalizer.processStereo)
        XCTAssertLessThan(sharpestCorner(sound, from: 2_000), 0.003)
    }

    func testProtectedOutputIsUntouchedFromTheNextBufferOn() {
        let equalizer = EqualizerDSP(sampleRate: Self.rate)
        equalizer.updateConfiguration(enabled: true, preampDb: -6, graphicGainsDb: [], parametricBands: [], headphoneProfile: nil)
        equalizer.resetImmediate()
        let crossfeed = CrossfeedDSP(preset: .jmeier, sampleRate: Self.rate)
        let untouched = tone(blocks: 30, before: { _ in }, process: { _, _, _ in })
        for isStillFading in [false, true] {
            equalizer.setProtectedOutputBypass(false)
            crossfeed.setProtectedOutputBypass(false)
            let sound = tone(blocks: 30, before: { block in
                if isStillFading, block == 9 {
                    equalizer.parametricBands = [EQBand(frequencyHz: 300, gainDb: 12, q: 0.7, filterType: .lowShelf)]
                    crossfeed.preset = .cmoy
                }
                if block == 10 {
                    equalizer.setProtectedOutputBypass(true)
                    crossfeed.setProtectedOutputBypass(true)
                }
            }, process: { left, right, count in
                equalizer.processStereo(left: left, right: right, frameCount: count)
                crossfeed.processStereo(left: left, right: right, frameCount: count)
            })
            XCTAssertNotEqual(sound.prefix(640), untouched.prefix(640))
            XCTAssertEqual(sound.dropFirst(640), untouched.dropFirst(640), "still fading: \(isStillFading)")
        }
    }

    func testOneBrokenSampleDoesNotSilenceTheRestOfTheMusic() throws {
        let equalizer = EqualizerDSP(sampleRate: Self.rate)
        equalizer.updateConfiguration(
            enabled: true, preampDb: 0, graphicGainsDb: [], parametricBands: [EQBand(frequencyHz: 300, gainDb: 3, q: 0.7, filterType: .lowShelf)],
            headphoneProfile: nil
        )
        equalizer.resetImmediate()
        let crossfeed = CrossfeedDSP(preset: .cmoy, sampleRate: Self.rate)
        let room = ConvolutionEngine(sampleRate: Self.rate)
        try room.loadRawImpulse(left: [1] + [Float](repeating: 0.001, count: 8_000), sampleRate: Self.rate)
        var settings = room.currentSettings
        settings.isEnabled = true
        room.updateSettings(settings)
        for process in [equalizer.processStereo, crossfeed.processStereo, room.processStereo] as [(UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void] {
            for broken in [Float.nan, .infinity] {
                var block = 0
                let sound = tone(blocks: 40, before: { block = $0 }, process: { left, right, count in
                    if block == 5 { left[20] = broken }
                    process(left, right, count)
                })
                XCTAssertTrue(sound.suffix(1_000).allSatisfy(\.isFinite), "\(broken)")
            }
        }
    }

    func testRoomCorrectionSwitchedOnAfterASongHasStartedDoesNotTick() throws {
        let room = ConvolutionEngine(sampleRate: Self.rate)
        try room.loadRawImpulse(left: [0.8, 0.1], sampleRate: Self.rate)
        var settings = room.currentSettings
        settings.isEnabled = false
        room.updateSettings(settings)
        room.reset() // the player does this at every start and jump
        let sound = tone(blocks: 100, before: { block in
            if block == 20 {
                settings.isEnabled = true
                room.updateSettings(settings)
            }
        }, process: room.processStereo)
        XCTAssertLessThan(sharpestCorner(sound), 0.003)
        XCTAssertNotEqual(sound.last, tone(blocks: 100, before: { _ in }, process: { _, _, _ in }).last)
    }

    func testAnotherRoomCorrectionFileOrNoneWhileItIsSwitchedOffDoesNotTick() throws {
        for isRemoved in [false, true] {
            let room = ConvolutionEngine(sampleRate: Self.rate)
            try room.loadRawImpulse(left: [0.3], sampleRate: Self.rate)
            var settings = room.currentSettings
            settings.isEnabled = true
            room.updateSettings(settings)
            room.reset()
            let sound = tone(blocks: 100, before: { block in
                if block == 50 {
                    settings.isEnabled = false
                    room.updateSettings(settings)
                }
                guard block == 53 else { return }
                if isRemoved { room.clearImpulse() } else { _ = try? room.loadRawImpulse(left: [0.9], sampleRate: Self.rate) }
            }, process: room.processStereo)
            XCTAssertLessThan(sharpestCorner(sound, from: 2_000), 0.003, "removed: \(isRemoved)")
            XCTAssertFalse(room.isAudioThreadEngaged)
        }
    }

    /// The next song began with the old file, went on plain and then jumped back by the delay of the new one.
    func testAnotherRoomCorrectionFileChosenWhileStoppedIsThereFromTheFirstSample() throws {
        let room = ConvolutionEngine(sampleRate: Self.rate)
        try room.loadRawImpulse(left: [0.5], sampleRate: Self.rate)
        var settings = room.currentSettings
        settings.isEnabled = true
        room.updateSettings(settings)
        room.reset()
        _ = tone(blocks: 20, before: { _ in }, process: room.processStereo)
        try room.loadRawImpulse(left: [0.25], sampleRate: Self.rate)
        room.reset() // the player does this at every start and jump
        let sound = tone(blocks: 40, before: { _ in }, process: room.processStereo)
        let music = tone(blocks: 40, before: { _ in }, process: { _, _, _ in })
        XCTAssertTrue(sound.prefix(ConvolutionEngine.blockSize).allSatisfy { abs($0) < 1e-6 })
        for (heard, played) in zip(sound.dropFirst(ConvolutionEngine.blockSize), music) {
            XCTAssertEqual(heard, played * 0.25, accuracy: 1e-5)
        }
    }

    func testRoomCorrectionKeepsTheLastOfTwoQuickSampleRateChanges() throws {
        let room = ConvolutionEngine(sampleRate: 44_100)
        var impulse = [Float](repeating: 0, count: 24_000)
        impulse[0] = 1
        try room.loadRawImpulse(left: impulse, sampleRate: 44_100)
        var settings = room.currentSettings
        settings.isEnabled = true
        room.updateSettings(settings)
        let latency = room.latencyMilliseconds // tells when the first change has begun
        let slow = expectation(description: "the conversion for the first rate")
        DispatchQueue.global().async {
            room.updateSampleRate(192_000)
            slow.fulfill()
        }
        while room.latencyMilliseconds == latency { usleep(100) }
        room.updateSampleRate(44_100)
        wait(for: [slow], timeout: 30)
        XCTAssertEqual(room.currentLoadedInfo?.targetSampleRate, 44_100)
    }

    /// Another output device starts the conversion in the background and the song right after it.
    func testASongThatStartsDuringTheConversionHasTheRoomCorrectionOfItsSampleRate() throws {
        let room = ConvolutionEngine(sampleRate: 44_100)
        var impulse = [Float](repeating: 0, count: 100_000)
        impulse[0] = 0.5
        try room.loadRawImpulse(left: impulse, sampleRate: 44_100)
        var settings = room.currentSettings
        settings.isEnabled = true
        room.updateSettings(settings)
        let latency = room.latencyMilliseconds // tells when the conversion has begun
        let slow = expectation(description: "the conversion in the background")
        DispatchQueue.global().async {
            room.updateSampleRate(48_000)
            slow.fulfill()
        }
        while room.latencyMilliseconds == latency { usleep(100) }
        room.updateSampleRate(48_000)
        room.reset()
        let isReady = room.currentLoadedInfo?.targetSampleRate == 48_000
        let sound = tone(blocks: 40, before: { block in
            if block == 20 { self.wait(for: [slow], timeout: 30) }
        }, process: room.processStereo)
        XCTAssertTrue(isReady)
        XCTAssertLessThan(sharpestCorner(sound, from: 1_100), 0.003)
    }

    /// The page and a conversion in the background ask the room correction for values while music plays. Each such moment let
    /// one block through without the correction, about 40 of 100 in this test.
    func testAskingForValuesLetsNoBlockThroughWithoutTheRoomCorrection() throws {
        let room = ConvolutionEngine(sampleRate: Self.rate)
        try room.loadRawImpulse(left: [0], sampleRate: Self.rate) // with this filter everything is silent
        var settings = room.currentSettings
        settings.isEnabled = true
        room.updateSettings(settings)
        room.reset()
        let blocks = 20_000
        let isDone = CompatAtomicBool(false)
        let asking = expectation(description: "two others ask")
        asking.expectedFulfillmentCount = 2
        for _ in 0..<2 {
            DispatchQueue.global().async {
                while !isDone.load(ordering: .acquiring) {
                    _ = room.latencyMilliseconds
                    usleep(50)
                }
                asking.fulfill()
            }
        }
        var letThrough = 0
        for block in 0..<blocks {
            var left = [Float](repeating: 0.25, count: 256)
            var right = left
            room.processStereo(left: &left, right: &right, frameCount: 256)
            if block > 20, left[100] != 0 { letThrough += 1 }
        }
        isDone.store(true, ordering: .releasing)
        wait(for: [asking], timeout: 30)
        // One in a thousand is allowed: the system may stop a thread at the very moment it holds the lock.
        XCTAssertLessThan(letThrough, blocks / 1_000)
    }

    func testReplayGainSwitchedOffOrMetAtAJoinIsAMoveAlsoWithoutOtherEffects() {
        for isJoin in [false, true] {
            let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
            let processor = ReplayGainProcessor(sampleRate: Self.rate)
            let quieter = ReplayGainComputation(
                appliedGainDb: -8, linearGain: 0.4, sourceModeUsed: .track, peakValue: nil, wasClippingPrevented: false,
                usedNonReplayGainPreamp: false, isActive: true
            )
            processor.configure(computation: isJoin ? .unity : quieter, preventClipping: true, sampleRate: Self.rate, immediate: true)
            let state = AudioRenderState(
                ringBuffer: ring, equalizer: EqualizerDSP(sampleRate: Self.rate), crossfeed: CrossfeedDSP(sampleRate: Self.rate),
                replayGainProcessor: processor
            )
            state.setVolume(1, muted: false)
            state.setBitPerfectAllowed(isJoin)
            let list = AudioBufferList.allocate(maximumBuffers: 2)
            defer { free(list.unsafeMutablePointer) }
            let sound = tone(blocks: 100, before: { block in
                guard block == 50 else { return }
                if isJoin {
                    processor.applyOnAudioThread(linearGain: 0.4, bypassed: false, preventClipping: true, sampleRate: Self.rate)
                } else {
                    processor.configure(computation: .unity, preventClipping: true, sampleRate: Self.rate)
                    state.setBitPerfectAllowed(true)
                }
            }, process: { left, right, count in
                _ = ring.write(left: left, right: right, frameCount: count)
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: left)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: right)
                state.render(into: list.unsafeMutablePointer, frameCount: count)
            })
            XCTAssertLessThan(sharpestCorner(sound, from: 2_500), 0.003, "join: \(isJoin)")
            let untouched = tone(blocks: 100, before: { _ in }, process: { _, _, _ in })
            let share: Float = isJoin ? 0.4 : 1
            XCTAssertEqual(Array(sound.suffix(640)), untouched.suffix(640).map { $0 * share }, "join: \(isJoin)")
        }
    }

    func testOddNumbersInAnEqualizerFileNeverReachTheSound() {
        for text in [
            "GraphicEQ: 1e-320 5; 30000 3", "Preamp: 1e308\nPreamp: 1e308\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1",
            "Filter: ON LS Fc 100 Hz Gain 0 dB Q 1e-200", "Filter: ON PK Fc 5e-324 Hz Gain 3 dB BW Oct 1",
            "Filter: ON PK Fc 1e9 Hz Gain 3 dB Q 0", "Filter: ON PK Fc nan Hz Gain inf dB Q nan", "Filter: ON HS 1e-300dB Fc 1,9e999 Hz Gain 24 dB"
        ] {
            let parsed = EqualizerAPOCodec.parse(text)
            XCTAssertTrue(parsed.preampDb.isFinite, text)
            for band in parsed.bands {
                XCTAssertTrue(band.frequencyHz.isFinite && band.gainDb.isFinite && band.q.isFinite, text)
            }
        }
    }
}
