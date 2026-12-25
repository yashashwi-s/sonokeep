import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Target: SonoKeepIntegrationsTests. Two sync targets (or two Macs) use the same drive, and removing songs is off, as it is
/// for new drives. Red now: the list on the drive is taken for the own one, whoever wrote it.
final class TwoProfilesOnOneDriveTests: XCTestCase {
    private let engine = PortableFolderSyncEngine()
    private var folder: URL!
    private var drive: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_two_profiles_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The engine copies originals as they are, so any bytes will do.
    private func song(_ title: String, number: Int) throws -> Track {
        let file = folder.appendingPathComponent("\(title).wav")
        let bytes = Data("sound of \(title)".utf8)
        try bytes.write(to: file)
        return Track(
            filePath: file.path, fileSize: Int64(bytes.count), format: .wav, durationSeconds: 1, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: number
        )
    }

    private func profile(template: String = "Music/{albumartist}/{album}/{track:02} {title}", removing: Bool = false) -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.folderTemplate = template
        profile.pruneRemovedSonoKeepFiles = removing
        profile.artworkPolicy.writeFolderCoverJPG = false
        return profile
    }

    private func sync(_ profile: PortableSyncProfile, _ tracks: [Track], list: String) async throws {
        let spec = PortablePlaylistExportSpec(name: list, trackIDs: tracks.map(\.id))
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [spec], destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
    }

    private func isThere(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: drive.appendingPathComponent(path).path)
    }

    /// The second round matters: a repair that only looks at who synced last would delete the list one sync later.
    func testTheSecondProfileKeepsThePlaylistOfTheFirst() async throws {
        let one = try song("One", number: 1), two = try song("Two", number: 2)
        let first = profile(), second = profile()
        XCTAssertNotEqual(first.id, second.id)
        try await sync(first, [one], list: "Running")
        for round in 1...2 {
            try await sync(second, [two], list: "Car")
            XCTAssertTrue(isThere("Playlists/Running.m3u8"), "Playlist of the other profile deleted, round \(round)")
            XCTAssertTrue(isThere("Playlists/Car.m3u8"))
            XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"))
        }
    }

    /// The same song is wanted by both, in other folders (a car drive has no "Music" folder).
    func testTheSecondProfileKeepsTheSongFileOfTheFirst() async throws {
        let one = try song("One", number: 1)
        try await sync(profile(), [one], list: "Running")
        try await sync(profile(template: "{albumartist}/{album}/{track:02} {title}"), [one], list: "Car")
        XCTAssertTrue(isThere("Artist/Album/01 One.wav"))
        XCTAssertTrue(isThere("Music/Artist/Album/01 One.wav"), "Removing is off, and the first profile still wants this file")
    }

    /// "No longer selected" is not true for songs that another profile put there.
    func testRemovingTakesOnlySongsOfTheOwnProfile() async throws {
        let one = try song("One", number: 1), two = try song("Two", number: 2)
        try await sync(profile(), [one], list: "Running")
        let plan = engine.planSync(profile: profile(removing: true), tracks: [two], playlists: [], destinationURL: drive)
        XCTAssertEqual(plan.removeCount, 0)
    }

    /// A guard: green now, and it has to stay green. The own playlist goes when it is no longer chosen.
    func testTheOwnOldPlaylistIsStillRemoved() async throws {
        let one = try song("One", number: 1)
        let own = profile()
        try await sync(own, [one], list: "Old")
        try await sync(own, [one], list: "New")
        XCTAssertFalse(isThere("Playlists/Old.m3u8"))
        XCTAssertTrue(isThere("Playlists/New.m3u8"))
    }
}
