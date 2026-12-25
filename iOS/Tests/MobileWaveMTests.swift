import XCTest
import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

final class MobileWaveMTests: XCTestCase {
    @MainActor
    func testDetentsQuantizeWithHysteresisAndNoReplay() {
        let original = MobileHaptics.policy
        let enabled = MobileHaptics.isEnabled
        defer { MobileHaptics.policy = original; MobileHaptics.isEnabled = enabled }
        MobileHaptics.policy = .system
        MobileHaptics.isEnabled = true
        var pulses: [MechanicalDetents.Pulse] = []
        let detents = MechanicalDetents(sink: { pulses.append($0) })
        XCTAssertEqual(MechanicalDetents.teeth, 60)
        XCTAssertEqual(detents.crossDetent(from: 0.0, to: 0.52, endpoint: false, at: 0), 0)
        XCTAssertEqual(detents.crossDetent(from: 0.52, to: 0.61, endpoint: false, at: 0.1), 1)
        XCTAssertEqual(detents.crossDetent(from: 0.61, to: 0.45, endpoint: false, at: 0.2), 1)
        detents.crossDetent(from: 1, to: 9, endpoint: false, at: 0.21)
        detents.crossDetent(from: 9, to: 10, endpoint: false, at: 0.22)
        detents.crossDetent(from: 10, to: 10, endpoint: false, at: 0.4)
        detents.crossDetent(from: 10, to: 20, endpoint: false, at: 0.5)
        detents.crossDetent(from: 20, to: 60, endpoint: true, at: 0.6)
        detents.crossDetent(from: 60, to: 59, endpoint: false, at: 0.3)
        XCTAssertEqual(pulses, [.init(intensity: 0.2, sharpness: 0.65), .init(intensity: 0.2, sharpness: 0.65),
                                .init(intensity: 0.42, sharpness: 0.45), .init(intensity: 0.60, sharpness: 0.30)])
        pulses.removeAll()
        for index in 1...1000 {
            detents.crossDetent(from: index-1, to: index, endpoint: false, at: 1 + Double(index)/1000)
        }
        XCTAssertLessThanOrEqual(pulses.count, 15)
        XCTAssertGreaterThan(pulses.count, 10)
    }

    @MainActor
    func testDetentPoliciesAndHardwareFallback() {
        let original = MobileHaptics.policy
        let enabled = MobileHaptics.isEnabled
        defer { MobileHaptics.policy = original; MobileHaptics.isEnabled = enabled }
        MobileHaptics.isEnabled = true
        MobileHaptics.policy = .reduced
        XCTAssertTrue(MobileHaptics.shouldPlay(reduceMotion: true))
        var pulses: [MechanicalDetents.Pulse] = []
        let wheel = MechanicalDetents(sink: { pulses.append($0) })
        wheel.crossDetent(from: 0, to: 1, endpoint: false, at: 0)
        wheel.crossDetent(from: 1, to: 10, endpoint: false, at: 1)
        wheel.crossDetent(from: 10, to: 15, endpoint: true, at: 2)
        XCTAssertEqual(pulses.map(\.intensity), [0.25,0.25])
        var fallback = 0
        let unsupported = MechanicalDetents(supportsHaptics: false, fallback: { fallback += 1 })
        unsupported.crossDetent(from: 0, to: 10, endpoint: false, at: 0)
        XCTAssertEqual(fallback, 1)
        MobileHaptics.policy = .off
        wheel.crossDetent(from: 15, to: 20, endpoint: true, at: 3)
        unsupported.crossDetent(from: 10, to: 20, endpoint: true, at: 3)
        XCTAssertEqual(fallback, 1)
        XCTAssertEqual(pulses.count, 2)
        MobileHaptics.isEnabled = false
        MobileHaptics.policy = .system
        wheel.crossDetent(from: 20, to: 30, endpoint: true, at: 4)
        XCTAssertEqual(pulses.count, 2)
    }

    @MainActor
    func testPrivateLeaseRejectsOverlapAndRestoresSnapshotAndCallback() async throws {
        let db = try LibraryDatabase.inMemory()
        let player = MobilePlaybackController(database: db, enableSystemIntegration: false)
        let owner = player.privateListen
        let track = Track(filePath: "/missing.wav", durationSeconds: 60, title: "Witness")
        await player.play(tracks: [track], startingAt: 0)
        player.currentTime = 7.5
        player.abLoopStartSeconds = 4
        player.abLoopEndSeconds = 8
        var ticks = 0
        player.engine.onPrivateAuditionProgressUpdated = { _, _ in ticks += 1 }
        let token = try await owner.acquire()
        XCTAssertTrue(owner.owns(token))
        do { _ = try await owner.acquire(); XCTFail("Two owners") } catch MobileMusicError.busy {}
        player.currentTime = 33
        owner.release(token)
        await owner.waitForRestoration()
        XCTAssertFalse(player.hasCapturedAuditionSnapshot)
        XCTAssertEqual(player.currentTime, 7.5, accuracy: 0.001)
        XCTAssertEqual(player.queue.map(\.id), [track.id])
        XCTAssertEqual(player.abLoopStartSeconds, 4)
        XCTAssertEqual(player.abLoopEndSeconds, 8)
        XCTAssertFalse(player.isPlaying)
        player.engine.onPrivateAuditionProgressUpdated?(1,2)
        XCTAssertEqual(ticks, 1)
        let next = try await owner.acquire()
        owner.release(token)
        XCTAssertTrue(owner.owns(next))
        owner.release(next)
        await owner.waitForRestoration()
    }

    @MainActor
    func testPracticeProgressCannotJumpDuringArmOrWrap() {
        for armed in [true,false] {
            for transitioning in [true,false] {
                XCTAssertEqual(MobilePlaybackController.shouldJumpForPractice(engineArmed: armed, transitioning: transitioning),
                               !armed && !transitioning)
            }
        }
    }

    @MainActor
    func testFlightPreviewCancelKeepRepairAndIdempotence() async throws {
        let db = try LibraryDatabase.inMemory()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let music = root.appendingPathComponent("Music")
        let importer = MobileImportManager(database: db, musicDirectoryURL: music,
            artworkCacheDirectoryURL: root.appendingPathComponent("Artwork"),
            shareInboxDirectoryURL: root.appendingPathComponent("Inbox"),
            linkedFoldersStore: LinkedFoldersStore(storageURL: root.appendingPathComponent("Links")), preferredWiFiPort: 0)
        let player = MobilePlaybackController(database: db, musicDirectoryURL: music, enableSystemIntegration: false)
        let room = MobileListeningFlightCoordinator(player: player, importer: importer)
        await room.prepare()
        let pack = try XCTUnwrap(room.pack)
        XCTAssertEqual(pack.tracks.count,7)
        await room.choose(pack.pair.b)
        XCTAssertEqual(room.selected,pack.pair.b)
        XCTAssertTrue(player.queue.isEmpty)
        room.cancel()
        let count = try await db.fetchTrackCount()
        let receipts = try await db.fetchAllFlightReceipts()
        XCTAssertEqual(count,0)
        XCTAssertTrue(receipts.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: music.path).isEmpty)
        XCTAssertEqual(room.phase,.idle)
        await room.prepare()
        await room.keep()
        XCTAssertEqual(room.phase,.kept,room.error ?? "")
        let committed = try await db.fetchFlightReceipt(packID: MobileImportManager.flightPackID)
        let receipt = try XCTUnwrap(committed)
        XCTAssertEqual(receipt.ownedFilePaths.count,7)
        let again = try await importer.keepFlight(pack)
        XCTAssertEqual(again.entries,receipt.entries)
        XCTAssertEqual(importer.lastImportReport?.importedCount,0)
        let missing = try XCTUnwrap(receipt.entries.first)
        try await db.deleteTracks(ids: [missing.trackID])
        let repaired = try await importer.keepFlight(pack)
        let repairedCount = try await db.fetchTrackCount()
        XCTAssertEqual(repairedCount,7)
        XCTAssertEqual(repaired.entries.count,7)
        XCTAssertTrue(repaired.ownedFilePaths.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        XCTAssertTrue(player.queue.isEmpty)
    }

    func testEveryWaveMKeyHasAllSevenTranslations() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Resources/Localizable.xcstrings")
        let locales = Set(["en","de","es","fr","ja","ko","zh-Hans"])
        if !FileManager.default.fileExists(atPath: url.path) {
            // Device runners have the compiled catalogue but not the host checkout.
            for locale in locales {
                let path = try XCTUnwrap(Bundle.main.path(forResource: locale, ofType: "lproj"))
                let bundle = try XCTUnwrap(Bundle(path: path))
                for key in ["map.title","lines.title","deck.title","bench.title","flight.title"] {
                    let id = "waveM." + key
                    XCTAssertNotEqual(bundle.localizedString(forKey: id, value: nil, table: nil),id)
                }
            }
            return
        }
        typealias JSON = [String: Any]
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSON)
        let strings = try XCTUnwrap(root["strings"] as? [String: JSON]).filter { $0.key.hasPrefix("waveM.") }
        XCTAssertGreaterThan(strings.count,100)
        for (key, entry) in strings {
            let values = try XCTUnwrap(entry["localizations"] as? [String: JSON])
            XCTAssertEqual(Set(values.keys), locales, key)
            for locale in locales {
                let unit = try XCTUnwrap(values[locale]?["stringUnit"] as? [String: String])
                XCTAssertEqual(unit["state"],"translated",key)
                XCTAssertFalse((unit["value"] ?? "").isEmpty,key)
            }
        }
    }
}
