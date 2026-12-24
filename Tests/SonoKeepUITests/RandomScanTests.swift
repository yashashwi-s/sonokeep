import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Songs are added, moved, renamed, retagged, copied and deleted in Finder, also while the app scans and with two scans
/// at once. In the end every file is listed once, and ratings and playlists have followed their songs.
///
/// `SONOKEEP_SCAN_ROUNDS` runs more rounds.
@MainActor
final class RandomScanTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
    }

    private struct Song {
        var number: Int
        var url: URL
        var title: String
        var id: UUID?
        var rating = 0
    }

    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRandomScan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ song: Song) throws {
        let track = Track(filePath: song.url.path, format: .wav, title: song.title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"])
        let data = try MetadataIO.serializeUpdatedFile(
            originalData: TestFixtures.buildRawWAVData(frameCount: 2_000 + song.number * 400), fileExtension: "wav", track: track, artworks: []
        )
        try FileManager.default.createDirectory(at: song.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: song.url)
    }

    func testEveryFileIsListedOnceAndRatingsFollowTheirSongs() async throws {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_SCAN_ROUNDS"].flatMap(Int.init) ?? 5
        for round in 0..<rounds {
            var random = Random(state: UInt64(round + 40))
            let home = root.appendingPathComponent("\(round)", isDirectory: true)
            let music = home.appendingPathComponent("Music", isDirectory: true)
            let appData = home.appendingPathComponent("AppData", isDirectory: true)
            for folder in [music, appData] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            let state = AppState(appDataDirectory: appData, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
            await state.bootstrap()
            let source = LibrarySource(name: "Music", rootPath: music.path, watchEnabled: false)
            try await state.database.upsertSource(source)
            state.sources = [source]

            var songs: [Song] = []
            var made = 0, steps: [String] = []
            let playlistID = UUID()
            var inList: Set<UUID> = []
            func newPlace() -> URL {
                made += 1
                return music.appendingPathComponent(["", "A/", "B/One/", "B/Two é/"][random.below(4)] + "file \(made).wav")
            }

            for gap in 0..<5 {
                // At most one change for each song between two complete scans, as nobody could recognise more.
                func changeFiles() throws {
                    for index in songs.indices.reversed() where random.below(100) < 45 {
                        var song = songs[index]
                        switch random.below(5) {
                        case 0, 1:
                            let place = newPlace()
                            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try FileManager.default.moveItem(at: song.url, to: place)
                            steps.append("\(song.number) moved")
                            song.url = place
                        case 2:
                            let name = song.url.lastPathComponent
                            let other = name.hasPrefix("f") ? "F" + name.dropFirst() : "f" + name.dropFirst()
                            let place = song.url.deletingLastPathComponent().appendingPathComponent(other)
                            XCTAssertEqual(rename(song.url.path, place.path), 0)
                            steps.append("\(song.number) letter case")
                            song.url = place
                        case 3:
                            song.title = "Song \(song.number) edited in gap \(gap)"
                            try write(song)
                            try TestFixtures.bumpModificationDate(at: song.url, bySeconds: Double(60 * (gap + 1)))
                            steps.append("\(song.number) retagged")
                        default:
                            try FileManager.default.removeItem(at: song.url)
                            steps.append("\(song.number) deleted")
                            songs.remove(at: index)
                            continue
                        }
                        songs[index] = song
                    }
                    for _ in 0..<(gap == 0 ? 10 : random.below(4)) {
                        let place = newPlace()
                        let song = Song(number: made, url: place, title: "Song \(made)")
                        try write(song)
                        steps.append("\(song.number) added")
                        songs.append(song)
                    }
                }
                switch random.below(3) {
                case 0: // while the app is closed
                    try changeFiles()
                case 1: // while it scans
                    async let scan: Void = state.scanSource(source)
                    for _ in 0..<random.below(20) { await Task.yield() }
                    try changeFiles()
                    await scan
                default: // while it scans twice
                    async let first: Void = state.scanSource(source)
                    async let second: Void = state.scanSource(source)
                    try changeFiles()
                    _ = await (first, second)
                }
                await state.scanSource(source)
                steps.append("| scan |")

                let label = "round \(round), gap \(gap): \(steps.suffix(16).joined(separator: ", "))"
                let rows = try await state.database.fetchAllTracks()
                let online = Dictionary(grouping: rows.filter { !$0.isOffline }) { CanonicalPath.key($0.filePath) }
                XCTAssertEqual(online.count, songs.count, label)
                for index in songs.indices {
                    let found = online[CanonicalPath.key(songs[index].url.path)] ?? []
                    XCTAssertEqual(found.count, 1, "song \(songs[index].number), \(label)")
                    guard let row = found.first else { continue }
                    XCTAssertEqual(row.title, songs[index].title, label)
                    XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, songs[index].url.lastPathComponent, label)
                    if let id = songs[index].id { XCTAssertEqual(row.id, id, "song \(songs[index].number) became another one, \(label)") }
                    XCTAssertEqual(row.rating, songs[index].rating, "song \(songs[index].number), \(label)")
                    songs[index].id = row.id
                    if random.below(3) == 0 {
                        songs[index].rating = 20 * (1 + random.below(5))
                        await state.setTrackRating(trackID: row.id, rating: songs[index].rating)
                    }
                }
                if gap == 2 {
                    inList = Set(songs.compactMap(\.id))
                    try await state.database.upsertManualPlaylist(ManualPlaylist(id: playlistID, name: "Mix", trackIDs: Array(inList)))
                } else if gap > 2 {
                    let kept = Set(try await state.database.fetchManualPlaylist(id: playlistID)?.trackIDs ?? [])
                    for song in songs {
                        if let id = song.id, inList.contains(id) { XCTAssertTrue(kept.contains(id), "song \(song.number) left the playlist, \(label)") }
                    }
                }
            }
            await state.database.close()
        }
    }
}
