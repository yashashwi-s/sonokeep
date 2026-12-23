import AVFoundation
import AudioToolbox
import Foundation
import SonoKeepCore

/// Safe stereo delay line used to sample-align the dry path with a latency-reporting Audio Unit (C1).
public final class StereoLatencyDelayBuffer: @unchecked Sendable {
    public static let maxSupportedLatencySamples: Int = 48_000

    private var leftRing: [Float] = []
    private var rightRing: [Float] = []
    private var writeIndex: Int = 0
    private var delaySamples: Int = 0

    public init() {}

    public var currentDelaySamples: Int { delaySamples }

    public func configure(delaySamples: Int) -> Bool {
        let clamped = max(0, delaySamples)
        guard clamped <= Self.maxSupportedLatencySamples else {
            self.delaySamples = 0
            leftRing.removeAll(keepingCapacity: false)
            rightRing.removeAll(keepingCapacity: false)
            writeIndex = 0
            return false
        }
        if clamped != self.delaySamples || leftRing.count != max(1, clamped) {
            self.delaySamples = clamped
            leftRing = [Float](repeating: 0, count: max(1, clamped))
            rightRing = [Float](repeating: 0, count: max(1, clamped))
            writeIndex = 0
        }
        return true
    }

    public func reset() {
        for i in 0..<leftRing.count {
            leftRing[i] = 0
            rightRing[i] = 0
        }
        writeIndex = 0
    }

    /// Writes `inLeft`/`inRight` into the delay line and outputs latency-aligned dry samples into `dryLeft`/`dryRight`.
    public func process(
        inLeft: UnsafePointer<Float>,
        inRight: UnsafePointer<Float>,
        dryLeft: UnsafeMutablePointer<Float>,
        dryRight: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        if delaySamples == 0 {
            dryLeft.update(from: inLeft, count: frameCount)
            dryRight.update(from: inRight, count: frameCount)
            return
        }
        let cap = delaySamples
        for i in 0..<frameCount {
            dryLeft[i] = leftRing[writeIndex]
            dryRight[i] = rightRing[writeIndex]
            leftRing[writeIndex] = inLeft[i]
            rightRing[writeIndex] = inRight[i]
            writeIndex += 1
            if writeIndex >= cap { writeIndex = 0 }
        }
    }
}

/// Live hosted Audio Unit effect chain for SonoKeep (C1, all free).
///
/// Safety boundaries enforced by design:
/// - Discovery, compatibility validation, instantiation (preferring out-of-process AUv3), and editor view creation
///   ALWAYS run off the audio render thread.
/// - Audio processing runs inside the decoder feeder stage with preallocated buffers and zero real-time allocations.
/// - Any render error, non-finite sample (NaN/Inf), or sustained overload transitions that plugin into `.failed(reason:)`,
///   bypasses it immediately, preserves the rest of the chain, and offers Retry / Remove.
/// - Protected output (Exclusive Bit-Perfect or DSD/DoP) cleanly bypasses the entire chain without altering configuration.
public final class AudioUnitChainHost: @unchecked Sendable {

    private final class HostedInstance {
        /// Immutable identifier matching `slot.id` so host-level array lookups under `lock` never touch mutable `slot`.
        let slotID: UUID
        /// Serializes ALL reads & writes of `slot`, `auAudioUnit`, `isLaunchQuarantined`, buffers, and rendering
        /// so no caller can ever race on slot snapshots or deallocate render resources mid-block.
        let renderLock = NSLock()
        var slot: AudioUnitChainSlot
        /// True when a previously failing plugin was quarantined during launch restore and must remain unloaded
        /// across unrelated chain edits until explicit `retrySlot`.
        var isLaunchQuarantined: Bool = false
        #if os(macOS)
        var auAudioUnit: AUAudioUnit?
        var inputBuffer: AVAudioPCMBuffer?
        var outputBuffer: AVAudioPCMBuffer?
        /// Preallocated 2-channel `AudioBufferList` reused across every rendered chunk (zero per-block allocation).
        let outBufferList: UnsafeMutableAudioBufferListPointer
        #endif
        let dryDelay = StereoLatencyDelayBuffer()
        var dryScratchL: [Float] = []
        var dryScratchR: [Float] = []
        var configuredSampleRate: Double = 0
        var maxFrames: Int = 4096
        var consecutiveOverloads: Int = 0
        var sampleTimeCursor: Double = 0

        var hasInstantiatedAudioUnit: Bool {
            #if os(macOS)
            return auAudioUnit != nil
            #else
            return false
            #endif
        }

        init(slot: AudioUnitChainSlot, isLaunchQuarantined: Bool = false) {
            self.slotID = slot.id
            self.slot = slot
            self.isLaunchQuarantined = isLaunchQuarantined
            #if os(macOS)
            self.outBufferList = AudioBufferList.allocate(maximumBuffers: 2)
            #endif
        }

        deinit {
            #if os(macOS)
            free(outBufferList.unsafeMutablePointer)
            #endif
        }
    }

    private let lock = NSLock()
    private var instances: [HostedInstance] = []
    private var masterBypass: Bool = false
    private var protectedOutputBypassed: Bool = false
    private var currentSampleRate: Double = 44_100.0
    private var lastOverloadWarning: String? = nil

    private var _simulatedRenderFailureBySlotID: [UUID: String] = [:]
    /// Optional test hook allowing deterministic simulation of plugin failure/recovery without external 3rd-party AUs.
    public var simulatedRenderFailureBySlotID: [UUID: String] {
        get { lock.withLock { _simulatedRenderFailureBySlotID } }
        set { lock.withLock { _simulatedRenderFailureBySlotID = newValue } }
    }

    private var _onChainStateUpdated: (@Sendable ([AudioUnitChainSlot], String?) -> Void)?
    /// Invoked on the main queue whenever a live plugin fails, recovers, or updates latency/overload state.
    public var onChainStateUpdated: (@Sendable ([AudioUnitChainSlot], String?) -> Void)? {
        get { lock.withLock { _onChainStateUpdated } }
        set { lock.withLock { _onChainStateUpdated = newValue } }
    }

    public init() {}

    // MARK: - Off-RT Discovery & Validation

    /// Discovers installed macOS Audio Unit effect components (`aufx` & `aumf`) off the audio render thread.
    public static func discoverAvailableComponents() -> [AudioUnitComponentDescriptor] {
        #if os(macOS)
        let manager = AVAudioUnitComponentManager.shared()
        let effectDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let musicEffectDesc = AudioComponentDescription(
            componentType: kAudioUnitType_MusicEffect,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let found = manager.components(matching: effectDesc) + manager.components(matching: musicEffectDesc)
        var seenIDs = Set<String>()
        var results: [AudioUnitComponentDescriptor] = []
        results.reserveCapacity(found.count)
        for comp in found {
            let acd = comp.audioComponentDescription
            let candidateID = String(format: "%08x:%08x:%08x", acd.componentType, acd.componentSubType, acd.componentManufacturer)
            guard seenIDs.insert(candidateID).inserted else { continue }
            let isV3 = (acd.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue) != 0
            let canLoadOutOfProcess = (acd.componentFlags & AudioComponentFlags.canLoadInProcess.rawValue) == 0 || isV3
            let validation = validateDescriptor(
                componentType: acd.componentType,
                name: comp.name,
                manufacturer: comp.manufacturerName,
                hasCustomView: comp.hasCustomView,
                isV3: isV3,
                supportsStereoIO: Self.componentSupportsStereoIO(comp)
            )
            results.append(
                AudioUnitComponentDescriptor(
                    componentType: acd.componentType,
                    componentSubType: acd.componentSubType,
                    componentManufacturer: acd.componentManufacturer,
                    name: comp.name,
                    manufacturerName: comp.manufacturerName,
                    versionString: comp.versionString,
                    isV3: isV3,
                    isOutOfProcessCapable: canLoadOutOfProcess,
                    isCompatible: validation.isCompatible,
                    incompatibilityReason: validation.reason,
                    isAvailable: true
                )
            )
        }
        return results.sorted { a, b in
            if a.manufacturerName.caseInsensitiveCompare(b.manufacturerName) != .orderedSame {
                return a.manufacturerName.localizedCaseInsensitiveCompare(b.manufacturerName) == .orderedAscending
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        #else
        return []
        #endif
    }

    #if os(macOS)
    private static func componentSupportsStereoIO(_ comp: AVAudioUnitComponent) -> Bool {
        // AVAudioUnitComponent reports supported channel configs when declared; empty means unconstrained stereo-capable.
        // Reject components that explicitly declare only non-stereo I/O (e.g. mono-only or 0-input generators).
        let caps = comp.allTagNames.map { $0.lowercased() }
        if caps.contains("mono only") || caps.contains("generator") {
            return false
        }
        return true
    }
    #endif

    /// Validates stereo effect compatibility before inserting into the chain (C1 safety boundary).
    public static func validateDescriptor(
        componentType: UInt32,
        name: String,
        manufacturer: String,
        hasCustomView: Bool = true,
        isV3: Bool = false,
        supportsStereoIO: Bool = true
    ) -> (isCompatible: Bool, reason: String?) {
        #if os(macOS)
        if componentType != kAudioUnitType_Effect && componentType != kAudioUnitType_MusicEffect {
            return (false, String(localized: "Only stereo effect Audio Units (aufx/aumf) can be inserted in the playback chain."))
        }
        #endif
        if !supportsStereoIO {
            return (false, String(localized: "Audio Unit does not support stereo 2-in / 2-out processing."))
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (false, String(localized: "Audio Unit component did not report a valid display name."))
        }
        return (true, nil)
    }

    // MARK: - Chain Management (Always Off-RT)

    public func setMasterBypass(_ bypass: Bool) {
        lock.lock()
        masterBypass = bypass
        if bypass {
            lastOverloadWarning = nil
        }
        lock.unlock()
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        lock.lock()
        protectedOutputBypassed = bypassed
        lock.unlock()
    }

    private func snapshotHostState() -> (instances: [HostedInstance], masterBypass: Bool, protectedBypass: Bool) {
        lock.withLock {
            (instances, masterBypass, protectedOutputBypassed)
        }
    }

    private func snapshotSlots(for list: [HostedInstance]) -> [AudioUnitChainSlot] {
        list.map { inst in
            inst.renderLock.withLock { inst.slot }
        }
    }

    public var isEffectivelyActive: Bool {
        let state = snapshotHostState()
        guard !state.masterBypass, !state.protectedBypass else { return false }
        for inst in state.instances {
            let active = inst.renderLock.withLock {
                !inst.slot.isBypassed && !inst.slot.status.isFailed
            }
            if active { return true }
        }
        return false
    }

    public var currentSlots: [AudioUnitChainSlot] {
        let list = lock.withLock { instances }
        return snapshotSlots(for: list)
    }

    public var overloadWarning: String? {
        lock.withLock { lastOverloadWarning }
    }

    public var totalLatencySamples: Int {
        let state = snapshotHostState()
        guard !state.masterBypass, !state.protectedBypass else { return 0 }
        return state.instances.reduce(0) { acc, inst in
            acc + inst.renderLock.withLock {
                (!inst.slot.isBypassed && !inst.slot.status.isFailed) ? inst.slot.latencySamples : 0
            }
        }
    }

    public var totalLatencyMilliseconds: Double {
        let state = snapshotHostState()
        guard !state.masterBypass, !state.protectedBypass else { return 0 }
        return state.instances.reduce(0.0) { acc, inst in
            acc + inst.renderLock.withLock {
                (!inst.slot.isBypassed && !inst.slot.status.isFailed) ? (inst.slot.latencySeconds * 1000.0) : 0.0
            }
        }
    }

    public func clearOverloadWarning() {
        lock.withLock { lastOverloadWarning = nil }
    }

    /// Synchronizes the hosted chain to match persisted `AudioUnitChainPreferences`, instantiating any new AUs off-RT.
    public func syncChain(
        from prefs: AudioUnitChainPreferences,
        sampleRate: Double,
        isLaunchRestore: Bool = false
    ) async -> [AudioUnitChainSlot] {
        let clampedSR = max(8_000.0, sampleRate)
        let normalizedSlots = isLaunchRestore ? prefs.slots.map { $0.restoredSafelyForLaunch() } : prefs.slots

        // Snapshot existing instances strictly under host lock (never accessing mutable `slot` under `lock`)
        let existingList: [HostedInstance] = lock.withLock {
            currentSampleRate = clampedSR
            masterBypass = prefs.masterBypass
            return instances
        }
        let existingByID = Dictionary(existingList.map { ($0.slotID, $0) }, uniquingKeysWith: { first, _ in first })

        var nextInstances: [HostedInstance] = []
        nextInstances.reserveCapacity(normalizedSlots.count)

        for var desiredSlot in normalizedSlots {
            let isQuarantinedOnLaunch = isLaunchRestore && (desiredSlot.status.isFailed || desiredSlot.failureCount > 0)
            if isQuarantinedOnLaunch {
                // C1 crash-recovery safety: NEVER instantiate or restore state for a crashed/failing AU at launch!
                // Defer loading completely until the user explicitly clicks Retry.
                desiredSlot.isBypassed = true
                if !desiredSlot.status.isFailed {
                    desiredSlot.status = .bypassed
                }
                nextInstances.append(HostedInstance(slot: desiredSlot, isLaunchQuarantined: true))
                continue
            }

            if let existing = existingByID[desiredSlot.id] {
                enum ReuseAction {
                    case keepExisting
                    case reinstantiate
                    case replaceWithFresh
                }
                let action: ReuseAction = existing.renderLock.withLock {
                    guard existing.slot.descriptor.id == desiredSlot.descriptor.id else {
                        return .replaceWithFresh
                    }
                    // M3: Preserve launch quarantine across unrelated chain edits (add/reorder/toggle other slots)
                    // until the user explicitly triggers `retrySlot(id:sampleRate:)`.
                    if existing.isLaunchQuarantined {
                        existing.slot.isBypassed = true
                        if !existing.slot.status.isFailed {
                            existing.slot.status = .bypassed
                        }
                        return .keepExisting
                    }
                    existing.slot.isBypassed = desiredSlot.isBypassed
                    existing.slot.wetPercent = desiredSlot.wetPercent
                    if !desiredSlot.status.isFailed && (existing.slot.status.isFailed || !existing.hasInstantiatedAudioUnit) {
                        return .reinstantiate
                    }
                    if abs(existing.configuredSampleRate - clampedSR) >= 1.0 && existing.hasInstantiatedAudioUnit {
                        reconfigureAudioFormatLocked(existing, sampleRate: clampedSR)
                    }
                    return .keepExisting
                }
                switch action {
                case .keepExisting:
                    nextInstances.append(existing)
                case .reinstantiate, .replaceWithFresh:
                    let retried = await instantiateHostedInstance(for: desiredSlot, sampleRate: clampedSR)
                    nextInstances.append(retried)
                }
            } else {
                if !desiredSlot.descriptor.isCompatible {
                    desiredSlot.isBypassed = true
                    desiredSlot.status = .failed(reason: desiredSlot.descriptor.incompatibilityReason ?? String(localized: "Incompatible Audio Unit."))
                    nextInstances.append(HostedInstance(slot: desiredSlot))
                } else if desiredSlot.status.isFailed && desiredSlot.isBypassed {
                    // Keep previously failed & bypassed slots quarantined until explicit Retry
                    nextInstances.append(HostedInstance(slot: desiredSlot, isLaunchQuarantined: true))
                } else {
                    let created = await instantiateHostedInstance(for: desiredSlot, sampleRate: clampedSR)
                    nextInstances.append(created)
                }
            }
        }

        lock.withLock {
            instances = nextInstances
            currentSampleRate = clampedSR
        }
        return snapshotSlots(for: nextInstances)
    }

    /// Retries instantiation and clears the failed/quarantined state for a single slot off-RT (C1 recovery route).
    public func retrySlot(id: UUID, sampleRate: Double) async -> AudioUnitChainSlot? {
        let existing = lock.withLock { instances.first(where: { $0.slotID == id }) }
        guard let existing else { return nil }
        var slot = existing.renderLock.withLock { existing.slot }
        slot.isBypassed = false
        slot.status = .active
        let fresh = await instantiateHostedInstance(for: slot, sampleRate: max(8_000.0, sampleRate))
        // M3: Clear failureCount & quarantine once Retry succeeds so the recovered plugin does NOT re-quarantine on next launch!
        let finalSlot: AudioUnitChainSlot = fresh.renderLock.withLock {
            if !fresh.slot.status.isFailed {
                fresh.slot.failureCount = 0
                fresh.slot.isBypassed = false
                fresh.isLaunchQuarantined = false
            }
            return fresh.slot
        }
        lock.withLock {
            if let idx = instances.firstIndex(where: { $0.slotID == id }) {
                instances[idx] = fresh
            }
        }
        return finalSlot
    }

    /// Reads generic `AUParameterTree` parameters for the given slot off-RT (fallback when custom view is unavailable).
    public func parameterSnapshots(forSlotID id: UUID) -> [AudioUnitParameterSnapshot] {
        #if os(macOS)
        guard let inst = lock.withLock({ instances.first(where: { $0.slotID == id }) }) else { return [] }
        let au = inst.renderLock.withLock { inst.auAudioUnit }
        guard let tree = au?.parameterTree else { return [] }
        return tree.allParameters.map { param in
            AudioUnitParameterSnapshot(
                address: param.address,
                displayName: param.displayName,
                groupName: "Parameters",
                unitLabel: param.unitName ?? "",
                minValue: param.minValue,
                maxValue: param.maxValue,
                currentValue: param.value,
                isWritable: param.flags.contains(.flag_IsWritable)
            )
        }
        #else
        return []
        #endif
    }

    /// Updates a parameter value on the hosted Audio Unit and returns the updated serialized preset data.
    public func setParameter(slotID: UUID, address: UInt64, value: Float) -> Data? {
        #if os(macOS)
        guard let inst = lock.withLock({ instances.first(where: { $0.slotID == slotID }) }) else { return nil }
        let au = inst.renderLock.withLock { inst.auAudioUnit }
        guard let au, let param = au.parameterTree?.parameter(withAddress: address) else { return nil }
        param.value = max(param.minValue, min(param.maxValue, value))
        if let state = au.fullState,
           let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) {
            inst.renderLock.withLock {
                inst.slot.savedFullStateData = data
            }
            return data
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Captures the latest `fullState` property list from a live Audio Unit so edits in its custom view persist across launches.
    public func refreshSavedFullState(forSlotID id: UUID) -> Data? {
        #if os(macOS)
        guard let inst = lock.withLock({ instances.first(where: { $0.slotID == id }) }) else { return nil }
        let au = inst.renderLock.withLock { inst.auAudioUnit }
        guard let au, let state = au.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else {
            return nil
        }
        inst.renderLock.withLock {
            inst.slot.savedFullStateData = data
        }
        return data
        #else
        return nil
        #endif
    }

    /// Returns the live `AUAudioUnit` handle (macOS only) so the UI layer can open its native utility editor window off-RT.
    #if os(macOS)
    public func liveAudioUnit(forSlotID id: UUID) -> AUAudioUnit? {
        guard let inst = lock.withLock({ instances.first(where: { $0.slotID == id }) }) else { return nil }
        return inst.renderLock.withLock { inst.auAudioUnit }
    }
    #endif

    /// Returns true if a live `AUAudioUnit` handle is currently instantiated for `slotID` (false when quarantined on launch).
    public func isInstantiated(forSlotID id: UUID) -> Bool {
        guard let inst = lock.withLock({ instances.first(where: { $0.slotID == id }) }) else { return false }
        return inst.renderLock.withLock { inst.hasInstantiatedAudioUnit }
    }

    /// Reconfigures stream sample rate cleanly when playback switches tracks/rates (off HAL callback).
    public func prepareForStream(sampleRate: Double) {
        let clampedSR = max(8_000.0, sampleRate)
        let snapshot: [HostedInstance] = lock.withLock {
            currentSampleRate = clampedSR
            return instances
        }
        for inst in snapshot {
            inst.renderLock.withLock {
                if abs(inst.configuredSampleRate - clampedSR) >= 1.0 {
                    reconfigureAudioFormatLocked(inst, sampleRate: clampedSR)
                } else {
                    inst.dryDelay.reset()
                    inst.sampleTimeCursor = 0
                    #if os(macOS)
                    inst.auAudioUnit?.reset()
                    #endif
                }
            }
        }
    }

    public func resetBuffers() {
        let snapshot: [HostedInstance] = lock.withLock { instances }
        for inst in snapshot {
            inst.renderLock.withLock {
                inst.dryDelay.reset()
                inst.sampleTimeCursor = 0
                #if os(macOS)
                inst.auAudioUnit?.reset()
                #endif
            }
        }
    }

    // MARK: - Deterministic Audio Block Processing (Off HAL Callback Thread)

    /// Processes a stereo float block in-place through all active, non-bypassed Audio Units in order.
    /// Guarantees dry/wet latency compensation, NaN/Inf sanitization, overload detection, and automatic fault bypass.
    public func processStereoInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        sampleRate: Double
    ) {
        guard frameCount > 0 else { return }

        lock.lock()
        if masterBypass || protectedOutputBypassed || instances.isEmpty {
            lock.unlock()
            return
        }
        let activeSnapshot = instances
        let simulatedFailures = _simulatedRenderFailureBySlotID
        lock.unlock()

        var didMutateStatus = false
        var newOverloadWarning: String? = nil

        for inst in activeSnapshot {
            inst.renderLock.lock()
            defer { inst.renderLock.unlock() }

            if inst.slot.isBypassed || inst.slot.status.isFailed {
                continue
            }

            // Deterministic test failure injection (C1 failure & recovery testing)
            if let simReason = simulatedFailures[inst.slot.id] {
                markInstanceFailedLocked(inst, reason: simReason)
                didMutateStatus = true
                continue
            }

            #if os(macOS)
            guard let au = inst.auAudioUnit else {
                continue
            }

            let startTime = CFAbsoluteTimeGetCurrent()
            let wetFraction = inst.slot.supportsCompensatedWetDry
                ? Float(max(0.0, min(1.0, inst.slot.wetPercent / 100.0)))
                : 1.0
            let needsDryMix = wetFraction < 0.999

            // Preallocated scratch buffer keeps clean dry input AND continuously advances the latency-aligned
            // dry delay line even at 100% wet so lowering wet% mid-track never plays stale samples.
            if inst.dryScratchL.count < frameCount {
                inst.dryScratchL = [Float](repeating: 0, count: frameCount)
                inst.dryScratchR = [Float](repeating: 0, count: frameCount)
            }
            if inst.slot.supportsCompensatedWetDry && inst.slot.latencySamples > 0 {
                inst.dryScratchL.withUnsafeMutableBufferPointer { dLPtr in
                    inst.dryScratchR.withUnsafeMutableBufferPointer { dRPtr in
                        inst.dryDelay.process(
                            inLeft: left,
                            inRight: right,
                            dryLeft: dLPtr.baseAddress!,
                            dryRight: dRPtr.baseAddress!,
                            frameCount: frameCount
                        )
                    }
                }
            } else {
                inst.dryScratchL.withUnsafeMutableBufferPointer { dLPtr in
                    inst.dryScratchR.withUnsafeMutableBufferPointer { dRPtr in
                        dLPtr.baseAddress?.update(from: left, count: frameCount)
                        dRPtr.baseAddress?.update(from: right, count: frameCount)
                    }
                }
            }

            let renderStatus = renderThroughAudioUnitLocked(
                au: au,
                instance: inst,
                left: left,
                right: right,
                frameCount: frameCount
            )

            if renderStatus != noErr {
                for i in 0..<frameCount {
                    left[i] = inst.dryScratchL[i]
                    right[i] = inst.dryScratchR[i]
                }
                markInstanceFailedLocked(inst, reason: String(localized: "Audio Unit returned error code \(String(renderStatus)) during playback."))
                didMutateStatus = true
                continue
            }

            // Guard against NaN / Infinity output from unstable third-party plugins
            var hasNonFinite = false
            for i in 0..<frameCount {
                if !left[i].isFinite || !right[i].isFinite {
                    hasNonFinite = true
                    break
                }
            }
            if hasNonFinite {
                for i in 0..<frameCount {
                    left[i] = inst.dryScratchL[i]
                    right[i] = inst.dryScratchR[i]
                }
                markInstanceFailedLocked(inst, reason: String(localized: "Audio Unit produced non-finite output and was bypassed for safety."))
                didMutateStatus = true
                continue
            }

            // Apply latency-compensated wet/dry blend
            if needsDryMix {
                let dryFraction = 1.0 - wetFraction
                for i in 0..<frameCount {
                    left[i] = left[i] * wetFraction + inst.dryScratchL[i] * dryFraction
                    right[i] = right[i] * wetFraction + inst.dryScratchR[i] * dryFraction
                }
            }

            // Overload budget check (if a plugin takes >85% of block real-time duration repeatedly, warn & isolate)
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let blockDuration = Double(frameCount) / max(8_000.0, sampleRate)
            if elapsed > blockDuration * 0.85 {
                inst.consecutiveOverloads += 1
                if inst.consecutiveOverloads >= 6 {
                    newOverloadWarning = String(localized: "\(inst.slot.descriptor.name) exceeded the audio processing budget. Bypass effects or lower chain load to prevent dropouts.")
                    markInstanceFailedLocked(inst, reason: String(localized: "Processing overload detected; bypassed automatically to protect playback."))
                    didMutateStatus = true
                }
            } else {
                inst.consecutiveOverloads = 0
            }
            #endif
        }

        if didMutateStatus || newOverloadWarning != nil {
            let (instancesCopy, callback, warning) = lock.withLock { () -> ([HostedInstance], (@Sendable ([AudioUnitChainSlot], String?) -> Void)?, String?) in
                if let w = newOverloadWarning {
                    lastOverloadWarning = w
                }
                return (instances, _onChainStateUpdated, lastOverloadWarning)
            }
            if let callback {
                let slotsCopy = snapshotSlots(for: instancesCopy)
                DispatchQueue.main.async {
                    callback(slotsCopy, warning)
                }
            }
        }
    }

    /// Must be called ONLY while `inst.renderLock` is held (never acquires `host.lock`).
    private func markInstanceFailedLocked(_ inst: HostedInstance, reason: String) {
        inst.slot.isBypassed = true
        inst.slot.status = .failed(reason: reason)
        inst.slot.failureCount += 1
    }

    // MARK: - Private Audio Unit Instantiation & Rendering Helpers

    private func instantiateHostedInstance(for slot: AudioUnitChainSlot, sampleRate: Double) async -> HostedInstance {
        let inst = HostedInstance(slot: slot)
        #if os(macOS)
        let acd = AudioComponentDescription(
            componentType: slot.descriptor.componentType,
            componentSubType: slot.descriptor.componentSubType,
            componentManufacturer: slot.descriptor.componentManufacturer,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let options: AudioComponentInstantiationOptions = slot.descriptor.isV3 && slot.descriptor.isOutOfProcessCapable
            ? .loadOutOfProcess
            : .loadInProcess

        do {
            let au = try await AUAudioUnit.instantiate(with: acd, options: options)
            if let stateData = slot.savedFullStateData,
               let plist = try? PropertyListSerialization.propertyList(from: stateData, options: [], format: nil) as? [String: Any] {
                au.fullState = plist
            }
            inst.renderLock.withLock {
                inst.auAudioUnit = au
                reconfigureAudioFormatLocked(inst, sampleRate: sampleRate)
                if !inst.slot.status.isFailed {
                    inst.slot.status = inst.slot.isBypassed ? .bypassed : .active
                }
            }
        } catch {
            inst.slot.isBypassed = true
            #if MAC_APP_STORE
            let sandboxNote = slot.descriptor.isV3
                ? ""
                : " " + String(localized: "Audio Unit v2 plug-ins that do not support App Sandbox cannot load in the Mac App Store edition; use an AUv3 version if available.")
            #else
            let sandboxNote = ""
            #endif
            inst.slot.status = .failed(reason: String(localized: "Could not load \(slot.descriptor.name): \(error.localizedDescription)\(sandboxNote)"))
            inst.slot.failureCount += 1
        }
        #endif
        return inst
    }

    private func reconfigureAudioFormatLocked(_ inst: HostedInstance, sampleRate: Double) {
        #if os(macOS)
        guard let au = inst.auAudioUnit else { return }
        guard au.inputBusses.count > 0 && au.outputBusses.count > 0 else {
            inst.slot.isBypassed = true
            inst.slot.status = .failed(reason: String(localized: "\(inst.slot.descriptor.name) does not expose stereo input and output busses."))
            inst.slot.failureCount += 1
            return
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        if au.renderResourcesAllocated {
            au.deallocateRenderResources()
        }
        do {
            au.maximumFramesToRender = UInt32(inst.maxFrames)
            try au.inputBusses[0].setFormat(format)
            au.inputBusses[0].isEnabled = true
            try au.outputBusses[0].setFormat(format)
            au.outputBusses[0].isEnabled = true
            try au.allocateRenderResources()
            inst.inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(inst.maxFrames))
            inst.outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(inst.maxFrames))
            inst.dryScratchL = [Float](repeating: 0, count: inst.maxFrames)
            inst.dryScratchR = [Float](repeating: 0, count: inst.maxFrames)
            inst.configuredSampleRate = sampleRate
            inst.sampleTimeCursor = 0

            let rawLatency = au.latency
            if rawLatency.isFinite && rawLatency >= 0.0 {
                let latSec = rawLatency
                let latSamples = Int(clamped: (latSec * sampleRate).rounded())
                inst.slot.latencySeconds = latSec
                inst.slot.latencySamples = latSamples

                if inst.dryDelay.configure(delaySamples: latSamples) {
                    inst.slot.supportsCompensatedWetDry = true
                    inst.slot.wetDryUnavailableReason = nil
                } else {
                    inst.slot.supportsCompensatedWetDry = false
                    inst.slot.wetPercent = 100.0
                    inst.slot.wetDryUnavailableReason = String(localized: "Reported latency (\(latSamples) samples) exceeds dry compensation buffer; locked to 100% wet.")
                }
            } else {
                inst.slot.latencySeconds = 0.0
                inst.slot.latencySamples = 0
                inst.slot.supportsCompensatedWetDry = false
                inst.slot.wetPercent = 100.0
                inst.slot.wetDryUnavailableReason = String(localized: "Plugin reported invalid latency; locked to 100% wet.")
            }
        } catch {
            inst.slot.isBypassed = true
            inst.slot.status = .failed(reason: String(localized: "Stereo format \(String(Int(sampleRate))) Hz is not supported by \(inst.slot.descriptor.name)."))
            inst.slot.failureCount += 1
        }
        #endif
    }

    #if os(macOS)
    private func renderThroughAudioUnitLocked(
        au: AUAudioUnit,
        instance: HostedInstance,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> OSStatus {
        guard let inBuf = instance.inputBuffer,
              let outBuf = instance.outputBuffer,
              let inCh = inBuf.floatChannelData,
              let outCh = outBuf.floatChannelData else {
            return noErr
        }

        let renderBlock = au.renderBlock
        let outList = instance.outBufferList
        var offset = 0
        var timeStamp = AudioTimeStamp()
        timeStamp.mFlags = .sampleTimeValid
        timeStamp.mSampleTime = instance.sampleTimeCursor

        while offset < frameCount {
            let chunk = min(instance.maxFrames, frameCount - offset)
            let chunkBytes = UInt32(chunk * MemoryLayout<Float>.size)
            inBuf.frameLength = AVAudioFrameCount(chunk)
            outBuf.frameLength = AVAudioFrameCount(chunk)

            inCh[0].update(from: left.advanced(by: offset), count: chunk)
            inCh[1].update(from: right.advanced(by: offset), count: chunk)

            // Reuse preallocated 2-channel AudioBufferList (zero heap allocation per chunk)
            outList[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: chunkBytes, mData: UnsafeMutableRawPointer(outCh[0]))
            outList[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: chunkBytes, mData: UnsafeMutableRawPointer(outCh[1]))

            var flags: AudioUnitRenderActionFlags = []
            let status = renderBlock(
                &flags,
                &timeStamp,
                AVAudioFrameCount(chunk),
                0,
                outList.unsafeMutablePointer,
                { _, _, pullFrames, _, inputDataList -> OSStatus in
                    let abl = UnsafeMutableAudioBufferListPointer(inputDataList)
                    let count = min(Int(pullFrames), chunk)
                    let pullBytes = UInt32(count * MemoryLayout<Float>.size)
                    for ch in 0..<min(abl.count, 2) {
                        if let dst = abl[ch].mData?.assumingMemoryBound(to: Float.self) {
                            dst.update(from: inCh[ch], count: count)
                        } else {
                            abl[ch].mData = UnsafeMutableRawPointer(inCh[ch])
                        }
                        abl[ch].mDataByteSize = pullBytes
                        abl[ch].mNumberChannels = 1
                    }
                    return noErr
                }
            )
            if status != noErr {
                return status
            }

            if let renderedL = outList[0].mData?.assumingMemoryBound(to: Float.self),
               let renderedR = outList[1].mData?.assumingMemoryBound(to: Float.self) {
                left.advanced(by: offset).update(from: renderedL, count: chunk)
                right.advanced(by: offset).update(from: renderedR, count: chunk)
            } else {
                left.advanced(by: offset).update(from: outCh[0], count: chunk)
                right.advanced(by: offset).update(from: outCh[1], count: chunk)
            }
            timeStamp.mSampleTime += Double(chunk)
            instance.sampleTimeCursor = timeStamp.mSampleTime
            offset += chunk
        }
        return noErr
    }
    #endif
}
