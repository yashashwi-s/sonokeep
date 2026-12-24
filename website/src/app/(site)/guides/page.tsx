import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { GUIDES } from "@/data/features";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

const title = "Guides: Play, Move and Check Your Own Music on a Mac | SonoKeep";
export const metadata = buildPageMetadata({
  title,
  description: "Short guides for people who keep their own music files: FLAC on a Mac, moving playlists and ratings, checking lossless files, SD cards, USB DACs and DSD.",
  path: "/guides",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides",
  pageName: title,
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/guides` },
  ],
  links: GUIDES.map(([path, name]) => ({ path, name })),
});

const SECTIONS = [
  { heading: "Your files", guides: GUIDES.slice(0, 4) },
  { heading: "Choosing a player", guides: GUIDES.slice(4, 6) },
  { heading: "Playing through a DAC", guides: GUIDES.slice(6) },
];

export default function GuidesPage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <section className="page-head" aria-labelledby="guides-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Guides</span>
          </nav>
          <h1 id="guides-h1">Guides for your own files.</h1>
          <p className="lead">
            How to play, move, check and carry the music you own. Most of it
            works with any player. Where a step needs SonoKeep, it says so.
          </p>
        </div>
      </section>
      <section className="section">
        <div className="wrap">
          {SECTIONS.map(({ heading, guides }) => (
            <section className="guide-group" key={heading}>
              <h2>{heading}</h2>
              <div className="three-grid">
                {guides.map(([href, name, blurb]) => (
                  <article className="three-item" key={href}>
                    <h3><Link href={href}>{name}</Link></h3>
                    <p>{blurb}</p>
                  </article>
                ))}
              </div>
            </section>
          ))}
          <p>
            Something missing? <Link className="text-link" href="/support">Ask on the Support page</Link>, or read
            the <Link className="text-link" href="/faq">FAQ</Link>.
          </p>
        </div>
      </section>
    </>
  );
}
