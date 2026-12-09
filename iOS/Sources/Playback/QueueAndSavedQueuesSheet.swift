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

    @State private var selectedTab: Tab = .upNext
    @State private var isShowingSaveAlert = false
    @State private var newQueueName = ""
    @State private var renamingQueue: SavedQueue?
    @State private var renameQueueName = ""
    @State private var deletingQueue: SavedQueue?

    public init(controller: MobilePlaybackController, initialTab: Tab = .upNext) {
        self.controller = controller
        self._selectedTab = State(initialValue: initialTab)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Queue View", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if selectedTab == .upNext {
                    upNextList
                } else {
                    savedQueuesList
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedTab == .upNext && !controller.queue.isEmpty {
                        EditButton()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !controller.queue.isEmpty {
                        Button {
                            newQueueName = defaultNewQueueName()
                            isShowingSaveAlert = true
                        } label: {
                            Image(systemName: "plus.rectangle.on.folder")
                        }
                        .accessibilityLabel("Save current queue")
                    }
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .alert("Save Queue", isPresented: $isShowingSaveAlert) {
                TextField("Queue name", text: $newQueueName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let name = newQueueName
                    Task {
                        await controller.saveCurrentQueue(named: name)
                    }
                }
            } message: {
                Text("Saves the current tracks, position, and playback time so you can return later.")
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
            }
            .confirmationDialog(
                "Delete Saved Queue",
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
            .task {
                await controller.refreshSavedQueues()
            }
        }
        .presentationBackground(.regularMaterial)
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
                let historyCount = currentIdx
                let activeAndUpcoming = Array(controller.queue[currentIdx..<controller.queue.count])

                ScrollViewReader { scrollProxy in
                    List {
                        if historyCount > 0 {
                            Section("Before This Song") {
                                ForEach(0..<historyCount, id: \.self) { index in
                                    upNextRow(index: index, track: controller.queue[index], isHistory: true)
                                        .id("queue-row-\(index)")
                                }
                                .onDelete { offsets in
                                    controller.removeQueueItem(at: offsets)
                                }
                            }
                        }

                        Section {
                            ForEach(Array(activeAndUpcoming.enumerated()), id: \.offset) { relIdx, track in
                                let absoluteIndex = currentIdx + relIdx
                                upNextRow(index: absoluteIndex, track: track, isHistory: false)
                                    .id(absoluteIndex == currentIdx ? "current-queue-row" : "queue-row-\(absoluteIndex)")
                            }
                            .onMove { source, destination in
                                let shiftedSource = IndexSet(source.map { $0 + currentIdx })
                                controller.moveQueueItem(from: shiftedSource, to: destination + currentIdx)
                            }
                            .onDelete { offsets in
                                let shifted = IndexSet(offsets.map { $0 + currentIdx })
                                controller.removeQueueItem(at: shifted)
                            }
                        } header: {
                            HStack {
                                Text("Up Next (\(activeAndUpcoming.count) \(activeAndUpcoming.count == 1 ? "track" : "tracks"))")
                                Spacer()
                                Button("Clear") {
                                    controller.clearQueue()
                                }
                                .font(.caption)
                            }
                        } footer: {
                            Text("Tracks play in this exact order. SonoKeep never inserts unrequested songs.")
                        }
                    }
                    .listStyle(.insetGrouped)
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

    private func upNextRow(index: Int, track: Track, isHistory: Bool = false) -> some View {
        let isCurrent = (index == controller.currentQueueIndex)
        let titleColor: Color = isCurrent ? .accentColor : (isHistory ? .secondary : .primary)
        return Button {
            Task {
                await controller.playQueueIndex(index)
            }
        } label: {
            HStack(spacing: 12) {
                if isCurrent {
                    Image(systemName: controller.isPlaying ? "waveform" : "speaker.wave.2.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                } else {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                    Text(trackSubtitle(track))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(formatDuration(track.effectiveDurationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(track.displayTitle) by \(track.artistDisplay)")
        .accessibilityValue(isCurrent ? (controller.isPlaying ? "Playing" : "Current track") : "Position \(index + 1)")
    }

    private var savedQueuesList: some View {
        List {
            if controller.savedQueues.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No Saved Queues", systemImage: "list.bullet.rectangle")
                    } description: {
                        Text("Save your current queue from the toolbar to switch between multiple listening sessions without losing your place.")
                    }
                }
            } else {
                Section("Saved Sessions") {
                    ForEach(controller.savedQueues) { saved in
                        let isActive = (controller.activeSavedQueueID == saved.id)
                        Button {
                            Task {
                                await controller.switchToSavedQueue(saved.id)
                                selectedTab = .upNext
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(saved.name)
                                            .font(.body.weight(isActive ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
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
                            .tint(.blue)
                        }
                        .contextMenu {
                            Button {
                                Task {
                                    await controller.switchToSavedQueue(saved.id)
                                    selectedTab = .upNext
                                }
                            } label: {
                                Label("Switch to Queue", systemImage: "play")
                            }
                            Button {
                                renamingQueue = saved
                                renameQueueName = saved.name
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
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
    }

    private func defaultNewQueueName() -> String {
        if let album = controller.currentTrack?.album, !album.isEmpty {
            return album
        }
        return "Queue \(controller.savedQueues.count + 1)"
    }

    private func trackSubtitle(_ track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }

    private func savedQueueSummary(_ saved: SavedQueue) -> String {
        let countLabel = "\(saved.trackIDs.count) \(saved.trackIDs.count == 1 ? "track" : "tracks")"
        guard !saved.trackIDs.isEmpty else { return countLabel }
        let trackNum = min(saved.trackIDs.count, max(1, saved.currentIndex + 1))
        let pos = formatDuration(saved.currentPositionSeconds)
        return "\(countLabel) · Track \(trackNum) at \(pos)"
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
