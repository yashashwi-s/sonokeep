# NEON-PROGRESS — Library, Scan, Search, Tags, Sync (`claude/neon-library`)

Base: `origin/claude/all` (`e6c4bb7f`, 2026-12-25T05:00Z).
Owner checks: `gh api repos/yashashwi-s/sonokeep/releases/495869507` currently returns HTTP 403 for this integration token; will re-check hourly. `claude/neon-check` checked hourly once active.
Wake-up alarm: running background `sleep 1500` loop (CreateTrigger unavailable on server due to offline OAuth precondition).

## Done (commit, proof)
*(none yet)*

## Open (file, line)
- Investigating Area 1 (Speed: scan, rescan, search, smart playlists, statistics, duplicate finder, importers) with 50k and 500k synthetic libraries in Swift 6 Linux lab.
- Investigating Area 2 (Data-safety: races, disconnects, external file edits, special chars/long paths/Unicode, empty/huge/broken files, cancellation).
- Investigating Area 3 (Tag codecs spec audit & damaged-file fuzzing across ID3, FLAC/Vorbis, MP4, Ogg/Opus, APEv2, RIFF/WAV/AIFF/DSD, RawAAC, SafeTagWriter).
- Investigating Area 4 (Phone & portable drive sync: lost, doubled, resurrected tracks/plays/ratings/playlists).

## Ideas too risky before launch
*(none yet)*

## FOR THE WEBSITE
*(Verified visitor-facing facts with before/after measurements will be added here as each item is proved.)*
