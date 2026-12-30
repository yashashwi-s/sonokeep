import Foundation
import SonoKeepCore

/// Finds the songs of a library that lies somewhere else here than in the other player: copied from a PC, from a Mac with
/// another user name, or to another drive. Without this, all of them would be in the library twice, or left out, and the
/// ratings and playlists would never reach the ones that play. The import asks when the music folder is here already, and the
/// scan when the folder comes after the import.
public struct MovedSongs: Sendable {
    private let library: [Track]
    private var byPlace: [String: [Int]] = [:]

    public init(_ library: [Track]) {
        self.library = library
        for (index, track) in library.enumerated() where track.cueTrackNumber == nil && track.durationSeconds > 0 {
            if let place = Self.folders(of: track.filePath) { byPlace[place.suffix(2).joined(separator: "/"), default: []].append(index) }
        }
    }

    private static func folders(of path: String) -> [Substring]? {
        let parts = path.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/")
        return parts.count < 2 ? nil : parts
    }

    /// The place of the song in the library it was made with, or nil. Whoever asks has to know that one of the two files is gone.
    /// The same file name in a folder of the same name, as long, and either the same size or the same title and artist.
    /// "CD 1/01 Intro" is in many albums, so two different albums are never the same.
    public func index(of song: Track) -> Int? {
        guard !byPlace.isEmpty, song.cueTrackNumber == nil, song.durationSeconds > 0, let wanted = Self.folders(of: song.filePath),
              let sameName = byPlace[wanted.suffix(2).joined(separator: "/")] else { return nil }
        let artist = song.artistDisplay.lowercased(), title = song.title.lowercased(), album = song.album.lowercased()
        let found = sameName.filter { index in
            let mine = library[index]
            guard abs(mine.durationSeconds - song.durationSeconds) < 2,
                  album.isEmpty || mine.album.isEmpty || mine.album.lowercased() == album else { return false }
            return (song.fileSize > 0 && mine.fileSize == song.fileSize)
                || (!title.isEmpty && !artist.isEmpty && mine.title.lowercased() == title && mine.artistDisplay.lowercased() == artist)
        }
        guard !found.isEmpty else { return nil }
        guard found.count > 1 else { return found[0] }
        let shared = found.map { index in
            zip(wanted.reversed(), (Self.folders(of: library[index].filePath) ?? []).reversed()).prefix { $0 == $1 }.count
        }
        // Several copies, and the folders do not say which: then it is none of them.
        guard let best = shared.max(), shared.filter({ $0 == best }).count == 1 else { return nil }
        return shared.firstIndex(of: best).map { found[$0] }
    }

    /// A file that may only not be read is not gone.
    public static func isGone(_ path: String) -> Bool {
        guard ImporterPathRemapper.isMacPath(path) else { return true }
        var info = stat()
        return lstat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }
}
