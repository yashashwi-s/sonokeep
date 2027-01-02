import SwiftUI
import SonoKeepCore

/// Unified trailing right side panel hosting Queue, Lyrics, and Artwork & Inspector
/// beside any workspace view (Albums, All Tracks, Playlists, Now Playing, etc.).
public struct RightSidePanelView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    @GestureState private var drag: CGFloat = 0
    @State private var dropTargetSlotIndex: Int?
    @State private var dropInsertTarget: (slotIndex: Int, tabIndex: Int)?
    @State private var isResizeCursorPushed: Bool = false
    /// What it showed last, for the moment in which it slides out.
    /// Stored in a reference box so updating it on pane switches never triggers a redundant second render pass.
    private final class LastSlotsBox {
        var slots: [StudioRightPanelSlot] = []
    }
    @State private var lastSlots = LastSlotsBox()
    public init() {}

    public var body: some View {
        let w = appState.studioWorkspace
        if !w.rightPanelSlots.isEmpty {
            lastSlots.slots = w.rightPanelSlots
        }
        let slots = w.rightPanelSlots.isEmpty ? lastSlots.slots : w.rightPanelSlots
        GeometryReader { geo in
            let height = max(1, geo.size.height - 7)
            let fraction = min(0.75, max(0.25, w.rightPanelSplitFraction + drag / height))
            VStack(spacing: 0) {
                if let first = slots.first {
                    pane(first, index: 0)
                        .frame(height: slots.count == 2 ? height * fraction : geo.size.height)
                        .clipped()
                }
                if slots.count == 2 {
                    Capsule().fill(palette.secondaryInk).frame(width: 34, height: 3)
                        .frame(maxWidth: .infinity).frame(height: 7).background(palette.background)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace: .global)
                            .updating($drag) { value, d, _ in d = value.translation.height }
                            .onEnded { value in
                                appState.editWorkspace { $0.rightPanelSplitFraction = min(0.75, max(0.25, w.rightPanelSplitFraction + value.translation.height / height)) }
                            })
                        .onTapGesture(count: 2) { appState.editWorkspace { $0.rightPanelSplitFraction = 0.44 } }
                        .onHover { hovering in
                            if hovering {
                                if !isResizeCursorPushed {
                                    NSCursor.resizeUpDown.push()
                                    isResizeCursorPushed = true
                                }
                            } else if isResizeCursorPushed {
                                NSCursor.pop()
                                isResizeCursorPushed = false
                            }
                        }
                        .onDisappear {
                            if isResizeCursorPushed {
                                NSCursor.pop()
                                isResizeCursorPushed = false
                            }
                        }
                        .help("Drag to resize panes. Double-click to reset split.")
                        .accessibilityLabel("Pane split").accessibilityValue("\(Int(fraction * 100)) percent")
                        .accessibilityAdjustableAction { direction in
                            appState.editWorkspace { $0.rightPanelSplitFraction = min(0.75, max(0.25, fraction + (direction == .increment ? 0.05 : -0.05))) }
                        }
                    pane(slots[1], index: 1).frame(height: height * (1 - fraction)).clipped()
                }
            }
        }.background(palette.background)
    }

    private func pane(_ slot: StudioRightPanelSlot, index: Int) -> some View {
        let isDropHighlighted = dropTargetSlotIndex == index
        let isStudioPaneTargeted = appState.studioPresented
            && appState.studioTab == .layout
            && appState.studioZone == .right
            && appState.focusedStudioRightSlot == index
        return VStack(spacing: 0) {
            if slot.isTabbed {
                tabbedSlotHeader(slot, slotIndex: index)
            } else {
                StudioSlotControl(index: index, compact: true, lastSlot: slot)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(palette.surface)
            }
            Divider()
            Group {
                switch slot.content {
                case .upNext:
                    RightPanelQueueView(showSectionHeader: false)
                case .meters:
                    ScrollView {
                        VStack(spacing: 12) {
                            AnalyticalMetersView(visible: true, compact: true)
                            HarmonicDialView(compact: true)
                        }
                        .padding(14)
                    }
                case .inspector:
                    InspectorDrawerView()
                case .artwork, .trackInfo, .liveLyrics:
                    if let track = slot.source == .playing ? appState.currentTrack : appState.selectedTracks.first {
                        if slot.content == .liveLyrics {
                            InspectorLyricsTab(track: track, followSelection: .constant(slot.source == .selection), liveOnly: true)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 6) {
                                    if slot.content == .artwork {
                                        StudioFramedArtwork(
                                            style: appState.studioArtworkFrame,
                                            size: 216,
                                            cleanCornerRadius: palette.coverRadius,
                                            artworkPrimaryColor: slot.source == .playing ? appState.activeArtworkSeed?.primary : nil
                                        ) {
                                            CachedArtworkView(
                                                hash: track.artworkHash,
                                                fallbackPath: track.filePath,
                                                size: 216,
                                                cornerRadius: palette.coverRadius,
                                                isRawFrameContent: true
                                            )
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    HStack {
                                        if slot.content == .trackInfo {
                                            StudioFramedArtwork(
                                                style: appState.studioArtworkFrame,
                                                size: 58,
                                                cleanCornerRadius: palette.coverRadius,
                                                artworkPrimaryColor: slot.source == .playing ? appState.activeArtworkSeed?.primary : nil
                                            ) {
                                                CachedArtworkView(
                                                    hash: track.artworkHash,
                                                    fallbackPath: track.filePath,
                                                    size: 58,
                                                    cornerRadius: palette.coverRadius,
                                                    isRawFrameContent: true
                                                )
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(track.displayTitle)
                                                .font(palette.resolvedCustomFonts.headings.isCustom ? palette.headingFont(size: 14) : .headline)
                                            Text(track.artistDisplay).foregroundStyle(palette.accentText)
                                            Text(track.album).foregroundStyle(palette.secondaryInk)
                                        }
                                    }
                                    if slot.content == .trackInfo {
                                        Divider()
                                        LabeledContent("File", value: track.formatBadge)
                                        if track.sampleRate > 0 { LabeledContent("Sample rate", value: SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)) }
                                        if let bitDepth = track.storedBitDepth { LabeledContent("Bit depth", value: "\(bitDepth) bit") }
                                        if !track.genres.isEmpty { LabeledContent("Genre", value: track.genreDisplay) }
                                        if !track.composers.isEmpty { LabeledContent("Composer", value: track.composerDisplay) }
                                        LabeledContent("Time", value: SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                                        if let year = track.year { LabeledContent("Year", value: String(year)) }
                                        if let dr = track.dynamicRangeDR { LabeledContent("Dynamic range", value: "DR\(dr)") }
                                    }
                                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }
                        }
                    } else {
                        Text(slot.source == .playing ? "Play a track" : "Select a track").foregroundStyle(palette.secondaryInk)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .simultaneousGesture(TapGesture().onEnded {
            if appState.focusedRightPanelSlotIndex != index {
                appState.focusedRightPanelSlotIndex = index
            }
        })
        .overlay {
            if isDropHighlighted || isStudioPaneTargeted {
                Rectangle()
                    .strokeBorder(palette.selectionBorder, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            dropInsertTarget = nil
            guard let payload = payloads.first,
                  let parsed = Self.parseTabDragPayload(payload) else { return false }
            appState.moveRightPanelTab(fromSlot: parsed.slotIndex, tabID: parsed.tabID, toSlot: index)
            return true
        } isTargeted: { isOver in
            let targeted = isOver && Self.canBeATab(NSPasteboard(name: .drag))
            dropTargetSlotIndex = targeted ? index : (dropTargetSlotIndex == index ? nil : dropTargetSlotIndex)
        }
    }

    /// Songs and files are dragged across the panel too. It does not take them, so it must not light up for them.
    static func canBeATab(_ dragged: NSPasteboard) -> Bool {
        !(dragged.types ?? []).contains { $0 == .sonoKeepTrackID || $0 == .fileURL }
    }

    private func tabbedSlotHeader(_ slot: StudioRightPanelSlot, slotIndex: Int) -> some View {
        let slots = appState.studioWorkspace.rightPanelSlots
        let otherSlotIndex = slots.count == 2 ? (slotIndex == 0 ? 1 : 0) : nil
        return HStack(spacing: 4) {
            ScrollViewReader { tabProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(slot.tabs.enumerated()), id: \.element.id) { tabIdx, tab in
                            let isActive = tab.id == slot.activeTab.id
                            let isInsertTarget = dropInsertTarget?.slotIndex == slotIndex && dropInsertTarget?.tabIndex == tabIdx
                            Button {
                                appState.focusedRightPanelSlotIndex = slotIndex
                                appState.selectRightPanelTab(slotIndex: slotIndex, tabID: tab.id)
                            } label: {
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    HStack(spacing: 4) {
                                        Text(shortTabTitle(tab.content))
                                            .font(.caption.weight(isActive ? .semibold : .medium))
                                            .foregroundStyle(isActive ? palette.ink : palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    Spacer(minLength: 0)
                                    Rectangle()
                                        .fill(isActive ? palette.accentText : .clear)
                                        .frame(height: 2)
                                }
                                .frame(height: 36)
                                .overlay(alignment: .leading) {
                                    if isInsertTarget {
                                        Rectangle()
                                            .fill(palette.accentText)
                                            .frame(width: 2, height: 22)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .id(tab.id)
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(tab.content.displayName) tab")
                            .accessibilityAddTraits(isActive ? .isSelected : [])
                            .draggable("\(slotIndex):\(tab.id.uuidString)")
                            .dropDestination(for: String.self) { payloads, _ in
                                dropInsertTarget = nil
                                guard let payload = payloads.first,
                                      let parsed = Self.parseTabDragPayload(payload) else { return false }
                                appState.moveRightPanelTab(fromSlot: parsed.slotIndex, tabID: parsed.tabID, toSlot: slotIndex, insertIndex: tabIdx)
                                return true
                            } isTargeted: { targeted in
                                if targeted, Self.canBeATab(NSPasteboard(name: .drag)) {
                                    dropInsertTarget = (slotIndex, tabIdx)
                                } else if dropInsertTarget?.slotIndex == slotIndex && dropInsertTarget?.tabIndex == tabIdx {
                                    dropInsertTarget = nil
                                }
                            }
                            .contextMenu {
                                if let otherSlotIndex,
                                   !slots[otherSlotIndex].tabs.contains(where: { $0.content == tab.content }) {
                                    Button("Move to Other Pane") {
                                        appState.moveRightPanelTab(fromSlot: slotIndex, tabID: tab.id, toSlot: otherSlotIndex)
                                    }
                                }
                                if tab.content != .inspector && tab.content != .upNext && tab.content != .meters {
                                    Button {
                                        appState.setRightPanelTabSource(slotIndex: slotIndex, tabID: tab.id, source: .playing)
                                    } label: {
                                        if tab.source == .playing {
                                            Label("Follow Playing", systemImage: "checkmark")
                                        } else {
                                            Text("Follow Playing")
                                        }
                                    }
                                    Button {
                                        appState.setRightPanelTabSource(slotIndex: slotIndex, tabID: tab.id, source: .selection)
                                    } label: {
                                        if tab.source == .selection {
                                            Label("Follow Selection", systemImage: "checkmark")
                                        } else {
                                            Text("Follow Selection")
                                        }
                                    }
                                }
                                Divider()
                                Button("Close Tab") {
                                    appState.removeRightPanelTab(slotIndex: slotIndex, tabID: tab.id)
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    tabProxy.scrollTo(slot.activeTabID, anchor: .center)
                }
                .onChange(of: slot.activeTabID) { _, newID in
                    tabProxy.scrollTo(newID, anchor: .center)
                }
            }

            // Active source indicator + overflow / add / close menu
            Menu {
                Section("Tabs in this pane") {
                    ForEach(slot.tabs) { tab in
                        Button {
                            appState.selectRightPanelTab(slotIndex: slotIndex, tabID: tab.id)
                        } label: {
                            if tab.id == slot.activeTab.id {
                                Label(tab.content.displayName, systemImage: "checkmark")
                            } else {
                                Text(tab.content.displayName)
                            }
                        }
                    }
                }

                if slot.activeTab.content != .inspector && slot.activeTab.content != .upNext && slot.activeTab.content != .meters {
                    Section("Active Tab Source") {
                        Button {
                            appState.setRightPanelTabSource(slotIndex: slotIndex, tabID: slot.activeTab.id, source: .playing)
                        } label: {
                            if slot.activeTab.source == .playing {
                                Label("Follow Playing", systemImage: "checkmark")
                            } else {
                                Text("Follow Playing")
                            }
                        }
                        Button {
                            appState.setRightPanelTabSource(slotIndex: slotIndex, tabID: slot.activeTab.id, source: .selection)
                        } label: {
                            if slot.activeTab.source == .selection {
                                Label("Follow Selection", systemImage: "checkmark")
                            } else {
                                Text("Follow Selection")
                            }
                        }
                    }
                }

                let existingModules = Set(slot.tabs.map(\.content))
                let inspectorUsedElsewhere = slots.indices.contains { $0 != slotIndex && slots[$0].tabs.contains(where: { $0.content == .inspector }) }
                let addable = StudioRightPanelModule.allCases.filter { mod in
                    !existingModules.contains(mod) && !(mod == .inspector && inspectorUsedElsewhere)
                }
                if !addable.isEmpty {
                    Menu("Add Tab") {
                        ForEach(addable) { mod in
                            Button(mod.displayName) {
                                appState.addRightPanelTab(slotIndex: slotIndex, module: mod)
                            }
                        }
                    }
                }

                Divider()
                Button("Close Active Tab") {
                    appState.removeRightPanelTab(slotIndex: slotIndex, tabID: slot.activeTab.id)
                }
                Button("Close Pane") {
                    appState.editWorkspace {
                        if $0.rightPanelSlots.indices.contains(slotIndex) {
                            $0.rightPanelSlots.remove(at: slotIndex)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Pane tabs and options")
            .accessibilityLabel("Pane tabs and options")
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(palette.surface)
    }

    private func shortTabTitle(_ module: StudioRightPanelModule) -> String {
        switch module {
        case .artwork: return String(localized: "Artwork")
        case .trackInfo: return String(localized: "Info")
        case .liveLyrics: return String(localized: "Lyrics")
        case .upNext: return String(localized: "Up Next")
        case .meters: return String(localized: "Meters")
        case .inspector: return String(localized: "Inspector")
        }
    }

    private static func parseTabDragPayload(_ payload: String) -> (slotIndex: Int, tabID: UUID)? {
        let parts = payload.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let slotIndex = Int(parts[0]),
              let tabID = UUID(uuidString: String(parts[1])) else { return nil }
        return (slotIndex, tabID)
    }
}

// MARK: - Queue Mode

private struct RightPanelQueueView: View {
    var showSectionHeader: Bool = true
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    /// The place in the queue and the song there. The queue moves on, so the place alone would soon mean another song.
    @State private var selection: (place: Int, song: UUID)?
    @FocusState private var isListFocused: Bool
    @State private var confirmClearUpcoming: Bool = false

    private var upcomingItems: [AppState.QueuedTrackItem] {
        appState.upcomingQueueItems(limit: 200)
    }

    private var trueUpcomingCount: Int {
        appState.strictUpcomingQueueCount
    }

    private func totalRemainingDuration(for items: [AppState.QueuedTrackItem]) -> Double {
        items.reduce(0) { $0 + $1.track.effectiveDurationSeconds }
    }

    private func currentTrackTechnicalLine(for track: Track) -> String {
        let rateText = SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)
        if track.format.isDSD {
            return rateText.isEmpty ? track.format.displayName : "\(track.format.displayName) · \(rateText)"
        }
        if let bitDepth = track.storedBitDepth, !rateText.isEmpty {
            return "\(track.format.displayName) · \(bitDepth)/\(rateText)"
        }
        if !rateText.isEmpty {
            return "\(track.format.displayName) · \(rateText)"
        }
        return track.format.displayName
    }

    var body: some View {
        let items = upcomingItems
        VStack(alignment: .leading, spacing: 0) {
            currentTrackHeader

            upNextHeader(items: items)

            Divider()

            if items.isEmpty {
                SonoKeepUnavailableView(
                    String(localized: "Queue Empty"),
                    systemImage: "list.bullet",
                    description: Text(appState.currentTrack == nil ? "Play a track or album to build a queue." : "No upcoming tracks queued.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroller in
                    List {
                        ForEach(Array(items.enumerated()), id: \.element.id) { rowIndex, entry in
                            queueRow(entry, at: rowIndex, totalCount: items.count)
                        }
                        .onMove { source, destination in
                            moveUpcomingItems(from: source, to: destination)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(palette.background)
                    .focusable()
                    .focused($isListFocused)
                    .focusEffectDisabledIfAvailable()
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
                        step(press.key == .upArrow ? -1 : 1, scroller)
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { _ in
                        guard let place = selection?.place else { return .ignored }
                        Task { await appState.jumpToQueueIndex(place) }
                        return .handled
                    }
                    .onDeleteCommand {
                        if let place = selection?.place { remove(at: place) }
                    }
                }
            }
        }
        .onDrop(of: DroppedSongs.songAndFileTypes, isTargeted: nil) { appState.queueDropped($0) }
        .onChange(of: appState.queueMutationRevision) { _, _ in
            let queue = appState.queueTrackIDs
            guard let (place, song) = selection, !queue.indices.contains(place) || queue[place] != song else { return }
            let places = queue.indices.filter { queue[$0] == song }
            selection = places.min { abs($0 - place) < abs($1 - place) }.map { ($0, song) }
        }
        .confirmationDialog(
            "Clear Upcoming Queue?",
            isPresented: $confirmClearUpcoming,
            titleVisibility: .visible
        ) {
            Button("Clear Upcoming Tracks", role: .destructive) {
                appState.clearUpcomingQueue()
                selection = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes \(countText(trueUpcomingCount, "upcoming track")) after the currently playing track.")
        }
    }

    // Built from small parts: older compilers cannot check the whole list in one piece.

    @ViewBuilder private var currentTrackHeader: some View {
        if let current = appState.currentTrack {
            HStack(spacing: SKTokens.space12) {
                CachedArtworkView(
                    hash: current.artworkHash,
                    fallbackPath: current.filePath,
                    size: 44,
                    cornerRadius: SKTokens.artworkRadius
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.displayTitle)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(current.artistDisplay)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    Text(currentTrackTechnicalLine(for: current))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SKTokens.space12)
            .padding(.vertical, SKTokens.space12)
            .background(palette.surface)

            Divider()
        }
    }

    private func upNextHeader(items: [AppState.QueuedTrackItem]) -> some View {
        HStack(spacing: SKTokens.space8) {
            VStack(alignment: .leading, spacing: 1) {
                if showSectionHeader {
                    Text("Up Next")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                }
                if !items.isEmpty {
                    let shownCount = trueUpcomingCount > 0 ? trueUpcomingCount : items.count
                    let durationSuffix = trueUpcomingCount > items.count
                        ? String(localized: " · showing first \(items.count)")
                        : " · \(SonoKeepFormatters.duration(totalRemainingDuration(for: items)))"
                    Text("\(countText(shownCount, "track"))\(durationSuffix)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 4)
            AutoDJHeaderControl()
            if trueUpcomingCount > 0 {
                Button("Clear") {
                    if trueUpcomingCount > 1 {
                        confirmClearUpcoming = true
                    } else {
                        appState.clearUpcomingQueue()
                    }
                }
                .buttonStyle(.borderless)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .help("Clear upcoming tracks")
            }
        }
        .padding(.horizontal, SKTokens.space12)
        .padding(.vertical, SKTokens.space8)
        .measuredOnce()
    }

    private func queueRow(_ entry: AppState.QueuedTrackItem, at rowIndex: Int, totalCount: Int) -> some View {
        let isSelected = selection?.place == entry.queueIndex && selection?.song == entry.track.id
        return queueRowContent(entry)
            .padding(.horizontal, 4)
            .padding(.vertical, CGFloat(rowDensity.queueRowVerticalPadding))
            .background(
                isSelected ? palette.selectionBackground : Color.clear,
                in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                selection = (entry.queueIndex, entry.track.id)
                isListFocused = true
                if NSApp.currentEvent?.clickCount == 2 {
                    Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                }
            }
            .listRowBackground(Color.clear)
            .contextMenu { queueRowMenu(entry, at: rowIndex, totalCount: totalCount) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(entry.track.displayTitle), \(entry.track.artistDisplay)")
            .accessibilityValue(SonoKeepFormatters.duration(entry.track.effectiveDurationSeconds))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Play Track") {
                Task { await appState.jumpToQueueIndex(entry.queueIndex) }
            }
            .accessibilityAction(named: "Remove from Queue") {
                appState.removeQueueItem(at: entry.queueIndex)
            }
    }

    private func queueRowContent(_ entry: AppState.QueuedTrackItem) -> some View {
        HStack(spacing: SKTokens.space8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(palette.tertiaryInk)
                .accessibilityHidden(true)

            CachedArtworkView(
                hash: entry.track.artworkHash,
                fallbackPath: entry.track.filePath,
                size: 28,
                cornerRadius: SKTokens.artworkRadius
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.track.displayTitle)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(entry.track.artistDisplay)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if appState.stopAfterTrackID == entry.track.id {
                Text("STOP")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(SKTokens.braunSignalOrange)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(SKTokens.braunSignalOrange.opacity(0.14), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            Text(SonoKeepFormatters.duration(entry.track.effectiveDurationSeconds))
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.tertiaryInk)
                .monospacedDigit()

            Button {
                remove(at: entry.queueIndex)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove from Queue")
            .accessibilityLabel("Remove \(entry.track.displayTitle) from queue")
        }
    }

    @ViewBuilder private func queueRowMenu(_ entry: AppState.QueuedTrackItem, at rowIndex: Int, totalCount: Int) -> some View {
        Button("Play Now") {
            Task { await appState.jumpToQueueIndex(entry.queueIndex) }
        }
        if rowIndex > 0 {
            Button("Move Up") {
                moveUpcomingItems(from: IndexSet(integer: rowIndex), to: rowIndex - 1)
            }
        }
        if rowIndex + 1 < totalCount {
            Button("Move Down") {
                moveUpcomingItems(from: IndexSet(integer: rowIndex), to: rowIndex + 2)
            }
        }
        Divider()
        Button(appState.stopAfterTrackID == entry.track.id ? "Clear Stop After This Track" : "Stop After This Track") {
            appState.toggleStopAfterTrack(entry.track.id)
        }
        Divider()
        SongPlacesMenu(track: entry.track, appState: appState)
        Divider()
        Button("Remove from Queue", role: .destructive) {
            remove(at: entry.queueIndex)
        }
    }

    private func step(_ rows: Int, _ scroller: ScrollViewProxy) {
        let items = upcomingItems
        guard !items.isEmpty else { return }
        let row = items.firstIndex { $0.queueIndex == selection?.place }.map { $0 + rows } ?? 0
        let entry = items[max(0, min(items.count - 1, row))]
        selection = (entry.queueIndex, entry.track.id)
        scroller.scrollTo(entry.id)
    }

    /// Takes a song out. When it was the selected one, the song that moves up is selected, so Delete can be pressed again.
    private func remove(at place: Int) {
        let items = upcomingItems
        if selection?.place == place, let row = items.firstIndex(where: { $0.queueIndex == place }) {
            let next = items.indices.contains(row + 1) ? items[row + 1] : row > 0 ? items[row - 1] : nil
            selection = next.map { ($0.queueIndex > place ? $0.queueIndex - 1 : $0.queueIndex, $0.track.id) }
        }
        appState.removeQueueItem(at: place)
    }

    private func moveUpcomingItems(from source: IndexSet, to destination: Int) {
        let upcoming = upcomingItems
        guard !upcoming.isEmpty else { return }
        var mappedSource = IndexSet()
        for idx in source where upcoming.indices.contains(idx) {
            mappedSource.insert(upcoming[idx].queueIndex)
        }
        guard !mappedSource.isEmpty else { return }
        appState.moveQueueItems(from: mappedSource, to: QueueRow.place(forRow: destination, among: upcoming.map(\.queueIndex)))
    }
}
