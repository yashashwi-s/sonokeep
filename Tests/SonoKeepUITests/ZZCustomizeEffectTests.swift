import AppKit
import ObjectiveC
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Every choice in Customize changes the open window at once, and the way back leaves nothing behind.
@MainActor
final class ZZCustomizeEffectTests: XCTestCase {
    private func say(_ text: String) { print("zprobe: error: \(text)") }

    /// How many of the looked-at pixels differ.
    private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.bytesPerRow == b.bytesPerRow, a.pixelsHigh == b.pixelsHigh, let x = a.bitmapData, let y = b.bitmapData else { return -1 }
        let step = max(1, a.bitsPerPixel / 8)
        var count = 0
        for row in stride(from: 0, to: a.pixelsHigh, by: 2) {
            for column in stride(from: 0, to: a.pixelsWide, by: 2) {
                let at = row * a.bytesPerRow + column * step
                if (0..<min(3, step)).contains(where: { abs(Int(x[at + $0]) - Int(y[at + $0])) > 3 }) { count += 1 }
            }
        }
        return count
    }

    nonisolated(unsafe) static var current = "", caught: [String] = []

    /// AppKit ends the process when a layout throws. Here it only takes a note.
    private static let noteExceptions: Void = {
        guard let original = class_getClassMethod(NSApplication.self, NSSelectorFromString("_crashOnException:")) else { return }
        let note: @convention(block) (AnyObject, NSException) -> Void = { _, exception in
            let frames = exception.callStackSymbols.prefix(14).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ").prefix(70) }
            caught.append("\(current): \(exception.name.rawValue) \(exception.reason ?? "") @ \(frames.joined(separator: " < "))")
        }
        method_setImplementation(original, imp_implementationWithBlock(note))
    }()

    func testEveryChoiceShowsAtOnce() async throws {
        _ = Self.noteExceptions
        let robot = try await MacRobot(size: NSSize(width: 1_280, height: 800), tracks: MacRobot.songs(80).map { song in
            var song = song
            song.rating = 80
            song.year = 1_990
            return song
        }) { state in
            state.hasStudioPassEntitlement = true
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
            state.playbackProgress.durationSeconds = 240
            state.playbackProgress.currentTimeSeconds = 80
            state.playbackProgress.currentWaveform = (0..<600).map { 0.3 + 0.5 * abs(sin(Float($0) * 0.1)) }
        }
        defer { robot.close() }
        let state = robot.state
        await robot.settle(1)

        typealias Look = (inout StudioAppearancePreferences) -> Void
        typealias Place = (inout StudioWorkspaceExtensions) -> Void
        var looks: [(String, Look)] = [
            ("dark", { $0.scheme = .dark }), ("custom accent", { $0.accentSource = .custom(hex: "#C2410C") }),
            ("covers sharp", { $0.coverCornerOverride = .sharpVinyl }), ("covers soft", { $0.coverCornerOverride = .softSquircle }),
            ("cards", { $0.chromeStyleOverride = .softCard }), ("zebra subtle", { $0.zebraStyle = .subtle }), ("zebra strong", { $0.zebraStyle = .strong }),
            ("wave spectral", { $0.waveformPresentation = .referenceSpectral }),
        ]
        for skin in StudioSkinID.allCases where skin != .studio { looks.append(("skin \(skin)", { $0.skin = skin })) }
        for type in [StudioTypographyStyle.editorialSerif, .technicalMono, .rounded] { looks.append(("letters \(type)", { $0.typographyOverride = type })) }
        for glyph in [StudioRatingGlyph.dots, .hearts, .numbers] { looks.append(("rating \(glyph)", { $0.ratingGlyph = glyph })) }
        let places: [(String, Place)] = [
            ("sidebar compact", { $0.sidebarArtworkMode = .compact }), ("sidebar sleeve", { $0.sidebarArtworkMode = .sleeve }),
            ("player tall", { $0.transportHeight = .studio }), ("player top", { $0.transportPlacement = .top }),
            ("seek classic", { $0.seekbarStyle = .classicBar }), ("seek line", { $0.seekbarStyle = .minimalLine }), ("seek spectrum", { $0.seekbarStyle = .miniSpectrum }),
            ("no extras", { $0.transportExtras = [] }), ("empty sections", { $0.hideEmptySidebarSections = true }), ("status bar", { $0.showStatusBar = true }),
            ("letters rail", { $0.showAlphabetIndex = true }), ("toolbar command", { $0.pinnedToolbarCommands = [.toggleShuffle] }),
            ("albums", { $0.viewMode = .albums }), ("albums and songs", { $0.viewMode = .albumTracks }),
        ]
        let base = try XCTUnwrap(robot.picture())
        await robot.settle(0.4)
        let still = difference(base, try XCTUnwrap(robot.picture()))
        say("options: nothing changed \(still)")
        var weak: [String] = [], left: [String] = [], all: [String] = []
        func check(_ name: String, _ change: () -> Void, _ back: () -> Void) async throws {
            Self.current = name
            change()
            await robot.settle(0.35)
            let shown = difference(base, try XCTUnwrap(robot.picture()))
            back()
            await robot.settle(0.35)
            let after = difference(base, try XCTUnwrap(robot.picture()))
            all.append("\(name) \(shown)/\(after)")
            if shown <= still + 8 { weak.append(name) }
            if after > still + 60 { left.append("\(name) \(after)") }
        }
        let look = state.preferences.studioAppearance
        for (name, change) in looks {
            var next = state.preferences.effectiveStudioAppearance
            change(&next)
            try await check(name, { state.preferences.studioAppearance = next }, { state.preferences.studioAppearance = look })
        }
        for (name, change) in places {
            let before = state.studioWorkspace
            try await check(name, { state.editWorkspace(change) }, { state.editWorkspace { $0 = before } })
        }
        for size in SKTextSize.allCases where size != state.preferences.textSize {
            let before = state.preferences.textSize
            try await check("text \(size)", { state.setTextSize(size) }, { state.setTextSize(before) })
        }
        for density in SKRowDensity.allCases where density != state.preferences.rowDensity {
            let before = state.preferences.rowDensity
            try await check("density \(density)", { state.setRowDensity(density) }, { state.setRowDensity(before) })
        }
        for start in stride(from: 0, to: all.count, by: 12) { say("options \(start): " + all[start..<min(start + 12, all.count)].joined(separator: ", ")) }
        for line in Self.caught.prefix(12) { say("options CRASH \(line.replacingOccurrences(of: "\n", with: " ").prefix(1_500))") }
        say("options without effect: \(weak)")
        say("options that leave something: \(left)")
    }
}
