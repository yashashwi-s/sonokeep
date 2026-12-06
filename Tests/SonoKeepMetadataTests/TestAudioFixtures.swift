import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

enum TestAudioFixtures {

    static func makeTempDirectory(prefix: String = "SonoKeepMetadataTests") throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .resolvingSymlinksInPath()
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Generates a valid 16-bit PCM WAV file with a pure sine wave or multi-frequency chord.
    static func writeSineWAV(
        to url: URL,
        frequenciesHz: [Double] = [440.0],
        amplitudeLinear: Double = 0.5,
        sampleRate: Int = 44100,
        channels: Int = 2,
        durationSeconds: Double = 1.5,
        modulateMelody: Bool = false
    ) throws {
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        let bitsPerSample = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        var pcm = Data(capacity: dataSize)
        let perVoiceAmp = amplitudeLinear / Double(max(1, frequenciesHz.count))

        for n in 0..<frameCount {
            let t = Double(n) / Double(sampleRate)
            var sampleVal: Double = 0.0
            let stepMult: Double
            if modulateMelody {
                // Distinct musical phrase modulation for perceptual fingerprinting tests
                let step = Int(t * 4.0) % 4
                let ratios = [1.0, 1.12246, 1.25992, 1.49831]
                stepMult = ratios[step]
            } else {
                stepMult = 1.0
            }

            for freq in frequenciesHz {
                sampleVal += perVoiceAmp * sin(2.0 * .pi * freq * stepMult * t)
            }
            let clamped = max(-1.0, min(1.0, sampleVal))
            let int16Sample = Int16((clamped * 32767.0).rounded())
            let lo = UInt8(truncatingIfNeeded: int16Sample)
            let hi = UInt8(truncatingIfNeeded: int16Sample >> 8)
            for _ in 0..<channels {
                pcm.append(lo)
                pcm.append(hi)
            }
        }

        var wav = Data(capacity: 44 + dataSize)
        wav.append(Data("RIFF".utf8))
        wav.append(uint32LE(UInt32(36 + dataSize)))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8))
        wav.append(uint32LE(16))
        wav.append(uint16LE(1)) // PCM
        wav.append(uint16LE(UInt16(channels)))
        wav.append(uint32LE(UInt32(sampleRate)))
        wav.append(uint32LE(UInt32(byteRate)))
        wav.append(uint16LE(UInt16(blockAlign)))
        wav.append(uint16LE(UInt16(bitsPerSample)))
        wav.append(Data("data".utf8))
        wav.append(uint32LE(UInt32(dataSize)))
        wav.append(pcm)

        try wav.write(to: url, options: .atomic)
    }

    /// Generates a real valid image (JPEG or PNG) of exact dimensions via CoreGraphics + ImageIO.
    static func makeTestImage(
        width: Int,
        height: Int,
        format: ArtworkOutputFormat = .jpeg,
        red: CGFloat = 0.2,
        green: CGFloat = 0.5,
        blue: CGFloat = 0.85
    ) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = (format == .png)
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "TestFixtures", code: 1)
        }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Draw contrasting stripe so compression & visual hash differ cleanly
        ctx.setFillColor(red: 1.0 - red, green: 1.0 - green, blue: 0.1, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))

        guard let img = ctx.makeImage() else {
            throw NSError(domain: "TestFixtures", code: 2)
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, format.utTypeIdentifier, 1, nil) else {
            throw NSError(domain: "TestFixtures", code: 3)
        }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "TestFixtures", code: 4)
        }
        return out as Data
    }

    /// Generates a real playable audio file of the specified format from a source WAV using `ffmpeg`.
    static func encodeWithFFmpeg(
        inputWAV: URL,
        outputURL: URL,
        extraArgs: [String]
    ) throws {
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
            throw XCTSkip("ffmpeg not available")
        }
        var args = ["-y", "-v", "error", "-i", inputWAV.path]
        args.append(contentsOf: extraArgs)
        args.append(outputURL.path)
        let res = try ExternalToolLocator.runProcess(executable: ffmpeg, arguments: args)
        if res.exitCode != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self)
            throw NSError(domain: "FFmpegFixture", code: Int(res.exitCode), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Verifies that `ffprobe` can parse the audio stream without errors (proving tags/container remain 100% playable!).
    static func assertValidWithFFprobe(url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        guard let ffprobe = ExternalToolLocator.ffprobeURL else { return }
        let res = try ExternalToolLocator.runProcess(
            executable: ffprobe,
            arguments: ["-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name,sample_rate,channels", "-of", "default=noprint_wrappers=1", url.path]
        )
        let out = String(decoding: res.stdout, as: UTF8.self)
        let err = String(decoding: res.stderr, as: UTF8.self)
        XCTAssertEqual(res.exitCode, 0, "ffprobe rejected \(url.lastPathComponent): \(err)", file: file, line: line)
        XCTAssertTrue(out.contains("codec_name="), "ffprobe did not detect an audio stream in \(url.lastPathComponent): \(out)", file: file, line: line)
    }

    /// Synthesizes a valid minimal DSD64 DSF file (2.8224 MHz, 2ch, 1-bit, 1 second duration).
    static func writeSyntheticDSF(to url: URL) throws {
        let blockSizePerChannel = 4096
        let channels = 2
        let sampleCount: UInt64 = 2_822_400 // 1.0 sec at DSD64
        let bytesPerChannel = Int((sampleCount + 7) / 8)
        let blockCount = (bytesPerChannel + blockSizePerChannel - 1) / blockSizePerChannel
        let audioPayload = Data(repeating: 0x69, count: blockCount * blockSizePerChannel * channels)
        let dataChunkSize = UInt64(12 + audioPayload.count)
        let totalFileSize = UInt64(28 + 52) + dataChunkSize

        var d = Data()
        // DSD chunk (28 bytes)
        d.append(Data("DSD ".utf8))
        d.append(uint64LE(28))
        d.append(uint64LE(totalFileSize))
        d.append(uint64LE(0)) // metadataPointer = 0 initially

        // fmt chunk (52 bytes)
        d.append(Data("fmt ".utf8))
        d.append(uint64LE(52))
        d.append(uint32LE(1)) // formatVersion
        d.append(uint32LE(0)) // formatID = DSD raw
        d.append(uint32LE(2)) // stereo
        d.append(uint32LE(UInt32(channels)))
        d.append(uint32LE(2_822_400)) // DSD64
        d.append(uint32LE(1)) // 1-bit
        d.append(uint64LE(sampleCount)) // 1.0 sec sampleCount
        d.append(uint32LE(UInt32(blockSizePerChannel)))
        d.append(uint32LE(0))

        // data chunk
        d.append(Data("data".utf8))
        d.append(uint64LE(dataChunkSize))
        d.append(audioPayload)

        try d.write(to: url, options: .atomic)
    }

    /// Synthesizes a valid DSDIFF (`.dff`) file with PROP (DSD128, 2ch), DIIN (Artist/Title), DSD data, and ID3 chunk.
    static func writeSyntheticDFF(to url: URL, title: String, artist: String) throws {
        func dffChunk(_ id: String, _ payload: Data) -> Data {
            var c = Data(id.utf8)
            c.append(uint64BE(UInt64(payload.count)))
            c.append(payload)
            if (payload.count & 1) == 1 { c.append(0x00) }
            return c
        }

        // PROP -> SND  + FS + CHNL
        var propPayload = Data("SND ".utf8)
        propPayload.append(dffChunk("FS  ", uint32BE(5_644_800))) // DSD128
        var chnlPayload = uint16BE(2)
        chnlPayload.append(Data("SLFTSRGT".utf8))
        propPayload.append(dffChunk("CHNL", chnlPayload))

        // DIIN -> DIAR + DITI
        var diar = uint32BE(UInt32(artist.utf8.count))
        diar.append(Data(artist.utf8))
        var diti = uint32BE(UInt32(title.utf8.count))
        diti.append(Data(title.utf8))
        var diinPayload = dffChunk("DIAR", diar)
        diinPayload.append(dffChunk("DITI", diti))

        // DSD sound chunk (1.0 second worth? Use 16384 bytes for lightweight test)
        let dsdSound = dffChunk("DSD ", Data(repeating: 0xAA, count: 16384))

        var body = Data("DSD ".utf8)
        body.append(dffChunk("FVER", uint32BE(0x01050000)))
        body.append(dffChunk("PROP", propPayload))
        body.append(dffChunk("DIIN", diinPayload))
        body.append(dsdSound)

        var out = Data("FRM8".utf8)
        out.append(uint64BE(UInt64(body.count)))
        out.append(body)
        try out.write(to: url, options: .atomic)
    }

    /// Synthesizes a valid Monkey's Audio (`.ape` v3.99) header file for read/write APEv2 testing.
    static func writeSyntheticAPE(to url: URL, sampleRate: Int = 44100, bitDepth: Int = 16, channels: Int = 2) throws {
        var d = Data()
        d.append(Data("MAC ".utf8))
        d.append(uint16LE(3990)) // v3.99
        d.append(uint16LE(0))    // padding
        d.append(uint32LE(52))   // descriptorBytes
        d.append(uint32LE(24))   // headerBytes
        d.append(Data(repeating: 0, count: 36)) // rest of 52-byte descriptor

        // 24-byte header at offset 52
        d.append(uint16LE(2000)) // compressionType normal
        d.append(uint16LE(0))    // formatFlags
        d.append(uint32LE(73728)) // blocksPerFrame
        d.append(uint32LE(44100)) // finalFrameBlocks
        d.append(uint32LE(2))     // totalFrames -> (1*73728 + 44100)/44100 = 2.67s
        d.append(uint16LE(UInt16(bitDepth)))
        d.append(uint16LE(UInt16(channels)))
        d.append(uint32LE(UInt32(sampleRate)))

        // Dummy compressed audio payload
        d.append(Data(repeating: 0x55, count: 256))
        try d.write(to: url, options: .atomic)
    }

    /// Synthesizes a valid WMA Lossless / ASF container with File Properties, Stream Properties,
    /// Content Description, and Extended Content Description (including WM/Picture!).
    static func writeSyntheticWMA(to url: URL, title: String, artist: String, album: String, coverJPEG: Data) throws {
        let guidHeader = Data([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
        let guidFileProps = Data([0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11, 0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        let guidStreamProps = Data([0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11, 0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        let guidAudioMedia = Data([0x40, 0x9E, 0x69, 0xF8, 0x4D, 0x5B, 0xCF, 0x11, 0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B])
        let guidContentDesc = Data([0x33, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
        let guidExtContent = Data([0x40, 0xA4, 0xD0, 0xD2, 0x07, 0xE3, 0xD2, 0x11, 0x97, 0xF0, 0x00, 0xA0, 0xC9, 0x5E, 0xA8, 0x50])

        func asfObject(_ guid: Data, _ payload: Data) -> Data {
            var o = guid
            o.append(uint64LE(UInt64(24 + payload.count)))
            o.append(payload)
            return o
        }

        func utf16Z(_ s: String) -> Data {
            var d = (s + "\0").data(using: .utf16LittleEndian) ?? Data()
            if d.isEmpty { d = Data([0, 0]) }
            return d
        }

        // File Properties (80 bytes payload)
        var fp = Data(repeating: 0, count: 80)
        // playDuration = 125 seconds (in 100ns ticks) + 5s preroll = 130s
        fp.replaceSubrange(40..<48, with: uint64LE(1_300_000_000))
        fp.replaceSubrange(56..<64, with: uint64LE(5000)) // 5000ms preroll -> 125s net
        fp.replaceSubrange(76..<80, with: uint32LE(960_000)) // 960 kbps

        // Stream Properties (54 header + 18 WAVEFORMATEX = 72 bytes)
        var sp = Data(repeating: 0, count: 72)
        sp.replaceSubrange(0..<16, with: guidAudioMedia)
        sp.replaceSubrange(54..<56, with: uint16LE(0x0163)) // WMA Lossless
        sp.replaceSubrange(56..<58, with: uint16LE(2))      // stereo
        sp.replaceSubrange(58..<62, with: uint32LE(96000))  // 96 kHz
        sp.replaceSubrange(62..<66, with: uint32LE(120000)) // 960 kbps
        sp.replaceSubrange(68..<70, with: uint16LE(24))     // 24-bit

        // Content Description
        let tBytes = utf16Z(title)
        let aBytes = utf16Z(artist)
        var cd = Data()
        cd.append(uint16LE(UInt16(tBytes.count)))
        cd.append(uint16LE(UInt16(aBytes.count)))
        cd.append(uint16LE(0))
        cd.append(uint16LE(0))
        cd.append(uint16LE(0))
        cd.append(tBytes)
        cd.append(aBytes)

        // Extended Content Description (AlbumTitle, Genre, WM/Picture)
        func extStrItem(_ name: String, _ val: String) -> Data {
            let n = utf16Z(name)
            let v = utf16Z(val)
            var d = uint16LE(UInt16(n.count))
            d.append(n)
            d.append(uint16LE(0)) // UTF-16 string
            d.append(uint16LE(UInt16(v.count)))
            d.append(v)
            return d
        }
        var picPayload = Data([3]) // front cover
        picPayload.append(uint32LE(UInt32(coverJPEG.count)))
        picPayload.append(utf16Z("image/jpeg"))
        picPayload.append(utf16Z("Front"))
        picPayload.append(coverJPEG)

        let picName = utf16Z("WM/Picture")
        var picItem = uint16LE(UInt16(picName.count))
        picItem.append(picName)
        picItem.append(uint16LE(1)) // binary
        picItem.append(uint16LE(UInt16(picPayload.count)))
        picItem.append(picPayload)

        var extPayload = uint16LE(3) // 3 descriptors
        extPayload.append(extStrItem("WM/AlbumTitle", album))
        extPayload.append(extStrItem("WM/Genre", "Jazz"))
        extPayload.append(picItem)

        var subObjects = Data()
        subObjects.append(asfObject(guidFileProps, fp))
        subObjects.append(asfObject(guidStreamProps, sp))
        subObjects.append(asfObject(guidContentDesc, cd))
        subObjects.append(asfObject(guidExtContent, extPayload))

        var out = guidHeader
        out.append(uint64LE(UInt64(30 + subObjects.count)))
        out.append(uint32LE(4)) // 4 child objects
        out.append(Data([0x01, 0x02]))
        out.append(subObjects)
        try out.write(to: url, options: .atomic)
    }

    /// Creates a richly populated Track testing multi-value, classical, sort, ReplayGain, lyrics, IDs, rating & custom fields.
    static func makeRichTrack(filePath: String) -> Track {
        Track(
            filePath: filePath,
            replayGainTrackDb: -7.45,
            replayGainTrackPeak: 0.987654,
            replayGainAlbumDb: -6.80,
            replayGainAlbumPeak: 0.995000,
            lyricsPlain: "Line one of lyrics\nLine two of lyrics",
            lyricsSyncedLRC: "[00:01.25]Line one of lyrics\n[00:05.50]Line two of lyrics",
            title: "Symphony No. 9 in D Minor: I. Allegro",
            artists: ["Berlin Philharmonic", "Herbert von Karajan"],
            album: "Beethoven: 9 Symphonies",
            albumArtists: ["Ludwig van Beethoven", "Herbert von Karajan"],
            genres: ["Classical", "Symphony"],
            trackNumber: 1,
            trackTotal: 4,
            discNumber: 2,
            discTotal: 5,
            year: 1963,
            originalYear: 1824,
            releaseDate: "1963-10-15",
            comment: "Mastered from original analog tapes",
            grouping: "Deutsche Grammophon Gold",
            copyright: "1963 Universal Music",
            isrc: "DEF056300101",
            barcode: "0028947771661",
            catalogNumber: "477 7166",
            recordLabel: "Deutsche Grammophon",
            bpm: 88,
            musicalKey: "Dm",
            isCompilation: true,
            isGapless: true,
            sortTitle: "Symphony No. 09",
            sortArtist: "Berlin Philharmonic",
            sortAlbum: "Beethoven 9 Symphonies",
            sortAlbumArtist: "Beethoven, Ludwig van",
            sortComposer: "Beethoven, Ludwig van",
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D Minor, Op. 125",
            movement: "Allegro ma non troppo",
            movementNumber: 1,
            movementTotal: 4,
            conductors: ["Herbert von Karajan"],
            performers: ["Gundula Janowitz (soprano)", "Walter Berry (bass)"],
            orchestra: "Berliner Philharmoniker",
            moods: ["Heroic", "Dramatic"],
            styles: ["Romantic", "Orchestral"],
            customFields: [
                "EDITION": ["SHM-SACD Remaster"],
                "DYNAMIC_RANGE": ["DR14"]
            ],
            musicBrainzTrackID: "11111111-2222-3333-4444-555555555555",
            musicBrainzRecordingID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            musicBrainzReleaseID: "99999999-8888-7777-6666-555555555555",
            musicBrainzArtistID: "1f9df192-a621-4f54-8850-2c5373b0eac9",
            discogsReleaseID: "1234567",
            rating: 100,
            playCount: 42,
            skipCount: 3,
            isLoved: true
        )
    }

    // MARK: - Local Binary Helpers for Test Fixtures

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
