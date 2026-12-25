import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Decoding a whole library takes hours. The check goes on while other pages are open, and Stop keeps what it has found.
@MainActor
final class AudioIntegrityRun: ObservableObject {
    static let shared = AudioIntegrityRun()

    @Published private(set) var isRunning = false
    @Published private var report: AudioIntegrityBatchReport?
    private var library = ""
    private(set) var work: WorkCounter?
    private weak var running: RunningWork?

    /// Only for the library it was made in.
    func report(for state: AppState) -> AudioIntegrityBatchReport? {
        library == state.openLibraryKey ? report : nil
    }

    func start(_ tracks: [Track], in state: AppState) {
        guard !isRunning, !tracks.isEmpty else { return }
        isRunning = true
        report = nil
        library = state.openLibraryKey
        let running = state.musicRoot.runningWork
        let work = running.begin(String(localized: "Batch Audio Integrity Verifier"), total: tracks.count)
        self.running = running
        self.work = work
        let check = Task.detached(priority: .utility) {
            await AudioIntegrityVerifier.verifyBatch(tracks: tracks) { done, _ in work.set(done: done) }
        }
        running.whenStopped(work) { check.cancel() }
        Task {
            let found = await check.value
            running.end(work)
            self.work = nil
            isRunning = false
            report = found.results.isEmpty ? nil : found
            guard library == state.openLibraryKey else { return }
            let numbers = "\(String(localized: "Verified")): \(found.verifiedCount) · \(String(localized: "Corrupt")): \(found.corruptCount)"
            if found.results.count < tracks.count {
                state.showToast(String(localized: "Stopped"), detail: numbers)
            } else if state.destination != .libraryHealth {
                state.showToast(String(localized: "Batch Audio Integrity Verifier"), detail: numbers)
            }
        }
    }

    func stop() {
        guard let work else { return }
        running?.stop(work.id)
    }
}
