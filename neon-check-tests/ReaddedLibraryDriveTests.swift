import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Target: SonoKeepIntegrationsTests. For number 67, on `claude/neon-library-wip-sync`.
/// A library that is built again gives every song a new ID. The songs on the drive are still the same ones, so they are
/// replaced where they are and never written a second time as "Song (2)". Removing songs is off, as it is for new drives.
final class ReaddedLibraryDriveTests: XCTestCase {
    private let titles = ["One", "Two", "Three"]
    private let engine = PortableFolderSyncEngine()

    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_readded_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The engine copies originals as they are, so any bytes will do.
    private func song(_ file: URL, title: String, number: Int) -> Track {
        Track(
            filePath: file.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: number
        )
    }

    /// The settings a new USB drive gets.
    private func usbProfile(for drive: URL) -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        XCTAssertFalse(profile.pruneRemovedSonoKeepFiles)
        profile.artworkPolicy.writeFolderCoverJPG = false
        return profile
    }

    private func sync(_ tracks: [Track], to drive: URL) async throws -> PortableSyncReport {
        let profile = usbProfile(for: drive)
        let mix = PortablePlaylistExportSpec(name: "Mix", trackIDs: tracks.map(\.id))
        let plan = engine.planSync(profile: profile, tracks: tracks, playlists: [mix], destinationURL: drive)
        return try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
    }

    private func songs(on drive: URL) throws -> [String] {
        // Only the folder of the songs: macOS keeps folders of its own at the top of a disk, which may not be readable.
        let music = drive.appendingPathComponent("Music", isDirectory: true)
        let names = try FileManager.default.subpathsOfDirectory(atPath: music.path).filter { $0.hasSuffix(".wav") }
        return names.sorted().map { "Music/\($0)" }
    }

    /// Syncs three songs, lets `change` alter their files, and syncs them twice more, each time with new IDs.
    private func checkLibraryAddedAgain(_ label: String, change: (URL) throws -> Void) async throws {
        let music = try makeTempDir("music"), drive = try makeTempDir("drive")
        defer {
            try? FileManager.default.removeItem(at: music)
            try? FileManager.default.removeItem(at: drive)
        }
        let files = titles.map { music.appendingPathComponent("\($0).wav") }
        for file in files { try Data("first \(file.lastPathComponent)".utf8).write(to: file) }
        func scanned() -> [Track] {
            zip(files, titles).enumerated().map { song($0.element.0, title: $0.element.1, number: $0.offset + 1) }
        }
        let names = ["01 One.wav", "02 Two.wav", "03 Three.wav"]
        let expected = names.map { "Music/Artist/Album/\($0)" }

        let first = try await sync(scanned(), to: drive)
        XCTAssertEqual(first.copiedCount, 3, label)
        XCTAssertEqual(try songs(on: drive), expected, label)

        for file in files { try change(file) }
        for round in ["added again", "added again once more, files unchanged"] {
            let tracks = scanned()
            let report = try await sync(tracks, to: drive)
            XCTAssertEqual(report.failedCount, 0, "\(label), \(round)")
            XCTAssertEqual(report.warnings, [], "\(label), \(round)")
            XCTAssertEqual(try songs(on: drive), expected, "\(label), \(round): every song is there once")
            for (file, path) in zip(files, expected) {
                XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent(path)), try Data(contentsOf: file), "\(label), \(round): \(path)")
            }
            let entries = try XCTUnwrap(engine.readManifest(at: drive)).entries
            XCTAssertEqual(Set(entries.keys), Set(tracks.map(\.id.uuidString)), "\(label), \(round): the list knows each song once")
            let mix = try String(contentsOf: drive.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
            let listed: [String] = mix.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
            let wanted: [String] = expected.map { "../\($0)" }
            XCTAssertEqual(listed, wanted, "\(label), \(round)")
            if round != "added again" { XCTAssertEqual(report.copiedCount, 0, "\(label), \(round)") }
        }
    }

    func testSongsEditedSinceTheLastSyncAreReplacedInPlace() async throws {
        try await checkLibraryAddedAgain("edited") { file in
            try Data("edited, with other tags \(file.lastPathComponent)".utf8).write(to: file)
        }
    }

    /// A restore or a copy from another Mac can give the same files another date.
    func testSongsWithOnlyAnotherDateAreReplacedInPlace() async throws {
        try await checkLibraryAddedAgain("other date") { file in
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: file.path)
        }
    }

    /// A guard: green already, and it has to stay green with the repair.
    func testUntouchedSongsAreNotCopiedAgain() async throws {
        try await checkLibraryAddedAgain("untouched") { _ in }
    }

    /// The new "Song" is written before the old "song" moves to its new title. On a drive that tells capitals apart the
    /// old file is a second one, and it must not stay behind where nobody knows it any more.
    func testARetitledSongLeavesNoForgottenFileOnACaseSensitiveDrive() async throws {
        let folder = try makeTempDir("capitals")
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("card.dmg").path
        let drive = folder.appendingPathComponent("card", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try XCTSkipUnless(
            hdiutil(["create", "-quiet", "-size", "60m", "-fs", "Case-sensitive APFS", "-volname", "SKREADD", image])
                && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", drive.path, image]),
            "No case-sensitive test disk on this Mac"
        )
        defer { _ = hdiutil(["detach", "-quiet", "-force", drive.path]) }

        let fileA = folder.appendingPathComponent("a.wav"), fileB = folder.appendingPathComponent("b.wav")
        try Data("sound a".utf8).write(to: fileA)
        try Data("another sound b".utf8).write(to: fileB)
        var old = song(fileA, title: "song", number: 1)
        _ = try await sync([old], to: drive)
        XCTAssertEqual(try songs(on: drive), ["Music/Artist/Album/01 song.wav"])

        old.title = "Tune"
        let report = try await sync([song(fileB, title: "Song", number: 1), old], to: drive)
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertEqual(try songs(on: drive), ["Music/Artist/Album/01 Song.wav", "Music/Artist/Album/01 Tune.wav"])
    }

    private func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
