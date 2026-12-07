# Security Policy

## Supported Versions

Security fixes are applied to the latest `main` branch and the most recent tagged release of SonoKeep for macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel).

## Reporting a Vulnerability

Please **do not** report security vulnerabilities in public GitHub issues.

Instead, use GitHub's private vulnerability reporting on this repository (**Security -> Advisories -> Report a vulnerability**). Include:

- A clear description of the issue and affected component (audio decoder, tag parser/writer, SQLite query/importer, URL scheme/AppleScript bridge, Keychain/integrations, or website).
- Minimal reproduction steps or a crafted test input (for example, a malformed audio container header).
- Your assessment of impact (crash, arbitrary file write, tag corruption, credential exposure, or sandbox bypass).

You will receive an acknowledgment within 72 hours and updates as a fix is prepared and validated.

## Security Model & Boundaries

- **Offline by default:** SonoKeep opens no background telemetry sockets. External network calls occur only when you trigger a metadata/artwork/lyrics lookup, open the output picker for local-network renderer discovery, or opt into Last.fm/ListenBrainz scrobbling in Settings.
- **Read-only file policy by default:** Audio files on disk are never modified unless you explicitly opt into Safe Tag Writing in Settings. Every tag write is atomic and captures a `.sktagbak` rollback snapshot first.
- **Untrusted media inputs:** Audio headers, CUE sheets, playlists, XML libraries, and remote cover art are treated as untrusted data (with bounds/overflow validation and a 25 MiB cover-art download cap).
- **Credentials & external triggers:** Optional scrobbling tokens and API secrets are stored in macOS Keychain (`audio.sonokeep.credentials`). External `sonokeep://` rating mutations are disabled by default unless opted in.
