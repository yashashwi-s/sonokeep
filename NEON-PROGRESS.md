# NEON Safety Progress (`claude/neon-safety`)

Updated: 2026-12-29T11:32:00Z. Merged `origin/claude/all` (`7518292e`, green on Mac & iPhone at `4989b28e`).

## Done (Joined in `claude/all`, green on Mac & iPhone at `4989b28e`)
- `NSF-2`: Server download containment, cover art raster MIME/headers, release/CAA URL validation, portable folder sync symlink safety + tilde/backslash + POSIX `opendir`/`readdir` `sweepStaleTempFiles` + 50,000-song `readManifest` speedup (15,556.96 ms -> 46.9 ms on Linux), CUE/ZIP/FileOrganizer bounds, `-protocol_whitelist` across all 7 FFmpeg/ffprobe sites.
- `NSF-4`: Tag/file-move Redo fixes (`655aaca7`, `bce86e82`).
- `NSF-5`: Remote control & TV display isolated throttling + 401/403 poll stop (`fb0956c6`, `b32a401b`).
- `NSF-6`: Shared `AudioFormat.isEligibleForAAC256SyncTranscode`, CRLF CSV import fix, snapshot pruning / Swinsian / smart playlist sync tests, silent-skip replacements, isolated `MobileRemoteControlClient` test DI.

## Sent to Mac & iPhone Check (Part 1, status: `testing`)
- `17ade816` (`-wip-lyrics2`): NEON-CHECK #90 — `LyricsManager.shiftLRC` preserves trailing `<mm:ss.xx>` end-of-word timestamps (Docker Swift 6 verified).
- `3878b621`, `a27242e8` (`-wip-hygiene`): isolated `GlobalHotkeyManager` `UserDefaults`, `defer` window close in `ZZZZASecondWindowTests`, UUID temp dir in `V2ScreenshotCaptureTests`, removed 7 zero-caller unused symbols, fixed 3 inaccurate comments.
- `eb563831`, `08a76310` (`-wip-crash-codecs`): `CSonoKeepCodecs/sk_vorbis.c` 4 UBSan-proven signed overflows fixed (0 UBSan errors after); 4 Docker-proven Swift bounds/overflow traps fixed in `NativeOpusDecoder`, `BinaryUtils`, `WaveformAnalyzer`, and `StreamingStereoResampler`.
- `19e78f2f`, `1a9788c1`, `a6c0f07f` (`-wip-crash-async` + Fault #101): `MacOpenSubsonicServer.start` `.cancelled` continuation resume, lock-synchronized callbacks (`MacOpenSubsonicServer`, `MacRemoteControlServer`, `SyncPeerBrowser`, `FolderWatcher`), `weak var state` in `MacListeningFlightCoordinator` & `MusicWorkspace` (including `HoldBenchView` live-polling merge), and Fault #101 (`!starting` guard + `CancellationError` suppression + deterministic test).
- `63a345aa`: Kept only the passing tests from `1c0fa1bb` (`CoreCrashSafetyTests.swift`, 4/4 passed in Docker against `claude/all`'s `VirtualTagEngine`, leaving `-wip-crash-core` code out per #99).

## Open
- Waiting for Mac & iPhone CI results on Part 1 push.
- **Part 2 (starting now)**: >=30 minutes ASan/UBSan damaged-file fuzzing on Linux across every C/Swift decoder, tag reader/writer, playlist parser, CUE sheet parser, lyrics parser, look/theme files, backups/setup bundles, and sync wire messages.
- **Part 3**: Linux TSan stress testing on queue, database pool, import, sync engine, and artwork cache.
- **Part 4**: Repo-wide reachable audit of force unwraps, `unowned`, unchecked array indexing, integer overflow, and main-thread/lock deadlocks.

## Ideas Too Risky Before the Next Version
- Protocol redesigns that would break compatibility with already-paired devices or require coordinated multi-platform wire format migrations.
