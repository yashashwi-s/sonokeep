# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: merged `origin/claude/all` (`7518292e` / Fifteenth version `4989b28e`, green on Mac and iPhone) on 2026-12-29T11:25Z.
Prior Dec 25 work (`983b938b`) was joined into `origin/claude/all` (`f14e435d` -> `4989b28e`) and passed all tests on Mac and iPhone.
Checked `origin/claude/neon-check:NEON-CHECK.md` (2026-12-29T11:23Z):
- Open faults for `neon-library`: **#85** (two profiles sharing one drive), **#96** (`mergeTranscodeTags` preserving library-only loudness/peak/lyrics & `hasLegacyMetadataGuard` edits), **#97** (`applyPushedTagEdits` single localized tag-edit history row per sync).
- 29 Dec priority queue:
  1. Repair **#85**, **#96**, **#97** and hand in `claude/neon-library-wip-sync` for Mac + iPhone CI.
  2. **1.0 → 1.1 Store Upgrade Stress Lab** (`a45563e9` and `a45563e9~1`, small + 200,000 songs, full row comparison + thousands of crash/ENOSPC/corrupt/concurrent-start runs).
  3. **Randomized Model Tests** for scan, move, rename, Trash, and undo (thousands of steps, all scripts, dual Unicode spellings, nested folders, vanishing drives).
  4. **200,000-file Scan Profiling & Top-3 Speedups** (per-step timings, optimize the three slowest steps).

## Done (commit, proof — joined into `origin/claude/all` `4989b28e`, green on Mac & iPhone)

### Area 1 — Speed (`NLB-1`)
- `85684e48` + `1f195aed` (`Sources/SonoKeepCore/Analytics/CollectionIntelligence.swift:662,691,732`; test `Tests/SonoKeepCoreTests/CollectionIntelligenceTests.swift`): eliminate quadratic CoW dictionary/array copying and repeated album-artist normalization in `CollectionFormatSummary.build`, `ClassicalRepertoireIndex.build`, and `CollectionInsightsAggregator.compute`; fixes NEON-CHECK #54 and #64.
  - Linux Swift 6 `-c release` proof (median of 5 runs, bit-for-bit identical output digests):
    - `CollectionFormatSummary.build` on **50,000 songs**: **460.41 ms -> 68.14 ms (6.76x faster)**
    - `CollectionFormatSummary.build` on **500,000 songs**: **31,529.91 ms (31.53 s) -> 826.38 ms (0.83 s) (38.15x faster)**
    - `ClassicalRepertoireIndex.build` on **50,000 songs**: **250.16 ms -> 155.72 ms (1.61x faster)**; on **500,000 songs**: **2,833.49 ms -> 1,780.68 ms (1.59x faster)**
    - `CollectionInsightsAggregator.compute(.allTime)` on **50,000 songs**: **636.69 ms -> 452.04 ms (1.41x faster)**; on **500,000 songs**: **3,070.39 ms -> 1,343.54 ms (2.29x faster)**

### Area 2 — Data Safety (`NLB-2`)
- `b4ad6911` + `c2f8ad4f` (+ #92 in `f14e435d`) (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift`; tests `LibrarySafetyRegressionTests.swift`, `MixedSpellingRootRenameTests.swift`): Unicode NFC/NFD, `/private/{var,tmp,etc}`, and raw-byte compatibility-letter (`U+FA19`, `U+FA1B`, `U+F9DC`, `U+2126`, `U+212B`) matching on directory rename, relocate, canonical lookup, and offline marking, anchored on `sourceRoot` so decomposable drive roots (e.g. `/Volumes/음악`) stay O(log N) indexed (#4, #39, #73, #92).
  - Linux Swift 6 `-c release` proof on **500,000 tracks under `/Volumes/음악`**: `updateTrackPathsForDirectoryRename` **4,809 ms -> 0.91–1.37 ms (~5,000x faster)**; `markDirectoryOffline` **5,401 ms -> 0.66–0.88 ms (~6,800x faster)**.
- `da6f5774` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:137-178`): preserve concurrent `resumePositionSeconds`, `isSkippedInAutomation`, `playCountSyncedBaseline`, `albumType`, DR/spectral fields, and unchanged-file hashes during scans.
- `726219b1` + `e6a8816d` (+ #93–#95 in `f14e435d`) (`Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift`, `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift`): preserve Inbox Undo when destination drive is away (#3), collision-free `name (2)` restore paired with lyrics (#38, #94, #95), partial batch undo reporting (#37, #93), keep moved-since-filing tracks (#74).

### Area 3 — Tags, Playlists & Portable Setup Backups (`NLB-3`)
- `887e8959` (`MP4TagCodec.swift`): bound MP4 container recursion depth (`maxContainerNestingDepth = 32`).
- `f6661133` + `55e3cac0` (`ID3TagCodec.swift`): full ID3v2.4 frame-boundary validation for plain vs synchsafe frame sizes (#41, #71).
- `1e80f40e` + `2b1f72c7` (`PlaylistFileIO.swift`, `MusicBeeImporter.swift`): XSPF CDATA preservation, `<extension>` isolation, prefer local `<location>` over remote streams (#62), reject non-finite durations, strip PLS BOM & empty `FileN=`, preserve unencoded `#`/`?` in `file://` URLs. 6,000 damaged playlist fuzz inputs -> 0 crashes.
- `9477c683` + `f0d5a225` (`VirtualTagEngine.swift`): bound parser nesting depth at 128 (#69), cut per-level stack usage, clamp string-function numeric indices.
- `53bdd5a3` + `a057b7c8` (`PortableSetupBundle.swift`, `Wave2PowerModels.swift`): fix `WeightedMixPreset` overflow crash, guard `JSONDecoder` malformed-key crash, sanitize odd items (#68). 5,000 damaged `.sksetup` fuzz inputs -> 0 crashes.
- `e3101171` (`LibraryDatabase+Entities.swift`): atomic `INSERT OR REPLACE` in `upsertVirtualTag` (#70).

### Area 4 — Sync (`NLB-4`, phone sync joined; drive sync finishing on `wip-sync`)
- `ad7b9da3` + `6c58faf8` (`LibraryDatabase+SyncAndMobile.swift`): per-field `fetchTagEditTimes` in `applyPushedTagEdits` + `TagEditTransaction(modifiedFilesOnDisk: false)` (#72).
- `644c6d85` (`SyncMergeEngine.swift`): sync `skipCount = max(local.skipCount, remote.skipCount)`.

## Open (file, line)
- **#85** (`Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift`): per-profile manifest isolation on shared drives — implemented locally in `worktrees/sync`, finishing regression tests & commit.
- **#96** (`Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift`, `mergeTranscodeTags`): keep library-only loudness/peak/lyrics and honor `hasLegacyMetadataGuard` for version 1.0 edits.
- **#97** (`Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift:438`, `applyPushedTagEdits`): use existing localized `String(localized: "iPhone Sync Tag Edit")` and record one history row per sync batch.
- **NLB-5**: 1.0 (`a45563e9` & `a45563e9~1`) → 1.1 database upgrade stress lab (small + 200k songs, row-by-row check, thousands of crash/full-disk/corrupt/concurrent runs).
- **NLB-6**: Randomized model tests for scan, move, rename, Trash, and undo.
- **NLB-1 (scan)**: 200,000-file scan per-step profiling and top-3 speedups.

## Ideas too risky before the next version
*(none yet)*

## FOR THE WEBSITE
- **Collection format summary on 500,000 songs: 31.5 seconds before, 0.83 seconds now (38x faster)** — and **460 ms -> 68 ms (6.8x faster) on 50,000 songs**, with bit-for-bit identical counts across formats, years, bit depths, and albums (`CollectionFormatSummary.build`, Swift 6 `-c release`, median of 5 runs; verified green on Mac and iPhone in `4989b28e`).
- **All-time listening insights on 500,000 songs: 3.07 seconds before, 1.34 seconds now (2.3x faster)**; **classical repertoire index on 500,000 songs: 2.83 seconds -> 1.78 seconds (1.6x faster)** (Swift 6 `-c release`, median of 5 runs; verified green on Mac and iPhone in `4989b28e`).
- **Renaming or disconnecting a folder on a Korean/Japanese/accented drive with 500,000 songs: 4.8–5.4 seconds before, under 1.4 ms now (~5,000x faster)**, while matching Unicode NFC/NFD and older compatibility characters accurately (`LibraryDatabase+Tracks.swift`, Swift 6 `-c release` on 500,000 tracks under `/Volumes/음악`; verified green on Mac and iPhone in `4989b28e`).
- **Damaged-file resilience:** tested against **16,600 intentionally corrupted inputs** across MP3/ID3, FLAC, MP4/M4A, Ogg/Opus, APEv2, WAV, AIFF, DSF, XSPF/M3U/PLS playlists, and `.sksetup` portable backups — zero crashes, zero hangs, and zero damaged user files (verified green on Mac and iPhone in `4989b28e`).
