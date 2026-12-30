import SonoKeepAudio
import SonoKeepCore
import UIKit
import XCTest
@testable import SonoKeep

/// What somebody meets outside of the library pages: the player, Siri, a new day and the search in Settings.
@MainActor
final class MobileOutsideLibraryTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDown() async throws {
        database?.closeSynchronously()
        database = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try await super.tearDown()
    }

    private func isolatedDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.\(UUID().uuidString)"))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// One second of silence.
    private func writeWAV(to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let size: UInt32 = 48_000 * 4
        data.append(contentsOf: "RIFF".utf8)
        append(36 + size)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(2))
        append(UInt32(48_000))
        append(size)
        append(UInt16(4))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(size)
        data.append(Data(count: Int(size)))
        try data.write(to: url)
    }

    /// The iPhone does not write into the files of songs, so a cover that was removed is still in there.
    func testARemovedCoverDoesNotComeBackInThePlayer() async throws {
        let file = folder.appendingPathComponent("song.wav")
        try writeWAV(to: file)
        var song = Track(
            filePath: file.path, format: .wav, sampleRate: 48_000, bitDepth: 16, channels: 2, durationSeconds: 1,
            title: "Song", artists: ["Artist"], album: "Album"
        )
        // As if the picture had been read from the file.
        let inFile = MobileArtworkCache.pathCacheHash(for: file.path)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        _ = MobileArtworkCache.shared.storeArtworkData(picture, hash: inFile)
        defer { MobileArtworkCache.shared.invalidate(hash: inFile) }

        let player = MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: try isolatedDefaults(), enableSystemIntegration: false
        )
        defer { player.stopPlayback() }
        await player.play(tracks: [song], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let hasCover = await eventually { player.currentArtworkImage != nil }
        XCTAssertTrue(hasCover)

        song.hasFrontCover = false
        song.userEditedFields = [TrackMetadataField.artwork.rawValue]
        player.syncUpdatedTrack(song)
        for _ in 0..<25 {
            XCTAssertNil(player.currentArtworkImage)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// An MP3 file with one picture and next to no sound.
    private func writeMP3(to url: URL, cover: Data) throws {
        var frame = Data([0])
        frame.append(contentsOf: "image/png".utf8)
        frame.append(contentsOf: [0, 3, 0])
        frame.append(cover)
        func bigEndian(_ number: Int, bits: Int) -> [UInt8] { (0..<4).reversed().map { UInt8((number >> ($0 * bits)) & (1 << bits - 1)) } }
        var file = Data("ID3".utf8)
        file.append(contentsOf: [3, 0, 0])
        file.append(contentsOf: bigEndian(frame.count + 10, bits: 7))
        file.append(contentsOf: "APIC".utf8)
        file.append(contentsOf: bigEndian(frame.count, bits: 8))
        file.append(contentsOf: [0, 0])
        file.append(frame)
        for _ in 0..<4 {
            file.append(contentsOf: [0xFF, 0xFB, 0x90, 0])
            file.append(Data(count: 413))
        }
        try file.write(to: url)
    }

    /// The cover of a song was changed on the Mac, and the sync was cut before the new picture came. Until then the one in the
    /// file is shown. It was stored as the new one, so that the new one was never shown.
    func testTheOldCoverInTheFileIsNotStoredAsTheNewOne() async throws {
        func picture(_ size: Int) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).pngData { context in
                UIColor.orange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            }
        }
        let old = picture(64), new = picture(32), hash = MobileArtworkCache.sha256Hex(new)
        let file = folder.appendingPathComponent("song.mp3"), covers = folder.appendingPathComponent("Covers", isDirectory: true)
        try writeMP3(to: file, cover: old)

        let cache = MobileArtworkCache(cacheDirectory: covers, database: database)
        let meanwhile = await cache.loadImage(artworkHash: hash, trackFilePath: file.path, maxPixelSize: 300)
        XCTAssertEqual(meanwhile?.cgImage?.width, 64)
        let data = await cache.loadOriginalData(artworkHash: hash, trackFilePath: file.path)
        XCTAssertEqual(data, old)
        let widget = await cache.ensureWidgetThumbnailPath(artworkHash: hash, trackFilePath: file.path)
        XCTAssertEqual(widget.flatMap { UIImage(contentsOfFile: $0)?.cgImage?.width }, 64)

        try await database.saveArtwork(hash: hash, mimeType: "image/png", width: 32, height: 32, data: new)
        let next = MobileArtworkCache(cacheDirectory: covers, database: database)
        let image = await next.loadImage(artworkHash: hash, trackFilePath: file.path, maxPixelSize: 300)
        XCTAssertEqual(image?.cgImage?.width, 32)
        let newData = await next.loadOriginalData(artworkHash: hash, trackFilePath: file.path)
        XCTAssertEqual(newData, new)
        let newWidget = await next.ensureWidgetThumbnailPath(artworkHash: hash, trackFilePath: file.path)
        XCTAssertEqual(newWidget.flatMap { UIImage(contentsOfFile: $0)?.cgImage?.width }, 32)

        // The picture that belongs to its hash is stored as before.
        let own = await next.loadImage(artworkHash: MobileArtworkCache.sha256Hex(old), trackFilePath: file.path, maxPixelSize: 300)
        XCTAssertEqual(own?.cgImage?.width, 64)
        XCTAssertTrue(FileManager.default.fileExists(atPath: next.originalDiskURL(forHash: MobileArtworkCache.sha256Hex(old)).path))
    }

    /// The sync was cut before the new cover came and went on a minute later. The song kept its old cover, or none, until the
    /// app was started again.
    func testACoverThatArrivesLateIsShownWithoutANewStart() async throws {
        func picture(_ size: Int) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).pngData { context in
                UIColor.orange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            }
        }
        let new = picture(32), hash = MobileArtworkCache.sha256Hex(new)
        let file = folder.appendingPathComponent("song.mp3")
        try writeMP3(to: file, cover: picture(64))
        let withOld = MobileArtworkCache(cacheDirectory: folder.appendingPathComponent("A", isDirectory: true), database: database)
        let withNone = MobileArtworkCache(cacheDirectory: folder.appendingPathComponent("B", isDirectory: true), database: database)
        let old = await withOld.loadImage(artworkHash: hash, trackFilePath: file.path, maxPixelSize: 300)
        XCTAssertEqual(old?.cgImage?.width, 64)
        let none = await withNone.loadImage(artworkHash: hash, maxPixelSize: 300)
        XCTAssertNil(none)

        try await database.saveArtwork(hash: hash, mimeType: "image/png", width: 32, height: 32, data: new)
        NotificationCenter.default.post(name: .sonoKeepMobileCoverDidArrive, object: nil, userInfo: ["hash": hash])
        let insteadOfOld = await withOld.loadImage(artworkHash: hash, trackFilePath: file.path, maxPixelSize: 300)
        XCTAssertEqual(insteadOfOld?.cgImage?.width, 32)
        let insteadOfNone = await withNone.loadImage(artworkHash: hash, maxPixelSize: 300)
        XCTAssertEqual(insteadOfNone?.cgImage?.width, 32)
    }

    /// Siri, Control Center and CarPlay look the songs up themselves.
    func testASmartPlaylistOfOneFolderHasItsSongsOutsideTheAppToo() async throws {
        let drive = LibrarySource(name: "Drive", rootPath: "/Drive")
        try await database.upsertSource(drive)
        var inFolder = Track(filePath: "/Drive/one.flac", durationSeconds: 100, title: "One", artists: ["Artist"])
        inFolder.sourceID = drive.id
        let elsewhere = Track(filePath: "/Music/two.flac", durationSeconds: 100, title: "Two", artists: ["Artist"])
        try await database.upsertTracks([inFolder, elsewhere])
        let list = SmartPlaylist(name: "From the Drive", rootGroup: SmartRuleGroup(children: [
            .predicate(SmartRulePredicate(field: .sourceName, op: .equals, value: "Drive"))
        ]))
        try await database.upsertSmartPlaylist(list)

        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: try isolatedDefaults())
        await store.reload()
        let shown = try XCTUnwrap(store.smartPlaylists.first)
        XCTAssertEqual(store.tracks(for: shown).map(\.title), ["One"])

        let router = MobileIntentRouter(database: database)
        let played = try await router.resolvePlaylistTracks(id: list.id, isSmart: true)
        XCTAssertEqual(played.map(\.title), ["One"])
    }

    /// The app can stay open for weeks, and "This Time Last Year" is worked out while the library is read.
    func testTheLibraryIsReadAgainOnANewDay() async throws {
        try await database.upsertTracks([Track(filePath: "/Music/one.flac", durationSeconds: 100, title: "One")])
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: try isolatedDefaults())
        await store.reload()
        XCTAssertEqual(store.tracks.count, 1)
        try await database.upsertTracks([Track(filePath: "/Music/two.flac", durationSeconds: 100, title: "Two")])
        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        let isRead = await eventually { store.tracks.count == 2 }
        XCTAssertTrue(isRead)
    }

    /// On the first of January the page opened on the new year and only said that nothing was played in it.
    func testYearInReviewOpensOnTheYearThatJustEnded() async throws {
        let newYear = try XCTUnwrap(Calendar.gregorianHere.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let song = Track(filePath: "/Music/one.flac", durationSeconds: 3_600, title: "One")
        try await database.upsertTracks([song])
        for hour in 1...12 {
            try await database.insertPlayHistoryEntry(PlayHistoryEntry(
                trackID: song.id, trackTitle: "One", artistDisplay: "", album: "",
                playedAt: newYear.addingTimeInterval(Double(-hour) * 7_200), durationPlayedSeconds: 3_600, completed: true
            ))
        }
        let history = try await MobileListeningHistory(database: database, tracks: [song])
        let onNewYear = try await history.yearToOpen(2026)
        XCTAssertEqual(onNewYear, 2025)
        let inDecember = try await history.yearToOpen(2025)
        XCTAssertEqual(inDecember, 2025)
        let muchLater = try await history.yearToOpen(2027)
        XCTAssertEqual(muchLater, 2027)
    }

    func testSettingsAreFoundByTheNamesTheyHaveInOtherLanguages() throws {
        for language in ["de", "es", "fr", "ja", "ko", "zh-Hans"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let words = try XCTUnwrap(Bundle(path: path))
            for (keyword, title) in [("add music", "Add Music"), ("app icon", "App Icon"), ("sweet fades", "Sweet Fades")] {
                let shown = words.localizedString(forKey: title, value: nil, table: nil)
                XCTAssertNotEqual(shown, title, language)
                XCTAssertTrue(MobileSettingsView.matches(shown.lowercased(), [keyword], words: words), "\(language): \(shown)")
            }
            XCTAssertFalse(MobileSettingsView.matches("qqq", ["add music", "app icon"], words: words))
        }
    }
}
