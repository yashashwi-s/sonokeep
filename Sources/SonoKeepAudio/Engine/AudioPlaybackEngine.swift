import Foundation
import AVFoundation
#if os(macOS)
import AppKit
import CoreAudio
#else
import AudioToolbox
#endif
import os
import SonoKeepCore

/// Reference-type wrapper around wait-free `CompatAtomicBool` for safe cross-thread capture.
internal final class AtomicBoolFlag: @unchecked Sendable {
    private let storage: CompatAtomicBool

    init(_ initialValue: Bool = false) {
        self.storage = CompatAtomicBool(initialValue)
    }

    func load() -> Bool {
        storage.load(ordering: .acquiring)
    }

    func store(_ value: Bool) {
        storage.store(value, ordering: .releasing)
    }
}

/// Safe float-to-Int clamping helpers for resampled output frame and crossfade scheduling math.
internal enum AudioFrameBoundsMath {
    static func clampedResampledOutputFrames(
        inputRemaining: Int64,
        ratio: Double,
        limit: Int
    ) -> Int {
        guard limit > 0 else { return 0 }
        guard inputRemaining > 0, ratio.isFinite, ratio > 0 else { return 1 }
        let scaled = floor(Double(inputRemaining) * ratio)
        guard scaled.isFinite else {
            return scaled > 0 ? limit : 1
        }
        guard scaled > 0 else { return 1 }
        let capped = min(Double(limit), scaled)
        return max(1, min(limit, Int(clamped: capped)))
    }

    static func clampedFramesUntilCrossfade(
        secondsUntilCrossfade: Double,
        outputSampleRate: Double,
        limit: Int
    ) -> Int {
        guard limit > 0 else { return 0 }
        guard secondsUntilCrossfade.isFinite, secondsUntilCrossfade > 0,
              outputSampleRate.isFinite, outputSampleRate > 0 else {
            return limit
        }
        let scaled = (secondsUntilCrossfade * outputSampleRate).rounded()
        guard scaled.isFinite else {
            return scaled > 0 ? limit : 1
        }
        guard scaled > 0 else { return 1 }
        let capped = min(Double(limit), scaled)
        return max(1, min(limit, Int(clamped: capped)))
    }
}

/// Thread-safe (`NSLock`-protected) live ReplayGain settings box shared between `@MainActor`
/// `AudioPlaybackEngine` and the background decode reader thread so ReplayGain changes apply
/// immediately to upcoming gapless/crossfade transitions without stale captures.
internal final class LiveReplayGainSettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _settings: ReplayGainSettings
    private var _isSequentialAlbumPlayback: Bool

    init(settings: ReplayGainSettings = ReplayGainSettings(), isSequentialAlbumPlayback: Bool = true) {
        self._settings = settings
        self._isSequentialAlbumPlayback = isSequentialAlbumPlayback
    }

    func update(settings: ReplayGainSettings, isSequentialAlbumPlayback: Bool) {
        lock.lock()
        _settings = settings
        _isSequentialAlbumPlayback = isSequentialAlbumPlayback
        lock.unlock()
    }

    func snapshot() -> (settings: ReplayGainSettings, isSequentialAlbumPlayback: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (_settings, _isSequentialAlbumPlayback)
    }
}

/// Thread-safe live playback speed box shared between `@MainActor` `AudioPlaybackEngine` and the
/// background decode reader thread (B5).
internal final class LivePlaybackSpeedConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _rate: Double = 1.0
    private var _preservePitch: Bool = true
    private var _bypassed: Bool = false

    func update(rate: Double, preservePitch: Bool, bypassed: Bool) {
        lock.lock()
        _rate = max(0.5, min(2.0, rate))
        _preservePitch = preservePitch
        _bypassed = bypassed
        lock.unlock()
    }

    func snapshot() -> (rate: Double, preservePitch: Bool, bypassed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (_rate, _preservePitch, _bypassed)
    }
}

/// Thread-safe live Wave M rehearsal session box shared between `@MainActor` `AudioPlaybackEngine`
/// and the background decode reader thread.
internal final class LivePracticeSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _session = PracticeSession()
    private var _bypassed: Bool = false
    private var _revision: UInt64 = 0

    func update(session: PracticeSession, bypassed: Bool, bumpRevision: Bool) {
        lock.lock()
        _session = session
        _bypassed = bypassed
        if bumpRevision {
            _revision &+= 1
        }
        lock.unlock()
    }

    func setBypassed(_ bypassed: Bool) {
        lock.lock()
        if _bypassed != bypassed {
            _bypassed = bypassed
            _revision &+= 1
        }
        lock.unlock()
    }

    func snapshot() -> (session: PracticeSession, bypassed: Bool, revision: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (_session, _bypassed, _revision)
    }
}

// MARK: - Lock-Free Stereo PCM Ring Buffer (SPSC)

/// Wait-free Single-Producer Single-Consumer stereo Float32 ring buffer.
/// Producer = background decode thread; Consumer = real-time CoreAudio render callback.
internal final class StereoPCMRingBuffer: @unchecked Sendable {
    let capacityFrames: Int
    private let mask: UInt64
    private let leftStorage: UnsafeMutablePointer<Float>
    private let rightStorage: UnsafeMutablePointer<Float>
    private let writeIndex = CompatAtomicUInt64(0)
    private let readIndex = CompatAtomicUInt64(0)
    private let flushRequested = CompatAtomicBool(false)
    private let flushTargetWriteFrame = CompatAtomicUInt64(0)

    /// Returns a power-of-two ring capacity holding at least `minimumSeconds` (default 2s) at `sampleRate`.
    static func recommendedCapacityFrames(forSampleRate sampleRate: Double, minimumSeconds: Double = 2.0) -> Int {
        let clampedRate = max(8000.0, sampleRate)
        let minFrames = max(131_072, Int(ceil(clampedRate * max(0.5, minimumSeconds))))
        var cap = 1024
        while cap < minFrames && cap < 4_194_304 {
            cap <<= 1
        }
        return cap
    }

    /// Safe clamped signed frame difference that can never trap on wraparound or transient index lag.
    @inline(__always)
    internal static func clampedUsedFrames(write w: UInt64, read r: UInt64, capacity: Int) -> Int {
        let signedDiff = Int64(bitPattern: w &- r)
        if signedDiff <= 0 { return 0 }
        if signedDiff >= Int64(capacity) { return capacity }
        return Int(signedDiff)
    }

    init(capacityPowerOfTwo: Int = 131_072) {
        // Ensure power of two >= 1024
        var cap = 1024
        while cap < capacityPowerOfTwo { cap <<= 1 }
        self.capacityFrames = cap
        self.mask = UInt64(cap - 1)
        self.leftStorage = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        self.rightStorage = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        self.leftStorage.initialize(repeating: 0, count: cap)
        self.rightStorage.initialize(repeating: 0, count: cap)
    }

    deinit {
        leftStorage.deallocate()
        rightStorage.deallocate()
    }

    var currentWriteFrame: UInt64 {
        writeIndex.load(ordering: .acquiring)
    }

    var currentReadFrame: UInt64 {
        readIndex.load(ordering: .acquiring)
    }

    var isFlushPending: Bool {
        flushRequested.load(ordering: .acquiring)
    }

    var availableToRead: Int {
        var r = readIndex.load(ordering: .acquiring)
        if flushRequested.load(ordering: .acquiring) {
            let target = flushTargetWriteFrame.load(ordering: .acquiring)
            if Int64(bitPattern: target &- r) > 0 {
                r = target
            }
        }
        let w = writeIndex.load(ordering: .acquiring)
        return Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames)
    }

    var availableToWrite: Int {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        return max(0, capacityFrames - Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames))
    }

    /// Resets indices (caller must ensure BOTH producer and consumer are stopped/quiescent).
    func reset() {
        flushRequested.store(false, ordering: .releasing)
        flushTargetWriteFrame.store(0, ordering: .releasing)
        writeIndex.store(0, ordering: .releasing)
        readIndex.store(0, ordering: .releasing)
    }

    /// Requests a lock-free consumer-owned flush up to the current `writeIndex`.
    /// Safe to call while the real-time render thread is running; never overwrites `readIndex` from the main thread.
    /// Returns the monotonic ring frame at which subsequent writes will begin.
    @discardableResult
    func requestFlush() -> UInt64 {
        let target = writeIndex.load(ordering: .acquiring)
        flushTargetWriteFrame.store(target, ordering: .releasing)
        flushRequested.store(true, ordering: .releasing)
        return target
    }

    /// Flushes buffered frames safely: advances `readIndex` synchronously ONLY when `consumerIsStopped == true`,
    /// otherwise defers advancement to the render thread via `requestFlush()`.
    @discardableResult
    func flush(consumerIsStopped: Bool) -> UInt64 {
        let target = writeIndex.load(ordering: .acquiring)
        if consumerIsStopped {
            flushRequested.store(false, ordering: .releasing)
            flushTargetWriteFrame.store(target, ordering: .releasing)
            readIndex.store(target, ordering: .releasing)
            return target
        }
        return requestFlush()
    }

    @discardableResult
    func write(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = max(0, capacityFrames - Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames))
        let count = min(frameCount, free)
        guard count > 0 else { return 0 }

        let startPos = Int(w & mask)
        let firstPart = min(count, capacityFrames - startPos)
        let secondPart = count - firstPart

        leftStorage.advanced(by: startPos).update(from: left, count: firstPart)
        rightStorage.advanced(by: startPos).update(from: right, count: firstPart)

        if secondPart > 0 {
            leftStorage.update(from: left.advanced(by: firstPart), count: secondPart)
            rightStorage.update(from: right.advanced(by: firstPart), count: secondPart)
        }

        writeIndex.store(w &+ UInt64(count), ordering: .releasing)
        return count
    }

    @discardableResult
    func read(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        var r = readIndex.load(ordering: .relaxed)
        if flushRequested.exchange(false, ordering: .acquiringAndReleasing) {
            let target = flushTargetWriteFrame.load(ordering: .acquiring)
            if Int64(bitPattern: target &- r) > 0 {
                r = target
                readIndex.store(r, ordering: .releasing)
            }
        }
        let w = writeIndex.load(ordering: .acquiring)
        let avail = Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames)
        let count = min(frameCount, avail)
        guard count > 0 else { return 0 }

        let startPos = Int(r & mask)
        let firstPart = min(count, capacityFrames - startPos)
        let secondPart = count - firstPart

        left.update(from: leftStorage.advanced(by: startPos), count: firstPart)
        right.update(from: rightStorage.advanced(by: startPos), count: firstPart)

        if secondPart > 0 {
            left.advanced(by: firstPart).update(from: leftStorage, count: secondPart)
            right.advanced(by: firstPart).update(from: rightStorage, count: secondPart)
        }

        readIndex.store(r &+ UInt64(count), ordering: .releasing)
        return count
    }
}

// MARK: - Wait-Free POD Ring Buffer & RT Event Structures

/// Power-of-two wait-free Single-Producer Single-Consumer ring buffer for trivial POD structs.
internal final class LockFreePODRing<Element>: @unchecked Sendable {
    let capacity: Int
    private let mask: UInt64
    private let storage: UnsafeMutablePointer<Element>
    private let writeIndex = CompatAtomicUInt64(0)
    private let readIndex = CompatAtomicUInt64(0)

    init(capacityPowerOfTwo: Int = 64, defaultValue: Element) {
        var cap = 4
        while cap < capacityPowerOfTwo { cap <<= 1 }
        self.capacity = cap
        self.mask = UInt64(cap - 1)
        self.storage = UnsafeMutablePointer<Element>.allocate(capacity: cap)
        self.storage.initialize(repeating: defaultValue, count: cap)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    var count: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        let diff = Int64(bitPattern: w &- r)
        if diff <= 0 { return 0 }
        if diff >= Int64(capacity) { return capacity }
        return Int(diff)
    }

    var isEmpty: Bool {
        count == 0
    }

    @discardableResult
    func push(_ value: Element) -> Bool {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        if Int64(bitPattern: w &- r) >= Int64(capacity) {
            return false
        }
        storage[Int(w & mask)] = value
        writeIndex.store(w &+ 1, ordering: .releasing)
        return true
    }

    func peek() -> Element? {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        guard Int64(bitPattern: w &- r) > 0 else { return nil }
        return storage[Int(r & mask)]
    }

    func pop() -> Element? {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        guard Int64(bitPattern: w &- r) > 0 else { return nil }
        let value = storage[Int(r & mask)]
        readIndex.store(r &+ 1, ordering: .releasing)
        return value
    }

    /// Resets indices (caller must ensure both producer and consumer are quiescent).
    func reset() {
        writeIndex.store(0, ordering: .releasing)
        readIndex.store(0, ordering: .releasing)
    }
}

/// Real-time POD segment boundary marker (contains zero reference-counted Swift objects).
internal struct RTSegmentMarker: Sendable, Equatable {
    var ringFrame: UInt64
    var markerID: UInt64
    var generation: UInt64
    var baseSeconds: Double
    var mediaSpeedRate: Double
    var replayGainLinear: Float
    var replayGainBypassed: Bool
    var preventClipping: Bool
    var isDoP: Bool
    var isLoopWrap: Bool
    var wasCrossfaded: Bool = false

    static let empty = RTSegmentMarker(
        ringFrame: 0,
        markerID: 0,
        generation: 0,
        baseSeconds: 0.0,
        mediaSpeedRate: 1.0,
        replayGainLinear: 1.0,
        replayGainBypassed: true,
        preventClipping: false,
        isDoP: false,
        isLoopWrap: false
    )
}

/// Real-time POD render notification pushed wait-free from the CoreAudio thread and drained on `@MainActor`.
internal struct RTRenderEvent: Sendable, Equatable {
    enum Kind: UInt8, Sendable, Equatable {
        case none = 0
        case segmentAdvanced = 1
        case streamCompleted = 2
        case fadeOutActionReached = 3
        case sleepFadeFinished = 4
    }

    var kind: Kind
    var generation: UInt64
    var markerID: UInt64
    var fadeActionRaw: Int32

    static let empty = RTRenderEvent(kind: .none, generation: 0, markerID: 0, fadeActionRaw: 0)
}

// MARK: - Mastering-Quality Streaming Resampler & ITU-R BS.775 Downmix

/// Mastering-quality streaming resampler backed by `AVAudioConverter` (`AVAudioQuality.max`,
/// `AVSampleRateConverterAlgorithm_Mastering`) with strict bit-transparent bypass
/// whenever `isIdentity || isDoP` and ITU-R BS.775 normalized multichannel downmix.
internal final class StreamingStereoResampler: @unchecked Sendable {
    let inputRate: Double
    let outputRate: Double
    let isIdentity: Bool

    private var converter: AVAudioConverter?
    private var inputPCMBuffer: AVAudioPCMBuffer?
    private var outputPCMBuffer: AVAudioPCMBuffer?
    private var converterOutputFormat: AVAudioFormat?
    private var decoderEOF: Bool = false
    /// Two songs of a gapless album pass through the converter as one. Converted alone, each would end and begin against
    /// silence, which is a tick where they meet.
    private var openNext: (() -> (any PCMStreamDecoder)?)?
    private var followingDecoder: (any PCMStreamDecoder)?
    private var framesTaken: Int64 = 0
    private var framesGiven: Int64 = 0
    /// How many frames after the last one returned the following song begins. Negative: inside the block just returned.
    private(set) var framesUntilNextSong: Int?
    private var scratchInterleaved: [Float] = []
    /// At the end Apple's converter still holds about 575 frames of the song, but returns no more than 4,096 for them.
    /// Raised to more than seven times its rate (48 to 384 kHz), a song lost its last milliseconds. There it gets silence
    /// after the song instead of being told the end, and the sound is cut at the right length.
    private let endsWithSilence: Bool
    private var framesInAll: Int64 { Int64(clamped: (Double(framesTaken) * outputRate / inputRate).rounded()) }

    // Hermite fallback state used only if AVAudioConverter rejects an exotic sample rate
    private var srcLeft: [Float] = []
    private var srcRight: [Float] = []
    private var srcAvailable: Int = 0
    private var fracPos: Double = 0.0
    private let step: Double

    internal var usesMasteringAVAudioConverter: Bool {
        converter != nil && !isIdentity
    }

    init(inputRate: Double, outputRate: Double) {
        self.inputRate = max(1.0, inputRate)
        self.outputRate = max(1.0, outputRate)
        self.isIdentity = abs(self.inputRate - self.outputRate) < 1.0
        self.step = self.inputRate / self.outputRate
        self.endsWithSilence = self.outputRate > self.inputRate * 6

        if !self.isIdentity,
           let inFmt = AVAudioFormat(
               commonFormat: .pcmFormatFloat32,
               sampleRate: self.inputRate,
               channels: 2,
               interleaved: false
           ),
           let outFmt = AVAudioFormat(
               commonFormat: .pcmFormatFloat32,
               sampleRate: self.outputRate,
               channels: 2,
               interleaved: false
           ),
           let conv = AVAudioConverter(from: inFmt, to: outFmt) {
            conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            conv.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            self.converter = conv
            self.converterOutputFormat = outFmt
            self.inputPCMBuffer = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 4096)
            self.outputPCMBuffer = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 4096)
        }
    }

    func reset() {
        converter?.reset()
        srcLeft.removeAll(keepingCapacity: true)
        srcRight.removeAll(keepingCapacity: true)
        srcAvailable = 0
        fracPos = 0.0
        decoderEOF = false
        framesTaken = 0
        framesGiven = 0
        framesUntilNextSong = nil
    }

    /// The frame of the song that is heard next. The converter reads ahead, so the decoder is already up to 575 frames further.
    func framesHeard(of decoder: any PCMStreamDecoder) -> Int64 {
        decoder.currentFrame - framesTaken + Int64(clamped: (Double(framesGiven) * inputRate / outputRate).rounded(.down))
    }

    /// The feeder has told everyone where the following song begins.
    func forgetNextSong() { framesUntilNextSong = nil }

    /// Pulls up to `maxOutputFrames` stereo frames from `decoder`, resampling cleanly with mastering quality if needed.
    /// - Parameter openNext: asked once `decoder` has nothing more, for a song with the same sample rate that follows
    ///   without a gap. See `framesUntilNextSong` for where it begins. Without conversion it is never asked.
    func readStereoFrames(
        from decoder: any PCMStreamDecoder,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        maxOutputFrames: Int,
        openNext: (() -> (any PCMStreamDecoder)?)? = nil
    ) throws -> Int {
        guard maxOutputFrames > 0 else { return 0 }

        let channels = max(1, decoder.format.channels)
        let isDoP = decoder.format.isDoP
        if isIdentity || isDoP {
            let needed = maxOutputFrames * channels
            if scratchInterleaved.count < needed {
                scratchInterleaved = [Float](repeating: 0, count: needed)
            }
            let framesRead = try scratchInterleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: maxOutputFrames)
            }
            guard framesRead > 0 else { return 0 }
            Self.deinterleaveToStereo(
                interleaved: scratchInterleaved,
                channels: channels,
                frames: framesRead,
                isDoP: isDoP,
                left: left,
                right: right
            )
            return framesRead
        }

        if let conv = converter, let inBuf = inputPCMBuffer, let outFmt = converterOutputFormat {
            if endsWithSilence, decoderEOF, framesGiven >= framesInAll { return 0 }
            // AVAudioConverter fills up to outputPCMBuffer.frameCapacity (ignoring smaller frameLength),
            // so frameCapacity must match maxOutputFrames exactly to avoid over-producing past the caller's buffer.
            if outputPCMBuffer == nil || Int(outputPCMBuffer!.frameCapacity) != maxOutputFrames {
                outputPCMBuffer = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(maxOutputFrames))
            }
            guard let outBuf = outputPCMBuffer else {
                return try readStereoFramesCubicFallback(from: decoder, left: left, right: right, maxOutputFrames: maxOutputFrames)
            }

            self.openNext = openNext
            followingDecoder = nil
            defer {
                self.openNext = nil
                followingDecoder = nil
            }
            outBuf.frameLength = AVAudioFrameCount(maxOutputFrames)
            var convertError: NSError?
            var pullError: Error?

            let status = conv.convert(to: outBuf, error: &convertError) { [weak self] inNumPackets, outStatus in
                guard let self else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let requestFrames = max(1, min(Int(inNumPackets), Int(inBuf.frameCapacity)))
                if self.decoderEOF { return self.end(inBuf, frames: requestFrames, outStatus) }
                do {
                    var source = self.followingDecoder ?? decoder
                    var read = try self.readInterleaved(from: source, frames: requestFrames)
                    if read == 0, self.framesUntilNextSong == nil, let next = self.openNext?() {
                        self.openNext = nil
                        self.followingDecoder = next
                        // The first frame that lies on the following song or behind its beginning.
                        let begin = (Double(self.framesTaken) * self.outputRate / self.inputRate - 1e-6).rounded(.up)
                        self.framesUntilNextSong = Int(clamped: begin) - Int(self.framesGiven)
                        source = next
                        read = try self.readInterleaved(from: source, frames: requestFrames)
                    }
                    if read == 0 {
                        self.decoderEOF = true
                        return self.end(inBuf, frames: requestFrames, outStatus)
                    }
                    self.framesTaken += Int64(read)
                    guard let channelData = inBuf.floatChannelData else {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    Self.deinterleaveToStereo(
                        interleaved: self.scratchInterleaved,
                        channels: max(1, source.format.channels),
                        frames: read,
                        isDoP: false,
                        left: channelData[0],
                        right: channelData[1]
                    )
                    inBuf.frameLength = AVAudioFrameCount(read)
                    outStatus.pointee = .haveData
                    return inBuf
                } catch {
                    pullError = error
                    self.decoderEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if let pullError {
                throw pullError
            }
            if status == .error, let err = convertError {
                throw SonoKeepError.audioEngineError(String(localized: "Sample rate conversion failed: \(err.localizedDescription)"))
            }

            var produced = min(Int(outBuf.frameLength), maxOutputFrames)
            if endsWithSilence, decoderEOF { produced = min(produced, max(0, Int(framesInAll - framesGiven))) }
            if produced > 0, let outCh = outBuf.floatChannelData {
                left.update(from: outCh[0], count: produced)
                right.update(from: outCh[1], count: produced)
            }
            framesGiven += Int64(produced)
            if let frames = framesUntilNextSong { framesUntilNextSong = frames - produced }
            return produced
        }

        return try readStereoFramesCubicFallback(from: decoder, left: left, right: right, maxOutputFrames: maxOutputFrames)
    }

    /// What the converter gets when the song has nothing more.
    private func end(
        _ buffer: AVAudioPCMBuffer, frames: Int, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>
    ) -> AVAudioBuffer? {
        guard endsWithSilence, let channels = buffer.floatChannelData else {
            status.pointee = .endOfStream
            return nil
        }
        for channel in 0..<2 { channels[channel].update(repeating: 0, count: frames) }
        buffer.frameLength = AVAudioFrameCount(frames)
        status.pointee = .haveData
        return buffer
    }

    private func readInterleaved(from decoder: any PCMStreamDecoder, frames: Int) throws -> Int {
        let needed = frames * max(1, decoder.format.channels)
        if scratchInterleaved.count < needed { scratchInterleaved = [Float](repeating: 0, count: needed) }
        return try scratchInterleaved.withUnsafeMutableBufferPointer { try decoder.readFrames(into: $0.baseAddress!, maxFrames: frames) }
    }

    internal func readStereoFramesCubicFallback(
        from decoder: any PCMStreamDecoder,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        maxOutputFrames: Int
    ) throws -> Int {
        var produced = 0
        while produced < maxOutputFrames {
            let neededIndex = Int(floor(fracPos)) + 3
            if neededIndex >= srcAvailable && !decoderEOF {
                try pullSourceChunk(from: decoder, minSamples: max(1024, Int(ceil(Double(maxOutputFrames - produced) * step)) + 8))
            }

            let baseIdx = Int(floor(fracPos))
            if baseIdx >= srcAvailable {
                break
            }
            if baseIdx + 2 >= srcAvailable && !decoderEOF {
                break
            }

            let t = Float(fracPos - Double(baseIdx))
            let i0 = max(0, baseIdx - 1)
            let i1 = min(srcAvailable - 1, baseIdx)
            let i2 = min(srcAvailable - 1, baseIdx + 1)
            let i3 = min(srcAvailable - 1, baseIdx + 2)

            left[produced] = Self.hermite(srcLeft[i0], srcLeft[i1], srcLeft[i2], srcLeft[i3], t)
            right[produced] = Self.hermite(srcRight[i0], srcRight[i1], srcRight[i2], srcRight[i3], t)

            produced += 1
            fracPos += step

            let rawConsume = Int(floor(fracPos)) - 2
            if rawConsume > 1024 {
                let consume = min(min(srcLeft.count, srcRight.count), rawConsume)
                if consume > 0 {
                    srcLeft.removeFirst(consume)
                    srcRight.removeFirst(consume)
                    srcAvailable = min(srcLeft.count, srcRight.count)
                    fracPos -= Double(consume)
                }
            }
        }
        return produced
    }

    private func pullSourceChunk(from decoder: any PCMStreamDecoder, minSamples: Int) throws {
        let channels = max(1, decoder.format.channels)
        let neededFloats = minSamples * channels
        if scratchInterleaved.count < neededFloats {
            scratchInterleaved = [Float](repeating: 0, count: neededFloats)
        }
        let read = try scratchInterleaved.withUnsafeMutableBufferPointer { buf -> Int in
            try decoder.readFrames(into: buf.baseAddress!, maxFrames: minSamples)
        }
        if read == 0 {
            decoderEOF = true
            return
        }

        var tmpL = [Float](repeating: 0, count: read)
        var tmpR = [Float](repeating: 0, count: read)
        tmpL.withUnsafeMutableBufferPointer { lPtr in
            tmpR.withUnsafeMutableBufferPointer { rPtr in
                Self.deinterleaveToStereo(
                    interleaved: scratchInterleaved,
                    channels: channels,
                    frames: read,
                    isDoP: false,
                    left: lPtr.baseAddress!,
                    right: rPtr.baseAddress!
                )
            }
        }
        srcLeft.append(contentsOf: tmpL)
        srcRight.append(contentsOf: tmpR)
        srcAvailable += read
    }

    @inline(__always)
    private static func hermite(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ t: Float) -> Float {
        let c0 = y1
        let c1 = 0.5 * (y2 - y0)
        let c2 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
        let c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
        return ((c3 * t + c2) * t + c1) * t + c0
    }

    /// Deinterleaves and downmixes PCM frames to stereo.
    /// Stereo (`channels == 2`) and DoP streams are copied bit-identically with zero arithmetic.
    /// Multichannel PCM (`>= 3` channels) uses ITU-R BS.775 normalized downmix so center and surround
    /// channels are preserved at -3 dB relative weight and full-scale inputs never clip.
    @inline(__always)
    internal static func deinterleaveToStereo(
        interleaved: [Float],
        channels: Int,
        frames: Int,
        isDoP: Bool = false,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        if channels == 1 {
            for i in 0..<frames {
                let s = interleaved[i]
                left[i] = s
                right[i] = s
            }
            return
        }

        if channels == 2 || isDoP {
            for i in 0..<frames {
                let base = i * channels
                left[i] = interleaved[base]
                right[i] = interleaved[base + 1]
            }
            return
        }

        // ITU-R BS.775-1 normalized stereo downmix (LFE omitted per recommendation, full-scale safe <= 1.0)
        let invSqrt2: Float = 0.7071067811865475

        switch channels {
        case 3:
            // L, R, C
            let norm: Float = 1.0 / (1.0 + invSqrt2)
            for i in 0..<frames {
                let base = i * 3
                let c = interleaved[base + 2] * invSqrt2
                left[i] = (interleaved[base] + c) * norm
                right[i] = (interleaved[base + 1] + c) * norm
            }
        case 4:
            // Quad: L, R, Ls, Rs
            let norm: Float = 1.0 / (1.0 + invSqrt2)
            for i in 0..<frames {
                let base = i * 4
                left[i] = (interleaved[base] + interleaved[base + 2] * invSqrt2) * norm
                right[i] = (interleaved[base + 1] + interleaved[base + 3] * invSqrt2) * norm
            }
        case 5:
            // 5.0: L, R, C, Ls, Rs
            let norm: Float = 1.0 / (1.0 + 2.0 * invSqrt2)
            for i in 0..<frames {
                let base = i * 5
                let c = interleaved[base + 2] * invSqrt2
                left[i] = (interleaved[base] + c + interleaved[base + 3] * invSqrt2) * norm
                right[i] = (interleaved[base + 1] + c + interleaved[base + 4] * invSqrt2) * norm
            }
        case 6:
            // 5.1 SMPTE/ITU: L, R, C, LFE, Ls, Rs
            let norm: Float = 1.0 / (1.0 + 2.0 * invSqrt2)
            for i in 0..<frames {
                let base = i * 6
                let c = interleaved[base + 2] * invSqrt2
                left[i] = (interleaved[base] + c + interleaved[base + 4] * invSqrt2) * norm
                right[i] = (interleaved[base + 1] + c + interleaved[base + 5] * invSqrt2) * norm
            }
        case 7:
            // 6.1: L, R, C, LFE, Ls, Rs, Cs
            let norm: Float = 1.0 / (1.0 + 2.0 * invSqrt2 + 0.5)
            for i in 0..<frames {
                let base = i * 7
                let c = interleaved[base + 2] * invSqrt2
                let cs = interleaved[base + 6] * 0.5
                left[i] = (interleaved[base] + c + interleaved[base + 4] * invSqrt2 + cs) * norm
                right[i] = (interleaved[base + 1] + c + interleaved[base + 5] * invSqrt2 + cs) * norm
            }
        default:
            // 7.1 (8ch) and higher: L, R, C, LFE, Ls, Rs, Lrs, Rrs (+ any extra pairs)
            let extraPairs = max(0, (channels - 8) / 2)
            let hasOddExtra = (channels - 8) % 2 == 1
            let weightSum: Float = 1.0 + 3.0 * invSqrt2 + Float(extraPairs) * invSqrt2 + (hasOddExtra ? 0.5 : 0.0)
            let norm: Float = 1.0 / weightSum
            for i in 0..<frames {
                let base = i * channels
                let c = interleaved[base + 2] * invSqrt2
                var l = interleaved[base] + c + interleaved[base + 4] * invSqrt2 + interleaved[base + 6] * invSqrt2
                var r = interleaved[base + 1] + c + interleaved[base + 5] * invSqrt2 + interleaved[base + 7] * invSqrt2
                var chIdx = 8
                while chIdx + 1 < channels {
                    l += interleaved[base + chIdx] * invSqrt2
                    r += interleaved[base + chIdx + 1] * invSqrt2
                    chIdx += 2
                }
                if chIdx < channels {
                    let monoExtra = interleaved[base + chIdx] * 0.5
                    l += monoExtra
                    r += monoExtra
                }
                left[i] = l * norm
                right[i] = r * norm
            }
        }
    }
}

/// The surround-to-stereo mix used for playback, for code that writes stereo files.
public enum StereoFoldDown {
    /// Replaces the first `frames` surround frames in `samples` with interleaved stereo frames.
    public static func fold(_ samples: inout [Float], channels: Int, frames: Int) {
        guard channels > 2, frames > 0, samples.count >= frames * channels else { return }
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        StreamingStereoResampler.deinterleaveToStereo(
            interleaved: samples, channels: channels, frames: frames, left: &left, right: &right
        )
        for frame in 0..<frames {
            samples[frame * 2] = left[frame]
            samples[frame * 2 + 1] = right[frame]
        }
    }
}

// MARK: - Gapless & Crossfade Stream Feeder

/// Describes a track transition or sample-accurate A-B loop wrap occurring at an exact frame offset within a rendered audio block.
public struct GaplessTransitionEvent: Sendable {
    public let frameOffsetInBlock: Int
    public let finishedTrack: Track
    public let nextTrack: Track
    public let nextFormat: DecodedAudioFormat
    public let wasCrossfaded: Bool
    public let isLoopWrap: Bool
    public let loopTargetSeconds: Double
    /// Media position the next track has already reached at this boundary: the crossfade overlap plus any trimmed leading silence.
    public let nextStartSeconds: Double

    public init(
        frameOffsetInBlock: Int,
        finishedTrack: Track,
        nextTrack: Track,
        nextFormat: DecodedAudioFormat,
        wasCrossfaded: Bool,
        isLoopWrap: Bool = false,
        loopTargetSeconds: Double = 0.0,
        nextStartSeconds: Double = 0.0
    ) {
        self.frameOffsetInBlock = frameOffsetInBlock
        self.finishedTrack = finishedTrack
        self.nextTrack = nextTrack
        self.nextFormat = nextFormat
        self.wasCrossfaded = wasCrossfaded
        self.isLoopWrap = isLoopWrap
        self.loopTargetSeconds = loopTargetSeconds
        self.nextStartSeconds = nextStartSeconds
    }
}

/// Manages seamless 0-sample-gap transitions, sample-accurate A-B looping, AND equal-power dual-decoder crossfading
/// across sequential `PCMStreamDecoder` tracks (including CUE sheet sub-tracks).
public final class GaplessStreamFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private var primaryTrack: Track
    private var primaryDecoder: any PCMStreamDecoder
    private var primaryResampler: StreamingStereoResampler

    private var nextTrack: Track?
    private var nextDecoder: (any PCMStreamDecoder)?
    private var nextResampler: StreamingStereoResampler?
    private var nextTransitionPlan: SweetFadePlan?
    private var nextStartFrame: Int64 = 0

    private var outputSampleRate: Double
    private var loopSeam = LoopSeam()
    /// The next song is being converted already, but its first frame has not been returned yet. See `framesUntilNextSong`.
    private var pendingJoin: (finished: Track, startSeconds: Double)?
    private var isCurrentlyCrossfading: Bool = false
    private var crossfadeFramesTotal: Int64 = 0
    private var crossfadeFramesElapsed: Int64 = 0
    private var crossfadeNextFramesEmitted: Int64 = 0
    /// `ReplayGainProcessor.crossfadeScale` for the two songs. Set by the engine before the first read.
    var crossfadeScaleProvider: (@Sendable (_ current: Track, _ next: Track, _ channels: (from: Int, to: Int)) -> Float)?
    private var crossfadeNextScale: Float = 1.0

    /// Queue change that arrived while a crossfade was audible. Applying it at once would cut the incoming track dead.
    private struct DeferredNext {
        let track: Track?
        let decoder: (any PCMStreamDecoder)?
        let sweetFadePlan: SweetFadePlan?
        let startFrame: Int64
    }
    private var deferredNext: DeferredNext?

    // Sample-accurate A-B loop bounds in primary decoder frames
    private var loopStartFrame: Int64?
    private var loopEndFrame: Int64?
    private var loopStartSeconds: Double = 0.0

    // Wait-free atomic mirrors so @MainActor timers/setters never contend on the I/O lock
    private let atomicIsCrossfading = CompatAtomicBool(false)
    private let atomicAllowTransition = CompatAtomicBool(true)
    private let atomicCrossfadeSecondsBits: CompatAtomicUInt64
    private let atomicSkipAlbumCrossfade = CompatAtomicBool(true)
    private let atomicCrossfadeProtectedBypass = CompatAtomicBool(false)

    // Scratch buffers for crossfade overlap blending
    private var fadeNextL: [Float] = []
    private var fadeNextR: [Float] = []

    public init(
        track: Track,
        decoder: any PCMStreamDecoder,
        outputSampleRate: Double,
        crossfadeSeconds: Double = 0.0,
        skipCrossfadeOnConsecutiveAlbumTracks: Bool = true,
        protectedOutputBypass: Bool = false
    ) {
        self.primaryTrack = track
        self.primaryDecoder = decoder
        self.outputSampleRate = max(8000.0, outputSampleRate)
        let clampedXfade = max(0.0, min(12.0, crossfadeSeconds))
        self.atomicCrossfadeSecondsBits = CompatAtomicUInt64(clampedXfade.bitPattern)
        self.atomicSkipAlbumCrossfade.store(skipCrossfadeOnConsecutiveAlbumTracks, ordering: .releasing)
        self.atomicCrossfadeProtectedBypass.store(protectedOutputBypass, ordering: .releasing)
        self.primaryResampler = StreamingStereoResampler(
            inputRate: decoder.format.sampleRate,
            outputRate: self.outputSampleRate
        )
    }

    deinit {
        closeAll()
    }

    public var currentTrack: Track {
        lock.lock()
        defer { lock.unlock() }
        return primaryTrack
    }

    public var currentFormat: DecodedAudioFormat {
        lock.lock()
        defer { lock.unlock() }
        return primaryDecoder.format
    }

    public var isCrossfading: Bool {
        atomicIsCrossfading.load(ordering: .acquiring)
    }

    public var currentTrackPositionSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        let sr = max(1.0, primaryDecoder.format.sampleRate)
        return Double(primaryDecoder.currentFrame) / sr
    }

    public func setCrossfadeSeconds(_ seconds: Double) {
        let clamped = max(0.0, min(12.0, seconds))
        atomicCrossfadeSecondsBits.store(clamped.bitPattern, ordering: .releasing)
    }

    public func setAllowTransition(_ allow: Bool) {
        atomicAllowTransition.store(allow, ordering: .releasing)
    }

    /// Configures a sample-accurate A-B loop window enforced directly inside `readStereoFrames`.
    public func setLoopRange(startSeconds: Double?, endSeconds: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard let aSec = startSeconds, let bSec = endSeconds, bSec - aSec >= 0.1 else {
            loopStartFrame = nil
            loopEndFrame = nil
            loopStartSeconds = 0.0
            return
        }
        let sr = max(1.0, primaryDecoder.format.sampleRate)
        let rawStart = min(.max - 1, Int64(clamped: (max(0.0, aSec) * sr).rounded()))
        var rawEnd = max(rawStart + 1, Int64(clamped: (max(0.0, bSec) * sr).rounded()))
        if primaryDecoder.format.totalFrames > 0 {
            rawEnd = min(rawEnd, primaryDecoder.format.totalFrames)
        }
        if rawEnd > rawStart {
            loopStartFrame = rawStart
            loopEndFrame = rawEnd
            loopStartSeconds = Double(rawStart) / sr
        } else {
            loopStartFrame = nil
            loopEndFrame = nil
            loopStartSeconds = 0.0
        }
    }

    public var hasQueuedNext: Bool {
        lock.lock()
        defer { lock.unlock() }
        return nextDecoder != nil
    }

    /// Preloads the next track decoder for 0-sample gapless, Sweet Fade, or Silence-Trimmed transition.
    /// Refuses gapless handoff when sample rate or DoP status differs from the active stream so the
    /// primary track reaches EOF cleanly and `play()` switches hardware sample rate / DoP mode safely.
    public func setNext(
        track: Track?,
        decoder: (any PCMStreamDecoder)?,
        sweetFadePlan: SweetFadePlan? = nil,
        startFrame: Int64 = 0
    ) {
        lock.lock()
        if isCurrentlyCrossfading {
            let replaced = deferredNext?.decoder
            deferredNext = DeferredNext(track: track, decoder: decoder, sweetFadePlan: sweetFadePlan, startFrame: startFrame)
            lock.unlock()
            replaced?.close()
            return
        }
        let staleDeferred = deferredNext?.decoder
        deferredNext = nil
        defer { staleDeferred?.close() }
        let oldNext = nextDecoder

        if let dec = decoder {
            let rateDiffers = abs(primaryDecoder.format.sampleRate - dec.format.sampleRate) >= 1.0
            let dopDiffers = primaryDecoder.format.isDoP != dec.format.isDoP
            if rateDiffers || dopDiffers {
                nextTrack = nil
                nextDecoder = nil
                nextResampler = nil
                nextTransitionPlan = nil
                nextStartFrame = 0
                isCurrentlyCrossfading = false
                atomicIsCrossfading.store(false, ordering: .releasing)
                crossfadeFramesElapsed = 0
                crossfadeFramesTotal = 0
                lock.unlock()
                oldNext?.close()
                dec.close()
                return
            }
            nextTrack = track
            nextDecoder = dec
            nextTransitionPlan = sweetFadePlan
            nextStartFrame = max(0, startFrame)
            nextResampler = StreamingStereoResampler(
                inputRate: dec.format.sampleRate,
                outputRate: outputSampleRate
            )
        } else {
            nextTrack = nil
            nextDecoder = nil
            nextResampler = nil
            nextTransitionPlan = nil
            nextStartFrame = 0
        }

        isCurrentlyCrossfading = false
        atomicIsCrossfading.store(false, ordering: .releasing)
        crossfadeFramesElapsed = 0
        crossfadeFramesTotal = 0
        lock.unlock()

        oldNext?.close()
    }

    public func seekPrimary(toSeconds seconds: Double) throws {
        defer { applyDeferredNextAfterSeek() }
        lock.lock()
        defer { lock.unlock() }
        try primaryDecoder.seek(toSeconds: seconds)
        primaryResampler.reset()
        pendingJoin = nil
        loopSeam.reset()
        // Reset preloaded next decoder/resampler back to its intended start frame so partial crossfades never resume mid-track later
        if let nDec = nextDecoder {
            try? nDec.seek(toFrame: nextStartFrame)
        }
        nextResampler?.reset()
        isCurrentlyCrossfading = false
        atomicIsCrossfading.store(false, ordering: .releasing)
        crossfadeFramesElapsed = 0
        crossfadeFramesTotal = 0
        crossfadeNextFramesEmitted = 0
    }

    private func applyDeferredNextAfterSeek() {
        lock.lock()
        let pending = isCurrentlyCrossfading ? nil : deferredNext
        if pending != nil { deferredNext = nil }
        lock.unlock()
        if let pending {
            setNext(
                track: pending.track,
                decoder: pending.decoder,
                sweetFadePlan: pending.sweetFadePlan,
                startFrame: pending.startFrame
            )
        }
    }

    public func closeAll() {
        lock.lock()
        let p = primaryDecoder
        let n = nextDecoder
        let d = deferredNext?.decoder
        deferredNext = nil
        nextDecoder = nil
        nextTrack = nil
        nextResampler = nil
        nextTransitionPlan = nil
        nextStartFrame = 0
        isCurrentlyCrossfading = false
        atomicIsCrossfading.store(false, ordering: .releasing)
        lock.unlock()
        p.close()
        n?.close()
        d?.close()
    }

    /// Determines whether crossfade should be applied between `current` and `next`.
    /// Shared-file and CUE boundaries remain strictly gapless; DoP and Bit-Perfect Exclusive paths bypass
    /// crossfading. When `skipConsecutiveAlbumTracks` is true (default), consecutive tracks from the same
    /// album also remain gapless.
    public static func shouldCrossfade(
        from current: Track,
        to next: Track,
        crossfadeSeconds: Double,
        isDoP: Bool,
        skipConsecutiveAlbumTracks: Bool = true,
        isBitPerfectBypassed: Bool = false
    ) -> Bool {
        guard crossfadeSeconds > 0.05, !isDoP, !isBitPerfectBypassed else { return false }
        // Same CUE sheet or underlying audio file -> strictly gapless
        if current.filePath == next.filePath { return false }
        if let c1 = current.cueSheetPath, let c2 = next.cueSheetPath, !c1.isEmpty, c1 == c2 {
            return false
        }
        // Same album & album artist -> strictly gapless when smart album-aware crossfade is enabled
        if skipConsecutiveAlbumTracks {
            let albumA = current.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let albumB = next.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !albumA.isEmpty && albumA == albumB {
                let artistA = current.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let artistB = next.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if artistA == artistB || artistA.isEmpty || artistB.isEmpty {
                    return false
                }
            }
        }
        return true
    }

    public func setSkipCrossfadeOnConsecutiveAlbumTracks(_ skip: Bool) {
        atomicSkipAlbumCrossfade.store(skip, ordering: .releasing)
    }

    public func setProtectedOutputBypass(_ bypass: Bool) {
        atomicCrossfadeProtectedBypass.store(bypass, ordering: .releasing)
    }

    /// Reads up to `maxFrames` stereo frames into `left` and `right`, enforcing active A-B loops
    /// sample-accurately and seamlessly transitioning to `nextDecoder` with ZERO samples dropped
    /// on gapless boundaries or equal-power overlap on crossfade boundaries.
    /// Returns `(framesProduced, transitions, reachedFinalEOF)`.
    public func readStereoFrames(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> (frames: Int, transitions: [GaplessTransitionEvent], reachedEOF: Bool) {
        lock.lock()
        defer { lock.unlock() }

        var totalProduced = 0
        var transitions: [GaplessTransitionEvent] = []
        var hitFinalEOF = false
        var consecutiveZeroLoopReads = 0
        defer {
            if totalProduced > 0 { loopSeam.played(left: left[totalProduced - 1], right: right[totalProduced - 1]) }
        }

        while totalProduced < maxFrames {
            let remainingInRequest = maxFrames - totalProduced
            let dstL = left.advanced(by: totalProduced)
            let dstR = right.advanced(by: totalProduced)
            if loopStartFrame != nil || isCurrentlyCrossfading { announceJoin(afterReading: 0, until: totalProduced, in: &transitions) }

            // Sample-accurate A-B loop enforcement (takes precedence over track transition / EOF)
            if let lStart = loopStartFrame, let lEnd = loopEndFrame, lEnd > lStart {
                if primaryResampler.framesHeard(of: primaryDecoder) >= lEnd {
                    try primaryDecoder.seek(toFrame: lStart)
                    primaryResampler.reset()
                    loopSeam.wrapped(sampleRate: outputSampleRate)
                    transitions.append(
                        GaplessTransitionEvent(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: primaryTrack,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: false,
                            isLoopWrap: true,
                            loopTargetSeconds: loopStartSeconds
                        )
                    )
                }

                let inputRemaining = max(1, lEnd - primaryResampler.framesHeard(of: primaryDecoder))
                let maxFramesBeforeB: Int
                if primaryResampler.isIdentity || primaryDecoder.format.isDoP {
                    maxFramesBeforeB = Int(min(Int64(remainingInRequest), inputRemaining))
                } else {
                    let ratio = outputSampleRate / max(1.0, primaryDecoder.format.sampleRate)
                    maxFramesBeforeB = AudioFrameBoundsMath.clampedResampledOutputFrames(
                        inputRemaining: inputRemaining,
                        ratio: ratio,
                        limit: remainingInRequest
                    )
                }

                let framesRead = try primaryResampler.readStereoFrames(
                    from: primaryDecoder,
                    left: dstL,
                    right: dstR,
                    maxOutputFrames: maxFramesBeforeB
                )
                loopSeam.process(
                    left: dstL, right: dstR, count: framesRead,
                    keepsSamples: primaryDecoder.format.isDoP || atomicCrossfadeProtectedBypass.load(ordering: .acquiring)
                )
                totalProduced += framesRead

                if framesRead == 0 {
                    consecutiveZeroLoopReads += 1
                    if consecutiveZeroLoopReads >= 2 {
                        hitFinalEOF = true
                        break
                    }
                } else {
                    consecutiveZeroLoopReads = 0
                }

                if primaryResampler.framesHeard(of: primaryDecoder) >= lEnd || framesRead < maxFramesBeforeB {
                    try primaryDecoder.seek(toFrame: lStart)
                    primaryResampler.reset()
                    loopSeam.wrapped(sampleRate: outputSampleRate)
                    transitions.append(
                        GaplessTransitionEvent(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: primaryTrack,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: false,
                            isLoopWrap: true,
                            loopTargetSeconds: loopStartSeconds
                        )
                    )
                }
                continue
            }

            let allowTransitionNow = atomicAllowTransition.load(ordering: .acquiring)
            let xfadeSec = Double(bitPattern: atomicCrossfadeSecondsBits.load(ordering: .acquiring))
            let skipAlbumXfade = atomicSkipAlbumCrossfade.load(ordering: .acquiring)
            let protectedXfadeBypass = atomicCrossfadeProtectedBypass.load(ordering: .acquiring)
            let anyDoP = primaryDecoder.format.isDoP || (nextDecoder?.format.isDoP ?? false)
            let activePlan = (!anyDoP && !protectedXfadeBypass) ? nextTransitionPlan : nil
            let trimOutFrames: Int64 = {
                guard allowTransitionNow,
                      nextDecoder != nil,
                      let plan = activePlan,
                      plan.trimOutgoingTrailingSeconds > 0.05,
                      primaryDecoder.format.totalFrames > 0 else { return 0 }
                let raw = Int64(clamped: (plan.trimOutgoingTrailingSeconds * max(1.0, primaryDecoder.format.sampleRate)).rounded())
                return min(raw, max(0, primaryDecoder.format.totalFrames - 1))
            }()
            let effectivePrimaryTotalFrames = max(0, primaryDecoder.format.totalFrames - trimOutFrames)

            // Check whether we should enter Sweet Fade or manual crossfade window
            if allowTransitionNow,
               !isCurrentlyCrossfading,
               let queuedTrack = nextTrack,
               let queuedDecoder = nextDecoder,
               effectivePrimaryTotalFrames > 0 {
                var effectiveXfadeSec: Double
                let shouldFade: Bool
                if let plan = activePlan, plan.shouldCrossfade, plan.overlapSeconds > 0.05 {
                    effectiveXfadeSec = plan.overlapSeconds
                    shouldFade = true
                } else if activePlan == nil || (activePlan?.shouldCrossfade == false && activePlan?.trimOutgoingTrailingSeconds == 0 && activePlan?.trimIncomingLeadingSeconds == 0) {
                    effectiveXfadeSec = xfadeSec
                    shouldFade = Self.shouldCrossfade(
                        from: primaryTrack,
                        to: queuedTrack,
                        crossfadeSeconds: xfadeSec,
                        isDoP: anyDoP,
                        skipConsecutiveAlbumTracks: skipAlbumXfade,
                        isBitPerfectBypassed: protectedXfadeBypass
                    )
                } else {
                    effectiveXfadeSec = 0
                    shouldFade = false
                }

                if shouldFade {
                    // At most half of either song: a short one would be over before it can be heard.
                    effectiveXfadeSec = min(
                        effectiveXfadeSec, Double(effectivePrimaryTotalFrames) / max(1.0, primaryDecoder.format.sampleRate) / 2
                    )
                    let queuedFrames = queuedDecoder.format.totalFrames - nextStartFrame
                    if queuedFrames > 0 {
                        effectiveXfadeSec = min(
                            effectiveXfadeSec, Double(queuedFrames) / max(1.0, queuedDecoder.format.sampleRate) / 2
                        )
                    }
                    let remainingPrimarySec = Double(max(0, effectivePrimaryTotalFrames - primaryDecoder.currentFrame))
                        / max(1.0, primaryDecoder.format.sampleRate)
                    if remainingPrimarySec <= effectiveXfadeSec && remainingPrimarySec > 0.01 {
                        isCurrentlyCrossfading = true
                        atomicIsCrossfading.store(true, ordering: .releasing)
                        crossfadeFramesTotal = max(1, Int64(clamped: (min(effectiveXfadeSec, remainingPrimarySec) * outputSampleRate).rounded()))
                        crossfadeFramesElapsed = 0
                        crossfadeNextFramesEmitted = 0
                        crossfadeNextScale = crossfadeScaleProvider?(
                            primaryTrack, queuedTrack, (primaryDecoder.format.channels, queuedDecoder.format.channels)
                        ) ?? 1.0
                    }
                }
            }

            if isCurrentlyCrossfading, let nDec = nextDecoder, let nRes = nextResampler, let nTrack = nextTrack {
                let readP = try primaryResampler.readStereoFrames(
                    from: primaryDecoder,
                    left: dstL,
                    right: dstR,
                    maxOutputFrames: remainingInRequest
                )

                if fadeNextL.count < remainingInRequest {
                    fadeNextL = [Float](repeating: 0, count: remainingInRequest)
                    fadeNextR = [Float](repeating: 0, count: remainingInRequest)
                }

                let targetBlendFrames = readP > 0 ? readP : remainingInRequest
                let readN = try fadeNextL.withUnsafeMutableBufferPointer { lBuf in
                    try fadeNextR.withUnsafeMutableBufferPointer { rBuf in
                        try nRes.readStereoFrames(
                            from: nDec,
                            left: lBuf.baseAddress!,
                            right: rBuf.baseAddress!,
                            maxOutputFrames: targetBlendFrames
                        )
                    }
                }

                crossfadeNextFramesEmitted += Int64(readN)
                let blendCount = max(readP, readN)
                if blendCount == 0 {
                    // Promote next and exit
                    let finished = primaryTrack
                    let startSeconds = promoteNextLocked()
                    transitions.append(
                        GaplessTransitionEvent(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: finished,
                            nextTrack: nTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: true,
                            nextStartSeconds: startSeconds
                        )
                    )
                    continue
                }

                let invTotal = 1.0 / Double(max(1, crossfadeFramesTotal))
                for i in 0..<blendCount {
                    let progress = min(1.0, Double(crossfadeFramesElapsed + Int64(i)) * invTotal)
                    let angle = progress * (Double.pi * 0.5)
                    let gainOut = Float(cos(angle))
                    let gainIn = Float(sin(angle)) * crossfadeNextScale

                    let pL: Float = i < readP ? dstL[i] : 0.0
                    let pR: Float = i < readP ? dstR[i] : 0.0
                    let nL: Float = i < readN ? fadeNextL[i] : 0.0
                    let nR: Float = i < readN ? fadeNextR[i] : 0.0

                    dstL[i] = pL * gainOut + nL * gainIn
                    dstR[i] = pR * gainOut + nR * gainIn
                }

                crossfadeFramesElapsed += Int64(blendCount)
                totalProduced += blendCount

                // A file can be shorter than it says. Then the next song still finishes its own fade: made the current one
                // now, it would jump to its full level.
                if (readP == 0 && readN < targetBlendFrames) || crossfadeFramesElapsed >= crossfadeFramesTotal {
                    let finished = primaryTrack
                    let startSeconds = promoteNextLocked()
                    transitions.append(
                        GaplessTransitionEvent(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: finished,
                            nextTrack: nTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: true,
                            nextStartSeconds: startSeconds
                        )
                    )
                }
                continue
            }

            // Standard gapless read from primary decoder (honoring trailing silence trim if planned)
            if trimOutFrames > 0,
               allowTransitionNow,
               let queuedTrack = nextTrack,
               nextDecoder != nil,
               primaryDecoder.currentFrame >= effectivePrimaryTotalFrames {
                let finished = primaryTrack
                let startSeconds = promoteNextLocked()
                transitions.append(
                    GaplessTransitionEvent(
                        frameOffsetInBlock: totalProduced,
                        finishedTrack: finished,
                        nextTrack: queuedTrack,
                        nextFormat: primaryDecoder.format,
                        wasCrossfaded: false,
                        nextStartSeconds: startSeconds
                    )
                )
                continue
            }

            let cappedRequest: Int = {
                guard trimOutFrames > 0, effectivePrimaryTotalFrames > primaryDecoder.currentFrame else {
                    return remainingInRequest
                }
                let inputRemaining = effectivePrimaryTotalFrames - primaryDecoder.currentFrame
                if primaryResampler.isIdentity || primaryDecoder.format.isDoP {
                    return Int(min(Int64(remainingInRequest), inputRemaining))
                }
                let ratio = outputSampleRate / max(1.0, primaryDecoder.format.sampleRate)
                return AudioFrameBoundsMath.clampedResampledOutputFrames(
                    inputRemaining: inputRemaining,
                    ratio: ratio,
                    limit: remainingInRequest
                )
            }()

            let framesRead = try primaryResampler.readStereoFrames(
                from: primaryDecoder,
                left: dstL,
                right: dstR,
                maxOutputFrames: cappedRequest,
                openNext: allowTransitionNow && trimOutFrames == 0 && nextDecoder != nil ? { [unowned self] in openNextForJoin() } : nil
            )

            totalProduced += framesRead
            announceJoin(afterReading: framesRead, until: totalProduced, in: &transitions)

            let hitTrimBoundary = trimOutFrames > 0 && primaryDecoder.currentFrame >= effectivePrimaryTotalFrames
            // A short read only ends the track when the decoder agrees: error recovery can hand back a partial block mid-file.
            let primaryExhausted = framesRead == 0 || (framesRead < cappedRequest && primaryDecoder.isAtEnd)
            if primaryExhausted || hitTrimBoundary {
                // Primary hit EOF or trimmed trailing silence boundary! Seamlessly transition to preloaded nextDecoder.
                if allowTransitionNow, let queuedTrack = nextTrack, nextDecoder != nil {
                    let finished = primaryTrack
                    let startSeconds = promoteNextLocked()
                    transitions.append(
                        GaplessTransitionEvent(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: finished,
                            nextTrack: queuedTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: false,
                            nextStartSeconds: startSeconds
                        )
                    )
                    // Loop immediately to fill the rest of the requested block from the new primary!
                    continue
                } else {
                    announceJoin(afterReading: 0, until: totalProduced, in: &transitions)
                    hitFinalEOF = true
                    break
                }
            }
        }

        return (totalProduced, transitions, hitFinalEOF)
    }

    /// Whether a queued song can follow the current one without a gap.
    var canContinueWithNext: Bool {
        lock.lock()
        defer { lock.unlock() }
        return nextTrack != nil && nextDecoder != nil && loopStartFrame == nil && atomicAllowTransition.load(ordering: .acquiring)
    }

    /// The converter has taken the last frame of the current song and goes on with the queued one. Called inside a read.
    private func openNextForJoin() -> (any PCMStreamDecoder)? {
        guard let next = nextDecoder, next.format.sampleRate == primaryDecoder.format.sampleRate, !next.format.isDoP else { return nil }
        let finished = primaryTrack
        pendingJoin = (finished, promoteNextLocked(keepingConverter: true))
        return next
    }

    /// Says where the next song began once its first frame has been returned. A song can also end before the converter
    /// has reached its beginning (`frames` is 0 then). It was played all the same.
    private func announceJoin(afterReading frames: Int, until end: Int, in transitions: inout [GaplessTransitionEvent]) {
        guard let join = pendingJoin else { return }
        let framesToGo = primaryResampler.framesUntilNextSong ?? 0
        guard framesToGo <= 0 || frames == 0 else { return }
        transitions.append(
            GaplessTransitionEvent(
                frameOffsetInBlock: max(0, end + min(0, framesToGo)),
                finishedTrack: join.finished,
                nextTrack: primaryTrack,
                nextFormat: primaryDecoder.format,
                wasCrossfaded: false,
                nextStartSeconds: join.startSeconds
            )
        )
        pendingJoin = nil
        primaryResampler.forgetNextSong()
    }

    /// Makes the queued track primary and returns how far into it playback already is.
    private func promoteNextLocked(keepingConverter: Bool = false) -> Double {
        guard let nTrack = nextTrack, let nDec = nextDecoder, let nRes = nextResampler else { return 0 }
        let startSeconds = Double(nextStartFrame) / max(1.0, nDec.format.sampleRate)
            + Double(crossfadeNextFramesEmitted) / max(1.0, outputSampleRate)
        // The caller preloads again for the promoted track, so a change deferred during the fade is already superseded.
        let staleDeferred = deferredNext?.decoder
        deferredNext = nil
        let oldPrimary = primaryDecoder
        // Carry DoP v1.1 marker alternation (0x05 / 0xFA) cleanly across gapless DSD handoffs
        if let prevDSD = oldPrimary as? DSDStreamDecoder, let nextDSD = nDec as? DSDStreamDecoder {
            if prevDSD.format.isDoP, nextDSD.format.isDoP {
                nextDSD.setDoPMarkerParity(prevDSD.nextDoPMarkerParity)
            } else {
                nextDSD.continueFilter(after: prevDSD)
            }
        }
        primaryTrack = nTrack
        primaryDecoder = nDec
        if !keepingConverter { primaryResampler = nRes }
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        nextTransitionPlan = nil
        nextStartFrame = 0
        loopStartFrame = nil
        loopEndFrame = nil
        loopStartSeconds = 0.0
        isCurrentlyCrossfading = false
        atomicIsCrossfading.store(false, ordering: .releasing)
        crossfadeFramesTotal = 0
        crossfadeFramesElapsed = 0
        crossfadeNextFramesEmitted = 0
        oldPrimary.close()
        staleDeferred?.close()
        return startSeconds
    }
}

// MARK: - Real-Time Render State & Fade Controller

/// Lock-free / wait-free audio-thread render core executed inside `AVAudioSourceNode` and `AudioHALOutputStream`.
internal final class AudioRenderState: @unchecked Sendable {
    enum FadeAction: Int {
        case none = 0
        case pauseWhenSilent = 1
        case stopWhenSilent = 2
    }

    struct SegmentMarker {
        var ringFrame: UInt64
        var track: Track
        var format: DecodedAudioFormat
        var replayGain: ReplayGainComputation
        var preventClipping: Bool
        var isDoP: Bool
        var wasCrossfaded: Bool
        var finishedTrack: Track?
        var generation: UInt64 = 0
        /// Media position the track has already reached when it becomes the audible segment.
        var startSeconds: Double = 0
    }

    private(set) var ringBuffer: StereoPCMRingBuffer
    let equalizer: EqualizerDSP
    let nightContour: NightContourDSP
    let convolution: ConvolutionEngine
    let stereoMatrix: StereoMatrixDSP
    let crossfeed: CrossfeedDSP
    let replayGainProcessor: ReplayGainProcessor
    let clippingDetector: ClippingDetector

    // Wait-free SPSC rings bridging reader/RT and RT/@MainActor with zero heap/ARC on RT thread
    private let markerRing = LockFreePODRing<RTSegmentMarker>(capacityPowerOfTwo: 64, defaultValue: .empty)
    private let eventRing = LockFreePODRing<RTRenderEvent>(capacityPowerOfTwo: 64, defaultValue: .empty)
    let practiceMarkerInRing = LockFreePODRing<PracticeLoopMarker>(capacityPowerOfTwo: 64, defaultValue: .empty)
    let practiceMarkerOutRing = LockFreePODRing<PracticeLoopMarker>(capacityPowerOfTwo: 64, defaultValue: .empty)
    let probeSlabs = ProbeSlabs()
    let privatePCMSource = PrivatePCMSource()

    // Off-RT metadata table keyed by markerID / generation (never touched by the real-time audio thread)
    private let metadataLock = NSLock()
    private var nextMarkerID: UInt64 = 1
    private var segmentMetadataByID: [UInt64: SegmentMarker] = [:]
    private var initialTrackByGeneration: [UInt64: Track] = [:]
    private var lastStreamTrackID: UUID?

    private struct SmoothedGain {
        var value: Float = 1.0
        var start: Float = 1.0
        var target: Float = 1.0
        var rampFrames: Int = 1
        var framesLeft: Int = 0

        mutating func snap(to gain: Float) {
            value = gain
            start = gain
            target = gain
            rampFrames = 1
            framesLeft = 0
        }

        @inline(__always)
        mutating func beginBlock(target wanted: Float, rampFrames frames: Int) {
            if abs(wanted - target) > 1e-6 {
                start = value
                target = wanted
                rampFrames = max(1, frames)
                framesLeft = rampFrames
            } else if framesLeft == 0 {
                value = wanted
                target = wanted
            }
        }

        @inline(__always)
        mutating func nextSample() -> Float {
            if framesLeft > 0 {
                framesLeft -= 1
                value = framesLeft == 0
                    ? target
                    : start + (target - start) * roundedFade(1.0 - Float(framesLeft) / Float(rampFrames))
            }
            return value
        }
    }

    private var controlLock = os_unfair_lock_s()
    private var targetVolume: Float = 1.0
    private var currentVolume: Float = 1.0
    private var abxSmoother = SmoothedGain()
    private var fineTrimSmoother = SmoothedGain()
    private var streamResetRevision: UInt64 = 0
    private var isMuted: Bool = false
    private var bitPerfectAllowed: Bool = false
    private var sampleRate: Double = 44_100.0
    private var streamGeneration: UInt64 = 0

    // Lock-free atomic mirrors for busy-trylock render fallback (never blast full-scale audio on lock contention)
    private let atomicVolumeBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicTargetVolumeBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicMuted = CompatAtomicBool(false)
    private let atomicFadeGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicSleepGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicABXGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicFineTrimGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicSmoothedABXGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicSmoothedFineTrimGainBits = CompatAtomicUInt32(Float(1.0).bitPattern)
    private let atomicIsDoP = CompatAtomicBool(false)
    private let atomicBitPerfect = CompatAtomicBool(false)
    private let atomicAudioUnitsActive = CompatAtomicBool(false)
    private let atomicSampleRateBits = CompatAtomicUInt64(Double(44_100.0).bitPattern)
    private let atomicDelayFrames = CompatAtomicUInt64(0)
    private let atomicIsCrossfading = CompatAtomicBool(false)
    /// Written by the reader, seconds ahead of what is heard. Two loud songs together go above full scale, so the limiter
    /// has to run exactly while they are heard together.
    let heardCrossfade = HeardFade()
    let telemetryTap = AudioTelemetryTap()

    // Click-free fade envelope (0.0...1.0)
    private var currentFadeGain: Float = 0.0
    private var targetFadeGain: Float = 1.0
    private var fadeStepPerSample: Float = 0.0
    private var fadeDurationFrames: Double = 1.0
    private var pendingFadeAction: FadeAction = .none
    /// Incremented only when `currentFadeGain` is explicitly hard-set (new stream or 0 ms / DoP instant fade).
    private var fadeGainResetRevision: UInt64 = 0
    /// Incremented on any fade target/action mutation so superseded fade-out actions never fire.
    private var fadeActionRevision: UInt64 = 0

    // Sleep timer fade multiplier (0.0...1.0) + DoP silence pad counter
    private var sleepFadeGain: Float = 1.0
    private var sleepTargetGain: Float = 1.0
    private var sleepFadeStepPerSample: Float = 0.0
    private var sleepFadeDurationFrames: Double = 1.0
    private var sleepExpiryPending: Bool = false
    private var dopSleepSilenceFramesRemaining: Int = 0
    /// Incremented only when `sleepFadeGain` is explicitly hard-set (new stream not preserving sleep fade).
    private var sleepGainResetRevision: UInt64 = 0
    /// Incremented on any sleep-fade target/expiry mutation so cancelled sleep expirations never fire.
    private var sleepActionRevision: UInt64 = 0

    // Stream position & boundary tracking (all POD; consumed frames derived monotonically from ringBuffer.currentReadFrame)
    private var activeSegmentStartRingFrame: UInt64 = 0
    private var activeSegmentBaseSeconds: Double = 0.0
    private var activeMediaSpeedRate: Double = 1.0
    private var activeMarkerID: UInt64 = 0
    private var eofRingFrame: UInt64?
    private var eofSignaled: Bool = false
    private var activeIsDoP: Bool = false
    // Audio-thread-owned DoP v1.1 marker parity (false -> 0x05, true -> 0xFA)
    private var dopOutputMarkerParity: Bool = false
    private let pendingDoPParityReset = CompatAtomicBool(false)

    /// Internal test hook invoked between DSP processing and fade/sleep control writeback.
    internal var onBeforeFadeWritebackForTesting: (() -> Void)?

    // Callbacks invoked on @MainActor via `drainEvents()` (tagged with stream generation)
    var onSegmentAdvanced: ((SegmentMarker) -> Void)?
    var onStreamCompleted: ((Track?, UInt64) -> Void)?
    var onFadeOutActionReached: ((FadeAction, UInt64) -> Void)?
    var onSleepFadeFinished: ((UInt64) -> Void)?

    // Scratch buffers pre-allocated once (zero RT heap allocations)
    private var tempLeft: [Float] = Array(repeating: 0, count: 4096)
    private var tempRight: [Float] = Array(repeating: 0, count: 4096)

    init(
        ringBuffer: StereoPCMRingBuffer,
        equalizer: EqualizerDSP,
        nightContour: NightContourDSP = NightContourDSP(),
        convolution: ConvolutionEngine = ConvolutionEngine(),
        stereoMatrix: StereoMatrixDSP = StereoMatrixDSP(),
        crossfeed: CrossfeedDSP,
        replayGainProcessor: ReplayGainProcessor,
        clippingDetector: ClippingDetector = ClippingDetector()
    ) {
        self.ringBuffer = ringBuffer
        self.equalizer = equalizer
        self.nightContour = nightContour
        self.convolution = convolution
        self.stereoMatrix = stereoMatrix
        self.crossfeed = crossfeed
        self.replayGainProcessor = replayGainProcessor
        self.clippingDetector = clippingDetector
    }

    func setAudioUnitsActive(_ active: Bool) {
        atomicAudioUnitsActive.store(active, ordering: .releasing)
    }

    func setAlgorithmicDelayFrames(_ frames: Int) {
        atomicDelayFrames.store(UInt64(max(0, frames)), ordering: .releasing)
    }

    func setCrossfadingForProbe(_ crossfading: Bool) {
        atomicIsCrossfading.store(crossfading, ordering: .releasing)
    }

    var practiceMarkerAvailableCapacity: Int {
        max(0, practiceMarkerInRing.capacity - practiceMarkerInRing.count)
    }

    @discardableResult
    func enqueuePracticeLoopMarker(_ marker: PracticeLoopMarker) -> Bool {
        practiceMarkerInRing.push(marker)
    }

    /// Replaces the backing ring buffer (caller must ensure both producer and consumer are stopped/quiescent).
    func replaceRingBuffer(_ newBuffer: StereoPCMRingBuffer) {
        os_unfair_lock_lock(&controlLock)
        self.ringBuffer = newBuffer
        os_unfair_lock_unlock(&controlLock)
    }

    /// Internal test hook to simulate lock contention deterministically.
    internal func lockControlForTesting() {
        os_unfair_lock_lock(&controlLock)
    }

    /// Internal test hook matching `lockControlForTesting()`.
    internal func unlockControlForTesting() {
        os_unfair_lock_unlock(&controlLock)
    }

    /// Current sleep fade multiplier for diagnostics and testing.
    internal var currentSleepFadeGain: Float {
        Float(bitPattern: atomicSleepGainBits.load(ordering: .acquiring))
    }

    /// Whether the reader has written the last sample of the stream into the ring buffer.
    internal var isEndMarked: Bool {
        os_unfair_lock_lock(&controlLock)
        defer { os_unfair_lock_unlock(&controlLock) }
        return eofRingFrame != nil
    }

    /// Whether the last buffer handed to the device ended in silence.
    internal var isFadedOut: Bool {
        Float(bitPattern: atomicFadeGainBits.load(ordering: .acquiring)) <= 0.0005
    }

    /// Wait-free linear gain applied for ABX loudness matching (1.0 when inactive).
    internal var currentABXLinearGain: Float {
        Float(bitPattern: atomicABXGainBits.load(ordering: .acquiring))
    }

    func setABXGainTrimDb(_ db: Double) {
        let clamped = max(-24.0, min(12.0, db))
        let linear: Float = abs(clamped) < 0.005 ? 1.0 : Float(pow(10.0, clamped / 20.0))
        atomicABXGainBits.store(linear.bitPattern, ordering: .releasing)
    }

    /// Wait-free linear gain applied for fine digital trim (`-24...0 dB`, `1.0` when inactive or bypassed).
    internal var currentFineDigitalTrimLinearGain: Float {
        let gain = Float(bitPattern: atomicFineTrimGainBits.load(ordering: .acquiring))
        return (gain.isFinite && gain >= 0.0) ? gain : 1.0
    }

    func setFineDigitalTrimDb(_ db: Double) {
        let clamped = db.isFinite ? max(-24.0, min(0.0, db)) : 0.0
        let linear: Float = abs(clamped) < 0.005 ? 1.0 : Float(pow(10.0, clamped / 20.0))
        atomicFineTrimGainBits.store(linear.bitPattern, ordering: .releasing)
    }

    func resetForNewStream(
        track: Track,
        startSeconds: Double,
        sampleRate: Double,
        isDoP: Bool,
        fadeInMs: Double,
        startRingFrame: UInt64 = 0,
        generation: UInt64 = 0,
        preserveSleepFade: Bool = false,
        remainingSleepFadeSeconds: Double? = nil,
        mediaSpeedRate: Double = 1.0,
        outputIsRunning: Bool = false
    ) {
        metadataLock.lock()
        let isNewProgramme = lastStreamTrackID != track.id
        lastStreamTrackID = track.id
        initialTrackByGeneration[generation] = track
        if initialTrackByGeneration.count > 16 {
            let cutoff = generation > 8 ? generation - 8 : 0
            initialTrackByGeneration = initialTrackByGeneration.filter { $0.key >= cutoff }
            segmentMetadataByID = segmentMetadataByID.filter { $0.value.generation >= cutoff }
        }
        metadataLock.unlock()
        heardCrossfade.reset()

        let clampedRate = max(8000.0, sampleRate)
        let initialABXGain = currentABXLinearGain
        let initialFineTrimGain = currentFineDigitalTrimLinearGain
        os_unfair_lock_lock(&controlLock)
        streamResetRevision &+= 1
        fadeGainResetRevision &+= 1
        fadeActionRevision &+= 1
        sleepActionRevision &+= 1
        self.sampleRate = clampedRate
        self.streamGeneration = generation
        self.activeSegmentStartRingFrame = startRingFrame
        self.activeSegmentBaseSeconds = startSeconds
        self.activeMediaSpeedRate = max(0.5, min(2.0, mediaSpeedRate))
        self.activeMarkerID = 0
        self.eofRingFrame = nil
        self.eofSignaled = false
        self.activeIsDoP = isDoP
        if startRingFrame == 0 && !outputIsRunning {
            pendingDoPParityReset.store(true, ordering: .releasing)
        }
        self.pendingFadeAction = .none
        self.currentVolume = self.targetVolume
        self.abxSmoother.snap(to: initialABXGain)
        self.fineTrimSmoother.snap(to: initialFineTrimGain)

        if preserveSleepFade && (self.sleepExpiryPending || self.sleepFadeGain < 0.9999) {
            if isDoP {
                if self.sleepExpiryPending {
                    self.dopSleepSilenceFramesRemaining = max(1, Int((0.030 * clampedRate).rounded()))
                }
            } else if self.sleepExpiryPending {
                let remSec = max(0.05, remainingSleepFadeSeconds ?? 0.5)
                let frames = max(1.0, remSec * clampedRate)
                self.sleepTargetGain = 0.0
                self.sleepFadeDurationFrames = frames
                self.sleepFadeStepPerSample = Float(Double(self.sleepFadeGain) / frames)
            }
        } else {
            self.sleepGainResetRevision &+= 1
            self.sleepFadeGain = 1.0
            self.sleepTargetGain = 1.0
            self.sleepFadeStepPerSample = 0.0
            self.sleepFadeDurationFrames = 1.0
            self.sleepExpiryPending = false
            self.dopSleepSilenceFramesRemaining = 0
        }

        if isDoP || fadeInMs <= 0.5 {
            self.currentFadeGain = 1.0
            self.targetFadeGain = 1.0
            self.fadeStepPerSample = 0.0
            self.fadeDurationFrames = 1.0
        } else {
            self.currentFadeGain = 0.0
            self.targetFadeGain = 1.0
            let frames = max(1.0, (fadeInMs / 1000.0) * clampedRate)
            self.fadeDurationFrames = frames
            self.fadeStepPerSample = Float(1.0 / frames)
        }

        atomicVolumeBits.store(self.currentVolume.bitPattern, ordering: .releasing)
        atomicMuted.store(self.isMuted, ordering: .releasing)
        atomicFadeGainBits.store(self.currentFadeGain.bitPattern, ordering: .releasing)
        atomicSleepGainBits.store(self.sleepFadeGain.bitPattern, ordering: .releasing)
        atomicSmoothedABXGainBits.store(initialABXGain.bitPattern, ordering: .releasing)
        atomicSmoothedFineTrimGainBits.store(initialFineTrimGain.bitPattern, ordering: .releasing)
        atomicIsDoP.store(isDoP, ordering: .releasing)
        atomicSampleRateBits.store(clampedRate.bitPattern, ordering: .releasing)
        os_unfair_lock_unlock(&controlLock)
        telemetryTap.requestFlush()
        // A seek keeps the running loudness figures; a different track starts a new measurement.
        if isNewProgramme { telemetryTap.requestProgrammeReset() }
    }

    func setVolume(_ volume: Float, muted: Bool) {
        let clamped = max(0.0, min(1.0, volume))
        os_unfair_lock_lock(&controlLock)
        targetVolume = clamped
        isMuted = muted
        atomicMuted.store(muted, ordering: .releasing)
        atomicTargetVolumeBits.store(clamped.bitPattern, ordering: .releasing)
        let prevAtomicVol = Float(bitPattern: atomicVolumeBits.load(ordering: .relaxed))
        if clamped < prevAtomicVol || abs(currentVolume - clamped) < 1e-5 {
            atomicVolumeBits.store(clamped.bitPattern, ordering: .releasing)
        }
        os_unfair_lock_unlock(&controlLock)
    }

    func setBitPerfectAllowed(_ allowed: Bool) {
        os_unfair_lock_lock(&controlLock)
        bitPerfectAllowed = allowed
        atomicBitPerfect.store(allowed, ordering: .releasing)
        os_unfair_lock_unlock(&controlLock)
    }

    func startFade(to target: Float, durationMs: Double, actionOnComplete: FadeAction = .none) {
        os_unfair_lock_lock(&controlLock)
        fadeActionRevision &+= 1
        let clamped = max(0.0, min(1.0, target))
        let gen = streamGeneration
        targetFadeGain = clamped
        pendingFadeAction = actionOnComplete
        if activeIsDoP || durationMs <= 0.5 {
            fadeGainResetRevision &+= 1
            currentFadeGain = clamped
            fadeStepPerSample = 0.0
            fadeDurationFrames = 1.0
            atomicFadeGainBits.store(clamped.bitPattern, ordering: .releasing)
            if actionOnComplete != .none && clamped <= 0.0001 {
                let act = actionOnComplete
                pendingFadeAction = .none
                os_unfair_lock_unlock(&controlLock)
                DispatchQueue.main.async { [weak self] in
                    self?.onFadeOutActionReached?(act, gen)
                }
                return
            }
        } else {
            let frames = max(1.0, (durationMs / 1000.0) * sampleRate)
            fadeDurationFrames = frames
            fadeStepPerSample = Float(abs(Double(clamped - currentFadeGain)) / frames)
        }
        os_unfair_lock_unlock(&controlLock)
    }

    func startSleepFadeOut(durationSeconds: Double) {
        os_unfair_lock_lock(&controlLock)
        sleepActionRevision &+= 1
        sleepTargetGain = 0.0
        sleepExpiryPending = true
        if activeIsDoP {
            // Pad ~30 ms of valid alternating DoP silence frames before stopping DoP cleanly
            dopSleepSilenceFramesRemaining = max(1, Int((0.030 * sampleRate).rounded()))
            sleepFadeStepPerSample = 0.0
            sleepFadeDurationFrames = 1.0
        } else {
            let frames = max(1.0, max(0.05, durationSeconds) * sampleRate)
            sleepFadeDurationFrames = frames
            sleepFadeStepPerSample = Float(Double(sleepFadeGain) / frames)
            dopSleepSilenceFramesRemaining = 0
        }
        os_unfair_lock_unlock(&controlLock)
    }

    var isSleepStopPending: Bool {
        os_unfair_lock_lock(&controlLock)
        defer { os_unfair_lock_unlock(&controlLock) }
        return sleepExpiryPending
    }

    func cancelSleepFade() {
        os_unfair_lock_lock(&controlLock)
        sleepActionRevision &+= 1
        sleepTargetGain = 1.0
        sleepExpiryPending = false
        dopSleepSilenceFramesRemaining = 0
        let frames = max(1.0, 0.05 * sampleRate)
        sleepFadeDurationFrames = frames
        sleepFadeStepPerSample = Float(Double(1.0 - sleepFadeGain) / frames)
        os_unfair_lock_unlock(&controlLock)
    }

    func enqueueSegmentMarker(_ marker: SegmentMarker, mediaSpeedRate: Double = 1.0) {
        let markerID: UInt64 = metadataLock.withLock {
            let id = nextMarkerID
            nextMarkerID &+= 1
            segmentMetadataByID[id] = marker
            return id
        }
        let rtMarker = RTSegmentMarker(
            ringFrame: marker.ringFrame,
            markerID: markerID,
            generation: marker.generation,
            baseSeconds: max(0.0, marker.startSeconds),
            mediaSpeedRate: max(0.5, min(2.0, mediaSpeedRate)),
            replayGainLinear: marker.replayGain.isActive ? marker.replayGain.linearGain : 1.0,
            replayGainBypassed: marker.isDoP || !marker.replayGain.isActive,
            preventClipping: !marker.isDoP && marker.preventClipping,
            isDoP: marker.isDoP,
            isLoopWrap: false,
            wasCrossfaded: marker.wasCrossfaded
        )
        _ = markerRing.push(rtMarker)
    }

    func enqueueLoopWrapMarker(ringFrame: UInt64, targetSeconds: Double, generation: UInt64, isDoP: Bool, mediaSpeedRate: Double = 1.0) {
        let rtMarker = RTSegmentMarker(
            ringFrame: ringFrame,
            markerID: 0,
            generation: generation,
            baseSeconds: targetSeconds,
            mediaSpeedRate: max(0.5, min(2.0, mediaSpeedRate)),
            replayGainLinear: 1.0,
            replayGainBypassed: true,
            preventClipping: false,
            isDoP: isDoP,
            isLoopWrap: true
        )
        _ = markerRing.push(rtMarker)
    }

    func markEOF(atRingFrame frame: UInt64, generation: UInt64 = 0) {
        os_unfair_lock_lock(&controlLock)
        if generation == streamGeneration {
            eofRingFrame = frame
        }
        os_unfair_lock_unlock(&controlLock)
    }

    /// Lock-free check indicating whether any wait-free render or practice marker events await draining.
    var hasPendingRenderEvents: Bool {
        !eventRing.isEmpty || !practiceMarkerOutRing.isEmpty
    }

    /// Drains wait-free render events on `@MainActor`, resolving off-RT `Track` / `DecodedAudioFormat` metadata.
    func drainEvents() {
        while let ev = eventRing.pop() {
            switch ev.kind {
            case .none:
                break
            case .segmentAdvanced:
                let marker: SegmentMarker? = metadataLock.withLock {
                    segmentMetadataByID[ev.markerID]
                }
                if let marker {
                    metadataLock.withLock { lastStreamTrackID = marker.track.id }
                    onSegmentAdvanced?(marker)
                }
            case .streamCompleted:
                let track: Track? = metadataLock.withLock {
                    if ev.markerID != 0, let seg = segmentMetadataByID[ev.markerID] {
                        return seg.track
                    }
                    return initialTrackByGeneration[ev.generation]
                }
                onStreamCompleted?(track, ev.generation)
            case .fadeOutActionReached:
                if let action = FadeAction(rawValue: Int(ev.fadeActionRaw)), action != .none {
                    onFadeOutActionReached?(action, ev.generation)
                }
            case .sleepFadeFinished:
                onSleepFadeFinished?(ev.generation)
            }
        }
    }

    func currentPositionSnapshot() -> (rawSeconds: Double, mediaSpeedRate: Double) {
        let consumed = ringBuffer.currentReadFrame
        os_unfair_lock_lock(&controlLock)
        let segStart = activeSegmentStartRingFrame
        let baseSec = activeSegmentBaseSeconds
        let sr = sampleRate
        let speedRate = activeMediaSpeedRate
        os_unfair_lock_unlock(&controlLock)
        let diff = Int64(bitPattern: consumed &- segStart)
        let elapsedFrames = diff > 0 ? UInt64(diff) : 0
        return (baseSec + (Double(elapsedFrames) * speedRate) / max(1.0, sr), speedRate)
    }

    func currentPositionSeconds() -> Double {
        currentPositionSnapshot().rawSeconds
    }

    /// Formats `tempLeft` and `tempRight` as valid DoP v1.1 frames with unbroken `0x05`/`0xFA` alternation.
    /// On mute, pause-silence, underrun, seek, or EOF padding, emits valid DoP digital silence (`marker + 0x69 0x69`)
    /// instead of `0x000000` zeros so the DAC never loses DoP lock or emits a pop.
    private func prepareDoPOutputBuffer(framesRead: Int, totalFrames: Int, forceSilence: Bool) {
        if pendingDoPParityReset.exchange(false, ordering: .acquiringAndReleasing) {
            dopOutputMarkerParity = false
        }
        tempLeft.withUnsafeMutableBufferPointer { lBuf in
            tempRight.withUnsafeMutableBufferPointer { rBuf in
                for i in 0..<totalFrames {
                    if forceSilence || i >= framesRead {
                        let sil = DSDDecoder.dopSilenceFloat(markerParity: dopOutputMarkerParity)
                        lBuf[i] = sil
                        rBuf[i] = sil
                    } else {
                        let expectedMarker: UInt32 = dopOutputMarkerParity ? 0xFA : 0x05
                        let wordL = DSDDecoder.floatToDoPWord24(lBuf[i])
                        let wordR = DSDDecoder.floatToDoPWord24(rBuf[i])
                        if ((wordL >> 16) & 0xFF) != expectedMarker {
                            lBuf[i] = DSDDecoder.dopWord24ToFloat((expectedMarker << 16) | (wordL & 0xFFFF))
                        }
                        if ((wordR >> 16) & 0xFF) != expectedMarker {
                            rBuf[i] = DSDDecoder.dopWord24ToFloat((expectedMarker << 16) | (wordR & 0xFFFF))
                        }
                    }
                    dopOutputMarkerParity.toggle()
                }
            }
        }
    }

    /// Applies current atomic gain/mute/fade and DSP chain when `controlLock` is contended on the render thread,
    /// preventing full-scale audio blasts. Returns `true` when the telemetry tap was already fed ahead of the volume gain.
    private func applyBusyLockFallbackPCM(frameCount count: Int) -> Bool {
        let muted = atomicMuted.load(ordering: .acquiring)
        let vol = Float(bitPattern: atomicVolumeBits.load(ordering: .acquiring))
        let fade = Float(bitPattern: atomicFadeGainBits.load(ordering: .acquiring))
        let sleep = Float(bitPattern: atomicSleepGainBits.load(ordering: .acquiring))
        let abx = Float(bitPattern: atomicSmoothedABXGainBits.load(ordering: .acquiring))
        let fineTrimRaw = Float(bitPattern: atomicSmoothedFineTrimGainBits.load(ordering: .acquiring))
        let fineTrim: Float = (fineTrimRaw.isFinite && fineTrimRaw >= 0.0) ? fineTrimRaw : 1.0
        let bp = atomicBitPerfect.load(ordering: .acquiring)
        let totalGain: Float = muted ? 0.0 : (vol * fade * sleep * abx * fineTrim)

        let anyDSPAudioActive = equalizer.isAudioThreadActive
            || nightContour.isAudioThreadEngaged
            || convolution.isAudioThreadEngaged
            || stereoMatrix.isAudioThreadEngaged
            || crossfeed.isAudioThreadActive
            || heardCrossfade.touches(blockEndingAt: ringBuffer.currentReadFrame, frames: count)
        if bp && !muted && !anyDSPAudioActive && !replayGainProcessor.isAudioThreadEngaged && abs(abx - 1.0) < 0.0001 && abs(fineTrim - 1.0) < 0.0001 && totalGain >= 0.9999 {
            return false
        }

        tempLeft.withUnsafeMutableBufferPointer { lBuf in
            tempRight.withUnsafeMutableBufferPointer { rBuf in
                let lPtr = lBuf.baseAddress!
                let rPtr = rBuf.baseAddress!

                replayGainProcessor.processGainStereo(left: lPtr, right: rPtr, frameCount: count)
                equalizer.processStereo(left: lPtr, right: rPtr, frameCount: count)
                convolution.processStereo(left: lPtr, right: rPtr, frameCount: count)
                stereoMatrix.processStereo(left: lPtr, right: rPtr, frameCount: count)
                crossfeed.processStereo(left: lPtr, right: rPtr, frameCount: count)
                clippingDetector.observeStereo(left: lPtr, right: rPtr, frameCount: count)
                let auActive = atomicAudioUnitsActive.load(ordering: .acquiring)
                let dspActive = equalizer.isAudioThreadActive || convolution.isAudioThreadEngaged || stereoMatrix.isAudioThreadEngaged || crossfeed.isAudioThreadActive || auActive || heardCrossfade.touches(blockEndingAt: ringBuffer.currentReadFrame, frames: count)
                replayGainProcessor.processLimiterStereo(left: lPtr, right: rPtr, frameCount: count, dspActive: dspActive)

                pushTelemetryBeforeVolume(left: lPtr, right: rPtr, frameCount: count)
                nightContour.processStereo(left: lPtr, right: rPtr, frameCount: count)

                for i in 0..<count {
                    lPtr[i] *= totalGain
                    rPtr[i] *= totalGain
                }
            }
        }
        return telemetryTap.isObserverActive
    }

    /// Meters describe the music, not the volume slider, so the tap sits after the limiter and ahead of the volume gain.
    @inline(__always)
    private func pushTelemetryBeforeVolume(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard telemetryTap.isObserverActive else { return }
        telemetryTap.pushAudioThread(
            left: UnsafePointer(left),
            right: UnsafePointer(right),
            frameCount: frameCount,
            sampleRate: Double(bitPattern: atomicSampleRateBits.load(ordering: .relaxed)),
            isDoP: false
        )
    }

    /// Shared real-time chunk preparation for both `AVAudioSourceNode` and `AudioHALOutputStream`.
    /// Completely wait-free for marker/event handoff: zero allocations, zero Swift ARC objects, zero `DispatchQueue.main.async`.
    /// Returns `isDoP` for downstream packing.
    private func prepareRenderChunk(frameCount count: Int) -> Bool {
        // Isolated private PCM audition/difference replay at final output: bypasses normal ring, DSP chain, telemetry, and probe feedback.
        if !atomicIsDoP.load(ordering: .acquiring) && privatePCMSource.isActive {
            let muted = atomicMuted.load(ordering: .acquiring)
            let vol = Float(bitPattern: atomicTargetVolumeBits.load(ordering: .acquiring))
            let fineTrim = currentFineDigitalTrimLinearGain
            let gain: Float = muted ? 0.0 : (vol * fineTrim)
            let renderedPrivate = tempLeft.withUnsafeMutableBufferPointer { lBuf in
                tempRight.withUnsafeMutableBufferPointer { rBuf in
                    privatePCMSource.render(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        count: count,
                        gain: gain
                    )
                }
            }
            if renderedPrivate {
                return false
            }
        }

        let probeActive = probeSlabs.enabled
        if probeActive {
            probeSlabs.beginChunk()
        }

        let ringStart = ringBuffer.currentReadFrame
        let framesRead = tempLeft.withUnsafeMutableBufferPointer { lBuf in
            tempRight.withUnsafeMutableBufferPointer { rBuf in
                let n = ringBuffer.read(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: count)
                if n < count {
                    for i in n..<count {
                        lBuf[i] = 0.0
                        rBuf[i] = 0.0
                    }
                }
                return n
            }
        }

        // Always derive consumed frames monotonically from ringBuffer.currentReadFrame (never dropped on busy lock!)
        let consumed = ringBuffer.currentReadFrame

        var localIsDoP = false
        var probeMediaStart = 0.0
        var probeRate = 1.0
        var probeGeneration: UInt64 = 0
        var probeReliable = false
        var telemetryAlreadyPushed = false

        if os_unfair_lock_trylock(&controlLock) {
            let localBitPerfect = bitPerfectAllowed
            let localTargetVol = targetVolume
            let localMuted = isMuted
            localIsDoP = activeIsDoP
            let localSampleRate = sampleRate
            let localGeneration = streamGeneration
            var chunkHadBoundary = false

            // 1. Apply wait-free markers whose boundary falls at or before sample 0 (`ringStart`)
            while let peeked = markerRing.peek() {
                if peeked.generation != localGeneration {
                    _ = markerRing.pop()
                    continue
                }
                if Int64(bitPattern: ringStart &- peeked.ringFrame) >= 0 {
                    _ = markerRing.pop()
                    activeSegmentStartRingFrame = peeked.ringFrame
                    activeSegmentBaseSeconds = peeked.baseSeconds
                    activeMediaSpeedRate = peeked.mediaSpeedRate
                    if !peeked.isLoopWrap {
                        telemetryTap.requestProgrammeReset()
                        activeMarkerID = peeked.markerID
                        activeIsDoP = peeked.isDoP
                        localIsDoP = peeked.isDoP
                        atomicIsDoP.store(peeked.isDoP, ordering: .releasing)
                        replayGainProcessor.applyOnAudioThread(
                            linearGain: peeked.replayGainLinear,
                            bypassed: peeked.replayGainBypassed,
                            preventClipping: peeked.preventClipping,
                            sampleRate: localSampleRate,
                            afterCrossfade: peeked.wasCrossfaded
                        )
                        _ = eventRing.push(
                            RTRenderEvent(
                                kind: .segmentAdvanced,
                                generation: localGeneration,
                                markerID: peeked.markerID,
                                fadeActionRaw: 0
                            )
                        )
                    }
                    continue
                }
                break
            }
            while let pm = practiceMarkerInRing.peek() {
                if pm.transportGeneration != localGeneration {
                    _ = practiceMarkerInRing.pop()
                    continue
                }
                if Int64(bitPattern: ringStart &- pm.emittedFrame) >= 0 {
                    _ = practiceMarkerInRing.pop()
                    activeSegmentStartRingFrame = pm.emittedFrame
                    activeSegmentBaseSeconds = pm.sourceMediaSeconds
                    activeMediaSpeedRate = pm.effectiveRate
                    _ = practiceMarkerOutRing.push(pm)
                    continue
                }
                break
            }

            // Capture exact sample-0 media origin for the probe slab header before advancing past mid-chunk boundaries
            let startDiff = Int64(bitPattern: ringStart &- activeSegmentStartRingFrame)
            let startElapsed = startDiff > 0 ? Double(startDiff) : 0.0
            probeMediaStart = activeSegmentBaseSeconds + (startElapsed * activeMediaSpeedRate) / max(1.0, localSampleRate)
            probeRate = activeMediaSpeedRate
            probeGeneration = localGeneration

            // 2. Apply any remaining markers reached within `(ringStart, consumed]` (marks chunk as straddling a boundary)
            while let peeked = markerRing.peek() {
                if peeked.generation != localGeneration {
                    _ = markerRing.pop()
                    continue
                }
                if Int64(bitPattern: consumed &- peeked.ringFrame) >= 0 {
                    _ = markerRing.pop()
                    if Int64(bitPattern: consumed &- peeked.ringFrame) > 0 {
                        chunkHadBoundary = true
                    }
                    activeSegmentStartRingFrame = peeked.ringFrame
                    activeSegmentBaseSeconds = peeked.baseSeconds
                    activeMediaSpeedRate = peeked.mediaSpeedRate
                    if !peeked.isLoopWrap {
                        telemetryTap.requestProgrammeReset()
                        activeMarkerID = peeked.markerID
                        activeIsDoP = peeked.isDoP
                        localIsDoP = peeked.isDoP
                        atomicIsDoP.store(peeked.isDoP, ordering: .releasing)
                        // Wait-free ReplayGain update directly on the RT audio thread (zero locks!)
                        replayGainProcessor.applyOnAudioThread(
                            linearGain: peeked.replayGainLinear,
                            bypassed: peeked.replayGainBypassed,
                            preventClipping: peeked.preventClipping,
                            sampleRate: localSampleRate,
                            framesBefore: Int(clamping: Int64(bitPattern: peeked.ringFrame &- ringStart)),
                            afterCrossfade: peeked.wasCrossfaded
                        )
                        _ = eventRing.push(
                            RTRenderEvent(
                                kind: .segmentAdvanced,
                                generation: localGeneration,
                                markerID: peeked.markerID,
                                fadeActionRaw: 0
                            )
                        )
                    }
                    continue
                }
                break
            }
            while let pm = practiceMarkerInRing.peek() {
                if pm.transportGeneration != localGeneration {
                    _ = practiceMarkerInRing.pop()
                    continue
                }
                if Int64(bitPattern: consumed &- pm.emittedFrame) >= 0 {
                    _ = practiceMarkerInRing.pop()
                    if Int64(bitPattern: consumed &- pm.emittedFrame) > 0 {
                        chunkHadBoundary = true
                    }
                    activeSegmentStartRingFrame = pm.emittedFrame
                    activeSegmentBaseSeconds = pm.sourceMediaSeconds
                    activeMediaSpeedRate = pm.effectiveRate
                    _ = practiceMarkerOutRing.push(pm)
                    continue
                }
                break
            }

            // Check EOF completion
            if let eof = eofRingFrame, !eofSignaled, Int64(bitPattern: consumed &- eof) >= 0 {
                eofSignaled = true
                chunkHadBoundary = true
                _ = eventRing.push(
                    RTRenderEvent(
                        kind: .streamCompleted,
                        generation: localGeneration,
                        markerID: activeMarkerID,
                        fadeActionRaw: 0
                    )
                )
            }

            if localIsDoP {
                let sPending = sleepExpiryPending
                let forceDoPSilence = localMuted
                    || targetFadeGain <= 0.0001
                    || currentFadeGain <= 0.0001
                    || sleepTargetGain <= 0.0001
                    || sPending
                currentVolume = 1.0
                sleepFadeGain = 1.0
                var completedDoPSleep = false
                if sPending {
                    dopSleepSilenceFramesRemaining -= count
                    if dopSleepSilenceFramesRemaining <= 0 {
                        dopSleepSilenceFramesRemaining = 0
                        sleepExpiryPending = false
                        completedDoPSleep = true
                    }
                }
                os_unfair_lock_unlock(&controlLock)

                prepareDoPOutputBuffer(framesRead: framesRead, totalFrames: count, forceSilence: forceDoPSilence)

                if completedDoPSleep {
                    _ = eventRing.push(
                        RTRenderEvent(
                            kind: .sleepFadeFinished,
                            generation: localGeneration,
                            markerID: 0,
                            fadeActionRaw: 0
                        )
                    )
                }
            } else {
                let effectiveTargetVol: Float = localMuted ? 0.0 : localTargetVol
                let abxGain = Float(bitPattern: atomicABXGainBits.load(ordering: .acquiring))
                let fineTrimGain = currentFineDigitalTrimLinearGain
                let anyDSPAudioActive = equalizer.isAudioThreadActive
                    || nightContour.isAudioThreadEngaged
                    || convolution.isAudioThreadEngaged
                    || stereoMatrix.isAudioThreadEngaged
                    || crossfeed.isAudioThreadActive
                    || heardCrossfade.touches(blockEndingAt: ringBuffer.currentReadFrame, frames: count)
                let isUnitySteady = (
                    localBitPerfect &&
                    !localMuted &&
                    !anyDSPAudioActive &&
                    !replayGainProcessor.isAudioThreadEngaged &&
                    abs(abxGain - 1.0) < 0.0001 &&
                    abs(abxSmoother.value - 1.0) < 0.0001 &&
                    abxSmoother.framesLeft == 0 &&
                    abs(fineTrimGain - 1.0) < 0.0001 &&
                    abs(fineTrimSmoother.value - 1.0) < 0.0001 &&
                    fineTrimSmoother.framesLeft == 0 &&
                    effectiveTargetVol >= 0.9999 &&
                    currentVolume >= 0.9999 &&
                    currentFadeGain >= 0.9999 &&
                    targetFadeGain >= 0.9999 &&
                    sleepFadeGain >= 0.9999 &&
                    sleepTargetGain >= 0.9999
                )

                if isUnitySteady {
                    currentVolume = 1.0
                    currentFadeGain = 1.0
                    sleepFadeGain = 1.0
                    abxSmoother.snap(to: 1.0)
                    fineTrimSmoother.snap(to: 1.0)
                    atomicVolumeBits.store(Float(1.0).bitPattern, ordering: .releasing)
                    atomicFadeGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
                    atomicSleepGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
                    atomicSmoothedABXGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
                    atomicSmoothedFineTrimGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
                    os_unfair_lock_unlock(&controlLock)
                    probeReliable = (framesRead == count) && !chunkHadBoundary && !atomicIsCrossfading.load(ordering: .relaxed)
                    // PURE BIT-PERFECT PASS-THROUGH: ZERO float operations!
                } else {
                    var cVol = currentVolume
                    var cABX = abxSmoother
                    var cFineTrim = fineTrimSmoother
                    var cFade = currentFadeGain
                    let tFade = targetFadeGain
                    let fStep = fadeStepPerSample
                    var cSleep = sleepFadeGain
                    let tSleep = sleepTargetGain
                    let sStep = sleepFadeStepPerSample
                    let pAction = pendingFadeAction
                    let sPending = sleepExpiryPending
                    let startStreamResetRevision = streamResetRevision
                    let startFadeGainResetRevision = fadeGainResetRevision
                    let startFadeActionRevision = fadeActionRevision
                    let startSleepGainResetRevision = sleepGainResetRevision
                    let startSleepActionRevision = sleepActionRevision
                    os_unfair_lock_unlock(&controlLock)

                    let trimRampFrames = max(1, Int((0.010 * localSampleRate).rounded()))
                    cABX.beginBlock(target: abxGain, rampFrames: trimRampFrames)
                    cFineTrim.beginBlock(target: fineTrimGain, rampFrames: trimRampFrames)

                    let isFading = abs(effectiveTargetVol - cVol) > 1e-5
                        || abs(tFade - cFade) > 1e-5
                        || abs(tSleep - cSleep) > 1e-5
                        || cABX.framesLeft > 0
                        || cFineTrim.framesLeft > 0
                    probeReliable = (framesRead == count) && !chunkHadBoundary && !atomicIsCrossfading.load(ordering: .relaxed) && !isFading

                    // Sample-rate-invariant 1-pole exponential volume smoother (8 ms time constant)
                    let volCoeff = Float(exp(-1.0 / max(1.0, 0.008 * localSampleRate)))
                    let oneMinusVolCoeff = 1.0 - volCoeff

                    tempLeft.withUnsafeMutableBufferPointer { lBuf in
                        tempRight.withUnsafeMutableBufferPointer { rBuf in
                            let lPtr = lBuf.baseAddress!
                            let rPtr = rBuf.baseAddress!

                            // 1. ReplayGain linear gain (pre-EQ/Crossfeed)
                            replayGainProcessor.processGainStereo(left: lPtr, right: rPtr, frameCount: count)
                            // 2. 64-bit Double-Precision Graphic + Parametric + Headphone EQ
                            equalizer.processStereo(left: lPtr, right: rPtr, frameCount: count)
                            // 3. Partitioned FFT Room/Headphone Impulse Response Convolution
                            convolution.processStereo(left: lPtr, right: rPtr, frameCount: count)
                            // 4. Stereo Channel Matrix, Polarity, M/S Width & Headroom Management
                            stereoMatrix.processStereo(left: lPtr, right: rPtr, frameCount: count)
                            // Wait-free pre-crossfeed dry tap (only copies when Difference is armed)
                            if probeActive {
                                probeSlabs.captureDry(lPtr, rPtr, count: count)
                            }
                            // 5. BS2B Binaural Crossfeed
                            crossfeed.processStereo(left: lPtr, right: rPtr, frameCount: count)
                            // 5b. Wait-free Post-DSP Headroom Clipping Counter (observes DSP overshoot before limiter)
                            clippingDetector.observeStereo(left: lPtr, right: rPtr, frameCount: count)
                            // 6. Soft-knee brickwall limiter LAST (only when net RG gain > 0 dB or DSP/AU is active)
                            let auActive = atomicAudioUnitsActive.load(ordering: .acquiring)
                            let dspActive = equalizer.isAudioThreadActive || convolution.isAudioThreadEngaged || stereoMatrix.isAudioThreadEngaged || crossfeed.isAudioThreadActive || auActive || heardCrossfade.touches(blockEndingAt: ringBuffer.currentReadFrame, frames: count)
                            replayGainProcessor.processLimiterStereo(left: lPtr, right: rPtr, frameCount: count, dspActive: dspActive)
                            pushTelemetryBeforeVolume(left: lPtr, right: rPtr, frameCount: count)
                            telemetryAlreadyPushed = true
                            // 6b. Night Contour lifts the bass because the volume is low. It belongs with the volume:
                            // ahead of the limiter, the lift would be squashed although the quiet output has room for it.
                            nightContour.processStereo(left: lPtr, right: rPtr, frameCount: count)

                            // 7. Smooth click-free Volume + Fine Digital Trim + ABX Trim + Play/Pause/Seek Fade + Sleep Timer Fade
                            for i in 0..<count {
                                if abs(effectiveTargetVol - cVol) > 1e-5 {
                                    cVol = volCoeff * cVol + oneMinusVolCoeff * effectiveTargetVol
                                } else {
                                    cVol = effectiveTargetVol
                                }

                                if abs(tFade - cFade) > 1e-5 && fStep > 0 {
                                    if cFade < tFade {
                                        // Not while the reader is late: the music would then begin at full level.
                                        if i < framesRead { cFade = min(tFade, cFade + fStep) }
                                    } else {
                                        cFade = max(tFade, cFade - fStep)
                                    }
                                } else {
                                    cFade = tFade
                                }

                                if abs(tSleep - cSleep) > 1e-5 && sStep > 0 {
                                    if cSleep < tSleep {
                                        cSleep = min(tSleep, cSleep + sStep)
                                    } else {
                                        cSleep = max(tSleep, cSleep - sStep)
                                    }
                                } else {
                                    cSleep = tSleep
                                }

                                let gABX = cABX.nextSample()
                                let gFineTrim = cFineTrim.nextSample()
                                let totalGain = cVol * cFade * cSleep * gABX * gFineTrim
                                lPtr[i] *= totalGain
                                rPtr[i] *= totalGain
                            }
                        }
                    }

                    onBeforeFadeWritebackForTesting?()

                    // Always mirror volume into atomics for busy-lock safety.
                    // Timed fades started mid-block continue seamlessly from cFade/cSleep (preventing clicks),
                    // while hard resets (new stream or 0 ms instant fade) discard stale block gains, and
                    // superseded fade/sleep completion actions never fire.
                    atomicVolumeBits.store(cVol.bitPattern, ordering: .releasing)

                    var completedAction: FadeAction = .none
                    var completedSleep = false
                    if os_unfair_lock_trylock(&controlLock) {
                        currentVolume = cVol
                        if streamResetRevision == startStreamResetRevision {
                            abxSmoother = cABX
                            fineTrimSmoother = cFineTrim
                            atomicSmoothedABXGainBits.store(cABX.value.bitPattern, ordering: .releasing)
                            atomicSmoothedFineTrimGainBits.store(cFineTrim.value.bitPattern, ordering: .releasing)
                        }
                        if fadeGainResetRevision == startFadeGainResetRevision {
                            currentFadeGain = cFade
                            atomicFadeGainBits.store(cFade.bitPattern, ordering: .releasing)
                            if fadeActionRevision == startFadeActionRevision {
                                if pAction != .none && cFade <= 0.0005 && tFade <= 0.0005 {
                                    completedAction = pAction
                                    pendingFadeAction = .none
                                }
                            } else {
                                fadeStepPerSample = Float(abs(Double(targetFadeGain - cFade)) / max(1.0, fadeDurationFrames))
                            }
                        }
                        if sleepGainResetRevision == startSleepGainResetRevision {
                            sleepFadeGain = cSleep
                            atomicSleepGainBits.store(cSleep.bitPattern, ordering: .releasing)
                            if sleepActionRevision == startSleepActionRevision {
                                if sPending && cSleep <= 0.0005 && tSleep <= 0.0005 {
                                    completedSleep = true
                                    sleepExpiryPending = false
                                }
                            } else if !activeIsDoP {
                                sleepFadeStepPerSample = Float(abs(Double(sleepTargetGain - cSleep)) / max(1.0, sleepFadeDurationFrames))
                            }
                        }
                        os_unfair_lock_unlock(&controlLock)
                    }

                    if completedAction != .none {
                        _ = eventRing.push(
                            RTRenderEvent(
                                kind: .fadeOutActionReached,
                                generation: localGeneration,
                                markerID: 0,
                                fadeActionRaw: Int32(completedAction.rawValue)
                            )
                        )
                    }
                    if completedSleep {
                        _ = eventRing.push(
                            RTRenderEvent(
                                kind: .sleepFadeFinished,
                                generation: localGeneration,
                                markerID: 0,
                                fadeActionRaw: 0
                            )
                        )
                    }
                }
            }
        } else {
            // Lock contended briefly -> reuse atomic gain/mute/fade/DoP state (never output full-scale blast!)
            localIsDoP = atomicIsDoP.load(ordering: .acquiring)
            probeReliable = false
            if localIsDoP {
                let muted = atomicMuted.load(ordering: .acquiring)
                let fade = Float(bitPattern: atomicFadeGainBits.load(ordering: .acquiring))
                prepareDoPOutputBuffer(framesRead: framesRead, totalFrames: count, forceSilence: muted || fade <= 0.0001)
            } else {
                telemetryAlreadyPushed = applyBusyLockFallbackPCM(frameCount: count)
            }
        }

        // Wait-free read-only PCM telemetry tap (zero overhead when meters are hidden; never inspects DoP).
        if localIsDoP || (!telemetryAlreadyPushed && telemetryTap.isObserverActive) {
            let sr = Double(bitPattern: atomicSampleRateBits.load(ordering: .relaxed))
            tempLeft.withUnsafeBufferPointer { lSrc in
                tempRight.withUnsafeBufferPointer { rSrc in
                    telemetryTap.pushAudioThread(
                        left: lSrc.baseAddress!,
                        right: rSrc.baseAddress!,
                        frameCount: count,
                        sampleRate: sr,
                        isDoP: localIsDoP
                    )
                }
            }
        }

        // Wait-free read-only Wave M bench probe at final post-DSP PCM handoff (DoP returns untouched before payload read).
        if !localIsDoP && probeActive {
            let sr = Double(bitPattern: atomicSampleRateBits.load(ordering: .relaxed))
            let delayFrames = Int(atomicDelayFrames.load(ordering: .relaxed)) + replayGainProcessor.limiterDelayFrames
            tempLeft.withUnsafeBufferPointer { lSrc in
                tempRight.withUnsafeBufferPointer { rSrc in
                    probeSlabs.push(
                        lSrc.baseAddress!,
                        rSrc.baseAddress!,
                        count: count,
                        sampleRate: sr,
                        generation: probeGeneration,
                        mediaStart: probeMediaStart,
                        rate: probeRate,
                        reliable: probeReliable,
                        isDoP: false,
                        delayFrames: delayFrames
                    )
                }
            }
        }

        return localIsDoP
    }

    /// Real-time audio render method invoked directly by `AVAudioSourceNode` (zero allocations, zero disk I/O).
    /// Loops cleanly in chunks up to scratch capacity for arbitrary `frameCount` (including > 4096 frames).
    func render(into audioBufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard frameCount > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard !buffers.isEmpty else { return }

        var offset = 0
        var remaining = frameCount
        while remaining > 0 {
            let count = min(remaining, tempLeft.count)
            _ = prepareRenderChunk(frameCount: count)
            writeStereoToBufferList(buffers: buffers, frameOffset: offset, frameCount: count)
            offset += count
            remaining -= count
        }
    }

    /// Real-time audio render method invoked directly by `AudioHALOutputStream` (CoreAudio AUHAL),
    /// packing bit-exact 24-bit/32-bit signed integer PCM or DoP v1.1 (`0x05`/`0xFA`) words with zero
    /// `AVAudioEngine.mainMixerNode` Float32 mixing and zero heap allocations.
    func renderDirectHALInteger(
        into audioBufferList: UnsafeMutablePointer<AudioBufferList>,
        frameCount: Int,
        format: AudioHALIntegerFormat
    ) {
        guard frameCount > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard !buffers.isEmpty else { return }

        var offset = 0
        var remaining = frameCount
        while remaining > 0 {
            let count = min(remaining, tempLeft.count)
            renderDirectHALChunk(
                into: audioBufferList,
                frameOffset: offset,
                frameCount: count,
                format: format
            )
            offset += count
            remaining -= count
        }
    }

    private func renderDirectHALChunk(
        into audioBufferList: UnsafeMutablePointer<AudioBufferList>,
        frameOffset: Int,
        frameCount count: Int,
        format: AudioHALIntegerFormat
    ) {
        let isDoPOutput = prepareRenderChunk(frameCount: count)
        tempLeft.withUnsafeBufferPointer { lSrc in
            tempRight.withUnsafeBufferPointer { rSrc in
                AudioHALOutputStream.packStereoFloatToAudioBufferList(
                    left: lSrc.baseAddress!,
                    right: rSrc.baseAddress!,
                    frameCount: count,
                    frameOffset: frameOffset,
                    format: format,
                    isDoP: isDoPOutput,
                    into: audioBufferList
                )
            }
        }
    }

    @inline(__always)
    private func writeStereoToBufferList(
        buffers: UnsafeMutableAudioBufferListPointer,
        frameOffset: Int,
        frameCount: Int
    ) {
        guard frameCount > 0, frameOffset >= 0 else { return }
        if buffers.count >= 2 {
            // Standard macOS non-interleaved Float32 Stereo with mDataByteSize bounds checks
            let bytesPerFloat = MemoryLayout<Float>.size
            let capL = buffers[0].mDataByteSize > 0
                ? max(0, Int(buffers[0].mDataByteSize) / bytesPerFloat - frameOffset)
                : frameCount
            let capR = buffers[1].mDataByteSize > 0
                ? max(0, Int(buffers[1].mDataByteSize) / bytesPerFloat - frameOffset)
                : frameCount
            let safeCount = min(frameCount, min(capL, capR))
            guard safeCount > 0 else { return }

            if let lOut = buffers[0].mData?.assumingMemoryBound(to: Float.self),
               let rOut = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                let lDst = lOut.advanced(by: frameOffset)
                let rDst = rOut.advanced(by: frameOffset)
                tempLeft.withUnsafeBufferPointer { lSrc in
                    lDst.update(from: lSrc.baseAddress!, count: safeCount)
                }
                tempRight.withUnsafeBufferPointer { rSrc in
                    rDst.update(from: rSrc.baseAddress!, count: safeCount)
                }
            }
        } else if buffers.count == 1, let out = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
            let ch = max(1, Int(buffers[0].mNumberChannels))
            let bytesPerFrame = ch * MemoryLayout<Float>.size
            let cap = buffers[0].mDataByteSize > 0
                ? max(0, Int(buffers[0].mDataByteSize) / bytesPerFrame - frameOffset)
                : frameCount
            let safeCount = min(frameCount, cap)
            guard safeCount > 0 else { return }

            let dst = out.advanced(by: frameOffset * ch)
            if ch == 1 {
                for i in 0..<safeCount {
                    dst[i] = 0.5 * (tempLeft[i] + tempRight[i])
                }
            } else {
                for i in 0..<safeCount {
                    let base = i * ch
                    dst[base] = tempLeft[i]
                    dst[base + 1] = tempRight[i]
                    for extra in 2..<ch {
                        dst[base + extra] = 0.0
                    }
                }
            }
        }
    }
}

// MARK: - Main-Actor Audio Playback Engine

/// Production macOS gapless audiophile playback engine built on `AVAudioEngine` + `AVAudioSourceNode`,
/// a lock-free background decode ring buffer, CoreAudio Hog Mode & sample-rate switching,
/// live 64-bit DSP (EQ, Headphone Correction, BS2B Crossfeed, ReplayGain), DoP DSD, and Sleep Timer.
@MainActor
public final class AudioPlaybackEngine: ObservableObject, BenchProviding, RehearsalTransport {
    // MARK: - Published Observable State
    @Published public private(set) var status: PlaybackStatus = .stopped
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var nextTrack: Track?
    @Published public private(set) var currentTimeSeconds: Double = 0.0
    @Published public private(set) var durationSeconds: Double = 0.0
    @Published public private(set) var sleepTimer: SleepTimerState = SleepTimerState()
    @Published public private(set) var signalPath: SignalPathInfo = SignalPathInfo()
    @Published public private(set) var activeOutputDevice: AudioDeviceInfo? {
        didSet {
            if oldValue?.deviceID != activeOutputDevice?.deviceID { watchSystemOutputLevel() }
        }
    }
    /// Set while macOS itself mutes the output that is played to, or has its volume at zero.
    @Published public private(set) var systemOutputSilence: SystemOutputSilence?
    public let systemOutputVolume = SystemOutputVolume()
    @Published public private(set) var isExclusiveModeActive: Bool = false
    @Published public private(set) var isDoPActive: Bool = false
    @Published public private(set) var isDirectHALOutputActive: Bool = false
    @Published public private(set) var abLoop: ABLoopState = ABLoopState()
    @Published public private(set) var practiceDrive: PracticeDrive = .unity
    @Published public private(set) var effectivePracticeRatios: DriveRatios = DriveRatios(
        coupledResampleRatio: 1.0,
        stretchRatio: 1.0,
        effectiveMediaRate: 1.0,
        appliedPitchCents: 0.0,
        isUnity: true
    )
    @Published public private(set) var armedPracticeLoop: TrackPracticeLoop? = nil
    @Published public private(set) var armedTrainingPlan: TrainingPlan? = nil
    @Published public private(set) var practicePassIndex: Int = 0
    @Published public private(set) var clippingMetrics: ClippingMetrics = .zero

    /// How long the reader rests while its buffer of two seconds and more is full. Paused music takes nothing out of it, so
    /// the rest grows up to a quarter of a second. It used to look 67 times a second for as long as the app stayed paused.
    struct ReaderRest {
        static let shortest = 15
        static let longest = 240
        private var place: UInt64?
        private var milliseconds = Self.shortest

        /// - Parameter place: how far the output has read. The rest is short again as soon as it moves.
        mutating func next(heardUpTo place: UInt64) -> Int {
            milliseconds = place == self.place ? min(milliseconds * 2, Self.longest) : Self.shortest
            self.place = place
            return milliseconds
        }
    }

    private final class ReaderSession: @unchecked Sendable {
        let generation: UInt64
        let cancelFlag = AtomicBoolFlag(false)
        let wakeSemaphore = DispatchSemaphore(value: 0)
        /// How often the reader found its buffer full.
        let rests = CompatAtomicUInt64(0)

        init(generation: UInt64) {
            self.generation = generation
        }

        func cancel() {
            cancelFlag.store(true)
            wakeSemaphore.signal()
        }
    }

    /// Maps a UI volume slider in `0.0...1.0` onto a perceptual logarithmic gain curve (`dynamicRangeDb` dB, default 60 dB).
    /// Returns exact `0.0` at slider `<= 0` and exact `1.0` at slider `>= 0.9999` for bit-perfect unity bypass.
    public static func perceptualVolumeToLinear(_ slider: Float, dynamicRangeDb: Float = 60.0) -> Float {
        let clamped = max(0.0, min(1.0, slider))
        if clamped <= 1e-6 { return 0.0 }
        if clamped >= 0.9999 { return 1.0 }
        let db = (clamped - 1.0) * max(1.0, dynamicRangeDb)
        return powf(10.0, db / 20.0)
    }

    @Published public var volume: Float = 1.0 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            if clamped != volume { volume = clamped }
            let linearVol = Self.perceptualVolumeToLinear(clamped)
            renderState.setVolume(linearVol, muted: isMuted)
            if nightContourSettings.isEnabled {
                let linearDouble = listeningVolume(linearVol)
                if abs(nightContourSettings.listeningVolumeLinear - linearDouble) > 1e-4 {
                    nightContourSettings.listeningVolumeLinear = linearDouble
                } else {
                    nightContourDSP.configure(nightContourSettings) // A slider that came back may have left another one.
                }
            }
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Changes the level you hear at once, without publishing. For a slider that is still moving; set `volume` after.
    public func previewVolume(_ slider: Float) {
        guard !isDoPActive else { return }
        let linear = Self.perceptualVolumeToLinear(slider)
        if nightContourSettings.isEnabled {
            // Its bass boost for quiet listening would overload at the louder volume.
            var settings = nightContourSettings
            settings.listeningVolumeLinear = listeningVolume(linear)
            nightContourDSP.configure(settings)
        }
        renderState.setVolume(linear, muted: isMuted)
    }

    private func listeningVolume(_ linear: Float) -> Double {
        max(0.001, min(1.0, Double(linear) * pow(10.0, max(-24.0, min(0.0, fineDigitalTrimDb)) / 20.0)))
    }

    @Published public var isMuted: Bool = false {
        didSet {
            renderState.setVolume(Self.perceptualVolumeToLinear(volume), muted: isMuted)
            refreshBitPerfectAndSignalPath()
        }
    }

    @Published public var stopAfterCurrent: Bool = false {
        didSet {
            updateFeederTransitionAllowance()
            if stopAfterCurrent, !oldValue { dropBufferedTransition() }
        }
    }

    @Published public var replayGainSettings: ReplayGainSettings = ReplayGainSettings() {
        didSet {
            liveReplayGainConfig.update(
                settings: replayGainSettings,
                isSequentialAlbumPlayback: isSequentialAlbumPlayback
            )
            recomputeCurrentReplayGain()
            refreshBitPerfectAndSignalPath()
        }
    }

    @Published public var crossfadeSeconds: Double = 0.0 {
        didSet {
            let clamped = max(0.0, min(12.0, crossfadeSeconds))
            if clamped != crossfadeSeconds { crossfadeSeconds = clamped }
            feederLock.lock()
            activeFeeder?.setCrossfadeSeconds(clamped)
            feederLock.unlock()
        }
    }

    /// B5: Skip crossfade between consecutive tracks from the same album (enabled by default).
    @Published public var skipCrossfadeOnConsecutiveAlbumTracks: Bool = true {
        didSet {
            feederLock.lock()
            activeFeeder?.setSkipCrossfadeOnConsecutiveAlbumTracks(skipCrossfadeOnConsecutiveAlbumTracks)
            feederLock.unlock()
        }
    }

    /// B5: Real-time playback speed multiplier (`0.5...2.0` in `0.05` increments).
    @Published public var playbackSpeedRate: Double = 1.0 {
        didSet {
            let snapped = ((max(0.5, min(2.0, playbackSpeedRate)) * 20.0).rounded()) / 20.0
            if abs(snapped - playbackSpeedRate) > 0.0001 { playbackSpeedRate = snapped }
            syncLiveSpeedConfig()
            refreshBitPerfectAndSignalPath()
            if abs(oldValue - playbackSpeedRate) > 0.0001 { readBufferedMusicAgain() }
        }
    }

    /// B5: Preserve vocal/instrumental pitch when changing playback speed (enabled by default).
    @Published public var preservePitchOnSpeedChange: Bool = true {
        didSet {
            syncLiveSpeedConfig()
            if oldValue != preservePitchOnSpeedChange, abs(playbackSpeedRate - 1) > 0.0001 { readBufferedMusicAgain() }
        }
    }

    /// Pause playback when the active headphones or USB DAC disconnect instead of resuming on built-in speakers.
    @Published public var pauseOnOutputDeviceDisconnect: Bool = true

    /// Wave 4: Plexamp-inspired Sweet Fades & Silence Trimmer settings wired directly into `GaplessStreamFeeder`.
    @Published public var transitionIntelligence: TransitionIntelligenceSettings = TransitionIntelligenceSettings()

    /// Wave N: ISO 226:2023 dynamic equal-loudness compensation settings ("Night Contour").
    @Published public var nightContourSettings: NightContourSettings = NightContourSettings() {
        didSet {
            nightContourDSP.configure(nightContourSettings)
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Wave N: Precision digital output trim (`-24.0...0.0 dB`, default `0.0`), applied wait-free
    /// in render state when not bypassed by protected output / DoP.
    @Published public var fineDigitalTrimDb: Double = 0.0 {
        didSet {
            let clamped = fineDigitalTrimDb.isFinite ? max(-24.0, min(0.0, fineDigitalTrimDb)) : 0.0
            if clamped != fineDigitalTrimDb {
                fineDigitalTrimDb = clamped
                return
            }
            if nightContourSettings.isEnabled, !isDoPActive {
                // Like the volume in `previewVolume`: the slider reports every step, the settings only its end.
                var settings = nightContourSettings
                settings.listeningVolumeLinear = listeningVolume(Self.perceptualVolumeToLinear(volume))
                nightContourDSP.configure(settings)
            }
            renderState.setFineDigitalTrimDb(isDoPActive ? 0.0 : clamped)
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Clears the latching post-DSP headroom clipping counter and peak overshoot readout.
    public func resetClippingCounter() {
        clippingDetector.reset()
        clippingMetrics = .zero
        refreshBitPerfectAndSignalPath()
    }

    /// Synchronizes `@Published clippingMetrics` immediately from the wait-free audio-thread detector.
    public func refreshClippingMetrics() {
        let latest = clippingDetector.snapshot()
        guard latest != clippingMetrics else { return }
        let clippedStateChanged = latest.isClipped != clippingMetrics.isClipped
        clippingMetrics = latest
        if clippedStateChanged {
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Plays a safety-capped (`<= -24 dBFS`) EarMatch psychoacoustic probe via isolated `PrivatePCMSource` replay.
    public func previewEarMatch(_ config: EarMatchProbeConfig) async throws {
        try await benchProbe.previewEarMatch(config)
    }

    /// Stops any active EarMatch psychoacoustic probe preview cleanly.
    public func stopEarMatchPreview() {
        benchProbe.stopPreview()
    }

    /// Wave 5 (H1): Real-time loudness-matching gain trim (in dB) applied during Double-Blind ABX auditions.
    @Published public private(set) var abxGainTrimDb: Double = 0.0

    /// Wave 5 (H1): True while playing a private blind ABX audition so queue/history/Now Playing callbacks stay isolated.
    @Published public private(set) var isPrivateABXAuditionActive: Bool = false

    /// Wait-free linear ABX gain currently active on the render thread (for diagnostics & unit tests).
    public var currentABXLinearGain: Float {
        renderState.currentABXLinearGain
    }

    /// Sets the wait-free ABX loudness-matching gain trim in dB (`0` restores unity).
    public func setABXGainTrimDb(_ db: Double) {
        let clamped = abs(db) < 0.005 ? 0.0 : max(-24.0, min(12.0, db))
        abxGainTrimDb = clamped
        renderState.setABXGainTrimDb(clamped)
        refreshBitPerfectAndSignalPath()
    }

    /// Invoked on the main actor when playback pauses automatically because the active output device disconnected.
    public var onOutputDeviceDisconnectedPause: ((_ disconnectedDeviceName: String?) -> Void)?
    /// Called first of all when the output in use is gone, before another one takes its place, also while no song plays.
    public var onOutputDeviceDisappeared: (@MainActor (_ disconnectedDeviceName: String?) -> Void)?
    /// Says whether something else, such as the radio, is heard on the Mac's default output right now.
    public var isOtherSoundOnOutput: (@MainActor () -> Bool)?
    public var onOutputDeviceLostStop: ((_ disconnectedDeviceName: String?) -> Void)?

    /// Single authoritative protected-output DSP bypass status shared across the engine, menus, popover, and badges (B5).
    public struct ProtectedOutputDSPStatus: Equatable, Sendable {
        public let isBypassed: Bool
        public let crossfadeBypassReason: String?
        public let speedBypassReason: String?
        public let audioUnitsBypassReason: String?
        public let protectedShortReason: String?

        public init(
            isBypassed: Bool,
            crossfadeBypassReason: String?,
            speedBypassReason: String?,
            audioUnitsBypassReason: String? = nil,
            protectedShortReason: String? = nil
        ) {
            self.isBypassed = isBypassed
            self.crossfadeBypassReason = crossfadeBypassReason
            self.speedBypassReason = speedBypassReason
            self.audioUnitsBypassReason = audioUnitsBypassReason
            self.protectedShortReason = protectedShortReason
        }
    }

    public nonisolated static func protectedOutputDSPStatus(
        isDoPActive: Bool,
        isBitPerfectExclusive: Bool
    ) -> ProtectedOutputDSPStatus {
        if isDoPActive {
            return ProtectedOutputDSPStatus(
                isBypassed: true,
                crossfadeBypassReason: String(localized: "Crossfade is bypassed while DSD over PCM (DoP) is active."),
                speedBypassReason: String(localized: "Playback speed is locked to 1x while DSD over PCM (DoP) is active."),
                audioUnitsBypassReason: String(localized: "Audio Units bypassed during DSD playback."),
                protectedShortReason: "DSD"
            )
        }
        if isBitPerfectExclusive {
            return ProtectedOutputDSPStatus(
                isBypassed: true,
                crossfadeBypassReason: String(localized: "Crossfade is bypassed while Bit-Perfect Exclusive Mode is active."),
                speedBypassReason: String(localized: "Playback speed is locked to 1x while Bit-Perfect Exclusive Mode is active."),
                audioUnitsBypassReason: String(localized: "Audio Units bypassed during Exclusive Output."),
                protectedShortReason: String(localized: "Exclusive Output")
            )
        }
        return ProtectedOutputDSPStatus(
            isBypassed: false,
            crossfadeBypassReason: nil,
            speedBypassReason: nil,
            audioUnitsBypassReason: nil,
            protectedShortReason: nil
        )
    }

    /// Authoritative live protected-output bypass decision for the active hardware stream.
    public var protectedOutputDSPStatus: ProtectedOutputDSPStatus {
        protectedOutputDSPStatus(deviceOverride: nil, isExclusiveOverride: nil, isDoPOverride: nil)
    }

    /// Evaluates protected-output DSP bypass using optional emitted Combine values so `willSet` subscribers
    /// never read stale pre-update `@Published` properties.
    public func protectedOutputDSPStatus(
        deviceOverride: AudioDeviceInfo?? = nil,
        isExclusiveOverride: Bool? = nil,
        isDoPOverride: Bool? = nil,
        fallbackDeviceSettings: [String: PerDeviceAudioSettings] = [:]
    ) -> ProtectedOutputDSPStatus {
        let effectiveDevice: AudioDeviceInfo? = deviceOverride ?? activeOutputDevice
        let effectiveExclusive = isExclusiveOverride ?? isExclusiveModeActive
        let effectiveDoP = isDoPOverride ?? isDoPActive
        let devSettings = effectiveDevice.flatMap { perDeviceSettings[$0.uid] ?? fallbackDeviceSettings[$0.uid] }
        let isBPExclusive = (devSettings?.bitPerfectEnabled ?? false) && effectiveExclusive
        return Self.protectedOutputDSPStatus(isDoPActive: effectiveDoP, isBitPerfectExclusive: isBPExclusive)
    }

    /// True whenever DoP or Bit-Perfect Exclusive Mode requires bypassing time-scaling & crossfade DSP.
    public var isProtectedOutputBypassingDSP: Bool {
        protectedOutputDSPStatus.isBypassed
    }

    /// Pause gives the device free and Resume takes it back. What the reader buffers in between, seconds of it after a jump,
    /// is heard on the untouched output again.
    private var protectionReturnsOnResume = false
    private var wereAudioUnitsActive = false
    private var isReadingForProtectedOutput: Bool {
        isProtectedOutputBypassingDSP || (protectionReturnsOnResume && status == .paused)
    }

    /// Effective speed rate currently applied to the audio stream (`1.0` when bypassed on protected output).
    public var effectivePlaybackSpeedRate: Double {
        isProtectedOutputBypassingDSP ? 1.0 : playbackSpeedRate
    }

    /// Actual inline reason when crossfade is unavailable on the current output path (B5).
    public var crossfadeBypassReason: String? {
        protectedOutputDSPStatus.crossfadeBypassReason
    }

    /// Actual inline reason when playback speed processing is unavailable on the current output path (B5).
    public var speedBypassReason: String? {
        protectedOutputDSPStatus.speedBypassReason
    }

    /// Immediate latency-compensated media position directly from the active render state (zero 200 ms polling staleness, B5).
    public var liveCurrentTimeSeconds: Double {
        guard status == .playing else { return currentTimeSeconds }
        let snap = renderState.currentPositionSnapshot()
        let compensated = max(0.0, snap.rawSeconds - (currentOutputLatencySeconds * snap.mediaSpeedRate))
        return durationSeconds > 0 ? min(compensated, durationSeconds) : compensated
    }

    /// Where the song goes on when its output is replaced. `currentTimeSeconds` alone is up to a quarter of a second old.
    private var positionForRestart: Double {
        let live = liveCurrentTimeSeconds
        // At a join the device can be in the next song already while the old one is still the current one.
        return live < currentTimeSeconds - 1 ? currentTimeSeconds : live
    }

    /// Configures live `AudioRenderState` and ring-buffer read position without opening a CoreAudio device,
    /// enabling deterministic unit tests of real live-engine altered-speed bookmark capture and latency compensation.
    public func configureLiveRenderStateForTesting(
        track: Track,
        startSeconds: Double,
        sampleRate: Double = 48_000,
        mediaSpeedRate: Double,
        renderedOutputFrames: Int,
        outputLatencySeconds: Double,
        stalePublishedTimeSeconds: Double
    ) {
        self.currentTrack = track
        self.status = .playing
        self.durationSeconds = track.effectiveDurationSeconds
        self.currentOutputLatencySeconds = max(0, outputLatencySeconds)
        self.currentTimeSeconds = stalePublishedTimeSeconds
        ringBuffer.reset()
        renderState.resetForNewStream(
            track: track,
            startSeconds: startSeconds,
            sampleRate: sampleRate,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1,
            mediaSpeedRate: mediaSpeedRate
        )
        if renderedOutputFrames > 0 {
            let zeros = [Float](repeating: 0, count: renderedOutputFrames)
            zeros.withUnsafeBufferPointer { ptr in
                _ = ringBuffer.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: renderedOutputFrames)
            }
            var outL = [Float](repeating: 0, count: renderedOutputFrames)
            var outR = [Float](repeating: 0, count: renderedOutputFrames)
            outL.withUnsafeMutableBytes { lBytes in
                outR.withUnsafeMutableBytes { rBytes in
                    let abl = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(abl.unsafeMutablePointer) }
                    abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(renderedOutputFrames * MemoryLayout<Float>.size), mData: lBytes.baseAddress)
                    abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(renderedOutputFrames * MemoryLayout<Float>.size), mData: rBytes.baseAddress)
                    renderState.render(into: abl.unsafeMutablePointer, frameCount: renderedOutputFrames)
                }
            }
        }
    }

    /// Actual inline reason when Audio Units are bypassed on the current protected output path (C1).
    public var audioUnitsBypassReason: String? {
        protectedOutputDSPStatus.audioUnitsBypassReason
    }

    /// Optional summary of the active Auto-EQ routing decision shown inside Signal Path (C2).
    @Published public var activeAutoEQRouteSummary: String? = nil {
        didSet {
            if activeAutoEQRouteSummary != oldValue && !isApplyingInternalEQUpdate {
                refreshBitPerfectAndSignalPath()
            }
        }
    }

    /// Atomically applies Auto-EQ routing (preset, enabled flag, protected bypass, and route summary)
    /// with at most one biquad rebuild and one signal-path refresh.
    public func applyAutoEQRouting(
        preset: EQPreset?,
        enabled: Bool,
        protectedBypass: Bool,
        summary: String?
    ) {
        isApplyingInternalEQUpdate = true
        if let preset {
            activeEQPresetName = preset.name
        }
        equalizer.apply(preset: preset, enabled: enabled)
        audioUnitHost.setProtectedOutputBypass(protectedBypass)
        if activeAutoEQRouteSummary != summary {
            activeAutoEQRouteSummary = summary
        }
        isApplyingInternalEQUpdate = false
        refreshBitPerfectAndSignalPath()
    }

    /// Live overload warning surfaced from the Audio Units chain (C1).
    @Published public var audioUnitOverloadWarning: String? = nil

    /// Deterministic test helpers to exercise isolated Exclusive / DoP / playback-status transitions without hardware Hog Mode.
    public func configureProtectedOutputForTesting(
        device: AudioDeviceInfo?,
        bitPerfectEnabled: Bool,
        isExclusiveModeActive: Bool,
        isDoPActive: Bool
    ) {
        if let device {
            self.activeOutputDevice = device
            self.activeOutputDeviceUID = device.uid
            var settings = perDeviceSettings[device.uid] ?? PerDeviceAudioSettings(deviceUID: device.uid)
            settings.bitPerfectEnabled = bitPerfectEnabled
            settings.exclusiveModeEnabled = isExclusiveModeActive
            settings.dsdOverPCM = isDoPActive
            perDeviceSettings[device.uid] = settings
        }
        self.isExclusiveModeActive = isExclusiveModeActive
        self.isDoPActive = isDoPActive
        refreshBitPerfectAndSignalPath()
    }

    public func setExclusiveModeForTesting(_ active: Bool) {
        if let dev = activeOutputDevice {
            var settings = perDeviceSettings[dev.uid] ?? PerDeviceAudioSettings(deviceUID: dev.uid)
            settings.exclusiveModeEnabled = active
            perDeviceSettings[dev.uid] = settings
        }
        self.isExclusiveModeActive = active
        refreshBitPerfectAndSignalPath()
    }

    public func setDoPActiveForTesting(_ active: Bool) {
        if let dev = activeOutputDevice {
            var settings = perDeviceSettings[dev.uid] ?? PerDeviceAudioSettings(deviceUID: dev.uid)
            settings.dsdOverPCM = active
            perDeviceSettings[dev.uid] = settings
        }
        self.isDoPActive = active
        refreshBitPerfectAndSignalPath()
    }

    public func setStatusForTesting(_ newStatus: PlaybackStatus) {
        self.status = newStatus
        refreshBitPerfectAndSignalPath()
    }

    /// Stands in for the device output, so that tests can listen to what reaches it.
    internal func setOutputForTesting(engine: AVAudioEngine, node: AVAudioSourceNode) {
        avEngine = engine
        sourceNode = node
    }

    /// Tests: render into memory at this rate (0: the rate of each song) and never open a device.
    internal var offlineOutputRateForTesting: Double?

    /// Tests: what the device would play next. `nil` while the output is not running.
    internal func renderOfflineForTesting(frameCount: Int) -> AVAudioPCMBuffer? {
        guard offlineOutputRateForTesting != nil,
              let engine = [avEngine, fadingOutput?.engine].compactMap({ $0 }).first(where: \.isRunning),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frameCount)
              ),
              (try? engine.renderOffline(AVAudioFrameCount(frameCount), to: buffer)) == .success else { return nil }
        return buffer
    }

    internal func setCurrentTrackForTesting(_ track: Track?, durationSeconds: Double) {
        self.currentTrack = track
        self.durationSeconds = durationSeconds
    }

    /// Forces a live signal-path and protected-output refresh after Audio Unit chain edits.
    public func refreshSignalPathForAudioUnits() {
        refreshBitPerfectAndSignalPath()
    }

    public func refreshSignalPathForDSPLab() {
        refreshBitPerfectAndSignalPath()
    }

    /// Two to three seconds are already buffered, at the old speed or as repeats of a loop that is gone. They are read again
    /// from the place that is heard now, once a slider has rested for a moment.
    private func readBufferedMusicAgain() {
        readAgainTask?.cancel()
        guard status == .playing || status == .paused, !isProtectedOutputBypassingDSP, !isDoPActive,
              !practiceController.session.active else { return }
        let generation = playbackGeneration
        readAgainTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            // After another song or a jump the reader began anew and knows the speed already.
            guard let self, !Task.isCancelled, self.playbackGeneration == generation,
                  self.status == .playing || self.status == .paused else { return }
            try? await self.seek(to: self.positionForRestart)
        }
    }

    private func syncLiveSpeedConfig() {
        let bypassed = isProtectedOutputBypassingDSP
        if protectionReturnsOnResume {
            let settings = activeOutputDevice.flatMap { perDeviceSettings[$0.uid] }
            if settings?.exclusiveModeEnabled != true || settings?.bitPerfectEnabled != true {
                // Switched off in pause. What was read for the untouched output is read again for the ordinary one.
                protectionReturnsOnResume = false
                readBufferedMusicAgain()
            }
        }
        let readerBypassed = isReadingForProtectedOutput
        liveSpeedConfig.update(rate: playbackSpeedRate, preservePitch: preservePitchOnSpeedChange, bypassed: readerBypassed)
        livePracticeBox.setBypassed(readerBypassed)
        if bypassed {
            effectivePracticeRatios = DriveRatios(
                coupledResampleRatio: 1.0,
                stretchRatio: 1.0,
                effectiveMediaRate: 1.0,
                appliedPitchCents: 0.0,
                isUnity: true
            )
            benchProbe.armDifference(false)
        } else if let ratios = try? RehearsalMath.ratios(for: practiceController.drive) {
            effectivePracticeRatios = ratios
        }
        audioUnitHost.setProtectedOutputBypass(bypassed)
        equalizer.setProtectedOutputBypass(bypassed)
        nightContourDSP.setProtectedOutputBypass(bypassed)
        convolutionEngine.setProtectedOutputBypass(bypassed)
        stereoMatrixDSP.setProtectedOutputBypass(bypassed)
        crossfeed.setProtectedOutputBypass(bypassed)
        // Like the volume slider, the trim protects ears, so only DoP (which cannot be scaled) goes without it.
        renderState.setFineDigitalTrimDb(isDoPActive ? 0.0 : fineDigitalTrimDb)
        if lastSyncedProtectedOutputBypass != bypassed {
            lastSyncedProtectedOutputBypass = bypassed
            recomputeCurrentReplayGain()
        }
        feederLock.lock()
        activeFeeder?.setProtectedOutputBypass(readerBypassed)
        feederLock.unlock()
    }

    /// Starts a smooth RT-thread fade-out without mutating user `volume` (avoids Night Contour boost during fade).
    public func startSmoothFadeOut(durationSeconds: Double) {
        let ms = max(50.0, min(30_000.0, durationSeconds * 1000.0))
        renderState.startFade(to: 0.0, durationMs: ms, actionOnComplete: .none)
    }

    /// Smoothly restores the fade envelope back to unity if a fade-out is cancelled.
    public func cancelSmoothFadeOut() {
        renderState.startFade(to: 1.0, durationMs: 60.0, actionOnComplete: .none)
    }

    @Published public var pauseFadeMilliseconds: Double = 35.0
    @Published public var isSequentialAlbumPlayback: Bool = true {
        didSet {
            liveReplayGainConfig.update(
                settings: replayGainSettings,
                isSequentialAlbumPlayback: isSequentialAlbumPlayback
            )
            recomputeCurrentReplayGain()
            refreshBitPerfectAndSignalPath()
        }
    }

    @Published public var crossfeedPreset: CrossfeedPreset = .off {
        didSet {
            crossfeed.preset = crossfeedPreset
            refreshBitPerfectAndSignalPath()
        }
    }

    // MARK: - Public DSP & Device Subsystems
    public let equalizer: EqualizerDSP
    public let nightContourDSP: NightContourDSP
    public let convolutionEngine: ConvolutionEngine
    public let stereoMatrixDSP: StereoMatrixDSP
    public let crossfeed: CrossfeedDSP
    public let replayGainProcessor: ReplayGainProcessor
    public let clippingDetector: ClippingDetector
    public let audioUnitHost: AudioUnitChainHost
    public let deviceManager: CoreAudioDeviceManager

    // MARK: - Event Callbacks
    public var onTrackFinished: ((Track) -> Void)?
    public var onTrackChanged: ((Track?) -> Void)?
    public var onPositionUpdated: ((Double, Double) -> Void)?
    public var onPlaybackStateChanged: ((PlaybackStatus) -> Void)?
    public var onSignalPathChanged: ((SignalPathInfo) -> Void)?
    public var onSleepTimerExpired: (() -> Void)?
    /// Playback stopped because of an error.
    public var onPlaybackError: ((Track?, Error) -> Void)?
    /// The song could not go on at `seconds` on a new output, or after the output had been away. Playback has stopped.
    public var onRestartFailed: (@MainActor (_ track: Track, _ seconds: Double, Error) -> Void)?
    /// A song could not be read to its end. What came before the damage still plays, then `onTrackFinished` follows.
    public var onReadError: ((Track?, Error) -> Void)?
    /// Invoked on the main actor when an isolated private preview (EarMatch sweep or Bench excerpt) finishes naturally at EOF.
    public var onPrivatePreviewCompleted: (() -> Void)?

    // Multi-subscriber AsyncStream continuations
    private var stateContinuations: [UUID: AsyncStream<PlaybackStatus>.Continuation] = [:]
    private var positionContinuations: [UUID: AsyncStream<(Double, Double)>.Continuation] = [:]
    private var trackContinuations: [UUID: AsyncStream<Track?>.Continuation] = [:]
    private var signalPathContinuations: [UUID: AsyncStream<SignalPathInfo>.Continuation] = [:]

    // MARK: - Internal Audio Graph & Reader Thread
    private var avEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var avEngineConfigObserver: NSObjectProtocol?
    private var halOutputStream: AudioHALOutputStream?

    /// The output of a stopped song during its last few milliseconds. It keeps playing what is in the ring buffer while
    /// it fades, so anything that reuses the render state has to close it first.
    private struct FadingOutput {
        let id = UUID()
        let hal: AudioHALOutputStream?
        let engine: AVAudioEngine?
        let node: AVAudioSourceNode?
        let startedAt = DispatchTime.now()

        var isRunning: Bool { hal?.isRunning == true || engine?.isRunning == true }

        func close() {
            hal?.close()
            engine?.stop()
            if let node { engine?.detach(node) }
        }
    }
    private var fadingOutput: FadingOutput?
    private static let stopFadeMilliseconds = 8.0
    private var directHALRejectedForCurrentTrack: Bool = false
    private var ringBuffer: StereoPCMRingBuffer
    internal let renderState: AudioRenderState
    /// Read-only real-time-safe audio telemetry tap for Theater Mode Spectrum/VU and Dock Mini-Spectrum.
    public var telemetryTap: AudioTelemetryTap { renderState.telemetryTap }
    /// Wait-free Wave M linked time/frequency/crossfeed bench probe and private preview engine.
    public let benchProbe: BenchProbeEngine
    /// Wave M Rehearsal practice drive and pass-ramp coordinator.
    public let practiceController = PracticeRampController()
    private let liveReplayGainConfig = LiveReplayGainSettingsBox()
    private let liveSpeedConfig = LivePlaybackSpeedConfigBox()
    private var readAgainTask: Task<Void, Never>?
    private let livePracticeBox = LivePracticeSessionBox()
    private var isPrivateOnlyAVEngineRunning: Bool = false
    private var didTemporarilyResumeMainOutputForPrivateReplay: Bool = false

    /// Monotonic generation counter incremented at the start of `play`, `stop`, and `seek`
    /// to drop stale async continuations, reader events, and render callbacks.
    internal private(set) var playbackGeneration: UInt64 = 0

    /// Replaced when a read never comes back from a drive that is gone, see `waitForReaderQueueDrainAsync`.
    internal private(set) var readerQueue = AudioPlaybackEngine.makeReaderQueue()
    private static func makeReaderQueue() -> DispatchQueue {
        DispatchQueue(label: "audio.sonokeep.audio.reader", qos: .userInteractive)
    }
    private var activeReaderSession: ReaderSession?
    private let feederLock = NSLock()
    private var activeFeeder: GaplessStreamFeeder?
    private var activeDecoderFormat: DecodedAudioFormat?
    private var currentReplayGain: ReplayGainComputation = .unity
    /// What ReplayGain changes in the sound right now, in dB. 0 while it is bypassed.
    public var audibleReplayGainDb: Double {
        (isProtectedOutputBypassingDSP || isPrivateABXAuditionActive) ? 0 : currentReplayGain.appliedGainDb
    }

    private var perDeviceSettings: [String: PerDeviceAudioSettings] = [:]
    private var customHeadphoneProfiles: [String: HeadphoneProfile] = [:]
    private var globalHeadphoneProfileID: String?
    private var globalCrossfeedPreset: CrossfeedPreset = .off
    private var isApplyingInternalEQUpdate: Bool = false
    private var lastSyncedProtectedOutputBypass: Bool = false

    private struct CachedHardwareProbe: Equatable {
        let deviceID: AudioDeviceID
        let expectedRate: Double
        let state: AudioHALVerifiedHardwareState
        let verifiedRate: Double?
    }
    private var cachedHardwareProbe: CachedHardwareProbe?
    private var hardwareProbeTask: Task<Void, Never>?
    private var hardwareProbeGeneration: UInt64 = 0

    // UID-based active device tracking & system-default following
    private var activeOutputDeviceUID: String?
    private var pinnedOutputDeviceUID: String?
    /// The Mac's default output at the moment this app took exclusive access to it. macOS names another default while the
    /// access is held, so this one is kept until macOS or the user changes the default afterwards.
    private var exclusiveDefaultDeviceUID: String?
    /// The output picked in SonoKeep, or `nil` while playback follows the Mac's default output.
    public var chosenOutputDeviceUID: String? {
        pinnedOutputDeviceUID == activeOutputDeviceUID ? pinnedOutputDeviceUID : nil
    }
    #if os(macOS)
    private let systemOutputLevelMonitor = SystemOutputLevelMonitor()
    #endif

    private func watchSystemOutputLevel() {
        #if os(macOS)
        let deviceID = activeOutputDevice?.deviceID
        systemOutputLevelMonitor.watch(deviceID) { [weak self] silence, level in
            Task { @MainActor [weak self] in
                guard let self, self.setsSystemVolume, self.activeOutputDevice?.deviceID == deviceID else { return }
                if self.systemOutputVolume.level != level { self.systemOutputVolume.level = level }
                if self.systemOutputSilence != silence { self.systemOutputSilence = silence }
            }
        }
        #endif
    }

    /// Takes the macOS mute off the current output, or lifts its volume from zero.
    public func unmuteSystemOutput() {
        #if os(macOS)
        guard let deviceID = activeOutputDevice?.deviceID else { return }
        systemOutputLevelMonitor.makeAudible(deviceID)
        #endif
    }

    /// Off in tests, which must not turn the volume of the Mac they run on.
    var setsSystemVolume = true

    /// Sets the volume of the Mac for the current output. The slider follows at once, and not only when macOS has answered.
    public func setSystemOutputVolume(_ level: Float) {
        #if os(macOS)
        guard systemOutputVolume.level != nil else { return }
        let level = min(1, max(0, level))
        systemOutputVolume.level = level
        guard setsSystemVolume, let deviceID = activeOutputDevice?.deviceID else { return }
        systemOutputLevelMonitor.setLevel(level, of: deviceID)
        #endif
    }

    /// Lets the Mac's volume do what the app's own one did, equally loud: first the Mac is turned down, then the app up.
    public func handVolumeToSystem() async {
        #if os(macOS)
        guard setsSystemVolume, let deviceID = activeOutputDevice?.deviceID else { return }
        let gain = Self.perceptualVolumeToLinear(volume)
        await withCheckedContinuation { done in
            systemOutputLevelMonitor.lower(deviceID, byGain: gain) { done.resume() }
        }
        #endif
    }
    private var needsOutputRebuildOnResume: Bool = false

    private var currentOutputSampleRate: Double = 44_100.0
    private var currentOutputLatencySeconds: Double = 0.0
    private var activeEQPresetName: String = String(localized: "Flat")
    private var isCurrentlyCrossfading: Bool = false
    private var isABLoopSeeking: Bool = false

    private var positionTimer: Timer?
    private var renderEventTimer: Timer?
    private var sleepCountdownTimer: Timer?
    var sleepFadeTriggered: Bool = false {
        didSet { if sleepFadeTriggered != oldValue { refreshBitPerfectAndSignalPath() } }
    }
    /// The sleep timer has stopped the music, so nothing may follow the last song.
    public private(set) var didStopForSleepTimer = false
    private var isDoPSleepStopPending: Bool = false

    /// The request a `.loading` engine is working on. Pause, seek and device changes arriving meanwhile act on this,
    /// never on `currentTrack`, which still names the previous track.
    private struct LoadingRequest {
        let track: Track
        let startSeconds: Double
        let isPrivateAudition: Bool
    }
    private var loadingRequest: LoadingRequest?
    private var pendingLoadSeekSeconds: Double?
    internal private(set) var isPauseRequestedWhileLoading: Bool = false
    private var lastExternalRateRestart: Date?
    private var externalRateRestartTask: Task<Void, Never>?
    /// End of stream reached while paused with the last samples still in the output latency window.
    private var pendingStreamCompletion: (track: Track?, generation: UInt64)?
    private var feederControlQueue = AudioPlaybackEngine.makeFeederControlQueue()
    private static func makeFeederControlQueue() -> DispatchQueue {
        DispatchQueue(label: "audio.sonokeep.audio.feeder-control", qos: .userInitiated)
    }
    #if os(macOS)
    private var wakeObserver: NSObjectProtocol?
    #endif

    public init(deviceManager: CoreAudioDeviceManager = CoreAudioDeviceManager()) {
        let defaultDev = deviceManager.defaultOutputDevice()
        let initialRate = max(8000.0, defaultDev?.nominalSampleRate ?? 44_100.0)
        self.deviceManager = deviceManager
        self.equalizer = EqualizerDSP(sampleRate: initialRate)
        self.nightContourDSP = NightContourDSP(sampleRate: initialRate)
        self.convolutionEngine = ConvolutionEngine(sampleRate: initialRate)
        self.stereoMatrixDSP = StereoMatrixDSP()
        self.crossfeed = CrossfeedDSP(preset: .off, sampleRate: initialRate)
        self.replayGainProcessor = ReplayGainProcessor(sampleRate: initialRate)
        self.clippingDetector = ClippingDetector()
        self.audioUnitHost = AudioUnitChainHost()
        self.ringBuffer = StereoPCMRingBuffer(
            capacityPowerOfTwo: StereoPCMRingBuffer.recommendedCapacityFrames(forSampleRate: initialRate)
        )
        self.renderState = AudioRenderState(
            ringBuffer: ringBuffer,
            equalizer: equalizer,
            nightContour: nightContourDSP,
            convolution: convolutionEngine,
            stereoMatrix: stereoMatrixDSP,
            crossfeed: crossfeed,
            replayGainProcessor: replayGainProcessor,
            clippingDetector: clippingDetector
        )
        self.benchProbe = BenchProbeEngine(
            slabs: renderState.probeSlabs,
            replay: renderState.privatePCMSource
        )
        self.activeOutputDevice = defaultDev
        self.activeOutputDeviceUID = defaultDev?.uid
        self.pinnedOutputDeviceUID = nil
        self.currentOutputSampleRate = initialRate
        self.liveReplayGainConfig.update(
            settings: replayGainSettings,
            isSequentialAlbumPlayback: isSequentialAlbumPlayback
        )

        self.benchProbe.outputRate = { [weak self] in
            self?.currentOutputSampleRate
        }
        self.benchProbe.isProtectedOutput = { [weak self] in
            self?.isProtectedOutputBypassingDSP ?? false
        }
        self.benchProbe.ensurePrivateOutputRunning = { [weak self] rate in
            try self?.ensurePrivateReplayOutputRunning(sampleRate: rate)
        }
        self.benchProbe.onPrivateOutputStopped = { [weak self] in
            self?.cleanupPrivateReplayOutputIfIdle()
        }

        wireEqualizerNotifications()
        wireRenderCallbacks()
        wireDeviceHotPlug()
        wireSystemWake()
        // Property observers do not run during init.
        watchSystemOutputLevel()
    }

    deinit {
        #if os(macOS)
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        #endif
        activeReaderSession?.cancel()
        positionTimer?.invalidate()
        renderEventTimer?.invalidate()
        sleepCountdownTimer?.invalidate()
        if let obs = avEngineConfigObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        halOutputStream?.close()
        avEngine?.stop()
        fadingOutput?.close()
        deviceManager.stopMonitoringNominalSampleRate()
        deviceManager.stopMonitoringDeviceAlive()
        deviceManager.releaseAllHogModes()
    }

    /// Strict DoP v1.1 eligibility gate: requires DSD source, stereo (`channels <= 2`),
    /// `dsdOverPCM`, `bitPerfectEnabled`, `exclusiveModeEnabled == true`, and a Hog-Mode-capable device.
    internal static func canRequestDoP(
        track: Track,
        device: AudioDeviceInfo?,
        deviceSettings: PerDeviceAudioSettings?
    ) -> Bool {
        guard track.format.isDSD else { return false }
        guard track.channels <= 2 else { return false }
        guard let settings = deviceSettings,
              settings.dsdOverPCM,
              settings.bitPerfectEnabled,
              settings.exclusiveModeEnabled else {
            return false
        }
        guard let dev = device, dev.supportsHogMode else {
            return false
        }
        return true
    }

    // MARK: - AsyncStream Subscriptions

    public func playbackStateStream() -> AsyncStream<PlaybackStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            stateContinuations[id] = continuation
            continuation.yield(status)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.stateContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func positionStream() -> AsyncStream<(Double, Double)> {
        let id = UUID()
        return AsyncStream { continuation in
            positionContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.positionContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func trackChangedStream() -> AsyncStream<Track?> {
        let id = UUID()
        return AsyncStream { continuation in
            trackContinuations[id] = continuation
            continuation.yield(currentTrack)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.trackContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func signalPathStream() -> AsyncStream<SignalPathInfo> {
        let id = UUID()
        return AsyncStream { continuation in
            signalPathContinuations[id] = continuation
            continuation.yield(signalPath)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.signalPathContinuations.removeValue(forKey: id) }
            }
        }
    }

    // MARK: - Preferences, AutoEQ & Device Configuration

    /// Registers a custom/imported AutoEQ headphone profile for resolution by ID.
    public func registerHeadphoneProfile(_ profile: HeadphoneProfile) {
        customHeadphoneProfiles[profile.id] = profile
        HeadphoneProfile.registerCustom(profile)
    }

    /// Registers multiple custom/imported AutoEQ headphone profiles for resolution by ID.
    public func registerHeadphoneProfiles(_ profiles: [HeadphoneProfile]) {
        for profile in profiles {
            customHeadphoneProfiles[profile.id] = profile
        }
        HeadphoneProfile.registerCustom(profiles)
    }

    /// Resolves a headphone profile by ID across custom/imported AutoEQ profiles and built-ins.
    public func resolveHeadphoneProfile(id: String) -> HeadphoneProfile? {
        if let local = customHeadphoneProfiles[id] {
            return local
        }
        if let current = equalizer.headphoneProfile, current.id == id {
            customHeadphoneProfiles[id] = current
            return current
        }
        if let resolved = HeadphoneProfile.resolve(id: id, customProfiles: customHeadphoneProfiles) {
            customHeadphoneProfiles[id] = resolved
            return resolved
        }
        return nil
    }

    public func applyPreferences(_ preferences: AppPreferences, applyEQ: Bool = true) {
        if crossfadeSeconds != preferences.crossfadeSeconds {
            crossfadeSeconds = preferences.crossfadeSeconds
        }
        if pauseFadeMilliseconds != preferences.pauseFadeMilliseconds {
            pauseFadeMilliseconds = preferences.pauseFadeMilliseconds
        }
        if pauseOnOutputDeviceDisconnect != preferences.pauseOnOutputDeviceDisconnect {
            pauseOnOutputDeviceDisconnect = preferences.pauseOnOutputDeviceDisconnect
        }
        if replayGainSettings != preferences.replayGain {
            replayGainSettings = preferences.replayGain
        }
        perDeviceSettings = preferences.perDeviceAudioSettings
        globalHeadphoneProfileID = preferences.activeHeadphoneProfileID
        globalCrossfeedPreset = preferences.crossfeedPreset

        isApplyingInternalEQUpdate = true
        if applyEQ && !isProtectedOutputBypassingDSP {
            let preset = EQPreset.builtIn(id: preferences.selectedEQPresetID)
            if let preset {
                activeEQPresetName = preset.name
            }
            equalizer.apply(preset: preset, enabled: preferences.eqEnabled)
        }
        applyEffectiveDeviceAudioOverrides(forUID: activeOutputDevice?.uid)
        isApplyingInternalEQUpdate = false

        refreshBitPerfectAndSignalPath()
    }

    private func applyEffectiveDeviceAudioOverrides(forUID uid: String?) {
        let activeDevSettings = uid.flatMap { perDeviceSettings[$0] }
        let hpID = activeDevSettings.map { $0.resolvedHeadphoneProfileID(global: globalHeadphoneProfileID) }
            ?? globalHeadphoneProfileID
        let desiredHP = hpID.flatMap { resolveHeadphoneProfile(id: $0) }
        if equalizer.headphoneProfile != desiredHP {
            equalizer.headphoneProfile = desiredHP
        }
        let desiredCrossfeed = activeDevSettings?.resolvedCrossfeedPreset(global: globalCrossfeedPreset)
            ?? globalCrossfeedPreset
        if crossfeedPreset != desiredCrossfeed {
            crossfeedPreset = desiredCrossfeed
        }
    }

    private func takeSettings(ofOutput uid: String?) {
        isApplyingInternalEQUpdate = true
        applyEffectiveDeviceAudioOverrides(forUID: uid)
        isApplyingInternalEQUpdate = false
    }

    private func syncDSPSampleRates(to rate: Double) {
        let clamped = max(8000.0, rate)
        isApplyingInternalEQUpdate = true
        equalizer.sampleRate = clamped
        isApplyingInternalEQUpdate = false
        nightContourDSP.setSampleRate(clamped)
        nightContourDSP.configure(nightContourSettings)
        crossfeed.sampleRate = clamped
        recomputeCurrentReplayGain()
        let conv = convolutionEngine
        Task.detached(priority: .utility) {
            conv.updateSampleRate(clamped)
        }
    }

    public func updateDeviceSettings(_ settings: PerDeviceAudioSettings) {
        let previous = perDeviceSettings[settings.deviceUID]
        perDeviceSettings[settings.deviceUID] = settings
        if activeOutputDevice?.uid == settings.deviceUID {
            isApplyingInternalEQUpdate = true
            applyEffectiveDeviceAudioOverrides(forUID: settings.deviceUID)
            isApplyingInternalEQUpdate = false

            let hardwareModeChanged =
                (previous?.exclusiveModeEnabled ?? false) != settings.exclusiveModeEnabled
                || (previous?.bitPerfectEnabled ?? false) != settings.bitPerfectEnabled
                || (previous?.dsdOverPCM ?? false) != settings.dsdOverPCM

            if hardwareModeChanged, status == .playing, let track = currentTrack {
                let resumeAt = liveCurrentTimeSeconds
                if !settings.exclusiveModeEnabled && isExclusiveModeActive {
                    deviceManager.releaseAllHogModes()
                    isExclusiveModeActive = false
                    exclusiveDefaultDeviceUID = nil
                }
                directHALRejectedForCurrentTrack = false
                invalidateHardwareProbeCache()
                refreshBitPerfectAndSignalPath()
                let isPrivate = isPrivateABXAuditionActive
                Task { @MainActor [weak self] in
                    guard let self, self.currentTrack?.id == track.id, self.status == .playing else { return }
                    do {
                        try await self.playInternal(track: track, startAt: resumeAt, isPrivateAudition: isPrivate, keepsNext: true)
                    } catch {
                        self.refreshBitPerfectAndSignalPath()
                        if !isPrivate { self.onRestartFailed?(track, resumeAt, error) }
                    }
                }
                return
            }
            if hardwareModeChanged, status == .paused {
                // Resume would go on as before: DoP that was switched off because the DAC only makes noise of it, for one.
                teardownOutputStreamsOnly(releaseHog: true)
                needsOutputRebuildOnResume = true
                invalidateHardwareProbeCache()
            }

            if !settings.exclusiveModeEnabled && isExclusiveModeActive {
                deviceManager.releaseAllHogModes()
                isExclusiveModeActive = false
                exclusiveDefaultDeviceUID = nil
            }
            refreshBitPerfectAndSignalPath()
        }
    }

    public func selectOutputDevice(uid: String, settings: PerDeviceAudioSettings? = nil) throws {
        guard let target = deviceManager.device(forUID: uid) else {
            throw SonoKeepError.audioEngineError(String(localized: "This audio device isn’t connected any more."))
        }
        exclusiveDefaultDeviceUID = nil
        if let settings {
            perDeviceSettings[uid] = settings
        }
        let wasPlaying = (status == .playing)
        let wasPaused = (status == .paused)
        let interruptedLoad = (status == .loading) ? loadingRequest : nil
        let savedTrack = currentTrack
        let savedPos = positionForRestart
        let deviceChanged = (activeOutputDeviceUID != target.uid || activeOutputDevice?.deviceID != target.deviceID)

        if deviceChanged {
            benchProbe.stopListening()
            deviceManager.releaseAllHogModes()
            isExclusiveModeActive = false
            invalidateHardwareProbeCache()
        }

        pinnedOutputDeviceUID = target.uid
        activeOutputDeviceUID = target.uid
        activeOutputDevice = target
        currentOutputSampleRate = max(8000.0, target.nominalSampleRate)
        directHALRejectedForCurrentTrack = false
        deviceManager.monitorDeviceAlive(deviceID: target.deviceID)
        if deviceChanged {
            syncDSPSampleRates(to: currentOutputSampleRate)
        }

        isApplyingInternalEQUpdate = true
        applyEffectiveDeviceAudioOverrides(forUID: uid)
        isApplyingInternalEQUpdate = false

        if wasPlaying, let track = savedTrack {
            restartPlayback(track: track, at: savedPos)
        } else if let interruptedLoad {
            restartInterruptedLoad(interruptedLoad)
        } else if wasPaused, deviceChanged {
            // Tear down output bound to the old device so resume() cleanly opens on the newly selected device
            teardownOutputStreamsOnly(releaseHog: true)
            needsOutputRebuildOnResume = true
            refreshBitPerfectAndSignalPath()
        } else {
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Reopens `track` on the current output, keeping a private ABX audition private.
    private func restartPlayback(track: Track, at seconds: Double) {
        let isPrivate = isPrivateABXAuditionActive
        let before = status
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Unplugged, paused or another song chosen in the moment before this runs: then nothing may start here.
            if before == .playing, self.status == .paused, !self.needsOutputRebuildOnResume {
                self.teardownOutputStreamsOnly(releaseHog: true)
                self.needsOutputRebuildOnResume = true
            }
            guard self.status == before, before != .loading || self.playbackGeneration == generation else { return }
            do {
                try await self.playInternal(track: track, startAt: seconds, isPrivateAudition: isPrivate, keepsNext: true)
            } catch {
                self.stop()
                if !isPrivate { self.onRestartFailed?(track, seconds, error) }
            }
        }
    }

    /// The file of the playing song has another name or place now. What is open is read on, but on a new output the song is
    /// opened again.
    public func songFileDidMove(_ song: Track) {
        guard var playing = currentTrack, playing.id == song.id else { return }
        playing.filePath = song.filePath
        playing.cueSheetPath = song.cueSheetPath
        currentTrack = playing
    }

    /// Restarts a track that was still loading for an output that has since been replaced.
    private func restartInterruptedLoad(_ request: LoadingRequest) {
        let seconds = pendingLoadSeekSeconds ?? request.startSeconds
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            // Another song or Stop came first. A song that is opened now finds the new output by itself.
            guard let self, self.playbackGeneration == generation else { return }
            let shouldPause = self.status == .loading ? self.isPauseRequestedWhileLoading : self.status == .paused
            do {
                try await self.playInternal(
                    track: request.track,
                    startAt: seconds,
                    isPrivateAudition: request.isPrivateAudition,
                    pauseWhenReady: shouldPause,
                    keepsNext: true
                )
            } catch {
                self.stop()
                if !request.isPrivateAudition { self.onRestartFailed?(request.track, seconds, error) }
            }
        }
    }

    /// The output chosen before the app was quit is not connected now. Until it is back the Mac's own stands in for it, as
    /// after unplugging.
    public func waitForOutputDevice(uid: String) {
        guard pinnedOutputDeviceUID == nil else { return }
        pinnedOutputDeviceUID = uid
    }

    /// Unpins any user-selected device so playback automatically follows the macOS system default output.
    public func useSystemDefaultOutputDevice() {
        pinnedOutputDeviceUID = nil
        exclusiveDefaultDeviceUID = nil
        let def = deviceManager.defaultOutputDevice()
        applyResolvedOutputDeviceChange(def)
    }

    // MARK: - Playback Controls

    /// Opens and plays `track` starting at `seconds` with sample-rate matching, optional Exclusive/Hog Mode,
    /// DoP DSD routing, and click-free fade-in.
    public func play(track: Track, startAt seconds: Double = 0.0) async throws {
        isPrivateABXAuditionActive = false
        setABXGainTrimDb(0.0)
        try await playInternal(track: track, startAt: seconds, isPrivateAudition: false)
    }

    /// Plays a double-blind ABX audition track privately with exact dB loudness matching and zero
    /// `onTrackChanged` / `onTrackFinished` queue or play-history leaks.
    public func playABXAudition(track: Track, startAt seconds: Double = 0.0, gainTrimDb: Double = 0.0) async throws {
        isPrivateABXAuditionActive = true
        setABXGainTrimDb(gainTrimDb)
        try await playInternal(track: track, startAt: seconds, isPrivateAudition: true)
    }

    private func playInternal(
        track: Track,
        startAt seconds: Double,
        isPrivateAudition: Bool,
        pauseWhenReady: Bool = false,
        keepsNext: Bool = false
    ) async throws {
        benchProbe.stopListening()
        loadingRequest = LoadingRequest(track: track, startSeconds: seconds, isPrivateAudition: isPrivateAudition)
        pendingLoadSeekSeconds = nil
        isPauseRequestedWhileLoading = pauseWhenReady
        pendingStreamCompletion = nil
        clippingDetector.reset()
        clippingMetrics = .zero
        isPrivateOnlyAVEngineRunning = false
        didTemporarilyResumeMainOutputForPrivateReplay = false
        playbackGeneration &+= 1
        let generation = playbackGeneration
        // Music that is cut off in the middle of a wave clicks. Fade it out first, as pause and seek do.
        let fadesOutFirst = isSounding && !isDoPActive
        setStatus(.loading)
        needsOutputRebuildOnResume = false
        isDoPSleepStopPending = false
        didStopForSleepTimer = false
        if fadesOutFirst {
            renderState.startFade(to: 0.0, durationMs: 12.0, actionOnComplete: .none)
            await waitForFadeOut(generation: generation)
            guard generation == playbackGeneration else { return }
        } else if let fadingOutput {
            // Play right after Stop: the fade gets the same few milliseconds as above, counted from its start.
            let elapsed = DispatchTime.now().uptimeNanoseconds - fadingOutput.startedAt.uptimeNanoseconds
            if elapsed < 14_000_000 {
                try? await Task.sleep(nanoseconds: 14_000_000 - elapsed)
                guard generation == playbackGeneration else { return }
            }
            for _ in 0..<50 where self.fadingOutput?.id == fadingOutput.id && fadingOutput.isRunning && !renderState.isFadedOut {
                try? await Task.sleep(nanoseconds: 4_000_000)
                guard generation == playbackGeneration else { return }
            }
        }
        await stopReaderAndEngineAsync(releaseHog: false)
        guard generation == playbackGeneration else { return }

        do {
            let outputDev = resolveActiveOutputDevice()
            let isAnotherOutput = outputDev?.uid != activeOutputDeviceUID
            activeOutputDevice = outputDev
            activeOutputDeviceUID = outputDev?.uid
            // The chosen output is back, for example.
            if isAnotherOutput { takeSettings(ofOutput: outputDev?.uid) }
            deviceManager.restoreOriginalSampleRates(excluding: outputDev?.deviceID)
            let devSettings = outputDev.flatMap { perDeviceSettings[$0.uid] }
            let wantDoP = !isPrivateAudition && Self.canRequestDoP(track: track, device: outputDev, deviceSettings: devSettings)
            let tiSettings = transitionIntelligence
            let shouldCheckLeadingSilence = !isPrivateAudition
                && tiSettings.skipSilenceEnabled
                && !wantDoP
                && !isProtectedOutputBypassingDSP
                && seconds < 0.001
                && (track.cueSheetPath == nil || track.cueSheetPath?.isEmpty == true)
                && (track.durationSeconds <= 0 || track.durationSeconds >= 15.0)

            // Open decoder off the main thread, and off the few threads that everything awaited shares
            var (openedDecoder, effectiveStartSeconds): (any PCMStreamDecoder, Double) = try await Task.detached(priority: .userInitiated) {
                try await FileReading.run(toPlay: true) {
                    let dec = try AudioDecoderFactory.open(
                        track: track,
                        preferDoP: wantDoP,
                        decimationFactor: .factor16
                    )
                    var startPos = seconds
                    if shouldCheckLeadingSilence && !dec.format.isDoP {
                        if let env = try? TransitionIntelligence.analyzeEnvelope(
                            at: URL(fileURLWithPath: track.filePath),
                            silenceThresholdDb: tiSettings.silenceThresholdDb
                        ), env.leadingSilenceSeconds > 0.25 {
                            let trim = max(0.0, env.leadingSilenceSeconds - 0.15)
                            if trim > 0.05 && (dec.format.durationSeconds <= 0 || trim + 2.0 < dec.format.durationSeconds) {
                                startPos = trim
                            }
                        }
                    }
                    if startPos > 0.001 {
                        try dec.seek(toSeconds: startPos)
                    }
                    return (dec, startPos)
                }
            }.value

            guard generation == playbackGeneration else {
                closeDecoderOffMainActor(openedDecoder)
                return
            }

            var decFormat = openedDecoder.format

            // Hardware sample-rate switching (non-blocking async) & Exclusive/Hog Mode
            var targetOutputRate = outputDev?.nominalSampleRate ?? decFormat.sampleRate
            if let rate = offlineOutputRateForTesting, rate > 0 { targetOutputRate = rate }
            if let dev = outputDev {
                let shouldSwitchRate = devSettings?.autoSampleRateSwitching ?? true
                if shouldSwitchRate || decFormat.isDoP {
                    if let switched = try? await deviceManager.switchSampleRateAsync(
                        deviceID: dev.deviceID,
                        targetRate: decFormat.sampleRate,
                        maxRate: devSettings?.maxSampleRateHz
                    ) {
                        targetOutputRate = switched
                    }
                    guard generation == playbackGeneration else {
                        closeDecoderOffMainActor(openedDecoder)
                        return
                    }
                }
                if (devSettings?.exclusiveModeEnabled ?? false) && dev.supportsHogMode {
                    do {
                        try deviceManager.acquireHogMode(deviceID: dev.deviceID)
                        isExclusiveModeActive = true
                        if pinnedOutputDeviceUID == nil { exclusiveDefaultDeviceUID = dev.uid }
                    } catch {
                        isExclusiveModeActive = false
                    }
                } else {
                    deviceManager.releaseHogMode(deviceID: dev.deviceID)
                    isExclusiveModeActive = false
                }
            } else {
                isExclusiveModeActive = false
            }

            currentOutputSampleRate = max(8000.0, targetOutputRate)

            // Bulletproof DoP v1.1 verification:
            // Must have Exclusive/Hog Mode active, stereo (<= 2ch), valid device, and exact confirmed sample rate == dsdRate / 16 (zero resampling!)
            if decFormat.isDoP {
                let expectedDoPRate = decFormat.sourceDSDRate.map { Double($0) / 16.0 } ?? decFormat.sampleRate
                let exactRateConfirmed = abs(currentOutputSampleRate - expectedDoPRate) < 1.0
                let dopHardwareValid = (
                    outputDev != nil &&
                    isExclusiveModeActive &&
                    decFormat.channels <= 2 &&
                    exactRateConfirmed
                )
                if !dopHardwareValid {
                    closeDecoderOffMainActor(openedDecoder)
                    guard let pcmFallback = try await reopenDSDAsPCMDecimated(
                        track: track,
                        startAt: seconds,
                        generation: generation
                    ) else {
                        return
                    }
                    openedDecoder = pcmFallback
                    decFormat = openedDecoder.format

                    if let dev = outputDev, (devSettings?.autoSampleRateSwitching ?? true) {
                        if let switched = try? await deviceManager.switchSampleRateAsync(
                            deviceID: dev.deviceID,
                            targetRate: decFormat.sampleRate,
                            maxRate: devSettings?.maxSampleRateHz
                        ) {
                            currentOutputSampleRate = max(8000.0, switched)
                        }
                        guard generation == playbackGeneration else {
                            closeDecoderOffMainActor(openedDecoder)
                            return
                        }
                    }
                }
            }

            isDoPActive = decFormat.isDoP
            directHALRejectedForCurrentTrack = false

            // Only the output is new, not the song. The app announced what follows once and does not do it again.
            let queuedNext = keepsNext && (currentTrack?.id == track.id || nextTrack?.id != track.id) ? nextTrack : nil

            // Configure ring buffer, DSP, ReplayGain, feeder, and render state, then pre-fill
            try await configureAndStartPipeline(
                track: track,
                decoder: openedDecoder,
                startSeconds: effectiveStartSeconds,
                generation: generation
            )

            guard generation == playbackGeneration else { return }

            // It is only opened to wait at its place, so nothing of it may be heard yet.
            let startsSilent = isPauseRequestedWhileLoading
            if startsSilent { renderState.startFade(to: 0.0, durationMs: 0.0) }

            // Start hardware output stream
            if decFormat.isDoP {
                guard let devID = outputDev?.deviceID else {
                    throw SonoKeepError.audioEngineError(String(localized: "Direct HAL device required for DoP output"))
                }
                do {
                    try startDirectHALOutput(
                        sampleRate: currentOutputSampleRate,
                        deviceID: devID,
                        sourceBitDepth: decFormat.bitDepth,
                        isDoP: true
                    )
                    // Strictly refuse DoP unless verified physical format is signed-int >= 24-bit
                    guard halOutputStream?.verifiedHardwareState.supportsBitExact24BitOutput == true else {
                        halOutputStream?.close()
                        halOutputStream = nil
                        throw SonoKeepError.audioEngineError(String(localized: "Output device does not support verified 24-bit signed integer format for DoP"))
                    }
                    isDirectHALOutputActive = true
                } catch {
                    // NEVER fall back DoP to AVAudioEngine: reopen cleanly with .pcmDecimated instead!
                    await stopReaderAndEngineAsync(releaseHog: false)
                    guard generation == playbackGeneration else { return }
                    directHALRejectedForCurrentTrack = true
                    isDirectHALOutputActive = false
                    isDoPActive = false

                    guard let pcmFallback = try await reopenDSDAsPCMDecimated(
                        track: track,
                        startAt: seconds,
                        generation: generation
                    ) else {
                        return
                    }
                    decFormat = pcmFallback.format
                    if let dev = outputDev, (devSettings?.autoSampleRateSwitching ?? true) {
                        if let switched = try? await deviceManager.switchSampleRateAsync(
                            deviceID: dev.deviceID,
                            targetRate: decFormat.sampleRate,
                            maxRate: devSettings?.maxSampleRateHz
                        ) {
                            currentOutputSampleRate = max(8000.0, switched)
                        }
                        guard generation == playbackGeneration else {
                            closeDecoderOffMainActor(pcmFallback)
                            return
                        }
                    }

                    try await configureAndStartPipeline(
                        track: track,
                        decoder: pcmFallback,
                        startSeconds: seconds,
                        generation: generation
                    )
                    guard generation == playbackGeneration else { return }

                    try startAVAudioEngine(sampleRate: currentOutputSampleRate, deviceID: devID)
                }
            } else if shouldUseDirectHALOutput(device: outputDev, devSettings: devSettings),
                      let devID = outputDev?.deviceID {
                do {
                    try startDirectHALOutput(
                        sampleRate: currentOutputSampleRate,
                        deviceID: devID,
                        sourceBitDepth: decFormat.bitDepth,
                        isDoP: false
                    )
                    isDirectHALOutputActive = true
                } catch {
                    directHALRejectedForCurrentTrack = true
                    isDirectHALOutputActive = false
                    try startAVAudioEngine(sampleRate: currentOutputSampleRate, deviceID: devID)
                }
            } else {
                isDirectHALOutputActive = false
                try startAVAudioEngine(sampleRate: currentOutputSampleRate, deviceID: outputDev?.deviceID)
            }

            guard generation == playbackGeneration else { return }

            if let dev = outputDev {
                deviceManager.monitorDeviceAlive(deviceID: dev.deviceID)
                deviceManager.monitorNominalSampleRate(deviceID: dev.deviceID)
                currentOutputLatencySeconds = deviceManager.totalOutputLatencySeconds(
                    deviceID: dev.deviceID,
                    sampleRate: currentOutputSampleRate
                )
            } else {
                currentOutputLatencySeconds = 0.0
            }

            refreshBitPerfectAndSignalPath()
            loadingRequest = nil
            setStatus(.playing)
            if !isPrivateAudition {
                notifyTrackChanged(track)
            }
            startRenderEventTimer()
            startPositionTimer()

            if let queuedNext, nextTrack == nil { preloadNext(track: queuedNext) }

            let pendingSeek = pendingLoadSeekSeconds
            let shouldPause = isPauseRequestedWhileLoading
            pendingLoadSeekSeconds = nil
            isPauseRequestedWhileLoading = false
            if shouldPause {
                pause()
                currentTimeSeconds = max(0.0, effectiveStartSeconds)
            } else if startsSilent {
                renderState.startFade(to: 1.0, durationMs: min(25.0, pauseFadeMilliseconds))
            }
            if let pendingSeek { try? await seek(to: pendingSeek) }
        } catch {
            // Another song was chosen or the music was stopped meanwhile. A caller told of this error would stop that song.
            guard generation == playbackGeneration else { return }
            loadingRequest = nil
            pendingLoadSeekSeconds = nil
            isPauseRequestedWhileLoading = false
            stopReaderAndEngine(releaseHog: true)
            isDoPActive = false
            isCurrentlyCrossfading = false
            setStatus(.stopped)
            refreshBitPerfectAndSignalPath()
            throw error
        }
    }

    private func reopenDSDAsPCMDecimated(
        track: Track,
        startAt seconds: Double,
        generation: UInt64
    ) async throws -> (any PCMStreamDecoder)? {
        let pcmDecoder: any PCMStreamDecoder = try await Task.detached(priority: .userInitiated) {
            try await FileReading.run(toPlay: true) {
                let dec = try AudioDecoderFactory.open(
                    track: track,
                    preferDoP: false,
                    decimationFactor: .factor16
                )
                if seconds > 0.001 {
                    try dec.seek(toSeconds: seconds)
                }
                return dec
            }
        }.value

        guard generation == playbackGeneration else {
            pcmDecoder.close()
            return nil
        }
        return pcmDecoder
    }

    private func configureAndStartPipeline(
        track: Track,
        decoder: any PCMStreamDecoder,
        startSeconds seconds: Double,
        generation: UInt64
    ) async throws {
        let decFormat = decoder.format

        // Size ring buffer dynamically by sample rate (>= 2s capacity; prevents DSD128/384kHz underruns)
        ensureRingBufferCapacity(forSampleRate: currentOutputSampleRate)

        // Sync DSP sample rates without firing redundant signal path rebuilds
        isApplyingInternalEQUpdate = true
        equalizer.sampleRate = currentOutputSampleRate
        isApplyingInternalEQUpdate = false
        nightContourDSP.setSampleRate(currentOutputSampleRate)
        nightContourDSP.configure(nightContourSettings)
        convolutionEngine.updateSampleRate(currentOutputSampleRate)
        crossfeed.sampleRate = currentOutputSampleRate
        // A fresh start must not carry the reverb tail or filter memory of whatever played before.
        equalizer.reset()
        nightContourDSP.reset()
        convolutionEngine.reset()
        crossfeed.reset()

        // Configure ReplayGain (bypass during DoP, Bit-Perfect Exclusive Protected Output, and Double-Blind ABX loudness match)
        let bypassReplayGain = decFormat.isDoP || isProtectedOutputBypassingDSP || isPrivateABXAuditionActive
        let rg = ReplayGainProcessor.compute(
            track: track,
            settings: replayGainSettings,
            isSequentialAlbumPlayback: isSequentialAlbumPlayback,
            channels: decFormat.channels
        )
        currentReplayGain = rg
        replayGainProcessor.configure(
            computation: bypassReplayGain ? .unity : rg,
            preventClipping: !bypassReplayGain && replayGainSettings.preventClipping,
            sampleRate: currentOutputSampleRate,
            immediate: true
        )

        let isSwitchingTrack = (currentTrack?.id != track.id)
        if isSwitchingTrack {
            dropABLoop()
            disarmPracticeInternal(resetDrive: false)
        }

        let feeder = GaplessStreamFeeder(
            track: track,
            decoder: decoder,
            outputSampleRate: currentOutputSampleRate,
            crossfadeSeconds: crossfadeSeconds,
            skipCrossfadeOnConsecutiveAlbumTracks: skipCrossfadeOnConsecutiveAlbumTracks,
            protectedOutputBypass: isProtectedOutputBypassingDSP
        )
        let gainSettings = liveReplayGainConfig
        feeder.crossfadeScaleProvider = { current, next, channels in
            let (settings, isSequentialAlbum) = gainSettings.snapshot()
            return ReplayGainProcessor.crossfadeScale(
                from: current, to: next, settings: settings, isSequentialAlbumPlayback: isSequentialAlbum, channels: channels
            )
        }
        feeder.setAllowTransition(!stopAfterCurrent && sleepTimer.mode != .endOfTrack && !abLoop.isActive && armedPracticeLoop == nil)
        let activeLoopStart = armedPracticeLoop?.startSeconds ?? (abLoop.isActive ? abLoop.pointASeconds : nil)
        let activeLoopEnd = armedPracticeLoop?.endSeconds ?? (abLoop.isActive ? abLoop.pointBSeconds : nil)
        feeder.setLoopRange(startSeconds: activeLoopStart, endSeconds: activeLoopEnd)
        replaceActiveFeeder(feeder)

        activeDecoderFormat = decFormat
        currentTrack = track
        nextTrack = nil
        durationSeconds = decFormat.durationSeconds > 0 ? decFormat.durationSeconds : track.effectiveDurationSeconds
        currentTimeSeconds = max(0.0, seconds)
        isCurrentlyCrossfading = false

        // Preserve active countdown sleep fade across non-gapless track switches
        let preserveCountdownFade = (sleepTimer.mode == .countdown)
        if !preserveCountdownFade {
            sleepFadeTriggered = false
        }

        let initialMediaRate: Double = {
            if isProtectedOutputBypassingDSP || decFormat.isDoP { return 1.0 }
            if practiceController.session.active { return effectivePracticeRatios.effectiveMediaRate }
            return effectivePlaybackSpeedRate
        }()
        let isOutputRunning = (halOutputStream?.isRunning ?? false) || (avEngine?.isRunning ?? false)
        ringBuffer.reset()
        // After DSD the fine volume has to be back before the first sample, or the song would start too loud and glide down.
        renderState.setFineDigitalTrimDb(decFormat.isDoP ? 0.0 : fineDigitalTrimDb)
        renderState.resetForNewStream(
            track: track,
            startSeconds: max(0.0, seconds),
            sampleRate: currentOutputSampleRate,
            isDoP: decFormat.isDoP,
            // Unchanged output means unchanged from the first sample on, and a song that starts at its start cannot click.
            // A blind test fades every start: with an offset, only one of its two songs starts at 0:00.
            fadeInMs: isProtectedOutputBypassingDSP && seconds <= 0 && !isPrivateABXAuditionActive
                ? 0.0 : min(25.0, pauseFadeMilliseconds),
            startRingFrame: 0,
            generation: generation,
            preserveSleepFade: preserveCountdownFade,
            remainingSleepFadeSeconds: preserveCountdownFade ? sleepTimerRemainingSeconds : nil,
            mediaSpeedRate: initialMediaRate,
            outputIsRunning: isOutputRunning
        )
        renderState.setVolume(Self.perceptualVolumeToLinear(volume), muted: isMuted)
        benchProbe.reset(track: track.id, generation: generation)
        refreshBitPerfectAndSignalPath()

        // Start background decode producer & pre-fill initial audio frames
        startReaderLoop(feeder: feeder, generation: generation, sampleRate: currentOutputSampleRate, initialMediaSeconds: max(0.0, seconds))
        try await Task.sleep(nanoseconds: 15_000_000)
    }

    /// Preloads `track` on a background queue for 0-sample gapless transition or smart crossfade.
    /// Refuses gapless handoff when sample rate or DoP status differs so `play()` switches hardware cleanly.
    public func preloadNext(track: Track?) {
        // Never preload queue tracks into an active private ABX blind audition or armed practice loop.
        if isPrivateABXAuditionActive || armedPracticeLoop != nil {
            nextTrack = nil
            queueNextOnFeeder(currentActiveFeeder(), track: nil, decoder: nil)
            return
        }
        nextTrack = track
        guard let track else {
            queueNextOnFeeder(currentActiveFeeder(), track: nil, decoder: nil)
            return
        }

        let generation = playbackGeneration
        let devSettings = activeOutputDevice.flatMap { perDeviceSettings[$0.uid] }
        let activeDoP = isDoPActive
        let activeRate = activeDecoderFormat?.sampleRate ?? currentOutputSampleRate
        let preferDoP = activeDoP
            && isDirectHALOutputActive
            && isExclusiveModeActive
            && Self.canRequestDoP(track: track, device: activeOutputDevice, deviceSettings: devSettings)

        let capturedFeeder: GaplessStreamFeeder? = {
            feederLock.lock()
            defer { feederLock.unlock() }
            return activeFeeder
        }()

        guard let feeder = capturedFeeder else { return }

        let capturedCurrentTrack = currentTrack
        let tiSettings = transitionIntelligence
        let protectedBypass = isProtectedOutputBypassingDSP

        Task.detached(priority: .utility) { [weak self] in
            do {
                let (nextDec, finalPlan, finalStartFrame): (any PCMStreamDecoder, SweetFadePlan?, Int64) = try await FileReading.run {
                    let nextDec = try AudioDecoderFactory.open(
                        track: track,
                        preferDoP: preferDoP,
                        decimationFactor: .factor16
                    )
                    var computedPlan: SweetFadePlan? = nil
                    var nextStartFrame: Int64 = 0
                    if (tiSettings.sweetFadesEnabled || tiSettings.skipSilenceEnabled),
                       !nextDec.format.isDoP,
                       !protectedBypass,
                       let fromTrack = capturedCurrentTrack,
                       fromTrack.cueSheetPath == nil,
                       track.cueSheetPath == nil {
                        let fromEnv = try? TransitionIntelligence.analyzeEnvelope(
                            at: URL(fileURLWithPath: fromTrack.filePath),
                            silenceThresholdDb: tiSettings.silenceThresholdDb
                        )
                        let toEnv = try? TransitionIntelligence.analyzeEnvelope(
                            at: URL(fileURLWithPath: track.filePath),
                            silenceThresholdDb: tiSettings.silenceThresholdDb
                        )
                        let plan = TransitionIntelligence.planTransition(
                            fromTrack: fromTrack,
                            toTrack: track,
                            fromEnvelope: fromEnv,
                            toEnvelope: toEnv,
                            settings: tiSettings
                        )
                        computedPlan = plan
                        if plan.trimIncomingLeadingSeconds > 0.05,
                           (nextDec.format.durationSeconds <= 0 || plan.trimIncomingLeadingSeconds + 2.0 < nextDec.format.durationSeconds) {
                            let targetFrame = max(0, Int64(clamped: (plan.trimIncomingLeadingSeconds * max(1.0, nextDec.format.sampleRate)).rounded()))
                            if (try? nextDec.seek(toFrame: targetFrame)) != nil {
                                nextStartFrame = targetFrame
                            }
                        }
                    }
                    return (nextDec, computedPlan, nextStartFrame)
                }
                await MainActor.run { [weak self] in
                    guard let self,
                          self.playbackGeneration == generation,
                          self.nextTrack?.id == track.id,
                          self.currentActiveFeeder() === feeder else {
                        self?.closeDecoderOffMainActor(nextDec)
                        if self == nil { nextDec.close() }
                        return
                    }

                    // Refuse gapless handoff when sample rate or DoP mode differs from the active stream.
                    // PCM is resampled to the open output rate, so only DoP also has to match the device itself.
                    let rateDiffers = abs(nextDec.format.sampleRate - activeRate) >= 1.0
                        || (nextDec.format.isDoP && abs(nextDec.format.sampleRate - self.currentOutputSampleRate) >= 1.0)
                    let dopDiffers = nextDec.format.isDoP != self.isDoPActive
                    if rateDiffers || dopDiffers {
                        self.closeDecoderOffMainActor(nextDec)
                        self.queueNextOnFeeder(feeder, track: nil, decoder: nil)
                        return
                    }

                    // First whether the reader may go on into it: it works on its own thread and would not wait for the answer.
                    self.updateFeederTransitionAllowance()
                    self.queueNextOnFeeder(
                        feeder,
                        track: track,
                        decoder: nextDec,
                        sweetFadePlan: finalPlan,
                        startFrame: finalStartFrame
                    )
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.playbackGeneration == generation,
                          self.nextTrack?.id == track.id,
                          self.currentActiveFeeder() === feeder else {
                        return
                    }
                    self.queueNextOnFeeder(feeder, track: nil, decoder: nil)
                }
            }
        }
    }

    /// The feeder holds its lock during file reads, so a stalled drive must never be waited on from the main actor.
    private func queueNextOnFeeder(
        _ feeder: GaplessStreamFeeder?,
        track: Track?,
        decoder: (any PCMStreamDecoder)?,
        sweetFadePlan: SweetFadePlan? = nil,
        startFrame: Int64 = 0
    ) {
        guard let feeder else {
            if let decoder { closeDecoderOffMainActor(decoder) }
            return
        }
        feederControlQueue.async {
            feeder.setNext(track: track, decoder: decoder, sweetFadePlan: sweetFadePlan, startFrame: startFrame)
        }
    }

    /// Pauses playback with a smooth `pauseFadeMilliseconds` ramp and releases Exclusive/Hog Mode cleanly.
    public func pause() {
        if status == .loading {
            isPauseRequestedWhileLoading = true
            return
        }
        guard status == .playing else { return }
        // The clock is up to a quarter of a second behind. Resuming on another output would play that much again.
        let place = positionForRestart
        setStatus(.paused)
        stopPositionTimer()
        currentTimeSeconds = place
        notifyPositionUpdated(place, durationSeconds)
        renderState.startFade(to: 0.0, durationMs: pauseFadeMilliseconds, actionOnComplete: .pauseWhenSilent)
    }

    /// Resumes paused playback with a click-free ramp and re-acquires Exclusive/Hog Mode if enabled.
    public func resume() {
        if status == .loading {
            isPauseRequestedWhileLoading = false
            return
        }
        guard status == .paused, let track = currentTrack else { return }

        if let completion = pendingStreamCompletion {
            pendingStreamCompletion = nil
            if completion.generation == playbackGeneration {
                finishCompletedStream(finishedTrack: completion.track)
                return
            }
        }

        if needsOutputRebuildOnResume || (halOutputStream == nil && avEngine == nil) {
            needsOutputRebuildOnResume = false
            didTemporarilyResumeMainOutputForPrivateReplay = false
            restartPlayback(track: track, at: currentTimeSeconds)
            return
        }

        protectionReturnsOnResume = false
        if let dev = activeOutputDevice,
           (perDeviceSettings[dev.uid]?.exclusiveModeEnabled ?? false),
           dev.supportsHogMode {
            isExclusiveModeActive = (try? deviceManager.acquireHogMode(deviceID: dev.deviceID)) != nil
            if isExclusiveModeActive, pinnedOutputDeviceUID == nil { exclusiveDefaultDeviceUID = dev.uid }
        }

        // Never resume DoP if Exclusive/Hog Mode could not be re-acquired -> reopen cleanly via play().
        // While paused, anyone could change the device. Fewer than 24 bits or another rate would turn DoP into noise.
        if isDoPActive, !isExclusiveModeActive || !(halOutputStream?.deviceStillTakesDoP ?? false) {
            restartPlayback(track: track, at: currentTimeSeconds)
            return
        }

        if let hal = halOutputStream, !hal.isRunning {
            do {
                try hal.start()
            } catch {
                restartPlayback(track: track, at: currentTimeSeconds)
                return
            }
        } else if let engine = avEngine, !engine.isRunning {
            do {
                try engine.start()
            } catch {
                restartPlayback(track: track, at: currentTimeSeconds)
                return
            }
        }

        didTemporarilyResumeMainOutputForPrivateReplay = false
        renderState.startFade(to: 1.0, durationMs: min(30.0, pauseFadeMilliseconds), actionOnComplete: .none)
        setStatus(.playing)
        startRenderEventTimer()
        startPositionTimer()
        refreshBitPerfectAndSignalPath()
    }

    public func togglePlayPause() {
        switch status {
        case .playing: pause()
        case .paused: resume()
        case .loading: isPauseRequestedWhileLoading.toggle()
        case .stopped: break
        }
    }

    /// Stops playback, cancels background reader, and releases Exclusive/Hog Mode cleanly.
    ///
    /// The engine counts as stopped at once. The output itself fades for a few milliseconds and then closes, because
    /// music that is cut off in the middle of a wave clicks.
    public func stop() {
        stop(fadingOut: true)
    }

    /// Samples that have to reach the device as they are, exclusive or DoP, are never faded.
    private var canFadeOutOnStop: Bool {
        isSounding
            && !isDoPActive && !isExclusiveModeActive && !isProtectedOutputBypassingDSP
            && !renderState.privatePCMSource.isActive
    }

    /// Music is playing, or still fading out because Pause or another song was chosen a moment ago.
    private var isSounding: Bool {
        (status == .playing || !renderState.isFadedOut)
            && (halOutputStream?.isRunning == true || avEngine?.isRunning == true)
    }

    /// - Parameter fadingOut: `false` where the music has already ended, so that the next song does not wait.
    private func stop(fadingOut: Bool) {
        let fadesOut = fadingOut && canFadeOutOnStop
        // Stop a second time, before the output of the first has faded out and closed by itself: closing it now would click.
        let keepsFade = fadingOut && fadingOutput != nil && halOutputStream == nil && avEngine == nil
        playbackGeneration &+= 1
        let wasActive = (status != .stopped)
        loadingRequest = nil
        pendingLoadSeekSeconds = nil
        isPauseRequestedWhileLoading = false
        pendingStreamCompletion = nil
        needsOutputRebuildOnResume = false
        isDoPSleepStopPending = false
        isPrivateOnlyAVEngineRunning = false
        didTemporarilyResumeMainOutputForPrivateReplay = false
        benchProbe.reset(track: nil, generation: playbackGeneration)
        disarmPracticeInternal(resetDrive: false)
        stopPositionTimer()
        stopRenderEventTimer()
        stopReaderAndEngine(releaseHog: true, fadingOut: fadesOut, keepsFade: keepsFade)
        deviceManager.stopMonitoringNominalSampleRate()
        deviceManager.stopMonitoringDeviceAlive()
        currentTimeSeconds = 0.0
        currentOutputLatencySeconds = 0.0
        isCurrentlyCrossfading = false
        isDoPActive = false
        isPrivateABXAuditionActive = false
        abxGainTrimDb = 0.0
        // A jump in level during the fade would be the click it is there to avoid; closing the output sets it.
        if fadingOutput == nil { renderState.setABXGainTrimDb(0.0) }
        resetClippingCounter()
        if wasActive {
            setStatus(.stopped)
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Seeks cleanly to `seconds` within the active track with click-free fade-out / lock-free flush / fade-in.
    public func seek(to seconds: Double) async throws {
        if status == .loading {
            // `currentTrack` is still the previous track here. Remember the target and apply it to the one being opened.
            pendingLoadSeekSeconds = max(0.0, seconds)
            return
        }
        guard let track = currentTrack else { return }
        pendingStreamCompletion = nil
        playbackGeneration &+= 1
        let generation = playbackGeneration
        let clamped = max(0.0, min(seconds, durationSeconds > 0 ? durationSeconds : seconds))
        let fadesOutFirst = isSounding

        // If paused pending output rebuild (e.g. after switching output device while paused), just update seek cursor
        if status == .paused && needsOutputRebuildOnResume {
            currentTimeSeconds = clamped
            notifyPositionUpdated(clamped, durationSeconds)
            return
        }

        if fadesOutFirst {
            renderState.startFade(to: 0.0, durationMs: isDoPActive ? 0.0 : 12.0, actionOnComplete: .none)
            if !isDoPActive {
                await waitForFadeOut(generation: generation)
                guard generation == playbackGeneration else { return }
            }
        }

        // Stop current reader asynchronously (never blocking @MainActor with readerQueue.sync)
        activeReaderSession?.cancel()
        activeReaderSession = nil
        let isReaderFree = await waitForReaderQueueDrainAsync()
        guard generation == playbackGeneration else { return }

        // If the reader already promoted to the next track near track end (or feeder is absent),
        // fall back to full play(track:startAt:) instead of seeking inside the next track's decoder!
        guard isReaderFree, let feeder = currentActiveFeeder(), feeder.currentTrack.id == track.id else {
            // The status is read now, not before the waits above: Pause or Play may have been pressed in between.
            try await playInternal(
                track: track, startAt: clamped, isPrivateAudition: isPrivateABXAuditionActive, pauseWhenReady: status != .playing,
                keepsNext: true
            )
            return
        }

        // Run file/ffmpeg seek off @MainActor on readerQueue
        do {
            try await seekFeederOffMainActor(feeder: feeder, toSeconds: clamped)
        } catch {
            guard generation == playbackGeneration else { return }
            // The reader is already gone, so staying in `.playing` would mean silence with a frozen progress bar.
            stop()
            onPlaybackError?(track, error)
            throw error
        }
        guard generation == playbackGeneration else { return }

        // Pause or Play may have been pressed while the seek was waiting on the disk.
        let isPlayingNow = (status == .playing)
        if !isPlayingNow, !renderState.privatePCMSource.isActive,
           (halOutputStream?.isRunning ?? false) || (avEngine?.isRunning ?? false) {
            finishPauseTeardown()
        }

        // Crash-safe lock-free ring buffer flush: never directly overwrite readIndex while consumer runs
        let isOutputRunning = (halOutputStream?.isRunning ?? false) || (avEngine?.isRunning ?? false)
        let newStartRingFrame = ringBuffer.flush(consumerIsStopped: !isOutputRunning)

        equalizer.reset()
        nightContourDSP.reset()
        convolutionEngine.reset()
        crossfeed.reset()
        replayGainProcessor.forgetHeldAudio()

        let preserveCountdownFade = (sleepTimer.mode == .countdown)
        let seekMediaRate: Double = {
            if isReadingForProtectedOutput || isDoPActive { return 1.0 }
            if practiceController.session.active { return effectivePracticeRatios.effectiveMediaRate }
            return effectivePlaybackSpeedRate
        }()
        renderState.resetForNewStream(
            track: track,
            startSeconds: clamped,
            sampleRate: currentOutputSampleRate,
            isDoP: isDoPActive,
            fadeInMs: (isPlayingNow && !isDoPActive) ? 15.0 : 0.0,
            startRingFrame: newStartRingFrame,
            generation: generation,
            preserveSleepFade: preserveCountdownFade,
            remainingSleepFadeSeconds: preserveCountdownFade ? sleepTimerRemainingSeconds : nil,
            mediaSpeedRate: seekMediaRate,
            outputIsRunning: isOutputRunning
        )
        // Paused music is silent. Without this, Resume would begin at full level in the middle of a wave.
        if !isPlayingNow, !isDoPActive { renderState.startFade(to: 0.0, durationMs: 0.0) }
        renderState.setVolume(Self.perceptualVolumeToLinear(volume), muted: isMuted)
        benchProbe.reset(track: track.id, generation: generation)
        currentTimeSeconds = clamped
        notifyPositionUpdated(clamped, durationSeconds)

        startReaderLoop(feeder: feeder, generation: generation, sampleRate: currentOutputSampleRate, initialMediaSeconds: clamped)
        // With Repeat One the song that was read here may be the repeat already. Then nothing is queued behind it any more.
        if let next = nextTrack, next.id == track.id { preloadNext(track: next) }
        if isPlayingNow {
            try? await Task.sleep(nanoseconds: 10_000_000)
            guard generation == playbackGeneration, status == .playing else { return }
            if let hal = halOutputStream, !hal.isRunning {
                try? hal.start()
            } else if let engine = avEngine, !engine.isRunning {
                try? engine.start()
            }
        }
    }

    // MARK: - A-B Loop (AIMP-Style Lightweight Section Repeat)

    /// Sets A-B loop start point A (defaults to `currentTimeSeconds`).
    /// Swaps A and B automatically if A is placed after an existing point B.
    public func setLoopPointA(_ seconds: Double? = nil) {
        let hadPractice = armedPracticeLoop != nil || armedTrainingPlan != nil
        if hadPractice {
            disarmPracticeInternal(resetDrive: false)
        }
        let raw = seconds ?? currentTimeSeconds
        let clamped = clampLoopSeconds(raw)
        if let existingB = abLoop.pointBSeconds, clamped > existingB {
            abLoop = ABLoopState(pointASeconds: existingB, pointBSeconds: clamped)
        } else {
            abLoop = ABLoopState(pointASeconds: clamped, pointBSeconds: abLoop.pointBSeconds)
        }
        syncABLoopToFeeder()
        updateFeederTransitionAllowance()
        if hadPractice {
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Sets A-B loop end point B (defaults to `currentTimeSeconds`).
    /// Swaps A and B automatically if B < A.
    public func setLoopPointB(_ seconds: Double? = nil) {
        let hadPractice = armedPracticeLoop != nil || armedTrainingPlan != nil
        if hadPractice {
            disarmPracticeInternal(resetDrive: false)
        }
        let raw = seconds ?? currentTimeSeconds
        let clamped = clampLoopSeconds(raw)
        if let existingA = abLoop.pointASeconds, clamped < existingA {
            abLoop = ABLoopState(pointASeconds: clamped, pointBSeconds: existingA)
        } else {
            abLoop = ABLoopState(pointASeconds: abLoop.pointASeconds, pointBSeconds: clamped)
        }
        syncABLoopToFeeder()
        updateFeederTransitionAllowance()
        if hadPractice {
            refreshBitPerfectAndSignalPath()
        }
    }

    /// Clears both A-B loop markers and resumes normal linear playback.
    public func clearABLoop() {
        let wasRepeating = abLoop.isActive
        dropABLoop()
        if wasRepeating { readBufferedMusicAgain() }
    }

    private func dropABLoop() {
        let hadPractice = armedPracticeLoop != nil || armedTrainingPlan != nil
        if hadPractice {
            disarmPracticeInternal(resetDrive: false)
        }
        abLoop = ABLoopState()
        isABLoopSeeking = false
        syncABLoopToFeeder()
        updateFeederTransitionAllowance()
        if hadPractice {
            refreshBitPerfectAndSignalPath()
        }
    }

    // MARK: - Wave M Rehearsal Transport & Library Session Management

    /// Updates active library identity, clearing transient bench history and cancelling any active practice schedule.
    public func setLibraryID(_ id: UUID) {
        benchProbe.setLibraryID(id)
        disarmPracticeInternal(resetDrive: true)
        dropABLoop()
        refreshBitPerfectAndSignalPath()
    }

    public func applyDrive(_ drive: PracticeDrive) async throws -> DriveRatios {
        let requested = try practiceController.apply(drive)
        practiceDrive = drive
        armedTrainingPlan = nil
        practicePassIndex = 0
        let bypassed = isProtectedOutputBypassingDSP
        let effective = bypassed
            ? DriveRatios(
                coupledResampleRatio: 1.0,
                stretchRatio: 1.0,
                effectiveMediaRate: 1.0,
                appliedPitchCents: 0.0,
                isUnity: true
            )
            : requested
        effectivePracticeRatios = effective
        livePracticeBox.update(session: practiceController.session, bypassed: bypassed, bumpRevision: true)
        refreshBitPerfectAndSignalPath()
        if !bypassed, currentTrack != nil, currentActiveFeeder() != nil {
            let anchorPos = liveCurrentTimeSeconds
            try? await seek(to: anchorPos)
        }
        return effective
    }

    public func arm(loop: TrackPracticeLoop, plan: TrainingPlan?) async throws {
        guard let track = currentTrack else { throw BenchError.unavailable }
        if plan != nil && isProtectedOutputBypassingDSP {
            throw BenchError.unavailable
        }
        try practiceController.arm(loop: loop, plan: plan, track: track)
        armedPracticeLoop = loop
        armedTrainingPlan = plan
        practicePassIndex = 0
        let bypassed = isProtectedOutputBypassingDSP
        if bypassed {
            effectivePracticeRatios = DriveRatios(
                coupledResampleRatio: 1.0,
                stretchRatio: 1.0,
                effectiveMediaRate: 1.0,
                appliedPitchCents: 0.0,
                isUnity: true
            )
        } else {
            effectivePracticeRatios = try RehearsalMath.ratios(for: practiceController.drive)
        }
        abLoop = ABLoopState(pointASeconds: loop.startSeconds, pointBSeconds: loop.endSeconds)
        nextTrack = nil
        let feeder = feederLock.withLock { activeFeeder }
        feeder?.setNext(track: nil, decoder: nil)
        feeder?.setLoopRange(startSeconds: loop.startSeconds, endSeconds: loop.endSeconds)
        updateFeederTransitionAllowance()
        livePracticeBox.update(session: practiceController.session, bypassed: bypassed, bumpRevision: true)
        refreshBitPerfectAndSignalPath()
        if feeder != nil {
            try? await seek(to: loop.startSeconds)
        }
    }

    public func disarm() async {
        disarmPracticeInternal(resetDrive: false)
        dropABLoop()
        refreshBitPerfectAndSignalPath()
        if !isProtectedOutputBypassingDSP, currentTrack != nil, currentActiveFeeder() != nil {
            let anchorPos = liveCurrentTimeSeconds
            try? await seek(to: anchorPos)
        }
    }

    public func boundaries() -> AsyncStream<PassBoundary> {
        practiceController.boundaries()
    }

    /// Restores unity rate/pitch and disarms any active rehearsal loop or ramp in one action.
    public func restorePracticePlayback() async {
        disarmPracticeInternal(resetDrive: true)
        dropABLoop()
        refreshBitPerfectAndSignalPath()
        if currentTrack != nil, currentActiveFeeder() != nil {
            let anchorPos = liveCurrentTimeSeconds
            try? await seek(to: anchorPos)
        }
    }

    private func disarmPracticeInternal(resetDrive: Bool) {
        if resetDrive {
            practiceController.resetAll()
            practiceDrive = .unity
        } else {
            practiceController.disarm()
        }
        armedPracticeLoop = nil
        armedTrainingPlan = nil
        practicePassIndex = 0
        let bypassed = isProtectedOutputBypassingDSP
        if bypassed {
            effectivePracticeRatios = DriveRatios(
                coupledResampleRatio: 1.0,
                stretchRatio: 1.0,
                effectiveMediaRate: 1.0,
                appliedPitchCents: 0.0,
                isUnity: true
            )
        } else if let ratios = try? RehearsalMath.ratios(for: practiceController.drive) {
            effectivePracticeRatios = ratios
        }
        livePracticeBox.update(session: practiceController.session, bypassed: bypassed, bumpRevision: true)
    }

    private func ensurePrivateReplayOutputRunning(sampleRate: Double) throws {
        guard !isProtectedOutputBypassingDSP else { throw BenchError.unavailable }
        if halOutputStream?.isRunning == true || avEngine?.isRunning == true {
            // If main playback is paused while its pause-fade is still completing, record that we
            // own pausing the output once isolated private replay ends (and block late .pauseWhenSilent).
            if status == .paused {
                didTemporarilyResumeMainOutputForPrivateReplay = true
            }
            startRenderEventTimer()
            return
        }
        if let hal = halOutputStream {
            do {
                try hal.start()
                didTemporarilyResumeMainOutputForPrivateReplay = true
                startRenderEventTimer()
                return
            } catch {
                // Fall back to a temporary AVAudioEngine without closing the paused HAL stream;
                // mark resume rebuild only because the paused HAL stream failed to restart.
                needsOutputRebuildOnResume = true
            }
        } else if let engine = avEngine {
            do {
                try engine.start()
                didTemporarilyResumeMainOutputForPrivateReplay = true
                startRenderEventTimer()
                return
            } catch {
                needsOutputRebuildOnResume = true
            }
        }
        let dev = resolveActiveOutputDevice()
        try startAVAudioEngine(sampleRate: max(8_000.0, sampleRate), deviceID: dev?.deviceID)
        isPrivateOnlyAVEngineRunning = true
        startRenderEventTimer()
    }

    private func cleanupPrivateReplayOutputIfIdle() {
        var didStopPrivateReplay = false
        if didTemporarilyResumeMainOutputForPrivateReplay {
            didTemporarilyResumeMainOutputForPrivateReplay = false
            didStopPrivateReplay = true
            if status != .playing {
                halOutputStream?.pause()
                avEngine?.pause()
                stopRenderEventTimer()
                if isExclusiveModeActive {
                    deviceManager.releaseAllHogModes()
                    isExclusiveModeActive = false
                    refreshBitPerfectAndSignalPath()
                }
            }
        }
        if isPrivateOnlyAVEngineRunning {
            isPrivateOnlyAVEngineRunning = false
            didStopPrivateReplay = true
            if status != .playing {
                stopRenderEventTimer()
                removeAVEngineConfigObserver()
                if let engine = avEngine {
                    engine.stop()
                    if let node = sourceNode {
                        engine.detach(node)
                    }
                }
                avEngine = nil
                sourceNode = nil
            }
        }
        if didStopPrivateReplay {
            onPrivatePreviewCompleted?()
        }
    }

    private func syncABLoopToFeeder() {
        let loopA = abLoop.isActive ? abLoop.pointASeconds : nil
        let loopB = abLoop.isActive ? abLoop.pointBSeconds : nil
        feederLock.lock()
        let feeder = activeFeeder
        feederLock.unlock()
        // Not on the main thread: the feeder's lock is held while it reads from the disk.
        guard let feeder else { return }
        feederControlQueue.async {
            feeder.setLoopRange(startSeconds: loopA, endSeconds: loopB)
        }
    }

    private func clampLoopSeconds(_ seconds: Double) -> Double {
        let nonNegative = max(0.0, seconds)
        return durationSeconds > 0 ? min(nonNegative, durationSeconds) : nonNegative
    }

    /// Internal inspection helper for verifying live thread-safe ReplayGain settings in unit tests.
    internal func liveReplayGainSnapshot() -> (settings: ReplayGainSettings, isSequentialAlbumPlayback: Bool) {
        liveReplayGainConfig.snapshot()
    }

    /// Internal inspection helper for verifying dynamic ring buffer sizing in unit tests.
    internal var currentRingBufferCapacityFrames: Int {
        ringBuffer.capacityFrames
    }

    // MARK: - Sleep Timer

    public func startSleepTimer(minutes: Double, fadeOutSeconds: Double = 5.0) {
        let clampedMin = max(0.05, minutes)
        let target = Date().addingTimeInterval(clampedMin * 60.0)
        sleepTimer = SleepTimerState(mode: .countdown, targetDate: target, fadeOutSeconds: max(0.5, fadeOutSeconds))
        endRunningSleepFade()
        updateFeederTransitionAllowance()
        startSleepCountdownMonitor()
    }

    public func setSleepTimerEndOfTrack(fadeOutSeconds: Double = 5.0) {
        sleepCountdownTimer?.invalidate()
        sleepCountdownTimer = nil
        sleepTimer = SleepTimerState(mode: .endOfTrack, targetDate: nil, fadeOutSeconds: max(0.5, fadeOutSeconds))
        endRunningSleepFade()
        updateFeederTransitionAllowance()
        dropBufferedTransition()
    }

    public func setSleepTimerEndOfAlbum(fadeOutSeconds: Double = 5.0) {
        sleepCountdownTimer?.invalidate()
        sleepCountdownTimer = nil
        sleepTimer = SleepTimerState(mode: .endOfAlbum, targetDate: nil, fadeOutSeconds: max(0.5, fadeOutSeconds))
        endRunningSleepFade()
        updateFeederTransitionAllowance()
        if let current = currentTrack, let next = nextTrack, !Self.isSameAlbum(current, next) { dropBufferedTransition() }
    }

    public func cancelSleepTimer() {
        sleepCountdownTimer?.invalidate()
        sleepCountdownTimer = nil
        sleepTimer = SleepTimerState(mode: .off, targetDate: nil, fadeOutSeconds: sleepTimer.fadeOutSeconds)
        sleepFadeTriggered = false
        renderState.cancelSleepFade()
        updateFeederTransitionAllowance()
    }

    /// Remaining seconds on a countdown sleep timer (nil if not in countdown mode).
    public var sleepTimerRemainingSeconds: Double? {
        guard sleepTimer.mode == .countdown, let target = sleepTimer.targetDate else { return nil }
        return max(0.0, target.timeIntervalSinceNow)
    }

    // MARK: - Private Audio Graph & Reader Management

    private func resolveActiveOutputDevice() -> AudioDeviceInfo? {
        if offlineOutputRateForTesting != nil { return nil }
        if let pinnedUID = pinnedOutputDeviceUID {
            if let pinned = deviceManager.device(forUID: pinnedUID) {
                return pinned
            }
            // Pinned device unplugged: fall back gracefully to system default
            return deviceManager.defaultOutputDevice()
        }
        if let uid = exclusiveDefaultDeviceUID, let kept = deviceManager.device(forUID: uid) {
            return kept
        }
        return deviceManager.defaultOutputDevice()
    }

    private func ensureRingBufferCapacity(forSampleRate sampleRate: Double) {
        let recommended = StereoPCMRingBuffer.recommendedCapacityFrames(forSampleRate: sampleRate, minimumSeconds: 2.0)
        if ringBuffer.capacityFrames < recommended {
            let newRing = StereoPCMRingBuffer(capacityPowerOfTwo: recommended)
            self.ringBuffer = newRing
            renderState.replaceRingBuffer(newRing)
        }
    }

    func shouldUseDirectHALOutput(device: AudioDeviceInfo?, devSettings: PerDeviceAudioSettings?) -> Bool {
        #if !os(macOS)
        return false
        #else
        if isDoPActive {
            return true
        }
        // Keep Direct HAL active for bit-perfect-enabled devices so toggling volume/DSP mid-track
        // cleanly switches bit-perfect bypass inside renderDirectHALInteger without closing/reopening hardware.
        // An output with a single speaker would get the left side only: there the system mixes both sides.
        if device?.outputChannels == 1 { return false }
        return (devSettings?.bitPerfectEnabled ?? false) && !directHALRejectedForCurrentTrack
        #endif
    }

    private func startDirectHALOutput(
        sampleRate: Double,
        deviceID: AudioDeviceID,
        sourceBitDepth: Int,
        isDoP: Bool
    ) throws {
        closeFadingOutput()
        let capturedRenderState = renderState
        let stream = try AudioHALOutputStream(
            deviceID: deviceID,
            sampleRate: sampleRate,
            sourceBitDepth: sourceBitDepth,
            isDoP: isDoP
        ) { frameCount, format, ioData in
            capturedRenderState.renderDirectHALInteger(
                into: ioData,
                frameCount: frameCount,
                format: format
            )
            return noErr
        }
        try stream.start()
        self.halOutputStream = stream
    }

    private func removeAVEngineConfigObserver() {
        if let obs = avEngineConfigObserver {
            NotificationCenter.default.removeObserver(obs)
            avEngineConfigObserver = nil
        }
    }

    private func startAVAudioEngine(sampleRate: Double, deviceID: AudioDeviceID?) throws {
        closeFadingOutput()
        let engine = AVAudioEngine()
        #if os(macOS)
        if let devID = deviceID, let audioUnit = engine.outputNode.audioUnit {
            try deviceManager.setOutputDevice(devID, on: audioUnit)
        }
        #endif

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to create stereo Float32 AVAudioFormat at \(String(sampleRate)) Hz"))
        }

        if offlineOutputRateForTesting != nil {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 8_192)
        }

        let capturedRenderState = renderState
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            capturedRenderState.render(into: audioBufferList, frameCount: Int(frameCount))
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        engine.prepare()

        removeAVEngineConfigObserver()
        let engineID = ObjectIdentifier(engine)
        avEngineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleAVAudioEngineConfigurationChange(engineID: engineID)
            }
        }

        do {
            try engine.start()
        } catch {
            removeAVEngineConfigObserver()
            engine.detach(node)
            throw error
        }

        self.avEngine = engine
        self.sourceNode = node
    }

    private func teardownOutputStreamsOnly(releaseHog: Bool, fadingOut: Bool = false, keepsFade: Bool = false) {
        if !keepsFade { closeFadingOutput() }
        didTemporarilyResumeMainOutputForPrivateReplay = false
        isPrivateOnlyAVEngineRunning = false
        protectionReturnsOnResume = false
        removeAVEngineConfigObserver()

        let output = FadingOutput(hal: halOutputStream, engine: avEngine, node: sourceNode)
        halOutputStream = nil
        isDirectHALOutputActive = false
        avEngine = nil
        sourceNode = nil
        if fadingOut {
            fadeOutAndClose(output)
        } else {
            output.close()
        }

        if releaseHog {
            deviceManager.releaseAllHogModes()
            isExclusiveModeActive = false
        }
    }

    private func fadeOutAndClose(_ output: FadingOutput) {
        fadingOutput = output
        renderState.startFade(to: 0.0, durationMs: Self.stopFadeMilliseconds, actionOnComplete: .none)
        Task { @MainActor [weak self] in
            // The fade begins with the next buffer the device asks for, which may take a moment with large buffers.
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 10_000_000)
                guard let self, self.fadingOutput?.id == output.id else { return }
                if self.renderState.isFadedOut || !output.isRunning { break }
            }
            // What was just rendered still has to be played.
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard let self, self.fadingOutput?.id == output.id else { return }
            self.closeFadingOutput()
        }
    }

    /// Waits until the device has asked for the whole fade of 12 ms. It begins with the next buffer, and a device with
    /// large buffers takes much longer than the fade itself to ask for that.
    private func waitForFadeOut(generation: UInt64) async {
        try? await Task.sleep(nanoseconds: 14_000_000)
        for _ in 0..<50 {
            guard generation == playbackGeneration, !renderState.isFadedOut, !renderState.privatePCMSource.isActive,
                  (halOutputStream?.isRunning ?? false) || (avEngine?.isRunning ?? false) else { return }
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
    }

    private func closeFadingOutput() {
        guard let output = fadingOutput else { return }
        fadingOutput = nil
        output.close()
        renderState.setABXGainTrimDb(abxGainTrimDb)
    }

    private func currentActiveFeeder() -> GaplessStreamFeeder? {
        feederLock.withLock { activeFeeder }
    }

    private func replaceActiveFeeder(_ newFeeder: GaplessStreamFeeder?) {
        let old: GaplessStreamFeeder? = feederLock.withLock {
            let prev = activeFeeder
            activeFeeder = newFeeder
            return prev
        }
        if let old {
            closeFeederOffMainActor(old)
        }
    }

    private func closeFeederOffMainActor(_ feeder: GaplessStreamFeeder) {
        // Not on the reader's queue: this waits for a read that may never come back.
        DispatchQueue.global(qos: .utility).async {
            feeder.closeAll()
        }
    }

    private func closeDecoderOffMainActor(_ decoder: any PCMStreamDecoder) {
        readerQueue.async {
            decoder.close()
        }
    }

    /// Waits until the reader that was cancelled has left its queue. A read from a network drive that is gone can hang for
    /// minutes, and no other song would play until then. After two seconds the queue is left to it: once the read comes
    /// back, the reader sees that it was cancelled and touches nothing any more. Returns `false` in that case.
    @discardableResult
    private func waitForReaderQueueDrainAsync() async -> Bool {
        let queue = readerQueue
        let isAnswered = OSAllocatedUnfairLock(initialState: false)
        let drained = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            @Sendable func answer(_ drained: Bool) {
                let isFirst = isAnswered.withLock { answered in
                    defer { answered = true }
                    return !answered
                }
                if isFirst { continuation.resume(returning: drained) }
            }
            queue.async { answer(true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) { answer(false) }
        }
        if !drained, queue === readerQueue {
            readerQueue = Self.makeReaderQueue()
            feederControlQueue = Self.makeFeederControlQueue()
        }
        return drained
    }

    private func seekFeederOffMainActor(feeder: GaplessStreamFeeder, toSeconds seconds: Double) async throws {
        let queue = readerQueue
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try feeder.seekPrimary(toSeconds: seconds)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stopReaderAndEngine(releaseHog: Bool, fadingOut: Bool = false, keepsFade: Bool = false) {
        activeReaderSession?.cancel()
        activeReaderSession = nil

        teardownOutputStreamsOnly(releaseHog: releaseHog, fadingOut: fadingOut, keepsFade: keepsFade)

        let oldFeeder: GaplessStreamFeeder? = feederLock.withLock {
            let existing = activeFeeder
            activeFeeder = nil
            return existing
        }
        if let oldFeeder {
            closeFeederOffMainActor(oldFeeder)
        }
    }

    private func stopReaderAndEngineAsync(releaseHog: Bool) async {
        activeReaderSession?.cancel()
        activeReaderSession = nil

        teardownOutputStreamsOnly(releaseHog: releaseHog)

        let oldFeeder: GaplessStreamFeeder? = feederLock.withLock {
            let existing = activeFeeder
            activeFeeder = nil
            return existing
        }
        if let oldFeeder {
            closeFeederOffMainActor(oldFeeder)
        }
        await waitForReaderQueueDrainAsync()
    }

    private func startReaderLoop(feeder: GaplessStreamFeeder, generation: UInt64, sampleRate: Double, initialMediaSeconds: Double = 0.0) {
        activeReaderSession?.cancel()
        let session = ReaderSession(generation: generation)
        activeReaderSession = session

        let ring = ringBuffer
        let rState = renderState
        let liveRGBox = liveReplayGainConfig
        let liveSpdBox = liveSpeedConfig
        let livePractice = livePracticeBox
        let auHost = audioUnitHost
        let chunkSize = sampleRate >= 176_400.0 ? 4096 : 2048

        readerQueue.async { [weak self] in
            auHost.prepareForStream(sampleRate: sampleRate)
            var leftBuf = [Float](repeating: 0, count: chunkSize)
            var rightBuf = [Float](repeating: 0, count: chunkSize)
            var speedOutL: [Float] = []
            var speedOutR: [Float] = []
            let speedDSP = PlaybackSpeedDSP(sampleRate: sampleRate)
            var practiceProcessor: PracticePassProcessor?
            var practiceRevision: UInt64 = 0
            var appliedRate: Double = 1.0
            var appliedPreservePitch: Bool = true
            var mediaSecondsCursor: Double = initialMediaSeconds

            /// What the time-scaler still held can be more than the free space of the ring, so it waits for room.
            func writeAllToRing(_ left: [Float], _ right: [Float]) -> Int {
                var written = 0
                while written < left.count, !session.cancelFlag.load() {
                    let step = left.withUnsafeBufferPointer { l in
                        right.withUnsafeBufferPointer { r in
                            ring.write(left: l.baseAddress! + written, right: r.baseAddress! + written, frameCount: left.count - written)
                        }
                    }
                    written += step
                    if step == 0 { _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(8)) }
                }
                return written
            }

            var rest = ReaderRest()
            while !session.cancelFlag.load() {
                let freeSpace = ring.availableToWrite
                if freeSpace < chunkSize * 4 {
                    session.rests.store(session.rests.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
                    // After a jump the buffer is full only until the output takes its next portion.
                    let pause = ring.isFlushPending ? ReaderRest.shortest : rest.next(heardUpTo: ring.currentReadFrame)
                    _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(pause))
                    continue
                }

                do {
                    let spdSnap = liveSpdBox.snapshot()
                    let practiceSnap = livePractice.snapshot()
                    let isDoPNow = feeder.currentFormat.isDoP

                    // Wave M Rehearsal pipeline: splits at loop wraps BEFORE speed/pitch DSP and reserves POD marker capacity before releasing PCM.
                    if !spdSnap.bypassed && !practiceSnap.bypassed && !isDoPNow && practiceSnap.session.active {
                        if rState.practiceMarkerAvailableCapacity < 8 {
                            _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(8))
                            continue
                        }
                        if practiceProcessor == nil || practiceRevision != practiceSnap.revision {
                            practiceProcessor = try PracticePassProcessor(
                                session: practiceSnap.session,
                                trackID: feeder.currentTrack.id,
                                sampleRate: sampleRate,
                                generation: generation,
                                start: mediaSecondsCursor
                            )
                            practiceRevision = practiceSnap.revision
                            speedDSP.reset()
                        }

                        let maxRequest = min(chunkSize, max(64, freeSpace / 4))
                        let (produced, transitions, reachedEOF) = try leftBuf.withUnsafeMutableBufferPointer { lPtr in
                            try rightBuf.withUnsafeMutableBufferPointer { rPtr in
                                try feeder.readStereoFrames(
                                    left: lPtr.baseAddress!,
                                    right: rPtr.baseAddress!,
                                    maxFrames: maxRequest
                                )
                            }
                        }

                        if session.cancelFlag.load() {
                            break
                        }

                        if produced > 0 {
                            leftBuf.withUnsafeMutableBufferPointer { lPtr in
                                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                                    auHost.processStereoInPlace(
                                        left: lPtr.baseAddress!,
                                        right: rPtr.baseAddress!,
                                        frameCount: produced,
                                        sampleRate: sampleRate
                                    )
                                }
                            }
                        }

                        let wraps = transitions.filter(\.isLoopWrap).map(\.frameOffsetInBlock)
                        if let proc = practiceProcessor {
                            try proc.process(
                                left: leftBuf,
                                right: rightBuf,
                                count: produced,
                                wraps: wraps,
                                eof: reachedEOF
                            ) { pcm, marker in
                                guard !pcm.left.isEmpty else { return }
                                let total = pcm.left.count
                                if var m = marker {
                                    // Reserve marker slot BEFORE publishing corresponding PCM so a rate/pass marker is never dropped.
                                    while rState.practiceMarkerAvailableCapacity < 1 {
                                        if session.cancelFlag.load() { return }
                                        _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(5))
                                    }
                                    m.emittedFrame = ring.currentWriteFrame
                                    _ = rState.enqueuePracticeLoopMarker(m)
                                    mediaSecondsCursor = m.sourceMediaSeconds
                                    appliedRate = m.effectiveRate
                                } else {
                                    appliedRate = proc.currentEffectiveRate
                                }
                                var written = 0
                                while written < total && !session.cancelFlag.load() {
                                    let step = pcm.left.withUnsafeBufferPointer { lPtr in
                                        pcm.right.withUnsafeBufferPointer { rPtr in
                                            ring.write(
                                                left: lPtr.baseAddress!.advanced(by: written),
                                                right: rPtr.baseAddress!.advanced(by: written),
                                                frameCount: total - written
                                            )
                                        }
                                    }
                                    if step > 0 {
                                        written += step
                                    } else {
                                        _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(8))
                                    }
                                }
                                mediaSecondsCursor += (Double(written) * appliedRate) / max(1.0, sampleRate)
                            }
                        }

                        if reachedEOF {
                            if !session.cancelFlag.load() {
                                rState.markEOF(atRingFrame: ring.currentWriteFrame, generation: generation)
                            }
                            break
                        }
                        if produced == 0 {
                            _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(4))
                        }
                        continue
                    }

                    if practiceProcessor != nil {
                        practiceProcessor = nil
                        practiceRevision = 0
                    }

                    let targetRate: Double = (spdSnap.bypassed || isDoPNow) ? 1.0 : spdSnap.rate
                    let targetPreserve = spdSnap.preservePitch

                    if abs(targetRate - appliedRate) > 0.0005 || targetPreserve != appliedPreservePitch {
                        // Drain any buffered time-scaler samples BEFORE switching rate/mode so re-entering
                        // altered speed never replays stale audio and transition markers match emitted ring frames.
                        // Between two altered speeds the time-scaler goes on without a seam and keeps them.
                        if speedDSP.bufferedInputFrameCount > 0,
                           speedDSP.restarts(rate: targetRate, preservePitch: targetPreserve, sampleRate: sampleRate) {
                            let drained = speedDSP.flush(outLeft: &speedOutL, outRight: &speedOutR)
                            if drained > 0 {
                                let drainRingFrame = ring.currentWriteFrame
                                rState.enqueueLoopWrapMarker(
                                    ringFrame: drainRingFrame,
                                    targetSeconds: mediaSecondsCursor,
                                    generation: generation,
                                    isDoP: isDoPNow,
                                    mediaSpeedRate: 1.0
                                )
                                let writtenDrained = writeAllToRing(speedOutL, speedOutR)
                                mediaSecondsCursor += Double(writtenDrained) / max(1.0, sampleRate)
                            }
                        }

                        appliedRate = targetRate
                        appliedPreservePitch = targetPreserve
                        speedDSP.configure(rate: appliedRate, preservePitch: appliedPreservePitch, sampleRate: sampleRate)
                        let transitionRingFrame = ring.currentWriteFrame
                        rState.enqueueLoopWrapMarker(
                            ringFrame: transitionRingFrame,
                            targetSeconds: mediaSecondsCursor,
                            generation: generation,
                            isDoP: isDoPNow,
                            mediaSpeedRate: appliedRate
                        )
                    }

                    let ringWriteBefore = ring.currentWriteFrame
                    let maxRequest = min(chunkSize, max(64, Int(Double(freeSpace) * appliedRate / 2.5)))
                    let (produced, transitions, reachedEOF) = try leftBuf.withUnsafeMutableBufferPointer { lPtr in
                        try rightBuf.withUnsafeMutableBufferPointer { rPtr in
                            try feeder.readStereoFrames(
                                left: lPtr.baseAddress!,
                                right: rPtr.baseAddress!,
                                maxFrames: maxRequest
                            )
                        }
                    }

                    if session.cancelFlag.load() {
                        break
                    }

                    var writtenToRing = 0
                    let heldBySpeedEffect = speedDSP.bufferedInputFrameCount
                    if produced > 0 {
                        if !isDoPNow && !spdSnap.bypassed {
                            leftBuf.withUnsafeMutableBufferPointer { lPtr in
                                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                                    auHost.processStereoInPlace(
                                        left: lPtr.baseAddress!,
                                        right: rPtr.baseAddress!,
                                        frameCount: produced,
                                        sampleRate: sampleRate
                                    )
                                }
                            }
                        }
                        if speedDSP.isIdentity {
                            leftBuf.withUnsafeBufferPointer { lPtr in
                                rightBuf.withUnsafeBufferPointer { rPtr in
                                    writtenToRing = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: produced)
                                }
                            }
                            mediaSecondsCursor += Double(writtenToRing) / max(1.0, sampleRate)
                        } else {
                            let stretched = leftBuf.withUnsafeBufferPointer { lPtr in
                                rightBuf.withUnsafeBufferPointer { rPtr in
                                    speedDSP.process(
                                        inputLeft: lPtr.baseAddress!,
                                        inputRight: rPtr.baseAddress!,
                                        inputFrames: produced,
                                        outLeft: &speedOutL,
                                        outRight: &speedOutR
                                    )
                                }
                            }
                            if stretched > 0 {
                                writtenToRing = writeAllToRing(speedOutL, speedOutR)
                                mediaSecondsCursor += (Double(writtenToRing) * appliedRate) / max(1.0, sampleRate)
                            }
                        }
                    }

                    rState.heardCrossfade.note(
                        isRunning: feeder.isCrossfading,
                        blockStart: ringWriteBefore,
                        blockFrames: writtenToRing + Int(Double(speedDSP.bufferedInputFrameCount) / max(0.5, appliedRate)),
                        heard: ring.currentReadFrame
                    )
                    for ev in transitions {
                        let emitRatio = (produced > 0 && writtenToRing > 0)
                            ? (Double(writtenToRing) / Double(produced))
                            : (1.0 / max(0.5, appliedRate))
                        let scaledOffset = speedDSP.isIdentity
                            ? ev.frameOffsetInBlock
                            : Int((Double(ev.frameOffsetInBlock) * emitRatio).rounded())
                        let clampedOffset = max(0, min(writtenToRing, scaledOffset))
                        let evRingFrame = ringWriteBefore &+ UInt64(clampedOffset)
                        let trailingRingFrames = max(0, writtenToRing - clampedOffset)
                        if ev.isLoopWrap {
                            let effectiveLoopRate = ev.nextFormat.isDoP ? 1.0 : appliedRate
                            mediaSecondsCursor = ev.loopTargetSeconds + (Double(trailingRingFrames) * effectiveLoopRate) / max(1.0, sampleRate)
                            rState.enqueueLoopWrapMarker(
                                ringFrame: evRingFrame,
                                targetSeconds: ev.loopTargetSeconds,
                                generation: generation,
                                isDoP: ev.nextFormat.isDoP,
                                mediaSpeedRate: effectiveLoopRate
                            )
                            continue
                        }
                        let nextEffectiveRate = (spdSnap.bypassed || ev.nextFormat.isDoP) ? 1.0 : appliedRate
                        // At another speed the next song is heard after everything the speed effect still holds, which can be
                        // behind the frames written now.
                        let songOffset = speedDSP.isIdentity
                            ? clampedOffset
                            : Int((Double(heldBySpeedEffect + ev.frameOffsetInBlock) / max(0.5, appliedRate)).rounded())
                        mediaSecondsCursor = ev.nextStartSeconds
                            + (Double(writtenToRing - songOffset) * nextEffectiveRate) / max(1.0, sampleRate)
                        // Read live thread-safe ReplayGain settings at exact transition time (never stale!)
                        let (liveRGSettings, liveSeqAlbum) = liveRGBox.snapshot()
                        let nextRG = ReplayGainProcessor.compute(
                            track: ev.nextTrack,
                            settings: liveRGSettings,
                            isSequentialAlbumPlayback: liveSeqAlbum,
                            channels: ev.nextFormat.channels
                        )
                        let marker = AudioRenderState.SegmentMarker(
                            ringFrame: ringWriteBefore &+ UInt64(songOffset),
                            track: ev.nextTrack,
                            format: ev.nextFormat,
                            replayGain: (ev.nextFormat.isDoP || spdSnap.bypassed) ? .unity : nextRG,
                            preventClipping: !ev.nextFormat.isDoP && !spdSnap.bypassed && liveRGSettings.preventClipping,
                            isDoP: ev.nextFormat.isDoP,
                            wasCrossfaded: ev.wasCrossfaded,
                            finishedTrack: ev.finishedTrack,
                            generation: generation,
                            startSeconds: ev.nextStartSeconds
                        )
                        rState.enqueueSegmentMarker(marker, mediaSpeedRate: nextEffectiveRate)
                    }

                    if reachedEOF {
                        // Seconds are still buffered. The next song may be opening just now, always after a very short
                        // song, or be chosen only in this time: then it follows without a gap too.
                        let lastMoment = Int(sampleRate * 0.25)
                        while !session.cancelFlag.load(), !feeder.canContinueWithNext, ring.availableToRead > lastMoment {
                            _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(10))
                        }
                        if !session.cancelFlag.load(), feeder.canContinueWithNext { continue }
                        if speedDSP.bufferedInputFrameCount > 0 {
                            let flushed = speedDSP.flush(outLeft: &speedOutL, outRight: &speedOutR)
                            if flushed > 0 {
                                if abs(appliedRate - 1.0) > 0.0005 {
                                    rState.enqueueLoopWrapMarker(
                                        ringFrame: ring.currentWriteFrame,
                                        targetSeconds: mediaSecondsCursor,
                                        generation: generation,
                                        isDoP: isDoPNow,
                                        mediaSpeedRate: 1.0
                                    )
                                }
                                let writtenEOF = writeAllToRing(speedOutL, speedOutR)
                                mediaSecondsCursor += Double(writtenEOF) / max(1.0, sampleRate)
                            }
                        }
                        if !session.cancelFlag.load() {
                            rState.markEOF(atRingFrame: ring.currentWriteFrame, generation: generation)
                        }
                        break
                    }
                    if produced == 0 {
                        _ = session.wakeSemaphore.wait(timeout: .now() + .milliseconds(4))
                    }
                } catch {
                    if !session.cancelFlag.load() {
                        let failedTrack = feeder.currentTrack
                        // Seconds of good music are still buffered, and they may even belong to the song before this
                        // one. They play out, and then the stream ends like any other.
                        rState.markEOF(atRingFrame: ring.currentWriteFrame, generation: generation)
                        Task { @MainActor [weak self] in
                            guard let self, self.playbackGeneration == generation else { return }
                            self.onReadError?(failedTrack, error)
                        }
                    }
                    break
                }
            }
        }
    }

    private func wireEqualizerNotifications() {
        equalizer.onConfigurationChanged = { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleEqualizerConfigurationChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleEqualizerConfigurationChanged()
                }
            }
        }
    }

    private func handleEqualizerConfigurationChanged() {
        if let hp = equalizer.headphoneProfile {
            customHeadphoneProfiles[hp.id] = hp
        }
        if let presetName = equalizer.activePresetName {
            activeEQPresetName = presetName
        }
        guard !isApplyingInternalEQUpdate else { return }
        refreshBitPerfectAndSignalPath()
    }

    private func wireRenderCallbacks() {
        renderState.onSegmentAdvanced = { [weak self] marker in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleSegmentAdvanced(marker)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleSegmentAdvanced(marker)
                }
            }
        }

        renderState.onStreamCompleted = { [weak self] finishedTrack, generation in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleStreamCompleted(finishedTrack: finishedTrack, generation: generation)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleStreamCompleted(finishedTrack: finishedTrack, generation: generation)
                }
            }
        }

        renderState.onFadeOutActionReached = { [weak self] action, generation in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleFadeOutActionReached(action, generation: generation)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleFadeOutActionReached(action, generation: generation)
                }
            }
        }

        renderState.onSleepFadeFinished = { [weak self] generation in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleSleepFadeFinished(generation: generation)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleSleepFadeFinished(generation: generation)
                }
            }
        }
    }

    private func handleSegmentAdvanced(_ marker: AudioRenderState.SegmentMarker) {
        guard marker.generation == playbackGeneration else { return }
        if let finished = marker.finishedTrack, shouldStopAtBoundary(from: finished, to: marker.track) {
            // Stop After Current or a sleep timer was switched on after this transition had already been buffered.
            nextTrack = marker.track
            finishCompletedStream(finishedTrack: finished)
            return
        }
        if let finished = marker.finishedTrack {
            onTrackFinished?(finished)
        }
        if currentTrack?.id != marker.track.id {
            dropABLoop()
            disarmPracticeInternal(resetDrive: false)
        }
        currentTrack = marker.track
        nextTrack = nil
        activeDecoderFormat = marker.format
        isDoPActive = marker.isDoP
        isCurrentlyCrossfading = false
        durationSeconds = marker.format.durationSeconds > 0
            ? marker.format.durationSeconds
            : marker.track.effectiveDurationSeconds
        currentTimeSeconds = max(0.0, marker.startSeconds)
        clippingDetector.reset()
        clippingMetrics = .zero
        benchProbe.reset(track: marker.track.id, generation: playbackGeneration)
        // Re-apply latest live ReplayGain in case settings changed after marker was buffered
        recomputeCurrentReplayGain()
        notifyTrackChanged(marker.track)
        refreshBitPerfectAndSignalPath()
    }

    private func shouldStopAtBoundary(from finished: Track, to next: Track) -> Bool {
        if stopAfterCurrent || sleepTimer.mode == .endOfTrack { return true }
        return sleepTimer.mode == .endOfAlbum && !Self.isSameAlbum(finished, next)
    }

    private func handleStreamCompleted(finishedTrack: Track?, generation: UInt64) {
        guard generation == playbackGeneration else { return }
        // The ring buffer is empty, but the last samples are still on their way through the DSP and the device
        // (about 20 ms on built-in speakers, hundreds on Bluetooth). Closing now would clip the final note.
        let convolutionTail = convolutionEngine.isAudioThreadActive ? convolutionEngine.latencyMilliseconds / 1000.0 : 0.0
        let audibleTail = min(2.5, currentOutputLatencySeconds + convolutionTail)
        if status == .paused, !isPrivateABXAuditionActive {
            // Pause was pressed in the song's last instant. Resume finishes it; nothing may start by itself.
            pendingStreamCompletion = (finishedTrack, generation)
            return
        }
        guard audibleTail > 0.002, status == .playing, !isPrivateABXAuditionActive else {
            finishCompletedStream(finishedTrack: finishedTrack)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(audibleTail * 1_000_000_000.0))
            guard let self, generation == self.playbackGeneration else { return }
            if self.status == .paused {
                self.pendingStreamCompletion = (finishedTrack, generation)
            } else {
                self.finishCompletedStream(finishedTrack: finishedTrack)
            }
        }
    }

    private func finishCompletedStream(finishedTrack: Track?) {
        let shouldExpireSleep: Bool = {
            switch sleepTimer.mode {
            case .endOfTrack:
                return true
            case .endOfAlbum:
                if let finished = finishedTrack, let nxt = nextTrack {
                    return !Self.isSameAlbum(finished, nxt)
                }
                return true
            case .countdown, .off:
                return false
            }
        }()
        let wasPrivateAudition = isPrivateABXAuditionActive
        stop(fadingOut: false)
        didStopForSleepTimer = shouldExpireSleep
        if !wasPrivateAudition, let finished = finishedTrack {
            onTrackFinished?(finished)
        }
        if shouldExpireSleep {
            cancelSleepTimer()
            onSleepTimerExpired?()
        }
    }

    private func handleFadeOutActionReached(_ action: AudioRenderState.FadeAction, generation: UInt64) {
        guard generation == playbackGeneration else { return }
        switch action {
        case .pauseWhenSilent:
            // Drop stale pause fade completion if playback already resumed or stopped.
            // If isolated private PCM replay is actively using the output stream, transfer
            // teardown responsibility so pause/Hog Mode release runs as soon as replay completes.
            guard status == .paused else { return }
            if renderState.privatePCMSource.isActive {
                didTemporarilyResumeMainOutputForPrivateReplay = true
                return
            }
            finishPauseTeardown()
        case .stopWhenSilent:
            stop(fadingOut: false)
        case .none:
            break
        }
    }

    private func finishPauseTeardown() {
        halOutputStream?.pause()
        avEngine?.pause()
        stopRenderEventTimer()
        if isProtectedOutputBypassingDSP { protectionReturnsOnResume = true }
        deviceManager.releaseAllHogModes()
        isExclusiveModeActive = false
        refreshBitPerfectAndSignalPath()
    }

    private func handleSleepFadeFinished(generation: UInt64) {
        guard generation == playbackGeneration else { return }
        isDoPSleepStopPending = false
        stopForSleepTimer(fadingOut: false)
    }

    /// Remembered in `didStopForSleepTimer`: the app may just be choosing the next song, and none may start any more.
    private func stopForSleepTimer(fadingOut: Bool = true) {
        stop(fadingOut: fadingOut)
        didStopForSleepTimer = true
        cancelSleepTimer()
        onSleepTimerExpired?()
    }

    private func restartForExternalRate() {
        guard let track = currentTrack else { return }
        lastExternalRateRestart = Date()
        restartPlayback(track: track, at: liveCurrentTimeSeconds)
    }

    private func scheduleRestartForExternalRate(deviceID: AudioDeviceID, after seconds: Double) {
        externalRateRestartTask?.cancel()
        externalRateRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(5.0, seconds) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.status == .playing, self.activeOutputDevice?.deviceID == deviceID,
                  let rate = self.deviceManager.currentNominalSampleRate(deviceID: deviceID),
                  abs(rate - self.currentOutputSampleRate) >= 1.0 else { return }
            self.restartForExternalRate()
        }
    }

    private func wireDeviceHotPlug() {
        deviceManager.onDefaultDeviceChanged = { [weak self] newDefault in
            Task { @MainActor in
                // While the output picked in SonoKeep is away, the Mac's default stands in for it, also when it changes.
                guard let self, self.chosenOutputDeviceUID == nil else { return }
                let isActive = (self.status == .playing || self.status == .loading)
                // Taking exclusive access can make macOS move the system default elsewhere. That is not a request to switch.
                if isActive, self.isExclusiveModeActive, !self.activeOutputDeviceHasDisappeared { return }
                // A default that changes while no exclusive access is held is macOS putting it back, or the user's choice.
                self.exclusiveDefaultDeviceUID = nil
                var target = newDefault
                if isActive || self.isOtherSoundOnOutput?() == true, self.pauseOnOutputDeviceDisconnect, !self.activeOutputDeviceHasDisappeared,
                   newDefault?.uid != self.activeOutputDeviceUID {
                    // Unplugged headphones move the default a moment before they vanish from the device list.
                    // Wait for that, so music is paused rather than carried on through the speakers.
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard self.chosenOutputDeviceUID == nil else { return }
                    target = self.deviceManager.defaultOutputDevice()
                }
                self.applyResolvedOutputDeviceChange(target)
            }
        }

        deviceManager.onDeviceAliveChanged = { [weak self] deviceID, isAlive in
            Task { @MainActor in
                guard let self, !isAlive else { return }
                if self.activeOutputDevice?.deviceID == deviceID {
                    self.handleActiveDeviceLost()
                }
            }
        }

        deviceManager.onNominalSampleRateChanged = { [weak self] deviceID, newRate in
            Task { @MainActor in
                guard let self, self.activeOutputDevice?.deviceID == deviceID else { return }
                let differsFromStream = abs(newRate - self.currentOutputSampleRate) >= 1.0
                switch self.status {
                case .loading:
                    // `playInternal` is choosing the rate right now and reads the result back itself.
                    return
                case .playing where differsFromStream:
                    // Another app changed the device. The open stream, feeder and DSP all still run at the old rate.
                    // Reopen at most once every few seconds, so two apps can never fight over the rate in a loop.
                    // Until then everything stays at the old rate, which matches the open stream.
                    let wait = self.lastExternalRateRestart.map { 5.0 - Date().timeIntervalSince($0) } ?? 0
                    if wait > 0 {
                        self.scheduleRestartForExternalRate(deviceID: deviceID, after: wait)
                    } else {
                        self.restartForExternalRate()
                    }
                    return
                case .paused where differsFromStream:
                    self.teardownOutputStreamsOnly(releaseHog: true)
                    self.needsOutputRebuildOnResume = true
                default:
                    break
                }
                self.currentOutputSampleRate = max(8000.0, newRate)
                self.currentOutputLatencySeconds = self.deviceManager.totalOutputLatencySeconds(
                    deviceID: deviceID,
                    sampleRate: self.currentOutputSampleRate
                )
                self.syncDSPSampleRates(to: self.currentOutputSampleRate)
                self.benchProbe.reset(track: self.currentTrack?.id, generation: self.playbackGeneration)
                self.refreshBitPerfectAndSignalPath()
            }
        }

        deviceManager.onDevicesChangedInternal = { [weak self] devices in
            Task { @MainActor in
                guard let self else { return }
                if let activeUID = self.activeOutputDeviceUID {
                    if let refreshed = devices.first(where: { $0.uid == activeUID }) {
                        if let known = self.activeOutputDevice, known.deviceID != refreshed.deviceID {
                            // Gone and back before anyone looked. The stream still belongs to the old number, so it is silent.
                            self.applyResolvedOutputDeviceChange(refreshed)
                        } else {
                            self.activeOutputDevice = refreshed
                        }
                    } else {
                        self.handleActiveDeviceLost()
                    }
                } else if self.pinnedOutputDeviceUID == nil,
                          let def = devices.first(where: \.isDefault) ?? devices.first {
                    self.applyResolvedOutputDeviceChange(def)
                }
            }
        }
    }

    /// True once the device being played to has been unplugged, whichever notification noticed first.
    private var activeOutputDeviceHasDisappeared: Bool {
        guard let device = activeOutputDevice else { return false }
        return !deviceManager.isDeviceAlive(deviceID: device.deviceID)
            || deviceManager.device(forUID: device.uid) == nil
    }

    private func applyResolvedOutputDeviceChange(_ newDevice: AudioDeviceInfo?) {
        let changed = (newDevice?.uid != activeOutputDeviceUID || newDevice?.deviceID != activeOutputDevice?.deviceID)
        guard changed else { return }

        if status == .playing || status == .loading, activeOutputDeviceHasDisappeared {
            handleActiveDeviceLost()
            return
        }
        if activeOutputDeviceHasDisappeared { onOutputDeviceDisappeared?(activeOutputDevice?.name) }

        let wasPlaying = (status == .playing)
        let wasPaused = (status == .paused)
        let interruptedLoad = (status == .loading) ? loadingRequest : nil
        let savedTrack = currentTrack
        let savedPos = positionForRestart

        deviceManager.releaseAllHogModes()
        isExclusiveModeActive = false

        activeOutputDevice = newDevice
        activeOutputDeviceUID = newDevice?.uid
        currentOutputSampleRate = max(8000.0, newDevice?.nominalSampleRate ?? 44_100.0)
        directHALRejectedForCurrentTrack = false
        clippingDetector.reset()
        clippingMetrics = .zero
        benchProbe.stopListening()
        benchProbe.reset(track: savedTrack?.id, generation: playbackGeneration)
        syncDSPSampleRates(to: currentOutputSampleRate)

        if let dev = newDevice {
            deviceManager.monitorDeviceAlive(deviceID: dev.deviceID)
            isApplyingInternalEQUpdate = true
            applyEffectiveDeviceAudioOverrides(forUID: dev.uid)
            isApplyingInternalEQUpdate = false
        } else {
            deviceManager.stopMonitoringDeviceAlive()
            isApplyingInternalEQUpdate = true
            applyEffectiveDeviceAudioOverrides(forUID: nil)
            isApplyingInternalEQUpdate = false
        }

        if wasPlaying, let track = savedTrack {
            guard newDevice != nil else {
                stop()
                return
            }
            restartPlayback(track: track, at: savedPos)
        } else if let interruptedLoad {
            guard newDevice != nil else {
                stop()
                return
            }
            restartInterruptedLoad(interruptedLoad)
        } else if wasPaused {
            teardownOutputStreamsOnly(releaseHog: true)
            needsOutputRebuildOnResume = true
            refreshBitPerfectAndSignalPath()
        } else {
            refreshBitPerfectAndSignalPath()
        }
    }

    @inline(never)
    private func resolveFallbackOutputDevice(excluding lostDeviceID: AudioDeviceID?) -> AudioDeviceInfo? {
        guard let candidate = deviceManager.defaultOutputDevice() else {
            return nil
        }
        if candidate.deviceID == lostDeviceID || !deviceManager.isDeviceAlive(deviceID: candidate.deviceID) {
            return deviceManager.enumerateOutputDevices().first {
                $0.deviceID != lostDeviceID && deviceManager.isDeviceAlive(deviceID: $0.deviceID)
            }
        }
        return candidate
    }

    internal func handleActiveDeviceLost() {
        onOutputDeviceDisappeared?(activeOutputDevice?.name)
        exclusiveDefaultDeviceUID = nil
        let interruptedLoad = (status == .loading) ? loadingRequest : nil
        let wasPlaying = (status == .playing) || interruptedLoad != nil
        let wasPaused = (status == .paused)
        let savedTrack = interruptedLoad?.track ?? currentTrack
        let savedPos = interruptedLoad.map { pendingLoadSeekSeconds ?? $0.startSeconds } ?? positionForRestart
        // Pause was pressed while the song was still opening. It must not start on another output then.
        let isPauseWanted = interruptedLoad != nil && isPauseRequestedWhileLoading
        if interruptedLoad != nil {
            // Invalidate the load still opening the lost device.
            playbackGeneration &+= 1
            loadingRequest = nil
            pendingLoadSeekSeconds = nil
            isPauseRequestedWhileLoading = false
        }
        let lostDeviceID = activeOutputDevice?.deviceID
        let lostDeviceName = activeOutputDevice?.name

        deviceManager.stopMonitoringNominalSampleRate()
        deviceManager.stopMonitoringDeviceAlive()
        stopReaderAndEngine(releaseHog: true)
        // Nothing sounds until a song starts again, and that starts it too. Paused, it ran on 50 times a second.
        stopRenderEventTimer()

        let fallback = resolveFallbackOutputDevice(excluding: lostDeviceID)

        activeOutputDevice = fallback
        activeOutputDeviceUID = fallback?.uid
        // The correction for the headphones that were pulled out must not stay on the speakers.
        takeSettings(ofOutput: fallback?.uid)
        currentOutputSampleRate = fallback?.nominalSampleRate ?? 44_100.0
        directHALRejectedForCurrentTrack = false
        clippingDetector.reset()
        clippingMetrics = .zero
        benchProbe.reset(track: savedTrack?.id, generation: playbackGeneration)

        guard let fb = fallback else {
            // No output device available: never hang in .playing
            isDoPActive = false
            isCurrentlyCrossfading = false
            stopPositionTimer()
            stopRenderEventTimer()
            if status != .stopped {
                setStatus(.stopped)
            }
            refreshBitPerfectAndSignalPath()
            onOutputDeviceLostStop?(lostDeviceName)
            return
        }

        deviceManager.monitorDeviceAlive(deviceID: fb.deviceID)

        if wasPlaying, let track = savedTrack {
            if pauseOnOutputDeviceDisconnect || isPauseWanted {
                // Respect office/library safety: never blast music through MacBook speakers when headphones/DAC unplug.
                currentTrack = track
                currentTimeSeconds = savedPos
                isDoPActive = false
                isCurrentlyCrossfading = false
                needsOutputRebuildOnResume = true
                stopPositionTimer()
                setStatus(.paused)
                // The next song of an album may have begun just now. The timer that would have noticed has stopped.
                pollRenderEvents()
                refreshBitPerfectAndSignalPath()
                if pauseOnOutputDeviceDisconnect { onOutputDeviceDisconnectedPause?(lostDeviceName) }
            } else {
                restartPlayback(track: track, at: savedPos)
            }
        } else if wasPaused {
            needsOutputRebuildOnResume = true
            refreshBitPerfectAndSignalPath()
        } else {
            refreshBitPerfectAndSignalPath()
        }
    }

    private func handleAVAudioEngineConfigurationChange(engineID: ObjectIdentifier) {
        guard let engine = avEngine, ObjectIdentifier(engine) == engineID else { return }

        if status == .playing, activeOutputDeviceHasDisappeared {
            handleActiveDeviceLost()
            return
        }
        if status == .playing, let track = currentTrack {
            let savedPos = positionForRestart
            if !engine.isRunning, pauseOnOutputDeviceDisconnect, pinnedOutputDeviceUID == nil,
               deviceManager.defaultOutputDevice()?.uid != activeOutputDeviceUID {
                // Unplugged headphones move the default a moment before they vanish from the device list.
                // Wait for that, so music is paused rather than carried on through the speakers.
                let generation = playbackGeneration
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self, generation == self.playbackGeneration, self.status == .playing else { return }
                    if self.activeOutputDeviceHasDisappeared {
                        self.handleActiveDeviceLost()
                    } else {
                        self.restartPlayback(track: track, at: savedPos)
                    }
                }
            } else if !engine.isRunning {
                restartPlayback(track: track, at: savedPos)
            } else {
                refreshBitPerfectAndSignalPath()
            }
        } else if status == .paused {
            teardownOutputStreamsOnly(releaseHog: false)
            needsOutputRebuildOnResume = true
            refreshBitPerfectAndSignalPath()
        }
    }

    /// A DAC can lose power during sleep and leave a stream that looks open but never asks for audio again.
    private func wireSystemWake() {
        #if os(macOS)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // USB and Bluetooth outputs take a moment to come back.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.recoverOutputAfterWake()
            }
        }
        #endif
    }

    private func recoverOutputAfterWake() {
        switch status {
        case .playing:
            guard let track = currentTrack else { return }
            let position = liveCurrentTimeSeconds
            let generation = playbackGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard let self, self.status == .playing, self.playbackGeneration == generation else { return }
                if abs(self.liveCurrentTimeSeconds - position) < 0.05 {
                    self.restartPlayback(track: track, at: position)
                }
            }
        case .paused:
            teardownOutputStreamsOnly(releaseHog: true)
            needsOutputRebuildOnResume = true
            invalidateHardwareProbeCache()
            refreshBitPerfectAndSignalPath()
        case .loading, .stopped:
            invalidateHardwareProbeCache()
        }
    }

    /// Stops playback and hands every device back the way the app found it. Call once, on quit.
    public func shutDownForTermination() {
        stop()
        // Nothing runs after this, so the fade is waited for here.
        if let output = fadingOutput {
            for _ in 0..<12 where output.isRunning && !renderState.isFadedOut { Thread.sleep(forTimeInterval: 0.005) }
            if output.isRunning { Thread.sleep(forTimeInterval: 0.015) }
            closeFadingOutput()
        }
        deviceManager.releaseAllHogModes()
        deviceManager.restoreOriginalSampleRates()
    }

    static func isSameAlbum(_ lhs: Track, _ rhs: Track) -> Bool {
        let a = lhs.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        // As on the page of the albums and for Stop After Current Album: "Blue (Disc 2)" goes on with "Blue (Disc 1)".
        if AlbumGrouper.canonicalAlbumKey(for: lhs) == AlbumGrouper.canonicalAlbumKey(for: rhs) { return true }
        guard a.caseInsensitiveCompare(b) == .orderedSame else { return false }
        let artistA = lhs.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistB = rhs.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artistA.isEmpty && !artistB.isEmpty {
            return artistA.caseInsensitiveCompare(artistB) == .orderedSame
        }
        return true
    }

    /// The reader works seconds ahead, so the next song may already be buffered or mixed in when the listener asks to
    /// stop after this one. Reading the current song again from here leaves the next one out.
    public func dropBufferedTransition() {
        guard status == .playing || status == .paused, let track = currentTrack, let feeder = currentActiveFeeder() else { return }
        let generation = playbackGeneration
        feederControlQueue.async { [weak self] in
            guard feeder.isCrossfading || feeder.currentTrack.id != track.id else { return }
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation, self.currentTrack?.id == track.id else { return }
                try? await self.seek(to: self.positionForRestart)
            }
        }
    }

    /// How fast media time moves right now, including a practice speed.
    public var effectiveMediaTimeRate: Double {
        practiceController.session.active ? effectivePracticeRatios.effectiveMediaRate : effectivePlaybackSpeedRate
    }

    /// The music may already be fading out for the old timer. That fade must not stop it once a new time is chosen.
    private func endRunningSleepFade() {
        if sleepFadeTriggered { renderState.cancelSleepFade() }
        isDoPSleepStopPending = false
        sleepFadeTriggered = false
    }

    private func updateFeederTransitionAllowance() {
        var allow = !stopAfterCurrent && !abLoop.isActive && armedPracticeLoop == nil
        if sleepTimer.mode == .endOfTrack {
            allow = false
        } else if sleepTimer.mode == .endOfAlbum {
            if let cur = currentTrack, let nxt = nextTrack {
                if !Self.isSameAlbum(cur, nxt) {
                    allow = false
                }
            } else {
                allow = false
            }
        }
        feederLock.lock()
        let feeder = activeFeeder
        feederLock.unlock()
        feeder?.setAllowTransition(allow)
    }

    private func recomputeCurrentReplayGain() {
        guard let track = currentTrack else { return }
        let bypassRG = isDoPActive || isProtectedOutputBypassingDSP || isPrivateABXAuditionActive
        let rg = ReplayGainProcessor.compute(
            track: track,
            settings: replayGainSettings,
            isSequentialAlbumPlayback: isSequentialAlbumPlayback,
            channels: activeDecoderFormat?.channels ?? 2
        )
        currentReplayGain = rg
        replayGainProcessor.configure(
            computation: bypassRG ? .unity : rg,
            preventClipping: !bypassRG && replayGainSettings.preventClipping,
            sampleRate: currentOutputSampleRate
        )
    }

    private func refreshBitPerfectAndSignalPath() {
        // Synchronize live speed & Audio Unit protected-output bypass FIRST so `auActive` never reads stale state!
        syncLiveSpeedConfig()

        let protectedStatus = protectedOutputDSPStatus
        let devSettings = activeOutputDevice.flatMap { perDeviceSettings[$0.uid] }
        let eqActive = !protectedStatus.isBypassed && equalizer.isEffectivelyActive
        let nightActive = !protectedStatus.isBypassed && nightContourDSP.isAudioThreadActive
        let convActive = !protectedStatus.isBypassed && convolutionEngine.isAudioThreadActive
        let matrixActive = !protectedStatus.isBypassed && stereoMatrixDSP.isAudioThreadActive
        let auActive = !protectedStatus.isBypassed && audioUnitHost.isEffectivelyActive
        let effectiveReplayGain: ReplayGainComputation = (isDoPActive || protectedStatus.isBypassed || isPrivateABXAuditionActive)
            ? .unity
            : currentReplayGain
        let rgActive = effectiveReplayGain.isActive
        let effectiveCrossfeed: CrossfeedPreset = protectedStatus.isBypassed ? .off : crossfeedPreset
        let decodedRate = activeDecoderFormat?.sampleRate ?? Double(currentTrack?.sampleRate ?? 44_100)
        let rateMatches = abs(decodedRate - currentOutputSampleRate) < 1.0
        let isLosslessSource = currentTrack?.isLosslessSource ?? false
        // DoP words cannot be scaled, so only mute applies there. Every PCM path follows the real slider.
        let effectiveMuted = isMuted
        let linearVol: Float = effectiveMuted
            ? 0.0
            : (isDoPActive ? 1.0 : Self.perceptualVolumeToLinear(volume))

        let effectiveFineTrimDb = isDoPActive ? 0.0 : fineDigitalTrimDb
        let fineTrimActive = effectiveFineTrimDb <= -0.005
        let practiceActive = practiceController.session.active
        let effectiveRateForPath: Double
        let effectivePitchCentsForPath: Double
        let practiceModeForPath: PracticeDriveMode?
        let practiceBypassReasonForPath: String?
        if practiceActive {
            effectiveRateForPath = effectivePracticeRatios.effectiveMediaRate
            effectivePitchCentsForPath = effectivePracticeRatios.appliedPitchCents
            practiceModeForPath = practiceDrive.mode
            let requestedNonUnity = (try? RehearsalMath.ratios(for: practiceController.drive).isUnity) == false
            practiceBypassReasonForPath = (requestedNonUnity && protectedStatus.isBypassed) ? protectedStatus.speedBypassReason : nil
        } else {
            // `PlaybackSpeedDSP` passes the music through untouched this close to normal speed.
            effectiveRateForPath = abs(effectivePlaybackSpeedRate - 1.0) < 0.001 ? 1.0 : effectivePlaybackSpeedRate
            effectivePitchCentsForPath = (!protectedStatus.isBypassed && !preservePitchOnSpeedChange && abs(effectivePlaybackSpeedRate - 1.0) >= 0.001)
                ? (1_200.0 * log2(effectivePlaybackSpeedRate))
                : 0.0
            practiceModeForPath = nil
            practiceBypassReasonForPath = (abs(playbackSpeedRate - 1.0) >= 0.001 && protectedStatus.isBypassed) ? protectedStatus.speedBypassReason : nil
        }
        let isSpeedOrPitchAltered = abs(effectiveRateForPath - 1.0) > 1e-6 || effectivePitchCentsForPath != 0.0

        let canBeBitPerfect = (
            (devSettings?.bitPerfectEnabled ?? false) &&
            isLosslessSource &&
            rateMatches &&
            !eqActive &&
            !nightActive &&
            !convActive &&
            !matrixActive &&
            !auActive &&
            !fineTrimActive &&
            effectiveCrossfeed == .off &&
            !rgActive &&
            !effectiveMuted &&
            linearVol >= 0.9999 &&
            !isCurrentlyCrossfading &&
            abs(abxGainTrimDb) < 0.005 &&
            !isSpeedOrPitchAltered &&
            (!(currentTrack?.format.isDSD ?? false) || isDoPActive)
        )
        let totalAlgorithmicDelayMs = (convActive ? convolutionEngine.latencyMilliseconds : 0.0)
            + (auActive ? audioUnitHost.totalLatencyMilliseconds : 0.0)
        renderState.setAlgorithmicDelayFrames(Int(clamped: (totalAlgorithmicDelayMs * currentOutputSampleRate / 1000.0).rounded()))
        renderState.setCrossfadingForProbe(isCurrentlyCrossfading)
        renderState.setAudioUnitsActive(auActive)
        if auActive != wereAudioUnitsActive {
            wereAudioUnitsActive = auActive
            // They run where the music is read, so what is buffered still has them, or does not have them yet.
            if !protectionReturnsOnResume { readBufferedMusicAgain() }
        }
        // Toggle bit-perfect bypass cleanly without closing or reopening the active HAL device mid-track!
        renderState.setBitPerfectAllowed(canBeBitPerfect || isDoPActive)

        guard let track = currentTrack else {
            let empty = SignalPathInfo()
            if signalPath != empty {
                signalPath = empty
                notifySignalPathChanged(empty)
            }
            return
        }

        let verifiedHW: AudioHALVerifiedHardwareState?
        let verifiedRate: Double?
        if let hal = halOutputStream {
            verifiedHW = hal.verifiedHardwareState
            verifiedRate = verifiedHW?.verifiedNominalSampleRate ?? activeOutputDevice?.nominalSampleRate
        } else if let devID = activeOutputDevice?.deviceID {
            let expectedRate = currentOutputSampleRate
            if let cached = cachedHardwareProbe,
               cached.deviceID == devID,
               abs(cached.expectedRate - expectedRate) < 1.0 {
                verifiedHW = cached.state
                verifiedRate = cached.verifiedRate ?? activeOutputDevice?.nominalSampleRate
            } else {
                // Never stall @MainActor with ~120ms synchronous CoreAudio HAL IPC during DSP/volume toggles.
                // Use the known device rate immediately and refresh verified HAL state asynchronously.
                verifiedHW = nil
                verifiedRate = activeOutputDevice?.nominalSampleRate
                scheduleBackgroundHardwareProbe(deviceID: devID, expectedRate: expectedRate)
            }
        } else {
            verifiedHW = nil
            verifiedRate = nil
        }

        let auSlots = audioUnitHost.currentSlots
        let activeAUCount = auActive ? auSlots.filter { !$0.isBypassed && !$0.status.isFailed }.count : 0
        let auBypassedReason = (!auSlots.isEmpty && protectedStatus.isBypassed) ? protectedStatus.audioUnitsBypassReason : nil

        let nightSummary: String? = nightActive
            ? String(localized: "ISO 226 · Bass \(shownNumber("%+.1f", nightContourSettings.computedBassBoostDb)) dB · Treble \(shownNumber("%+.1f", nightContourSettings.computedTrebleBoostDb)) dB (≈\(String(format: "%.0f", nightContourSettings.estimatedSPLdB)) dB SPL)")
            : nil

        let ctx = SignalPathContext(
            track: track,
            decoderFormat: activeDecoderFormat,
            outputDevice: activeOutputDevice,
            deviceSettings: devSettings,
            outputSampleRate: currentOutputSampleRate,
            replayGain: effectiveReplayGain,
            eqActive: !protectedStatus.isBypassed && equalizer.isEqualizerActive,
            eqDescription: equalizer.isComparing ? String(localized: "Compare A/B") : (equalizer.activePresetName ?? activeEQPresetName),
            autoEQRouteSummary: activeAutoEQRouteSummary,
            headphoneProfileName: !protectedStatus.isBypassed && equalizer.isHeadphoneCorrectionActive
                ? equalizer.headphoneProfile?.name : nil,
            audioUnitsActiveCount: activeAUCount,
            audioUnitsLatencyMs: audioUnitHost.totalLatencyMilliseconds,
            audioUnitsBypassedReason: auBypassedReason,
            convolutionName: convActive ? convolutionEngine.currentSettings.effectiveDisplayName : nil,
            convolutionLatencyMs: convActive ? convolutionEngine.latencyMilliseconds : 0,
            stereoMatrixSummary: matrixActive ? stereoMatrixDSP.currentSettings.activeSummary : nil,
            crossfeedPreset: effectiveCrossfeed,
            volumeLinear: linearVol,
            isExclusiveModeActive: isExclusiveModeActive,
            isDoPActive: isDoPActive,
            isCrossfading: isCurrentlyCrossfading,
            isDirectHALOutput: isDirectHALOutputActive,
            directHALFormat: halOutputStream?.activeFormat,
            verifiedHardwareState: verifiedHW,
            verifiedHardwareSampleRate: verifiedRate,
            playbackRate: effectiveRateForPath,
            appliedPitchCents: effectivePitchCentsForPath,
            practiceMode: practiceModeForPath,
            practiceSpeedBypassReason: practiceBypassReasonForPath,
            nightContourSummary: nightSummary,
            fineDigitalTrimDb: effectiveFineTrimDb,
            clippingMetrics: clippingMetrics,
            abxGainTrimDb: isDoPActive ? 0.0 : abxGainTrimDb,
            // The same condition as in `recomputeCurrentReplayGain`.
            limiterEnabled: !isDoPActive && !protectedStatus.isBypassed && !isPrivateABXAuditionActive
                && replayGainSettings.preventClipping,
            isSleepFading: sleepFadeTriggered && !isDoPActive
        )
        let built = SignalPathBuilder.build(context: ctx)
        if built != signalPath {
            signalPath = built
            notifySignalPathChanged(built)
        }
    }

    private func invalidateHardwareProbeCache() {
        cachedHardwareProbe = nil
        hardwareProbeGeneration &+= 1
        hardwareProbeTask?.cancel()
        hardwareProbeTask = nil
    }

    private func scheduleBackgroundHardwareProbe(deviceID: AudioDeviceID, expectedRate: Double) {
        hardwareProbeGeneration &+= 1
        let gen = hardwareProbeGeneration
        hardwareProbeTask?.cancel()
        let devManager = self.deviceManager
        hardwareProbeTask = Task { @MainActor [weak self] in
            let (state, rate) = await Task.detached(priority: .utility) {
                let state = AudioHALOutputStream.readVerifiedHardwareState(
                    deviceID: deviceID,
                    expectedRate: expectedRate
                )
                let rate = state.verifiedNominalSampleRate ?? devManager.currentNominalSampleRate(deviceID: deviceID)
                return (state, rate)
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.hardwareProbeGeneration == gen,
                  self.activeOutputDevice?.deviceID == deviceID,
                  abs(self.currentOutputSampleRate - expectedRate) < 1.0 else { return }
            let probe = CachedHardwareProbe(
                deviceID: deviceID,
                expectedRate: expectedRate,
                state: state,
                verifiedRate: rate
            )
            guard self.cachedHardwareProbe != probe else { return }
            self.cachedHardwareProbe = probe
            self.refreshBitPerfectAndSignalPath()
        }
    }

    /// For tests: what still wakes the Mac for the player.
    internal var isRenderEventTimerRunning: Bool { renderEventTimer != nil }
    internal var readerRestsForTesting: UInt64 { activeReaderSession?.rests.load(ordering: .relaxed) ?? 0 }

    internal func pollRenderEvents() {
        pollRenderEvents(privateCompletionAlreadyConsumed: false)
    }

    private func pollRenderEvents(privateCompletionAlreadyConsumed: Bool) {
        renderState.drainEvents()
        if practiceController.drain(
            renderState.practiceMarkerOutRing,
            generation: playbackGeneration,
            trackID: currentTrack?.id
        ) {
            practicePassIndex = practiceController.passIndex
            if !isProtectedOutputBypassingDSP,
               let updated = try? RehearsalMath.ratios(for: practiceController.drive) {
                effectivePracticeRatios = updated
                refreshBitPerfectAndSignalPath()
            }
        }
        if privateCompletionAlreadyConsumed || renderState.privatePCMSource.consumeNaturalCompletion() {
            benchProbe.stopListening()
            cleanupPrivateReplayOutputIfIdle()
            onPrivatePreviewCompleted?()
        }
    }

    private func startRenderEventTimer() {
        guard renderEventTimer == nil else { return }
        let state = renderState
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self, weak state] _ in
            guard self != nil, let state else { return }
            let hasEvents = state.hasPendingRenderEvents
            let privateCompleted = state.privatePCMSource.consumeNaturalCompletion()
            guard hasEvents || privateCompleted else { return }
            Task { @MainActor [weak self] in
                self?.pollRenderEvents(privateCompletionAlreadyConsumed: privateCompleted)
            }
        }
        timer.tolerance = 0.005
        // Common modes: an open menu or a window drag must not hold up the next track.
        RunLoop.main.add(timer, forMode: .common)
        renderEventTimer = timer
    }

    private func stopRenderEventTimer() {
        renderEventTimer?.invalidate()
        renderEventTimer = nil
    }

    private func startPositionTimer() {
        positionTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.status == .playing else { return }
                let pos = self.liveCurrentTimeSeconds
                self.currentTimeSeconds = pos
                self.notifyPositionUpdated(pos, self.durationSeconds)

                // A-B loop wraps sample-accurately inside GaplessStreamFeeder; only seek if user placed B behind already-buffered audio
                // (Skip when Wave M rehearsal loop is armed, as PracticePassProcessor owns the wrap clock sample-accurately.)
                if self.armedPracticeLoop == nil,
                   self.abLoop.isActive,
                   !self.isABLoopSeeking,
                   let loopA = self.abLoop.pointASeconds,
                   let loopB = self.abLoop.pointBSeconds,
                   pos > loopB + 0.15 {
                    self.isABLoopSeeking = true
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        defer { self.isABLoopSeeking = false }
                        try? await self.seek(to: loopA)
                    }
                    return
                }

                // What is heard, not what the reader is mixing seconds ahead of it.
                let xfade = self.renderState.heardCrossfade.isAudible(at: self.ringBuffer.currentReadFrame)
                if xfade != self.isCurrentlyCrossfading {
                    self.isCurrentlyCrossfading = xfade
                    self.refreshBitPerfectAndSignalPath()
                }
                self.refreshClippingMetrics()
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        positionTimer = timer
    }

    private func stopPositionTimer() {
        positionTimer?.invalidate()
        positionTimer = nil
    }

    private func startSleepCountdownMonitor() {
        sleepCountdownTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sleepTimer.mode == .countdown,
                      let target = self.sleepTimer.targetDate else {
                    self?.sleepCountdownTimer?.invalidate()
                    self?.sleepCountdownTimer = nil
                    return
                }
                let remaining = target.timeIntervalSinceNow
                if self.isDoPActive && self.status == .playing {
                    // DoP cannot be linearly faded; pad ~30 ms of valid alternating DoP silence right at expiry
                    if remaining <= 0.04 && !self.isDoPSleepStopPending {
                        self.isDoPSleepStopPending = true
                        self.sleepFadeTriggered = true
                        let gen = self.playbackGeneration
                        self.renderState.startSleepFadeOut(durationSeconds: 0.030)
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: 40_000_000)
                            guard let self, self.isDoPSleepStopPending, self.playbackGeneration == gen else { return }
                            self.isDoPSleepStopPending = false
                            self.stopForSleepTimer()
                        }
                    }
                    return
                }

                if remaining <= self.sleepTimer.fadeOutSeconds && !self.sleepFadeTriggered {
                    self.sleepFadeTriggered = true
                    if self.status == .playing {
                        self.renderState.startSleepFadeOut(durationSeconds: max(0.5, remaining))
                    } else {
                        self.stopForSleepTimer()
                    }
                } else if remaining <= 0 {
                    self.stopForSleepTimer()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sleepCountdownTimer = timer
    }

    private func setStatus(_ newStatus: PlaybackStatus) {
        guard status != newStatus else { return }
        status = newStatus
        onPlaybackStateChanged?(newStatus)
        for cont in stateContinuations.values {
            cont.yield(newStatus)
        }
    }

    private func notifyTrackChanged(_ track: Track?) {
        onTrackChanged?(track)
        for cont in trackContinuations.values {
            cont.yield(track)
        }
    }

    private func notifyPositionUpdated(_ elapsed: Double, _ duration: Double) {
        onPositionUpdated?(elapsed, duration)
        for cont in positionContinuations.values {
            cont.yield((elapsed, duration))
        }
    }

    private func notifySignalPathChanged(_ info: SignalPathInfo) {
        onSignalPathChanged?(info)
        for cont in signalPathContinuations.values {
            cont.yield(info)
        }
    }
}
