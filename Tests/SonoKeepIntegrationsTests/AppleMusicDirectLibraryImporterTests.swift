import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations

final class AppleMusicDirectLibraryImporterTests: XCTestCase {

    private struct StubAppleMusicProvider: AppleMusicLibraryProvider {
        let result: Result<AppleMusicLibrarySnapshot, Error>

        func loadSnapshot() throws -> AppleMusicLibrarySnapshot {
            try result.get()
        }
    }

    private enum StubError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "Apple Music library could not be opened."
        }
    }

    func testClassifiesPlayableLocalVsCloudAndDRMProtectedTracksWithPlainSummary() throws {
        let added1 = Date(timeIntervalSince1970: 1_700_000_000)
        let lastPlayed1 = Date(timeIntervalSince1970: 1_710_000_000)

        let localFlac = AppleMusicRawTrack(
            persistentID: "1001",
            title: "So What",
            artist: "Miles Davis",
            album: "Kind of Blue",
            albumArtist: "Miles Davis",
            composer: "Miles Davis",
            genre: "Jazz",
            kind: "Apple Lossless audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Miles Davis/Kind of Blue/01 So What.m4a"),
            isCloud: false,
            isDRMProtected: false,
            isVideo: false,
            rating: 100,
            isRatingComputed: false,
            playCount: 42,
            skipCount: 3,
            lastPlayedDate: lastPlayed1,
            addedDate: added1,
            totalTimeMs: 562_000,
            sampleRate: 96_000,
            bitrateKbps: 2800,
            fileSize: 180_000_000,
            trackNumber: 1,
            trackCount: 5,
            discNumber: 1,
            discCount: 1,
            year: 1959
        )

        let localMP3WithComputedRating = AppleMusicRawTrack(
            persistentID: "1002",
            title: "Freddie Freeloader",
            artist: "Miles Davis",
            album: "Kind of Blue",
            albumArtist: "Miles Davis",
            genre: "Jazz",
            kind: "MPEG audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Miles Davis/Kind of Blue/02 Freddie Freeloader.mp3"),
            isCloud: false,
            isDRMProtected: false,
            isVideo: false,
            rating: 80,
            isRatingComputed: true, // album-computed rating should be ignored (0)
            playCount: 12,
            skipCount: 1,
            addedDate: added1,
            totalTimeMs: 586_000,
            sampleRate: 44_100,
            bitrateKbps: 320,
            fileSize: 23_000_000,
            trackNumber: 2,
            trackCount: 5,
            year: 1959
        )

        let cloudOnlyNilLoc = AppleMusicRawTrack(
            persistentID: "2001",
            title: "Cloud Subscription Track",
            artist: "Streaming Artist",
            album: "Apple Music Catalog",
            mediaKind: .song,
            locationType: .remote,
            location: nil,
            isCloud: true,
            isDRMProtected: false,
            isVideo: false
        )

        let remoteURLTrack = AppleMusicRawTrack(
            persistentID: "2002",
            title: "Web Link Track",
            artist: "Web Artist",
            album: "Web Album",
            mediaKind: .song,
            locationType: .url,
            location: URL(string: "https://music.apple.com/in/album/test/123456"),
            isCloud: false,
            isDRMProtected: false,
            isVideo: false
        )

        let drmFairPlayFlag = AppleMusicRawTrack(
            persistentID: "3001",
            title: "Subscription Downloaded Track",
            artist: "Label Artist",
            album: "DRM Album",
            kind: "Apple Music AAC audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Apple Music/DRM/01 Track.movpkg"),
            isCloud: false,
            isDRMProtected: true,
            isVideo: false
        )

        let protectedM4P = AppleMusicRawTrack(
            persistentID: "3002",
            title: "Legacy Purchased DRM Track",
            artist: "2006 Artist",
            album: "Old Store Purchase",
            kind: "Protected AAC audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Old/01 Legacy.m4p"),
            isCloud: false,
            isDRMProtected: false,
            isVideo: false
        )

        let podcastItem = AppleMusicRawTrack(
            persistentID: "4001",
            title: "Episode 1",
            artist: "Podcast Host",
            album: "Show",
            mediaKind: .podcast,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Podcasts/ep1.mp3"),
            isCloud: false,
            isDRMProtected: false,
            isVideo: false
        )

        let folderPlaylist = AppleMusicRawPlaylist(
            persistentID: "PL_FOLDER",
            parentPersistentID: nil,
            name: "Jazz Lists",
            kind: .folder,
            isPrimary: false,
            isVisible: true,
            isSystemDistinguished: false,
            isLovedSongsPlaylist: false,
            itemPersistentIDs: []
        )

        let userPlaylist = AppleMusicRawPlaylist(
            persistentID: "PL_USER",
            parentPersistentID: "PL_FOLDER",
            name: "Late Night Miles",
            kind: .regular,
            isPrimary: false,
            isVisible: true,
            isSystemDistinguished: false,
            isLovedSongsPlaylist: false,
            itemPersistentIDs: ["1001", "2001", "3001", "1002"]
        )

        let lovedPlaylist = AppleMusicRawPlaylist(
            persistentID: "PL_LOVED",
            parentPersistentID: nil,
            name: "Favorite Songs",
            kind: .smart,
            isPrimary: false,
            isVisible: true,
            isSystemDistinguished: true,
            isLovedSongsPlaylist: true,
            itemPersistentIDs: ["1001"]
        )

        let masterLibrary = AppleMusicRawPlaylist(
            persistentID: "PL_MASTER",
            parentPersistentID: nil,
            name: "Library",
            kind: .regular,
            isPrimary: true,
            isVisible: true,
            isSystemDistinguished: true,
            isLovedSongsPlaylist: false,
            itemPersistentIDs: ["1001", "1002"]
        )

        let snapshot = AppleMusicLibrarySnapshot(
            applicationVersion: "1.5.2",
            mediaFolderLocation: URL(fileURLWithPath: "/Users/test/Music/Media"),
            items: [
                localFlac,
                localMP3WithComputedRating,
                cloudOnlyNilLoc,
                remoteURLTrack,
                drmFairPlayFlag,
                protectedM4P,
                podcastItem
            ],
            playlists: [masterLibrary, folderPlaylist, userPlaylist, lovedPlaylist]
        )

        let provider = StubAppleMusicProvider(result: .success(snapshot))
        let result = try AppleMusicDirectLibraryImporter.inspectDirect(provider: provider)

        XCTAssertFalse(result.usedXMLFallback)
        XCTAssertEqual(result.breakdown.playableLocalCount, 2)
        XCTAssertEqual(result.breakdown.cloudOnlySkippedCount, 2)
        XCTAssertEqual(result.breakdown.drmProtectedSkippedCount, 2)
        XCTAssertEqual(result.breakdown.nonMusicSkippedCount, 1)
        XCTAssertEqual(result.breakdown.skippedSubscriptionOrProtectedCount, 4)
        XCTAssertEqual(
            result.breakdown.plainSummary,
            "2 local songs ready, 4 subscription or copy-protected songs skipped — they can't be played here."
        )

        // Verify mapped tracks
        XCTAssertEqual(result.importResult.tracks.count, 2)
        let first = try XCTUnwrap(result.importResult.tracks.first(where: { $0.title == "So What" }))
        XCTAssertEqual(first.format, .alac)
        XCTAssertEqual(first.rating, 100)
        XCTAssertEqual(first.playCount, 42)
        XCTAssertEqual(first.skipCount, 3)
        XCTAssertEqual(first.dateAdded, added1)
        XCTAssertEqual(first.lastPlayed, lastPlayed1)
        XCTAssertTrue(first.isLoved)
        XCTAssertTrue(first.isHiRes)

        let second = try XCTUnwrap(result.importResult.tracks.first(where: { $0.title == "Freddie Freeloader" }))
        XCTAssertEqual(second.rating, 0, "Computed album ratings should not overwrite explicit track rating")
        XCTAssertEqual(second.playCount, 12)
        XCTAssertEqual(second.skipCount, 1)
        XCTAssertFalse(second.isLoved)

        // Verify playlist folder + user playlist (excluding Master & non-playable track IDs)
        XCTAssertEqual(result.importResult.folders.count, 1)
        XCTAssertEqual(result.importResult.folders.first?.name, "Jazz Lists")
        XCTAssertEqual(result.importResult.manualPlaylists.count, 1)
        let importedPL = try XCTUnwrap(result.importResult.manualPlaylists.first)
        XCTAssertEqual(importedPL.name, "Late Night Miles")
        XCTAssertEqual(importedPL.folderID, result.importResult.folders.first?.id)
        XCTAssertEqual(importedPL.trackIDs, [first.id, second.id])

        // Verify common parent folder calculation
        XCTAssertEqual(
            result.commonParentFolderURL?.path,
            "/Users/test/Music/Media/Miles Davis/Kind of Blue"
        )
    }

    func testPlaylistsThatAreNotTakenOverAsTheyAreAreNamed() {
        let snapshot = AppleMusicLibrarySnapshot(
            items: [
                AppleMusicRawTrack(persistentID: "1", title: "Mine", location: URL(fileURLWithPath: "/Music/Mine.mp3")),
                AppleMusicRawTrack(persistentID: "2", title: "Streamed", locationType: .remote, isCloud: true)
            ],
            playlists: [
                AppleMusicRawPlaylist(persistentID: "a", name: "Streamed only", itemPersistentIDs: ["2"]),
                AppleMusicRawPlaylist(persistentID: "b", name: "Best", kind: .smart, itemPersistentIDs: ["1", "2"]),
                AppleMusicRawPlaylist(persistentID: "c", name: "Empty")
            ]
        )
        let result = AppleMusicDirectLibraryImporter.convert(snapshot: snapshot).importResult
        XCTAssertEqual(result.manualPlaylists.map(\.name), ["Best", "Empty"])
        XCTAssertEqual(result.warnings.count, 2)
    }

    func testFallsBackCleanlyToLibraryXMLWhenDirectITLibraryFails() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-AppleMusicFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let xmlURL = tempDir.appendingPathComponent("Library.xml")
        let xmlString = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Tracks</key>
            <dict>
                <key>101</key>
                <dict>
                    <key>Track ID</key><integer>101</integer>
                    <key>Name</key><string>Blue in Green</string>
                    <key>Artist</key><string>Miles Davis</string>
                    <key>Album</key><string>Kind of Blue</string>
                    <key>Kind</key><string>Apple Lossless audio file</string>
                    <key>Location</key><string>file:///Users/test/Music/Jazz/03%20Blue%20in%20Green.m4a</string>
                    <key>Play Count</key><integer>19</integer>
                    <key>Skip Count</key><integer>2</integer>
                    <key>Rating</key><integer>80</integer>
                </dict>
                <key>102</key>
                <dict>
                    <key>Track ID</key><integer>102</integer>
                    <key>Name</key><string>Cloud Stream</string>
                    <key>Artist</key><string>Remote Artist</string>
                    <key>Kind</key><string>Apple Music AAC audio file</string>
                    <key>Track Type</key><string>Remote</string>
                </dict>
                <key>103</key>
                <dict>
                    <key>Track ID</key><integer>103</integer>
                    <key>Name</key><string>Protected Old Track</string>
                    <key>Artist</key><string>DRM Artist</string>
                    <key>Kind</key><string>Protected AAC audio file</string>
                    <key>Protected</key><true/>
                    <key>Location</key><string>file:///Users/test/Music/Old/01%20Protected.m4p</string>
                </dict>
            </dict>
            <key>Playlists</key>
            <array>
                <dict>
                    <key>Name</key><string>Favorites XML</string>
                    <key>Playlist Items</key>
                    <array>
                        <dict><key>Track ID</key><integer>101</integer></dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """
        try xmlString.write(to: xmlURL, atomically: true, encoding: .utf8)

        let failingProvider = StubAppleMusicProvider(result: .failure(StubError.unavailable))
        let result = try AppleMusicDirectLibraryImporter.importWithXMLFallback(
            provider: failingProvider,
            fallbackXMLURL: xmlURL
        )

        XCTAssertTrue(result.usedXMLFallback)
        XCTAssertEqual(result.importResult.tracks.count, 1)
        XCTAssertEqual(result.importResult.tracks.first?.title, "Blue in Green")
        XCTAssertEqual(result.importResult.tracks.first?.playCount, 19)
        XCTAssertEqual(result.importResult.tracks.first?.skipCount, 2)
        XCTAssertEqual(result.importResult.tracks.first?.rating, 80)
        XCTAssertEqual(result.importResult.manualPlaylists.count, 1)
        XCTAssertEqual(result.importResult.manualPlaylists.first?.name, "Favorites XML")
        XCTAssertEqual(result.breakdown.playableLocalCount, 1)
        XCTAssertEqual(result.breakdown.cloudOnlySkippedCount, 1)
        XCTAssertEqual(result.breakdown.drmProtectedSkippedCount, 1)
        XCTAssertEqual(
            result.breakdown.plainSummary,
            "1 local song ready, 2 subscription or copy-protected songs skipped — they can't be played here."
        )
    }

    func testCommonParentFolderAcrossMultipleNestedSubfolders() throws {
        let t1 = AppleMusicRawTrack(
            persistentID: "1",
            title: "A",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Volumes/Audio/Music/ArtistA/Album1/01.flac")
        )
        let t2 = AppleMusicRawTrack(
            persistentID: "2",
            title: "B",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Volumes/Audio/Music/ArtistB/Album2/02.flac")
        )
        let snapshot = AppleMusicLibrarySnapshot(
            applicationVersion: "1.5",
            mediaFolderLocation: nil,
            items: [t1, t2],
            playlists: []
        )
        let result = try AppleMusicDirectLibraryImporter.inspectDirect(
            provider: StubAppleMusicProvider(result: .success(snapshot))
        )
        XCTAssertEqual(result.commonParentFolderURL?.path, "/Volumes/Audio/Music")
    }

    func testNeedsSandboxFolderAccessDetectsReadableVsUnreadableLocalPaths() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-AccessCheck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let readableFile = tempDir.appendingPathComponent("readable.flac")
        try Data("test".utf8).write(to: readableFile)

        let readableSnapshot = AppleMusicLibrarySnapshot(
            items: [
                AppleMusicRawTrack(
                    persistentID: "1",
                    title: "Readable",
                    mediaKind: .song,
                    locationType: .file,
                    location: readableFile
                )
            ]
        )
        let readableResult = try AppleMusicDirectLibraryImporter.inspectDirect(
            provider: StubAppleMusicProvider(result: .success(readableSnapshot))
        )
        XCTAssertFalse(readableResult.needsSandboxFolderAccess())

        let missingSnapshot = AppleMusicLibrarySnapshot(
            items: [
                AppleMusicRawTrack(
                    persistentID: "2",
                    title: "UnreadableInSandbox",
                    mediaKind: .song,
                    locationType: .file,
                    location: URL(fileURLWithPath: "/nonexistent/sandbox-blocked/track.m4a")
                )
            ]
        )
        let blockedResult = try AppleMusicDirectLibraryImporter.inspectDirect(
            provider: StubAppleMusicProvider(result: .success(missingSnapshot))
        )
        XCTAssertTrue(blockedResult.needsSandboxFolderAccess())
    }

    func testH3ClassifiesLocalFileWithICloudFlagAsPlayableLocalUnlessDRMProtected() {
        let localPlusICloud = AppleMusicRawTrack(
            persistentID: "5001",
            title: "Matched Local Song",
            artist: "Miles Davis",
            album: "Kind of Blue",
            kind: "Matched AAC audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Matched/01 So What.m4a"),
            isCloud: true,
            isDRMProtected: false,
            isVideo: false
        )
        XCTAssertEqual(
            AppleMusicDirectLibraryImporter.classify(localPlusICloud),
            .playableLocal(filePath: "/Users/test/Music/Media/Matched/01 So What.m4a")
        )

        let cloudWithoutLocalFile = AppleMusicRawTrack(
            persistentID: "5002",
            title: "Cloud Only Song",
            artist: "Miles Davis",
            album: "Kind of Blue",
            kind: "Matched AAC audio file",
            mediaKind: .song,
            locationType: .remote,
            location: nil,
            isCloud: true,
            isDRMProtected: false,
            isVideo: false
        )
        XCTAssertEqual(
            AppleMusicDirectLibraryImporter.classify(cloudWithoutLocalFile),
            .skippedCloudOnly
        )

        let localCloudDRM = AppleMusicRawTrack(
            persistentID: "5003",
            title: "Subscription Download",
            artist: "Label Artist",
            album: "Streaming",
            kind: "Apple Music AAC audio file",
            mediaKind: .song,
            locationType: .file,
            location: URL(fileURLWithPath: "/Users/test/Music/Media/Sub/01.movpkg"),
            isCloud: true,
            isDRMProtected: true,
            isVideo: false
        )
        XCTAssertEqual(
            AppleMusicDirectLibraryImporter.classify(localCloudDRM),
            .skippedDRMProtected
        )
    }
}
