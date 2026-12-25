# NEON Audio Progress (`claude/neon-audio`)

Base: merged newest `origin/claude/all` (`52c66bb1`, commit `b8a099c3`, 2026-12-25 08:43 UTC).
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests`, `iOS/Tests/` (plus audio math helpers in `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift` and `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift`).

## Environment & Sync
- Six persistent sleep alarms (`1500`, `5400`, `9000`, `12600`, `16200`, `19800` s) kept running continuously.
- Checked `origin/claude/neon-check:NEON-CHECK.md` (09:38 UTC): 0 open faults for `claude/neon-audio`.
- Linux Swift 6 Audio Lab (`mirror.gcr.io/library/swift:6.0`, `-c release`) compiles and runs pure `SonoKeepCore` + `SonoKeepAudio` DSP/analysis/DSD/loudness modules directly alongside Python (`numpy 2.5.5`, `scipy 1.18.1`).

## Done (commit, proof)
- `b8a099c3`: Merged newest `origin/claude/all` (`52c66bb1`), keeping `claude/neon-audio` `BOARD.json`.

## Baseline Measurements & Pre-Fix Reproductions (Linux Swift 6.0.3 `-c release`, `HEAD = fe811dc0`)
- **`PracticeRatePipeline` EOF WSOLA truncation** (`WaveM/PracticeRatePipeline.swift:132`):
  - 1.0 s 440 Hz sine, `rate = 0.75`, `.lock` mode:
  - `192 kHz`: `1,024` trailing zero frames (`5.33 ms`)
  - `352.8 kHz`: `15,744` trailing zero frames (`44.63 ms` truncated to silence)
  - `384 kHz`: `11,054` trailing zero frames (`28.79 ms` truncated to silence)
- **`TruePeakFollower` EOF inter-sample peak** (`LoudnessMeasurement.swift:82-102`):
  - Fs/4 45° cosine placed at `[N-12..<N-4]`: without flush `-3.0103 dBTP` (missed by `3.9733 dB`); with 16-zero flush `+0.9630 dBTP`.
- **`EqualizerAPOCodec.parse`** (`WaveN/EqualizerAPOCodec.swift:80-168`):
  - 5,000 filters: median `390.46 ms`
  - 100,000 filters: median `8,077.83 ms`
- **`BroadcastLoudnessDetector`** (`Engine/BroadcastLoudnessDetector.swift:98-269,493-541`):
  - 60 s stereo @ 96 kHz: median `1,657.15 ms` (`I=-12.0614`, `LRA=0.0004`, `TP_L=-12.0407`)
  - 1-hour session (36,000 × 100 ms blocks @ 8 kHz isolating `ExactLoudnessGateBuffer`): median `10,460.48 ms` (`I=-11.1888`, `LRA=0.5598`)
- **`DSDDecoder` PCM decimation** (`DSP/DSDDecoder.swift:388-478`, 2 s stereo synthetic DSF):
  - DSD64 -> 176.4 kHz (f16, 384 taps): median `71.97 ms` (`3.60%` of 1 core, checksum `38540.533614`)
  - DSD64 -> 88.2 kHz (f32, 768 taps): median `62.24 ms` (`3.11%` of 1 core, checksum `19203.866234`)
  - DSD128 -> 176.4 kHz (f32, 768 taps): median `121.64 ms` (`6.08%` of 1 core, checksum `28599.337739`)
  - DSD256 -> 352.8 kHz (f32, 768 taps): median `248.40 ms` (`12.42%` of 1 core, checksum `31884.398569`)
- **`EqualizerDSP`** (`DSP/EqualizerDSP.swift:1560-1584`, 60 s stereo @ 96 kHz):
  - 20 bands: median `758.74 ms` (`1.26%` of 1 core)
  - 61 bands: median `2,287.51 ms` (`3.81%` of 1 core)
- **`SpectralWaveformAccumulator`** (`Engine/SpectralWaveformAccumulator.swift:115-176`, 60 s stereo @ 192 kHz):
  - median `1,033.21 ms`
- **Python Independent Standards Checks (`audio-lab/truth/verify_01..06`)**:
  - Passed: ITU-R BS.1770-4 K-weighting (`<= 0.04 dB`, 44.1-384 kHz), ReplayGain 2.0 (-18 LUFS), `TruePeakLookahead` steady-state limiting (`-0.294..-0.384 dBTP`), RBJ biquads (`<= 1.83e-8 dB`, Float64 20 Hz @ 384 kHz stable), `EQResponseSnapshot` (`0.00000 dB`), `NightContourDSP` ISO 226:2023, `CrossfeedDSP` libbs2b (`9.67e-15`), DoP 24-bit round-trip (0/16,777,216 mismatches), HAL Int24/Int32 round-trip (0 mismatches), partitioned convolution FFT (`2.22e-15`).
  - Confirmed numerical discrepancies: `PracticeRatePipeline.swift:132` (above); `TruePeakFollower` EOF no-flush (above); `DSDDecoder.swift:548` `fcNorm` floor `0.005` raises DSD256 cutoff to `56.45 kHz` (`-3.15 dB` @ 50 kHz) and DSD512 cutoff to `112.90 kHz` (`-0.01 dB` @ 50 kHz, `-3.15 dB` @ 100 kHz); `PracticeSinc` (`PracticeRatePipeline.swift:32-45`) `-2.96 dB` @ 20 kHz / `-57.86 dBFS` alias @ `2x, 44.1 kHz`.

## Open (Wave 1 Implementing on WIP Branches; Wave 2 Queued)
### Wave 1 — Implementing Now (All Skeptic-Confirmed)
- `claude/neon-audio-wip-rt`: `ConvolutionEngine.swift:131-133,212-225,513-518,708-738` (unroll RT array-literal allocations, precompute `powf` gain off-RT, atomic `pendingResetFlag` to eliminate 2 MB live-seek lock hold).
- `claude/neon-audio-wip-perf`:
  - `BroadcastLoudnessDetector.swift:98-269,493-541` + `LoudnessMeasurement.swift:76-102` (chunked sorted gate buffer, value-typed reusable scratch buffers, exact `maxPhaseL1Norm ~ 2.4325`, `TruePeakFollower.finish()`).
  - `DSDDecoder.swift:211-243,388-478,536-590` (8-frame `SIMD4<Float>` transposed FIR, DSF LSB-first LUT folding for `.pcmDecimated` only, DSF<->DFF `continueFilter` bit reversal).
  - `EqualizerAPOCodec.swift:47-51,80-168,283-437` (ASCII fast path, zero-copy Substring tokens, direct `Equatable` L/R comparison, single-side fast path).
- `claude/neon-audio-wip-truth`:
  - `PracticeRatePipeline.swift:132` (match `PlaybackSpeedDSP.geometryScale` up to `8 * 4096` padding at 352.8/384 kHz).
  - `HarmonicKeyAnalyzer.swift:359-531` (single-pass per-segment FFT spectrum cache, 0 ULP identical).
  - `SpectralWaveformAccumulator.swift:15-50,115-176` (bucket-sliced `Double` LR4 cascades).
- `claude/neon-audio-wip-state`:
  - `AudioPlaybackEngine.swift:1736,1985,2107-2426` (`fadeControlRevision` guard on split-lock writeback; RT-owned `dopOutputMarkerParity`).
  - `MobileAudioEngine.swift:2043-2062,2190-2234,2642-2826` (`isAudioEngineRunning` atomic for SPSC `ringBuffer.flush`, `decodeCancelGeneration` / `wantedSong` guards, stop prior track on refused/missing track).
  - `MobileAudioEngine.swift:711-731,2890-3000,4196-4300` & `AudioPlaybackEngine.swift:3636-3640,3729-3758,4238-4317,4387-4454` (USB DAC rate match + macOS PCM->DSD DoP gapless guard, iOS DSD `continueFilter`, generation-guarded async restart/resume/reset tasks, preserve macOS Private ABX on resume, `maxSampleRateHz`/`autoSampleRateSwitching` rebuild).

### Wave 2 — Queued After Wave 1 Mac + iPhone CI
- Continuous same-rate gapless `AVAudioConverter` + macOS L1419 drain guard (`AudioPlaybackEngine.swift`, `MobileAudioEngine.swift`).
- A-B loop `maxInputFrames` budget for sample-rate conversion (`AudioPlaybackEngine.swift:522-566,1157-1223`, `MobileAudioEngine.swift:399-465`).
- iOS mid-crossfade deferral (`deferredNext`) + stale async preload clear on Mac & iOS (`MobileAudioEngine.swift`, `AudioPlaybackEngine.swift`).
- iOS EOF DSP/convolution tail drain + `writeRest` loop + macOS `willSleepNotification` / wake verification.
- `DSDDecoder.swift:548` DSD256/DSD512 50 kHz low-pass cutoff fix (2-stage or longer FIR).
- `EqualizerDSP.swift` `SIMD2<Double>` fused stereo pass + `sk_ape.c` NEON NNFilter vectorization.

## FOR THE WEBSITE
(Verified visitor-facing facts with reproducible before/after proof will be added here once after-measurements and Mac/iPhone checks are green.)

## Ideas Too Risky Before the Next Version
(None yet.)
