# NEON Audio Progress (`claude/neon-audio`)

Base: merged newest `origin/claude/all` (`52c66bb1`, commit `b8a099c3`, 2026-12-25 08:43 UTC).
Scope: `Sources/SonoKeepAudio`, `Sources/CSonoKeepCodecs`, `Sources/CSonoKeepAtomics`, `Tests/SonoKeepAudioTests` (plus audio-only math helpers in `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift` and `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift`).

## Environment & Sync
- Six persistent sleep alarms (`1500`, `5400`, `9000`, `12600`, `16200`, `19800` s) kept running continuously.
- Checked `origin/claude/neon-check:NEON-CHECK.md` (last check 07:42 UTC): no open faults for `claude/neon-audio`. Kept plain-English `BOARD.json` style from `9a105959`.
- `mirror.gcr.io/library/swift:6.0` + Python (`numpy 2.5.5`, `scipy 1.18.1`) active in `/home/antigravity/audio-lab`.

## Done (commit, proof)
- `b8a099c3`: Merged newest `origin/claude/all` (`52c66bb1`, 280+ commits newer, including `3354753a`, `3fc5c474`, `2fbe6768`, `b93c7f3b`, `045ea1d3`, `74694bd6`), keeping `claude/neon-audio` `BOARD.json`.

## Open (file, line) — Undergoing Skeptic Verification & Lab Proof Before Coding
### Area 1 — Real-Time Audio Thread
- Audit running in `wt-rt` (results pending).

### Area 2 — DSP & Analysis Speed (Suspected / Candidate — Not Yet Measured in Lab)
1. `Sources/SonoKeepAudio/Engine/BroadcastLoudnessDetector.swift:98-269`: `ExactLoudnessGateBuffer.record` does O(N^2) `Array.insert(energy, at:)` on up to 144,000 blocks + O(N) `vDSP_sveD` every 100 ms block.
2. `Sources/SonoKeepAudio/Engine/BroadcastLoudnessDetector.swift:445-542` & `Sources/SonoKeepCore/Support/LoudnessMeasurement.swift:76-102`: 6-8 heap allocations per block in `measure()` / `TruePeakFollower.consume()`, redundant `vDSP_maxmgvD`, conservative `4x` peak gate (true max phase L1 norm ~2.4325).
3. `Sources/SonoKeepAudio/DSP/DSDDecoder.swift:388-427,462-473`: single-accumulator 96-step serial dependency chain & 98 KB LUT L1 cache thrash in FIR decimation; per-byte DSF bit-reversal on every read.
4. `Sources/SonoKeepCore/WaveN/EqualizerAPOCodec.swift:47-51,80-168,283-437`: full-file regex/String copies, ~10 String allocs/line, and string-formatting 200k bands for L/R equality check (baseline 3.7 s for 100k filters per `AUDIO-PROOF.md`).
5. `Sources/SonoKeepAudio/Engine/SpectralWaveformAccumulator.swift:15-50,115-176` & `WaveformAnalyzer.swift:322-337`: 8 scalar biquads/ch/frame with Float-Double-Float round-trips and per-sample bucket division.
6. `Sources/SonoKeepAudio/Analysis/HarmonicKeyAnalyzer.swift:359-531`: Pass 2 recomputes identical 8192-pt FFT + RMS + `vvsqrtf` already computed in Pass 1.
7. `Sources/SonoKeepAudio/DSP/EqualizerDSP.swift:1560-1584,1661-1686` & `BiquadFilter.swift:356-544`: per-band Float-Double-Float RAM round-trip in steady state; candidate `SIMD2<Double>` fused stereo pass.
8. `Sources/CSonoKeepCodecs/sk_ape.c:499-576`: scalar NNFilter dot product & coeff adapt loops (candidate NEON + `restrict`).

### Area 3 — Numerical Truth vs Standards
- Verified pass (`audio-lab/truth/verify_01..03`): ITU-R BS.1770-4 K-weighting matches within 0.04 dB (44.1-384 kHz); ReplayGain 2.0 (-18 LUFS) and peak protection verified; `TruePeakLookahead` steady-state limiting verified (-0.294 to -0.384 dBTP; initial Python `+0.362 dBTP` was disproved as `resample_poly` end-of-array truncation ringing at sample 8189/8192).
- Suspected: `TruePeakFollower` (`LoudnessMeasurement.swift:82-102`) has no EOF flush (misses inter-sample peaks in last 15 samples by up to ~3.97 dB); `LoudnessChannelWeights` gives 7.1 back surrounds +1.5 dB instead of BS.1770-5 0 dB.
- Remaining standards (biquads/EQ, DSD/dither, resampling/speed) audit running in `wt-truth`.

### Area 4 — Playback Transitions & State Machine (Suspected — Under Skeptic Check)
1. `AudioPlaybackEngine.swift:508-580,1016-1019,1408-1490` & `MobileAudioEngine.swift:297-300,678-744`: gapless rate-conversion tick (fresh converter per track) + missing iOS DSD `continueFilter(after:)`.
2. `AudioPlaybackEngine.swift:522-566,1157-1223` & `MobileAudioEngine.swift:399-465`: A-B loop with rate conversion over-reads past B and discards converter tail.
3. `MobileAudioEngine.swift:2481-2522,2629-2657,2774-2826` & `MobileGaplessRingBuffer.swift:309-318`: SPSC dual-writer race on `pause()` + `seek(to:)`; unchecked stale seek mutating `ctx` / `onError`.
4. `MobileAudioEngine.swift:2043-2062,2190-2234`: early refusal in `play()` leaves previous track playing while `status == .stopped`; `stop()` racing `play()` after L2190.
5. `MobileAudioEngine.swift:2890-3000` & `AudioPlaybackEngine.swift:4238-4317`: iOS USB-C DAC sample-rate matching and macOS PCM->DSD DoP bypassed on gapless handoff.
6. `MobileAudioEngine.swift:205-345,561-572,2890-3000` & `AudioPlaybackEngine.swift:940-964,4223-4327`: mid-crossfade abrupt cut on queue/setting change (iOS) + stale preloaded next track during async preload window (Mac & iOS).
7. `AudioPlaybackEngine.swift:3729-3758,4387-4454` & `MobileAudioEngine.swift:4196-4300,4389-4399`: unguarded async restart/resume/reset tasks resurrecting stopped/old tracks; macOS `resume()` breaking Private ABX Audition; iOS `handleMediaServicesReset` reopening finished tracks.
8. `MobileAudioEngine.swift:1226-1240,3512-3519` & `AudioPlaybackEngine.swift:3636-3667,6095-6132`: iOS end-of-queue DSP/output tail truncation & `writeRest` partial drop; macOS missing `willSleepNotification` / `maxSampleRateHz` rebuild.

## FOR THE WEBSITE
(Verified visitor-facing facts with reproducible before/after proof will be added here once measured and confirmed green.)

## Ideas Too Risky Before the Next Version
(None yet.)
