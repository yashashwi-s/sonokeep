# NEON-PROGRESS (claude/neon-mobile)

Area: iPhone and iPad app — speed, battery, bugs (`iOS/` and shared code it uses).
Base: merged `origin/claude/all` (`5c93aae4`, eighth combined version, 2026-12-25T08:42Z).
Last `NEON-CHECK.md` check: 2026-12-25T08:41Z (addressed Fault #2 below by recording exact file, line, wip commit, and proof status for every finding, and kept `79356425` plain-English board wording).
Last owner comments check: 2026-12-25T08:41Z (no NIO comments).

## Decisions & Environment Notes
- Alarm mechanism: six staggered background sleep tasks (`1500`, `5400`, `9000`, `12600`, `16200`, `19800` seconds) kept running at all times until 2026-12-27 08:00 IST (`2026-12-27T02:30:00Z`).
- Linux Swift 6 lab: `sonokeep-swift6` Docker image (Swift 6.0.3 + `libsqlite3-dev`) built from `mirror.gcr.io/library/swift:6.0-noble`; used for `swiftc -parse`, standalone `-c release` 50,000 / 500,000 song benchmarks, and real `SonoKeepCore` SQLite execution proofs.
- All four worktree wip branches (`claude/neon-mobile-wip-{playback,import,speed,sync}`) are pushed to `origin` after every commit with `[skip ci]` so no work is ever stranded locally.
- Overlap checks: verified against `origin/claude/all` (`5c93aae4`), `origin/claude/iphone-ipad` (`333320e3`, incl. `fcc5bc67`, `24ddcf03`, `2ff08ee9`, `12ded4ae`, `3dbd50c1`, `89e9da11`), and `origin/claude/sound-library` (`8e6898d7`, incl. `bca9dfc4`..`c6c0c6cf`). Skipped already-fixed playlist/queue redraw items (`89e9da11`, `12ded4ae`, `3dbd50c1`).

## Done (Proved by Green Mac + iPhone Check)
*(None yet — first full batch is rebasing onto `5c93aae4` and finishing final verification before pushing without `[skip ci]` to trigger the real Mac + iPhone check.)*

## Written on WIP Branches (Linux-Proved, Awaiting Final Merge & Mac + iPhone Check)

### NIO-1 — Speed at 50,000 songs (`claude/neon-mobile-wip-speed`: `d259a7a2`, `26378063`)
- **Launch linked-folder probe storm:** `iOS/Sources/Shared/MobileSharedContainer.swift:161-198` (`repairRelocatedSongs` called `fileExists` on every linked-folder track before skipping via `linkedFolders`). Fixed in `d259a7a2` by skipping linked-folder `sourceID`s up front (still repairing relocated offline managed tracks).
- **Folder tree & Home top-K launch work:** `iOS/Sources/Library/MobileLibraryStore.swift:3845-3848` (`URL(fileURLWithPath:)` 50k times in `buildFolderTree`) and `:1817-1832` (`firstSongs` 4× full `O(N log N)` sorts). Fixed in `d259a7a2` with pure string parent-path slicing and bounded `O(N log K)` top-K preserving tie-breakers.
- **Main-thread full-library work on hearts, ratings, plays, pauses, search filters, and tag edits:**
  - `iOS/Sources/Library/MobileLibraryStore.swift:2477-2812, 3998-4046` (`applySurgicalTrackPatches` walked all 50k folder entries, rebuilt `foldersByPath`, cleared `cachedAlbumGridResult`, wiped all Home shelves twice, and spawned 3× full-library background sorts even on `resumePosition`-only pauses). Fixed in `26378063` with 1-to-many `folderPathsByTrackID` ancestor-chain patching (overlapping-folder safe), in-place `cachedAlbumGridResult` patching, selective Home invalidation, and gated background recomputes (without cancelling an in-flight smart-playlist refresh).
  - `iOS/Sources/Library/MobileLibraryStore.swift:2209` (filtered `search()` ran `eligibleSongs(members)` before `scoreName(title)`). Flipped in `26378063`.
  - `iOS/Sources/Library/MobileLibraryStore.swift:2851-2890` (`PreparedTagEdit` ran full-library `AlbumGrouper.group(tracks: library.all)` for single-song edits). Fixed in `26378063` with 9-field non-grouping fast path + exact `oldAlbumKeys ∪ newAlbumKeys` scoped grouping.
  - `iOS/Sources/Home/MobileHomeView.swift:140-148, 1381` (redundant 50k `hasHiResTracks` task). Fixed in `26378063` using `store.hasHiResTracks` and aligning line 1381.
- **Tests:** `iOS/Tests/MobileNeonSpeedTests.swift` (rebasing onto `5c93aae4` and running 50k/500k Swift 6 benchmark now).

### NIO-2 — Background playback & battery (`claude/neon-mobile-wip-playback`: `6d0d2aae`, `f834fee9`, `8690e8e8`, `ec645a15`, `309a6479`; Bonjour stop on `claude/neon-mobile-wip-sync`: `98b3d5c0`)
- **`placeDefaults` isolation dead in production + App Group `UserDefaults` 50k queue bloat:** `iOS/Sources/Playback/MobilePlaybackController.swift:943-945, 1117-1260` & `iOS/Sources/App/SonoKeepMobileApp.swift:138-168, 274-278`. Fixed in `6d0d2aae` (dedicated `placeDefaults` + atomic file-backed `implicit-session.json` with O(1) stat + legacy migration).
  - *Linux Swift 6 `-c release` proof (`/home/antigravity/swift-lab/bench-playback`):* 50,000 songs = `1.86 MB` JSON (`669.5 MB/hr` flash rewrites every 10s → `0.0 MB/hr`); 500,000 songs = `18.60 MB` JSON (`6,694.9 MB/hr` → `0.0 MB/hr`, O(1) stat `20.0×` faster: `5,916.3 µs` → `296.5 µs`).
- **Internet Radio spontaneous reconnect / speaker blast / nested interruption >3s:** `iOS/Sources/Ecosystem/MobileRadioStore.swift:102-113, 274-284`. Fixed in `f834fee9` (without altering `InternetRadioPlayer.reconnect()` for Mac/server-EOF).
  - *Linux Swift 6 state-machine proof:* all 3 scenarios fail before and pass after.
- **Background full-file spectral waveform decoding, UI artwork/palette/lyrics retention, and cold-launch background mode:** `iOS/Sources/Playback/MobilePlaybackController.swift:303-313, 895, 1089, 4171-4214, 5588-5709` & `iOS/Sources/App/SonoKeepMobileApp.swift:233-235`. Fixed in `8690e8e8` (keeping Lock Screen/CarPlay/Widget artwork and foreground scrub-loupe waveform intact).
- **Paused decode-loop 2.5 Hz wakeups, idle ABX `AVAudioEngine`, and loudness `BGProcessingTask` completion/rescheduling:** `Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift:1817-1830, 3541-3553, 3768-3775, 4381-4438` & `Sources/SonoKeepAudio/iOS/MobileLoudnessBackgroundScanner.swift:101-134`. Fixed in `ec645a15`.
  - *Linux Swift 6 `-c release` proof:* paused wakeups drop from `~8,640/hr` (3 in 1.25s) to `0/hr` (wakeup latency `0.09 ms` resume, `0.22 ms` preload, `0.06 ms` deinit); BGTask expiration completes once with `false` + reschedules, `scanned == 0` does not infinite-loop.
- **Bonjour `NWBrowser` staying active in background + cold-launch `isAppInForeground`:** `iOS/Sources/Sync/MobileSyncManager.swift:400, 479, 1308-1367`. Fixed in `98b3d5c0` (with foreground resume guard).
- **Tests:** `iOS/Tests/MobileNeonPlaybackBatteryTests.swift` (Skeptic-reviewed, blockers fixed in `309a6479`, rebasing onto `5c93aae4`).

### NIO-3 — Imports, Wi-Fi transfer, OpenSubsonic, and full storage (`claude/neon-mobile-wip-import`: `24854ac6`, `bbf0f6ff`, `c113b910`)
- **Wi-Fi transfer staging deletion race, idle timeouts, keepalive, connection cap, chunked bounds, HTTP 411/507, filename sanitization & multipart parsing:** `iOS/Sources/Import/WiFiBrowserTransferServer.swift:480-483, 549-550, 658-683, 926-976, 1023-1045, 1161-1278, 1425-1755` & `iOS/ShareExtension/ShareViewController.swift:493-500`. Fixed in `24854ac6`.
  - *Linux Swift 6 `-c release` proof (`/home/antigravity/swift-lab/bench-import`):* `"A%2FB.flac"` (`B.flac` → `A%2FB.flac`), `"/"` (`/` → `upload.audio`), `""` (CWD basename → `upload.audio`), quoted `;` (`"Bach` → `Bach; Partita.flac`), RFC 6266 `filename*=` precedence.
- **OpenSubsonic 0-byte/truncated cache commit, `.skpart` leak, destructive replace, `song.suffix` path traversal, 64 KiB error cap, free-space guard, refcounted `downloadingSongIDs`, `clearOfflineCache(includePinned: true)` stopping downloads:** `iOS/Sources/Ecosystem/MobileOpenSubsonicStore.swift:925-1048, 1246-1269, 1305-1476`. Fixed in `bbf0f6ff`.
- **Zero-free-space (`0` bytes) guard inversion, runaway full-disk loops, `saveOnTheWay` sliding-window stranding, and O(N²) sidecar artwork scan:** `WiFiBrowserTransferServer.swift:285-296`, `MobileImportManager.swift:324-336, 593-624, 1549-1772, 2108-2155, 2565-2663`, `ShareViewController.swift:173-177, 392-400`, `AppleMusicAppImporter.swift:297-300`. Fixed in `c113b910`.
  - *Linux Swift 6 `-c release` proof:* `resolve(0,0)` (`nil` → `0`), `saveOnTheWay` on 50,000 songs with 1 `giveFile`/20 (`0` flushed & `47,500` stranded → `47,500` flushed & `0` stranded), sidecar artwork scan across 50,000 tracks in 200 folders (`7,187.9 ms` / `50,000` dir reads → `466.3 ms` / `200` dir reads, **15.4× faster**).
- **Tests:** `iOS/Tests/MobileNeonImportTests.swift` (applying Skeptic fixups & rebasing onto `5c93aae4`).

### NIO-4 — Sync & data-loss races (`claude/neon-mobile-wip-sync`: `6b750981`, `12ee84a4`, `280731ac`, `963bb4c0`)
- **Disjoint tag edit overwrite on iPhone pull & transfer commit + monotonic `play_count_synced_baseline` + unawaited ack persistence:** `Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift:498-502, 907-916`, `Sources/SonoKeepCore/Models/Track+UserEdits.swift`, `Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1116-1142`, `iOS/Sources/Sync/MobileSyncScheduler.swift:986-990`, `iOS/Sources/Sync/MobileSyncManager.swift:1890-1907`. Fixed in `6b750981`.
- **Paginated scoped sidecar upload dropping `PhysicalEdition` across pages + `setPhysicalEditionLinks` link tombstones:** `Sources/SonoKeepSync/SyncServiceEndpoints.swift:770-790`, `Sources/SonoKeepCore/WaveN/SidecarMergeEngine.swift`, `Sources/SonoKeepCore/Database/LibraryDatabase+WaveL.swift:501-527`. Fixed in `12ee84a4`.
- **Playlist sync TOCTOU races (`putBackIntoPlaylists`, smart playlist upsert, unpushed-edit-guarded remote playlist delete), missing-hash silent drop, and re-pair `lastOutSeq` replay:** `Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift`, `iOS/Sources/Sync/MobileSyncManager.swift:581-613, 1132-1154, 2643-2706, 2909`, `iOS/Sources/Sync/MobileSyncScheduler.swift:416-417`. Fixed in `280731ac`.
- **Tests:** `Tests/SonoKeepCoreTests/NeonSyncCoreTests.swift` and `iOS/Tests/MobileNeonSyncTests.swift` (rebasing onto `5c93aae4` and running real Linux `SonoKeepCore` SQLite execution proof now).

## Open
- **NIO-4 addendum:** `iOS/Sources/Library/MobileLibraryStore.swift:2531-2550` (`reapplyListeningChanges` reverting concurrent `resumePositionSeconds` / `replayGain` during `reload()` when `lastPlayed` did not advance) — queued right after `wt-speed` merges to avoid conflicts on `MobileLibraryStore.swift`.
- **NIO-5:** `iOS/Sources/App/SonoKeepMobileApp.swift:625-647` (iPad `MainShellNowPlayingBridge` still holding & comparing the full 50,000-song `state.queue` after `12ded4ae`) — queued for Wave 2, to be measured first.

## FOR THE WEBSITE
*(Facts will be promoted here only after the real Mac + iPhone check is green on `claude/neon-mobile` alongside the Linux Swift 6 measurements.)*

## Ideas Too Risky Before the Next Version
- Rewriting `MobileLibraryStore.reload()` for partial incremental updates across all views (explicitly deferred on `claude/iphone-ipad` too).
- Changing `playCountSyncedBaseline` schema to per-Mac play counters (R-30; DB/merge risk).
