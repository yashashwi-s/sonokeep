# NEON Safety Progress (`claude/neon-safety`)

Started: 2026-12-25T05:05:00Z from `origin/claude/all`.
Merged `origin/claude/all` (`5c93aae4`) on 2026-12-25T08:42:00Z.
Scope: Security, crashes/concurrency, tests, and safe clean-code across the entire repository.

## Notes
- Addressed `NEON-CHECK.md` Fault #1: removed planned date from the risky-ideas heading.
- Local verification uses Docker `sonokeep-swift6` (Swift 6.0.3 + SQLite3 + zlib) for isolated Linux-buildable proofs, followed by real Mac and iPhone CI checks on `claude/neon-safety`.
- Security repairs are committed together with tests using neutral descriptions; no open security details are recorded in public files.

## Done
(Repairs in progress — first batch being verified and tested against `5c93aae4`.)

## Open
- Implementing and verifying Batch 1 repairs (data safety, path handling, Read-Only policy consistency, and test coverage) against `origin/claude/all` (`5c93aae4`).

## Ideas Too Risky Before the Next Version
(None yet)
