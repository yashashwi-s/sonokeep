# SonoKeep 1.2: Your Music Library on Mac, iPhone, and iPad

**STATUS:** Open source on GitHub (`1.2.0` prepared for Mac, iPhone, and iPad App Store releases; Android companion coming soon)

**SonoKeep 1.2.0** brings your owned music library across Mac, iPhone, and iPad without a streaming subscription or cloud account. Play the music you own as a wall of albums or a fast song list, carry over playlists, ratings, and play counts from Apple Music, MusicBee, foobar2000, or Swinsian 3, and sync directly over local Wi-Fi between your Mac and your iPhone or iPad.

Built in native Swift, AppKit, SwiftUI, CoreAudio HAL, and SQLite FTS5 with zero third-party SwiftPM packages and zero external binaries, SonoKeep supports macOS 14.0 Sonoma or later (Universal `arm64` Apple Silicon + `x86_64` Intel, `41 MB` installed / `17 MB` download) and iOS/iPadOS 17.0 or later.

### Mac, iPhone, and iPad Over Open Direct Wi-Fi Sync (`SKS2`)

SonoKeep 1.2 pairs your Mac directly with your iPhone and iPad over local Wi-Fi using the open `SKS2` TLS sync protocol (`docs/SKS2_PROTOCOL.md`). Choose entire libraries, albums, artists, or playlists, set a device space limit up to 512 GB, keep original lossless files or transcode to AAC 256/320 or 16-bit/44.1 kHz ALAC, and sync play counts, ratings, and edits back to your Mac with zero cloud servers.

On iPhone and iPad (`iOS/iPadOS 17.0+`), listeners get customizable Home shelves, saved queues, synced LRC lyrics, per-output 10-band EQ, typo-tolerant fuzzy search, Local Album Notes, CarPlay, Home Screen widgets, and a dedicated iPad split workspace with persistent playback controls. An Android companion is coming soon.

### Redesigned Mac Settings, Mixtapes, Playlist Matching & Album Notes

SonoKeep 1.2 overhauls macOS Settings with live search (`⌘F`), full keyboard navigation, and unified Themes and Accents synced across all three Apple platforms (Paper, Graphite Dark, Studio, and Studio Mono, plus 5 free accents with WCAG AA contrast in Light and Dark appearances).

New curation tools include **Digital Mixtape** (bundle a curated playlist with cover art and liner notes into a portable folder), **Streaming Playlist Matcher** (import exported CSV, TXT, M3U, or M3U8 playlists and match songs against tracks you already own locally), and **Local Album Notes** (private on-device liner notes on Mac, iPhone, and iPad with Markdown export).

### Serious Sound & File Safety by Default

SonoKeep reads your folders where they are and leaves audio files untouched by default. Edited tags and covers stay intact in SonoKeep through rescans, while opt-in Safe Tag Writing saves an atomic `.sktagbak` backup before writing to disk so every edit is undoable.

On Mac, the sandboxed audio engine decodes 12 built-in formats in-process with zero FFmpeg (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE), supports CoreAudio HAL Exclusive Mode with automatic per-track sample-rate switching up to 384 kHz PCM and DSD64/128 over DoP v1.1, and scales across 500,000-track catalogs (`20.1 ms` cold open, `0.55 ms` median search, `18.8 MiB` catalog-store RAM on Apple M2 8 GB).

### Pricing & Open Source

SonoKeep for Mac is completely free with no account and no subscription. On iPhone and iPad, every playback, library, and Wi-Fi sync feature is free, including all 5 core accents and 4 core themes. An optional `$14.99` one-time Supporter purchase (with Apple Family Sharing) unlocks extra cosmetic themes, accents, app icons, and Now Playing styles without gating any feature. Full source code is available under Apache-2.0 on GitHub.

It's your music. Keep it.

- **Website:** `https://sonokeep.com`
- **Changelog:** `https://sonokeep.com/changelog`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`

### Media Contact

Yashashwi Singhania
Email: `yashashwisinghania@gmail.com`
Website: `https://yashashwi.me`
Press assets (1024x1024 app icon, screenshots, and 1.2 fact sheet): `press-kit/`
