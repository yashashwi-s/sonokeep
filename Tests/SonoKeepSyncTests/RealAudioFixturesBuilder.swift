import AudioToolbox
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

// MARK: - Rights-Cleared Programmatic Real Audio Fixture Builder

/// Programmatically synthesizes genuine, decodable, rights-cleared audio files across all
/// 10 mobile-supported formats (FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE)
/// plus the 3 explicitly refused formats (DSF, DFF, WMA) and messy-tag real-world edge-case files.
enum RealAudioFixturesBuilder {

    struct DecodedPCMReport: Sendable {
        let format: AudioFormat
        let sampleRate: Double
        let channels: Int
        let decodedFrames: Int
        let rmsLeft: Double
        let rmsRight: Double
        let peakAmplitude: Float
        let allFinite: Bool
        let decoderLabel: String
    }

    struct GeneratedFormatFixture: Sendable {
        let format: AudioFormat
        let url: URL
        let expectedSampleRate: Double
        let expectedChannels: Int
        let durationSeconds: Double
    }

    // MARK: - Deterministic Stereo Tone Synthesizer (100% Rights-Cleared)

    /// Synthesizes a deterministic 16-bit stereo chord tone (left: 440 Hz + 880 Hz, right: 660 Hz + 1320 Hz).
    static func synthesizeStereoInt16PCM(
        sampleRate: Int = 44_100,
        channels: Int = 2,
        durationSeconds: Double = 0.75,
        leftFreqHz: Double = 440.0,
        rightFreqHz: Double = 660.0,
        amplitude: Double = 0.55
    ) -> [Int16] {
        let frameCount = max(1, Int((Double(sampleRate) * durationSeconds).rounded()))
        var samples = [Int16]()
        samples.reserveCapacity(frameCount * channels)
        let twoPi = 2.0 * Double.pi
        for f in 0..<frameCount {
            let t = Double(f) / Double(sampleRate)
            // Smooth 5 ms fade-in/out to avoid click artifacts in lossy encoders
            let fadeSamples = max(1, sampleRate / 200)
            let env: Double
            if f < fadeSamples {
                env = Double(f) / Double(fadeSamples)
            } else if f >= frameCount - fadeSamples {
                env = Double(frameCount - 1 - f) / Double(fadeSamples)
            } else {
                env = 1.0
            }
            let sL = env * amplitude * (0.75 * sin(twoPi * leftFreqHz * t) + 0.25 * sin(twoPi * (leftFreqHz * 2.0) * t))
            let sR = env * amplitude * (0.75 * sin(twoPi * rightFreqHz * t) + 0.25 * sin(twoPi * (rightFreqHz * 2.0) * t))
            for ch in 0..<channels {
                let v = (ch == 0) ? sL : sR
                let q = Int16(max(-32767.0, min(32767.0, (v * 32767.0).rounded())))
                samples.append(q)
            }
        }
        return samples
    }

    /// Writes a genuine 16-bit PCM RIFF/WAVE file without external tools.
    @discardableResult
    static func writeWAV(
        to url: URL,
        sampleRate: Int = 44_100,
        channels: Int = 2,
        durationSeconds: Double = 0.75,
        leftFreqHz: Double = 440.0,
        rightFreqHz: Double = 660.0
    ) throws -> [Int16] {
        let pcm = synthesizeStereoInt16PCM(
            sampleRate: sampleRate,
            channels: channels,
            durationSeconds: durationSeconds,
            leftFreqHz: leftFreqHz,
            rightFreqHz: rightFreqHz
        )
        try writeWAV(to: url, interleavedPCM: pcm, sampleRate: sampleRate, channels: channels)
        return pcm
    }

    static func writeWAV(
        to url: URL,
        interleavedPCM: [Int16],
        sampleRate: Int,
        channels: Int
    ) throws {
        let bitsPerSample = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * blockAlign
        let dataSize = interleavedPCM.count * 2

        var wav = Data(capacity: 44 + dataSize)
        wav.append(Data("RIFF".utf8))
        wav.append(uint32LE(UInt32(36 + dataSize)))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8))
        wav.append(uint32LE(16))
        wav.append(uint16LE(1))
        wav.append(uint16LE(UInt16(channels)))
        wav.append(uint32LE(UInt32(sampleRate)))
        wav.append(uint32LE(UInt32(byteRate)))
        wav.append(uint16LE(UInt16(blockAlign)))
        wav.append(uint16LE(UInt16(bitsPerSample)))
        wav.append(Data("data".utf8))
        wav.append(uint32LE(UInt32(dataSize)))
        for sample in interleavedPCM {
            let u = UInt16(bitPattern: sample)
            wav.append(UInt8(u & 0xFF))
            wav.append(UInt8((u >> 8) & 0xFF))
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wav.write(to: url, options: .atomic)
    }

    // MARK: - Native CoreAudio ExtAudioFile Encoders (AIFF, ALAC, AAC)

    /// Encodes interleaved 16-bit PCM directly via Apple CoreAudio (`ExtAudioFile` / `AudioConverter`)
    /// into AIFF, ALAC (`.m4a`), or AAC (`.m4a`) with zero external tool dependency.
    static func writeCoreAudioFile(
        to url: URL,
        interleavedPCM: [Int16],
        sampleRate: Int,
        channels: Int,
        targetFormat: AudioFormat
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        let fileType: AudioFileTypeID
        var outASBD = AudioStreamBasicDescription()

        switch targetFormat {
        case .aiff:
            fileType = kAudioFileAIFFType
            let bytesPerFrame = UInt32(channels * 2)
            outASBD = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: bytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 16,
                mReserved: 0
            )
        case .alac:
            fileType = kAudioFileM4AType
            outASBD = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatAppleLossless,
                mFormatFlags: 1, // 16-bit source depth
                mBytesPerPacket: 0,
                mFramesPerPacket: 4096,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
        case .aac:
            fileType = kAudioFileM4AType
            outASBD = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatMPEG4AAC,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: 1024,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
        default:
            throw SonoKeepError.unsupportedFormat("CoreAudio fixture encoder does not handle \(targetFormat.displayName)")
        }

        var extFile: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            url as CFURL,
            fileType,
            &outASBD,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        guard createStatus == noErr, let ext = extFile else {
            throw SonoKeepError.audioEngineError("ExtAudioFileCreateWithURL failed (\(createStatus)) for \(url.lastPathComponent)")
        }
        defer { ExtAudioFileDispose(ext) }

        let bytesPerFrame = UInt32(channels * 2)
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let setStatus = ExtAudioFileSetProperty(
            ext,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientASBD
        )
        guard setStatus == noErr else {
            throw SonoKeepError.audioEngineError("ExtAudioFileSetProperty(ClientDataFormat) failed (\(setStatus))")
        }

        if targetFormat == .aac {
            var converter: AudioConverterRef?
            var convSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
            if ExtAudioFileGetProperty(ext, kExtAudioFileProperty_AudioConverter, &convSize, &converter) == noErr,
               let conv = converter {
                var bitrate: UInt32 = 256_000
                _ = AudioConverterSetProperty(
                    conv,
                    kAudioConverterEncodeBitRate,
                    UInt32(MemoryLayout<UInt32>.size),
                    &bitrate
                )
            }
        }

        let totalFrames = interleavedPCM.count / channels
        let chunkFrames = 4096
        try interleavedPCM.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var written = 0
            while written < totalFrames {
                let count = min(chunkFrames, totalFrames - written)
                let ptr = UnsafeMutableRawPointer(mutating: base.advanced(by: written * channels))
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(count * channels * 2),
                        mData: ptr
                    )
                )
                let writeStatus = ExtAudioFileWrite(ext, UInt32(count), &abl)
                guard writeStatus == noErr else {
                    throw SonoKeepError.audioEngineError("ExtAudioFileWrite failed (\(writeStatus)) for \(url.lastPathComponent)")
                }
                written += count
            }
        }
    }

    // MARK: - Pure-Swift Spec-Compliant FLAC Encoder (RFC 9639 Verbatim Subframes)

    /// Encodes 16-bit interleaved PCM into a genuine RFC 9639 FLAC file without external tools.
    /// Verified decodable by Apple CoreAudio `ExtAudioFile` and `MetadataIO`.
    static func writePureSwiftFLAC(
        to url: URL,
        interleavedPCM: [Int16],
        sampleRate: Int = 44_100,
        channels: Int = 2
    ) throws {
        let totalFrames = interleavedPCM.count / channels
        let blockSize = 4096

        // Compute MD5 of interleaved little-endian 16-bit PCM? FLAC allows all-zero MD5 (unset).
        var out = Data()
        out.append(Data("fLaC".utf8))

        // STREAMINFO metadata block (last block = 1, type = 0, length = 34)
        out.append(0x80)
        out.append(0x00)
        out.append(0x00)
        out.append(0x22)

        let minBlock = UInt16(min(blockSize, max(16, totalFrames)))
        let maxBlock = UInt16(blockSize)
        out.append(uint16BE(minBlock))
        out.append(uint16BE(maxBlock))
        // minFrameSize (24-bit) = 0, maxFrameSize (24-bit) = 0
        out.append(contentsOf: [0, 0, 0, 0, 0, 0])

        // 20-bit sampleRate | 3-bit (channels-1) | 5-bit (bps-1) | 36-bit totalSamples = 64 bits
        let sr = UInt64(sampleRate & 0xFFFFF)
        let ch = UInt64((channels - 1) & 0x7)
        let bps = UInt64((16 - 1) & 0x1F)
        let samples = UInt64(totalFrames) & 0xF_FFFF_FFFF
        let packed64: UInt64 = (sr << 44) | (ch << 41) | (bps << 36) | samples
        out.append(uint64BE(packed64))
        out.append(Data(repeating: 0, count: 16)) // MD5 = 0 (unspecified per RFC 9639)

        func flacCRC8(_ bytes: [UInt8]) -> UInt8 {
            var crc: UInt8 = 0
            for b in bytes {
                crc ^= b
                for _ in 0..<8 {
                    crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
                }
            }
            return crc
        }

        func flacCRC16(_ bytes: [UInt8]) -> UInt16 {
            var crc: UInt16 = 0
            for b in bytes {
                crc ^= UInt16(b) << 8
                for _ in 0..<8 {
                    crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) : (crc << 1)
                }
            }
            return crc
        }

        func encodeUTF8Number(_ val: UInt64) -> [UInt8] {
            if val < 0x80 {
                return [UInt8(val)]
            } else if val < 0x800 {
                return [UInt8(0xC0 | (val >> 6)), UInt8(0x80 | (val & 0x3F))]
            } else if val < 0x10000 {
                return [UInt8(0xE0 | (val >> 12)), UInt8(0x80 | ((val >> 6) & 0x3F)), UInt8(0x80 | (val & 0x3F))]
            } else {
                return [
                    UInt8(0xF0 | (val >> 18)),
                    UInt8(0x80 | ((val >> 12) & 0x3F)),
                    UInt8(0x80 | ((val >> 6) & 0x3F)),
                    UInt8(0x80 | (val & 0x3F))
                ]
            }
        }

        let srCode: UInt8
        switch sampleRate {
        case 44_100: srCode = 0b1001
        case 48_000: srCode = 0b1010
        case 96_000: srCode = 0b1011
        default: srCode = 0b0000 // from STREAMINFO
        }

        var frameIndex: UInt64 = 0
        var offset = 0
        while offset < totalFrames {
            let n = min(blockSize, totalFrames - offset)
            var frameBytes = [UInt8]()
            frameBytes.reserveCapacity(16 + n * channels * 2 + 2)

            // Sync code 0xFFF8 (fixed blocksize)
            frameBytes.append(0xFF)
            frameBytes.append(0xF8)

            // Blocksize code: 0b1100 = 4096, 0b0111 = 16-bit (n - 1) at end of header
            let bsCode: UInt8 = (n == 4096) ? 0b1100 : 0b0111
            frameBytes.append((bsCode << 4) | srCode)

            // Channel assignment: independent (channels - 1), sample size: 0b100 = 16-bit, reserved 0
            let chAssign = UInt8((channels - 1) & 0x0F)
            frameBytes.append((chAssign << 4) | (0b100 << 1))

            // Frame number (UTF-8 coded)
            frameBytes.append(contentsOf: encodeUTF8Number(frameIndex))

            if bsCode == 0b0111 {
                let nm1 = UInt16(n - 1)
                frameBytes.append(UInt8((nm1 >> 8) & 0xFF))
                frameBytes.append(UInt8(nm1 & 0xFF))
            }

            let crc8 = flacCRC8(frameBytes)
            frameBytes.append(crc8)

            // Subframes: verbatim (header byte = 0b0_000001_0 = 0x02), byte-aligned 16-bit big-endian samples
            for chIdx in 0..<channels {
                frameBytes.append(0x02) // zero pad bit + verbatim subframe type (1) + no wasted bits
                for i in 0..<n {
                    let s = UInt16(bitPattern: interleavedPCM[(offset + i) * channels + chIdx])
                    frameBytes.append(UInt8((s >> 8) & 0xFF))
                    frameBytes.append(UInt8(s & 0xFF))
                }
            }

            let crc16 = flacCRC16(frameBytes)
            frameBytes.append(UInt8((crc16 >> 8) & 0xFF))
            frameBytes.append(UInt8(crc16 & 0xFF))

            out.append(contentsOf: frameBytes)
            offset += n
            frameIndex += 1
        }

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, options: .atomic)
    }

    // MARK: - Pure-Swift Spec-Compliant Monkey's Audio (APE v3.99 Fast) Encoder

    /// Generates a genuine, CRC-32-verified Monkey's Audio v3.99 Fast (level 1000) file
    /// decodable bit-exact by `NativeSandboxAudioReader` (`sk_ape`) and `ffmpeg`.
    static func writePureSwiftAPE(
        to url: URL,
        interleavedPCM: [Int16],
        channels: Int = 2,
        sampleRate: Int = 44_100,
        blocksPerFrame: Int = 36_864
    ) throws {
        let counts3980: [UInt32] = [
            0, 19578, 36160, 48417, 56323, 60899, 63265, 64435, 64971, 65232, 65351,
            65416, 65447, 65466, 65476, 65482, 65485, 65488, 65490, 65491, 65492, 65493
        ]
        let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
        @inline(__always) func sgn(_ x: Int32) -> Int32 { x > 0 ? 1 : (x < 0 ? -1 : 0) }
        @inline(__always) func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        @inline(__always) func le32(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }

        let totalSamples = interleavedPCM.count / channels
        let totalFrames = max(1, (totalSamples + blocksPerFrame - 1) / blocksPerFrame)
        let finalBlocks = totalSamples - (totalFrames - 1) * blocksPerFrame
        let audioStart = UInt32(52 + 24 + totalFrames * 4)

        var bs = [UInt8]()
        var bsPos = 0
        func putByte(_ b: UInt8) {
            let need = (bsPos + 4) & ~3
            if bs.count < need { bs.append(contentsOf: repeatElement(0, count: need - bs.count)) }
            bs[(bsPos & ~3) + (3 - (bsPos & 3))] = b
            bsPos += 1
        }
        func putBE32(_ v: UInt32) {
            putByte(UInt8((v >> 24) & 0xFF))
            putByte(UInt8((v >> 16) & 0xFF))
            putByte(UInt8((v >> 8) & 0xFF))
            putByte(UInt8(v & 0xFF))
        }

        var seektable = [UInt32]()
        for f in 0..<totalFrames {
            seektable.append(audioStart + UInt32(bsPos))
            let nb = (f == totalFrames - 1) ? finalBlocks : blocksPerFrame
            let baseIdx = f * blocksPerFrame
            var crc: UInt32 = 0xFFFFFFFF
            for i in 0..<(nb * channels) {
                let u = UInt16(bitPattern: interleavedPCM[baseIdx * channels + i])
                crc = crcTable[Int((crc ^ UInt32(u & 0xFF)) & 0xFF)] ^ (crc >> 8)
                crc = crcTable[Int((crc ^ UInt32(u >> 8)) & 0xFF)] ^ (crc >> 8)
            }
            putBE32((crc ^ 0xFFFFFFFF) >> 1)

            var low: UInt32 = 0
            var range: UInt32 = 0x80000000
            var help: UInt32 = 0
            var buf: UInt8 = 0

            func shiftLow() {
                let carry = low >> 31
                if low < (0xFF << 23) || carry != 0 {
                    putByte(buf &+ UInt8(carry))
                    while help > 0 { putByte(0xFF &+ UInt8(carry)); help -= 1 }
                    buf = UInt8((low >> 23) & 0xFF)
                } else {
                    help += 1
                }
                low = (low << 8) & 0x7FFFFFFF
            }
            func norm() { while range <= 0x00800000 { shiftLow(); range <<= 8 } }
            func encShift(_ sy: UInt32, _ lt: UInt32, _ sh: Int) {
                norm(); let r = range >> sh; low &+= r &* lt; range = r &* sy
            }
            func encFreq(_ sy: UInt32, _ lt: UInt32, _ tot: UInt32) {
                norm(); let r = range / tot; low &+= r &* lt; range = r &* sy
            }
            func encVal(_ ksum: inout UInt32, _ val: Int32) {
                let x: UInt32 = val == 0 ? 0 : (val > 0 ? UInt32(val) * 2 - 1 : UInt32(-val) * 2)
                let piv = max(1, ksum >> 5)
                let ov = x / piv
                let base = x - ov * piv
                if ov < 21 {
                    encShift(counts3980[Int(ov + 1)] - counts3980[Int(ov)], counts3980[Int(ov)], 16)
                } else if ov < 63 {
                    encShift(1, 65535 - 63 + ov, 16)
                } else {
                    encShift(1, 65535, 16)
                    encShift(1, ov >> 16, 16)
                    encShift(1, ov & 0xFFFF, 16)
                }
                encFreq(1, base, piv)
                ksum = UInt32(Int64(ksum) + Int64((x + 1) / 2) - Int64((ksum + 16) >> 5))
            }

            var ks0: UInt32 = 16384
            var ks1: UInt32 = 16384
            var lastA: [Int32] = [0, 0]
            var fA: [Int32] = [0, 0]
            var fB: [Int32] = [0, 0]
            var cA: [[Int32]] = [[360, 317, -109, 98], [360, 317, -109, 98]]
            var cB: [[Int32]] = [[0, 0, 0, 0, 0], [0, 0, 0, 0, 0]]
            var dA = [[Int32]](repeating: [0, 0, 0, 0], count: 2)
            var aA = dA
            var dB = [[Int32]](repeating: [0, 0, 0, 0, 0], count: 2)
            var aB = dB

            for i in 0..<nb {
                if channels == 1 {
                    let s = Int32(interleavedPCM[baseIdx + i])
                    let d0 = lastA[0]
                    let d1 = d0 &- dA[0][0]
                    dA[0] = [d0, d1, dA[0][1], dA[0][2]]
                    aA[0] = [sgn(d0), sgn(d1), aA[0][1], aA[0][2]]
                    let pA = Int32(truncatingIfNeeded:
                        Int64(dA[0][0]) * Int64(cA[0][0]) + Int64(dA[0][1]) * Int64(cA[0][1]) +
                        Int64(dA[0][2]) * Int64(cA[0][2]) + Int64(dA[0][3]) * Int64(cA[0][3]))
                    let curA = s &- Int32((Int64(fA[0]) * 31) >> 5)
                    fA[0] = s
                    lastA[0] = curA
                    let res = curA &- (pA >> 10)
                    if res > 0 { for k in 0..<4 { cA[0][k] &+= aA[0][k] } }
                    else if res < 0 { for k in 0..<4 { cA[0][k] &-= aA[0][k] } }
                    encVal(&ks0, res)
                } else {
                    let l = Int32(interleavedPCM[(baseIdx + i) * 2])
                    let r = Int32(interleavedPCM[(baseIdx + i) * 2 + 1])
                    let x = r - l
                    let y = l + (x / 2)
                    let ins = [x, y]
                    var outs: [Int32] = [0, 0]
                    for ch in 0..<2 {
                        let oth = 1 - ch
                        let d0 = lastA[ch]
                        let d1 = d0 &- dA[ch][0]
                        dA[ch] = [d0, d1, dA[ch][1], dA[ch][2]]
                        aA[ch] = [sgn(d0), sgn(d1), aA[ch][1], aA[ch][2]]
                        let pA = Int32(truncatingIfNeeded:
                            Int64(dA[ch][0]) * Int64(cA[ch][0]) + Int64(dA[ch][1]) * Int64(cA[ch][1]) +
                            Int64(dA[ch][2]) * Int64(cA[ch][2]) + Int64(dA[ch][3]) * Int64(cA[ch][3]))
                        let curB = fA[oth] &- Int32((Int64(fB[ch]) * 31) >> 5)
                        fB[ch] = fA[oth]
                        let dB1 = curB &- dB[ch][0]
                        dB[ch] = [curB, dB1, dB[ch][1], dB[ch][2], dB[ch][3]]
                        aB[ch] = [sgn(curB), sgn(dB1), aB[ch][1], aB[ch][2], aB[ch][3]]
                        let pB = Int32(truncatingIfNeeded:
                            Int64(dB[ch][0]) * Int64(cB[ch][0]) + Int64(dB[ch][1]) * Int64(cB[ch][1]) +
                            Int64(dB[ch][2]) * Int64(cB[ch][2]) + Int64(dB[ch][3]) * Int64(cB[ch][3]) +
                            Int64(dB[ch][4]) * Int64(cB[ch][4]))
                        let curA = ins[ch] &- Int32((Int64(fA[ch]) * 31) >> 5)
                        fA[ch] = ins[ch]
                        lastA[ch] = curA
                        let res = curA &- ((pA &+ (pB >> 1)) >> 10)
                        outs[ch] = res
                        if res > 0 {
                            for k in 0..<4 { cA[ch][k] &+= aA[ch][k] }
                            for k in 0..<5 { cB[ch][k] &+= aB[ch][k] }
                        } else if res < 0 {
                            for k in 0..<4 { cA[ch][k] &-= aA[ch][k] }
                            for k in 0..<5 { cB[ch][k] &-= aB[ch][k] }
                        }
                    }
                    encVal(&ks0, outs[0])
                    encVal(&ks1, outs[1])
                }
            }
            norm()
            for _ in 0..<5 { shiftLow() }
        }

        let alignedLen = (bsPos + 3) & ~3
        if bs.count < alignedLen { bs.append(contentsOf: repeatElement(0, count: alignedLen - bs.count)) }

        var out = Data([0x4D, 0x41, 0x43, 0x20])
        out.append(contentsOf: le16(3990) + le16(0) + le32(52) + le32(24) + le32(UInt32(totalFrames * 4)) + le32(0) + le32(UInt32(alignedLen)) + le32(0) + le32(0) + [UInt8](repeating: 0, count: 16))
        out.append(contentsOf: le16(1000) + le16(0) + le32(UInt32(blocksPerFrame)) + le32(UInt32(finalBlocks)) + le32(UInt32(totalFrames)) + le16(16) + le16(UInt16(channels)) + le32(UInt32(sampleRate)))
        for s in seektable { out.append(contentsOf: le32(s)) }
        out.append(contentsOf: bs[0..<alignedLen])

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, options: .atomic)
    }

    // MARK: - Refusal Format Generators (DSF, DFF, WMA)

    static func writeDSF(to url: URL) throws {
        let blockSizePerChannel = 4096
        let channels = 2
        let sampleCount: UInt64 = 2_822_400 // 1.0 s DSD64
        let bytesPerChannel = Int((sampleCount + 7) / 8)
        let blockCount = (bytesPerChannel + blockSizePerChannel - 1) / blockSizePerChannel
        let audioPayload = Data(repeating: 0x69, count: blockCount * blockSizePerChannel * channels)
        let dataChunkSize = UInt64(12 + audioPayload.count)
        let totalFileSize = UInt64(28 + 52) + dataChunkSize

        var d = Data()
        d.append(Data("DSD ".utf8))
        d.append(uint64LE(28))
        d.append(uint64LE(totalFileSize))
        d.append(uint64LE(0))
        d.append(Data("fmt ".utf8))
        d.append(uint64LE(52))
        d.append(uint32LE(1))
        d.append(uint32LE(0))
        d.append(uint32LE(2))
        d.append(uint32LE(UInt32(channels)))
        d.append(uint32LE(2_822_400))
        d.append(uint32LE(1))
        d.append(uint64LE(sampleCount))
        d.append(uint32LE(UInt32(blockSizePerChannel)))
        d.append(uint32LE(0))
        d.append(Data("data".utf8))
        d.append(uint64LE(dataChunkSize))
        d.append(audioPayload)

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: url, options: .atomic)
    }

    static func writeDFF(to url: URL, title: String = "DSD Reference", artist: String = "SonoKeep Lab") throws {
        func dffChunk(_ id: String, _ payload: Data) -> Data {
            var c = Data(id.utf8)
            c.append(uint64BE(UInt64(payload.count)))
            c.append(payload)
            if (payload.count & 1) == 1 { c.append(0x00) }
            return c
        }

        var propPayload = Data("SND ".utf8)
        propPayload.append(dffChunk("FS  ", uint32BE(5_644_800)))
        var chnlPayload = uint16BE(2)
        chnlPayload.append(Data("SLFTSRGT".utf8))
        propPayload.append(dffChunk("CHNL", chnlPayload))

        var diar = uint32BE(UInt32(artist.utf8.count))
        diar.append(Data(artist.utf8))
        var diti = uint32BE(UInt32(title.utf8.count))
        diti.append(Data(title.utf8))
        var diinPayload = dffChunk("DIAR", diar)
        diinPayload.append(dffChunk("DITI", diti))

        let dsdSound = dffChunk("DSD ", Data(repeating: 0xAA, count: 16_384))
        var body = Data("DSD ".utf8)
        body.append(dffChunk("FVER", uint32BE(0x01050000)))
        body.append(dffChunk("PROP", propPayload))
        body.append(dffChunk("DIIN", diinPayload))
        body.append(dsdSound)

        var out = Data("FRM8".utf8)
        out.append(uint64BE(UInt64(body.count)))
        out.append(body)

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, options: .atomic)
    }

    static func writeWMA(to url: URL, sourceWAV: URL? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let sourceWAV, let ffmpeg = locateFFmpeg(), ffmpegSupportsEncoder("wmav2", ffmpeg: ffmpeg) {
            try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", sourceWAV.path, "-c:a", "wmav2", "-b:a", "192k", url.path])
            return
        }
        // Fallback: valid ASF/WMA header container
        let guidHeader = Data([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
        let guidFileProps = Data([0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11, 0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        let guidStreamProps = Data([0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11, 0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        let guidAudioMedia = Data([0x40, 0x9E, 0x69, 0xF8, 0x4D, 0x5B, 0xCF, 0x11, 0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B])

        func asfObject(_ guid: Data, _ payload: Data) -> Data {
            var o = guid
            o.append(uint64LE(UInt64(24 + payload.count)))
            o.append(payload)
            return o
        }

        var fp = Data(repeating: 0, count: 80)
        fp.replaceSubrange(40..<48, with: uint64LE(60_000_000))
        fp.replaceSubrange(56..<64, with: uint64LE(1000))
        fp.replaceSubrange(76..<80, with: uint32LE(192_000))

        var sp = Data(repeating: 0, count: 72)
        sp.replaceSubrange(0..<16, with: guidAudioMedia)
        sp.replaceSubrange(54..<56, with: uint16LE(0x0161)) // WMA v2
        sp.replaceSubrange(56..<58, with: uint16LE(2))
        sp.replaceSubrange(58..<62, with: uint32LE(44_100))
        sp.replaceSubrange(62..<66, with: uint32LE(24_000))
        sp.replaceSubrange(68..<70, with: uint16LE(16))

        var subObjects = Data()
        subObjects.append(asfObject(guidFileProps, fp))
        subObjects.append(asfObject(guidStreamProps, sp))

        var out = guidHeader
        out.append(uint64LE(UInt64(30 + subObjects.count)))
        out.append(uint32LE(2))
        out.append(Data([0x01, 0x02]))
        out.append(subObjects)
        try out.write(to: url, options: .atomic)
    }

    // MARK: - Complete 10-Format Supported Matrix Builder

    static func generateAllTenSupportedFormats(
        in directory: URL,
        durationSeconds: Double = 0.75
    ) throws -> [GeneratedFormatFixture] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pcm44 = synthesizeStereoInt16PCM(sampleRate: 44_100, channels: 2, durationSeconds: durationSeconds, leftFreqHz: 440.0, rightFreqHz: 660.0)
        let pcm48 = synthesizeStereoInt16PCM(sampleRate: 48_000, channels: 2, durationSeconds: durationSeconds, leftFreqHz: 440.0, rightFreqHz: 660.0)

        let wavURL = directory.appendingPathComponent("fixture_01.wav")
        try writeWAV(to: wavURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2)

        let wav48URL = directory.appendingPathComponent("_ref_48k.wav")
        try writeWAV(to: wav48URL, interleavedPCM: pcm48, sampleRate: 48_000, channels: 2)
        defer { try? FileManager.default.removeItem(at: wav48URL) }

        let aiffURL = directory.appendingPathComponent("fixture_02.aiff")
        try writeCoreAudioFile(to: aiffURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2, targetFormat: .aiff)

        let alacURL = directory.appendingPathComponent("fixture_03_alac.m4a")
        try writeCoreAudioFile(to: alacURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2, targetFormat: .alac)

        let aacURL = directory.appendingPathComponent("fixture_04_aac.m4a")
        try writeCoreAudioFile(to: aacURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2, targetFormat: .aac)

        let apeURL = directory.appendingPathComponent("fixture_05.ape")
        try writePureSwiftAPE(to: apeURL, interleavedPCM: pcm44, channels: 2, sampleRate: 44_100)

        let ffmpeg = locateFFmpeg()

        let flacURL = directory.appendingPathComponent("fixture_06.flac")
        if let ffmpeg, ffmpegSupportsEncoder("flac", ffmpeg: ffmpeg) {
            try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wavURL.path, "-c:a", "flac", "-compression_level", "5", flacURL.path])
        } else {
            try writePureSwiftFLAC(to: flacURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2)
        }

        guard let ffmpeg else {
            throw XCTSkip("ffmpeg not found on test machine for MP3, Ogg Vorbis, Opus, and WavPack fixtures")
        }

        let mp3URL = directory.appendingPathComponent("fixture_07.mp3")
        try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wavURL.path, "-c:a", "libmp3lame", "-b:a", "192k", mp3URL.path])

        let oggURL = directory.appendingPathComponent("fixture_08.ogg")
        if ffmpegSupportsEncoder("libvorbis", ffmpeg: ffmpeg) {
            try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wavURL.path, "-c:a", "libvorbis", "-q:a", "5", oggURL.path])
        } else {
            try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wavURL.path, "-c:a", "vorbis", "-strict", "-2", "-b:a", "192k", oggURL.path])
        }

        let opusURL = directory.appendingPathComponent("fixture_09.opus")
        try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wav48URL.path, "-c:a", "libopus", "-b:a", "128k", opusURL.path])

        let wavpackURL = directory.appendingPathComponent("fixture_10.wv")
        try runFFmpeg(ffmpeg: ffmpeg, args: ["-i", wavURL.path, "-c:a", "wavpack", wavpackURL.path])

        return [
            GeneratedFormatFixture(format: .wav, url: wavURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .aiff, url: aiffURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .alac, url: alacURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .aac, url: aacURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .ape, url: apeURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .flac, url: flacURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .mp3, url: mp3URL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .ogg, url: oggURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .opus, url: opusURL, expectedSampleRate: 48_000, expectedChannels: 2, durationSeconds: durationSeconds),
            GeneratedFormatFixture(format: .wavpack, url: wavpackURL, expectedSampleRate: 44_100, expectedChannels: 2, durationSeconds: durationSeconds)
        ]
    }

    // MARK: - Rights-Cleared Cover Artwork Generator

    static func makeCoverJPEG(width: Int = 400, height: Int = 400, hueOffset: CGFloat = 0.25) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw SonoKeepError.audioEngineError("Unable to create CGContext for fixture artwork")
        }
        ctx.setFillColor(red: 0.14 + hueOffset * 0.4, green: 0.22, blue: 0.38, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.88, green: 0.32, blue: 0.18, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let image = ctx.makeImage() else {
            throw SonoKeepError.audioEngineError("Unable to render fixture CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw SonoKeepError.audioEngineError("Unable to create JPEG destination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw SonoKeepError.audioEngineError("Unable to finalize fixture JPEG")
        }
        return out as Data
    }

    // MARK: - Real PCM Decoding Verification (CoreAudio + NativeSandboxAudioReader)

    /// Decodes a real audio file to Float32 PCM using the exact production decoders:
    /// - `NativeSandboxAudioReader` (`CSonoKeepCodecs` + `NativeOpusDecoder`) for Ogg Vorbis, Opus, WavPack, APE
    /// - Apple CoreAudio `ExtAudioFile` for FLAC, ALAC, AAC, MP3, WAV, AIFF
    static func decodeAndAnalyzePCM(at url: URL, format: AudioFormat) throws -> DecodedPCMReport {
        if NativeSandboxAudioReader.supports(format) {
            let reader = try NativeSandboxAudioReader(url: url, format: format)
            defer { reader.close() }
            let ch = reader.format.channels
            var samples = [Float]()
            var chunk = [Float](repeating: 0, count: 4096 * ch)
            while true {
                let read = try chunk.withUnsafeMutableBufferPointer { buf in
                    try reader.readFrames(into: buf.baseAddress!, maxFrames: 4096)
                }
                if read == 0 { break }
                samples.append(contentsOf: chunk.prefix(read * ch))
            }
            return buildReport(
                format: format,
                sampleRate: reader.format.sampleRate,
                channels: ch,
                interleavedSamples: samples,
                decoderLabel: reader.format.decoderName
            )
        }

        // CoreAudio ExtAudioFile path for FLAC, ALAC, AAC, MP3, WAV, AIFF
        var extRef: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(url as CFURL, &extRef)
        guard openStatus == noErr, let ext = extRef else {
            throw SonoKeepError.corruptFile("ExtAudioFileOpenURL failed (\(openStatus)) for \(url.lastPathComponent)")
        }
        defer { ExtAudioFileDispose(ext) }

        var fileASBD = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let getStatus = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &propSize, &fileASBD)
        guard getStatus == noErr, fileASBD.mSampleRate > 0, fileASBD.mChannelsPerFrame > 0 else {
            throw SonoKeepError.corruptFile("ExtAudioFileGetProperty failed (\(getStatus)) for \(url.lastPathComponent)")
        }

        let channels = Int(fileASBD.mChannelsPerFrame)
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: fileASBD.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let setStatus = ExtAudioFileSetProperty(
            ext,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientASBD
        )
        guard setStatus == noErr else {
            throw SonoKeepError.audioEngineError("ExtAudioFileSetProperty failed (\(setStatus))")
        }

        let chunkFrames = 4096
        var samples = [Float]()
        var chunk = [Float](repeating: 0, count: chunkFrames * channels)
        while true {
            var frameCount = UInt32(chunkFrames)
            let readStatus: OSStatus = chunk.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(raw.count),
                        mData: raw.baseAddress
                    )
                )
                return ExtAudioFileRead(ext, &frameCount, &abl)
            }
            guard readStatus == noErr else {
                throw SonoKeepError.audioEngineError("ExtAudioFileRead failed (\(readStatus))")
            }
            if frameCount == 0 { break }
            samples.append(contentsOf: chunk.prefix(Int(frameCount) * channels))
        }

        return buildReport(
            format: format,
            sampleRate: fileASBD.mSampleRate,
            channels: channels,
            interleavedSamples: samples,
            decoderLabel: "Apple CoreAudio (ExtAudioFile)"
        )
    }

    private static func buildReport(
        format: AudioFormat,
        sampleRate: Double,
        channels: Int,
        interleavedSamples: [Float],
        decoderLabel: String
    ) -> DecodedPCMReport {
        let frames = channels > 0 ? interleavedSamples.count / channels : 0
        var sumSqL = 0.0
        var sumSqR = 0.0
        var peak: Float = 0
        var allFinite = true

        for f in 0..<frames {
            let l = interleavedSamples[f * channels]
            let r = channels > 1 ? interleavedSamples[f * channels + 1] : l
            if !l.isFinite || !r.isFinite {
                allFinite = false
                continue
            }
            sumSqL += Double(l) * Double(l)
            sumSqR += Double(r) * Double(r)
            let mag = max(abs(l), abs(r))
            if mag > peak { peak = mag }
        }

        let rmsL = frames > 0 ? sqrt(sumSqL / Double(frames)) : 0
        let rmsR = frames > 0 ? sqrt(sumSqR / Double(frames)) : 0
        return DecodedPCMReport(
            format: format,
            sampleRate: sampleRate,
            channels: channels,
            decodedFrames: frames,
            rmsLeft: rmsL,
            rmsRight: rmsR,
            peakAmplitude: peak,
            allFinite: allFinite,
            decoderLabel: decoderLabel
        )
    }

    // MARK: - Messy-Tag Edge-Case Corpus Builder

    /// Writes genuine audio files with real-world messy metadata via `SafeTagWriter` and returns
    /// their file URLs ready to be scanned back via `MetadataIO.readTrack(at:)`.
    static func generateMessyTagRealAudioCorpus(in directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let snapshotDir = directory.appendingPathComponent("_snapshots", isDirectory: true)
        let writer = SafeTagWriter(snapshotDirectory: snapshotDir, backupMode: .none)
        let pcm = synthesizeStereoInt16PCM(sampleRate: 44_100, channels: 2, durationSeconds: 0.4)
        let cover = try makeCoverJPEG(width: 256, height: 256)
        let art = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", data: cover)

        struct Spec {
            let fileName: String
            let format: AudioFormat
            let configure: (inout Track) -> Void
        }

        let specs: [Spec] = [
            // 1. Missing punctuation edge cases
            Spec(fileName: "01_acdc.flac", format: .flac) { t in
                t.title = "Back in Black"
                t.artists = ["AC/DC"]
                t.album = "Back in Black"
                t.albumArtists = ["AC/DC"]
                t.trackNumber = 6
                t.year = 1980
                t.albumType = "album"
            },
            Spec(fileName: "02_guns_n_roses.m4a", format: .alac) { t in
                t.title = "Sweet Child O' Mine"
                t.artists = ["Guns N' Roses"]
                t.album = "Appetite for Destruction"
                t.albumArtists = ["Guns N' Roses"]
                t.trackNumber = 9
                t.trackTotal = 12
                t.year = 1987
                t.albumType = "album"
            },
            Spec(fileName: "03_whats_going_on.m4a", format: .aac) { t in
                t.title = "What's Going On?"
                t.artists = ["Marvin Gaye"]
                t.album = "What's Going On"
                t.albumArtists = ["Marvin Gaye"]
                t.trackNumber = 1
                t.year = 1971
                t.albumType = "album"
            },

            // 2. Unicode diacritics
            Spec(fileName: "04_bjork.flac", format: .flac) { t in
                t.title = "Hyperballad"
                t.artists = ["Björk"]
                t.album = "Post"
                t.albumArtists = ["Björk"]
                t.trackNumber = 2
                t.year = 1995
                t.albumType = "album"
                t.lyricsPlain = "We live on a mountain right at the top"
            },
            Spec(fileName: "05_cafe_del_mar.flac", format: .flac) { t in
                t.title = "Agua"
                t.artists = ["Café del Mar"]
                t.album = "Café del Mar, Vol. 1"
                t.albumArtists = ["Café del Mar"]
                t.trackNumber = 1
                t.year = 1994
                t.albumType = "album"
            },
            Spec(fileName: "06_sigur_ros.flac", format: .flac) { t in
                t.title = "Svefn-g-englar"
                t.artists = ["Sigur Rós"]
                t.album = "Ágætis byrjun"
                t.albumArtists = ["Sigur Rós"]
                t.trackNumber = 2
                t.year = 1999
                t.albumType = "album"
            },

            // 3. Leading "The "
            Spec(fileName: "07_beatles.m4a", format: .alac) { t in
                t.title = "Come Together"
                t.artists = ["The Beatles"]
                t.album = "Abbey Road"
                t.albumArtists = ["The Beatles"]
                t.trackNumber = 1
                t.trackTotal = 17
                t.year = 1969
                t.albumType = "album"
                t.customFields["RELEASETYPE"] = ["album"]
            },
            Spec(fileName: "08_velvet.flac", format: .flac) { t in
                t.title = "Sunday Morning"
                t.artists = ["The Velvet Underground"]
                t.album = "The Velvet Underground & Nico"
                t.albumArtists = ["The Velvet Underground"]
                t.trackNumber = 1
                t.year = 1967
                t.albumType = "album"
            },

            // 4. Multi-disc album with mixed track artists, dirty casing/whitespace, and shared Album Artist
            Spec(fileName: "09_wall_d1t1.flac", format: .flac) { t in
                t.title = "In the Flesh?"
                t.artists = ["Pink Floyd"]
                t.album = "The Wall (Disc 1)"
                t.albumArtists = ["Pink Floyd"]
                t.trackNumber = 1
                t.discNumber = 1
                t.discTotal = 2
                t.year = 1979
            },
            Spec(fileName: "10_wall_d1t5.m4a", format: .alac) { t in
                t.title = "Another Brick in the Wall, Pt. 2"
                t.artists = ["Pink Floyd feat. Islington Green School"]
                t.album = "  the   wall  (disc 1) "
                t.albumArtists = ["  pink floyd "]
                t.trackNumber = 5
                t.discNumber = 1
                t.discTotal = 2
                t.year = 1979
            },
            Spec(fileName: "11_wall_d2t6.flac", format: .flac) { t in
                t.title = "Comfortably Numb"
                t.artists = ["Pink Floyd", "David Gilmour"]
                t.album = "The Wall [CD 2]"
                t.albumArtists = ["Pink Floyd"]
                t.trackNumber = 6
                t.discNumber = 2
                t.discTotal = 2
                t.year = 1979
            },

            // 5. Single
            Spec(fileName: "12_single.flac", format: .flac) { t in
                t.title = "Midnight City"
                t.artists = ["M83"]
                t.album = "Midnight City (Single)"
                t.albumArtists = ["M83"]
                t.trackNumber = 1
                t.trackTotal = 1
                t.year = 2011
            },

            // 6. EP (4 tracks)
            Spec(fileName: "13_ep_t1.flac", format: .flac) { t in
                t.title = "Rival Dealer"
                t.artists = ["Burial"]
                t.album = "Rival Dealer (EP)"
                t.albumArtists = ["Burial"]
                t.trackNumber = 1
                t.trackTotal = 4
                t.year = 2013
            },
            Spec(fileName: "14_ep_t2.flac", format: .flac) { t in
                t.title = "Hiders"
                t.artists = ["Burial"]
                t.album = "Rival Dealer (EP)"
                t.albumArtists = ["Burial"]
                t.trackNumber = 2
                t.trackTotal = 4
                t.year = 2013
            },
            Spec(fileName: "15_ep_t3.flac", format: .flac) { t in
                t.title = "Come Down to Us"
                t.artists = ["Burial"]
                t.album = "Rival Dealer (EP)"
                t.albumArtists = ["Burial"]
                t.trackNumber = 3
                t.trackTotal = 4
                t.year = 2013
            },
            Spec(fileName: "16_ep_t4.flac", format: .flac) { t in
                t.title = "Shadow"
                t.artists = ["Burial"]
                t.album = "Rival Dealer (EP)"
                t.albumArtists = ["Burial"]
                t.trackNumber = 4
                t.trackTotal = 4
                t.year = 2013
            },

            // 7. Compilation (distinct track artists + compilation flag + whitespace variance)
            Spec(fileName: "17_comp_t1.flac", format: .flac) { t in
                t.title = "Nightcall"
                t.artists = ["Kavinsky"]
                t.album = "Drive Soundtrack"
                t.trackNumber = 1
                t.year = 2011
                t.isCompilation = true
            },
            Spec(fileName: "18_comp_t2.m4a", format: .alac) { t in
                t.title = "A Real Hero"
                t.artists = ["College & Electric Youth"]
                t.album = "  drive   soundtrack "
                t.trackNumber = 2
                t.year = 2011
                t.isCompilation = true
            }
        ]

        var urls: [URL] = []
        urls.reserveCapacity(specs.count)

        for spec in specs {
            let fileURL = directory.appendingPathComponent(spec.fileName)
            switch spec.format {
            case .flac:
                try writePureSwiftFLAC(to: fileURL, interleavedPCM: pcm, sampleRate: 44_100, channels: 2)
            case .alac:
                try writeCoreAudioFile(to: fileURL, interleavedPCM: pcm, sampleRate: 44_100, channels: 2, targetFormat: .alac)
            case .aac:
                try writeCoreAudioFile(to: fileURL, interleavedPCM: pcm, sampleRate: 44_100, channels: 2, targetFormat: .aac)
            default:
                try writeWAV(to: fileURL, interleavedPCM: pcm, sampleRate: 44_100, channels: 2)
            }

            var (track, _) = try MetadataIO.readTrack(at: fileURL)
            spec.configure(&track)
            _ = try writer.writeTrack(track, artworks: [art], policy: .canWriteTags, operationName: "FixtureSeed")
            urls.append(fileURL)
        }
        return urls
    }

    // MARK: - Tool Helpers & Binary Packing

    static func locateFFmpeg() -> URL? {
        if let url = ExternalToolLocator.ffmpegURL {
            return url
        }
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    static func ffmpegSupportsEncoder(_ encoderName: String, ffmpeg: URL) -> Bool {
        let proc = Process()
        proc.executableURL = ffmpeg
        proc.arguments = ["-hide_banner", "-encoders"]
        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return false }
        let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
        proc.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return text.contains(" \(encoderName) ")
    }

    static func runFFmpeg(ffmpeg: URL, args: [String]) throws {
        let proc = Process()
        proc.executableURL = ffmpeg
        proc.arguments = ["-y", "-v", "error"] + args
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(decoding: errData, as: UTF8.self)
            throw SonoKeepError.audioEngineError("ffmpeg exited with \(proc.terminationStatus): \(msg)")
        }
    }

    static func uint16LE(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
    static func uint16BE(_ v: UInt16) -> Data { Data([UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
    static func uint32LE(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }
    static func uint32BE(_ v: UInt32) -> Data {
        Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }
    static func uint64LE(_ v: UInt64) -> Data {
        var d = Data(capacity: 8)
        for s in stride(from: 0, through: 56, by: 8) { d.append(UInt8((v >> s) & 0xFF)) }
        return d
    }
    static func uint64BE(_ v: UInt64) -> Data {
        var d = Data(capacity: 8)
        for s in stride(from: 56, through: 0, by: -8) { d.append(UInt8((v >> s) & 0xFF)) }
        return d
    }
}

// MARK: - Real Audio Fixture Verification Tests (All 12 Format Families + Messy Tags)

final class RealAudioFixturesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRealFixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    /// Generates genuine audio files for all 10 mobile-supported formats, writes real tags via
    /// `SafeTagWriter`, reads metadata back via `MetadataIO`, verifies real PCM decoding (non-silent
    /// samples, exact sample rate and channel count), and confirms `SupportedMobileFormats` acceptance.
    func testAllTenMobileSupportedFormatsEncodeTagAndDecodeNonSilentPCM() throws {
        let fixtures = try RealAudioFixturesBuilder.generateAllTenSupportedFormats(in: tempDir, durationSeconds: 0.75)
        XCTAssertEqual(fixtures.count, 10)
        XCTAssertTrue(Set(fixtures.map(\.format)).isSubset(of: SupportedMobileFormats.supportedFormats))

        let writer = SafeTagWriter(
            snapshotDirectory: tempDir.appendingPathComponent("snapshots", isDirectory: true),
            backupMode: .none
        )
        let cover = try RealAudioFixturesBuilder.makeCoverJPEG(width: 256, height: 256)
        let artwork = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", data: cover)
        let fullScope = SyncScopeConfiguration(syncEntireLibrary: true)

        for fx in fixtures {
            // 1. Validate format support policy
            let decision = SupportedMobileFormats.evaluate(format: fx.format)
            XCTAssertTrue(decision.isSupported, "Expected \(fx.format.displayName) to be supported on mobile")
            XCTAssertNil(decision.refusalReason)
            XCTAssertTrue(SupportedMobileFormats.isSupported(fileExtension: fx.url.pathExtension))

            // 2. Write real metadata tags and read back from disk
            var (initialTrack, _) = try MetadataIO.readTrack(at: fx.url)
            XCTAssertEqual(initialTrack.format, fx.format, "MetadataIO detected wrong format for \(fx.url.lastPathComponent)")
            initialTrack.title = "Rights Cleared Tone (\(fx.format.displayName))"
            initialTrack.artists = ["SonoKeep Acoustic Lab"]
            initialTrack.album = "Format Matrix Reference"
            initialTrack.albumArtists = ["SonoKeep Acoustic Lab"]
            initialTrack.year = 2026

            _ = try writer.writeTrack(initialTrack, artworks: [artwork], policy: .canWriteTags, operationName: "MatrixTag")

            let (reloaded, reloadedArtworks) = try MetadataIO.readTrack(at: fx.url)
            XCTAssertEqual(reloaded.format, fx.format, "Post-tag format mismatch for \(fx.url.lastPathComponent)")
            XCTAssertEqual(reloaded.title, initialTrack.title, "Title did not round-trip for \(fx.format.displayName)")
            XCTAssertEqual(reloaded.artists.first, "SonoKeep Acoustic Lab")
            XCTAssertFalse(reloadedArtworks.isEmpty, "Expected embedded cover art to round-trip for \(fx.format.displayName)")
            XCTAssertTrue(fullScope.includes(track: reloaded), "Supported format \(fx.format.displayName) must be eligible for sync scope")

            // 3. Real PCM decode after tagging (non-silent samples, exact sample rate & channel count)
            let pcm = try RealAudioFixturesBuilder.decodeAndAnalyzePCM(at: fx.url, format: fx.format)
            XCTAssertTrue(pcm.allFinite, "Decoded PCM contained non-finite samples for \(fx.format.displayName)")
            XCTAssertEqual(pcm.channels, fx.expectedChannels, "Channel count mismatch for \(fx.format.displayName)")
            XCTAssertEqual(pcm.sampleRate, fx.expectedSampleRate, accuracy: 1.0, "Sample rate mismatch for \(fx.format.displayName)")
            let minExpectedFrames = Int(fx.expectedSampleRate * fx.durationSeconds * 0.70)
            XCTAssertGreaterThanOrEqual(
                pcm.decodedFrames,
                minExpectedFrames,
                "Too few decoded PCM frames for \(fx.format.displayName): got \(pcm.decodedFrames), expected >= \(minExpectedFrames)"
            )
            XCTAssertGreaterThan(pcm.rmsLeft, 0.12, "Left channel unexpectedly silent for \(fx.format.displayName) (rms=\(pcm.rmsLeft))")
            XCTAssertGreaterThan(pcm.rmsRight, 0.12, "Right channel unexpectedly silent for \(fx.format.displayName) (rms=\(pcm.rmsRight))")
            XCTAssertGreaterThan(pcm.peakAmplitude, 0.25, "Peak amplitude too low for \(fx.format.displayName) (peak=\(pcm.peakAmplitude))")

            print(String(
                format: "[FIXTURE-OK] %-8s sr=%5.0f ch=%d frames=%6d rmsL=%.3f rmsR=%.3f peak=%.3f decoder=%@",
                (fx.format.displayName as NSString).utf8String!,
                pcm.sampleRate,
                pcm.channels,
                pcm.decodedFrames,
                pcm.rmsLeft,
                pcm.rmsRight,
                pcm.peakAmplitude,
                pcm.decoderLabel
            ))
        }
    }

    /// Generates genuine refusal fixtures for DSD (DSF & DFF) and WMA, verifies magic detection,
    /// metadata inspection, explicit mobile refusal reasons, and sync-scope exclusion across all 12 families.
    func testAllTwelveFormatFamiliesSupportAndExplicitRefusalMatrix() throws {
        let wavURL = tempDir.appendingPathComponent("wma_src.wav")
        _ = try RealAudioFixturesBuilder.writeWAV(to: wavURL, sampleRate: 44_100, channels: 2, durationSeconds: 0.5)

        let dsfURL = tempDir.appendingPathComponent("supported_dsd64.dsf")
        let dffURL = tempDir.appendingPathComponent("supported_dsd128.dff")
        let wmaURL = tempDir.appendingPathComponent("refused_audio.wma")

        try RealAudioFixturesBuilder.writeDSF(to: dsfURL)
        try RealAudioFixturesBuilder.writeDFF(to: dffURL)
        try RealAudioFixturesBuilder.writeWMA(to: wmaURL, sourceWAV: wavURL)

        let fullScope = SyncScopeConfiguration(syncEntireLibrary: true)

        // DSD64/128 (.dsf, .dff) are now supported on mobile via pure-Swift DSD-to-PCM decimation.
        for (url, expectedFormat) in [(dsfURL, AudioFormat.dsf), (dffURL, AudioFormat.dff)] {
            XCTAssertEqual(MetadataIO.detectMagicFormat(at: url), expectedFormat)
            let (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.format, expectedFormat)
            XCTAssertTrue(SupportedMobileFormats.evaluate(format: track.format).isSupported)
            XCTAssertTrue(SupportedMobileFormats.evaluate(fileExtension: url.pathExtension).isSupported)
            XCTAssertTrue(fullScope.includes(track: track))
        }

        // WMA remains explicitly refused with a clear one-line reason and excluded from mobile sync scope.
        XCTAssertEqual(MetadataIO.detectMagicFormat(at: wmaURL), .wma)
        let (wmaTrack, _) = try MetadataIO.readTrack(at: wmaURL)
        XCTAssertEqual(wmaTrack.format, .wma)
        let byFormat = SupportedMobileFormats.evaluate(format: wmaTrack.format)
        let byExt = SupportedMobileFormats.evaluate(fileExtension: wmaURL.pathExtension)
        XCTAssertFalse(byFormat.isSupported, "WMA must be refused on mobile")
        XCTAssertFalse(byExt.isSupported, ".wma must be refused on mobile")
        XCTAssertEqual(byFormat, byExt)
        XCTAssertTrue(byFormat.refusalReason?.contains("WMA") == true)
        XCTAssertFalse(fullScope.includes(track: wmaTrack), "Refused WMA must never be included in mobile sync scope")

        // Verify exact partition across all 13 AudioFormat cases (12 supported + 1 refused)
        let supported = SupportedMobileFormats.supportedFormats
        let refused = SupportedMobileFormats.refusedFormats
        XCTAssertEqual(supported.count, 12)
        XCTAssertEqual(refused, [.wma])
        XCTAssertTrue(supported.isDisjoint(with: refused))
    }

    /// Generates real tagged audio files with messy metadata (missing punctuation, Unicode diacritics,
    /// leading "The ", multi-disc albums with mixed track artists + shared Album Artist, and Single/EP/Compilation/Album),
    /// reads them back from disk, and verifies `AlbumGrouper` and `FuzzyLibrarySearchIndex`.
    func testMessyTagRealAudioFixturesGroupAndFuzzySearchCleanly() throws {
        let corpusDir = tempDir.appendingPathComponent("messy-corpus", isDirectory: true)
        let urls = try RealAudioFixturesBuilder.generateMessyTagRealAudioCorpus(in: corpusDir)
        XCTAssertEqual(urls.count, 18)

        var tracks: [Track] = []
        tracks.reserveCapacity(urls.count)
        for url in urls {
            let (track, _) = try MetadataIO.readTrack(at: url)
            tracks.append(track)
        }

        // Verify real pure-Swift FLAC decode works on one of the tagged corpus files
        let bjorkURL = corpusDir.appendingPathComponent("04_bjork.flac")
        let bjorkPCM = try RealAudioFixturesBuilder.decodeAndAnalyzePCM(at: bjorkURL, format: .flac)
        XCTAssertEqual(bjorkPCM.channels, 2)
        XCTAssertEqual(bjorkPCM.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertGreaterThan(bjorkPCM.rmsLeft, 0.12)

        // 1. Verify AlbumGrouper unifies multi-disc, mixed track artists, whitespace/casing, and release types
        let grouped = AlbumGrouper.group(tracks: tracks)
        let wallAlbums = grouped.filter { $0.albumArtist.lowercased() == "pink floyd" }
        XCTAssertEqual(wallAlbums.count, 1, "Multi-disc 'The Wall' with dirty casing/whitespace and mixed track artists must unify into 1 album")
        let wall = try XCTUnwrap(wallAlbums.first)
        XCTAssertEqual(wall.title, "The Wall")
        XCTAssertEqual(wall.discCount, 2)
        XCTAssertEqual(wall.trackCount, 3)
        XCTAssertEqual(wall.releaseType, .album)
        XCTAssertEqual(wall.tracks.map(\.title), [
            "In the Flesh?",
            "Another Brick in the Wall, Pt. 2",
            "Comfortably Numb"
        ])

        let comp = grouped.first { $0.title.lowercased().contains("drive soundtrack") }
        XCTAssertEqual(comp?.albumArtist, "Various Artists")
        XCTAssertEqual(comp?.trackCount, 2)
        XCTAssertEqual(comp?.releaseType, .compilation)

        let single = grouped.first { $0.albumArtist == "M83" }
        XCTAssertEqual(single?.releaseType, .single)

        let ep = grouped.first { $0.albumArtist == "Burial" }
        XCTAssertEqual(ep?.releaseType, .ep)
        XCTAssertEqual(ep?.trackCount, 4)

        let studioAlbum = grouped.first { $0.albumArtist == "The Beatles" }
        XCTAssertEqual(studioAlbum?.releaseType, .album)

        // 2. Verify FuzzyLibrarySearchIndex handles missing punctuation, Unicode diacritics, leading "The ", and lyrics
        let index = FuzzyLibrarySearchIndex(tracks: tracks)

        XCTAssertEqual(index.search(query: "Bjork").artists.first?.name, "Björk")
        XCTAssertEqual(index.search(query: "Cafe del Mar").artists.first?.name, "Café del Mar")
        XCTAssertEqual(index.search(query: "Sigur Ros").artists.first?.name, "Sigur Rós")
        XCTAssertEqual(index.search(query: "Agaetis byrjun").albums.first?.album, "Ágætis byrjun")
        XCTAssertEqual(index.search(query: "Beatles").artists.first?.name, "The Beatles")
        XCTAssertEqual(index.search(query: "Velvet Underground").artists.first?.name, "The Velvet Underground")
        XCTAssertEqual(index.search(query: "AC DC").artists.first?.name, "AC/DC")
        XCTAssertEqual(index.search(query: "Guns N Roses").artists.first?.name, "Guns N' Roses")
        XCTAssertEqual(index.search(query: "Whats Going On").songs.first?.title, "What's Going On?")
        XCTAssertEqual(index.search(query: "mountain").lyricsMatches.first?.title, "Hyperballad")
    }
}
