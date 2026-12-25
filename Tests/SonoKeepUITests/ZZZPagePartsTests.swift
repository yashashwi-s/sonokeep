import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

// Lets SwiftUI fill in the state and the environment of a page that is a value inside `PagePart`.
extension SonicRadioView: DynamicProperty {}
extension Wave6DiscoveryLabView: DynamicProperty {}
extension InternetRadioTunerView: DynamicProperty {}
extension EQAndDSPView: DynamicProperty {}
extension TagWorkbenchView: DynamicProperty {}
extension EarMatchAndToneConsoleView: DynamicProperty {}

/// One piece of a page without the rest of it.
private struct PagePart<Page: DynamicProperty, Piece: View>: View {
    var page: Page
    let piece: @MainActor (Page) -> Piece

    init(_ page: Page, @ViewBuilder piece: @escaping @MainActor (Page) -> Piece) {
        self.page = page
        self.piece = piece
    }

    var body: some View { piece(page) }
}

private final class Asks {
    var count = 0
}

/// Counts how often the stacks around it ask for its size.
private struct Counted: Layout {
    let asks: Asks

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        asks.count += 1
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// What building the pieces of the slowest pages costs, one by one. The numbers are only printed.
@MainActor
final class ZZZPagePartsTests: XCTestCase {
    /// How often each piece is built. The middle one counts.
    private var runs = 5

    /// `whole`: with the parts that a page shows one frame later. `freeSize`: without the smallest, usual and largest size that a
    /// window wants to know from its content, which costs further layouts.
    private func cost<V: View>(
        _ state: AppState, _ name: String, whole: Bool = false, freeSize: Bool = false, @ViewBuilder _ view: () -> V
    ) async -> String {
        var times: [Double] = [], builds: [Double] = [], layouts: [Double] = []
        for _ in 0..<runs {
            let made = view()
            let start = CFAbsoluteTimeGetCurrent()
            let host = NSHostingView(rootView: made.environment(\.laterSectionsAtOnce, whole)
                .environmentObject(state).skThemedPresentation(appState: state))
            if freeSize { host.sizingOptions = [] }
            host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 700)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            builds.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            host.layoutSubtreeIfNeeded()
            layouts.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            window.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            window.contentView = nil
            window.close()
            await Task.yield()
        }
        return "\(name) \(Int(times.sorted()[runs / 2])) (built \(Int(builds.sorted()[runs / 2])), laid out \(Int(layouts.sorted()[runs / 2])))"
    }

    /// The shape of the radio page: a stack with rows in rows, the piece that is counted at the bottom.
    private func nested(_ asks: Asks, ownHeight: Bool) -> some View {
        let row = HStack {
            Text(verbatim: "Left")
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: "Above")
                    HStack { Counted(asks: asks) { Text(verbatim: "Counted") }; Spacer() }
                }
                Text(verbatim: "Right")
            }
            Spacer()
        }
        return VStack(spacing: 0) {
            if ownHeight { row.heightOfItsOwn() } else { row }
            Divider()
            Color.clear
        }
    }

    func testPartsOfSlowPages() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(200)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let words = Picker("Order", selection: .constant(0)) { Text("Up Next").tag(0); Text("History").tag(1) }
        var lines: [String] = []
        lines.append(await cost(state, "nothing") { Color.clear })
        lines.append(await cost(state, "10 texts") { VStack { ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)") } } })
        lines.append(await cost(state, "10 buttons") { VStack { ForEach(0..<10, id: \.self) { Button("Line \($0)") {}.buttonStyle(.bordered) } } })
        lines.append(await cost(state, "10 checkboxes") { VStack { ForEach(0..<10, id: \.self) { Toggle("Line \($0)", isOn: .constant(true)).toggleStyle(.checkbox) } } })
        lines.append(await cost(state, "10 menus") { VStack { ForEach(0..<10, id: \.self) { Menu("Line \($0)") { Button("One") {} } } } })
        lines.append(await cost(state, "10 sliders") { VStack { ForEach(0..<10, id: \.self) { _ in Slider(value: .constant(0.5)) } } })
        lines.append(await cost(state, "segments") { words.segmentedSwitch() })
        lines.append(await cost(state, "pop-up") { words.pickerStyle(.menu) })
        lines.append(await cost(state, "segments or menu") { words.segmentsOrMenu() })
        lines.append(await cost(state, "Auto-DJ") { AutoDJHeaderControl() })
        lines.append(await cost(state, "queue") { PlayQueueView() })
        for mode in RadioWorkspaceMode.allCases {
            state.radioWorkspaceMode = mode
            lines.append(await cost(state, "radio \(mode) first") { SonicRadioView() })
            lines.append(await cost(state, "radio \(mode) whole", whole: true) { SonicRadioView() })
        }
        state.radioWorkspaceMode = .seed
        lines.append(await cost(state, "4 segments") {
            Picker("Mode", selection: .constant(0)) { ForEach(0..<4, id: \.self) { Text(verbatim: "Station \($0)").tag($0) } }.segmentsOrMenu()
        })
        lines.append(await cost(state, "sideways scroll") {
            ScrollView(.horizontal) { HStack { ForEach(0..<4, id: \.self) { number in Button("Tile \(number)") {}.buttonStyle(.plain).help("Tile") } } }
        })
        lines.append(await cost(state, "drop") { Text("Drop").onDrop(of: [.fileURL], isTargeted: nil) { _ in false } })
        lines.append(await cost(state, "equalizer first") { EQAndDSPView() })
        lines.append(await cost(state, "equalizer whole", whole: true) { EQAndDSPView() })
        lines.append(await cost(state, "workbench first") { TagWorkbenchView() })
        lines.append(await cost(state, "workbench whole", whole: true) { TagWorkbenchView() })
        lines.append(await cost(state, "genres") { GenresView() })
        // With songs in the queue. "All columns" is how the strip was built before: every one of its 100 columns at once.
        let queued = Array(state.allTracks.prefix(100))
        lines.append(await cost(state, "strip of 100, all columns") { FlowStripView(tracks: queued, isSnapshotMode: true) })
        lines.append(await cost(state, "strip of 100") { FlowStripView(tracks: queued) })
        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 20, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        lines.append(await cost(state, "queue of 200") { PlayQueueView() })
        lines.append(await cost(state, "queue of 200, no window size", freeSize: true) { PlayQueueView() })
        print("zprobe: error: parts: " + lines.joined(separator: ", "))
    }

    /// The radio page, Journeys & Credits, the live stations, the equalizer and the workbench cut into pieces. A piece is measured
    /// alone, so what they cost together and the whole page does not is the price of the stacks around them.
    func testPiecesOfSlowPages() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(200)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        state.radioWorkspaceMode = .seed
        runs = 3
        var lines: [String] = []
        lines.append(await cost(state, "seed whole", whole: true) { SonicRadioView() })
        lines.append(await cost(state, "seed whole, no window size", whole: true, freeSize: true) { SonicRadioView() })
        lines.append(await cost(state, "seed whole, sideways", whole: true) { SonicRadioView().scrollsSideways(below: 620) })
        lines.append(await cost(state, "seed bar") { PagePart(SonicRadioView()) { $0.radioWorkspaceSwitcherBar } })
        lines.append(await cost(state, "seed header") { PagePart(SonicRadioView()) { $0.headerBar } })
        lines.append(await cost(state, "seed slot") { PagePart(SonicRadioView()) { $0.seedDropSlot } })
        lines.append(await cost(state, "seed badge") { PagePart(SonicRadioView()) { $0.modeBadgeButton } })
        lines.append(await cost(state, "seed tiles") { PagePart(SonicRadioView()) { $0.stationTilesRow } })
        lines.append(await cost(state, "seed discovery row") { PagePart(SonicRadioView()) { $0.discoveryAndActionsBar } })
        lines.append(await cost(state, "seed list") { PagePart(SonicRadioView()) { $0.queueSection } })
        lines.append(await cost(state, "discover whole", whole: true) { Wave6DiscoveryLabView() })
        lines.append(await cost(state, "discover whole, no window size", whole: true, freeSize: true) { Wave6DiscoveryLabView() })
        lines.append(await cost(state, "discover day card") { PagePart(Wave6DiscoveryLabView()) { $0.dailySpotlightAndMixesCard } })
        lines.append(await cost(state, "discover mood card") { PagePart(Wave6DiscoveryLabView()) { $0.moodQuadrantCard } })
        lines.append(await cost(state, "discover two cards in a stack") {
            PagePart(Wave6DiscoveryLabView()) { page in
                HStack(alignment: .top) {
                    page.dailySpotlightAndMixesCard.frame(maxWidth: .infinity)
                    page.moodQuadrantCard.frame(maxWidth: .infinity)
                }
            }
        })
        lines.append(await cost(state, "discover two cards in columns") {
            PagePart(Wave6DiscoveryLabView()) { page in
                EvenColumns {
                    page.dailySpotlightAndMixesCard.frame(maxWidth: .infinity)
                    page.moodQuadrantCard.frame(maxWidth: .infinity)
                }
            }
        })
        lines.append(await cost(state, "discover journey") { PagePart(Wave6DiscoveryLabView()) { $0.sonicJourneyCard } })
        lines.append(await cost(state, "discover credits") { PagePart(Wave6DiscoveryLabView()) { $0.creditsAndEditionsCard } })
        lines.append(await cost(state, "live banner") { PagePart(InternetRadioTunerView()) { $0.liveNowPlayingBanner } })
        lines.append(await cost(state, "live list") { PagePart(InternetRadioTunerView()) { $0.stationsAndDiscoveries } })
        lines.append(await cost(state, "live bookmarks") { PagePart(InternetRadioTunerView()) { $0.discoveriesSidebar } })
        lines.append(await cost(state, "equalizer header") { PagePart(EQAndDSPView()) { $0.consoleHeader } })
        lines.append(await cost(state, "equalizer curve") { PagePart(EQAndDSPView()) { $0.parametricEQSection(compact: false) } })
        lines.append(await cost(state, "equalizer bands") { PagePart(EQAndDSPView()) { $0.graphicEQSection(compact: false) } })
        lines.append(await cost(state, "equalizer tone") { EarMatchAndToneConsoleView() })
        lines.append(await cost(state, "equalizer tone, first row") { PagePart(EarMatchAndToneConsoleView()) { $0.toolRow } })
        lines.append(await cost(state, "equalizer tone, sliders") { PagePart(EarMatchAndToneConsoleView()) { $0.toneConsoleView } })
        lines.append(await cost(state, "equalizer headphones") { PagePart(EQAndDSPView()) { $0.headphoneProfileSection(compact: false) } })
        lines.append(await cost(state, "equalizer crossfeed") { PagePart(EQAndDSPView()) { $0.crossfeedAndTransitionsSection } })
        lines.append(await cost(state, "equalizer gain") { PagePart(EQAndDSPView()) { $0.replayGainSection } })
        lines.append(await cost(state, "equalizer lower part", whole: true) { PagePart(EQAndDSPView()) { $0.lowerSections } })
        lines.append(await cost(state, "equalizer whole, no window size", whole: true, freeSize: true) { EQAndDSPView() })
        lines.append(await cost(state, "workbench header") { PagePart(TagWorkbenchView()) { $0.topHeaderBar } })
        lines.append(await cost(state, "workbench tabs") { PagePart(TagWorkbenchView()) { $0.toolTabStrip } })
        lines.append(await cost(state, "workbench groups") { PagePart(TagWorkbenchView()) { $0.actionGroupsTab } })

        // Small things that these pages use and that the first list does not have.
        lines.append(await cost(state, "10 translated texts") { VStack { ForEach(0..<10, id: \.self) { _ in Text("Refresh") } } })
        lines.append(await cost(state, "10 texts in our fonts") {
            VStack { ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)").font(SKTokens.monoCaption()).lineLimit(1) } }
        })
        lines.append(await cost(state, "10 symbols") { VStack { ForEach(0..<10, id: \.self) { _ in Image(systemName: "waveform") } } })
        lines.append(await cost(state, "10 help texts") { VStack { ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)").help("Refresh") } } })
        lines.append(await cost(state, "10 plain buttons") {
            VStack { ForEach(0..<10, id: \.self) { number in Button { } label: { Text(verbatim: "Line \(number)") }.buttonStyle(.plain) } }
        })
        lines.append(await cost(state, "10 closed popovers") {
            VStack { ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)").popover(isPresented: .constant(false)) { Text(verbatim: "Inside") } } }
        })
        lines.append(await cost(state, "10 rounded frames") {
            VStack {
                ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)").padding(4).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.gray)) }
            }
        })

        let loose = Asks(), own = Asks()
        lines.append(await cost(state, "rows in rows") { nested(loose, ownHeight: false) })
        lines.append(await cost(state, "rows of their own height") { nested(own, ownHeight: true) })
        lines.append("asked \(loose.count / runs) times and \(own.count / runs) times")
        print("zprobe: error: pieces: " + lines.joined(separator: ", "))
    }
}
