# NEON Safety Progress (`claude/neon-safety`)

Started: 2026-12-25T05:05:00Z from `origin/claude/all` (`e6c4bb7f`).
Scope: Security, crashes/concurrency, tests, and safe clean-code across the entire repository.

## Notes
- Recurring scheduler tool returned an OAuth precondition error on this host (`unauthorized_client`), so work proceeds continuously in this session with regular `[skip ci]` commits and pushes.
- Owner release comments endpoint returned 403 for this GitHub integration token (`Resource not accessible by integration`); checked periodically in case access changes.
- Local verification uses Docker `sonokeep-swift6` (Swift 6.0.3 + SQLite3 + zlib) for isolated Linux-buildable harnesses and benchmarks, plus Mac/iPhone CI checks at most every 3 hours before 19:00 UTC and every 90 minutes afterward.

## Done
(None yet)

## Open
- Auditing security surfaces (network listeners, sync/remote pairing, external paths/playlists/archives, URLs, keychain, logging, downloads) — findings kept out of public notes until repaired.
- Auditing crash vectors (force unwraps/casts, array bounds, integer overflow, `unowned`, Swift 6 data races / `@unchecked Sendable`, uncancelled `Task`s).
- Auditing test suite (no-op tests, flaky tests, untested data-loss paths, slow tests).
- Auditing clean code (dead code, duplicated logic with drift, wrong comments).

## Ideas Too Risky Before Launch (Jan 4, 2027)
(None yet)
