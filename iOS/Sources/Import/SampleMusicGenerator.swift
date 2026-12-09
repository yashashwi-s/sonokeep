import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Generates a compact, genuine musical 4-track lossless sample album with phase-continuous gapless harmony,
/// procedural embedded studio cover artwork, full ID3v2.4 metadata, and synced `.lrc` lyrics files.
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
    }

    public static let albumTitle = "Quiet Harbor"
    public static let albumArtist = "SonoKeep Studio Ensemble"
    public static let sampleFolderName = "Sample Music"

    public init() {}

    /// Generates the lossless sample album inside `baseMusicDirectory/Sample Music/SonoKeep Studio Ensemble - Quiet Harbor/`.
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

        // Four continuous movements in D major / B minor with shared voice-leading across track boundaries.
        // Every internal boundary ends and starts on a matching harmonic anchor at zero phase for gapless playback.
        let movements: [MovementSpec] = [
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
                fadeOut: false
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
                fadeOut: false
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
                    [196.00, 246.94, 329.63, 369.99]  // Gmaj13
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
                fadeOut: false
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
                fadeOut: true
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
                fadeOut: spec.fadeOut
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
                comment: "Lossless gapless sample album included with SonoKeep.",
                isGapless: true,
                composers: ["SonoKeep Studio Ensemble"],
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

    // MARK: - Musical Lossless PCM Synthesis

    private static func writeMusicalGaplessWAV(
        to url: URL,
        sampleRate: Int,
        frameCount: Int,
        globalStartFrame: Int,
        chords: [[Double]],
        melody: [Double],
        fadeIn: Bool,
        fadeOut: Bool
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

        // Continuous bass anchor across all 4 movements (D2 = 73.416 Hz, exact integer cycles per 6.0s if rounded slightly to 73.5 Hz)
        let anchorFreq = 73.5

        var pcm = Data(capacity: dataSize)
        for i in 0..<frameCount {
            let localT = Double(i) / sr
            let globalT = Double(globalStartFrame + i) / sr

            // Only apply outer fades on Track 1 intro and Track 4 outro; internal boundaries stay gapless.
            var masterEnv = 1.0
            if fadeIn && localT < 0.25 {
                masterEnv *= localT / 0.25
            }
            if fadeOut && (duration - localT) < 0.45 {
                masterEnv *= max(0.0, (duration - localT) / 0.45)
            }

            // Smooth crossfade between chords inside the movement so transitions stay lush and click-free.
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
                    // Electric-piano-like warm additive harmonic blend
                    let sL = sin(pL) + 0.22 * sin(2.0 * pL) + 0.06 * sin(3.0 * pL)
                    let sR = sin(pR) + 0.22 * sin(2.0 * pR) + 0.06 * sin(3.0 * pR)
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

            // Continuous phase-locked sub-harmonic bed across movement boundaries
            let anchorWave = 0.11 * sin(twoPi * anchorFreq * globalT) + 0.04 * sin(twoPi * (anchorFreq * 2.0) * globalT)
            padL += anchorWave
            padR += anchorWave

            // Gentle plucked bell/Rhodes melodic arpeggio
            let noteIdx = min(melodyCount - 1, Int(localT / noteDuration))
            let noteT = localT - Double(noteIdx) * noteDuration
            let noteFreq = melody[noteIdx]
            let attack = min(1.0, noteT / 0.015)
            let decay = exp(-noteT * 4.2)
            let noteEnv = attack * decay * 0.18
            let pan = 0.5 + 0.28 * sin(Double(noteIdx) * 1.1)
            let noteTone = sin(twoPi * noteFreq * noteT) + 0.18 * sin(twoPi * noteFreq * 2.0 * noteT) * exp(-noteT * 7.5)

            let outL = (padL + noteTone * noteEnv * (1.0 - pan * 0.6)) * masterEnv
            let outR = (padR + noteTone * noteEnv * (0.4 + pan * 0.6)) * masterEnv

            let clampedL = max(-0.95, min(0.95, outL))
            let clampedR = max(-0.95, min(0.95, outR))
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

        let w = CGFloat(width)
        let h = CGFloat(height)
        let center = CGPoint(x: w * 0.5, y: h * 0.5)

        // Matte deep studio slate surface
        ctx.setFillColor(red: 0.11, green: 0.14, blue: 0.19, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Subtle warm paper-colored frame band
        let inset = w * 0.08
        ctx.setStrokeColor(red: 0.88, green: 0.86, blue: 0.82, alpha: 0.22)
        ctx.setLineWidth(max(1.5, w * 0.004))
        ctx.stroke(CGRect(x: inset, y: inset, width: w - inset * 2, height: h - inset * 2))

        // Minimalist concentric acoustic rings inspired by Braun hi-fi dials
        let ringRadii: [CGFloat] = [0.34, 0.27, 0.20, 0.13]
        for (idx, factor) in ringRadii.enumerated() {
            let r = w * factor
            let alpha: CGFloat = idx == 0 ? 0.55 : (0.35 - CGFloat(idx) * 0.05)
            ctx.setStrokeColor(red: 0.90, green: 0.89, blue: 0.86, alpha: alpha)
            ctx.setLineWidth(idx == 0 ? max(2.0, w * 0.006) : max(1.5, w * 0.0035))
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }

        // Precision center disc
        let coreRadius = w * 0.065
        ctx.setFillColor(red: 0.93, green: 0.92, blue: 0.89, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(
            x: center.x - coreRadius,
            y: center.y - coreRadius,
            width: coreRadius * 2,
            height: coreRadius * 2
        ))

        // Vermilion studio accent dot on the outer ring
        let dotRadius = w * 0.022
        let dotAngle = CGFloat.pi * 0.25
        let dotX = center.x + cos(dotAngle) * (w * 0.34)
        let dotY = center.y + sin(dotAngle) * (w * 0.34)
        ctx.setFillColor(red: 0.82, green: 0.31, blue: 0.16, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(
            x: dotX - dotRadius,
            y: dotY - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        ))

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
