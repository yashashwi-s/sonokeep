import Foundation
import AVFoundation
import CoreGraphics
import CryptoKit
import SonoKeepCore

public struct ListeningFlightEntry: Codable, Sendable, Equatable {
    public let key: String
    public let trackID, albumID: UUID
    public let catalogueNumber, audioPath, artworkPath, lyricsPath, analysisPath: String
    public let frames, sampleRate, channels, albumStartFrame: Int
    public let musicalKey: String
    public let bpm: Int
    public let provenance: String
    public let sha256, artworkHash: String
}

public struct ListeningFlight: Sendable {
    public let revision: Int
    public let tracks: [Track]
    public let pair: (a: UUID, b: UUID)
    public let fingerprints: [UUID: MasterFingerprint]
    public let envelopes, comparisonEnvelopes: [UUID: WaveformEnvelope]
    public let atlas: MasteringAtlasSummary
    public let artwork: [String: Data]
    public let catalogue: [ListeningFlightEntry]
    public let digests: [String: String]
    public let alignment: EditionAlignmentResult
    public let diff: EditionDiff
    public let directory: URL
}

public enum ListeningFlightPack {
    public static let revision = 1
    private static let cache = Loader()
    private static let keys = ["qh.01", "qh.02", "qh.03", "qh.04", "qh.rm.01", "np.01", "np.02"]
    private static let sampleRate = 44100
    private struct Analysis: Codable {
        let fingerprint: MasterFingerprint
        let envelope, comparison: WaveformEnvelope
    }
    private struct Manifest: Codable {
        let revision, fingerprintVersion: Int
        let digests: [String: String]
    }

    private actor Loader {
        private var pending: Task<ListeningFlight, Error>?
        func load() async throws -> ListeningFlight {
            if let pending { return try await pending.value }
            let work = Task.detached(priority: .userInitiated) { try await prepare() }
            pending = work
            defer { pending = nil }
            return try await work.value
        }
    }

    public static func load() async throws -> ListeningFlight {
        try Task.checkCancellation()
        let result = try await cache.load()
        try Task.checkCancellation()
        return result
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "5A4B4601-4210-4000-8000-%012d", number))!
    }

    private static func prepare() async throws -> ListeningFlight {
        let fm = FileManager.default
        let base = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("SonoKeep/ListeningFlight/v\(revision)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let existing = try? decoder.decode(Manifest.self, from: Data(contentsOf: manifestURL))
        var hashes: [String: String] = [:]
        func checked(_ name: String) -> Data? {
            guard existing?.revision == revision, let expected = existing?.digests[name],
                  let data = try? Data(contentsOf: dir.appendingPathComponent(name)), digest(data) == expected else { return nil }
            hashes[name] = expected
            return data
        }
        func save(_ name: String, _ data: Data) throws {
            let url = dir.appendingPathComponent(name)
            let hash = digest(data)
            try data.write(to: url, options: .atomic)
            guard try digest(Data(contentsOf: url)) == hash else { throw CocoaError(.fileReadCorruptFile) }
            hashes[name] = hash
        }

        var tracks: [Track] = [], catalogue: [ListeningFlightEntry] = []
        var fingerprints: [UUID: MasterFingerprint] = [:]
        var envelopes: [UUID: WaveformEnvelope] = [:], comparisons: [UUID: WaveformEnvelope] = [:]
        var artwork: [String: Data] = [:]
        let albums = ["Quiet Harbor", "Quiet Harbor (2026 Loud Remaster)", "Nocturnes & Preludes"]
        let covers = ["qh.png", "qh.rm.png", "np.png"]
        let stamp = Date(timeIntervalSince1970: 1_796_083_200)
        for (index, key) in keys.enumerated() {
            let album = index < 4 ? 0 : index == 4 ? 1 : 2
            let chamber = album == 2
            let number = index < 4 ? index + 1 : index == 4 ? 1 : index - 4
            let score = scores[index == 4 ? 0 : index > 4 ? index - 1 : index]
            let frames = chamber ? 154350 : 264600
            let start = (number - 1) * frames
            let cover = covers[album]
            if hashes[cover] == nil {
                if let data = checked(cover) { artwork[hashes[cover]!] = data }
                else {
                    let data = try sleeve(album)
                    try save(cover, data)
                    artwork[hashes[cover]!] = data
                }
            }
            let artHash = hashes[cover]!
            let audio = key + ".wav", lrc = key + ".lrc", sidecar = key + ".json"
            let artist = chamber ? "SonoKeep Chamber Study" : "SonoKeep Studio Ensemble"
            let title = score.title + (album == 1 ? " (2026 Remaster)" : "")
            let lyrics = "[ti:\(title)]\n[ar:\(artist)]\n[al:\(albums[album])]\n" + score.lyrics
            let lyricData = Data(lyrics.utf8)
            if checked(lrc) != lyricData { try save(lrc, lyricData) }
            let url = dir.appendingPathComponent(audio)
            let catalogueNumber = ["SK-001", "SK-001-R", "SK-002"][album]
            var track = Track(id: id(index + 1), filePath: url.path, relativePath: audio, dateAdded: stamp, dateModified: stamp,
                              format: .wav, codecName: "PCM", sampleRate: sampleRate, bitDepth: 16, channels: 2,
                              bitrateKbps: 1411, durationSeconds: Double(frames) / Double(sampleRate), isLossless: true,
                              lyricsSyncedLRC: lyrics, title: title, artists: [artist], album: albums[album], albumArtists: [artist],
                              genres: [chamber ? "Chamber Music" : "Ambient"], trackNumber: number, trackTotal: [4, 1, 2][album],
                              discNumber: 1, discTotal: 1, year: 2026, originalYear: 2026,
                              comment: "Original SonoKeep sample, composed in 2026 and synthesized locally. No live performers.",
                              catalogNumber: catalogueNumber, recordLabel: "SonoKeep Studio", bpm: score.bpm,
                              musicalKey: score.key, isGapless: album != 1)
            track.artworkHash = artHash
            track.artworkWidth = 1200
            track.artworkHeight = 1200
            track.hasFrontCover = true
            track.hasLyricsFlag = true
            track.composers = ["SonoKeep Studio"]
            track.customFields = ["SAMPLE_KEY": [key], "RECORDING": ["Original synthesized study, 2026"]]
            if chamber {
                track.work = "Two Studies for a Quiet Room"
                track.movement = title
                track.movementNumber = number
                track.movementTotal = 2
            }
            let data = checked(audio)
            let analysis: Analysis
            if let data, existing?.fingerprintVersion == MasterFingerprint.currentSchemaVersion,
               let bytes = checked(sidecar), let saved = try? decoder.decode(Analysis.self, from: bytes),
               saved.fingerprint.schemaVersion == MasterFingerprint.currentSchemaVersion,
               saved.envelope.spectralBins != nil, saved.comparison.peaks.count == 512 {
                analysis = saved
                track.fileSize = Int64(data.count)
            } else {
                var wav = render(score: score, frames: frames, start: start, remastered: album == 1,
                                 chamber: chamber, last: index == 3 || index == 6)
                // Measure quantized stereo PCM, then tag without modifying any sample.
                let pcm = wav.dropFirst(44).withUnsafeBytes { bytes in
                    bytes.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
                }
                let fp = MasterFingerprintAnalyzer.analyzePCM(interleaved: pcm, sampleRate: Double(sampleRate), channels: 2)
                appendTags(to: &wav, track: track, art: artwork[artHash]!, fingerprint: fp)
                try save(audio, wav)
                track.fileSize = Int64(wav.count)
                let analyzer = WaveformAnalyzer()
                let envelope = try await analyzer.analyzeSpectral(for: track)
                let comparison = try await analyzer.analyzeSpectral(for: track, bins: 512)
                analysis = Analysis(fingerprint: fp, envelope: envelope, comparison: comparison)
                try save(sidecar, encoder.encode(analysis))
            }
            let fp = analysis.fingerprint
            track.contentSHA256 = hashes[audio]
            track.dynamicRangeDR = Int(fp.dynamicRangeDR.rounded())
            track.replayGainTrackDb = -18 - fp.integratedLUFS
            track.replayGainTrackPeak = pow(10, fp.samplePeakDBFS / 20)
            track.peakToLoudnessRatio = fp.peakToLoudnessRatioDB
            track.waveformPeaks = analysis.envelope.legacyPeaks ?? analysis.envelope.peaks
            fingerprints[track.id] = fp
            envelopes[track.id] = analysis.envelope
            comparisons[track.id] = analysis.comparison
            tracks.append(track)
            catalogue.append(ListeningFlightEntry(key: key, trackID: track.id, albumID: id(101 + album),
                catalogueNumber: catalogueNumber, audioPath: audio, artworkPath: cover, lyricsPath: lrc, analysisPath: sidecar,
                frames: frames, sampleRate: sampleRate, channels: 2, albumStartFrame: start, musicalKey: score.key,
                bpm: score.bpm, provenance: "Tagged", sha256: hashes[audio]!, artworkHash: artHash))
        }
        let points = albums.compactMap { album -> MasteringAtlasAlbumPoint? in
            let rows = tracks.filter { $0.album == album }
            guard let first = rows.first,
                  let dr = MasteringAtlasBuilder.median(rows.compactMap { $0.dynamicRangeDR.map(Double.init) }) else { return nil }
            return MasteringAtlasAlbumPoint(albumKey: AlbumGrouper.canonicalAlbumKey(for: first), title: album,
                artist: first.primaryArtist, year: 2026, medianDR: dr,
                medianLUFS: MasteringAtlasBuilder.median(rows.compactMap { fingerprints[$0.id]?.integratedLUFS }),
                trackCount: rows.count)
        }
        let atlas = MasteringAtlasBuilder.build(points: points, totalAlbumCount: 3, missingTrackCount: 0)
        let a = tracks[0].id, b = tracks[4].id
        let alignment = EditionAligner.align(fingerprintA: fingerprints[a]!, fingerprintB: fingerprints[b]!, maxLagSeconds: 2.0)
        let diff = EditionDiff.compute(editionA: fingerprints[a]!, editionB: fingerprints[b]!, alignment: alignment)
        let catalogueData = try encoder.encode(catalogue)
        if checked("catalogue.json") != catalogueData { try save("catalogue.json", catalogueData) }
        let alignmentData = try encoder.encode(alignment)
        if checked("alignment.json") != alignmentData { try save("alignment.json", alignmentData) }
        if existing?.digests != hashes || existing?.revision != revision || existing?.fingerprintVersion != MasterFingerprint.currentSchemaVersion {
            try encoder.encode(Manifest(revision: revision, fingerprintVersion: MasterFingerprint.currentSchemaVersion, digests: hashes))
                .write(to: manifestURL, options: .atomic)
        }
        return ListeningFlight(revision: revision, tracks: tracks, pair: (a, b), fingerprints: fingerprints,
            envelopes: envelopes, comparisonEnvelopes: comparisons, atlas: atlas, artwork: artwork,
            catalogue: catalogue, digests: hashes, alignment: alignment, diff: diff, directory: dir)
    }

    // A RIFF ID3v2.4 chunk keeps the sample self-describing when copied out of the preview.
    private static func appendTags(to wav: inout Data, track: Track, art: Data, fingerprint: MasterFingerprint) {
        func synchsafe(_ n: Int) -> [UInt8] { [21, 14, 7, 0].map { UInt8((n >> $0) & 127) } }
        var frames = Data()
        func frame(_ name: String, _ data: Data) {
            frames.append(contentsOf: name.utf8)
            frames.append(contentsOf: synchsafe(data.count))
            frames.append(contentsOf: [0, 0])
            frames.append(data)
        }
        func tag(_ key: String, _ value: String) { frame(key, Data([3]) + Data(value.utf8)) }
        tag("TIT2", track.title)
        tag("TALB", track.album)
        tag("TPE1", track.primaryArtist)
        tag("TPE2", track.primaryArtist)
        tag("TCOM", track.composers.joined(separator: ", "))
        tag("TDRC", "2026")
        tag("TRCK", "\(track.trackNumber!)/\(track.trackTotal!)")
        tag("TKEY", track.musicalKey!)
        tag("TBPM", String(track.bpm!))
        tag("TCON", track.genres[0])
        tag("TXXX", "CATALOGNUMBER\0" + track.catalogNumber!)
        tag("TXXX", "REPLAYGAIN_TRACK_GAIN\0\(-18 - fingerprint.integratedLUFS) dB")
        tag("TXXX", "REPLAYGAIN_TRACK_PEAK\0\(pow(10, fingerprint.samplePeakDBFS / 20))")
        tag("TXXX", "DYNAMIC RANGE\0\(Int(fingerprint.dynamicRangeDR.rounded()))")
        tag("COMM", "eng\0" + (track.comment ?? ""))
        tag("USLT", "eng\0" + (track.lyricsSyncedLRC ?? ""))
        if let work = track.work {
            tag("TXXX", "WORK\0" + work)
            tag("MVNM", track.title)
            tag("MVIN", "\(track.trackNumber!)/2")
        }
        frame("APIC", Data([3]) + Data("image/png\0".utf8) + Data([3, 0]) + art)
        var tagData = Data([73, 68, 51, 4, 0, 0] + synchsafe(frames.count))
        tagData.append(frames)
        wav.append(contentsOf: "id3 ".utf8)
        var length = UInt32(tagData.count).littleEndian
        withUnsafeBytes(of: &length) { wav.append(contentsOf: $0) }
        wav.append(tagData)
        if wav.count % 2 != 0 { wav.append(0) }
        var riff = UInt32(wav.count - 8).littleEndian
        withUnsafeBytes(of: &riff) { wav.replaceSubrange(4..<8, with: $0) }
    }

    private struct Score {
        let title: String
        let chords: [[Double]]
        let melody: [Double]
        let lyrics: String
        let key: String
        let bpm: Int
    }
    // The Quiet Harbor score and vector jackets follow the original sample generator.
    private static let scores: [Score] = [
        Score(title: "Morning Light", chords: [
                [146.83, 220.00, 277.18, 329.63], // Dmaj9
                [123.47, 185.00, 220.00, 293.66], // Bm7
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 277.18, 329.63, 369.99]  // A6 (resolves cleanly into Gmaj7/D)
            ],
              melody: [587.33, 659.25, 739.99, 659.25, 587.33, 554.37, 493.88, 554.37],
              lyrics: """
              [00:00.20]First light settles across the still water
              [00:01.70]Warm wooden tones carry through the room
              [00:03.30]Four slow chords open the quiet harbor
              [00:04.80]Hold the note as the next movement begins
              """, key: "10B", bpm: 80),
        Score(title: "Glass Water", chords: [
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 277.18, 329.63, 440.00], // A
                [185.00, 220.00, 277.18, 329.63], // F#m7
                [123.47, 185.00, 220.00, 277.18]  // Bm9
            ],
              melody: [493.88, 587.33, 659.25, 739.99, 659.25, 554.37, 493.88, 440.00],
              lyrics: """
              [00:00.20]No gap between the tide and the shoreline
              [00:01.80]Soft harmonic ripples drift in stereo
              [00:03.40]The water holds a silver line
              [00:04.90]Carrying forward without a single pause
              """, key: "10B", bpm: 80),
        Score(title: "Driftwood Pulse", chords: [
                [164.81, 196.00, 246.94, 369.99], // Em9
                [220.00, 277.18, 329.63, 392.00], // A7
                [146.83, 220.00, 277.18, 369.99], // Dmaj7
                [196.00, 246.94, 293.66, 369.99]  // Gmaj13
            ],
              melody: [659.25, 739.99, 880.00, 739.99, 659.25, 587.33, 554.37, 493.88],
              lyrics: """
              [00:00.20]Steady pulse beneath the afternoon breeze
              [00:01.80]Overtone chimes answer from left to right
              [00:03.50]Clean midrange warmth on speakers or headphones
              [00:04.90]Turning gently toward the evening cadence
              """, key: "10B", bpm: 80),
        Score(title: "Harbor Night", chords: [
                [123.47, 185.00, 220.00, 293.66], // Bm7
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 293.66, 329.63, 440.00], // Asus4
                [146.83, 220.00, 293.66, 369.99]  // Dmaj7
            ],
              melody: [587.33, 554.37, 493.88, 440.00, 493.88, 554.37, 587.33, 587.33],
              lyrics: """
              [00:00.20]Lanterns dim along the harbor wall
              [00:01.80]Low strings rest on a quiet D major chord
              [00:03.40]The final phrase fades back into silence
              [00:04.80]Only the tide returns
              """, key: "10B", bpm: 80),
        Score(title: "I. Andante molto", chords: [
                    [220.00, 261.63, 329.63, 392.00], // Am7
                    [174.61, 220.00, 261.63, 329.63], // Fmaj7
                    [164.81, 207.65, 246.94, 329.63]  // E7
                ],
              melody: [440.00, 523.25, 493.88, 440.00, 392.00, 440.00],
              lyrics: """
              [00:00.20]A lamp wakes in the window
              [00:01.30]I. Andante molto in A minor
              [00:02.40]Warm chamber phrasing with natural dynamic range
              """, key: "8A", bpm: 76),
        Score(title: "II. Allegretto", chords: [
                    [261.63, 329.63, 392.00, 493.88], // Cmaj7
                    [196.00, 246.94, 293.66, 392.00], // G
                    [261.63, 329.63, 392.00, 523.25]  // C
                ],
              melody: [523.25, 587.33, 659.25, 587.33, 523.25, 659.25],
              lyrics: """
              [00:00.20]Two shadows cross the floor
              [00:01.30]Allegretto in C major, relative major cadence
              [00:02.40]The room falls still again
              """, key: "8B", bpm: 80),
    ]
    private struct MasteringProfile {
        let anchorFrequencyHz: Double
        let gainMultiplier: Double
        let softLimitKnee: Double
        let softLimitCeiling: Double
        let harmonicPresenceBoost: Double

        static let natural = MasteringProfile(
            anchorFrequencyHz: 73.5,
            gainMultiplier: 1.0,
            softLimitKnee: 0.95,
            softLimitCeiling: 0.95,
            harmonicPresenceBoost: 0.0
        )

        /// Loudness-war remaster with realistic brickwall limiting and upper-mid presence shelf.
        static let loudRemaster = MasteringProfile(
            anchorFrequencyHz: 73.5,
            gainMultiplier: 2.35, // ~+7.4 dB input drive into limiter
            softLimitKnee: 0.42,
            softLimitCeiling: 0.94,
            harmonicPresenceBoost: 0.18
        )

        static let chamberClassical = MasteringProfile(
            anchorFrequencyHz: 110.0, // A2 chamber pedal
            gainMultiplier: 0.92,
            softLimitKnee: 0.92,
            softLimitCeiling: 0.92,
            harmonicPresenceBoost: 0.04
        )
    }

    private static func render(score: Score, frames frameCount: Int, start globalStartFrame: Int,
                               remastered: Bool, chamber: Bool, last: Bool) -> Data {
        let mastering: MasteringProfile = remastered ? .loudRemaster : chamber ? .chamberClassical : .natural
        let chords = score.chords, melody = score.melody
        let fadeIn = globalStartFrame == 0, fadeOut = last
        let channels = 2
        let bytesPerSample = 2
        let blockAlign = channels * bytesPerSample
        let dataSize = frameCount * blockAlign

        var wav = Data(capacity: 44 + dataSize)
        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            wav.append(Data(bytes: &le, count: 4))
        }
        func appendUInt16LE(_ value: UInt16) {
            var le = value.littleEndian
            wav.append(Data(bytes: &le, count: 2))
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(16)
        appendUInt16LE(1) // PCM
        appendUInt16LE(UInt16(channels))
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(UInt32(sampleRate * blockAlign))
        appendUInt16LE(UInt16(blockAlign))
        appendUInt16LE(16)
        wav.append(contentsOf: "data".utf8)
        appendUInt32LE(UInt32(dataSize))

        let sr = Double(sampleRate)
        let duration = Double(frameCount) / sr
        let chordCount = max(1, chords.count)
        let chordDuration = duration / Double(chordCount)
        let melodyCount = max(1, melody.count)
        let noteDuration = duration / Double(melodyCount)
        let twoPi = 2.0 * Double.pi
        let anchorFreq = mastering.anchorFrequencyHz

        @inline(__always)
        func applyMastering(_ sample: Double) -> Double {
            let driven = sample * mastering.gainMultiplier
            guard mastering.softLimitKnee < mastering.softLimitCeiling else {
                return max(-mastering.softLimitCeiling, min(mastering.softLimitCeiling, driven))
            }
            // Soft-knee mastering limiter that raises RMS loudness while flattening transient peaks
            let boosted = driven * 1.28
            let absVal = abs(boosted)
            if absVal <= mastering.softLimitKnee {
                return boosted
            }
            let headroom = max(0.01, mastering.softLimitCeiling - mastering.softLimitKnee)
            let compressed = mastering.softLimitKnee + headroom * tanh((absVal - mastering.softLimitKnee) / (headroom * 0.65))
            return boosted >= 0 ? compressed : -compressed
        }

        var pcm = [Int16]()
        pcm.reserveCapacity(frameCount * 2)
        for i in 0..<frameCount {
            let localT = Double(i) / sr
            let globalT = Double(globalStartFrame + i) / sr

            var masterEnv = 1.0
            if fadeIn && localT < 0.25 {
                masterEnv *= localT / 0.25
            }
            if fadeOut && (duration - localT) < 0.45 {
                masterEnv *= max(0.0, (duration - localT) / 0.45)
            }

            let chordPos = localT / chordDuration
            let chordIndex = min(chordCount - 1, Int(chordPos))
            let chordLocalT = localT - Double(chordIndex) * chordDuration
            let crossfadeWindow = 0.14

            var padL = 0.0
            var padR = 0.0

            func renderChord(_ freqs: [Double], weight: Double) {
                guard weight > 0 else { return }
                let norm = (0.24 / Double(max(1, freqs.count))) * weight
                for (voiceIdx, freq) in freqs.enumerated() {
                    let detune = (voiceIdx % 2 == 0) ? 1.0012 : 0.9988
                    let pL = twoPi * freq * globalT
                    let pR = twoPi * (freq * detune) * globalT
                    var sL = sin(pL) + 0.22 * sin(2.0 * pL) + 0.06 * sin(3.0 * pL)
                    var sR = sin(pR) + 0.22 * sin(2.0 * pR) + 0.06 * sin(3.0 * pR)
                    if mastering.harmonicPresenceBoost > 0 {
                        sL += mastering.harmonicPresenceBoost * (0.65 * sin(4.0 * pL) + 0.35 * sin(6.0 * pL))
                        sR += mastering.harmonicPresenceBoost * (0.65 * sin(4.0 * pR) + 0.35 * sin(6.0 * pR))
                    }
                    padL += sL * norm
                    padR += sR * norm
                }
            }

            if chordLocalT < crossfadeWindow && chordIndex == 0 && globalStartFrame > 0 {
                let previous = chamber ? scores[4] : scores[globalStartFrame / frameCount - 1]
                let mix = chordLocalT / crossfadeWindow
                renderChord(previous.chords.last!, weight: 1 - mix)
                renderChord(chords[0], weight: mix)
            } else if chordLocalT < crossfadeWindow && chordIndex > 0 {
                let mix = chordLocalT / crossfadeWindow
                renderChord(chords[chordIndex - 1], weight: 1.0 - mix)
                renderChord(chords[chordIndex], weight: mix)
            } else {
                renderChord(chords[chordIndex], weight: 1.0)
            }

            let anchorWave = 0.11 * sin(twoPi * anchorFreq * globalT) + 0.04 * sin(twoPi * (anchorFreq * 2.0) * globalT)
            padL += anchorWave
            padR += anchorWave

            let padDynamics = 0.42
            // Expressive syncopated acoustic-piano onset schedule (non-uniform intervals across the clip)
            // so Original retains lively natural transient dynamic range (~11–13 DR), Remaster compresses
            // peaks audibly under limiting, and EditionAligner locks onto 0.000 s with high peak-to-sidelobe confidence.
            let onsetTimes: [Double] = [0.18, 1.04, 1.52, 2.46, 3.68, 4.19, 5.24]
            let onsetWeights: [Double] = [0.62, 0.34, 0.82, 0.48, 0.94, 0.40, 0.72]
            var percL = 0.0
            var percR = 0.0
            for idx in 0..<onsetTimes.count {
                let dt = localT - onsetTimes[idx]
                if dt >= 0.0 && dt < 0.42 {
                    let f = melody[idx % melodyCount]
                    let env = min(1.0, dt / 0.006) * exp(-dt * 14.5) * onsetWeights[idx]
                    let pan = 0.5 + 0.28 * sin(Double(idx) * 1.1)
                    var tone = sin(twoPi * f * dt)
                        + 0.32 * sin(twoPi * f * 2.0 * dt) * exp(-dt * 12.0)
                        + 0.14 * sin(twoPi * f * 3.0 * dt) * exp(-dt * 18.0)
                    if mastering.harmonicPresenceBoost > 0 {
                        tone += mastering.harmonicPresenceBoost * 0.60 * sin(twoPi * f * 4.0 * dt) * exp(-dt * 8.0)
                    }
                    percL += tone * env * (1.0 - pan * 0.55)
                    percR += tone * env * (0.45 + pan * 0.55)
                }
            }

            let rawL = (padL * padDynamics + percL) * masterEnv
            let rawR = (padR * padDynamics + percR) * masterEnv

            let clampedL = applyMastering(rawL)
            let clampedR = applyMastering(rawR)
            let intL = Int16((clampedL * 32_767.0).rounded()).littleEndian
            let intR = Int16((clampedR * 32_767.0).rounded()).littleEndian
            pcm.append(intL)
            pcm.append(intR)
        }

        pcm.withUnsafeBytes { wav.append(contentsOf: $0) }
        return wav
    }

    private static func sleeve(_ album: Int) throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 4800,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let w: CGFloat = 1200, h: CGFloat = 1200
        switch album {
        case 0:
            let center = CGPoint(x: w * 0.5, y: h * 0.5)

            // Matte deep studio slate surface
            ctx.setFillColor(red: 0.11, green: 0.14, blue: 0.19, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

            let inset = w * 0.08
            ctx.setStrokeColor(red: 0.88, green: 0.86, blue: 0.82, alpha: 0.22)
            ctx.setLineWidth(max(1.5, w * 0.004))
            ctx.stroke(CGRect(x: inset, y: inset, width: w - inset * 2, height: h - inset * 2))

            let ringRadii: [CGFloat] = [0.34, 0.27, 0.20, 0.13]
            for (idx, factor) in ringRadii.enumerated() {
                let r = w * factor
                let alpha: CGFloat = idx == 0 ? 0.55 : (0.35 - CGFloat(idx) * 0.05)
                ctx.setStrokeColor(red: 0.90, green: 0.89, blue: 0.86, alpha: alpha)
                ctx.setLineWidth(idx == 0 ? max(2.0, w * 0.006) : max(1.5, w * 0.0035))
                ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }

            let coreRadius = w * 0.065
            ctx.setFillColor(red: 0.93, green: 0.92, blue: 0.89, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: center.x - coreRadius, y: center.y - coreRadius, width: coreRadius * 2, height: coreRadius * 2))

            let dotRadius = w * 0.022
            let dotAngle = CGFloat.pi * 0.25
            let dotX = center.x + cos(dotAngle) * (w * 0.34)
            let dotY = center.y + sin(dotAngle) * (w * 0.34)
            ctx.setFillColor(red: 0.82, green: 0.31, blue: 0.16, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: dotX - dotRadius, y: dotY - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
        case 1:
            // Warm oxblood archival jacket
            ctx.setFillColor(red: 0.44, green: 0.18, blue: 0.16, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

            // Cream editorial top band
            ctx.setFillColor(red: 0.95, green: 0.92, blue: 0.86, alpha: 1.0)
            ctx.fill(CGRect(x: w * 0.08, y: h * 0.66, width: w * 0.84, height: h * 0.26))

            // Horizontal level bars suggesting a mastered meter scale
            let barCount = 7
            for idx in 0..<barCount {
                let y = h * (0.14 + CGFloat(idx) * 0.068)
                let fillWidth = w * (0.84 - CGFloat(idx) * 0.06)
                ctx.setFillColor(red: 0.95, green: 0.92, blue: 0.86, alpha: idx == 0 ? 0.92 : 0.42)
                ctx.fill(CGRect(x: w * 0.08, y: y, width: fillWidth, height: h * 0.03))
            }

            // Crisp oxblood accent disc inside cream band
            let r = w * 0.055
            ctx.setFillColor(red: 0.62, green: 0.22, blue: 0.15, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: w * 0.82 - r, y: h * 0.79 - r, width: r * 2, height: r * 2))
        default:
            // Archival cream paper ground
            ctx.setFillColor(red: 0.94, green: 0.92, blue: 0.87, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

            // Deep celadon-spruce lower field
            ctx.setFillColor(red: 0.16, green: 0.34, blue: 0.30, alpha: 1.0)
            ctx.fill(CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.56))

            // Five fine stave lines across the spruce panel
            ctx.setStrokeColor(red: 0.94, green: 0.92, blue: 0.87, alpha: 0.45)
            ctx.setLineWidth(max(1.5, w * 0.003))
            for i in 0..<5 {
                let y = h * (0.24 + CGFloat(i) * 0.055)
                ctx.move(to: CGPoint(x: w * 0.14, y: y))
                ctx.addLine(to: CGPoint(x: w * 0.86, y: y))
                ctx.strokePath()
            }

            // Warm ochre geometric motif above the stave
            let r = w * 0.09
            ctx.setFillColor(red: 0.78, green: 0.60, blue: 0.24, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: w * 0.28 - r, y: h * 0.36 - r, width: r * 2, height: r * 2))

            // Top catalogue hairline rule
            ctx.setStrokeColor(red: 0.15, green: 0.16, blue: 0.15, alpha: 0.65)
            ctx.setLineWidth(max(1.5, w * 0.004))
            ctx.move(to: CGPoint(x: w * 0.08, y: h * 0.74))
            ctx.addLine(to: CGPoint(x: w * 0.92, y: h * 0.74))
            ctx.strokePath()
        }
        guard let image = ctx.makeImage(), let png = SpectralIntegrityAnalyzer.pngData(from: image) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return png
    }
}
