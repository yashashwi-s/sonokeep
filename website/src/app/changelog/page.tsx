import Link from "next/link";
import { JsonLd } from "@/components/JsonLd";
import {
  buildJsonLdGraph,
  buildPageMetadata,
  GITHUB_URL,
  SITE_URL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Changelog: Release Notes & Version History",
  description:
    "Official SonoKeep release notes. Version 1.0.0 brings 12 built-in sandbox-native formats, 500,000-track virtualized scale, New Music Inbox, fake-lossless Spectrogram, Year in Review, Sonic Radio, and Portable Sync.",
  ogDescription:
    "Version 1.0.0 release notes for SonoKeep on macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel).",
  twitterDescription:
    "SonoKeep 1.0.0 release notes: 12 built-in formats, 500,000-track scale, New Music Inbox, Spectrogram integrity, Year in Review, Sonic Radio, and Portable Sync.",
  path: "/changelog",
});

const jsonLd = buildJsonLdGraph({
  path: "/changelog",
  pageName: "SonoKeep Changelog: Release Notes & Version History",
  dateModified: "2026-12-08",
  softwareVersion: "1.0.0",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Changelog", item: `${SITE_URL}/changelog` },
  ],
});

export default function ChangelogPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="changelog-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Changelog</span>
          </nav>
          <h1 id="changelog-h1">SonoKeep Changelog.</h1>
          <p className="lead">
            Verified version history for SonoKeep on macOS 14.0 Sonoma or later
            (Universal: Apple Silicon &amp; Intel). Full source history is
            available on <a href={GITHUB_URL}>GitHub</a>.
          </p>
        </div>
      </section>

      <section className="section" id="v1-0-0" aria-labelledby="v1-h2">
        <div className="wrap">
          <article className="prose">
            <h2 id="v1-h2">
              Version 1.0.0 (Upcoming Initial Mac App Store Release, December
              2026)
            </h2>
            <p>
              Initial release of SonoKeep for macOS 14.0 Sonoma or later
              (Universal: Apple Silicon &amp; Intel), bringing 12 built-in
              sandbox-native formats, bit-perfect CoreAudio HAL USB DAC
              playback, 500,000-track virtualized catalog scale, New Music
              Inbox, fake-lossless Spectrogram verification, private Year in
              Review, on-device Sonic Radio, and Portable and Folder Sync.
            </p>

            <h3>12 Built-In Sandbox-Native Formats &amp; Large-Library Scale</h3>
            <ul>
              <li>
                <strong>
                  12 built-in formats inside the Mac App Store sandbox:
                </strong>{" "}
                Zero-dependency in-process decoders for FLAC, ALAC, MP3, AAC
                (M4A), WAV, AIFF, DSD (DSF/DFF via DoP v1.1), Ogg Vorbis
                (including 5.1/7.1 surround channel mapping), Opus, WavPack, and
                Monkey&apos;s Audio (APE), with zero FFmpeg,{" "}
                <code>fpcalc</code>, or external binaries.
              </li>
              <li>
                <strong>500,000-track virtualized catalog:</strong> Schema v4
                and <code>VirtualizedTrackStore</code> open a 500,000-track
                SQLite WAL + FTS5 catalog in <code>20.1 ms</code>, run broad
                search in <code>0.55 ms</code> median (<code>2.28 ms</code>{" "}
                p95), and hold the virtualized All Tracks catalog store at{" "}
                <code>18.8 MiB</code> steady physical memory (Apple Silicon
                Release); hydrated full-library browse views (Albums, Artists,
                Radio) measure <code>0.95 s</code> load and <code>304 MiB</code>{" "}
                steady physical footprint at 200,000 tracks.
              </li>
              <li>
                <strong>macOS 14 Sonoma+ Universal binary:</strong> Ships at{" "}
                <code>41 MB</code> installed (<code>17 MB</code> download)
                with zero third-party SwiftPM packages and zero idle network
                sockets.
              </li>
            </ul>

            <h3>Audio Engine &amp; Playback</h3>
            <ul>
              <li>
                <strong>Bit-perfect CoreAudio HAL output:</strong> Direct USB
                DAC hardware control with Exclusive Hog Mode (
                <code>kAudioDevicePropertyHogMode</code>) and automatic hardware
                sample-rate switching per track up to 384 kHz PCM.
              </li>
              <li>
                <strong>Native DSD64 and DSD128 over DoP v1.1:</strong>{" "}
                Bit-exact 1-bit DSD streaming from <code>.dsf</code> and{" "}
                <code>.dff</code> files with intact <code>0x05</code>/
                <code>0xFA</code> markers when DSP is bypassed, and transparent
                fallback to 64-bit float PCM whenever 10-band Parametric EQ or
                ReplayGain 2.0 is active.
              </li>
              <li>
                <strong>
                  Gapless playback, waveform scrubbing, A-B Loop, and Sleep
                  Timer:
                </strong>{" "}
                Continuous buffering across contiguous tracks plus single and
                multi-file CUE sheet playback and editing.
              </li>
            </ul>

            <h3>Inbox, Spectral Integrity &amp; Duplicates</h3>
            <ul>
              <li>
                <strong>New Music Inbox:</strong> Watch download folders, stage
                pure-Swift Bandcamp and Qobuz <code>.zip</code> archives (ZIP64
                + zip-bomb guards), preview live folder organization rules (
                <code>
                  {"{albumartist}/{year} - {album}/{disc}{track:02} {title}"}
                </code>
                ), and file albums in one tracked move with durable rollback
                undo.
              </li>
              <li>
                <strong>
                  Fake-lossless Spectrogram (<kbd>⇧⌘Y</kbd>) &amp; Quality-Aware
                  Duplicate Matrix:
                </strong>{" "}
                In-process FFT spectrogram (Grayscale Ink and Magma, Linear/Log,
                2048/4096/8192) flags 44.1 to 48 kHz upsamples and lossy
                transcodes. Duplicate ranking ensures verified genuine lossless
                always beats upsampled hi-res.
              </li>
              <li>
                <strong>
                  Opt-in AccurateRip &amp; offline EAC/XLD <code>.log</code>{" "}
                  parsing:
                </strong>{" "}
                Verify existing lossless rips inside Library Health without
                adding CD ripping clutter.
              </li>
            </ul>

            <h3>
              Library Safety, Insights, Sonic Radio, Migration &amp; Portable
              Sync
            </h3>
            <ul>
              <li>
                <strong>
                  Read-Only default + Safe Tag Writing rollback:
                </strong>{" "}
                Folders open in Library Only mode by default so archival drives
                stay untouched. Opt-in Safe Tag Writing creates atomic{" "}
                <code>.sktagbak</code> rollback snapshots before committing tag
                edits.
              </li>
              <li>
                <strong>Local Year in Review &amp; Collection Insights:</strong>{" "}
                100% on-device annual listening report with PNG card export,
                plus interactive format, resolution, Dynamic Range, spectral
                integrity, and storage charts.
              </li>
              <li>
                <strong>On-device Sonic Radio:</strong> Local 24-dim acoustic
                vectors engage at 10,000+ analyzed tracks, with honest Metadata
                Mix fallback for smaller libraries.
              </li>
              <li>
                <strong>Migration from 4 players:</strong> Direct import from
                MusicBee, foobar2000 (<code>.fpl</code> and{" "}
                <code>foo_playcount</code>), Swinsian 3, and incremental Apple
                Music re-import that never overwrites custom artwork.
              </li>
              <li>
                <strong>Portable and Folder Sync:</strong> Sync to portable
                players (DAPs), SD cards, USB drives, car drives, and Rockbox
                iPods with per-device sandbox-native AAC/ALAC transcoding,
                FAT32-safe filenames, relative <code>.m3u8</code> playlists, and
                manifest-tracked incremental updates. iPhone and Android
                companion sync are coming soon.
              </li>
              <li>
                <strong>Navigation, themes &amp; craft:</strong> Paper,
                Graphite, Studio, and Studio Mono themes, 4 layouts, text size
                scaling (<kbd>⌘=</kbd>/<kbd>⌘-</kbd>), Command Palette (
                <kbd>⌘K</kbd>), clickable collapsible sidebar (<kbd>⌥⌘S</kbd>),
                Grouping-aware Classical track numbering, multi-pane Column
                Browser with live type-to-filter (<kbd>⇧⌘B</kbd>), Tag Workbench
                (<kbd>⇧⌘T</kbd>), Library Health (<kbd>⇧⌘H</kbd>), open-source
                DR14-compatible Dynamic Range scoring, Digital Booklets (
                <kbd>⌥⌘B</kbd>), Resume Playback, Album Types, On This Day
                shelf, and local Report a Bug diagnostics.
              </li>
            </ul>

            <h3>Privacy &amp; Diagnostics</h3>
            <ul>
              <li>
                <strong>Offline by default:</strong> Zero accounts, zero
                telemetry, zero analytics SDKs, and zero idle network sockets.
              </li>
              <li>
                <strong>In-app local diagnostics export:</strong> Choose{" "}
                <code>Help ▸ Report a Bug…</code> to generate a local-only
                diagnostics bundle on disk that you can inspect and attach to an
                email or GitHub issue; nothing is ever uploaded automatically.
              </li>
            </ul>
          </article>
        </div>
      </section>
    </>
  );
}
