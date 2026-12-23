import Link from "@/components/IntentLink";
import "./compare.css";
import { CompareMatrix } from "@/components/CompareMatrix";
import { JsonLd } from "@/components/JsonLd";
import { DECISIONS } from "@/data/decisions";
import { RIVALS, comparisonPath, VENDOR_SOURCES } from "@/data/compare";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

const title = "Compare 17 Music Players for Mac and Windows | SonoKeep";
export const metadata = buildPageMetadata({
  title,
  description: "Compare SonoKeep with 16 music players. Choose by device, offline listening, library imports, tag editing, file formats and support for external audio equipment.",
  path: "/compare",
});

const jsonLd = buildJsonLdGraph({
  path: "/compare",
  pageName: title,
  links: RIVALS.map(({ id, name }) => ({ name: "SonoKeep vs " + name, path: comparisonPath(id) })),
  dateModified: "2026-12-21",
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
        <p>Based on product information reviewed December 8 to 14, 2026. Prices and plans can change. The table includes the SonoKeep 1.1 source baseline, mobile previews and selected newer source features. The Mac App Store lists 1.0.0. <Link href="/changelog#latest">See newer source features including Studio Link and SKS3.</Link></p>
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
