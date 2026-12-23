import XCTest
import Foundation
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeepAudio

/// Comprehensive end-to-end verification of SonoKeep's 4 built-in native sandbox codecs:
/// Opus (.opus), Ogg Vorbis (.ogg), WavPack (.wv), and Monkey's Audio (.ape).
///
/// Fixture creation uses `/opt/homebrew/bin/ffmpeg` ONLY as an offline test-fixture encoder
/// (never invoked by SonoKeep's decoders, scanners, fingerprinter, or CoreAudio converter).
/// Under `SONOKEEP_MAC_APP_STORE=1`, `ExternalToolLocator.ffmpegURL` and `FFmpegPipeDecoder`
/// are completely disabled, proving 100% in-process sandbox-native execution with zero `Process()` calls.
final class NativeSandboxCodecsTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNativeCodecs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Fixture Generators (Test-only)

    private static func locateTestFFmpeg() throws -> URL {
        // Homebrew's ffmpeg cannot write surround Vorbis. SONOKEEP_TEST_FFMPEG points to one that can.
        let chosen = ProcessInfo.processInfo.environment["SONOKEEP_TEST_FFMPEG"].map { [$0] } ?? []
        let candidates = chosen + ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        let fm = FileManager.default
        for p in candidates where fm.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        throw XCTSkip("ffmpeg not found on test machine for generating real codec fixtures")
    }

    private func runFFmpeg(_ args: [String]) throws {
        let ffmpeg = try Self.locateTestFFmpeg()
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
            XCTFail("Test fixture ffmpeg failed (\(proc.terminationStatus)): \(msg)")
            throw NSError(domain: "TestFFmpeg", code: Int(proc.terminationStatus))
        }
    }

    private func ffmpegSupportsEncoder(_ encoderName: String) -> Bool {
        guard let ffmpeg = try? Self.locateTestFFmpeg() else { return false }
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

    /// Writes an uncompressed 16-bit or 24-bit signed PCM WAV file and returns exact expected Float32 interleaved samples.
    private func writePCMReferenceWAV(
        to url: URL,
        sampleRate: Int,
        channels: Int,
        bitDepth: Int,
        durationSeconds: Double,
        leftFreqHz: Double,
        rightFreqHz: Double,
        amplitude: Double = 0.5
    ) throws -> (expectedFloat: [Float], expectedInt16: [Int16]) {
        let frameCount = Int((Double(sampleRate) * durationSeconds).rounded())
        let bytesPerSample = bitDepth / 8
        let blockAlign = channels * bytesPerSample
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: "RIFF".utf8)
        appendLE32(&data, UInt32(36 + dataSize))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE32(&data, 16)
        appendLE16(&data, 1) // PCM
        appendLE16(&data, UInt16(channels))
        appendLE32(&data, UInt32(sampleRate))
        appendLE32(&data, UInt32(byteRate))
        appendLE16(&data, UInt16(blockAlign))
        appendLE16(&data, UInt16(bitDepth))
        data.append(contentsOf: "data".utf8)
        appendLE32(&data, UInt32(dataSize))

        var floats = [Float]()
        floats.reserveCapacity(frameCount * channels)
        var ints16 = [Int16]()
        if bitDepth == 16 { ints16.reserveCapacity(frameCount * channels) }

        let twoPi = 2.0 * Double.pi
        for f in 0..<frameCount {
            let t = Double(f) / Double(sampleRate)
            let sL = amplitude * (0.75 * sin(twoPi * leftFreqHz * t) + 0.25 * sin(twoPi * (leftFreqHz * 2.0) * t))
            let sR = amplitude * (0.75 * sin(twoPi * rightFreqHz * t) + 0.25 * sin(twoPi * (rightFreqHz * 2.0) * t))
            for ch in 0..<channels {
                let sample = (ch == 0) ? sL : sR
                if bitDepth == 16 {
                    let q = Int16(max(-32767.0, min(32767.0, (sample * 32767.0).rounded())))
                    appendLE16(&data, UInt16(bitPattern: q))
                    ints16.append(q)
                    floats.append(Float(q) / 32768.0)
                } else {
                    let q = Int32(max(-8388607.0, min(8388607.0, (sample * 8388607.0).rounded())))
                    let u = UInt32(bitPattern: q)
                    data.append(UInt8(u & 0xFF))
                    data.append(UInt8((u >> 8) & 0xFF))
                    data.append(UInt8((u >> 16) & 0xFF))
                    floats.append(Float(q) / 8388608.0)
                }
            }
        }
        try data.write(to: url)
        return (floats, ints16)
    }

    /// Generates a genuine spec-compliant Monkey's Audio (APE v3.99) file at any compression level:
    /// 1000 (Fast), 2000 (Normal), 3000 (High), 4000 (Extra High), or 5000 (Insane),
    /// with CRC-32 frames and full seektable (cross-verified bit-exact against ffmpeg `-err_detect +crccheck`).
    private func encodeAPEv399Fast(
        interleavedPCM: [Int16],
        channels: Int,
        sampleRate: Int,
        blocksPerFrame: Int = 36864
    ) -> Data {
        encodeAPEv399(
            interleavedPCM: interleavedPCM,
            channels: channels,
            sampleRate: sampleRate,
            compressionLevel: 1000,
            blocksPerFrame: blocksPerFrame
        )
    }

    private func encodeAPEv399(
        interleavedPCM: [Int16],
        channels: Int,
        sampleRate: Int,
        compressionLevel: UInt16,
        blocksPerFrame: Int = 36864
    ) -> Data {
        final class NNFilterEncoder {
            let order: Int
            let fracbits: Int
            var pos: Int = 0
            var avg: Int32 = 0
            let coeffs: UnsafeMutablePointer<Int16>
            let delay: UnsafeMutablePointer<Int16>
            let adapt: UnsafeMutablePointer<Int16>
            let bufCount: Int
            static let windowElems = 1024

            init(order: Int, fracbits: Int) {
                self.order = order
                self.fracbits = fracbits
                self.bufCount = order + Self.windowElems
                self.coeffs = UnsafeMutablePointer<Int16>.allocate(capacity: order)
                self.delay = UnsafeMutablePointer<Int16>.allocate(capacity: bufCount)
                self.adapt = UnsafeMutablePointer<Int16>.allocate(capacity: bufCount)
                self.coeffs.initialize(repeating: 0, count: order)
                self.delay.initialize(repeating: 0, count: bufCount)
                self.adapt.initialize(repeating: 0, count: bufCount)
            }

            deinit {
                coeffs.deallocate()
                delay.deallocate()
                adapt.deallocate()
            }

            func reset() {
                coeffs.update(repeating: 0, count: order)
                delay.update(repeating: 0, count: bufCount)
                adapt.update(repeating: 0, count: bufCount)
                pos = 0
                avg = 0
            }

            @inline(__always)
            func compress(_ input: Int32) -> Int32 {
                var udot: UInt32 = 0
                let p = pos
                let n = order
                let dPtr = delay.advanced(by: p)
                let cPtr = coeffs
                var i = 0
                while i < n {
                    let prod = Int32(dPtr[i]) &* Int32(cPtr[i])
                    udot &+= UInt32(bitPattern: prod)
                    i &+= 1
                }
                let pred = Int32(bitPattern: udot &+ (UInt32(1) << (fracbits - 1))) >> fracbits
                let out = input &- pred

                let aPtr = adapt.advanced(by: p)
                if out > 0 {
                    var j = 0
                    while j < n {
                        cPtr[j] = Int16(bitPattern: UInt16(bitPattern: cPtr[j]) &+ UInt16(bitPattern: aPtr[j]))
                        j &+= 1
                    }
                } else if out < 0 {
                    var j = 0
                    while j < n {
                        cPtr[j] = Int16(bitPattern: UInt16(bitPattern: cPtr[j]) &- UInt16(bitPattern: aPtr[j]))
                        j &+= 1
                    }
                }

                let idx = p &+ n
                let clipped: Int16 = input > 32767 ? 32767 : (input < -32768 ? -32768 : Int16(input))
                delay[idx] = clipped

                let uabs: UInt32 = input < 0 ? (0 &- UInt32(bitPattern: input)) : UInt32(bitPattern: input)
                let abs64 = Int64(uabs)
                let avg64 = Int64(avg)
                let sgnVal: Int32 = input > 0 ? 1 : (input < 0 ? -1 : 0)
                let ad: Int16
                if abs64 > avg64 * 3 {
                    ad = Int16(sgnVal * 32)
                } else if abs64 > (avg64 * 4) / 3 {
                    ad = Int16(sgnVal * 16)
                } else if abs64 > 0 {
                    ad = Int16(sgnVal * 8)
                } else {
                    ad = 0
                }
                adapt[idx] = ad
                adapt[idx &- 1] >>= 1
                adapt[idx &- 2] >>= 1
                adapt[idx &- 8] >>= 1

                var nextAvg = avg64 + (abs64 - avg64) / 16
                if nextAvg > Int64(Int32.max) { nextAvg = Int64(Int32.max) }
                if nextAvg < 0 { nextAvg = 0 }
                avg = Int32(nextAvg)

                pos = p &+ 1
                if pos >= Self.windowElems {
                    delay.update(from: delay.advanced(by: Self.windowElems), count: n)
                    adapt.update(from: adapt.advanced(by: Self.windowElems), count: n)
                    pos = 0
                }
                return out
            }
        }

        // Encoder applies NNFilter stages largest -> smallest (reverse of decoder's smallest -> largest).
        let nnSpecs: [(Int, Int)]
        switch compressionLevel {
        case 1000: nnSpecs = []
        case 2000: nnSpecs = [(16, 11)]
        case 3000: nnSpecs = [(64, 11)]
        case 4000: nnSpecs = [(256, 13), (32, 10)]
        case 5000: nnSpecs = [(1280, 15), (256, 13), (16, 11)]
        default: fatalError("Unsupported APE compression level \(compressionLevel)")
        }
        let nnEncoders: [[NNFilterEncoder]] = (0..<channels).map { _ in
            nnSpecs.map { NNFilterEncoder(order: $0.0, fracbits: $0.1) }
        }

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
            for chEncs in nnEncoders {
                for enc in chEncs { enc.reset() }
            }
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
                    var res = curA &- (pA >> 10)
                    if res > 0 { for k in 0..<4 { cA[0][k] &+= aA[0][k] } }
                    else if res < 0 { for k in 0..<4 { cA[0][k] &-= aA[0][k] } }
                    for enc in nnEncoders[0] {
                        res = enc.compress(res)
                    }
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
                    var outX = outs[0]
                    var outY = outs[1]
                    for enc in nnEncoders[0] { outX = enc.compress(outX) }
                    for enc in nnEncoders[1] { outY = enc.compress(outY) }
                    encVal(&ks0, outX)
                    encVal(&ks1, outY)
                }
            }
            norm()
            for _ in 0..<5 { shiftLow() }
        }

        let alignedLen = (bsPos + 3) & ~3
        if bs.count < alignedLen { bs.append(contentsOf: repeatElement(0, count: alignedLen - bs.count)) }

        var out = Data([0x4D, 0x41, 0x43, 0x20])
        out.append(contentsOf: le16(3990) + le16(0) + le32(52) + le32(24) + le32(UInt32(totalFrames * 4)) + le32(0) + le32(UInt32(alignedLen)) + le32(0) + le32(0) + [UInt8](repeating: 0, count: 16))
        out.append(contentsOf: le16(compressionLevel) + le16(0) + le32(UInt32(blocksPerFrame)) + le32(UInt32(finalBlocks)) + le32(UInt32(totalFrames)) + le16(16) + le16(UInt16(channels)) + le32(UInt32(sampleRate)))
        for s in seektable { out.append(contentsOf: le32(s)) }
        out.append(contentsOf: bs[0..<alignedLen])
        return out
    }

    // MARK: - Signal Analysis Helpers

    private func decodeAll(decoder: any PCMStreamDecoder) throws -> [Float] {
        let ch = decoder.format.channels
        var result = [Float]()
        var chunk = [Float](repeating: 0, count: 4096 * ch)
        while true {
            let n = try chunk.withUnsafeMutableBufferPointer { buf in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: 4096)
            }
            if n == 0 { break }
            result.append(contentsOf: chunk.prefix(n * ch))
        }
        return result
    }

    private func readFixedFrames(decoder: any PCMStreamDecoder, frames: Int) throws -> [Float] {
        let ch = decoder.format.channels
        var out = [Float](repeating: 0, count: frames * ch)
        var got = 0
        while got < frames {
            let n = try out.withUnsafeMutableBufferPointer { buf in
                try decoder.readFrames(into: buf.baseAddress!.advanced(by: got * ch), maxFrames: frames - got)
            }
            if n == 0 { break }
            got += n
        }
        return Array(out.prefix(got * ch))
    }

    private func computeRMS(_ samples: [Float], channel: Int, totalChannels: Int) -> Double {
        let frames = samples.count / totalChannels
        guard frames > 0 else { return 0 }
        var sumSq = 0.0
        for f in 0..<frames {
            let v = Double(samples[f * totalChannels + channel])
            sumSq += v * v
        }
        return sqrt(sumSq / Double(frames))
    }

    /// Computes dominant frequency (in Hz) over a Hann-windowed slice using direct DFT over a focused grid.
    private func dominantFrequencyHz(
        _ samples: [Float],
        channel: Int,
        totalChannels: Int,
        sampleRate: Double,
        startFrame: Int = 2048,
        windowFrames: Int = 8192,
        searchRange: ClosedRange<Int> = 200...1200
    ) -> Double {
        let totalFrames = samples.count / totalChannels
        let start = min(startFrame, max(0, totalFrames - windowFrames))
        let n = min(windowFrames, totalFrames - start)
        guard n >= 256 else { return 0 }

        var windowed = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let w = 0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / Double(n - 1)))
            windowed[i] = Double(samples[(start + i) * totalChannels + channel]) * w
        }

        // Coarse search in 5 Hz steps, then fine 1 Hz refinement around peak
        func mag(at freq: Double) -> Double {
            let omega = 2.0 * Double.pi * freq / sampleRate
            let coeff = 2.0 * cos(omega)
            var s0 = 0.0, s1 = 0.0, s2 = 0.0
            for x in windowed {
                s0 = x + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            return sqrt(max(0.0, s1 * s1 + s2 * s2 - coeff * s1 * s2))
        }

        var bestFreq = Double(searchRange.lowerBound)
        var bestMag = -1.0
        var f = searchRange.lowerBound
        while f <= searchRange.upperBound {
            let m = mag(at: Double(f))
            if m > bestMag {
                bestMag = m
                bestFreq = Double(f)
            }
            f += 5
        }
        let lo = max(Double(searchRange.lowerBound), bestFreq - 6.0)
        let hi = min(Double(searchRange.upperBound), bestFreq + 6.0)
        var fine = lo
        while fine <= hi {
            let m = mag(at: fine)
            if m > bestMag {
                bestMag = m
                bestFreq = fine
            }
            fine += 0.5
        }
        return bestFreq
    }

    private func normalizedCorrelation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<n {
            let x = Double(a[i]), y = Double(b[i])
            ab += x * y
            aa += x * x
            bb += y * y
        }
        let denom = sqrt(aa * bb)
        return denom > 1e-12 ? ab / denom : 0
    }

    private func maxAbsDiff(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        var m: Float = 0
        for i in 0..<n {
            let d = abs(a[i] - b[i])
            if d > m { m = d }
        }
        return m
    }

    private func assertSandboxRuntimeInvariant(decoder: any PCMStreamDecoder) {
        XCTAssertFalse(
            decoder.format.decoderName.localizedCaseInsensitiveContains("ffmpeg"),
            "Expected built-in native sandbox decoder, got \(decoder.format.decoderName)"
        )
        #if MAC_APP_STORE
        XCTAssertNil(ExternalToolLocator.ffmpegURL)
        XCTAssertNil(FFmpegPipeDecoder.locateBinary(named: "ffmpeg"))
        #endif
    }

    private func verifyMetadataScannersAndCoreAudioConvert(
        url: URL,
        format: AudioFormat,
        expectedRate: Int,
        expectedChannels: Int
    ) async throws {
        // 1. ReplayGain 2.0 native scan
        let rg = try await ReplayGainScanner.scanTrack(at: url)
        XCTAssertTrue(rg.integratedLUFS.isFinite && rg.integratedLUFS > -50.0, "\(format): ReplayGain LUFS should be non-silent, got \(rg.integratedLUFS)")
        XCTAssertGreaterThan(rg.trackPeak, 0.05, "\(format): ReplayGain peak should be non-silent")

        // 2. Dynamic Range DR14 native scan
        let dr = try await DynamicRangeScanner.scanTrack(at: url)
        XCTAssertGreaterThan(dr.peakDb, -30.0, "\(format): DR14 peakDb should be non-silent")
        XCTAssertGreaterThan(dr.rmsDb, -35.0, "\(format): DR14 rmsDb should be non-silent")

        // 3. Acoustic Fingerprinter native scan
        let fp = try await AudioFingerprinter.fingerprint(for: url)
        XCTAssertTrue(fp.hasPrefix("mbaf1:") && fp.count > 16, "\(format): Fingerprint should be valid")

        // 4. WaveformAnalyzer native scan
        let env = try await WaveformAnalyzer().analyze(url: url, format: format, bins: 64)
        XCTAssertEqual(env.peaks.count, 64)
        XCTAssertGreaterThan(env.peaks.max() ?? 0, 0.5, "\(format): Waveform peak envelope should be non-silent")

        // 5. Native CoreAudio FormatConverter (source -> WAV, zero FFmpeg!)
        let wavOut = tempDir.appendingPathComponent("converted-\(format.rawValue).wav")
        let track = Track(
            filePath: url.path,
            format: format,
            sampleRate: expectedRate,
            bitDepth: 16,
            channels: expectedChannels,
            title: "Native \(format.displayName)"
        )
        let wavPreset = ConversionPreset(
            id: "test-wav",
            name: "WAV",
            targetFormat: .wav,
            preserveTags: false,
            preserveArtwork: false
        )
        let conv = try await FormatConverter.convert(track: track, outputURL: wavOut, preset: wavPreset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: conv.outputPath))
        XCTAssertEqual(conv.outputTrack.channels, expectedChannels)
        XCTAssertEqual(conv.outputTrack.sampleRate, expectedRate)
        XCTAssertGreaterThan(conv.outputTrack.durationSeconds, 1.0)
    }

    // MARK: - 1. Native Ogg Opus (.opus)

    func testNativeOpusDecodeSeekAndScanners() async throws {
        let refWAV = tempDir.appendingPathComponent("opus_src.wav")
        let opusURL = tempDir.appendingPathComponent("tone.opus")
        _ = try writePCMReferenceWAV(
            to: refWAV, sampleRate: 48000, channels: 2, bitDepth: 16,
            durationSeconds: 2.0, leftFreqHz: 440.0, rightFreqHz: 660.0
        )
        try runFFmpeg(["-i", refWAV.path, "-c:a", "libopus", "-b:a", "128k", opusURL.path])

        let decoder = try AudioDecoderFactory.open(url: opusURL)
        defer { decoder.close() }
        assertSandboxRuntimeInvariant(decoder: decoder)

        XCTAssertEqual(decoder.format.channels, 2)
        XCTAssertEqual(decoder.format.sampleRate, 48_000, accuracy: 0.5)
        XCTAssertEqual(decoder.format.durationSeconds, 2.0, accuracy: 0.05)

        let fullPCM = try decodeAll(decoder: decoder)
        let decodedFrames = fullPCM.count / 2
        XCTAssertEqual(decodedFrames, Int(decoder.format.totalFrames))

        let rmsL = computeRMS(fullPCM, channel: 0, totalChannels: 2)
        let rmsR = computeRMS(fullPCM, channel: 1, totalChannels: 2)
        let freqL = dominantFrequencyHz(fullPCM, channel: 0, totalChannels: 2, sampleRate: 48000)
        let freqR = dominantFrequencyHz(fullPCM, channel: 1, totalChannels: 2, sampleRate: 48000)

        XCTAssertGreaterThan(rmsL, 0.20)
        XCTAssertGreaterThan(rmsR, 0.20)
        XCTAssertEqual(freqL, 440.0, accuracy: 4.0)
        XCTAssertEqual(freqR, 660.0, accuracy: 4.0)

        // Mid-track seek accuracy at 1.0s (48000 frames)
        let seekFrame: Int64 = 48_000
        try decoder.seek(toFrame: seekFrame)
        XCTAssertEqual(decoder.currentFrame, seekFrame)
        let afterSeek = try readFixedFrames(decoder: decoder, frames: 8192)
        let unseekedSlice = Array(fullPCM[(Int(seekFrame) * 2)..<((Int(seekFrame) + 8192) * 2)])
        let seekCorr = normalizedCorrelation(afterSeek, unseekedSlice)
        XCTAssertGreaterThan(seekCorr, 0.995, "Opus mid-track seek correlation should exceed 0.995, got \(seekCorr)")

        // Seek back to 0 and verify clean restart
        try decoder.seek(toFrame: 0)
        let restarted = try readFixedFrames(decoder: decoder, frames: 4096)
        XCTAssertGreaterThan(normalizedCorrelation(restarted, Array(fullPCM.prefix(4096 * 2))), 0.995)

        print(String(format: "[METRIC] Opus: sr=%.0f ch=%d frames=%d rmsL=%.4f freqL=%.1fHz freqR=%.1fHz seekCorr=%.6f",
                     decoder.format.sampleRate, decoder.format.channels, decodedFrames, rmsL, freqL, freqR, seekCorr))

        try await verifyMetadataScannersAndCoreAudioConvert(url: opusURL, format: .opus, expectedRate: 48000, expectedChannels: 2)
    }

    // MARK: - 2. Native Ogg Vorbis (.ogg)

    func testNativeOggVorbisDecodeSeekAndScanners() async throws {
        let refWAV = tempDir.appendingPathComponent("vorbis_src.wav")
        let oggURL = tempDir.appendingPathComponent("tone.ogg")
        _ = try writePCMReferenceWAV(
            to: refWAV, sampleRate: 44100, channels: 2, bitDepth: 16,
            durationSeconds: 2.0, leftFreqHz: 440.0, rightFreqHz: 880.0
        )
        try runFFmpeg(["-i", refWAV.path, "-c:a", "vorbis", "-strict", "-2", "-b:a", "192k", oggURL.path])

        let decoder = try AudioDecoderFactory.open(url: oggURL)
        defer { decoder.close() }
        assertSandboxRuntimeInvariant(decoder: decoder)

        XCTAssertEqual(decoder.format.channels, 2)
        XCTAssertEqual(decoder.format.sampleRate, 44_100, accuracy: 0.5)
        XCTAssertEqual(decoder.format.durationSeconds, 2.0, accuracy: 0.08)

        let fullPCM = try decodeAll(decoder: decoder)
        let decodedFrames = fullPCM.count / 2
        XCTAssertGreaterThan(decodedFrames, 85_000)

        let rmsL = computeRMS(fullPCM, channel: 0, totalChannels: 2)
        let rmsR = computeRMS(fullPCM, channel: 1, totalChannels: 2)
        let freqL = dominantFrequencyHz(fullPCM, channel: 0, totalChannels: 2, sampleRate: 44100)
        let freqR = dominantFrequencyHz(fullPCM, channel: 1, totalChannels: 2, sampleRate: 44100)

        XCTAssertGreaterThan(rmsL, 0.20)
        XCTAssertGreaterThan(rmsR, 0.20)
        XCTAssertEqual(freqL, 440.0, accuracy: 5.0)
        XCTAssertEqual(freqR, 880.0, accuracy: 5.0)

        // Mid-track seek accuracy at 1.0s (44100 frames)
        let seekFrame: Int64 = 44_100
        try decoder.seek(toFrame: seekFrame)
        let afterSeek = try readFixedFrames(decoder: decoder, frames: 8192)
        let unseekedSlice = Array(fullPCM[(Int(seekFrame) * 2)..<((Int(seekFrame) + 8192) * 2)])
        let seekDiff = maxAbsDiff(afterSeek, unseekedSlice)
        let seekCorr = normalizedCorrelation(afterSeek, unseekedSlice)
        XCTAssertLessThan(seekDiff, 1e-4, "Vorbis mid-track seek max diff should be < 1e-4, got \(seekDiff)")
        XCTAssertGreaterThan(seekCorr, 0.9999)

        print(String(format: "[METRIC] Vorbis: sr=%.0f ch=%d frames=%d rmsL=%.4f freqL=%.1fHz freqR=%.1fHz seekMaxDiff=%.2e",
                     decoder.format.sampleRate, decoder.format.channels, decodedFrames, rmsL, freqL, freqR, seekDiff))

        try await verifyMetadataScannersAndCoreAudioConvert(url: oggURL, format: .ogg, expectedRate: 44100, expectedChannels: 2)
    }

    // MARK: - 3. Native WavPack (.wv) — Lossless Bit-Exact 16-bit & 24-bit

    func testNativeWavPackBitExactDecodeSeekAndScanners() async throws {
        // 16-bit 44.1 kHz stereo
        let wav16 = tempDir.appendingPathComponent("wv16_src.wav")
        let wv16 = tempDir.appendingPathComponent("lossless16.wv")
        let (expected16, _) = try writePCMReferenceWAV(
            to: wav16, sampleRate: 44100, channels: 2, bitDepth: 16,
            durationSeconds: 2.0, leftFreqHz: 440.0, rightFreqHz: 880.0
        )
        try runFFmpeg(["-i", wav16.path, "-c:a", "wavpack", wv16.path])

        let dec16 = try AudioDecoderFactory.open(url: wv16)
        defer { dec16.close() }
        assertSandboxRuntimeInvariant(decoder: dec16)
        XCTAssertEqual(dec16.format.channels, 2)
        XCTAssertEqual(dec16.format.sampleRate, 44_100, accuracy: 0.5)
        XCTAssertEqual(dec16.format.bitDepth, 16)
        XCTAssertEqual(dec16.format.totalFrames, 88_200)

        let decoded16 = try decodeAll(decoder: dec16)
        XCTAssertEqual(decoded16.count, expected16.count)
        let maxErr16 = maxAbsDiff(decoded16, expected16)
        XCTAssertLessThan(maxErr16, 1e-6, "WavPack 16-bit lossless decode MUST be bit-exact (got maxErr=\(maxErr16))")

        // Mid-track seek bit-exactness
        let seekFrame: Int64 = 44_100
        try dec16.seek(toFrame: seekFrame)
        let seekSlice = try readFixedFrames(decoder: dec16, frames: 8192)
        let expectedSlice = Array(expected16[(Int(seekFrame) * 2)..<((Int(seekFrame) + 8192) * 2)])
        let seekErr16 = maxAbsDiff(seekSlice, expectedSlice)
        XCTAssertEqual(seekErr16, 0.0, "WavPack 16-bit seek must be bit-exact")

        // 24-bit 48 kHz stereo
        let wav24 = tempDir.appendingPathComponent("wv24_src.wav")
        let wv24 = tempDir.appendingPathComponent("lossless24.wv")
        let (expected24, _) = try writePCMReferenceWAV(
            to: wav24, sampleRate: 48000, channels: 2, bitDepth: 24,
            durationSeconds: 1.5, leftFreqHz: 523.25, rightFreqHz: 659.25
        )
        try runFFmpeg(["-i", wav24.path, "-c:a", "wavpack", wv24.path])

        let dec24 = try AudioDecoderFactory.open(url: wv24)
        defer { dec24.close() }
        assertSandboxRuntimeInvariant(decoder: dec24)
        // FFmpeg encodes 24-bit WAV into WavPack s32p (32-bit container with 24 significant bits)
        XCTAssertTrue(dec24.format.bitDepth == 24 || dec24.format.bitDepth == 32)
        XCTAssertEqual(dec24.format.sampleRate, 48_000, accuracy: 0.5)
        let decoded24 = try decodeAll(decoder: dec24)
        XCTAssertEqual(decoded24.count, expected24.count)
        let maxErr24 = maxAbsDiff(decoded24, expected24)
        XCTAssertLessThan(maxErr24, 1e-6, "WavPack 24-bit lossless decode MUST be bit-exact (got maxErr=\(maxErr24))")

        let freqL = dominantFrequencyHz(decoded16, channel: 0, totalChannels: 2, sampleRate: 44100)
        let rmsL = computeRMS(decoded16, channel: 0, totalChannels: 2)
        print(String(format: "[METRIC] WavPack: 16b_maxErr=%.2e 24b_maxErr=%.2e seekErr=%.2e rmsL=%.4f freqL=%.1fHz",
                     maxErr16, maxErr24, seekErr16, rmsL, freqL))

        try await verifyMetadataScannersAndCoreAudioConvert(url: wv16, format: .wavpack, expectedRate: 44100, expectedChannels: 2)
    }

    // MARK: - 4. Native Monkey's Audio (.ape) — Lossless Bit-Exact

    func testNativeAPEBitExactDecodeSeekAndScanners() async throws {
        let wavRef = tempDir.appendingPathComponent("ape_src.wav")
        let apeURL = tempDir.appendingPathComponent("lossless.ape")
        let (expectedFloat, expectedInt16) = try writePCMReferenceWAV(
            to: wavRef, sampleRate: 44100, channels: 2, bitDepth: 16,
            durationSeconds: 2.0, leftFreqHz: 440.0, rightFreqHz: 784.0
        )
        // Multi-frame APE v3.99 (36864 blocks/frame -> 3 frames for 88200 samples!)
        let apeData = encodeAPEv399Fast(interleavedPCM: expectedInt16, channels: 2, sampleRate: 44100, blocksPerFrame: 36864)
        try apeData.write(to: apeURL)

        let decoder = try AudioDecoderFactory.open(url: apeURL)
        defer { decoder.close() }
        assertSandboxRuntimeInvariant(decoder: decoder)

        XCTAssertEqual(decoder.format.channels, 2)
        XCTAssertEqual(decoder.format.sampleRate, 44_100, accuracy: 0.5)
        XCTAssertEqual(decoder.format.bitDepth, 16)
        XCTAssertEqual(decoder.format.totalFrames, 88_200)

        let decoded = try decodeAll(decoder: decoder)
        XCTAssertEqual(decoded.count, expectedFloat.count)
        let maxErr = maxAbsDiff(decoded, expectedFloat)
        XCTAssertEqual(maxErr, 0.0, "APE lossless decode MUST be bit-exact (got maxErr=\(maxErr))")

        // Seek across frame boundary into middle of frame 1 (frame 44100)
        let seekFrame: Int64 = 44_100
        try decoder.seek(toFrame: seekFrame)
        let afterSeek = try readFixedFrames(decoder: decoder, frames: 8192)
        let expectedSlice = Array(expectedFloat[(Int(seekFrame) * 2)..<((Int(seekFrame) + 8192) * 2)])
        let seekErr = maxAbsDiff(afterSeek, expectedSlice)
        XCTAssertEqual(seekErr, 0.0, "APE mid-track cross-frame seek MUST be bit-exact")

        let freqL = dominantFrequencyHz(decoded, channel: 0, totalChannels: 2, sampleRate: 44100)
        let freqR = dominantFrequencyHz(decoded, channel: 1, totalChannels: 2, sampleRate: 44100)
        let rmsL = computeRMS(decoded, channel: 0, totalChannels: 2)
        XCTAssertEqual(freqL, 440.0, accuracy: 4.0)
        XCTAssertEqual(freqR, 784.0, accuracy: 4.0)

        print(String(format: "[METRIC] APE: sr=%.0f ch=%d frames=%d maxErr=%.2e seekErr=%.2e rmsL=%.4f freqL=%.1fHz freqR=%.1fHz",
                     decoder.format.sampleRate, decoder.format.channels, decoded.count / 2, maxErr, seekErr, rmsL, freqL, freqR))

        try await verifyMetadataScannersAndCoreAudioConvert(url: apeURL, format: .ape, expectedRate: 44100, expectedChannels: 2)
    }

    func testNativeAPEAllCompressionLevelsBitExactAndFFmpegVerified() throws {
        // Verify Monkey's Audio (.ape) v3.99 across ALL compression levels above Fast:
        // Normal (2000, NN order 16), High (3000, NN order 64),
        // Extra High (4000, NN orders 256+32), and Insane (5000, NN orders 1280+256+16).
        // Each generated APE file is cross-verified against BOTH:
        //   1) SonoKeep's built-in clean-room `sk_ape.c` decoder (full decode + cross-frame seek)
        //   2) FFmpeg's independent reference APE decoder with `-err_detect +crccheck` (when installed)
        let wavRef = tempDir.appendingPathComponent("ape_levels_src.wav")
        let (expectedFloat, expectedInt16) = try writePCMReferenceWAV(
            to: wavRef, sampleRate: 44100, channels: 2, bitDepth: 16,
            durationSeconds: 0.12, leftFreqHz: 440.0, rightFreqHz: 659.25
        )
        let expectedPCMBytes: Data = expectedInt16.withUnsafeBufferPointer { buf in
            var data = Data(capacity: buf.count * 2)
            for sample in buf {
                var le = sample.littleEndian
                withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
            }
            return data
        }

        let levels: [(level: UInt16, name: String)] = [
            (2000, "Normal"),
            (3000, "High"),
            (4000, "ExtraHigh"),
            (5000, "Insane")
        ]

        let hasFFmpeg = (try? Self.locateTestFFmpeg()) != nil

        for (level, name) in levels {
            let apeURL = tempDir.appendingPathComponent("lossless_\(name)_\(level).ape")
            // 1536 blocks/frame -> 4 frames for 5292 samples (> 1280 Insane NNFilter order; exercises multi-frame NNFilter reset & cross-frame seek)
            let apeData = encodeAPEv399(
                interleavedPCM: expectedInt16,
                channels: 2,
                sampleRate: 44100,
                compressionLevel: level,
                blocksPerFrame: 1536
            )
            try apeData.write(to: apeURL)

            // 1. Cross-verify bitstream + CRC-32 against independent FFmpeg reference APE decoder
            if hasFFmpeg {
                let rawOut = tempDir.appendingPathComponent("ffmpeg_\(name)_\(level).pcm")
                try runFFmpeg([
                    "-err_detect", "+crccheck",
                    "-i", apeURL.path,
                    "-f", "s16le",
                    rawOut.path
                ])
                let ffmpegBytes = try Data(contentsOf: rawOut)
                XCTAssertEqual(
                    ffmpegBytes,
                    expectedPCMBytes,
                    "APE \(name) (\(level)) fixture must match FFmpeg -err_detect +crccheck bit-exact"
                )
            }

            // 2. Verify SonoKeep's native in-process `sk_ape.c` decoder (zero FFmpeg!)
            let decoder = try AudioDecoderFactory.open(url: apeURL)
            defer { decoder.close() }
            assertSandboxRuntimeInvariant(decoder: decoder)

            XCTAssertEqual(decoder.format.channels, 2)
            XCTAssertEqual(decoder.format.sampleRate, 44_100, accuracy: 0.5)
            XCTAssertEqual(decoder.format.bitDepth, 16)
            XCTAssertEqual(decoder.format.totalFrames, Int64(expectedInt16.count / 2))

            let decoded = try decodeAll(decoder: decoder)
            XCTAssertEqual(decoded.count, expectedFloat.count, "APE \(name) (\(level)) decoded sample count mismatch")
            let maxErr = maxAbsDiff(decoded, expectedFloat)
            XCTAssertEqual(maxErr, 0.0, "APE \(name) (\(level)) native decode MUST be bit-exact (got maxErr=\(maxErr))")

            // 3. Verify cross-frame seek accuracy into middle of frame 1 (frame 2000)
            let seekFrame: Int64 = 2_000
            try decoder.seek(toFrame: seekFrame)
            let afterSeek = try readFixedFrames(decoder: decoder, frames: 1024)
            let expectedSlice = Array(expectedFloat[(Int(seekFrame) * 2)..<((Int(seekFrame) + 1024) * 2)])
            let seekErr = maxAbsDiff(afterSeek, expectedSlice)
            XCTAssertEqual(seekErr, 0.0, "APE \(name) (\(level)) mid-track cross-frame seek MUST be bit-exact")

            print(String(format: "[METRIC] APE %@ (%d): bytes=%d maxErr=%.2e seekErr=%.2e ffmpegVerified=%@",
                         name, level, apeData.count, maxErr, seekErr, hasFFmpeg ? "YES" : "SKIP"))
        }
    }

    // MARK: - 5. Surround 5.1 Ogg Vorbis Channel Ordering (#7)

    func testSurround51VorbisReordersToSMPTEChannels() throws {
        // Build a 6-channel 5.1 WAV in SMPTE/WAVE order (L, R, C, LFE, Ls, Rs) with a distinct tone per channel,
        // encode to 5.1 Ogg Vorbis (which stores Vorbis order L, C, R, Ls, Rs, LFE), then verify NativeSandboxAudioReader
        // returns SMPTE order [L=220, R=330, C=440, LFE=80, Ls=550, Rs=660] Hz!
        let sampleRate = 48_000
        let totalFrames = sampleRate // 1.0s
        let chFreqs: [Double] = [220.0, 330.0, 440.0, 80.0, 550.0, 660.0]
        let wavURL = tempDir.appendingPathComponent("surround51_smpte.wav")
        let oggURL = tempDir.appendingPathComponent("surround51_vorbis.ogg")

        // Write 6-ch 16-bit PCM WAV (WAVEFORMATEX)
        var pcm = Data(capacity: totalFrames * 6 * 2)
        for f in 0..<totalFrames {
            let t = Double(f) / Double(sampleRate)
            for freq in chFreqs {
                let s = Int16(max(-32767, min(32767, Int((sin(2.0 * .pi * freq * t) * 0.45 * 32767.0).rounded()))))
                var le = s.littleEndian
                withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
            }
        }
        var wav = Data()
        wav.append(contentsOf: "RIFF".utf8)
        appendLE32(&wav, UInt32(36 + pcm.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE32(&wav, 16)
        appendLE16(&wav, 1) // PCM
        appendLE16(&wav, 6) // 6ch
        appendLE32(&wav, UInt32(sampleRate))
        appendLE32(&wav, UInt32(sampleRate * 6 * 2))
        appendLE16(&wav, 12)
        appendLE16(&wav, 16)
        wav.append(contentsOf: "data".utf8)
        appendLE32(&wav, UInt32(pcm.count))
        wav.append(pcm)
        try wav.write(to: wavURL)

        // 1. Deterministic verification of Vorbis I -> SMPTE/ITU channel remapping for all surround layouts
        //    used by AudioPlaybackEngine (3ch, 4ch quad pass-through, 5ch, 6ch 5.1, 7ch 6.1, 8ch 7.1).
        do {
            // 3ch: Vorbis [L, C, R] -> SMPTE [L, R, C]
            var buf3: [Float] = [1, 2, 3,  10, 20, 30]
            buf3.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 3, frames: 2) }
            XCTAssertEqual(buf3, [1, 3, 2,  10, 30, 20])

            // 4ch quad: Vorbis [FL, FR, RL, RR] -> unchanged [FL, FR, RL, RR]
            var buf4: [Float] = [1, 2, 3, 4]
            buf4.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 4, frames: 1) }
            XCTAssertEqual(buf4, [1, 2, 3, 4])

            // 5ch: Vorbis [L, C, R, Ls, Rs] -> SMPTE [L, R, C, Ls, Rs]
            var buf5: [Float] = [1, 2, 3, 4, 5]
            buf5.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 5, frames: 1) }
            XCTAssertEqual(buf5, [1, 3, 2, 4, 5])

            // 6ch (5.1): Vorbis [L, C, R, Ls, Rs, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs]
            var buf6: [Float] = [1, 2, 3, 4, 5, 6,  11, 12, 13, 14, 15, 16]
            buf6.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 6, frames: 2) }
            XCTAssertEqual(buf6, [1, 3, 2, 6, 4, 5,  11, 13, 12, 16, 14, 15])

            // 7ch (6.1): Vorbis [L, C, R, SL, SR, RC, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs, Cs]
            var buf7: [Float] = [1, 2, 3, 4, 5, 6, 7]
            buf7.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 7, frames: 1) }
            XCTAssertEqual(buf7, [1, 3, 2, 7, 4, 5, 6])

            // 8ch (7.1): Vorbis [L, C, R, SL, SR, RL, RR, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs, Lrs, Rrs]
            var buf8: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
            buf8.withUnsafeMutableBufferPointer { NativeSandboxAudioReader.reorderVorbisToSMPTEInPlace($0.baseAddress!, channels: 8, frames: 1) }
            XCTAssertEqual(buf8, [1, 3, 2, 8, 4, 5, 6, 7])
        }

        // 2. End-to-end 5.1 Ogg Vorbis decode check when ffmpeg has libvorbis compiled in
        //    (ffmpeg's built-in experimental 'vorbis' encoder only supports 2 channels).
        guard ffmpegSupportsEncoder("libvorbis") else { return }

        try runFFmpeg([
            "-i", wavURL.path,
            "-af", "channelmap=channel_layout=5.1",
            "-c:a", "libvorbis", "-q:a", "6",
            oggURL.path
        ])

        let decoder = try AudioDecoderFactory.open(url: oggURL, format: .ogg)
        defer { decoder.close() }
        assertSandboxRuntimeInvariant(decoder: decoder)
        XCTAssertEqual(decoder.format.channels, 6)

        let decoded = try decodeAll(decoder: decoder)
        XCTAssertGreaterThan(decoded.count / 6, 40_000)

        // Verify each SMPTE channel index carries its exact frequency (not swapped L/C/R/LFE!)
        for (chIdx, expectedHz) in chFreqs.enumerated() {
            // The bass channel carries 80 Hz, below the default search range.
            let gotHz = dominantFrequencyHz(
                decoded, channel: chIdx, totalChannels: 6, sampleRate: Double(sampleRate),
                startFrame: 8192, windowFrames: 16384, searchRange: 60...1200
            )
            XCTAssertEqual(gotHz, expectedHz, accuracy: 8.0, "5.1 Vorbis SMPTE channel \(chIdx) frequency mismatch (got \(gotHz) Hz, expected \(expectedHz) Hz)")
        }
    }

    // MARK: - 6. Zero Crashes on Corrupt, Truncated & Random Files (All 4 Built-in Sandbox Codecs)

    func testCorruptAndTruncatedFilesNeverCrashAcrossAllFourCodecs() throws {
        // Generate valid seed files to create realistic truncated variants
        let seedWAV = tempDir.appendingPathComponent("seed.wav")
        let (_, seedInt16) = try writePCMReferenceWAV(
            to: seedWAV, sampleRate: 44100, channels: 2, bitDepth: 16,
            durationSeconds: 0.5, leftFreqHz: 440.0, rightFreqHz: 440.0
        )

        let validOpus = tempDir.appendingPathComponent("valid.opus")
        let validOgg = tempDir.appendingPathComponent("valid.ogg")
        let validWv = tempDir.appendingPathComponent("valid.wv")
        let validApe = tempDir.appendingPathComponent("valid.ape")

        try runFFmpeg(["-i", seedWAV.path, "-ar", "48000", "-c:a", "libopus", validOpus.path])
        try runFFmpeg(["-i", seedWAV.path, "-c:a", "vorbis", "-strict", "-2", validOgg.path])
        try runFFmpeg(["-i", seedWAV.path, "-c:a", "wavpack", validWv.path])
        try encodeAPEv399Fast(interleavedPCM: seedInt16, channels: 2, sampleRate: 44100, blocksPerFrame: 11025).write(to: validApe)

        // Deterministic pseudo-random garbage payload (8 KB)
        var rngState: UInt64 = 0xDEADBEEFCAFEBABE
        var randomBytes = Data(count: 8192)
        for i in 0..<randomBytes.count {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            randomBytes[i] = UInt8((rngState >> 56) & 0xFF)
        }

        let codecs: [(AudioFormat, String, URL)] = [
            (.opus, "opus", validOpus),
            (.ogg, "ogg", validOgg),
            (.wavpack, "wv", validWv),
            (.ape, "ape", validApe)
        ]

        for (fmt, ext, validURL) in codecs {
            let validData = try Data(contentsOf: validURL)
            let cases: [(String, Data)] = [
                ("empty", Data()),
                ("tiny12", Data(validData.prefix(min(12, validData.count)))),
                ("trunc200", Data(validData.prefix(min(200, validData.count)))),
                ("half", Data(validData.prefix(validData.count / 2))),
                ("random", randomBytes)
            ]

            for (label, payload) in cases {
                let badURL = tempDir.appendingPathComponent("bad_\(ext)_\(label).\(ext)")
                try payload.write(to: badURL)

                do {
                    let dec = try AudioDecoderFactory.open(url: badURL, format: fmt)
                    defer { dec.close() }
                    var buf = [Float](repeating: 0, count: 2048 * max(1, dec.format.channels))
                    _ = try? buf.withUnsafeMutableBufferPointer { ptr in
                        try dec.readFrames(into: ptr.baseAddress!, maxFrames: 2048)
                    }
                    try? dec.seek(toFrame: 1024)
                    _ = try? buf.withUnsafeMutableBufferPointer { ptr in
                        try dec.readFrames(into: ptr.baseAddress!, maxFrames: 2048)
                    }
                } catch {
                    // Expected clean error on empty/corrupt/random inputs
                    XCTAssertFalse("\(error)".isEmpty)
                }
            }
        }
    }

    // MARK: - Binary Helpers

    private func appendLE16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private func appendLE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }
}
