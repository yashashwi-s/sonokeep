# SonoKeep Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Tagline:** Native macOS local music library manager and bit-perfect CoreAudio player.
- **Category:** Music / Audio (macOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Launch Price:** Free on the Mac App Store (no subscriptions, no desktop feature paywalls)
- **Minimum OS:** macOS 14.0 Sonoma or later (Apple Silicon `arm64` release builds verified; universal `arm64`/`x86_64` supported from source)
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Bundle Identifier:** `audio.sonokeep.mac`

## Technical Architecture

- **Stack:** Native Swift, AppKit (`NSTableView`), SwiftUI, CoreAudio HAL, and on-disk SQLite WAL with FTS5 full-text search.
- **App Size:** `14 MB` installed (`6.2 MB` zipped download), with zero third-party SwiftPM packages (links only Apple system frameworks and system `libsqlite3`).
- **Sandbox & Security:** Runs under macOS App Sandbox with 4 minimal entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`).
- **Runtime Footprint (Apple M2, 8 GB):** `0.66 s` median cold launch across 5 trials (`1.80 s` first cold launch); `0.08%` average idle CPU (`0.00%` median) over a 30s sample, `67 MB` median RAM, and `0` idle network sockets.
- **200,000-Track On-Disk SQLite WAL + FTS5 Catalog (Apple M2, 8 GB):** `0.22 ms` to `0.32 ms` warm targeted FTS5 needle search (`Scale200kBenchmarkTests` release), `10.1 ms` cold first needle query, `48.6 ms` warm median across 50 mixed broad+scoped queries (limit 200), and `0.20 ms` materialized library statistics (`0.04 ms` in tight release benchmark).

## Key Capabilities

- **Bit-Perfect USB DAC Output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/DSD128 over PCM (DoP v1.1), and a live Signal Path inspector.
- **Real-Time Lock-Free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, mastering-quality resampling, and sample-accurate A-B looping.
- **Read-Only Default & Safe Tag Writing:** Indexes folders in place in Library Only mode so archival drives and NAS mounts stay untouched. Opt-in Safe Tag Writing writes tags atomically and stores compact `.sktagbak` rollback snapshots. CUE sub-track edits always remain library-only.
- **Library Curation:** Multi-pane Column Browser, dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheets, Tag Workbench with Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), Smart Playlists, Virtual Tags, and Swinsian 3 / Apple Music XML import.
- **macOS Craft:** Menu Bar Mini Player, Floating Mini Player (`⌥⌘M`), Command Palette (`⌘K`), customizable native toolbar, multi-tab browsing, Finder drag-and-drop, Spotlight integration, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, `sonokeep://` URLs, VoiceOver support, Reduce Motion support, and Light/Dark appearance.

## Supported Formats (13 Audio Formats + Playlists & CUE)

- **8 Native Formats (Out of the Box):** FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF.
- **5 Extended Formats (Via Optional Local FFmpeg):** Ogg Vorbis, Opus, WavPack, APE, WMA.
- **Playlists & Disc Sheets:** M3U, M3U8, PLS, XSPF, single-file and multi-file CUE sheets.

## Privacy Summary

- Offline by default with zero accounts, zero analytics, zero ad SDKs, zero crash telemetry, and zero idle network connections.
- All library metadata, playlists, ratings, play counts, and `.sktagbak` rollback snapshots stay strictly local on the user's Mac.
- Optional connected features (Last.fm and ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, and local-network AirPlay/OpenHome/Cast renderer discovery) are off by default or run only on direct user action.

## Links

- **Website:** `https://sonokeep.vercel.app`
- **Support:** `https://sonokeep.vercel.app/support`
- **Privacy Policy:** `https://sonokeep.vercel.app/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`
- **Developer:** `https://yashashwi.me`
