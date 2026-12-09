import Link from "next/link";
import { JsonLd } from "@/components/JsonLd";
import { FEATURE_JUMP_LINKS, GUIDE_CARDS } from "@/data/features";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Features: Browsing, Playback, Tags & Sync for Mac",
  description:
    "Explore how SonoKeep handles your Mac music library: flexible album, song-list, and folder views, library imports, CoreAudio HAL bit-perfect USB DAC playback, Safe Tag Writing, and Portable Sync.",
  ogDescription:
    "Album grids, song lists, folder views, library imports, bit-perfect USB DAC output, 12 built-in formats, fake-lossless spectrogram, New Music Inbox, Portable Sync, and 500,000-track scale on macOS 14 Sonoma+ Universal.",
  twitterDescription:
    "Flexible album, song-list, and folder browsing, CoreAudio HAL Hog Mode, 12 built-in formats, fake-lossless spectrogram, New Music Inbox, Portable Sync, and 500,000-track catalog for Mac.",
  path: "/features",
});

const jsonLd = buildJsonLdGraph({
  path: "/features",
  pageName: "SonoKeep Features: Browsing, Playback, Tags & Sync for Mac",
  dateModified: "2026-12-08",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Features", item: `${SITE_URL}/features` },
  ],
});

export default function FeaturesPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="features-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Features</span>
          </nav>
          <h1 id="features-h1">
            Albums, song lists, folders, and USB DACs.
          </h1>
          <p className="lead">
            Point it at one folder and press play. It also handles 500,000-track
            libraries and USB DACs. A 41 MB native Swift Universal app (17 MB
            download) for macOS 14.0 Sonoma or later (Apple Silicon &amp;
            Intel), with zero Electron wrappers and zero external binaries.
          </p>
          <nav className="jump-rail" aria-label="Feature sections">
            {FEATURE_JUMP_LINKS.map((link) => (
              <a key={link.href} href={link.href}>
                {link.label}
              </a>
            ))}
          </nav>
        </div>
      </section>

      <section
        className="section"
        id="audio-engine"
        aria-labelledby="engine-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="engine-h2">CoreAudio HAL and DoP v1.1 playback</h2>
            <p>
              Direct USB DAC hardware control so every track plays at its native
              sample rate without forced system resampling.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Exclusive Hog Mode</h3>
              <p>
                Acquire sole hardware access to external USB DACs so system
                alerts and software volume scaling never alter your PCM stream.
              </p>
            </article>
            <article className="three-item">
              <h3>Automatic sample-rate switching</h3>
              <p>
                Up to 384 kHz PCM and DSD128 DoP, switching cleanly per track
                without forced resampling, with gapless buffering between
                contiguous tracks.
              </p>
            </article>
            <article className="three-item">
              <h3>Native DSD64 and DSD128</h3>
              <p>
                Stream 1-bit DSD from <span className="mono">.dsf</span> and{" "}
                <span className="mono">.dff</span> files over DoP v1.1 with
                intact markers whenever EQ and ReplayGain are bypassed.
              </p>
            </article>
            <article className="three-item">
              <h3>Optional 64-bit float DSP</h3>
              <p>
                Enable the 10-band parametric EQ and ReplayGain 2.0 album or
                track gain staging whenever room or headphone correction is
                needed.
              </p>
            </article>
            <article className="three-item">
              <h3>12 built-in formats, zero external binaries</h3>
              <p>
                The Mac App Store edition decodes FLAC, ALAC, MP3, AAC, WAV,
                AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE in-process
                inside the sandbox. No FFmpeg,{" "}
                <span className="mono">fpcalc</span>, or Discord IPC needed.
              </p>
            </article>
            <article className="three-item">
              <h3>Waveform, A-B Loop, and Sleep</h3>
              <p>
                Scrub across background-decoded waveform peaks, isolate passages
                with A-B loops, and set timed or end-of-album sleep timers.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="tag-workbench"
        aria-labelledby="tags-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="tags-h2">
              Your files stay yours, with read-only edit preservation
            </h2>
            <p>
              SonoKeep reads your folders where they are and does not change
              them. Edited tags and covers stay in SonoKeep through rescans and
              file changes. If you choose to write tags, it saves a backup first
              so you can undo the edit.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>Safe Tag Writing with .sktagbak snapshots</h3>
              <p>
                Before writing tag edits back to audio files, SonoKeep captures
                atomic <span className="mono">.sktagbak</span> rollback
                snapshots so any unintended batch change can be reverted
                cleanly.
              </p>
              <ul className="plain-list">
                <li>
                  Read-only mode protects external drives by default and keeps
                  your tag and cover edits through rescans and file changes
                </li>
                <li>
                  Find missing covers: see the matches before you choose one,
                  saved in SonoKeep in read-only mode
                </li>
                <li>
                  Side Inspector (<kbd>⌥⌘I</kbd>) for Tags, Artwork, Lyrics, and
                  stream details
                </li>
              </ul>
            </div>

            <div className="split-col">
              <h3>Tag Workbench and Smart Playlists</h3>
              <p>
                Clean album artist splits, fix disc numbering, inspect cover
                art, and build live Smart Playlists backed by the on-disk SQLite
                WAL index.
              </p>
              <ul className="plain-list">
                <li>
                  Batch Tag Workbench with live preview before committing
                </li>
                <li>
                  Multi-tab browser windows (<kbd>⌘T</kbd>, <kbd>⇧⌘N</kbd>) with
                  saved named layouts (<kbd>^⌘1</kbd> to <kbd>^⌘4</kbd>)
                </li>
                <li>
                  Direct migration from Apple Music, MusicBee, foobar2000 (
                  <span className="mono">.fpl</span> and{" "}
                  <span className="mono">foo_playcount</span>), and Swinsian 3
                  (what carries over depends on what your old app can share)
                </li>
              </ul>
            </div>
          </div>
        </div>
      </section>

      <section
        className="section"
        id="classical-cue"
        aria-labelledby="classical-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="classical-h2">
              Classical Works, CUE sheets, and Column Browser
            </h2>
            <p>
              Structured browsing for symphonies, box sets, and archival disc
              images that break flat Artist and Album views.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Classical Works and Movements</h3>
              <p>
                Browse compositions grouped by Composer, Work, Conductor, and
                sequential movements without scattering performances across
                tracks.
              </p>
            </article>
            <article className="three-item">
              <h3>Single and multi-file CUE sheets</h3>
              <p>
                Play single-file and multi-file disc images directly from{" "}
                <span className="mono">.cue</span> sheets with accurate index
                offsets and a built-in CUE Sheet Editor.
              </p>
            </article>
            <article className="three-item">
              <h3>Multi-pane Column Browser</h3>
              <p>
                Toggle the Column Browser (<kbd>⇧⌘B</kbd>) to filter across
                Genre, Composer, Album Artist, Album, or Year with live
                type-to-filter and instant cascading counts.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="library-health"
        aria-labelledby="health-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="health-h2">
              Library Health, duplicates, and portable backups
            </h2>
            <p>
              Local diagnostics and standard file formats keep decades of rips
              organized with zero cloud lock-in.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>Quality-aware duplicate matrix and Library Health</h3>
              <p>
                Compare duplicate pressings side by side by spectral integrity,
                format, sample rate, bit depth, tags, artwork, and an
                open-source DR14-compatible Dynamic Range score (Pleasurize
                Music Foundation algorithm; not officially certified by PMF or
                MAAT Digital, and does not use the trademarked DR logo).
                Verified genuine lossless always outranks upsampled hi-res.
              </p>
            </div>
            <div className="split-col">
              <h3>500,000-track scale and SQLite backups</h3>
              <p>
                Create point-in-time SQLite WAL database backups from the File
                menu and exchange playlists using standard M3U and M3U8 files.
                Measured on an Apple M2 (8 GB) in the Release build against a
                500,000-track SQLite WAL and FTS5 catalog backed by{" "}
                <span className="mono">VirtualizedTrackStore</span>: cold
                library open takes <span className="mono">20.1 ms</span>, broad
                search runs in <span className="mono">0.55 ms</span> median (
                <span className="mono">2.28 ms</span> p95), and the catalog
                store holds steady at <span className="mono">18.8 MiB</span>{" "}
                physical memory.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section className="section" id="inbox" aria-labelledby="inbox-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="inbox-h2">New Music Inbox and rule-based filing</h2>
            <p>
              Stage fresh Bandcamp, Qobuz, or folder downloads before they enter
              your main archive, then file them in one tracked move with
              rollback undo.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Watch folders and ZIP staging</h3>
              <p>
                Point SonoKeep at download folders to stage new albums and
                extract Bandcamp or Qobuz <span className="mono">.zip</span>{" "}
                archives in pure Swift with zero external tools.
              </p>
            </article>
            <article className="three-item">
              <h3>Live folder rules</h3>
              <p>
                Preview exact destination paths using editable templates such as{" "}
                <span className="mono">
                  {"{albumartist}/{year} - {album}/{disc}{track:02} {title}"}
                </span>{" "}
                before moving a single file.
              </p>
            </article>
            <article className="three-item">
              <h3>Atomic move with full undo</h3>
              <p>
                Filing stays strictly opt-in. Every move is tracked in the
                session undo log so you can revert filed albums cleanly with{" "}
                <kbd>⌘Z</kbd>.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="spectral-integrity"
        aria-labelledby="spectral-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="spectral-h2">
              Spectral integrity and fake-lossless checks
            </h2>
            <p>
              Inspect real frequency content in-process so upsampled 44.1 kHz
              masters and lossy transcodes never hide inside hi-res folders.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>
                In-process FFT spectrogram (<kbd>⇧⌘Y</kbd>)
              </h3>
              <p>
                Render crisp Grayscale Ink or Magma spectrograms with Linear and
                Logarithmic frequency scales, 2048, 4096, or 8192 FFT windows,
                channel switching, live frequency and dB hover readout, and PNG
                export.
              </p>
            </div>
            <div className="split-col">
              <h3>Upsample and transcode detection</h3>
              <p>
                Automatically flags 44.1 kHz audio upsampled into 48 kHz or
                hi-res containers as well as lossy MP3/AAC transcodes wrapped in
                lossless FLAC or WAV files, feeding directly into the duplicate
                ranking matrix.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section className="section" id="insights" aria-labelledby="insights-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="insights-h2">
              Private local Year in Review and Collection Insights
            </h2>
            <p>
              Listening reports and library analytics computed 100% on your Mac.
              Nothing leaves your machine.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>Local Year in Review</h3>
              <p>
                Review annual listening hours, completed plays, top artists,
                albums, and tracks, average Dynamic Range, and listening
                calendars from your local play history, with exportable PNG
                summary cards.
              </p>
            </div>
            <div className="split-col">
              <h3>Interactive Collection Insights</h3>
              <p>
                Inspect format breakdowns, bit depth and sample rate
                distribution, Dynamic Range buckets, spectral integrity status,
                and storage usage. Click any chart bar to open a filtered
                library tab.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="sonic-radio"
        aria-labelledby="radio-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="radio-h2">On-device Sonic Radio</h2>
            <p>
              Continuous local stations built from your own files, with
              transparent mode selection and zero cloud APIs.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>24-dim acoustic vectors at 10,000+ tracks</h3>
              <p>
                On libraries with 10,000 or more analyzed tracks, SonoKeep
                computes 24-dimensional timbral vectors locally for smooth Sonic
                Mix transitions with Familiar, Balanced, or Discover reach.
              </p>
            </div>
            <div className="split-col">
              <h3>Honest metadata fallback for smaller libraries</h3>
              <p>
                Under 10,000 tracks, Radio clearly labels itself as Metadata
                Radio and builds stations from genre, era, artist, composer,
                ratings, Forgotten Favorites, and Never Played tracks.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section
        className="section"
        id="portable-sync"
        aria-labelledby="sync-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="sync-h2">Portable and Folder Sync</h2>
            <p>
              Take your library on dedicated audio players and external storage
              with safe incremental sync and sandbox-native transcoding.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>DAPs, SD cards, USB, car drives, and Rockbox</h3>
              <p>
                Built-in presets for portable players (DAPs), SD cards, USB
                drives, car drives, and Rockbox iPods with automatic{" "}
                <span className="mono">.rockbox</span> detection and safe eject.
              </p>
            </article>
            <article className="three-item">
              <h3>Per-device transcoding and playlists</h3>
              <p>
                Transcode hi-res or lossless files on the fly to AAC 256/320
                kbps or 16/44.1 ALAC inside the sandbox (zero FFmpeg), with
                FAT32-safe filenames, <span className="mono">cover.jpg</span>,
                and relative <span className="mono">.m3u8</span> playlists.
              </p>
            </article>
            <article className="three-item">
              <h3>Safe incremental sync; what&apos;s next</h3>
              <p>
                Tracks synced files via{" "}
                <span className="mono">.sonokeep-sync-manifest.json</span> so
                unchanged tracks skip fast and unrelated drive files are never
                touched. iPhone sync is what&apos;s next. It is not in SonoKeep
                yet. I will give a date when it works.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="craft"
        aria-labelledby="craft-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="craft-h2">Make it yours: layouts, accents, and everyday tools</h2>
            <p>
              Choose what&apos;s in the sidebar, how dense the list is, which
              columns you see and what sits beside your music. Save it as a
              layout and switch any time. Every feature in 1.1 is free,
              including all 5 accents.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Unified Layouts &amp; Customisation</h3>
              <p>
                Show, hide, and reorder sidebar items (Folders visible by
                default), pick Compact, Standard, or Comfortable row density,
                set per-layout columns, choose the right side panel (Queue,
                Lyrics, Artwork/Inspector, or None), and Save, Rename,
                Duplicate, Delete, or Reset named layouts. Jump between the 4
                built-in layouts with <kbd>^⌘1</kbd> to <kbd>^⌘4</kbd>.
              </p>
            </article>
            <article className="three-item">
              <h3>5 free accents, themes, and keyboard navigation</h3>
              <p>
                Every accent in 1.1 is free: System, Vermilion, Slate Blue,
                Forest, and Graphite. Pair them with Paper, Graphite, Studio, or
                Studio Mono themes, 4 text sizes (<kbd>⌘=</kbd> and{" "}
                <kbd>⌘-</kbd>), Album Grid arrow-key navigation, one-screen
                setup, and play while scanning.
              </p>
            </article>
            <article className="three-item">
              <h3>Booklets, Resume, and AccurateRip</h3>
              <p>
                Open album PDFs and scan booklets (<kbd>⌥⌘B</kbd>), resume long
                live sets where you left off, filter by Album Type, verify
                lossless rips against opt-in AccurateRip, or parse local EAC and
                XLD <span className="mono">.log</span> files offline inside
                Library Health.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section className="section" id="guides" aria-labelledby="guides-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="guides-h2">Technical guides and comparisons</h2>
            <p>
              Deep dives into macOS CoreAudio HAL, Exclusive Hog Mode, DSD DoP
              v1.1, and choosing the right local player.
            </p>
          </div>

          <div className="three-grid">
            {GUIDE_CARDS.map((card) => (
              <article key={card.href} className="three-item">
                <h3>
                  <Link href={card.href}>{card.title}</Link>
                </h3>
                <p>{card.description}</p>
              </article>
            ))}
          </div>
        </div>
      </section>
    </>
  );
}
