# Third-Party Notices

SonoKeep is built natively in Swift using Apple system frameworks on macOS 14.0 Sonoma and later (Universal: Apple Silicon & Intel).

## Bundled Third-Party Packages

None. SonoKeep bundles zero third-party Swift Package Manager dependencies (`Package.swift` declares no external package dependencies).

## System Libraries Provided by macOS

- **SQLite (`libsqlite3`)**
  - License: Public Domain
  - Source: Provided dynamically by macOS via Apple's system SDK (`/usr/lib/libsqlite3.dylib`).
  - Usage: Local library catalog storage, FTS5 full-text search index, WAL backups, and integrity checks.

## Built-in Native Sandbox Decoders (`CSonoKeepCodecs`)

All 12 built-in audio formats (FLAC, ALAC, WAV, AIFF, MP3, AAC, M4A, DSD/DoP, Ogg Vorbis, Opus, WavPack, and Monkey's Audio APE) decode, seek, measure duration, and scan ReplayGain/DR14 natively in-process with zero external binaries:

- **Opus (`.opus`):** Pure-Swift RFC 3533 / RFC 7845 Ogg demuxer feeding macOS's built-in `AudioToolbox` `AudioConverter` (`kAudioFormatOpus`).
- **Ogg Vorbis (`.ogg`), WavPack (`.wv`), Monkey's Audio (`.ape`):** Self-contained Apache-2.0 C11 decoders implemented directly in `Sources/CSonoKeepCodecs/` with zero external dependencies.

## Bundled Offline Headphone EQ Dataset

- **AutoEq (`jaakkopasanen/AutoEq`)**
  - License: MIT License (`Copyright (c) 2018-2022 Jaakko Pasanen`)
  - Source: `https://github.com/jaakkopasanen/AutoEq`
  - Usage: Compact offline zlib-compressed parametric EQ index (`Sources/SonoKeepAudio/Resources/autoeq-catalog.tsv.zlib`) providing 8,850 measured headphone and IEM compensation profiles with zero runtime network requests.

## Optional User-Installed External Tools (Not Bundled)

SonoKeep does not bundle, link against, or distribute FFmpeg or Chromaprint. All native playback across all 12 built-in audio formats, native tag reading and writing, ReplayGain/DR14 scanning, acoustic fingerprinting, and CoreAudio format conversion run without external binaries.

- **FFmpeg (`ffmpeg` / `ffprobe`)**
  - License: LGPL v2.1+ or GPL v2+ (depending on the user's local build configuration).
  - Distribution: Not bundled or distributed by SonoKeep (and disabled in Mac App Store builds).
  - Usage: Optional (direct-download builds only). Invoked only as a separate external subprocess if installed by the user or explicitly selected via Settings > Audio > Optional External FFmpeg for optional extra target-format transcoding (such as FLAC/MP3/Ogg/Opus output encoding) or permanent gain baking.

- **Chromaprint (`fpcalc`)**
  - License: LGPL v2.1+ / MIT.
  - Distribution: Not bundled or distributed by SonoKeep.
  - Usage: Optional. Invoked only as a separate external subprocess if installed locally by the user and explicitly triggered from acoustic fingerprint lookup.
