# NEON Audio Progress (`claude/neon-audio`)

Base: merged newest `origin/claude/all` (`64d34fe9`, commit `0c8ebc52`, 2026-12-25 12:41 UTC).
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests`, `iOS/Tests/` (plus audio math helpers in `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift` and `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift`).

## Quota & NEON-CHECK Status
- Quota (`refs/board/quota:neon.txt`, 25 Dec 18:08 IST): 7% of 5-hour window used (reset 23:03 IST), 53% week used.
- `origin/claude/neon-check:NEON-CHECK.md` (12:11 UTC): 0 open faults for `claude/neon-audio`. Both `f34e1707` (`wip-rt`) and `7c1b0674` (`wip-truth`) read twice and approved.

## Handed In — Waiting for Mac & iPhone CI Check
- `f34e1707` (`Sources/SonoKeepAudio/DSP/ConvolutionEngine.swift`, `Tests/SonoKeepAudioTests/NeonAudioRTTests.swift`): Removed RT Swift Array allocations in `StereoSpectra.clear()` & `CompiledKernel.resetState()`, precomputed `cachedWet`/`cachedOutputGainLinear` off-RT, replaced 2 MB blocking lock reset during live seeks with atomic `pendingResetFlag` consumed wait-free on `processStereo`. Verified syntax + `NEON-CHECK.md` read twice; now on Mac & iPhone CI.
- `7c1b0674` (`Sources/SonoKeepAudio/WaveM/PracticeRatePipeline.swift:132`, `Tests/SonoKeepAudioTests/NeonAudioStandardsTests.swift`): Scaled WSOLA EOF flush padding up to `8 * 4096` to match `PlaybackSpeedDSP.geometryScale` at 352.8/384 kHz. Proof in Linux Swift 6 `-c release` Audio Lab (`rate=0.75`, 1 s 440 Hz sine): trailing zeros dropped from `15,744` (`44.63 ms`) to `864` (`2.45 ms`) at 352.8 kHz and from `11,054` (`28.79 ms`) to `2,048` (`5.33 ms`) at 384 kHz. Approved by `NEON-CHECK.md`; now on Mac & iPhone CI.

## Baseline Measurements (Linux Swift 6.0.3 `-c release`)
- `EqualizerAPOCodec.parse`: 5,000 filters `390.46 ms`; 100,000 filters `8,077.83 ms`.
- `BroadcastLoudnessDetector`: 60 s stereo @ 96 kHz `1,657.15 ms`; 1-hour session (36,000 blocks @ 8 kHz) `10,460.48 ms`.
- `TruePeakFollower` EOF inter-sample peak (`[N-12..<N-4]`): `-3.0103 dBTP` without flush vs `+0.9630 dBTP` with 16-zero flush (`3.9733 dB` missed).
- `DSDDecoder` (2 s stereo DSF): DSD64->176.4k `71.97 ms` (`3.60%` core), DSD64->88.2k `62.24 ms` (`3.11%`), DSD128->176.4k `121.64 ms` (`6.08%`), DSD256->352.8k `248.40 ms` (`12.42%`).
- `EqualizerDSP` (60 s stereo @ 96 kHz): 20 bands `758.74 ms`, 61 bands `2,287.51 ms`.
- `SpectralWaveformAccumulator` (60 s stereo @ 192 kHz): `1,033.21 ms`.

## Open (Next Repairs — Finishing In-Progress Worktrees First)
1. `wt-perf` (`claude/neon-audio-wip-perf`): finish, verify in Swift 6 Audio Lab, and push `BroadcastLoudnessDetector` chunked gate + zero-alloc `TruePeakFollower` (`finish()` EOF flush + exact L1 norm `2.4325`), then `DSDDecoder` SIMD4 + DSF LUT folding, then `EqualizerAPOCodec` ASCII/zero-copy parser.
2. `wt-truth` (`claude/neon-audio-wip-truth`): finish, verify, and push `HarmonicKeyAnalyzer` single-pass FFT cache (0 ULP), then `SpectralWaveformAccumulator` bucket-sliced Double LR4.
3. `wt-state` (`claude/neon-audio-wip-state`): finish, verify, and push `AudioPlaybackEngine` fade-revision & DoP parity guard, then `MobileAudioEngine` SPSC flush/stale-seek/zombie-play fix, then USB DAC/DoP/DSD continuity & async task generation guards.
4. Wave 2 queued: gapless same-rate continuous `AVAudioConverter`, A-B loop SRC input budget, iOS mid-crossfade deferral & stale preload clear, iOS EOF DSP tail drain & macOS `willSleepNotification`, DSD256/512 50 kHz cutoff, `EqualizerDSP` `SIMD2<Double>`, `sk_ape.c` NEON/SSE2.

## FOR THE WEBSITE
(Verified visitor-facing facts with reproducible before/after proof will be added here once after-measurements and Mac/iPhone checks are green.)

## Ideas Too Risky Before the Next Version
(None yet.)
