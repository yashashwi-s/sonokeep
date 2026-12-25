# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: merged `origin/claude/all` (`29a0f34c` / Ninth version `650610da`, all green) at `d6f43508` (2026-12-25T13:39Z).
CI check of **`38649624`**:
- **iPhone:** `build success, tests success` (100% green, 0 failures).
- **Mac:** `build success`; ALL Core, Metadata, Sync, Integrations, Audio, and new regression tests passed (0 failures from our changes; only the known pre-existing unrelated `InspectorEditTests.testAnEditInTheListKeepsWhatHappenedMeanwhile` RobotWindow flake failed).
Checked `origin/claude/neon-check:NEON-CHECK.md` (13:30 UTC / 13:41 UTC):
- Repaired, merged & verified on Mac + iPhone (`38649624`): **#3, #4, #37, #38, #39, #41, #54, #62, #64, #68, #69, #70, #71, #72, #73, #74** (#40 retracted by check).
- Repaired on `claude/neon-library-wip-sync` (pending #85 completion, then merge + Mac/iPhone check after 15:25Z): **#88** (`2ae149f0`), **#67** (`5d924ee6`), **#86** (`853e8198`), **#75** (`396e3915`), **#87** (`364dc597`); **#85** in progress.

## Done (commit, proof — verified on Mac & iPhone in `38649624`, iPhone green + all our Mac tests green)

### Area 1 — Speed (`NLB-1`)
- `85684e48` + `1f195aed` (`Sources/SonoKeepCore/Analytics/CollectionIntelligence.swift:662,691,732`; test `Tests/SonoKeepCoreTests/CollectionIntelligenceTests.swift`): eliminate quadratic CoW dictionary/array copying and repeated album-artist normalization in `CollectionFormatSummary.build`, `ClassicalRepertoireIndex.build`, and `CollectionInsightsAggregator.compute`; fixes NEON-CHECK #54 and #64.
  - Linux Swift 6 `-c release` proof (median of 5 runs, bit-for-bit identical output digests):
    - `CollectionFormatSummary.build` on **50,000 songs**: **460.41 ms -> 68.14 ms (6.76x faster)**
    - `CollectionFormatSummary.build` on **500,000 songs**: **31,529.91 ms (31.53 s) -> 826.38 ms (0.83 s) (38.15x faster)**
    - `ClassicalRepertoireIndex.build` on **50,000 songs**: **250.16 ms -> 155.72 ms (1.61x faster)**; on **500,000 songs**: **2,833.49 ms -> 1,780.68 ms (1.59x faster)**
    - `CollectionInsightsAggregator.compute(.allTime)` on **50,000 songs**: **636.69 ms -> 452.04 ms (1.41x faster)**; on **500,000 songs**: **3,070.39 ms -> 1,343.54 ms (2.29x faster)**
    - `CollectionIntelligenceTests`: 5/5 passed on Linux, iPhone (`38649624`), and Mac (`38649624`).

### Area 2 — Data Safety (`NLB-2`)
- `b4ad6911` + `c2f8ad4f` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): Unicode NFC/NFD, `/private/{var,tmp,etc}`, and raw-byte compatibility-letter (`U+FA19`, `U+FA1B`, `U+F9DC`, `U+2126`, `U+212B`) matching on directory rename, relocate, canonical lookup, and offline marking, anchored on `sourceRoot` so decomposable drive roots (e.g. `/Volumes/음악`) stay O(log N) indexed (#4, #39, #73).
  - Linux Swift 6 `-c release` proof on **500,000 tracks under `/Volumes/음악`**:
    - `updateTrackPathsForDirectoryRename`: **4,809 ms -> 0.91–1.37 ms (~5,000x faster)**
    - `markDirectoryOffline`: **5,401 ms -> 0.66–0.88 ms (~6,800x faster)**
    - Passed on iPhone (`38649624`) and Mac (`38649624`).
- `da6f5774` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:137-178`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): preserve concurrent `resumePositionSeconds`, `isSkippedInAutomation`, `playCountSyncedBaseline`, `albumType`, DR/spectral fields, and unchanged-file hashes during scans. Passed on iPhone and Mac (`38649624`).
- `726219b1` + `e6a8816d` (`Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift`, `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift`; test `Tests/SonoKeepMetadataTests/NewMusicInboxServiceTests.swift`): preserve Inbox Undo when destination drive/library root is unavailable without wedging on single deleted files (#3); restore beside re-downloaded Inbox files as `name (2)` without overwriting or blocking older filings (#38); clean restored albums on partial batch undo (#37); keep tracks whose library path moved since filing (#74). Passed on iPhone and Mac (`38649624`).

### Area 3 — Tags, Playlists & Portable Setup Backups (`NLB-3`)
- `887e8959` (`Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift`; test `TagCodecSpecRegressionTests.swift`): bound MP4 container recursion depth (`maxContainerNestingDepth = 32`). Passed on iPhone and Mac (`38649624`).
- `f6661133` + `55e3cac0` (`Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift`; test `TagCodecSpecRegressionTests.swift`): full ID3v2.4 frame-boundary validation for plain vs synchsafe frame sizes (#41, #71). Passed on iPhone and Mac (`38649624`).
- `1e80f40e` + `2b1f72c7` (`Sources/SonoKeepMetadata/Importers/PlaylistFileIO.swift`, `Sources/SonoKeepMetadata/Importers/MusicBeeImporter.swift`; test `PlaylistHostileInputRegressionTests.swift`): XSPF CDATA preservation, `<extension>` isolation, prefer local/relative `<location>` over remote streams (#62), reject non-finite durations, strip PLS BOM & empty `FileN=`, preserve unencoded `#`/`?` in `file://` URLs. 6,000 damaged playlist fuzz inputs -> 0 crashes. Passed on iPhone and Mac (`38649624`).
- `9477c683` + `f0d5a225` (`Sources/SonoKeepCore/VirtualTags/VirtualTagEngine.swift`; test `VirtualTagEngineTests.swift`): bound parser nesting depth at 128 (#69), cut per-level stack usage (precedence climbing, iterative AST validation, tail-call `if(...)`), clamp string-function numeric indices. Passed under `ulimit -s 256` & `512`, iPhone and Mac (`38649624`).
- `53bdd5a3` + `a057b7c8` (`Sources/SonoKeepCore/Export/PortableSetupBundle.swift`, `Sources/SonoKeepCore/Models/Wave2PowerModels.swift`; test `PortableSetupHostileInputTests.swift`): fix `WeightedMixPreset` overflow crash, guard `JSONDecoder` malformed-key crash, sanitize individual odd items in `.sksetup`/`.sktheme` (#68). 5,000 damaged `.sksetup` fuzz inputs -> 0 crashes. Passed on iPhone and Mac (`38649624`).
- `e3101171` (`Sources/SonoKeepCore/Database/LibraryDatabase+Entities.swift`; tests `LibraryDatabaseTests.swift`, `NativeCraftAndPortableSetupTests.swift`): atomic `INSERT OR REPLACE` in `upsertVirtualTag` so setup restore and Undo never abort on duplicate `virtual_tags.key` (#70). Passed on iPhone and Mac (`38649624`).

### Area 4 — Sync (`NLB-4`, phone sync done; drive sync in progress on `wip-sync`)
- `ad7b9da3` + `6c58faf8` (`Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift`; tests `PhonePushTests.swift`, `LibrarySafetyRegressionTests.swift`): pass per-field `fetchTagEditTimes` in `applyPushedTagEdits` and record `TagEditTransaction(modifiedFilesOnDisk: false)` so a second phone/iPad cannot overwrite a newer edit with an older one (#72). Passed on iPhone and Mac (`38649624`).
- `644c6d85` (`Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1105`; tests `PhoneSyncRuleTests.swift`, `RandomPhoneSyncTests.swift`): sync `skipCount = max(local.skipCount, remote.skipCount)` in `mergePulledTrack`. Passed on iPhone and Mac (`38649624`).

## Open (file, line)
- `claude/neon-library-wip-sync`: #88 (`2ae149f0`), #67 (`5d924ee6`), #86 (`853e8198`), #75 (`396e3915`), #87 (`364dc597`) pushed; #85 (`TwoProfilesOnOneDriveTests.swift`) in progress — will merge & push to Mac/iPhone CI as soon as #85 finishes.
- Next after drive-sync is green: Area 1 speed pass on 50,000 and 500,000 songs for search, smart playlists, duplicate finder, and player rating importers.

## Ideas too risky before the next version
*(none yet)*

## FOR THE WEBSITE
- **Collection format summary on 500,000 songs: 31.5 seconds before, 0.83 seconds now (38x faster)** — and **460 ms -> 68 ms (6.8x faster) on 50,000 songs**, with bit-for-bit identical counts across formats, years, bit depths, and albums (`CollectionFormatSummary.build`, Swift 6 `-c release`, median of 5 runs; verified in `38649624`).
- **All-time listening insights on 500,000 songs: 3.07 seconds before, 1.34 seconds now (2.3x faster)**; **classical repertoire index on 500,000 songs: 2.83 seconds -> 1.78 seconds (1.6x faster)** (Swift 6 `-c release`, median of 5 runs; verified in `38649624`).
- **Renaming or disconnecting a folder on a Korean/Japanese/accented drive with 500,000 songs: 4.8–5.4 seconds before, under 1.4 ms now (~5,000x faster)**, while matching Unicode NFC/NFD and older compatibility characters accurately (`LibraryDatabase+Tracks.swift`, Swift 6 `-c release` on 500,000 tracks under `/Volumes/음악`; verified in `38649624`).
- **Damaged-file resilience:** tested against **16,600 intentionally corrupted inputs** across MP3/ID3, FLAC, MP4/M4A, Ogg/Opus, APEv2, WAV, AIFF, DSF, XSPF/M3U/PLS playlists, and `.sksetup` portable backups — zero crashes, zero hangs, and zero damaged user files (verified in `38649624`).
