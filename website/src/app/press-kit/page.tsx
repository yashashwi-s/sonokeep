import Link from "next/link";
import { JsonLd } from "@/components/JsonLd";
import {
  AUTHOR_NAME,
  AUTHOR_URL,
  buildJsonLdGraph,
  buildPageMetadata,
  GITHUB_URL,
  SITE_URL,
  SUPPORT_EMAIL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Press Kit: App Icon, Screenshots & Fact Sheet",
  description:
    "Official SonoKeep 1.1 press kit for journalists and reviewers: 1024px app icon, 1200x630 social card, Light and Dark macOS screenshots, verified fact sheet, boilerplate copy, Apache-2.0 source link, and press contact.",
  ogDescription:
    "Download official SonoKeep 1.1 brand assets, review verified technical facts and benchmarks, and reach press contact yashashwisinghania@gmail.com.",
  twitterDescription:
    "Official SonoKeep 1.1 icon, screenshots, social card, verified fact sheet, and boilerplate descriptions for press and reviewers.",
  path: "/press-kit",
});

const jsonLd = buildJsonLdGraph({
  path: "/press-kit",
  pageName: "SonoKeep Press Kit: App Icon, Screenshots & Fact Sheet",
  dateModified: "2026-12-08",
  softwareVersion: "1.1.0",
  includeSoftwareMedia: true,
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Press Kit", item: `${SITE_URL}/press-kit` },
  ],
});

export default function PressKitPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="press-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Press Kit</span>
          </nav>
          <h1 id="press-h1">SonoKeep Press Kit.</h1>
          <p className="lead">
            Direct links to high-resolution app artwork, verified 1.1.0
            specifications, ready-to-quote descriptions, open-source repository,
            and press contact details.
          </p>
        </div>
      </section>

      <section className="section" id="assets" aria-labelledby="assets-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="assets-h2">Brand assets and screenshots</h2>
            <p>
              All PNG files below are approved for editorial, review, and
              directory publication without modification.
            </p>
          </div>

          <div className="feature-grid">
            <article className="feature-item">
              <h3>App Icon (1024 x 1024 PNG)</h3>
              <p>
                Full-resolution macOS squircle icon with transparent background.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/sonokeep-icon.png"
                >
                  Download Icon PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Social Card (1200 x 630 PNG)</h3>
              <p>
                Editorial Open Graph and social preview card featuring the
                SonoKeep 1.1 headline and Gallery screenshot.
              </p>
              <div className="cta-row">
                <a className="btn btn-secondary" href="/assets/og-image.png">
                  Download Social Card PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Dark Appearance Hero (2908 x 1814 PNG)</h3>
              <p>
                Retina macOS desktop window in Dark appearance showing the
                Gallery album view, Now Playing, and Up Next.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/screenshot-dark.png?v=5"
                >
                  Download Dark PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Light Appearance Hero (2908 x 1814 PNG)</h3>
              <p>
                Retina macOS desktop window in Light appearance showing the
                Gallery album view, Now Playing, and Up Next.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/screenshot-light.png?v=5"
                >
                  Download Light PNG
                </a>
              </div>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="fact-sheet"
        aria-labelledby="facts-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="facts-h2">Verified fact sheet</h2>
            <p>
              Verified specifications for SonoKeep 1.1.0 as of December 8, 2026.
            </p>
          </div>

          <div
            className="table-scroll"
            tabIndex={0}
            role="region"
            aria-label="SonoKeep verified fact sheet"
          >
            <table className="data-table">
              <caption>
                Verified product specifications and benchmarks for SonoKeep
                1.1.0
              </caption>
              <thead>
                <tr>
                  <th scope="col">Item</th>
                  <th scope="col">Verified Value</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <th scope="row">Product Name &amp; Version</th>
                  <td>SonoKeep 1.1.0</td>
                </tr>
                <tr>
                  <th scope="row">Headline</th>
                  <td>Your music library, back on your Mac.</td>
                </tr>
                <tr>
                  <th scope="row">Developer</th>
                  <td>
                    <a className="author-link" href={AUTHOR_URL}>
                      {AUTHOR_NAME}
                    </a>
                  </td>
                </tr>
                <tr>
                  <th scope="row">Category</th>
                  <td>
                    Local Music Library Manager &amp; Bit-Perfect USB DAC Audio
                    Player
                  </td>
                </tr>
                <tr>
                  <th scope="row">Platform</th>
                  <td>
                    macOS 14.0 Sonoma or later (Universal: Apple Silicon &amp;
                    Intel)
                  </td>
                </tr>
                <tr>
                  <th scope="row">Pricing &amp; Distribution</th>
                  <td>
                    Free. No subscription, no account. Every feature in 1.1 is
                    free, including all 5 accents (System, Vermilion, Slate
                    Blue, Forest, Graphite). Portable &amp; Folder Sync included
                    for DAPs, SD cards, USB drives, car drives, and Rockbox
                    iPods.
                  </td>
                </tr>
                <tr>
                  <th scope="row">What&apos;s Next</th>
                  <td>
                    iPhone sync. Take your albums and playlists with you,
                    without a streaming subscription. It is not in SonoKeep yet.
                    I will give a date when it works.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Source License</th>
                  <td>
                    Open source under Apache-2.0 (
                    <a href={GITHUB_URL}>github.com/yashashwi-s/sonokeep</a>)
                  </td>
                </tr>
                <tr>
                  <th scope="row">Architecture &amp; Size</th>
                  <td>
                    Native Swift Universal binary (<code>arm64</code> +{" "}
                    <code>x86_64</code>), zero third-party SwiftPM packages, 41
                    MB installed (17 MB download)
                  </td>
                </tr>
                <tr>
                  <th scope="row">Layouts &amp; Customisation</th>
                  <td>
                    Show, hide, and reorder sidebar items (Folders visible by
                    default); Compact, Standard, and Comfortable row density;
                    per-layout columns; right side panel (Queue, Lyrics,
                    Artwork/Inspector, None); named layouts (Save, Rename,
                    Duplicate, Delete, Reset; <code>^⌘1</code> to{" "}
                    <code>^⌘4</code> for the 4 built-ins)
                  </td>
                </tr>
                <tr>
                  <th scope="row">Audio Engine</th>
                  <td>
                    CoreAudio HAL, Exclusive Mode for USB DACs, automatic
                    per-track sample-rate switching (up to 384 kHz PCM), native
                    DSD64/128 via DoP v1.1, parametric EQ, headphone profiles,
                    and ReplayGain 2.0
                  </td>
                </tr>
                <tr>
                  <th scope="row">Audio Formats (Mac App Store)</th>
                  <td>
                    12 built-in formats decoded in-process inside the sandbox
                    with zero external binaries: FLAC, ALAC, MP3, AAC, WAV,
                    AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE (does not run
                    FFmpeg, <code>fpcalc</code>, or Discord IPC)
                  </td>
                </tr>
                <tr>
                  <th scope="row">
                    500k-Track Benchmarks (Apple M2, 8 GB, Release Build)
                  </th>
                  <td>
                    Virtualized SQLite WAL + FTS5 catalog (
                    <code>VirtualizedTrackStore</code> headless benchmark): 20.1
                    ms cold library open, 0.55 ms median broad search (2.28 ms
                    p95), and 18.8 MiB steady catalog store physical memory,
                    with 50k/200k SQLite-backed Album scaling.
                  </td>
                </tr>
                <tr>
                  <th scope="row">File Safety &amp; Privacy</th>
                  <td>
                    Read-only by default; edited tags and covers stay in
                    SonoKeep through rescans and file changes; opt-in Safe Tag
                    Writing saves a <code>.sktagbak</code> backup first so every
                    edit is undoable; offline by default with zero telemetry,
                    zero accounts, and zero idle sockets
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </section>

      <section
        className="section"
        id="boilerplate"
        aria-labelledby="boiler-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="boiler-h2">Boilerplate descriptions</h2>
            <p>
              Ready-to-use copy for articles, newsletters, and software
              directories.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>Short description</h3>
              <div className="quote-box">
                Your music library, back on your Mac. Play the music you own, as
                a wall of albums or a fast song list. Bring your playlists,
                ratings and play counts from the app you use now. No
                subscription, and your files stay untouched unless you say so.
              </div>
            </div>

            <div className="split-col">
              <h3>Long description</h3>
              <div className="quote-box">
                SonoKeep 1.1 is a free, open-source (Apache-2.0) native macOS
                14.0 Sonoma+ Universal music player and library manager for the
                music you already own: CDs you ripped, albums you bought, files
                you have kept for years. Tell SonoKeep where your music is and
                start playing while it finds the rest, or import playlists,
                ratings, play counts and Date Added from Apple Music, MusicBee,
                foobar2000 and Swinsian 3. Choose what&apos;s in the sidebar,
                how dense the list is, which columns you see and what sits
                beside your music, save it as a layout, and switch any time.
                SonoKeep reads your folders where they are and does not change
                them; edited tags and covers stay in SonoKeep through rescans,
                and Safe Tag Writing saves a .sktagbak backup first so every
                edit is undoable. Exclusive Mode for USB DACs, automatic
                sample-rate switching, DSD64/128, parametric EQ and headphone
                profiles are ready when you want them, with 12 built-in formats
                and a 500,000-track SQLite catalog. Free. No subscription, no
                account. Every feature in 1.1 is free, including all 5 accents.
                It&apos;s your music. Keep it.
              </div>
            </div>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="press-contact"
        aria-labelledby="contact-h2"
      >
        <div className="wrap">
          <div className="split-grid">
            <div className="split-col">
              <h2 id="contact-h2">Press and review inquiries</h2>
              <p>
                For interviews, technical verification, review builds, or
                high-resolution custom screenshots, email{" "}
                <a href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</a>.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-primary"
                  href={`mailto:${SUPPORT_EMAIL}`}
                >
                  Email support
                </a>
              </div>
            </div>

            <div className="split-col">
              <h2>Source code &amp; release notes</h2>
              <p>
                Inspect the full Apache-2.0 source code on{" "}
                <a href={GITHUB_URL}>GitHub</a>, read the{" "}
                <Link href="/changelog">1.1.0 Changelog</Link>, or review our{" "}
                <Link href="/privacy">Privacy Policy</Link>.
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
