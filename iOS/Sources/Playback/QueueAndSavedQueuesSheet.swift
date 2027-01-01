import SwiftUI
import SonoKeepCore

/// Obedient Up Next queue editor and Musicolet-style Saved Queues manager.
///
/// Tracks play in the exact order shown with full drag-reorder, swipe-delete,
/// and multiple persisted queues that remember their exact track index and playback position.
public struct QueueAndSavedQueuesSheet: View {
    public enum Tab: String, CaseIterable, Identifiable {
        case upNext = "Up Next"
        case savedQueues = "Saved Queues"

        public var id: String { rawValue }
    }

    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.editMode) private var editMode
    @Environment(\.mobileThemePalette) private var palette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.nowPlayingLibrary) private var library
    @State private var previewQueue: SavedQueue?
    @State private var transferring = false
    @State private var selectedTab: Tab = .upNext
    @State private var isShowingSaveAlert = false
    @State private var isShowingSaveAsPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var keeping = QueueKeeping()
    @State private var savedPlaylistConfirmation: String? = nil
    @State private var confirmingClear = false
    @State private var queueSearch = ""
    @State private var newQueueName = ""
    @State private var queueOrder = QueueOrder()
    @State private var renamingQueue: SavedQueue?
    @State private var renameQueueName = ""
    @State private var deletingQueue: SavedQueue?
    @State private var harmonicAnalyses: [UUID: TrackHarmonicAnalysis] = [:]
    @State private var sonicEnergies: [UUID: Double] = [:]
    @State private var cachedUpcomingIndices: [Int] = []
    @State private var hasCompletedSearch = false
    @State private var cachedIncomingTransitions: [Int: HarmonicTransition] = [:]
    @State private var durationIndex: QueueDurationIndex = .empty
    @State private var cachedUpcomingSeconds = 0.0
    @State private var activeFlowShape: HarmonicFlowShape? = nil
    @State private var isArrangingFlow = false
    @State private var flowArrangeTask: Task<Void, Never>?
    @State private var harmonicRefreshTask: Task<Void, Never>?
    @State private var durationTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var undoToastLabel: String? = nil
    @State private var undoToastTask: Task<Void, Never>?

    public init(controller: MobilePlaybackController, initialTab: Tab = .upNext) {
        self.controller = controller
        self._selectedTab = State(initialValue: initialTab)
    }

    /// Title, tabs, saved queues and search take about 230 points. Half of a small iPhone, or half a page of very large
    /// text, has no room for the songs under them, so the queue opens at full height there.
    static func openingHeight(page: CGFloat, largeText: Bool) -> PresentationDetent {
        largeText || (page > 0 && page < 660) ? .large : .medium
    }

    public var body: some View {
        NavigationStack {
            queueScreenWithQuestions
                .task {
                    _ = queueOrder.isNew(controller.queue)
                    recomputeQueueDisplayCache()
                    await controller.refreshSavedQueues()
                    await refreshHarmonicAnalyses()
                }
                .task(id: savedPlaylistConfirmation) {
                    guard savedPlaylistConfirmation != nil else { return }
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    savedPlaylistConfirmation = nil
                }
                .onChange(of: controller.queueRevision) { _, _ in
                    guard queueOrder.isNew(controller.queue) else { return }
                    recomputeQueueDisplayCache()
                    harmonicRefreshTask?.cancel()
                    harmonicRefreshTask = Task { await refreshHarmonicAnalyses() }
                }
                .onDisappear {
                    flowArrangeTask?.cancel()
                    flowArrangeTask = nil
                    harmonicRefreshTask?.cancel()
                    harmonicRefreshTask = nil
                    durationTask?.cancel()
                    durationTask = nil
                    searchTask?.cancel()
                    searchTask = nil
                    undoToastTask?.cancel()
                    undoToastTask = nil
                }
                .onChange(of: controller.currentQueueIndex) { _, _ in
                    recomputeUpcoming()
                    recomputeUpcomingSeconds()
                }
                .onChange(of: queueSearch) { _, _ in
                    recomputeUpcoming()
                }
                .onChange(of: controller.queueUndoRevision) { _, _ in
                    guard controller.canUndoQueueMutation, controller.queueUndoOffersToast,
                          let label = controller.queueUndoDescription else {
                        hideUndoToast()
                        return
                    }
                    showFloatingUndoToast(label: label)
                }
                .overlay(alignment: .bottom) { undoToast }
        }
        .presentationBackground(.regularMaterial)
    }

    // The screen is built from small parts: older compilers cannot check it in one piece.

    private var queueScreen: some View {
        VStack(spacing: 0) {
            messageBanner
            Picker("Queue View", selection: $selectedTab) {
                ForEach(Tab.allCases) { tab in
                    // The full name does not fit half a phone in German or French.
                    Text(tab == .savedQueues ? "Saved" : "Up Next").tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .onChange(of: selectedTab) { _, _ in
                editMode?.wrappedValue = .inactive
                queueSearch = ""
            }

            undoRedoBar
            // Above both lists: inside one it was out of sight as soon as the songs were scrolled.
            if let savedPlaylistConfirmation {
                Text(savedPlaylistConfirmation)
                    .font(.footnote)
                    .foregroundStyle(palette.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
            }
            if selectedTab == .upNext {
                if !controller.savedQueues.isEmpty { sessionStrip }
                if !controller.queue.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityHidden(true)
                        TextField("Search upcoming songs", text: $queueSearch)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                upNextList
            } else {
                savedQueuesList
            }
        }
        .disabled(transferring)
        .background(palette.groupedBackground.ignoresSafeArea())
        .sheet(item: $previewQueue) { queue in
            SavedQueuePreview(controller: controller, queue: queue)
                .mobileSheetTheme()
        }
        .navigationTitle("Queue")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { queueToolbar }
    }

    @ViewBuilder private var playlistNameActions: some View {
        if keeping.isImpossible {
            Button("OK", role: .cancel) {}
        } else {
            TextField("Playlist name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) {}
            Button("Create Playlist") {
                let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                let ids = QueueKeeping(queue: controller.queue, library: library).keptIDs
                if let library, !ids.isEmpty {
                    Task {
                        do {
                            let created = try await library.createManualPlaylist(name: name, trackIDs: ids)
                            savedPlaylistConfirmation = String(localized: "Saved \"\(created.name)\" (\(countText(ids.count, "song")))")
                        } catch {
                            savedPlaylistConfirmation = String(localized: "Couldn’t save the playlist. Try again.")
                        }
                    }
                }
            }
            .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var queueNameActions: some View {
        if keeping.isImpossible {
            Button("OK", role: .cancel) {}
        } else {
            TextField("Queue name", text: $newQueueName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = newQueueName
                Task {
                    await controller.saveCurrentQueue(named: name)
                    if controller.queueError == nil {
                        MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                        selectedTab = .savedQueues
                    }
                }
            }
            .disabled(newQueueName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var queueScreenWithQuestions: some View {
        queueScreen
            .confirmationDialog("Clear the queue and stop playback?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear Queue", role: .destructive) { controller.clearQueue() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your saved queues and library will stay intact.")
            }
            .alert("Save Queue as Playlist", isPresented: $isShowingSaveAsPlaylistAlert) {
                playlistNameActions
            } message: {
                if let note = keeping.note {
                    Text(note)
                } else {
                    Text("Creates a new library playlist with all \(controller.queue.count) songs in your current queue.")
                }
            }
            .alert("Save Queue", isPresented: $isShowingSaveAlert) {
                queueNameActions
            } message: {
                if let note = keeping.note {
                    Text(note)
                } else {
                    Text("Saves the current songs, position, and playback time so you can return later.")
                }
            }
            .alert("Rename Saved Queue", isPresented: Binding(
                get: { renamingQueue != nil },
                set: { if !$0 { renamingQueue = nil } }
            )) {
                TextField("Queue name", text: $renameQueueName)
                Button("Cancel", role: .cancel) { renamingQueue = nil }
                Button("Rename") {
                    if let target = renamingQueue {
                        let name = renameQueueName
                        Task {
                            await controller.renameSavedQueue(target.id, to: name)
                        }
                    }
                    renamingQueue = nil
                }
                .disabled(renameQueueName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .confirmationDialog(
                deletingQueue.map { "Delete \"\($0.name)\"?" } ?? "Delete Saved Queue?",
                isPresented: Binding(
                    get: { deletingQueue != nil },
                    set: { if !$0 { deletingQueue = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = deletingQueue {
                    Button("Delete \"\(target.name)\"", role: .destructive) {
                        Task {
                            await controller.deleteSavedQueue(target.id)
                        }
                        deletingQueue = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    deletingQueue = nil
                }
            } message: {
                Text("Your audio files remain in your library. Only the saved queue list is removed.")
            }
    }

    @ViewBuilder private var messageBanner: some View {
        if let message = controller.queueError ?? controller.lastPlaybackError, !message.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(palette.cautionColor)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(palette.primaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") {
                    controller.clearQueueError()
                    controller.clearPlaybackError()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(palette.surfaceBackground)
        }
    }

    @ViewBuilder private var undoRedoBar: some View {
        if controller.canUndoQueueMutation || controller.canRedoQueueMutation {
            // "Rückgängig: Warteschlange neu ordnen" fits half of no iPhone. Cut, it only said "Rückgäng…".
            ViewThatFits(in: .horizontal) {
                undoRedoButtons(namesChange: true)
                undoRedoButtons(namesChange: false)
            }
            .padding(.horizontal, 12)
            .background(palette.accentSoftFill, in: Capsule())
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private func undoRedoButtons(namesChange: Bool) -> some View {
        // Two names are rarely equally long. Half the bar for each would cut the longer one.
        let fillsHalf = !(namesChange && controller.canUndoQueueMutation && controller.canRedoQueueMutation)
        return HStack(spacing: 8) {
            if controller.canUndoQueueMutation {
                Button {
                    hideUndoToast()
                    controller.undoLastQueueMutation()
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    undoRedoLabel(
                        namesChange ? "Undo \(controller.queueUndoDescription ?? "Change")" : "Undo",
                        systemImage: "arrow.uturn.backward", fillsHalf: fillsHalf
                    )
                }
                .disabled(transferring || isArrangingFlow)
            }
            if controller.canUndoQueueMutation && controller.canRedoQueueMutation {
                Divider()
                    .frame(height: 24)
            }
            if controller.canRedoQueueMutation {
                Button {
                    hideUndoToast()
                    controller.redoLastQueueMutation()
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    undoRedoLabel(
                        namesChange ? "Redo \(controller.queueRedoDescription ?? "Change")" : "Redo",
                        systemImage: "arrow.uturn.forward", fillsHalf: fillsHalf
                    )
                }
                .disabled(transferring || isArrangingFlow)
            }
        }
    }

    private func undoRedoLabel(_ title: LocalizedStringKey, systemImage: String, fillsHalf: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .frame(maxWidth: fillsHalf ? .infinity : nil, minHeight: 44)
            .contentShape(Rectangle())
    }

    @ToolbarContentBuilder private var queueToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text("Queue")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .dynamicTypeSize(...DynamicTypeSize.large) // like the system title in a bar
                .accessibilityAddTraits(.isHeader)
        }
        ToolbarItem(placement: .topBarLeading) {
            if selectedTab == .upNext && !controller.queue.isEmpty {
                EditButton()
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !controller.queue.isEmpty {
                Menu {
                    Menu("Arrange by Flow", systemImage: "dial.medium") {
                        ForEach(HarmonicFlowShape.allCases) { shape in
                            Button(shape.displayName) {
                                arrangeUpcomingByFlow(shape: shape)
                            }
                        }
                    }
                    .disabled(isArrangingFlow || controller.currentQueueIndex + 2 >= controller.queue.count)
                    Divider()
                    Button("Save Queue…", systemImage: "plus.rectangle.on.folder") {
                        newQueueName = defaultNewQueueName()
                        keeping = QueueKeeping(queue: controller.queue, library: library)
                        isShowingSaveAlert = true
                    }
                    if library != nil {
                        Button("Save Queue as Playlist…", systemImage: "music.note.list") {
                            newPlaylistName = defaultNewQueueName()
                            keeping = QueueKeeping(queue: controller.queue, library: library)
                            isShowingSaveAsPlaylistAlert = true
                        }
                    }
                    Divider()
                    Button("Clear Upcoming", systemImage: "text.badge.minus", role: .destructive) {
                        controller.clearUpcoming()
                        queueSearch = ""
                    }
                    .disabled(controller.currentQueueIndex + 1 >= controller.queue.count)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Queue actions")
            }
            Button("Done") {
                dismiss()
            }
        }
    }

    @ViewBuilder private var undoToast: some View {
        if let toastLabel = undoToastLabel, controller.canUndoQueueMutation {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    undoToastText(toastLabel)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    undoToastButton
                }
                // With large text, or with a long word on a narrow iPhone.
                VStack(alignment: .leading, spacing: 0) {
                    undoToastText(toastLabel)
                    undoToastButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.4), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    private func undoToastText(_ label: String) -> some View {
        Text(label)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(palette.primaryInk)
    }

    private var undoToastButton: some View {
        Button {
            hideUndoToast()
            controller.undoLastQueueMutation()
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Text("Undo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accentColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    /// Its Undo belongs to the change it names. After any other step it would take back something else.
    private func hideUndoToast() {
        undoToastTask?.cancel()
        undoToastTask = nil
        undoToastLabel = nil
    }

    private func showFloatingUndoToast(label: String) {
        undoToastTask?.cancel()
        if reduceMotion {
            undoToastLabel = label
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                undoToastLabel = label
            }
        }
        undoToastTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            if reduceMotion {
                undoToastLabel = nil
            } else {
                withAnimation(.easeIn(duration: 0.2)) {
                    undoToastLabel = nil
                }
            }
        }
    }

    private var sessionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(controller.savedQueues) { queue in
                    let active = controller.activeSavedQueueID == queue.id
                    let session = controller.sessionState(forSavedQueue: queue.id)
                    let shuffle = active ? controller.isShuffleEnabled : session.isShuffleEnabled
                    let mode = active ? controller.repeatMode : session.repeatMode
                    let count = active ? controller.queue.count : queue.trackIDs.count
                    Button {
                        guard !active else { return }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        Task { await controller.switchToSavedQueue(queue.id, preservePauseState: true) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if active { Image(systemName: "checkmark.circle.fill") }
                                Text(queue.name).font(.subheadline.weight(.semibold))
                            }
                            HStack(spacing: 6) {
                                Text(MobileLibraryFormatting.songCountLabel(count))
                                if shuffle { Image(systemName: "shuffle") }
                                if mode != .off { Image(systemName: mode == .one ? "repeat.1" : "repeat") }
                            }
                            .font(.caption)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(minHeight: 44)
                        .background(active ? palette.accentColor.opacity(0.14) : palette.surfaceBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(queue.name), \(MobileLibraryFormatting.songCountLabel(count))")
                    .accessibilityValue([shuffle ? String(localized: "Shuffle") : "", mode == .off ? "" : (mode == .all ? String(localized: "Repeat all") : String(localized: "Repeat one"))]
                        .filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var upNextList: some View {
        Group {
            if controller.queue.isEmpty {
                ContentUnavailableView {
                    Label("Queue Is Empty", systemImage: "list.bullet")
                } description: {
                    Text("Play an album, playlist, or song to build your queue.")
                }
            } else {
                let currentIdx = max(0, min(controller.queue.count - 1, controller.currentQueueIndex))
                let tracks = controller.queue
                let query = queueSearch.trimmingCharacters(in: .whitespacesAndNewlines)
                let upcomingRange = QueueListWork.upcomingRange(after: currentIdx, trackCount: tracks.count)
                let showFiltered = !query.isEmpty && hasCompletedSearch
                let filteredUpcoming: [Int] = showFiltered
                    ? QueueListWork.validFilteredUpcoming(
                        cachedUpcomingIndices,
                        after: currentIdx,
                        trackCount: tracks.count
                    )
                    : []
                let upcomingCount = showFiltered ? filteredUpcoming.count : upcomingRange.count

                ScrollViewReader { scrollProxy in
                    MobileList {
                        if currentIdx > 0 && query.isEmpty {
                            Section("Before This Song") {
                                ForEach(0..<currentIdx, id: \.self) { index in
                                    upNextRow(index: index, track: tracks[index], isHistory: true)
                                        .id("queue-row-\(index)")
                                }
                                .onDelete { offsets in
                                    controller.removeQueueItem(at: offsets)
                                }
                            }
                        }

                        Section {
                            upNextRow(index: currentIdx, track: tracks[currentIdx])
                                .id("current-queue-row")
                                .swipeActions {
                                    // Not destructive: this row stays and shows the next song.
                                    Button("Remove") {
                                        controller.removeQueueItem(at: IndexSet(integer: currentIdx))
                                    }
                                    .tint(.red)
                                }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(controller.isPlaying ? "Now Playing" : "Current Song")
                                    Spacer()
                                    Button(role: .destructive) { confirmingClear = true } label: {
                                        Text("Clear Queue")
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .padding(.vertical, -12) // the larger touch area must not push the header apart
                                    .font(.caption)
                                    .textCase(nil)
                                }
                                QueueTimeRemaining(
                                    clock: controller.clock,
                                    fallbackCurrentTrackDuration: tracks[currentIdx].effectiveDurationSeconds,
                                    upcomingDuration: cachedUpcomingSeconds
                                )
                                let source = controller.queueSourceLabel ?? tracks[currentIdx].album
                                if !source.isEmpty {
                                    Text("Playing from: \(source)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textCase(nil)
                                }
                            }
                        }
                        Section {
                            if !showFiltered {
                                if upcomingRange.isEmpty {
                                    Text("No more songs in the queue.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(upcomingRange, id: \.self) { index in
                                    upcomingRow(index: index, track: tracks[index], currentIdx: currentIdx)
                                        .moveDisabled(!query.isEmpty)
                                }
                                .onMove { source, destination in
                                    guard query.isEmpty else { return }
                                    let indexes = QueueListWork.upcomingIndices(
                                        forOffsets: source,
                                        after: currentIdx,
                                        trackCount: tracks.count,
                                        filtered: nil
                                    )
                                    guard !indexes.isEmpty else { return }
                                    let target = QueueListWork.moveDestination(
                                        forOffset: destination,
                                        after: currentIdx,
                                        trackCount: tracks.count
                                    )
                                    controller.moveQueueItem(from: indexes, to: target)
                                }
                                .onDelete { offsets in
                                    let indexes = QueueListWork.upcomingIndices(
                                        forOffsets: offsets,
                                        after: currentIdx,
                                        trackCount: tracks.count,
                                        filtered: nil
                                    )
                                    guard !indexes.isEmpty else { return }
                                    controller.removeQueueItem(at: indexes)
                                }
                            } else {
                                if filteredUpcoming.isEmpty {
                                    Text("No matching upcoming songs.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(filteredUpcoming, id: \.self) { index in
                                    upcomingRow(index: index, track: tracks[index], currentIdx: currentIdx)
                                        .moveDisabled(true)
                                }
                                .onDelete { offsets in
                                    let indexes = QueueListWork.upcomingIndices(
                                        forOffsets: offsets,
                                        after: currentIdx,
                                        trackCount: tracks.count,
                                        filtered: filteredUpcoming
                                    )
                                    guard !indexes.isEmpty else { return }
                                    controller.removeQueueItem(at: indexes)
                                }
                            }
                        } header: {
                            HStack {
                                Text("Up Next (\(upcomingCount))")
                                Spacer()
                                if upcomingCount >= 2 && query.isEmpty {
                                    if isArrangingFlow {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Menu {
                                            ForEach(HarmonicFlowShape.allCases) { shape in
                                                Button {
                                                    arrangeUpcomingByFlow(shape: shape)
                                                } label: {
                                                    Label(shape.displayName, systemImage: activeFlowShape == shape ? "checkmark" : "dial.medium")
                                                }
                                            }
                                        } label: {
                                            Label("Arrange by Flow", systemImage: "dial.medium")
                                                .mobileButtonLabel()
                                                .font(.caption.weight(.semibold))
                                                .textCase(nil)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .mobileGroupedListSurface()
                    .contentMargins(.bottom, 24, for: .scrollContent)
                    .onAppear {
                        DispatchQueue.main.async {
                            scrollProxy.scrollTo("current-queue-row", anchor: .top)
                        }
                    }
                }
            }
        }
    }

    /// A row with its own swipe actions no longer gets the Delete button of `onDelete`, so it brings its own.
    /// Without the destructive role: the list would take the row away before the queue has changed.
    private func upcomingRow(index: Int, track: Track, currentIdx: Int) -> some View {
        upNextRow(index: index, track: track)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if index > currentIdx + 1 {
                    Button {
                        // The music may have moved on while the row was open.
                        guard stillHolds(track, at: index),
                              QueuePlayNext.isOffered(for: index, current: controller.currentQueueIndex) else { return }
                        controller.moveQueueItem(
                            from: IndexSet(integer: index), to: QueuePlayNext.destination(current: controller.currentQueueIndex)
                        )
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                    .tint(palette.accentColor)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button("Remove") {
                    // The music may have moved on while the row was open.
                    guard controller.queue.indices.contains(index), controller.queue[index].id == track.id else { return }
                    controller.removeQueueItem(at: IndexSet(integer: index))
                }
                .tint(.red)
            }
    }

    private func upNextRow(index: Int, track: Track, isHistory: Bool = false) -> some View {
        let isCurrent = (index == controller.currentQueueIndex)
        let titleColor: Color = isCurrent ? palette.accentColor : (isHistory ? palette.secondaryInk : palette.primaryInk)
        return Button {
            Task {
                await controller.playQueueIndex(index)
            }
        } label: {
            HStack(spacing: 12) {
                if isCurrent {
                    Image(systemName: controller.isPlaying ? "waveform" : "speaker.wave.2.fill")
                        .font(.subheadline)
                        .foregroundStyle(palette.accentColor)
                        .mobileIconColumn(22)
                        .accessibilityHidden(true)
                } else {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.6).mobileIconColumn(22)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(titleColor)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(trackSubtitle(track))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    if let transition = incomingTransition(to: track, at: index) {
                        HStack(spacing: 4) {
                            Text(transition.grade.glyph)
                                .font(.caption2.weight(.bold).monospaced())
                                .foregroundStyle(transitionGradeColor(transition.grade))
                            Text(transition.reason)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                Spacer(minLength: 8)

                Text(formatDuration(track.effectiveDurationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .accessibilityLabel("\(track.displayTitle) by \(track.artistDisplay)")
        .accessibilityValue(isCurrent ? (controller.isPlaying ? "Playing" : "Current song") : "Position \(index + 1)")
        .contextMenu {
            rowActions(index: index, track: track, isCurrent: isCurrent)
            let destinations = controller.savedQueues.filter { $0.id != controller.activeSavedQueueID }
            if !destinations.isEmpty {
                Menu("Move to Saved Queue…", systemImage: "arrow.right.square") {
                    ForEach(destinations) { queue in
                        Button(queue.name) { transfer(track, at: index, to: queue, move: true) }
                    }
                }
                Menu("Copy to Saved Queue…", systemImage: "doc.on.doc") {
                    ForEach(destinations) { queue in
                        Button(queue.name) { transfer(track, at: index, to: queue, move: false) }
                    }
                }
            }
            Divider()
            Button(role: .destructive) {
                guard stillHolds(track, at: index) else { return }
                controller.removeQueueItem(at: IndexSet(integer: index))
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
        .accessibilityHint(isCurrent ? "Restarts the song" : "Plays from this position")
    }

    /// The first rows of the menu behind a long press. Without saved queues it was empty before.
    @ViewBuilder
    private func rowActions(index: Int, track: Track, isCurrent: Bool) -> some View {
        if !isCurrent {
            Button {
                guard stillHolds(track, at: index) else { return }
                Task { await controller.playQueueIndex(index) }
            } label: {
                Label("Play", systemImage: "play")
            }
        }
        if QueuePlayNext.isOffered(for: index, current: controller.currentQueueIndex) {
            Button {
                guard stillHolds(track, at: index) else { return }
                controller.moveQueueItem(
                    from: IndexSet(integer: index), to: QueuePlayNext.destination(current: controller.currentQueueIndex)
                )
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
        }
        Divider()
    }

    /// The music may have moved on while the menu was open.
    private func stillHolds(_ track: Track, at index: Int) -> Bool {
        controller.queue.indices.contains(index) && controller.queue[index].id == track.id
    }

    private func transfer(_ track: Track, at index: Int, to queue: SavedQueue, move: Bool) {
        guard !transferring else { return }
        guard !QueueKeeping(queue: [track], library: library).isImpossible else {
            savedPlaylistConfirmation = QueueKeeping.onlyServerSongs
            return
        }
        transferring = true
        Task {
            defer { transferring = false }
            guard controller.queue.indices.contains(index), controller.queue[index].id == track.id,
                  controller.activeSavedQueueID != queue.id else { return }
            controller.clearQueueError()
            if move {
                await controller.moveQueueTrack(at: index, toSavedQueue: queue.id)
            } else {
                await controller.copyTrack(track, toSavedQueue: queue.id)
            }
            if controller.queueError == nil {
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            }
        }
    }

    /// The queue that already plays is only shown. Loading it again would interrupt the song.
    private func openQueue(_ saved: SavedQueue) {
        guard controller.activeSavedQueueID != saved.id else {
            selectedTab = .upNext
            return
        }
        Task {
            await controller.switchToSavedQueue(saved.id, preservePauseState: true)
            if controller.queueError == nil { selectedTab = .upNext }
        }
    }

    private var savedQueuesList: some View {
        MobileList {
            if controller.savedQueues.isEmpty {
                Section {
                    ContentUnavailableView {
                        MobileEmptyTitle("No Saved Queues", systemImage: "list.bullet.rectangle")
                    } description: {
                        Text("Save your current queue from the toolbar to switch between multiple listening sessions without losing your place.")
                    } actions: {
                        if !controller.queue.isEmpty {
                            Button("Save Queue") {
                                newQueueName = defaultNewQueueName()
                                keeping = QueueKeeping(queue: controller.queue, library: library)
                                isShowingSaveAlert = true
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                        }
                    }
                }
            } else {
                Section("Saved Queues") {
                    ForEach(controller.savedQueues) { saved in
                        let isActive = (controller.activeSavedQueueID == saved.id)
                        let layout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading))
                            : AnyLayout(HStackLayout(spacing: 12))
                        layout {
                            Button { openQueue(saved) } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(saved.name)
                                                .font(.body.weight(isActive ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            if isActive {
                                                Text("Active")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(.tint)
                                            }
                                        }
                                        Text(savedQueueSummary(saved))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isActive {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .mobilePointerHover(.highlight)
                            Button { previewQueue = saved } label: {
                                Text("Preview").font(.subheadline).frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Preview \(saved.name)")
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deletingQueue = saved
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                renamingQueue = saved
                                renameQueueName = saved.name
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(palette.accentColor)
                        }
                        .contextMenu {
                            Button { openQueue(saved) } label: {
                                Label("Switch to Queue", systemImage: "play")
                            }
                            Button {
                                renamingQueue = saved
                                renameQueueName = saved.name
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            Divider()
                            Button(role: .destructive) {
                                deletingQueue = saved
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
    }

    private func defaultNewQueueName() -> String {
        if let album = controller.currentTrack?.album, !album.isEmpty {
            return album
        }
        return String(localized: "Queue \(controller.savedQueues.count + 1)")
    }

    private func trackSubtitle(_ track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }

    private func savedQueueSummary(_ saved: SavedQueue) -> String {
        let countLabel = countText(saved.trackIDs.count, "song")
        guard !saved.trackIDs.isEmpty else { return countLabel }
        let songNum = min(saved.trackIDs.count, max(1, saved.currentIndex + 1))
        let pos = formatDuration(saved.currentPositionSeconds)
        return String(localized: "\(countLabel) · Song \(songNum) at \(pos)")
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = max(0, Int(clamped: seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return secs < 10 ? "\(mins):0\(secs)" : "\(mins):\(secs)"
    }

    // MARK: - Wave L2 Harmonic Flow Arrangement & Transition Marks

    private func recomputeQueueDisplayCache() {
        recomputeUpcoming()
        rebuildDurationIndex()
        // A long queue takes too long for the main thread. Its marks follow in `refreshHarmonicAnalyses`.
        guard controller.queue.count <= QueueListWork.immediateLimit else { return }
        cachedIncomingTransitions = QueueListWork.transitions(
            in: controller.queue, analyses: harmonicAnalyses, energies: sonicEnergies
        )
    }

    private func rebuildDurationIndex() {
        durationTask?.cancel()
        durationTask = nil
        let tracks = controller.queue
        guard !tracks.isEmpty else {
            durationIndex = .empty
            cachedUpcomingSeconds = 0
            return
        }
        if tracks.count <= QueueListWork.immediateLimit {
            let index = QueueDurationIndex(tracks: tracks)
            durationIndex = index
            cachedUpcomingSeconds = index.upcomingDuration(after: controller.currentQueueIndex)
            return
        }
        // Build suffix duration sums off MainActor once per queue-order change; every skip is then O(1).
        durationIndex = .empty
        durationTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                QueueDurationIndex.build(for: tracks)
            }
            let built = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let built, built.trackCount == controller.queue.count else { return }
            durationIndex = built
            cachedUpcomingSeconds = built.upcomingDuration(after: controller.currentQueueIndex)
        }
    }

    private func recomputeUpcomingSeconds() {
        let tracks = controller.queue
        guard !tracks.isEmpty else {
            cachedUpcomingSeconds = 0
            return
        }
        if durationIndex.trackCount == tracks.count {
            cachedUpcomingSeconds = durationIndex.upcomingDuration(after: controller.currentQueueIndex)
        } else if tracks.count <= QueueListWork.immediateLimit {
            let index = QueueDurationIndex(tracks: tracks)
            durationIndex = index
            cachedUpcomingSeconds = index.upcomingDuration(after: controller.currentQueueIndex)
        }
    }

    /// The songs still to come, narrowed by the search.
    private func recomputeUpcoming() {
        searchTask?.cancel()
        searchTask = nil
        let tracks = controller.queue
        guard !tracks.isEmpty else {
            hasCompletedSearch = false
            if !cachedUpcomingIndices.isEmpty {
                cachedUpcomingIndices = []
            }
            return
        }
        let query = queueSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            hasCompletedSearch = false
            if !cachedUpcomingIndices.isEmpty {
                cachedUpcomingIndices = []
            }
            return
        }
        let currentIdx = max(0, min(tracks.count - 1, controller.currentQueueIndex))
        if tracks.count <= QueueListWork.immediateLimit {
            cachedUpcomingIndices = QueueListWork.upcoming(in: tracks, after: currentIdx, matching: query)
            hasCompletedSearch = true
            return
        }
        // Typing must not wait for a long queue. The rows found before stay until the new ones are known.
        searchTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                QueueListWork.upcoming(in: tracks, after: currentIdx, matching: query)
            }
            let found = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            cachedUpcomingIndices = found
            hasCompletedSearch = true
        }
    }

    private func refreshHarmonicAnalyses() async {
        let tracks = controller.queue
        guard !tracks.isEmpty else {
            harmonicAnalyses = [:]
            sonicEnergies = [:]
            cachedIncomingTransitions = [:]
            return
        }
        if let library {
            let idsWorker = Task.detached(priority: .userInitiated) {
                QueueListWork.trackIDs(in: tracks)
            }
            let ids = await withTaskCancellationHandler {
                await idsWorker.value
            } onCancel: {
                idsWorker.cancel()
            }
            guard !Task.isCancelled else { return }
            if let fetched = try? await library.database.fetchHarmonicAnalyses(trackIDs: ids) {
                guard !Task.isCancelled else { return }
                harmonicAnalyses = fetched
            }
            if let fetchedEnergies = try? await library.database.fetchSonicEnergies(trackIDs: ids) {
                guard !Task.isCancelled else { return }
                sonicEnergies = fetchedEnergies
            }
            guard !Task.isCancelled else { return }
        }
        let analyses = harmonicAnalyses
        let energies = sonicEnergies
        let worker = Task.detached(priority: .userInitiated) {
            QueueListWork.transitions(in: tracks, analyses: analyses, energies: energies)
        }
        let marks = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return }
        cachedIncomingTransitions = marks
    }

    /// The mark belongs to two neighbours. After a change of the queue an older mark must not stand between other songs.
    private func incomingTransition(to track: Track, at index: Int) -> HarmonicTransition? {
        guard index > 0, controller.queue.indices.contains(index - 1),
              let transition = cachedIncomingTransitions[index],
              transition.toTrackID == track.id,
              transition.fromTrackID == controller.queue[index - 1].id else { return nil }
        return transition
    }

    private func transitionGradeColor(_ grade: HarmonicTransitionGrade) -> Color {
        let ref = WaveKReferencePalette.resolved(isDark: palette.studio.isDark)
        switch grade {
        case .smooth: return ref.celadonHigh.color
        case .workable: return ref.terracottaLow.color
        case .clash: return ref.oxblood.color
        }
    }

    private func arrangeUpcomingByFlow(shape: HarmonicFlowShape) {
        let currentIdx = max(0, min(controller.queue.count - 1, controller.currentQueueIndex))
        let upcomingStart = currentIdx + 1
        guard upcomingStart + 1 < controller.queue.count else { return }

        flowArrangeTask?.cancel()
        isArrangingFlow = true
        flowArrangeTask = Task { @MainActor in
            defer { isArrangingFlow = false }
            let didArrange = await controller.arrangeUpcomingByFlow(
                shape: shape,
                database: library?.database
            )
            guard !Task.isCancelled, didArrange else { return }
            activeFlowShape = shape
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        }
    }
}

/// Tells whether the queue has other songs, or the same ones in another order. A heart or a counted play is neither.
/// The page asks only after a change of the queue: it is also drawn again at every letter of the search and at every
/// play and pause, and collected the names of all songs each time.
final class QueueOrder {
    private var ids: [UUID]?

    func isNew(_ queue: [Track]) -> Bool {
        if let ids, ids.count == queue.count {
            var unchanged = true
            for index in 0..<queue.count {
                if ids[index] != queue[index].id {
                    unchanged = false
                    break
                }
            }
            if unchanged {
                return false
            }
        }
        ids = queue.map(\.id)
        return true
    }
}

/// Suffix duration sums for O(1) remaining-queue duration lookup after any track index.
struct QueueDurationIndex: Sendable, Equatable {
    static let empty = QueueDurationIndex(suffixDurations: [0])

    /// `suffixDurations[i]` equals the total sanitized duration of `tracks[i..<trackCount]`.
    private let suffixDurations: [Double]

    var trackCount: Int {
        max(0, suffixDurations.count - 1)
    }

    private init(suffixDurations: [Double]) {
        self.suffixDurations = suffixDurations
    }

    init(tracks: [Track]) {
        self.suffixDurations = Self.computeSuffixDurations(for: tracks, checkCancellation: false) ?? [0]
    }

    static func build(for tracks: [Track]) -> QueueDurationIndex? {
        guard let sums = computeSuffixDurations(for: tracks, checkCancellation: true) else {
            return nil
        }
        return QueueDurationIndex(suffixDurations: sums)
    }

    static func sanitizedDuration(_ seconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return seconds
    }

    func upcomingDuration(after currentIndex: Int) -> Double {
        let count = trackCount
        guard count > 0, currentIndex < count - 1 else { return 0 }
        let first = max(0, currentIndex) + 1
        guard first < suffixDurations.count else { return 0 }
        return suffixDurations[first]
    }

    private static func computeSuffixDurations(for tracks: [Track], checkCancellation: Bool) -> [Double]? {
        let count = tracks.count
        guard count > 0 else { return [0] }
        var sums = [Double](repeating: 0, count: count + 1)
        var running = 0.0
        var index = count - 1
        while index >= 0 {
            if checkCancellation, (index & 4095) == 0, Task.isCancelled {
                return nil
            }
            running += sanitizedDuration(tracks[index].effectiveDurationSeconds)
            sums[index] = running
            index -= 1
        }
        return sums
    }
}

/// What the queue page works out about all its songs. For a short queue at once, for a long one away from the main thread.
enum QueueListWork {
    static let immediateLimit = 500

    static func upcoming(in tracks: [Track], after current: Int, matching query: String) -> [Int] {
        guard !tracks.isEmpty, current < tracks.count - 1 else { return [] }
        let first = max(0, current + 1)
        guard first < tracks.count else { return [] }
        guard !query.isEmpty else { return Array(first..<tracks.count) }
        var found: [Int] = []
        for index in first..<tracks.count {
            if Task.isCancelled { return [] }
            let track = tracks[index]
            if track.displayTitle.localizedStandardContains(query)
                || track.artistDisplay.localizedStandardContains(query)
                || track.album.localizedStandardContains(query) {
                found.append(index)
            }
        }
        return found
    }

    /// Zero-allocation range of upcoming track indices after `current` when no search filter is active.
    static func upcomingRange(after current: Int, trackCount: Int) -> Range<Int> {
        guard trackCount > 0, current < trackCount - 1 else {
            let end = max(0, trackCount)
            return end..<end
        }
        let first = max(0, current + 1)
        return first..<trackCount
    }

    /// Keeps only cached search-result indices that still point strictly after `current` and within `trackCount`.
    static func validFilteredUpcoming(_ cached: [Int], after current: Int, trackCount: Int) -> [Int] {
        guard !cached.isEmpty, trackCount > 0, current < trackCount - 1 else { return [] }
        let first = max(0, current + 1)
        guard first < trackCount else { return [] }
        return cached.filter { $0 >= first && $0 < trackCount }
    }

    /// Maps SwiftUI `List` offsets in the Up Next section back to queue track indices.
    static func upcomingIndices(
        forOffsets offsets: IndexSet,
        after current: Int,
        trackCount: Int,
        filtered: [Int]?
    ) -> IndexSet {
        guard !offsets.isEmpty, trackCount > 0, current < trackCount - 1 else { return IndexSet() }
        var result = IndexSet()
        if let filtered {
            let first = max(0, current + 1)
            guard first < trackCount else { return IndexSet() }
            for offset in offsets {
                guard filtered.indices.contains(offset) else { continue }
                let queueIndex = filtered[offset]
                if queueIndex >= first && queueIndex < trackCount {
                    result.insert(queueIndex)
                }
            }
        } else {
            let range = upcomingRange(after: current, trackCount: trackCount)
            guard !range.isEmpty else { return IndexSet() }
            let base = range.lowerBound
            for offset in offsets {
                guard offset >= 0, offset < range.count else { continue }
                result.insert(base + offset)
            }
        }
        return result
    }

    /// Maps a SwiftUI `.onMove` destination offset in the unfiltered Up Next section to a queue destination index.
    static func moveDestination(forOffset destination: Int, after current: Int, trackCount: Int) -> Int {
        guard trackCount > 0 else { return 0 }
        let base = upcomingRange(after: current, trackCount: trackCount).lowerBound
        let remaining = trackCount - base
        let clampedOffset = min(remaining, max(0, destination))
        return base + clampedOffset
    }

    static func trackIDs(in tracks: [Track]) -> [UUID] {
        var result: [UUID] = []
        result.reserveCapacity(tracks.count)
        for index in tracks.indices {
            if (index & 4095) == 0, Task.isCancelled { return [] }
            result.append(tracks[index].id)
        }
        return result
    }

    /// How well each song follows the one before it. Songs without a known key and tempo have no mark.
    static func transitions(
        in tracks: [Track], analyses: [UUID: TrackHarmonicAnalysis], energies: [UUID: Double]
    ) -> [Int: HarmonicTransition] {
        var result: [Int: HarmonicTransition] = [:]
        var previous: HarmonicTrackProfile?
        for (index, track) in tracks.enumerated() {
            if Task.isCancelled { return [:] }
            let current = HarmonicTrackProfile(track: track, analysis: analyses[track.id], energy: energies[track.id] ?? 0.5)
            if let previous {
                let knowsKeys = previous.key != nil && current.key != nil
                let knowsTempos = previous.bpm != nil && current.bpm != nil
                if knowsKeys || knowsTempos {
                    result[index] = HarmonicFlowPlanner.transition(from: previous, to: current)
                }
            }
            previous = current
        }
        return result
    }
}

private struct QueueTimeRemaining: View {
    @ObservedObject var clock: MobilePlaybackClock
    let fallbackCurrentTrackDuration: Double
    let upcomingDuration: Double

    var body: some View {
        let currentTrackTotal = clock.duration > 0 ? clock.duration : fallbackCurrentTrackDuration
        let currentRemaining = max(0, currentTrackTotal - clock.currentTime)
        let seconds = max(0, currentRemaining + upcomingDuration)
        Text("\(Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))) remaining")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .textCase(nil)
    }
}

private struct SavedQueuePreview: View {
    @ObservedObject var controller: MobilePlaybackController
    let queue: SavedQueue
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track]?

    var body: some View {
        NavigationStack {
            Group {
                if let tracks {
                    if tracks.isEmpty {
                        ContentUnavailableView("No Available Songs", systemImage: "music.note")
                    } else {
                        MobileList {
                            ForEach(tracks.indices, id: \.self) { index in
                                let track = tracks[index]
                                HStack {
                                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                                    VStack(alignment: .leading) {
                                        Text(track.displayTitle)
                                        Text(track.artistDisplay).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .mobileGroupedListSurface()
                    }
                } else {
                    ProgressView("Loading songs")
                }
            }
            .navigationTitle(queue.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: queue.id) {
                tracks = await controller.previewTracks(forSavedQueue: queue.id, limit: queue.trackIDs.count)
            }
        }
    }
}

/// "Play Next" for a song that is already in the queue: it moves right behind the song that plays.
enum QueuePlayNext {
    /// Not for the song that plays and not for the one that follows anyway.
    static func isOffered(for index: Int, current: Int) -> Bool {
        index != current && index != current + 1
    }

    static func destination(current: Int) -> Int { current + 1 }
}
