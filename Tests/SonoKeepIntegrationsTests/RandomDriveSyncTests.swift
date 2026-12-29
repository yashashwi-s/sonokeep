import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Syncs changing selections of songs to a folder. Afterwards every chosen song is there under one name with its own
/// sound, everything else SonoKeep wrote is gone, and files of other programs are untouched.
///
/// `SONOKEEP_DRIVE_ROUNDS` runs more rounds.
final class RandomDriveSyncTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    }

    private var root: URL!
    private var tellsCapitalsApart = false

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("RandomDrive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("capitals"))
        tellsCapitalsApart = !FileManager.default.fileExists(atPath: root.appendingPathComponent("CAPITALS").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// The drive may keep the capitals of a folder that was there first.
    private func key(_ path: String) -> String {
        let name = path.precomposedStringWithCanonicalMapping
        return tellsCapitalsApart ? name : name.lowercased()
    }

    /// Content of every file by `key`.
    private func files(in folder: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            var isFolder: ObjCBool = false
            let url = folder.appendingPathComponent(path)
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            if !isFolder.boolValue { files[key(path)] = String(decoding: try Data(contentsOf: url), as: UTF8.self) }
        }
        return files
    }

    private let rounds = ProcessInfo.processInfo.environment["SONOKEEP_DRIVE_ROUNDS"].flatMap(Int.init) ?? 25
    /// Names that end up the same on a drive that does not tell capitals apart or cannot store a character.
    private let titles = ["Song", "song", "SONG", "Song (2)", "Song (3)", "So/ng", "So:ng", "CON", "...", "E\u{301}t\u{E9}", "\u{E9}te\u{301}",
                          String(repeating: "組曲", count: 90), String(repeating: "long ", count: 60)]

    func testTheDriveHoldsWhatWasChosenAndNothingIsMixedUp() async throws {
        let engine = PortableFolderSyncEngine()
        for round in 0..<rounds {
            var random = Random(state: UInt64(round + 1) &* 0xD134_2543_DE82_EF95)
            let music = root.appendingPathComponent("\(round)/music"), drive = root.appendingPathComponent("\(round)/drive")
            for folder in [music, drive] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            // Each has its own size: songs that were scanned in anew are recognized by path, size and date.
            func content(_ number: Int, _ version: Int) -> String { "sound \(number) " + String(repeating: "v", count: number * 100 + version) }
            var songs: [(track: Track, version: Int)] = []
            for number in 0..<12 {
                let url = music.appendingPathComponent("\(number).flac")
                try content(number, 0).write(to: url, atomically: true, encoding: .utf8)
                var track = Track(filePath: url.path, format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true,
                                  title: titles[random.below(titles.count)], artists: ["Artist"], album: ["Album", "album"][random.below(2)], albumArtists: ["Artist"])
                track.trackNumber = 1
                songs.append((track, 0))
            }
            var own: [String: String] = [:]
            let profile = PortableSyncProfile(name: "Drive", deviceKind: .usbDrive, destinationPath: drive.path,
                                              artworkPolicy: PortableArtworkPolicy(writeFolderCoverJPG: false), pruneRemovedSonoKeepFiles: true)

            for step in 0..<8 {
                let label = "round \(round) step \(step)"
                switch random.below(6) {
                case 0:
                    // The song has been edited: other content and length.
                    let index = random.below(songs.count)
                    songs[index].version += 1
                    try content(index, songs[index].version).write(toFile: songs[index].track.filePath, atomically: true, encoding: .utf8)
                case 1: songs[random.below(songs.count)].track.title = titles[random.below(titles.count)]
                case 2:
                    // A file somebody else put there.
                    let path = "Artist/Album/01 \(["Song", "Song (2)", "mine"][random.below(3)]).flac"
                    if try files(in: drive)[key(path)] == nil {
                        let url = drive.appendingPathComponent(path)
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        own[path] = "not from SonoKeep \(step)"
                        try own[path]!.write(to: url, atomically: true, encoding: .utf8)
                    }
                case 3:
                    // The library was scanned anew, so the song has another number.
                    let index = random.below(songs.count), old = songs[index].track
                    var new = Track(filePath: old.filePath, format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true,
                                    title: old.title, artists: old.artists, album: old.album, albumArtists: old.albumArtists)
                    new.trackNumber = 1
                    songs[index].track = new
                default: break
                }
                // The drive was pulled out while the list of its songs was being written.
                if step > 0, random.chance(20) {
                    let list = drive.appendingPathComponent(PortableSyncManifest.filename)
                    let whole = try Data(contentsOf: list)
                    switch random.below(3) {
                    case 0: try Data(count: whole.count).write(to: list)
                    case 1: try whole.prefix(random.below(whole.count)).write(to: list)
                    default: try FileManager.default.removeItem(at: list)
                    }
                }
                let chosen = songs.indices.shuffled(using: &random).prefix(1 + random.below(songs.count))
                let list = PortablePlaylistExportSpec(name: "List", trackIDs: chosen.map { songs[$0].track.id })

                // Now and then the sync is stopped in the middle, or the drive is pulled out.
                if random.chance(30) {
                    let plan = engine.planSync(profile: profile, tracks: chosen.map { songs[$0].track }, playlists: [list], destinationURL: drive)
                    let after = random.below(8)
                    let task = Task {
                        try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive) { done, _, _ in
                            if done > after { withUnsafeCurrentTask { $0?.cancel() } }
                        }
                    }
                    _ = try? await task.value
                    for (path, text) in own { XCTAssertEqual(try files(in: drive)[key(path)], text, "\(label): \(path) was not ours") }
                }

                for again in 0..<2 {
                    let plan = engine.planSync(profile: profile, tracks: chosen.map { songs[$0].track }, playlists: [list], destinationURL: drive)
                    let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
                    if again == 1 { XCTAssertEqual(report.copiedCount + report.removedCount, 0, "\(label): nothing has changed since") }
                    XCTAssertEqual(report.failedCount, 0, "\(label): \(report.warnings)")
                    let found = try files(in: drive).filter { !$0.key.hasPrefix(".") }
                    let entries = engine.readManifest(at: drive)?.entries ?? [:]
                    var paths = Set<String>()
                    for index in chosen {
                        let title = songs[index].track.title.prefix(20)
                        guard let path = entries[songs[index].track.id.uuidString]?.relativePath else { XCTFail("\(label): \(title) is not noted"); continue }
                        XCTAssertEqual(found[key(path)], content(index, songs[index].version), "\(label): \(title) at \(path.prefix(60))")
                        XCTAssertTrue(paths.insert(key(path)).inserted, "\(label): two songs at \(path.prefix(60))")
                    }
                    for (path, text) in own { XCTAssertEqual(found[key(path)], text, "\(label): \(path) was not ours") }
                    let songsThere = found.keys.filter { file in file.hasSuffix(".flac") && !own.keys.map(key).contains(file) }
                    XCTAssertEqual(songsThere.count, chosen.count, "\(label): \(songsThere.sorted().map { $0.prefix(50) })")
                    XCTAssertEqual(entries.count, chosen.count, "\(label): notes about songs that are gone")
                }
                if testRun?.failureCount ?? 0 > 0 { return }
            }
        }
    }

    /// Two targets of one library in one folder, each with its own songs, playlists and choice whether old songs are removed.
    /// Each gets its own songs, the playlists of the other keep pointing to files, no song is forgotten on the drive, and
    /// once nothing changes any more neither writes anything.
    func testTwoTargetsOnOneDriveLeaveEachOtherAlone() async throws {
        let engine = PortableFolderSyncEngine()
        for round in 0..<rounds {
            var random = Random(state: UInt64(round + 1) &* 0xA076_1D64_78BD_642F)
            let music = root.appendingPathComponent("\(round)/music"), drive = root.appendingPathComponent("\(round)/drive")
            for folder in [music, drive] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            func content(_ number: Int, _ version: Int) -> String { "sound \(number).\(version) " + String(repeating: "v", count: number * 100 + version) }
            var songs: [(track: Track, version: Int)] = []
            for number in 0..<8 {
                let url = music.appendingPathComponent("\(number).flac")
                try content(number, 0).write(to: url, atomically: true, encoding: .utf8)
                var track = Track(filePath: url.path, format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true,
                                  title: titles[random.below(titles.count)], artists: ["Artist"], album: "Album", albumArtists: ["Artist"])
                track.trackNumber = 1
                songs.append((track, 0))
            }
            var profiles = (0..<2).map { number in
                PortableSyncProfile(name: "Drive \(number)", deviceKind: .usbDrive, destinationPath: drive.path,
                                    transcodeRule: random.chance(50) ? .keepOriginal : .transcodeHiResToALAC16_44,
                                    artworkPolicy: PortableArtworkPolicy(writeFolderCoverJPG: false), pruneRemovedSonoKeepFiles: random.chance(50))
            }
            var chosen: [[Int]] = [[], []]
            var own: [String: String] = [:]

            func sync(_ target: Int, _ label: String) async throws -> Int {
                let tracks = chosen[target].map { songs[$0].track }
                let list = PortablePlaylistExportSpec(name: target == 0 || random.chance(50) ? "List" : "Other", trackIDs: tracks.map(\.id))
                let plan = engine.planSync(profile: profiles[target], tracks: tracks, playlists: [list], destinationURL: drive)
                let report = try await engine.executeSync(plan: plan, profile: profiles[target], destinationURL: drive)
                XCTAssertEqual(report.failedCount, 0, "\(label): \(report.warnings)")
                let found = try files(in: drive)
                let manifest = try XCTUnwrap(engine.readManifest(at: drive))
                let entries = manifest.state(for: profiles[target].id)?.entries ?? [:]
                var paths = Set<String>()
                for index in chosen[target] {
                    let title = songs[index].track.title.prefix(20)
                    guard let path = entries[songs[index].track.id.uuidString]?.relativePath else { XCTFail("\(label): \(title) is not noted"); continue }
                    XCTAssertEqual(found[key(path)]?.prefix(12), content(index, songs[index].version).prefix(12), "\(label): \(title) at \(path.prefix(60))")
                    XCTAssertTrue(paths.insert(key(path)).inserted, "\(label): two songs at \(path.prefix(60))")
                }
                var noted = Set<String>()
                for profile in profiles {
                    let state = manifest.state(for: profile.id)
                    noted.formUnion((state?.entries ?? [:]).values.map { key($0.relativePath) })
                    for playlist in state?.playlistPaths ?? [] {
                        let text = found[key(playlist)]
                        XCTAssertNotNil(text, "\(label): \(playlist) is gone")
                        for line in (text ?? "").split(separator: "\n") where !line.hasPrefix("#") {
                            let path = URL(fileURLWithPath: String(line), relativeTo: drive.appendingPathComponent(playlist)).standardizedFileURL.path
                            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "\(label): \(playlist) names \(line.suffix(60))")
                        }
                    }
                }
                for (path, text) in own { XCTAssertEqual(found[key(path)], text, "\(label): \(path) was not ours") }
                let forgotten = Set(found.keys.filter { $0.hasSuffix(".flac") }).subtracting(noted).subtracting(own.keys.map(key))
                XCTAssertEqual(forgotten.sorted().map { $0.suffix(40) }, [], "\(label): nobody knows these any more")
                return report.copiedCount + report.removedCount
            }

            for step in 0..<10 {
                let label = "round \(round) step \(step)"
                let index = random.below(songs.count)
                switch random.below(5) {
                case 0:
                    songs[index].version += 1
                    try content(index, songs[index].version).write(toFile: songs[index].track.filePath, atomically: true, encoding: .utf8)
                case 1: songs[index].track.title = titles[random.below(titles.count)]
                case 2:
                    let path = "Artist/Album/01 \(["Song", "Song (2)", "mine"][random.below(3)]).flac"
                    if try files(in: drive)[key(path)] == nil {
                        let url = drive.appendingPathComponent(path)
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        own[path] = "not from SonoKeep \(step)"
                        try own[path]!.write(to: url, atomically: true, encoding: .utf8)
                    }
                case 3: profiles[random.below(2)].pruneRemovedSonoKeepFiles.toggle()
                default: break
                }
                let target = random.below(2)
                chosen[target] = Array(songs.indices.shuffled(using: &random).prefix(1 + random.below(songs.count)))
                _ = try await sync(target, "\(label) target \(target)")
                // Version 1.0 was here: it writes the last list back without the others.
                let list = drive.appendingPathComponent(PortableSyncManifest.filename)
                if random.chance(20), var json = try JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [String: Any] {
                    json["otherProfiles"] = nil
                    try JSONSerialization.data(withJSONObject: json).write(to: list)
                }
                if testRun?.failureCount ?? 0 > 0 { return }
            }
            for again in 0..<3 {
                for target in 0..<2 {
                    let changes = try await sync(target, "round \(round) again \(again) target \(target)")
                    if again > 0 { XCTAssertEqual(changes, 0, "round \(round) again \(again): nothing has changed since") }
                }
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }
}
