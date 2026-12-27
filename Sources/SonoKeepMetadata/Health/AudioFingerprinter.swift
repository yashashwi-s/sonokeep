import Foundation
import Accelerate
import AudioToolbox
import SonoKeepCore

public enum AudioFingerprinter {

    private static let targetSampleRate: Double = 11025.0
    private static let maxAnalyzeSeconds: Double = 60.0
    private static let fftSize: Int = 2048
    private static let hopSize: Int = 512
    private static let prefix = "mbaf1:"

    /// Computes a deterministic perceptual acoustic fingerprint for an audio file.
    /// Uses native macOS `ExtAudioFile` first and transparently falls back to `ffmpeg` for Ogg/Opus/WavPack/APE/DSD/WMA.
    public static func fingerprint(for url: URL) async throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let pcm = try decodeMonoFloatPCM(from: url, targetSampleRate: targetSampleRate, maxSeconds: maxAnalyzeSeconds)
        return fingerprint(samples: pcm, sampleRate: targetSampleRate)
    }

    /// Computes a perceptual acoustic fingerprint directly from mono Float32 PCM samples.
    public static func fingerprint(samples: [Float], sampleRate: Double) -> String {
        guard samples.count >= fftSize else {
            // Pad short clips to 1 FFT frame so even very short clips produce a valid fingerprint
            var padded = samples
            padded.append(contentsOf: repeatElement(Float(0), count: max(0, fftSize - samples.count)))
            return computeHash(samples: padded, sampleRate: sampleRate)
        }
        return computeHash(samples: samples, sampleRate: sampleRate)
    }

    /// Optional external `fpcalc` (Chromaprint) runner when `fpcalc` is installed in PATH.
    public static func computeChromaprintWithFpcalc(for url: URL) throws -> String? {
        #if MAC_APP_STORE
        return nil
        #else
        guard let fpcalc = ExternalToolLocator.fpcalcURL else { return nil }
        let res = try ExternalToolLocator.runProcess(executable: fpcalc, arguments: ["-raw", url.path])
        guard res.exitCode == 0 else { return nil }
        let out = String(decoding: res.stdout, as: UTF8.self)
        for line in out.components(separatedBy: .newlines) {
            if line.hasPrefix("FINGERPRINT=") {
                return "fpcalc:" + String(line.dropFirst("FINGERPRINT=".count))
            }
        }
        return nil
        #endif
    }

    /// Computes normalized similarity in `0.0...1.0` between two fingerprints using a sliding-window
    /// bit-agreement search (resilient to MP3/AAC encoder padding & slight start offsets).
    public static func similarity(between fpA: String, and fpB: String) -> Double {
        if fpA == fpB && !fpA.isEmpty { return 1.0 }
        guard let hashesA = decodeHashes(fpA), let hashesB = decodeHashes(fpB),
              !hashesA.isEmpty, !hashesB.isEmpty else {
            return 0.0
        }
        return similarity(hashesA: hashesA, hashesB: hashesB, minThreshold: 0.0)
    }

    /// High-speed similarity over pre-decoded sub-fingerprint hash arrays with exact lossless early-abandon.
    internal static func similarity(
        hashesA: [UInt32],
        hashesB: [UInt32],
        minThreshold: Double = 0.0
    ) -> Double {
        let countA = hashesA.count
        let countB = hashesB.count
        guard countA > 0, countB > 0 else { return 0.0 }

        let maxShift = min(24, max(1, min(countA, countB) / 4))
        var bestScore: Double = 0.0

        hashesA.withUnsafeBufferPointer { bufA in
            hashesB.withUnsafeBufferPointer { bufB in
                guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return }

                func evaluateShift(_ shift: Int) -> Double {
                    let startA = shift > 0 ? shift : 0
                    let startB = shift < 0 ? -shift : 0
                    let overlap = min(countA - startA, countB - startB)
                    guard overlap > 0 else { return 0.0 }

                    let totalBits = overlap * 32
                    let targetFloor = max(bestScore, minThreshold)
                    let minNeededBits = targetFloor > 0.0 ? Int(clamped: floor(targetFloor * Double(totalBits))) : 0

                    var matchingBits = 0
                    let maxAllowedMismatches = totalBits - minNeededBits
                    var mismatches = 0

                    for k in 0..<overlap {
                        let diffBits = (ptrA[startA + k] ^ ptrB[startB + k]).nonzeroBitCount
                        mismatches += diffBits
                        if minNeededBits > 0 && mismatches > maxAllowedMismatches {
                            return 0.0
                        }
                        matchingBits += (32 - diffBits)
                    }
                    return Double(matchingBits) / Double(totalBits)
                }

                // Check shift 0 first for immediate hit on aligned/exact duplicates
                let zeroScore = evaluateShift(0)
                if zeroScore > bestScore { bestScore = zeroScore }
                if bestScore >= 0.9999 { return }

                for dist in 1...maxShift {
                    let posScore = evaluateShift(dist)
                    if posScore > bestScore { bestScore = posScore }
                    if bestScore >= 0.9999 { return }

                    let negScore = evaluateShift(-dist)
                    if negScore > bestScore { bestScore = negScore }
                    if bestScore >= 0.9999 { return }
                }
            }
        }

        return bestScore
    }

    // MARK: - Core Spectral + Temporal Perceptual Hash (Accelerate vDSP)

    private static func computeHash(samples: [Float], sampleRate: Double) -> String {
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return prefix
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let halfN = fftSize / 2
        // 17 logarithmically spaced band edges from 150 Hz to min(5000 Hz, Nyquist*0.95) -> 16 spectral bands
        let minFreq = 150.0
        let maxFreq = min(5000.0, sampleRate * 0.48)
        let bandCount = 16
        var binEdges = [Int](repeating: 0, count: bandCount + 1)
        let ratio = pow(maxFreq / minFreq, 1.0 / Double(bandCount))
        for b in 0...bandCount {
            let freq = minFreq * pow(ratio, Double(b))
            let bin = Int(clamped: (freq / sampleRate * Double(fftSize)).rounded())
            binEdges[b] = max(1, min(halfN - 1, bin))
        }
        // Guarantee strictly non-decreasing edges with at least 1 bin per band
        for b in 1...bandCount {
            if binEdges[b] <= binEdges[b - 1] {
                binEdges[b] = min(halfN - 1, binEdges[b - 1] + 1)
            }
        }

        var frameBuf = [Float](repeating: 0, count: fftSize)
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var mags = [Float](repeating: 0, count: halfN)

        var frameBandEnergies: [[Float]] = []
        let numFrames = max(1, (samples.count - fftSize) / hopSize + 1)
        frameBandEnergies.reserveCapacity(numFrames)

        for f in 0..<numFrames {
            let start = f * hopSize
            let end = start + fftSize
            guard end <= samples.count else { break }

            // Windowed frame
            samples.withUnsafeBufferPointer { srcPtr in
                vDSP_vmul(srcPtr.baseAddress! + start, 1, window, 1, &frameBuf, 1, vDSP_Length(fftSize))
            }

            // Pack interleaved real input into split complex (even/odd)
            realBuf.withUnsafeMutableBufferPointer { rPtr in
                imagBuf.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    frameBuf.withUnsafeBufferPointer { fPtr in
                        fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(halfN))
                }
            }

            // Aggregate log energy per band
            var energies = [Float](repeating: 0, count: bandCount)
            for b in 0..<bandCount {
                let lo = binEdges[b]
                let hi = max(lo + 1, binEdges[b + 1])
                var sum: Float = 0
                for k in lo..<hi {
                    sum += mags[k]
                }
                let meanPower = sum / Float(hi - lo)
                energies[b] = log1pf(max(0, meanPower) * 100.0)
            }
            frameBandEnergies.append(energies)
        }

        // Convert frames to 32-bit sub-fingerprints (skip leading near-silent frames for onset alignment)
        var subHashes: [UInt32] = []
        subHashes.reserveCapacity(frameBandEnergies.count)

        for t in 0..<frameBandEnergies.count {
            let cur = frameBandEnergies[t]
            let prev = (t > 0) ? frameBandEnergies[t - 1] : cur

            // Frame mean energy for volume-invariant spectral shape thresholding
            let meanE = cur.reduce(0, +) / Float(bandCount)
            var h: UInt32 = 0

            // Bits 0...15: spectral shape (band energy above frame mean -> captures exact harmonic spectrum)
            for b in 0..<bandCount {
                if cur[b] > meanE + 1e-4 {
                    h |= (1 << UInt32(b))
                }
            }

            // Bits 16...31: adjacent-band spectral slope + temporal delta
            for b in 0..<bandCount {
                let nextB = (b + 1) % bandCount
                let slopeNow = cur[b] - cur[nextB]
                let slopePrev = prev[b] - prev[nextB]
                let delta = slopeNow - slopePrev
                // For stationary signals where |delta| is near zero, fall back smoothly to spectral slope sign
                let bitSet = abs(delta) > 0.05 ? (delta > 0) : (slopeNow > 0)
                if bitSet {
                    h |= (1 << UInt32(16 + b))
                }
            }

            subHashes.append(h)
        }

        // Cap serialized fingerprint size to ~512 frames (2 KB raw) via uniform subsampling if longer
        let finalHashes: [UInt32]
        if subHashes.count > 512 {
            let step = Double(subHashes.count) / 512.0
            finalHashes = (0..<512).map { idx in
                subHashes[min(subHashes.count - 1, Int(Double(idx) * step))]
            }
        } else {
            finalHashes = subHashes
        }

        var bytes = Data(capacity: finalHashes.count * 4)
        for h in finalHashes {
            bytes.append(BinaryEncode.uint32LE(h))
        }
        return prefix + bytes.base64EncodedString()
    }

    internal static func decodeHashes(_ fingerprint: String) -> [UInt32]? {
        guard fingerprint.hasPrefix(prefix) else { return nil }
        let b64 = String(fingerprint.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: b64), data.count >= 4 else { return nil }
        let count = data.count / 4
        var result = [UInt32](repeating: 0, count: count)
        data.withUnsafeBytes { rawBuf in
            guard let src = rawBuf.baseAddress else { return }
            result.withUnsafeMutableBytes { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                memcpy(dst, src, count * 4)
            }
        }
        #if _endian(big)
        for i in 0..<count {
            result[i] = UInt32(littleEndian: result[i])
        }
        #endif
        return result
    }

    // MARK: - Audio Decoding (Native Built-in Codecs + ExtAudioFile + Non-MAS Fallback)

    internal static func decodeMonoFloatPCM(
        from url: URL,
        targetSampleRate: Double,
        maxSeconds: Double
    ) throws -> [Float] {
        let detected: AudioFormat
        if let handle = try? FileHandle(forReadingFrom: url),
           let head = try? handle.read(upToCount: 128), !head.isEmpty {
            try? handle.close()
            detected = MetadataIO.detectFormat(data: head, fileExtension: url.pathExtension)
        } else {
            detected = AudioFormat.from(fileExtension: url.pathExtension)
        }

        if NativeSandboxAudioReader.supports(detected) {
            return try NativeSandboxAudioReader.decodeMonoFloatPCM(
                from: url,
                targetSampleRate: targetSampleRate,
                maxSeconds: maxSeconds
            )
        }

        #if MAC_APP_STORE
        if let native = try? decodeWithExtAudioFile(url: url, targetSampleRate: targetSampleRate, maxSeconds: maxSeconds),
           !native.isEmpty {
            return native
        }
        return try NativeSandboxAudioReader.decodeMonoFloatPCM(
            from: url,
            targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds
        )
        #else
        if let native = try? decodeWithExtAudioFile(url: url, targetSampleRate: targetSampleRate, maxSeconds: maxSeconds),
           !native.isEmpty {
            return native
        }
        if let builtin = try? NativeSandboxAudioReader.decodeMonoFloatPCM(
            from: url,
            targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds
        ), !builtin.isEmpty {
            return builtin
        }
        return try decodeWithFFmpeg(url: url, targetSampleRate: targetSampleRate, maxSeconds: maxSeconds)
        #endif
    }

    private static func decodeWithExtAudioFile(
        url: URL,
        targetSampleRate: Double,
        maxSeconds: Double
    ) throws -> [Float] {
        let (song, openStatus) = CoreAudioSongFile.open(url)
        guard let song else {
            throw SonoKeepError.audioEngineError("ExtAudioFileOpenURL failed (\(openStatus))")
        }
        defer { song.close() }
        let file = song.ext

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: targetSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        let propStatus = ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        guard propStatus == noErr else {
            throw SonoKeepError.audioEngineError("ExtAudioFileSetProperty failed (\(propStatus))")
        }

        let maxFrames = Int(targetSampleRate * maxSeconds)
        var samples: [Float] = []
        samples.reserveCapacity(min(maxFrames, 131_072))

        let chunkFrames = 8192
        var chunkBuffer = [Float](repeating: 0, count: chunkFrames)

        while samples.count < maxFrames {
            var framesToRead = UInt32(min(chunkFrames, maxFrames - samples.count))
            let status: OSStatus = chunkBuffer.withUnsafeMutableBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: framesToRead * 4,
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileRead(file, &framesToRead, &bufferList)
            }
            guard status == noErr else {
                throw SonoKeepError.audioEngineError("ExtAudioFileRead failed (\(status))")
            }
            if framesToRead == 0 { break }
            samples.append(contentsOf: chunkBuffer.prefix(Int(framesToRead)))
        }

        return samples
    }

    internal static func ffmpegDecodeArguments(
        inputPath: String,
        targetSampleRate: Double,
        maxSeconds: Double
    ) -> [String] {
        let srInt = Int(clamped: targetSampleRate.rounded())
        return [
            "-v", "error",
            "-protocol_whitelist", "file,pipe",
            "-i", inputPath,
            "-t", String(format: "%.2f", maxSeconds),
            "-vn",
            "-ac", "1",
            "-ar", "\(srInt)",
            "-f", "f32le",
            "pipe:1"
        ]
    }

    private static func decodeWithFFmpeg(
        url: URL,
        targetSampleRate: Double,
        maxSeconds: Double
    ) throws -> [Float] {
        #if MAC_APP_STORE
        throw SonoKeepError.unsupportedFormat("Cannot decode \(url.lastPathComponent) without native CoreAudio support.")
        #else
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
            throw SonoKeepError.unsupportedFormat("Cannot decode \(url.lastPathComponent): ExtAudioFile failed and ffmpeg not found")
        }
        let res = try ExternalToolLocator.runProcess(
            executable: ffmpeg,
            arguments: ffmpegDecodeArguments(
                inputPath: url.path,
                targetSampleRate: targetSampleRate,
                maxSeconds: maxSeconds
            )
        )
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError("ffmpeg decode failed: \(err)")
        }
        let sampleCount = res.stdout.count / 4
        guard sampleCount > 0 else { return [] }
        var samples = [Float](repeating: 0, count: sampleCount)
        res.stdout.withUnsafeBytes { rawBuf in
            let floatPtr = rawBuf.bindMemory(to: Float.self)
            for i in 0..<sampleCount {
                samples[i] = floatPtr[i]
            }
        }
        return samples
        #endif
    }
}
