# NEON Audio Progress (`claude/neon-audio`)

Base: `origin/claude/all` (`e6c4bb7f`, 2026-12-25 04:56 UTC).
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests`.

## Environment Notes
- Recurring trigger (`create_trigger`) failed on server (`unauthorized_client`, no offline grant). Running a persistent background 25-minute sleep alarm loop (`sleep 1500`) per owner instructions.
- `mirror.gcr.io/library/swift:6.0` pulled; `numpy 2.5.5` and `scipy 1.18.1` installed for independent reference verification.
- Release comments endpoint (`495869507`) currently returns 403/404 from this token; re-checked periodically alongside `origin/claude/neon-check:NEON-CHECK.md`.

## Done (commit, proof)
- Initial branch setup from `origin/claude/all` (`e6c4bb7f`), `BOARD.json` initialized (`by: "neon"`, `area: "sound"`).

## Open (file, line)
- Area 1 (Real-time audio thread): auditing `AudioPlaybackEngine.swift`, `AudioHALOutputStream.swift`, `MobileAudioEngine.swift`, `AudioTelemetryTap.swift`, `EqualizerDSP.swift`, `ConvolutionEngine.swift`, `TruePeakLookahead.swift`, `CrossfeedDSP.swift`, `PlaybackSpeedDSP.swift`, `NightContourDSP.swift`, `StereoMatrixDSP.swift`, `ReplayGainProcessor.swift`, `AudioUnitChainHost.swift`.
- Area 2 (DSP & analysis performance): benchmarking decoders (`DSDDecoder.swift`, `sk_ape.c`, `sk_vorbis.c`, `sk_wavpack.c`), DSP blocks, `BroadcastLoudnessDetector.swift`, `AudioMeterDetector.swift`, `SpectralWaveformAccumulator.swift`, `WaveformAnalyzer.swift`, `SonicAnalysisEngine.swift`, `HarmonicKeyAnalyzer.swift`, `MasteringDynamicsAnalyzer.swift`, `SpectralIntegrityAnalyzer.swift`.
- Area 3 (Numerical truth vs standards): building independent Python (`numpy`/`scipy`) references for EBU R128 / ITU-R BS.1770-4, ReplayGain, biquads (RBJ/APO), dither, true peak (4x FIR), DSD64/128/256 decimation, and resampling/conversion.
- Area 4 (Playback state machine & transitions): auditing gapless, crossfade, seeking, fast skipping, device/sample-rate changes, sleep/wake, end of queue on Mac (`AudioPlaybackEngine.swift`, `CoreAudioDeviceManager.swift`) and iOS (`MobileAudioEngine.swift`, `MobileGaplessRingBuffer.swift`).

## FOR THE WEBSITE
(Verified visitor-facing facts with reproducible proof will be added here as each item is proven.)

## Ideas Too Risky Before Launch
(None yet.)
