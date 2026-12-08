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
    "Official SonoKeep press kit for journalists and reviewers: 1024px app icon, Light and Dark macOS screenshots, verified fact sheet, boilerplate copy, Apache-2.0 source link, and press contact.",
  ogDescription:
    "Download official SonoKeep brand assets, review verified technical facts and benchmarks, and reach press contact yashashwisinghania@gmail.com.",
  twitterDescription:
    "Official SonoKeep icon, screenshots, verified fact sheet, and boilerplate descriptions for press and reviewers.",
  path: "/press-kit",
});

const jsonLd = buildJsonLdGraph({
  path: "/press-kit",
  pageName: "SonoKeep Press Kit: App Icon, Screenshots & Fact Sheet",
  dateModified: "2026-12-08",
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
            Direct links to high-resolution app artwork, verified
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

          <div className="three-grid">
            <article className="three-item">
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

            <article className="three-item">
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

            <article className="three-item">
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
              All metrics below were verified directly against SonoKeep 1.0.0
              release builds as of December 6, 2026.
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
              </caption>
              <thead>
                <tr>
                  <th scope="col">Item</th>
                  <th scope="col">Verified Value</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <th scope="row">Product Name</th>
                  <td>SonoKeep</td>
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
                    Coming Free to the Mac App Store (Portable &amp; Folder Sync
                    included; iPhone and Android companion sync coming soon)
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
                  <th scope="row">Audio Engine</th>
                  <td>
                    CoreAudio HAL, Exclusive Hog Mode, automatic per-track
                    sample-rate switching (up to 384 kHz PCM), native DSD64/128
                    via DoP v1.1, optional 64-bit float 10-band Parametric EQ
                    &amp; ReplayGain 2.0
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
                    p95), and 18.8 MiB steady catalog store physical memory.
                  </td>
                </tr>
                <tr>
                  <th scope="row">File Safety &amp; Privacy</th>
                  <td>
                    Read-only Library Only mode by default; opt-in Safe Tag
                    Writing with atomic <code>.sktagbak</code> rollback
                    snapshots; offline by default with zero telemetry, zero
                    accounts, and zero idle sockets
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
              <h3>Short description (one sentence)</h3>
              <div className="quote-box">
                Your music library, back on your Mac: SonoKeep is a free,
                open-source (Apache-2.0) native macOS 14 Sonoma+ Universal music
                player and library manager for album listeners, song-list
                browsers, switchers, and large local collections.
              </div>
            </div>

            <div className="split-col">
              <h3>Long description</h3>
              <div className="quote-box">
                Built in native Swift with zero third-party SwiftPM packages and
                zero external binaries, SonoKeep brings bit-perfect CoreAudio
                HAL playback (Exclusive Hog Mode, automatic hardware sample-rate
                switching up to 384 kHz PCM, and native DSD64/128 via DoP v1.1),
                12 built-in formats decoded inside the sandbox (FLAC, ALAC, MP3,
                AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE), and a
                virtualized SQLite WAL and FTS5 catalog that opens 500,000
                tracks in 20.1 ms at 18.8 MiB steady catalog store memory.
                Folders open in read-only Library Only mode by default, with
                opt-in Safe Tag Writing (.sktagbak rollback), New Music Inbox,
                in-process fake-lossless spectrogram checks, private local Year
                in Review, on-device Sonic Radio, Portable Sync, Classical
                Works, CUE sheets, and zero accounts or telemetry.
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
                <Link href="/changelog">1.0.0 Changelog</Link>, or review our{" "}
                <Link href="/privacy">Privacy Policy</Link>.
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
