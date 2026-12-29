# NEON Progress — Mac Speed (`claude/neon-speed`)

Updated: 2026-12-29T11:26:30Z (merged `origin/claude/all` at `4989b28e`, `origin/claude/neon-speed-wip-launch-lists` at `1e8d8d92`, `origin/claude/neon-speed-wip-memory` at `2407e583`).

## Done (Merged into `origin/claude/all`, Green on Mac & iPhone)
- **NSP-1 (Clicks, Select All, ratings, song lists, inline edit)**: `c7c789b4`, `bdf26940`, `67db8f88`, `bc30885e`, `fe2ef049`, `fd01c61c`, `dd035d9e`, `381e02e8`, `ed657f5f` — green on Mac & iPhone (`35302e0e` / `4989b28e`).
  - 500k jump-to-song `rowIndexes`: 1,451.23 ms → 0.70 ms (50k: 121.01 ms → 0.20 ms); 500k Select All `rowIndexes`: 4,366.22 ms → 338.40 ms.
  - 500k `selectedTracks` fallback: 28,552.53 ms → 5.41 ms (50k: 2,101.44 ms → 2.06 ms).
  - 500k queue hydration batch: 225.55 ms → 0.002 ms; cache pin: 234.01 ms → 0.34 ms.
  - Fixed macOS 26 `TrackTableView.startInlineEdit` cancelling active field editor (`ed657f5f`, fixed both `InlineEditKeepsRowsAndSongsTogetherTests` and `InspectorEditTests`).
- **NSP-4 (Battery wakeups when paused/frozen/hidden)**: `2822189f`, `975ebf07`, `ca45db2f`, `de1d319b`, `37f40c53`, `4a302117` — all tests green on Mac & iPhone (1 real-Mac visual check on hidden mini player noted in board).
  - Hold Bench timer when paused/frozen/hidden: 167/s → 0/s; `BenchHoldEndsWithTheSongTests` 8/8 green.
  - Sleep timer 60-min countdown: 3,601 → 120 ticks (first 59m: 3,540 → 59 ticks, 60× reduction).

## Sent to Macs for Verification (Part 1 Hand-In — Linux Core 39/39 Green)
- **NSP-2 & NSP-5 (`wip-launch-lists`, merged `b27608a3`)**: `d5ff54cb`, `51acfcb1`, `ba1281ce`, `63d4ffe4`, `4457e644`, `247b8a07`, `9f36aede`, `23402cdf`, `1e8d8d92`.
  - Resolved `LibraryDatabase.swift` keeping `sortIndexesForThisSystem(handle)` before `loadSchemaCatalog(handle)`, and `VirtualTagEngine.swift` combining iterative stack traversal with `referencedIdentifiers` / `referencesCustomFields`.
  - Linux Swift 6 `-c release` proofs: 500k `fetchSidebarFacts` 413.17 ms → 0.22 ms (1,912×); `LocalAlbumNotesStore.init` (1k notes) 16.21 ms → 0.007 ms (2,316×); 500k custom column browser facet `custom:pressing` 22.93 ms vs 15,595 ms (+821.6 MB RAM saved); 50k OFFSET loop 14,766 ms → 3.90 ms (3,786×).
- **NSP-3 (`wip-memory`, merged `1922623c`)**: `dbe59bfe`, `72968727`, `7ab7dcda`, `9088354c`, `f29e7d52`, `2407e583`.
  - Resolved `AppState+TagWritingAndSnapshots.swift` (5 places per `NEON-CHECK.md`): kept all `neon-safety` Undo/Redo safety logic (`TagUndoBinding`, `inFlightRedo`, `FileOrganizer`, `RedoReofferState`) with `[weak undoManager]` across all outer, reoffer, and async `Task` closures.
  - Linux Swift 6 `-c release` proofs: 45k-album `AlbumGridViewModel` (`collapseEditions == false`) 92.35 ms → 0.0017 ms (54,000×); 500k `PlayQueueManager` `replaceQueue + rate 1 song` 196.41 ms → 0.009 ms; 30-track Shuffle Albums missing-meta fetch at end of 500k DB: 1.29 ms.
- Linux Core suite verification on merged `1922623c`: **39/39 tests passed** (`NeonAlbumNotesAwayTests`, `NeonCoreLaunchSpeedTests`, `NeonCoreSpeedTests`, `NeonExtraFacetSpeedTests`, `NeonQueueMemoryTests`, `QueueAndAutoDJTests`, `QueueRandomOrderTests`, `QuickAnswerTests`, `SmartPlaylistEvaluatorTests`, `VirtualTagEngineTests`).

## Open (Parts 2, 3, 4 — Starting Now)
- **Part 2 (`NSP-6`)**: Side-by-side Linux Swift 6 `-c release` benchmark comparing Store `a45563e9` vs `HEAD` (`claude/all` + Part 1) at **50,000, 200,000, and 500,000** synthetic songs across library load, search, every sort order, filters, sections, queue changes, and row reads; repair every regression vs `a45563e9` or >16 ms main-thread stall.
- **Part 3 (`NSP-7`)**: 24-hour playback memory growth, thousands of covers, opening/closing windows, lingering observers/tasks/timers — prove and fix with counting tests.
- **Part 4 (`NSP-8`)**: `EXPLAIN QUERY PLAN` for every SQL query in the app, repeated `sqlite3_prepare_v2` in hot loops, and needless transactions — fix code-level statement/transaction waste and document index proposals below without changing DB schema.

## Store (`a45563e9`) vs Current (`claude/neon-speed`) Benchmark Table (50k / 200k / 500k Songs)
*(In progress — Part 2 benchmark running now.)*

## Database Index Proposals (For Next Format Version — Schema Untouched)
*(In progress — Part 4 `EXPLAIN QUERY PLAN` audit running now.)*

## Ideas Too Risky Before the Next Version
- Re-architecting `AppState` into `@Observable` macro or splitting all `@Published` properties across sub-stores.
- Adding new SQLite indexes / changing schema version (recorded as proposals above instead).

## FOR THE WEBSITE
- **Jumping to the playing song in 500,000 songs (Mac, proved green on Mac & iPhone in `claude/all`):** 1,451 ms before, 0.70 ms now (50,000 songs: 121 ms → 0.20 ms) — measured with `LibraryDatabase+TrackRows.swift` in Swift 6 release build.
- **Select All in 500,000 songs (Mac, proved green on Mac & iPhone in `claude/all`):** fallback selection resolution dropped from 28,552 ms to 5.4 ms (50,000 songs: 2,101 ms → 2.1 ms) — measured in Swift 6 release build.
- **Battery when paused, frozen, or hidden (Mac, tests green on Mac & iPhone in `claude/all`):** Hold Bench drops from 167 wakeups/sec to 0 wakeups/sec when paused, frozen, or hidden; sleep timer ticks over 1 hour drop from 3,601 to 120 (60× fewer in the first 59 minutes).
- *(Awaiting Mac & iPhone check for Part 1: 500k sidebar check 413 ms → 0.22 ms; 45k-album grid refresh 92.4 ms → 0.002 ms; 500k custom column browser facets 15,595 ms → 22.9 ms with 821 MB RAM saved.)*
