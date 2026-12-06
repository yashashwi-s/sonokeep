# SonoKeep 1.0 Brings Native Bit-Perfect Playback and Fast 200,000-Track Library Management to macOS

**FOR IMMEDIATE RELEASE**

**SonoKeep 1.0** launches on macOS as a Free native music library manager and bit-perfect CoreAudio player built for listeners who own local audio collections.

Written in Swift, AppKit, SwiftUI, CoreAudio HAL, and SQLite FTS5 with zero third-party SwiftPM packages, SonoKeep targets macOS 14.0 Sonoma or later with Apple Silicon (`arm64`) release builds verified (and universal `arm64`/`x86_64` supported from source). At `14 MB` installed (`6.2 MB` zipped), it combines hardware-level USB DAC playback with non-destructive library stewardship for large FLAC, ALAC, WAV, AIFF, and DSD collections.

### Bit-Perfect Audio Without Guesswork

macOS routes standard audio through the system mixer, which resamples tracks to a single output rate. SonoKeep talks directly to CoreAudio HAL to acquire Exclusive Hog Mode on external USB DACs and switch hardware sample rates automatically per track. Listeners can inspect every active stage from source file to hardware output in the live Signal Path popover.

SonoKeep decodes 8 formats natively (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, and DFF) and supports 5 additional formats (Ogg Vorbis, Opus, WavPack, APE, and WMA) through an optional local FFmpeg installation. For DSD64 and DSD128 libraries, SonoKeep packs 1-bit audio into DoP v1.1 frames and transparently switches to 64-bit float PCM processing whenever EQ or ReplayGain is enabled.

When listeners want sound shaping, SonoKeep provides lock-free real-time DSP including a 10-band graphic and parametric equalizer, AutoEQ headphone profile import, Bauer crossfeed, ReplayGain 2.0 with a soft-knee limiter, and sample-accurate A-B looping.

### Engineered for Large Archival Libraries

SonoKeep stores catalog metadata in an on-disk SQLite WAL database with FTS5 full-text search and renders track lists in a virtualized AppKit `NSTableView`. Measured on an Apple M2 (8 GB), the `14 MB` app achieves a `0.66 s` median cold launch across 5 trials (`1.80 s` first cold launch), `0.08%` average idle CPU (`0.00%` median) over a 30s sample, `67 MB` median RAM, and `0` idle network sockets. On a 200,000-track on-disk SQLite WAL + FTS5 catalog, warm targeted FTS5 needle search runs in `0.22 ms` to `0.32 ms` (`10.1 ms` cold first needle query; `48.6 ms` warm median across 50 mixed broad+scoped queries, limit 200) and materialized library statistics load in `0.20 ms` (`0.04 ms` in tight release benchmark).

To protect archival drives and NAS mounts, SonoKeep indexes existing folders in place and opens in Read-Only Default (Library Only) mode. It never copies, moves, or modifies audio files unless the user explicitly enables Safe Tag Writing, which performs atomic writes backed by compact `.sktagbak` rollback snapshots. Edits to CUE sub-tracks always stay library-only so shared album audio files remain untouched.

Library tools include a multi-pane Column Browser, a dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheet playback, Tag Workbench with batch Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, an open-source DR14-compatible Dynamic Range scanner (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and without using the trademarked DR logo), Smart Playlists, Virtual Tags, and built-in import from Swinsian 3 and Apple Music XML.

### Native macOS Integration and Offline-First Privacy

SonoKeep fits standard macOS desktop habits with a `⌘K` Command Palette, multi-tab browsing, a customizable toolbar, Menu Bar and Floating Mini Players, Finder drag-and-drop, Spotlight integration, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, VoiceOver support, Reduce Motion support, and Light and Dark appearance modes.

SonoKeep runs offline by default with zero accounts, zero analytics, zero telemetry, and zero idle network sockets. Optional Last.fm and ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, and local-network audio renderer discovery stay inactive unless explicitly invoked by the listener.

### Pricing and Availability

SonoKeep 1.0 for macOS is Free on the Mac App Store with no subscriptions and no desktop feature paywalls. The source code is available under the Apache-2.0 license on GitHub. A separate paid iOS companion app is planned for portable listening.

- **Website:** `https://sonokeep.vercel.app`
- **Support:** `https://sonokeep.vercel.app/support`
- **Privacy Policy:** `https://sonokeep.vercel.app/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`

### Media Contact

Yashashwi Singhania
Website: `https://yashashwi.me`
Press assets (1024x1024 app icon, screenshots, and fact sheet): `press-kit/`
