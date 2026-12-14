# SonoKeep 1.1 Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Title:** SonoKeep: Your Music Library, Back on Your Mac, iPhone & iPad
- **Headline:** Your music. Yours to keep.
- **Intro:** Play the music you own across Mac, iPhone, and iPad, as a wall of albums or a fast song list. Bring your playlists, ratings, and play counts from the app you use now, and sync directly over local Wi-Fi without a cloud account. No subscription, and your files stay untouched unless you say so.
- **Category:** Music / Audio (macOS, iOS, iPadOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Version:** `1.1.0`
- **Price:** Free on Mac, iPhone, and iPad. Every playback, library, navigation, and Wi-Fi/DAP sync feature is free, including all 5 core accents (System, Vermilion, Slate Blue, Forest, Graphite) and 4 core themes (Paper, Graphite Dark, Studio, Studio Mono). Optional `$19.99` one-time Universal Purchase **Studio Pass** (cosmetics only, Apple Family Shareable) unlocks extra Studio skins, custom accents, typography, Theater Mode, Now Playing stages, Home shelf styles, and alternate app icons across Mac, iPhone, and iPad, synced over local Wi-Fi.
- **Platforms & Minimum OS:**
  - macOS 14.0 Sonoma or later (Universal: Apple Silicon `arm64` & Intel `x86_64`, `minos 14.0` on both slices)
  - iPhone & iPad: iOS 17.0 / iPadOS 17.0 or later
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Universal Bundle Identifier:** `audio.sonokeep.mac` (macOS, iOS & iPadOS Universal Purchase)
- **Closing Line:** It's your music. Keep it.

## What's New in 1.1.0

- **iPhone & iPad Apps (iOS/iPadOS 17.0+):** Native SwiftUI companion apps sharing the SQLite catalog and audio engine, with customizable Home shelves, saved queues, synced LRC lyrics, per-output 10-band EQ, typo-tolerant fuzzy search, tag editor, Local Album Notes, CarPlay, Home Screen widgets, and an adaptive iPad split layout with persistent playback controls.
- **Direct Wi-Fi Sync (`SKS2` Open Protocol):** Local-network TLS pairing and incremental delta sync between Mac, iPhone, and iPad with zero cloud accounts, per-device transcoding (original lossless, AAC 256/320, or 16/44.1 ALAC), configurable space limits up to 512 GB, and bidirectional metadata, play count, and playlist updates (`docs/SKS2_PROTOCOL.md`).
- **Redesigned Mac Settings & Appearance:** Searchable Settings window (`⌘F`) with keyboard navigation, unified color and theme tokens across all three platforms (Paper, Graphite Dark, Studio, Studio Mono; 5 free accents), adaptive WCAG AA Light/Dark button contrast, and SonoKeep Charter + Star on GitHub links.
- **Digital Mixtape:** Package any playlist into a self-contained portable mixtape folder with cover art, liner notes, and relative playlists.
- **Streaming Playlist Matcher:** Import exported playlist files (CSV, TXT, M3U, M3U8) and match songs against your local music library with interactive match review.
- **Local Album Notes:** Write private liner notes per album on Mac, iPhone, and iPad, stored strictly locally with Markdown archive export.
- **Building on 1.1.0 Foundations:** One-screen setup with play while scanning, unified customisable layouts (`^⌘1` to `^⌘4`), read-only edit preservation across rescans, Album Grid arrow navigation, and 50k/200k SQLite-backed Album scaling.

## Technical Architecture

- **Stack:** Native Swift, AppKit (`NSTableView`), SwiftUI, CoreAudio HAL, Network.framework TLS (`SKS2`), and on-disk SQLite WAL with FTS5 full-text search.
- **App Size (Universal macOS Build):** `41 MB` installed `.app` bundle, `17 MB` `.pkg` download, with zero third-party SwiftPM packages (links only Apple system frameworks and system `libsqlite3`) and zero external binaries.
- **Sandbox & Security:** Runs under macOS App Sandbox with 4 minimal entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`).
- **Large-Library Benchmarks (On-Disk SQLite WAL + FTS5):**
  - **Mac Virtualized Catalog Store (500,000 tracks on disk, Apple M2 8 GB):** `20.1 ms` cold DB open + stats, `0.55 ms` median broad FTS5 search (`2.28 ms` p95), `18.8 MiB` steady catalog-store footprint in virtualized All Tracks mode (lazy page cache, 0 idle sockets).
  - **Mac SQLite Album Scaling:** Fast SQLite-backed Album queries at 50,000 and 200,000 tracks.
  - **iOS/iPadOS 50,000-Track Budgets:** Sub-100 ms cold DB open, sub-15 ms p95 fuzzy search, sub-15 ms tap-to-first-PCM, and fast delta sync over `SKS2`.
  - **Idle network sockets:** `0`.

## Key Capabilities

- **Serious Sound When You Want It:** Exclusive Mode for USB DACs, automatic per-track hardware sample-rate switching up to 384 kHz PCM, native DSD64/DSD128 over PCM (DoP v1.1), 10-band graphic and parametric EQ, AutoEQ headphone profiles, Bauer crossfeed, ReplayGain 2.0, and live Signal Path verification. Leave them alone and it just plays.
- **Your Files Stay Yours:** SonoKeep reads your folders where they are and does not change them. Edited tags and covers stay in SonoKeep through rescans and file changes. If you choose to write tags with Safe Tag Writing, it saves a `.sktagbak` backup first so you can undo the edit. CUE sub-track edits always stay library-only.
- **Bring Your History With You:** Import playlists, ratings, play counts, and Date Added from Apple Music, MusicBee, foobar2000 (`.fpl` and `foo_playcount`), and Swinsian 3, or match exported streaming playlists against local files with Streaming Playlist Matcher. What carries over depends on what your old app can share.
- **Library Curation, Mixtapes & Portable Sync:** Multi-pane Column Browser (`⇧⌘B`), dedicated Classical Works and Movements view, single-file and multi-file CUE sheets, Digital Mixtape export, Local Album Notes, Tag Workbench, New Music Inbox (with atomic rollback undo), in-process FFT Spectrogram (`⇧⌘Y`), quality-aware Duplicate Matrix, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), opt-in AccurateRip & offline EAC/XLD `.log` parsing, local Year in Review, Collection Insights, on-device Sonic Radio, Digital Booklets (`⌥⌘B`), Direct Wi-Fi Sync (`SKS2`) for iPhone and iPad, and Portable Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods.

## Supported Formats (Mac App Store Edition: 12 Built-In Formats + Playlists & CUE)

- **12 Built-In Formats (Zero External Binaries):** FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and Monkey's Audio (APE).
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
