import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Files and folders dropped on the window, sorted by what they are. Made and read away from the main thread.
struct DroppedFiles: Sendable {
    private(set) var folders: [URL] = []
    private(set) var audio: [URL] = []
    private(set) var cueSheets: [URL] = []
    private(set) var playlists: [URL] = []
    private(set) var skippedWMACount = 0

    var songFileCount: Int { audio.count + cueSheets.count }

    struct Songs: Sendable {
        var newTracks: [Track] = []
        /// New and already known songs, in the order of the files.
        var trackIDs: [UUID] = []
        var unreadableCount = 0
    }

    init(_ urls: [URL], isMacAppStore: Bool) {
        let fm = FileManager.default
        for rawURL in urls where rawURL.isFileURL {
            let url = rawURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let ext = url.pathExtension.lowercased()
            if isDir.boolValue {
                folders.append(url)
            } else if ext == "cue" {
                cueSheets.append(url)
            } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                playlists.append(url)
            } else if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) {
                audio.append(url)
            } else if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) {
                skippedWMACount += 1
            }
        }
    }

    /// Reads the songs. Stopped in the middle, it returns those read until then.
    func readSongs(database: LibraryDatabase, work: WorkCounter) async -> Songs {
        var songs = Songs()
        var cueBackingPaths = Set<String>()
        var done = 0

        for cueURL in cueSheets {
            if work.stopRequested { return songs }
            done += 1
            work.set(done: done)
            guard let sheet = try? CueSheetEngine.parse(url: cueURL) else {
                songs.unreadableCount += 1
                continue
            }
            let audioURL = cueURL.deletingLastPathComponent()
                .appendingPathComponent(sheet.audioFileName)
                .standardizedFileURL
            guard FileManager.default.fileExists(atPath: audioURL.path) else {
                songs.unreadableCount += 1
                continue
            }
            cueBackingPaths.insert(audioURL.path.lowercased())
            let existing = ((try? await database.fetchTracks(filePath: audioURL.path)) ?? [])
                .filter { $0.cueSheetPath != nil }
            if !existing.isEmpty {
                songs.trackIDs.append(contentsOf: existing.map(\.id))
            } else if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audioURL, sourceID: nil) {
                songs.newTracks.append(contentsOf: cueTracks)
                songs.trackIDs.append(contentsOf: cueTracks.map(\.id))
            }
        }

        for fileURL in audio {
            if work.stopRequested { return songs }
            done += 1
            work.set(done: done)
            if cueBackingPaths.contains(fileURL.path.lowercased()) { continue }
            let existing = (try? await database.fetchTracks(filePath: fileURL.path)) ?? []
            if let match = existing.first {
                songs.trackIDs.append(match.id)
                continue
            }
            guard let (track, artworks) = try? MetadataIO.readTrack(at: fileURL, sourceID: nil) else {
                songs.unreadableCount += 1
                continue
            }
            var t = track
            if let front = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
               let info = ArtworkManager.inspectImage(front.data) {
                t.artworkHash = info.sha256
                t.artworkWidth = info.width
                t.artworkHeight = info.height
                t.hasFrontCover = true
                try? await database.saveArtwork(
                    hash: info.sha256,
                    mimeType: info.mimeType,
                    width: info.width,
                    height: info.height,
                    data: front.data
                )
            }
            songs.newTracks.append(t)
            songs.trackIDs.append(t.id)
        }
        return songs
    }
}
