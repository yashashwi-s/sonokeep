import Foundation
#if os(macOS)
import CoreAudio
import AudioToolbox
import os
import SonoKeepCore

/// Manages macOS CoreAudio output devices: enumeration, transport detection,
/// live hot-plug monitoring, Exclusive/Hog Mode, and automatic hardware sample-rate switching.
public final class CoreAudioDeviceManager: @unchecked Sendable {
    private static let standardSampleRates: [Double] = [
        44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000
    ]

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "audio.sonokeep.coreaudio.listeners", qos: .utility)
    private var hoggedDevices: Set<AudioDeviceID> = []
    /// Rate each device had before this app first changed it, and the rate this app last asked for.
    private var switchedRates: [AudioDeviceID: (original: Double, requested: Double)] = [:]
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var monitoredAliveDeviceID: AudioDeviceID?
    private var deviceAliveListenerBlock: AudioObjectPropertyListenerBlock?
    private var monitoredRateDeviceID: AudioDeviceID?
    private var deviceRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var isMonitoring: Bool = false

    public var onDevicesChanged: (([AudioDeviceInfo]) -> Void)?
    public var onDefaultDeviceChanged: ((AudioDeviceInfo?) -> Void)?
    public var onDeviceAliveChanged: ((AudioDeviceID, Bool) -> Void)?
    public var onNominalSampleRateChanged: ((AudioDeviceID, Double) -> Void)?
    internal var onDevicesChangedInternal: (([AudioDeviceInfo]) -> Void)?

    public init() {}

    deinit {
        stopMonitoringNominalSampleRate()
        stopMonitoringDeviceAlive()
        stopMonitoring()
        releaseAllHogModes()
    }

    // MARK: - Device Enumeration

    /// Enumerates all macOS CoreAudio output devices with transport types, channel counts,
    /// supported nominal sample rates, and Hog Mode availability.
    public func enumerateOutputDevices() -> [AudioDeviceInfo] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        let defaultID = defaultOutputDeviceID()
        var results: [AudioDeviceInfo] = []
        results.reserveCapacity(deviceCount)

        for deviceID in deviceIDs {
            guard let info = buildDeviceInfo(deviceID: deviceID, defaultDeviceID: defaultID) else { continue }
            guard info.isDefault || !Self.isInternalSystemDevice(name: info.name, uid: info.uid, isHidden: isHidden(deviceID: deviceID)) else { continue }
            results.append(info)
        }

        // Sort with default output first, then alphabetically by name
        results.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return results
    }

    /// macOS makes helper devices for itself while an app plays. They are not outputs a person can pick.
    static func isInternalSystemDevice(name: String, uid: String, isHidden: Bool) -> Bool {
        isHidden || name.hasPrefix("CADefaultDeviceAggregate") || uid.hasPrefix("CADefaultDeviceAggregate")
    }

    private func isHidden(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var hidden: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &hidden) == noErr && hidden != 0
    }

    public func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    public func defaultOutputDevice() -> AudioDeviceInfo? {
        guard let id = defaultOutputDeviceID() else { return nil }
        return buildDeviceInfo(deviceID: id, defaultDeviceID: id)
    }

    public func device(forUID uid: String) -> AudioDeviceInfo? {
        enumerateOutputDevices().first { $0.uid == uid }
    }

    public func device(forID deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        buildDeviceInfo(deviceID: deviceID, defaultDeviceID: defaultOutputDeviceID())
    }

    public func currentNominalSampleRate(deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr,
              rate > 0 else {
            return nil
        }
        return rate
    }

    public func supportedNominalSampleRates(deviceID: AudioDeviceID) -> [Double] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return currentNominalSampleRate(deviceID: deviceID).map { [$0] } ?? [44_100, 48_000]
        }

        let rangeCount = Int(dataSize) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: rangeCount)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &ranges) == noErr else {
            return currentNominalSampleRate(deviceID: deviceID).map { [$0] } ?? [44_100, 48_000]
        }

        var rateSet = Set<Double>()
        for range in ranges {
            if abs(range.mMaximum - range.mMinimum) < 1.0 {
                if range.mMinimum > 0 {
                    rateSet.insert(range.mMinimum.rounded())
                }
            } else {
                // Continuous range: expand standard audiophile rates within bounds
                for std in Self.standardSampleRates where std >= range.mMinimum - 0.5 && std <= range.mMaximum + 0.5 {
                    rateSet.insert(std)
                }
                if range.mMinimum > 0 { rateSet.insert(range.mMinimum.rounded()) }
                if range.mMaximum > 0 { rateSet.insert(range.mMaximum.rounded()) }
            }
        }
        if rateSet.isEmpty, let nominal = currentNominalSampleRate(deviceID: deviceID) {
            rateSet.insert(nominal)
        }
        return rateSet.sorted()
    }

    // MARK: - Exclusive / Hog Mode

    /// Acquires CoreAudio Exclusive / Hog Mode (`kAudioDevicePropertyHogMode`) on `deviceID`.
    public func acquireHogMode(deviceID: AudioDeviceID) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            throw SonoKeepError.audioEngineError(String(localized: "Device \(String(deviceID)) does not support Exclusive/Hog Mode"))
        }

        var settable = DarwinBoolean(false)
        let settableStatus = AudioObjectIsPropertySettable(deviceID, &address, &settable)
        guard settableStatus == noErr, settable.boolValue else {
            throw SonoKeepError.audioEngineError(String(localized: "Exclusive/Hog Mode is not settable on device \(String(deviceID))"))
        }

        let myPID = getpid()
        if let existing = hogModeOwnerPID(deviceID: deviceID), existing == myPID {
            lock.lock()
            hoggedDevices.insert(deviceID)
            lock.unlock()
            return
        }

        var pid = myPID
        let size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &pid)
        guard status == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to acquire Exclusive/Hog Mode (OSStatus \(String(status)))"))
        }

        let ownerAfter = hogModeOwnerPID(deviceID: deviceID)
        guard ownerAfter == myPID else {
            throw SonoKeepError.audioEngineError(String(localized: "Exclusive/Hog Mode is held by another process (PID \(String(ownerAfter ?? -1)))"))
        }

        lock.lock()
        hoggedDevices.insert(deviceID)
        lock.unlock()
    }

    /// Releases Exclusive / Hog Mode on `deviceID` if held by this process.
    public func releaseHogMode(deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }

        if let owner = hogModeOwnerPID(deviceID: deviceID), owner == getpid() {
            var releasePID: pid_t = -1
            let size = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &releasePID)
        }

        lock.lock()
        hoggedDevices.remove(deviceID)
        lock.unlock()
    }

    /// Releases Exclusive / Hog Mode on all devices currently hogged by this manager.
    public func releaseAllHogModes() {
        lock.lock()
        let devices = Array(hoggedDevices)
        hoggedDevices.removeAll()
        lock.unlock()

        for deviceID in devices {
            releaseHogMode(deviceID: deviceID)
        }
    }

    public func hogModeOwnerPID(deviceID: AudioDeviceID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var owner: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &owner) == noErr else {
            return nil
        }
        return owner == -1 ? nil : owner
    }

    public func isHogModeActive(deviceID: AudioDeviceID) -> Bool {
        hogModeOwnerPID(deviceID: deviceID) == getpid()
    }

    // MARK: - Automatic Sample-Rate Switching

    /// Pure sample-rate selection policy:
    /// 1. Exact supported match (`<= maxRate` if specified)
    /// 2. Highest integer multiple of `targetRate` (`<= maxRate`)
    /// 3. Highest integer sub-multiple of `targetRate` (`<= maxRate`, e.g., 384 kHz -> 192 kHz when capped)
    /// 4. Closest supported rate `>= targetRate` (`<= maxRate`), else highest supported rate `<= maxRate`.
    public static func selectBestSampleRate(
        targetRate: Double,
        supportedRates: [Double],
        maxRate: Double? = nil
    ) -> Double {
        let validRates = supportedRates.filter { $0 > 0 }.sorted()
        guard !validRates.isEmpty else { return targetRate }

        let cappedRates: [Double]
        if let cap = maxRate, cap > 0 {
            let filtered = validRates.filter { $0 <= cap + 0.5 }
            cappedRates = filtered.isEmpty ? [validRates[0]] : filtered
        } else {
            cappedRates = validRates
        }

        // 1. Exact match
        if let exact = cappedRates.first(where: { abs($0 - targetRate) < 1.0 }) {
            return exact
        }

        // 2. Highest integer multiple <= maxRate (e.g., 44.1k -> 176.4k if 44.1k unsupported)
        let integerMultiples = cappedRates.filter { rate in
            guard rate > targetRate else { return false }
            let ratio = rate / targetRate
            return abs(ratio - ratio.rounded()) < 1e-3 && ratio >= 1.5
        }
        if let highestMultiple = integerMultiples.max() {
            return highestMultiple
        }

        // 3. Highest integer sub-multiple (e.g., 384k -> 192k or 96k)
        let integerDivisors = cappedRates.filter { rate in
            guard rate < targetRate else { return false }
            let ratio = targetRate / rate
            return abs(ratio - ratio.rounded()) < 1e-3 && ratio >= 1.5
        }
        if let highestDivisor = integerDivisors.max() {
            return highestDivisor
        }

        // 4. Closest rate >= targetRate within cap, else highest rate within cap
        if let nextHigher = cappedRates.first(where: { $0 >= targetRate }) {
            return nextHigher
        }
        return cappedRates.last ?? targetRate
    }

    /// Switches hardware nominal sample rate of `deviceID` to the exact match for `targetRate`
    /// (or highest integer multiple `<= maxRate`). Returns the confirmed nominal sample rate.
    @discardableResult
    public func switchSampleRate(
        deviceID: AudioDeviceID,
        targetRate: Double,
        maxRate: Double? = nil
    ) throws -> Double {
        let supported = supportedNominalSampleRates(deviceID: deviceID)
        let chosenRate = Self.selectBestSampleRate(
            targetRate: targetRate,
            supportedRates: supported,
            maxRate: maxRate
        )

        if let current = currentNominalSampleRate(deviceID: deviceID),
           abs(current - chosenRate) < 1.0 {
            return current
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
              settable.boolValue else {
            return currentNominalSampleRate(deviceID: deviceID) ?? chosenRate
        }

        var mutableRate = Float64(chosenRate)
        let size = UInt32(MemoryLayout<Float64>.size)
        let rateBeforeSwitch = currentNominalSampleRate(deviceID: deviceID)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutableRate)
        guard status == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to switch sample rate to \(String(chosenRate)) Hz (OSStatus \(String(status)))"))
        }
        rememberSwitch(deviceID: deviceID, from: rateBeforeSwitch, to: chosenRate)

        // Wait briefly (up to ~150 ms) for USB DAC / CoreAudio HAL clock lock
        for _ in 0..<15 {
            if let confirmed = currentNominalSampleRate(deviceID: deviceID),
               abs(confirmed - chosenRate) < 1.0 {
                return confirmed
            }
            usleep(10_000)
        }
        return currentNominalSampleRate(deviceID: deviceID) ?? chosenRate
    }

    private func rememberSwitch(deviceID: AudioDeviceID, from previous: Double?, to requested: Double) {
        guard let previous, previous > 0 else { return }
        lock.withLock {
            let original = switchedRates[deviceID]?.original ?? previous
            switchedRates[deviceID] = (original, requested)
        }
    }

    /// Puts back the sample rate a device had before this app changed it. Devices whose rate was changed again by
    /// someone else since are left alone.
    public func restoreOriginalSampleRates(excluding keptDeviceID: AudioDeviceID? = nil) {
        let pending = lock.withLock { () -> [AudioDeviceID: (original: Double, requested: Double)] in
            let entries = switchedRates.filter { $0.key != keptDeviceID }
            for id in entries.keys { switchedRates[id] = nil }
            return entries
        }
        for (deviceID, entry) in pending where abs(entry.original - entry.requested) >= 1.0 {
            guard isDeviceAlive(deviceID: deviceID),
                  let current = currentNominalSampleRate(deviceID: deviceID),
                  abs(current - entry.requested) < 1.0 else { continue }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var rate = Float64(entry.original)
            AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &rate)
        }
    }

    /// Non-blocking listener-based async sample-rate switch that awaits CoreAudio's
    /// `kAudioDevicePropertyNominalSampleRate` notification instead of blocking `@MainActor` with `usleep`.
    @discardableResult
    public func switchSampleRateAsync(
        deviceID: AudioDeviceID,
        targetRate: Double,
        maxRate: Double? = nil,
        timeoutSeconds: Double = 1.0
    ) async throws -> Double {
        let supported = supportedNominalSampleRates(deviceID: deviceID)
        let chosenRate = Self.selectBestSampleRate(
            targetRate: targetRate,
            supportedRates: supported,
            maxRate: maxRate
        )

        if let current = currentNominalSampleRate(deviceID: deviceID),
           abs(current - chosenRate) < 1.0 {
            return current
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
              settable.boolValue else {
            return currentNominalSampleRate(deviceID: deviceID) ?? chosenRate
        }

        final class SwitchWaitState: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            private var continuation: CheckedContinuation<Double, Never>?
            private var pendingResult: Double?
            private var listenerBlock: AudioObjectPropertyListenerBlock?
            private var timeoutItem: DispatchWorkItem?
            private let deviceID: AudioDeviceID
            private let queue: DispatchQueue

            init(deviceID: AudioDeviceID, queue: DispatchQueue) {
                self.deviceID = deviceID
                self.queue = queue
            }

            func setListenerAndTimeout(
                listener: @escaping AudioObjectPropertyListenerBlock,
                timeout: DispatchWorkItem
            ) {
                lock.lock()
                listenerBlock = listener
                timeoutItem = timeout
                lock.unlock()
            }

            func attach(continuation: CheckedContinuation<Double, Never>) {
                lock.lock()
                if let result = pendingResult, !resumed {
                    resumed = true
                    lock.unlock()
                    continuation.resume(returning: result)
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }

            func finish(with rate: Double) {
                lock.lock()
                guard !resumed else {
                    lock.unlock()
                    return
                }
                let blockToRemove = listenerBlock
                listenerBlock = nil
                let itemToCancel = timeoutItem
                timeoutItem = nil
                if let cont = continuation {
                    resumed = true
                    continuation = nil
                    lock.unlock()
                    itemToCancel?.cancel()
                    if let block = blockToRemove {
                        var addr = AudioObjectPropertyAddress(
                            mSelector: kAudioDevicePropertyNominalSampleRate,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        AudioObjectRemovePropertyListenerBlock(deviceID, &addr, queue, block)
                    }
                    cont.resume(returning: rate)
                } else {
                    pendingResult = rate
                    lock.unlock()
                    itemToCancel?.cancel()
                    if let block = blockToRemove {
                        var addr = AudioObjectPropertyAddress(
                            mSelector: kAudioDevicePropertyNominalSampleRate,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        AudioObjectRemovePropertyListenerBlock(deviceID, &addr, queue, block)
                    }
                }
            }
        }

        let waitState = SwitchWaitState(deviceID: deviceID, queue: listenerQueue)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if let confirmed = self.currentNominalSampleRate(deviceID: deviceID),
               abs(confirmed - chosenRate) < 1.0 {
                waitState.finish(with: confirmed)
            }
        }
        let timeoutItem = DispatchWorkItem { [weak self] in
            let finalRate = self?.currentNominalSampleRate(deviceID: deviceID) ?? chosenRate
            waitState.finish(with: finalRate)
        }
        waitState.setListenerAndTimeout(listener: listener, timeout: timeoutItem)

        let addStatus = AudioObjectAddPropertyListenerBlock(deviceID, &address, listenerQueue, listener)

        var mutableRate = Float64(chosenRate)
        let size = UInt32(MemoryLayout<Float64>.size)
        rememberSwitch(deviceID: deviceID, from: currentNominalSampleRate(deviceID: deviceID), to: chosenRate)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutableRate)
        guard status == noErr else {
            if addStatus == noErr {
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, listenerQueue, listener)
            }
            throw SonoKeepError.audioEngineError(String(localized: "Failed to switch sample rate to \(String(chosenRate)) Hz (OSStatus \(String(status)))"))
        }

        // Check immediately in case CoreAudio updated synchronously
        if let confirmed = currentNominalSampleRate(deviceID: deviceID),
           abs(confirmed - chosenRate) < 1.0 {
            waitState.finish(with: confirmed)
            return confirmed
        }

        let clampedTimeout = max(0.05, timeoutSeconds)
        listenerQueue.asyncAfter(deadline: .now() + clampedTimeout, execute: timeoutItem)

        return await withCheckedContinuation { continuation in
            waitState.attach(continuation: continuation)
        }
    }

    // MARK: - Output Latency Compensation

    /// Pure calculation combining CoreAudio device latency, safety offset, I/O buffer size, and stream latency.
    public static func totalOutputLatencySeconds(
        deviceLatencyFrames: UInt32,
        safetyOffsetFrames: UInt32,
        bufferFrameSizeFrames: UInt32,
        streamLatencyFrames: UInt32,
        sampleRate: Double
    ) -> Double {
        guard sampleRate > 0 else { return 0.0 }
        let totalFrames = UInt64(deviceLatencyFrames)
            &+ UInt64(safetyOffsetFrames)
            &+ UInt64(bufferFrameSizeFrames)
            &+ UInt64(streamLatencyFrames)
        return max(0.0, Double(totalFrames) / sampleRate)
    }

    /// Queries CoreAudio for total output path latency (device latency + safety offset + I/O buffer + stream latency).
    public func totalOutputLatencySeconds(deviceID: AudioDeviceID, sampleRate: Double) -> Double {
        guard deviceID != kAudioObjectUnknown, sampleRate > 0 else { return 0.0 }

        let devLatency = Self.getUInt32Property(
            objectID: deviceID,
            selector: kAudioDevicePropertyLatency,
            scope: kAudioDevicePropertyScopeOutput
        ) ?? 0
        let safetyOffset = Self.getUInt32Property(
            objectID: deviceID,
            selector: kAudioDevicePropertySafetyOffset,
            scope: kAudioDevicePropertyScopeOutput
        ) ?? 0
        let bufferFrames = Self.getUInt32Property(
            objectID: deviceID,
            selector: kAudioDevicePropertyBufferFrameSize,
            scope: kAudioObjectPropertyScopeGlobal
        ) ?? 0

        var streamLatency: UInt32 = 0
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &streamsAddr, 0, nil, &dataSize) == noErr,
           dataSize >= UInt32(MemoryLayout<AudioStreamID>.size) {
            let count = Int(dataSize) / MemoryLayout<AudioStreamID>.size
            var streams = [AudioStreamID](repeating: AudioStreamID(kAudioObjectUnknown), count: count)
            if AudioObjectGetPropertyData(deviceID, &streamsAddr, 0, nil, &dataSize, &streams) == noErr,
               let firstStream = streams.first(where: { $0 != AudioStreamID(kAudioObjectUnknown) }) {
                streamLatency = Self.getUInt32Property(
                    objectID: firstStream,
                    selector: kAudioStreamPropertyLatency,
                    scope: kAudioObjectPropertyScopeGlobal
                ) ?? 0
            }
        }

        return Self.totalOutputLatencySeconds(
            deviceLatencyFrames: devLatency,
            safetyOffsetFrames: safetyOffset,
            bufferFrameSizeFrames: bufferFrames,
            streamLatencyFrames: streamLatency,
            sampleRate: sampleRate
        )
    }

    /// Routes an `AVAudioEngine`'s underlying AUHAL `AudioUnit` to a specific CoreAudio `AudioDeviceID`.
    public func setOutputDevice(_ deviceID: AudioDeviceID, on audioUnit: AudioUnit) throws {
        var mutableDeviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "The sound couldn’t be sent to this device. Disconnect it, connect it again, then try once more."))
        }
    }

    // MARK: - Live Hot-Plug Monitoring

    /// Starts listening for CoreAudio device connect/disconnect and default output changes.
    public func startMonitoring() {
        lock.lock()
        guard !isMonitoring else {
            lock.unlock()
            return
        }
        isMonitoring = true
        lock.unlock()

        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let updated = self.enumerateOutputDevices()
            self.onDevicesChanged?(updated)
            self.onDevicesChangedInternal?(updated)
        }
        AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, listenerQueue, devBlock)

        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let updatedDefault = self.defaultOutputDevice()
            self.onDefaultDeviceChanged?(updatedDefault)
            let updatedList = self.enumerateOutputDevices()
            self.onDevicesChanged?(updatedList)
            self.onDevicesChangedInternal?(updatedList)
        }
        AudioObjectAddPropertyListenerBlock(systemObject, &defaultAddress, listenerQueue, defBlock)

        lock.lock()
        devicesListenerBlock = devBlock
        defaultDeviceListenerBlock = defBlock
        lock.unlock()
    }

    public func stopMonitoring() {
        lock.lock()
        guard isMonitoring else {
            lock.unlock()
            return
        }
        isMonitoring = false
        let devBlock = devicesListenerBlock
        let defBlock = defaultDeviceListenerBlock
        devicesListenerBlock = nil
        defaultDeviceListenerBlock = nil
        lock.unlock()

        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        if let devBlock {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &devicesAddress, listenerQueue, devBlock)
        }
        if let defBlock {
            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &defaultAddress, listenerQueue, defBlock)
        }
    }

    /// Queries `kAudioDevicePropertyDeviceIsAlive` for `deviceID`.
    public func isDeviceAlive(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive)
        return status == noErr && alive != 0
    }

    /// Monitors `kAudioDevicePropertyDeviceIsAlive` on `deviceID` to detect hot-unplug / hardware drop immediately.
    public func monitorDeviceAlive(deviceID: AudioDeviceID) {
        stopMonitoringDeviceAlive()
        guard deviceID != kAudioObjectUnknown else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let alive = self.isDeviceAlive(deviceID: deviceID)
            self.onDeviceAliveChanged?(deviceID, alive)
        }
        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, listenerQueue, block)
        if status == noErr {
            lock.lock()
            monitoredAliveDeviceID = deviceID
            deviceAliveListenerBlock = block
            lock.unlock()
        }
    }

    /// Removes any active `kAudioDevicePropertyDeviceIsAlive` listener.
    public func stopMonitoringDeviceAlive() {
        lock.lock()
        let devID = monitoredAliveDeviceID
        let block = deviceAliveListenerBlock
        monitoredAliveDeviceID = nil
        deviceAliveListenerBlock = nil
        lock.unlock()

        if let devID, let block {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &address, listenerQueue, block)
        }
    }

    /// Monitors `kAudioDevicePropertyNominalSampleRate` on `deviceID` to detect external DAC sample-rate changes.
    public func monitorNominalSampleRate(deviceID: AudioDeviceID) {
        stopMonitoringNominalSampleRate()
        guard deviceID != kAudioObjectUnknown else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if let rate = self.currentNominalSampleRate(deviceID: deviceID) {
                self.onNominalSampleRateChanged?(deviceID, rate)
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, listenerQueue, block)
        if status == noErr {
            lock.lock()
            monitoredRateDeviceID = deviceID
            deviceRateListenerBlock = block
            lock.unlock()
        }
    }

    /// Removes any active `kAudioDevicePropertyNominalSampleRate` listener.
    public func stopMonitoringNominalSampleRate() {
        lock.lock()
        let devID = monitoredRateDeviceID
        let block = deviceRateListenerBlock
        monitoredRateDeviceID = nil
        deviceRateListenerBlock = nil
        lock.unlock()

        if let devID, let block {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &address, listenerQueue, block)
        }
    }

    // MARK: - Private CoreAudio Property Helpers

    private func buildDeviceInfo(deviceID: AudioDeviceID, defaultDeviceID: AudioDeviceID?) -> AudioDeviceInfo? {
        let outputChannels = outputChannelCount(deviceID: deviceID)
        guard outputChannels > 0 else { return nil }

        let uid = Self.getStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "\(deviceID)"
        let name = Self.getStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceNameCFString) ?? "Audio Device \(deviceID)"
        let manufacturer = Self.getStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceManufacturerCFString) ?? ""
        let transport = transportType(deviceID: deviceID)
        let nominalRate = currentNominalSampleRate(deviceID: deviceID) ?? 44_100.0
        let supportedRates = supportedNominalSampleRates(deviceID: deviceID)
        let supportsHog = checkSupportsHogMode(deviceID: deviceID, transport: transport)

        return AudioDeviceInfo(
            deviceID: deviceID,
            uid: uid,
            name: name,
            manufacturer: manufacturer,
            transportType: transport,
            nominalSampleRate: nominalRate,
            supportedSampleRates: supportedRates,
            outputChannels: outputChannels,
            supportsHogMode: supportsHog,
            isDefault: deviceID == defaultDeviceID
        )
    }

    private func outputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return 0
        }

        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func transportType(deviceID: AudioDeviceID) -> AudioTransportType {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rawType: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rawType) == noErr else {
            return .other
        }

        switch rawType {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeAirPlay:
            return .airPlay
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .hdmiDisplayPort
        case kAudioDeviceTransportTypeVirtual,
             kAudioDeviceTransportTypeAggregate,
             kAudioDeviceTransportTypeAutoAggregate:
            return .virtual
        case kAudioDeviceTransportTypeAVB:
            return .networkRenderer
        default:
            return .other
        }
    }

    private func checkSupportsHogMode(deviceID: AudioDeviceID, transport: AudioTransportType) -> Bool {
        if transport == .virtual || transport == .airPlay {
            return false
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private static func getUInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func getStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let value = cfStr?.takeRetainedValue() else { return nil }
        return value as String
    }
}
#else
import AVFoundation
import AudioToolbox
import os
import SonoKeepCore

public typealias AudioDeviceID = UInt32
public typealias AudioStreamID = UInt32

/// iOS/iPadOS output device adapter backed by `AVAudioSession`, preserving the shared
/// `CoreAudioDeviceManager` interface used by `AudioPlaybackEngine`.
public final class CoreAudioDeviceManager: @unchecked Sendable {
    private let lock = NSLock()
    private var routeObserver: NSObjectProtocol?
    private var isMonitoring: Bool = false

    public var onDevicesChanged: (([AudioDeviceInfo]) -> Void)?
    public var onDefaultDeviceChanged: ((AudioDeviceInfo?) -> Void)?
    public var onDeviceAliveChanged: ((AudioDeviceID, Bool) -> Void)?
    public var onNominalSampleRateChanged: ((AudioDeviceID, Double) -> Void)?
    internal var onDevicesChangedInternal: (([AudioDeviceInfo]) -> Void)?

    public init() {}

    deinit {
        stopMonitoring()
    }

    public func enumerateOutputDevices() -> [AudioDeviceInfo] {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let sampleRate = session.sampleRate > 0 ? session.sampleRate : 48_000.0
        guard !outputs.isEmpty else {
            return [
                AudioDeviceInfo(
                    deviceID: 1,
                    uid: "ios-default-output",
                    name: "iPhone/iPad Output",
                    manufacturer: "Apple",
                    transportType: .builtIn,
                    nominalSampleRate: sampleRate,
                    supportedSampleRates: [44_100, 48_000],
                    outputChannels: max(2, session.outputNumberOfChannels),
                    supportsHogMode: false,
                    isDefault: true
                )
            ]
        }
        return outputs.enumerated().map { idx, port in
            AudioDeviceInfo(
                deviceID: AudioDeviceID(idx + 1),
                uid: port.uid,
                name: port.portName,
                manufacturer: "Apple",
                transportType: Self.mapPortType(port.portType),
                nominalSampleRate: sampleRate,
                supportedSampleRates: [44_100, 48_000],
                outputChannels: max(2, port.channels?.count ?? session.outputNumberOfChannels),
                supportsHogMode: false,
                isDefault: idx == 0
            )
        }
    }

    public func defaultOutputDeviceID() -> AudioDeviceID? {
        enumerateOutputDevices().first?.deviceID
    }

    public func defaultOutputDevice() -> AudioDeviceInfo? {
        enumerateOutputDevices().first
    }

    public func device(forUID uid: String) -> AudioDeviceInfo? {
        enumerateOutputDevices().first { $0.uid == uid }
    }

    public func device(forID deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        enumerateOutputDevices().first { $0.deviceID == deviceID } ?? defaultOutputDevice()
    }

    public func currentNominalSampleRate(deviceID: AudioDeviceID) -> Double? {
        let sr = AVAudioSession.sharedInstance().sampleRate
        return sr > 0 ? sr : 48_000.0
    }

    public func supportedNominalSampleRates(deviceID: AudioDeviceID) -> [Double] {
        let current = currentNominalSampleRate(deviceID: deviceID) ?? 48_000.0
        return Array(Set([44_100.0, 48_000.0, current])).sorted()
    }

    public func acquireHogMode(deviceID: AudioDeviceID) throws {
        throw SonoKeepError.audioEngineError(String(localized: "Exclusive/Hog Mode is macOS-only."))
    }

    public func releaseHogMode(deviceID: AudioDeviceID) {}
    public func releaseAllHogModes() {}
    public func restoreOriginalSampleRates(excluding keptDeviceID: AudioDeviceID? = nil) {}
    public func hogModeOwnerPID(deviceID: AudioDeviceID) -> pid_t? { nil }
    public func isHogModeActive(deviceID: AudioDeviceID) -> Bool { false }

    public static func selectBestSampleRate(
        targetRate: Double,
        supportedRates: [Double],
        maxRate: Double? = nil
    ) -> Double {
        let validRates = supportedRates.filter { $0 > 0 }.sorted()
        guard !validRates.isEmpty else { return targetRate }
        let capped = maxRate.flatMap { cap -> [Double]? in
            guard cap > 0 else { return nil }
            let f = validRates.filter { $0 <= cap + 0.5 }
            return f.isEmpty ? [validRates[0]] : f
        } ?? validRates
        if let exact = capped.first(where: { abs($0 - targetRate) < 1.0 }) { return exact }
        return capped.first(where: { $0 >= targetRate }) ?? capped.last ?? targetRate
    }

    @discardableResult
    public func switchSampleRate(
        deviceID: AudioDeviceID,
        targetRate: Double,
        maxRate: Double? = nil
    ) throws -> Double {
        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredSampleRate(targetRate)
        return session.sampleRate > 0 ? session.sampleRate : targetRate
    }

    @discardableResult
    public func switchSampleRateAsync(
        deviceID: AudioDeviceID,
        targetRate: Double,
        maxRate: Double? = nil,
        timeoutSeconds: Double = 0.25
    ) async throws -> Double {
        try switchSampleRate(deviceID: deviceID, targetRate: targetRate, maxRate: maxRate)
    }

    public static func totalOutputLatencySeconds(
        deviceLatencyFrames: UInt32,
        safetyOffsetFrames: UInt32,
        bufferFrameSizeFrames: UInt32,
        streamLatencyFrames: UInt32,
        sampleRate: Double
    ) -> Double {
        guard sampleRate > 0 else { return 0.0 }
        let total = UInt64(deviceLatencyFrames) &+ UInt64(safetyOffsetFrames) &+ UInt64(bufferFrameSizeFrames) &+ UInt64(streamLatencyFrames)
        return max(0.0, Double(total) / sampleRate)
    }

    public func totalOutputLatencySeconds(deviceID: AudioDeviceID, sampleRate: Double) -> Double {
        let session = AVAudioSession.sharedInstance()
        return max(0.0, session.outputLatency + session.ioBufferDuration)
    }

    public func startMonitoring() {
        lock.lock()
        guard !isMonitoring else {
            lock.unlock()
            return
        }
        isMonitoring = true
        let obs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let list = self.enumerateOutputDevices()
            self.onDefaultDeviceChanged?(list.first)
            self.onDevicesChanged?(list)
            self.onDevicesChangedInternal?(list)
        }
        routeObserver = obs
        lock.unlock()
    }

    public func stopMonitoring() {
        lock.lock()
        isMonitoring = false
        let obs = routeObserver
        routeObserver = nil
        lock.unlock()
        if let obs {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public func isDeviceAlive(deviceID: AudioDeviceID) -> Bool { true }
    public func monitorDeviceAlive(deviceID: AudioDeviceID) {}
    public func stopMonitoringDeviceAlive() {}
    public func monitorNominalSampleRate(deviceID: AudioDeviceID) {}
    public func stopMonitoringNominalSampleRate() {}

    private static func mapPortType(_ portType: AVAudioSession.Port) -> AudioTransportType {
        switch portType {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return .bluetooth
        case .airPlay:
            return .airPlay
        case .usbAudio:
            return .usb
        case .HDMI:
            return .hdmiDisplayPort
        case .builtInSpeaker, .builtInReceiver, .headphones, .lineOut:
            return .builtIn
        default:
            return .other
        }
    }
}
#endif
