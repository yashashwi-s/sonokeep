import Foundation
import SonoKeepCore

/// AAC without an MP4 around it (ADTS), as recorders of radio streams and some converters write it. Its tags, if it has
/// any, are those of an MP3. They can be read here, but not written.
enum RawAACReader {
    private static let sampleRates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350]

    private struct Frame {
        let length: Int
        let samples: Int
        let sampleRate: Int
        let channels: Int
    }

    private static func frame(_ bytes: UnsafeRawBufferPointer, at offset: Int, end: Int) -> Frame? {
        guard offset + 7 <= end, bytes[offset] == 0xFF, bytes[offset + 1] & 0xF6 == 0xF0 else { return nil }
        let rate = Int(bytes[offset + 2] >> 2 & 0x0F)
        let length = Int(bytes[offset + 3] & 0x03) << 11 | Int(bytes[offset + 4]) << 3 | Int(bytes[offset + 5] >> 5)
        guard rate < sampleRates.count, length >= 7, offset + length <= end else { return nil }
        let channels = Int(bytes[offset + 2] & 0x01) << 2 | Int(bytes[offset + 3] >> 6)
        return Frame(
            length: length, samples: 1_024 * (Int(bytes[offset + 6] & 0x03) + 1), sampleRate: sampleRates[rate],
            channels: channels == 7 ? 8 : channels == 0 ? 2 : channels
        )
    }

    /// Nil when the file does not begin with frames of raw AAC, behind its tags.
    static func read(data: Data, url: URL, sourceID: UUID?) throws -> (track: Track, artworks: [EmbeddedArtwork])? {
        let data = data.startIndex == 0 ? data : Data(data)
        let (start, end) = ID3TagCodec.locateMP3TagRegions(in: data)
        var first: Frame?
        var frames = 0, samples = 0, soundBytes = 0
        data.withUnsafeBytes { bytes in
            var position = start
            while position < end {
                guard let next = frame(bytes, at: position, end: end) else {
                    // The first three have to follow each other. Later, a damaged place is skipped.
                    if frames < 3 { return }
                    position += 1
                    continue
                }
                first = first ?? next
                frames += 1
                samples += next.samples
                soundBytes += next.length
                position += next.length
            }
        }
        guard let first, frames >= 3 || start + soundBytes == end else { return nil }

        var (track, artworks) = try ID3TagCodec.readMP3(data: data, url: url, sourceID: sourceID)
        track.isCorrupt = false // It says that there is no sound of an MP3.
        track.corruptionReason = nil
        track.format = .aac
        track.codecName = "AAC"
        track.sampleRate = first.sampleRate
        track.channels = first.channels
        track.durationSeconds = Double(samples) / Double(first.sampleRate)
        track.bitrateKbps = Int(clamped: (Double(soundBytes) * 8 / track.durationSeconds / 1_000).rounded())
        return (track, artworks)
    }
}
