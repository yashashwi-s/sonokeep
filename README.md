# SonoKeep: Your Music Library, Back on Your Mac, iPhone & iPad

[![CI](https://github.com/yashashwi-s/sonokeep/actions/workflows/ci.yml/badge.svg)](https://github.com/yashashwi-s/sonokeep/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![macOS 14.0+ Universal](https://img.shields.io/badge/macOS-14.0%2B%20Universal%20(Apple%20Silicon%20%26%20Intel)-black.svg)](https://sonokeep.com)
[![iOS & iPadOS 17.0+](https://img.shields.io/badge/iOS%20%26%20iPadOS-17.0%2B-black.svg)](https://sonokeep.com)
[![Zero Third-Party Packages](https://img.shields.io/badge/SwiftPM%20Dependencies-0-brightgreen.svg)](Package.swift)

**Your music library, back on your Mac, iPhone, and iPad.**

Play the music you own, as a wall of albums or a fast song list. Bring your playlists, ratings, and play counts from the app you use now. Sync directly over local Wi-Fi from your Mac to your iPhone and iPad with zero cloud accounts. No subscription, and your files stay untouched unless you say so.

Website: [sonokeep.com](https://sonokeep.com) | Support: [sonokeep.com/support](https://sonokeep.com/support) | Changelog: [sonokeep.com/changelog](https://sonokeep.com/changelog) | Press Kit: [press-kit/](press-kit/) | Sync Spec: [docs/SKS2_PROTOCOL.md](docs/SKS2_PROTOCOL.md)

![SonoKeep Dark Library View](press-kit/screenshots/01-dark-library.png)

## A Home for the Music You Already Have

CDs you ripped, albums you bought, files you have kept for years. All in one place, across your Mac, iPhone, and iPad.

### Start in a Minute

Tell SonoKeep where your music is. You can start playing while it finds the rest.

### Bring Your History With You

Import playlists, ratings, play counts, and Date Added from Apple Music, MusicBee, foobar2000, and Swinsian 3. You can also match exported streaming playlists (CSV, TXT, M3U, M3U8) against tracks you already own locally with the **Streaming Playlist Matcher**. What carries over depends on what your old app can share.

### Albums or Songs. Your Call.

Flip through covers, narrow things down by genre and artist, or type a few letters and jump to the song. SonoKeep opens where you left off. Keep private **Local Album Notes** on Mac, iPhone, and iPad with Markdown archive export, or bundle a curated playlist into a portable **Digital Mixtape** with cover art and liner notes.

### Make It Yours

Choose what's in the sidebar, how dense the list is, which columns you see, and what sits beside your music. Save it as a layout and switch any time.

- **Searchable Mac Settings, Customisation Studio & Waves 1–3 (1.1.0):** Redesigned Settings window with instant search (`⌘F`), Customisation Studio with free navigation basics (Column Browser Top/Left Rail, A–Z Index, Footer Status Bar, Toolbar Commands), Audio Units hosting, per-device Auto-EQ, Raw Tag Inspector, Multi-Library Switcher, Queue-Replacement Undo (`⌘Z`), pause on headphone/DAC unplug, and Wi-Fi customisation sync across Mac, iPhone, and iPad.
- **Sidebar customization:** Show, hide, and reorder sidebar items (Folders is visible by default).
- **Row density & columns:** Pick Compact, Standard, or Comfortable rows and configure columns per layout.
- **Right side panel:** Keep Queue, Lyrics, Artwork/Inspector, or None beside your music.
- **Named layouts:** Save, Rename, Duplicate, Delete, or Reset layouts, and jump between the 4 built-ins with `^⌘1` to `^⌘4`.
- **All 5 core accents & 4 core themes included free:** System, Vermilion, Slate Blue, Forest, and Graphite alongside Paper, Graphite Dark, Studio, and Studio Mono themes, 4 text sizes (`⌘=` / `⌘-`), and Album Grid arrow-key navigation.

### Find the Missing Covers

See the matches before you choose one. In read-only mode, covers are saved in SonoKeep and not in your files.

### Your Files Stay Yours

SonoKeep reads your folders where they are and does not change them. If you choose to write tags, it saves a backup first so you can undo the edit.

- **Read-only edit preservation:** Edited tags and covers stay in SonoKeep through rescans and file changes without modifying your files on disk.
- **Safe Tag Writing:** Opt in when you want to write tags to disk; atomic `.sktagbak` snapshots let you undo every edit cleanly. CUE sub-track edits always stay library-only so shared album audio files are never overwritten.

### Serious Sound When You Want It

Exclusive Mode for USB DACs, automatic sample-rate switching, DSD64/128, parametric EQ, and headphone profiles. Leave them alone and it just plays.

- **Bit-perfect USB DAC output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic hardware sample-rate switching per track up to 384 kHz PCM, live Signal Path verification, and native DSD64/DSD128 over DoP v1.1.
- **Real-time lock-free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer crossfeed, ReplayGain 2.0 with soft-knee limiter, and sample-accurate A-B looping.
- **12 built-in formats (zero external binaries):** Decodes `FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`, `Ogg Vorbis`, `Opus`, `WavPack`, and `APE` in-process inside the Mac App Store sandbox with zero FFmpeg, zero `fpcalc`, and zero Discord IPC.

## iPhone, iPad & Direct Wi-Fi Sync (iOS/iPadOS 17.0+)

Take your albums, playlists, ratings, and play counts with you without a streaming subscription or cloud locker.

- **iPhone & iPad native apps (`iOS/iPadOS 17.0+`):** Built on the same SQLite catalog and audio engine, with customizable Home shelves, saved queues, synced LRC lyrics, per-output 10-band EQ, fuzzy typo-tolerant search, tag editing, Local Album Notes, CarPlay, Home Screen widgets, and a dedicated iPad split layout with persistent playback controls.
- **Direct Wi-Fi Sync over open `SKS2` protocol:** Local-network TLS pairing and fast incremental delta sync between Mac, iPhone, and iPad. Supports original lossless transfer or on-the-fly AAC 256/320 / 16-bit 44.1 kHz ALAC transcoding, configurable space limits up to 512 GB, and bidirectional play counts, ratings, playlists, tag edits, and Studio customisations. Read the full open protocol spec in [docs/SKS2_PROTOCOL.md](docs/SKS2_PROTOCOL.md).
- **Portable & Folder Sync:** Sync directly to DAPs, SD cards, USB drives, car drives, and Rockbox iPods.

## Scale, Curation & Portable Sync

- **Measured 500,000-track Mac catalog performance (Apple M2 8 GB, Release build, SQLite WAL + FTS5):** `20.1 ms` cold library open, `0.55 ms` median (`2.28 ms` p95) broad search, and `18.8 MiB` steady catalog store physical memory (`VirtualizedTrackStore`), plus 50k/200k SQLite-backed Album scaling. See [docs/RELEASE_VERIFICATION_EVIDENCE.md](docs/RELEASE_VERIFICATION_EVIDENCE.md).
- **Library tools:** Multi-pane Column Browser (`⇧⌘B`), Classical Works and Movements, single and multi-file CUE sheets, Digital Mixtape export, Streaming Playlist Matcher, Local Album Notes, New Music Inbox (watch folders, Bandcamp/Qobuz `.zip` staging, live folder rules, atomic rollback undo), in-process FFT Spectrogram (`⇧⌘Y`) detecting upsamples and lossy transcodes, quality-aware Duplicate Matrix, open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), opt-in AccurateRip verification and offline EAC/XLD `.log` parsing, local Year in Review, Collection Insights, on-device Sonic Radio, Digital Booklets (`⌥⌘B`), and Portable Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods.
- **Offline by default:** Zero accounts, zero telemetry, zero third-party SwiftPM packages, and zero idle network sockets.

## Price

- **Free on Mac, iPhone, and iPad:** Every playback, library, navigation, Audio Units/DSP, tagging, and Wi-Fi/DAP sync feature is free, including all 5 core accents and 4 core themes, with no account and no subscription.
- **Optional Studio Pass ($19.99 once · cosmetics only):** One-time Universal Purchase (Mac + iPhone + iPad, Apple Family Shareable) unlocking extra Studio skins, custom accents, typography, Theater Mode, Now Playing stages, Home shelf styles, and alternate app icons, synced across devices over local Wi-Fi. Never gates any listening, curation, navigation, or sync feature.

**It's your music. Keep it.**

## Screenshots

| Light Library View | Inspector & Safe Tag Editing |
| --- | --- |
| ![SonoKeep Light Library View](press-kit/screenshots/02-light-library.png) | ![SonoKeep Inspector & Safe Tag Editing](press-kit/screenshots/03-inspector-safe-tags.png) |

| Classical Works & Movements | 10-Band EQ, Parametric & Audio DSP |
| --- | --- |
| ![SonoKeep Classical Works View](press-kit/screenshots/05-classical-view.png) | ![SonoKeep EQ and DSP View](press-kit/screenshots/06-signal-path-or-eq.png) |

## Architecture

The workspace is organized into nine SwiftPM targets, a native iOS/iPadOS Xcode project, the open `SKS2` protocol specification, and a self-contained static website:

- `Sources/CSonoKeepCodecs` & `Sources/CSonoKeepAtomics`: Pure C in-process codec shims and lock-free atomic ring primitives.
- `Sources/SonoKeepCore`: Models, actor-isolated SQLite WAL + FTS5 database, search query parser, fuzzy search index, smart playlist evaluator, local album notes store, virtual tag engine, security-scoped bookmark store, play queue, and Auto-DJ.
- `Sources/SonoKeepAudio`: Lock-free real-time audio engine, CoreAudio HAL device/stream manager, DoP v1.1 packer, native decoders, gapless feeder, EQ/Crossfeed/ReplayGain DSP, and signal path builder.
- `Sources/SonoKeepMetadata`: Native tag codecs (`FLAC`/Vorbis, `ID3v2.3`/`2.4`, `MP4`/`M4A`, `WAV`/`AIFF`, `DSF`/`DFF`, `Ogg`, `Opus`, `APEv2`), `SafeTagWriter` with `.sktagbak` rollback, `FolderWatcher`, CUE engine, converter, ReplayGain scanner, open-source DR14-compatible Dynamic Range scanner, Streaming Playlist Matcher, Digital Mixtape exporter, and Apple Music/MusicBee/foobar2000/Swinsian 3/Bandcamp importers.
- `Sources/SonoKeepSync`: Open `SKS2` local-network TLS pairing, Bonjour discovery, incremental delta sync engine, and merge/conflict resolution between Mac, iPhone, and iPad (`docs/SKS2_PROTOCOL.md`).
- `Sources/SonoKeepIntegrations`: Keychain credential store, Spotlight, Now Playing, global hotkeys, AppleScript, Shortcuts intents, URL router, MusicBrainz/Discogs/Cover Art Archive/LRCLIB clients, and optional Last.fm/ListenBrainz scrobbling (plus source-build-only AcoustID/Discord helpers excluded from `SONOKEEP_MAC_APP_STORE=1` builds).
- `Sources/SonoKeepUI`: AppKit `NSTableView` browser, SwiftUI window chrome, customizable sidebar, unified layouts, searchable Settings window, inspector, transport bar, EQ/DSP console, workbench tools, local-only diagnostics exporter, and searchable in-app Help window.
- `Sources/SonoKeepApp`: `@main` macOS app entry point, menu bar commands, window lifecycle, `SonoKeep.sdef`, and `PrivacyInfo.xcprivacy`.
- `iOS/`: Native iPhone and iPad app (`iOS/iPadOS 17.0+`), CarPlay integration, Home Screen & Control Center widgets, PIN-protected browser Wi-Fi transfer, and StoreKit 2 cosmetics-only Studio Pass module (`iOS/project.yml`).
- `docs/APP_INTERACTION_GRAPH.md`: Complete control-to-state architecture and interaction graph across every menu, button, shortcut, and view.
- `website/`: Next.js 15 App Router static marketing, comparison, guides, changelog, press kit, FAQ, support, and privacy site (zero external scripts or external CDNs).

## Building & Testing

Requirements: macOS 14.0 Sonoma or later (Universal `arm64` Apple Silicon + `x86_64` Intel), iOS/iPadOS 17.0+ SDK for mobile targets, Xcode 16+ command-line tools.

```bash
# Build all macOS targets
swift build

# Run the macOS unit and integration test suite
swift test --skip Scale200kBenchmarkTests --skip Scale500kTests
SONOKEEP_MAC_APP_STORE=1 swift test --skip Scale200kBenchmarkTests --skip Scale500kTests

# Run the 500,000-track virtualized scale benchmark (release)
swift test -c release --filter Scale500kTests

# Generate and test the iOS/iPadOS 17.0+ Xcode project
xcodegen generate --spec iOS/project.yml
xcodebuild test -project iOS/SonoKeepMobile.xcodeproj -scheme SonoKeepMobile -destination 'platform=iOS Simulator,name=iPhone 16 Pro'

# Package a Universal (arm64 + x86_64) dist/SonoKeep.app with Assets.car + AppIcon.icns
./scripts/package-app.sh release
open dist/SonoKeep.app

# Build a signed Mac App Store installer (.pkg) with your provisioning profile
./scripts/package-mas.sh path/to/SonoKeep_Mac_App_Store.provisionprofile

# Build and verify the static website
cd website && npm run typecheck && npm run build && node verify.mjs
```

## Contributing, Privacy & Notices

- Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.
- Participation is governed by our [Code of Conduct](CODE_OF_CONDUCT.md).
- Report security issues privately via [SECURITY.md](SECURITY.md).
- Review third-party and optional external tool notices in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

SonoKeep is open source under the [Apache License 2.0](LICENSE). Copyright 2026 Yashashwi Singhania.

The Apache-2.0 license does not grant trademark rights to the SonoKeep name or icon. Official App Store builds are distributed separately by the author.

## Also by Yashashwi

- [Arras](https://tryarras.tech): Native macOS personal workspace and productivity tool.
- [Brimdrop](https://brimdrop.vercel.app): Minimalist desktop utility by Yashashwi.
- [yashashwi.me](https://yashashwi.me): Portfolio, notes, and other software projects.
