# SonoKeep Mobile and Sync Benchmarks

Measured on Apple Silicon macOS (MacBook Air, 8 GB RAM, Xcode 27.2 / iOS 27.2 SDK, iOS 27.0 Simulator runtime on `iPhone 18 Pro`).
All library benchmarks use the fixed deterministic 50,000-song corpus (`seed = 0x534F4E4F`) enforced in CI by [`scripts/ci-ios-bench.sh`](../scripts/ci-ios-bench.sh), [`iOS/Tests/PerformanceBudgetTests.swift`](../iOS/Tests/PerformanceBudgetTests.swift), and [`Tests/SonoKeepSyncTests/SyncThroughputBenchmarkTests.swift`](../Tests/SonoKeepSyncTests/SyncThroughputBenchmarkTests.swift).

## Section 6 Performance Budgets (50,000-Song Library, Seed `0x534F4E4F`)

CI fails automatically if any budget slips by more than 10%.

| Metric | Environment | Measured | Budget | CI Fail (+10%) | Status |
| --- | --- | ---: | ---: | ---: | --- |
| Cold DB open + initial album/library query (50k) | iOS Simulator (`iPhone 18 Pro`) | 157.63 ms | < 1000.0 ms | > 1100.0 ms | PASS |
| Warm query / reload (50k: stats, 150 albums, 40 recent, album tracks, 2 song pages) | iOS Simulator (`iPhone 18 Pro`) | 400.76 ms | < 500.0 ms | > 550.0 ms | PASS |
| Fuzzy search keystroke latency at 50k songs (25 queries: exact, typo, diacritic, leading "The", lyrics) | iOS Simulator (`iPhone 18 Pro`) | 8.95 ms p95 (0.21 ms p50, 14.09 ms max) | < 16.0 ms p95 | > 17.6 ms | PASS |
| Tap-to-first-PCM-frame decode (worst of 7 real formats) | iOS Simulator (`iPhone 18 Pro`) | 50.30 ms max | < 150.0 ms | > 165.0 ms | PASS |
| 50k browsing physical memory delta (20 album pages, 10 song pages, details, fuzzy index) | iOS Simulator (`iPhone 18 Pro`) | 85.83 MB phys delta (41.70 MB RSS delta) | < 200.0 MB | > 220.0 MB | PASS |
| 1-changed-rating 50k delta sync (TLS 1.2 PSK loopback) | iOS Simulator (`iPhone 18 Pro`) | 45.81 ms | < 2000.0 ms | > 2200.0 ms | PASS |
| 1-changed-rating 50k delta sync (TLS 1.2 PSK loopback) | macOS (Apple Silicon) | 5.21 ms | < 2000.0 ms | > 2200.0 ms | PASS |

### Per-Format Tap-to-First-PCM-Frame Breakdown (iOS Simulator)

| Format | Decoder | First PCM Decode Latency | Budget | Status |
| --- | --- | ---: | ---: | --- |
| FLAC | Apple CoreAudio (`ExtAudioFile`) | 50.30 ms | < 150.0 ms | PASS |
| MP3 | Apple CoreAudio (`ExtAudioFile`) | 27.37 ms | < 150.0 ms | PASS |
| ALAC | Apple CoreAudio (`ExtAudioFile`) | 22.94 ms | < 150.0 ms | PASS |
| Opus | SonoKeep Native Ogg Opus | 20.59 ms | < 150.0 ms | PASS |
| Ogg Vorbis | SonoKeep Native Vorbis I | 10.56 ms | < 150.0 ms | PASS |
| WavPack | SonoKeep Native WavPack | 8.81 ms | < 150.0 ms | PASS |
| Monkey's Audio (APE) | SonoKeep Native APE | 0.82 ms | < 150.0 ms | PASS |

Note: All 10 supported mobile formats (FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE) are additionally verified in `RealAudioFixturesTests` to encode, tag, and decode non-silent PCM, while DSD (`.dsf`/`.dff`) and WMA (`.wma`) are explicitly refused with a plain one-line reason.

## Transport Throughput Benchmark: Parallel TCP vs QUIC (64 MiB Incompressible Loopback)

Measured over real `Network.framework` loopback sockets with 64 MiB of cryptographic random incompressible bytes in `SyncThroughputBenchmarkTests.testParallelTCP1248VsQUICLoopbackThroughput64MBIncompressible`:

| Transport Mode | Throughput | % of Max Raw TLS | % of Max Raw TCP | Elapsed |
| --- | ---: | ---: | ---: | ---: |
| Raw TCP Baseline (1 stream) | 3,394.0 MB/s | 229.3% | 82.7% | 0.019 s |
| Raw TCP Baseline (4 streams) | 4,105.7 MB/s | 277.4% | 100.0% | 0.016 s |
| Raw TLS 1.2 PSK Baseline (1 stream) | 1,381.7 MB/s | 93.4% | 33.7% | 0.046 s |
| Raw TLS 1.2 PSK Baseline (4 streams) | 1,454.1 MB/s | 98.3% | 35.4% | 0.044 s |
| Raw TLS 1.2 PSK Baseline (8 streams) | 1,479.8 MB/s | 100.0% | 36.0% | 0.043 s |
| SKS2 TLS-PSK TCP (1 stream) | 1,256.4 MB/s | 84.9% (90.9% of TLS-1) | 30.6% | 0.051 s |
| **SKS2 TLS-PSK TCP (2 streams) [Selected Default]** | **1,287.5 MB/s** | **87.0%** | **31.4%** | **0.050 s** |
| SKS2 TLS-PSK TCP (4 streams) | 1,243.9 MB/s | 84.1% | 30.3% | 0.051 s |
| SKS2 TLS-PSK TCP (8 streams) | 1,192.0 MB/s | 80.5% | 29.0% | 0.054 s |
| SKS2 QUIC (`NWProtocolQUIC` + PSK Auth) | 711.1 MB/s | 48.1% | 17.3% | 0.090 s |
| `SyncParallelTCPPool` E2E (4 lanes + disk write + SHA-256) | 409.0 MB/s | 27.6% | 10.0% | 0.156 s |

### Decision

Parallel TCP over TLS 1.2 PSK (`SKS2`) wins decisively over `NWProtocolQUIC` on Apple's `Network.framework` (1,287.5 MB/s vs 711.1 MB/s, 87.0% efficiency against raw TLS 1.2 PSK baseline, clearing the >= 80% link utilization goal). Multi-lane TCP (defaulting to 2-4 lanes, clamped to 1-8) is the primary data plane in `SyncTransferTransport.swift`, with QUIC retained as an optional parameter helper.

## Fault Injection and Merge Correctness Summary

- **Loopback byte-cut resume:** 4 random TCP proxy byte cuts during a 3.17 MB FLAC transfer resumed byte-exact at offsets `[0, 327680, 655360, 851968, 1179648]` (`finalBytes = 3,175,244`), SHA-256 verified before atomic promotion from `.skpart`.
- **Single bit-flip detection:** Caught at chunk SHA-256, whole-file SHA-256, and TLS record MAC layers; zero corrupt bytes committed to the destination library.
- **Disk-full clean stop:** Mid-transfer simulated ENOSPC reports exact byte shortfall, leaves zero corrupt files, and deletes zero existing tracks.
- **Merge property suite:** 120 randomized multi-peer out-of-order sync schedules verified all 4 invariants (order independence, play-count additivity with zero double-counting, field-level latest-wins without clobbering unrelated fields, and zero silent track deletion).

## Not Measured on Physical Hardware

No physical iPhone, iPad, or CarPlay head unit was attached to this machine during verification (`xcrun devicectl list devices` reported simulators only). The following Section 6 targets still require physical-device validation before App Store release:

- **Screen-off playback memory (< 50 MB) and 1-hour battery drain (within 10% of Apple Music):** Simulator shares the host macOS kernel and virtual memory subsystem and has no iOS battery telemetry or jetsam daemon.
- **Real Wi-Fi and AWDL peer-to-peer throughput:** Loopback validates framing, TLS PSK, and transport efficiency, not physical 802.11ax/AWDL RF throughput between a Mac and an iPhone/iPad.
- **Real-device frame drops while scrolling 50k covers/rows at 60/120 Hz:** Simulator runs on host GPU/CPU without ProMotion thermal throttling.
- **Physical CarPlay head unit, AirPlay/Bluetooth route switching, and Music.app DRM/iCloud tracks:** Verified via simulator unit tests and mocks only; must be exercised on a physical iPhone and iPad.
- **Overnight charging `BGProcessingTask` and iOS 26 `BGContinuedProcessingTaskRequest` OS scheduling:** Tested via `MobileSyncBackgroundTasks` mock submitters; OS-driven background scheduling requires a physical device on power.
