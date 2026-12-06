# SonoKeep

[![CI](https://github.com/yashashwi-s/sonokeep/actions/workflows/ci.yml/badge.svg)](https://github.com/yashashwi-s/sonokeep/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![macOS 13.0+ Universal](https://img.shields.io/badge/macOS-13.0%2B%20Universal%20(Apple%20Silicon%20%26%20Intel)-black.svg)](https://sonokeep.com)
[![Zero Third-Party Packages](https://img.shields.io/badge/SwiftPM%20Dependencies-0-brightgreen.svg)](Package.swift)

Native macOS 13.0+ Universal (`arm64` Apple Silicon + `x86_64` Intel) local music library manager and bit-perfect CoreAudio player. Built in Swift and AppKit with zero third-party SwiftPM packages.

Website: [sonokeep.com](https://sonokeep.com) | Support: [sonokeep.com/support](https://sonokeep.com/support) | Press Kit: [press-kit/](press-kit/)

![SonoKeep Dark Library View](press-kit/screenshots/01-dark-library.png)

## Highlights

- **Bit-perfect USB DAC output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic hardware sample-rate switching per track, live Signal Path verification, and native DSD64/DSD128 over PCM (DoP v1.1).
- **Real-time lock-free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, mastering-quality resampling, and sample-accurate A-B looping.
- **Fast on 200,000 tracks & light footprint (measured on Apple M2, 8 GB):** `28 MB` Universal `.app` bundle (`12 MB` zipped download), `0.66 s` median cold launch across 5 trials (`1.80 s` first cold launch), `0.08%` average idle CPU (`0.00%` median) over a 30s sample, `67 MB` median idle RAM, and `0` idle network sockets. On a 200,000-track on-disk SQLite WAL + FTS5 catalog: `0.22 ms` to `0.32 ms` warm targeted FTS5 needle search (`10.1 ms` cold first query, `48.6 ms` warm median across 50 mixed broad+scoped queries, limit 200) and `0.20 ms` materialized library statistics, paired with a multi-pane Column Browser and virtualized AppKit `NSTableView`. See [docs/RELEASE_VERIFICATION_EVIDENCE.md](docs/RELEASE_VERIFICATION_EVIDENCE.md).
- **Read-only by default:** Opens in Library Only mode so archival drives stay untouched. Opt into Safe Tag Writing when ready, backed by atomic writes and compact `.sktagbak` rollback snapshots. CUE sub-track edits always stay library-only so shared album audio files are never overwritten.
- **Native formats + extended codecs:** 8 native CoreAudio and DSD formats (`FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`) plus 5 extended formats (`Ogg Vorbis`, `Opus`, `WavPack`, `APE`, `WMA`) via optional user-installed local FFmpeg (persisted via security-scoped bookmark in Settings -> Audio).
- **Library curation & macOS integration:** Classical Works and Movements, single-file and multi-file CUE sheets, Tag Workbench with Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, Virtual Tags, Swinsian 3 and Apple Music XML import, Spotlight, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, `sonokeep://` URLs, local-only zero-PII diagnostics export (`Help -> Report a Bug...`), and Keychain-backed optional scrobbling.

## Screenshots

| Light Library View | Inspector & Safe Tag Editing |
| --- | --- |
| ![SonoKeep Light Library View](press-kit/screenshots/02-light-library.png) | ![SonoKeep Inspector & Safe Tag Editing](press-kit/screenshots/03-inspector-safe-tags.png) |

| Classical Works & Movements | 10-Band EQ, Parametric & Audio DSP |
| --- | --- |
| ![SonoKeep Classical Works View](press-kit/screenshots/05-classical-view.png) | ![SonoKeep EQ and DSP View](press-kit/screenshots/06-signal-path-or-eq.png) |

## Architecture

The workspace is organized into six SwiftPM modules plus a self-contained static website:

- `Sources/SonoKeepCore`: Models, actor-isolated SQLite WAL + FTS5 database, search query parser, smart playlist evaluator, virtual tag engine, security-scoped external FFmpeg bookmark store, play queue, and Auto-DJ.
- `Sources/SonoKeepAudio`: Lock-free real-time audio engine, CoreAudio HAL device/stream manager, DoP v1.1 packer, decoders, gapless feeder, EQ/Crossfeed/ReplayGain DSP, and signal path builder.
- `Sources/SonoKeepMetadata`: Native tag codecs (FLAC/Vorbis, ID3v2.3/2.4, MP4/M4A, Ogg/Opus, APEv2, WAV/AIFF, DSF/DFF), `SafeTagWriter` with `.sktagbak` rollback, `FolderWatcher`, CUE engine, converter, ReplayGain scanner, open-source DR14-compatible Dynamic Range scanner (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), and importers.
- `Sources/SonoKeepIntegrations`: Keychain credential store, Spotlight, Now Playing, global hotkeys, AppleScript, Shortcuts intents, URL router, MusicBrainz/Discogs/AcoustID/Cover Art Archive/LRCLIB clients, and optional Last.fm/ListenBrainz/Discord support.
- `Sources/SonoKeepUI`: AppKit `NSTableView` browser, SwiftUI window chrome, clickable collapsible sidebar, inspector, transport bar, EQ/DSP console, workbench tools, native Apple StoreKit review trigger, local-only diagnostics exporter, preferences, and searchable in-app Help window.
- `Sources/SonoKeepApp`: `@main` app entry point, menu bar commands, window lifecycle, `SonoKeep.sdef`, and `PrivacyInfo.xcprivacy`.
- `docs/APP_INTERACTION_GRAPH.md`: Complete control-to-state architecture and interaction graph across every menu, button, shortcut, and view.
- `website/`: Static marketing, comparison, guides, changelog, press kit, FAQ, support, and privacy site (`10.1 KB` gzipped homepage, zero third-party scripts or external CDNs).

## Building & Testing

Requirements: macOS 13.0 Ventura or later (Universal `arm64` Apple Silicon + `x86_64` Intel), Xcode 16+ command-line tools.

```bash
# Build all targets
swift build

# Run the unit and integration test suite (214 tests)
swift test --skip Scale200kBenchmarkTests

# Run the 200,000-track real on-disk SQLite WAL benchmark (release)
swift test -c release --filter Scale200kBenchmarkTests

# Package a Universal (arm64 + x86_64) dist/SonoKeep.app with Assets.car + AppIcon.icns
./scripts/package-app.sh release
open dist/SonoKeep.app

# Build a signed Mac App Store installer (.pkg) with your provisioning profile
./scripts/package-mas.sh path/to/SonoKeep_Mac_App_Store.provisionprofile

# Verify the static website (12 checks)
node website/verify.mjs
```

## Contributing, Privacy & Notices

- Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.
- Participation is governed by our [Code of Conduct](CODE_OF_CONDUCT.md).
- Report security issues privately via [SECURITY.md](SECURITY.md).
- Review third-party and optional external tool notices in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

SonoKeep is open source under the [Apache License 2.0](LICENSE). Copyright 2026 Yashashwi Singhania.

The Apache-2.0 license does not grant trademark rights to the SonoKeep name or icon. Official App Store builds and any future paid companion apps are distributed separately by the author.

## Also by Yashashwi

- [Arras](https://tryarras.tech): Native macOS personal workspace and productivity tool.
- [Brimdrop](https://brimdrop.vercel.app): Minimalist desktop utility by Yashashwi.
- [yashashwi.me](https://yashashwi.me): Portfolio, notes, and other software projects.
