# SonoKeep

Native macOS 14+ local music library manager and bit-perfect CoreAudio player verified on Apple Silicon (`arm64`, with universal `arm64`/`x86_64` supported from source), built in Swift and AppKit with zero third-party SwiftPM packages.

Website: [sonokeep.vercel.app](https://sonokeep.vercel.app)

## Highlights

- **Bit-perfect USB DAC output:** Direct CoreAudio HAL integer playback, Exclusive Hog Mode, automatic hardware sample-rate switching per track, live Signal Path verification, and native DSD64/DSD128 over PCM (DoP v1.1).
- **Real-time lock-free DSP:** Wait-free audio render rings, 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, mastering-quality resampling, and sample-accurate A-B looping.
- **Fast on 200,000 tracks & light footprint (measured on Apple M2, 8 GB):** `14 MB` installed app (`6.2 MB` zipped download), `0.66 s` median cold launch across 5 trials (`1.80 s` first cold launch), `0.08%` average idle CPU (`0.00%` median) over a 30s sample, `67 MB` median idle RAM, and `0` idle network sockets. On a 200,000-track on-disk SQLite WAL + FTS5 catalog: `0.22 ms` to `0.32 ms` warm targeted FTS5 needle search (`10.1 ms` cold first query, `48.6 ms` warm median across 50 mixed broad+scoped queries, limit 200) and `0.20 ms` materialized library statistics (`0.04 ms` in tight release benchmark), paired with a multi-pane Column Browser and virtualized AppKit `NSTableView`.
- **Read-only by default:** Opens in Library Only mode so archival drives stay untouched. Opt into Safe Tag Writing when ready, backed by atomic writes and compact `.sktagbak` rollback snapshots. CUE sub-track edits always stay library-only so shared album audio files are never overwritten.
- **Native formats + extended codecs:** 8 native CoreAudio and DSD formats (`FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`) plus 5 extended formats (`Ogg Vorbis`, `Opus`, `WavPack`, `APE`, `WMA`) via optional local FFmpeg.
- **Library curation & macOS integration:** Classical Works and Movements, single-file and multi-file CUE sheets, Tag Workbench with Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, Virtual Tags, Swinsian 3 and Apple Music XML import, Spotlight, AppleScript (`SonoKeep.sdef`), Shortcuts App Intents, `sonokeep://` URLs, and Keychain-backed optional scrobbling.

## Architecture

The workspace is organized into six SwiftPM modules plus a self-contained static website:

- `Sources/SonoKeepCore`: Models, actor-isolated SQLite WAL + FTS5 database, search query parser, smart playlist evaluator, virtual tag engine, play queue, and Auto-DJ.
- `Sources/SonoKeepAudio`: Lock-free real-time audio engine, CoreAudio HAL device/stream manager, DoP v1.1 packer, decoders, gapless feeder, EQ/Crossfeed/ReplayGain DSP, and signal path builder.
- `Sources/SonoKeepMetadata`: Native tag codecs (FLAC/Vorbis, ID3v2.3/2.4, MP4/M4A, Ogg/Opus, APEv2, WAV/AIFF, DSF/DFF), `SafeTagWriter` with `.sktagbak` rollback, `FolderWatcher`, CUE engine, converter, ReplayGain scanner, open-source DR14-compatible Dynamic Range scanner (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo), and importers.
- `Sources/SonoKeepIntegrations`: Keychain credential store, Spotlight, Now Playing, global hotkeys, AppleScript, Shortcuts intents, URL router, MusicBrainz/Discogs/AcoustID/Cover Art Archive/LRCLIB clients, and optional Last.fm/ListenBrainz/Discord support.
- `Sources/SonoKeepUI`: AppKit `NSTableView` browser, SwiftUI window chrome, sidebar, inspector, transport bar, EQ/DSP console, workbench tools, preferences, and searchable in-app Help window.
- `Sources/SonoKeepApp`: `@main` app entry point, menu bar commands, window lifecycle, `SonoKeep.sdef`, and `PrivacyInfo.xcprivacy`.
- `docs/APP_INTERACTION_GRAPH.md`: Complete control-to-state architecture and interaction graph across every menu, button, shortcut, and view.
- `website/`: Static marketing, comparison, FAQ, support, and privacy site (`9.6 KB` gzipped homepage, zero external CDN dependencies).

## Building & Testing

Requirements: macOS 14.0 Sonoma or later, Apple Silicon (`arm64`) verified for release builds (universal `arm64`/`x86_64` supported from source), Xcode 16+ command-line tools.

```bash
# Build all targets
swift build

# Run the unit and integration test suite (202 tests)
swift test --skip Scale200kBenchmarkTests

# Run the 200,000-track real on-disk SQLite WAL benchmark (release)
swift test -c release --filter Scale200kBenchmarkTests

# Package and ad-hoc sign dist/SonoKeep.app
./scripts/package-app.sh release
open dist/SonoKeep.app

# Verify the static website
node website/verify.mjs
```

## Contributing & Community

- Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.
- Participation is governed by our [Code of Conduct](CODE_OF_CONDUCT.md).
- Report security issues privately via [SECURITY.md](SECURITY.md).

## License

SonoKeep is open source under the [Apache License 2.0](LICENSE). Copyright 2026 Yashashwi Singhania.

The Apache-2.0 license does not grant trademark rights to the SonoKeep name or icon. Official App Store builds and any future paid companion apps are distributed separately by the author.
