# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: merged `origin/claude/all` (`52c66bb1`, eighth version) at `6b92682b` (2026-12-25T08:43Z).
Checked `origin/claude/neon-check:NEON-CHECK.md` (last look 08:48Z):
- Fault #3 (`765788f5`, Inbox Undo wedging on single deleted file): **repaired** in `967f274c` (wip-safety) and landed in `726219b1`.
- Fault #4 (`11c2a7b0`, full source scan on Korean/Japanese mixed-Unicode folders): **repaired** in `8d303b84` (wip-safety) and landed in `b4ad6911` (measured on 500,000 tracks: Korean rename median 1.28 ms, Japanese offline 1.43 ms, Korean miss median 0.39 ms).
Owner comments (`releases/495869507`): HTTP 403 for this token; `NEON-CHECK.md` relays any comments (none so far).

## Done (commit, proof — green on Mac & iPhone)
*(Waiting for first Mac & iPhone check of the 7 repairs below; none marked done until both Mac and iPhone checks return green.)*

## Handed in on `claude/neon-library` (Linux Swift 6 proved + skeptic-verified, waiting for Mac & iPhone check)
1. `887e8959` (`Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift:208-235,1122-1148`; test `Tests/SonoKeepMetadataTests/TagCodecSpecRegressionTests.swift`): bound MP4 container recursion depth (`maxContainerNestingDepth = 32`) in `validateContainerBox` and `shiftChunkOffsetsInBox`. Linux Swift 6 proof: 100-deep and 2,000-deep nested `trak` bombs cleanly throw `tagWriteFailure` in ~6 ms instead of risking stack overflow; normal depth-4 MP4 passes.
2. `f6661133` (`Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:1905-1929`; test `Tests/SonoKeepMetadataTests/TagCodecSpecRegressionTests.swift`): `resolveID3v24FrameSize` decodes non-syncsafe bit-7-set ID3v2.4 frame sizes as raw big-endian `UInt32` and bounds fallback `rawSz <= body.count`, preserving all subsequent frames on read, raw inspect, and `writeMP3` round-trip. Linux Swift 6 proof: failed BEFORE on 128-byte ISO-8859-1 `COMM` (`0x00000080`) dropping following frames; passed AFTER including valid synchsafe 200-byte & 16,384-byte frames, corrupt trailing bytes, and truncated/huge headers.
3. `ad7b9da3` (`Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift:447-470`; test `Tests/SonoKeepIntegrationsTests/PhonePushTests.swift`): pass per-field `fetchTagEditTimes(trackID:)` history to `SyncMergeEngine.mergeTagEdit` inside `applyPushedTagEdits` fallback path. Linux Swift 6 proof: failed BEFORE (dropped disjoint phone edit and overwrote newer Mac written field); passed AFTER.
4. `644c6d85` (`Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1105`; tests `Tests/SonoKeepSyncTests/PhoneSyncRuleTests.swift`, `Tests/SonoKeepIntegrationsTests/RandomPhoneSyncTests.swift`): merge `merged.skipCount = max(local.skipCount, remote.skipCount)` in `mergePulledTrack`. Linux Swift 6 proof: failed BEFORE (`1 != 4`); passed AFTER including concurrent local skip during pull.
5. `b4ad6911` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:700-732,2237-2535`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): Unicode NFC/NFD and `/private/{var,tmp,etc}` matching on `fetchTracks(canonicalFilePath:)`, `updateTrackPathsForDirectoryRename` (`relocateSource`), and `markDirectoryOffline`, with `canonicalMixedUnicodeRangePrefixes` B-tree range bounds for Korean/Japanese/multi-accented paths (resolves NEON-CHECK #4). Linux Swift 6 proof: failed BEFORE (14 failures); passed AFTER including Korean Hangul & Japanese dakuten cases; 500,000-track release benchmark: Korean rename median **1.28 ms** (min 0.96 ms), Japanese offline **1.43 ms**, Korean non-matching offline median **0.39 ms**.
6. `da6f5774` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:137-178`; test `Tests/SonoKeepCoreTests/LibrarySafetyRegressionTests.swift`): preserve concurrent `resumePositionSeconds`, `isSkippedInAutomation`, `playCountSyncedBaseline`, `albumType`, DR/spectral fields, and unchanged-file `fileHash`/`audioFingerprint` in `upsertScannedTracks`. Linux Swift 6 proof: failed BEFORE (20 assertions); passed AFTER including negative tests for cleared resume position and changed file size/mtime.
7. `726219b1` (`Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift:800-828,1512-1620`; test `Tests/SonoKeepMetadataTests/NewMusicInboxServiceTests.swift`): store `destinationRoot` on `InboxFilingTransaction` and only fail/preserve Inbox Undo when the destination drive or library folder root (or `/Volumes/<name>` for older journals) itself is unavailable; individually deleted files on an online drive do not wedge Undo (resolves NEON-CHECK #3). Linux Swift 6 proof: both drive-offline preservation and single-deleted-file non-wedging tests fail BEFORE and pass AFTER.

## Written on WIP branches (saved & pushed, still needs test / verification)
- `claude/neon-library-wip-sync` (`a735c212`): `Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift:1216-1628` — remove stale duplicate files/playlists on case-sensitive drives after case-only or Unicode-normalization renames (needs a failing-before / passing-after test).

## Open (file, line)
- Area 1 (Speed): benchmark 50,000 and 500,000 songs on merged `claude/all` (`52c66bb1`) across scan/rescan, search, smart playlists, statistics, duplicate finder, and player importers.
- Area 3 (Damaged files): audit XSPF (`Sources/SonoKeepMetadata/Importers/PlaylistFileIO.swift`) and portable setup backup (`Sources/SonoKeepCore/Export/PortableSetupBundle.swift`) per `NEON-CHECK.md`.
- Area 4 (Sync): add test and verify `a735c212` (`PortableFolderSyncEngine.swift`), plus audit remaining sync edge cases after merging `claude/sound-library`'s latest sync work once in `claude/all`.

## Ideas too risky before the next version
*(none yet)*

## FOR THE WEBSITE
*(Verified visitor-facing facts with before/after measurements will be added here once Mac & iPhone checks are green.)*
