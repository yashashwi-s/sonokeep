import XCTest
import CoreAudio
import SonoKeepCore
@testable import SonoKeepAudio

final class EngineSignalPathAndDeviceTests: XCTestCase {

    // MARK: - SignalPathBuilder Tests

    func testInternalSystemDevicesStayOutOfTheOutputList() {
        XCTAssertTrue(CoreAudioDeviceManager.isInternalSystemDevice(name: "CADefaultDeviceAggregate-27241-0", uid: "x", isHidden: false))
        XCTAssertTrue(CoreAudioDeviceManager.isInternalSystemDevice(name: "Helper", uid: "y", isHidden: true))
        XCTAssertFalse(CoreAudioDeviceManager.isInternalSystemDevice(name: "MacBook Air Speakers", uid: "BuiltInSpeakerDevice", isHidden: false))
        XCTAssertFalse(CoreAudioDeviceManager.isInternalSystemDevice(name: "Desk and Kitchen", uid: "~:AMS2_StackedOutput:0", isHidden: false))
        XCTAssertFalse(CoreAudioDeviceManager().enumerateOutputDevices().contains { !$0.isDefault && $0.name.hasPrefix("CADefaultDeviceAggregate") })
    }

    func testSignalPathBadgesAndNodeChains() {
        let usbDAC = AudioDeviceInfo(
            deviceID: 42,
            uid: "usb-dac-01",
            name: "Chord Hugo 2",
            manufacturer: "Chord Electronics",
            transportType: .usb,
            nominalSampleRate: 96_000,
            supportedSampleRates: [44_100, 48_000, 88_200, 96_000, 176_400, 192_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: false
        )
        let bitPerfectSettings = PerDeviceAudioSettings(
            deviceUID: usbDAC.uid,
            bitPerfectEnabled: true,
            exclusiveModeEnabled: true,
            autoSampleRateSwitching: true,
            dsdOverPCM: true
        )
        let flacHiRes = Track(
            filePath: "/music/test.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        let flacFormat = DecodedAudioFormat(
            sampleRate: 96_000,
            channels: 2,
            bitDepth: 24,
            totalFrames: 96_000 * 180,
            codecName: "FLAC",
            decoderName: "Apple CoreAudio (ExtAudioFile)"
        )

        // 1. Bit-Perfect (requires Direct HAL + Exclusive/Hog Mode + verified signed-int physical format + matching rate)
        let bitPerfectPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacHiRes,
                decoderFormat: flacFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 96_000,
                replayGain: .unity,
                eqActive: false,
                crossfeedPreset: .off,
                volumeLinear: 1.0,
                isExclusiveModeActive: true,
                isDoPActive: false,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 96_000)
            )
        )
        XCTAssertEqual(bitPerfectPath.badge, .bitPerfect)
        XCTAssertFalse(bitPerfectPath.isResampling)
        XCTAssertTrue(bitPerfectPath.isExclusiveMode)
        XCTAssertGreaterThanOrEqual(bitPerfectPath.nodes.count, 6)

        // 2. Lossless (bit-perfect toggle disabled, clean path)
        let standardSettings = PerDeviceAudioSettings(deviceUID: usbDAC.uid, bitPerfectEnabled: false)
        let losslessPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacHiRes,
                decoderFormat: flacFormat,
                outputDevice: usbDAC,
                deviceSettings: standardSettings,
                outputSampleRate: 96_000,
                replayGain: .unity,
                eqActive: false,
                crossfeedPreset: .off,
                volumeLinear: 1.0,
                isExclusiveModeActive: false
            )
        )
        XCTAssertEqual(losslessPath.badge, .lossless)

        // 3. Enhanced (EQ / Crossfeed / ReplayGain active on lossless native-rate track)
        let enhancedPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacHiRes,
                decoderFormat: flacFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 96_000,
                replayGain: .unity,
                eqActive: true,
                eqDescription: "Warm Studio",
                headphoneProfileName: "Sennheiser HD 650",
                crossfeedPreset: .default,
                volumeLinear: 1.0,
                isExclusiveModeActive: true
            )
        )
        XCTAssertEqual(enhancedPath.badge, .enhanced)
        XCTAssertTrue(enhancedPath.nodes.contains(where: { $0.title == "Equalizer" }))
        XCTAssertTrue(enhancedPath.nodes.contains(where: { $0.title == "Headphone Correction" }))
        XCTAssertTrue(enhancedPath.nodes.contains(where: { $0.title == "BS2B Crossfeed" }))

        // 4. Resampled (96 kHz source routed to 48 kHz output)
        let resampledPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacHiRes,
                decoderFormat: flacFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 48_000
            )
        )
        XCTAssertEqual(resampledPath.badge, .resampled)
        XCTAssertTrue(resampledPath.isResampling)

        // 5. Lossy (MP3 320kbps)
        let mp3Track = Track(
            filePath: "/music/song.mp3",
            format: .mp3,
            codecName: "MP3",
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            bitrateKbps: 320,
            isLossless: false
        )
        let lossyPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: mp3Track,
                outputDevice: usbDAC,
                outputSampleRate: 44_100
            )
        )
        XCTAssertEqual(lossyPath.badge, .lossy)

        // 6. DSD64 DoP Bit-Perfect
        let dsdTrack = Track(
            filePath: "/music/sacd.dsf",
            format: .dsf,
            codecName: "DSD64",
            sampleRate: 2_822_400,
            bitDepth: 1,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        let dopFormat = DecodedAudioFormat(
            sampleRate: 176_400,
            channels: 2,
            bitDepth: 24,
            totalFrames: 176_400 * 60,
            codecName: "DSD64 (DSF)",
            decoderName: "DSD DoP v1.1 Packer",
            isDoP: true,
            sourceDSDRate: 2_822_400
        )
        let dopPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: dsdTrack,
                decoderFormat: dopFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 176_400,
                isExclusiveModeActive: true,
                isDoPActive: true,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 176_400)
            )
        )
        XCTAssertEqual(dopPath.badge, .bitPerfect)
        XCTAssertTrue(dopPath.isDoPActive)
        XCTAssertFalse(dopPath.isResampling)
    }

    /// The player has to hand every running stage to the signal path, and only those.
    @MainActor
    func testTheEngineTellsTheSignalPathWhatRuns() {
        let engine = AudioPlaybackEngine()
        let track = Track(filePath: "/music/a.flac", format: .flac, sampleRate: 44_100, bitDepth: 16, channels: 2, isLossless: true)
        engine.setCurrentTrackForTesting(track, durationSeconds: 10)
        func titles() -> Set<String> { Set(engine.signalPath.nodes.map(\.title)) }

        engine.setABXGainTrimDb(-2)
        XCTAssertTrue(titles().contains("Level Match for A/B"))
        engine.setABXGainTrimDb(0)
        XCTAssertFalse(titles().contains("Level Match for A/B"))

        engine.sleepFadeTriggered = true
        XCTAssertTrue(titles().contains("Sleep Timer"))
        engine.sleepFadeTriggered = false
        XCTAssertFalse(titles().contains("Sleep Timer"))
        XCTAssertFalse(titles().contains("Peak Limiter"))

        // A flat equalizer that is switched on does nothing; the headphone correction works without it.
        engine.equalizer.updateConfiguration(
            enabled: true, preampDb: 0, graphicGainsDb: [Double](repeating: 0, count: 10), parametricBands: [],
            headphoneProfile: HeadphoneProfile(id: "signal-path-test", name: "Test", manufacturer: "", preampDb: -3, bands: [])
        )
        engine.refreshSignalPathForDSPLab()
        XCTAssertTrue(titles().isSuperset(of: ["Headphone Correction", "Peak Limiter"]))
        XCTAssertFalse(titles().contains("Equalizer"))
    }

    // MARK: - CoreAudioDeviceManager & Sample-Rate Selection Tests

    func testCoreAudioDeviceEnumerationSafeHeadless() {
        let manager = CoreAudioDeviceManager()
        let devices = manager.enumerateOutputDevices()
        // Safe on both real Macs and headless CI (0 or more devices, never crashes)
        for device in devices {
            XCTAssertFalse(device.uid.isEmpty)
            XCTAssertFalse(device.name.isEmpty)
            XCTAssertGreaterThan(device.outputChannels, 0)
            XCTAssertGreaterThan(device.nominalSampleRate, 0)
            XCTAssertFalse(device.supportedSampleRates.isEmpty)
        }
    }

    func testSampleRateSelectionPolicy() {
        let dacRates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000]

        // Exact match preferred
        XCTAssertEqual(CoreAudioDeviceManager.selectBestSampleRate(targetRate: 96_000, supportedRates: dacRates), 96_000)

        // Highest integer multiple <= maxRate when exact rate is missing
        let highRatesOnly: [Double] = [88_200, 96_000, 176_400, 192_000, 352_800]
        XCTAssertEqual(
            CoreAudioDeviceManager.selectBestSampleRate(targetRate: 44_100, supportedRates: highRatesOnly, maxRate: 192_000),
            176_400
        )

        // Integer sub-multiple when source exceeds maxRate cap (384 kHz capped at 192 kHz -> 192 kHz)
        XCTAssertEqual(
            CoreAudioDeviceManager.selectBestSampleRate(targetRate: 384_000, supportedRates: dacRates, maxRate: 192_000),
            192_000
        )
    }

    // MARK: - SleepTimerState & PlaybackEngine State Tests

    @MainActor
    func testSleepTimerModesAndCrossfadePolicy() {
        let engine = AudioPlaybackEngine()
        XCTAssertFalse(engine.sleepTimer.isActive)
        XCTAssertEqual(engine.sleepTimer.mode, .off)

        engine.startSleepTimer(minutes: 15, fadeOutSeconds: 8.0)
        XCTAssertTrue(engine.sleepTimer.isActive)
        XCTAssertEqual(engine.sleepTimer.mode, .countdown)
        XCTAssertEqual(engine.sleepTimer.fadeOutSeconds, 8.0, accuracy: 0.01)
        XCTAssertNotNil(engine.sleepTimerRemainingSeconds)
        XCTAssertGreaterThan(engine.sleepTimerRemainingSeconds ?? 0, 800)

        engine.setSleepTimerEndOfTrack(fadeOutSeconds: 3.0)
        XCTAssertEqual(engine.sleepTimer.mode, .endOfTrack)
        XCTAssertTrue(engine.sleepTimer.isActive)

        engine.setSleepTimerEndOfAlbum(fadeOutSeconds: 4.0)
        XCTAssertEqual(engine.sleepTimer.mode, .endOfAlbum)
        XCTAssertTrue(engine.sleepTimer.isActive)

        engine.cancelSleepTimer()
        XCTAssertFalse(engine.sleepTimer.isActive)
        XCTAssertEqual(engine.sleepTimer.mode, .off)

        // Crossfade smart bypass verification
        let trackA = Track(filePath: "/a.flac", format: .flac, album: "Kind of Blue", albumArtists: ["Miles Davis"])
        let trackB = Track(filePath: "/b.flac", format: .flac, album: "Kind of Blue", albumArtists: ["Miles Davis"])
        let trackC = Track(filePath: "/c.flac", format: .flac, album: "Time Out", albumArtists: ["Dave Brubeck"])

        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(from: trackA, to: trackB, crossfadeSeconds: 5.0, isDoP: false))
        XCTAssertTrue(GaplessStreamFeeder.shouldCrossfade(from: trackA, to: trackC, crossfadeSeconds: 5.0, isDoP: false))
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(from: trackA, to: trackC, crossfadeSeconds: 5.0, isDoP: true))
    }

    // MARK: - NetworkRendererDiscovery Helper Tests

    func testNetworkDiscoveryNameCleaningAndSSDPParsing() {
        XCTAssertEqual(
            NetworkRendererDiscovery.cleanServiceName("AABBCCDDEEFF@Living Room HomePod", protocol: .raop),
            "Living Room HomePod"
        )
        XCTAssertEqual(
            NetworkRendererDiscovery.cleanServiceName("Studio Streamer", protocol: .airPlay),
            "Studio Streamer"
        )

        let ssdpPayload =
            "HTTP/1.1 200 OK\r\n" +
            "LOCATION: http://192.168.1.42:49152/description.xml\r\n" +
            "SERVER: Linn/1.0 UPnP/1.1 OpenHome/2.0\r\n" +
            "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n" +
            "USN: uuid:1234-5678::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"

        let renderer = NetworkRendererDiscovery.parseSSDPResponse(ssdpPayload, host: "192.168.1.42")
        XCTAssertNotNil(renderer)
        XCTAssertEqual(renderer?.rendererProtocol, .upnpDLNA)
        XCTAssertEqual(renderer?.host, "192.168.1.42")
        XCTAssertEqual(renderer?.port, 49152)
        XCTAssertEqual(renderer?.locationURL, "http://192.168.1.42:49152/description.xml")
    }

    // MARK: - Real-Time Render Pipeline Bit-Perfect & Fade Tests

    func testRealTimeRenderPipelineBitPerfectPassThroughAndPauseFade() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 4096)
        let eq = EqualizerDSP(sampleRate: 48_000.0)
        let cf = CrossfeedDSP(preset: .off, sampleRate: 48_000.0)
        let rg = ReplayGainProcessor(sampleRate: 48_000.0)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)

        let dummyTrack = Track(filePath: "/bitperfect.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        renderState.resetForNewStream(track: dummyTrack, startSeconds: 0, sampleRate: 48_000.0, isDoP: false, fadeInMs: 0.0)
        renderState.setVolume(1.0, muted: false)
        renderState.setBitPerfectAllowed(true)

        // Write exact test samples including fine 24-bit patterns into ring buffer
        let frames = 256
        let srcL: [Float] = (0..<frames).map { Float($0) / 8_388_608.0 + 0.1234567 }
        let srcR: [Float] = (0..<frames).map { -Float($0) / 8_388_608.0 - 0.6543211 }
        srcL.withUnsafeBufferPointer { lPtr in
            srcR.withUnsafeBufferPointer { rPtr in
                _ = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frames)
            }
        }

        // Render via non-interleaved stereo AudioBufferList (exact format AVAudioSourceNode provides)
        var outL = [Float](repeating: 0, count: frames)
        var outR = [Float](repeating: 0, count: frames)
        outL.withUnsafeMutableBufferPointer { lOut in
            outR.withUnsafeMutableBufferPointer { rOut in
                let abl = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(abl.unsafeMutablePointer) }
                abl[0] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(lOut.baseAddress!)
                )
                abl[1] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(rOut.baseAddress!)
                )
                renderState.render(into: abl.unsafeMutablePointer, frameCount: frames)
            }
        }

        // Bit-for-bit exact match in Bit-Perfect mode!
        for i in 0..<frames {
            XCTAssertEqual(outL[i].bitPattern, srcL[i].bitPattern)
            XCTAssertEqual(outR[i].bitPattern, srcR[i].bitPattern)
        }

        // Now verify smooth pause fade ramps cleanly from 1.0 down to 0.0
        renderState.setBitPerfectAllowed(false)
        renderState.startFade(to: 0.0, durationMs: 5.0, actionOnComplete: .pauseWhenSilent)
        let ones = [Float](repeating: 1.0, count: 512)
        ones.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 512)
        }
        var fadeL = [Float](repeating: 0, count: 512)
        var fadeR = [Float](repeating: 0, count: 512)
        fadeL.withUnsafeMutableBufferPointer { lOut in
            fadeR.withUnsafeMutableBufferPointer { rOut in
                let abl = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(abl.unsafeMutablePointer) }
                abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: UnsafeMutableRawPointer(lOut.baseAddress!))
                abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(512 * 4), mData: UnsafeMutableRawPointer(rOut.baseAddress!))
                renderState.render(into: abl.unsafeMutablePointer, frameCount: 512)
            }
        }
        XCTAssertGreaterThan(fadeL[0], 0.9)
        XCTAssertLessThan(fadeL[120], fadeL[0])
        XCTAssertEqual(fadeL[511], 0.0, accuracy: 1e-4)
    }

    // MARK: - A-B Loop Tests

    @MainActor
    func testABLoopStateAndPlaybackEngineSettingSwappingClearing() {
        // Pure ABLoopState invariants
        XCTAssertFalse(ABLoopState().isActive)
        XCTAssertFalse(ABLoopState(pointASeconds: 10.0, pointBSeconds: nil).isActive)
        XCTAssertFalse(ABLoopState(pointASeconds: nil, pointBSeconds: 20.0).isActive)
        XCTAssertFalse(ABLoopState(pointASeconds: 10.0, pointBSeconds: 10.05).isActive)
        XCTAssertTrue(ABLoopState(pointASeconds: 10.0, pointBSeconds: 10.2).isActive)

        let engine = AudioPlaybackEngine()
        XCTAssertFalse(engine.abLoop.isActive)
        XCTAssertNil(engine.abLoop.pointASeconds)
        XCTAssertNil(engine.abLoop.pointBSeconds)

        // Default point A uses currentTimeSeconds (0.0)
        engine.setLoopPointA()
        XCTAssertEqual(engine.abLoop.pointASeconds ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertNil(engine.abLoop.pointBSeconds)
        XCTAssertFalse(engine.abLoop.isActive)

        // Explicit A then B
        engine.setLoopPointA(12.5)
        engine.setLoopPointB(28.0)
        XCTAssertEqual(engine.abLoop.pointASeconds ?? -1, 12.5, accuracy: 1e-6)
        XCTAssertEqual(engine.abLoop.pointBSeconds ?? -1, 28.0, accuracy: 1e-6)
        XCTAssertTrue(engine.abLoop.isActive)

        // Setting B < A swaps A and B automatically
        engine.clearABLoop()
        XCTAssertFalse(engine.abLoop.isActive)
        XCTAssertNil(engine.abLoop.pointASeconds)
        XCTAssertNil(engine.abLoop.pointBSeconds)

        engine.setLoopPointA(45.0)
        engine.setLoopPointB(15.0)
        XCTAssertEqual(engine.abLoop.pointASeconds ?? -1, 15.0, accuracy: 1e-6)
        XCTAssertEqual(engine.abLoop.pointBSeconds ?? -1, 45.0, accuracy: 1e-6)
        XCTAssertTrue(engine.abLoop.isActive)

        // Moving A past existing B swaps cleanly
        engine.setLoopPointA(60.0)
        XCTAssertEqual(engine.abLoop.pointASeconds ?? -1, 45.0, accuracy: 1e-6)
        XCTAssertEqual(engine.abLoop.pointBSeconds ?? -1, 60.0, accuracy: 1e-6)
        XCTAssertTrue(engine.abLoop.isActive)

        // Negative values clamp to 0.0
        engine.clearABLoop()
        engine.setLoopPointA(-5.0)
        XCTAssertEqual(engine.abLoop.pointASeconds ?? -1, 0.0, accuracy: 1e-6)

        engine.clearABLoop()
        XCTAssertEqual(engine.abLoop, ABLoopState())
    }

    // MARK: - Direct CoreAudio HAL Integer & Bit-Exact DoP Packing Tests

    /// Many devices offer each format twice. In the one that cannot be mixed, every other app falls silent.
    func testTheDeviceFormatLeavesOtherAppsAudible() {
        func offer(_ bits: UInt32, channels: UInt32 = 2, rate: Double = 176_400, flags: AudioFormatFlags = 0) -> AudioStreamRangedDescription {
            let size = bits / 8 * channels
            return AudioStreamRangedDescription(
                mFormat: AudioStreamBasicDescription(
                    mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | flags,
                    mBytesPerPacket: size, mFramesPerPacket: 1, mBytesPerFrame: size, mChannelsPerFrame: channels,
                    mBitsPerChannel: bits, mReserved: 0
                ),
                mSampleRateRange: AudioValueRange(mMinimum: rate, mMaximum: rate)
            )
        }
        let alone = kAudioFormatFlagIsNonMixable
        let offers = [offer(16), offer(24, flags: alone), offer(24, rate: 44_100), offer(24, channels: 8), offer(32), offer(24)]
        let best = AudioHALOutputStream.bestPhysicalFormat(among: offers, targetRate: 176_400, preferredBits: 24)
        XCTAssertEqual(best?.mBitsPerChannel, 24)
        XCTAssertEqual(best?.mChannelsPerFrame, 2)
        XCTAssertEqual(best?.mSampleRate, 176_400)
        XCTAssertEqual((best?.mFormatFlags ?? alone) & alone, 0)
        // It is still taken when the device has nothing else.
        let only = AudioHALOutputStream.bestPhysicalFormat(among: [offer(16), offer(24, flags: alone)], targetRate: 176_400, preferredBits: 24)
        XCTAssertEqual(only?.mBitsPerChannel, 24)
        XCTAssertNil(AudioHALOutputStream.bestPhysicalFormat(among: [offer(16)], targetRate: 176_400, preferredBits: 24))
    }

    func testAudioHALOutputStream24BitAnd32BitPCMAndDoPBitExactPacking() {
        // 1. Verify ASBD signed integer packed flags for 24-bit and 32-bit HAL stream formats
        let asbd24 = AudioHALIntegerFormat.int24Packed.makeStreamDescription(sampleRate: 176_400)
        XCTAssertEqual(asbd24.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(asbd24.mFormatFlags, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked)
        XCTAssertEqual(asbd24.mBitsPerChannel, 24)
        XCTAssertEqual(asbd24.mBytesPerFrame, 6)
        XCTAssertEqual(asbd24.mChannelsPerFrame, 2)
        XCTAssertEqual(asbd24.mSampleRate, 176_400)

        let asbd32 = AudioHALIntegerFormat.int32Packed.makeStreamDescription(sampleRate: 192_000)
        XCTAssertEqual(asbd32.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(asbd32.mFormatFlags, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked)
        XCTAssertEqual(asbd32.mBitsPerChannel, 32)
        XCTAssertEqual(asbd32.mBytesPerFrame, 8)

        // 2. Bit-exact 24-bit signed integer PCM round-trip through Float32 -> packed 24-bit & 32-bit integer
        let testSigned24Values: [Int32] = [
            -8_388_608, // -2^23 (0x800000)
            -4_194_304,
            -1_234_567,
            -1,         // 0xFFFFFF
            0,
            1,          // 0x000001
            3_141_592,
            8_388_607   // +2^23 - 1 (0x7FFFFF)
        ]
        let pcmL = testSigned24Values.map { Float($0) / 8_388_608.0 }
        let pcmR = testSigned24Values.reversed().map { Float($0) / 8_388_608.0 }

        var packed24 = [UInt8](repeating: 0, count: pcmL.count * 6)
        pcmL.withUnsafeBufferPointer { lPtr in
            pcmR.withUnsafeBufferPointer { rPtr in
                packed24.withUnsafeMutableBufferPointer { dst in
                    AudioHALOutputStream.packStereoFloatToInterleavedInt24(
                        left: lPtr.baseAddress!,
                        right: rPtr.baseAddress!,
                        frameCount: pcmL.count,
                        isDoP: false,
                        destination: dst.baseAddress!
                    )
                }
            }
        }
        packed24.withUnsafeBufferPointer { src in
            for i in 0..<pcmL.count {
                let expectedL = UInt32(bitPattern: testSigned24Values[i]) & 0x00FF_FFFF
                let expectedR = UInt32(bitPattern: testSigned24Values[pcmL.count - 1 - i]) & 0x00FF_FFFF
                XCTAssertEqual(AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2), expectedL)
                XCTAssertEqual(AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2 + 1), expectedR)
            }
        }

        // 3. Full end-to-end DoP v1.1 (0x05 / 0xFA) round-trip through RingBuffer + AudioRenderState.renderDirectHALInteger
        let frames = 64
        let dsdPatterns: [(UInt8, UInt8)] = [
            (0x00, 0x00), (0xFF, 0xFF), (0x69, 0x69), (0xAA, 0x55),
            (0x01, 0x80), (0x7F, 0xFE), (0x12, 0x34), (0xDE, 0xAD)
        ]
        var expectedDoPL = [UInt32]()
        var expectedDoPR = [UInt32]()
        var floatDoPL = [Float]()
        var floatDoPR = [Float]()

        for i in 0..<frames {
            let marker: UInt8 = (i % 2 == 0) ? 0x05 : 0xFA
            let patL = dsdPatterns[i % dsdPatterns.count]
            let patR = dsdPatterns[(i + 3) % dsdPatterns.count]
            let wL = DSDDecoder.packDoPSample24(marker: marker, firstByteMSB: patL.0, secondByteMSB: patL.1)
            let wR = DSDDecoder.packDoPSample24(marker: marker, firstByteMSB: patR.0, secondByteMSB: patR.1)
            expectedDoPL.append(wL)
            expectedDoPR.append(wR)
            floatDoPL.append(DSDDecoder.dopWord24ToFloat(wL))
            floatDoPR.append(DSDDecoder.dopWord24ToFloat(wR))
        }

        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 1024)
        let eq = EqualizerDSP(sampleRate: 176_400.0)
        eq.isEnabled = true // Even if EQ is enabled, DoP must bypass all DSP!
        let cf = CrossfeedDSP(preset: .default, sampleRate: 176_400.0)
        let rg = ReplayGainProcessor(sampleRate: 176_400.0)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)
        let dsdTrack = Track(filePath: "/sacd.dsf", format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true)
        renderState.resetForNewStream(track: dsdTrack, startSeconds: 0, sampleRate: 176_400.0, isDoP: true, fadeInMs: 35.0)
        renderState.setVolume(0.25, muted: false) // DoP must ignore software volume attenuation!

        // Test 24-bit packed HAL AudioBufferList render
        floatDoPL.withUnsafeBufferPointer { lPtr in
            floatDoPR.withUnsafeBufferPointer { rPtr in
                _ = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frames)
            }
        }
        var halBytes24 = [UInt8](repeating: 0, count: frames * 6)
        halBytes24.withUnsafeMutableBufferPointer { dst in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(dst.count),
                    mData: UnsafeMutableRawPointer(dst.baseAddress!)
                )
            )
            renderState.renderDirectHALInteger(into: &abl, frameCount: frames, format: .int24Packed)
        }
        halBytes24.withUnsafeBufferPointer { src in
            for i in 0..<frames {
                let expectedMarker: UInt32 = (i % 2 == 0) ? 0x05 : 0xFA
                let outL = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2)
                let outR = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2 + 1)
                XCTAssertEqual(outL, expectedDoPL[i], "Left 24-bit DoP frame \(i) corrupted")
                XCTAssertEqual(outR, expectedDoPR[i], "Right 24-bit DoP frame \(i) corrupted")
                XCTAssertEqual((outL >> 16) & 0xFF, expectedMarker)
                XCTAssertEqual((outR >> 16) & 0xFF, expectedMarker)
            }
        }

        // Test 32-bit packed HAL AudioBufferList render (DoP v1.1 left-aligned in bits 31..8, bits 7..0 == 0x00)
        floatDoPL.withUnsafeBufferPointer { lPtr in
            floatDoPR.withUnsafeBufferPointer { rPtr in
                _ = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frames)
            }
        }
        var halInts32 = [Int32](repeating: 0, count: frames * 2)
        halInts32.withUnsafeMutableBufferPointer { dst in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(dst.count * MemoryLayout<Int32>.size),
                    mData: UnsafeMutableRawPointer(dst.baseAddress!)
                )
            )
            renderState.renderDirectHALInteger(into: &abl, frameCount: frames, format: .int32Packed)
        }
        halInts32.withUnsafeBufferPointer { src in
            for i in 0..<frames {
                let expectedMarker: UInt32 = (i % 2 == 0) ? 0x05 : 0xFA
                let rawL = UInt32(bitPattern: src[i * 2])
                let rawR = UInt32(bitPattern: src[i * 2 + 1])
                XCTAssertEqual(rawL & 0xFF, 0x00, "DoP 32-bit LSB must be zero-padded")
                XCTAssertEqual(rawR & 0xFF, 0x00, "DoP 32-bit LSB must be zero-padded")
                let wordL = AudioHALOutputStream.unpackInterleavedInt32Top24Word(from: src.baseAddress!, sampleIndex: i * 2)
                let wordR = AudioHALOutputStream.unpackInterleavedInt32Top24Word(from: src.baseAddress!, sampleIndex: i * 2 + 1)
                XCTAssertEqual(wordL, expectedDoPL[i])
                XCTAssertEqual(wordR, expectedDoPR[i])
                XCTAssertEqual((wordL >> 16) & 0xFF, expectedMarker)
                XCTAssertEqual((wordR >> 16) & 0xFF, expectedMarker)
            }
        }

        // 4. Verify AudioHALOutputStream propagates real errors for invalid AudioDeviceIDs instead of ignoring them
        XCTAssertThrowsError(
            try AudioHALOutputStream(
                deviceID: AudioDeviceID(kAudioObjectUnknown),
                sampleRate: 44_100,
                renderHandler: { _, _, _ in noErr }
            )
        )
        XCTAssertThrowsError(
            try AudioHALOutputStream(
                deviceID: AudioDeviceID(0x7FFF_FFFF),
                sampleRate: 44_100,
                renderHandler: { _, _, _ in noErr }
            )
        )
    }

    // MARK: - Live ReplayGain Thread-Safe Update Tests

    @MainActor
    func testLiveReplayGainSettingsUpdatePropagatesToReaderBoxAndProcessor() {
        let engine = AudioPlaybackEngine()

        // Default snapshot matches initial engine properties
        let initial = engine.liveReplayGainSnapshot()
        XCTAssertEqual(initial.settings, engine.replayGainSettings)
        XCTAssertTrue(initial.isSequentialAlbumPlayback)

        // Updating replayGainSettings updates the NSLock-protected reader box immediately
        let updatedRG = ReplayGainSettings(
            mode: .track,
            preampDb: 2.5,
            nonReplayGainPreampDb: -3.0,
            preventClipping: false
        )
        engine.replayGainSettings = updatedRG
        engine.isSequentialAlbumPlayback = false

        let afterUpdate = engine.liveReplayGainSnapshot()
        XCTAssertEqual(afterUpdate.settings, updatedRG)
        XCTAssertFalse(afterUpdate.isSequentialAlbumPlayback)

        // Verify live computation reflects updated settings (never stale initial values)
        let track = Track(
            filePath: "/rg-live.flac",
            format: .flac,
            replayGainTrackDb: -8.5,
            replayGainTrackPeak: 0.9,
            replayGainAlbumDb: -4.0,
            replayGainAlbumPeak: 0.95
        )
        let trackComp = ReplayGainProcessor.compute(
            track: track,
            settings: afterUpdate.settings,
            isSequentialAlbumPlayback: afterUpdate.isSequentialAlbumPlayback
        )
        XCTAssertEqual(trackComp.sourceModeUsed, .track)
        XCTAssertEqual(trackComp.appliedGainDb, -6.0, accuracy: 0.01) // -8.5 + 2.5 preamp

        // Switch live to .auto + sequential album playback -> must immediately switch to album gain
        engine.replayGainSettings = ReplayGainSettings(mode: .auto, preampDb: 0.0, preventClipping: true)
        engine.isSequentialAlbumPlayback = true
        let albumSnap = engine.liveReplayGainSnapshot()
        let albumComp = ReplayGainProcessor.compute(
            track: track,
            settings: albumSnap.settings,
            isSequentialAlbumPlayback: albumSnap.isSequentialAlbumPlayback
        )
        XCTAssertEqual(albumComp.sourceModeUsed, .album)
        XCTAssertEqual(albumComp.appliedGainDb, -4.0, accuracy: 0.01)

        // Switch live to .off -> unity pass-through
        engine.replayGainSettings = ReplayGainSettings(mode: .off)
        let offSnap = engine.liveReplayGainSnapshot()
        let offComp = ReplayGainProcessor.compute(
            track: track,
            settings: offSnap.settings,
            isSequentialAlbumPlayback: offSnap.isSequentialAlbumPlayback
        )
        XCTAssertFalse(offComp.isActive)
        XCTAssertEqual(offComp.linearGain, 1.0, accuracy: 1e-6)
    }

    // MARK: - Output Device Disconnect Safety & Lossy Gapless / VBR Seek Verification

    @MainActor
    func testOutputDeviceDisconnectPausesPlaybackByDefault() {
        let engine = AudioPlaybackEngine()
        XCTAssertTrue(engine.pauseOnOutputDeviceDisconnect, "macOS engine must default to pausing on headphone/DAC unplug")

        var pausedNoticeFired = false
        engine.onOutputDeviceDisconnectedPause = { _ in
            pausedNoticeFired = true
        }

        // Verify preference propagation disables/enables cleanly
        var prefs = AppPreferences()
        XCTAssertTrue(prefs.pauseOnOutputDeviceDisconnect)
        prefs.pauseOnOutputDeviceDisconnect = false
        engine.applyPreferences(prefs)
        XCTAssertFalse(engine.pauseOnOutputDeviceDisconnect)

        prefs.pauseOnOutputDeviceDisconnect = true
        engine.applyPreferences(prefs)
        XCTAssertTrue(engine.pauseOnOutputDeviceDisconnect)
        XCTAssertFalse(pausedNoticeFired)
    }

    func testGaplessMP3AndAACDecodingAndVBRSeekAccuracy() throws {
        // Locate ffmpeg if installed (standard on dev Mac & CI runners)
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        guard let ffmpegPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("ffmpeg not installed; skipping LAME MP3 / AAC / VBR seek test")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-vbr-gapless-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func runFFmpeg(_ args: [String]) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegPath)
            proc.arguments = ["-hide_banner", "-loglevel", "error", "-y"] + args
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "ffmpeg failed with args: \(args)")
        }

        // 1. VBR LAME MP3 (4 seconds, 440 Hz tone) with Xing/LAME header
        let vbrMP3 = dir.appendingPathComponent("vbr_lame.mp3")
        try runFFmpeg([
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=4.0",
            "-c:a", "libmp3lame", "-q:a", "2", vbrMP3.path
        ])

        let mp3Decoder = try AudioDecoderFactory.open(url: vbrMP3)
        XCTAssertEqual(mp3Decoder.format.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(mp3Decoder.format.durationSeconds, 4.0, accuracy: 0.15)

        // Seek to 2.0s in VBR MP3 and verify continuous non-silent PCM decode
        try mp3Decoder.seek(toFrame: Int64(2.0 * mp3Decoder.format.sampleRate))
        var interleaved = [Float](repeating: 0, count: 4096 * max(1, mp3Decoder.format.channels))
        let readMP3 = try interleaved.withUnsafeMutableBufferPointer { buf in
            try mp3Decoder.readFrames(into: buf.baseAddress!, maxFrames: 4096)
        }
        XCTAssertGreaterThan(readMP3, 1024)
        let maxAmpMP3 = interleaved.prefix(readMP3 * max(1, mp3Decoder.format.channels)).map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(maxAmpMP3, 0.05, "VBR MP3 seek at 2.0s must decode audible tone")
        mp3Decoder.close()

        // 2. AAC M4A (3 seconds, 880 Hz tone) with iTunSMPB/edts priming metadata
        let aacM4A = dir.appendingPathComponent("gapless_aac.m4a")
        try runFFmpeg([
            "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=44100:duration=3.0",
            "-c:a", "aac", "-b:a", "192k", aacM4A.path
        ])

        let aacDecoder = try AudioDecoderFactory.open(url: aacM4A)
        XCTAssertEqual(aacDecoder.format.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(aacDecoder.format.durationSeconds, 3.0, accuracy: 0.15)
        try aacDecoder.seek(toFrame: Int64(1.5 * aacDecoder.format.sampleRate))
        var aacInterleaved = [Float](repeating: 0, count: 4096 * max(1, aacDecoder.format.channels))
        let readAAC = try aacInterleaved.withUnsafeMutableBufferPointer { buf in
            try aacDecoder.readFrames(into: buf.baseAddress!, maxFrames: 4096)
        }
        XCTAssertGreaterThan(readAAC, 1024)
        let maxAmpAAC = aacInterleaved.prefix(readAAC * max(1, aacDecoder.format.channels)).map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(maxAmpAAC, 0.05, "AAC M4A seek at 1.5s must decode audible tone")
        aacDecoder.close()
    }
}
