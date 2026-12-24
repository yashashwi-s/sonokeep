import SonoKeepCore
import SwiftUI

/// Moves and removals on the page of a playlist. Each one shows at once and they are saved one after the other,
/// so that a second change made while the first is being saved is neither refused nor lost.
@MainActor
final class PlaylistEditQueue: ObservableObject {
    enum Edit {
        case move(IndexSet, to: Int)
        case remove(IndexSet)
    }

    private struct Step {
        let edit: Edit
        let visibleSlots: [Int]
        let expected: [UUID]
    }

    /// The playlist with all changes, until the last of them is saved.
    @Published private(set) var trackIDs: [UUID]?
    @Published var failure: LibraryChange.Failure?
    private(set) var saving: Task<Void, Never>?
    private var waiting: [Step] = []

    /// Rows are counted without the songs that are not on this device. Those keep their places.
    nonisolated static func result(of edit: Edit, in trackIDs: [UUID], visibleSlots: [Int]) -> [UUID] {
        guard visibleSlots.allSatisfy(trackIDs.indices.contains) else { return trackIDs }
        var updated = trackIDs
        switch edit {
        case .move(let source, let destination):
            guard source.allSatisfy(visibleSlots.indices.contains),
                  (0...visibleSlots.count).contains(destination) else { return trackIDs }
            var visible = visibleSlots.map { trackIDs[$0] }
            visible.move(fromOffsets: source, toOffset: destination)
            for (index, slot) in visibleSlots.enumerated() { updated[slot] = visible[index] }
        case .remove(let rows):
            guard rows.allSatisfy(visibleSlots.indices.contains) else { return trackIDs }
            updated.remove(atOffsets: IndexSet(rows.map { visibleSlots[$0] }))
        }
        return updated
    }

    /// `base` is the playlist the person sees, including the changes that still wait here.
    func add(_ edit: Edit, visibleSlots: [Int], base: [UUID], playlistID: UUID, store: MobileLibraryStore) {
        let next = Self.result(of: edit, in: base, visibleSlots: visibleSlots)
        guard next != base else { return }
        trackIDs = next
        waiting.append(Step(edit: edit, visibleSlots: visibleSlots, expected: base))
        guard saving == nil else { return }
        // Leaving the app right after the change must not stop it half-way.
        let time = MobileBackgroundTime("Playlist change")
        saving = Task {
            while !waiting.isEmpty {
                let step = waiting.removeFirst()
                do {
                    try await save(step, playlistID: playlistID, store: store)
                } catch {
                    waiting.removeAll()
                    MobileHaptics.error()
                    failure = LibraryChange.Failure(title: failureTitle(of: step.edit), detail: error.plainText)
                }
            }
            trackIDs = nil
            saving = nil
            time.end()
        }
    }

    private func save(_ step: Step, playlistID: UUID, store: MobileLibraryStore) async throws {
        switch step.edit {
        case .move(let source, let destination):
            try await store.moveTracks(
                from: source, to: destination, inManualPlaylist: playlistID,
                expectedTrackIDs: step.expected, visibleSlots: step.visibleSlots
            )
        case .remove(let rows):
            try await store.removeTracks(
                at: rows, fromManualPlaylist: playlistID,
                expectedTrackIDs: step.expected, visibleSlots: step.visibleSlots
            )
        }
    }

    private func failureTitle(of edit: Edit) -> String {
        switch edit {
        case .move: String(localized: "Couldn't Reorder Songs")
        case .remove: String(localized: "Couldn't remove these songs")
        }
    }
}
