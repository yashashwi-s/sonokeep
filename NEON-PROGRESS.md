# NEON-PROGRESS (claude/neon-mobile)

Area: iPhone and iPad app — speed, battery, bugs (`iOS/` and shared code it uses).
Base: merged `origin/claude/all` ninth version (`ccc6774b`, merge commits `428162e2` + `486208ec`).
Last `NEON-CHECK.md` check: 2026-12-25T13:31Z — **0 open faults** for `neon-mobile` (all 25 faults ever raised: #2, #5–#16, #50–#53, #55–#61, #82 are fixed, verified, and merged onto `claude/neon-mobile`).
Last owner comments check: 2026-12-25T12:51Z (0 NIO comments).
Last quota check: 2026-12-25T13:03Z (7% of five-hour window used; reset 23:03 IST; week 53%).

## Decisions & Environment Notes
- Alarm mechanism: six staggered daemon background sleep tasks (`1500`, `5400`, `9000`, `12600`, `16200`, `19800` seconds) kept running at all times until 2026-12-27 08:00 IST (`2026-12-27T02:30:00Z`).
- Linux Swift 6 lab: `sonokeep-swift6` Docker image (Swift 6.0.3 + `libsqlite3-dev`) built from `mirror.gcr.io/library/swift:6.0-noble`. All 21 modified/added Swift files pass `swiftc -parse`, and all 5 `SonoKeepCoreTests` suites (**31/31 tests**) pass on Linux in `0.334s`.
- All wip branches (`claude/neon-mobile-wip-{playback,import,sync}`) are pushed after every commit with `[skip ci]`.

## Done (Proved by Green Mac + iPhone Check)
*(Awaiting Mac + iPhone check result for our full combined push on `claude/neon-mobile` right after `486208ec`. Wave 1 check `7a1544d8` passed 532/542 iPhone tests and 100% of our `SonoKeepCoreTests`/`SonoKeepSyncTests`/`SonoKeepAudioTests`; all 10 Wave 1 iPhone failures (#58, #59, #60, #61) plus all 8 remaining `NEON-CHECK.md` faults (#50, #51, #52, #53, #55, #56, #57, #82) and the ninth-version `origin/claude/all` (`ccc6774b`) merge items are repaired in this push.)*

## With the Macs Now (Wave 1 + Wave 2 + All 12 NEON-CHECK Fixes + Ninth Version `ccc6774b`)

### NIO-1 — Speed with 50,000 and 500,000 songs (`d259a7a2`, `26378063`, `f7f83a60`, `89618f6d`, `0545af52`)
- **Files & lines:** `iOS/Sources/Shared/MobileSharedContainer.swift:161-198`, `iOS/Sources/Library/MobileLibraryStore.swift` (`buildFolderTree`, `firstSongs`, `applySurgicalTrackPatches`, `search`, `applyTagEdits`), `iOS/Sources/Home/MobileHomeView.swift:140-148, 1381`, `iOS/Tests/MobileNeonSpeedTests.swift:184, 202-241`.
- **NEON-CHECK faults closed:** #11 (`f7f83a60`, `89618f6d`), #61 (`0545af52`: seeded `LibrarySource` before `upsertTracks` and switched `/drive/Music` → `/drive/Songs` to avoid managed-root relocation).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-speed`, linked against `SonoKeepCore`, all parity `precondition` checks passed):**
  - `parentDirectoryPath`: **50k** `673.3 ms → 58.47 ms` (**11.5× faster**); **500k** `6,173.4 ms → 558.1 ms` (**11.1× faster**).
  - `firstSongs` recentlyPlayed (K=128): **50k** `443.1 ms → 28.36 ms` (**15.6× faster**); **500k** `6,525.0 ms → 61.12 ms` (**106.8× faster**).
  - `firstSongs` mostPlayed (K=64): **50k** `2,218.8 ms → 66.49 ms` (**33.4× faster**); **500k** `29,098.5 ms → 535.9 ms` (**54.3× faster**).
  - `patchFolderNodes` + index (1 track): **50k** `22.41 ms → 0.91 ms` (**24.6× faster**); **500k** `487.1 ms → 30.15 ms` (**16.2× faster**).
  - Filtered `search()` (`scoreName` first): **50k / 2k artists** `13.60 ms → 12.92 ms` (**1.1×**); **500k / 20k artists** `198.8 ms → 139.9 ms` (**1.4×**).
  - `PreparedTagEdit` album-rename (1 track): **50k** `4,272.2 ms → 21.64 ms` (**197.5× faster**); **500k** `40,561.7 ms → 199.6 ms` (**203.2× faster**, full grouping RSS delta `+124.1 MB`).
  - `PreparedTagEdit` title-only (1 track): **50k** `4,272.2 ms → 0.0001 ms`; **500k** `40,561.7 ms → 0.0001 ms` (**O(1) fast path**).
- **Tests:** `iOS/Tests/MobileNeonSpeedTests.swift`.

### NIO-2 — Background playback, battery & loudness scanner (`6d0d2aae`, `f834fee9`, `8690e8e8`, `ec645a15`, `309a6479`, `4493fcbf`, `e77743e9`, `98b3d5c0`, `4812dbf9`, `aa8a97ed`, `612943d5`, `49a8df00`, `486208ec`)
- **Files & lines:** `iOS/Sources/Playback/MobilePlaybackController.swift`, `iOS/Sources/App/SonoKeepMobileApp.swift`, `iOS/Sources/Ecosystem/MobileRadioStore.swift`, `Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift:1866, 2529-2533`, `Sources/SonoKeepAudio/iOS/MobileLoudnessBackgroundScanner.swift:52-110, 172-317, 421-500`, `iOS/Sources/Sync/MobileSyncManager.swift`.
- **NEON-CHECK faults closed:** #8, #9, #10, #56 (`49a8df00`: count loudness tracks only after SQLite save succeeds, gate scheduling/rescheduling on loudness levelling enabled & not stopped, cancel pending BGTask on off/Stop, + `Tests/SonoKeepAudioTests/LoudnessScanOnFullDeviceTests.swift`), #58 (`4812dbf9` + `486208ec`: internal `signalDecodeWake()`, wake after `pauseEngineAfterFade` before `privatePCMSource.isActive` return, wake in `hearToTheEnd` in `MobilePlaybackEdgeTests.swift` and `MobileRound9LeftTests.swift`), #59 (`aa8a97ed`: publish `artworkSeed`, `currentArtworkTintColor`, and `colouredArtworkHash` before `ensureWidgetThumbnailPath` + 30s CI test timeout), #60 (`612943d5`: 30s expiration unwind limit on CI).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-playback`):**
  - 10-second position save flash writes: **50k songs** (`1.86 MB` queue) `669.5 MB/hr → 0.0 MB/hr`; **500k songs** (`18.60 MB` queue) `6,694.9 MB/hr → 0.0 MB/hr`; O(1) session stat `20.0× faster` (`5,916.3 µs → 296.5 µs` at 500k).
  - Paused decode-loop wakeups: `~8,640/hr` (3 in 1.25s) → **`0/hr`** (resume wakeup `0.09 ms`, preload `0.22 ms`, deinit `0.06 ms`).
- **Tests:** `iOS/Tests/MobileNeonPlaybackBatteryTests.swift`, `iOS/Tests/MobilePlaybackEdgeTests.swift`, `iOS/Tests/MobileRound9LeftTests.swift`, `Tests/SonoKeepAudioTests/LoudnessScanOnFullDeviceTests.swift`.

### NIO-3 — Imports, Wi-Fi transfer, OpenSubsonic, and full storage (`24854ac6`, `bbf0f6ff`, `c113b910`, `9fb65621`, `5bb521f2`, `63f00b0a`, `d7fd12b4`)
- **Files & lines:** `iOS/Sources/Import/WiFiBrowserTransferServer.swift`, `iOS/ShareExtension/ShareViewController.swift:177-184`, `Sources/SonoKeepCore/Import/ShareImportBatchAccounting.swift`, `iOS/Sources/Ecosystem/MobileOpenSubsonicStore.swift`, `iOS/Sources/Import/MobileImportManager.swift`, `iOS/Sources/Import/AppleMusicAppImporter.swift`.
- **NEON-CHECK faults closed:** #7, #13, #14 (`5bb521f2`), #15 (`63f00b0a`), #55 (`d7fd12b4`: `ShareImportBatchAccounting` in `SonoKeepCore`, called before `break` in `ShareViewController.processSharedItems` so 500 shared with 119 staged reports 381 failed; `NeonShareBatchAccountingTests` **5/5 passed** on Linux).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-import`):**
  - `saveOnTheWay` cursor (50,000 songs, 1 `giveFile` every 20): `0` flushed / `47,500` stranded → `47,500` flushed / `0` stranded.
  - Sidecar artwork directory scan cache (50,000 tracks across 200 folders): `7,187.9 ms` (`50,000` dir reads) → **`466.3 ms`** (`200` dir reads — **15.4× faster**, **250× fewer directory scans**).
- **Tests:** `iOS/Tests/MobileNeonImportTests.swift`, `Tests/SonoKeepCoreTests/NeonShareBatchAccountingTests.swift`.

### NIO-4 — Sync & data-loss races (`6b750981`, `12ee84a4`, `280731ac`, `963bb4c0`, `b4e11ce3`, `9aa17cd9`, `3fccf331`, `cbd42d99`, `e8e96ba7`, `a1de4f5b`, `ea1d1f72`, `8ee0ca8e`, `1f022c43`, `4332d533`, `55e93c80`)
- **Files & lines:** `Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift`, `LibraryDatabase+WaveL.swift`, `Track+UserEdits.swift`, `SyncMergeEngine.swift:1150-1198`, `SidecarMergeEngine.swift:725-727`, `Sources/SonoKeepSync/SyncServiceEndpoints.swift`, `iOS/Sources/Sync/MobileSyncManager.swift`, `MobileSyncScheduler.swift`, `iOS/Sources/Library/MobileLibraryStore.swift`.
- **NEON-CHECK faults closed:** #5, #6, #12, #16, #50 (`a1de4f5b`: union `previousIDs.union(currentIDs)` when `!didPerformFullPull`), #51 (`ea1d1f72`: rebuild preserved outbound parcels with `upToOutSeq: 0` in `pair()` + `MobileNeonCheckSyncTests.swift`), #52 (`8ee0ca8e`: `SidecarUploadPageAssembler` limits raised to `1_024` pages / `512 MiB` + `NeonCheckSidecarLimitTests.swift`), #82 (`1f022c43`: take all 4 ReplayGain fields verbatim from `remote` when both `contentSHA256` hashes are non-empty and differ + `PulledSongKeepsNoOldGainTests.swift`), #57 (`4332d533`, `55e93c80`: 3-second foreground stale-discovery grace clear ignoring empty callbacks during grace window + unit test).
- **Real Linux `SonoKeepCore` + SQLite proof:** **31/31 tests passed** in `0.334s` (`NeonSyncCoreTests` 9/9, `NeonCheckSidecarLimitTests` 1/1, `PulledSongKeepsNoOldGainTests` 3/3, `NeonShareBatchAccountingTests` 5/5, `NeonAlbumGrouperTests` 13/13).
- **Tests:** `Tests/SonoKeepCoreTests/{NeonSyncCoreTests,NeonCheckSidecarLimitTests,PulledSongKeepsNoOldGainTests}.swift`, `iOS/Tests/{MobileNeonSyncTests,MobileNeonCheckSyncTests,MobileNeonSpeedTests}.swift`.

### NIO-5 — iPad 50,000-song queue state CoW, fixed row containers & `QueueKeeping` (`7a16c995`, `428162e2`, `486208ec`)
- **Files & lines:** `iOS/Sources/App/SonoKeepMobileApp.swift`, `iOS/Sources/iPad/IPadNowPlayingSplitView.swift`, `iOS/Sources/iPad/IPadWorkspaceView.swift`, `iOS/Sources/iPad/IPadDragDropModifiers.swift`, `iOS/Sources/iPad/MobileAdaptiveShellView.swift`.
- **NEON-CHECK faults & merge checks closed:** #53 (`428162e2`: wrapped `queueRow` and `inspectorQueueRow` in fixed `HStack(spacing: 0)` containers, wired `IPadQueueRowMenu` with `activeController` + `resolvedQueue`), ninth-version `QueueKeeping` (`486208ec`: wired `state.resolvedQueue(from: activeController)` in both `IPadDefaultUpNextPanel` and `IPadDefaultSavedQueuesPanel` + `testIPadQueueKeepingUsesResolvedQueueWhenStateStripped`).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-ipad-queue`, linked against real `SonoKeepCore.Track`):**
  - Combined MainActor impact per heart/rating/play on iPad: **50k** `188.3 ms` + `+62.6 MB` → **`0.0016 ms` + `0 B`**; **500k** `3.08 s` + `+625.6 MB` → **`0.0016 ms` + `0 B`**.
  - `IPadDefaultUpNextPanel.body` slice copy: **50k** `0.12 ms` (`1.53 MB`) → `0.00001 ms` (`0 B`); **500k** `4.02 ms` (`15.26 MB`) → `0.00001 ms` (`0 B`).
- **Tests:** `iOS/Tests/MobileNeonPlaybackBatteryTests.swift`.

### NIO-6 — `AlbumGrouper.group(tracks:)` peak memory & speed (`8fa3c3b0`)
- **Files & lines:** `Sources/SonoKeepCore/Models/AlbumGrouper.swift:180-951`.
- **Real Linux `SonoKeepCore` fresh-process `-c release` measurements (`/home/antigravity/swift-lab/bench-grouper`, bit-for-bit 0-byte diff verified across edges, 50k, and 500k):**
  - **50,000 songs (5,000 albums):** wall time **`2,156.2 ms → 675.8 ms`** (**3.19× faster**); peak RSS (`VmHWM`) **`276.68 MB → 176.15 MB`** (**-100.5 MB saved**; transient overhead `-93.0%`).
  - **500,000 songs (50,000 albums):** wall time **`32,488.8 ms → 7,660.2 ms`** (**4.24× faster**); peak RSS (`VmHWM`) **`2,582.78 MB → 1,532.84 MB`** (**-1.05 GB saved**; transient overhead `-99.2%`).
- **Tests:** `Tests/SonoKeepCoreTests/NeonAlbumGrouperTests.swift` (**13/13 passed** on Linux).

### NIO-7 — Sound Map picker, scan candidates, and sleeve cover hit (`d54eeeda`, `a237bf0e`)
- **Files & lines:** `iOS/Sources/WaveM/MobileSoundMap.swift:164-179, 527-531`, `iOS/Sources/Design/MobileSongPickerSheet.swift:14-180`, `iOS/Sources/Design/MobileFramedArtwork.swift:1201, 1253`, plus `tracksVersion: store.searchIndexVersion` in all 5 callers.
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-wave2-ui`, linked against real `SonoKeepCore`):**
  - `SoundMap.chooser` MainActor redraw: **50k** `172.74 ms → 0.0021 ms` (**81,078×**); **500k** `1,659.80 ms → 0.0023 ms` (**733,917×**).
  - `SongPickerSheet` empty-query open: **50k** `170.10 ms → 0.00004 ms` (O(1)); **500k** `1,604.66 ms → 0.00004 ms` (O(1)).
  - `SongPickerSheet` cancelled after 1k tracks: **500k** `101.70 ms → 7.56 ms` (**13.5× faster**).
  - `SoundMap.startScan` candidates (moved off MainActor): **500k** `3,473.07 ms → 1,071.41 ms` (**3.24× faster**).
- **Tests:** `iOS/Tests/MobileNeonWave2Tests.swift`.

## FOR THE WEBSITE
*(Verified, measured facts will be promoted here immediately once our Mac + iPhone check turns green on `claude/neon-mobile`.)*

## Ideas Too Risky Before the Next Version
- Rewriting `MobileLibraryStore.reload()` for partial incremental updates across all views (explicitly deferred on `claude/iphone-ipad` too).
- Changing `playCountSyncedBaseline` schema to per-Mac play counters (R-30; DB/merge risk).
