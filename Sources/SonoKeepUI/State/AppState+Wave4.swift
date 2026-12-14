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
        playbackEngine.convolutionEngine.updateSettings(conv)
        if let path = conv.impulseFilePath,
           !path.isEmpty,
           playbackEngine.convolutionEngine.currentLoadedInfo?.filePath != path,
           FileManager.default.fileExists(atPath: path) {
            _ = try? playbackEngine.convolutionEngine.loadImpulseFile(at: URL(fileURLWithPath: path))
        }
        playbackEngine.stereoMatrixDSP.configure(preferences.stereoMatrixSettings)
        if preferences.transitionIntelligence.sweetFadesEnabled {
            playbackEngine.skipCrossfadeOnConsecutiveAlbumTracks = preferences.transitionIntelligence.preserveGaplessAlbums
        }
        playbackEngine.refreshSignalPathForDSPLab()
    }

    func updateConvolutionSettings(_ settings: ConvolutionSettings) {
        preferences.convolutionSettings = settings
        playbackEngine.convolutionEngine.updateSettings(settings)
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
        showToast("Convolution IR Loaded", detail: info.displayName)
        return info
    }

    func clearConvolutionImpulse() {
        playbackEngine.convolutionEngine.clearImpulse()
        preferences.convolutionSettings = ConvolutionSettings()
        playbackEngine.refreshSignalPathForDSPLab()
        savePreferences()
        showToast("Convolution IR Cleared")
    }

    func presentConvolutionImpulsePicker() {
        let panel = NSOpenPanel()
        panel.title = "Choose Impulse Response File"
        panel.message = "Select a mono or stereo WAV, AIFF, or CAF impulse response (REW, AutoEQ Convolution, or room correction)."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.wav, .aiff, .audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try loadConvolutionImpulse(from: url)
        } catch {
            showToast("Convolution IR Error", detail: error.localizedDescription, isError: true)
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
        showToast("Stereo Matrix Reset", detail: "Restored neutral headroom and balance")
    }

    func updateTransitionIntelligence(_ settings: TransitionIntelligenceSettings) {
        preferences.transitionIntelligence = settings
        if settings.sweetFadesEnabled {
            playbackEngine.skipCrossfadeOnConsecutiveAlbumTracks = settings.preserveGaplessAlbums
        }
        savePreferences()
    }

    /// Computes a loudness-aware Sweet Fade plan between two tracks off the main thread.
    func computeSweetFadePlan(from: Track, to: Track) async -> SweetFadePlan {
        let settings = preferences.transitionIntelligence
        guard settings.sweetFadesEnabled else {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: "Sweet Fades disabled")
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
        panel.title = "Export EqualizerAPO Parametric EQ"
        panel.nameFieldStringValue = "\(activeEQPreset.name) ParametricEQ.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = exportActiveEQAsEqualizerAPOText()
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            showToast("Exported EqualizerAPO", detail: url.lastPathComponent)
        } catch {
            showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }
}
