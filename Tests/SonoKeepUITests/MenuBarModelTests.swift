import Combine
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class MenuBarModelTests: XCTestCase {
    private var rebuilds = 0
    private var watching: AnyCancellable?

    private func watch(_ model: MenuBarModel) async {
        // Starting up reads the layouts and settings, and the menus follow those too.
        await model.state?.ensureBootstrapped()
        await settle()
        rebuilds = 0
        watching = model.objectWillChange.sink { [weak self] _ in self?.rebuilds += 1 }
    }

    /// Lets everything that waits for the next turn of the main queue run.
    private func settle() async {
        for _ in 0..<3 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
    }

    func testMenusStayAsTheyAreWhenNothingTheyShowChanges() async {
        let state = AppState(inMemory: true)
        var changes = 0
        let counting = state.objectWillChange.sink { changes += 1 }
        defer { counting.cancel() }
        await watch(state.menuBarModel)
        let shown = state.menuBarModel.contents
        changes = 0

        for step in 0..<50 {
            state.volume = Float(step) / 100
            state.isScanning.toggle()
            state.displayedTracks = []
            state.showPlaybackSpeedPopover.toggle()
            await settle()
        }
        XCTAssertGreaterThanOrEqual(changes, 200, "The state did publish")
        let different = zip(Mirror(reflecting: shown).children, Mirror(reflecting: state.menuBarModel.contents).children)
            .filter { String(describing: $0.value) != String(describing: $1.value) }
            .compactMap(\.0.label)
        XCTAssertEqual(rebuilds, 0, "Different: \(different)")
    }

    func testMenusFollowWhatTheyShow() async throws {
        let state = AppState(inMemory: true)
        let model = state.menuBarModel
        await watch(model)
        /// Each step may change several values at once, and still rebuilds the menus once.
        func expect(_ what: String, _ change: () -> Void, _ shown: (MenuBarModel.Contents) -> Bool) async {
            rebuilds = 0
            change()
            await settle()
            XCTAssertEqual(rebuilds, 1, what)
            XCTAssertTrue(shown(model.contents), what)
        }

        var song = Track(filePath: "/Music/a.flac", format: .flac, title: "A")
        await expect("A song starts", {
            state.currentTrack = song
            state.playbackStatus = .playing
        }, { $0.hasCurrentTrack && $0.playbackStatus == .playing })
        let love = model.contents.loveTrackTitle
        song.isLoved = true
        await expect("The song is loved", { state.currentTrack = song }, { $0.loveTrackTitle != love })
        await expect("Stop after this song", { state.stopAfterCurrent = true }, { $0.stopAfterCurrent })
        await expect("A loop point", { state.abLoop = ABLoopState(pointASeconds: 3) }, { $0.hasLoopPoint })
        await expect("Sleep timer", {
            state.sleepTimer = SleepTimerState(mode: .endOfTrack)
        }, { $0.sleepTimerMode == .endOfTrack })
        await expect("Filter bar", { state.showFocusBar.toggle() }, { $0.showFocusBar == state.showFocusBar })
        await expect("Theater", { state.theaterPresented = true }, { $0.theaterPresented })
        await expect("A second tab", { state.openNewTab() }, { $0.tabCount == 2 })
        await expect("A selection", {
            state.tracksByID[song.id] = song
            state.selectedTrackIDs = [song.id]
        }, { $0.hasSelection })
        await expect("Shortcuts", {
            state.preferences.shortcutAssignments[SonoKeepCommandID.goToAlbums.rawValue] = ShortcutAssignment(combo: nil, scope: .app)
        }, { $0.shortcutAssignments[SonoKeepCommandID.goToAlbums.rawValue]?.combo == nil })
        await expect("A renamed layout", {
            state.savedLayouts[0].name = "Evening"
        }, { $0.savedLayouts.first?.name == "Evening" })
        let density: SKRowDensity = state.studioDensity == .compact ? .comfortable : .compact
        await expect("Row density", { state.preferences.rowDensity = density }, { $0.rowDensity == density })
    }

    func testEachWindowHasItsOwnMenus() async {
        let first = AppState(inMemory: true)
        let second = first.makeSecondaryBrowserState()
        XCTAssertTrue(first.menuBarModel === first.menuBarModel)
        XCTAssertTrue(second.menuBarModel.state === second)
        await watch(first.menuBarModel)
        second.openNewTab()
        await settle()
        XCTAssertEqual(second.menuBarModel.contents.tabCount, second.tabs.count)
        XCTAssertGreaterThan(second.tabs.count, 1)
        XCTAssertEqual(rebuilds, 0, "A tab in the second window changes nothing in the first one's menus")
    }

    func testMenusDoNotKeepAClosedWindow() async {
        let first = AppState(inMemory: true)
        var second: AppState? = first.makeSecondaryBrowserState()
        let model = second?.menuBarModel
        XCTAssertNotNil(model?.state)
        second = nil
        for _ in 0..<50 where model?.state != nil {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(model?.state)
    }
}
