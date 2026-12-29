# NEON Audio Progress (`claude/neon-audio`)

Base: merged newest `origin/claude/all` (`4989b28e`, green on Mac and iPhone) on 2026-12-29 11:27 UTC.
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests`, `iOS/Tests/` (plus audio math helpers in `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift` and `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift`).

## Quota & NEON-CHECK Status
- Quota (`refs/board/quota:neon.txt`): last entry 26 Dec 09:37 IST (0% window, 68% prior week; new week started 29 Dec).
- `origin/claude/neon-check:NEON-CHECK.md` open faults addressed in this hand-in:
  - **#98 (`ConvolutionEngine.swift`)**: Kept wait-free early return in `reset()`, promoted `nextKernel` inside `processStereo` when `pendingResetFlag` fires (`finishedKernel = kernel; self.kernel = next; kernel = next; nextKernel = nil` before `resetState`), and merged `claude/all` `9a61428b` (`installedBuild` + locked `reset()` nextKernel promotion + `pendingResetFlag.store(false, ...)`).
  - **#100 (`AudioPlaybackEngine.swift`, `8e239c13`)**: Split `fadeGainResetRevision`/`sleepGainResetRevision` (incremented only on new stream or 0 ms / DoP instant fade) from `fadeActionRevision`/`sleepActionRevision`, and recomputed `fadeStepPerSample`/`sleepFadeStepPerSample` on mid-block timed fade writeback so Pause/Play/Sleep-cancel mid-fade continues seamlessly from `cFade`/`cSleep` with zero level jump while blocking superseded completion actions. Added `testPauseDuringFadeInDoesNotJump` (covering both block-2 and block-1 mid-fade Pause) and fixed Swift 6 `Sendable` `self` capture in `NeonAudioTransitionsTests.swift`.
  - **#102 (`NeonAudioStandardsTests.swift`, `da75d834`)**: Restored original strict `> 0.1` (final 20 ms) and `> 0.02` (final 10 ms) thresholds alongside `finishPracticeStretch` fix (WSOLA EOF search stays strictly inside real audio; Linux Float32 `vDSP_conv` proof: `r20 = 0.7011`, `r10 = 0.7002`, C-major triad `r20 = 0.3537–0.3674`, zero clicks across 44.1–384 kHz).

## Done / Waiting for Mac + iPhone CI Verification
- **`f34e1707` + Fault #98 merge (`ConvolutionEngine.swift`, `NeonAudioRTTests.swift`)**: Zero-allocation RT room correction with wait-free seek reset and immediate `nextKernel` promotion on new stream. Prior `f34e1707` green on Mac & iPhone; re-verifying combined Fault #98 merge on Mac & iPhone CI.
- **`da75d834` (`PlaybackSpeedDSP.swift`, `PracticeRatePipeline.swift`, `NeonAudioStandardsTests.swift`)**: WSOLA EOF `finishPracticeStretch` avoids chasing artificial zero padding; strict `> 0.1` / `> 0.02` limits restored + chord/streaming/click tests added.
- **`030db04b` (`HarmonicKeyAnalyzer.swift`, `NeonAudioStandardsTests.swift`)**: Single-pass FFT spectrum cache eliminates duplicate 8192-pt FFTs. Linux Swift 6 `-c release` (5 runs): 90s C maj @ 44.1 kHz `561.59 ms -> 348.47 ms` (**1.61x**), 90s G maj @ 96 kHz `738.34 ms -> 509.40 ms` (**1.45x**), 90s A min +25c @ 44.1 kHz `568.21 ms -> 345.97 ms` (**1.64x**); 0-ULP bit-exact across 8 test cases.
- **`47cbe0d5` (`BroadcastLoudnessDetector.swift`, `LoudnessMeasurement.swift`, `NeonAudioPerfAndTruthTests.swift`)**: 2-level 512-element sorted chunked `ExactLoudnessGateBuffer`, zero per-block scratch allocations, exact `maxPhaseL1Norm` (`2.432514`), and `TruePeakFollower.finish()` 16-zero EOF flush. Linux Swift 6 `-c release`: 1-hour session (36k blocks) `10,460.48 ms -> 9,158.32 ms` (`-1,302 ms`), 0-ULP LRA match, `<= 1e-12` LU Integrated match, EOF inter-sample peak `-3.0103 dBTP -> +0.9630 dBTP`.
- **`921008ac` + `8e239c13` (`AudioPlaybackEngine.swift`, `NeonAudioTransitionsTests.swift`)**: Revision-guarded fade/sleep writeback (click-free mid-fade Pause/Play/Cancel) and audio-thread-owned DoP v1.1 marker parity.

## Active Next Workstreams (Tasks 2, 3, 4 + Remaining iOS State Fix)
1. **Task 2 — Independent Python Reference Standards Verification Table** (`numpy`/`scipy`, written fresh): EQ curves (44.1–384 kHz), resampler (level, noise, aliasing), dither, EBU R128 / ITU-R BS.1770-4 (with standard test signals), true peak, crossfeed, crossfade, DSD-to-PCM (including DSD256/512 50 kHz cutoff), DoP markers. Table with measured errors to be added below; every discrepancy repaired with a failing-before test.
2. **Task 3 — Real-Time Audio Thread Zero-Allocation & 384 kHz Block-Time Proof**: Linux counting allocator (`malloc`/`calloc`/`realloc`/`posix_memalign` interposer) across every pure-Swift RT DSP render path + per-block timing at 384 kHz with all DSP enabled; full static audit of Apple-framework render paths (`AudioPlaybackEngine`, `MobileAudioEngine`, `AudioHALOutputStream`).
3. **Task 4 — Randomized Click Stress Suite**: Thousands of randomized transitions across speed, volume, EQ, seek, pause, and track changes checking sample-to-sample continuity (`|y[n] - y[n-1]|` bounded by signal derivative).
4. **iOS `MobileAudioEngine` SPSC/Seek Fix**: Complete `iOS/Tests/MobileNeonAudioTests.swift` for saved patch (`/home/antigravity/audio-lab/ios_engine_spsc.patch`) on `claude/neon-audio-wip-ios-state`.

## FOR THE WEBSITE
- **Zero-allocation, glitch-free room correction on seeks (`f34e1707`, verified on Mac & iPhone)**: Partitioned FFT room correction runs on the real-time audio path with zero heap allocations and wait-free deferred filter reset on seeks, eliminating block drops and dry bursts during live scrubbing.
- **Faster musical key detection with bit-identical results (`030db04b`, pending Mac/iPhone CI)**: Caching first-pass 8192-point FFT spectra cuts 90-second track key analysis time by 1.45x–1.64x (`562 ms -> 348 ms` at 44.1 kHz, `738 ms -> 509 ms` at 96 kHz, measured in Swift 6 release on Linux) with 0-ULP identical key, confidence, and tuning.
- **Faster long-session EBU R128 loudness and accurate EOF true-peak (`47cbe0d5`, pending Mac/iPhone CI)**: Chunked exact loudness gating cuts 1-hour session analysis from `10.46 s` to `9.16 s` with 0-ULP identical LRA and `<= 1e-12` LU Integrated error, while flushing the 4x polyphase filter catches inter-sample peaks in the final 16 samples of a track (`-3.01 -> +0.96 dBTP`).

## Ideas Too Risky Before the Next Version
(None yet.)
