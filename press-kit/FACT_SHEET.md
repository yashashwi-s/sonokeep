# SonoKeep Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Tagline:** Native macOS local music library manager and bit-perfect CoreAudio player.
- **Category:** Music / Audio (macOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Launch Price:** Free on the Mac App Store (no subscriptions, no desktop feature paywalls)
- **Minimum OS:** macOS 14.0 Sonoma or later (Universal: Apple Silicon `arm64` & Intel `x86_64`, `minos 14.0` on both slices)
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Bundle Identifier:** `audio.sonokeep.mac`
- **Shipped Build:** `1.0 (2)`

## Technical Architecture

- **Stack:** Native Swift, AppKit (`NSTableView`), SwiftUI, CoreAudio HAL, and on-disk SQLite WAL with FTS5 full-text search.
- **App Size (Universal Build `1.0 (2)`):** `28 MB` installed `.app` bundle (`28,856 KiB` Universal binary with `Assets.car` + `AppIcon.icns`), `12 MB` (`12.3 MB`) `.pkg` / `.zip` download, with zero third-party SwiftPM packages (links only Apple system frameworks and system `libsqlite3`) and zero external binaries.
- **Sandbox & Security:** Runs under macOS App Sandbox with 4 minimal entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`).
- **200,000-Track On-Disk SQLite WAL + FTS5 Benchmarks (Real `429.6 MiB` DB, Apple M2 8 GB, Release MAS Build `1.0 (2)`):**
  - **Apple Silicon (`arm64`):** `2.4 ms` cold DB open + stats (`0.66 s` median cold app launch on M2), `0.95 s` (`948 ms`) full 200k track-list load (`fetchAllTracks`), `0.14 to 0.42 ms` targeted/scoped FTS5 queries, `50 to 69 ms` broad genre/label searches (`65 to 68 ms` warm median across 12 mixed broad+scoped queries; `~719 ms` worst-case 200k-row match), `304 MiB` steady physical footprint with all 200k tracks resident (`693 MiB` steady RSS, `852 MiB` peak RSS during load burst).
  - **Intel (`x86_64` under Rosetta on M2):** `45.8 ms` cold DB open + stats, `1.51 s` (`1,509 ms`) full 200k track-list load (`fetchAllTracks`), `0.19 to 1.26 ms` targeted/scoped FTS5 queries, `79 to 110 ms` broad genre/label searches (`101 to 105 ms` warm median; `~1,193 ms` worst-case 200k-row match), `359 MiB` steady physical footprint with all 200k tracks resident (`212 MiB` steady RSS, `514 MiB` peak RSS).
  - **Idle network sockets:** `0`.

## Key Capabilities

- **Bit-Perfect USB DAC Output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/DSD128 over PCM (DoP v1.1), and a live Signal Path inspector.
- **Real-Time Lock-Free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, mastering-quality resampling, and sample-accurate A-B looping.
- **Read-Only Default & Safe Tag Writing:** Indexes folders in place in Library Only mode so archival drives and NAS mounts stay untouched. Opt-in Safe Tag Writing writes tags atomically and stores compact `.sktagbak` rollback snapshots. CUE sub-track edits always remain library-only.
- **Library Curation:** Multi-pane Column Browser, dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheets, Tag Workbench with Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), Smart Playlists, Virtual Tags, and Swinsian 3 / Apple Music XML import.
- **macOS Craft:** Menu Bar Mini Player, Floating Mini Player (`⌥⌘M`), Command Palette (`⌘K`), customizable native toolbar, multi-tab browsing, Finder drag-and-drop, Spotlight integration, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, `sonokeep://` URLs, VoiceOver support, Reduce Motion support, and Light/Dark appearance.

## Supported Formats (Mac App Store Edition: 8 Native Formats + Playlists & CUE)

- **8 Native Formats (Zero External Binaries):** FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF.
- **Zero External Binaries:** The Mac App Store edition does not bundle or run FFmpeg, `fpcalc`, or Discord IPC.
- **Playlists & Disc Sheets:** M3U, M3U8, PLS, XSPF, single-file and multi-file CUE sheets.

## Privacy Summary

- Offline by default with zero accounts, zero analytics, zero ad SDKs, zero crash telemetry, and zero idle network connections.
- All library metadata, playlists, ratings, play counts, and `.sktagbak` rollback snapshots stay strictly local on the user's Mac.
- Optional connected features (Last.fm and ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, and local-network AirPlay/OpenHome/Cast renderer discovery) are off by default or run only on direct user action.

## Links

- **Website:** `https://sonokeep.com`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`
- **Contact:** `support@sonokeep.com` / `https://yashashwi.me`
