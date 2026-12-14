import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep vs Swinsian 3, Doppler, and Colibri | SonoKeep",
  ogTitle: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
  description:
    "Side-by-side comparison of SonoKeep, Swinsian 3, Doppler, and Colibri on macOS: verified pricing, exclusive USB DAC output, DSD playback, tag rollback safety, and when each wins.",
  ogDescription:
    "Verified pricing, exclusive USB DAC Hog Mode, DSD64/128, Safe Tag Writing rollback, and clear criteria for choosing between SonoKeep, Swinsian 3, Doppler, and Colibri.",
  twitterDescription:
    "Factual comparison of SonoKeep, Swinsian 3, Doppler, and Colibri for local music playback on Mac.",
  path: "/guides/sonokeep-vs-swinsian-doppler-colibri",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/sonokeep-vs-swinsian-doppler-colibri",
  pageName: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
  dateModified: "2026-12-13",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/features#guides` },
    {
      name: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
      item: `${SITE_URL}/guides/sonokeep-vs-swinsian-doppler-colibri`,
    },
  ],
  article: {
    headline: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
    description:
      "Verified comparison of SonoKeep, Swinsian 3, Doppler, and Colibri covering pricing, exclusive USB DAC output, DSD64/128, tag rollback safety, and when each player wins.",
    datePublished: "2026-12-06",
    dateModified: "2026-12-13",
  },
});

export default function FourWayComparisonGuidePage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="guide-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <Link href="/features#guides">Guides</Link>
            <span aria-hidden="true">/</span>
            <span>SonoKeep vs Swinsian 3, Doppler, and Colibri</span>
          </nav>
          <h1 id="guide-h1">SonoKeep vs Swinsian 3, Doppler, and Colibri.</h1>
          <p className="lead">
            Four native macOS local music players built around four different
            philosophies. Verified pricing, USB DAC output, DSD support, and tag
            safety side by side.
          </p>
          <p className="article-meta">
            Last verified December 13, 2026 &middot; All four apps run offline
            without streaming subscriptions.
          </p>
        </div>
      </section>

      <section className="section">
        <div className="wrap">
          <div className="prose">
            <div className="answer-box">
              <p>
                <strong>Direct answer:</strong> Choose <strong>SonoKeep</strong>{" "}
                if you want a free, Apache-2.0 open-source macOS 14 Sonoma+
                Universal library manager with 12 built-in formats,
                500,000-track scale, fake-lossless spectrogram, New Music Inbox,
                Portable Sync, bit-perfect CoreAudio HAL output, DSD64/128 DoP
                v1.1, a live-filtering Column Browser, Classical view, and
                atomic <code>.sktagbak</code> tag rollback, plus native iPhone
                and iPad apps (iOS 17.0+) synced directly over local Wi-Fi using
                the open <code>SKS2</code> protocol. Choose{" "}
                <strong>Swinsian 3</strong> ($34.95) for a mature macOS library
                with older macOS support. Choose <strong>Doppler</strong> ($30)
                if you want a minimalist App Store Mac and iOS setup with USB
                cable transfer via Doppler Transfer today. Choose{" "}
                <strong>Colibri</strong> ($19.99) if you want a minimal,
                playlist-only bit-perfect DAC player with zero library database.
              </p>
            </div>
          </div>

          <div
            className="table-scroll"
            tabIndex={0}
            role="region"
            aria-label="Four-way comparison table, scrolls horizontally"
          >
            <table className="data-table compare-table">
              <caption>
                Verified comparison of SonoKeep, Swinsian 3, Doppler, and
                Colibri as of December 8, 2026
              </caption>
              <thead>
                <tr>
                  <th scope="col">Criteria</th>
                  <th scope="col" className="col-sonokeep">
                    SonoKeep
                  </th>
                  <th scope="col">Swinsian 3</th>
                  <th scope="col">Doppler</th>
                  <th scope="col">Colibri</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <th scope="row">macOS &amp; iOS Pricing</th>
                  <td className="col-sonokeep">
                    Free on Mac, iPhone, and iPad (Apache-2.0), including all 5
                    core accents and all playback, library, and sync features.
                    Optional $19.99 Universal Purchase Studio Pass (cosmetics
                    only, Family Sharing)
                  </td>
                  <td>$34.95 one-time license</td>
                  <td>$30 one-time (Mac) + separate iOS app</td>
                  <td>$19.99 one-time (Mac App Store)</td>
                </tr>
                <tr>
                  <th scope="row">Supported OS</th>
                  <td className="col-sonokeep">
                    macOS 14 Sonoma+ Universal (Apple Silicon &amp; Intel),
                    iOS 17.0+, iPadOS 17.0+
                  </td>
                  <td>macOS (Intel &amp; Apple Silicon, incl. older macOS)</td>
                  <td>macOS &amp; iOS</td>
                  <td>macOS 10.13+ (App Store)</td>
                </tr>
                <tr>
                  <th scope="row">Exclusive USB DAC Mode</th>
                  <td className="col-sonokeep">
                    Yes (CoreAudio HAL Hog Mode)
                  </td>
                  <td>Not documented</td>
                  <td>Not documented</td>
                  <td>Yes (Direct/Bit-Perfect + AirPlay 2)</td>
                </tr>
                <tr>
                  <th scope="row">Auto Sample-Rate Switch</th>
                  <td className="col-sonokeep">
                    Yes (per track, up to 384 kHz PCM)
                  </td>
                  <td>Yes</td>
                  <td>Not documented</td>
                  <td>Yes</td>
                </tr>
                <tr>
                  <th scope="row">DSD64 / DSD128</th>
                  <td className="col-sonokeep">Native DoP v1.1 (DSF &amp; DFF)</td>
                  <td>Yes (DSF)</td>
                  <td>Not documented</td>
                  <td>Yes (DSF &amp; DFF)</td>
                </tr>
                <tr>
                  <th scope="row">Ogg, Opus, WV, APE</th>
                  <td className="col-sonokeep">Built-in (sandbox-native)</td>
                  <td>Built-in</td>
                  <td>Not documented</td>
                  <td>Built-in</td>
                </tr>
                <tr>
                  <th scope="row">Library Architecture</th>
                  <td className="col-sonokeep">
                    SQLite WAL + FTS5 (500k tracks), live-filter Column Browser,
                    Classical view
                  </td>
                  <td>Classic macOS library + Column Browser</td>
                  <td>Album/artist grid and list</td>
                  <td>Playlist-centric (no library database)</td>
                </tr>
                <tr>
                  <th scope="row">Tag Safety &amp; Rollback</th>
                  <td className="col-sonokeep">
                    Read-only default + opt-in <code>.sktagbak</code> rollback +
                    atomic Inbox undo
                  </td>
                  <td>Writes by default. Can be disabled in preferences.</td>
                  <td>Direct tag edits</td>
                  <td>Read-only playback (no tag editor)</td>
                </tr>
                <tr>
                  <th scope="row">iPhone &amp; iPad Sync</th>
                  <td className="col-sonokeep">
                    Direct Wi-Fi Sync over open <code>SKS2</code> protocol
                    (iOS/iPadOS 17.0+, up to 512 GB custom limits) plus DAP,
                    SD, USB, car, and Rockbox sync on Mac.
                  </td>
                  <td>No</td>
                  <td>Yes (Doppler Transfer Wi-Fi/USB)</td>
                  <td>No</td>
                </tr>
              </tbody>
            </table>
          </div>

          <article className="prose" style={{ marginTop: "36px" }}>
            <h2>When SonoKeep wins</h2>
            <p>
              SonoKeep is built for collectors managing large local folders (up
              to 500,000-track archives and classical box sets) who want both
              audiophile USB DAC accuracy and safe metadata curation. Opening
              folders read-only by default protects archival drives from
              accidental edits, while opt-in Safe Tag Writing captures atomic{" "}
              <code>.sktagbak</code> rollback snapshots and the New Music Inbox
              files new downloads with full undo. You also get 12 built-in
              formats with zero FFmpeg, in-process fake-lossless spectrogram
              verification, quality-aware duplicates, Portable and Folder Sync
              (DAP, SD, USB, car, Rockbox), native DSD64/128 DoP v1.1, a
              dedicated Classical Works and Movements view, single and
              multi-file CUE sheets, direct import from MusicBee, foobar2000,
              Swinsian 3, and Apple Music, and full Apache-2.0 source code at
              zero cost on macOS.
            </p>

            <h2>When Swinsian 3 wins</h2>
            <p>
              Swinsian 3 ($34.95 one-time) has over a decade of real-world macOS
              refinement. Choose Swinsian 3 if you run an older macOS version
              prior to macOS 14 Sonoma or prefer its long-established AppKit
              workflow. (And if you ever want to try SonoKeep alongside it,
              SonoKeep imports Swinsian 3 libraries directly.)
            </p>

            <h2>When Doppler wins</h2>
            <p>
              Doppler ($30 one-time for Mac, plus a separate iOS purchase) wins
              if you want a minimalist album-first Mac and iOS app live on the
              App Store today with both Wi-Fi and USB cable sync via Doppler
              Transfer. Doppler focuses on clean everyday album listening and
              portable iOS playback rather than documented Exclusive DAC Hog
              Mode, DSD, or a multi-pane Column Browser.
            </p>

            <h2>When Colibri wins</h2>
            <p>
              Colibri ($19.99 one-time on the Mac App Store) is purpose-built
              for listeners who never want a library database or tag editor. If
              you prefer dragging folders or CUE sheets directly from Finder
              into a focused playlist window with Direct/Bit-Perfect USB DAC
              output, automatic sample-rate switching, DSD (DSF/DFF), and
              built-in extended codecs, Colibri keeps things minimal and 100%
              offline.
            </p>
          </article>
        </div>
      </section>

      <section
        className="section section-surface"
        aria-labelledby="related-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="related-h2">Related guides</h2>
          </div>
          <nav className="jump-rail" aria-label="Individual comparisons">
            <Link href="/compare/sonokeep-vs-swinsian">SonoKeep vs Swinsian 3</Link>
            <Link href="/compare/sonokeep-vs-doppler">SonoKeep vs Doppler</Link>
            <Link href="/compare/sonokeep-vs-colibri">SonoKeep vs Colibri</Link>
          </nav>
          <div className="three-grid">
            <article className="three-item">
              <h3>
                <Link href="/compare">Full 17-Player Comparison Matrix</Link>
              </h3>
              <p>
                See all 17 local music players compared, including Vespertine,
                Trove, Sonora HiFi, Fidelia 2, Pine Player, Roon, Audirvana,
                Petrichor, Melody Haven, and Tonal.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/musicbee-alternatives-mac">
                  MusicBee Alternatives for Mac in 2026
                </Link>
              </h3>
              <p>
                Eight native macOS options evaluated for former Windows MusicBee
                users.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/bit-perfect-mac">
                  Bit-Perfect Audio Playback on Mac
                </Link>
              </h3>
              <p>
                Learn how CoreAudio HAL, Hog Mode, and sample-rate switching
                verify your USB DAC signal path.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
