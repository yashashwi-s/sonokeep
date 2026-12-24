import Link from "@/components/IntentLink";
import "./compare.css";
import { CompareMatrix } from "@/components/CompareMatrix";
import { JsonLd } from "@/components/JsonLd";
import { DECISIONS } from "@/data/decisions";
import { RIVALS, comparisonPath, VENDOR_SOURCES } from "@/data/compare";
import { longDate, updatedOn } from "@/lib/pages";
import { buildJsonLdGraph, buildPageMetadata, LAUNCH, SITE_URL } from "@/lib/seo";

const title = "Music Players for Mac Compared: 17 Apps Side by Side | SonoKeep";
export const metadata = buildPageMetadata({
  title,
  description: "Which Mac music player fits your own files? SonoKeep next to Apple Music, Swinsian, Doppler, foobar2000, Roon and 11 more: price, FLAC, tags, phone sync, DACs.",
  path: "/compare",
});

const jsonLd = buildJsonLdGraph({
  path: "/compare",
  pageName: title,
  links: RIVALS.map(({ id, name }) => ({ name: "SonoKeep vs " + name, path: comparisonPath(id) })),
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Compare", item: `${SITE_URL}/compare` },
  ],
});

export default function ComparePage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <CompareMatrix />
      <section className="wrap matchup-links" id="guides" aria-labelledby="matchup-title">
        <h2 id="matchup-title">Which player <em>fits?</em></h2>
        <p>For a free library that plays FLAC and leaves your files alone, try SonoKeep. If you only need a playlist window, foobar2000 is free too. Swinsian is the better choice on an older Mac, and Doppler already syncs to an iPhone. Roon and Audirvana make sense with Qobuz, TIDAL or network players. If you mostly stream from Apple Music, stay with its own app, which can’t import FLAC files.</p>
        <div>
          {RIVALS.map(({ id, name }) => (
            <Link key={id} href={comparisonPath(id)}>
              <strong>SonoKeep vs {name}</strong>
              <span>{DECISIONS[id].focus}</span>
            </Link>
          ))}
        </div>
      </section>
      <section className="wrap credits" aria-labelledby="sources-title">
        <h2 id="sources-title">Sources &amp; dates</h2>
        <p>Checked against each product’s own site or App Store page on <time dateTime={updatedOn("/compare")}>{longDate(updatedOn("/compare"))}</time>, except Audirvana, last read in mid-December. Prices and plans can change. SonoKeep’s column describes version 1.0 on the Mac App Store. Anything coming {LAUNCH} says so. <Link href="/changelog#latest">See what version 1.1 adds.</Link></p>
        <div className="source-links">
          {VENDOR_SOURCES.map(source => (
            <span key={source.href}>
              <a href={source.href}>{source.label}</a>
              {source.secondary && <> (<a href={source.secondary.href}>{source.secondary.label}</a>)</>}
            </span>
          ))}
        </div>
      </section>
      <section className="compare-outro">
        <div className="wrap">
          <h2>Before you <em>switch.</em></h2>
          <nav aria-label="More comparisons">
            <Link href="/features#library-import">What comes with your library?</Link>
            <Link href="/guides/musicbee-alternatives-mac">Moving from MusicBee to Mac</Link>
            <Link href="/guides/sonokeep-vs-swinsian-doppler-colibri">Swinsian, Doppler and Colibri in detail</Link>
            <Link href="/#listen">Try the web player</Link>
          </nav>
        </div>
      </section>
    </>
  );
}
