# SonoKeep 1.0 Brings Native Bit-Perfect Playback and Fast 200,000-Track Library Management to macOS

**FOR IMMEDIATE RELEASE**

**SonoKeep 1.0** launches on macOS as a Free native music library manager and bit-perfect CoreAudio player built for listeners who own local audio collections.

Written in Swift, AppKit, SwiftUI, CoreAudio HAL, and SQLite FTS5 with zero third-party SwiftPM packages and zero external binaries, SonoKeep ships as a Universal binary (`arm64` Apple Silicon + `x86_64` Intel) for macOS 14.0 Sonoma or later. At `28 MB` installed (`12 MB` download), it combines hardware-level USB DAC playback with non-destructive library stewardship for large FLAC, ALAC, WAV, AIFF, and DSD collections.

### Bit-Perfect Audio Without Guesswork

macOS routes standard audio through the system mixer, which resamples tracks to a single output rate. SonoKeep talks directly to CoreAudio HAL to acquire Exclusive Hog Mode on external USB DACs and switch hardware sample rates automatically per track. Listeners can inspect every active stage from source file to hardware output in the live Signal Path popover.

The Mac App Store edition decodes 8 formats natively out of the box with zero external binaries (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, and DFF) and does not bundle or run FFmpeg, `fpcalc`, or Discord IPC. For DSD64 and DSD128 libraries, SonoKeep packs 1-bit audio into DoP v1.1 frames and transparently switches to 64-bit float PCM processing whenever EQ or ReplayGain is enabled.

When listeners want sound shaping, SonoKeep provides lock-free real-time DSP including a 10-band graphic and parametric equalizer, AutoEQ headphone profile import, Bauer crossfeed, ReplayGain 2.0 with a soft-knee limiter, and sample-accurate A-B looping.

### Engineered for Large Archival Libraries

SonoKeep stores catalog metadata in an on-disk SQLite WAL database with FTS5 full-text search and renders track lists in a virtualized AppKit `NSTableView`. Measured on an Apple M2 (8 GB) with a real on-disk `429.6 MiB` 200,000-track database in the Release Mac App Store build (`1.0 (2)`), the `28 MB` Universal app (`12 MB` download) opens the catalog in `2.4 ms` (`0.66 s` median cold app launch), loads all 200,000 tracks in `0.95 s` on Apple Silicon (`1.51 s` under Intel Rosetta), runs targeted scoped FTS5 searches in `0.14 to 0.42 ms` (`0.19 to 1.26 ms` Rosetta) and broad genre/label searches in `50 to 69 ms` (`65 to 68 ms` warm median across 12 mixed queries; `79 to 110 ms` and `101 to 105 ms` median under Rosetta; `~719 ms` worst-case 200k-row match on M2, `~1,193 ms` Rosetta), and holds all 200,000 tracks resident in `304 MiB` steady physical footprint (`693 MiB` steady RSS, `852 MiB` peak RSS; `359 MiB` footprint under Rosetta) with `0` idle network sockets.

To protect archival drives and NAS mounts, SonoKeep indexes existing folders in place and opens in Read-Only Default (Library Only) mode. It never copies, moves, or modifies audio files unless the user explicitly enables Safe Tag Writing, which performs atomic writes backed by compact `.sktagbak` rollback snapshots. Edits to CUE sub-tracks always stay library-only so shared album audio files remain untouched.

Library tools include a multi-pane Column Browser, a dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheet playback, Tag Workbench with batch Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, an open-source DR14-compatible Dynamic Range scanner (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and without using the trademarked DR logo), Smart Playlists, Virtual Tags, and built-in import from Swinsian 3 and Apple Music XML.

### Native macOS Integration and Offline-First Privacy

SonoKeep fits standard macOS desktop habits with a `⌘K` Command Palette, multi-tab browsing, a customizable toolbar, Menu Bar and Floating Mini Players, Finder drag-and-drop, Spotlight integration, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, VoiceOver support, Reduce Motion support, and Light and Dark appearance modes.

SonoKeep runs offline by default with zero accounts, zero analytics, zero telemetry, and zero idle network sockets. Optional Last.fm and ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, and local-network audio renderer discovery stay inactive unless explicitly invoked by the listener.

### Pricing and Availability

SonoKeep 1.0 for macOS is Free on the Mac App Store with no subscriptions and no desktop feature paywalls. The source code is available under the Apache-2.0 license on GitHub. A separate paid iOS companion app is planned for portable listening.

- **Website:** `https://sonokeep.com`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`

### Media Contact

Yashashwi Singhania
Email: `support@sonokeep.com`
Website: `https://yashashwi.me`
Press assets (1024x1024 app icon, screenshots, and fact sheet): `press-kit/`
