import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Edits random tags in every format that can be written and checks what must hold for any edit:
/// the edited fields come back, every other field and unknown tag stays, no byte of the audio changes, a second
/// program (ffmpeg) agrees, and undo gives back the very same file.
///
/// `SONOKEEP_TAG_ROUNDS` runs more rounds, and `SONOKEEP_TAG_START` starts from another round.
final class RandomTagTests: XCTestCase {

    struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 1 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func bytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }) }

        /// Text as people, old programs and other computers write it.
        mutating func text(_ round: Int) -> String {
            let pieces = [
                "Plain words", "Ünïcödé", "Ω≈ç√", "日本語のタイトル", "한국어 제목", "عنوان طويل", "Привет мир", "🎧🎶", "👩‍👩‍👧‍👦",
                "e\u{301}galite\u{301}", "a/b\\c", "semi; colon", "quote \" ' `", "key=value=more", "tab\there", "bell\u{7}inside",
                "two\nlines", "50% (live) [remaster] {x}", "<b>&amp;</b>", "\u{202E}right to left", "null", "0", "-1",
                "ﬁ ligature", "\u{10FFFD}", "soft\u{AD}hyphen", "no\u{A0}break", "½ × 2", "/", "1/2", "TAG", "ID3", "APETAGEX"
            ]
            var parts = [pieces[below(pieces.count)]]
            while chance(35) { parts.append(pieces[below(pieces.count)]) }
            var text = parts.joined(separator: " ")
            if chance(4) { text = String(repeating: text + " ", count: 10_000 / (text.count + 1) + 1) }
            return "\(round)".prefix(chance(50) ? 9 : 0) + text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "RandomTags")
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    private var rounds: Range<Int> {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_TAG_START"].flatMap(Int.init) ?? 0
        return start..<(start + (environment["SONOKEEP_TAG_ROUNDS"].flatMap(Int.init) ?? 6))
    }

    // MARK: - What a song says about itself

    private static let notTags: Set<String> = [
        "id", "sourceID", "filePath", "fileSize", "dateAdded", "dateModified", "tagTypes", "bitrateKbps", "volumeUUID",
        "relativePath", "fileHash", "contentSHA256", "tagsUpdatedAt", "userEditedFields"
    ]

    /// Every field by name, as text that can be compared.
    static func fields(of track: Track) -> [String: String] {
        var fields: [String: String] = [:]
        for child in Mirror(reflecting: track).children {
            guard let name = child.label, !notTags.contains(name) else { continue }
            if let custom = child.value as? [String: [String]] {
                for (key, values) in custom { fields["custom:" + key.uppercased()] = "\(values)" }
                continue
            }
            let mirror = Mirror(reflecting: child.value)
            if mirror.displayStyle == .optional {
                if let value = mirror.children.first?.value { fields[name] = "\(value)" }
            } else {
                fields[name] = "\(child.value)"
            }
        }
        // A file with a year alone has the year as its date.
        if let year = fields["year"], fields["releaseDate"] == year { fields["releaseDate"] = nil }
        return fields
    }

    static func difference(_ expected: [String: String], _ found: [String: String], ignoring ignored: Set<String> = []) -> [String] {
        Set(expected.keys).union(found.keys).subtracting(ignored).sorted().compactMap { name in
            guard expected[name] != found[name] else { return nil }
            func short(_ text: String?) -> String { text.map { $0.count > 90 ? $0.prefix(90) + "…(\($0.count))" : $0 }?.debugDescription ?? "nothing" }
            return "\(name): expected \(short(expected[name])), found \(short(found[name]))"
        }
    }

    /// One random change, and the names of the fields it may touch.
    private func edit(_ track: inout Track, random: inout Random, round: Int) -> Set<String> {
        func words(_ random: inout Random) -> String { random.text(round) }
        func list(_ random: inout Random) -> [String] {
            var values: [String] = []
            for index in 0..<random.below(4) {
                // A list in ID3v2.3 is one text with "; " in between, so a name with one is two names there.
                let value = words(&random).replacingOccurrences(of: ";", with: ",") + " \(index)"
                if !values.contains(value) { values.append(value) }
            }
            return values
        }
        func maybe(_ random: inout Random) -> String? { random.chance(20) ? nil : words(&random) }
        func number(_ random: inout Random, _ limit: Int) -> Int? { random.chance(15) ? nil : 1 + random.below(limit) }

        switch random.below(38) {
        case 0, 1, 2: track.title = words(&random); return ["title"]
        case 3, 4: track.artists = list(&random); return ["artists"]
        case 5: track.album = words(&random); return ["album"]
        case 6: track.albumArtists = list(&random); return ["albumArtists"]
        case 7: track.genres = list(&random); return ["genres"]
        case 8:
            track.trackNumber = number(&random, 400)
            track.trackTotal = track.trackNumber == nil ? nil : number(&random, 400)
            return ["trackNumber", "trackTotal"]
        case 9:
            track.discNumber = number(&random, 60)
            track.discTotal = track.discNumber == nil ? nil : number(&random, 60)
            return ["discNumber", "discTotal"]
        case 10: track.year = 1900 + random.below(200); track.releaseDate = nil; return ["year", "releaseDate"]
        case 11: track.originalYear = number(&random, 1).map { _ in 1900 + random.below(200) }; return ["originalYear"]
        case 12: track.comment = maybe(&random); return ["comment"]
        case 13: track.grouping = maybe(&random); return ["grouping"]
        case 14: track.copyright = maybe(&random); return ["copyright"]
        case 15: track.isrc = random.chance(20) ? nil : "USRC1\(10_000_000 + random.below(9_999_999))"; return ["isrc"]
        case 16: track.barcode = maybe(&random); return ["barcode"]
        case 17: track.catalogNumber = maybe(&random); return ["catalogNumber"]
        case 18: track.recordLabel = maybe(&random); return ["recordLabel"]
        case 19: track.bpm = number(&random, 300); return ["bpm"]
        case 20: track.musicalKey = random.chance(20) ? nil : ["Am", "F#m", "12B", "Ebm"][random.below(4)]; return ["musicalKey"]
        case 21: track.isCompilation.toggle(); return ["isCompilation"]
        case 22: track.isGapless.toggle(); return ["isGapless"]
        case 23: track.sortTitle = maybe(&random); return ["sortTitle"]
        case 24: track.sortArtist = maybe(&random); return ["sortArtist"]
        case 25: track.sortAlbum = maybe(&random); return ["sortAlbum"]
        case 26: track.sortAlbumArtist = maybe(&random); return ["sortAlbumArtist"]
        case 27: track.composers = list(&random); track.sortComposer = maybe(&random); return ["composers", "sortComposer"]
        case 28:
            track.work = maybe(&random)
            track.movement = maybe(&random)
            track.movementNumber = number(&random, 12)
            track.movementTotal = track.movementNumber == nil ? nil : number(&random, 12)
            return ["work", "movement", "movementNumber", "movementTotal"]
        case 29: track.conductors = list(&random); return ["conductors"]
        case 30: track.performers = list(&random).map { $0.replacingOccurrences(of: "(", with: "<").replacingOccurrences(of: ")", with: ">") + " (violin)" }; return ["performers"]
        case 31: track.orchestra = maybe(&random); return ["orchestra"]
        case 32: track.moods = list(&random); return ["moods"]
        case 33: track.styles = list(&random); return ["styles"]
        case 34:
            let key = "MY FIELD \(random.below(4))"
            track.customFields[key] = random.chance(25) ? nil : [words(&random).replacingOccurrences(of: ";", with: ",")]
            return ["custom:" + key]
        case 35: track.lyricsPlain = maybe(&random); return ["lyricsPlain"]
        case 36: track.rating = random.below(11) * 10; return ["rating"]
        default: track.playCount += 1 + random.below(300); return ["playCount"]
        }
    }

    // MARK: - Files

    private struct Sample { let name: String; let data: Data }

    private func makeSamples() throws -> [Sample] {
        let wav = tempDir.appendingPathComponent("plain.wav")
        try TestAudioFixtures.writeSineWAV(to: wav, durationSeconds: 0.3)
        var urls = [wav]
        for (name, arguments) in [
            ("v23.mp3", ["-c:a", "libmp3lame", "-b:a", "128k", "-id3v2_version", "3"]),
            ("v24.mp3", ["-c:a", "libmp3lame", "-b:a", "128k", "-id3v2_version", "4", "-write_id3v1", "1"]),
            ("flac.flac", ["-c:a", "flac"]), ("aac.m4a", ["-c:a", "aac"]), ("alac.m4a", ["-c:a", "alac", "-movflags", "+faststart"]),
            ("vorbis.ogg", ["-c:a", "vorbis", "-strict", "-2"]), ("opus.opus", ["-c:a", "libopus"]),
            ("aiff.aiff", ["-c:a", "pcm_s24be"]), ("wavpack.wv", ["-c:a", "wavpack"]), ("wide.wav", ["-c:a", "pcm_s24le", "-ac", "6"])
        ] where ExternalToolLocator.ffmpegURL != nil {
            let url = tempDir.appendingPathComponent(name)
            let tags = ["-metadata", "title=From ffmpeg", "-metadata", "artist=Somebody", "-metadata", "comment=A comment"]
            if (try? TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: url, extraArgs: arguments + tags)) != nil {
                urls.append(url)
            }
        }
        let dsf = tempDir.appendingPathComponent("dsd.dsf")
        try TestAudioFixtures.writeSyntheticDSF(to: dsf)
        let ape = tempDir.appendingPathComponent("monkey.ape")
        try TestAudioFixtures.writeSyntheticAPE(to: ape)
        urls += [dsf, ape]
        return try urls.map { Sample(name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
    }

    /// The packets of the song as ffmpeg finds them, without decoding.
    private func audioChecksum(_ url: URL) throws -> String {
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else { return "" }
        let result = try ExternalToolLocator.runProcess(executable: ffmpeg, arguments: [
            "-v", "error", "-i", url.path, "-map", "0:a:0", "-c", "copy", "-f", "md5", "-"
        ])
        // Empty for the made-up song without real audio.
        return result.exitCode == 0 ? String(decoding: result.stdout, as: UTF8.self) : ""
    }

    /// The tags as another program reads them.
    private func foreignTags(_ url: URL) throws -> [String: String] {
        guard let ffprobe = ExternalToolLocator.ffprobeURL else { return [:] }
        let result = try ExternalToolLocator.runProcess(executable: ffprobe, arguments: [
            "-v", "error", "-show_entries", "format_tags:stream_tags", "-of", "json", url.path
        ])
        guard let root = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else { return [:] }
        var tags: [String: String] = [:]
        let streams = (root["streams"] as? [[String: Any]] ?? []).compactMap { $0["tags"] as? [String: String] }
        for group in streams + [((root["format"] as? [String: Any])?["tags"] as? [String: String]) ?? [:]] {
            for (key, value) in group { tags[key.lowercased()] = value }
        }
        return tags
    }

    // MARK: - Tests

    func testAnyEditChangesOnlyWhatWasEdited() throws {
        let samples = try makeSamples()
        var problems: [String: String] = [:]
        func report(_ kind: String, _ detail: String) { if problems[kind] == nil { problems[kind] = detail } }

        for round in rounds {
            for sample in samples {
                var random = Random(round &* 131 &+ sample.name.utf8.reduce(0) { $0 &* 31 &+ Int($1) })
                let url = tempDir.appendingPathComponent("\(round)-\(sample.name)")
                try sample.data.write(to: url)
                let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("undo"))
                let sound = try audioChecksum(url)
                if random.chance(60) {
                    // A file with all kinds of tags already.
                    var rich = TestAudioFixtures.makeRichTrack(filePath: url.path)
                    let cover = try TestAudioFixtures.makeTestImage(width: 32, height: 24)
                    if random.chance(50) { rich.lyricsSyncedLRC = nil }
                    try writer.writeTrack(rich, artworks: [EmbeddedArtwork(mimeType: "image/jpeg", width: 32, height: 24, data: cover)],
                                          policy: .canWriteTags, operationName: "Start")
                }

                for step in 0..<4 {
                    let label = "\(sample.name) round \(round) step \(step)"
                    let bytes = try Data(contentsOf: url)
                    let before = try MetadataIO.readTrack(at: url).track
                    var edited = before
                    var touched = Set<String>()
                    for _ in 0...random.below(3) { touched.formUnion(edit(&edited, random: &random, round: round)) }

                    let snapshot = try writer.writeDiff(base: before, updated: edited, policy: .canWriteTags, operationName: "Edit")
                    let after = try MetadataIO.readTrack(at: url).track
                    for line in Self.difference(Self.fields(of: edited), Self.fields(of: after)) {
                        let name = String(line.prefix { $0 != ":" })
                        let wasEdited = touched.contains(name) || (name == "custom" && touched.contains { $0.hasPrefix("custom") })
                        report("\(sample.name) \(wasEdited ? "edited" : "UNTOUCHED") \(name)", "\(label): \(line) after changing \(touched.sorted())")
                    }

                    // Writing the same again changes nothing any more.
                    let once = try Data(contentsOf: url)
                    try writer.writeTrack(after, policy: .canWriteTags, operationName: "Same")
                    if Self.fields(of: try MetadataIO.readTrack(at: url).track) != Self.fields(of: after) {
                        report("\(sample.name) second write", label)
                    }
                    try once.write(to: url)

                    let transaction = TagEditTransaction(operationName: "Edit", snapshots: [snapshot])
                    try writer.restoreTransaction(transaction, policy: .canWriteTags)
                    let undone = try Data(contentsOf: url)
                    if undone != bytes { report("\(sample.name) undo", "\(label): \(bytes.count) bytes became \(undone.count)") }
                    try once.write(to: url)
                }

                if !sound.isEmpty {
                    let checksum = try audioChecksum(url)
                    if checksum != sound { report("\(sample.name) audio", "round \(round): \(sound) became \(checksum)") }
                    let track = try MetadataIO.readTrack(at: url).track
                    let foreign = try foreignTags(url)
                    for (name, ours) in [("title", track.title), ("album", track.album), ("copyright", track.copyright ?? "")]
                    where foreign[name] != nil || !ours.isEmpty {
                        if name != "title", foreign[name] == nil { continue }
                        if foreign[name] != ours, !ours.contains("\u{7}"), !ours.contains("\u{10FFFD}") {
                            report("\(sample.name) ffprobe \(name)", "round \(round): \(ours.prefix(80).debugDescription), ffprobe: \(foreign[name]?.prefix(80).debugDescription ?? "nothing")")
                        }
                    }
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: "\n"))
    }

    /// Editing a file that is damaged already may be refused. It must never cost more of the song than the damage did.
    func testEditingADamagedFileKeepsItsAudioAndUndoIsExact() throws {
        let extremes: [[UInt8]] = [[0xFF, 0xFF, 0xFF, 0xFF], [0x7F, 0xFF, 0xFF, 0xFF], [0, 0, 0, 0], [0, 0, 0, 1], [1, 0, 0, 0], [0x7F, 0x7F, 0x7F, 0x7F]]
        var problems: [String: String] = [:]
        for sample in try makeSamples() where !sample.name.hasSuffix(".ape") {
            let tagged = tempDir.appendingPathComponent("rich-\(sample.name)")
            try sample.data.write(to: tagged)
            let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("undo"))
            try? writer.writeTrack(TestAudioFixtures.makeRichTrack(filePath: tagged.path), policy: .canWriteTags, operationName: "Start")
            let good = try Data(contentsOf: tagged)
            for round in (rounds.lowerBound * 4)..<(rounds.upperBound * 4) {
                var random = Random(round &* 977 &+ sample.name.utf8.reduce(0) { $0 &* 31 &+ Int($1) })
                var bytes = [UInt8](good)
                for _ in 0...random.below(2) {
                    // Headers and tags are at both ends.
                    let near = random.below(min([64, 1_024, 8_192][random.below(3)], bytes.count - 9))
                    let position = random.chance(75) ? near : bytes.count - 9 - near
                    switch random.below(4) {
                    case 0: bytes[position] = UInt8(truncatingIfNeeded: random.next())
                    case 1, 2: for (offset, byte) in extremes[random.below(extremes.count)].enumerated() { bytes[position + offset] = byte }
                    default: bytes.removeSubrange(position..<(position + 1 + random.below(8)))
                    }
                }
                let damaged = Data(bytes)
                let url = tempDir.appendingPathComponent("damaged-\(sample.name)")
                try damaged.write(to: url)
                guard let before = try? MetadataIO.readTrack(at: url).track else { continue }
                var edited = before
                edited.title = "New \(random.text(round))"
                guard let snapshot = try? writer.writeDiff(base: before, updated: edited, policy: .canWriteTags, operationName: "Edit") else {
                    if try Data(contentsOf: url) != damaged { problems["\(sample.name) refused"] = "round \(round): refused, and yet changed" }
                    continue
                }
                let written = try Data(contentsOf: url)
                // Pieces of the sound from all over the file. Ogg pages are numbered anew, so pieces stay well below a page.
                var lost = 0, pieces = 0
                for part in 0..<24 {
                    let start = sample.data.count / 4 + part * (sample.data.count * 3 / 4 - 200) / 24
                    let piece = sample.data[start..<(start + 40)]
                    guard Set(piece).count > 8, damaged.range(of: piece) != nil else { continue }
                    pieces += 1
                    if written.range(of: piece) == nil { lost += 1 }
                }
                if lost > 0, problems["\(sample.name) audio"] == nil {
                    problems["\(sample.name) audio"] = "round \(round): \(lost) of \(pieces) pieces are gone, \(damaged.count) bytes became \(written.count)"
                }
                try? writer.restoreTransaction(TagEditTransaction(operationName: "Edit", snapshots: [snapshot]), policy: .canWriteTags)
                let undone = try Data(contentsOf: url)
                if undone != damaged, problems["\(sample.name) undo"] == nil {
                    problems["\(sample.name) undo"] = "round \(round): \(damaged.count) bytes became \(undone.count) by undo, \(written.count) in between"
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: "\n"))
    }

    // MARK: - ID3 tags of other programs

    private struct Frame { let id: String; let payload: Data; var isKnown = false }

    private func number(_ value: Int, sevenBit: Bool) -> Data {
        let bits = sevenBit ? 7 : 8
        return Data((0..<4).reversed().map { UInt8((value >> ($0 * bits)) & (sevenBit ? 0x7F : 0xFF)) })
    }

    private func unsynchronized(_ data: Data) -> Data {
        var out = Data()
        for (index, byte) in data.enumerated() {
            out.append(byte)
            guard byte == 0xFF else { continue }
            let next = index + 1 < data.count ? data[data.startIndex + index + 1] : 0
            if next == 0 || next >= 0xE0 { out.append(0) }
        }
        return out
    }

    private func encoded(_ text: String, version: Int, random: inout Random) -> (encoding: UInt8, bytes: Data, end: Data) {
        let latin = text.data(using: .isoLatin1)
        switch random.below(version == 4 ? 4 : 2) {
        case 0 where latin != nil: return (0, latin!, Data([0]))
        case 2: return (2, text.data(using: .utf16BigEndian)!, Data([0, 0]))
        case 3: return (3, Data(text.utf8), Data([0]))
        default:
            let isBig = random.chance(40)
            return (1, Data(isBig ? [0xFE, 0xFF] : [0xFF, 0xFE]) + text.data(using: isBig ? .utf16BigEndian : .utf16LittleEndian)!, Data([0, 0]))
        }
    }

    /// Bytes with everything in them that confuses a reader looking for frames and tags.
    private func trickyBytes(_ random: inout Random) -> Data {
        var data = Data()
        for _ in 0...random.below(6) {
            data.append([
                Data([0xFF, 0x00]), Data([0xFF, 0xE0]), Data([0xFF, 0xFB, 0x90, 0x00]), Data("TIT2".utf8), Data("ID3\u{4}\u{0}".utf8),
                Data([0, 0, 0, 0]), Data([0xFF]), Data("TAG".utf8), random.bytes(1 + random.below(300))
            ][random.below(9)])
        }
        return data
    }

    /// A tag as other programs write them, with the title and the frames this app knows nothing about.
    private func foreignTag(version: Int, random: inout Random) -> (tag: Data, title: String, artist: String, unknown: [Frame]) {
        let short = version == 2
        let title = random.text(0), artist = random.text(1).replacingOccurrences(of: ";", with: ",")
        func text(_ value: String, random: inout Random) -> Data {
            let part = encoded(value, version: version, random: &random)
            return Data([part.encoding]) + part.bytes + (random.chance(50) ? part.end : Data())
        }
        var frames = [
            Frame(id: short ? "TT2" : "TIT2", payload: text(title, random: &random), isKnown: true),
            Frame(id: short ? "TP1" : "TPE1", payload: text(artist, random: &random), isKnown: true)
        ]
        for index in 0..<random.below(7) {
            switch random.below(8) {
            case 0: frames.append(Frame(id: short ? "GEO" : "GEOB", payload: Data([0]) + Data("a/b\u{0}name\u{0}about \(index)\u{0}".utf8) + trickyBytes(&random)))
            case 1: frames.append(Frame(id: short ? "UFI" : "UFID", payload: Data("owner \(index)\u{0}".utf8) + trickyBytes(&random)))
            case 2: frames.append(Frame(id: short ? "WXX" : "WXXX", payload: Data([0]) + Data("link \(index)\u{0}https://example.com/?a=\(index)".utf8)))
            case 3: frames.append(Frame(id: short ? "TEN" : "TENC", payload: Data([0]) + Data("Encoder \(index)".utf8)))
            case 4: frames.append(Frame(id: short ? "WCP" : "WCOP", payload: Data("https://example.com/\(index)".utf8)))
            case 5: frames.append(Frame(id: short ? "MCI" : "PRIV", payload: Data("com.example.\(index)\u{0}".utf8) + trickyBytes(&random)))
            case 6 where !short:
                let inner = Data("TIT2".utf8) + number(9, sevenBit: false) + Data([0, 0, 0]) + Data("Chapter\(index)".utf8)
                frames.append(Frame(id: "CHAP", payload: Data("ch\(index)\u{0}".utf8) + number(index * 1_000, sevenBit: false)
                    + number(index * 1_000 + 999, sevenBit: false) + Data(repeating: 0xFF, count: 8) + inner))
            default: frames.append(Frame(id: short ? "ETC" : "XY\(index)Z", payload: trickyBytes(&random) + Data([1])))
            }
        }
        frames.shuffle(using: &random)

        let unsync = random.chance(35)
        var body = Data()
        var flags: UInt8 = unsync ? 0x80 : 0
        if version > 2, random.chance(20) {
            flags |= 0x40
            body += version == 4 ? Data([0, 0, 0, 6, 1, 0]) : Data([0, 0, 0, 6, 0, 0, 0, 0, 0, 0])
        }
        for frame in frames {
            body += Data(frame.id.utf8)
            var payload = frame.payload
            var frameFlags: UInt8 = 0
            if version == 4 {
                if random.chance(15) { payload = Data([7]) + payload; frameFlags |= 0x40 }
                let length = payload.count
                if unsync {
                    payload = unsynchronized(payload)
                    frameFlags |= 0x02
                }
                if random.chance(25) {
                    // The group byte comes first, then the length of the plain frame.
                    let head = frameFlags & 0x40 != 0 ? 1 : 0
                    payload.insert(contentsOf: number(length, sevenBit: true), at: payload.startIndex + head)
                    frameFlags |= 0x01
                }
            } else if version == 3, random.chance(15) {
                payload = Data([7]) + payload
                frameFlags |= 0x20
            }
            if short {
                body += number(payload.count, sevenBit: false).dropFirst()
            } else {
                body += number(payload.count, sevenBit: version == 4) + Data([0, frameFlags])
            }
            body += payload
        }
        let hasFooter = version == 4 && random.chance(15)
        if !hasFooter { body += Data(count: [0, 1, 9, 512, 3_000][random.below(5)]) }
        if unsync, version < 4 { body = unsynchronized(body) }
        if hasFooter { flags |= 0x10 }
        let head = Data([UInt8(version), 0, flags]) + number(body.count, sevenBit: true)
        return (Data("ID3".utf8) + head + body + (hasFooter ? Data("3DI".utf8) + head : Data()), title, artist, frames.filter { !$0.isKnown })
    }

    /// The frames of a tag this app wrote: no flags, no extended header.
    private func writtenFrames(_ tag: Data) -> [Frame] {
        let bytes = [UInt8](tag)
        guard bytes.count > 10 else { return [] }
        let sevenBit = bytes[3] == 4
        func size(_ at: Int, _ bits: Int) -> Int { (0..<4).reduce(0) { $0 << bits | Int(bytes[at + $1]) } }
        var frames: [Frame] = []
        var at = 10
        let end = min(bytes.count, 10 + size(6, 7))
        while at + 10 <= end, bytes[at] != 0 {
            let length = size(at + 4, sevenBit ? 7 : 8)
            guard at + 10 + length <= end else { break }
            frames.append(Frame(id: String(decoding: bytes[at..<(at + 4)], as: UTF8.self), payload: Data(bytes[(at + 10)..<(at + 10 + length)])))
            at += 10 + length
        }
        return frames
    }

    private func riffChunk(_ id: String, _ payload: Data, isBig: Bool) -> Data {
        let size = isBig ? TestAudioFixtures.uint32BE(UInt32(payload.count)) : TestAudioFixtures.uint32LE(UInt32(payload.count))
        return Data(id.utf8) + size + payload + (payload.count % 2 == 1 ? Data([0]) : Data())
    }

    func testTagsOfOtherProgramsAreReadAndKept() throws {
        let mpeg = (0..<6).reduce(Data()) { data, _ in data + Data([0xFF, 0xFB, 0x90, 0x00]) + Data(repeating: 0, count: 413) }
        let wav = tempDir.appendingPathComponent("plain.wav")
        try TestAudioFixtures.writeSineWAV(to: wav, durationSeconds: 0.01)
        let plainWAV = try Data(contentsOf: wav)
        var problems: [String: String] = [:]
        func report(_ kind: String, _ detail: String) { if problems[kind] == nil { problems[kind] = detail } }

        for round in (rounds.lowerBound * 60)..<(rounds.upperBound * 60) {
            var random = Random(round)
            let version = 2 + random.below(3)
            let foreign = foreignTag(version: version, random: &random)
            let isWAV = random.chance(25)
            var file: Data
            var tail = Data()
            if isWAV {
                file = plainWAV + riffChunk("bext", random.bytes(603), isBig: false) + riffChunk("id3 ", foreign.tag, isBig: false)
                    + riffChunk("cue ", random.bytes(28), isBig: false)
                file.replaceSubrange(4..<8, with: TestAudioFixtures.uint32LE(UInt32(file.count - 8)))
            } else {
                if random.chance(25) {
                    tail = Data("TAG".utf8) + Data("Old title".utf8) + Data(count: 116)
                }
                file = foreign.tag + mpeg + tail
            }
            let url = tempDir.appendingPathComponent(isWAV ? "song.wav" : "song.mp3")
            try file.write(to: url)
            let label = "round \(round), ID3v2.\(version) \(isWAV ? "in a WAV" : "")"

            let before = try MetadataIO.readTrack(at: url).track
            if before.title != foreign.title { report("v2.\(version) title", "\(label): \(foreign.title.prefix(60).debugDescription) read as \(before.title.prefix(60).debugDescription)") }
            if before.artists != [foreign.artist] { report("v2.\(version) artist", "\(label): \(foreign.artist.prefix(60).debugDescription) read as \(before.artists)") }

            var edited = before
            let touched = edit(&edited, random: &random, round: round)
            let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("undo"))
            let snapshot = try writer.writeDiff(base: before, updated: edited, policy: .canWriteTags, operationName: "Edit")
            let after = try MetadataIO.readTrack(at: url).track
            for line in Self.difference(Self.fields(of: edited), Self.fields(of: after)) {
                let name = String(line.prefix { $0 != ":" })
                report("v2.\(version) \(touched.contains(name) ? "edited" : "UNTOUCHED") \(name)", "\(label): \(line) after changing \(touched.sorted())")
            }

            let written = try Data(contentsOf: url)
            var tag = written
            if isWAV {
                guard let start = written.range(of: Data("id3 ".utf8)) ?? written.range(of: Data("ID3 ".utf8)) else { report("no tag", label); continue }
                tag = Data(written[(start.upperBound + 4)...])
                if written.range(of: plainWAV.suffix(from: 36)) == nil { report("WAV audio", label) }
                if written.range(of: file.suffix(28)) == nil { report("WAV cue chunk", label) }
            } else if written.range(of: mpeg) == nil {
                report("MP3 audio", label)
            }
            let kept = writtenFrames(tag)
            let longNames = ["GEO": "GEOB", "UFI": "UFID", "WXX": "WXXX", "TEN": "TENC", "WCP": "WCOP", "MCI": "MCDI", "ETC": "ETCO"]
            for frame in foreign.unknown {
                let id = longNames[frame.id] ?? frame.id
                if !kept.contains(where: { $0.id == id && $0.payload == frame.payload }) {
                    report("v2.\(version) lost \(frame.id)", "\(label): \(frame.payload.count) bytes, kept frames: \(kept.map { "\($0.id) \($0.payload.count)" })")
                }
            }

            try writer.restoreTransaction(TagEditTransaction(operationName: "Edit", snapshots: [snapshot]), policy: .canWriteTags)
            if try Data(contentsOf: url) != file { report("undo \(isWAV ? "WAV" : "MP3")", label) }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: "\n"))
    }
}
