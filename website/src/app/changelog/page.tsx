import Link from "@/components/IntentLink";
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
    "Official SonoKeep release notes. Version 1.1.0 brings native iPhone and iPad apps (iOS/iPadOS 17.0+), Direct Wi-Fi Sync over the open SKS2 protocol with customisation sync, searchable Mac Settings, Customisation Studio, Audio Units hosting, Digital Mixtape, Streaming Playlist Matcher, and Local Album Notes.",
  ogDescription:
    "Version 1.1.0 and 1.0.0 release notes for SonoKeep on macOS 14.0 Sonoma+ (Universal) and iOS/iPadOS 17.0+.",
  twitterDescription:
    "SonoKeep 1.1.0 release notes: iPhone and iPad apps (iOS 17.0+), SKS2 Direct Wi-Fi Sync, Customisation Studio, searchable Mac Settings, Digital Mixtape, Streaming Playlist Matcher, and Local Album Notes.",
  path: "/changelog",
});

const jsonLd = buildJsonLdGraph({
  path: "/changelog",
  pageName: "SonoKeep Changelog: Release Notes & Version History",
  dateModified: "2026-12-21",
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
            Release history and current source changes for macOS 14.0 Sonoma or later
            (Universal: Apple Silicon &amp; Intel) and iOS/iPadOS 17.0 or later.
            Full source history is available on <a href={GITHUB_URL}>GitHub</a>.
          </p>
          <nav className="jump-rail" aria-label="Release versions">
            <a href="#latest">Latest source</a>
            <a href="#v1-1-0">1.1.0 source</a>
            <a href="#v1-0-0">Version 1.0.0</a>
          </nav>
        </div>
      </section>

      <section className="section section-surface" id="latest" aria-labelledby="source-heading">
        <div className="wrap">
          <article className="prose">
            <h2 id="source-heading">Latest source build · December 21, 2026</h2>
            <p>These changes are in <a href={GITHUB_URL + "/tree/2ed828a"}>the source on GitHub</a>. The Mac App Store currently lists 1.0.0. The iPhone and iPad apps are coming soon to the App Store.</p>
            <h3>A different way to find a record</h3>
            <p>Browse <Link href="/features#record-rack">Record Rack</Link> by spine or color, flip a sleeve for the credits and trace the same session player across albums. Draw a route on <Link href="/features#sound-map">Sound Map</Link> or let Harmonic Flow reorder the queue by key. Import your Discogs collection, group editions and add notes to a moment in a track.</p>
            <h3>Listening Room and rehearsal</h3>
            <p>Choose a cassette, open reels, a jog disc or a vinyl stage. Follow word-level lyrics, set named practice loops, train at increasing speeds and link a timestamp to the score in a PDF booklet. Pair a TV browser as a read-only display.</p>
            <h3>Compare recordings at the same volume</h3>
            <p><Link href="/features#edition-compare">Edition Compare</Link> aligns two masters for an instant switch. Inspect differences with Mastering Atlas, Pressing Forensics and the Vault Integrity Ledger. Reference Lab adds stereo phase, waterfall and broadcast loudness meters. Freeze a frame in Hold Bench or adjust Mastering EQ, crossfeed, Night Contour and output trim.</p>
            <h3>More control on Mac</h3>
            <p>Try the new search operators, nested Smart Playlists, conditional filing rules and expanded tag writing. Batch conversion, AppleScript track IDs, random album playback, a stop fence, fade-out and a quick preview without import round out the <Link href="/features#workflow">desktop changes</Link>.</p>
            <h3>iPhone, iPad and the car</h3>
            <p>Resume a paused queue, retry a failed import or pin OpenSubsonic music offline. Mobile gains collector views, metering, practice tools, swipe actions, widgets, Control Center and broader CarPlay browsing. On iPad, <Link href="/features#studio-link">Studio Link</Link> controls the Mac and displays its meters. Dock a booklet, use Apple Pencil or connect a 4K screen.</p>
            <h3>Sync beyond the audio files</h3>
            <p>Travel Vault helps plan storage before a trip. SKS3 adds encrypted sync for notes, physical editions, saved queues, bookmarks, practice loops, hearing dose and listening history alongside SKS2 music transfers.</p>
          </article>
        </div>
      </section>
      <section className="section" id="v1-1-0" aria-labelledby="v11-h2">
        <div className="wrap">
          <article className="prose">
            <h2 id="v11-h2">Version 1.1.0 source (December 2026, includes 1.0.1 fixes)</h2>
            <p>
              SonoKeep 1.1.0 extends your owned music library across Mac,
              iPhone, and iPad with direct local Wi-Fi sync over the open{" "}
              <code>SKS2</code> protocol (including cross-device customisation
              sync), adds a redesigned searchable Settings window, Customisation
              Studio, Audio Units hosting, per-device Auto-EQ, Raw Tag
              Inspector, Multi-Library Switcher, Queue-Replacement Undo, and
              pause on headphone/DAC disconnect, plus Digital Mixtape, Streaming
              Playlist Matcher, and Local Album Notes. Every playback, library,
              navigation, and sync feature is free across all three platforms.
            </p>

            <h3>iPhone &amp; iPad Apps (iOS 17.0 / iPadOS 17.0+) &amp; SKS2 Direct Wi-Fi Sync</h3>
            <ul>
              <li>
                <strong>Native iPhone &amp; iPad apps (iOS 17.0+):</strong>{" "}
                Built on the shared SQLite catalog and audio engine with
                customizable Home shelves, saved queues, synced LRC lyrics,
                per-output 10-band EQ, typo-tolerant fuzzy search, tag editor
                with separate plain and synced lyrics handling, PIN-protected
                browser Wi-Fi transfer, CarPlay, Home Screen widgets, and an
                adaptive iPad split layout with persistent playback controls.
              </li>
              <li>
                <strong>Direct Wi-Fi Sync (open <code>SKS2</code> protocol):</strong>{" "}
                Local-network TLS pairing and incremental delta sync between
                Mac, iPhone, and iPad with zero cloud accounts, per-device
                transcoding (original lossless, AAC 256/320, or 16/44.1 ALAC),
                custom storage limits up to 512 GB, and bidirectional metadata,
                play count, playlist, and Studio customisation sync.
              </li>
            </ul>

            <h3>Redesigned Mac Settings, Customisation Studio &amp; Craft</h3>
            <ul>
              <li>
                <strong>Searchable Settings window:</strong> Press{" "}
                <kbd>⌘F</kbd> in Settings to filter every option across panes
                with keyboard navigation, clearer audio hardware controls,
                pause-on-disconnect protection, database optimization, and quick
                links to the SonoKeep Charter and Star on GitHub.
              </li>
              <li>
                <strong>Unified Themes &amp; WCAG AA contrast:</strong>{" "}
                Paper, Graphite Dark, Studio, and Studio Mono themes plus all 5
                free accents share identical calibrated color tokens across Mac,
                iPhone, and iPad, with adaptive button contrast in Light and
                Dark appearances and free navigation basics (Top/Left Rail
                Column Browser, A-Z Index, Footer Status Bar, and Toolbar
                Commands).
              </li>
            </ul>

            <h3>Digital Mixtape, Streaming Playlist Matcher &amp; Local Album Notes</h3>
            <ul>
              <li>
                <strong>Digital Mixtape:</strong> Export any curated playlist as
                a self-contained portable mixtape folder with cover artwork,
                liner notes, and relative playlists.
              </li>
              <li>
                <strong>Streaming Playlist Matcher:</strong> Import exported
                CSV, TXT, M3U, or M3U8 playlists and match tracks against the
                music you already own locally with interactive match review.
              </li>
              <li>
                <strong>Local Album Notes:</strong> Keep private on-device liner
                notes per album on Mac, iPhone, and iPad, with Markdown archive
                export in Settings.
              </li>
            </ul>

            <h3>First-Minute Experience &amp; Browsing</h3>
            <ul>
              <li>
                <strong>One-screen setup &amp; Albums/Songs picker:</strong>{" "}
                Tell SonoKeep where your music is on one clear screen and choose
                to start with a wall of albums or a fast song list. SonoKeep
                opens where you left off.
              </li>
              <li>
                <strong>Play while scanning:</strong> Start playing tracks as
                soon as they appear while SonoKeep finishes indexing the rest of
                your folders in the background.
              </li>
              <li>
                <strong>Album Grid arrow navigation:</strong> Move cleanly
                across album covers with the arrow keys without reaching for the
                pointer.
              </li>
            </ul>

            <h3>Unified Layouts, Customisation &amp; 5 Free Accents</h3>
            <ul>
              <li>
                <strong>Sidebar customization:</strong> Show, hide, and reorder
                sidebar items so only the views you use stay on screen. Folders
                is visible by default.
              </li>
              <li>
                <strong>Row density, columns &amp; right side panel:</strong>{" "}
                Switch between Compact, Standard, and Comfortable row density,
                choose columns per layout, and pick what sits beside your music
                in the right side panel: Queue, Lyrics, Artwork/Inspector, or
                None.
              </li>
              <li>
                <strong>Named layouts:</strong> Save, Rename, Duplicate, Delete,
                and Reset custom layouts, and switch between the 4 built-in
                layouts any time with <kbd>^⌘1</kbd> through <kbd>^⌘4</kbd>.
              </li>
              <li>
                <strong>All 5 accents included free:</strong> System, Vermilion,
                Slate Blue, Forest, and Graphite are all included free in 1.1.
              </li>
            </ul>

            <h3>Read-Only Edit Preservation &amp; 50k/200k SQLite Album Scaling</h3>
            <ul>
              <li>
                <strong>Read-only edit preservation:</strong> Edited tags and
                chosen covers stay in SonoKeep through rescans and file changes
                without touching your files on disk. Cover lookups show the
                matches before you pick one. If you opt into Safe Tag Writing,
                SonoKeep saves a <code>.sktagbak</code> backup first so every
                edit is undoable.
              </li>
              <li>
                <strong>50k and 200k SQLite Album scaling:</strong> Album view
                queries run directly against the SQLite WAL catalog so browsing
                50,000-track and 200,000-track libraries stays fast and light on
                memory.
              </li>
              <li>
                <strong>Portable Sync foundation:</strong> Prepared the{" "}
                <Link href="/#iphone">iPhone</Link> and{" "}
                <Link href="/#ipad">iPad</Link> companion workflow ahead of
                Direct Wi-Fi Sync.
              </li>
            </ul>
          </article>
        </div>
      </section>

      <section
        className="section"
        id="v1-0-0"
        aria-labelledby="v1-h2"
      >
        <div className="wrap">
          <article className="prose">
            <h2 id="v1-h2">
              Version 1.0.0 (Initial Mac App Store Submission, December 2026)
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
                manifest-tracked incremental updates.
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
