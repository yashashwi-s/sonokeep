import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { GetSonoKeep } from "@/components/GetSonoKeep";
import { PlayersTable } from "@/components/PlayersTable";
import { AVAILABILITY_SHORT } from "@/data/launch";
import { longDate, updatedOn } from "@/lib/pages";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

const path = "/guides/sonokeep-vs-swinsian-doppler-colibri";

export const metadata = buildPageMetadata({
  title: "Swinsian vs Doppler vs Colibri vs SonoKeep for Mac",
  ogTitle: "Swinsian vs Doppler vs Colibri vs SonoKeep for Mac",
  description:
    "Four Mac players for music you own: Swinsian ($34.95), Doppler ($30), Colibri ($19.99) and SonoKeep (free). What each does for your library, tags and downloads.",
  ogDescription:
    "What four Mac players do for the music you own: library, tags, new downloads, DAC output and price.",
  twitterDescription:
    "SonoKeep, Swinsian 3, Doppler and Colibri side by side, for people with their own music files.",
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
      "Four Mac players for music you own, compared by library, tags, new downloads, DAC output and price.",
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
            Four Mac players for music you own. All of them play your files
            without the internet. Here is what each does with your tags, your
            playlists and new downloads.
          </p>
          <p className="article-meta">
            I make SonoKeep, so it comes first here. The facts about the other apps were last checked {longDate(updatedOn(path))}, partly from the makers’ pages as they appear in search results.
          </p>
          <GetSonoKeep />
        </div>
      </section>

      <section className="section">
        <div className="wrap">
          <article className="prose">
            <div className="answer-box">
              <p>
                <strong>Short answer:</strong> SonoKeep is the free one of the
                four, and its source code is public. It looks after a large
                library in the folders you already have, leaves the files alone
                unless you ask, and plays everything from old MP3s to hi-res and
                DSD albums.
              </p>
            </div>

            <h2>What SonoKeep does for your collection</h2>
            <h3>You can fix a title without touching the file</h3>
            <p>
              Your edits are kept in SonoKeep’s library. When you want them in
              the files, turn on Safe Tag Writing and SonoKeep saves the old
              tags first.
            </p>
            <h3>New albums are filed the way you like</h3>
            <p>
              SonoKeep unpacks a ZIP download and shows the new path of every
              song. With Safe Tag Writing turned on, it moves the album when you
              approve.
            </p>
            <h3>You can check your files for signs of conversion</h3>
            <p>
              The spectrogram helps you spot a FLAC that may have started as an
              MP3. If you have a song twice, SonoKeep ranks the copies by
              quality and gives its reasons.
            </p>
            <h3>Your history comes with you</h3>
            <p>
              SonoKeep reads the library file of Swinsian 3, with playlists,
              ratings and play counts. It also imports from Apple Music,
              MusicBee and foobar2000. From Doppler and Colibri you bring the
              music files with the tags in them.
            </p>
          </article>

          <h2 className="table-title">The four players side by side</h2>
          <PlayersTable label="SonoKeep, Swinsian 3, Doppler and Colibri" players={["swinsian", "doppler", "colibri"]}
            rows={["flac", "edits", "migration", "inbox", "cost", "duplicates", "browser", "rates", "dsd", "portable", "platform"]} />
          <p className="article-meta">A dash means we found nothing about it on the maker’s pages. All 17 players are in the <Link href="/compare">full comparison</Link>.</p>

          <article className="prose">
            <h2>How the four players differ</h2>
            <p>
              Swinsian 3 and SonoKeep are both libraries with a column browser
              and a tag editor. Swinsian also runs on Macs with macOS 10.13,
              and SonoKeep needs macOS 14. Doppler is built around albums and
              has an iPhone app of its own. Colibri plays folders and
              playlists and has no library or tag editor.
            </p>
          </article>
          <article className="prose">
            <h2>Add a folder and see</h2>
            <p>
              Point SonoKeep to the music folder you use now. It leaves the
              files alone, so your other player keeps working as before.
            </p>
            <GetSonoKeep note={AVAILABILITY_SHORT} />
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
                <Link href="/compare">All 17 players compared</Link>
              </h3>
              <p>
                SonoKeep next to 16 other music players, with a page for each one.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/musicbee-alternatives-mac">
                  MusicBee Alternatives for Mac
                </Link>
              </h3>
              <p>
                How to bring your playlists and ratings from Windows to a Mac.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/bit-perfect-mac">
                  Bit-Perfect Audio Playback on Mac
                </Link>
              </h3>
              <p>
                How to play music through a DAC without macOS changing it.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
