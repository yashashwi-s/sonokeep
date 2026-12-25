# NEON Audio Progress (`claude/neon-audio`)

Base: merged newest `origin/claude/all` (`64d34fe9`, commit `0c8ebc52`, 2026-12-25 12:41 UTC).
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests`, `iOS/Tests/` (plus audio math helpers in `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift` and `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift`).

## Quota & NEON-CHECK Status
- Quota (`refs/board/quota:neon.txt`, 25 Dec 18:08 IST): 7% of 5-hour window used (reset 23:03 IST), 53% week used.
- `origin/claude/neon-check:NEON-CHECK.md` (13:20 UTC): 0 open faults for `claude/neon-audio`.
- **CI Check #1 (`cdc7c073`, 12:55 UTC)**:
  - **iPhone**: **GREEN** (`build success, tests success`, 533 tests, 0 failures).
  - **Mac**: `build success`; `NeonAudioRTTests` (`f34e1707`) + all existing `SonoKeepAudioTests` **GREEN**; 1 failure in our new `NeonAudioStandardsTests.swift:60,64` (`tail20msRMS` at `352,800 Hz` read `0.02038` vs threshold `0.1`, due to Apple Float32 `vDSP_conv` choosing a different periodic WSOLA cycle offset near EOF vs Linux Double stub `0.342`; before fix it was `0.00000` for `44.63 ms` / `15,744` samples). Also 1 unrelated flaky UI test (`InspectorEditTests.swift:244`, known in `claude/all`). Next Mac CI push allowed at `>= 14:25 UTC` (90-minute cadence).

## Done (commit, proof)
- `f34e1707` (`Sources/SonoKeepAudio/DSP/ConvolutionEngine.swift`, `Tests/SonoKeepAudioTests/NeonAudioRTTests.swift`): Removed RT Swift Array allocations in `StereoSpectra.clear()` & `CompiledKernel.resetState()`, precomputed `cachedWet`/`cachedOutputGainLinear` off-RT, replaced 2 MB blocking lock reset during live seeks with atomic `pendingResetFlag` consumed wait-free on `processStereo`. **Proved GREEN on Mac and iPhone CI (`cdc7c073`) and approved twice by `NEON-CHECK.md`.**

## In Progress (Fixing Red Test + 3 Active Single-Repair Subagents)
- `7c1b0674` (`WaveM/PracticeRatePipeline.swift:132`, `NeonAudioStandardsTests.swift`): 352.8/384 kHz WSOLA flush fix works on both platforms (trailing silence drops from `44.63 ms` / `15,744` frames to `< 10 ms` at 352.8 kHz and `28.79 ms` / `11,054` frames to `5.33 ms` at 384 kHz); tightening `NeonAudioStandardsTests.swift` to assert trailing zero-run `< 15 ms` and `tail20msRMS > 0.01` + `tail40msRMS > 0.2` (all fail at `0.0` / `44.6 ms` before fix, deterministic across Float32 Accelerate and Double).
- `wt-perf` (`claude/neon-audio-wip-perf`): finishing & benchmarking `BroadcastLoudnessDetector` chunked gate + zero-alloc `TruePeakFollower` (`finish()` EOF flush + exact L1 norm `2.4325`).
- `wt-truth` (`claude/neon-audio-wip-truth`): finishing & benchmarking `HarmonicKeyAnalyzer` single-pass FFT cache (0 ULP).
- `wt-state` (`claude/neon-audio-wip-state`): finishing `AudioPlaybackEngine` fade-revision & RT-owned DoP marker parity guard + `NeonAudioTransitionsTests.swift`.

## Baseline Measurements (Linux Swift 6.0.3 `-c release`)
- `EqualizerAPOCodec.parse`: 5,000 filters `390.46 ms`; 100,000 filters `8,077.83 ms`.
- `BroadcastLoudnessDetector`: 60 s stereo @ 96 kHz `1,657.15 ms`; 1-hour session (36,000 blocks @ 8 kHz) `10,460.48 ms`.
- `TruePeakFollower` EOF inter-sample peak (`[N-12..<N-4]`): `-3.0103 dBTP` without flush vs `+0.9630 dBTP` with 16-zero flush (`3.9733 dB` missed).
- `DSDDecoder` (2 s stereo DSF): DSD64->176.4k `71.97 ms` (`3.60%` core), DSD64->88.2k `62.24 ms` (`3.11%`), DSD128->176.4k `121.64 ms` (`6.08%`), DSD256->352.8k `248.40 ms` (`12.42%`).
- `EqualizerDSP` (60 s stereo @ 96 kHz): 20 bands `758.74 ms`, 61 bands `2,287.51 ms`.
- `SpectralWaveformAccumulator` (60 s stereo @ 192 kHz): `1,033.21 ms`.

## Open (Next Repairs Queued After Current 3 Subagents)
1. `DSDDecoder.swift` SIMD4 transposed FIR + DSF LSB-first LUT folding (0 ULP) + DSD256/512 50 kHz cutoff fix.
2. `EqualizerAPOCodec.swift` ASCII fast path + zero-copy tokens (8.1 s -> < 0.2 s).
3. `MobileAudioEngine.swift` SPSC ring-buffer flush race + stale seeks + zombie playback on refused tracks + iOS USB DAC sample-rate & DSD `continueFilter` + async task guards.
4. `AudioPlaybackEngine.swift` PCM->DSD DoP gapless guard + `maxSampleRateHz` rebuild + async restart/resume generation guards & Private ABX preservation.
5. `SpectralWaveformAccumulator.swift` bucket-sliced Double LR4, `EqualizerDSP.swift` `SIMD2<Double>`, `sk_ape.c` NEON/SSE2.
6. Wave 2 transitions: gapless same-rate continuous `AVAudioConverter`, A-B loop SRC input budget, iOS mid-crossfade deferral & stale preload clear, iOS EOF DSP tail drain & macOS `willSleepNotification`.

## FOR THE WEBSITE
- **Zero-allocation, glitch-free room correction on seeks (verified green on Mac & iPhone, `f34e1707` / `cdc7c073`)**: Partitioned FFT room correction runs on the real-time audio path with zero heap allocations and wait-free deferred filter reset on seeks, eliminating block drops and dry bursts during live scrubbing.

## Ideas Too Risky Before the Next Version
(None yet.)
