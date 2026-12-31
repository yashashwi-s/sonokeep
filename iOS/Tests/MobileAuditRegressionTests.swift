import CarPlay
import CoreGraphics
import Foundation
import ImageIO
import Network
import UIKit
import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepSync
@testable import SonoKeep

// MARK: - Loopback Remote HTTP Stub (For Background Polling Suspend/Resume Tests)

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false

    func trigger() -> Bool {
        lock.withLock {
            guard !triggered else { return false }
            triggered = true
            return true
        }
    }
}

private final class LoopbackRemoteStatusServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "audio.sonokeep.tests.remoteLoopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var _requestCount: Int = 0
    private var _port: UInt16 = 0

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    var port: UInt16 {
        lock.withLock { _port }
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        let nwListener = try NWListener(using: params, on: .any)
        lock.withLock { listener = nwListener }

        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            let resumeOnce: @Sendable (Result<UInt16, Error>) -> Void = { result in
                guard once.trigger() else { return }
                continuation.resume(with: result)
            }

            nwListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let rawPort = nwListener.port?.rawValue, rawPort > 0 {
                        self?.lock.withLock { self?._port = rawPort }
                        resumeOnce(.success(rawPort))
                    } else {
                        resumeOnce(.failure(URLError(.cannotOpenFile)))
                    }
                case .failed(let error):
                    resumeOnce(.failure(error))
                default:
                    break
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection: connection)
            }
            nwListener.start(queue: queue)
        }
    }

    func stop() {
        let active = lock.withLock { () -> NWListener? in
            let l = listener
            listener = nil
            return l
        }
        active?.cancel()
    }

    func drainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                continuation.resume()
            }
        }
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let seq = self.lock.withLock { () -> Int in
                self._requestCount += 1
                return self._requestCount
            }
            let snapshot = RemoteNowPlayingSnapshot(
                hostName: "Audit Test Mac",
                title: "Loopback Poll #\(seq)",
                artist: "Studio Ensemble",
                album: "Verification Suite",
                isPlaying: true,
                elapsedSeconds: Double(seq),
                durationSeconds: 180.0
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let body = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(body)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}

// MARK: - Thread-Safe Lease Counter (For Security-Scoped Access Tests)

private final class AuditLeaseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _acquired = 0
    private var _released = 0

    var acquired: Int { lock.withLock { _acquired } }
    var released: Int { lock.withLock { _released } }

    func acquire() -> (() -> Void) {
        lock.withLock { _acquired += 1 }
        let once = OnceFlag()
        return { [weak self] in
            guard once.trigger() else { return }
            self?.lock.withLock { self?._released += 1 }
        }
    }
}

// MARK: - Comprehensive P0/P1 Audit Regression Tests

final class MobileAuditRegressionTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobileAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private static var iosRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "audio.sonokeep.audit.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func writeStereoWAV(
        to url: URL,
        sampleRate: Int = 48_000,
        frameCount: Int,
        frequencyHz: Double = 440.0,
        amplitude: Double = 0.5
    ) throws {
        let channels = 2
        let bitDepth = 16
        let blockAlign = channels * (bitDepth / 8)
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        func appendLE16(_ data: inout Data, _ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ data: inout Data, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: "RIFF".utf8)
        appendLE32(&data, UInt32(36 + dataSize))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE32(&data, 16)
        appendLE16(&data, 1)
        appendLE16(&data, UInt16(channels))
        appendLE32(&data, UInt32(sampleRate))
        appendLE32(&data, UInt32(byteRate))
        appendLE16(&data, UInt16(blockAlign))
        appendLE16(&data, UInt16(bitDepth))
        data.append(contentsOf: "data".utf8)
        appendLE32(&data, UInt32(dataSize))

        let twoPi = 2.0 * Double.pi
        for f in 0..<frameCount {
            let t = Double(f) / Double(sampleRate)
            let sample = amplitude * sin(twoPi * frequencyHz * t)
            let q = Int16(max(-32767.0, min(32767.0, (sample * 32767.0).rounded())))
            appendLE16(&data, UInt16(bitPattern: q))
            appendLE16(&data, UInt16(bitPattern: q))
        }
        try data.write(to: url, options: .atomic)
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Double = 0
        for s in samples {
            sumSq += Double(s) * Double(s)
        }
        return Float(sqrt(sumSq / Double(samples.count)))
    }

    // MARK: - 1. Full Localizable.xcstrings Completeness (All Keys x All 7 Locales)

    func testEveryLocalizableStringKeyHasAllSevenLocalesNonEmpty() throws {
        let catalogURL = Self.iosRootURL.appendingPathComponent("Sources/Resources/Localizable.xcstrings")
        let allLocales = Set(["en", "de", "es", "fr", "ja", "ko", "zh-Hans"])
        let nonSourceLocales = Set(["de", "es", "fr", "ja", "ko", "zh-Hans"])

        if !FileManager.default.fileExists(atPath: catalogURL.path) {
            // Device test runners ship compiled .lproj tables rather than the host source tree.
            for locale in allLocales {
                let lprojPath = try XCTUnwrap(
                    Bundle.main.path(forResource: locale, ofType: "lproj"),
                    "Missing compiled localization bundle for locale '\(locale)'"
                )
                let bundle = try XCTUnwrap(Bundle(path: lprojPath))
                for key in ["waveM.map.title", "waveM.flight.title", "Albums", "Studio Pass"] {
                    let localized = bundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
                    XCTAssertNotEqual(localized, "__MISSING__", "Missing compiled key '\(key)' for '\(locale)'")
                    XCTAssertFalse(localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            return
        }

        typealias JSON = [String: Any]
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
        XCTAssertEqual(root["sourceLanguage"] as? String, "en")

        let strings = try XCTUnwrap(root["strings"] as? [String: JSON])
        XCTAssertGreaterThanOrEqual(strings.count, 400, "Expected full catalog (not just Wave M subset)")

        for (key, entry) in strings {
            XCTAssertFalse(
                key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "Localizable.xcstrings contains an empty key"
            )
            let localizations = try XCTUnwrap(
                entry["localizations"] as? [String: JSON],
                "Missing 'localizations' dictionary for key '\(key)'"
            )

            // All 6 non-source locales must always have explicit non-empty translated stringUnit entries.
            for locale in nonSourceLocales {
                let localeEntry = try XCTUnwrap(
                    localizations[locale],
                    "Missing locale '\(locale)' for key '\(key)'"
                )
                let stringUnits = Self.stringUnits(in: localeEntry)
                XCTAssertFalse(stringUnits.isEmpty, "Missing stringUnit for key '\(key)' locale '\(locale)'")
                for stringUnit in stringUnits {
                    XCTAssertEqual(stringUnit["state"], "translated", "Untranslated entry for '\(key)' [\(locale)]")
                    let value = stringUnit["value"] ?? ""
                    XCTAssertFalse(
                        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "Empty localized value for '\(key)' [\(locale)]"
                    )
                }
            }

            // Source language ("en"): either explicitly populated with non-empty translated text,
            // or omitted when the key itself is human-readable English (never for dot-namespaced keys).
            if let enEntry = localizations["en"] {
                let stringUnits = Self.stringUnits(in: enEntry)
                XCTAssertFalse(stringUnits.isEmpty, "Missing stringUnit for key '\(key)' locale 'en'")
                for stringUnit in stringUnits {
                    XCTAssertEqual(stringUnit["state"], "translated", "Untranslated 'en' entry for '\(key)'")
                    let value = stringUnit["value"] ?? ""
                    XCTAssertFalse(
                        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "Empty 'en' localized value for '\(key)'"
                    )
                }
            } else {
                let isSymbolicNamespaceKey = key.hasPrefix("waveM.")
                    || key.hasPrefix("waveN.")
                    || (!key.contains(" ") && key.contains("."))
                XCTAssertFalse(
                    isSymbolicNamespaceKey,
                    "Symbolic localization key '\(key)' must provide an explicit 'en' translation"
                )
            }
        }
    }

    /// Every text of one language: a single one, or one for each singular and plural form.
    private static func stringUnits(in entry: [String: Any]) -> [[String: String]] {
        var units: [[String: String]] = []
        if let unit = entry["stringUnit"] as? [String: String] { units.append(unit) }
        let variations = entry["variations"] as? [String: Any]
        let plural = variations?["plural"] as? [String: [String: Any]] ?? [:]
        let substitutions = entry["substitutions"] as? [String: [String: Any]] ?? [:]
        for part in plural.values { units += stringUnits(in: part) }
        for part in substitutions.values { units += stringUnits(in: part) }
        return units
    }

    func testOneIsSingularInTheAppsOwnWords() throws {
        func shown(_ phrase: String.LocalizationValue, in language: String) throws -> String {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let words = try XCTUnwrap(Bundle(path: path))
            return String(localized: phrase, bundle: words, locale: Locale(identifier: language))
        }
        XCTAssertEqual(try shown("\(1) selected", in: "fr"), "1 sélectionné")
        XCTAssertEqual(try shown("\(2) selected", in: "fr"), "2 sélectionnés")
        XCTAssertEqual(try shown("\(UInt64(1)) clipped samples", in: "en"), "1 clipped sample")
        XCTAssertEqual(try shown("\(UInt64(12_000)) clipped samples", in: "en"), "12,000 clipped samples")
        XCTAssertEqual(try shown("\(1) of \(1) songs", in: "en"), "1 of 1 song")
        XCTAssertEqual(try shown("\(1) of \(5) songs", in: "de"), "1 von 5 Titeln")
        XCTAssertEqual(try shown("\(1) tracks, \(2) discs", in: "es"), "1 pista, 2 discos")
        XCTAssertEqual(try shown("\(0) seconds", in: "fr"), "0 seconde")
    }

    // MARK: - 2. AppIcon Asset Catalog & AlternateAppIcon Parity + Zero Hardcoded "$19.99"

    func testAllFiveAppIconSetsExistWith1024PNGsAndMatchAlternateAppIconEnum() throws {
        let expectedFolders = Set(AlternateAppIcon.allCases.map { icon -> String in
            let baseName = icon.iconName ?? "AppIcon"
            return "\(baseName).appiconset"
        })
        XCTAssertEqual(AlternateAppIcon.allCases.count, 5)
        XCTAssertEqual(expectedFolders, Set([
            "AppIcon.appiconset",
            "AppIcon-braunDial.appiconset",
            "AppIcon-reelToReel.appiconset",
            "AppIcon-monochrome.appiconset",
            "AppIcon-vermilionSquare.appiconset"
        ]))

        let xcassetsURL = Self.iosRootURL.appendingPathComponent("Sources/Resources/Assets.xcassets")
        // Said openly: a green test must not mean that nothing was looked at.
        try XCTSkipUnless(FileManager.default.fileExists(atPath: xcassetsURL.path), "The sources are not on this machine")

        let catalogContentsURL = xcassetsURL.appendingPathComponent("Contents.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: catalogContentsURL.path))
        let catalogJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogContentsURL))
        XCTAssertNotNil(catalogJSON as? [String: Any])

        for folderName in expectedFolders.sorted() {
            let iconsetURL = xcassetsURL.appendingPathComponent(folderName, isDirectory: true)
            var isDir: ObjCBool = false
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: iconsetURL.path, isDirectory: &isDir) && isDir.boolValue,
                "Missing app icon set '\(folderName)' in Assets.xcassets"
            )

            let contentsURL = iconsetURL.appendingPathComponent("Contents.json")
            let contentsData = try Data(contentsOf: contentsURL)
            let root = try XCTUnwrap(
                JSONSerialization.jsonObject(with: contentsData) as? [String: Any],
                "Invalid Contents.json in \(folderName)"
            )
            let images = try XCTUnwrap(
                root["images"] as? [[String: Any]],
                "Missing 'images' array in \(folderName)/Contents.json"
            )
            XCTAssertFalse(images.isEmpty, "\(folderName)/Contents.json must declare at least one image")
            if folderName == "AppIcon.appiconset" {
                XCTAssertEqual(images.count, 3, "Primary AppIcon.appiconset should provide default, dark, and tinted 1024px icons")
            }

            for imageEntry in images {
                XCTAssertEqual(imageEntry["size"] as? String, "1024x1024", "Expected 1024x1024 size in \(folderName)")
                XCTAssertEqual(imageEntry["platform"] as? String, "ios", "Expected ios platform in \(folderName)")
                let filename = try XCTUnwrap(imageEntry["filename"] as? String, "Missing filename in \(folderName)")
                XCTAssertTrue(filename.lowercased().hasSuffix(".png"), "Expected PNG icon in \(folderName): \(filename)")

                let pngURL = iconsetURL.appendingPathComponent(filename)
                XCTAssertTrue(FileManager.default.fileExists(atPath: pngURL.path), "Missing PNG file \(pngURL.path)")

                let src = try XCTUnwrap(CGImageSourceCreateWithURL(pngURL as CFURL, nil), "Unreadable PNG \(filename)")
                let props = try XCTUnwrap(
                    CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                    "Missing image properties for \(filename)"
                )
                XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1024, "\(filename) width must be 1024px")
                XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 1024, "\(filename) height must be 1024px")
            }
        }
    }

    @MainActor
    func testSupporterStoreAndSourcesContainZeroHardcodedPriceLiterals() throws {
        let manager = SupporterStoreManager(
            userDefaults: makeIsolatedDefaults(),
            initialEntitlement: .free,
            startStoreKitListeners: false
        )
        XCTAssertNil(manager.product)
        XCTAssertNil(manager.loadedDisplayPrice)
        XCTAssertEqual(manager.displayPrice, "", "Unloaded StoreKit displayPrice must be empty, never hardcoded")
        XCTAssertFalse(manager.displayPrice.contains("$19.99"))
        XCTAssertEqual(SupporterProduct.productID, "audio.sonokeep.supporter")
        XCTAssertTrue(SupporterProduct.isFamilyShareable)

        let storeDir = Self.iosRootURL.appendingPathComponent("Sources/Store", isDirectory: true)
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: storeDir.path),
            "Host iOS Store sources are not available on this device"
        )

        let supporterViewText = try String(contentsOf: storeDir.appendingPathComponent("SupporterView.swift"), encoding: .utf8)
        let storeManagerText = try String(contentsOf: storeDir.appendingPathComponent("SupporterStoreManager.swift"), encoding: .utf8)
        XCTAssertFalse(supporterViewText.contains("$19.99"), "SupporterView must never hardcode '$19.99'")
        XCTAssertFalse(storeManagerText.contains("$19.99"), "SupporterStoreManager must never hardcode '$19.99'")
    }

    // MARK: - 3. LinkedFoldersStore Security-Scoped Access Lease & Balanced Engine Cleanup

    @MainActor
    func testLinkedFoldersStoreBeginSecurityScopedAccessAndBalancedEngineLeases() async throws {
        let bookmarksURL = tempDir.appendingPathComponent("linked-folders.json")
        let linkedDir = tempDir.appendingPathComponent("LinkedMusic", isDirectory: true)
        let nestedDir = linkedDir.appendingPathComponent("Album", isDirectory: true)
        let siblingDir = tempDir.appendingPathComponent("LinkedMusicSibling", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)

        let store = LinkedFoldersStore(storageURL: bookmarksURL)
        // Empty path & empty store return nil safely
        XCTAssertNil(store.beginSecurityScopedAccess(forFilePath: ""))
        XCTAssertNil(store.beginSecurityScopedAccess(forFilePath: nestedDir.appendingPathComponent("01.wav").path))

        // Link a real folder and verify sibling prefix boundary never false-matches
        let creation = store.linkFolder(at: linkedDir)
        let record: LinkedFolderRecord
        switch creation {
        case .linked(let rec, _):
            record = rec
        case .fallbackToCopy(let reason):
            XCTFail("Expected temporary directory to link cleanly, got fallback: \(reason)")
            return
        }

        XCTAssertNotNil(store.resolve(recordID: record.id))
        XCTAssertNil(
            store.beginSecurityScopedAccess(forFilePath: siblingDir.appendingPathComponent("01.wav").path),
            "Path outside linked root with shared string prefix must never match"
        )

        // Exercise lease acquisition on nested file; if OS granted security scope, release closure must be idempotent.
        let nestedFile = nestedDir.appendingPathComponent("01.wav")
        try writeStereoWAV(to: nestedFile, sampleRate: 48_000, frameCount: 24_000)
        if let releaseLease = store.beginSecurityScopedAccess(forFilePath: nestedFile.path) {
            releaseLease()
            releaseLease() // Idempotent second call must not over-release
        }

        // Another LinkedFoldersStore pointing at the same file refreshes from disk automatically.
        let secondStore = LinkedFoldersStore(storageURL: bookmarksURL)
        XCTAssertEqual(secondStore.allRecords().map(\.id), [record.id])

        // Corrupt bookmark marks record unavailable and returns nil without throwing.
        let corruptID = UUID()
        let corruptDir = tempDir.appendingPathComponent("CorruptLinked", isDirectory: true)
        let corruptRecord = LinkedFolderRecord(
            id: corruptID,
            displayName: "Corrupt",
            rootPath: corruptDir.path,
            bookmarkData: Data([0xDE, 0xAD, 0xBE, 0xEF]),
            providerKind: .externalDrive
        )
        store.upsert(corruptRecord)
        XCTAssertNil(store.beginSecurityScopedAccess(forFilePath: corruptDir.appendingPathComponent("song.flac").path))
        XCTAssertEqual(store.record(id: corruptID)?.isCurrentlyAvailable, false)

        // Verify balanced acquire/release across MobileAudioEngine + MobileGaplessDecoderStream.
        let counter = AuditLeaseCounter()
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.securityScopedAccessResolver = { path in
            guard path == nestedFile.path else { return nil }
            return counter.acquire()
        }
        let track = Track(
            filePath: nestedFile.path,
            format: .wav,
            codecName: "WAV",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Scoped Track"
        )
        try await engine.play(track: track, startPaused: true)
        XCTAssertGreaterThanOrEqual(counter.acquired, 2)
        XCTAssertEqual(counter.acquired - counter.released, 1, "Active decoder stream must hold exactly 1 live lease")

        engine.stop()
        let allReleased = await eventually {
            counter.acquired == counter.released
        }
        XCTAssertTrue(allReleased, "Stopping engine must release all security-scoped leases (acquired=\(counter.acquired), released=\(counter.released))")

        // Also verify MobileGaplessDecoderStream releases primary & preloaded next leases cleanly.
        let decoder1 = try AudioDecoderFactory.open(url: nestedFile)
        let decoder2 = try AudioDecoderFactory.open(url: nestedFile)
        let streamCounter = AuditLeaseCounter()
        let stream = MobileGaplessDecoderStream(
            track: track,
            decoder: decoder1,
            outputSampleRate: 48_000.0,
            primaryAccessRelease: streamCounter.acquire()
        )
        stream.setPreloadedNext(track: track, decoder: decoder2, nextAccessRelease: streamCounter.acquire())
        XCTAssertEqual(streamCounter.acquired, 2)
        XCTAssertEqual(streamCounter.released, 0)
        stream.clearPreloadedNext()
        XCTAssertEqual(streamCounter.released, 1, "Clearing preloaded next track must release its lease immediately")
        stream.close()
        XCTAssertEqual(streamCounter.released, 2, "Closing stream must release primary lease immediately")
    }

    // MARK: - 4. Track & GroupedAlbum artworkFallbackFilePath Removal Guard

    func testTrackAndGroupedAlbumArtworkFallbackFilePathRespectsExplicitRemoval() {
        var defaultTrack = Track(filePath: "/Music/Album/01.flac", format: .flac, title: "One")
        defaultTrack.hasFrontCover = false
        defaultTrack.userEditedFields = []
        XCTAssertEqual(defaultTrack.artworkFallbackFilePath, "/Music/Album/01.flac")

        var editedOtherFieldTrack = Track(filePath: "/Music/Album/02.flac", format: .flac, title: "Two")
        editedOtherFieldTrack.hasFrontCover = false
        editedOtherFieldTrack.userEditedFields = [TrackMetadataField.title.rawValue]
        XCTAssertEqual(editedOtherFieldTrack.artworkFallbackFilePath, "/Music/Album/02.flac")

        var replacedArtworkTrack = Track(filePath: "/Music/Album/03.flac", format: .flac, title: "Three")
        replacedArtworkTrack.hasFrontCover = true
        replacedArtworkTrack.userEditedFields = [TrackMetadataField.artwork.rawValue]
        XCTAssertEqual(replacedArtworkTrack.artworkFallbackFilePath, "/Music/Album/03.flac")

        var removedArtworkTrack = Track(filePath: "/Music/Album/04.flac", format: .flac, title: "Four")
        removedArtworkTrack.hasFrontCover = false
        removedArtworkTrack.userEditedFields = [TrackMetadataField.artwork.rawValue]
        XCTAssertNil(
            removedArtworkTrack.artworkFallbackFilePath,
            "Explicitly removed artwork must suppress embedded file fallback"
        )

        let allRemovedAlbum = GroupedAlbum(
            id: "removed-album",
            title: "Removed Art",
            albumArtist: "Artist",
            releaseType: .album,
            year: 2024,
            discCount: 1,
            trackCount: 1,
            totalDurationSeconds: 200,
            artworkHash: nil,
            isCompilation: false,
            isLossless: true,
            isHiRes: false,
            genres: ["Ambient"],
            tracks: [removedArtworkTrack]
        )
        XCTAssertNil(allRemovedAlbum.artworkFallbackFilePath)

        let mixedAlbum = GroupedAlbum(
            id: "mixed-album",
            title: "Mixed Art",
            albumArtist: "Artist",
            releaseType: .album,
            year: 2024,
            discCount: 1,
            trackCount: 2,
            totalDurationSeconds: 400,
            artworkHash: nil,
            isCompilation: false,
            isLossless: true,
            isHiRes: false,
            genres: ["Ambient"],
            tracks: [removedArtworkTrack, defaultTrack]
        )
        XCTAssertEqual(mixedAlbum.artworkFallbackFilePath, defaultTrack.filePath)
    }

    // MARK: - 5. LibraryDatabase Bulk Sonic Features & Physical Editions/Links Round-Trip

    func testLibraryDatabaseBulkSonicFeaturesAndPhysicalEditionLinksRoundTrip() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }

        let emptySonic = try await db.fetchAllSonicFeatures()
        XCTAssertTrue(emptySonic.isEmpty)

        let t1 = Track(filePath: "/Music/sonic1.flac", format: .flac, title: "Pulse")
        let t2 = Track(filePath: "/Music/sonic2.flac", format: .flac, title: "Drift")
        try await db.upsertTracks([t1, t2])

        let feat1 = SonicFeaturesRecord(
            trackID: t1.id,
            vector: Data([0x01, 0x02, 0x03, 0x04]),
            bpm: 124.5,
            energy: 0.82,
            brightness: 0.61,
            analyzedAt: Date(timeIntervalSince1970: 1_710_000_000)
        )
        let feat2 = SonicFeaturesRecord(
            trackID: t2.id,
            vector: Data(),
            bpm: 78.0,
            energy: 0.25,
            brightness: 0.40,
            analyzedAt: Date(timeIntervalSince1970: 1_710_000_100)
        )
        try await db.upsertSonicFeatures(feat1)
        try await db.upsertSonicFeatures(feat2)

        let allSonic = try await db.fetchAllSonicFeatures()
        XCTAssertEqual(allSonic.count, 2)
        XCTAssertEqual(allSonic[t1.id]?.vector, feat1.vector)
        XCTAssertEqual(allSonic[t1.id]?.bpm ?? 0, 124.5, accuracy: 0.001)
        XCTAssertEqual(allSonic[t1.id]?.energy ?? 0, 0.82, accuracy: 0.001)
        XCTAssertEqual(allSonic[t2.id]?.vector, Data())
        XCTAssertEqual(allSonic[t2.id]?.brightness ?? 0, 0.40, accuracy: 0.001)

        // Bulk physical editions + links atomic replacement round-trip
        var edition1 = PhysicalEdition(
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            label: "Columbia",
            catalogNumber: "CS 8163",
            releaseYear: 1959,
            matrixRunout: ["XSM 47326-1A", "XSM 47327-1A"],
            mediaGrade: .nearMint,
            sleeveGrade: .veryGoodPlus,
            storageLocation: "Shelf A1"
        )
        let edition2 = PhysicalEdition(
            artist: "Radiohead",
            title: "OK Computer",
            format: .cd,
            label: "Parlophone",
            catalogNumber: "CDNODATA 02",
            releaseYear: 1997
        )

        let link1A = PhysicalEditionLink(editionID: edition1.id, trackID: t1.id, role: .needleDrop)
        let link1B = PhysicalEditionLink(editionID: edition1.id, trackID: t2.id, role: .matchedRelease)
        let link2A = PhysicalEditionLink(editionID: edition2.id, trackID: t2.id, role: .discRip)

        try await db.replacePhysicalEditionsAndLinks(
            editions: [edition1, edition2],
            linksByEditionID: [
                edition1.id: [link1A, link1B],
                edition2.id: [link2A]
            ]
        )

        let fetchedEditions = try await db.fetchAllPhysicalEditions()
        XCTAssertEqual(Set(fetchedEditions.map(\.id)), Set([edition1.id, edition2.id]))
        let fetchedLinks = try await db.fetchAllPhysicalEditionLinks()
        XCTAssertEqual(Set(fetchedLinks[edition1.id]?.map(\.trackID) ?? []), Set([t1.id, t2.id]))
        XCTAssertEqual(fetchedLinks[edition2.id]?.map(\.role), [.discRip])

        // Replace again: update edition1 metadata, shrink edition1 links to t2 only, clear edition2 links completely.
        edition1.storageLocation = "Vault Drawer 3"
        edition1.notes = "First stereo 6-eye pressing"
        let updatedLink1 = PhysicalEditionLink(editionID: edition1.id, trackID: t2.id, role: .needleDrop)

        try await db.replacePhysicalEditionsAndLinks(
            editions: [edition1, edition2],
            linksByEditionID: [
                edition1.id: [updatedLink1]
                // edition2 omitted -> stale links must be cleared atomically
            ]
        )

        let refreshedEditions = try await db.fetchAllPhysicalEditions()
        let refreshedEd1 = try XCTUnwrap(refreshedEditions.first(where: { $0.id == edition1.id }))
        XCTAssertEqual(refreshedEd1.storageLocation, "Vault Drawer 3")
        XCTAssertEqual(refreshedEd1.notes, "First stereo 6-eye pressing")

        let refreshedLinks = try await db.fetchAllPhysicalEditionLinks()
        XCTAssertEqual(refreshedLinks[edition1.id]?.map(\.trackID), [t2.id])
        XCTAssertEqual(refreshedLinks[edition1.id]?.first?.role, .needleDrop)
        XCTAssertNil(refreshedLinks[edition2.id], "Stale links for editions omitted from linksByEditionID must be cleared")
    }

    // MARK: - 6. MobileLibraryStore Plain Colon Titles Do Not Break Fuzzy Search

    @MainActor
    func testPlainColonTitlesUseFuzzySearchWhileStructuredPowerQueriesStillTrigger() async throws {
        // Plain colon titles must NOT be misclassified as structured field:value queries.
        XCTAssertFalse(MobileLibraryStore.isStructuredPowerQuery("Re: Stacks"))
        XCTAssertFalse(MobileLibraryStore.isStructuredPowerQuery("2001: A Space Odyssey"))
        XCTAssertFalse(MobileLibraryStore.isStructuredPowerQuery("Act II: Finale"))

        // Real power queries must continue to route through SearchQueryParser.
        XCTAssertTrue(MobileLibraryStore.isStructuredPowerQuery("artist:Bon"))
        XCTAssertTrue(MobileLibraryStore.isStructuredPowerQuery("year:2001"))
        XCTAssertTrue(MobileLibraryStore.isStructuredPowerQuery("lossless:true"))
        XCTAssertTrue(MobileLibraryStore.isStructuredPowerQuery("jazz OR ambient"))
        XCTAssertTrue(MobileLibraryStore.isStructuredPowerQuery("-live"))

        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }
        let cacheDir = tempDir.appendingPathComponent("ColonSearchCache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let bonIver = Track(
            filePath: "/Music/Bon Iver/For Emma/09 Re Stacks.flac",
            format: .flac,
            durationSeconds: 401,
            isLossless: true,
            title: "Re: Stacks",
            artists: ["Bon Iver"],
            album: "For Emma, Forever Ago",
            albumArtists: ["Bon Iver"]
        )
        let odyssey = Track(
            filePath: "/Music/Kubrick/2001/01 Also Sprach.flac",
            format: .flac,
            durationSeconds: 112,
            isLossless: true,
            title: "2001: A Space Odyssey",
            artists: ["Richard Strauss"],
            album: "2001: A Space Odyssey",
            albumArtists: ["Richard Strauss"]
        )
        try await db.upsertTracks([bonIver, odyssey])

        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()

        let reStacksExact = await store.search(query: "Re: Stacks")
        XCTAssertTrue(reStacksExact.songs.contains(where: { $0.trackID == bonIver.id }))

        let reStacksTypo = await store.search(query: "Re: Staks")
        XCTAssertTrue(reStacksTypo.songs.contains(where: { $0.trackID == bonIver.id }))

        let odysseyResults = await store.search(query: "2001: A Space Odyssey")
        XCTAssertTrue(odysseyResults.songs.contains(where: { $0.trackID == odyssey.id }))
        XCTAssertTrue(odysseyResults.albums.contains(where: { $0.album == "2001: A Space Odyssey" }))
    }

    // MARK: - 7. MobileAudioEngine Sleep Fade Range (2...15 s) & Private Audition DSP Label Redaction

    @MainActor
    func testSleepTimerFadeOutSupports2To15SecondsAndPrivateAuditionOmitsAuditionTrimLabel() async throws {
        // 1. MobilePlaybackController sleepTimerFadeOutSeconds accepts 2...15 s without clamping to 8 s.
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }
        let defaults = makeIsolatedDefaults()
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: defaults,
            enableSystemIntegration: false
        )

        controller.sleepTimerFadeOutSeconds = 12.0
        XCTAssertEqual(controller.sleepTimerFadeOutSeconds, 12.0, accuracy: 0.001, "Must not clamp 12 s fade to 8 s")

        controller.sleepTimerFadeOutSeconds = 15.0
        XCTAssertEqual(controller.sleepTimerFadeOutSeconds, 15.0, accuracy: 0.001)

        controller.sleepTimerFadeOutSeconds = 25.0
        XCTAssertEqual(controller.sleepTimerFadeOutSeconds, 15.0, accuracy: 0.001)

        controller.sleepTimerFadeOutSeconds = 0.5
        XCTAssertEqual(controller.sleepTimerFadeOutSeconds, 2.0, accuracy: 0.001)

        controller.sleepTimerFadeOutSeconds = 13.5
        let reloadedController = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        XCTAssertEqual(reloadedController.sleepTimerFadeOutSeconds, 13.5, accuracy: 0.001)

        // 2. MobileGaplessDecoderStream applies full 12 s end-of-track fade (starts at t=2s of 14s audio, not clamped to 8s/t=6s).
        let sampleRate = 8_000
        let totalSeconds = 14
        let fadeWavURL = tempDir.appendingPathComponent("fade14s.wav")
        try writeStereoWAV(to: fadeWavURL, sampleRate: sampleRate, frameCount: sampleRate * totalSeconds, frequencyHz: 440.0, amplitude: 0.5)
        let fadeTrack = Track(
            filePath: fadeWavURL.path,
            format: .wav,
            codecName: "WAV",
            sampleRate: sampleRate,
            bitDepth: 16,
            channels: 2,
            durationSeconds: Double(totalSeconds),
            isLossless: true,
            title: "Long Fade"
        )
        let decoder = try AudioDecoderFactory.open(url: fadeWavURL)
        let stream = MobileGaplessDecoderStream(track: fadeTrack, decoder: decoder, outputSampleRate: Double(sampleRate))
        defer { stream.close() }
        stream.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 12.0)

        var renderedLeft: [Float] = []
        renderedLeft.reserveCapacity(sampleRate * totalSeconds)
        var chunkL = [Float](repeating: 0, count: 4096)
        var chunkR = [Float](repeating: 0, count: 4096)
        while true {
            let step = try chunkL.withUnsafeMutableBufferPointer { lPtr in
                try chunkR.withUnsafeMutableBufferPointer { rPtr in
                    try stream.readStereoFrames(left: lPtr.baseAddress!, right: rPtr.baseAddress!, maxFrames: 4096)
                }
            }
            if step.frames > 0 {
                renderedLeft.append(contentsOf: chunkL[0..<step.frames])
            }
            if step.reachedEOF || step.frames == 0 {
                break
            }
        }

        XCTAssertEqual(renderedLeft.count, sampleRate * totalSeconds)
        let fullWindowRMS = rms(renderedLeft[0..<sampleRate])               // t = 0..1 s (before fade start at t = 2 s)
        let earlyFadeRMS = rms(renderedLeft[(4 * sampleRate)..<(5 * sampleRate)]) // t = 4..5 s (9..10 s before EOF; untouched if clamped to 8 s!)
        let tailFadeRMS = rms(renderedLeft[(13 * sampleRate)..<(14 * sampleRate)]) // t = 13..14 s (near EOF)

        XCTAssertGreaterThan(fullWindowRMS, 0.30)
        XCTAssertLessThan(
            earlyFadeRMS,
            fullWindowRMS * 0.94,
            "12 s fade must already attenuate at t=4..5s (9-10 s before EOF); clamping to 8 s would keep full gain"
        )
        XCTAssertLessThan(tailFadeRMS, fullWindowRMS * 0.10)

        // 3. Private audition applies audition gain trim silently without exposing "Audition Trim" in DSP stage labels.
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 12.0)

        let shortWavURL = tempDir.appendingPathComponent("abx.wav")
        try writeStereoWAV(to: shortWavURL, sampleRate: 48_000, frameCount: 24_000)
        let auditionTrack = Track(
            filePath: shortWavURL.path,
            format: .wav,
            codecName: "WAV",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.5,
            isLossless: true,
            title: "Edition A"
        )

        engine.setAuditionGainTrimDb(-3.5)
        XCTAssertFalse(engine.isPrivateAuditionActive)
        XCTAssertTrue(
            engine.activeDSPStageLabels().contains(where: { $0.contains("Audition Trim") }),
            "Non-private audition trim should remain visible in DSP stage labels"
        )

        try await engine.play(
            track: auditionTrack,
            startPaused: true,
            privateAudition: true,
            auditionGainTrimDb: -3.5
        )
        XCTAssertTrue(engine.isPrivateAuditionActive)
        XCTAssertEqual(engine.auditionGainTrimDb, -3.5, accuracy: 0.01)
        XCTAssertLessThan(engine.currentAuditionLinearGain, 0.75, "Audition gain trim must still be active on render thread")
        XCTAssertFalse(
            engine.activeDSPStageLabels().contains(where: { $0.contains("Audition Trim") }),
            "Private audition must omit 'Audition Trim' from DSP stage labels to avoid leaking blind ABX identity"
        )
        XCTAssertFalse(
            engine.currentFormatSnapshot.activeDSPStages.contains(where: { $0.contains("Audition Trim") })
        )

        engine.stop()
        XCTAssertFalse(engine.isPrivateAuditionActive)
        XCTAssertEqual(engine.auditionGainTrimDb, 0.0, accuracy: 0.001)
    }

    // MARK: - 8. MobileIntentRouter Cold setEQBypass, Lock Screen Redaction & Scene-Keyed Destination Routing

    @MainActor
    func testIntentRouterColdSetEQBypassLockScreenRedactionAndSceneKeyedDestinations() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }
        let defaults = makeIsolatedDefaults()

        // Preserve App Group lock-screen privacy key across test execution
        let privacyKey = "audio.sonokeep.mobile.hideTrackTitleOnLockScreen.v1"
        let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        let priorPrivacyValue = groupDefaults?.object(forKey: privacyKey)
        defer {
            if let priorPrivacyValue {
                groupDefaults?.set(priorPrivacyValue, forKey: privacyKey)
            } else {
                groupDefaults?.removeObject(forKey: privacyKey)
            }
        }

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        controller.hideTrackTitleOnLockScreen = false
        controller.isEQBypassedForCompare = false

        let router = MobileIntentRouter(database: db, registerSystemObservers: false)

        // A. Cold `.setEQBypass(Bool)` preserves target boolean across attach (does not invert via toggle).
        XCTAssertTrue(router.setEQBypass(true))
        XCTAssertEqual(router.queuedCommandCount, 1)
        router.attach(playbackController: controller, database: db)
        let bypassedAfterAttach = await eventually {
            controller.isEQBypassedForCompare == true
        }
        XCTAssertTrue(bypassedAfterAttach, "Cold setEQBypass(true) must apply upon controller attach")

        // Detach and buffer setEQBypass(true) again while already bypassed: must stay true (idempotent).
        router.detachPlaybackController()
        XCTAssertTrue(router.setEQBypass(true))
        router.attach(playbackController: controller, database: db)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        await Task.yield()
        XCTAssertTrue(controller.isEQBypassedForCompare, "Cold setEQBypass(true) must not toggle an already-bypassed EQ off")

        // Detach and buffer setEQBypass(false): must clear bypass cleanly.
        router.detachPlaybackController()
        XCTAssertFalse(router.setEQBypass(false))
        router.attach(playbackController: controller, database: db)
        let unbypassedAfterAttach = await eventually {
            controller.isEQBypassedForCompare == false
        }
        XCTAssertTrue(unbypassedAfterAttach, "Cold setEQBypass(false) must re-enable EQ upon attach")

        // Widget explicit targetIdentifier path routes to setEQBypass(_:)
        await router.executeWidgetCommand(PendingWidgetCommand(kind: .toggleEQBypass, targetIdentifier: "true"))
        XCTAssertTrue(controller.isEQBypassedForCompare)
        await router.executeWidgetCommand(PendingWidgetCommand(kind: .toggleEQBypass, targetIdentifier: "false"))
        XCTAssertFalse(controller.isEQBypassedForCompare)

        // B. Lock Screen Privacy Mode redacts title, artist, and album in `currentTrackInfoSummary()`.
        let wavURL = tempDir.appendingPathComponent("secret.wav")
        try writeStereoWAV(to: wavURL, sampleRate: 48_000, frameCount: 48_000 * 2)
        let secretTrack = Track(
            filePath: wavURL.path,
            format: .wav,
            codecName: "WAV",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 2.0,
            isLossless: true,
            title: "Secret Master Take",
            artists: ["Confidential Artist"],
            album: "Private Vault",
            albumArtists: ["Confidential Artist"]
        )
        try await db.upsertTrack(secretTrack)
        await controller.play(tracks: [secretTrack], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)

        let normalSummary = try XCTUnwrap(router.currentTrackInfoSummary())
        XCTAssertTrue(normalSummary.contains("Secret Master Take"))
        XCTAssertTrue(normalSummary.contains("Confidential Artist"))
        XCTAssertTrue(normalSummary.contains("Private Vault"))

        controller.hideTrackTitleOnLockScreen = true
        let redactedPlayingSummary = try XCTUnwrap(router.currentTrackInfoSummary())
        XCTAssertTrue(redactedPlayingSummary.contains("SonoKeep"))
        XCTAssertTrue(redactedPlayingSummary.contains("Private Listening"))
        XCTAssertFalse(redactedPlayingSummary.contains("Secret Master Take"))
        XCTAssertFalse(redactedPlayingSummary.contains("Confidential Artist"))
        XCTAssertFalse(redactedPlayingSummary.contains("Private Vault"))

        controller.togglePlayPause()
        let isPaused = await eventually { !controller.isPlaying }
        XCTAssertTrue(isPaused)
        let redactedPausedSummary = try XCTUnwrap(router.currentTrackInfoSummary())
        XCTAssertTrue(redactedPausedSummary.contains("SonoKeep"))
        XCTAssertTrue(redactedPausedSummary.contains("Paused"))
        XCTAssertFalse(redactedPausedSummary.contains("Secret Master Take"))
        controller.stopPlayback()

        // C. Scene-keyed destination handlers & pendingDestination consumption.
        let destRouter = MobileIntentRouter(database: db, registerSystemObservers: false)
        destRouter.openDestination(.loved)
        XCTAssertEqual(destRouter.pendingDestination, .loved)

        let sceneA = UUID()
        let sceneB = UUID()
        var receivedA: [MobileDeepLinkDestination] = []
        var receivedB: [MobileDeepLinkDestination] = []

        // First registered scene consumes pendingDestination immediately.
        destRouter.registerDestinationHandler(id: sceneA) { receivedA.append($0) }
        XCTAssertEqual(receivedA, [.loved])
        XCTAssertNil(destRouter.pendingDestination)

        // Second scene does NOT replay the already-consumed destination.
        destRouter.registerDestinationHandler(id: sceneB) { receivedB.append($0) }
        XCTAssertTrue(receivedB.isEmpty)

        // New destination routes to the most recently active scene (scene B).
        destRouter.openDestination(.search)
        XCTAssertEqual(receivedB, [.search])
        XCTAssertEqual(receivedA, [.loved])

        // Closing scene B falls back cleanly to still-live scene A.
        destRouter.unregisterDestinationHandler(id: sceneB)
        destRouter.openDestination(.library)
        XCTAssertEqual(receivedA, [.loved, .library])
        XCTAssertEqual(receivedB, [.search])

        // Closing all scenes buffers pendingDestination until consumed once.
        destRouter.unregisterDestinationHandler(id: sceneA)
        destRouter.openDestination(.nowPlaying)
        XCTAssertEqual(destRouter.pendingDestination, .nowPlaying)
        XCTAssertEqual(destRouter.consumePendingDestination(), .nowPlaying)
        XCTAssertNil(destRouter.pendingDestination)
        XCTAssertNil(destRouter.consumePendingDestination())
    }

    // MARK: - 9. MobileSyncScheduler `.skpart` AAC-256 Suffix & Transcode Preference Matching

    func testSyncSchedulerPartFileURLAndLocalTranscodePreferenceMatching() throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }
        let musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        let stagingDir = tempDir.appendingPathComponent("Staging", isDirectory: true)
        let artworkDir = tempDir.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)

        let scheduler = MobileSyncScheduler(
            database: db,
            musicDirectoryURL: musicDir,
            stagingDirectoryURL: stagingDir,
            artworkCacheDirectoryURL: artworkDir
        )

        let sha = "a1b2c3d4e5f60718"
        let losslessPart = scheduler.partFileURL(forContentSHA256: sha, preferAAC256: false)
        let aacPart = scheduler.partFileURL(forContentSHA256: sha, preferAAC256: true)
        XCTAssertEqual(losslessPart.lastPathComponent, "\(sha).skpart")
        XCTAssertEqual(aacPart.lastPathComponent, "\(sha)-aac256.skpart")
        XCTAssertNotEqual(losslessPart, aacPart)

        // Independent partial byte offsets for lossless vs AAC-256 staging files
        try Data(repeating: 0x11, count: 4_096).write(to: losslessPart)
        try Data(repeating: 0x22, count: 1_536).write(to: aacPart)
        XCTAssertEqual(scheduler.partialFileByteOffset(forContentSHA256: sha, preferAAC256: false), 4_096)
        XCTAssertEqual(scheduler.partialFileByteOffset(forContentSHA256: sha, preferAAC256: true), 1_536)

        let losslessSource = Track(filePath: "/mac/master.flac", format: .flac, isLossless: true, title: "Master")
        let lossySource = Track(filePath: "/mac/radio.mp3", format: .mp3, isLossless: false, title: "Radio")

        // When Save Space AAC-256 is OFF, a local `-aac256.m4a` copy of a lossless source must be upgraded.
        XCTAssertFalse(
            MobileSyncScheduler.localFileMatchesTranscodePreference(
                filePath: "/Music/\(sha)-aac256.m4a",
                sourceTrack: losslessSource,
                preferAAC256: false
            )
        )
        // When Save Space AAC-256 is ON, both `-aac256.m4a` and already-present lossless `.flac` match.
        XCTAssertTrue(
            MobileSyncScheduler.localFileMatchesTranscodePreference(
                filePath: "/Music/\(sha)-aac256.m4a",
                sourceTrack: losslessSource,
                preferAAC256: true
            )
        )
        XCTAssertTrue(
            MobileSyncScheduler.localFileMatchesTranscodePreference(
                filePath: "/Music/\(sha).flac",
                sourceTrack: losslessSource,
                preferAAC256: false
            )
        )
        XCTAssertTrue(
            MobileSyncScheduler.localFileMatchesTranscodePreference(
                filePath: "/Music/\(sha).flac",
                sourceTrack: losslessSource,
                preferAAC256: true
            )
        )
        // Non-lossless source is unaffected by AAC-256 upgrade preference.
        XCTAssertTrue(
            MobileSyncScheduler.localFileMatchesTranscodePreference(
                filePath: "/Music/\(sha).mp3",
                sourceTrack: lossySource,
                preferAAC256: false
            )
        )
    }

    // MARK: - 10. MobileRemoteControlClient Background Polling Suspend & Resume

    private final class InMemoryRemotePairingStore: RemotePairingStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var record: RemotePairingRecord?

        var stored: RemotePairingRecord? {
            lock.withLock { record }
        }

        func read() throws -> RemotePairingRecord? {
            lock.withLock { record }
        }

        func save(_ pairing: RemotePairingRecord) throws {
            lock.withLock { record = pairing }
        }

        func forget() -> Bool {
            lock.withLock { record = nil }
            return true
        }
    }

    @MainActor
    func testRemoteControlClientSuspendsPollingInBackgroundAndResumesInForeground() async throws {
        let server = LoopbackRemoteStatusServer()
        let port = try await server.start()
        defer { server.stop() }

        let pairingStore = InMemoryRemotePairingStore()
        let client = MobileRemoteControlClient(
            pollingInterval: .milliseconds(50),
            pairingStore: pairingStore,
            userDefaults: makeIsolatedDefaults()
        )
        defer { client.forgetMac() }

        client.hostAddress = "127.0.0.1"
        client.portText = String(port)
        client.pairingToken = "audit-loopback-token"
        client.connectAndStartPolling()

        let connected = await eventually {
            client.isConnected && server.requestCount >= 1
        }
        XCTAssertTrue(connected, "Remote client should connect and complete initial status poll against loopback server")
        XCTAssertEqual(pairingStore.stored?.token, "audit-loopback-token")

        // Suspend polling for background: active connection state stays intact and polling pauses.
        client.suspendPollingForBackground()
        await client.waitForSuspendedPollToSettle()
        await server.drainQueue()
        XCTAssertTrue(client.isConnected, "Suspending polling for background must preserve connected state")
        let countAfterSuspend = server.requestCount

        // Wait 4x the 50 ms polling interval to verify zero background polls fire.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(
            server.requestCount,
            countAfterSuspend,
            "No status polls should fire while polling is suspended for background"
        )

        // Resuming from background restarts polling immediately and fetches fresh state.
        client.resumePollingFromBackground()
        let resumed = await eventually {
            server.requestCount > countAfterSuspend
        }
        XCTAssertTrue(resumed, "Resuming from background must immediately restart status polling")
        XCTAssertTrue(client.isConnected)

        // Calling resumePollingFromBackground after disconnect must remain disconnected.
        client.disconnect()
        XCTAssertEqual(client.connectionState, .disconnected)
        client.resumePollingFromBackground()
        XCTAssertEqual(client.connectionState, .disconnected)

        client.forgetMac()
        XCTAssertNil(pairingStore.stored)
    }

    // MARK: - 11. CarPlayTemplateBuilder Pagination Beyond effectiveItemLimit

    @MainActor
    func testCarPlayTemplateBuilderPaginatesBeyondEffectiveItemLimitWithoutDroppingTracks() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }
        let router = MobileIntentRouter(database: db, registerSystemObservers: false)
        let builder = CarPlayTemplateBuilder(router: router)

        let itemLimit = CarPlayTemplateBuilder.effectiveItemLimit
        let sectionLimit = CarPlayTemplateBuilder.effectiveSectionLimit

        // A. Album detail pagination (InPlacePaginatedTrackBrowser) beyond effectiveItemLimit.
        if itemLimit <= 1_000 {
            let trackCount = max(18, itemLimit + 7)
            let tracks: [Track] = (1...trackCount).map { idx in
                Track(
                    filePath: String(format: "/Music/BoxSet/%02d.flac", idx),
                    format: .flac,
                    durationSeconds: 180,
                    isLossless: true,
                    title: String(format: "Movement %02d", idx),
                    artists: ["Archive Ensemble"],
                    album: "Complete Works",
                    albumArtists: ["Archive Ensemble"],
                    trackNumber: idx,
                    discNumber: 1
                )
            }
            let largeAlbum = GroupedAlbum(
                id: "complete-works",
                title: "Complete Works",
                albumArtist: "Archive Ensemble",
                releaseType: .album,
                year: 2020,
                discCount: 1,
                trackCount: tracks.count,
                totalDurationSeconds: Double(tracks.count * 180),
                artworkHash: nil,
                isCompilation: false,
                isLossless: true,
                isHiRes: false,
                genres: ["Classical"],
                tracks: tracks
            )

            let template = builder.buildAlbumDetailTemplate(album: largeAlbum, onPresentNowPlaying: {})

            func allItems(in tmpl: CPListTemplate) -> [CPListItem] {
                tmpl.sections.flatMap { section in
                    section.items.compactMap { $0 as? CPListItem }
                }
            }

            var seenTrackTitles: [String] = []
            var pagesVisited = 0
            let maxPages = trackCount + 2

            while pagesVisited < maxPages {
                pagesVisited += 1
                let items = allItems(in: template)
                XCTAssertLessThanOrEqual(items.count, itemLimit, "Page \(pagesVisited) exceeded CarPlay effectiveItemLimit")
                XCTAssertLessThanOrEqual(template.sections.count, sectionLimit, "Page \(pagesVisited) exceeded CarPlay effectiveSectionLimit")

                let pageTracks = items.compactMap(\.text).filter { $0.contains("Movement ") }
                seenTrackTitles.append(contentsOf: pageTracks)

                if pagesVisited == 1 {
                    XCTAssertFalse(items.contains(where: { $0.text == "Previous Page" }))
                } else {
                    XCTAssertTrue(items.contains(where: { $0.text == "Previous Page" }))
                }

                guard let nextItem = items.first(where: { $0.text == "Next Page" }) else {
                    break
                }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    nextItem.handler?(nextItem) {
                        continuation.resume()
                    }
                }
            }

            XCTAssertGreaterThan(pagesVisited, 1, "Album with \(trackCount) tracks (> limit \(itemLimit)) must paginate across multiple pages")
            XCTAssertEqual(seenTrackTitles.count, trackCount, "Every track must appear exactly once across all pages")
            XCTAssertEqual(Set(seenTrackTitles).count, trackCount, "Pagination must never duplicate tracks across pages")

            // Step back one page using Previous Page control.
            let prevItem = try XCTUnwrap(
                allItems(in: template).first(where: { $0.text == "Previous Page" }),
                "Last page of paginated album must expose a Previous Page control"
            )
            let prevHandler = try XCTUnwrap(prevItem.handler, "Previous Page item must provide a selection handler")
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                prevHandler(prevItem) {
                    continuation.resume()
                }
            }
            XCTAssertTrue(allItems(in: template).contains(where: { $0.text == "Next Page" }))
        }

        // B. Deterministic folder browser pagination with explicit itemLimit = 6, sectionLimit = 2.
        let folderTracks: [Track] = (1...14).map { idx in
            Track(
                filePath: String(format: "/Music/Folder/%02d.flac", idx),
                format: .flac,
                durationSeconds: 120,
                isLossless: true,
                title: String(format: "Folder Song %02d", idx),
                artists: ["Folder Artist"],
                album: "Folder Album",
                albumArtists: ["Folder Artist"],
                trackNumber: idx
            )
        }
        let folderNode = MobileFolderNode(
            id: "/Music/Folder",
            name: "Folder",
            path: "/Music/Folder",
            subfolders: [],
            tracks: folderTracks,
            totalTrackCount: folderTracks.count
        )
        let folderTemplate = CPListTemplate(title: "Folders", sections: [])
        let folderBrowser = CarPlayTemplateBuilder.InPlaceFolderBrowser(
            template: folderTemplate,
            builder: builder,
            rootTitle: "Folders",
            rootSubfolders: [folderNode],
            onPresentNowPlaying: {},
            itemLimit: 6,
            sectionLimit: 2,
            initialPath: [folderNode]
        )
        folderBrowser.renderCurrent(pageIndex: 0)

        var seenFolderSongs: [String] = []
        var folderPages = 0
        while folderPages < 20 {
            folderPages += 1
            let items = folderTemplate.sections.flatMap { $0.items.compactMap { $0 as? CPListItem } }
            XCTAssertLessThanOrEqual(items.count, 6)
            XCTAssertLessThanOrEqual(folderTemplate.sections.count, 2)
            seenFolderSongs.append(contentsOf: items.compactMap(\.text).filter { $0.hasPrefix("Folder Song ") })

            guard let nextItem = items.first(where: { $0.text == "Next Page" }) else { break }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                nextItem.handler?(nextItem) {
                    continuation.resume()
                }
            }
        }
        XCTAssertGreaterThan(folderPages, 1)
        XCTAssertEqual(seenFolderSongs.count, folderTracks.count)
        XCTAssertEqual(Set(seenFolderSongs).count, folderTracks.count)
    }

    // MARK: - 12. Info.plist & PrivacyInfo.xcprivacy Hygiene Checks

    /// iOS ends the app when "Save Image" is chosen in a share sheet and this text is missing.
    func testSharedPicturesCanBeSavedToPhotos() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String
        XCTAssertFalse(text?.isEmpty ?? true)
    }

    func testInfoPlistAndPrivacyManifestHygiene() throws {
        let infoPlistURL = Self.iosRootURL.appendingPathComponent("Sources/App/Info.plist")

        let plist: [String: Any]
        if FileManager.default.fileExists(atPath: infoPlistURL.path) {
            let data = try Data(contentsOf: infoPlistURL)
            plist = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                "Unable to parse iOS/Sources/App/Info.plist"
            )
        } else {
            plist = try XCTUnwrap(Bundle.main.infoDictionary)
        }

        // ATS allows local networking only (no arbitrary loads)
        let ats = try XCTUnwrap(plist["NSAppTransportSecurity"] as? [String: Any])
        XCTAssertEqual(ats["NSAllowsLocalNetworking"] as? Bool, true)
        XCTAssertNotEqual(ats["NSAllowsArbitraryLoads"] as? Bool, true)

        // Export compliance declaration
        XCTAssertEqual(plist["ITSAppUsesNonExemptEncryption"] as? Bool, false)

        // Sandbox hygiene: UIFileSharingEnabled must not expose internal DB/files in Finder/iTunes
        XCTAssertNil(plist["UIFileSharingEnabled"], "UIFileSharingEnabled must be absent from Info.plist")

        // Bonjour services must contain only SonoKeep services and never generic _http._tcp
        let bonjour = try XCTUnwrap(plist["NSBonjourServices"] as? [String])
        XCTAssertFalse(bonjour.contains("_http._tcp"), "_http._tcp must not be declared in NSBonjourServices")
        XCTAssertTrue(bonjour.contains("_sonokeep-sync._tcp"))
        XCTAssertTrue(bonjour.contains("_sonokeep-pair._tcp"))
        XCTAssertTrue(bonjour.contains("_sonokeep-remote._tcp"))

        // PrivacyInfo.xcprivacy manifests across App, Widgets, and ShareExtension
        let appPrivacyURL = Self.iosRootURL.appendingPathComponent("Sources/Resources/PrivacyInfo.xcprivacy")
        // Said openly: a green test must not mean that nothing was looked at.
        try XCTSkipUnless(FileManager.default.fileExists(atPath: appPrivacyURL.path), "The sources are not on this machine")

        let widgetPrivacyURL = Self.iosRootURL.appendingPathComponent("Widgets/PrivacyInfo.xcprivacy")
        let sharePrivacyURL = Self.iosRootURL.appendingPathComponent("ShareExtension/PrivacyInfo.xcprivacy")

        for (label, url) in [
            ("App", appPrivacyURL),
            ("Widgets", widgetPrivacyURL),
            ("ShareExtension", sharePrivacyURL)
        ] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing PrivacyInfo.xcprivacy for \(label)")
            let data = try Data(contentsOf: url)
            let manifest = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                "Invalid PrivacyInfo.xcprivacy for \(label)"
            )
            XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false, "\(label) must declare NSPrivacyTracking = false")
            XCTAssertEqual((manifest["NSPrivacyTrackingDomains"] as? [Any])?.count, 0, "\(label) must have empty tracking domains")
            XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0, "\(label) must collect zero data types")

            let apiTypes = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
            XCTAssertFalse(apiTypes.isEmpty, "\(label) must declare required-reason APIs")
            for entry in apiTypes {
                let apiType = try XCTUnwrap(entry["NSPrivacyAccessedAPIType"] as? String)
                let reasons = try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])
                XCTAssertFalse(apiType.isEmpty)
                XCTAssertFalse(reasons.isEmpty, "\(label) missing reason codes for \(apiType)")
            }

            if label == "Widgets" {
                let declared = Set(apiTypes.compactMap { $0["NSPrivacyAccessedAPIType"] as? String })
                XCTAssertFalse(declared.contains("NSPrivacyAccessedAPICategoryDiskSpace"), "Widgets manifest must not declare unused DiskSpace API")
                XCTAssertFalse(declared.contains("NSPrivacyAccessedAPICategorySystemBootTime"), "Widgets manifest must not declare unused SystemBootTime API")
            }
            if label == "ShareExtension" {
                let declared = Set(apiTypes.compactMap { $0["NSPrivacyAccessedAPIType"] as? String })
                // UserDefaults: not in the extension's own files, but in SonoKeepCore, which is linked into it.
                XCTAssertEqual(
                    declared,
                    Set([
                        "NSPrivacyAccessedAPICategoryFileTimestamp",
                        "NSPrivacyAccessedAPICategoryDiskSpace",
                        "NSPrivacyAccessedAPICategoryUserDefaults"
                    ])
                )
            }
        }
    }
}
