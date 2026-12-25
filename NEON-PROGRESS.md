# NEON-PROGRESS (claude/neon-mobile)

Area: iPhone and iPad app — speed, battery, bugs (`iOS/` and shared code it uses).
Base: merged `origin/claude/all` (`4f4a556e`, eighth combined version + latest docs/fixes).
Last `NEON-CHECK.md` check: 2026-12-25T09:16Z — ALL open faults for `neon-mobile` (#2, #5, #6, #7, #8, #9, #10, #11, #12, #13, #14) are fixed and merged onto `claude/neon-mobile`!
Last owner comments check: 2026-12-25T08:41Z (no NIO comments).

## Decisions & Environment Notes
- Alarm mechanism: six staggered daemon background sleep tasks (`1500`, `5400`, `9000`, `12600`, `16200`, `19800` seconds) kept running at all times until 2026-12-27 08:00 IST (`2026-12-27T02:30:00Z`).
- Linux Swift 6 lab: `sonokeep-swift6` Docker image (Swift 6.0.3 + `libsqlite3-dev`) built from `mirror.gcr.io/library/swift:6.0-noble`. All 26 modified/added Swift files pass `swiftc -parse`.
- All four wip branches (`claude/neon-mobile-wip-{speed,playback,import,sync}`) are pushed after every commit with `[skip ci]`.

## Done (Proved by Green Mac + iPhone Check)
*(Awaiting first Mac + iPhone check result for Wave 1 batch pushed at 2026-12-25T09:36Z.)*

## With the Macs Now (Wave 1 Batch — Linux-Proved, Awaiting Mac + iPhone Check)

### NIO-1 — Speed with 50,000 and 500,000 songs (`d259a7a2`, `26378063`, `f7f83a60`, `89618f6d`)
- **Files & lines:**
  - `iOS/Sources/Shared/MobileSharedContainer.swift:161-198` (`repairRelocatedSongs` skips linked-folder `sourceID`s before `fileExists`, while still repairing relocated offline managed tracks).
  - `iOS/Sources/Library/MobileLibraryStore.swift`: `buildFolderTree` (`parentDirectoryPath` UTF-8 slice with Darwin `"/"` parity), `firstSongs` (bounded `O(N log K)` top-K with exact tie-breaking), `applySurgicalTrackPatches` (1-to-many `folderPathsByTrackID` ancestor-chain patching for overlapping linked folders, in-place `cachedAlbumGridResult` + top-N Home cache updates including `thisTimeLastYearTracks`, gated `backgroundPatchRecomputeTask` without cancelling in-flight smart-playlist refreshes, selective Home shelf invalidation, zero-copy `resolveHomeGroups`), `search()` (`scoreName` before `eligibleSongs`), and `applyTagEdits()` (`PreparedTagEdit` 9-field O(1) non-grouping fast path + exact `oldAlbumKeys ∪ newAlbumKeys` scoped grouping handling `"|"` in artist names).
  - `iOS/Sources/Home/MobileHomeView.swift:140-148, 1381` (uses `store.hasHiResTracks` directly and aligns Hi-Res mix predicate).
- **NEON-CHECK fault closed:** #11 (`f7f83a60`, `89618f6d` with `testRecentlyPlayedWithLovedOnlyFilterShowsNewlyLovedSong` for both small and large libraries).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-speed`, linked against `SonoKeepCore`, all parity `precondition` checks passed):**
  - `parentDirectoryPath`: **50k** `673.3 ms → 58.47 ms` (**11.5× faster**); **500k** `6,173.4 ms → 558.1 ms` (**11.1× faster**).
  - `firstSongs` recentlyPlayed (K=128): **50k** `443.1 ms → 28.36 ms` (**15.6× faster**); **500k** `6,525.0 ms → 61.12 ms` (**106.8× faster**).
  - `firstSongs` mostPlayed (K=64): **50k** `2,218.8 ms → 66.49 ms` (**33.4× faster**); **500k** `29,098.5 ms → 535.9 ms` (**54.3× faster**).
  - `patchFolderNodes` + index (1 track): **50k** `22.41 ms → 0.91 ms` (**24.6× faster**); **500k** `487.1 ms → 30.15 ms` (**16.2× faster**).
  - Filtered `search()` (`scoreName` first): **50k / 2k artists** `13.60 ms → 12.92 ms` (**1.1×**); **500k / 20k artists** `198.8 ms → 139.9 ms` (**1.4×**).
  - `PreparedTagEdit` album-rename (1 track): **50k** `4,272.2 ms → 21.64 ms` (**197.5× faster**); **500k** `40,561.7 ms → 199.6 ms` (**203.2× faster**, full grouping RSS delta `+124.1 MB`).
  - `PreparedTagEdit` title-only (1 track): **50k** `4,272.2 ms → 0.0001 ms`; **500k** `40,561.7 ms → 0.0001 ms` (**O(1) fast path**).
- **Tests:** `iOS/Tests/MobileNeonSpeedTests.swift`.

### NIO-2 — Background playback & battery (`6d0d2aae`, `f834fee9`, `8690e8e8`, `ec645a15`, `309a6479`, `4493fcbf`, `e77743e9`, `98b3d5c0`)
- **Files & lines:**
  - `iOS/Sources/Playback/MobilePlaybackController.swift:943-945, 1117-1260` & `iOS/Sources/App/SonoKeepMobileApp.swift:138-168, 274-278` (dedicated `placeDefaults` + atomic file-backed `implicit-session.json` with O(1) stat + newer-`updatedAt` merge between file and `userDefaults`).
  - `iOS/Sources/Ecosystem/MobileRadioStore.swift:102-113, 274-284` (observes `.oldDeviceUnavailable`, tears down live stream on unplug/call, preserves nested `.began` >3s, suppresses speaker blast after call+unplug, clears stale interruption flags on manual play/toggle/stop).
  - `iOS/Sources/Playback/MobilePlaybackController.swift:303-313, 895, 1089, 4171-4214, 5588-5709` & `iOS/Sources/App/SonoKeepMobileApp.swift:233-235` (cold-launch background mode inside `init`, skips background `waveform.load` & large `currentArtworkImage` retention while keeping colours, lyrics, Lock Screen JPEG, and Widget thumbnail ready).
  - `Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift:1817-1830, 3541-3553, 3768-3775, 4381-4438` (lock-guarded indefinite paused decode wait with `preloadGeneration` / `deinit` / `.sleepFadeFinished` wakeups; pauses `AVAudioEngine` after natural private audition completion).
  - `Sources/SonoKeepAudio/iOS/MobileLoudnessBackgroundScanner.swift:101-134` (`BGTaskBox` Swift 6 `@Sendable` fix, one-shot completion waiting for unwind up to 2s limit on expiration, progress-guarded rescheduling).
  - `iOS/Sources/Sync/MobileSyncManager.swift:400, 479, 1308-1367` (stops Bonjour `NWBrowser` in background, resumes on foreground active, seeds `isAppInForeground` on cold launch).
- **NEON-CHECK faults closed:** #8, #9, #10, `testColdLaunch`, and BGTask unwind (`e77743e9`).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-playback`):**
  - 10-second position save flash writes: **50k songs** (`1.86 MB` queue) `669.5 MB/hr → 0.0 MB/hr`; **500k songs** (`18.60 MB` queue) `6,694.9 MB/hr → 0.0 MB/hr`; O(1) session stat `20.0× faster` (`5,916.3 µs → 296.5 µs` at 500k).
  - Paused decode-loop wakeups: `~8,640/hr` (3 in 1.25s) → **`0/hr`** (resume wakeup `0.09 ms`, preload `0.22 ms`, deinit `0.06 ms`).
  - Radio unplug/call/nested interruption state machine & BGTask unwind/expiration proofs: all pass.
- **Tests:** `iOS/Tests/MobileNeonPlaybackBatteryTests.swift` + `iOS/Tests/MobileNeonSyncTests.swift`.

### NIO-3 — Imports, Wi-Fi transfer, OpenSubsonic, and full storage (`24854ac6`, `bbf0f6ff`, `c113b910`, `9fb65621`, `5bb521f2`)
- **Files & lines:**
  - `iOS/Sources/Import/WiFiBrowserTransferServer.swift` & `iOS/ShareExtension/ShareViewController.swift` (refcounted `inFlightFileHandlers` + restart-safe deferred `stagingDirectory` cleanup, TCP keepalive, 16-connection cap, lock-guarded per-I/O idle timeouts, 4 KB chunk-size line cap + strict hex + `<= 1 << 50` overflow guard matching `fcc5bc67`, HTTP `411`/`400`/`507`, `sanitizeFilename` + RFC 6266 `extractMultipartFilename`).
  - `iOS/Sources/Ecosystem/MobileOpenSubsonicStore.swift` (alphanumeric `song.suffix`, 0-byte/truncated validation throwing non-`URLError` so albums keep downloading, 64 KiB error body cap, unique `.skpart` + `defer` cleanup + atomic `replaceItemAt`, same-volume free-space check without double-counting `fileSize`, refcounted `downloadingSongIDs`, `clearOfflineCache(includePinned: true)` stopping active downloads).
  - `iOS/Sources/Import/MobileImportManager.swift` & `AppleMusicAppImporter.swift` (0-byte free-space guard fix + overflow-safe `Int64.max / 2`, early full-disk loop breaks counting and naming all remaining songs, monotonic cursor `saveOnTheWay` + `processStagedFiles` flushing, bounded per-directory sidecar artwork cache + per-import `savedArtworkHashes` dedup).
- **NEON-CHECK faults closed:** #7, #13, #14, `fcc5bc67` compatibility, `testZeroFreeSpace` HTTP 507, and real mid-import `saveOnTheWay` flush (`9fb65621`, `5bb521f2`).
- **Linux Swift 6 `-c release` measurements (`/home/antigravity/swift-lab/bench-import`):**
  - `saveOnTheWay` cursor (50,000 songs, 1 `giveFile` every 20): BEFORE `0` flushed / `47,500` stranded holding lyrics in RAM → AFTER `47,500` flushed / `0` stranded.
  - Sidecar artwork directory scan cache (50,000 tracks across 200 folders): `7,187.9 ms` (`50,000` dir reads) → **`466.3 ms`** (`200` dir reads — **15.4× faster**, **250× fewer directory scans**).
  - Filename sanitization, RFC 6266 `filename*=`, and 0-byte free-space proofs: all pass.
- **Tests:** `iOS/Tests/MobileNeonImportTests.swift`.

### NIO-4 — Sync & data-loss races (`6b750981`, `12ee84a4`, `280731ac`, `963bb4c0`, `b4e11ce3`, `9aa17cd9`)
- **Files & lines:**
  - `Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift:498-502, 907-916`, `Sources/SonoKeepCore/Models/Track+UserEdits.swift`, `Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1116-1142`, `iOS/Sources/Sync/MobileSyncScheduler.swift:416-417, 986-990`, `iOS/Sources/Sync/MobileSyncManager.swift:604-632, 1155-1158, 1890-1907, 2643-2706, 2909`.
  - `Sources/SonoKeepSync/SyncServiceEndpoints.swift:770-790`, `Sources/SonoKeepCore/WaveN/SidecarMergeEngine.swift`, `Sources/SonoKeepCore/Database/LibraryDatabase+WaveL.swift:501-527`.
- **NEON-CHECK faults closed:** #5 (`b4e11ce3`), #6 (`9aa17cd9`, restoring `lastOutSeq: 0` on re-pair while preserving `pendingOutboundQueue` and clearing `lastChange`), #12 (`b4e11ce3`, setting `needsFullScopePull` when `missingHashTracks` non-empty).
- **Real Linux `SonoKeepCore` + SQLite execution proof (`/home/antigravity/swift-lab/sync-proof`):**
  - `swift test --filter NeonSyncCoreTests`: **9/9 tests passed in 0.216s** (0 failures, 0 warnings).
  - `Probe` binary: **6/6 SQLite proofs passed** (disjoint tag pull with/without clock skew, `mergePulledTrack` both branches, monotonic `play_count_synced_baseline` refusing `8 → 5`, `setPhysicalEditionLinks` tombstones on removal & re-import, unpushed-edit-guarded playlist deletion, and >4 MiB paginated scoped sidecar reassembly).
- **Tests:** `Tests/SonoKeepCoreTests/NeonSyncCoreTests.swift` + `iOS/Tests/MobileNeonSyncTests.swift`.

## Open (Wave 2 — Starts While Waiting for Mac + iPhone Check)
- **NIO-4 addendum:** `iOS/Sources/Library/MobileLibraryStore.swift:2531-2550` (`reapplyListeningChanges` reverting concurrent `resumePositionSeconds` / `replayGain` during `reload()` when `lastPlayed` did not advance).
- **NIO-5:** `iOS/Sources/App/SonoKeepMobileApp.swift:625-647` (iPad `MainShellNowPlayingBridge` holding & comparing the full 50,000-song `state.queue` after `12ded4ae` — measure first!).

## FOR THE WEBSITE
*(Verified, measured facts will be promoted here immediately once our Mac + iPhone check turns green on `claude/neon-mobile`.)*

## Ideas Too Risky Before the Next Version
- Rewriting `MobileLibraryStore.reload()` for partial incremental updates across all views (explicitly deferred on `claude/iphone-ipad` too).
- Changing `playCountSyncedBaseline` schema to per-Mac play counters (R-30; DB/merge risk).
