import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The check of the files for damage in Pressing Forensics.
@MainActor
final class VaultCheckFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepVault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// After Stop the songs checked until then were stored, but the list stayed as it was before.
    func testWhatWasCheckedBeforeStopIsListed() async throws {
        let state = try XCTUnwrap(self.state)
        var songs: [Track] = []
        for index in 0..<4 {
            let file = folder.appendingPathComponent("\(index).wav")
            try TestFixtures.writeTaggedWAV(to: file, title: "Song \(index)", durationSeconds: 0.1)
            songs.append(Track(filePath: file.path, format: .wav, durationSeconds: 0.1, title: "Song \(index)", artists: ["A"], album: "B"))
        }
        try await state.database.upsertTracks(songs)
        let watch = state.$vaultIntegrityScanProgress.sink { progress in
            MainActor.assumeIsolated { if progress?.completed == 1 { state.runningWork.stopAll() } }
        }
        defer { watch.cancel() }
        let checked = await state.runVaultIntegrityScan(tracks: songs, limit: 4)
        XCTAssertGreaterThan(checked.count, 0)
        XCTAssertLessThan(checked.count, 4)
        XCTAssertEqual(Set(state.vaultLedgerEntries.map(\.trackID)), Set(checked.map(\.trackID)))
        XCTAssertFalse(state.isRunningVaultIntegrityScan)
    }
}
