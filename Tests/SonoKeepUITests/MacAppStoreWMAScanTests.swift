import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class MacAppStoreWMAScanTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMASWMATests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func writeMinimalWAV(to url: URL) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 441
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(Data(count: dataSize))

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wav.write(to: url, options: .atomic)
    }

    func testWMARemovedFromSupportedExtensionsInMacAppStoreBuild() {
        #if MAC_APP_STORE
        XCTAssertFalse(
            AudioFormat.supportedExtensions.contains("wma"),
            "Mac App Store build must not advertise .wma in AudioFormat.supportedExtensions"
        )
        XCTAssertFalse(AudioFormat.isSupportedInCurrentBuild(fileExtension: "wma"))
        XCTAssertTrue(AudioFormat.isUnsupportedInMacAppStore(fileExtension: "wma"))
        #else
        XCTAssertTrue(
            AudioFormat.supportedExtensions.contains("wma"),
            "Direct build should continue supporting .wma"
        )
        XCTAssertTrue(AudioFormat.isSupportedInCurrentBuild(fileExtension: "wma"))
        XCTAssertFalse(AudioFormat.isUnsupportedInMacAppStore(fileExtension: "wma"))
        #endif

        // Parameterized MAS helper checks run in both standard and -DMAC_APP_STORE builds.
        XCTAssertFalse(AudioFormat.isSupportedInCurrentBuild(fileExtension: "wma", isMacAppStore: true))
        XCTAssertFalse(AudioFormat.isSupportedInCurrentBuild(fileExtension: "WMA", isMacAppStore: true))
        XCTAssertTrue(AudioFormat.isSupportedInCurrentBuild(fileExtension: "flac", isMacAppStore: true))
        XCTAssertTrue(AudioFormat.isUnsupportedInMacAppStore(fileExtension: "wma", isMacAppStore: true))
        XCTAssertFalse(AudioFormat.isUnsupportedInMacAppStore(fileExtension: "wma", isMacAppStore: false))
        XCTAssertFalse(AudioFormat.isUnsupportedInMacAppStore(fileExtension: "flac", isMacAppStore: true))

        XCTAssertNil(AudioFormat.macAppStoreSkippedWMAMessage(count: 0))
        XCTAssertEqual(
            AudioFormat.macAppStoreSkippedWMAMessage(count: 1),
            "Skipped 1 WMA file. WMA playback is not supported in the Mac App Store build."
        )
        XCTAssertEqual(
            AudioFormat.macAppStoreSkippedWMAMessage(count: 2),
            "Skipped 2 WMA files. WMA playback is not supported in the Mac App Store build."
        )
    }

    func testFolderWatcherDetailedScanFiltersAndCountsWMAForMacAppStore() async throws {
        let musicDir = tempDir.appendingPathComponent("DetailedScanMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let wavURL = musicDir.appendingPathComponent("01 Supported.wav")
        let wma1 = musicDir.appendingPathComponent("02 Legacy.wma")
        let wma2 = musicDir.appendingPathComponent("03 Another.WMA")
        let hiddenWMA = musicDir.appendingPathComponent(".hidden.wma")
        try writeMinimalWAV(to: wavURL)
        try Data("fake-wma-1".utf8).write(to: wma1)
        try Data("fake-wma-2".utf8).write(to: wma2)
        try Data("hidden-wma".utf8).write(to: hiddenWMA)

        let source = LibrarySource(name: "Detailed Source", rootPath: musicDir.path)

        let masDiscovery = try await FolderWatcher.scanSourceDetailed(source, isMacAppStore: true)
        XCTAssertEqual(masDiscovery.supportedURLs.map(\.lastPathComponent), ["01 Supported.wav"])
        XCTAssertEqual(masDiscovery.skippedWMACount, 2)
        XCTAssertEqual(masDiscovery.skippedWMAURLs.map(\.lastPathComponent), ["02 Legacy.wma", "03 Another.WMA"])

        let directDiscovery = try await FolderWatcher.scanSourceDetailed(source, isMacAppStore: false)
        XCTAssertEqual(directDiscovery.skippedWMACount, 0)
        XCTAssertEqual(
            directDiscovery.supportedURLs.map(\.lastPathComponent),
            ["01 Supported.wav", "02 Legacy.wma", "03 Another.WMA"]
        )
    }

    func testScanSourceSkipsWMAAndInformsUserWithSingularAndPluralMessages() async throws {
        let appState = AppState(
            appDataDirectory: tempDir.appendingPathComponent("AppData-SingularPlural", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await appState.bootstrap()

        // 1. Mixed folder with 1 WAV + 1 WMA (singular message)
        let mixedDir = tempDir.appendingPathComponent("MixedSingleWMA", isDirectory: true)
        try FileManager.default.createDirectory(at: mixedDir, withIntermediateDirectories: true)
        try writeMinimalWAV(to: mixedDir.appendingPathComponent("01 Track.wav"))
        try Data("fake-wma".utf8).write(to: mixedDir.appendingPathComponent("02 Unsupported.wma"))

        let mixedSource = LibrarySource(name: "Mixed Single", rootPath: mixedDir.path)
        try await appState.database.upsertSource(mixedSource)
        appState.sources = [mixedSource]

        await appState.scanSource(mixedSource, isMacAppStore: true)

        XCTAssertEqual(appState.allTracks.count, 1)
        let singularDetail = try XCTUnwrap(appState.toast?.detail)
        XCTAssertTrue(
            singularDetail.contains("Skipped 1 WMA file. WMA playback is not supported in the Mac App Store build."),
            "Unexpected singular toast detail: \(singularDetail)"
        )

        // 2. Folder with 2 WMA files only (plural message)
        let wmaOnlyDir = tempDir.appendingPathComponent("TwoWMAsOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: wmaOnlyDir, withIntermediateDirectories: true)
        try Data("fake-wma-1".utf8).write(to: wmaOnlyDir.appendingPathComponent("01 Track One.wma"))
        try Data("fake-wma-2".utf8).write(to: wmaOnlyDir.appendingPathComponent("02 Track Two.wma"))

        let wmaOnlySource = LibrarySource(name: "WMA Folder", rootPath: wmaOnlyDir.path)
        try await appState.database.upsertSource(wmaOnlySource)
        appState.sources = [mixedSource, wmaOnlySource]

        await appState.scanSource(wmaOnlySource, isMacAppStore: true)

        XCTAssertEqual(appState.allTracks.count, 1)
        let pluralDetail = try XCTUnwrap(appState.toast?.detail)
        XCTAssertTrue(
            pluralDetail.contains("Skipped 2 WMA files. WMA playback is not supported in the Mac App Store build."),
            "Unexpected plural toast detail: \(pluralDetail)"
        )
    }

    func testScanSourceSkipsWMAAndInformsUserInMacAppStoreBuild() async throws {
        let musicDir = tempDir.appendingPathComponent("MixedMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let wma1 = musicDir.appendingPathComponent("01 Track One.wma")
        let wma2 = musicDir.appendingPathComponent("02 Track Two.wma")
        try Data("fake-wma-1".utf8).write(to: wma1)
        try Data("fake-wma-2".utf8).write(to: wma2)

        let source = LibrarySource(name: "Mixed Folder", rootPath: musicDir.path)

        #if MAC_APP_STORE
        let scannedURLs = try await FolderWatcher.scanSource(source)
        XCTAssertTrue(scannedURLs.isEmpty, "MAS FolderWatcher.scanSource must skip .wma files")

        let appState = AppState(
            appDataDirectory: tempDir.appendingPathComponent("AppData", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await appState.bootstrap()
        try await appState.database.upsertSource(source)
        appState.sources = [source]

        await appState.scanSource(source)

        XCTAssertTrue(appState.allTracks.isEmpty)
        let detail = try XCTUnwrap(appState.toast?.detail, "Expected toast explaining skipped WMA files")
        XCTAssertTrue(
            detail.contains("Skipped 2 WMA files. WMA playback is not supported in the Mac App Store build."),
            "Unexpected toast detail: \(detail)"
        )
        #endif
    }

    func testNewMusicInboxServiceSkipsWMAAndReportsWarningInMacAppStoreMode() throws {
        let watchDir = tempDir.appendingPathComponent("InboxWatch", isDirectory: true)
        let albumDir = watchDir.appendingPathComponent("Artist - Album", isDirectory: true)
        let libraryRoot = tempDir.appendingPathComponent("LibraryRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

        try writeMinimalWAV(to: albumDir.appendingPathComponent("01 Song.wav"))
        try Data("wma-bytes".utf8).write(to: albumDir.appendingPathComponent("02 Bonus.wma"))

        let service = NewMusicInboxService()
        let result = try service.scan(
            watchFolders: [watchDir],
            libraryRoot: libraryRoot,
            isMacAppStore: true
        )

        XCTAssertEqual(result.albumGroups.count, 1)
        XCTAssertEqual(result.albumGroups.first?.tracks.count, 1)
        XCTAssertTrue(
            result.warnings.contains("Skipped 1 WMA file. WMA playback is not supported in the Mac App Store build."),
            "Expected inbox scan warning for skipped WMA file, got: \(result.warnings)"
        )
    }

    // MARK: - Phase 1 Audit Bugs #6 & #7: TrackTableView WMA drop acceptance & Playlist drop WMA toast

    func testBug6_TrackTableAcceptsWMADropInMacAppStoreSoSkippedNoticeCanAppear() throws {
        let dropDir = tempDir.appendingPathComponent("TrackTableDrop", isDirectory: true)
        try FileManager.default.createDirectory(at: dropDir, withIntermediateDirectories: true)
        let wmaURL = dropDir.appendingPathComponent("01 Legacy.wma")
        let txtURL = dropDir.appendingPathComponent("notes.txt")
        let wavURL = dropDir.appendingPathComponent("02 Supported.wav")
        try Data("fake-wma".utf8).write(to: wmaURL)
        try Data("hello".utf8).write(to: txtURL)
        try writeMinimalWAV(to: wavURL)

        XCTAssertTrue(
            TrackTableView.isImportableFileOrFolder(wmaURL, isMacAppStore: true),
            "TrackTableView must accept .wma drops in MAS builds so importDroppedURLs can show the WMA skipped notice."
        )
        XCTAssertTrue(TrackTableView.isImportableFileOrFolder(wavURL, isMacAppStore: true))
        XCTAssertFalse(TrackTableView.isImportableFileOrFolder(txtURL, isMacAppStore: true))
        XCTAssertTrue(TrackTableView.isImportableFileOrFolder(wmaURL, isMacAppStore: false))
    }

    func testBug7_ImportDroppedURLsIntoPlaylistShowsWMANoticeWhenWMAFilesAreSkipped() async throws {
        let appState = AppState(
            appDataDirectory: tempDir.appendingPathComponent("AppData-PlaylistDropWMA", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await appState.bootstrap()
        await appState.createManualPlaylist(name: "Drop Target")
        let playlist = try XCTUnwrap(appState.manualPlaylists.first(where: { $0.name == "Drop Target" }))

        let dropDir = tempDir.appendingPathComponent("PlaylistDropFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: dropDir, withIntermediateDirectories: true)
        let wavURL = dropDir.appendingPathComponent("01 Good.wav")
        let wma1 = dropDir.appendingPathComponent("02 SkipOne.wma")
        let wma2 = dropDir.appendingPathComponent("03 SkipTwo.WMA")
        try writeMinimalWAV(to: wavURL)
        try Data("fake-wma-1".utf8).write(to: wma1)
        try Data("fake-wma-2".utf8).write(to: wma2)

        // 1. Mixed drop (1 WAV + 2 WMAs) onto a manual playlist: imports WAV into playlist AND shows plural WMA notice!
        await appState.importDroppedURLs([wavURL, wma1, wma2], targetPlaylistID: playlist.id, isMacAppStore: true)
        let updatedPlaylist = try XCTUnwrap(appState.manualPlaylists.first(where: { $0.id == playlist.id }))
        XCTAssertEqual(updatedPlaylist.trackIDs.count, 1)
        let mixedToastDetail = try XCTUnwrap(appState.toast?.detail)
        XCTAssertTrue(
            mixedToastDetail.contains("Skipped 2 WMA files. WMA playback is not supported in the Mac App Store build."),
            "Dropping mixed WAV+WMA onto a playlist must still show the WMA skipped notice. Got: \(mixedToastDetail)"
        )

        // 2. WMA-only drop onto a manual playlist: shows singular WMA notice
        await appState.importDroppedURLs([wma1], targetPlaylistID: playlist.id, isMacAppStore: true)
        let wmaOnlyDetail = try XCTUnwrap(appState.toast?.detail)
        XCTAssertTrue(
            wmaOnlyDetail.contains("Skipped 1 WMA file. WMA playback is not supported in the Mac App Store build."),
            "Dropping only WMA onto a playlist must show the WMA skipped notice. Got: \(wmaOnlyDetail)"
        )

        // 3. Aggregated multi-file Finder-open message verification (N WMA files -> single plural message)
        XCTAssertEqual(
            AudioFormat.macAppStoreSkippedWMAMessage(count: 3),
            "Skipped 3 WMA files. WMA playback is not supported in the Mac App Store build."
        )
    }
}
