# NEON-PROGRESS (claude/neon-mobile)

Area: iPhone and iPad app — speed, battery, bugs (`iOS/` and shared code it uses).
Base: merged `origin/claude/all` fifteenth version (`7518292e` / `4989b28e`, green on both Mac and iPhone), merge commit `c653a645`.
Last `NEON-CHECK.md` check: 2026-12-29T11:22Z — **0 open faults** for `neon-mobile`; Opus reviewed both `-wip-playback` (`d1ff87f6`) and `-wip-speed` (`8d8b9803`) as good to hand in.
Last owner comments check: 2026-12-29T11:22Z (0 NIO comments).
Quota check: `refs/board/quota` (`neon.txt`) last updated 26 Dec (new week started 29 Dec); current window started 2026-12-29T11:22Z. All old background alarms cancelled per new rules.

## Done (Proved by Green Mac + iPhone Check — Joined in `origin/claude/all` `4989b28e` / `7518292e`)

### NIO-1 — Speed with 50,000 and 500,000 songs (`d259a7a2`, `26378063`, `f7f83a60`, `89618f6d`, `0545af52`)
- **Files:** `iOS/Sources/Shared/MobileSharedContainer.swift`, `iOS/Sources/Library/MobileLibraryStore.swift`, `iOS/Sources/Home/MobileHomeView.swift`, `iOS/Tests/MobileNeonSpeedTests.swift`.
- **Proof:** Green on Mac + iPhone (`4989b28e`); Linux `-c release` measurements (`/home/antigravity/swift-lab/bench-speed`):
  - `parentDirectoryPath`: **50k** `673.3 ms → 58.47 ms` (**11.5×**); **500k** `6,173.4 ms → 558.1 ms` (**11.1×**).
  - `firstSongs` recentlyPlayed (K=128): **50k** `443.1 ms → 28.36 ms` (**15.6×**); **500k** `6,525.0 ms → 61.12 ms` (**106.8×**).
  - `firstSongs` mostPlayed (K=64): **50k** `2,218.8 ms → 66.49 ms` (**33.4×**); **500k** `29,098.5 ms → 535.9 ms` (**54.3×**).
  - `patchFolderNodes` (1 track): **50k** `22.41 ms → 0.91 ms` (**24.6×**); **500k** `487.1 ms → 30.15 ms` (**16.2×**).
  - `PreparedTagEdit` album-rename (1 track): **50k** `4,272.2 ms → 21.64 ms` (**197.5×**); **500k** `40,561.7 ms → 199.6 ms` (**203.2×**); title-only **O(1)** (`0.0001 ms`).

### NIO-2 — Background playback, battery & loudness scanner (`6d0d2aae`..`1177f811`)
- **Files:** `iOS/Sources/Playback/MobilePlaybackController.swift`, `SonoKeepMobileApp.swift`, `MobileRadioStore.swift`, `Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift`, `MobileLoudnessBackgroundScanner.swift`, `iOS/Tests/MobileNeonPlaybackBatteryTests.swift`, `Tests/SonoKeepAudioTests/LoudnessScanOnFullDeviceTests.swift`.
- **Proof:** Green on Mac + iPhone (`4989b28e`); Linux `-c release` measurements (`/home/antigravity/swift-lab/bench-playback`):
  - 10-second position-save flash writes: **50k** `669.5 MB/hr → 0.0 MB/hr`; **500k** `6,694.9 MB/hr → 0.0 MB/hr`.
  - Paused audio-decoder wakeups: `~8,640/hr → 0/hr` (resume wakeup `0.09 ms`).

### NIO-3 — Imports, Wi-Fi transfer, OpenSubsonic, and full storage (`24854ac6`..`d7fd12b4`)
- **Files:** `WiFiBrowserTransferServer.swift`, `ShareViewController.swift`, `ShareImportBatchAccounting.swift`, `MobileOpenSubsonicStore.swift`, `MobileImportManager.swift`, `AppleMusicAppImporter.swift`, `MobileNeonImportTests.swift`, `NeonShareBatchAccountingTests.swift`.
- **Proof:** Green on Mac + iPhone (`4989b28e`); sidecar artwork directory scan cache (50k tracks across 200 folders): `7,187.9 ms → 466.3 ms` (**15.4× faster**, **250× fewer directory scans**).

### NIO-4 — Sync & data-loss races (`6b750981`..`55e93c80`)
- **Files:** `LibraryDatabase+SyncAndMobile.swift`, `LibraryDatabase+WaveL.swift`, `Track+UserEdits.swift`, `SyncMergeEngine.swift`, `SidecarMergeEngine.swift`, `SyncServiceEndpoints.swift`, `MobileSyncManager.swift`, `MobileSyncScheduler.swift`, `MobileLibraryStore.swift`.
- **Proof:** Green on Mac + iPhone (`4989b28e`), including `NeonSyncCoreTests`, `NeonCheckSidecarLimitTests`, `PulledSongKeepsNoOldGainTests`, `MobileNeonSyncTests`, `MobileNeonCheckSyncTests`.

### NIO-5 — iPad 50,000-song queue state CoW, fixed row containers & `QueueKeeping` (`7a16c995`, `428162e2`, `486208ec`)
- **Proof:** Green on Mac + iPhone (`4989b28e`); MainActor impact per heart/rating/play on iPad with 50k queue: `188.3 ms` + `+62.6 MB` → **`0.0016 ms` + `0 B`** (500k: `3.08 s` + `+625.6 MB` → **`0.0016 ms` + `0 B`**).

### NIO-6 — `AlbumGrouper.group(tracks:)` peak memory & speed (`8fa3c3b0`)
- **Proof:** Green on Mac + iPhone (`4989b28e`); fresh-process Linux `-c release` with bit-for-bit 0-byte diff: **50k** `2,156.2 ms → 675.8 ms` (**3.19×**), peak RSS **`276.7 MB → 176.2 MB`** (**-100.5 MB**); **500k** `32,488.8 ms → 7,660.2 ms` (**4.24×**), peak RSS **`2,582.8 MB → 1,532.8 MB`** (**-1.05 GB**).

### NIO-7 — Sound Map picker, scan candidates, and sleeve cover hit (`d54eeeda`, `a237bf0e`)
- **Proof:** Green on Mac + iPhone (`4989b28e`); `SoundMap.chooser` MainActor redraw: **50k** `172.74 ms → 0.0021 ms`; **500k** `1,659.80 ms → 0.0023 ms`; `SongPickerSheet` empty open **O(1)** (`0.00004 ms`); `SoundMap.startScan` off-MainActor **3.24× faster**.

## With the Macs Now (Wave 3 Hand-In: `NIO-8` + `NIO-9` on `claude/neon-mobile`)

### NIO-8 — iPhone Queue sheet 50,000-song MainActor stalls & allocations (`428901f9`, `d1ff87f6`, Skeptic-audited & Opus-reviewed)
- **Files:** `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift`, `iOS/Tests/MobileNeonWave3Tests.swift`.
- **Linux `-c release` measurements (`/home/antigravity/swift-lab/bench-wave3-queue`):**
  - `upNextList` body redraw (`query.isEmpty`): **50k** `0.654 ms` (292 KB) → **`0.000005 ms`** (0 B); **500k** `8.682 ms` (2.93 MB) → **`0.000005 ms`** (0 B).
  - `QueueOrder.isNew` (unchanged queue): **50k** `0.520 ms` (781 KB) → **`0.306 ms`** (0 B); **500k** `23.92 ms` (7.81 MB) → **`11.69 ms`** (0 B).
  - `upcomingDuration(after:)` on track skip: **50k** `0.325 ms → 0.000021 ms` (**15,490×**); **500k** `13.50 ms → 0.000201 ms` (**67,076×**), `0.000e+00` float diff.

### NIO-9 — Library reload builders & MainActor scans (`3e644d61`, `d8ba6dfc`, `5a30a8a5`, `8d8b9803`, Skeptic-approved & Opus-reviewed)
- **Files:** `Sources/SonoKeepCore/Support/TextOrder.swift`, `iOS/Sources/Library/MobileLibraryStore.swift`, `iOS/Sources/Ecosystem/MobileMasteringAtlasView.swift`, `iOS/Sources/Library/PlaylistsView.swift`, `iOS/Tests/MobileNeonSpeedTests.swift`.
- **Linux `-c release` measurements (`/home/antigravity/swift-lab/bench-wave3-builders`, bit-for-bit identical output verified on edges + full 50k):**
  - Reload path (default / split): **50k** `3,402.5 ms → 627.5 ms` (**5.4×**) / `3,945.8 ms → 795.1 ms` (**5.0×**); **500k** `45,919.0 ms → 8,398.3 ms` (**5.5×**, -37.5 s) / `51,487.5 ms → 10,017.7 ms` (**5.1×**).
  - Composers: **50k** `2,240.6 ms → 136.2 ms` (**16.5×**); **500k** `30,974.2 ms → 2,300.7 ms` (**13.5×**).
  - Genres: **50k** `549.3 ms → 83.8 ms` (**6.6×**); **500k** `8,009.5 ms → 1,087.2 ms` (**7.4×**).
  - Artists: **50k** `153.7 ms → 44.3 ms` (**3.5×**); **500k** `1,890.7 ms → 614.5 ms` (**3.1×**).
  - Folder tree: **50k** `458.9 ms → 192.8 ms` (**2.4×**); **500k** `5,044.6 ms → 2,262.6 ms` (**2.2×**).

## Open (Current Sprint — 29 Dec)
- **NIO-10:** 50,000-song iPhone/iPad simulator tests (start, search, sorting, scrolling lists, opening an album, changing a playlist; time + memory; fix anything >16 ms on MainActor).
- **NIO-11:** Randomized model-based interruption tests (call, headphones out, other app plays, background, system termination, network drop, full storage during play/import/download/sync).
- **NIO-12:** Randomized two-device sync stress tests on one machine (both sides edit everything, mid-byte drops, two Macs, skewed clocks; exact final convergence with zero data loss or duplication).

## FOR THE WEBSITE
*(All items below are proved green on both Mac and iPhone in `origin/claude/all` `4989b28e` / `7518292e`.)*
- **Grouping 50,000 songs into albums:** `2.16 s → 0.68 s` (**3.2× faster**) with **100 MB less peak memory** (`277 MB → 176 MB`); **500,000 songs:** `32.5 s → 7.7 s` (**4.2× faster**) with **1.05 GB less peak memory** (`2.58 GB → 1.53 GB`), measured in Swift 6 release mode against `SonoKeepCore.AlbumGrouper` with bit-for-bit identical album output and green Mac + iPhone checks.
- **Saving an album rename in a 50,000-song library:** `4.27 s → 22 ms` (**197× faster**; **500,000 songs:** `40.6 s → 200 ms`, **203× faster**); renaming a single song title is instant (`<0.01 ms`), measured in Swift 6 release mode against `MobileLibraryStore.PreparedTagEdit` with green Mac + iPhone checks.
- **Tapping a heart or rating in a 50,000-song iPad queue:** `188 ms` and `+63 MB` memory spike down to **`<0.01 ms` and `0 bytes`** (**500,000 songs:** `3.08 s` and `+626 MB` down to `<0.01 ms` and `0 bytes`), measured against `IPadNowPlayingState` with green Mac + iPhone checks.
- **Background battery and flash-storage longevity on iPhone:** saving your playback place every 10 seconds with a 50,000-song queue drops from **`670 MB/hour` of flash writes down to `0 MB/hour`**; paused audio decoder wakeups drop from **`~8,640/hour` down to `0/hour`**, measured in Swift 6 release mode with green Mac + iPhone checks.
- **Folder browsing & Home lists for 50,000 songs:** building the folder list drops from `673 ms → 58 ms` (**11.5× faster**), updating folders after a heart drops from `22.4 ms → 0.91 ms` (**24.6× faster**), and top Home lists run **15×–33× faster** (`106×` at 500,000 songs), measured in Swift 6 release mode with green Mac + iPhone checks.

## Ideas Too Risky Before Version 1.1
- Rewriting `MobileLibraryStore.reload()` for partial incremental updates across all views.
- Changing `playCountSyncedBaseline` schema to per-Mac play counters (DB/merge risk).
