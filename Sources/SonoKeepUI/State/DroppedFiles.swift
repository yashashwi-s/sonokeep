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
    /// Files that are no music, such as a ZIP archive.
    private(set) var others: [URL] = []
    /// Folders, songs and CUE sheets as they were dropped.
    private(set) var inOrder: [URL] = []

    var songFileCount: Int { audio.count + cueSheets.count }

    struct Songs: Sendable {
        var newTracks: [Track] = []
        /// New and already known songs of each file, by its path.
        var idsByPath: [String: [UUID]] = [:]
        /// New and already known songs, in the order of the drop.
        var trackIDs: [UUID] = []
        var unreadableCount = 0
        var skippedWMACount = 0
    }

    /// The folder itself or something inside it.
    static func isInside(_ path: String, folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Every song the library has for one file: all tracks of a CUE sheet, otherwise one.
    private static func songs(_ rows: [(id: UUID, isCueTrack: Bool, isOffline: Bool)]) -> [UUID] {
        let online = rows.filter { !$0.isOffline }
        let usable = online.isEmpty ? rows : online
        let cueTracks = usable.filter { $0.isCueTrack }.map { $0.id }
        return cueTracks.isEmpty ? usable.prefix(1).map { $0.id } : cueTracks
    }

    init(_ urls: [URL], isMacAppStore: Bool) {
        let fm = FileManager.default
        var seen = Set<String>()
        for rawURL in urls where rawURL.isFileURL {
            let url = rawURL.standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let ext = url.pathExtension.lowercased()
            if isDir.boolValue {
                folders.append(url)
                inOrder.append(url)
            } else if ext == "cue" {
                cueSheets.append(url)
                inOrder.append(url)
            } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                playlists.append(url)
            } else if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) {
                audio.append(url)
                inOrder.append(url)
            } else if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) {
                skippedWMACount += 1
            } else {
                others.append(url)
            }
        }
        // An open folder in a Finder list can be dropped together with its own files.
        let roots = folders.map(\.path)
        guard !roots.isEmpty else { return }
        func isInDroppedFolder(_ url: URL) -> Bool {
            roots.contains { $0 != url.path && Self.isInside(url.path, folder: $0) }
        }
        folders.removeAll(where: isInDroppedFolder)
        audio.removeAll(where: isInDroppedFolder)
        cueSheets.removeAll(where: isInDroppedFolder)
        inOrder.removeAll(where: isInDroppedFolder)
    }

    /// The library's songs in a folder, in the order of its files. `folder` is a library folder or a part of one.
    static func songs(
        in folder: LibrarySource, isMacAppStore: Bool, database: LibraryDatabase, work: WorkCounter
    ) async throws -> Songs {
        let found = try await FolderWatcher.scanSourceDetailed(folder, isMacAppStore: isMacAppStore, onFound: { count in
            work.set(done: count)
            try work.throwIfStopped()
        })
        work.set(done: 0, total: found.supportedURLs.count)
        var known: [String: [TrackScanFingerprint]] = [:]
        for (path, rows) in try await database.fetchScanManifest(sourceID: folder.id) {
            known[CanonicalPath.key(path), default: []] += rows
        }
        var songs = Songs()
        songs.skippedWMACount = found.skippedWMACount
        for (index, url) in found.supportedURLs.enumerated() {
            if work.stopRequested { return songs }
            work.set(done: index + 1)
            // The tracks of a sheet are found with its audio file.
            if url.pathExtension.lowercased() == "cue" { continue }
            var rows = (known[CanonicalPath.key(url.path)] ?? [])
                .map { (id: $0.id, isCueTrack: $0.cueSheetPath != nil, isOffline: $0.isOffline) }
            if rows.isEmpty {
                // Added on its own or with another folder.
                rows = ((try? await database.fetchTracks(filePath: url.path)) ?? [])
                    .map { (id: $0.id, isCueTrack: $0.cueSheetPath != nil, isOffline: $0.isOffline) }
            }
            if rows.isEmpty {
                songs.unreadableCount += 1
            } else {
                songs.trackIDs += Self.songs(rows)
            }
        }
        return songs
    }

    /// Reads the songs. Stopped in the middle, it returns those read until then.
    func readSongs(database: LibraryDatabase, work: WorkCounter) async -> Songs {
        var songs = await readFiles(database: database, work: work)
        songs.trackIDs = inOrder.flatMap { songs.idsByPath[$0.path] ?? [] }
        return songs
    }

    private func readFiles(database: LibraryDatabase, work: WorkCounter) async -> Songs {
        var songs = Songs()
        var cueBackingPaths = Set<String>()
        var done = 0
        // A sheet beside finished songs, one file for each, as rippers write it. They are ordinary songs, as in a scan: as
        // songs of the sheet they would be in the library twice. Files that were dropped with their sheet count once.
        var filesOfSheets: [(sheet: URL, files: [URL])] = []
        var paths = Set(audio.map { $0.path.lowercased() })

        for cueURL in cueSheets {
            if work.stopRequested { return songs }
            done += 1
            work.set(done: done)
            guard let sheet = try? CueSheetEngine.parse(url: cueURL) else {
                songs.unreadableCount += 1
                continue
            }
            let files = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: cueURL)
            guard let first = files.first else {
                songs.unreadableCount += 1
                continue
            }
            if CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: files) {
                filesOfSheets.append((cueURL, files.filter { paths.insert($0.path.lowercased()).inserted }))
                continue
            }
            cueBackingPaths.formUnion(files.map { $0.path.lowercased() })
            var existing: [Track] = []
            for file in files {
                existing += ((try? await database.fetchTracks(filePath: file.path)) ?? []).filter { $0.cueSheetPath != nil }
            }
            let place = files.count > 1 ? cueURL.deletingLastPathComponent() : first
            if !existing.isEmpty {
                songs.idsByPath[cueURL.path] = existing.map(\.id)
            } else if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: place, sourceID: nil), !cueTracks.isEmpty {
                songs.newTracks.append(contentsOf: cueTracks)
                songs.idsByPath[cueURL.path] = cueTracks.map(\.id)
            } else {
                // Its audio is damaged or, in the App Store version, was not dropped with it and may not be read.
                songs.unreadableCount += 1
            }
        }

        func withSongsOfSheets() -> Songs {
            var all = songs
            for (sheet, files) in filesOfSheets { all.idsByPath[sheet.path] = files.flatMap { songs.idsByPath[$0.path] ?? [] } }
            return all
        }
        for fileURL in audio + filesOfSheets.flatMap(\.files) {
            if work.stopRequested { return withSongsOfSheets() }
            done += 1
            work.set(done: min(done, songFileCount))
            if cueBackingPaths.contains(fileURL.path.lowercased()) { continue }
            let existing = (try? await database.fetchTracks(canonicalFilePath: fileURL.path)) ?? []
            if !existing.isEmpty {
                songs.idsByPath[fileURL.path] = Self.songs(
                    existing.map { (id: $0.id, isCueTrack: $0.cueSheetPath != nil, isOffline: $0.isOffline) }
                )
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
            songs.idsByPath[fileURL.path] = [t.id]
        }
        return withSongsOfSheets()
    }
}
