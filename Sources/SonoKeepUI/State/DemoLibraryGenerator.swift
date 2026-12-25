import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Generates a rich, playable local Demo Library for onboarding and App Review.
/// Includes multi-genre, classical (work/movement/conductor), hi-res, non-Latin Japanese tags,
/// synced LRC lyrics, embedded cover artwork, a CUE sheet album, and intentional minor health
/// issues (missing album artist, low-res cover, numbering gap, and one duplicate pair) so users
/// and reviewers can immediately explore Tag Workbench, Library Health, and Playback.
public struct DemoLibraryGenerator {
    public struct DemoPlayEventSeed: Sendable {
        public var trackID: UUID
        public var playedAt: Date
        public var durationSeconds: Double
        public var completed: Bool

        public init(trackID: UUID, playedAt: Date, durationSeconds: Double, completed: Bool = true) {
            self.trackID = trackID
            self.playedAt = playedAt
            self.durationSeconds = durationSeconds
            self.completed = completed
        }
    }

    public struct DemoGenerationResult: Sendable {
        public var source: LibrarySource
        public var tracks: [Track]
        public var artworks: [String: CachedArtwork]
        public var manualPlaylists: [ManualPlaylist]
        public var smartPlaylists: [SmartPlaylist]
        public var playEvents: [DemoPlayEventSeed]
        public var cueSheetURL: URL?
    }

    public init() {}

    static let playlistDescription = "Curated multi-genre & classical demo showcase"

    static func folder(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("DemoLibrary", isDirectory: true)
    }

    public func generate(in baseDirectory: URL) throws -> DemoGenerationResult {
        let fm = FileManager.default
        let demoRoot = Self.folder(in: baseDirectory)
        try fm.createDirectory(at: demoRoot, withIntermediateDirectories: true)

        let sourceID = UUID()
        let source = LibrarySource(
            id: sourceID,
            name: "Sample Library",
            rootPath: demoRoot.path,
            isExternal: false,
            isNetwork: false,
            isOnline: true,
            managementMode: .nonDestructive,
            watchEnabled: true,
            lastScanDate: Date()
        )

        var tracks: [Track] = []
        var artworks: [String: CachedArtwork] = [:]

        // Helper to generate procedural album cover PNGs via CoreGraphics
        func makeCoverPNG(width: Int, height: Int, topRGB: (CGFloat, CGFloat, CGFloat), bottomRGB: (CGFloat, CGFloat, CGFloat), accentRGB: (CGFloat, CGFloat, CGFloat)) -> Data {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return Data()
            }
            let colors = [
                CGColor(colorSpace: colorSpace, components: [topRGB.0, topRGB.1, topRGB.2, 1.0])!,
                CGColor(colorSpace: colorSpace, components: [bottomRGB.0, bottomRGB.1, bottomRGB.2, 1.0])!
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
            }
            ctx.setFillColor(red: accentRGB.0, green: accentRGB.1, blue: accentRGB.2, alpha: 0.85)
            let radius = CGFloat(min(width, height)) * 0.28
            ctx.fillEllipse(in: CGRect(
                x: CGFloat(width) * 0.5 - radius,
                y: CGFloat(height) * 0.5 - radius,
                width: radius * 2,
                height: radius * 2
            ))
            ctx.setFillColor(red: topRGB.0, green: topRGB.1, blue: topRGB.2, alpha: 0.9)
            let inner = radius * 0.28
            ctx.fillEllipse(in: CGRect(
                x: CGFloat(width) * 0.5 - inner,
                y: CGFloat(height) * 0.5 - inner,
                width: inner * 2,
                height: inner * 2
            ))
            guard let cgImage = ctx.makeImage() else { return Data() }
            let mutableData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
                return Data()
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            CGImageDestinationFinalize(dest)
            return mutableData as Data
        }

        // Helper to synthesize a pleasant, real playable PCM WAV file with harmonics & smooth envelope
        func writeChordWAV(to url: URL, sampleRate: Int, bitDepth: Int, durationSeconds: Double, frequencies: [Double]) throws {
            let channels = 2
            let frameCount = Int(Double(sampleRate) * durationSeconds)
            let bytesPerSample = bitDepth / 8
            let blockAlign = channels * bytesPerSample
            let dataSize = frameCount * blockAlign

            var wav = Data()
            func appendUInt32LE(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
            func appendUInt16LE(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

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
            appendUInt16LE(UInt16(bitDepth))
            wav.append(contentsOf: "data".utf8)
            appendUInt32LE(UInt32(dataSize))

            var pcm = Data(capacity: dataSize)
            let norm = 0.28 / Double(max(1, frequencies.count))
            for i in 0..<frameCount {
                let t = Double(i) / Double(sampleRate)
                let envIn = min(1.0, t / 0.08)
                let envOut = min(1.0, max(0.0, (durationSeconds - t) / 0.15))
                let env = envIn * envOut
                var sampleL = 0.0
                var sampleR = 0.0
                for (idx, f) in frequencies.enumerated() {
                    let phaseL = 2.0 * Double.pi * f * t
                    let phaseR = 2.0 * Double.pi * (f * (idx % 2 == 0 ? 1.0 : 1.0015)) * t
                    sampleL += sin(phaseL) * norm * env
                    sampleR += sin(phaseR) * norm * env
                }
                if bitDepth == 24 {
                    let maxVal = 8_388_607.0
                    let vL = Int32(max(-maxVal, min(maxVal, sampleL * maxVal)))
                    let vR = Int32(max(-maxVal, min(maxVal, sampleR * maxVal)))
                    pcm.append(UInt8(truncatingIfNeeded: vL))
                    pcm.append(UInt8(truncatingIfNeeded: vL >> 8))
                    pcm.append(UInt8(truncatingIfNeeded: vL >> 16))
                    pcm.append(UInt8(truncatingIfNeeded: vR))
                    pcm.append(UInt8(truncatingIfNeeded: vR >> 8))
                    pcm.append(UInt8(truncatingIfNeeded: vR >> 16))
                } else {
                    let maxVal = 32_767.0
                    var vL = Int16(max(-maxVal, min(maxVal, sampleL * maxVal))).littleEndian
                    var vR = Int16(max(-maxVal, min(maxVal, sampleR * maxVal))).littleEndian
                    pcm.append(Data(bytes: &vL, count: 2))
                    pcm.append(Data(bytes: &vR, count: 2))
                }
            }
            wav.append(pcm)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try wav.write(to: url, options: .atomic)
        }

        // Create 4 album covers (one intentionally low-res 280x280 for Library Health demo!)
        let jazzCover = makeCoverPNG(width: 640, height: 640, topRGB: (0.08, 0.16, 0.34), bottomRGB: (0.04, 0.08, 0.18), accentRGB: (0.88, 0.65, 0.25))
        let classicalCover = makeCoverPNG(width: 640, height: 640, topRGB: (0.28, 0.12, 0.14), bottomRGB: (0.12, 0.05, 0.06), accentRGB: (0.92, 0.85, 0.68))
        let electronicCover = makeCoverPNG(width: 640, height: 640, topRGB: (0.05, 0.28, 0.32), bottomRGB: (0.10, 0.06, 0.24), accentRGB: (0.20, 0.90, 0.78))
        let lowResCover = makeCoverPNG(width: 280, height: 280, topRGB: (0.35, 0.25, 0.12), bottomRGB: (0.16, 0.10, 0.05), accentRGB: (0.95, 0.55, 0.20))

        func registerArtwork(_ data: Data, width: Int, height: Int) -> String {
            let hash = ArtworkManager.inspectImage(data)?.sha256 ?? UUID().uuidString
            artworks[hash] = CachedArtwork(hash: hash, mimeType: "image/png", width: width, height: height, data: data)
            return hash
        }

        let jazzHash = registerArtwork(jazzCover, width: 640, height: 640)
        let classicalHash = registerArtwork(classicalCover, width: 640, height: 640)
        let electronicHash = registerArtwork(electronicCover, width: 640, height: 640)
        let lowResHash = registerArtwork(lowResCover, width: 280, height: 280)

        struct TrackSeed {
            var relPath: String
            var sampleRate: Int
            var bitDepth: Int
            var duration: Double
            var freqs: [Double]
            var title: String
            var artists: [String]
            var album: String
            var albumArtists: [String]
            var genres: [String]
            var trackNo: Int?
            var trackTotal: Int?
            var discNo: Int
            var year: Int
            var composer: [String] = []
            var work: String? = nil
            var movement: String? = nil
            var movementNo: Int? = nil
            var conductor: [String] = []
            var orchestra: String? = nil
            var performers: [String] = []
            var rating: Int = 80
            var playCount: Int = 0
            var artHash: String?
            var artData: Data?
            var artW: Int = 0
            var artH: Int = 0
            var lyricsSynced: String? = nil
            var rgTrack: Double = -3.2
            var rgAlbum: Double = -3.0
            var dynamicRangeDR: Int? = 11
            var spectralVerdict: SpectralVerdict = .verifiedLossless
            var spectralCutoffHz: Double? = nil
            var releaseDate: String? = nil
            var albumType: AlbumType = .studio
            var metadataDurationOverride: Double? = nil
            var resumePositionSeconds: Double? = nil
            var custom: [String: [String]] = [:]
        }

        // Compute an "On This Day" release date matching today's month & day (25 years ago)
        let todayComps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let anniversaryYear = max(1959, (todayComps.year ?? 2026) - 25)
        let todayAnniversaryReleaseDate = String(
            format: "%04d-%02d-%02d",
            anniversaryYear,
            todayComps.month ?? 6,
            todayComps.day ?? 15
        )

        let jazzLyrics = """
        [00:00.20]Midnight rain across the avenue
        [00:01.60]Soft brass echoes in the indigo light
        [00:03.10]Notes drift slowly through the quiet room
        """

        let seeds: [TrackSeed] = [
            // Album 1: Hi-Res Jazz (96kHz/24-bit) with synced lyrics, ReplayGain, and On This Day anniversary!
            TrackSeed(
                relPath: "Miles & Coltrane Quartet/1959 - Indigo Sessions/01 Midnight Blue.wav",
                sampleRate: 96000, bitDepth: 24, duration: 4.5, freqs: [261.63, 311.13, 392.00, 466.16],
                title: "Midnight Blue", artists: ["Miles Vance", "Elena Sato"], album: "Indigo Sessions",
                albumArtists: ["Miles Vance Quartet"], genres: ["Jazz", "Cool Jazz"],
                trackNo: 1, trackTotal: 3, discNo: 1, year: anniversaryYear, rating: 100, playCount: 18,
                artHash: jazzHash, artData: jazzCover, artW: 640, artH: 640,
                lyricsSynced: jazzLyrics, rgTrack: -4.1, rgAlbum: -3.8,
                dynamicRangeDR: 13, spectralVerdict: .verifiedHiRes, spectralCutoffHz: 44_200,
                releaseDate: todayAnniversaryReleaseDate, albumType: .studio,
                custom: ["Mastering": ["Analog Tape Transfer"], "Mood": ["Late Night"]]
            ),
            TrackSeed(
                relPath: "Miles & Coltrane Quartet/1959 - Indigo Sessions/02 Velvet Brass.wav",
                sampleRate: 96000, bitDepth: 24, duration: 4.0, freqs: [293.66, 349.23, 440.00, 523.25],
                title: "Velvet Brass", artists: ["Miles Vance Quartet"], album: "Indigo Sessions",
                albumArtists: ["Miles Vance Quartet"], genres: ["Jazz", "Hard Bop"],
                trackNo: 2, trackTotal: 3, discNo: 1, year: anniversaryYear, rating: 80, playCount: 11,
                artHash: jazzHash, artData: jazzCover, artW: 640, artH: 640,
                rgTrack: -3.6, rgAlbum: -3.8,
                dynamicRangeDR: 12, spectralVerdict: .verifiedHiRes, spectralCutoffHz: 42_800,
                releaseDate: todayAnniversaryReleaseDate, albumType: .studio,
                custom: ["Mood": ["Warm"]]
            ),
            TrackSeed(
                relPath: "Miles & Coltrane Quartet/1959 - Indigo Sessions/03 After Hours Reprise.wav",
                sampleRate: 96000, bitDepth: 24, duration: 4.0, freqs: [220.00, 261.63, 329.63, 392.00],
                title: "After Hours Reprise (Extended Suite)", artists: ["Miles Vance Quartet"], album: "Indigo Sessions",
                albumArtists: ["Miles Vance Quartet"], genres: ["Jazz"],
                trackNo: 3, trackTotal: 3, discNo: 1, year: anniversaryYear, rating: 90, playCount: 7,
                artHash: jazzHash, artData: jazzCover, artW: 640, artH: 640,
                rgTrack: -3.7, rgAlbum: -3.8,
                dynamicRangeDR: 14, spectralVerdict: .verifiedHiRes, spectralCutoffHz: 43_500,
                releaseDate: todayAnniversaryReleaseDate, albumType: .studio,
                metadataDurationOverride: 1_120.0, // 18:40 long track for Resume Playback showcase
                resumePositionSeconds: 435.0
            ),

            // Album 2: Classical Work/Movement/Conductor showcase (includes 1 upsampled 44.1->48k example)
            TrackSeed(
                relPath: "Classical/Beethoven - Symphony No. 9/01 Allegro ma non troppo.wav",
                sampleRate: 48000, bitDepth: 24, duration: 4.2, freqs: [293.66, 440.00, 587.33],
                title: "Symphony No. 9 in D Minor, Op. 125: I. Allegro ma non troppo",
                artists: ["Berlin Studio Philharmonic", "Clara Hoffmann"],
                album: "Beethoven: Symphony No. 9 (Live)",
                albumArtists: ["Berlin Studio Philharmonic"],
                genres: ["Classical", "Symphony"],
                trackNo: 1, trackTotal: 3, discNo: 1, year: 1984,
                composer: ["Ludwig van Beethoven"], work: "Symphony No. 9 in D Minor, Op. 125",
                movement: "I. Allegro ma non troppo, un poco maestoso", movementNo: 1,
                conductor: ["Clara Hoffmann"], orchestra: "Berlin Studio Philharmonic",
                performers: ["Berlin Studio Philharmonic"], rating: 100, playCount: 14,
                artHash: classicalHash, artData: classicalCover, artW: 640, artH: 640,
                rgTrack: -1.8, rgAlbum: -2.1,
                dynamicRangeDR: 14, spectralVerdict: .upsampled44to48, spectralCutoffHz: 21_900,
                albumType: .live
            ),
            TrackSeed(
                relPath: "Classical/Beethoven - Symphony No. 9/02 Molto vivace.wav",
                sampleRate: 48000, bitDepth: 24, duration: 3.8, freqs: [329.63, 440.00, 659.25],
                title: "Symphony No. 9 in D Minor, Op. 125: II. Molto vivace",
                artists: ["Berlin Studio Philharmonic", "Clara Hoffmann"],
                album: "Beethoven: Symphony No. 9 (Live)",
                albumArtists: ["Berlin Studio Philharmonic"],
                genres: ["Classical", "Symphony"],
                trackNo: 2, trackTotal: 3, discNo: 1, year: 1984,
                composer: ["Ludwig van Beethoven"], work: "Symphony No. 9 in D Minor, Op. 125",
                movement: "II. Molto vivace", movementNo: 2,
                conductor: ["Clara Hoffmann"], orchestra: "Berlin Studio Philharmonic",
                performers: ["Berlin Studio Philharmonic"], rating: 80, playCount: 9,
                artHash: classicalHash, artData: classicalCover, artW: 640, artH: 640,
                rgTrack: -2.4, rgAlbum: -2.1,
                dynamicRangeDR: 13, spectralVerdict: .verifiedLossless, spectralCutoffHz: 23_600,
                albumType: .live
            ),
            TrackSeed(
                relPath: "Classical/Beethoven - Symphony No. 9/03 Adagio molto.wav",
                sampleRate: 48000, bitDepth: 24, duration: 4.0, freqs: [233.08, 293.66, 349.23, 466.16],
                title: "Symphony No. 9 in D Minor, Op. 125: III. Adagio molto e cantabile",
                artists: ["Berlin Studio Philharmonic", "Clara Hoffmann"],
                album: "Beethoven: Symphony No. 9 (Live)",
                albumArtists: ["Berlin Studio Philharmonic"],
                genres: ["Classical", "Symphony"],
                trackNo: 3, trackTotal: 3, discNo: 1, year: 1984,
                composer: ["Ludwig van Beethoven"], work: "Symphony No. 9 in D Minor, Op. 125",
                movement: "III. Adagio molto e cantabile", movementNo: 3,
                conductor: ["Clara Hoffmann"], orchestra: "Berlin Studio Philharmonic",
                performers: ["Berlin Studio Philharmonic"], rating: 100, playCount: 6,
                artHash: classicalHash, artData: classicalCover, artW: 640, artH: 640,
                rgTrack: -1.9, rgAlbum: -2.1,
                dynamicRangeDR: 14, spectralVerdict: .verifiedLossless, spectralCutoffHz: 23_400,
                albumType: .live
            ),

            // Album 3: Electronic EP + Non-Latin Japanese metadata (sorting & Unicode test!)
            TrackSeed(
                relPath: "Electronic/Haruka Tanaka - Neon Horizon/01 夜明けのパルス.wav",
                sampleRate: 44100, bitDepth: 16, duration: 3.6, freqs: [246.94, 329.63, 369.99, 493.88],
                title: "夜明けのパルス (Dawn Pulse)", artists: ["田中はるか (Haruka Tanaka)"],
                album: "Neon Horizon EP", albumArtists: ["田中はるか (Haruka Tanaka)"],
                genres: ["Electronic", "Ambient", "Electronica"],
                trackNo: 1, trackTotal: 2, discNo: 1, year: 2023, rating: 80, playCount: 0,
                artHash: electronicHash, artData: electronicCover, artW: 640, artH: 640,
                rgTrack: -6.2, rgAlbum: -6.0,
                dynamicRangeDR: 8, spectralVerdict: .verifiedLossless, spectralCutoffHz: 21_700,
                albumType: .ep
            ),
            TrackSeed(
                relPath: "Electronic/Haruka Tanaka - Neon Horizon/02 Glass Skyline.wav",
                sampleRate: 44100, bitDepth: 16, duration: 3.6, freqs: [261.63, 329.63, 392.00, 523.25],
                title: "Glass Skyline", artists: ["田中はるか (Haruka Tanaka)"],
                album: "Neon Horizon EP", albumArtists: ["田中はるか (Haruka Tanaka)"],
                genres: ["Electronic", "Synthwave"],
                trackNo: 2, trackTotal: 2, discNo: 1, year: 2023, rating: 60, playCount: 0,
                artHash: electronicHash, artData: electronicCover, artW: 640, artH: 640,
                rgTrack: -5.8, rgAlbum: -6.0,
                dynamicRangeDR: 6, spectralVerdict: .verifiedLossless, spectralCutoffHz: 21_600,
                albumType: .ep
            ),

            // Album 4: Intentional Health Demo (missing albumArtist, low-res artwork, numbering gap 1 -> 3!)
            TrackSeed(
                relPath: "Indie Archive/Sunlit Cassette/01 amber road.wav",
                sampleRate: 44100, bitDepth: 16, duration: 3.2, freqs: [196.00, 246.94, 293.66, 392.00],
                title: "amber road", artists: ["The Lanterns"],
                album: "Sunlit Cassette", albumArtists: [],
                genres: ["indie rock", "folk / indie"],
                trackNo: 1, trackTotal: 3, discNo: 1, year: 2012, rating: 60, playCount: 2,
                artHash: lowResHash, artData: lowResCover, artW: 280, artH: 280,
                rgTrack: -4.8, rgAlbum: -4.8
            ),
            TrackSeed(
                relPath: "Indie Archive/Sunlit Cassette/03 paper kites.wav",
                sampleRate: 44100, bitDepth: 16, duration: 3.2, freqs: [220.00, 277.18, 329.63, 440.00],
                title: "paper kites", artists: ["The Lanterns"],
                album: "Sunlit Cassette", albumArtists: [],
                genres: ["Indie Rock"],
                trackNo: 3, trackTotal: 3, discNo: 1, year: 2012, rating: 80, playCount: 0,
                artHash: nil, artData: nil, artW: 0, artH: 0,
                rgTrack: -4.5, rgAlbum: -4.8
            )
        ]

        let writer = SafeTagWriter(backupRawFiles: false)
        for seed in seeds {
            let fileURL = demoRoot.appendingPathComponent(seed.relPath)
            try writeChordWAV(
                to: fileURL,
                sampleRate: seed.sampleRate,
                bitDepth: seed.bitDepth,
                durationSeconds: seed.duration,
                frequencies: seed.freqs
            )
            let fileSize = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let hash = try? MetadataIO.computeFileSHA256(at: fileURL)

            var track = Track(
                sourceID: sourceID,
                filePath: fileURL.path,
                relativePath: seed.relPath,
                isOffline: false,
                fileSize: fileSize,
                fileHash: hash,
                dateAdded: Date().addingTimeInterval(Double(-tracks.count * 86400)),
                format: .wav,
                tagTypes: [.id3v24],
                codecName: "PCM",
                sampleRate: seed.sampleRate,
                bitDepth: seed.bitDepth,
                channels: 2,
                bitrateKbps: (seed.sampleRate * seed.bitDepth * 2) / 1000,
                durationSeconds: seed.metadataDurationOverride ?? seed.duration,
                isLossless: true,
                isHiRes: seed.sampleRate > 48000 || seed.bitDepth > 16,
                replayGainTrackDb: seed.rgTrack,
                replayGainTrackPeak: 0.72,
                replayGainAlbumDb: seed.rgAlbum,
                replayGainAlbumPeak: 0.78,
                dynamicRangeDR: seed.dynamicRangeDR,
                artworkHash: seed.artHash,
                artworkWidth: seed.artW,
                artworkHeight: seed.artH,
                hasFrontCover: seed.artHash != nil,
                lyricsSyncedLRC: seed.lyricsSynced,
                title: seed.title,
                artists: seed.artists,
                album: seed.album,
                albumArtists: seed.albumArtists,
                genres: seed.genres,
                trackNumber: seed.trackNo,
                trackTotal: seed.trackTotal,
                discNumber: seed.discNo,
                discTotal: 1,
                year: seed.year,
                releaseDate: seed.releaseDate,
                composers: seed.composer,
                work: seed.work,
                movement: seed.movement,
                movementNumber: seed.movementNo,
                conductors: seed.conductor,
                performers: seed.performers,
                orchestra: seed.orchestra,
                customFields: seed.custom,
                rating: seed.rating,
                playCount: seed.playCount,
                lastPlayed: seed.playCount > 0 ? Date().addingTimeInterval(Double(-seed.playCount * 172800)) : nil,
                isLoved: seed.rating >= 90,
                spectralVerdict: seed.spectralVerdict.rawValue,
                effectiveCutoffHz: seed.spectralCutoffHz,
                resumePositionSeconds: seed.resumePositionSeconds,
                albumType: seed.albumType.rawValue
            )
            // Embed real ID3v2.4 tags + artwork into the WAV file!
            let embeddedArts: [EmbeddedArtwork]? = seed.artData.map {
                [EmbeddedArtwork(kind: .frontCover, mimeType: "image/png", width: seed.artW, height: seed.artH, data: $0)]
            }
            _ = try? writer.writeTrack(track, artworks: embeddedArts, policy: .canWriteTags, operationName: "Demo Init")
            if let freshHash = try? MetadataIO.computeFileSHA256(at: fileURL) {
                track.fileHash = freshHash
            }
            tracks.append(track)
        }

        // Also create a sample CUE sheet album file so users can test CUE playback & splitting!
        let cueDir = demoRoot.appendingPathComponent("Live Recording (CUE)", isDirectory: true)
        let cueAudioURL = cueDir.appendingPathComponent("Acoustic Live Set.wav")
        try writeChordWAV(to: cueAudioURL, sampleRate: 44100, bitDepth: 16, durationSeconds: 6.0, frequencies: [261.63, 329.63, 392.00])
        let cueSheet = CueSheet(
            sheetPath: cueDir.appendingPathComponent("Acoustic Live Set.cue").path,
            audioFileName: "Acoustic Live Set.wav",
            audioFileType: "WAVE",
            albumTitle: "Acoustic Live Set (CUE)",
            albumPerformer: "Studio Trio",
            genre: "Acoustic",
            date: "2024",
            tracks: [
                CueTrack(number: 1, title: "Opening Sketch (Live)", performer: "Studio Trio", index01Seconds: 0.0, durationSeconds: 3.0),
                CueTrack(number: 2, title: "Encore Improvisation (Live)", performer: "Studio Trio", index01Seconds: 3.0, durationSeconds: 3.0)
            ]
        )
        let cueURL = cueDir.appendingPathComponent("Acoustic Live Set.cue")
        try CueSheetEngine.serialize(cueSheet).write(to: cueURL, atomically: true, encoding: .utf8)
        if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(cueSheet, audioURL: cueAudioURL, sourceID: sourceID) {
            tracks.append(contentsOf: cueTracks)
        }

        // Built-in Demo Playlists
        let favoritesPlaylist = ManualPlaylist(
            name: "Demo Highlights",
            trackIDs: Array(tracks.prefix(4).map(\.id)),
            description: Self.playlistDescription
        )

        let hiResSmart = SmartPlaylist(
            name: "Hi-Res Masters",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .isHiRes, op: .isTrue))
            ]),
            sortBy: .sampleRate,
            sortAscending: false
        )

        let unplayedSmart = SmartPlaylist(
            name: "Unplayed Discoveries",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playCount, op: .equals, value: "0")),
                .predicate(SmartRulePredicate(field: .isOffline, op: .isFalse))
            ]),
            sortBy: .dateAdded,
            sortAscending: false
        )

        let classicalSmart = SmartPlaylist(
            name: "Classical Works",
            rootGroup: SmartRuleGroup(matchMode: .any, children: [
                .predicate(SmartRulePredicate(field: .genre, op: .contains, value: "Classical")),
                .predicate(SmartRulePredicate(field: .work, op: .isNotEmpty))
            ]),
            sortBy: .album,
            sortAscending: true,
            wholeAlbumsMode: true
        )

        // Seed realistic play_events spanning >12 hours in the current year so Year in Review & Insights render immediately
        var playEvents: [DemoPlayEventSeed] = []
        let calendar = Calendar.current
        let now = Date()
        let currentYear = calendar.component(.year, from: now)
        let currentMonth = max(1, calendar.component(.month, from: now))
        let seedTracks = Array(tracks.prefix(8))
        if !seedTracks.isEmpty {
            // 180 events x ~270s average = ~13.5 hours distributed across months & evening peak hours
            for i in 0..<180 {
                let track = seedTracks[i % seedTracks.count]
                let month = (i % currentMonth) + 1
                let day = ((i * 7) % 26) + 1
                let hour = (i % 3 == 0) ? 21 : ((i % 3 == 1) ? 22 : 14)
                var dc = DateComponents()
                dc.year = currentYear
                dc.month = month
                dc.day = day
                dc.hour = hour
                dc.minute = (i * 11) % 60
                let eventDate = calendar.date(from: dc) ?? now.addingTimeInterval(Double(-i * 3600))
                let durationSec = max(240.0, min(600.0, Double(240 + (i % 5) * 35)))
                playEvents.append(DemoPlayEventSeed(
                    trackID: track.id,
                    playedAt: eventDate,
                    durationSeconds: durationSec,
                    completed: true
                ))
            }
        }

        return DemoGenerationResult(
            source: source,
            tracks: tracks,
            artworks: artworks,
            manualPlaylists: [favoritesPlaylist],
            smartPlaylists: [hiResSmart, unplayedSmart, classicalSmart],
            playEvents: playEvents,
            cueSheetURL: cueURL
        )
    }
}
