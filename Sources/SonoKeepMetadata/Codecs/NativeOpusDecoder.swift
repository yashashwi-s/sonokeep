import Foundation
import AudioToolbox
import SonoKeepCore

/// Native in-process Ogg Opus (RFC 3533 + RFC 7845 + RFC 6716) decoder backed by
/// macOS's built-in `AudioToolbox` `AudioConverter` (`kAudioFormatOpus` -> 48 kHz Float32 PCM).
///
/// Supports exact pre-skip trimming, RFC 7845 Q7.8 output gain, end-of-stream granule trimming,
/// and sample-accurate granule-position seeking with one second of decoder preroll. Zero subprocesses.
public final class NativeOpusDecoder: @unchecked Sendable {
    public struct StreamInfo: Sendable, Equatable {
        public let sampleRate: Double
        public let channels: Int
        public let bitDepth: Int
        public let totalFrames: Int64
        public let preSkip: Int
        public let outputGainLinear: Float
        public let inputSampleRate: Int
    }

    private struct PageEntry {
        let offset: Int
        let bodyOffset: Int
        let bodyLength: Int
        let headerType: UInt8
        let granulePosition: Int64
        let segmentCount: Int
        let sequence: UInt32
        /// Something that is no page came before it.
        let isBehindDamage: Bool

        /// Some programs give every page the same number, or begin again, so only a small step forward counts.
        func isBehindLostPages(after last: UInt32?) -> Bool {
            guard !isBehindDamage, let last, last < sequence else { return isBehindDamage }
            return (2...100_000).contains(sequence - last)
        }
    }

    private struct DemuxedPacket {
        let data: Data
        /// Granule position of the Ogg page on which this packet ends (if known and >= 0).
        let pageGranule: Int64
        /// True when this is the final packet completed on its Ogg page.
        let isLastPacketOnPage: Bool
    }

    private final class ConverterFeedBox {
        var packetPtr: UnsafeMutablePointer<UInt8>?
        var packetCapacity: Int = 0
        var packetLength: Int = 0
        var packetFrames: UInt32 = 960
        var channels: UInt32 = 2
        var desc = AudioStreamPacketDescription()
        var consumed: Bool = false

        deinit {
            packetPtr?.deallocate()
        }

        func load(_ data: Data) {
            let len = data.count
            if len > packetCapacity {
                packetPtr?.deallocate()
                let newCap = max(len, 4096)
                packetPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
                packetCapacity = newCap
            }
            if len > 0, let dst = packetPtr {
                data.copyBytes(to: dst, count: len)
            }
            packetLength = len
            consumed = false
        }
    }

    private static let opusSampleRate: Double = 48_000.0
    /// One second at 48 kHz. RFC 7845 asks for 80 ms at least, but after that a jump could still be off by 0.05.
    private static let seekPrerollSamples: Int64 = 48_000
    private static let stopFeedStatus: OSStatus = 0x73746F70 // 'stop' sentinel returned when packet consumed

    public let info: StreamInfo

    private let lock = NSLock()
    private let fileData: Data
    private let serialNumber: UInt32
    private let pages: [PageEntry]
    private let firstAudioPageIndex: Int
    private let lastValidGranule: Int64
    /// What the clock of the file says at its first sample. Not 0 in the recording of a radio stream.
    private let startGranule: Int64
    /// Where the next song of a chained file begins, or the end of the file.
    private let endOffset: Int

    private var converter: AudioConverterRef?
    private let feedBox = ConverterFeedBox()

    private var currentPageIndex: Int
    private var packetQueue: [DemuxedPacket] = []
    private var pendingPacketData = Data()
    /// Where the sound up to the page to be read next ends on the clock of the file.
    private var decodedGranule: Int64
    private var lastSequence: UInt32?
    private var isBehindLostPage = false
    private var _damagedPlaces = 0
    /// The first frames behind a gap, which are decoded but not heard, and the ones of the gap itself.
    private var silentFrames = 0
    private var silenceLeft: Int64 = 0

    /// How many damaged places have been read so far. They are played as silence.
    var damagedPlaces: Int {
        lock.lock()
        defer { lock.unlock() }
        return _damagedPlaces
    }

    // Decoded interleaved Float32 FIFO buffer
    private var pcmBuffer: [Float] = []
    private var pcmReadOffset: Int = 0 // in frames

    // Stream position tracking (in output PCM frames after preSkip)
    private var _currentFrame: Int64 = 0
    private var samplesToSkip: Int64 = 0
    private var measuredConverterDelay: Int?
    private var converterPrimed: Bool = false
    private var flushedTail: Bool = false
    private var reachedEOF: Bool = false
    private var closed: Bool = false

    /// One song of a chained file, as radio recordings and joined files are: its place in the file and in the sound.
    struct Part: Sendable {
        let offset: Int
        let firstFrame: Int64
    }

    /// The songs of this file from this first one on, and the length of them all. Songs with another number of channels
    /// are left out of the length and of the sound, and so is everything behind one that cannot be read.
    func findParts() -> (parts: [Part], totalFrames: Int64) {
        var parts = [Part(offset: 0, firstFrame: 0)], total = info.totalFrames, offset = endOffset
        while offset < fileData.count, let next = try? NativeOpusDecoder(data: fileData, from: offset, fileName: "") {
            if next.info.channels == info.channels, next.info.totalFrames > 0 {
                parts.append(Part(offset: offset, firstFrame: total))
                let (sum, overflow) = total.addingReportingOverflow(next.info.totalFrames)
                total = overflow ? Int64.max : sum
            }
            offset = next.endOffset
            next.close()
        }
        return (parts, total)
    }

    /// Another song of the same file.
    func decoder(for part: Part) throws -> NativeOpusDecoder {
        try NativeOpusDecoder(data: fileData, from: part.offset, fileName: "")
    }

    public convenience init(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data: Data
        do {
            data = try SongFileBytes.whole(url)
        } catch {
            throw SonoKeepError.corruptFile("Unable to read Ogg Opus file \(url.lastPathComponent): \(error.localizedDescription)")
        }
        try self.init(data: data, from: 0, fileName: url.lastPathComponent)
    }

    private init(data: Data, from songOffset: Int, fileName: String) throws {
        guard data.count - songOffset >= 46 else {
            throw SonoKeepError.corruptFile("Truncated Ogg Opus file: \(fileName)")
        }

        // 1. Scan all Ogg pages belonging to the first OpusHead logical bitstream.
        var parsedPages: [PageEntry] = []
        var opusSerial: UInt32?
        var pos = songOffset
        var isPastFirstPages = false, isAtNextSong = false, isBehindDamage = false

        // Locate initial "OggS" sync (allow optional leading junk up to 4 KB, e.g. ID3)
        let maxSyncScan = min(data.count - 27, songOffset + 4096)
        while pos <= maxSyncScan {
            if data[pos] == 0x4F && data[pos + 1] == 0x67 && data[pos + 2] == 0x67 && data[pos + 3] == 0x53 {
                break
            }
            pos += 1
        }

        // The last page may say a wrong size, so the next whole one is searched right behind its beginning.
        var lastPage = pos - 1
        func goOnBehindDamage() -> Bool {
            guard let next = OggOpusCodec.nextWholePage(in: data, from: lastPage + 1) else { return false }
            pos = next
            isBehindDamage = true
            return true
        }

        while pos + 27 <= data.count {
            guard data[pos] == 0x4F,
                  data[pos + 1] == 0x67,
                  data[pos + 2] == 0x67,
                  data[pos + 3] == 0x53 else {
                if goOnBehindDamage() { continue }
                break
            }
            let version = data[pos + 4]
            guard version == 0 else {
                if goOnBehindDamage() { continue }
                break
            }
            let headerType = data[pos + 5]
            let granuleRaw = Self.readUInt64LE(data, at: pos + 6)
            let granule = (granuleRaw == UInt64.max) ? Int64(-1) : Int64(bitPattern: granuleRaw)
            let serial = Self.readUInt32LE(data, at: pos + 14)
            let segCount = Int(data[pos + 26])
            let segTableEnd = pos + 27 + segCount
            guard segTableEnd <= data.count else {
                if goOnBehindDamage() { continue }
                break
            }

            var bodyLen = 0
            for s in 0..<segCount {
                bodyLen += Int(data[pos + 27 + s])
            }
            guard segTableEnd + bodyLen <= data.count else {
                if goOnBehindDamage() { continue }
                break
            }
            lastPage = pos

            if (headerType & 0x02) == 0 {
                isPastFirstPages = true
            } else if isPastFirstPages, opusSerial != nil, Self.isWhole(data, pageAt: pos, bodyOffset: segTableEnd, bodyLength: bodyLen) {
                isAtNextSong = true
                break // The next song of a chained file begins here.
            }

            if opusSerial == nil {
                if (headerType & 0x02) != 0,
                   bodyLen >= 19,
                   Self.matchesASCII(data, at: segTableEnd, "OpusHead") {
                    opusSerial = serial
                } else {
                    pos = segTableEnd + bodyLen
                    continue
                }
            }

            if serial == opusSerial {
                parsedPages.append(PageEntry(
                    offset: pos,
                    bodyOffset: segTableEnd,
                    bodyLength: bodyLen,
                    headerType: headerType,
                    granulePosition: granule,
                    segmentCount: segCount,
                    sequence: Self.readUInt32LE(data, at: pos + 18),
                    isBehindDamage: isBehindDamage
                ))
                isBehindDamage = false
            }

            pos = segTableEnd + bodyLen
        }

        guard let targetSerial = opusSerial, !parsedPages.isEmpty else {
            throw SonoKeepError.corruptFile("Missing valid OpusHead Ogg stream in \(fileName)")
        }

        // 2. Reassemble header packets (Packet 0 = OpusHead, Packet 1 = OpusTags).
        var headerPackets: [Data] = []
        var curPkt = Data()
        var pageIdx = 0
        var audioStartPageIdx = parsedPages.count

        while pageIdx < parsedPages.count && headerPackets.count < 2 {
            let p = parsedPages[pageIdx]
            if (p.headerType & 0x01) == 0 && !curPkt.isEmpty {
                headerPackets.append(curPkt)
                curPkt.removeAll(keepingCapacity: true)
                if headerPackets.count >= 2 { break }
            }
            var bodyPos = p.bodyOffset
            for s in 0..<p.segmentCount {
                let segLen = Int(data[p.offset + 27 + s])
                curPkt.append(data[bodyPos..<(bodyPos + segLen)])
                bodyPos += segLen
                if segLen < 255 {
                    headerPackets.append(curPkt)
                    curPkt.removeAll(keepingCapacity: true)
                    if headerPackets.count >= 2 {
                        break
                    }
                }
            }
            pageIdx += 1
        }
        audioStartPageIdx = pageIdx

        guard headerPackets.count >= 2 else {
            throw SonoKeepError.corruptFile("Incomplete Ogg Opus headers in \(fileName)")
        }

        let headPacket = headerPackets[0]
        guard headPacket.count >= 19,
              Self.matchesASCII(headPacket, at: 0, "OpusHead") else {
            throw SonoKeepError.corruptFile("Invalid OpusHead packet in \(fileName)")
        }

        let headVersion = headPacket[8]
        guard (headVersion & 0xF0) == 0 else {
            throw SonoKeepError.unsupportedFormat("Unsupported Opus major version \(headVersion >> 4)")
        }

        let channels = Int(headPacket[9])
        guard channels >= 1 && channels <= 2 else {
            // AudioConverter kAudioFormatOpus supports single-stream mono/stereo (mapping family 0).
            throw SonoKeepError.unsupportedFormat("Unsupported Opus channel count \(channels) (supported: 1-2 channels)")
        }

        let preSkip = Int(Self.readUInt16LE(headPacket, at: 10))
        let inputSampleRate = Int(Self.readUInt32LE(headPacket, at: 12))
        let outputGainQ78 = Int16(bitPattern: Self.readUInt16LE(headPacket, at: 16))
        let mappingFamily = headPacket[18]
        guard mappingFamily == 0 else {
            throw SonoKeepError.unsupportedFormat("Unsupported Opus channel mapping family \(mappingFamily)")
        }

        let tagsPacket = headerPackets[1]
        guard tagsPacket.count >= 8,
              Self.matchesASCII(tagsPacket, at: 0, "OpusTags") else {
            throw SonoKeepError.corruptFile("Missing OpusTags header in \(fileName)")
        }

        // Output gain linear scale factor: 10^(gain / (20 * 256))
        let gainLinear: Float = outputGainQ78 == 0
            ? 1.0
            : Float(pow(10.0, Double(outputGainQ78) / (20.0 * 256.0)))

        // 3. Determine total stream duration from the final valid granule position.
        // A damaged page can name any time.
        let timed = parsedPages.lazy.reversed().filter { $0.granulePosition > 0 }
        let lastGranule = (timed.first {
            Self.isWhole(data, pageAt: $0.offset, bodyOffset: $0.bodyOffset, bodyLength: $0.bodyLength)
        } ?? timed.first)?.granulePosition ?? 0
        var beginning = Beginning()
        for p in parsedPages[audioStartPageIdx...] {
            let lacing = data[(p.offset + 27)..<p.bodyOffset]
            beginning.add(lacing: lacing, body: data[p.bodyOffset..<(p.bodyOffset + p.bodyLength)])
            if p.granulePosition >= 0 {
                beginning.end(granule: UInt64(p.granulePosition), isLastPage: (p.headerType & 0x04) != 0)
                break
            }
        }
        let start = Int64(beginning.granule)
        let totalFrames: Int64 = lastGranule > start + Int64(preSkip) ? (lastGranule - start - Int64(preSkip)) : 0

        // 4. Create macOS AudioConverter (kAudioFormatOpus -> 48 kHz Float32 interleaved PCM).
        let conv = try Self.makeOpusConverter(channels: channels)

        self.fileData = data
        self.serialNumber = targetSerial
        self.pages = parsedPages
        self.firstAudioPageIndex = audioStartPageIdx
        self.lastValidGranule = lastGranule
        self.startGranule = start
        self.endOffset = isAtNextSong ? pos : data.count
        self.converter = conv
        self.currentPageIndex = audioStartPageIdx
        self.samplesToSkip = Int64(preSkip)
        self.decodedGranule = start
        self.info = StreamInfo(
            sampleRate: Self.opusSampleRate,
            channels: channels,
            bitDepth: 32,
            totalFrames: totalFrames,
            preSkip: preSkip,
            outputGainLinear: gainLinear,
            inputSampleRate: inputSampleRate > 0 ? inputSampleRate : 48_000
        )
        self.feedBox.channels = UInt32(channels)
    }

    deinit {
        close()
    }

    public var currentFrame: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _currentFrame
    }

    public var isAtEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        let buffered = max(0, (pcmBuffer.count / info.channels) - pcmReadOffset)
        return closed || (reachedEOF && buffered == 0)
    }

    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, maxFrames > 0 else { return 0 }
        let ch = info.channels
        var written = 0

        while written < maxFrames {
            // Stop at exact stream end (trimmed to lastValidGranule - preSkip)
            if info.totalFrames > 0 && _currentFrame >= info.totalFrames {
                reachedEOF = true
                pcmBuffer.removeAll(keepingCapacity: true)
                pcmReadOffset = 0
                break
            }

            let available = (pcmBuffer.count / ch) - pcmReadOffset
            if available > 0 {
                let remainingInStream: Int
                if info.totalFrames > 0 {
                    remainingInStream = Int(min(Int64(maxFrames - written), info.totalFrames - _currentFrame))
                } else {
                    remainingInStream = maxFrames - written
                }
                let toCopy = min(available, remainingInStream)
                if toCopy > 0 {
                    pcmBuffer.withUnsafeBufferPointer { src in
                        let srcPtr = src.baseAddress!.advanced(by: pcmReadOffset * ch)
                        let dstPtr = interleavedBuffer.advanced(by: written * ch)
                        memcpy(dstPtr, srcPtr, toCopy * ch * MemoryLayout<Float>.size)
                    }
                    pcmReadOffset += toCopy
                    written += toCopy
                    _currentFrame += Int64(toCopy)

                    if pcmReadOffset >= (pcmBuffer.count / ch) {
                        pcmBuffer.removeAll(keepingCapacity: true)
                        pcmReadOffset = 0
                    }
                }
                continue
            }

            if reachedEOF {
                break
            }

            try decodeNextPacketLocked()
        }

        return written
    }

    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !closed else { return }

        let clampedTarget: Int64
        if info.totalFrames > 0 {
            clampedTarget = max(0, min(frame, info.totalFrames))
        } else {
            clampedTarget = max(0, min(frame, 1 << 53))
        }

        // Reset converter and buffers
        if let conv = converter {
            _ = AudioConverterReset(conv)
        }
        packetQueue.removeAll(keepingCapacity: true)
        pendingPacketData.removeAll(keepingCapacity: true)
        pcmBuffer.removeAll(keepingCapacity: true)
        pcmReadOffset = 0
        lastSequence = nil
        isBehindLostPage = false
        silentFrames = 0
        silenceLeft = 0
        converterPrimed = false
        flushedTail = false
        reachedEOF = false

        if info.totalFrames > 0 && clampedTarget >= info.totalFrames {
            _currentFrame = info.totalFrames
            reachedEOF = true
            return
        }

        if clampedTarget == 0 || firstAudioPageIndex >= pages.count {
            currentPageIndex = firstAudioPageIndex
            samplesToSkip = Int64(info.preSkip)
            decodedGranule = startGranule
            _currentFrame = 0
            return
        }

        // Target absolute granule position including preSkip
        let targetGranule = clampedTarget + Int64(info.preSkip) + self.startGranule
        let prerollTarget = max(0, targetGranule - Self.seekPrerollSamples)

        // Find the last audio page whose granulePosition <= prerollTarget and does not start with a continued packet
        var chosenPageIdx = firstAudioPageIndex
        var startGranule = self.startGranule

        let audioPages = pages[firstAudioPageIndex...]
        let end = audioPages.firstIndex { $0.granulePosition > prerollTarget } ?? pages.count
        for idx in audioPages[..<end].indices.reversed() where pages[idx].granulePosition >= 0 {
            // Start decoding from the NEXT page after this page so its granule is our exact starting granule!
            let nextIdx = idx + 1
            if nextIdx < pages.count && (pages[nextIdx].headerType & 0x01) == 0,
               !pages[nextIdx].isBehindLostPages(after: pages[idx].sequence), isWhole(pages[idx]), isWhole(pages[nextIdx]) {
                chosenPageIdx = nextIdx
                startGranule = pages[idx].granulePosition
                break
            }
        }

        currentPageIndex = chosenPageIdx
        decodedGranule = startGranule
        samplesToSkip = max(0, targetGranule - startGranule)
        _currentFrame = clampedTarget
    }

    public func close() {
        lock.lock()
        closed = true
        let conv = converter
        converter = nil
        pcmBuffer.removeAll(keepingCapacity: false)
        packetQueue.removeAll(keepingCapacity: false)
        pendingPacketData.removeAll(keepingCapacity: false)
        lock.unlock()

        if let conv {
            AudioConverterDispose(conv)
        }
    }

    // MARK: - Internal Decoding

    private func decodeNextPacketLocked() throws {
        guard let conv = converter else {
            reachedEOF = true
            return
        }

        while packetQueue.isEmpty && silenceLeft == 0 && currentPageIndex < pages.count {
            enqueuePagePacketsLocked(at: currentPageIndex)
            currentPageIndex += 1
        }

        if silenceLeft > 0 {
            let dropped = min(silenceLeft, samplesToSkip)
            samplesToSkip -= dropped
            let count = min(silenceLeft - dropped, 48_000)
            silenceLeft -= dropped + count
            pcmBuffer = [Float](repeating: 0, count: Int(count) * info.channels)
            pcmReadOffset = 0
            return
        }

        if packetQueue.isEmpty {
            // Flush converter's internal MDCT overlap latency (typically 120 samples) once at EOF
            // if we still owe frames before totalFrames.
            if !flushedTail,
               let delay = measuredConverterDelay, delay > 0,
               (info.totalFrames == 0 || _currentFrame < info.totalFrames) {
                flushedTail = true
                // Standard 3-byte Opus silence packet (20 ms CELT silence, TOC=0xF8)
                let silencePacket = Data([0xF8, 0xFF, 0xFE])
                decodeOpusPacketLocked(silencePacket, converter: conv, isFlush: true, flushLimit: delay)
                return
            }
            reachedEOF = true
            return
        }

        let pkt = packetQueue.removeFirst()
        guard !pkt.data.isEmpty else { return }
        decodeOpusPacketLocked(pkt.data, converter: conv, isFlush: false, flushLimit: nil)
    }

    private func decodeOpusPacketLocked(
        _ packet: Data,
        converter conv: AudioConverterRef,
        isFlush: Bool,
        flushLimit: Int?
    ) {
        let expectedFrames = Self.opusPacketFrameCount(packet)
        guard expectedFrames > 0 && expectedFrames <= 5760 else { return }

        let ch = info.channels
        feedBox.load(packet)
        feedBox.packetFrames = expectedFrames
        feedBox.channels = UInt32(ch)

        var outFrames = expectedFrames
        var tempPCM = [Float](repeating: 0, count: Int(expectedFrames) * ch)

        let status: OSStatus = tempPCM.withUnsafeMutableBytes { rawBuf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(ch),
                    mDataByteSize: outFrames * UInt32(ch * MemoryLayout<Float>.size),
                    mData: rawBuf.baseAddress
                )
            )
            return AudioConverterFillComplexBuffer(
                conv,
                Self.audioConverterInputProc,
                Unmanaged.passUnretained(feedBox).toOpaque(),
                &outFrames,
                &abl,
                nil
            )
        }

        // AudioConverter returns either noErr or our sentinel stopFeedStatus when the single packet is drained
        guard status == noErr || status == Self.stopFeedStatus else {
            return
        }

        var producedFrames = Int(outFrames)
        if isFlush, let limit = flushLimit {
            producedFrames = min(producedFrames, limit)
        }

        // On the very first packet after init or reset, measure AudioConverter's internal priming delay
        // (macOS Opus converter internally absorbs 120 samples = 2.5 ms MDCT overlap latency).
        // Subtract that already-absorbed delay from samplesToSkip so preSkip & seeking are sample-exact!
        if !converterPrimed {
            converterPrimed = true
            let absorbed = max(0, Int(expectedFrames) - producedFrames)
            measuredConverterDelay = absorbed
            if silentFrames > 0, Int64(absorbed) > samplesToSkip {
                // The sound behind lost pages has to come at its time.
                pcmBuffer += [Float](repeating: 0, count: (absorbed - Int(samplesToSkip)) * ch)
            }
            if absorbed > 0 && samplesToSkip > 0 {
                samplesToSkip = max(0, samplesToSkip - Int64(absorbed))
            }
        }

        guard producedFrames > 0 else { return }

        // Apply RFC 7845 output gain if non-unity
        let gain = info.outputGainLinear
        if abs(gain - 1.0) > 1e-6 {
            let totalSamples = producedFrames * ch
            for i in 0..<totalSamples {
                tempPCM[i] *= gain
            }
        }

        if silentFrames > 0 {
            let quiet = min(silentFrames, producedFrames)
            for i in 0..<(quiet * ch) { tempPCM[i] = 0 }
            silentFrames -= quiet
        }

        // Discard pre-skip / seek preroll frames
        var startFrame = 0
        if samplesToSkip > 0 {
            let drop = Int(min(Int64(producedFrames), samplesToSkip))
            samplesToSkip -= Int64(drop)
            startFrame = drop
        }

        let keepFrames = producedFrames - startFrame
        if keepFrames > 0 {
            if pcmReadOffset > 0 && pcmReadOffset >= (pcmBuffer.count / ch) {
                pcmBuffer.removeAll(keepingCapacity: true)
                pcmReadOffset = 0
            }
            let startSample = startFrame * ch
            let endSample = producedFrames * ch
            pcmBuffer.append(contentsOf: tempPCM[startSample..<endSample])
        }
    }

    private func enqueuePagePacketsLocked(at index: Int) {
        let p = pages[index]
        // Damaged sound would be loud noise.
        guard isWhole(p) else {
            isBehindLostPage = true
            pendingPacketData.removeAll(keepingCapacity: true)
            return
        }
        var isAfterGap = isBehindLostPage || p.isBehindLostPages(after: lastSequence)
        lastSequence = p.sequence
        isBehindLostPage = false
        if isAfterGap { pendingPacketData.removeAll(keepingCapacity: true) }
        var isWithoutBeginning = isAfterGap && (p.headerType & 0x01) != 0
        if (p.headerType & 0x01) == 0 && !pendingPacketData.isEmpty {
            // Unterminated packet from a damaged prior page: flush it before starting fresh
            pendingPacketData.removeAll(keepingCapacity: true)
        }

        var bodyPos = p.bodyOffset
        var completedOnPage: [Data] = []
        for s in 0..<p.segmentCount {
            let segLen = Int(fileData[p.offset + 27 + s])
            guard bodyPos + segLen <= fileData.count else { break }
            if segLen > 0 {
                pendingPacketData.append(fileData[bodyPos..<(bodyPos + segLen)])
            }
            bodyPos += segLen
            if segLen < 255 {
                if isWithoutBeginning {
                    isWithoutBeginning = false
                    pendingPacketData.removeAll(keepingCapacity: true)
                } else if !pendingPacketData.isEmpty {
                    completedOnPage.append(pendingPacketData)
                    pendingPacketData = Data()
                }
            }
        }

        if isWithoutBeginning {
            // Nothing begins on this page, and the next one goes on with the same packet.
            pendingPacketData.removeAll(keepingCapacity: true)
            isBehindLostPage = true
            isAfterGap = false
        }
        let samples = completedOnPage.reduce(Int64(0)) { $0 + Int64(Self.opusPacketFrameCount($1)) }
        if isAfterGap {
            _damagedPlaces += 1
            // What the decoder remembers from before the gap does not fit: the first sound would be much too loud. It starts
            // anew, and as at any other start its first 80 ms are not for listening.
            if let conv = converter { _ = AudioConverterReset(conv) }
            converterPrimed = false
            silentFrames = 3_840
            // The page says where its sound ends, so everything behind the gap stays in its place. The limit is for files
            // made to never end.
            if p.granulePosition >= 0 {
                silenceLeft = min(max(0, p.granulePosition.subtractingReportingOverflow(samples + decodedGranule).partialValue), 3_600 * 48_000)
                decodedGranule += silenceLeft
            }
        }
        decodedGranule += samples
        for (i, pktData) in completedOnPage.enumerated() {
            packetQueue.append(DemuxedPacket(
                data: pktData,
                pageGranule: p.granulePosition,
                isLastPacketOnPage: i == completedOnPage.count - 1
            ))
        }
    }

    private func isWhole(_ page: PageEntry) -> Bool {
        Self.isWhole(fileData, pageAt: page.offset, bodyOffset: page.bodyOffset, bodyLength: page.bodyLength)
    }

    private static func isWhole(_ data: Data, pageAt offset: Int, bodyOffset: Int, bodyLength: Int) -> Bool {
        var page = Data(data[offset..<(bodyOffset + bodyLength)])
        page.replaceSubrange(22..<26, with: [0, 0, 0, 0])
        return OggOpusCodec.oggCRC32(page) == readUInt32LE(data, at: offset + 22)
    }

    // MARK: - AudioConverter Callback & Helpers

    private static let audioConverterInputProc: AudioConverterComplexInputDataProc = {
        _, ioNumberDataPackets, ioData, outDataPacketDescription, inUserData in
        guard let inUserData else {
            ioNumberDataPackets.pointee = 0
            return stopFeedStatus
        }
        let box = Unmanaged<ConverterFeedBox>.fromOpaque(inUserData).takeUnretainedValue()
        if box.consumed {
            ioNumberDataPackets.pointee = 0
            return stopFeedStatus
        }
        box.consumed = true
        guard let ptr = box.packetPtr, box.packetLength > 0 else {
            ioNumberDataPackets.pointee = 0
            return stopFeedStatus
        }
        ioNumberDataPackets.pointee = 1
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = box.channels
        ioData.pointee.mBuffers.mDataByteSize = UInt32(box.packetLength)
        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(ptr)
        if let outDescPtr = outDataPacketDescription {
            box.desc = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: box.packetFrames,
                mDataByteSize: UInt32(box.packetLength)
            )
            outDescPtr.pointee = withUnsafeMutablePointer(to: &box.desc) { $0 }
        }
        return noErr
    }

    private static func makeOpusConverter(channels: Int) throws -> AudioConverterRef {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: opusSampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 960,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: opusSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var conv: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &conv)
        guard status == noErr, let converter = conv else {
            throw SonoKeepError.audioEngineError("Unable to initialize macOS CoreAudio Opus decoder (OSStatus \(status)).")
        }
        return converter
    }

    /// Finds out where the clock of a file starts: its first page with a time says how many samples are behind it, and
    /// the packets up to there say how many of them are in the file.
    struct Beginning {
        private(set) var granule: UInt64 = 0
        private var samples: UInt64 = 0
        private var openPacket: UInt64?

        mutating func add(lacing: some Sequence<UInt8>, body: Data) {
            var position = body.startIndex
            for length in lacing {
                let end = min(position + Int(length), body.endIndex)
                let packet = openPacket ?? UInt64(NativeOpusDecoder.opusPacketFrameCount(body[position..<end]))
                position = end
                openPacket = length < 255 ? nil : packet
                if length < 255 { samples += packet }
            }
        }

        /// The last page can say less than it holds, to cut the end of the song.
        mutating func end(granule last: UInt64, isLastPage: Bool) {
            if !isLastPage, last > samples { granule = min(last - samples, 1 << 62) }
        }
    }

    /// Parses RFC 6716 §3.1/§3.2 TOC byte to determine exact 48 kHz sample count for an Opus packet.
    internal static func opusPacketFrameCount(_ packet: Data) -> UInt32 {
        guard !packet.isEmpty else { return 0 }
        let toc = packet[packet.startIndex]
        let config = Int(toc >> 3)
        let samplesPerFrame: UInt32
        if config < 12 {
            // SILK-only: 10, 20, 40, 60 ms
            let table: [UInt32] = [480, 960, 1920, 2880]
            samplesPerFrame = table[config & 3]
        } else if config < 16 {
            // Hybrid: 10, 20 ms
            samplesPerFrame = (config & 1) == 0 ? 480 : 960
        } else {
            // CELT-only: 2.5, 5, 10, 20 ms
            let table: [UInt32] = [120, 240, 480, 960]
            samplesPerFrame = table[config & 3]
        }

        let code = toc & 0x03
        switch code {
        case 0:
            return samplesPerFrame
        case 1, 2:
            return samplesPerFrame * 2
        case 3:
            guard packet.count >= 2 else { return 0 }
            let frameCount = UInt32(packet[packet.startIndex + 1] & 0x3F)
            guard frameCount >= 1 && frameCount <= 48 else { return 0 }
            return samplesPerFrame * frameCount
        default:
            return 0
        }
    }

    // MARK: - Binary Helpers

    private static func matchesASCII(_ data: Data, at offset: Int, _ ascii: String) -> Bool {
        let bytes = Array(ascii.utf8)
        guard offset >= 0, offset + bytes.count <= data.count else { return false }
        for i in 0..<bytes.count {
            if data[data.startIndex + offset + i] != bytes[i] { return false }
        }
        return true
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
