import Darwin
import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Puts pieces of a file together. Long `+` chains take older compilers too long.
private func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

/// A damaged song must never crash, freeze or fill the memory of the app: one bad file in a music folder would
/// otherwise stop SonoKeep on every launch. Takes good files in each format, damages them in repeatable ways, and
/// runs every reader over the result.
///
/// `SONOKEEP_DAMAGE_ROUNDS` runs more rounds, and `SONOKEEP_DAMAGE_START` starts from another round.
final class DamagedFileTests: XCTestCase {

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "Damaged")
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    private func makeGoodFiles() throws -> [(name: String, data: Data)] {
        let wav = tempDir.appendingPathComponent("good.wav")
        try TestAudioFixtures.writeSineWAV(to: wav, durationSeconds: 0.35)
        var urls = [wav]
        if ExternalToolLocator.ffmpegURL != nil {
            for (name, arguments) in [
                ("good.flac", ["-c:a", "flac"]), ("good.mp3", ["-c:a", "libmp3lame", "-b:a", "128k"]),
                ("good.m4a", ["-c:a", "aac", "-b:a", "96k"]), ("alac.m4a", ["-c:a", "alac"]),
                ("good.ogg", ["-c:a", "vorbis", "-strict", "-2"]), ("good.opus", ["-c:a", "libopus"]),
                ("good.aiff", ["-c:a", "pcm_s16be"]), ("good.wv", ["-c:a", "wavpack"])
            ] {
                let url = tempDir.appendingPathComponent(name)
                // A build of ffmpeg without one encoder must not hide the other formats.
                if (try? TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: url, extraArgs: arguments)) != nil {
                    urls.append(url)
                }
            }
        }
        let dsf = tempDir.appendingPathComponent("good.dsf")
        try TestAudioFixtures.writeSyntheticDSF(to: dsf)
        let dff = tempDir.appendingPathComponent("good.dff")
        try TestAudioFixtures.writeSyntheticDFF(to: dff, title: "Title", artist: "Artist")
        let ape = tempDir.appendingPathComponent("good.ape")
        try TestAudioFixtures.writeSyntheticAPE(to: ape)
        let cover = try TestAudioFixtures.makeTestImage(width: 24, height: 24)
        let wma = tempDir.appendingPathComponent("good.wma")
        try TestAudioFixtures.writeSyntheticWMA(to: wma, title: "Title", artist: "Artist", album: "Album", coverJPEG: cover)
        urls += [dsf, dff, ape, wma]

        return try urls.map { url in
            let plain = try Data(contentsOf: url)
            let tagged = try? MetadataIO.serializeUpdatedFile(
                originalData: plain,
                fileExtension: url.pathExtension,
                track: TestAudioFixtures.makeRichTrack(filePath: url.path),
                artworks: [EmbeddedArtwork(mimeType: "image/jpeg", width: 24, height: 24, data: cover)]
            )
            return (url.lastPathComponent, tagged ?? plain)
        }
    }

    private static let extremes: [[UInt8]] = [
        [0xFF, 0xFF, 0xFF, 0xFF], [0x7F, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0x7F], [0x80, 0, 0, 0],
        [0, 0, 0, 0x80], [0, 0, 0, 0], [0, 0, 0, 1], [1, 0, 0, 0], [0x7F, 0x7F, 0x7F, 0x7F],
        [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F],
        [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    ]

    /// Tags and headers live at both ends of a file, so most of the damage lands there.
    private static func damage(_ data: Data, random: inout Random) -> Data {
        var bytes = [UInt8](data)
        for _ in 0...random.below(4) {
            guard bytes.count > 16 else { break }
            let span = [256, 4_096, bytes.count][random.below(3)]
            let distance = random.below(min(span, bytes.count - 9))
            let position = random.below(4) == 0 ? bytes.count - 9 - distance : distance
            switch random.below(6) {
            case 0: bytes[position] = UInt8(truncatingIfNeeded: random.next())
            case 1: bytes[position] ^= UInt8(1 << random.below(8))
            case 2, 3:
                let value = extremes[random.below(extremes.count)]
                for (offset, byte) in value.enumerated() { bytes[position + offset] = byte }
            case 4: bytes.removeSubrange(position..<min(bytes.count, position + 1 + random.below(64)))
            default: bytes.removeSubrange((position + 1)...)
            }
        }
        return Data(bytes)
    }

    private static func memoryInUse() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func readEverything(_ url: URL, label: String) {
        let result = try? MetadataIO.readTrack(at: url)
        if let track = result?.track {
            XCTAssertTrue(track.durationSeconds.isFinite && track.durationSeconds >= 0, "\(label): length \(track.durationSeconds)")
            XCTAssertTrue(track.sampleRate >= 0 && track.bitrateKbps >= 0 && track.channels >= 0, "\(label): format")
            _ = track.displayTitle + track.artistDisplay
        }
        _ = MetadataIO.detectFormat(at: url)
        _ = MetadataIO.validateFileIntegrity(at: url)
        _ = try? MetadataIO.inspectRawFrames(at: url)
        _ = RawTagInspectorCodec.inspect(url: url, policy: .canWriteTags)
        if let data = try? Data(contentsOf: url) {
            var edited = result?.track ?? Track(filePath: url.path)
            edited.title = "New title"
            _ = try? MetadataIO.serializeUpdatedFile(
                originalData: data, fileExtension: url.pathExtension, track: edited, artworks: result?.artworks ?? []
            )
        }
        if NativeSandboxAudioReader.supports(MetadataIO.detectFormat(at: url)),
           let reader = try? NativeSandboxAudioReader(url: url) {
            var samples = [Float](repeating: 0, count: 2_048 * max(1, reader.format.channels))
            func read(_ times: Int) {
                for _ in 0..<times {
                    let frames = samples.withUnsafeMutableBufferPointer {
                        (try? reader.readFrames(into: $0.baseAddress!, maxFrames: 2_048)) ?? 0
                    }
                    guard frames > 0 else { return }
                }
            }
            read(12)
            try? reader.seek(toFrame: 5_000)
            read(4)
            try? reader.seek(toFrame: .max)
            read(1)
            reader.close()
        }
    }

    /// The bytes that ended a listener's first scan with version 1.0.1: 2,967,994,880 plays. Such a count is no count,
    /// a real one beside it still counts, and a rename leaves the bytes in the file as they were.
    func testRandomBytesInThePlayCountAreNotShownAsPlays() async throws {
        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        let random: [UInt8] = [0xB0, 0xE8, 0x02, 0x00]
        let player = Array("Windows Media Player 9 Series".utf8)
        let database = try LibraryDatabase(inMemory: true)
        let cases: [(name: String, popm: [UInt8], pcnt: [UInt8]?, plays: Int)] = [
            ("random", random, nil, 0), ("both", random, random, 0), ("counter", [0, 0, 0, 0], random, 0),
            ("real beside it", random, [0, 0, 0, 12], 12), ("real", [0, 0, 0, 7], nil, 7),
            ("many", [0, 0x0F, 0x42, 0x40], nil, 1_000_000), ("too many", [0, 0x0F, 0x42, 0x41], nil, 0)
        ]
        for (index, item) in cases.enumerated() {
            let popm = frame("POPM", joined(player, [0, 196], item.popm))
            let frames = joined(
                frame("TIT2", joined([3], Array("Song".utf8))), popm, item.pcnt.map { frame("PCNT", $0) } ?? []
            )
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            let url = tempDir.appendingPathComponent("plays\(index).mp3")
            try Data(file).write(to: url)

            var (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.playCount, item.plays, item.name)
            XCTAssertEqual(track.rating, 80, item.name)
            try await database.upsertTracks([track])
            let stored = try await database.fetchTrack(id: track.id)
            XCTAssertEqual(stored?.playCount, item.plays, item.name)

            track.title = "Renamed"
            let renamed = try MetadataIO.serializeUpdatedFile(
                originalData: Data(file), fileExtension: "mp3", track: track, artworks: []
            )
            XCTAssertNotNil(renamed.range(of: Data("Renamed".utf8)), item.name)
            XCTAssertNotNil(renamed.range(of: Data(joined(player, [0, 196], item.popm))), item.name)
        }

        XCTAssertNil(TagParseHelpers.believableCount(nil))
        XCTAssertNil(TagParseHelpers.believableCount(-1))
        XCTAssertEqual(TagParseHelpers.believableCount(0), 0)
    }

    /// Random or non-finite rating strings must not become five stars or wipe out a real POPM rating beside them.
    func testImpossibleRatingStringsAreIgnored() throws {
        for bad in ["-5", "256", "300", "99999", "nan", "inf", "-inf", "1e99"] {
            XCTAssertNil(TagParseHelpers.parseRatingString(bad), bad)
            XCTAssertNil(TagParseHelpers.parseFMPSRatingString(bad), bad)
        }
        XCTAssertEqual(TagParseHelpers.parseRatingString("0"), 0)
        XCTAssertEqual(TagParseHelpers.parseRatingString("0.8"), 80)
        XCTAssertEqual(TagParseHelpers.parseRatingString("4.5"), 90)
        XCTAssertEqual(TagParseHelpers.parseRatingString("80"), 80)
        XCTAssertEqual(TagParseHelpers.parseRatingString("196"), 80)
        XCTAssertEqual(TagParseHelpers.parseRatingString("255"), 100)
        XCTAssertEqual(TagParseHelpers.parseFMPSRatingString("1"), 100)

        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        for (index, bad) in ["inf", "99999", "nan", "-5"].enumerated() {
            let popm = frame("POPM", joined(Array("player".utf8), [0, 128, 0, 0, 0, 5]))
            let txxx = frame("TXXX", joined([3], Array("RATING".utf8), [0], Array(bad.utf8)))
            let frames = joined(frame("TIT2", joined([3], Array("Song".utf8))), popm, txxx)
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            let url = tempDir.appendingPathComponent("rating-\(index).mp3")
            try Data(file).write(to: url)
            let (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.rating, 60, "Bogus RATING=\(bad) must not overwrite real POPM rating")
        }
    }

    /// Impossible years and non-date digit runs are ignored, while historical years such as 1685 stay.
    func testImpossibleYearsAndDatesAreIgnored() throws {
        XCTAssertEqual(TagParseHelpers.parseYear(from: "1685"), 1685)
        XCTAssertEqual(TagParseHelpers.parseYear(from: "1999-05-14"), 1999)
        XCTAssertEqual(TagParseHelpers.parseYear(from: "20240512"), 2024)
        XCTAssertEqual(TagParseHelpers.parseYear(from: "2027"), 2027)
        for real in ["199905", "19990000", "19990514T1200", "199905141200", "1999/2000", "1999?"] {
            XCTAssertEqual(TagParseHelpers.parseYear(from: real), 1999, real)
        }
        for bad in ["0", "0000", "-1", "99", "500", "2101", "2500", "2999", "9999", "2999999", "28471923", "20249999", "abcd"] {
            XCTAssertNil(TagParseHelpers.parseYear(from: bad), bad)
        }

        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        for (index, bad) in ["0000", "2999", "2999999", "May 1999"].enumerated() {
            let frames = joined(
                frame("TIT2", joined([3], Array("Song".utf8))),
                frame("TDRC", joined([3], Array(bad.utf8))),
                frame("TDOR", joined([3], Array(bad.utf8)))
            )
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            let url = tempDir.appendingPathComponent("year-\(index).mp3")
            try Data(file).write(to: url)
            let (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertNil(track.year, bad)
            XCTAssertNil(track.originalYear, bad)
            XCTAssertEqual(track.releaseDate, bad, "the text of the file stays, so that an edit of the title does not remove it")
        }
    }

    /// Zero, negative, and huge track/disc/movement numbers are ignored, while real box sets (disc 30, track 150) stay.
    /// Editing the title also keeps an unedited total from a partial tag such as "-5/12".
    func testImpossibleTrackDiscAndMovementNumbersAreIgnored() throws {
        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        func makeMP3(trck: String, tpos: String, mvin: String) -> Data {
            let frames = joined(
                frame("TIT2", joined([3], Array("Song".utf8))),
                frame("TRCK", joined([3], Array(trck.utf8))),
                frame("TPOS", joined([3], Array(tpos.utf8))),
                frame("MVIN", joined([3], Array(mvin.utf8)))
            )
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            return Data(file)
        }

        // Real unusual values stay: box-set disc 30/50, track 150/200, movement 32/32.
        let boxURL = tempDir.appendingPathComponent("boxset.mp3")
        try makeMP3(trck: "150/200", tpos: "30/50", mvin: "32/32").write(to: boxURL)
        let (box, _) = try MetadataIO.readTrack(at: boxURL)
        XCTAssertEqual(box.trackNumber, 150)
        XCTAssertEqual(box.trackTotal, 200)
        XCTAssertEqual(box.discNumber, 30)
        XCTAssertEqual(box.discTotal, 50)
        XCTAssertEqual(box.movementNumber, 32)
        XCTAssertEqual(box.movementTotal, 32)

        // Zero and random huge values are dropped.
        let badURL = tempDir.appendingPathComponent("badnums.mp3")
        try makeMP3(trck: "50000/99999", tpos: "0/0", mvin: "123456/654321").write(to: badURL)
        var (bad, _) = try MetadataIO.readTrack(at: badURL)
        XCTAssertNil(bad.trackNumber)
        XCTAssertNil(bad.trackTotal)
        XCTAssertNil(bad.discNumber)
        XCTAssertNil(bad.discTotal)
        XCTAssertNil(bad.movementNumber)
        XCTAssertNil(bad.movementTotal)

        // Partial tag with impossible number and valid total keeps total across a title edit.
        let partialURL = tempDir.appendingPathComponent("partial.mp3")
        let partialBytes = makeMP3(trck: "-5/12", tpos: "0/2", mvin: "-2/4")
        try partialBytes.write(to: partialURL)
        var (partial, _) = try MetadataIO.readTrack(at: partialURL)
        XCTAssertNil(partial.trackNumber)
        XCTAssertEqual(partial.trackTotal, 12)
        XCTAssertEqual(partial.discNumber, 0)
        XCTAssertEqual(partial.discTotal, 2)
        XCTAssertNil(partial.movementNumber)
        XCTAssertEqual(partial.movementTotal, 4)

        partial.title = "Renamed"
        let rewritten = try MetadataIO.serializeUpdatedFile(
            originalData: partialBytes, fileExtension: "mp3", track: partial, artworks: []
        )
        let (reread, _) = try MetadataIO.readTrack(data: rewritten, at: partialURL)
        XCTAssertEqual(reread.title, "Renamed")
        XCTAssertEqual(reread.trackTotal, 12)
        XCTAssertEqual(reread.discTotal, 2)
        XCTAssertEqual(reread.movementTotal, 4)

        // A song hidden before the first one is track 0. Numbers the app does not show stay in the file after an edit.
        let hiddenURL = tempDir.appendingPathComponent("hidden.mp3")
        try makeMP3(trck: "00", tpos: "1/1", mvin: "1/1").write(to: hiddenURL)
        XCTAssertEqual(try MetadataIO.readTrack(at: hiddenURL).0.trackNumber, 0)
        bad.title = "Renamed"
        let kept = try MetadataIO.serializeUpdatedFile(
            originalData: makeMP3(trck: "50000/99999", tpos: "1/1", mvin: "1/1"), fileExtension: "mp3", track: bad, artworks: []
        )
        XCTAssertNotNil(kept.range(of: Data("50000/99999".utf8)))
    }

    /// Zero, nan, negative, and >= 1000 BPM values are ignored, while fast real tempos such as 250 BPM stay.
    func testImpossibleBPMValuesAreIgnored() throws {
        XCTAssertEqual(TagParseHelpers.believableBPM("40"), 40)
        XCTAssertEqual(TagParseHelpers.believableBPM("120.5"), 121)
        XCTAssertEqual(TagParseHelpers.believableBPM("250"), 250)
        XCTAssertEqual(TagParseHelpers.believableBPM("999"), 999)
        for bad in ["0", "-120", "1000", "5000", "9999", "128000", "nan", "inf", "-inf", "1e99"] {
            XCTAssertNil(TagParseHelpers.believableBPM(bad), bad)
        }

        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        for (index, raw) in ["0", "nan", "9999", "250"].enumerated() {
            let frames = joined(
                frame("TIT2", joined([3], Array("Song".utf8))),
                frame("TBPM", joined([3], Array(raw.utf8)))
            )
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            let url = tempDir.appendingPathComponent("bpm-\(index).mp3")
            try Data(file).write(to: url)
            let (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.bpm, raw == "250" ? 250 : nil, raw)
        }
    }

    /// Impossible ReplayGain gains (outside -60...60 dB) and peaks (<= 0 or > 16) are ignored,
    /// matching ReplayGainProcessor so broken tags neither show in the inspector nor lead ReplayGain sorts.
    func testImpossibleReplayGainValuesAreIgnored() throws {
        XCTAssertEqual(TagParseHelpers.parseReplayGainDb("-8.42 dB"), -8.42)
        XCTAssertEqual(TagParseHelpers.parseReplayGainDb("+59.5 dB"), 59.5)
        for bad in ["-61 dB", "+61 dB", "-180 dB", "+199 dB", "+500 dB", "nan", "inf"] {
            XCTAssertNil(TagParseHelpers.parseReplayGainDb(bad), bad)
        }
        XCTAssertEqual(TagParseHelpers.parseReplayGainPeak("0.987654"), 0.987654)
        XCTAssertEqual(TagParseHelpers.parseReplayGainPeak("15.5"), 15.5)
        XCTAssertEqual(TagParseHelpers.parseReplayGainPeak("0.000000"), 0, "a silent song")
        for bad in ["-0.5", "16.5", "500", "32768", "nan", "inf"] {
            XCTAssertNil(TagParseHelpers.parseReplayGainPeak(bad), bad)
        }

        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        let frames = joined(
            frame("TIT2", joined([3], Array("Song".utf8))),
            frame("TXXX", joined([3], Array("REPLAYGAIN_TRACK_GAIN".utf8), [0], Array("+199.0 dB".utf8))),
            frame("TXXX", joined([3], Array("REPLAYGAIN_TRACK_PEAK".utf8), [0], Array("500.0".utf8)))
        )
        var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
        for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
        let url = tempDir.appendingPathComponent("rg-bad.mp3")
        try Data(file).write(to: url)
        let (track, _) = try MetadataIO.readTrack(at: url)
        XCTAssertNil(track.replayGainTrackDb)
        XCTAssertNil(track.replayGainTrackPeak)
    }

    /// Wrong Xing or VBRI frame counts must not inflate song duration to months or bitrate to thousands of kbps.
    func testImpossibleXingAndVBRIHeadersFallBackToRealAudioLength() throws {
        func big(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func mpegFrame(prefix: [UInt8] = []) -> [UInt8] {
            // MPEG-1 Layer III 128 kbps 44100 Hz stereo -> 417 bytes total (4 header + 413 payload)
            let body = prefix + [UInt8](repeating: 0x55, count: max(0, 413 - prefix.count))
            return [0xFF, 0xFB, 0x90, 0x04] + Array(body.prefix(413))
        }
        let tailFrames = (0..<20).flatMap { _ in mpegFrame() }
        let realBytes = UInt32(417 + tailFrames.count)

        // 1. Huge Xing totalFrames (0x40000000 -> previously 324 days)
        let hugeXing = mpegFrame(prefix: [UInt8](repeating: 0, count: 32) + Array("Xing".utf8) + big(3) + big(0x4000_0000) + big(realBytes)) + tailFrames
        let hugeXingURL = tempDir.appendingPathComponent("huge-xing.mp3")
        try Data(hugeXing).write(to: hugeXingURL)
        let (t1, _) = try MetadataIO.readTrack(at: hugeXingURL)
        XCTAssertLessThan(t1.durationSeconds, 2.0)
        XCTAssertGreaterThan(t1.durationSeconds, 0.3)
        XCTAssertEqual(t1.bitrateKbps, 128)

        // 2. Tiny Xing totalFrames = 1 on multi-frame MP3 (previously 3,193 kbps)
        let tinyXing = mpegFrame(prefix: [UInt8](repeating: 0, count: 32) + Array("Xing".utf8) + big(3) + big(1) + big(realBytes)) + tailFrames
        let tinyXingURL = tempDir.appendingPathComponent("tiny-xing.mp3")
        try Data(tinyXing).write(to: tinyXingURL)
        let (t2, _) = try MetadataIO.readTrack(at: tinyXingURL)
        XCTAssertLessThan(t2.durationSeconds, 2.0)
        XCTAssertGreaterThan(t2.durationSeconds, 0.3)
        XCTAssertLessThanOrEqual(t2.bitrateKbps, 320)

        // 3. Huge VBRI totalFrames (0x30000000 -> previously 243 days)
        let vbriPrefix = [UInt8](repeating: 0, count: 32) + Array("VBRI".utf8) + [0, 1, 0, 0, 0, 75] + big(realBytes) + big(0x3000_0000) + [0, 0, 0, 1, 0, 2, 0, 1]
        let hugeVBRI = mpegFrame(prefix: vbriPrefix) + tailFrames
        let hugeVBRIURL = tempDir.appendingPathComponent("huge-vbri.mp3")
        try Data(hugeVBRI).write(to: hugeVBRIURL)
        let (t3, _) = try MetadataIO.readTrack(at: hugeVBRIURL)
        XCTAssertLessThan(t3.durationSeconds, 2.0)
        XCTAssertGreaterThan(t3.durationSeconds, 0.3)
        XCTAssertEqual(t3.bitrateKbps, 128)
    }

    /// Buggy Windows taggers sometimes write synchsafe frame sizes >= 128 bytes inside ID3v2.3 tags.
    func testID3v23SynchsafeFrameSizesAreRecovered() throws {
        func syncsafe(_ v: Int) -> [UInt8] {
            [UInt8((v >> 21) & 0x7F), UInt8((v >> 14) & 0x7F), UInt8((v >> 7) & 0x7F), UInt8(v & 0x7F)]
        }
        func syncFrame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), syncsafe(payload.count), [0, 0], payload)
        }
        let longComment = "Synchsafe in v2.3 " + String(repeating: "B", count: 280)
        let frames = joined(
            syncFrame("TIT2", joined([0], Array("Title".utf8))),
            syncFrame("COMM", joined([0], Array("eng".utf8), [0], Array(longComment.utf8))),
            syncFrame("TPE1", joined([0], Array("Artist".utf8))),
            syncFrame("TALB", joined([0], Array("Album".utf8)))
        )
        let padding = [UInt8](repeating: 0, count: 32)
        var file = joined(Array("ID3".utf8), [3, 0, 0], syncsafe(frames.count + padding.count), frames, padding)
        for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
        let url = tempDir.appendingPathComponent("v23-syncsafe.mp3")
        try Data(file).write(to: url)

        var (track, _) = try MetadataIO.readTrack(at: url)
        XCTAssertEqual(track.title, "Title")
        XCTAssertEqual(track.artists, ["Artist"])
        XCTAssertEqual(track.album, "Album")
        XCTAssertEqual(track.comment, longComment)

        track.title = "Edited"
        let rewritten = try MetadataIO.serializeUpdatedFile(
            originalData: Data(file), fileExtension: "mp3", track: track, artworks: []
        )
        let (reread, _) = try MetadataIO.readTrack(data: rewritten, at: url)
        XCTAssertEqual(reread.title, "Edited")
        XCTAssertEqual(reread.artists, ["Artist"])
        XCTAssertEqual(reread.album, "Album")
        XCTAssertEqual(reread.comment, longComment)
    }

    /// Windows taggers sometimes write UTF-16LE without a BOM (encoding 1) or put a BOM in encoding 2 (UTF-16BE).
    func testUTF16WithoutBOMAndEncoding2WithBOMDecodeCleanly() throws {
        let title = "Café 日本語 54"
        let le = Array(title.data(using: .utf16LittleEndian)!)
        let be = Array(title.data(using: .utf16BigEndian)!)

        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        let variants: [(name: String, payload: [UInt8])] = [
            ("enc1_le_nobom", [1] + le),
            ("enc1_be_nobom", [1] + be),
            ("enc2_be_bom", [2, 0xFE, 0xFF] + be),
            ("enc2_le_bom", [2, 0xFF, 0xFE] + le),
            ("enc2_be_spec", [2] + be)
        ]
        for (index, item) in variants.enumerated() {
            let tit2 = frame("TIT2", item.payload)
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(tit2.count)], tit2)
            for _ in 0..<20 { file += joined([0xFF, 0xFB, 0x90, 0x64], [UInt8](repeating: 0, count: 413)) }
            let url = tempDir.appendingPathComponent("utf16-\(index).mp3")
            try Data(file).write(to: url)
            let (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.title, title, item.name)
        }
    }

    /// Tags and headers can hold numbers that no song has and that the library, the tags and an iPod cannot store.
    /// Each of these used to stop the app.
    func testImpossibleNumbersAreDroppedInsteadOfCrashing() async throws {
        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), [0, 0, 0, UInt8(payload.count), 0, 0], payload)
        }
        func mp3(bpm: String, count: [UInt8]) -> Data {
            let frames = joined(
                frame("TIT2", joined([3], Array("Song".utf8))), frame("TBPM", joined([3], Array(bpm.utf8))),
                frame("POPM", joined(Array("a".utf8), [0, 255], count))
            )
            let audio = [UInt8](repeating: 0, count: 413)
            let audioFrame = joined([0xFF, 0xFB, 0x90, 0x64], audio)
            var file = joined(Array("ID3".utf8), [4, 0, 0, 0, 0, 0, UInt8(frames.count)], frames)
            for _ in 0..<20 { file += audioFrame }
            return Data(file)
        }
        let database = try LibraryDatabase(inMemory: true)
        for (index, bpm) in ["nan", "inf", "-inf", "1e99", "-5", "123.4"].enumerated() {
            let url = tempDir.appendingPathComponent("numbers\(index).mp3")
            try mp3(bpm: bpm, count: [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]).write(to: url)
            var (track, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(track.title, "Song")
            XCTAssertEqual(track.bpm ?? 0, bpm == "123.4" ? 123 : 0, bpm)
            XCTAssertEqual(track.playCount, 0)
            try await database.upsertTracks([track])
            let stored = try await database.fetchTrack(id: track.id)
            XCTAssertEqual(stored?.playCount, 0)

            // An edit made elsewhere in the app can go past the limit too.
            track.playCount = .max
            track.durationSeconds = .infinity
            track.bitrateKbps = .max
            try await database.upsertTracks([track])
            let saved = try await database.fetchTrack(id: track.id)
            XCTAssertEqual(saved?.playCount, Int(Int32.max))
            XCTAssertEqual(saved?.durationSeconds, 0)
            _ = try MetadataIO.serializeUpdatedFile(
                originalData: try Data(contentsOf: url), fileExtension: "mp3", track: track, artworks: []
            )
        }

        // An AIFF header whose sample rate is infinite, then one far beyond any real rate.
        for rate: [UInt8] in [[0x7F, 0xFF, 0x80, 0, 0, 0, 0, 0, 0, 0], [0x60, 0, 0xFF, 0, 0, 0, 0, 0, 0, 0]] {
            let common = joined(Array("COMM".utf8), [0, 0, 0, 18, 0, 2, 0, 1, 0, 0, 0, 16], rate)
            let sound = joined(Array("SSND".utf8), [0, 0, 0, 16], [UInt8](repeating: 0, count: 16))
            let body = joined(Array("AIFF".utf8), common, sound)
            let url = tempDir.appendingPathComponent("rate.aiff")
            try Data(joined(Array("FORM".utf8), [0, 0, 0, UInt8(body.count)], body)).write(to: url)
            let track = try? MetadataIO.readTrack(at: url).track
            XCTAssertLessThanOrEqual(track?.sampleRate ?? 0, 100_000_000)
            XCTAssertTrue(track?.durationSeconds.isFinite ?? true)
        }

        XCTAssertEqual(Int(clamped: Double.nan), 0)
        XCTAssertEqual(Int(clamped: Double.infinity), .max)
        XCTAssertEqual(Int(clamped: -1e99), .min)
        XCTAssertEqual(Int(clamped: 9_223_372_036_854_775_808.0), .max)
        XCTAssertEqual(UInt32(clamped: -3.0), 0)
        XCTAssertEqual(Int(clamped: 2.9), 2)
        XCTAssertEqual(Int(clamped: -2.9), -2)
        XCTAssertEqual(UInt32(clamped: Float(1e12)), .max)
    }

    func testDamagedFilesNeverCrashFreezeOrFillMemory() throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_DAMAGE_ROUNDS"].flatMap(Int.init) ?? 25
        let start = environment["SONOKEEP_DAMAGE_START"].flatMap(Int.init) ?? 0
        let memoryBefore = Self.memoryInUse()
        var slowest = (seconds: 0.0, label: "")
        for (index, good) in try makeGoodFiles().enumerated() {
            for round in start..<(start + rounds) {
                var random = Random(state: UInt64(index) << 32 | UInt64(round))
                let damaged = Self.damage(good.data, random: &random)
                let url = tempDir.appendingPathComponent("damaged-\(good.name)")
                try damaged.write(to: url)
                let label = "\(good.name) round \(round)"
                // Named in the log first, so a crash says which file caused it.
                if environment["SONOKEEP_DAMAGE_LOG"] != nil { FileHandle.standardError.write(Data("damage: \(label)\n".utf8)) }
                let began = Date()
                autoreleasepool { readEverything(url, label: label) }
                let seconds = Date().timeIntervalSince(began)
                if seconds > slowest.seconds { slowest = (seconds, label) }
                XCTAssertLessThan(Self.memoryInUse() - memoryBefore, 400, "\(label) left the memory full")
            }
        }
        XCTAssertLessThan(slowest.seconds, timeLimit(10), "\(slowest.label) took too long")
        print("Damaged files: slowest \(slowest.label), \(slowest.seconds) s")
    }
}
