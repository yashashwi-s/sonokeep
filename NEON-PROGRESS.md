# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: merged `origin/claude/all` (`29a0f34c` / Ninth version `650610da`, all green) at `d6f43508` (2026-12-25T13:39Z).
Prior CI check (`5060604c`): iPhone **green** (500/500 tests passed, 0 failures); Mac passed all our tests (2 unrelated pre-existing UI test failures from the older eighth-version base, resolved in Ninth version).
Checked `origin/claude/neon-check:NEON-CHECK.md` (13:30 UTC):
- Repaired & merged into `claude/neon-library`: **#3, #4, #37, #38, #39, #41, #54, #62, #64, #68, #69, #70, #71, #72, #73, #74** (#40 retracted by check).
- In progress on `claude/neon-library-wip-sync`: **#67, #75, #85, #86, #87, #88** (following Opus's exact drive-sync merge order with `origin/claude/neon-safety-wip-sec`).

## Done (commit, proof — green on Mac & iPhone)
*(Waiting for Mac & iPhone check of this combined push; nothing marked done until BOTH Mac and iPhone checks return green.)*

## Handed in on `claude/neon-library` (Linux Swift 6 proved, waiting for Mac & iPhone check)

### Area 1 — Speed (`NLB-1`)
- `85684e48` + `1f195aed` (`Sources/SonoKeepCore/Analytics/CollectionIntelligence.swift:662,691,732`; test `Tests/SonoKeepCoreTests/CollectionIntelligenceTests.swift`): eliminate quadratic CoW dictionary/array copying and repeated album-artist normalization in `CollectionFormatSummary.build`, `ClassicalRepertoireIndex.build`, and `CollectionInsightsAggregator.compute`; fixes NEON-CHECK #54 (blank `albumArtists` fallback to `artists`) and #64 (`Track.init` argument order).
  - Linux Swift 6 `-c release` proof (median of 5 runs, bit-for-bit identical output digests):
    - `CollectionFormatSummary.build` on **50,000 songs**: **460.41 ms -> 68.14 ms (6.76x faster)**
    - `CollectionFormatSummary.build` on **500,000 songs**: **31,529.91 ms (31.53 s) -> 826.38 ms (0.83 s) (38.15x faster)**
    - `ClassicalRepertoireIndex.build` on **50,000 songs**: **250.16 ms -> 155.72 ms (1.61x faster)**; on **500,000 songs**: **2,833.49 ms -> 1,780.68 ms (1.59x faster)**
    - `CollectionInsightsAggregator.compute(.allTime)` on **50,000 songs**: **636.69 ms -> 452.04 ms (1.41x faster)**; on **500,000 songs**: **3,070.39 ms -> 1,343.54 ms (2.29x faster)**
    - `CollectionIntelligenceTests`: 5/5 passed (0 failures; blank-artist test failed 9/9 before #54 fix).

### Area 2 — Data Safety (`NLB-2`)
- `b4ad6911` + `c2f8ad4f` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): Unicode NFC/NFD, `/private/{var,tmp,etc}`, and raw-byte compatibility-letter (`U+FA19`, `U+FA1B`, `U+F9DC`, `U+2126`, `U+212B`) matching on directory rename, relocate, canonical lookup, and offline marking, anchored on `sourceRoot` so decomposable drive roots (e.g. `/Volumes/음악`) stay O(log N) indexed (fixes NEON-CHECK #4, #39, #73).
  - Linux Swift 6 `-c release` proof on **500,000 tracks under `/Volumes/음악`**:
    - `updateTrackPathsForDirectoryRename`: **4,809 ms -> 0.91–1.37 ms (~5,000x faster)**
    - `markDirectoryOffline`: **5,401 ms -> 0.66–0.88 ms (~6,800x faster)**
    - Compatibility letters (12 cases): 12/12 failed before, 12/12 passed after; CUE multi-track folder rename verified (`moved=3`, tracks `[1, 2, 3]`).
- `da6f5774` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:137-178`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): preserve concurrent `resumePositionSeconds`, `isSkippedInAutomation`, `playCountSyncedBaseline`, `albumType`, DR/spectral fields, and unchanged-file hashes during scans (20 assertions failed before, passed after).
- `726219b1` + `e6a8816d` (`Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift`, `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift`; test `Tests/SonoKeepMetadataTests/NewMusicInboxServiceTests.swift`): preserve Inbox Undo record when destination drive/library root is unavailable without wedging on single deleted files (#3); restore beside re-downloaded Inbox files as `name (2)` without overwriting or blocking older filings (#38); carry partial undone batches alongside error so UI cleans restored albums from library (#37); never remove tracks whose library path moved since filing (#74). 5/5 `InboxSafetyTests` passed in Docker (2 failed before).

### Area 3 — Tags, Playlists & Portable Setup Backups (`NLB-3`)
- `887e8959` (`Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift`; test `Tests/SonoKeepMetadataTests/TagCodecSpecRegressionTests.swift`): bound MP4 container recursion depth (`maxContainerNestingDepth = 32`); 2,000-deep nested `trak` bomb cleanly rejected in ~6 ms.
- `f6661133` + `55e3cac0` (`Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift`; test `Tests/SonoKeepMetadataTests/TagCodecSpecRegressionTests.swift`): validate full ID3v2.4 frame boundaries (exact end, all-zero padding to end, or valid next frame header fitting tag) when resolving non-syncsafe vs synchsafe frame sizes (fixes NEON-CHECK #41 & #71). 6/6 tests + verbatim `ID3PlainSizeWithZeroTests` and `ID3PlainSizeLastFrameWithPaddingTests` passed (12 assertions failed before).
- `1e80f40e` + `2b1f72c7` (`Sources/SonoKeepMetadata/Importers/PlaylistFileIO.swift`, `Sources/SonoKeepMetadata/Importers/MusicBeeImporter.swift`; test `Tests/SonoKeepMetadataTests/PlaylistHostileInputRegressionTests.swift`): XSPF CDATA preservation, `<extension>` isolation, prefer first local/relative `<location>` over remote streams (#62), reject non-finite durations across XSPF/M3U/PLS, strip PLS BOM & empty `FileN=`, preserve unencoded `#`/`?` in `file://` paths. 8/8 tests + verbatim `XSPFSongWithTwoPlacesTests` passed; 6,000 damaged playlist fuzz inputs -> 0 crashes.
- `9477c683` + `f0d5a225` (`Sources/SonoKeepCore/VirtualTags/VirtualTagEngine.swift`; test `Tests/SonoKeepCoreTests/VirtualTagEngineTests.swift`): bound parser nesting depth at 128 (#69), cut per-level stack usage via precedence climbing + iterative AST validation + tail-call `if(...)` eval, clamp string-function numeric indices. 9/9 tests + verbatim `DeepVirtualTagStillWorksTests` passed under `ulimit -s 256` & `512` (5,000-deep SIGSEGV fixed).
- `53bdd5a3` + `a057b7c8` (`Sources/SonoKeepCore/Export/PortableSetupBundle.swift`, `Sources/SonoKeepCore/Models/Wave2PowerModels.swift`; test `Tests/SonoKeepCoreTests/PortableSetupHostileInputTests.swift`): fix `WeightedMixPreset` overflow crash, guard `JSONDecoder` malformed-key crash, and sanitize individual odd items in `.sksetup`/`.sktheme` instead of refusing valid backups (#68). 10/10 tests + verbatim `SetupBackupStillRestoresTests` (4/4) passed; 5,000 damaged `.sksetup` fuzz inputs -> 0 crashes.
- `e3101171` (`Sources/SonoKeepCore/Database/LibraryDatabase+Entities.swift`; tests `LibraryDatabaseTests.swift`, `NativeCraftAndPortableSetupTests.swift`): atomic `INSERT OR REPLACE` in `upsertVirtualTag` so setup restore and Undo never abort on duplicate `virtual_tags.key` (#70). Proved BEFORE-fail / AFTER-pass in Docker SQLite.
- Tag-write damaged-file fuzzing across FLAC, Ogg/Opus, APEv2, WAV, AIFF, DSF, MP4, MP3 (5,600 runs): 0 crashes, 0 hangs.

### Area 4 — Sync (`NLB-4`)
- `ad7b9da3` + `6c58faf8` (`Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift`; tests `PhonePushTests.swift`, `LibrarySafetyRegressionTests.swift`): pass per-field `fetchTagEditTimes` in `applyPushedTagEdits` and record a `TagEditTransaction(modifiedFilesOnDisk: false)` for persisted edits so a second phone/iPad cannot overwrite a newer edit with an older one (#72). 4/4 failed before, passed after.
- `644c6d85` (`Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1105`; tests `PhoneSyncRuleTests.swift`, `RandomPhoneSyncTests.swift`): sync `skipCount = max(local.skipCount, remote.skipCount)` in `mergePulledTrack`.

## Open (file, line)
- `claude/neon-library-wip-sync` (in progress): NEON-CHECK #67, #75, #85, #86, #87, #88 in `Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift` (joining `origin/claude/neon-safety-wip-sec` first per Opus's exact drive-sync order).
- Next speed pass after drive-sync faults are green: profile search, smart playlists, duplicate finder, and player rating importers on 50,000 and 500,000 songs.

## Ideas too risky before the next version
*(none yet)*

## FOR THE WEBSITE
*(Will promote the verified 50,000 / 500,000-song CollectionIntelligence 38x speedup, `/Volumes/음악` 5,000x folder-rename speedup, and 16,600 damaged-file resilience facts here as soon as the Mac & iPhone check returns green.)*
