import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { GetSonoKeep } from "@/components/GetSonoKeep";
import { PlayersTable } from "@/components/PlayersTable";
import { RIVALS, comparisonPath, type RivalId } from "@/data/compare";
import { AVAILABILITY_SHORT } from "@/data/launch";
import { MATCHUPS } from "@/data/matchups";
import { longDate, updatedOn } from "@/lib/pages";
import { buildJsonLdGraph, buildPageMetadata, say, SITE_URL } from "@/lib/seo";

const path = "/guides/musicbee-alternatives-mac";
const OTHERS: RivalId[] = ["swinsian", "foobar", "petrichor", "colibri", "doppler", "roon", "audirvana"];

export const metadata = buildPageMetadata({
  title: "MusicBee for Mac? 8 Alternatives Compared | SonoKeep",
  ogTitle: "MusicBee for Mac? 8 Alternatives Compared",
  description:
    "MusicBee only runs on Windows. SonoKeep is a free Mac player that imports its playlists, ratings and play counts. See it next to seven other Mac players.",
  ogDescription:
    "Bring your MusicBee playlists, ratings and play counts to a Mac, and see eight Mac music players side by side.",
  twitterDescription:
    "Eight Mac music players for people who used MusicBee on Windows, and how to take your ratings along.",
  path: "/guides/musicbee-alternatives-mac",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/musicbee-alternatives-mac",
  pageName: "MusicBee for Mac? 8 Alternatives Compared",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/guides` },
    {
      name: "MusicBee Alternatives for Mac",
      item: `${SITE_URL}/guides/musicbee-alternatives-mac`,
    },
  ],
  article: {
    headline: "MusicBee Alternatives for Mac",
    description:
      "How to move from MusicBee on Windows to a Mac with your playlists, ratings and play counts, and eight Mac music players side by side.",
    datePublished: "2026-12-06",
  },
});

export default function MusicBeeAlternativesGuidePage() {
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
            <span>MusicBee Alternatives for Mac</span>
          </nav>
          <h1 id="guide-h1">MusicBee alternatives for Mac.</h1>
          <p className="lead">
            There is no MusicBee for Mac. Your music, your playlists and the
            ratings you gave over the years can still make the move.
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
                <strong>Short answer:</strong> SonoKeep is a free Mac player
                that imports your MusicBee playlists, ratings and play counts
                and plays your files from the folders you copy over. You get a
                column browser, an inbox for new downloads and a tag editor
                that can put old tags back.
              </p>
            </div>

            <h2>Moving from MusicBee to SonoKeep</h2>
            <h3>Your ratings and play counts come along</h3>
            <p>
              Export the library from MusicBee and open it in SonoKeep. It
              brings playlists, ratings, play counts and dates added, and
              translates the Windows paths to the ones on your Mac. What
              comes along depends on what MusicBee puts in the export. You see a
              preview before you import.
            </p>
            <h3>You approve every move from the inbox</h3>
            <p>
              Save a ZIP from Bandcamp or Qobuz in a folder that your inbox
              watches, and click Extract &amp; Stage. SonoKeep shows the folder
              and file name each song will get by your own rule. To allow moves, turn on Safe Tag Writing in Settings. Then approve the
              move, and undo it with ⌘Z if you change your mind.
            </p>
            <h3>Your files stay as they are</h3>
            <p>
              {say("Corrections to titles and artists are kept in SonoKeep’s library. If you want them in the files too, or want to add covers, turn on Safe Tag Writing.", "Corrections to titles and covers are kept in SonoKeep’s library. If you want them in the files too, turn on Safe Tag Writing.")} It saves the old tags before each edit.
            </p>
            <h3>Twelve formats are built in</h3>
            <p>
              SonoKeep plays MP3, AAC, ALAC, FLAC, WAV, AIFF, Ogg Vorbis, Opus,
              WavPack, APE, DSF and DFF. If you have WMA files, convert them in MusicBee before you move. With a USB DAC, SonoKeep can follow the sample rate of each song.
            </p>
            <p>
              Skins, plug-ins and panel layouts don’t come over from Windows.
              SonoKeep has four layouts and four themes of its own, and you can
              save a layout you like. It needs macOS 14 or later.
            </p>
            <p><Link className="text-link" href="/compare/sonokeep-vs-musicbee">SonoKeep vs MusicBee, side by side</Link></p>
            <p><Link className="text-link" href="/guides/move-music-library-to-mac">How to move your playlists and ratings, step by step</Link></p>

            <h2>Seven more music players for Mac</h2>
            <p>What each one is, in a sentence. The table below has the details.</p>
            <ul>
              {OTHERS.map(id => (
                <li key={id}><Link href={comparisonPath(id)}>{RIVALS.find(p => p.id === id)!.name}</Link>: {MATCHUPS[id].about}</li>
              ))}
            </ul>
          </article>

          <h2 className="table-title">The eight players side by side</h2>
          <PlayersTable label="SonoKeep and seven other music players for Mac" players={OTHERS}
            rows={["migration", "inbox", "edits", "browser", "looks", "flac", "cost", "portable", "platform"]} />
          <p className="article-meta">A dash means we found nothing about it on the maker’s pages. All 17 players are in the <Link href="/compare">full comparison</Link>.</p>
          <article className="prose">
            <h2>Bring your library over</h2>
            <p>
              Turn on the iTunes XML export in MusicBee, then copy that file and your music to the Mac. In SonoKeep, choose File ▸ Import Library… ▸ MusicBee… and pick the file. Enter where your music was in Windows, such as C:\Music, and where it is on the Mac now. Look at the preview, apply the import, and only then add your music folder. Your music files aren’t changed.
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
          <div className="three-grid">
            <article className="three-item">
              <h3>
                <Link href="/guides/sonokeep-vs-swinsian-doppler-colibri">
                  SonoKeep vs Swinsian 3, Doppler, and Colibri
                </Link>
              </h3>
              <p>
                Price, library, tags, DAC output and iPhone, side by side.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/compare">All 17 players compared</Link>
              </h3>
              <p>
                SonoKeep next to 16 other music players, with a page for each
                one.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/bit-perfect-mac">
                  Bit-Perfect Audio Playback on Mac
                </Link>
              </h3>
              <p>
                How CoreAudio HAL, Hog Mode, and sample-rate switching work on
                macOS.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
