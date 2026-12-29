import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class PortableDriveMultiProfileTests: XCTestCase {
    private let engine = PortableFolderSyncEngine()
    private var folder: URL!
    private var drive: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_multi_profile_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeValidWAVData(tag: String, sampleCount: Int = 4410) -> Data {
        let channels: UInt16 = 1
        let sampleRate: UInt32 = 44_100
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(sampleCount * Int(blockAlign))
        let riffSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        var leRiff = riffSize.littleEndian
        data.append(Data(bytes: &leRiff, count: 4))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        data.append(Data(bytes: &fmtSize, count: 4))
        var pcm = UInt16(1).littleEndian
        data.append(Data(bytes: &pcm, count: 2))
        var ch = channels.littleEndian
        data.append(Data(bytes: &ch, count: 2))
        var sr = sampleRate.littleEndian
        data.append(Data(bytes: &sr, count: 4))
        var br = byteRate.littleEndian
        data.append(Data(bytes: &br, count: 4))
        var ba = blockAlign.littleEndian
        data.append(Data(bytes: &ba, count: 2))
        var bps = bitsPerSample.littleEndian
        data.append(Data(bytes: &bps, count: 2))
        data.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        data.append(Data(bytes: &ds, count: 4))

        let seed = UInt16(tag.utf8.reduce(0, { ($0 &+ Int($1)) & 0xFF }))
        var samples = Data(capacity: Int(dataSize))
        for i in 0..<sampleCount {
            var sample = Int16(truncatingIfNeeded: (i &* 37 &+ Int(seed)) % 1000).littleEndian
            samples.append(Data(bytes: &sample, count: 2))
        }
        data.append(samples)
        return data
    }

    private func song(_ title: String, number: Int, in subdir: String? = nil) throws -> Track {
        let dir: URL
        if let subdir {
            dir = folder.appendingPathComponent(subdir, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } else {
            dir = folder
        }
        let file = dir.appendingPathComponent("\(title).wav")
        let bytes = makeValidWAVData(tag: "\(title)-\(number)")
        try bytes.write(to: file)
        return Track(
            filePath: file.path,
            fileSize: Int64(bytes.count),
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 1,
            durationSeconds: 0.1,
            isLossless: true,
            title: title,
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"],
            trackNumber: number
        )
    }

    private func profile(
        template: String = "Music/{albumartist}/{album}/{track:02} {title}",
        removing: Bool = false,
        rule: PortableTranscodeRule = .keepOriginal,
        writeCover: Bool = false
    ) -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.folderTemplate = template
        profile.pruneRemovedSonoKeepFiles = removing
        profile.transcodeRule = rule
        profile.artworkPolicy.writeFolderCoverJPG = writeCover
        return profile
    }

    @discardableResult
    private func sync(
        _ profile: PortableSyncProfile,
        _ tracks: [Track],
        lists: [(String, [UUID])]
    ) async throws -> PortableSyncReport {
        let specs = lists.map { PortablePlaylistExportSpec(name: $0.0, trackIDs: $0.1) }
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: specs, destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
        return report
    }

    private func isThere(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: drive.appendingPathComponent(path).path)
    }

    func testSecondProfileKeepsFirstProfilesPlaylistAcrossMultipleRounds() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let first = profile()
        let second = profile()
        XCTAssertNotEqual(first.id, second.id)

        try await sync(first, [one], lists: [("Running", [one.id])])
        for round in 1...2 {
            try await sync(second, [two], lists: [("Car", [two.id])])
            XCTAssertTrue(isThere("Playlists/Running.m3u8"), "First profile playlist deleted in round \(round)")
            XCTAssertTrue(isThere("Playlists/Car.m3u8"), "Second profile playlist missing in round \(round)")
            XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"), "First profile song missing in round \(round)")
            XCTAssertTrue(isThere("Music/Artist/Album/02 Two.wav"), "Second profile song missing in round \(round)")
        }
    }

    func testSecondProfileKeepsFirstProfilesSongInDifferentFolderTemplate() async throws {
        let one = try song("One", number: 1)
        try await sync(profile(), [one], lists: [("Running", [one.id])])
        try await sync(
            profile(template: "{albumartist}/{album}/{track:02} {title}"),
            [one],
            lists: [("Car", [one.id])]
        )
        XCTAssertTrue(isThere("Artist/Album/01 One.wav"))
        XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"))
    }

    func testPruningOnlyRemovesOwnProfilesSongsAndPlaylists() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let first = profile(removing: true)
        let second = profile(removing: true)

        try await sync(first, [one], lists: [("Running", [one.id])])
        let plan = engine.planSync(
            profile: second,
            tracks: [two],
            playlists: [PortablePlaylistExportSpec(name: "Car", trackIDs: [two.id])],
            destinationURL: drive
        )
        XCTAssertEqual(plan.removeCount, 0)

        let report = try await engine.executeSync(plan: plan, profile: second, destinationURL: drive)
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertEqual(report.removedCount, 0)
        XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"))
        XCTAssertTrue(isThere("Playlists/Running.m3u8"))
        XCTAssertTrue(isThere("Music/Artist/Album/02 Two.wav"))
        XCTAssertTrue(isThere("Playlists/Car.m3u8"))
    }

    func testOwnOldPlaylistIsStillRemovedWhileOtherProfilesStayIntact() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let three = try song("Three", number: 3)
        let profileA = profile(removing: true)
        let profileB = profile(removing: true)

        // A -> B -> B -> A roundtrip
        try await sync(profileA, [one], lists: [("Running", [one.id])])
        try await sync(profileB, [two], lists: [("Car", [two.id])])
        try await sync(profileB, [two], lists: [("Car", [two.id])])

        let returnReport = try await sync(profileA, [one, three], lists: [("Trail", [one.id, three.id])])
        XCTAssertEqual(returnReport.skippedCount, 1, "Profile A should skip its already-synced song on return")
        XCTAssertEqual(returnReport.copiedCount, 1)
        XCTAssertFalse(isThere("Playlists/Running.m3u8"), "Profile A's own replaced playlist should be removed")
        XCTAssertTrue(isThere("Playlists/Trail.m3u8"))
        XCTAssertTrue(isThere("Playlists/Car.m3u8"), "Profile B's playlist must remain intact")
        XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"))
        XCTAssertTrue(isThere("Music/Artist/Album/02 Two.wav"))
        XCTAssertTrue(isThere("Music/Artist/Album/03 Three.wav"))
    }

    func testLegacySingleProfileManifestWithoutOtherProfilesFieldIsPreserved() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let legacyProfileID = UUID()

        // Plant a v1.0-style manifest with no `otherProfiles` field.
        let legacySongRel = "Music/Artist/Album/01 One.wav"
        let legacySongURL = drive.appendingPathComponent(legacySongRel)
        try FileManager.default.createDirectory(at: legacySongURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: URL(fileURLWithPath: one.filePath)).write(to: legacySongURL)

        let legacyPLRel = "Playlists/Legacy.m3u8"
        let legacyPLURL = drive.appendingPathComponent(legacyPLRel)
        try FileManager.default.createDirectory(at: legacyPLURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#EXTM3U\n../\(legacySongRel)\n".utf8).write(to: legacyPLURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: one.filePath)
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "profileID": "\(legacyProfileID.uuidString)",
          "deviceKind": "usbDrive",
          "lastSyncedAt": "2026-01-01T00:00:00Z",
          "entries": {
            "\(one.id.uuidString)": {
              "trackID": "\(one.id.uuidString)",
              "relativePath": "\(legacySongRel)",
              "sourceFileSize": \(one.fileSize),
              "sourceModifiedEpoch": \(mtime),
              "transcodeRuleKey": "original",
              "syncedByteSize": \(one.fileSize)
            }
          },
          "playlistPaths": ["\(legacyPLRel)"],
          "coverPaths": []
        }
        """
        try Data(legacyJSON.utf8).write(to: drive.appendingPathComponent(PortableSyncManifest.filename))

        // Profile B syncs with pruning enabled: must preserve legacy Profile A's song and playlist.
        let profileB = profile(removing: true)
        try await sync(profileB, [two], lists: [("Car", [two.id])])

        XCTAssertTrue(isThere(legacySongRel))
        XCTAssertTrue(isThere(legacyPLRel))
        XCTAssertTrue(isThere("Music/Artist/Album/02 Two.wav"))
        XCTAssertTrue(isThere("Playlists/Car.m3u8"))

        // Top-level manifest stays on last-synced profile (Profile B); legacy profile is preserved in otherProfiles.
        let manifest = try XCTUnwrap(engine.readManifest(at: drive))
        XCTAssertEqual(manifest.profileID, profileB.id)
        XCTAssertEqual(manifest.entries.keys.sorted(), [two.id.uuidString])
        let legacyState = try XCTUnwrap(manifest.state(for: legacyProfileID))
        XCTAssertEqual(legacyState.entries.keys.sorted(), [one.id.uuidString])
        XCTAssertEqual(legacyState.playlistPaths, [legacyPLRel])
    }

    func testSameDestinationPathInDifferentFormatDoesNotOverwriteOtherProfile() async throws {
        let one = try song("One", number: 1)
        let profileA = profile(rule: .transcodeLosslessToAAC(bitrateKbps: 256))
        let profileB = profile(rule: .transcodeLosslessToAAC(bitrateKbps: 128))

        let reportA = try await sync(profileA, [one], lists: [("HiFi", [one.id])])
        XCTAssertEqual(reportA.transcodedCount, 1)
        let firstPath = "Music/Artist/Album/01 One.m4a"
        XCTAssertTrue(isThere(firstPath))
        let firstBytes = try Data(contentsOf: drive.appendingPathComponent(firstPath))

        let reportB = try await sync(profileB, [one], lists: [("Compact", [one.id])])
        XCTAssertEqual(reportB.transcodedCount, 1)
        let secondPath = "Music/Artist/Album/01 One (2).m4a"
        XCTAssertTrue(isThere(firstPath), "First profile's AAC 256 file must stay intact")
        XCTAssertTrue(isThere(secondPath), "Second profile's AAC 128 file should disambiguate cleanly")
        XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent(firstPath)), firstBytes)

        // Second sync of Profile B skips its already-disambiguated file without re-transcoding.
        let repeatB = try await sync(profileB, [one], lists: [("Compact", [one.id])])
        XCTAssertEqual(repeatB.skippedCount, 1)
        XCTAssertEqual(repeatB.transcodedCount, 0)
    }

    func testSharedSamePathFileIsKeptUntilLastOwningProfilePrunesIt() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let profileA = profile(removing: true)
        let profileB = profile(removing: true)

        try await sync(profileA, [one], lists: [("A", [one.id])])
        // Profile B wants the exact same untouched file at the exact same path -> adopts without re-copying.
        let bFirst = try await sync(profileB, [one, two], lists: [("B", [one.id, two.id])])
        XCTAssertEqual(bFirst.skippedCount, 1)
        XCTAssertEqual(bFirst.copiedCount, 1)

        // Profile B drops `one`: file MUST remain on disk because Profile A still owns it.
        let bDrop = try await sync(profileB, [two], lists: [("B", [two.id])])
        XCTAssertEqual(bDrop.removedCount, 0)
        XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"))

        // Now Profile A also drops `one`: no profile owns it anymore, so it IS pruned.
        let aDrop = try await sync(profileA, [], lists: [])
        XCTAssertEqual(aDrop.removedCount, 1)
        XCTAssertFalse(isThere("Music/Artist/Album/01 One.wav"))
        XCTAssertTrue(isThere("Music/Artist/Album/02 Two.wav"))
    }

    func testCoverArtOwnedByOtherProfileIsNotPruned() async throws {
        let two = try song("Two", number: 2, in: "AlbumSrc")
        let profileA = profile(removing: true, writeCover: true)
        let profileB = profile(removing: true, writeCover: true)

        let albumDir = drive.appendingPathComponent("Music/Artist/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        let coverRel = "Music/Artist/Album/cover.jpg"
        let coverURL = drive.appendingPathComponent(coverRel)
        try Data("SHARED_COVER".utf8).write(to: coverURL)

        let trackRel = "Music/Artist/Album/02 Two.wav"
        try Data(contentsOf: URL(fileURLWithPath: two.filePath)).write(to: drive.appendingPathComponent(trackRel))

        let manifest = PortableSyncManifest(
            profileID: profileB.id,
            deviceKind: .usbDrive,
            entries: [
                two.id.uuidString: SyncedTrackRecord(
                    trackID: two.id,
                    relativePath: trackRel,
                    sourceFileSize: two.fileSize,
                    sourceModifiedEpoch: 0,
                    transcodeRuleKey: "original",
                    artworkHash: nil,
                    syncedByteSize: two.fileSize
                )
            ],
            playlistPaths: [],
            coverPaths: [coverRel],
            otherProfiles: [
                profileA.id.uuidString: PortableSyncProfileState(
                    profileID: profileA.id,
                    deviceKind: .usbDrive,
                    entries: [:],
                    playlistPaths: [],
                    coverPaths: [coverRel]
                )
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: drive.appendingPathComponent(PortableSyncManifest.filename))

        // Profile B removes its last song in the folder, leaving only cover.jpg:
        // because Profile A still lists cover.jpg in its coverPaths, it must NOT be pruned.
        let dropReport = try await sync(profileB, [], lists: [])
        XCTAssertEqual(dropReport.removedCount, 1)
        XCTAssertFalse(isThere(trackRel))
        XCTAssertTrue(isThere(coverRel), "cover.jpg still listed by another profile must not be pruned")
    }

    func testJournalReplayPreservesPreviousProfileInOtherProfiles() async throws {
        let one = try song("One", number: 1)
        let two = try song("Two", number: 2)
        let profileA = profile()
        let profileB = profile()

        try await sync(profileA, [one], lists: [("Running", [one.id])])

        // Simulate a mid-sync crash of Profile B that left a journal entry before a manifest checkpoint.
        let journalLine = """
        {"kind":"upsert","profileID":"\(profileB.id.uuidString)","deviceKind":"usbDrive","trackID":"\(two.id.uuidString)","record":{"trackID":"\(two.id.uuidString)","relativePath":"Music/Artist/Album/02 Two.wav","sourceFileSize":\(two.fileSize),"sourceModifiedEpoch":1234,"transcodeRuleKey":"original","syncedByteSize":\(two.fileSize)},"timestamp":"2026-06-01T00:00:00Z"}\n
        """
        try Data(journalLine.utf8).write(to: drive.appendingPathComponent(PortableSyncManifest.journalFilename))

        let replayed = try XCTUnwrap(engine.readManifest(at: drive))
        XCTAssertEqual(replayed.profileID, profileB.id)
        XCTAssertEqual(replayed.entries[two.id.uuidString]?.relativePath, "Music/Artist/Album/02 Two.wav")
        let stateA = try XCTUnwrap(replayed.state(for: profileA.id))
        XCTAssertEqual(stateA.entries[one.id.uuidString]?.relativePath, "Music/Artist/Album/01 One.wav")
        XCTAssertEqual(stateA.playlistPaths, ["Playlists/Running.m3u8"])
    }
}
