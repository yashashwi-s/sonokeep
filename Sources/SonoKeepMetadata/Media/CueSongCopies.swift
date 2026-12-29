import Foundation
import SonoKeepCore

/// Songs of a CUE sheet share one file, the whole album. For a folder of single songs each of them is cut out, without loss.
public enum CueSongCopies {
    /// The same songs, with a file of its own in `folder` for each one that is a part of a longer file. A song that can't be
    /// cut out stays as it is. `step` hears the index of each song before it is cut; when it throws, everything stops.
    public static func ownFiles(
        for songs: [Track], in folder: URL, step: @Sendable (Int) throws -> Void = { _ in }
    ) async throws -> [Track] {
        var result = songs
        for (index, song) in songs.enumerated() where (song.cueStartSeconds ?? 0) > 0 || song.cueEndSeconds != nil {
            try step(index)
            let file = folder.appendingPathComponent("\(UUID().uuidString).m4a")
            let preset = ConversionPreset(id: "cue-song", name: "ALAC", targetFormat: .alac)
            guard let copy = try? await FormatConverter.convert(track: song, outputURL: file, preset: preset).outputTrack else { continue }
            result[index].filePath = file.path
            result[index].format = .alac
            result[index].fileSize = copy.fileSize
            result[index].durationSeconds = copy.durationSeconds
            result[index].cueSheetPath = nil
            result[index].cueTrackNumber = nil
            result[index].cueStartSeconds = nil
            result[index].cueEndSeconds = nil
        }
        return result
    }
}
