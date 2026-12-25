# NEON Progress — Mac Speed (`claude/neon-speed`)

Started: 2026-12-25T05:00:00Z (base: `origin/claude/all` at `e6c4bb7f`).
Goal: Mac app speed (clicks/keys/observation, launch, memory/caches/leaks, battery/idle timers, lists/scrolling/artwork).

## Done
*(None yet — initial audit in progress.)*

## Open
- Area 1 (Clicks, AppState, Observation, Repeated DB reads): auditing `Sources/SonoKeepUI/State/`, `Sources/SonoKeepUI/Browser/`, `Sources/SonoKeepUI/Player/`, `Sources/SonoKeepUI/Chrome/`, `Sources/SonoKeepUI/Inspector/`.
- Area 2 (Launch & Bootstrap): auditing `Sources/SonoKeepApp/` and `AppState` bootstrap path.
- Area 3 (Memory, Caches, Leaks): auditing caches, closures, observers, tasks, timers across `Sources/SonoKeepUI/`, `Sources/SonoKeepMetadata/`, `Sources/SonoKeepCore/`.
- Area 4 (Battery & Idle Work): auditing timers, display links, meters, visualizers, Dock tile / Now Playing updaters.
- Area 5 (Lists & Artwork): auditing song table, album grid, queue, search results, cover decoding.

## Ideas Too Risky Before Launch
*(None yet.)*

## FOR THE WEBSITE
*(Verified before/after speed facts with proof will be recorded here as each optimization is proven.)*

## Notes & Decisions
- `CreateTrigger` failed on server (missing OAuth offline grant); keeping a live background alarm (`sleep 1500; date`) continuously per owner's instruction.
- `gh api repos/yashashwi-s/sonokeep/releases/495869507` currently returns HTTP 403 (`Resource not accessible by integration`); will re-check hourly in case access changes.
- Swift 6 Linux Docker image (`swift:6.0-noble`) is pulled and ready for compiling/running standalone proofs and 50,000 / 500,000-song benchmarks.
- Checking `origin/claude/neon-check:NEON-CHECK.md` and peer `origin/claude/neon-*` branches hourly and before touching shared/edge files.
