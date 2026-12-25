# NEON Safety Progress (`claude/neon-safety`)

Merged `origin/claude/all` (`71ff96c5` + latest merges) and all five Batch 1 WIP branches (`wip-tests`, `wip-crashes`, `wip-sec`, `wip-cleanup`, `wip-lyrics`) on 2026-12-25T13:28:00Z.
All 51 changed/added Swift files parsed cleanly in Docker `sonokeep-swift6` (Swift 6.0.3), `Localizable.xcstrings` JSON + 7-language completeness verified, and zero `await` inside `XCTAssert*`.

## Sent to Mac & iPhone Check (status: `testing` until CI is green)
- **Server downloads, cover responses, lookup links, portable drive sync (`NSF-2`)**:
  - `4ba5e089`, `7e0fbd75`: `OpenSubsonicClient.swift` & `MobileOpenSubsonicStore.swift` destination containment, extension sanitization, redirect-guarded ephemeral session, canonical UUID fixtures in `ReadOnlyCoverTests.swift`. Proven in Docker Swift 6.
  - `6efa14a8`: `MacOpenSubsonicServer.swift` raster image MIME allowlist + `X-Content-Type-Options: nosniff` + `Content-Security-Policy: default-src 'none'`. Proven in Docker Swift 6.
  - `0ac4680f`: `UpdateCheckerService.swift` & `CoverArtArchiveClient.swift` release URL host/path check, canonical UUID MBID check, HTTPS normalization, raster MIME fallback. Proven in Docker Swift 6.
  - `072699a6`, `41f3ca89`, `b441e574`: `PortableFolderSyncEngine.swift` multi-hop symlink checks, `playlistDirectory` validation, `.`/`..` guard when `fat32Safe == false`, tilde/backslash filename support (NEON-CHECK #83), zero-byte plan estimate & playlist retention for linked artist folders (#30, #31, #84), 7-language warning strings (#36), and `sweepStaleTempFiles` tests.
    - **50,000-song measurement (Docker Swift 6 `-O`)**: `readManifest` path validation went from **15,556.96 ms** (uncached) to **152.16 ms** (directory cache) and **46.9 ms** (syntactic filter in `readManifest`, 331× faster); `planSync` 50,000-song cached symlink containment check: **389.3 ms**.
  - `29c6c0d1`, `3f6a63d3`, `bbb7cd8f`, `7f7993b7`: `CueSheetEngine.swift` (blocks external absolute paths, preserves beside-file fallback, subfolder `../Album.wav`, and album-folder symlinks — #25, #34, #36), `NewMusicInboxService.swift` `PureSwiftZipExtractor` (16-hop symlink loop, symmetric root resolution, 128 MiB floor + 1100:1 silence ceiling for 4:33 24/96 silent WAV — #26, #35, #36), `FileOrganizer.swift` (DOS reserved stems like `CON.1`, post-truncation cleanup). Proven in Docker Swift 6 with zlib-compressed silent WAV.
  - `541867c3`, `10d3afb1`: `-protocol_whitelist` before `-i` across all 7 external audio tool invocations (`AudioDecoder.swift`, `FormatConverter.swift`, `CDRipperService.swift`, `AudioFingerprinter.swift`, `ReplayGainScanner.swift`) with argument-builder tests.
- **Lyrics read-only persistence & word timing (`NSF-3`)**:
  - `72701241`, `164008c5`, `4a0365c5`, `25a03146`: `LRCBuilderEngine.saveSidecarLRC` enforces `TagWritePolicy`; `LyricsSyncStudioSheet` & `InspectorDrawerView` persist timed lyrics + untimed plain lines in SQLite under read-only mode and sync sidecar saves to the library DB when file writing is enabled (#27, #32, #76, #77).
  - `22971dd6`, `7b8691a7`, `8750fe33`, `d0fa10fd`, `f3437546`: aligned `[offset:ms]` sign, 2-pass parsing, `ms.isFinite`, 3-digit minutes, colon subseconds, and `<mm:ss.xx>` word-timing shifts across `Track.swift`, `LivingRoomDisplayPage.swift`, `LRCBuilderEngine.swift`, and `LyricsManager.swift` (#33, #78). Proven in Docker Swift 6 (6/6 tests in 0.015s) and Node.js v22.
- **Tag/File-Move Redo safety (`NSF-4`)**:
  - `655aaca7`, `bce86e82`: `AppState+TagWritingAndSnapshots.swift` replays `fileMoves` on Redo, binds next Undo to the new transaction, re-offers Redo when refused under read-only mode, and verifies top-of-stack transaction ID before popping on failure (#22, #23).
- **Remote control & display throttling (`NSF-5`)**:
  - `fb0956c6`, `b32a401b`: `LoginThrottle.swift`, `MacRemoteControlServer.swift`, `LivingRoomDisplayPage.swift` — isolated `/api/*` and `/display*` throttles, fixed-size credential digest dedup so stale TV tabs never self-lockout a new link, and JS poll stop on `401`/`403` (#29). Proven in Docker Swift 6 + Node.js v22.
- **DSD transcode eligibility, CRLF CSV imports, and data-safety/no-op tests (`NSF-6`)**:
  - `5c7c2aeb`: shared `AudioFormat.isEligibleForAAC256SyncTranscode` across Mac & iOS (`Track.swift`, `MacSyncTranscodeCache.swift`, `MobileSyncManager.swift`, `MobileSyncScheduler.swift`).
  - `0a29b459`, `74493cea`: `StreamingPlaylistMatcher.swift` CRLF/CR CSV row splitting (#28 kept `LibraryDatabase+ExportAndBackup.swift` and `AudioIntegrityVerifier.swift` untouched for `claude/sound-library` compatibility).
  - `89b662d9`: new tests for `SafeTagWriter.pruneSnapshots` (5 tests), `SwinsianImporter` (4 tests), `LibraryDatabase.upsertSmartPlaylistUnlessOlder` + `pruneChangeLog` (2 tests) — **11/11 passed in Docker Swift 6 in 0.617s**.
  - `a236f9b8`, `11db88da`, `c5ef555e`: replaced silent skips in `ConversionSoundTests`, `WaveNWorkspaceTests`, `ExhaustiveUIPolishAndPerformanceTests`, `MobileAuditRegressionTests`; added DI in `MobileRemoteControlClient` to eliminate live Keychain mutation and sleep race in tests.

## Open
- Waiting for the GitHub Mac & iPhone CI results on this push.
- Next wave (after Batch 1 CI is green): crash/concurrency audit (C codecs, force unwraps/casts, integer overflow, Swift 6 `@unchecked Sendable`, uncancelled `Task`s) and safe test-suite speedups/de-flaking.

## Ideas Too Risky Before the Next Version
- Large protocol redesigns that would break compatibility with already-paired devices or require coordinated multi-platform wire format migrations.
