import Foundation
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
import SonoKeepSync

/// The Mac's side of Mac Sync without the Mac app's windows: StudioMac SONGS_FOLDER STATE_FOLDER
/// The library, the server, the pairing and the transfers are the Mac app's own code. See README.md.
@main
struct StudioMac {
    static func say(_ text: String) {
        FileHandle.standardOutput.write(Data("\(Date().formatted(.iso8601)) \(text)\n".utf8))
    }

    static func key(_ track: Track) -> String {
        "\(track.album)|\(track.discNumber ?? 1)|\(track.trackNumber ?? 0)|\(track.title)"
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            say("usage: StudioMac SONGS_FOLDER STATE_FOLDER")
            exit(2)
        }
        let songs = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let state = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let environment = ProcessInfo.processInfo.environment
        try "\(ProcessInfo.processInfo.processIdentifier)\n".write(to: state.appendingPathComponent("pid.txt"), atomically: true, encoding: .utf8)

        // A new library for every start, so every start is a Mac that nobody has paired with.
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let database = try LibraryDatabase(url: data.appendingPathComponent("library.sqlite"))
        try await fill(database, songs: songs, data: data)

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: InMemorySyncPSKStore(), // instead of the keychain, which could ask for permission
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: data.appendingPathComponent("transcodes", isDirectory: true)),
            stateDirectory: data.appendingPathComponent("sync", isDirectory: true),
            serverDisplayName: "Studio Mac",
            serverDeviceModel: environment["MAC_MODEL"] ?? "Mac16,9"
        )
        let port = try await server.start(advertiseBonjour: true)
        say("Studio Mac is on the network, port \(port)")

        // The same as a new code in the Mac app, only valid for longer, so that it cannot run out during a recording.
        let codeFile = state.appendingPathComponent("code.txt")
        var expires = Date.distantPast
        var paired = false
        var lastLine = ""
        while true {
            if !paired, let phone = try await server.listPairedPeers().first {
                paired = true
                try? FileManager.default.removeItem(at: codeFile)
                say("paired with \(phone.displayName)")
                if environment["MAC_CHOOSES"] == "1" { // what "Sync Entire Library" does in the Mac app
                    let scope = try await server.updatePeerScope(peerID: phone.peerID, scope: SyncScopeConfiguration(syncEntireLibrary: true))
                    say("the Mac chose the entire library, \(scope.matchedTrackCount) songs")
                }
            }
            if !paired {
                let isOpen = await server.isPairingWindowOpen() // closes after five wrong codes
                if !isOpen || expires.timeIntervalSinceNow < 60 {
                    let session = try await server.startPairingSession(code: environment["CODE"], ttlSeconds: 3600)
                    expires = session.expiresAt
                    try session.code.write(to: codeFile, atomically: true, encoding: .utf8)
                    say("pairing code \(session.code), port \(session.pairingPort)")
                }
            }
            let now = await server.telemetry
            let line = "syncing: \(now.isSyncing), \(now.completedTracks) of \(now.totalTracks) songs"
            if line != lastLine {
                say(line)
                lastLine = line
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Reads the songs as the Mac app does. Ratings, plays and playlists come from the library the sample songs were
    /// made from (SONGS_FOLDER-library.sqlite, see collection.sh), or are made up if it is not there.
    static func fill(_ database: LibraryDatabase, songs: URL, data: URL) async throws {
        var known: [String: Track] = [:]
        var playlists: [ManualPlaylist] = []
        let original = URL(fileURLWithPath: songs.path + "-library.sqlite")
        if FileManager.default.fileExists(atPath: original.path) {
            let copy = data.appendingPathComponent("original.sqlite")
            try FileManager.default.copyItem(at: original, to: copy)
            let library = try LibraryDatabase(url: copy)
            for track in try await library.fetchAllTracks() { known[key(track)] = track }
            playlists = try await library.fetchManualPlaylists()
            await library.close()
        }

        var tracks: [Track] = []
        for url in try await FolderWatcher.scanSource(LibrarySource(name: "Music", rootPath: songs.path)) {
            guard let read = try? MetadataIO.readTrack(at: url.standardizedFileURL) else {
                say("cannot read \(url.lastPathComponent)")
                continue
            }
            var track = read.track
            if let cover = read.artworks.first(where: { $0.kind == .frontCover }) ?? read.artworks.first,
               let info = ArtworkManager.inspectImage(cover.data) {
                track.artworkHash = info.sha256
                track.artworkWidth = info.width
                track.artworkHeight = info.height
                track.hasFrontCover = true
                try await database.saveArtwork(hash: info.sha256, mimeType: info.mimeType, width: info.width, height: info.height, data: cover.data)
            }
            if let old = known[key(track)] {
                track.copyLibraryOnlyMetadata(from: old, preserveContentSHA256: false)
            } else if known.isEmpty {
                track.rating = [100, 80, 0, 100, 60][tracks.count % 5]
                track.isLoved = tracks.count % 9 == 0
            }
            tracks.append(track)
        }
        guard !tracks.isEmpty else {
            say("no songs in \(songs.path)")
            exit(1)
        }
        try await database.upsertTracks(tracks)

        if playlists.isEmpty {
            playlists = [
                ManualPlaylist(name: "Sunday Morning", trackIDs: tracks.enumerated().filter { $0.offset % 13 == 0 }.map { $0.element.id }),
                ManualPlaylist(name: "Night Drive", trackIDs: tracks.enumerated().filter { $0.offset % 11 == 5 }.map { $0.element.id })
            ]
        }
        let here = Set(tracks.map(\.id))
        var count = 0
        for var playlist in playlists {
            playlist.folderID = nil
            playlist.trackIDs = playlist.trackIDs.filter { here.contains($0) }
            guard !playlist.trackIDs.isEmpty else { continue }
            try await database.upsertManualPlaylist(playlist)
            count += 1
        }
        say("\(tracks.count) songs, \(tracks.filter { $0.rating > 0 }.count) rated, \(count) playlists")
    }
}
