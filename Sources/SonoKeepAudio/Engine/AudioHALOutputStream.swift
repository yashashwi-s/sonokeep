import Foundation
#if os(macOS)
import CoreAudio
#else
import AVFoundation
#endif
import AudioToolbox
import SonoKeepCore

/// Interleaved signed integer PCM stream format used for direct CoreAudio AUHAL bit-perfect & DoP output.
public enum AudioHALIntegerFormat: String, Sendable, Equatable, CaseIterable {
    /// Interleaved 24-bit signed integer packed (3 bytes/sample, 6 bytes/stereo frame, little-endian).
    case int24Packed
    /// Interleaved 32-bit signed integer packed (4 bytes/sample, 8 bytes/stereo frame, little-endian;
    /// 24-bit PCM & DoP v1.1 words sit left-aligned in bits 31..8 with bits 7..0 zero-padded).
    case int32Packed

    public var bitsPerChannel: UInt32 {
        switch self {
        case .int24Packed: return 24
        case .int32Packed: return 32
        }
    }

    public var bytesPerSample: Int {
        switch self {
        case .int24Packed: return 3
        case .int32Packed: return 4
        }
    }

    public var bytesPerStereoFrame: Int {
        bytesPerSample * 2
    }

    public var displayName: String {
        switch self {
        case .int24Packed: return String(localized: "Direct HAL 24-bit Signed Integer")
        case .int32Packed: return String(localized: "Direct HAL 32-bit Signed Integer")
        }
    }

    /// Constructs the CoreAudio `AudioStreamBasicDescription` for packed signed integer interleaved Linear PCM.
    public func makeStreamDescription(sampleRate: Double, channels: UInt32 = 2) -> AudioStreamBasicDescription {
        let clampedChannels = max(1, channels)
        let bytesPerFrame = UInt32(bytesPerSample) * clampedChannels
        return AudioStreamBasicDescription(
            mSampleRate: max(8000.0, sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: clampedChannels,
            mBitsPerChannel: bitsPerChannel,
            mReserved: 0
        )
    }
}

/// Verified live hardware physical stream format and nominal sample rate read back from CoreAudio HAL.
public struct AudioHALVerifiedHardwareState: Sendable, Equatable {
    public let streamID: AudioStreamID
    public let physicalFormatID: AudioFormatID
    public let physicalFormatFlags: AudioFormatFlags
    public let physicalSampleRate: Double
    public let physicalChannels: UInt32
    public let physicalBitsPerChannel: UInt32
    public let isPhysicalSignedInteger: Bool
    public let isPhysicalFormatVerified: Bool
    public let verifiedNominalSampleRate: Double?
    public let didModifyPhysicalFormat: Bool

    public static let unverified = AudioHALVerifiedHardwareState()

    public init(
        streamID: AudioStreamID = AudioStreamID(0),
        physicalFormatID: AudioFormatID = 0,
        physicalFormatFlags: AudioFormatFlags = 0,
        physicalSampleRate: Double = 0,
        physicalChannels: UInt32 = 0,
        physicalBitsPerChannel: UInt32 = 0,
        isPhysicalSignedInteger: Bool = false,
        isPhysicalFormatVerified: Bool = false,
        verifiedNominalSampleRate: Double? = nil,
        didModifyPhysicalFormat: Bool = false
    ) {
        self.streamID = streamID
        self.physicalFormatID = physicalFormatID
        self.physicalFormatFlags = physicalFormatFlags
        self.physicalSampleRate = physicalSampleRate
        self.physicalChannels = physicalChannels
        self.physicalBitsPerChannel = physicalBitsPerChannel
        self.isPhysicalSignedInteger = isPhysicalSignedInteger
        self.isPhysicalFormatVerified = isPhysicalFormatVerified
        self.verifiedNominalSampleRate = verifiedNominalSampleRate
        self.didModifyPhysicalFormat = didModifyPhysicalFormat
    }

    public static func verifiedSignedInteger(
        bitsPerChannel: UInt32 = 24,
        sampleRate: Double,
        channels: UInt32 = 2,
        streamID: AudioStreamID = 1,
        didModifyPhysicalFormat: Bool = false
    ) -> AudioHALVerifiedHardwareState {
        AudioHALVerifiedHardwareState(
            streamID: streamID,
            physicalFormatID: kAudioFormatLinearPCM,
            physicalFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            physicalSampleRate: sampleRate,
            physicalChannels: channels,
            physicalBitsPerChannel: bitsPerChannel,
            isPhysicalSignedInteger: true,
            isPhysicalFormatVerified: true,
            verifiedNominalSampleRate: sampleRate,
            didModifyPhysicalFormat: didModifyPhysicalFormat
        )
    }

    /// True when the physical HAL stream is verified Linear PCM signed integer with >= 24 bits/channel.
    public var supportsBitExact24BitOutput: Bool {
        isPhysicalFormatVerified && isPhysicalSignedInteger && physicalBitsPerChannel >= 24
    }
}

/// Real-time render callback signature invoked directly by CoreAudio's AUHAL output thread.
public typealias DirectHALRenderCallback = @Sendable (
    _ frameCount: Int,
    _ format: AudioHALIntegerFormat,
    _ ioData: UnsafeMutablePointer<AudioBufferList>
) -> OSStatus

/// Direct CoreAudio `kAudioUnitSubType_HALOutput` wrapper bound explicitly to a chosen `AudioDeviceID`,
/// configured for interleaved 24-bit or 32-bit signed integer Linear PCM (`kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked`).
///
/// Completely bypasses `AVAudioEngine.mainMixerNode` Float32 mixing so USB DACs receive bit-exact
/// PCM samples and uncorrupted DoP v1.1 (`0x05`/`0xFA` marker) frames.
public final class AudioHALOutputStream: @unchecked Sendable {
    public let deviceID: AudioDeviceID
    public let sampleRate: Double
    public private(set) var activeFormat: AudioHALIntegerFormat
    public private(set) var streamDescription: AudioStreamBasicDescription
    public private(set) var verifiedHardwareState: AudioHALVerifiedHardwareState = .unverified

    #if os(macOS)
    private let lifecycleLock = NSLock()
    private var audioUnit: AudioUnit?
    private var _isRunning: Bool = false
    private var modifiedStreamID: AudioStreamID?
    private var originalPhysicalFormat: AudioStreamBasicDescription?
    private let renderHandler: DirectHALRenderCallback

    public var isRunning: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return _isRunning
    }

    /// Creates and initializes a direct CoreAudio AUHAL integer output unit bound explicitly to `deviceID`.
    /// Propagates real CoreAudio `OSStatus` errors if device binding, integer stream format negotiation,
    /// or AUHAL initialization is rejected by the hardware/driver.
    public init(
        deviceID: AudioDeviceID,
        sampleRate: Double,
        preferredFormat: AudioHALIntegerFormat? = nil,
        sourceBitDepth: Int = 24,
        isDoP: Bool = false,
        renderHandler: @escaping DirectHALRenderCallback
    ) throws {
        guard deviceID != kAudioObjectUnknown else {
            throw SonoKeepError.audioEngineError(String(localized: "Cannot open direct HAL output for unknown AudioDeviceID (0)"))
        }

        let clampedRate = max(8000.0, sampleRate)
        let candidateFormats: [AudioHALIntegerFormat]
        if let preferred = preferredFormat {
            candidateFormats = [preferred]
        } else if !isDoP && sourceBitDepth >= 32 {
            candidateFormats = [.int32Packed, .int24Packed]
        } else {
            candidateFormats = [.int24Packed, .int32Packed]
        }

        let initialFormat = candidateFormats[0]
        self.deviceID = deviceID
        self.sampleRate = clampedRate
        self.activeFormat = initialFormat
        self.streamDescription = initialFormat.makeStreamDescription(sampleRate: clampedRate, channels: 2)
        self.renderHandler = renderHandler

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw SonoKeepError.audioEngineError(String(localized: "CoreAudio kAudioUnitSubType_HALOutput component not found"))
        }

        var rawUnit: AudioUnit?
        let newStatus = AudioComponentInstanceNew(component, &rawUnit)
        guard newStatus == noErr, let unit = rawUnit else {
            throw SonoKeepError.audioEngineError(String(localized: "AudioComponentInstanceNew(HALOutput) failed (OSStatus \(String(newStatus)))"))
        }

        // Ensure AUHAL and any modified physical stream format are cleaned up on initialization failure
        var didCompleteInit = false
        var localModifiedStreamID: AudioStreamID? = nil
        var localOriginalPhysicalFormat: AudioStreamBasicDescription? = nil
        defer {
            if !didCompleteInit {
                var emptyCB = AURenderCallbackStruct(inputProc: nil, inputProcRefCon: nil)
                _ = AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_SetRenderCallback,
                    kAudioUnitScope_Input,
                    0,
                    &emptyCB,
                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)
                )
                AudioUnitUninitialize(unit)
                AudioComponentInstanceDispose(unit)
                if let streamID = localModifiedStreamID, let origFmt = localOriginalPhysicalFormat {
                    _ = Self.setPhysicalFormat(origFmt, on: streamID)
                }
            }
        }

        // Negotiate physical HAL stream format (preferring signed integer >= 24-bit at clampedRate)
        let preferredPhysicalBits: UInt32 = (!isDoP && sourceBitDepth >= 32) ? 32 : 24
        if let neg = Self.negotiatePhysicalIntegerFormat(
            deviceID: deviceID,
            targetRate: clampedRate,
            preferredBits: preferredPhysicalBits
        ) {
            if neg.didModify {
                localModifiedStreamID = neg.streamID
                localOriginalPhysicalFormat = neg.originalFormat
            }
        }

        // Enable output on bus 0 and explicitly disable input on bus 1
        var enableOutput: UInt32 = 1
        let outEnableStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &enableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard outEnableStatus == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to enable HAL output bus (OSStatus \(String(outEnableStatus)))"))
        }

        var enableInput: UInt32 = 0
        let inDisableStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard inDisableStatus == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to disable HAL input bus (OSStatus \(String(inDisableStatus)))"))
        }

        // Bind explicitly to the target AudioDeviceID (never silently ignore errors!)
        var targetDeviceID = deviceID
        let bindStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &targetDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard bindStatus == noErr else {
            throw SonoKeepError.audioEngineError(
                String(localized: "Failed to bind HALOutput AudioUnit to device \(String(deviceID)) (OSStatus \(String(bindStatus)))")
            )
        }

        // Install render callback BEFORE AudioUnitInitialize per Apple AUHAL lifecycle requirements
        var callbackStruct = AURenderCallbackStruct(
            inputProc: Self.halRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let cbStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard cbStatus == noErr else {
            throw SonoKeepError.audioEngineError(
                String(localized: "Failed to install HALOutput render callback (OSStatus \(String(cbStatus)))")
            )
        }

        // Negotiate packed signed integer stream format on bus 0 input scope
        var negotiated = false
        var lastErrorStatus: OSStatus = noErr

        for candidate in candidateFormats {
            var asbd = candidate.makeStreamDescription(sampleRate: clampedRate, channels: 2)
            let fmtStatus = AudioUnitSetProperty(
                unit,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Input,
                0,
                &asbd,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            )
            guard fmtStatus == noErr else {
                lastErrorStatus = fmtStatus
                continue
            }

            self.activeFormat = candidate
            self.streamDescription = asbd

            let initStatus = AudioUnitInitialize(unit)
            if initStatus == noErr {
                negotiated = true
                break
            } else {
                lastErrorStatus = initStatus
                AudioUnitUninitialize(unit)
            }
        }

        guard negotiated else {
            throw SonoKeepError.audioEngineError(
                String(localized: "Device \(String(deviceID)) rejected direct integer HAL stream format at \(String(clampedRate)) Hz (OSStatus \(String(lastErrorStatus)))")
            )
        }

        // Read back live physical HAL stream format and live nominal sample rate to verify hardware state
        let verifiedState = Self.readVerifiedHardwareState(
            deviceID: deviceID,
            expectedRate: clampedRate,
            didModifyPhysicalFormat: localOriginalPhysicalFormat != nil
        )
        if isDoP && !verifiedState.supportsBitExact24BitOutput {
            throw SonoKeepError.audioEngineError(
                String(localized: "Device \(String(deviceID)) physical HAL stream format is not verified 24-bit or 32-bit signed integer; refusing DoP output")
            )
        }

        self.verifiedHardwareState = verifiedState
        self.modifiedStreamID = localModifiedStreamID
        self.originalPhysicalFormat = localOriginalPhysicalFormat
        self.audioUnit = unit
        didCompleteInit = true
    }

    deinit {
        close()
    }

    /// Starts real-time audio pull on the direct HAL output unit.
    public func start() throws {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard let unit = audioUnit else {
            throw SonoKeepError.audioEngineError(String(localized: "Cannot start closed AudioHALOutputStream"))
        }
        guard !_isRunning else { return }
        let status = AudioOutputUnitStart(unit)
        guard status == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "AudioOutputUnitStart failed (OSStatus \(String(status)))"))
        }
        _isRunning = true
    }

    /// The device still runs at the rate and with the bits that DoP needs. Asks the device.
    public var deviceStillTakesDoP: Bool {
        Self.readVerifiedHardwareState(deviceID: deviceID, expectedRate: sampleRate).supportsBitExact24BitOutput
    }

    /// Pauses real-time pull while keeping the HAL unit initialized for instantaneous resume.
    public func pause() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard let unit = audioUnit, _isRunning else { return }
        _ = AudioOutputUnitStop(unit)
        _isRunning = false
    }

    /// Stops audio output, clears the render callback, uninitializes, disposes the HAL AudioUnit,
    /// and restores the device's original physical HAL format if it was modified.
    public func close() {
        lifecycleLock.lock()
        let unit = audioUnit
        audioUnit = nil
        _isRunning = false
        let restoreStreamID = modifiedStreamID
        let restoreFormat = originalPhysicalFormat
        modifiedStreamID = nil
        originalPhysicalFormat = nil
        lifecycleLock.unlock()

        if let unit {
            // AudioOutputUnitStop waits synchronously for any in-flight real-time callback to return
            _ = AudioOutputUnitStop(unit)
            var emptyCB = AURenderCallbackStruct(inputProc: nil, inputProcRefCon: nil)
            _ = AudioUnitSetProperty(
                unit,
                kAudioUnitProperty_SetRenderCallback,
                kAudioUnitScope_Input,
                0,
                &emptyCB,
                UInt32(MemoryLayout<AURenderCallbackStruct>.size)
            )
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }

        if let streamID = restoreStreamID, let origFmt = restoreFormat {
            _ = Self.setPhysicalFormat(origFmt, on: streamID)
        }
    }

    // MARK: - Physical HAL Format Negotiation & Live Hardware Verification

    private static func firstOutputStreamID(deviceID: AudioDeviceID) -> AudioStreamID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioStreamID>.size) else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioStreamID>.size
        var streams = [AudioStreamID](repeating: AudioStreamID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &streams) == noErr else {
            return nil
        }
        return streams.first { $0 != AudioStreamID(kAudioObjectUnknown) }
    }

    private static func currentPhysicalFormat(streamID: AudioStreamID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(streamID, &address) else { return nil }
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        return asbd
    }

    @discardableResult
    private static func setPhysicalFormat(_ format: AudioStreamBasicDescription, on streamID: AudioStreamID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(streamID, &address) else { return false }
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(streamID, &address, &settable) == noErr,
              settable.boolValue else {
            return false
        }
        var mutable = format
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectSetPropertyData(streamID, &address, 0, nil, size, &mutable) == noErr else { return false }
        // The device changes a moment later. Reading the format before that refuses DoP to a DAC that takes it, or
        // takes the format of the last song, which is about to be put back, for the one that stays.
        for _ in 0..<30 {
            guard let live = currentPhysicalFormat(streamID: streamID),
                  live.mBitsPerChannel != format.mBitsPerChannel || live.mChannelsPerFrame != format.mChannelsPerFrame
                      || (live.mFormatFlags ^ format.mFormatFlags) & kAudioFormatFlagIsFloat != 0
                      || abs(live.mSampleRate - format.mSampleRate) >= 1.0 else { break }
            usleep(10_000)
        }
        return true
    }

    private static func isSignedIntegerLinearPCM(_ asbd: AudioStreamBasicDescription) -> Bool {
        asbd.mFormatID == kAudioFormatLinearPCM
            && (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
            && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) == 0
    }

    /// The whole-number format of at least 24 bits at `targetRate` that fits best: stereo first, then the bits asked for.
    static func bestPhysicalFormat(
        among ranged: [AudioStreamRangedDescription],
        targetRate: Double,
        preferredBits: UInt32
    ) -> AudioStreamBasicDescription? {
        var bestCandidate: AudioStreamBasicDescription?
        var bestScore = Int.min

        for entry in ranged {
            let fmt = entry.mFormat
            guard isSignedIntegerLinearPCM(fmt),
                  fmt.mBitsPerChannel >= 24,
                  fmt.mChannelsPerFrame >= 2 else {
                continue
            }

            let rateMatches: Bool
            if fmt.mSampleRate == kAudioStreamAnyRate || fmt.mSampleRate == 0 {
                rateMatches = targetRate >= entry.mSampleRateRange.mMinimum - 0.5
                    && targetRate <= entry.mSampleRateRange.mMaximum + 0.5
            } else {
                rateMatches = abs(fmt.mSampleRate - targetRate) < 1.0
            }
            guard rateMatches else { continue }

            var score = 0
            if fmt.mChannelsPerFrame == 2 { score += 100 }
            if fmt.mBitsPerChannel == preferredBits {
                score += 50
            } else if fmt.mBitsPerChannel >= 24 {
                score += 25
            }
            if (fmt.mFormatFlags & kAudioFormatFlagIsPacked) != 0 {
                score += 10
            }
            // A format that cannot be mixed silences every other app, also while paused or without Exclusive Mode.
            if (fmt.mFormatFlags & kAudioFormatFlagIsNonMixable) != 0 { score -= 200 }
            if score > bestScore {
                bestScore = score
                var resolved = fmt
                resolved.mSampleRate = targetRate
                bestCandidate = resolved
            }
        }
        return bestCandidate
    }

    private static func negotiatePhysicalIntegerFormat(
        deviceID: AudioDeviceID,
        targetRate: Double,
        preferredBits: UInt32
    ) -> (streamID: AudioStreamID, originalFormat: AudioStreamBasicDescription, didModify: Bool)? {
        guard let streamID = firstOutputStreamID(deviceID: deviceID),
              let original = currentPhysicalFormat(streamID: streamID) else {
            return nil
        }

        // If current physical format already matches signed integer >= 24-bit at targetRate (and preferredBits), keep it
        if isSignedIntegerLinearPCM(original),
           original.mBitsPerChannel >= preferredBits,
           original.mBitsPerChannel >= 24,
           abs(original.mSampleRate - targetRate) < 1.0 {
            return (streamID, original, false)
        }

        var availAddress = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(streamID, &availAddress, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioStreamRangedDescription>.size) else {
            return (streamID, original, false)
        }

        let count = Int(dataSize) / MemoryLayout<AudioStreamRangedDescription>.size
        var ranged = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(), count: count)
        guard AudioObjectGetPropertyData(streamID, &availAddress, 0, nil, &dataSize, &ranged) == noErr else {
            return (streamID, original, false)
        }

        guard let targetFmt = bestPhysicalFormat(among: ranged, targetRate: targetRate, preferredBits: preferredBits) else {
            return (streamID, original, false)
        }

        if setPhysicalFormat(targetFmt, on: streamID) {
            return (streamID, original, true)
        }
        return (streamID, original, false)
    }

    public static func readVerifiedHardwareState(
        deviceID: AudioDeviceID,
        expectedRate: Double? = nil,
        didModifyPhysicalFormat: Bool = false
    ) -> AudioHALVerifiedHardwareState {
        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var liveRate: Float64 = 0
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        let verifiedRate: Double? = (AudioObjectGetPropertyData(deviceID, &rateAddr, 0, nil, &rateSize, &liveRate) == noErr && liveRate > 0)
            ? liveRate
            : nil

        guard let streamID = firstOutputStreamID(deviceID: deviceID),
              let livePhys = currentPhysicalFormat(streamID: streamID) else {
            return AudioHALVerifiedHardwareState(
                verifiedNominalSampleRate: verifiedRate,
                didModifyPhysicalFormat: didModifyPhysicalFormat
            )
        }

        let isSignedInt = isSignedIntegerLinearPCM(livePhys)
        let rateOK: Bool
        if let exp = expectedRate {
            rateOK = abs(livePhys.mSampleRate - exp) < 1.0
                && (verifiedRate.map { abs($0 - exp) < 1.0 } ?? false)
        } else {
            rateOK = livePhys.mSampleRate > 0
        }

        return AudioHALVerifiedHardwareState(
            streamID: streamID,
            physicalFormatID: livePhys.mFormatID,
            physicalFormatFlags: livePhys.mFormatFlags,
            physicalSampleRate: livePhys.mSampleRate,
            physicalChannels: livePhys.mChannelsPerFrame,
            physicalBitsPerChannel: livePhys.mBitsPerChannel,
            isPhysicalSignedInteger: isSignedInt,
            isPhysicalFormatVerified: rateOK && livePhys.mFormatID == kAudioFormatLinearPCM,
            verifiedNominalSampleRate: verifiedRate,
            didModifyPhysicalFormat: didModifyPhysicalFormat
        )
    }

    // MARK: - CoreAudio Static C Render Trampoline

    private static let halRenderCallback: AURenderCallback = { (
        inRefCon: UnsafeMutableRawPointer,
        _: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        _: UnsafePointer<AudioTimeStamp>,
        _: UInt32,
        inNumberFrames: UInt32,
        ioData: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus in
        guard let ioData else { return noErr }
        let stream = Unmanaged<AudioHALOutputStream>.fromOpaque(inRefCon).takeUnretainedValue()
        return stream.renderHandler(Int(inNumberFrames), stream.activeFormat, ioData)
    }
    #else
    public var isRunning: Bool { false }

    public init(
        deviceID: AudioDeviceID,
        sampleRate: Double,
        preferredFormat: AudioHALIntegerFormat? = nil,
        sourceBitDepth: Int = 24,
        isDoP: Bool = false,
        renderHandler: @escaping DirectHALRenderCallback
    ) throws {
        throw SonoKeepError.audioEngineError(String(localized: "Direct CoreAudio HAL output is only supported on macOS."))
    }

    public func start() throws {
        throw SonoKeepError.audioEngineError(String(localized: "Direct CoreAudio HAL output is only supported on macOS."))
    }

    public func pause() {}
    public func close() {}
    public var deviceStillTakesDoP: Bool { false }

    public static func readVerifiedHardwareState(
        deviceID: AudioDeviceID,
        expectedRate: Double? = nil,
        didModifyPhysicalFormat: Bool = false
    ) -> AudioHALVerifiedHardwareState {
        .unverified
    }
    #endif

    // MARK: - Bit-Exact Signed Integer & DoP v1.1 Sample Packing (Real-Time Safe)

    /// Converts a Float32 PCM sample in `[-1.0, 1.0]` to an exact 24-bit signed integer word (lower 24 bits).
    /// Every 16-bit and 24-bit signed integer sample decoded by CoreAudio `ExtAudioFile` round-trips bit-identically.
    @inline(__always)
    public static func floatPCMToInt24Word(_ sample: Float) -> UInt32 {
        guard sample.isFinite else { return 0 }
        let scaled = (Double(sample) * 8_388_608.0).rounded()
        let clamped = max(-8_388_608.0, min(8_388_607.0, scaled))
        let signed24 = Int32(clamped)
        return UInt32(bitPattern: signed24) & 0x00FF_FFFF
    }

    /// Converts a Float32 PCM sample in `[-1.0, 1.0]` to a 32-bit signed integer sample.
    /// 24-bit and 16-bit integer sources land cleanly left-aligned in the upper 24 bits (`word24 << 8`).
    @inline(__always)
    public static func floatPCMToInt32Sample(_ sample: Float) -> Int32 {
        guard sample.isFinite else { return 0 }
        let scaled = (Double(sample) * 2_147_483_648.0).rounded()
        let clamped = max(-2_147_483_648.0, min(2_147_483_647.0, scaled))
        return Int32(clamped)
    }

    /// Recovers a bit-exact 24-bit DoP v1.1 word via `DSDDecoder.floatToDoPWord24` and left-aligns it
    /// into a 32-bit signed integer sample (`[marker: bits 31..24][dsdByte0: bits 23..16][dsdByte1: bits 15..8][0x00: bits 7..0]`).
    @inline(__always)
    public static func floatDoPToInt32Sample(_ sample: Float) -> Int32 {
        let word24 = DSDDecoder.floatToDoPWord24(sample)
        return Int32(bitPattern: (word24 & 0x00FF_FFFF) << 8)
    }

    /// Packs non-interleaved stereo Float32 samples into little-endian interleaved 24-bit signed integer bytes
    /// (`6` bytes per stereo frame: `[L0, L1, L2, R0, R1, R2]`).
    /// When `isDoP` is `true`, uses `DSDDecoder.floatToDoPWord24` so `0x05`/`0xFA` markers land bit-exact in the MSB byte.
    public static func packStereoFloatToInterleavedInt24(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int,
        isDoP: Bool,
        destination: UnsafeMutablePointer<UInt8>
    ) {
        guard frameCount > 0 else { return }
        if isDoP {
            for i in 0..<frameCount {
                let wordL = DSDDecoder.floatToDoPWord24(left[i])
                let wordR = DSDDecoder.floatToDoPWord24(right[i])
                let base = i * 6
                destination[base]     = UInt8(wordL & 0xFF)
                destination[base + 1] = UInt8((wordL >> 8) & 0xFF)
                destination[base + 2] = UInt8((wordL >> 16) & 0xFF)
                destination[base + 3] = UInt8(wordR & 0xFF)
                destination[base + 4] = UInt8((wordR >> 8) & 0xFF)
                destination[base + 5] = UInt8((wordR >> 16) & 0xFF)
            }
        } else {
            for i in 0..<frameCount {
                let wordL = floatPCMToInt24Word(left[i])
                let wordR = floatPCMToInt24Word(right[i])
                let base = i * 6
                destination[base]     = UInt8(wordL & 0xFF)
                destination[base + 1] = UInt8((wordL >> 8) & 0xFF)
                destination[base + 2] = UInt8((wordL >> 16) & 0xFF)
                destination[base + 3] = UInt8(wordR & 0xFF)
                destination[base + 4] = UInt8((wordR >> 8) & 0xFF)
                destination[base + 5] = UInt8((wordR >> 16) & 0xFF)
            }
        }
    }

    /// Packs non-interleaved stereo Float32 samples into little-endian interleaved 32-bit signed integers
    /// (`2` `Int32` values = `8` bytes per stereo frame).
    /// When `isDoP` is `true`, uses `DSDDecoder.floatToDoPWord24` left-aligned into the upper 24 bits.
    public static func packStereoFloatToInterleavedInt32(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int,
        isDoP: Bool,
        destination: UnsafeMutablePointer<Int32>
    ) {
        guard frameCount > 0 else { return }
        if isDoP {
            for i in 0..<frameCount {
                let base = i * 2
                destination[base]     = floatDoPToInt32Sample(left[i])
                destination[base + 1] = floatDoPToInt32Sample(right[i])
            }
        } else {
            for i in 0..<frameCount {
                let base = i * 2
                destination[base]     = floatPCMToInt32Sample(left[i])
                destination[base + 1] = floatPCMToInt32Sample(right[i])
            }
        }
    }

    /// Packs `frameCount` stereo Float32 frames into an interleaved signed-integer `AudioBufferList`
    /// starting at `frameOffset`. Real-time safe (zero heap allocations).
    public static func packStereoFloatToAudioBufferList(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int,
        frameOffset: Int = 0,
        format: AudioHALIntegerFormat,
        isDoP: Bool,
        into audioBufferList: UnsafeMutablePointer<AudioBufferList>
    ) {
        guard frameCount > 0, frameOffset >= 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard let firstBuf = buffers.first, let rawData = firstBuf.mData else { return }

        let bytesPerFrame = format.bytesPerStereoFrame
        let byteOffset = frameOffset * bytesPerFrame
        let maxFramesInBuffer: Int
        if firstBuf.mDataByteSize > 0 {
            let totalCapacityFrames = Int(firstBuf.mDataByteSize) / bytesPerFrame
            maxFramesInBuffer = max(0, totalCapacityFrames - frameOffset)
        } else {
            maxFramesInBuffer = frameCount
        }
        let safeFrames = min(frameCount, maxFramesInBuffer)
        guard safeFrames > 0 else { return }

        switch format {
        case .int24Packed:
            let dst = rawData.advanced(by: byteOffset).assumingMemoryBound(to: UInt8.self)
            packStereoFloatToInterleavedInt24(
                left: left,
                right: right,
                frameCount: safeFrames,
                isDoP: isDoP,
                destination: dst
            )

        case .int32Packed:
            let dst = rawData.advanced(by: byteOffset).assumingMemoryBound(to: Int32.self)
            packStereoFloatToInterleavedInt32(
                left: left,
                right: right,
                frameCount: safeFrames,
                isDoP: isDoP,
                destination: dst
            )
        }
    }

    /// Unpacks the 24-bit unsigned word at interleaved `sampleIndex` from a little-endian 24-bit packed byte buffer.
    @inline(__always)
    public static func unpackInterleavedInt24Word(from source: UnsafePointer<UInt8>, sampleIndex: Int) -> UInt32 {
        let base = sampleIndex * 3
        let b0 = UInt32(source[base])
        let b1 = UInt32(source[base + 1]) << 8
        let b2 = UInt32(source[base + 2]) << 16
        return b0 | b1 | b2
    }

    /// Unpacks the top 24-bit unsigned word (`bits 31..8`) at interleaved `sampleIndex` from an `Int32` buffer.
    @inline(__always)
    public static func unpackInterleavedInt32Top24Word(from source: UnsafePointer<Int32>, sampleIndex: Int) -> UInt32 {
        (UInt32(bitPattern: source[sampleIndex]) >> 8) & 0x00FF_FFFF
    }
}
