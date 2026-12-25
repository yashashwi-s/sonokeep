# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: merged `origin/claude/all` (`52c66bb1`, eighth version) into `claude/neon-library` at `6b92682b` (2026-12-25T08:43Z).
Checked `origin/claude/neon-check:NEON-CHECK.md` (last look 07:42Z): 0 open faults for `claude/neon-library`.
Owner comments (`releases/495869507`): HTTP 403 for this token; `NEON-CHECK.md` passes them on (none so far).

## Done (commit, proof — green on Mac & iPhone)
*(None proved on Mac & iPhone yet; first batch of verified repairs goes to the Mac check immediately after skeptic review completes.)*

## Written on WIP branches (saved & pushed, under second-look verification against `52c66bb1`)
- `claude/neon-library-wip-safety` (`11c2a7b0`): `Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:700-727,2218-2351` — Unicode NFC/NFD and `/private` path matching on directory rename, source relocate, and offline marking (needs clean merge with upstream `fee1d248`).
- `claude/neon-library-wip-safety` (`f1e6a465`): `Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:137-178` — preserve `resumePositionSeconds`, `isSkippedInAutomation`, `playCountSyncedBaseline`, `albumType`, DR/spectral, and unchanged-file hashes during scans.
- `claude/neon-library-wip-safety` (`765788f5`): `Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift:1539-1563` — preserve Inbox undo record and report missing files when destination drive is unavailable.
- `claude/neon-library-wip-tags` (`23635747`): `Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift:208-235,1122-1148` — bound MP4 container recursion depth (`maxContainerNestingDepth = 32`) to prevent stack overflow on malformed files.
- `claude/neon-library-wip-tags` (`a840fd1b`): `Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:1905-1929` — decode non-syncsafe ID3v2.4 frame sizes without mistaking ISO-8859-1 `0x00` encoding byte for padding.
- `claude/neon-library-wip-sync` (`b434bd56`): `Sources/SonoKeepCore/Database/LibraryDatabase+SyncAndMobile.swift:447-470` — pass per-field tag edit history (`fetchTagEditTimes`) in `applyPushedTagEdits` fallback path.
- `claude/neon-library-wip-sync` (`17f60b27`): `Sources/SonoKeepCore/Sync/SyncMergeEngine.swift:1105` — merge `skipCount = max(local.skipCount, remote.skipCount)` in `mergePulledTrack`.
- `claude/neon-library-wip-sync` (`a735c212`, needs test): `Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift:1216-1628` — remove stale duplicate files/playlists on case-sensitive drives after case-only or Unicode-normalization renames.

## Open (file, line)
- Next after first Mac check is running:
  - Area 1 (Speed): benchmark 50,000 and 500,000 songs on merged `claude/all` (`52c66bb1`).
  - Area 3 (Damaged files): audit XSPF (`PlaylistFileIO.swift`) and portable setup backup (`PortableSetupBundle.swift`) per `NEON-CHECK.md` note.

## Ideas too risky before the next version
*(none yet)*

## FOR THE WEBSITE
*(Verified visitor-facing facts with before/after measurements will be added here once proved.)*
