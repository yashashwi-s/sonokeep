# SonoKeep 1.1 Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Title:** SonoKeep: Your Music Library, Back on Your Mac
- **Headline:** Your music library, back on your Mac.
- **Intro:** Play the music you own, as a wall of albums or a fast song list. Bring your playlists, ratings and play counts from the app you use now. No subscription, and your files stay untouched unless you say so.
- **Category:** Music / Audio (macOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Version:** `1.1.0`
- **Price:** Free. No subscription, no account. Every feature in 1.1 is free, including all 5 accents (System, Vermilion, Slate Blue, Forest, Graphite).
- **What's Next:** iPhone sync. Take your albums and playlists with you, without a streaming subscription. It is not in SonoKeep yet. I will give a date when it works.
- **Minimum OS:** macOS 14.0 Sonoma or later (Universal: Apple Silicon `arm64` & Intel `x86_64`, `minos 14.0` on both slices)
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Bundle Identifier:** `audio.sonokeep.mac`
- **Closing Line:** It's your music. Keep it.

## What's New in 1.1.0

- **Start in a Minute:** One-screen setup lets you tell SonoKeep where your music is, pick Albums or Songs, and start playing while it finds the rest. SonoKeep opens where you left off.
- **Unified Layouts & Customisation:** Show, hide, and reorder sidebar items (Folders visible by default); pick Compact, Standard, or Comfortable row density; choose per-layout columns; set the right side panel to Queue, Lyrics, Artwork/Inspector, or None; and Save, Rename, Duplicate, Delete, or Reset named layouts (`^⌘1` to `^⌘4` for the 4 built-ins).
- **All 5 Accents Free:** System, Vermilion, Slate Blue, Forest, and Graphite included with zero paywall.
- **Read-Only Edit Preservation:** Edited tags and covers stay in SonoKeep through rescans and file changes without modifying your files. Cover art matches are previewed before you choose one.
- **Album Grid Arrow Navigation & SQLite Album Scaling:** Keyboard arrow navigation across album covers, plus SQLite-backed Album queries scaling cleanly across 50,000 and 200,000-track catalogs.

## Technical Architecture

- **Stack:** Native Swift, AppKit (`NSTableView`), SwiftUI, CoreAudio HAL, and on-disk SQLite WAL with FTS5 full-text search.
- **App Size (Universal Build):** `41 MB` installed `.app` bundle, `17 MB` `.pkg` download, with zero third-party SwiftPM packages (links only Apple system frameworks and system `libsqlite3`) and zero external binaries.
- **Sandbox & Security:** Runs under macOS App Sandbox with 4 minimal entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`).
- **Large-Library Benchmarks (On-Disk SQLite WAL + FTS5, Apple M2 8 GB):**
  - **Virtualized Catalog Store (500,000 tracks on disk):** `20.1 ms` cold DB open + stats, `0.55 ms` median broad FTS5 search (`2.28 ms` p95), `18.8 MiB` steady catalog-store footprint in virtualized All Tracks mode (lazy page cache, 0 idle sockets).
  - **SQLite Album Scaling:** Fast SQLite-backed Album queries at 50,000 and 200,000 tracks.
  - **Idle network sockets:** `0`.

## Key Capabilities

- **Serious Sound When You Want It:** Exclusive Mode for USB DACs, automatic per-track hardware sample-rate switching up to 384 kHz PCM, native DSD64/DSD128 over PCM (DoP v1.1), 10-band graphic and parametric EQ, AutoEQ headphone profiles, Bauer crossfeed, ReplayGain 2.0, and live Signal Path verification. Leave them alone and it just plays.
- **Your Files Stay Yours:** SonoKeep reads your folders where they are and does not change them. Edited tags and covers stay in SonoKeep through rescans and file changes. If you choose to write tags with Safe Tag Writing, it saves a `.sktagbak` backup first so you can undo the edit. CUE sub-track edits always stay library-only.
- **Bring Your History With You:** Import playlists, ratings, play counts and Date Added from Apple Music, MusicBee, foobar2000 (`.fpl` and `foo_playcount`) and Swinsian 3. What carries over depends on what your old app can share.
- **Library Curation & Portable Sync:** Multi-pane Column Browser (`⇧⌘B`), dedicated Classical Works and Movements view, single-file and multi-file CUE sheets, Tag Workbench, New Music Inbox (with atomic rollback undo), in-process FFT Spectrogram (`⇧⌘Y`), quality-aware Duplicate Matrix, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), opt-in AccurateRip & offline EAC/XLD `.log` parsing, local Year in Review, Collection Insights, on-device Sonic Radio, Digital Booklets (`⌥⌘B`), and Portable Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods.

## Supported Formats (Mac App Store Edition: 12 Built-In Formats + Playlists & CUE)

- **12 Built-In Formats (Zero External Binaries):** FLAC, ALAC, MP3, AAC, M4A, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and Monkey's Audio (APE).
- **Zero External Binaries:** The Mac App Store edition does not bundle or run FFmpeg, `fpcalc`, or Discord IPC.
- **Playlists & Disc Sheets:** M3U, M3U8, PLS, XSPF, single-file and multi-file CUE sheets.

## Privacy Summary

- Offline by default with zero accounts, zero analytics, zero ad SDKs, zero crash telemetry, and zero idle network connections.
- All library metadata, playlists, ratings, play counts, and `.sktagbak` rollback snapshots stay strictly local on the user's Mac.
- Optional connected features (Last.fm and ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, opt-in AccurateRip verification, and local-network AirPlay/OpenHome/Cast renderer discovery) are off by default or run only on direct user action.

## Links

- **Website:** `https://sonokeep.com`
- **Changelog:** `https://sonokeep.com/changelog`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`
- **Contact:** `yashashwisinghania@gmail.com` / `https://yashashwi.me`
