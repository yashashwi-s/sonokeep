import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class OpenSubsonicAndDAPTests: XCTestCase {

    func testOpenSubsonicServerAndClientEndToEndOverLoopback() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-subsonic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Write a deterministic real audio file payload
        let audioURL = tmpDir.appendingPathComponent("01 So What.flac")
        // Larger than one network piece, so the test covers a song that is sent in several.
        let audioPayload = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        try audioPayload.write(to: audioURL)

        let db = try LibraryDatabase(inMemory: true)
        let trackID = UUID()
        let track = Track(
            id: trackID,
            filePath: audioURL.path,
            fileSize: Int64(audioPayload.count),
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            bitrateKbps: 2800,
            durationSeconds: 562,
            isLossless: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            trackNumber: 1,
            discNumber: 1,
            year: 1959,
            rating: 100,
            playCount: 3,
            isLoved: false
        )
        try await db.upsertTrack(track)

        let playlist = ManualPlaylist(name: "Late Night Jazz", trackIDs: [trackID], description: "Modal classics")
        try await db.upsertManualPlaylist(playlist)

        let server = MacOpenSubsonicServer(database: db)
        let port = try await server.start(port: 0, username: "aud", password: "correct-horse-battery")
        defer { server.stop() }
        XCTAssertTrue(server.isRunning)
        XCTAssertGreaterThan(port, 0)

        let baseURL = URL(string: "http://127.0.0.1:\(port)")!

        // 1. Wrong password must fail with Subsonic error code 40
        let badClient = OpenSubsonicClient(baseURL: baseURL, username: "aud", password: "wrong-password")
        do {
            _ = try await badClient.ping()
            XCTFail("Expected authentication failure for wrong password")
        } catch let error as OpenSubsonicError {
            if case .serverError(let code, _) = error {
                XCTAssertEqual(code, 40)
            } else {
                XCTFail("Expected OpenSubsonic error 40, got \(error)")
            }
        }

        // 2. Valid client: ping, artists, albums, playlist, search3
        let client = OpenSubsonicClient(baseURL: baseURL, username: "aud", password: "correct-horse-battery")
        let ping = try await client.ping()
        XCTAssertEqual(ping.status, "ok")
        XCTAssertTrue(ping.isOpenSubsonic)
        XCTAssertEqual(ping.serverType, "SonoKeep")

        let artists = try await client.getArtists()
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].name, "Miles Davis")

        let albums = try await client.getAlbumList(type: "alphabeticalByName")
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums[0].name, "Kind of Blue")

        let (albumDetail, albumSongs) = try await client.getAlbum(id: albums[0].id)
        XCTAssertEqual(albumDetail.name, "Kind of Blue")
        XCTAssertEqual(albumSongs.count, 1)
        XCTAssertEqual(albumSongs[0].title, "So What")
        XCTAssertEqual(albumSongs[0].bitDepth, 24)
        XCTAssertEqual(albumSongs[0].samplingRate, 96_000)

        let playlists = try await client.getPlaylists()
        XCTAssertEqual(playlists.count, 1)
        XCTAssertEqual(playlists[0].name, "Late Night Jazz")
        let (_, plSongs) = try await client.getPlaylist(id: playlists[0].id)
        XCTAssertEqual(plSongs.first?.id, trackID.uuidString)

        let search = try await client.search(query: "Miles")
        XCTAssertEqual(search.songs.count, 1)
        XCTAssertEqual(search.albums.count, 1)

        // 3. Star & scrobble write back to LibraryDatabase
        try await client.star(songID: trackID.uuidString)
        try await client.scrobble(songID: trackID.uuidString, submission: true)
        let updated = try await db.fetchTrack(id: trackID)
        XCTAssertEqual(updated?.isLoved, true)
        XCTAssertEqual(updated?.playCount, 4)

        // 4. Lossless streaming & offline download match original bytes identically
        let offlineDir = tmpDir.appendingPathComponent("offline-cache")
        let downloadedURL = try await client.downloadForOfflinePlayback(song: albumSongs[0], toDirectory: offlineDir)
        let downloadedBytes = try Data(contentsOf: downloadedURL)
        XCTAssertEqual(downloadedBytes, audioPayload)

        // 5. HTTP Range request returns 206 Partial Content with exact byte slice
        let streamURL = try XCTUnwrap(client.streamURL(forSongID: trackID.uuidString))
        var rangeReq = URLRequest(url: streamURL)
        rangeReq.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        let (sliceData, sliceResp) = try await URLSession.shared.data(for: rangeReq)
        let httpResp = try XCTUnwrap(sliceResp as? HTTPURLResponse)
        XCTAssertEqual(httpResp.statusCode, 206)
        XCTAssertEqual(sliceData, audioPayload.subdata(in: 0..<16))

        for (header, expected) in [("bytes=300000-", 300_000..<700_000), ("bytes=-100", 699_900..<700_000)] {
            rangeReq.setValue(header, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: rangeReq)
            XCTAssertEqual(data, audioPayload.subdata(in: expected), header)
            XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
                           "bytes \(expected.lowerBound)-\(expected.upperBound - 1)/700000")
        }
    }

    /// Every song of an album in one file used to arrive as the whole album.
    func testASongFromACueSheetArrivesAsThatSongOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk-cue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let album = folder.appendingPathComponent("album.wav")
        let frames = 44_100 * 3
        let samples = (0..<(frames * 2)).map { Int16(truncatingIfNeeded: ($0 / 2) &* 7 &+ ($0 % 2) &* 1_000) }
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: little(36 + frames * 4, 4) + Array("WAVEfmt ".utf8))
        for (value, bytes) in [(16, 4), (1, 2), (2, 2), (44_100, 4), (176_400, 4), (4, 2), (16, 2)] { wav.append(contentsOf: little(value, bytes)) }
        wav.append(contentsOf: Array("data".utf8) + little(frames * 4, 4))
        samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        try wav.write(to: album)

        let db = try LibraryDatabase(inMemory: true)
        let marks = [0.0, 1.0, 2.5, 3.0]
        let songs = (0..<3).map { number in
            Track(
                filePath: album.path, fileSize: Int64(wav.count), format: .wav, sampleRate: 44_100, bitDepth: 16,
                durationSeconds: marks[number + 1] - marks[number], isLossless: true,
                cueSheetPath: folder.appendingPathComponent("album.cue").path, cueTrackNumber: number + 1,
                cueStartSeconds: marks[number], cueEndSeconds: number == 2 ? nil : marks[number + 1],
                title: "Song \(number + 1)", artists: ["Band"], album: "Album", albumArtists: ["Band"], trackNumber: number + 1
            )
        }
        try await db.upsertTracks(songs)
        let server = MacOpenSubsonicServer(database: db)
        let port = try await server.start(port: 0, username: "me", password: "secret")
        defer { server.stop() }
        let client = OpenSubsonicClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, username: "me", password: "secret")
        for number in 0..<3 {
            let url = try XCTUnwrap(client.streamURL(forSongID: songs[number].id.uuidString))
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.mimeType, "audio/mp4")
            let arrived = folder.appendingPathComponent("\(number).m4a")
            try data.write(to: arrived)
            let file = try AVAudioFile(forReading: arrived, commonFormat: .pcmFormatInt16, interleaved: true)
            let start = Int(marks[number] * 44_100), length = Int(marks[number + 1] * 44_100) - start
            XCTAssertEqual(Int(file.length), length, "song \(number + 1)")
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(length)))
            try file.read(into: buffer)
            let got = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * 2))
            XCTAssertEqual(got, Array(samples[(start * 2)..<(start * 2 + got.count)]), "song \(number + 1)")
        }
        let found = try await client.search(query: "Song 2").songs
        XCTAssertEqual(found.first?.suffix, "m4a")
        XCTAssertEqual(try Data(contentsOf: album), wav)
    }

    func testOpenSubsonicBrowsingEndpointsAndCoverArt() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let cover = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])
        try await db.saveArtwork(hash: "cover-hash", mimeType: "image/jpeg", width: 10, height: 10, data: cover)
        let track = Track(
            filePath: "/Music/So What.flac",
            format: .flac,
            durationSeconds: 562,
            artworkHash: "cover-hash",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            isLoved: true
        )
        try await db.upsertTrack(track)

        let server = MacOpenSubsonicServer(database: db)
        let port = try await server.start(port: 0, username: "aud", password: "correct-horse-battery")
        defer { server.stop() }
        let client = OpenSubsonicClient(
            baseURL: URL(string: "http://127.0.0.1:\(port)")!,
            username: "aud",
            password: "correct-horse-battery"
        )

        func call(_ endpoint: String, id: String? = nil) async throws -> [String: Any] {
            var url = URLComponents(string: "http://127.0.0.1:\(port)/rest/\(endpoint)")!
            url.queryItems = OpenSubsonicAuth.makeQueryItems(username: "aud", password: "correct-horse-battery")
                + (id.map { [URLQueryItem(name: "id", value: $0)] } ?? [])
            let (data, _) = try await URLSession.shared.data(from: url.url!)
            let top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(top["subsonic-response"] as? [String: Any], endpoint)
        }

        // Cover art comes from the library, where SonoKeep keeps it.
        let coverURL = try XCTUnwrap(client.coverArtURL(forID: "cover-hash"))
        let (servedCover, coverResponse) = try await URLSession.shared.data(from: coverURL)
        XCTAssertEqual((coverResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((coverResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(servedCover, cover)

        // Only extensions that are really supported may be listed, and there are none.
        let extensions = try await call("getOpenSubsonicExtensions")
        XCTAssertEqual((extensions["openSubsonicExtensions"] as? [Any])?.count, 0)

        let folders = try await call("getMusicFolders")
        XCTAssertEqual(((folders["musicFolders"] as? [String: Any])?["musicFolder"] as? [Any])?.count, 1)

        // Artist, then album, then song: the ID-based path and the folder-based path must both get there.
        let artists = try await client.getArtists()
        let artistID = try XCTUnwrap(artists.first?.id)
        let artistResponse = try await call("getArtist", id: artistID)
        let artist = try XCTUnwrap(artistResponse["artist"] as? [String: Any])
        XCTAssertEqual(artist["name"] as? String, "Miles Davis")
        let albumID = try XCTUnwrap((artist["album"] as? [[String: Any]])?.first?["id"] as? String)

        let indexesResponse = try await call("getIndexes")
        let letters = try XCTUnwrap((indexesResponse["indexes"] as? [String: Any])?["index"] as? [[String: Any]])
        XCTAssertEqual((letters.first?["artist"] as? [[String: Any]])?.first?["id"] as? String, artistID)

        let artistFolderResponse = try await call("getMusicDirectory", id: artistID)
        let artistFolder = try XCTUnwrap(artistFolderResponse["directory"] as? [String: Any])
        let albumEntry = try XCTUnwrap((artistFolder["child"] as? [[String: Any]])?.first)
        XCTAssertEqual(albumEntry["id"] as? String, albumID)
        XCTAssertEqual(albumEntry["isDir"] as? Bool, true)

        let albumFolderResponse = try await call("getMusicDirectory", id: albumID)
        let albumFolder = try XCTUnwrap(albumFolderResponse["directory"] as? [String: Any])
        XCTAssertEqual((albumFolder["child"] as? [[String: Any]])?.first?["id"] as? String, track.id.uuidString)

        let random = try await call("getRandomSongs")
        XCTAssertEqual(((random["randomSongs"] as? [String: Any])?["song"] as? [Any])?.count, 1)
        let starred = try await call("getStarred2")
        XCTAssertEqual(((starred["starred2"] as? [String: Any])?["song"] as? [Any])?.count, 1)
        let user = try await call("getUser")
        XCTAssertEqual((user["user"] as? [String: Any])?["username"] as? String, "aud")
    }

    func testOpenSubsonicAppsCanLoveRateAndCopyTheWholeLibrary() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let tracks = (1...5).map { number in
            Track(
                filePath: "/Music/\(number).flac", format: .flac, durationSeconds: 60,
                title: number == 1 ? "Rock & <Roll>\u{1}" : "Song \(number)", artists: ["Band"],
                album: number < 4 ? "First" : "Second", albumArtists: ["Band"], genres: ["Rock"],
                trackNumber: number, year: number < 4 ? 1970 : 1980
            )
        }
        try await db.upsertTracks(tracks)
        let server = MacOpenSubsonicServer(database: db)
        let changed = LockedBox<[UUID]>([])
        server.onTracksChanged = { ids in changed.withValue { $0 += ids } }
        let port = try await server.start(port: 0, username: "aud", password: "correct-horse-battery")
        defer { server.stop() }

        func fetch(_ endpoint: String, _ items: [(String, String)], json: Bool = true) async throws -> Data {
            var url = URLComponents(string: "http://127.0.0.1:\(port)/rest/\(endpoint)")!
            url.queryItems = OpenSubsonicAuth.makeQueryItems(username: "aud", password: "correct-horse-battery")
                .filter { json || $0.name != "f" } + items.map { URLQueryItem(name: $0.0, value: $0.1) }
            return try await URLSession.shared.data(from: url.url!).0
        }
        func call(_ endpoint: String, _ items: (String, String)...) async throws -> [String: Any] {
            let top = try JSONSerialization.jsonObject(with: await fetch(endpoint, items)) as? [String: Any]
            return try XCTUnwrap(top?["subsonic-response"] as? [String: Any], endpoint)
        }
        func albums(_ items: (String, String)...) async throws -> [[String: Any]] {
            let top = try JSONSerialization.jsonObject(with: await fetch("getAlbumList2", items)) as? [String: Any]
            let list = (top?["subsonic-response"] as? [String: Any])?["albumList2"] as? [String: Any]
            return try XCTUnwrap(list?["album"] as? [[String: Any]])
        }

        // Page after page of an empty search returns every song once.
        var copied: [String] = []
        for offset in stride(from: 0, to: 6, by: 2) {
            let page = try await call("search3", ("query", ""), ("songCount", "2"), ("songOffset", "\(offset)"))
            let songs = (page["searchResult3"] as? [String: Any])?["song"] as? [[String: Any]]
            copied += (songs ?? []).compactMap { $0["id"] as? String }
        }
        XCTAssertEqual(copied.sorted(), tracks.map(\.id.uuidString).sorted())

        // Loving an album loves its songs.
        let first = try await albums(("type", "byYear"), ("fromYear", "1960"), ("toYear", "1975"))
        XCTAssertEqual(first.map { $0["name"] as? String }, ["First"])
        _ = try await call("star", ("albumId", try XCTUnwrap(first[0]["id"] as? String)))
        _ = try await call("star", ("id", tracks[3].id.uuidString), ("id", tracks[4].id.uuidString))
        _ = try await call("unstar", ("id", tracks[4].id.uuidString))
        _ = try await call("setRating", ("id", tracks[0].id.uuidString), ("rating", "4"))
        let nothing = try await call("star", ("id", "missing"))
        XCTAssertEqual(nothing["status"] as? String, "failed", "An app must not be told that nothing was saved successfully")

        // A song played on the train an hour ago counts for an hour ago.
        let earlier = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3_600).rounded())
        // The answer got lost on the way, so the app sends the same play again: it still counts once.
        for _ in 0..<2 {
            _ = try await call("scrobble", ("id", tracks[1].id.uuidString), ("time", "\(Int(earlier.timeIntervalSince1970 * 1000))"))
        }

        let saved = try await db.fetchTracks(ids: tracks.map(\.id))
        XCTAssertEqual(saved.map(\.isLoved), [true, true, true, true, false])
        XCTAssertEqual(saved[0].rating, 80)
        XCTAssertEqual(saved[1].playCount, 1)
        XCTAssertEqual(try XCTUnwrap(saved[1].lastPlayed).timeIntervalSince(earlier), 0, accuracy: 1)
        XCTAssertEqual(Set(changed.value), Set(tracks.map(\.id)))
        let recent = try await albums(("type", "recent"))
        XCTAssertEqual(recent.count, 1)

        // Without a format the answer is XML, which some apps rely on.
        let albumID = try XCTUnwrap(first[0]["id"] as? String)
        let xml = try XMLDocument(data: await fetch("getAlbum", [("id", albumID)], json: false))
        let titles = try xml.nodes(forXPath: "/*[local-name()='subsonic-response'][@status='ok']/*[local-name()='album']/*[local-name()='song']/@title")
        XCTAssertEqual(titles.map(\.stringValue), ["Rock & <Roll>", "Song 2", "Song 3"])
        let genres = try XMLDocument(data: await fetch("getGenres", [], json: false))
        XCTAssertEqual(try genres.nodes(forXPath: "//*[local-name()='genre']").map(\.stringValue), ["Rock"])
    }

    func testFirstClassHardwareDAPProfilesAndVolumeDetection() {
        let walkmanURL = URL(fileURLWithPath: "/Volumes/WALKMAN")
        XCTAssertEqual(PortableFolderSyncEngine.detectSuggestedDeviceKind(at: walkmanURL), .sonyWalkman)
        let walkmanProfile = PortableSyncProfile.defaultProfile(for: .sonyWalkman, destinationURL: walkmanURL)
        XCTAssertEqual(walkmanProfile.playlistDirectory, "MUSIC")
        XCTAssertTrue(walkmanProfile.folderTemplate.hasPrefix("MUSIC/"))
        XCTAssertTrue(walkmanProfile.artworkPolicy.embedBaselineJPEG)
        XCTAssertEqual(walkmanProfile.artworkPolicy.maxDimensionPx, 600)

        let fiioURL = URL(fileURLWithPath: "/Volumes/FiiO M11 Plus")
        XCTAssertEqual(PortableFolderSyncEngine.detectSuggestedDeviceKind(at: fiioURL), .fiioHibyDAP)
        let fiioProfile = PortableSyncProfile.defaultProfile(for: .fiioHibyDAP, destinationURL: fiioURL)
        XCTAssertEqual(fiioProfile.transcodeRule, .keepOriginal)
        XCTAssertEqual(fiioProfile.artworkPolicy.maxDimensionPx, 1000)

        let akURL = URL(fileURLWithPath: "/Volumes/Astell&Kern SR35")
        XCTAssertEqual(PortableFolderSyncEngine.detectSuggestedDeviceKind(at: akURL), .astellKern)
        let akProfile = PortableSyncProfile.defaultProfile(for: .astellKern, destinationURL: akURL)
        XCTAssertEqual(akProfile.artworkPolicy.maxDimensionPx, 800)
    }

    func testUpdateCheckerSemverComparisonAndJSONParsing() throws {
        XCTAssertTrue(UpdateCheckerService.isNewerVersion("1.2.0", than: "1.1.0"))
        XCTAssertTrue(UpdateCheckerService.isNewerVersion("v1.1.1", than: "1.1.0"))
        XCTAssertFalse(UpdateCheckerService.isNewerVersion("1.1.0", than: "1.1.0"))
        XCTAssertFalse(UpdateCheckerService.isNewerVersion("1.0.9", than: "1.1.0"))

        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/yashashwi-s/sonokeep/releases/tag/v1.2.0",
          "body": "AutoEQ 8,850 profiles and OpenSubsonic Bridge."
        }
        """.data(using: .utf8)!
        let parsed = try UpdateCheckerService.parseReleaseJSON(json, currentVersion: "1.1.0")
        XCTAssertTrue(parsed.isUpdateAvailable)
        XCTAssertEqual(parsed.latestVersion, "1.2.0")
        XCTAssertEqual(parsed.releaseURL.absoluteString, "https://github.com/yashashwi-s/sonokeep/releases/tag/v1.2.0")
    }
}
