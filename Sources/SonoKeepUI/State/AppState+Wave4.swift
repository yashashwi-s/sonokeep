import AppKit
import Foundation
import SonoKeepAudio
import SonoKeepCore
import UniformTypeIdentifiers

// MARK: - Wave 4: Audiophile DSP Lab (Convolution, Stereo Matrix, Sweet Fades & EqualizerAPO Export)

public extension AppState {

    /// Applies persisted Wave 4 DSP Lab settings (Convolution IR, Stereo Matrix, Transition Intelligence)
    /// into the live `AudioPlaybackEngine`.
    func applyWave4DSPPreferences() {
        let conv = preferences.convolutionSettings
        let isNewImpulse = playbackEngine.convolutionEngine.currentSettings.impulseFilePath != conv.impulseFilePath
        playbackEngine.convolutionEngine.updateSettings(conv)
        if !loadSavedImpulseIfNeeded(conv), conv.isEnabled, isNewImpulse {
            showToast(
                String(localized: "Convolution Is Off"),
                detail: String(localized: "Can't open \(conv.effectiveDisplayName). Load it again in DSP Lab."),
                isError: true
            )
        }
        playbackEngine.stereoMatrixDSP.configure(preferences.stereoMatrixSettings)
        playbackEngine.transitionIntelligence = preferences.transitionIntelligence
        playbackEngine.refreshSignalPathForDSPLab()
    }

    /// Loads the saved impulse file if it isn't loaded yet. Returns false when it can't be opened.
    private func loadSavedImpulseIfNeeded(_ conv: ConvolutionSettings) -> Bool {
        guard let path = conv.impulseFilePath, !path.isEmpty,
              playbackEngine.convolutionEngine.currentLoadedInfo?.filePath != path else { return true }
        return (try? playbackEngine.convolutionEngine.loadImpulseFile(at: URL(fileURLWithPath: path))) != nil
    }

    func updateConvolutionSettings(_ settings: ConvolutionSettings) {
        preferences.convolutionSettings = settings
        playbackEngine.convolutionEngine.updateSettings(settings)
        if settings.isEnabled, !loadSavedImpulseIfNeeded(settings) {
            showToast(
                String(localized: "Convolution Is Off"),
                detail: String(localized: "Can't open \(settings.effectiveDisplayName). Load it again in DSP Lab."),
                isError: true
            )
        }
        playbackEngine.refreshSignalPathForDSPLab()
        savePreferences()
    }

    @discardableResult
    func loadConvolutionImpulse(from url: URL) throws -> LoadedImpulseInfo {
        let info = try playbackEngine.convolutionEngine.loadImpulseFile(at: url)
        var updated = preferences.convolutionSettings
        updated.impulseFilePath = info.filePath
        updated.impulseDisplayName = info.displayName
        updated.sourceSampleRateHz = Int(info.originalSampleRate.rounded())
        updated.sourceChannelCount = info.channelCount
        updated.sourceFrameCount = info.frameCount
        updated.isEnabled = true
        preferences.convolutionSettings = updated
        playbackEngine.convolutionEngine.updateSettings(updated)
        playbackEngine.refreshSignalPathForDSPLab()
        savePreferences()
        showToast(String(localized: "Convolution IR Loaded"), detail: info.displayName)
        return info
    }

    func clearConvolutionImpulse() {
        playbackEngine.convolutionEngine.clearImpulse()
        preferences.convolutionSettings = ConvolutionSettings()
        playbackEngine.refreshSignalPathForDSPLab()
        savePreferences()
        showToast(String(localized: "Convolution IR Cleared"))
    }

    func presentConvolutionImpulsePicker() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Impulse Response File")
        panel.message = String(localized: "Select a mono or stereo WAV, AIFF, or CAF impulse response (REW, AutoEQ Convolution, or room correction).")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.wav, .aiff, .audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try loadConvolutionImpulse(from: url)
        } catch {
            showToast(String(localized: "Convolution IR Error"), detail: error.plainText, isError: true)
        }
    }

    func updateStereoMatrixSettings(_ settings: StereoMatrixSettings) {
        preferences.stereoMatrixSettings = settings
        playbackEngine.stereoMatrixDSP.configure(settings)
        playbackEngine.refreshSignalPathForDSPLab()
        savePreferences()
    }

    func resetStereoMatrix() {
        updateStereoMatrixSettings(StereoMatrixSettings())
        showToast(String(localized: "Stereo Matrix Reset"), detail: String(localized: "Restored neutral headroom and balance"))
    }

    func updateTransitionIntelligence(_ settings: TransitionIntelligenceSettings) {
        preferences.transitionIntelligence = settings
        playbackEngine.transitionIntelligence = settings
        savePreferences()
    }

    /// Persists live Equalizer changes made from DSP Lab (or any EQ surface) into the active/custom preset
    /// so switching tabs or relaunching never loses parametric bands.
    func persistLiveEqualizerSettings(enableEQ: Bool = false) {
        if let primary = primaryState {
            primary.persistLiveEqualizerSettings(enableEQ: enableEQ)
            return
        }
        let eq = playbackEngine.equalizer
        guard !isABXBlindSessionActive && !playbackEngine.protectedOutputDSPStatus.isBypassed else { return }
        if enableEQ {
            preferences.autoEQRouting.masterRoutingDisabled = false
            preferences.eqEnabled = true
            preferences.autoEQRouting.manualFallbackEQEnabled = true
            eq.isEnabled = true
        }
        let gains = eq.graphicGainsDb.count == 10 ? eq.graphicGainsDb : Array(repeating: 0.0, count: 10)
        commitRoutedEQEdit(
            preampDb: eq.preampDb,
            graphicGainsDb: gains,
            parametricBands: eq.parametricBands,
            undoManager: undoManagerInFront,
            actionName: String(localized: "Edit Equalizer")
        )
    }

    // MARK: - Wave 5 (H1): Isolated Double-Blind ABX Auditioning

    /// True while an ABX blind test runs. Edition Compare uses the same private playback but isn't blind.
    var isBlindTestRunning: Bool {
        let root = primaryState ?? self
        return root.isABXBlindSessionActive && !root.editionCompareState.isAuditioning
    }

    /// Stops an action that would cut a blind test short, and says why.
    internal func blockedByBlindTest() -> Bool {
        guard isBlindTestRunning else { return false }
        showToast(String(localized: "Blind Test Running"), detail: String(localized: "Finish the ABX test first."))
        return true
    }

    func startABXBlindSession() {
        if let primary = primaryState {
            primary.startABXBlindSession()
            return
        }
        endNeedleDropForChoice()
        if internetRadioPlayer.activeStation != nil {
            internetRadioPlayer.stop()
        }
        stopEarMatchProbe()
        playbackEngine.benchProbe.stopListening()
        if playbackStatus == .playing {
            playbackEngine.pause()
        }
        isABXBlindSessionActive = true
    }

    func endABXBlindSession() {
        if let primary = primaryState {
            primary.endABXBlindSession()
            return
        }
        let wasActive = isABXBlindSessionActive
        isABXBlindSessionActive = false
        if playbackEngine.isPrivateABXAuditionActive {
            playbackEngine.stop()
        } else {
            playbackEngine.setABXGainTrimDb(0.0)
        }
        if wasActive {
            playbackProgress.currentTimeSeconds = playbackEngine.currentTimeSeconds
            playbackProgress.durationSeconds = playbackEngine.durationSeconds
            updateExternalNowPlaying()
        }
    }

    func auditionABXTrack(_ track: Track, startAt seconds: Double = 0.0, gainTrimDb: Double = 0.0) async {
        if let primary = primaryState {
            await primary.auditionABXTrack(track, startAt: seconds, gainTrimDb: gainTrimDb)
            return
        }
        endNeedleDropForChoice()
        // The engine gives up the song it has. A long recording goes on from its place afterwards, as after Stop.
        if !playbackEngine.isPrivateABXAuditionActive, let currentTrack { saveListeningState(of: currentTrack) }
        if internetRadioPlayer.activeStation != nil {
            internetRadioPlayer.stop()
        }
        isABXBlindSessionActive = true
        do {
            try await playbackEngine.playABXAudition(track: track, startAt: seconds, gainTrimDb: gainTrimDb)
        } catch {
            showToast(String(localized: "ABX Playback Failed"), detail: error.plainText, isError: true)
        }
    }

    /// Computes a loudness-aware Sweet Fade plan between two tracks off the main thread.
    func computeSweetFadePlan(from: Track, to: Track) async -> SweetFadePlan {
        let settings = preferences.transitionIntelligence
        guard settings.sweetFadesEnabled else {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: String(localized: "Sweet Fades disabled"))
        }
        let fromURL = URL(fileURLWithPath: from.filePath)
        let toURL = URL(fileURLWithPath: to.filePath)
        let threshold = settings.silenceThresholdDb
        return await Task.detached(priority: .utility) {
            let fromEnv = try? TransitionIntelligence.analyzeEnvelope(at: fromURL, silenceThresholdDb: threshold)
            let toEnv = try? TransitionIntelligence.analyzeEnvelope(at: toURL, silenceThresholdDb: threshold)
            return TransitionIntelligence.planTransition(
                fromTrack: from,
                toTrack: to,
                fromEnvelope: fromEnv,
                toEnvelope: toEnv,
                settings: settings
            )
        }.value
    }

    /// Exports the active EQ curve (preamp + graphic + parametric bands) in EqualizerAPO `ParametricEQ.txt` format.
    func exportActiveEQAsEqualizerAPOText() -> String {
        EqualizerAPOExporter.exportText(
            name: activeEQPreset.name,
            preampDb: playbackEngine.equalizer.preampDb,
            graphicGainsDb: playbackEngine.equalizer.graphicGainsDb,
            parametricBands: playbackEngine.equalizer.parametricBands
        )
    }

    func presentExportEqualizerAPOPanel() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export EqualizerAPO Parametric EQ")
        panel.nameFieldStringValue = "\(activeEQPreset.name) ParametricEQ.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = exportActiveEQAsEqualizerAPOText()
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            let note = playbackEngine.equalizer.isHeadphoneCorrectionActive
                ? String(localized: "The headphone correction is not included.") : url.lastPathComponent
            showToast(String(localized: "Exported EqualizerAPO"), detail: note)
        } catch {
            showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
        }
    }
}
