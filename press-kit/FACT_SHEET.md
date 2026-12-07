# SonoKeep Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Tagline:** Native macOS local music library manager and bit-perfect CoreAudio player.
- **Category:** Music / Audio (macOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Launch Price:** Coming Free to the Mac App Store (no subscriptions, no desktop feature paywalls)
- **Minimum OS:** macOS 14.0 Sonoma or later (Universal: Apple Silicon `arm64` & Intel `x86_64`, `minos 14.0` on both slices)
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Bundle Identifier:** `audio.sonokeep.mac`
- **Release Build:** `1.0.0 (3)`

## Technical Architecture

- **Stack:** Native Swift, AppKit (`NSTableView`), SwiftUI, CoreAudio HAL, and on-disk SQLite WAL with FTS5 full-text search.
- **App Size (Universal Build `1.0.0 (3)`):** `41 MB` installed `.app` bundle, `17 MB` `.pkg` download, with zero third-party SwiftPM packages (links only Apple system frameworks and system `libsqlite3`) and zero external binaries.
- **Sandbox & Security:** Runs under macOS App Sandbox with 4 minimal entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`).
- **Large-Library Benchmarks (On-Disk SQLite WAL + FTS5, Apple M2 8 GB):**
  - **Virtualized Catalog Store (500,000 tracks on disk):** `20.1 ms` cold DB open + stats, `0.55 ms` median broad FTS5 search, `18.8 MiB` steady catalog-store footprint in virtualized All Tracks mode (lazy page cache, 0 idle sockets).
  - **Full-Library Hydrated Browse Views (200,000 tracks loaded in RAM for Albums / Artists / Radio):** `0.95 s` full load on Apple Silicon (`1.51 s` Intel Rosetta), `304 MiB` steady physical footprint on Apple Silicon (`359 MiB` under Rosetta).
  - **Idle network sockets:** `0`.

## Key Capabilities

- **Bit-Perfect USB DAC Output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/DSD128 over PCM (DoP v1.1), and a live Signal Path inspector.
- **Real-Time Lock-Free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, mastering-quality resampling, and sample-accurate A-B looping.
- **Read-Only Default & Safe Tag Writing:** Indexes folders in place in Library Only mode so archival drives and NAS mounts stay untouched. Opt-in Safe Tag Writing writes tags atomically and stores compact `.sktagbak` rollback snapshots. CUE sub-track edits always remain library-only.
- **Library Curation:** Multi-pane Column Browser, dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheets, Tag Workbench with Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), Smart Playlists, Virtual Tags, and Swinsian 3 / Apple Music XML import.
- **macOS Craft:** Menu Bar Mini Player, Floating Mini Player (`⌥⌘M`), Command Palette (`⌘K`), customizable native toolbar, multi-tab browsing, Finder drag-and-drop, Spotlight integration, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, `sonokeep://` URLs, VoiceOver support, Reduce Motion support, and Light/Dark appearance.

## Supported Formats (Mac App Store Edition: 12 Built-In Formats + Playlists & CUE)

- **12 Built-In Formats (Zero External Binaries):** FLAC, ALAC, MP3, AAC, M4A, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and Monkey's Audio (APE).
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
