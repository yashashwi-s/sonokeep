import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// The cover.jpg SonoKeep puts beside the songs on a drive. One that somebody put there instead is not SonoKeep's any more.
final class DriveCoverTests: XCTestCase {
    private let engine = PortableFolderSyncEngine()
    private var folder: URL!
    private var drive: URL!
    private let own = Data("a picture somebody chose".utf8)
    private static let red = "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR42mM4ISeHFTEMLQkAkL9BAc9woTwAAAAASUVORK5CYII="
    private static let colors = "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAoklEQVR42h2OMQqDQBBFPwiCIAhC6qkCgm3qOYAQSGU3ZxCsLOYYWznkIA57kWm28iBh034+7z0AIIABARQwwIHAfyZ6Mi1Cm1IyupxKUFPPxAtzEi7Kk/HunIPbiiDZWIrIWyWbzC5nSFfBpIl1Es2qH9Pb9Qjtq47sYtvFZrXb7Ou2hg01grywZ/FT/TBf3V/hY02jaDhaiU6jtxg8xojHDxvgSZEuDsPKAAAAAElFTkSuQmCC"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_drive_cover_\(UUID().uuidString)", isDirectory: true)
        drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private var coverOnDrive: URL { drive.appendingPathComponent("Music/Artist/Album/cover.jpg") }

    private func song(cover: String) throws -> Track {
        let file = folder.appendingPathComponent("One.flac")
        try Data(("sound of " + cover).utf8).write(to: file)
        try XCTUnwrap(Data(base64Encoded: cover)).write(to: folder.appendingPathComponent("cover.jpg"))
        var track = Track(
            filePath: file.path, format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: "One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1
        )
        track.artworkHash = cover
        return track
    }

    private func profile() -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.pruneRemovedSonoKeepFiles = true
        return profile
    }

    private func sync(_ profile: PortableSyncProfile, _ tracks: [Track]) async throws {
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [], destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
    }

    func testACoverSomebodyPutThereStays() async throws {
        let profile = profile()
        var one = try song(cover: Self.red)
        try await sync(profile, [one])
        XCTAssertNotNil(try? Data(contentsOf: coverOnDrive), "SonoKeep wrote its own")
        try own.write(to: coverOnDrive)

        // The album gets another cover in the library.
        let id = one.id
        one = try song(cover: Self.colors)
        one.id = id
        try await sync(profile, [one])
        XCTAssertEqual(try? Data(contentsOf: coverOnDrive), own)
        // Its songs are taken off the drive.
        try await sync(profile, [])
        XCTAssertEqual(try? Data(contentsOf: coverOnDrive), own)
        XCTAssertFalse(FileManager.default.fileExists(atPath: drive.appendingPathComponent("Music/Artist/Album/01 One.flac").path))
    }

    /// Version 1.0 did not note the size. Its covers are still replaced and cleared away, those that are newer are not.
    func testCoversFromVersionOne() async throws {
        for isReplaced in [false, true] {
            let profile = profile()
            var one = try song(cover: Self.red)
            try await sync(profile, [one])
            let first = try Data(contentsOf: coverOnDrive)
            for name in [PortableSyncManifest.filename, PortableSyncManifest.copyFilename] {
                let url = drive.appendingPathComponent(name)
                var list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                XCTAssertNotNil(list.removeValue(forKey: "coverSizes"))
                try JSONSerialization.data(withJSONObject: list).write(to: url)
            }
            if isReplaced {
                try own.write(to: coverOnDrive)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(86_400)], ofItemAtPath: coverOnDrive.path)
            }
            let id = one.id
            one = try song(cover: Self.colors)
            one.id = id
            try await sync(profile, [one])
            let second = try Data(contentsOf: coverOnDrive)
            if isReplaced { XCTAssertEqual(second, own) } else { XCTAssertNotEqual(second, first) }
            try await sync(profile, [])
            XCTAssertEqual(FileManager.default.fileExists(atPath: coverOnDrive.path), isReplaced)
            try? FileManager.default.removeItem(at: drive.appendingPathComponent("Music"))
        }
    }

    /// The drive was pulled out after the cover was noted and before it was written. Then somebody put one there.
    func testACoverThatWasOnlyNotedIsNotTakenForOurs() async throws {
        let profile = profile()
        try FileManager.default.createDirectory(at: coverOnDrive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try own.write(to: coverOnDrive)
        let line = """
        {"kind":"upsert","profileID":"\(profile.id.uuidString)","deviceKind":"usbDrive","trackID":"\(UUID().uuidString)",\
        "coverPath":"Music/Artist/Album/cover.jpg","coverSize":SIZE,"timestamp":"2026-12-29T10:00:00Z"}
        """
        let journal = drive.appendingPathComponent(PortableSyncManifest.journalFilename)
        try Data(line.replacingOccurrences(of: "SIZE", with: "4321").utf8).write(to: journal)
        XCTAssertEqual(engine.readManifest(at: drive)?.coverPaths, [])
        try Data(line.replacingOccurrences(of: "SIZE", with: "\(own.count)").utf8).write(to: journal)
        XCTAssertEqual(engine.readManifest(at: drive)?.coverPaths, ["Music/Artist/Album/cover.jpg"])
    }

    /// Foundation ends the app over a damaged byte in the name of a field. The second copy of the list takes over, and in the
    /// journal only the damaged line is passed over.
    func testADamagedByteInTheListOfTheDrive() async throws {
        let profile = profile()
        try await sync(profile, [try song(cover: Self.red)])
        let known = try XCTUnwrap(engine.readManifest(at: drive)).entries
        XCTAssertEqual(known.count, 1)
        let damaged = Data("{\"pro".utf8) + Data([0xC9]) + Data("file\":1}".utf8)
        try damaged.write(to: drive.appendingPathComponent(PortableSyncManifest.filename))
        XCTAssertEqual(engine.readManifest(at: drive)?.entries.keys.sorted(), known.keys.sorted())

        try damaged.write(to: drive.appendingPathComponent(PortableSyncManifest.copyFilename))
        XCTAssertNil(engine.readManifest(at: drive))
        let size = try Data(contentsOf: coverOnDrive).count
        let line = """
        {"kind":"upsert","profileID":"\(profile.id.uuidString)","deviceKind":"usbDrive","trackID":"\(UUID().uuidString)",\
        "coverPath":"Music/Artist/Album/cover.jpg","coverSize":\(size),"timestamp":"2026-12-29T10:00:00Z"}
        """
        try (damaged + Data("\n\(line)\n".utf8)).write(to: drive.appendingPathComponent(PortableSyncManifest.journalFilename))
        XCTAssertEqual(engine.readManifest(at: drive)?.coverPaths, ["Music/Artist/Album/cover.jpg"])
    }
}
