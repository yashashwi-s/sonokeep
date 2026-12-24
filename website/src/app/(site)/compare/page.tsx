import { Fragment } from "react";
import Link from "@/components/IntentLink";
import "./compare.css";
import { AppWindow } from "@/components/AppWindow";
import { CompareMatrix } from "@/components/CompareMatrix";
import { GetSonoKeep } from "@/components/GetSonoKeep";
import { JsonLd } from "@/components/JsonLd";
import { RIVALS, comparisonPath, VENDOR_SOURCES, type RivalId } from "@/data/compare";
import { COMPARE_PAGE as words } from "@/data/comparePage";
import { AVAILABILITY_SHORT, VERSION_NOTE } from "@/data/launch";
import { MATCHUPS } from "@/data/matchups";
import { longDate, updatedOn } from "@/lib/pages";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({ title: words.title, description: words.description, path: "/compare" });

const jsonLd = buildJsonLdGraph({
  path: "/compare",
  pageName: words.title,
  links: RIVALS.map(({ id, name }) => ({ name: "SonoKeep vs " + name, path: comparisonPath(id) })),
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Compare", item: `${SITE_URL}/compare` },
  ],
});

const about = Object.fromEntries(RIVALS.map(({ id }) => [id, MATCHUPS[id].about])) as Record<RivalId, string>;

export default function ComparePage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <CompareMatrix
        about={about}
        intro={<>
          <h1 id="compare-h1">{words.heading[0]} <em>{words.heading[1]}</em></h1>
          <p className="side-lead">{words.lead}</p>
          <GetSonoKeep />
          <AppWindow view="gallery" eager sizes="(max-width: 760px) 85vw, 48vw" />
        </>}
        reasons={
          <section className="wrap reasons" aria-label="What SonoKeep does for your music">
            {words.reasons.map(([heading, text]) => <div key={heading}><h2>{heading}</h2><p>{text}</p></div>)}
          </section>
        }
      />
      <section className="wrap matchup-links" id="guides" aria-labelledby="matchup-title">
        <h2 id="matchup-title">{words.list[0]} <em>{words.list[1]}</em></h2>
        <p>{words.listText}</p>
        <div>
          {RIVALS.map(({ id, name }) => (
            <Link key={id} href={comparisonPath(id)}>
              <strong>SonoKeep vs {name}</strong>
              <span>{MATCHUPS[id].focus}</span>
            </Link>
          ))}
        </div>
      </section>
      <section className="wrap credits" aria-labelledby="sources-title">
        <h2 id="sources-title">Sources &amp; dates</h2>
        <p>Checked against each product’s own site or App Store page on <time dateTime={updatedOn("/compare")}>{longDate(updatedOn("/compare"))}</time>, except Audirvana, last read in mid-December. On December 24 we added and corrected some rows, using the makers’ pages as they appear in search results. Prices and plans can change. {VERSION_NOTE} <Link href="/changelog#latest">What each version includes</Link></p>
        <div className="source-links">
          {VENDOR_SOURCES.map(source => (
            <span key={source.href}>
              <a href={source.href}>{source.label}</a>
              {source.secondary?.map(({ label, href }) => <Fragment key={href}>{" "}<span>(<a href={href}>{label}</a>)</span></Fragment>)}
            </span>
          ))}
        </div>
      </section>
      <section className="compare-outro">
        <div className="wrap">
          <div>
            <h2>{words.closing[0]} <em>{words.closing[1]}</em></h2>
            <p>{words.closingText}</p>
            <GetSonoKeep note={AVAILABILITY_SHORT} />
          </div>
          <nav aria-label="Related reading">
            <Link href="/features#library-import">Bring your playlists and ratings</Link>
            <Link href="/features#tag-workbench">How your files stay safe</Link>
            <Link href="/guides/play-flac-on-mac">Playing FLAC on a Mac</Link>
            <Link href="/guides/musicbee-alternatives-mac">Moving from MusicBee to Mac</Link>
          </nav>
        </div>
      </section>
    </>
  );
}
