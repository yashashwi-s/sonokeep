# NEON-PROGRESS (claude/neon-mobile)

Area: iPhone and iPad app — speed, battery, bugs (`iOS/` and shared code it uses).
Base: `origin/claude/all` (`e6c4bb7f`, checked 2026-12-25T04:55Z).

## Decisions & Environment Notes
- Alarm mechanism: `create_trigger` failed with server-side `unauthorized_client` (no offline grant), so per owner's Mac instructions we keep a `sleep 1500; date` background task running continuously until 2026-12-27 08:00 IST (`2026-12-27T02:30:00Z`).
- Owner release comments check: `gh api repos/yashashwi-s/sonokeep/releases/495869507` returns HTTP 403 (`Resource not accessible by integration`) with current scoped GitHub token, and unauthenticated GitHub API hits shared IP rate limits. Will re-check hourly / via HTML fallback if accessible.
- Linux Swift 6 lab: pulling `mirror.gcr.io/library/swift:6.0-noble` to run standalone Swift 6 proofs and 50,000 / 500,000 song benchmarks.

## Done
*(None proved yet — audit underway.)*

## Open
- NIO-1: Auditing iOS/iPadOS 50,000-song tap/scroll speed, artwork decoding, memory limits, and app launch.
- NIO-2: Auditing iOS background playback (interruptions, route changes, Lock Screen/Control Center, queue restore, sleep timer) and battery drain (timers, background work, network discovery).
- NIO-3: Auditing iOS imports (Files, Wi-Fi transfer, app folder, broken connections, full storage, same names, large files, cancellation) and data-loss races (sync, import, edits, deletion).

## FOR THE WEBSITE
*(Verified, measured facts with proofs will be added here as each item is proved.)*

## Ideas Too Risky Before Launch
*(To be recorded if encountered.)*
