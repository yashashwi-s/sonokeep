import XCTest
import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio

final class FoundationsDecoderEdgeCaseTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FoundationsDecoderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func writeSineWAV(url: URL, frequencyHz: Double = 440.0, sampleRate: Int = 44_100, durationSeconds: Double = 1.0) throws {
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let dataBytes = UInt32(frameCount * Int(blockAlign))

        var d = Data()
        func u16(_ v: UInt16) { var le = v.littleEndian; d.append(Data(bytes: &le, count: 2)) }
        func u32(_ v: UInt32) { var le = v.littleEndian; d.append(Data(bytes: &le, count: 4)) }

        d.append(Data("RIFF".utf8)); u32(36 + dataBytes); d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8)); u32(16); u16(1); u16(channels)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * UInt32(blockAlign))
        u16(blockAlign); u16(bitsPerSample)
        d.append(Data("data".utf8)); u32(dataBytes)

        for n in 0..<frameCount {
            let s = sin(2.0 * Double.pi * frequencyHz * Double(n) / Double(sampleRate)) * 0.5
            let i16 = Int16(max(-32767.0, min(32767.0, s * 32767.0)))
            var le = i16.littleEndian
            let bytes = Data(bytes: &le, count: 2)
            d.append(bytes)
            d.append(bytes)
        }
        try d.write(to: url, options: .atomic)
    }

    private func encodeWithFFmpeg(inputWAV: URL, outputURL: URL, extraArgs: [String]) throws {
        guard let ffmpeg = FFmpegPipeDecoder.locateBinary(named: "ffmpeg") else {
            throw XCTSkip("ffmpeg not installed on host")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-y", "-v", "error", "-i", inputWAV.path] + extraArgs + [outputURL.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(decoding: (try? errPipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
            XCTFail("ffmpeg failed: \(msg)")
            return
        }
    }

    private func deterministicRandomBytes(count: Int, seed: UInt64) -> Data {
        var state = seed == 0 ? 0xCAFE_BABE_DEAD_BEEF : seed
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            bytes[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(bytes)
    }

    private func writeSyntheticDSF(
        url: URL,
        dsdSampleRate: Int = 2_822_400,
        blockSize: Int = 4096,
        leftBytesLSB: [UInt8],
        rightBytesLSB: [UInt8]
    ) throws {
        precondition(leftBytesLSB.count == rightBytesLSB.count)
        let bytesPerCh = leftBytesLSB.count
        let blockCount = (bytesPerCh + blockSize - 1) / blockSize
        let totalAudioBytes = UInt64(blockCount * blockSize * 2)
        let sampleCountPerCh = UInt64(bytesPerCh * 8)
        let dataChunkSize: UInt64 = 12 + totalAudioBytes
        let totalFileSize: UInt64 = 28 + 52 + dataChunkSize

        var d = Data()
        func u32(_ v: UInt32) { var le = v.littleEndian; d.append(Data(bytes: &le, count: 4)) }
        func u64(_ v: UInt64) { var le = v.littleEndian; d.append(Data(bytes: &le, count: 8)) }

        d.append(Data("DSD ".utf8)); u64(28); u64(totalFileSize); u64(0)
        d.append(Data("fmt ".utf8)); u64(52); u32(1); u32(0); u32(2); u32(2)
        u32(UInt32(dsdSampleRate)); u32(1); u64(sampleCountPerCh); u32(UInt32(blockSize)); u32(0)
        d.append(Data("data".utf8)); u64(dataChunkSize)

        for blk in 0..<blockCount {
            let start = blk * blockSize
            for i in 0..<blockSize {
                let idx = start + i
                d.append(idx < bytesPerCh ? leftBytesLSB[idx] : 0x69)
            }
            for i in 0..<blockSize {
                let idx = start + i
                d.append(idx < bytesPerCh ? rightBytesLSB[idx] : 0x69)
            }
        }
        try d.write(to: url, options: .atomic)
    }

    private func modulateSineToDSFBytesLSB(frequencyHz: Double, dsdSampleRate: Double, byteCount: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var integrator = 0.0
        var sampleIdx = 0
        for b in 0..<byteCount {
            var outByte: UInt8 = 0
            for bitPos in 0..<8 {
                let input = 0.5 * sin(2.0 * Double.pi * frequencyHz * Double(sampleIdx) / dsdSampleRate)
                let bitVal: Double = integrator >= 0.0 ? 1.0 : -1.0
                if bitVal > 0 { outByte |= UInt8(1 << bitPos) }
                integrator += (input - bitVal)
                sampleIdx += 1
            }
            bytes[b] = outByte
        }
        return bytes
    }

    // MARK: - 4(a). FLAC Renamed .mp3 Decodes Cleanly as FLAC (Never MP3 Noise!)

    func testFLACRenamedAsMP3DecodesAsCleanFLACSineWaveNotNoise() throws {
        let wavURL = tempDir.appendingPathComponent("sine440.wav")
        try writeSineWAV(url: wavURL, frequencyHz: 440.0, sampleRate: 44_100, durationSeconds: 0.5)

        let flacURL = tempDir.appendingPathComponent("sine440.flac")
        try encodeWithFFmpeg(inputWAV: wavURL, outputURL: flacURL, extraArgs: ["-c:a", "flac"])

        let renamedMP3 = tempDir.appendingPathComponent("disguised_flac.mp3")
        try FileManager.default.copyItem(at: flacURL, to: renamedMP3)

        // Even when caller passes format: .mp3 (e.g. from stale extension), magic bytes MUST win!
        let staleTrack = Track(filePath: renamedMP3.path, format: .mp3)
        let decoder = try AudioDecoderFactory.open(track: staleTrack)
        defer { decoder.close() }

        XCTAssertEqual(decoder.format.codecName, "FLAC", "FLAC renamed .mp3 MUST decode as FLAC, never MP3")
        XCTAssertEqual(decoder.format.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(decoder.format.channels, 2)

        var allLeft: [Float] = []
        var buf = [Float](repeating: 0, count: 4096 * 2)
        while true {
            let read = try buf.withUnsafeMutableBufferPointer { ptr in
                try decoder.readFrames(into: ptr.baseAddress!, maxFrames: 4096)
            }
            if read == 0 { break }
            for f in 0..<read {
                allLeft.append(buf[f * 2])
            }
        }

        XCTAssertGreaterThan(allLeft.count, 20_000)

        // Verify clean 440 Hz sine wave (amplitude 0.5 -> RMS ≈ 0.3535, ~440 positive zero-crossings/sec)
        let rms = sqrt(allLeft.reduce(0.0) { $0 + Double($1 * $1) } / Double(allLeft.count))
        XCTAssertEqual(rms, 0.3535, accuracy: 0.03, "Decoded audio must match the clean 0.5-amp sine wave, not noise")

        var positiveCrossings = 0
        for i in 1..<allLeft.count {
            if allLeft[i - 1] <= 0 && allLeft[i] > 0 {
                positiveCrossings += 1
            }
        }
        let measuredFreq = Double(positiveCrossings) / (Double(allLeft.count) / 44_100.0)
        XCTAssertEqual(measuredFreq, 440.0, accuracy: 15.0, "Zero-crossing frequency must match 440 Hz sine (not MP3 noise)")
    }

    // MARK: - 4(b). Random Bytes Rejected From Playback Across All Extensions

    func testRandomBytesRejectedFromPlaybackAcrossAllExtensions() throws {
        let extensions = ["mp3", "flac", "m4a", "wav", "aiff", "dsf", "dff"]
        for (idx, ext) in extensions.enumerated() {
            let url = tempDir.appendingPathComponent("garbage_\(idx).\(ext)")
            try deterministicRandomBytes(count: 65_536, seed: UInt64(idx + 10) * 0x9E37_79B9).write(to: url)

            XCTAssertThrowsError(try AudioDecoderFactory.open(url: url), "Random bytes .\(ext) must be rejected from playback") { err in
                guard case SonoKeepError.corruptFile = err else {
                    XCTFail("Expected SonoKeepError.corruptFile for random .\(ext), got \(err)")
                    return
                }
            }
        }
    }

    // MARK: - 4(c). Mid-File Damaged AAC Recovers & Continues Playback Cleanly

    func testAACMidFileDamageRecoversAndContinuesPlayback() throws {
        let wavURL = tempDir.appendingPathComponent("aac_source.wav")
        try writeSineWAV(url: wavURL, frequencyHz: 440.0, sampleRate: 44_100, durationSeconds: 3.0)

        let m4aURL = tempDir.appendingPathComponent("mid_damaged.m4a")
        try encodeWithFFmpeg(inputWAV: wavURL, outputURL: m4aURL, extraArgs: ["-c:a", "aac", "-b:a", "192k"])

        // Corrupt a 2 KB region right in the middle of the `mdat` audio atom
        var data = try Data(contentsOf: m4aURL)
        let atoms = MP4TagCodec.parseChildAtoms(in: data, range: 0..<data.count)
        let mdat = try XCTUnwrap(atoms.first { $0.type == "mdat" })
        let corruptStart = mdat.payloadStart + (mdat.payloadSize / 3)
        let corruptLen = min(2048, mdat.end - corruptStart)
        XCTAssertGreaterThan(corruptLen, 512)
        let garbage = deterministicRandomBytes(count: corruptLen, seed: 0xDEAD_C0DE)
        data.replaceSubrange(corruptStart..<(corruptStart + corruptLen), with: garbage)
        try data.write(to: m4aURL, options: .atomic)

        let decoder = try AudioDecoderFactory.open(url: m4aURL)
        defer { decoder.close() }

        var allSamples: [Float] = []
        var buf = [Float](repeating: 0, count: 4096 * decoder.format.channels)
        while true {
            let read = try buf.withUnsafeMutableBufferPointer { ptr in
                try decoder.readFrames(into: ptr.baseAddress!, maxFrames: 4096)
            }
            if read == 0 { break }
            allSamples.append(contentsOf: buf[0..<(read * decoder.format.channels)])
        }

        let decodedFrames = allSamples.count / decoder.format.channels
        XCTAssertTrue(allSamples.allSatisfy(\.isFinite), "All recovered AAC samples must be finite")
        // Must have decoded substantial audio BOTH before and after the mid-file damage (> 2.0s of 3.0s track)
        XCTAssertGreaterThan(decodedFrames, 88_200, "AAC decoder must continue past mid-file corruption instead of aborting")

        // Verify valid non-silent audio both near the beginning AND near the end (past the corrupt region!)
        let ch = decoder.format.channels
        let headSlice = allSamples[(4096 * ch)..<(16384 * ch)]
        let tailStart = max(0, (decodedFrames - 16384) * ch)
        let tailEnd = max(tailStart + 1, (decodedFrames - 4096) * ch)
        let tailSlice = allSamples[tailStart..<tailEnd]

        let headRMS = sqrt(headSlice.reduce(0.0) { $0 + Double($1 * $1) } / Double(headSlice.count))
        let tailRMS = sqrt(tailSlice.reduce(0.0) { $0 + Double($1 * $1) } / Double(tailSlice.count))
        XCTAssertGreaterThan(headRMS, 0.2, "Audio before damage must decode cleanly")
        XCTAssertGreaterThan(tailRMS, 0.2, "Audio AFTER mid-file damage must decode cleanly")
    }

    // MARK: - 4(d). Truncated DSF Clamps Playback Frames & Never Pads Silence Past EOF

    func testTruncatedDSFClampsPlaybackFramesAndNeverPadsSilence() throws {
        let dsdRate = 2_822_400
        let blockSize = 4096
        let fullBlocks = 8
        let fullBytesPerCh = fullBlocks * blockSize // 32,768 bytes/ch
        let leftDSD = modulateSineToDSFBytesLSB(frequencyHz: 1000.0, dsdSampleRate: Double(dsdRate), byteCount: fullBytesPerCh)
        let rightDSD = modulateSineToDSFBytesLSB(frequencyHz: 1000.0, dsdSampleRate: Double(dsdRate), byteCount: fullBytesPerCh)

        let fullURL = tempDir.appendingPathComponent("full_sine.dsf")
        try writeSyntheticDSF(url: fullURL, dsdSampleRate: dsdRate, blockSize: blockSize, leftBytesLSB: leftDSD, rightBytesLSB: rightDSD)
        let fullBytes = try Data(contentsOf: fullURL)

        let fullDecoder = try DSDDecoder(url: fullURL, outputMode: .pcmDecimated(factor: .factor16))
        XCTAssertFalse(fullDecoder.isTruncated)
        let fullOutputFrames = fullDecoder.totalOutputFrames
        fullDecoder.close()

        // Truncate right in the middle: 92-byte header + 4 full stereo blocks (50% of audio)
        let keptBlocks = 4
        let truncURL = tempDir.appendingPathComponent("half_truncated.dsf")
        try Data(fullBytes.prefix(92 + keptBlocks * blockSize * 2)).write(to: truncURL)

        let truncDecoder = try DSDDecoder(url: truncURL, outputMode: .pcmDecimated(factor: .factor16))
        defer { truncDecoder.close() }

        XCTAssertTrue(truncDecoder.isTruncated, "Truncated DSF must be flagged isTruncated == true")
        XCTAssertEqual(truncDecoder.header.sampleCountPerChannel, UInt64(keptBlocks * blockSize * 8))
        XCTAssertEqual(truncDecoder.totalOutputFrames, fullOutputFrames / 2, "Output frames must clamp to 50% available bytes")

        // Read all frames via AudioDecoderFactory -> must stop at clamped EOF with real sine audio all the way to the end (NO trailing silence!)
        let streamDec = try AudioDecoderFactory.open(url: truncURL, preferDoP: false, decimationFactor: .factor16)
        defer { streamDec.close() }
        XCTAssertEqual(streamDec.format.totalFrames, fullOutputFrames / 2)

        var decoded: [Float] = []
        var buf = [Float](repeating: 0, count: 2048 * 2)
        while true {
            let n = try buf.withUnsafeMutableBufferPointer { ptr in
                try streamDec.readFrames(into: ptr.baseAddress!, maxFrames: 2048)
            }
            if n == 0 { break }
            decoded.append(contentsOf: buf[0..<(n * 2)])
        }

        let totalDecodedFrames = decoded.count / 2
        XCTAssertEqual(Int64(totalDecodedFrames), fullOutputFrames / 2)

        // Verify the final 25% of decoded frames are still genuine sine signal (NOT silence padding!)
        let tailStart = (totalDecodedFrames * 3 / 4) * 2
        let tail = decoded[tailStart..<decoded.count]
        let tailRMS = sqrt(tail.reduce(0.0) { $0 + Double($1 * $1) } / Double(tail.count))
        XCTAssertGreaterThan(tailRMS, 0.25, "Truncated DSF must end at real audio instead of padding silence past EOF")

        // Mid-block truncation: 3 full blocks + only 1000 bytes into channel 0 (0 bytes for channel 1 of block 4!)
        let midBlockURL = tempDir.appendingPathComponent("midblock_truncated.dsf")
        try Data(fullBytes.prefix(92 + 3 * blockSize * 2 + 1000)).write(to: midBlockURL)
        let midDecoder = try DSDDecoder(url: midBlockURL, outputMode: .pcmDecimated(factor: .factor16))
        defer { midDecoder.close() }
        XCTAssertTrue(midDecoder.isTruncated)
        XCTAssertEqual(midDecoder.header.sampleCountPerChannel, UInt64(3 * blockSize * 8), "Incomplete channel-interleaved block must clamp to complete stereo bytes")
    }
}
