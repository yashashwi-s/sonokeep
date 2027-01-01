import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

final class DSDAndDecoderTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Synthetic File Builders

    /// Writes a valid 32-bit IEEE Float stereo WAV file at `url`.
    private func writeFloatWAV(url: URL, sampleRate: Int, left: [Float], right: [Float]) throws {
        precondition(left.count == right.count)
        let frameCount = left.count
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 32
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataBytes = UInt32(frameCount * Int(blockAlign))
        let riffSize = 36 + dataBytes

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&data, riffSize)
        data.append(contentsOf: "WAVE".utf8)

        // fmt chunk (IEEE float = format tag 3)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&data, 16)
        appendUInt16LE(&data, 3)
        appendUInt16LE(&data, channels)
        appendUInt32LE(&data, UInt32(sampleRate))
        appendUInt32LE(&data, byteRate)
        appendUInt16LE(&data, blockAlign)
        appendUInt16LE(&data, bitsPerSample)

        // data chunk
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(&data, dataBytes)
        for i in 0..<frameCount {
            appendFloat32LE(&data, left[i])
            appendFloat32LE(&data, right[i])
        }

        try data.write(to: url)
    }

    /// Writes a spec-compliant Sony DSF (DSD64 2.8224 MHz, stereo, LSB-first `bitsPerSample = 1`) file.
    private func writeSyntheticDSF(
        url: URL,
        dsdSampleRate: Int = 2_822_400,
        blockSize: Int = 4096,
        leftBytesLSB: [UInt8],
        rightBytesLSB: [UInt8],
        unusedBits: Int = 0
    ) throws {
        precondition(leftBytesLSB.count == rightBytesLSB.count)
        let bytesPerCh = leftBytesLSB.count
        let blockCount = (bytesPerCh + blockSize - 1) / blockSize
        let totalAudioBytes = UInt64(blockCount * blockSize * 2)
        let sampleCountPerCh = UInt64(bytesPerCh * 8 - unusedBits)
        let dsdChunkSize: UInt64 = 28
        let fmtChunkSize: UInt64 = 52
        let dataChunkSize: UInt64 = 12 + totalAudioBytes
        let totalFileSize = dsdChunkSize + fmtChunkSize + dataChunkSize

        var data = Data()
        // 1. 'DSD ' chunk (28 bytes)
        data.append(contentsOf: "DSD ".utf8)
        appendUInt64LE(&data, dsdChunkSize)
        appendUInt64LE(&data, totalFileSize)
        appendUInt64LE(&data, 0) // metadataOffset = 0

        // 2. 'fmt ' chunk (52 bytes)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt64LE(&data, fmtChunkSize)
        appendUInt32LE(&data, 1) // formatVersion = 1
        appendUInt32LE(&data, 0) // formatID = 0 (DSD raw)
        appendUInt32LE(&data, 2) // channelType = 2 (stereo)
        appendUInt32LE(&data, 2) // channelNum = 2
        appendUInt32LE(&data, UInt32(dsdSampleRate))
        appendUInt32LE(&data, 1) // bitsPerSample = 1 (LSB-first per DSF spec)
        appendUInt64LE(&data, sampleCountPerCh)
        appendUInt32LE(&data, UInt32(blockSize))
        appendUInt32LE(&data, 0) // reserved

        // 3. 'data' chunk
        data.append(contentsOf: "data".utf8)
        appendUInt64LE(&data, dataChunkSize)

        for blk in 0..<blockCount {
            let start = blk * blockSize
            for i in 0..<blockSize {
                let idx = start + i
                data.append(idx < bytesPerCh ? leftBytesLSB[idx] : 0x69)
            }
            for i in 0..<blockSize {
                let idx = start + i
                data.append(idx < bytesPerCh ? rightBytesLSB[idx] : 0x69)
            }
        }

        try data.write(to: url)
    }

    /// 1st-order delta-sigma modulator generating genuine 1-bit DSD bytes (LSB-first for DSF) of a sine wave.
    private func modulateSineToDSFBytesLSB(
        frequencyHz: Double,
        dsdSampleRate: Double,
        byteCount: Int,
        amplitude: Double = 0.5
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var integrator = 0.0
        var sampleIdx = 0

        for b in 0..<byteCount {
            var outByte: UInt8 = 0
            for bitPos in 0..<8 { // LSB-first: bit 0 is earliest sample
                let input = amplitude * sin(2.0 * Double.pi * frequencyHz * Double(sampleIdx) / dsdSampleRate)
                let bitVal: Double = integrator >= 0.0 ? 1.0 : -1.0
                if bitVal > 0 {
                    outByte |= UInt8(1 << bitPos)
                }
                integrator += (input - bitVal)
                sampleIdx += 1
            }
            bytes[b] = outByte
        }
        return bytes
    }

    // MARK: - DSD Decoder Tests (DoP & PCM Decimation)

    func testDSFDecoderDoPPackingMarkersAndBitReversal() throws {
        let dsfURL = tempDir.appendingPathComponent("test_dop.dsf")

        // Known LSB-first byte patterns:
        // Left:  0x01 (LSB bit 0 = 1 -> reversed MSB = 0x80), 0x03 (reversed = 0xC0), 0xAA (reversed = 0x55), 0xF0 (reversed = 0x0F)
        // Right: 0x80 (reversed = 0x01), 0xC0 (reversed = 0x03), 0x55 (reversed = 0xAA), 0x0F (reversed = 0xF0)
        var leftBytes = [UInt8](repeating: 0x69, count: 64)
        var rightBytes = [UInt8](repeating: 0x69, count: 64)
        leftBytes[0] = 0x01; leftBytes[1] = 0x03; leftBytes[2] = 0xAA; leftBytes[3] = 0xF0
        rightBytes[0] = 0x80; rightBytes[1] = 0xC0; rightBytes[2] = 0x55; rightBytes[3] = 0x0F

        try writeSyntheticDSF(
            url: dsfURL,
            dsdSampleRate: 2_822_400,
            blockSize: 64,
            leftBytesLSB: leftBytes,
            rightBytesLSB: rightBytes
        )

        let decoder = try DSDDecoder(url: dsfURL, outputMode: .dop)
        XCTAssertEqual(decoder.header.container, .dsf)
        XCTAssertEqual(decoder.header.dsdSampleRate, 2_822_400)
        XCTAssertEqual(decoder.header.channelCount, 2)
        XCTAssertTrue(decoder.header.isLSBFirst)
        XCTAssertEqual(decoder.outputSampleRate, 176_400) // DSD64 / 16 = 176.4 kHz DoP!
        XCTAssertEqual(decoder.totalOutputFrames, 32)     // 64 bytes / 2 bytes per DoP frame

        // Verify direct 24-bit DoP words
        var dopWords = [UInt32](repeating: 0, count: 8)
        let framesRead = try dopWords.withUnsafeMutableBufferPointer { buf in
            try decoder.readDoPFrames24(into: buf.baseAddress!, maxFrames: 4)
        }
        XCTAssertEqual(framesRead, 4)

        // Frame 0: marker 0x05
        XCTAssertEqual((dopWords[0] >> 16) & 0xFF, 0x05)
        XCTAssertEqual(dopWords[0] & 0xFFFF, 0x80C0) // L reversed(0x01)=0x80, reversed(0x03)=0xC0
        XCTAssertEqual((dopWords[1] >> 16) & 0xFF, 0x05)
        XCTAssertEqual(dopWords[1] & 0xFFFF, 0x0103) // R reversed(0x80)=0x01, reversed(0xC0)=0x03

        // Frame 1: marker 0xFA
        XCTAssertEqual((dopWords[2] >> 16) & 0xFF, 0xFA)
        XCTAssertEqual(dopWords[2] & 0xFFFF, 0x550F) // L reversed(0xAA)=0x55, reversed(0xF0)=0x0F
        XCTAssertEqual((dopWords[3] >> 16) & 0xFF, 0xFA)
        XCTAssertEqual(dopWords[3] & 0xFFFF, 0xAAF0) // R reversed(0x55)=0xAA, reversed(0x0F)=0xF0

        // Frame 2: marker 0x05 again; Frame 3: marker 0xFA again
        XCTAssertEqual((dopWords[4] >> 16) & 0xFF, 0x05)
        XCTAssertEqual((dopWords[6] >> 16) & 0xFF, 0xFA)

        // Now seek back to 0 and verify bit-exact Float32 DoP round-trip via `readFrames`
        try decoder.seek(toOutputFrame: 0)
        var floatSamples = [Float](repeating: 0, count: 8)
        let floatFrames = try floatSamples.withUnsafeMutableBufferPointer { buf in
            try decoder.readFrames(into: buf.baseAddress!, maxFrames: 4)
        }
        XCTAssertEqual(floatFrames, 4)
        for i in 0..<8 {
            XCTAssertEqual(DSDDecoder.floatToDoPWord24(floatSamples[i]), dopWords[i])
        }
    }

    func testDSFDecoderPCMDecimationRecoversSineAndSilence() throws {
        let dsfURL = tempDir.appendingPathComponent("test_pcm.dsf")
        let dsdRate = 2_822_400
        let byteCount = 32_768 // ~92.8 ms of DSD64

        // Left = 1 kHz sigma-delta modulated sine; Right = DSD silence (0x69)
        let leftDSD = modulateSineToDSFBytesLSB(
            frequencyHz: 1000.0,
            dsdSampleRate: Double(dsdRate),
            byteCount: byteCount,
            amplitude: 0.5
        )
        let rightDSD = [UInt8](repeating: 0x69, count: byteCount)

        try writeSyntheticDSF(
            url: dsfURL,
            dsdSampleRate: dsdRate,
            blockSize: 4096,
            leftBytesLSB: leftDSD,
            rightBytesLSB: rightDSD
        )

        // Test 16:1 decimation -> 176.4 kHz PCM
        let decoder16 = try DSDDecoder(url: dsfURL, outputMode: .pcmDecimated(factor: .factor16))
        XCTAssertEqual(decoder16.outputSampleRate, 176_400)

        let totalFrames = Int(decoder16.totalOutputFrames)
        var interleaved = [Float](repeating: 0, count: totalFrames * 2)
        let read = try interleaved.withUnsafeMutableBufferPointer { buf in
            try decoder16.readFrames(into: buf.baseAddress!, maxFrames: totalFrames)
        }
        XCTAssertEqual(read, totalFrames)

        // Skip initial filter transient (first 256 frames)
        var leftSumSq = 0.0
        var rightMax: Float = 0.0
        var count = 0
        for f in 256..<read {
            let l = interleaved[f * 2]
            let r = interleaved[f * 2 + 1]
            leftSumSq += Double(l * l)
            rightMax = max(rightMax, abs(r))
            count += 1
        }
        let leftRMS = sqrt(leftSumSq / Double(count))
        // Expected RMS of amplitude-0.5 sine = 0.5 / sqrt(2) ≈ 0.3535
        XCTAssertEqual(leftRMS, 0.3535, accuracy: 0.06)
        // Right channel DSD silence (0x69) decodes to near-zero
        XCTAssertLessThan(rightMax, 0.02)

        // Verify 8:1 decimation sample rate -> 352.8 kHz
        let decoder8 = try DSDDecoder(url: dsfURL, outputMode: .pcmDecimated(factor: .factor8))
        XCTAssertEqual(decoder8.outputSampleRate, 352_800)
    }

    func testDSDPlaysAsLoudAtTwentyKilohertzAsAtOne() throws {
        for frequency in [1000.0, 20_000] {
            let url = tempDir.appendingPathComponent("tone_\(Int(frequency)).dsf")
            let bytes = modulateSineToDSFBytesLSB(frequencyHz: frequency, dsdSampleRate: 2_822_400, byteCount: 32_768, amplitude: 0.5)
            try writeSyntheticDSF(url: url, leftBytesLSB: bytes, rightBytesLSB: bytes)
            for factor in DSDDecimationFactor.allCases {
                let decoder = try DSDDecoder(url: url, outputMode: .pcmDecimated(factor: factor))
                let rate = Double(decoder.outputSampleRate)
                var samples = [Float](repeating: 0, count: Int(decoder.totalOutputFrames) * 2)
                _ = try decoder.readFrames(into: &samples, maxFrames: Int(decoder.totalOutputFrames))
                // Whole periods from the middle, so the start of the filter does not count.
                let first = Int(rate * 0.01)
                let count = Int((rate * 0.05).rounded())
                var sine = 0.0
                var cosine = 0.0
                for i in 0..<count {
                    let angle = 2 * Double.pi * frequency * Double(i) / rate
                    sine += Double(samples[(first + i) * 2]) * sin(angle)
                    cosine += Double(samples[(first + i) * 2]) * cos(angle)
                }
                let level = 20 * log10(2 * (sine * sine + cosine * cosine).squareRoot() / Double(count) / 0.5)
                XCTAssertEqual(level, 0, accuracy: 0.1, "\(Int(frequency)) Hz at \(Int(rate)) Hz")
            }
        }
    }

    /// DSD64 was made into 176.4 kHz for a DAC that had been asked for 88.2 kHz, so it was converted twice.
    func testDSDIsConvertedStraightToTheRateOfTheOutput() {
        let cases: [(dsd: Int, output: Double, pcm: Int)] = [
            (2_822_400, 88_200, 88_200), (2_822_400, 176_400, 176_400), (2_822_400, 352_800, 352_800), (2_822_400, 48_000, 88_200),
            (2_822_400, 96_000, 176_400), (5_644_800, 176_400, 176_400), (5_644_800, 352_800, 352_800), (5_644_800, 48_000, 176_400),
            (11_289_600, 176_400, 352_800), (11_289_600, 48_000, 352_800), (3_072_000, 96_000, 96_000), (3_072_000, 192_000, 192_000),
        ]
        for (dsd, output, pcm) in cases {
            XCTAssertEqual(dsd / DSDDecimationFactor.fitting(dsdRate: dsd, outputRate: output).rawValue, pcm, "\(dsd) for \(output)")
        }
        XCTAssertEqual(DSDDecimationFactor.fitting(dsdRate: 0, outputRate: 48_000), .factor16)
    }

    func testDFFDecoderHeaderDoPAndDecimation() throws {
        let dffURL = tempDir.appendingPathComponent("test_dsdiff.dff")
        let dsdRate: UInt32 = 2_822_400

        // Construct valid big-endian Philips DSDIFF ('FRM8' -> 'PROP'/'SND ' + 'DSD ')
        // Interleaved MSB-first bytes: L0=0xAA, R0=0x55, L1=0x0F, R1=0xF0, ...
        let bytesPerChannel = 64
        var dsdPayload = Data()
        for i in 0..<bytesPerChannel {
            if i == 0 {
                dsdPayload.append(0xAA) // Left byte 0 (MSB-first)
                dsdPayload.append(0x55) // Right byte 0
            } else if i == 1 {
                dsdPayload.append(0x0F) // Left byte 1
                dsdPayload.append(0xF0) // Right byte 1
            } else {
                dsdPayload.append(0x69)
                dsdPayload.append(0x69)
            }
        }

        var propBody = Data()
        propBody.append(contentsOf: "SND ".utf8)
        // FS sub-chunk
        propBody.append(contentsOf: "FS  ".utf8)
        appendUInt64BE(&propBody, 4)
        appendUInt32BE(&propBody, dsdRate)
        // CHNL sub-chunk (2ch: SLFT, SRGT)
        propBody.append(contentsOf: "CHNL".utf8)
        appendUInt64BE(&propBody, 10)
        appendUInt16BE(&propBody, 2)
        propBody.append(contentsOf: "SLFT".utf8)
        propBody.append(contentsOf: "SRGT".utf8)
        // CMPR sub-chunk
        propBody.append(contentsOf: "CMPR".utf8)
        appendUInt64BE(&propBody, 4)
        propBody.append(contentsOf: "DSD ".utf8)

        var frmBody = Data()
        frmBody.append(contentsOf: "DSD ".utf8)
        frmBody.append(contentsOf: "PROP".utf8)
        appendUInt64BE(&frmBody, UInt64(propBody.count))
        frmBody.append(propBody)
        frmBody.append(contentsOf: "DSD ".utf8)
        appendUInt64BE(&frmBody, UInt64(dsdPayload.count))
        frmBody.append(dsdPayload)

        var fileData = Data()
        fileData.append(contentsOf: "FRM8".utf8)
        appendUInt64BE(&fileData, UInt64(frmBody.count))
        fileData.append(frmBody)
        try fileData.write(to: dffURL)

        let dopDecoder = try DSDDecoder(url: dffURL, outputMode: .dop)
        XCTAssertEqual(dopDecoder.header.container, .dff)
        XCTAssertFalse(dopDecoder.header.isLSBFirst)
        XCTAssertEqual(dopDecoder.outputSampleRate, 176_400)

        var words = [UInt32](repeating: 0, count: 4)
        let n = try words.withUnsafeMutableBufferPointer { try dopDecoder.readDoPFrames24(into: $0.baseAddress!, maxFrames: 2) }
        XCTAssertEqual(n, 2)
        // Frame 0 (marker 0x05), DFF is already MSB-first -> no bit reversal!
        XCTAssertEqual(words[0], 0x05_AA0F)
        XCTAssertEqual(words[1], 0x05_55F0)
        // Frame 1 (marker 0xFA)
        XCTAssertEqual((words[2] >> 16) & 0xFF, 0xFA)
        XCTAssertEqual(words[2] & 0xFFFF, 0x6969)

        // Also test DSDStreamDecoder adapter via AudioDecoderFactory
        let track = Track(filePath: dffURL.path, format: .dff, sampleRate: Int(dsdRate), bitDepth: 1, channels: 2, isLossless: true)
        let streamDec = try AudioDecoderFactory.open(track: track, preferDoP: false, decimationFactor: .factor16)
        XCTAssertEqual(streamDec.format.sampleRate, 176_400, accuracy: 0.5)
        XCTAssertFalse(streamDec.format.isDoP)
        streamDec.close()
    }

    func testSmartCrossfadeEqualPowerBlendAcrossDifferentAlbums() throws {
        let sr = 44_100
        let frames = 22_050 // 0.5 s each
        // Track 1: constant +0.5, Track 2: constant -0.5 -> crossfade produces smooth transition from +0.5 to -0.5
        let wav1 = tempDir.appendingPathComponent("albumA.wav")
        let wav2 = tempDir.appendingPathComponent("albumB.wav")
        try writeFloatWAV(url: wav1, sampleRate: sr, left: [Float](repeating: 0.5, count: frames), right: [Float](repeating: 0.5, count: frames))
        try writeFloatWAV(url: wav2, sampleRate: sr, left: [Float](repeating: -0.5, count: frames), right: [Float](repeating: -0.5, count: frames))

        let t1 = Track(filePath: wav1.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.5, title: "A", album: "Album One", albumArtists: ["Artist One"])
        let t2 = Track(filePath: wav2.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.5, title: "B", album: "Album Two", albumArtists: ["Artist Two"])

        let d1 = try AudioDecoderFactory.open(track: t1)
        let d2 = try AudioDecoderFactory.open(track: t2)
        let feeder = GaplessStreamFeeder(track: t1, decoder: d1, outputSampleRate: Double(sr), crossfadeSeconds: 0.2)
        feeder.setNext(track: t2, decoder: d2)

        var outL: [Float] = []
        var bufL = [Float](repeating: 0, count: 1024)
        var bufR = [Float](repeating: 0, count: 1024)
        var sawCrossfadeTransition = false

        while true {
            let (read, evs, eof) = try bufL.withUnsafeMutableBufferPointer { l in
                try bufR.withUnsafeMutableBufferPointer { r in
                    try feeder.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 1024)
                }
            }
            if evs.contains(where: { $0.wasCrossfaded }) { sawCrossfadeTransition = true }
            if read > 0 { outL.append(contentsOf: bufL[0..<read]) }
            if eof { break }
        }

        XCTAssertTrue(sawCrossfadeTransition)
        // Crossfaded total length must be shorter than 2 * frames by ~0.2s (8820 frames)
        let expectedOverlapped = frames * 2 - Int((0.2 * Double(sr)).rounded())
        XCTAssertEqual(Double(outL.count), Double(expectedOverlapped), accuracy: 1200.0)
        // Start is +0.5 (track 1), end is -0.5 (track 2)
        XCTAssertEqual(outL.first ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(outL.last ?? 0, -0.5, accuracy: 0.01)
    }

    // MARK: - WaveformAnalyzer Tests

    func testWaveformAnalyzerEnvelopeAndCueSubWindow() async throws {
        let wavURL = tempDir.appendingPathComponent("envelope.wav")
        let sr = 44_100
        let totalFrames = sr // 1.0 second
        var left = [Float](repeating: 0, count: totalFrames)
        var right = [Float](repeating: 0, count: totalFrames)

        // First half (0.0...0.5s): quiet 0.15 amplitude; Second half (0.5...1.0s): loud 0.85 amplitude
        for i in 0..<totalFrames {
            let amp: Float = i < totalFrames / 2 ? 0.15 : 0.85
            let s = amp * Float(sin(2.0 * Double.pi * 440.0 * Double(i) / Double(sr)))
            left[i] = s
            right[i] = s
        }
        try writeFloatWAV(url: wavURL, sampleRate: sr, left: left, right: right)

        let analyzer = WaveformAnalyzer()
        let fullTrack = Track(filePath: wavURL.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 1.0)
        let envelope = try await analyzer.analyze(for: fullTrack, bins: 100)

        XCTAssertEqual(envelope.peaks.count, 100)
        XCTAssertEqual(envelope.rms.count, 100)
        XCTAssertTrue(envelope.peaks.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })

        let firstHalfAvg = envelope.peaks[5..<45].reduce(0, +) / 40.0
        let secondHalfAvg = envelope.peaks[55..<95].reduce(0, +) / 40.0
        XCTAssertLessThan(firstHalfAvg, secondHalfAvg * 0.35)
        XCTAssertGreaterThan(secondHalfAvg, 0.85)

        // CUE sub-window covering 0.25s...0.75s (crosses the quiet->loud step right in the middle!)
        let cueTrack = Track(
            filePath: wavURL.path,
            format: .wav,
            sampleRate: sr,
            bitDepth: 32,
            channels: 2,
            durationSeconds: 1.0,
            cueStartSeconds: 0.25,
            cueEndSeconds: 0.75
        )
        let cueEnvelope = try await analyzer.analyze(for: cueTrack, bins: 60)
        XCTAssertEqual(cueEnvelope.peaks.count, 60)
        XCTAssertEqual(cueEnvelope.durationSeconds, 0.5, accuracy: 0.02)
        let cueFirstAvg = cueEnvelope.peaks[5..<25].reduce(0, +) / 20.0
        let cueSecondAvg = cueEnvelope.peaks[35..<55].reduce(0, +) / 20.0
        XCTAssertLessThan(cueFirstAvg, cueSecondAvg * 0.35)
    }

    // MARK: - ExtAudioFileDecoder & Zero-Sample Gapless Transition Tests

    func testGaplessSampleAccurateTransitionAcrossTwoWAVs() throws {
        let sr = 44_100
        let frames1 = 11_025 // 0.25 s
        let frames2 = 11_025 // 0.25 s
        let total = frames1 + frames2
        let freq = 440.0

        // Continuous sine split cleanly across two separate WAV files
        let fullSine: [Float] = (0..<total).map { i in
            0.5 * Float(sin(2.0 * Double.pi * freq * Double(i) / Double(sr)))
        }
        let wav1 = tempDir.appendingPathComponent("track1.wav")
        let wav2 = tempDir.appendingPathComponent("track2.wav")
        try writeFloatWAV(url: wav1, sampleRate: sr, left: Array(fullSine[0..<frames1]), right: Array(fullSine[0..<frames1]))
        try writeFloatWAV(url: wav2, sampleRate: sr, left: Array(fullSine[frames1..<total]), right: Array(fullSine[frames1..<total]))

        let track1 = Track(filePath: wav1.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.25, title: "Part 1", album: "Continuous Album")
        let track2 = Track(filePath: wav2.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.25, title: "Part 2", album: "Continuous Album")

        let dec1 = try AudioDecoderFactory.open(track: track1)
        let dec2 = try AudioDecoderFactory.open(track: track2)

        let feeder = GaplessStreamFeeder(track: track1, decoder: dec1, outputSampleRate: Double(sr), crossfadeSeconds: 4.0)
        feeder.setNext(track: track2, decoder: dec2)

        // Same album -> crossfade automatically bypassed to preserve exact gapless transition!
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(from: track1, to: track2, crossfadeSeconds: 4.0, isDoP: false))

        var outLeft: [Float] = []
        var outRight: [Float] = []
        var transitions: [GaplessTransitionEvent] = []
        var chunkL = [Float](repeating: 0, count: 1024)
        var chunkR = [Float](repeating: 0, count: 1024)

        while true {
            let (read, evs, eof) = try chunkL.withUnsafeMutableBufferPointer { lBuf in
                try chunkR.withUnsafeMutableBufferPointer { rBuf in
                    try feeder.readStereoFrames(left: lBuf.baseAddress!, right: rBuf.baseAddress!, maxFrames: 1024)
                }
            }
            for ev in evs {
                transitions.append(
                    GaplessTransitionEvent(
                        frameOffsetInBlock: outLeft.count + ev.frameOffsetInBlock,
                        finishedTrack: ev.finishedTrack,
                        nextTrack: ev.nextTrack,
                        nextFormat: ev.nextFormat,
                        wasCrossfaded: ev.wasCrossfaded
                    )
                )
            }
            if read > 0 {
                outLeft.append(contentsOf: chunkL[0..<read])
                outRight.append(contentsOf: chunkR[0..<read])
            }
            if eof { break }
        }

        XCTAssertEqual(outLeft.count, total, "Zero samples dropped or inserted across gapless boundary")
        XCTAssertEqual(transitions.count, 1)
        XCTAssertEqual(transitions[0].frameOffsetInBlock, frames1)
        XCTAssertFalse(transitions[0].wasCrossfaded)
        XCTAssertEqual(transitions[0].nextTrack.id, track2.id)

        // Verify sample-for-sample continuity across the exact file boundary
        var maxError: Float = 0
        for i in 0..<total {
            maxError = max(maxError, abs(outLeft[i] - fullSine[i]))
        }
        XCTAssertLessThan(maxError, 1e-4)
    }

    func testGaplessCueSubTrackBoundariesAndSeeking() throws {
        let sr = 44_100
        let total = 22_050 // 0.50 s single image file
        let fullSine: [Float] = (0..<total).map { i in
            0.5 * Float(sin(2.0 * Double.pi * 523.25 * Double(i) / Double(sr)))
        }
        let imageURL = tempDir.appendingPathComponent("album_image.wav")
        try writeFloatWAV(url: imageURL, sampleRate: sr, left: fullSine, right: fullSine)

        let cue1 = Track(filePath: imageURL.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.5, cueSheetPath: "/tmp/album.cue", cueTrackNumber: 1, cueStartSeconds: 0.0, cueEndSeconds: 0.25, title: "Cue 1")
        let cue2 = Track(filePath: imageURL.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 0.5, cueSheetPath: "/tmp/album.cue", cueTrackNumber: 2, cueStartSeconds: 0.25, cueEndSeconds: 0.50, title: "Cue 2")

        let dec1 = try ExtAudioFileDecoder(url: imageURL, startSeconds: cue1.cueStartSeconds, endSeconds: cue1.cueEndSeconds)
        let dec2 = try ExtAudioFileDecoder(url: imageURL, startSeconds: cue2.cueStartSeconds, endSeconds: cue2.cueEndSeconds)
        XCTAssertEqual(dec1.format.totalFrames, 11_025)
        XCTAssertEqual(dec2.format.totalFrames, 11_025)

        // Verify seeking inside CUE sub-track 2 lands at exact offset relative to cueStartSeconds
        try dec2.seek(toFrame: 100)
        var probe = [Float](repeating: 0, count: 2)
        let readProbe = try probe.withUnsafeMutableBufferPointer { try dec2.readFrames(into: $0.baseAddress!, maxFrames: 1) }
        XCTAssertEqual(readProbe, 1)
        XCTAssertEqual(probe[0], fullSine[11_025 + 100], accuracy: 1e-4)

        // Rewind cue2 and verify 0-sample gapless playback from cue1 -> cue2
        try dec2.seek(toFrame: 0)
        let feeder = GaplessStreamFeeder(track: cue1, decoder: dec1, outputSampleRate: Double(sr))
        feeder.setNext(track: cue2, decoder: dec2)

        var outLeft: [Float] = []
        var bufL = [Float](repeating: 0, count: 2048)
        var bufR = [Float](repeating: 0, count: 2048)
        while true {
            let (read, _, eof) = try bufL.withUnsafeMutableBufferPointer { l in
                try bufR.withUnsafeMutableBufferPointer { r in
                    try feeder.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 2048)
                }
            }
            if read > 0 { outLeft.append(contentsOf: bufL[0..<read]) }
            if eof { break }
        }

        XCTAssertEqual(outLeft.count, total)
        var maxDiff: Float = 0
        for i in 0..<total {
            maxDiff = max(maxDiff, abs(outLeft[i] - fullSine[i]))
        }
        XCTAssertLessThan(maxDiff, 1e-4)
    }

    // MARK: - Endian Writers

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt64LE(_ data: inout Data, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendFloat32LE(_ data: inout Data, _ value: Float) {
        appendUInt32LE(&data, value.bitPattern)
    }

    private func appendUInt16BE(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func appendUInt64BE(_ data: inout Data, _ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    /// A continuous album cut into two songs must sound exactly like the uncut recording, and so must every seek.
    /// The sound used to drop to nothing for a few samples each time, half of full scale with this tone.
    func testDSDSongsJoinAndSeekSampleForSample() throws {
        let left = modulateSineToDSFBytesLSB(frequencyHz: 400, dsdSampleRate: 2_822_400, byteCount: 40_000)
        let right = modulateSineToDSFBytesLSB(frequencyHz: 700, dsdSampleRate: 2_822_400, byteCount: 40_000)
        let cut = 16_666
        func file(_ name: String, _ range: Range<Int>) throws -> URL {
            let url = tempDir.appendingPathComponent("\(name).dsf")
            try writeSyntheticDSF(url: url, leftBytesLSB: Array(left[range]), rightBytesLSB: Array(right[range]))
            return url
        }
        let whole = try file("whole", 0..<40_000), first = try file("first", 0..<cut), second = try file("second", cut..<40_000)

        let decoder = try DSDStreamDecoder(url: whole)
        let frames = Int(decoder.format.totalFrames)
        var expected = [Float](repeating: 0, count: frames * 2)
        XCTAssertEqual(try decoder.readFrames(into: &expected, maxFrames: frames), frames)

        for frame in [1, 5, 8, 4_095, 4_096, 9_999, frames - 40] {
            try decoder.seek(toFrame: Int64(frame))
            var part = [Float](repeating: 0, count: 64)
            XCTAssertEqual(try decoder.readFrames(into: &part, maxFrames: 32), 32)
            XCTAssertEqual(part, Array(expected[(frame * 2)..<(frame * 2 + 64)]), "seek to \(frame)")
        }

        func song(_ url: URL) -> Track { Track(filePath: url.path, format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true) }
        let feeder = GaplessStreamFeeder(track: song(first), decoder: try DSDStreamDecoder(url: first), outputSampleRate: 176_400)
        feeder.setNext(track: song(second), decoder: try DSDStreamDecoder(url: second))
        var outLeft = [Float](repeating: 0, count: frames), outRight = outLeft
        var done = 0
        while done < frames {
            let read = try outLeft.withUnsafeMutableBufferPointer { l in
                try outRight.withUnsafeMutableBufferPointer { r in
                    try feeder.readStereoFrames(left: l.baseAddress! + done, right: r.baseAddress! + done, maxFrames: min(1_000, frames - done)).frames
                }
            }
            if read == 0 { break }
            done += read
        }
        XCTAssertEqual(done, frames)
        for frame in 0..<frames where outLeft[frame] != expected[frame * 2] || outRight[frame] != expected[frame * 2 + 1] {
            XCTFail("frame \(frame) (the join is at \(cut / 2)): \(outLeft[frame]) instead of \(expected[frame * 2])")
            break
        }
    }

    /// A DSF may end inside a byte. The zeros that fill it up are not sound: between two silent songs they were a click
    /// of 7 percent of full scale.
    func testADSFThatEndsInsideAByteJoinsWithoutAClick() throws {
        let silence = [UInt8](repeating: 0x96, count: 2_002) // 0x69 in the bit order of DSF
        var cutShort = silence
        cutShort[2_001] &= 0x1F
        let first = tempDir.appendingPathComponent("ends-inside.dsf"), second = tempDir.appendingPathComponent("next.dsf")
        try writeSyntheticDSF(url: first, leftBytesLSB: cutShort, rightBytesLSB: cutShort, unusedBits: 3)
        try writeSyntheticDSF(url: second, leftBytesLSB: silence, rightBytesLSB: silence)
        let one = try DSDDecoder(url: first, outputMode: .pcmDecimated(factor: .factor16)), two = try DSDDecoder(url: second, outputMode: .pcmDecimated(factor: .factor16))
        var out = [Float](repeating: 0, count: 4_004)
        XCTAssertEqual(try one.readFrames(into: &out, maxFrames: 2_002), Int(one.totalOutputFrames))
        two.continueFilter(after: one)
        XCTAssertEqual(try two.readFrames(into: &out, maxFrames: 2_002), 1_001)
        XCTAssertLessThan(out[0..<2_002].map(abs).max() ?? 1, 0.001)
    }
}
