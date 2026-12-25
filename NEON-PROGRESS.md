# NEON Progress — Mac Speed (`claude/neon-speed`)

Updated: 2026-12-25T13:35:00Z (merged `origin/claude/all` at `64d34fe9`).
Goal: Mac app speed (clicks/keys/observation, launch, memory/caches/leaks, battery/idle timers, lists/scrolling/artwork).

## Sent to Macs for Verification (Testing — awaiting Mac + iPhone check result)

### Battery & Idle Wakeups (`NSP-4` — all NEON-CHECK faults #17, #81 resolved)
- `2822189f`, `4a302117` — Hold Bench 166 Hz timer (`Sources/SonoKeepAudio/WaveM/BenchProbing.swift`, `Sources/SonoKeepUI/WaveM/HoldBenchView.swift`, `Tests/SonoKeepAudioTests/NeonBenchTimerTests.swift`, `Tests/SonoKeepAudioTests/BenchHoldEndsWithTheSongTests.swift`):
  - Suspends `BenchWorker` 6 ms timer when paused, stopped, held, blind-tested, or occluded while preserving `channels`, `held`, `history`, `epoch`; `reset()` releases held channels on next song / seek (Fault #81).
  - Linux Swift 6 Docker proof (`sonokeep-swift6:latest`, verbatim `BenchProbing.swift`): held/paused/hidden wakeups **167/s → 0/s**; `BenchHoldEndsWithTheSongTests` failed 3/4 before, **8/8 passed** after.
- `975ebf07`, `de1d319b` — Covered vinyl, sleep timer, and work strip (`Sources/SonoKeepUI/Player/TheaterModeView.swift`, `TransportBarView.swift`, `OpenReelStage.swift`, `RunningWorkStrip.swift`, `Tests/SonoKeepUITests/NeonBatterySpeedTests.swift`):
  - Embedded Theater mounts `ListeningWindowVisibility` (`hitTest -> nil`, `.allowsHitTesting(false)`) and gates vinyl/stages on `!theaterPresented && !showsMusicWorkspace`.
  - `SleepTimerTickSchedule` aligns ticks to exact minute rollovers while `rem > 60s`, then 1s down to `targetDate`; Linux Swift 6 Docker proof: 60-minute countdown **3,601 → 120 ticks** (first 59m: **3,540 → 59 ticks**, **60× reduction**), exact `2m → 60s → 59s` rollover.
- `ca45db2f`, `37f40c53` — Closed mini-players & Quick Peek HUD (`Sources/SonoKeepUI/Player/MenuBarMiniPlayerView.swift`, `QuickPeekHUDController.swift`):
  - Detaches closed `MenuBarMiniPlayerController` popover (`popoverDidClose`), `FloatingMiniPlayerController` content (after `orderOut(nil)`, preserving frame/dock/style and still updating open panels hidden via ⌘H — Fault #17), and `QuickPeekHUDController` content on `dismiss()`.

### Clicks, Select All, Ratings, Song Lists & Large-Library Lookups (`NSP-1` — all NEON-CHECK faults #20, #44, #45, #63, #66, #80, #89 resolved)
- `c7c789b4`, `fd01c61c` — Virtualized `rowIndexes` & `trackTotals` (`Sources/SonoKeepCore/Database/LibraryDatabase+TrackRows.swift`, `VirtualizedTrackStore.swift`, `Tests/SonoKeepCoreTests/NeonCoreSpeedTests.swift`):
  - Small target sets (`<= 2,000`) use indexed `rows(of:)` + cached `[Int64]` `orderedRows`; large sets (`> 2,000`, e.g. Select All) use a single covering scan without 1,000 chunked `IN` queries (Fault #66); `trackTotals` uses covering index `idx_tracks_source_totals`.
  - Linux Swift 6 release Docker proof (real `LibraryDatabase+TrackRows.swift`):
    - **50,000 songs**: jump to 1 song **121.01 ms → 0.20 ms** (607×); Select All remap **321.20 ms → 32.50 ms** (9.9×); `trackTotals` whole **12.88 ms → 7.48 ms** (1.7×), source **4.69 ms → 2.63 ms** (1.8×).
    - **500,000 songs**: jump to 1 song **1,451.23 ms → 0.70 ms** (2,064×); Select All remap **4,366.22 ms → 338.40 ms** (12.9×); `trackTotals` whole **128.43 ms → 73.24 ms** (1.8×), source **48.88 ms → 31.88 ms** (1.5×).
- `bdf26940` — `AppState.selectedTracks`, `StatusBarView`, `MenuBarModel` (`Sources/SonoKeepUI/State/AppState.swift`, `StatusBarView.swift`, `MenuBarModel.swift`, `Tests/SonoKeepUITests/NeonClicksSpeedTests.swift`):
  - Filters cached tracks before raw big-endian UUID byte sort, keys caches by `selectionRevision`, clears caches on empty selection / `forgetSelectionAndFilters()`, caches `MenuBarModel` selection-derived properties.
  - Linux Swift 6 `-O` Docker proof (100% order parity): **50,000 selected** **2,101.44 ms → 2.06 ms** (1,019×); **500,000 selected** **28,552.53 ms → 5.41 ms** (5,277×).
- `67db8f88`, `dd035d9e` — 500k queue hydration/rating membership, `UndoManager` cycles, tab/filter batching, hydration coalescing (`Sources/SonoKeepUI/State/AppState.swift`, `StatusBarView.swift`, `NeonUndoDepthTests.swift`, `NeonSecondWindowTests.swift`):
  - Revision-guarded queue hydration, lazy `queueTrackIDSet()`, bounded `queueTracksByID` (>2,000), `queueTracksByID.keys` cache pinning, `[weak undoManager]` in rating/loved undo (keeping unlimited undo depth — Fault #20), coalesced `ensureAllTracksHydratedIfNeeded()` (Fault #47 `AppState` half), reset `lastLibraryRefreshKind` after publish (Fault #44).
  - Linux Swift 6 `-O` Docker proof: **50,000 queue** hydration batch **13.98 ms → 0.010 ms** (1,396×), rating upsert warm **54.90 ms → 0.007 ms**; **500,000 queue** hydration batch **225.55 ms → 0.002 ms** (>130,000×), cache pin **234.01 ms → 0.34 ms** (684×).
- `bc30885e`, `fe2ef049`, `381e02e8` — Song table selection sync, zero-copy IDs, `StarRatingCellView` cache, virtualized rating/love fast path, hidden subtitle totals gate, Home hero-only track update (`TrackTableView.swift`, `AppState.swift`, `MainWindowView.swift`, `StudioState.swift`, `MacHomeView.swift`, `InlineEditKeepsRowsAndSongsTogetherTests.swift`):
  - Fixed Faults #45, #80 (inline edit deferred reload/selection sync), and #89 (marks arriving during inline edit).

## Open (In Progress on WIP Branches — Waiting to Merge After Remaining Faults Finish)
- `claude/neon-speed-wip-launch-lists`:
  - Fault #21 (`4457e644`, AlbumGridCard edge ink) and Fault #46 (`247b8a07`, `LocalAlbumNotesStore` away drive) FIXED & pushed.
  - Remaining: Fault #47 (`ColumnBrowserView` extra facets without full hydration), Fault #48 (smooth `.text -> .thumbnails` switch), Fault #49 (`PressingForensicsView` vault ledger task).
  - Measured on WIP (Linux Swift 6 `-c release`, awaiting Mac check): `fetchSidebarFacts` 500k **413.17 ms → 0.22 ms** (1,912×), `LocalAlbumNotesStore.init` (1k notes) **16.21 ms → 0.007 ms** (2,316×), Column Browser 50k OFFSET loop **24,079 ms → 668 ms** (36×).
- `claude/neon-speed-wip-memory`:
  - Faults #18/#19 (`f29e7d52`), `UndoManager` retain cycles (`dbe59bfe`), Audio Unit panel/observer leak (`72968727`), `AlbumGridViewModel` zero-copy (`9088354c`, 45k albums **92.35 ms → 0.002 ms**) written & pushed.
  - Remaining: Fault #79 & #65 (read missing queue album metadata from SQLite before Shuffle Albums in >10k libraries + `NeonShuffleAlbumsLargeQueueTests.swift`).

## Ideas Too Risky Before the Next Version
- Re-architecting `AppState` into `@Observable` macro or splitting all `@Published` properties across dozens of sub-stores (too broad before the next version; targeted observation/cache fixes give most of the gain safely).
- Replacing `AppState.tagTransactions` eager loading (`fetchTagTransactions(limit: 100)`) requires careful coordination with 3 existing test suites expecting immediate `.snapshots` after commit/relaunch; deferred until after current Mac check is green.
- Touching `AudioPlaybackEngine.swift` paused reader loop / `renderEventTimer` / `sleepCountdownTimer` deferred to coordinate cleanly with `claude/neon-audio`.

## FOR THE WEBSITE
*(All numbers below are measured in Linux Swift 6 `-O` / `-c release` standalone proofs against the real SonoKeep logic; marked awaiting real Mac CI verification until our Mac check completes green.)*
- **Jumping to the playing song in 500,000 songs (Mac):** 1,451 ms before, 0.70 ms now (50,000 songs: 121 ms → 0.20 ms) — measured with `LibraryDatabase+TrackRows.swift` in Swift 6 release build (awaiting Mac check).
- **Select All in 500,000 songs (Mac):** fallback selection resolution dropped from 28,552 ms to 5.4 ms (50,000 songs: 2,101 ms → 2.1 ms) — measured in Swift 6 release build (awaiting Mac check).
- **500,000-song queue hydration & pinning (Mac):** hydration batch check dropped from 225.6 ms to 0.002 ms and cache pinning from 234.0 ms to 0.34 ms — measured in Swift 6 release build (awaiting Mac check).
- **Battery when paused, frozen, or hidden (Mac):** Hold Bench drops from 167 wakeups/sec to 0 wakeups/sec when paused, frozen, or hidden (measured with verbatim `BenchProbing.swift` in Swift 6); sleep timer ticks over 1 hour drop from 3,601 to 120 (60× fewer ticks in the first 59 minutes, measured with verbatim `SleepTimerTickSchedule` in Swift 6; awaiting Mac check).
