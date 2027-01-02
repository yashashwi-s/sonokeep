import Foundation
import SonoKeepCore

/// DSD container format type.
public enum DSDContainerFormat: String, Sendable, Equatable {
    case dsf
    case dff
}

/// Decimation ratio for DSD-to-PCM conversion.
public enum DSDDecimationFactor: Int, Sendable, Equatable, CaseIterable {
    case factor8 = 8    // DSD64 -> 352.8 kHz, DSD128 -> 705.6 kHz
    case factor16 = 16  // DSD64 -> 176.4 kHz, DSD128 -> 352.8 kHz
    case factor32 = 32  // DSD64 -> 88.2 kHz,  DSD128 -> 176.4 kHz

    /// The factor that ends at the rate of the output, so that nothing is converted twice. If none does, the lowest PCM
    /// rate that is not below the output.
    public static func fitting(dsdRate: Int, outputRate: Double) -> DSDDecimationFactor {
        guard dsdRate > 0, outputRate > 0 else { return .factor16 }
        func rate(_ factor: DSDDecimationFactor) -> Double { Double(dsdRate) / Double(factor.rawValue) }
        if let exact = allCases.first(where: { abs(rate($0) - outputRate) < 1 }) { return exact }
        return rate(.factor32) > outputRate ? .factor32 : .factor16
    }
}

/// Output mode for `DSDDecoder`.
public enum DSDOutputMode: Sendable, Equatable {
    /// Decimates 1-bit DSD to linear PCM via a linear-phase Kaiser-windowed FIR low-pass filter.
    case pcmDecimated(factor: DSDDecimationFactor)
    /// Packs 16 DSD bits + alternating `0x05` / `0xFA` marker byte per 24-bit PCM frame (DoP v1.1).
    case dop
}

/// Parsed DSD file stream metadata.
public struct DSDFileHeader: Sendable, Equatable {
    public let container: DSDContainerFormat
    public let channelCount: Int
    public let dsdSampleRate: Int
    public let sampleCountPerChannel: UInt64   // Number of 1-bit DSD samples per channel
    public let blockSizePerChannel: Int        // DSF block size in bytes (1 for DFF)
    public let isLSBFirst: Bool                // true for DSF (bitsPerSample == 1), false for DFF
    public let dataOffset: UInt64
    public let dataByteLength: UInt64
    public let isTruncated: Bool

    public init(
        container: DSDContainerFormat,
        channelCount: Int,
        dsdSampleRate: Int,
        sampleCountPerChannel: UInt64,
        blockSizePerChannel: Int,
        isLSBFirst: Bool,
        dataOffset: UInt64,
        dataByteLength: UInt64,
        isTruncated: Bool = false
    ) {
        self.container = container
        self.channelCount = channelCount
        self.dsdSampleRate = dsdSampleRate
        self.sampleCountPerChannel = sampleCountPerChannel
        self.blockSizePerChannel = blockSizePerChannel
        self.isLSBFirst = isLSBFirst
        self.dataOffset = dataOffset
        self.dataByteLength = dataByteLength
        self.isTruncated = isTruncated
    }

    public var dsdMultiple: Int {
        DSDRate.multiple(dsdSampleRate)
    }

    public var durationSeconds: Double {
        guard dsdSampleRate > 0 else { return 0 }
        return Double(sampleCountPerChannel) / Double(dsdSampleRate)
    }

    /// Whole bytes only. A DSF can end inside a byte; its unused bits are zeros, which in DSD is not silence
    /// but full scale: a small click when the next song follows without a gap.
    public var totalBytesPerChannel: UInt64 {
        sampleCountPerChannel / 8
    }
}

/// Pure-Swift DSD (`.dsf` and `.dff`) decoder supporting:
/// 1. **DoP v1.1 (DSD over PCM)** packing (`0x05`/`0xFA` alternating marker bytes + 16 MSB-first DSD bits in 24-bit PCM at `dsdRate/16`: 176.4 kHz for DSD64, 352.8 kHz for DSD128).
/// 2. **DSD-to-PCM FIR Decimation** (8:1, 16:1, or 32:1 byte-LUT Kaiser-windowed sinc low-pass filter with bit-reversal for DSF LSB-first streams).
public final class DSDDecoder: @unchecked Sendable {
    public let url: URL
    public let header: DSDFileHeader
    public let outputMode: DSDOutputMode

    /// Output PCM sample rate (`dsdSampleRate / 16` for DoP, or `dsdSampleRate / factor` for decimated PCM).
    public let outputSampleRate: Int
    /// Output total PCM frames across the stream.
    public let totalOutputFrames: Int64

    private let fileHandle: FileHandle
    private var currentDSDByteIndex: UInt64 = 0 // Per-channel DSD byte position
    private var dopMarkerParity: Bool = false   // false -> 0x05, true -> 0xFA

    // DSF block cache
    private var cachedDSFBlockIndex: Int64 = -1
    private var cachedDSFBlockData: Data = Data()

    // DFF bulk read cache (eliminates per-frame seek+read syscalls at DSD128/DSD256)
    private static let dffBufferBytesPerChannel = 65_536
    private var cachedDFFChunkIndex: Int64 = -1
    private var cachedDFFChunkData: Data = Data()

    // Reusable per-channel scratch buffers for zero-churn bulk reads
    private var scratchChannelBytes: [[UInt8]] = []

    // FIR byte-level lookup tables (for DSD-to-PCM decimation)
    private let firByteCount: Int
    private let decimationBytesPerFrame: Int
    private let firLUT: [Float]                 // [byteIdx * 256 + byte]
    private var firWindow: [UInt8] = []         // history and new bytes of one channel in a row
    private var firHistory: [[UInt8]]           // [channel][firByteCount], chronological oldest..newest

    /// Precomputed 8-bit bit-reversal table converting DSF LSB-first bytes to MSB-first chronological order.
    public static let bitReverseTable: [UInt8] = (0..<256).map { value in
        var b = UInt8(value)
        var r: UInt8 = 0
        for _ in 0..<8 {
            r = (r << 1) | (b & 1)
            b >>= 1
        }
        return r
    }

    /// Official SACD Scarlet Book 1-bit DSD digital silence byte (50% 1s / 50% 0s, zero DC).
    private static let dsdSilenceByte: UInt8 = 0x69

    public init(url: URL, outputMode: DSDOutputMode = .pcmDecimated(factor: .factor16)) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        do {
            let parsedHeader = try Self.parseHeader(from: handle, url: url)
            self.url = url
            self.header = parsedHeader
            self.outputMode = outputMode
            self.fileHandle = handle

            switch outputMode {
            case .dop:
                self.outputSampleRate = parsedHeader.dsdSampleRate / 16
                self.decimationBytesPerFrame = 2 // 16 DSD bits = 2 bytes per PCM frame
                self.totalOutputFrames = Int64(parsedHeader.totalBytesPerChannel / 2)
                self.firByteCount = 0
                self.firLUT = []
                self.firHistory = []

            case .pcmDecimated(let factor):
                self.outputSampleRate = parsedHeader.dsdSampleRate / factor.rawValue
                self.decimationBytesPerFrame = factor.rawValue / 8 // 1, 2, or 4 bytes per PCM frame
                self.totalOutputFrames = Int64(parsedHeader.totalBytesPerChannel / UInt64(self.decimationBytesPerFrame))
                // Long enough to be flat to 20 kHz and closed where the result would fold back into the music: 384 taps
                // for DSD64 at 8:1 and 16:1, 768 at 32:1 and for higher DSD rates.
                let numBytes = factor == .factor32 || parsedHeader.dsdSampleRate > 3_100_000 ? 96 : 48
                self.firByteCount = numBytes
                self.firLUT = Self.buildKaiserFIRLookupTables(
                    numBytes: numBytes,
                    dsdSampleRate: Double(parsedHeader.dsdSampleRate),
                    outputSampleRate: Double(self.outputSampleRate)
                )
                self.firHistory = Array(
                    repeating: Array(repeating: Self.dsdSilenceByte, count: numBytes),
                    count: parsedHeader.channelCount
                )
            }
        } catch {
            try? handle.close()
            throw error
        }
    }

    deinit {
        close()
    }

    public func close() {
        try? fileHandle.close()
    }

    /// Current output PCM frame index.
    public var currentOutputFrame: Int64 {
        Int64(currentDSDByteIndex / UInt64(decimationBytesPerFrame))
    }

    public var isAtEnd: Bool {
        currentDSDByteIndex + UInt64(decimationBytesPerFrame) > header.totalBytesPerChannel
    }

    /// Indicates whether the backing DSF/DFF file was truncated on disk and clamped to available bytes.
    public var isTruncated: Bool {
        header.isTruncated
    }

    /// Next DoP marker parity (`false` -> `0x05`, `true` -> `0xFA`) for seamless gapless DSD handoffs.
    public var nextDoPMarkerParity: Bool {
        dopMarkerParity
    }

    /// Sets the next DoP marker parity (`false` -> `0x05`, `true` -> `0xFA`) to carry marker alternation across gapless DSD handoffs.
    public func setDoPMarkerParity(_ parity: Bool) {
        dopMarkerParity = parity
    }

    /// Takes over the filter's memory from the song that ends here, as if both were one recording. Without it the
    /// sound drops to nothing for a few samples at every join of a continuous album. Only right before the first read.
    public func continueFilter(after previous: DSDDecoder) {
        guard currentDSDByteIndex == 0, outputMode == previous.outputMode,
              header.dsdSampleRate == previous.header.dsdSampleRate,
              firHistory.count == previous.firHistory.count else { return }
        firHistory = previous.firHistory
    }

    /// Seeks to an output PCM frame index. The filter starts with the sound just before it, so the first samples are
    /// the same as when playing straight through. DoP marker phase follows the frame.
    public func seek(toOutputFrame frame: Int64) throws {
        let clamped = max(0, min(frame, totalOutputFrames))
        currentDSDByteIndex = UInt64(clamped) * UInt64(decimationBytesPerFrame)
        dopMarkerParity = (clamped & 1) != 0
        cachedDSFBlockIndex = -1
        cachedDFFChunkIndex = -1
        for ch in 0..<firHistory.count {
            for i in 0..<firHistory[ch].count {
                firHistory[ch][i] = Self.dsdSilenceByte
            }
        }
        let known = Int(min(UInt64(firByteCount), currentDSDByteIndex))
        guard known > 0 else { return }
        ensureScratchChannelBytes(channels: header.channelCount, byteCount: known)
        // A file that cannot be read is reported by the next read, as always.
        guard (try? readNormalizedChannelBytes(
            byteOffset: currentDSDByteIndex - UInt64(known), byteCount: known, into: &scratchChannelBytes
        )) != nil else { return }
        for ch in 0..<firHistory.count {
            for i in 0..<known {
                firHistory[ch][firByteCount - known + i] = scratchChannelBytes[ch][i]
            }
        }
    }

    public func seek(toSeconds seconds: Double) throws {
        let frame = Int64(clamped: (max(0, seconds) * Double(outputSampleRate)).rounded(.down))
        try seek(toOutputFrame: frame)
    }

    /// Packs two chronological MSB-first DSD bytes and a DoP marker (`0x05` or `0xFA`) into a 24-bit DoP word.
    @inline(__always)
    public static func packDoPSample24(marker: UInt8, firstByteMSB: UInt8, secondByteMSB: UInt8) -> UInt32 {
        (UInt32(marker) << 16) | (UInt32(firstByteMSB) << 8) | UInt32(secondByteMSB)
    }

    /// Returns a valid 24-bit DoP v1.1 digital silence word (`0x056969` or `0xFA6969`).
    @inline(__always)
    public static func dopSilenceWord24(markerParity: Bool) -> UInt32 {
        packDoPSample24(
            marker: markerParity ? 0xFA : 0x05,
            firstByteMSB: dsdSilenceByte,
            secondByteMSB: dsdSilenceByte
        )
    }

    /// Returns a Float32-encoded valid DoP v1.1 digital silence sample (`0x056969` or `0xFA6969`).
    @inline(__always)
    public static func dopSilenceFloat(markerParity: Bool) -> Float {
        dopWord24ToFloat(dopSilenceWord24(markerParity: markerParity))
    }

    /// Converts a 24-bit unsigned DoP word into IEEE-754 Float32 bit-identically
    /// (sign-extended 24-bit signed integer divided by `2^23`, preserving all 24 bits in Float32 mantissa).
    @inline(__always)
    public static func dopWord24ToFloat(_ word24: UInt32) -> Float {
        let masked = word24 & 0x00FF_FFFF
        // Sign-extend bit 23 to 32-bit signed integer
        let signed24: Int32 = (masked & 0x0080_0000) != 0
            ? Int32(bitPattern: masked | 0xFF00_0000)
            : Int32(bitPattern: masked)
        return Float(signed24) / 8_388_608.0 // 2^23 exact power-of-two exponent shift
    }

    /// Recovers the exact 24-bit unsigned DoP word from a Float32 encoded via `dopWord24ToFloat`.
    @inline(__always)
    public static func floatToDoPWord24(_ sample: Float) -> UInt32 {
        let scaled = Int32(clamped: (Double(sample) * 8_388_608.0).rounded())
        return UInt32(bitPattern: scaled) & 0x00FF_FFFF
    }

    private func ensureScratchChannelBytes(channels: Int, byteCount: Int) {
        if scratchChannelBytes.count != channels {
            scratchChannelBytes = Array(
                repeating: [UInt8](repeating: Self.dsdSilenceByte, count: byteCount),
                count: channels
            )
            return
        }
        for ch in 0..<channels {
            if scratchChannelBytes[ch].count < byteCount {
                scratchChannelBytes[ch] = [UInt8](repeating: Self.dsdSilenceByte, count: byteCount)
            }
        }
    }

    /// Reads interleaved 24-bit DoP words (`(marker << 16) | (b0 << 8) | b1`) directly when in `.dop` mode.
    public func readDoPFrames24(
        into buffer: UnsafeMutablePointer<UInt32>,
        maxFrames: Int
    ) throws -> Int {
        guard case .dop = outputMode else {
            throw SonoKeepError.audioEngineError("readDoPFrames24 requires DSDOutputMode.dop")
        }
        guard maxFrames > 0 else { return 0 }

        let channels = header.channelCount
        let remainingFrames = Int(max(0, totalOutputFrames - currentOutputFrame))
        let framesToRead = min(maxFrames, remainingFrames)
        guard framesToRead > 0 else { return 0 }

        let totalBytesNeeded = framesToRead * 2
        ensureScratchChannelBytes(channels: channels, byteCount: totalBytesNeeded)
        try readNormalizedChannelBytes(
            byteOffset: currentDSDByteIndex,
            byteCount: totalBytesNeeded,
            into: &scratchChannelBytes
        )
        currentDSDByteIndex += UInt64(totalBytesNeeded)

        for frame in 0..<framesToRead {
            let marker: UInt8 = dopMarkerParity ? 0xFA : 0x05
            dopMarkerParity.toggle()

            let byteBase = frame * 2
            let outBase = frame * channels
            for ch in 0..<channels {
                buffer[outBase + ch] = Self.packDoPSample24(
                    marker: marker,
                    firstByteMSB: scratchChannelBytes[ch][byteBase],
                    secondByteMSB: scratchChannelBytes[ch][byteBase + 1]
                )
            }
        }

        return framesToRead
    }

    /// Reads interleaved Float32 frames into `buffer`:
    /// - In `.dop` mode: bit-exact Float32-wrapped 24-bit DoP samples (marker `0x05`/`0xFA` + 16 DSD bits).
    /// - In `.pcmDecimated` mode: Kaiser-windowed FIR decimated linear PCM in `[-1.0, 1.0]`.
    public func readFrames(
        into buffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        guard maxFrames > 0 else { return 0 }
        let channels = header.channelCount
        let remainingFrames = Int(max(0, totalOutputFrames - currentOutputFrame))
        let framesToRead = min(maxFrames, remainingFrames)
        guard framesToRead > 0 else { return 0 }

        switch outputMode {
        case .dop:
            let totalBytesNeeded = framesToRead * 2
            ensureScratchChannelBytes(channels: channels, byteCount: totalBytesNeeded)
            try readNormalizedChannelBytes(
                byteOffset: currentDSDByteIndex,
                byteCount: totalBytesNeeded,
                into: &scratchChannelBytes
            )
            currentDSDByteIndex += UInt64(totalBytesNeeded)

            for frame in 0..<framesToRead {
                let marker: UInt8 = dopMarkerParity ? 0xFA : 0x05
                dopMarkerParity.toggle()
                let byteBase = frame * 2
                let outBase = frame * channels
                for ch in 0..<channels {
                    let word24 = Self.packDoPSample24(
                        marker: marker,
                        firstByteMSB: scratchChannelBytes[ch][byteBase],
                        secondByteMSB: scratchChannelBytes[ch][byteBase + 1]
                    )
                    buffer[outBase + ch] = Self.dopWord24ToFloat(word24)
                }
            }
            return framesToRead

        case .pcmDecimated:
            let stepBytes = decimationBytesPerFrame
            let historyLen = firByteCount
            let totalBytesNeeded = framesToRead * stepBytes
            ensureScratchChannelBytes(channels: channels, byteCount: totalBytesNeeded)
            try readNormalizedChannelBytes(
                byteOffset: currentDSDByteIndex,
                byteCount: totalBytesNeeded,
                into: &scratchChannelBytes
            )
            currentDSDByteIndex += UInt64(totalBytesNeeded)

            if firWindow.count < historyLen + totalBytesNeeded {
                firWindow = [UInt8](repeating: 0, count: historyLen + totalBytesNeeded)
            }
            for ch in 0..<channels {
                firWindow.withUnsafeMutableBufferPointer { window in
                    firHistory[ch].withUnsafeMutableBufferPointer { history in
                        window.baseAddress!.update(from: history.baseAddress!, count: historyLen)
                        scratchChannelBytes[ch].withUnsafeBufferPointer {
                            (window.baseAddress! + historyLen).update(from: $0.baseAddress!, count: totalBytesNeeded)
                        }
                        history.baseAddress!.update(from: window.baseAddress! + totalBytesNeeded, count: historyLen)
                    }
                    firLUT.withUnsafeBufferPointer { lut in
                        for frame in 0..<framesToRead {
                            let bytes = window.baseAddress! + (frame + 1) * stepBytes
                            var sum: Float = 0.0
                            var row = lut.baseAddress!
                            for k in 0..<historyLen {
                                sum += row[Int(bytes[k])]
                                row += 256
                            }
                            buffer[frame * channels + ch] = max(-1.0, min(1.0, sum))
                        }
                    }
                }
            }
            return framesToRead
        }
    }

    // MARK: - Low-Level DSD Byte Reading (Handles DSF Block Interleaving & Bit Reversal vs DFF Byte Interleaving)

    private func readNormalizedChannelBytes(
        byteOffset: UInt64,
        byteCount: Int,
        into destination: inout [[UInt8]]
    ) throws {
        let channels = header.channelCount
        let reverseBits = header.isLSBFirst
        let revTable = Self.bitReverseTable

        switch header.container {
        case .dsf:
            let blockSize = header.blockSizePerChannel
            let frameStride = UInt64(blockSize * channels)
            var remaining = byteCount
            var dstIdx = 0
            var curOffset = byteOffset

            while remaining > 0 {
                let blockIdx = Int64(curOffset / UInt64(blockSize))
                let inBlock = Int(curOffset % UInt64(blockSize))
                let take = min(remaining, blockSize - inBlock)

                if blockIdx != cachedDSFBlockIndex {
                    let filePos = header.dataOffset + UInt64(blockIdx) * frameStride
                    try fileHandle.seek(toOffset: filePos)
                    let blockData = try fileHandle.readChunk(upToCount: Int(frameStride))
                    cachedDSFBlockData = blockData
                    cachedDSFBlockIndex = blockIdx
                }

                cachedDSFBlockData.withUnsafeBytes { rawBuf in
                    let ptr = rawBuf.bindMemory(to: UInt8.self)
                    let available = ptr.count
                    for ch in 0..<channels {
                        let chBase = ch * blockSize + inBlock
                        for i in 0..<take {
                            let idx = chBase + i
                            let rawByte: UInt8 = idx < available ? ptr[idx] : Self.dsdSilenceByte
                            destination[ch][dstIdx + i] = reverseBits ? revTable[Int(rawByte)] : rawByte
                        }
                    }
                }

                curOffset += UInt64(take)
                dstIdx += take
                remaining -= take
            }

        case .dff:
            let chunkBytesPerCh = Self.dffBufferBytesPerChannel
            let chunkTotalBytes = chunkBytesPerCh * channels
            var remaining = byteCount
            var dstIdx = 0
            var curOffset = byteOffset

            while remaining > 0 {
                let chunkIdx = Int64(curOffset / UInt64(chunkBytesPerCh))
                let inChunk = Int(curOffset % UInt64(chunkBytesPerCh))
                let take = min(remaining, chunkBytesPerCh - inChunk)

                if chunkIdx != cachedDFFChunkIndex {
                    let filePos = header.dataOffset + UInt64(chunkIdx) * UInt64(chunkTotalBytes)
                    try fileHandle.seek(toOffset: filePos)
                    cachedDFFChunkData = try fileHandle.readChunk(upToCount: chunkTotalBytes)
                    cachedDFFChunkIndex = chunkIdx
                }

                cachedDFFChunkData.withUnsafeBytes { rawBuf in
                    let ptr = rawBuf.bindMemory(to: UInt8.self)
                    let available = ptr.count
                    for i in 0..<take {
                        let base = (inChunk + i) * channels
                        for ch in 0..<channels {
                            let idx = base + ch
                            let rawByte: UInt8 = idx < available ? ptr[idx] : Self.dsdSilenceByte
                            destination[ch][dstIdx + i] = reverseBits ? revTable[Int(rawByte)] : rawByte
                        }
                    }
                }

                curOffset += UInt64(take)
                dstIdx += take
                remaining -= take
            }
        }
    }

    // MARK: - Kaiser-Windowed Sinc FIR LUT Construction

    private static func besselI0(_ x: Double) -> Double {
        var sum = 1.0
        var term = 1.0
        let halfX = x * 0.5
        for k in 1...25 {
            term *= (halfX / Double(k))
            let sq = term * term
            sum += sq
            if sq < 1e-16 * sum { break }
        }
        return sum
    }

    /// Builds `numBytes` tables of 256 Floats in a row, each representing dot products of 8 MSB-first DSD bits
    /// (`0 -> -1.0`, `1 -> +1.0`) against a linear-phase Kaiser-windowed sinc low-pass filter.
    private static func buildKaiserFIRLookupTables(
        numBytes: Int,
        dsdSampleRate: Double,
        outputSampleRate: Double
    ) -> [Float] {
        let tapCount = numBytes * 8
        let center = Double(tapCount - 1) * 0.5
        let beta = 7.0
        let invI0Beta = 1.0 / besselI0(beta)

        // Low-pass cutoff: keep clean ultrasonic roll-off well below output Nyquist & DSD noise floor
        let targetCutoff = min(outputSampleRate * 0.40, 50_000.0)
        let fcNorm = max(0.005, min(0.45, targetCutoff / dsdSampleRate))

        var taps = [Double](repeating: 0.0, count: tapCount)
        var sum = 0.0
        for n in 0..<tapCount {
            let m = Double(n) - center
            let sinc: Double
            if abs(m) < 1e-12 {
                sinc = 2.0 * fcNorm
            } else {
                sinc = sin(2.0 * Double.pi * fcNorm * m) / (Double.pi * m)
            }
            let ratio = m / center
            let arg = max(0.0, 1.0 - ratio * ratio)
            let window = besselI0(beta * sqrt(arg)) * invI0Beta
            let h = sinc * window
            taps[n] = h
            sum += h
        }

        // Normalize to unity DC gain
        if abs(sum) > 1e-12 {
            for n in 0..<tapCount {
                taps[n] /= sum
            }
        }

        // Precompute byte-level LUT: bit 7 is earliest bit in the byte (MSB-first chronological order)
        var luts = [Float](repeating: 0.0, count: numBytes * 256)
        for byteIdx in 0..<numBytes {
            let baseTap = byteIdx * 8
            for byteVal in 0..<256 {
                var acc = 0.0
                for bitPos in 0..<8 {
                    let bit = (byteVal >> (7 - bitPos)) & 1
                    let sampleVal: Double = (bit == 1) ? 1.0 : -1.0
                    acc += sampleVal * taps[baseTap + bitPos]
                }
                luts[byteIdx * 256 + byteVal] = Float(acc)
            }
        }
        return luts
    }

    // MARK: - Binary Header Parsers (DSF & DFF)

    public static func parseHeader(at url: URL) throws -> DSDFileHeader {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try parseHeader(from: handle, url: url)
    }

    private static func parseHeader(from handle: FileHandle, url: URL) throws -> DSDFileHeader {
        try handle.seek(toOffset: 0)
        guard let magicData = try handle.read(upToCount: 4), magicData.count == 4 else {
            throw SonoKeepError.corruptFile("Empty or truncated DSD file: \(url.lastPathComponent)")
        }
        let magic = String(data: magicData, encoding: .ascii) ?? ""
        if magic == "DSD " {
            return try parseDSFHeader(from: handle, url: url)
        } else if magic == "FRM8" {
            return try parseDFFHeader(from: handle, url: url)
        } else {
            throw SonoKeepError.unsupportedFormat("Unrecognized DSD magic '\(magic)' in \(url.lastPathComponent)")
        }
    }

    /// Above DSD1024 (49.152 MHz); a higher rate means a damaged header.
    private static let maxDSDSampleRate = 50_000_000
    /// DSF files use 4,096 bytes; the limit keeps a damaged header from asking for gigabytes.
    private static let maxBlockSizePerChannel = 1 << 22

    private static func parseDSFHeader(from handle: FileHandle, url: URL) throws -> DSDFileHeader {
        let actualFileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let dsdChunk = try handle.read(upToCount: 28), dsdChunk.count == 28 else {
            throw SonoKeepError.corruptFile("Truncated DSF 'DSD ' chunk")
        }
        let dsdChunkSize = readUInt64LE(dsdChunk, offset: 4)
        let totalFileSize = readUInt64LE(dsdChunk, offset: 12)
        let metadataOffset = readUInt64LE(dsdChunk, offset: 20)
        guard dsdChunkSize >= 28, dsdChunkSize < actualFileSize else {
            throw SonoKeepError.corruptFile("Invalid DSF 'DSD ' chunk size \(dsdChunkSize)")
        }

        try handle.seek(toOffset: dsdChunkSize)
        guard let fmtChunk = try handle.read(upToCount: 52), fmtChunk.count == 52 else {
            throw SonoKeepError.corruptFile("Truncated DSF 'fmt ' chunk")
        }
        let fmtID = String(data: fmtChunk[0..<4], encoding: .ascii) ?? ""
        guard fmtID == "fmt " else {
            throw SonoKeepError.corruptFile("Expected 'fmt ' chunk in DSF, got '\(fmtID)'")
        }
        let fmtChunkSize = readUInt64LE(fmtChunk, offset: 4)
        guard fmtChunkSize >= 52, fmtChunkSize < actualFileSize else {
            throw SonoKeepError.corruptFile("Invalid DSF 'fmt ' chunk size \(fmtChunkSize)")
        }

        let formatID = readUInt32LE(fmtChunk, offset: 16)
        guard formatID == 0 else {
            throw SonoKeepError.unsupportedFormat("Unsupported DSF format ID \(formatID)")
        }
        let channelCount = Int(readUInt32LE(fmtChunk, offset: 24))
        let samplingFrequency = Int(readUInt32LE(fmtChunk, offset: 28))
        let bitsPerSample = Int(readUInt32LE(fmtChunk, offset: 32))
        let sampleCount = readUInt64LE(fmtChunk, offset: 36)
        let blockSizePerChannel = Int(readUInt32LE(fmtChunk, offset: 44))

        guard channelCount >= 1, channelCount <= 8 else {
            throw SonoKeepError.corruptFile("Invalid DSF channel count \(channelCount)")
        }
        guard samplingFrequency >= 2_822_400, samplingFrequency <= maxDSDSampleRate else {
            throw SonoKeepError.corruptFile("Invalid DSF sample rate \(samplingFrequency)")
        }
        guard blockSizePerChannel > 0, blockSizePerChannel <= maxBlockSizePerChannel else {
            throw SonoKeepError.corruptFile("Invalid DSF block size \(blockSizePerChannel)")
        }

        let dataChunkStart = dsdChunkSize + fmtChunkSize
        try handle.seek(toOffset: dataChunkStart)
        guard let dataHeader = try handle.read(upToCount: 12), dataHeader.count == 12 else {
            throw SonoKeepError.corruptFile("Missing DSF 'data' chunk")
        }
        let dataID = String(data: dataHeader[0..<4], encoding: .ascii) ?? ""
        guard dataID == "data" else {
            throw SonoKeepError.corruptFile("Expected 'data' chunk in DSF, got '\(dataID)'")
        }
        let dataChunkSize = readUInt64LE(dataHeader, offset: 4)
        let declaredPayloadLength = dataChunkSize >= 12 ? (dataChunkSize - 12) : 0
        let dataOffset = dataChunkStart + 12

        // Clamp available audio bytes and sampleCount to what actually exists on disk (never pad silence past EOF).
        let diskAudioEnd: UInt64 = (metadataOffset > dataOffset && metadataOffset <= actualFileSize)
            ? metadataOffset
            : actualFileSize
        let availableOnDisk = diskAudioEnd > dataOffset ? (diskAudioEnd - dataOffset) : 0
        let effectivePayloadLength = min(declaredPayloadLength, availableOnDisk)

        let frameStride = UInt64(blockSizePerChannel) * UInt64(channelCount)
        let fullBlocks = effectivePayloadLength / frameStride
        let remainder = effectivePayloadLength % frameStride
        let lastChannelStart = UInt64(channelCount - 1) * UInt64(blockSizePerChannel)
        let partialBytesPerChannel: UInt64 = remainder > lastChannelStart
            ? min(UInt64(blockSizePerChannel), remainder - lastChannelStart)
            : 0
        let availableBytesPerChannel = fullBlocks * UInt64(blockSizePerChannel) + partialBytesPerChannel
        let maxAvailableSamplesPerChannel = availableBytesPerChannel * 8

        let isTruncated = (declaredPayloadLength > availableOnDisk)
            || (sampleCount > maxAvailableSamplesPerChannel)
            || (totalFileSize > actualFileSize)
        let clampedSampleCount = min(sampleCount, maxAvailableSamplesPerChannel)

        return DSDFileHeader(
            container: .dsf,
            channelCount: channelCount,
            dsdSampleRate: samplingFrequency,
            sampleCountPerChannel: clampedSampleCount,
            blockSizePerChannel: blockSizePerChannel,
            isLSBFirst: bitsPerSample == 1,
            dataOffset: dataOffset,
            dataByteLength: effectivePayloadLength,
            isTruncated: isTruncated
        )
    }

    private static func parseDFFHeader(from handle: FileHandle, url: URL) throws -> DSDFileHeader {
        let actualFileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let frmHeader = try handle.read(upToCount: 16), frmHeader.count == 16 else {
            throw SonoKeepError.corruptFile("Truncated DFF 'FRM8' header")
        }
        let formSize = readUInt64BE(frmHeader, offset: 4)
        let formType = String(data: frmHeader[12..<16], encoding: .ascii) ?? ""
        guard formType == "DSD " else {
            throw SonoKeepError.unsupportedFormat("Invalid DFF form type '\(formType)'")
        }

        // Sizes in a damaged header can be close to the largest number there is. Nothing past the file's end matters,
        // so they are cut there before any sum.
        let endOfForm = 12 + min(formSize, actualFileSize)
        var cursor: UInt64 = 16

        var sampleRate = 0
        var channelCount = 0
        var compression = "DSD "
        var dataOffset: UInt64 = 0
        var dataLength: UInt64 = 0

        while cursor + 12 <= endOfForm {
            try handle.seek(toOffset: cursor)
            guard let chunkHeader = try handle.read(upToCount: 12), chunkHeader.count == 12 else { break }
            let chunkID = String(data: chunkHeader[0..<4], encoding: .ascii) ?? ""
            let declaredChunkSize = readUInt64BE(chunkHeader, offset: 4)
            let chunkSize = min(declaredChunkSize, actualFileSize)
            let payloadStart = cursor + 12

            if chunkID == "PROP" {
                try handle.seek(toOffset: payloadStart)
                guard let propTypeData = try handle.read(upToCount: 4), propTypeData.count == 4 else {
                    throw SonoKeepError.corruptFile("Truncated DFF PROP chunk")
                }
                let propType = String(data: propTypeData, encoding: .ascii) ?? ""
                if propType == "SND " {
                    var propCursor = payloadStart + 4
                    let propEnd = payloadStart + chunkSize
                    while propCursor + 12 <= propEnd {
                        try handle.seek(toOffset: propCursor)
                        guard let subHeader = try handle.read(upToCount: 12), subHeader.count == 12 else { break }
                        let subID = String(data: subHeader[0..<4], encoding: .ascii) ?? ""
                        let subSize = min(readUInt64BE(subHeader, offset: 4), actualFileSize)
                        let subPayloadStart = propCursor + 12

                        if subID == "FS  ", subSize >= 4 {
                            try handle.seek(toOffset: subPayloadStart)
                            if let fsData = try handle.read(upToCount: 4), fsData.count == 4 {
                                sampleRate = Int(readUInt32BE(fsData, offset: 0))
                            }
                        } else if subID == "CHNL", subSize >= 2 {
                            try handle.seek(toOffset: subPayloadStart)
                            if let chData = try handle.read(upToCount: 2), chData.count == 2 {
                                channelCount = Int(readUInt16BE(chData, offset: 0))
                            }
                        } else if subID == "CMPR", subSize >= 4 {
                            try handle.seek(toOffset: subPayloadStart)
                            if let cmprData = try handle.read(upToCount: 4), cmprData.count == 4 {
                                compression = String(data: cmprData, encoding: .ascii) ?? "DSD "
                            }
                        }

                        propCursor = subPayloadStart + subSize + (subSize & 1)
                    }
                }
            } else if chunkID == "DSD " {
                dataOffset = payloadStart
                dataLength = declaredChunkSize
                break
            } else if chunkID == "DST " {
                throw SonoKeepError.unsupportedFormat("DST-compressed DSDIFF is not supported")
            }

            cursor = payloadStart + chunkSize + (chunkSize & 1)
        }

        guard compression == "DSD " else {
            throw SonoKeepError.unsupportedFormat("Unsupported DFF compression '\(compression)'")
        }
        guard channelCount >= 1, channelCount <= 8, sampleRate >= 2_822_400,
              sampleRate <= maxDSDSampleRate, dataLength > 0 else {
            throw SonoKeepError.corruptFile("Incomplete DFF header in \(url.lastPathComponent)")
        }

        let availableOnDisk = actualFileSize > dataOffset ? (actualFileSize - dataOffset) : 0
        let isTruncated = dataLength > availableOnDisk
        let effectiveLength = min(dataLength, availableOnDisk)
        let bytesPerChannel = effectiveLength / UInt64(channelCount)
        return DSDFileHeader(
            container: .dff,
            channelCount: channelCount,
            dsdSampleRate: sampleRate,
            sampleCountPerChannel: bytesPerChannel * 8,
            blockSizePerChannel: 1,
            isLSBFirst: false, // DSDIFF is strictly MSB-first
            dataOffset: dataOffset,
            dataByteLength: effectiveLength,
            isTruncated: isTruncated
        )
    }

    // MARK: - Endian Readers

    private static func readUInt16BE(_ data: Data, offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
        | (UInt32(data[offset + 1]) << 16)
        | (UInt32(data[offset + 2]) << 8)
        | UInt32(data[offset + 3])
    }

    private static func readUInt64LE(_ data: Data, offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result |= UInt64(data[offset + i]) << UInt64(i * 8)
        }
        return result
    }

    private static func readUInt64BE(_ data: Data, offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result = (result << 8) | UInt64(data[offset + i])
        }
        return result
    }
}
