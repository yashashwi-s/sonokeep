import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, LAUNCH, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "Swinsian vs Doppler vs Colibri vs SonoKeep for Mac",
  ogTitle: "Swinsian vs Doppler vs Colibri vs SonoKeep for Mac",
  description:
    "Four Mac players for music you own: Swinsian ($34.95), Doppler ($30), Colibri ($19.99) and SonoKeep (free). Library, tags, DAC output, iPhone sync and who should pick which.",
  ogDescription:
    "Price, library, tag safety, DAC output and iPhone sync of four Mac players for music you own, and who should pick which.",
  twitterDescription:
    "Factual comparison of SonoKeep, Swinsian 3, Doppler, and Colibri for local music playback on Mac.",
  path: "/guides/sonokeep-vs-swinsian-doppler-colibri",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/sonokeep-vs-swinsian-doppler-colibri",
  pageName: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/guides` },
    {
      name: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
      item: `${SITE_URL}/guides/sonokeep-vs-swinsian-doppler-colibri`,
    },
  ],
  article: {
    headline: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
    description:
      "Four Mac players for music you own, compared by price, library, tag safety, DAC output and iPhone sync, with a reason to pick each one.",
    datePublished: "2026-12-06",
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
            <Link href="/guides">Guides</Link>
            <span aria-hidden="true">/</span>
            <span>SonoKeep vs Swinsian 3, Doppler, and Colibri</span>
          </nav>
          <h1 id="guide-h1">SonoKeep vs Swinsian 3, Doppler, and Colibri.</h1>
          <p className="lead">
            Four Mac players for music you own, side by side: price, library,
            tag safety, DAC output and what works on an iPhone.
          </p>
          <p className="article-meta">
            Last checked December 23, 2026 &middot; All four apps run offline
            without streaming subscriptions.
          </p>
        </div>
      </section>

      <section className="section">
        <div className="wrap">
          <div className="prose">
            <div className="answer-box">
              <p>
                <strong>Short answer:</strong> <strong>Swinsian 3</strong>{" "}
                ($34.95) is the proven library manager and the one that still
                runs on macOS 10.13. <strong>Doppler</strong> ($30) is the
                simplest way to keep albums on both a Mac and an iPhone today.{" "}
                <strong>Colibri</strong> ($19.99) plays folders and CUE sheets
                through a DAC without a library. <strong>SonoKeep</strong> is
                free and open source, manages a large library on macOS 14 or
                later without touching your files by default, and plays DSD and
                hi-res through a USB DAC. Its iPhone and iPad apps are coming{" "}
                {LAUNCH}.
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
                SonoKeep, Swinsian 3, Doppler and Colibri, checked December
                23, 2026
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
                  <th scope="row">Price</th>
                  <td className="col-sonokeep">
                    Free, open source (Apache-2.0)
                  </td>
                  <td>$34.95 one-time license</td>
                  <td>$30 one-time (Mac) + separate iOS app</td>
                  <td>$19.99 one-time (Mac App Store)</td>
                </tr>
                <tr>
                  <th scope="row">Supported OS</th>
                  <td className="col-sonokeep">
                    macOS 14 Sonoma+ (Apple silicon and Intel). iOS 17+ and
                    iPadOS 17+ from {LAUNCH}
                  </td>
                  <td>macOS 10.13+</td>
                  <td>macOS 11+ and iOS 26+</td>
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
                    Over Wi-Fi from {LAUNCH}. SD cards, USB drives, portable
                    players and Rockbox iPods today.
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
              Choose SonoKeep if you have a big collection in folders and want
              to look after it without risking the files. It leaves them alone
              until you turn on Safe Tag Writing, and then saves a{" "}
              <code>.sktagbak</code> copy of the old tags first. New downloads
              can wait in the Inbox until you file them, and a move can be
              undone. It has a column browser, a Classical view for works and
              movements, a duplicate finder, a spectrogram and exclusive USB
              DAC output, and it imports your library from Swinsian 3,
              MusicBee, foobar2000 or Apple Music. It costs nothing and the
              source is public. It is also the youngest app of the four and
              needs macOS 14 or later.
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
