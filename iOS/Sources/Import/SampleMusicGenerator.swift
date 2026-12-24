import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Generates SonoKeep's built-in compact lossless sample library:
/// 1. *Quiet Harbor* — 4 gapless D-major movements + `.lrc` + studio cover art
/// 2. *Quiet Harbor (2026 Loud Remaster)* — matched louder, soft-limited edition of Track 1 for instant L1 Edition Compare
/// 3. *Nocturnes & Preludes* — Clara Schumann chamber work with Composer / Work / Movement / Conductor tags & contrasting palette
public struct SampleMusicGenerator: Sendable {
    public struct GeneratedSampleAlbum: Sendable {
        public let albumDirectoryURL: URL
        public let audioFileURLs: [URL]
        public let lyricsFileURLs: [URL]
        public let coverArtworkURL: URL
        public let artworkData: Data
    }

    private struct MovementSpec {
        let trackNumber: Int
        let fileName: String
        let title: String
        let durationSeconds: Double
        /// 2-bar chord progression (frequencies in Hz) + top melodic arpeggio pitches in Hz.
        let chords: [[Double]]
        let melody: [Double]
        let syncedLRC: String
        let replayGainTrackDb: Double
        let fadeIn: Bool
        let fadeOut: Bool
        let musicalKey: String?
        let bpm: Int?
        let work: String?
        let movement: String?
        let movementNumber: Int?
        let movementTotal: Int?
    }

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

        /// +5 dB loudness-war remaster with soft-limiting and subtle upper-mid presence shelf.
        static let loudRemaster = MasteringProfile(
            anchorFrequencyHz: 73.5,
            gainMultiplier: 1.77828, // +5.0 dB
            softLimitKnee: 0.54,
            softLimitCeiling: 0.985,
            harmonicPresenceBoost: 0.14
        )

        static let chamberClassical = MasteringProfile(
            anchorFrequencyHz: 110.0, // A2 chamber pedal
            gainMultiplier: 0.92,
            softLimitKnee: 0.92,
            softLimitCeiling: 0.92,
            harmonicPresenceBoost: 0.04
        )
    }

    public static let albumTitle = "Quiet Harbor"
    public static let albumArtist = "SonoKeep Studio Ensemble"
    public static let remasterAlbumTitle = "Quiet Harbor (2026 Loud Remaster)"
    public static let classicalAlbumTitle = "Nocturnes & Preludes"
    public static let classicalComposer = "Clara Schumann"
    public static let classicalWork = "Three Romances, Op. 22"
    public static let classicalConductor = "Elena Richter"
    public static let classicalEnsemble = "SonoKeep Chamber Players"
    public static let sampleFolderName = "Sample Music"

    public init() {}

    /// Generates all three compact lossless sample albums inside `baseMusicDirectory/Sample Music/`
    /// so tapping "Try Sample Music" immediately showcases Gapless, Edition Compare, Classical Works,
    /// Record Rack, Chromatic Archive, and Harmonic Flow.
    public func generateSampleLibrary(in baseMusicDirectory: URL) throws -> [GeneratedSampleAlbum] {
        let quietHarbor = try generateAlbum(in: baseMusicDirectory)
        let remaster = try generateRemasterAlbum(in: baseMusicDirectory)
        let classical = try generateClassicalAlbum(in: baseMusicDirectory)
        return [quietHarbor, remaster, classical]
    }

    /// Generates the primary lossless sample album (*Quiet Harbor*) inside
    /// `baseMusicDirectory/Sample Music/SonoKeep Studio Ensemble - Quiet Harbor/`.
    public func generateAlbum(in baseMusicDirectory: URL) throws -> GeneratedSampleAlbum {
        let fm = FileManager.default
        let albumDir = baseMusicDirectory
            .appendingPathComponent(Self.sampleFolderName, isDirectory: true)
            .appendingPathComponent("\(Self.albumArtist) - \(Self.albumTitle)", isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let coverPNG = Self.renderCoverArtworkPNG(width: 600, height: 600)
        let coverURL = albumDir.appendingPathComponent("cover.png")
        try coverPNG.write(to: coverURL, options: .atomic)

        let embeddedArt = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: "image/png",
            description: "Quiet Harbor Cover",
            width: 600,
            height: 600,
            data: coverPNG
        )

        let movements = Self.quietHarborMovements
        let sampleRate = 44_100
        let bitDepth = 16
        let channels = 2
        let writer = SafeTagWriter(backupMode: .none)

        var audioURLs: [URL] = []
        var lyricsURLs: [URL] = []
        var globalSampleIndex = 0

        for spec in movements {
            try Task.checkCancellation()
            let audioURL = albumDir.appendingPathComponent(spec.fileName)
            let frameCount = Int(Double(sampleRate) * spec.durationSeconds)
            try Self.writeMusicalGaplessWAV(
                to: audioURL,
                sampleRate: sampleRate,
                frameCount: frameCount,
                globalStartFrame: globalSampleIndex,
                chords: spec.chords,
                melody: spec.melody,
                fadeIn: spec.fadeIn,
                fadeOut: spec.fadeOut,
                mastering: .natural
            )
            globalSampleIndex += frameCount

            let plainLyrics = LyricsManager.stripTimestamps(from: spec.syncedLRC)
            let track = Track(
                filePath: audioURL.path,
                format: .wav,
                tagTypes: [.id3v24, .riffInfo],
                codecName: "WAV PCM",
                sampleRate: sampleRate,
                bitDepth: bitDepth,
                channels: channels,
                bitrateKbps: (sampleRate * bitDepth * channels) / 1000,
                durationSeconds: spec.durationSeconds,
                isLossless: true,
                isHiRes: false,
                replayGainTrackDb: spec.replayGainTrackDb,
                replayGainTrackPeak: 0.78,
                replayGainAlbumDb: -3.4,
                replayGainAlbumPeak: 0.78,
                lyricsPlain: plainLyrics,
                lyricsSyncedLRC: spec.syncedLRC,
                title: spec.title,
                artists: [Self.albumArtist],
                album: Self.albumTitle,
                albumArtists: [Self.albumArtist],
                genres: ["Ambient", "Acoustic"],
                trackNumber: spec.trackNumber,
                trackTotal: movements.count,
                discNumber: 1,
                discTotal: 1,
                year: 2026,
                originalYear: 2026,
                comment: "Lossless gapless sample album included with SonoKeep.",
                catalogNumber: "SK-001",
                recordLabel: "SonoKeep Archive",
                bpm: spec.bpm,
                musicalKey: spec.musicalKey,
                isGapless: true,
                composers: [Self.albumArtist],
                albumType: "album",
                albumReleaseType: .album
            )

            _ = try writer.writeTrack(
                track,
                artworks: [embeddedArt],
                policy: .canWriteTags,
                operationName: "Generate Sample Music"
            )

            let lrcURL = audioURL.deletingPathExtension().appendingPathExtension("lrc")
            try spec.syncedLRC.write(to: lrcURL, atomically: true, encoding: .utf8)

            audioURLs.append(audioURL)
            lyricsURLs.append(lrcURL)
        }

        return GeneratedSampleAlbum(
            albumDirectoryURL: albumDir,
            audioFileURLs: audioURLs,
            lyricsFileURLs: lyricsURLs,
            coverArtworkURL: coverURL,
            artworkData: coverPNG
        )
    }

    /// Generates *Quiet Harbor (2026 Loud Remaster)* — a matched second edition of Track 1 (`Morning Light`)
    /// boosted +5 dB and soft-limited for lower dynamic range so L1 Edition Compare works immediately.
    public func generateRemasterAlbum(in baseMusicDirectory: URL) throws -> GeneratedSampleAlbum {
        let fm = FileManager.default
        let albumDir = baseMusicDirectory
            .appendingPathComponent(Self.sampleFolderName, isDirectory: true)
            .appendingPathComponent("\(Self.albumArtist) - \(Self.remasterAlbumTitle)", isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let coverPNG = Self.renderRemasterCoverArtworkPNG(width: 600, height: 600)
        let coverURL = albumDir.appendingPathComponent("cover.png")
        try coverPNG.write(to: coverURL, options: .atomic)

        let embeddedArt = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: "image/png",
            description: "Quiet Harbor (2026 Loud Remaster) Cover",
            width: 600,
            height: 600,
            data: coverPNG
        )

        let base = Self.quietHarborMovements[0]
        let remasterTitle = "Morning Light (2026 Remaster)"
        let remasterLRC = """
        [ti:Morning Light (2026 Remaster)]
        [ar:SonoKeep Studio Ensemble]
        [al:Quiet Harbor (2026 Loud Remaster)]
        [00:00.20]First light settles across the still water
        [00:01.70]Mastered +5 dB hotter with soft peak limiting
        [00:03.30]Compare loudness and dynamic range side by side
        [00:04.80]Audition level-matched A and B in Edition Compare
        """

        let sampleRate = 44_100
        let bitDepth = 16
        let channels = 2
        let writer = SafeTagWriter(backupMode: .none)

        let audioURL = albumDir.appendingPathComponent("01 Morning Light (2026 Remaster).wav")
        let frameCount = Int(Double(sampleRate) * base.durationSeconds)
        try Self.writeMusicalGaplessWAV(
            to: audioURL,
            sampleRate: sampleRate,
            frameCount: frameCount,
            globalStartFrame: 0,
            chords: base.chords,
            melody: base.melody,
            fadeIn: base.fadeIn,
            fadeOut: base.fadeOut,
            mastering: .loudRemaster
        )

        let track = Track(
            filePath: audioURL.path,
            format: .wav,
            tagTypes: [.id3v24, .riffInfo],
            codecName: "WAV PCM",
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            bitrateKbps: (sampleRate * bitDepth * channels) / 1000,
            durationSeconds: base.durationSeconds,
            isLossless: true,
            isHiRes: false,
            replayGainTrackDb: -8.6,
            replayGainTrackPeak: 0.985,
            replayGainAlbumDb: -8.6,
            replayGainAlbumPeak: 0.985,
            lyricsPlain: LyricsManager.stripTimestamps(from: remasterLRC),
            lyricsSyncedLRC: remasterLRC,
            title: remasterTitle,
            artists: [Self.albumArtist],
            album: Self.remasterAlbumTitle,
            albumArtists: [Self.albumArtist],
            genres: ["Ambient", "Acoustic"],
            trackNumber: 1,
            trackTotal: 1,
            discNumber: 1,
            discTotal: 1,
            year: 2026,
            originalYear: 2026,
            comment: "Matched loud remaster edition for Edition Compare and blind ABX.",
            catalogNumber: "SK-001-RM",
            recordLabel: "SonoKeep Remasters",
            bpm: base.bpm,
            musicalKey: base.musicalKey,
            isGapless: true,
            composers: [Self.albumArtist],
            albumType: "album",
            albumReleaseType: .album
        )

        _ = try writer.writeTrack(
            track,
            artworks: [embeddedArt],
            policy: .canWriteTags,
            operationName: "Generate Sample Remaster"
        )

        let lrcURL = audioURL.deletingPathExtension().appendingPathExtension("lrc")
        try remasterLRC.write(to: lrcURL, atomically: true, encoding: .utf8)

        return GeneratedSampleAlbum(
            albumDirectoryURL: albumDir,
            audioFileURLs: [audioURL],
            lyricsFileURLs: [lrcURL],
            coverArtworkURL: coverURL,
            artworkData: coverPNG
        )
    }

    /// Generates *Nocturnes & Preludes* — a 2-movement classical chamber album carrying full Composer,
    /// Work, Movement, and Conductor metadata plus a contrasting cover palette.
    public func generateClassicalAlbum(in baseMusicDirectory: URL) throws -> GeneratedSampleAlbum {
        let fm = FileManager.default
        let albumDir = baseMusicDirectory
            .appendingPathComponent(Self.sampleFolderName, isDirectory: true)
            .appendingPathComponent("\(Self.classicalComposer) - \(Self.classicalAlbumTitle)", isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let coverPNG = Self.renderClassicalCoverArtworkPNG(width: 600, height: 600)
        let coverURL = albumDir.appendingPathComponent("cover.png")
        try coverPNG.write(to: coverURL, options: .atomic)

        let embeddedArt = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: "image/png",
            description: "Nocturnes & Preludes Cover",
            width: 600,
            height: 600,
            data: coverPNG
        )

        let movements: [MovementSpec] = [
            MovementSpec(
                trackNumber: 1,
                fileName: "01 I. Andante molto.wav",
                title: "I. Andante molto",
                durationSeconds: 3.5,
                chords: [
                    [220.00, 261.63, 329.63, 392.00], // Am7
                    [174.61, 220.00, 261.63, 329.63], // Fmaj7
                    [164.81, 207.65, 246.94, 329.63]  // E7
                ],
                melody: [440.00, 523.25, 493.88, 440.00, 392.00, 440.00],
                syncedLRC: """
                [ti:I. Andante molto]
                [ar:SonoKeep Chamber Players]
                [al:Nocturnes & Preludes]
                [00:00.20]Clara Schumann — Three Romances, Op. 22
                [00:01.30]I. Andante molto in A minor
                [00:02.40]Warm chamber phrasing with natural dynamic range
                """,
                replayGainTrackDb: -2.4,
                fadeIn: true,
                fadeOut: false,
                musicalKey: "8A",
                bpm: 76,
                work: Self.classicalWork,
                movement: "I. Andante molto",
                movementNumber: 1,
                movementTotal: 2
            ),
            MovementSpec(
                trackNumber: 2,
                fileName: "02 II. Allegretto.wav",
                title: "II. Allegretto",
                durationSeconds: 3.5,
                chords: [
                    [261.63, 329.63, 392.00, 493.88], // Cmaj7
                    [196.00, 246.94, 293.66, 392.00], // G
                    [261.63, 329.63, 392.00, 523.25]  // C
                ],
                melody: [523.25, 587.33, 659.25, 587.33, 523.25, 659.25],
                syncedLRC: """
                [ti:II. Allegretto]
                [ar:SonoKeep Chamber Players]
                [al:Nocturnes & Preludes]
                [00:00.20]Three Romances, Op. 22 — Movement II
                [00:01.30]Allegretto in C major, relative major cadence
                [00:02.40]Conducted by Elena Richter · SonoKeep Chamber
                """,
                replayGainTrackDb: -2.6,
                fadeIn: false,
                fadeOut: true,
                musicalKey: "8B",
                bpm: 80,
                work: Self.classicalWork,
                movement: "II. Allegretto",
                movementNumber: 2,
                movementTotal: 2
            )
        ]

        let sampleRate = 44_100
        let bitDepth = 16
        let channels = 2
        let writer = SafeTagWriter(backupMode: .none)

        var audioURLs: [URL] = []
        var lyricsURLs: [URL] = []
        var globalSampleIndex = 0

        for spec in movements {
            try Task.checkCancellation()
            let audioURL = albumDir.appendingPathComponent(spec.fileName)
            let frameCount = Int(Double(sampleRate) * spec.durationSeconds)
            try Self.writeMusicalGaplessWAV(
                to: audioURL,
                sampleRate: sampleRate,
                frameCount: frameCount,
                globalStartFrame: globalSampleIndex,
                chords: spec.chords,
                melody: spec.melody,
                fadeIn: spec.fadeIn,
                fadeOut: spec.fadeOut,
                mastering: .chamberClassical
            )
            globalSampleIndex += frameCount

            let track = Track(
                filePath: audioURL.path,
                format: .wav,
                tagTypes: [.id3v24, .riffInfo],
                codecName: "WAV PCM",
                sampleRate: sampleRate,
                bitDepth: bitDepth,
                channels: channels,
                bitrateKbps: (sampleRate * bitDepth * channels) / 1000,
                durationSeconds: spec.durationSeconds,
                isLossless: true,
                isHiRes: false,
                replayGainTrackDb: spec.replayGainTrackDb,
                replayGainTrackPeak: 0.74,
                replayGainAlbumDb: -2.5,
                replayGainAlbumPeak: 0.74,
                lyricsPlain: LyricsManager.stripTimestamps(from: spec.syncedLRC),
                lyricsSyncedLRC: spec.syncedLRC,
                title: spec.title,
                artists: [Self.classicalEnsemble],
                album: Self.classicalAlbumTitle,
                albumArtists: [Self.classicalComposer],
                genres: ["Classical", "Chamber"],
                trackNumber: spec.trackNumber,
                trackTotal: movements.count,
                discNumber: 1,
                discTotal: 1,
                year: 1853,
                originalYear: 1853,
                comment: "Classical sample recording showcasing Works, Movements, Composer, and Conductor browsing.",
                barcode: "0001234567890",
                catalogNumber: "SK-002",
                recordLabel: "SonoKeep Chamber",
                bpm: spec.bpm,
                musicalKey: spec.musicalKey,
                isGapless: true,
                composers: [Self.classicalComposer],
                work: spec.work,
                movement: spec.movement,
                movementNumber: spec.movementNumber,
                movementTotal: spec.movementTotal,
                conductors: [Self.classicalConductor],
                albumType: "album",
                albumReleaseType: .album
            )

            _ = try writer.writeTrack(
                track,
                artworks: [embeddedArt],
                policy: .canWriteTags,
                operationName: "Generate Classical Sample Music"
            )

            let lrcURL = audioURL.deletingPathExtension().appendingPathExtension("lrc")
            try spec.syncedLRC.write(to: lrcURL, atomically: true, encoding: .utf8)

            audioURLs.append(audioURL)
            lyricsURLs.append(lrcURL)
        }

        return GeneratedSampleAlbum(
            albumDirectoryURL: albumDir,
            audioFileURLs: audioURLs,
            lyricsFileURLs: lyricsURLs,
            coverArtworkURL: coverURL,
            artworkData: coverPNG
        )
    }

    // MARK: - Quiet Harbor Movement Definitions

    private static let quietHarborMovements: [MovementSpec] = [
        MovementSpec(
            trackNumber: 1,
            fileName: "01 Morning Light.wav",
            title: "Morning Light",
            durationSeconds: 6.0,
            chords: [
                [146.83, 220.00, 277.18, 329.63], // Dmaj9
                [123.47, 185.00, 220.00, 293.66], // Bm7
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 277.18, 329.63, 369.99]  // A6 (resolves cleanly into Gmaj7/D)
            ],
            melody: [587.33, 659.25, 739.99, 659.25, 587.33, 554.37, 493.88, 554.37],
            syncedLRC: """
            [ti:Morning Light]
            [ar:SonoKeep Studio Ensemble]
            [al:Quiet Harbor]
            [00:00.20]First light settles across the still water
            [00:01.70]Warm wooden tones carry through the room
            [00:03.30]Four slow chords open the quiet harbor
            [00:04.80]Hold the note as the next movement begins
            """,
            replayGainTrackDb: -3.4,
            fadeIn: true,
            fadeOut: false,
            musicalKey: "10B",
            bpm: 80,
            work: nil,
            movement: nil,
            movementNumber: nil,
            movementTotal: nil
        ),
        MovementSpec(
            trackNumber: 2,
            fileName: "02 Glass Water.wav",
            title: "Glass Water",
            durationSeconds: 6.0,
            chords: [
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 277.18, 329.63, 440.00], // A
                [185.00, 220.00, 277.18, 329.63], // F#m7
                [123.47, 185.00, 220.00, 277.18]  // Bm9
            ],
            melody: [493.88, 587.33, 659.25, 739.99, 659.25, 554.37, 493.88, 440.00],
            syncedLRC: """
            [ti:Glass Water]
            [ar:SonoKeep Studio Ensemble]
            [al:Quiet Harbor]
            [00:00.20]No gap between the tide and the shoreline
            [00:01.80]Soft harmonic ripples drift in stereo
            [00:03.40]Every detail stays intact in lossless PCM
            [00:04.90]Carrying forward without a single pause
            """,
            replayGainTrackDb: -3.2,
            fadeIn: false,
            fadeOut: false,
            musicalKey: "10B",
            bpm: 80,
            work: nil,
            movement: nil,
            movementNumber: nil,
            movementTotal: nil
        ),
        MovementSpec(
            trackNumber: 3,
            fileName: "03 Driftwood Pulse.wav",
            title: "Driftwood Pulse",
            durationSeconds: 6.0,
            chords: [
                [164.81, 196.00, 246.94, 369.99], // Em9
                [220.00, 277.18, 329.63, 392.00], // A7
                [146.83, 220.00, 277.18, 369.99], // Dmaj7
                [196.00, 246.94, 293.66, 369.99]  // Gmaj13
            ],
            melody: [659.25, 739.99, 880.00, 739.99, 659.25, 587.33, 554.37, 493.88],
            syncedLRC: """
            [ti:Driftwood Pulse]
            [ar:SonoKeep Studio Ensemble]
            [al:Quiet Harbor]
            [00:00.20]Steady pulse beneath the afternoon breeze
            [00:01.80]Overtone chimes answer from left to right
            [00:03.50]Clean midrange warmth on speakers or headphones
            [00:04.90]Turning gently toward the evening cadence
            """,
            replayGainTrackDb: -3.5,
            fadeIn: false,
            fadeOut: false,
            musicalKey: "10B",
            bpm: 80,
            work: nil,
            movement: nil,
            movementNumber: nil,
            movementTotal: nil
        ),
        MovementSpec(
            trackNumber: 4,
            fileName: "04 Harbor Night.wav",
            title: "Harbor Night",
            durationSeconds: 6.0,
            chords: [
                [123.47, 185.00, 220.00, 293.66], // Bm7
                [196.00, 246.94, 293.66, 369.99], // Gmaj7
                [220.00, 293.66, 329.63, 440.00], // Asus4
                [146.83, 220.00, 293.66, 369.99]  // Dmaj7
            ],
            melody: [587.33, 554.37, 493.88, 440.00, 493.88, 554.37, 587.33, 587.33],
            syncedLRC: """
            [ti:Harbor Night]
            [ar:SonoKeep Studio Ensemble]
            [al:Quiet Harbor]
            [00:00.20]Lanterns dim along the harbor wall
            [00:01.80]Low strings rest on a quiet D major chord
            [00:03.40]The final phrase fades back into silence
            [00:04.80]Ready for your own music collection
            """,
            replayGainTrackDb: -3.6,
            fadeIn: false,
            fadeOut: true,
            musicalKey: "10B",
            bpm: 80,
            work: nil,
            movement: nil,
            movementNumber: nil,
            movementTotal: nil
        )
    ]

    // MARK: - Musical Lossless PCM Synthesis

    private static func writeMusicalGaplessWAV(
        to url: URL,
        sampleRate: Int,
        frameCount: Int,
        globalStartFrame: Int,
        chords: [[Double]],
        melody: [Double],
        fadeIn: Bool,
        fadeOut: Bool,
        mastering: MasteringProfile
    ) throws {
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

        var pcm = Data(capacity: dataSize)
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

            if chordLocalT < crossfadeWindow && chordIndex > 0 {
                let mix = chordLocalT / crossfadeWindow
                renderChord(chords[chordIndex - 1], weight: 1.0 - mix)
                renderChord(chords[chordIndex], weight: mix)
            } else {
                renderChord(chords[chordIndex], weight: 1.0)
            }

            let anchorWave = 0.11 * sin(twoPi * anchorFreq * globalT) + 0.04 * sin(twoPi * (anchorFreq * 2.0) * globalT)
            padL += anchorWave
            padR += anchorWave

            let noteIdx = min(melodyCount - 1, Int(localT / noteDuration))
            let noteT = localT - Double(noteIdx) * noteDuration
            let noteFreq = melody[noteIdx]
            let attack = min(1.0, noteT / 0.015)
            let decay = exp(-noteT * 4.2)
            let noteEnv = attack * decay * 0.18
            let pan = 0.5 + 0.28 * sin(Double(noteIdx) * 1.1)
            var noteTone = sin(twoPi * noteFreq * noteT) + 0.18 * sin(twoPi * noteFreq * 2.0 * noteT) * exp(-noteT * 7.5)
            if mastering.harmonicPresenceBoost > 0 {
                noteTone += mastering.harmonicPresenceBoost * 0.55 * sin(twoPi * noteFreq * 3.0 * noteT) * exp(-noteT * 5.0)
            }

            let rawL = (padL + noteTone * noteEnv * (1.0 - pan * 0.6)) * masterEnv
            let rawR = (padR + noteTone * noteEnv * (0.4 + pan * 0.6)) * masterEnv

            let clampedL = applyMastering(rawL)
            let clampedR = applyMastering(rawR)
            var intL = Int16((clampedL * 32_767.0).rounded()).littleEndian
            var intR = Int16((clampedR * 32_767.0).rounded()).littleEndian
            pcm.append(Data(bytes: &intL, count: 2))
            pcm.append(Data(bytes: &intR, count: 2))
        }

        wav.append(pcm)
        try wav.write(to: url, options: .atomic)
    }

    // MARK: - Studio Procedural Cover Artwork (PNG)

    public static func renderCoverArtworkPNG(width: Int = 600, height: Int = 600) -> Data {
        renderPNG(width: width, height: height) { ctx, w, h in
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
        }
    }

    /// Contrasting oxblood & warm ivory Swiss sleeve for *Quiet Harbor (2026 Loud Remaster)*.
    public static func renderRemasterCoverArtworkPNG(width: Int = 600, height: Int = 600) -> Data {
        renderPNG(width: width, height: height) { ctx, w, h in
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
        }
    }

    /// Contrasting celadon & warm cream DG/ECM-inspired sleeve for *Nocturnes & Preludes*.
    public static func renderClassicalCoverArtworkPNG(width: Int = 600, height: Int = 600) -> Data {
        renderPNG(width: width, height: height) { ctx, w, h in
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
    }

    private static func renderPNG(
        width: Int,
        height: Int,
        draw: (CGContext, CGFloat, CGFloat) -> Void
    ) -> Data {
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
        draw(ctx, CGFloat(width), CGFloat(height))
        guard let cgImage = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return Data() }
        return out as Data
    }
}
