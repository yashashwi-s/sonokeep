# NEON Safety Progress (`claude/neon-safety`)

Last CI run: `44c7278ff734351e6614f54b37d9117ba2cf20a6` (pushed 2026-12-25T13:28:00Z).
- **iPhone & iPad CI**: **GREEN** (`iphone: build success, tests success`, 0 failures).
- **Mac CI**: **Built cleanly** (`build success`). Every new Batch 1 test for OpenSubsonic, cover art headers, lookup URLs, CUE/ZIP/FileOrganizer, FFmpeg protocol whitelists, lyrics read-only persistence & word timing, tag/file-move Redo, remote display throttling, DSD sync eligibility, CRLF CSV, snapshot pruning, and Swinsian importer **PASSED**.
  - **1 real bug caught by our new Mac test**: `PortableFolderSyncEngineTests.testSweepStaleTempFilesRemovesTempPrefixesAndTwinsOnly` (`removed = 3`, expected `6`) exposed that macOS `FileManager.enumerator(at:)` skips `._*` AppleDouble temp twins. Fixed via raw POSIX `opendir`/`readdir` + `lstat` on `claude/neon-safety-wip-sweep` (`00723160`, Docker verified `removed = 6`).
  - **3 unrelated loaded-Mac timing flakes** (zero code touched by us): `InspectorEditTests:244`, `WaveKWorkspaceTests:529`, `ZZZClickSpeedTests:249` (1271 ms vs 1200 ms).

## Ready on WIP Branches for Next Mac/iPhone Check (target ~16:28 UTC)
- `claude/neon-safety-wip-sweep` (`00723160`): `PortableFolderSyncEngine.sweepStaleTempFiles` raw `opendir`/`readdir` + `lstat` fix for macOS `._*` AppleDouble twins.
- `claude/neon-safety-wip-lyrics2` (`17ade816`): NEON-CHECK Fault 90 — `LyricsManager.shiftLRC` preserves trailing `<mm:ss.xx>` end-of-word timestamps (Docker Swift 6 verified).
- `claude/neon-safety-wip-hygiene` (`3878b621`, `a27242e8`): isolated `GlobalHotkeyManager` `UserDefaults`, `defer` window closing in `ZZZZASecondWindowTests`, UUID temp dir in `V2ScreenshotCaptureTests`, removed 7 verified zero-caller dead symbols, fixed 3 inaccurate comments.
- Batch 2 crash & concurrency fixes now in progress across `wip-crash-core`, `wip-crash-codecs`, and `wip-crash-async`.

## Batch 1 Benchmark (Docker Swift 6 `-O`, 50,000 songs)
- `PortableFolderSyncEngine` 50,000-song manifest path validation: **15,556.96 ms** (uncached) -> **152.16 ms** (directory cache) -> **46.9 ms** (syntactic filter in `readManifest`, 331× faster); `planSync` 50,000-song cached symlink check: **389.3 ms**.

## Open
- Implementing & proving Batch 2 crash & concurrency fixes:
  1. `VirtualTagEngine.swift` (clamped `Double -> Int`, overflow-safe `substr`, recursion depth cap), `AutoDJEngine.swift:978` (`weightPercent` sum overflow), `AlbumSessionPlanner.swift:197` (`Double -> Int` trap).
  2. `CSonoKeepCodecs/sk_vorbis.c` (UBSan signed overflows in Floor 1 & chained granule addition), `NativeOpusDecoder.swift:118`, `WaveformAnalyzer.swift:344,371`, `AudioPlaybackEngine.swift:619-624` (`removeFirst` clamp), `BinaryUtils.swift:31,38`.
  3. `MacOpenSubsonicServer.swift:146-174` (`.cancelled` continuation leak), `MacListeningFlightCoordinator.swift` & `MusicWorkspace.swift` (`unowned` -> `weak` + task cancellation), `@unchecked Sendable` callback lock synchronization (`SyncPeerBrowser`, `FolderWatcher`, `MacRemoteControlServer`, `MacOpenSubsonicServer`).

## Ideas Too Risky Before the Next Version
- Large protocol redesigns that would break compatibility with already-paired devices or require coordinated multi-platform wire format migrations.
