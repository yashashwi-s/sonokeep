# Third-Party Notices

SonoKeep is built natively in Swift using Apple system frameworks on macOS 13.0 and later.

## Bundled Third-Party Packages

None. SonoKeep bundles zero third-party Swift Package Manager dependencies (`Package.swift` declares no external package dependencies).

## System Libraries Provided by macOS

- **SQLite (`libsqlite3`)**
  - License: Public Domain
  - Source: Provided dynamically by macOS via Apple's system SDK (`/usr/lib/libsqlite3.dylib`).
  - Usage: Local library catalog storage, FTS5 full-text search index, WAL backups, and integrity checks.

## Optional User-Installed External Tools (Not Bundled)

SonoKeep does not bundle, link against, or distribute FFmpeg or Chromaprint. All native playback (FLAC, ALAC, WAV, AIFF, MP3, AAC, M4A, DSD/DoP), native tag reading and writing, ReplayGain loudness scanning, and CoreAudio format conversion run without external binaries.

- **FFmpeg (`ffmpeg` / `ffprobe`)**
  - License: LGPL v2.1+ or GPL v2+ (depending on the user's local build configuration).
  - Distribution: Not bundled or distributed by SonoKeep.
  - Usage: Optional. Invoked only as a separate external subprocess if already installed by the user or explicitly selected by the user via Settings > Audio > Optional External FFmpeg (stored with a macOS security-scoped bookmark). Used only for extended non-native formats (such as Ogg Vorbis, Opus, WavPack, Monkey's Audio APE, or WMA) and optional format conversions.

- **Chromaprint (`fpcalc`)**
  - License: LGPL v2.1+ / MIT.
  - Distribution: Not bundled or distributed by SonoKeep.
  - Usage: Optional. Invoked only as a separate external subprocess if installed locally by the user and explicitly triggered from acoustic fingerprint lookup.
