import Link from "next/link";
import { Fragment } from "react";
import { CompareMatrix } from "@/components/CompareMatrix";
import { JsonLd } from "@/components/JsonLd";
import { PLAYER_TRADEOFFS, VENDOR_SOURCES } from "@/data/compare";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title:
    "Compare SonoKeep vs Swinsian, Vespertine, Trove, Sonora HiFi & More",
  description:
    "Honest comparison of SonoKeep against Apple Music, Swinsian 3, Vespertine, Trove, Sonora HiFi, Roon, Audirvana, Foobar2000 Mac, MusicBee, Doppler, Colibri, and more.",
  ogDescription:
    "Side-by-side comparison of 17 local Mac and Windows music players with verified facts and honest trade-offs.",
  twitterDescription:
    "Side-by-side comparison of SonoKeep, Apple Music, Swinsian 3, Vespertine, Trove, Sonora HiFi, Roon, Audirvana, Foobar2000 Mac, MusicBee, Doppler, Colibri, and more.",
  path: "/compare",
});

const jsonLd = buildJsonLdGraph({
  path: "/compare",
  pageName:
    "Compare SonoKeep vs Swinsian, Vespertine, Trove, Sonora HiFi & More",
  dateModified: "2026-12-08",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Compare", item: `${SITE_URL}/compare` },
  ],
});

export default function ComparePage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="compare-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Compare</span>
          </nav>
          <h1 id="compare-h1">
            How SonoKeep compares to other local music players.
          </h1>
          <p className="lead">
            No single player fits every setup. How SonoKeep compares with 16
            other players: Apple Music, Swinsian 3, Fidelia 2, Pine Player,
            Roon, Audirvana, Foobar2000 Mac, MusicBee, Doppler, Colibri, Melody
            Haven, Petrichor, Tonal, Vespertine, Trove, and Sonora HiFi.
          </p>
          <nav className="jump-rail" aria-label="Comparison sections">
            <a href="#matrix-h2">Feature matrix</a>
            <a href="#tradeoffs-h2">Who each player is best for</a>
            <Link href="/guides/sonokeep-vs-swinsian-doppler-colibri">
              Detailed comparisons
            </Link>
          </nav>
        </div>
      </section>

      <section className="section" aria-labelledby="matrix-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="matrix-h2">Feature matrix</h2>
            <p>
              Last verified: December 8, 2026. Filter by category, pick a 1-to-1
              matchup, or scroll horizontally to inspect all 17 players.
            </p>
          </div>
        </div>

        <CompareMatrix />

        <div className="wrap">
          <p className="table-meta">
            Vendor sources checked Dec 2026:{" "}
            {VENDOR_SOURCES.map((source, idx) => (
              <Fragment key={source.href}>
                {idx > 0 ? " \u00B7 " : ""}
                <a href={source.href}>{source.label}</a>
                {source.secondary ? (
                  <>
                    {" "}
                    (<a href={source.secondary.href}>{source.secondary.label}</a>)
                  </>
                ) : null}
              </Fragment>
            ))}
            .
          </p>
        </div>
      </section>

      <section
        className="section section-surface"
        aria-labelledby="tradeoffs-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="tradeoffs-h2">Who each player is best for</h2>
            <p>
              If your listening setup relies on one of the capabilities below,
              choose the tool built for it.
            </p>
          </div>

          <div className="three-grid">
            {PLAYER_TRADEOFFS.map((item) => (
              <article key={item.name} className="three-item">
                <h3>{item.name}</h3>
                <p>{item.summary}</p>
              </article>
            ))}
          </div>

          <div className="section-foot">
            <p className="table-meta">
              Read detailed side-by-side guides:{" "}
              <Link href="/guides/sonokeep-vs-swinsian-doppler-colibri">
                SonoKeep vs Swinsian 3, Doppler, and Colibri
              </Link>{" "}
              &middot;{" "}
              <Link href="/guides/musicbee-alternatives-mac">
                MusicBee Alternatives for Mac in 2026
              </Link>
            </p>
          </div>
        </div>
      </section>
    </>
  );
}
