import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// Several sync targets, several Macs and the version before this one share the folder of a drive.
final class SharedDriveTests: XCTestCase {
    private let engine = PortableFolderSyncEngine()
    private var folder: URL!
    private var drive: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_shared_drive_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ title: String, number: Int, content: String? = nil) throws -> Track {
        let file = folder.appendingPathComponent("\(title).flac")
        try Data((content ?? "sound of \(title)").utf8).write(to: file)
        return Track(
            filePath: file.path, format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: number
        )
    }

    /// One second of a tone. A song that is converted has to be real: Apple's converter refuses anything else.
    private func realSong(_ title: String, number: Int) throws -> Track {
        func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        var sound = Data()
        for frame in 0..<44_100 {
            let sample = little(Int(8_000 * sin(Double(frame) * 0.0627)), 2)
            sound += sample + sample
        }
        var data = Data("RIFF".utf8) + little(36 + sound.count, 4) + Data("WAVEfmt ".utf8) + little(16, 4)
        data += little(1, 2) + little(2, 2) + little(44_100, 4) + little(176_400, 4) + little(4, 2) + little(16, 2)
        data += Data("data".utf8) + little(sound.count, 4) + sound
        let file = folder.appendingPathComponent("\(title).wav")
        try data.write(to: file)
        return Track(
            filePath: file.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: number
        )
    }

    private func profile(_ rule: PortableTranscodeRule = .keepOriginal, removing: Bool = false) -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = rule
        profile.pruneRemovedSonoKeepFiles = removing
        profile.artworkPolicy.writeFolderCoverJPG = false
        return profile
    }

    @discardableResult
    private func sync(
        _ profile: PortableSyncProfile, _ tracks: [Track], list: String, otherTargets: Set<UUID>? = nil
    ) async throws -> PortableSyncReport {
        let spec = PortablePlaylistExportSpec(name: list, trackIDs: tracks.map(\.id))
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [spec], destinationURL: drive, otherTargets: otherTargets)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
        return report
    }

    private func songsThere() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: drive.path)
            .filter { ["flac", "m4a", "wav"].contains(($0 as NSString).pathExtension) }
            .map { ($0 as NSString).lastPathComponent }.sorted()
    }

    private func text(_ path: String) -> String {
        (try? String(contentsOf: drive.appendingPathComponent(path), encoding: .utf8)) ?? "(not there)"
    }

    /// The list as version 1.0 knows it. It writes back only this, and no second copy.
    private struct ListOfVersionOne: Codable {
        var schemaVersion: Int
        var profileID: UUID
        var deviceKind: PortableDeviceKind
        var lastSyncedAt: Date
        var entries: [String: SyncedTrackRecord]
        var playlistPaths: [String]
        var coverPaths: [String]
    }

    private func versionOneSyncs(as id: UUID) throws {
        let url = drive.appendingPathComponent(PortableSyncManifest.filename)
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
        var list = try decoder.decode(ListOfVersionOne.self, from: Data(contentsOf: url))
        list.profileID = id
        try encoder.encode(list).write(to: url)
    }

    /// Version 1.0 reads the list of the last target and drops the others when it writes.
    func testASyncWithVersionOneInBetweenDoublesNothing() async throws {
        let one = try song("One", number: 1), two = try song("Two", number: 2)
        let first = profile(removing: true), second = profile(removing: true)
        try await sync(first, [one], list: "Running")
        try await sync(second, [two], list: "Car")
        try versionOneSyncs(as: second.id)
        XCTAssertEqual(engine.readManifest(at: drive)?.state(for: first.id)?.entries.count, 1)
        for round in 1...2 {
            let firstReport = try await sync(first, [one], list: "Running")
            let secondReport = try await sync(second, [two], list: "Car")
            XCTAssertEqual(firstReport.copiedCount + secondReport.copiedCount, 0, "round \(round)")
            XCTAssertEqual(firstReport.removedCount + secondReport.removedCount, 0, "round \(round)")
        }
        XCTAssertEqual(try songsThere(), ["01 One.flac", "02 Two.flac"])
        XCTAssertEqual(text("Playlists/Running.m3u8").contains("One.flac"), true)
        XCTAssertEqual(text("Playlists/Car.m3u8").contains("Two.flac"), true)
    }

    /// Both have a playlist of that name, with other songs.
    func testPlaylistsOfTheSameNameDoNotReplaceEachOther() async throws {
        let one = try song("One", number: 1), two = try song("Two", number: 2)
        let first = profile(), second = profile()
        for round in 1...2 {
            try await sync(first, [one], list: "Favorites")
            try await sync(second, [two], list: "Favorites")
            XCTAssertTrue(text("Playlists/Favorites.m3u8").contains("One.flac"), "round \(round)")
            XCTAssertTrue(text("Playlists/Favorites (2).m3u8").contains("Two.flac"), "round \(round)")
        }
    }

    /// One playlist in both targets of a Mac stays one file, also after it changed.
    func testOnePlaylistInTwoTargetsIsOneFile() async throws {
        let one = try song("One", number: 1), two = try song("Two", number: 2)
        let first = profile(), second = profile()
        for songs in [[one], [one, two]] {
            try await sync(first, songs, list: "Favorites")
            try await sync(second, songs, list: "Favorites")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("Playlists").path), ["Favorites.m3u8"])
        }
    }

    /// "Keep original" and "16/44.1" both copy a CD-quality file as it is.
    func testAFileThatNeitherTargetConvertsIsThereOnce() async throws {
        let one = try song("One", number: 1)
        try await sync(profile(), [one], list: "A")
        let report = try await sync(profile(.transcodeHiResToALAC16_44), [one], list: "B")
        XCTAssertEqual(report.copiedCount, 0)
        XCTAssertEqual(try songsThere(), ["01 One.flac"])
    }

    /// The first target changes its format. The second still gets the one it asked for.
    func testAnotherFormatForASharedFileIsNoticedByTheOtherTarget() async throws {
        let one = try realSong("One", number: 1)
        var first = profile(.transcodeLosslessToAAC(bitrateKbps: 256))
        let second = profile(.transcodeLosslessToAAC(bitrateKbps: 256))
        try await sync(first, [one], list: "A")
        try await sync(second, [one], list: "B")
        first.transcodeRule = .transcodeLosslessToAAC(bitrateKbps: 128)
        for _ in 1...2 {
            try await sync(first, [one], list: "A")
            try await sync(second, [one], list: "B")
        }
        XCTAssertEqual(try songsThere(), ["01 One (2).m4a", "01 One.m4a"])
        let last = try await sync(second, [one], list: "B")
        XCTAssertEqual(last.transcodedCount, 0)
        #if canImport(AudioToolbox)
        for name in try songsThere() {
            let copy = try MetadataIO.readTrack(at: drive.appendingPathComponent("Music/Artist/Album/\(name)")).track
            XCTAssertEqual(copy.format, .aac, name)
            XCTAssertEqual(copy.durationSeconds, 1, accuracy: 0.2, name)
        }
        #endif
    }

    /// Two Macs have different songs under the same names. The first one is replaced once and then gets a place of its own.
    func testSongsOfTwoMacsWithTheSameNameEndUpBesideEachOther() async throws {
        let one = try song("One", number: 1, content: "this Mac")
        let other = folder.appendingPathComponent("other.flac")
        try Data("the other Mac, longer".utf8).write(to: other)
        let two = Track(
            filePath: other.path, format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        let first = profile(), second = profile()
        try await sync(first, [one], list: "A")
        try await sync(second, [two], list: "B")
        for round in 1...2 {
            let firstReport = try await sync(first, [one], list: "A")
            let secondReport = try await sync(second, [two], list: "B")
            XCTAssertEqual(firstReport.copiedCount + secondReport.copiedCount, round == 1 ? 1 : 0)
            XCTAssertEqual(text("Music/Artist/Album/01 One (2).flac"), "this Mac")
            XCTAssertEqual(text("Music/Artist/Album/01 One.flac"), "the other Mac, longer")
        }
    }

    /// The song was edited in the library only, between the syncs of two targets of one Mac.
    func testAnEditBetweenTwoTargetsDoublesNothing() async throws {
        var one = try song("One", number: 1)
        one.userEditedFields = [TrackMetadataField.comment.rawValue]
        one.tagsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try await sync(profile(), [one], list: "A")
        one.tagsUpdatedAt = Date(timeIntervalSince1970: 2_000)
        try await sync(profile(), [one], list: "B")
        XCTAssertEqual(try songsThere(), ["01 One.flac"])
    }

    /// The target was removed from the list of devices and added again, so it has another number.
    func testATargetAddedAgainGoesOnWhereItWas() async throws {
        let one = try realSong("One", number: 1), two = try song("Two", number: 2)
        let old = profile(), other = profile()
        try await sync(old, [one, two], list: "Mix")
        try await sync(other, [two], list: "Other")
        let new = profile(.transcodeLosslessToAAC(bitrateKbps: 256))
        try await sync(new, [one], list: "Mix", otherTargets: [other.id])
        XCTAssertEqual(try songsThere(), ["01 One.m4a", "02 Two.flac"])
        XCTAssertTrue(text("Playlists/Mix.m3u8").contains("One.m4a"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("Playlists").path).sorted(), ["Mix.m3u8", "Other.m3u8"])
        XCTAssertNil(engine.readManifest(at: drive)?.state(for: old.id))
        XCTAssertNotNil(engine.readManifest(at: drive)?.state(for: other.id))
    }

    /// The date on the page is that of the own last sync, not of another target.
    func testTheLastSyncIsTheOwnOne() async throws {
        let one = try song("One", number: 1)
        try await sync(profile(), [one], list: "A")
        let plan = engine.planSync(profile: profile(), tracks: [one], playlists: [], destinationURL: drive)
        XCTAssertNil(plan.lastOwnSync)
        let mine = profile()
        try await sync(mine, [one], list: "B")
        XCTAssertNotNil(engine.planSync(profile: mine, tracks: [one], playlists: [], destinationURL: drive).lastOwnSync)
    }

    /// The bar of the drive showed what the next sync writes as "Music", so it said 0 when every song was there.
    func testTheDriveKnowsWhatItsSongsTake() async throws {
        let one = try song("One", number: 1, content: "1234567890"), two = try song("Two", number: 2, content: "12345")
        let mine = profile()
        func taken(_ tracks: [Track]) -> Int64 {
            engine.planSync(profile: mine, tracks: tracks, playlists: [], destinationURL: drive).syncedBytesOnDrive
        }
        XCTAssertEqual(taken([one, two]), 0)
        try await sync(mine, [one, two], list: "A")
        XCTAssertEqual(taken([one, two]), 15)
        XCTAssertEqual(taken([one]), 15, "Not chosen any more, but still there")
        // Another target shares one of the files.
        try await sync(profile(), [one], list: "B")
        XCTAssertEqual(taken([one, two]), 15)
    }
}
