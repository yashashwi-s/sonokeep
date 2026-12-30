import Foundation
import SonoKeepAudio
import SonoKeepCore

/// One lease per primary transport. The queue and DSP graph are never replaced.
/// Only a lease which suspended this very track on this output may resume it.
@MainActor
final class PrivateListenCoordinator {
    private var token: UUID?
    private var owner: UUID?
    private var monitor: Task<Void, Never>?
    private var cleanup: ((Bool) -> Void)?
    var active: Bool { token != nil }

    func acquire(_ state: AppState, owner: UUID, onEnd: @escaping () -> Void = {}) async throws -> UUID {
        let engine = state.playbackEngine
        if engine.isProtectedOutputBypassingDSP { throw MusicWorkspaceError.protectedOutput }
        guard !state.isSwitchingLibrary,
              !engine.isPrivateABXAuditionActive, !state.isABXBlindSessionActive,
              !state.editionCompareState.isAuditioning, token == nil else {
            throw MusicWorkspaceError.busy
        }
        // Otherwise both would be heard.
        if state.internetRadioPlayer.activeStation != nil { state.internetRadioPlayer.stop() }
        let id = UUID()
        token = id
        self.owner = owner
        let uid = engine.activeOutputDevice?.uid
        let track = engine.currentTrack?.id
        let library = state.musicLibraryID
        let playing = engine.status == .playing
        let valid: @MainActor () -> Bool = { [weak state] in
            state?.musicLibraryID == library && state?.isSwitchingLibrary == false &&
            engine.activeOutputDevice?.uid == uid && engine.currentTrack?.id == track &&
            !engine.isPrivateABXAuditionActive && !engine.isProtectedOutputBypassingDSP &&
            engine.status != .playing && state?.internetRadioPlayer.isOn == false
        }
        cleanup = { resume in
            onEnd()
            engine.stopPreview()
            if playing && resume && valid() && engine.status == .paused { engine.resume() }
        }
        if playing { engine.pause() }
        do {
            if playing { try await Task.sleep(for: .milliseconds(engine.pauseFadeMilliseconds + 30)) }
            try Task.checkCancellation()
            guard token == id, valid() else { throw CancellationError() }
            monitor = Task { [weak self] in
                while !Task.isCancelled, self?.token == id {
                    if !valid() { self?.finish(id, resume: false); return }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
            return id
        } catch {
            finish(id)
            throw error
        }
    }

    func replay(state: AppState, owner: UUID, duration: Double,
                start: () async throws -> Void) async throws {
        stop(owner: owner)
        let id = try await acquire(state, owner: owner)
        do {
            try await start()
            try Task.checkCancellation()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                self?.finish(id)
            }
        } catch {
            finish(id)
            throw error
        }
    }

    func finish(_ id: UUID, resume: Bool = true) {
        guard token == id else { return }
        token = nil
        owner = nil
        monitor?.cancel()
        monitor = nil
        let action = cleanup
        cleanup = nil
        action?(resume)
    }

    func stop(owner: UUID? = nil, resume: Bool = true) {
        guard let token, owner == nil || owner == self.owner else { return }
        finish(token, resume: resume)
    }
}
