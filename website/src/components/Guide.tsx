import type { ReactNode } from "react";
import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { GUIDES } from "@/data/features";
import { longDate, updatedOn } from "@/lib/pages";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

type GuidePath = typeof GUIDES[number][0];

export interface GuideInfo {
  path: GuidePath;
  title: string;
  heading: string;
  crumb: string;
  description: string;
  datePublished: string;
}

export function guideMetadata({ path, title, heading, description }: GuideInfo) {
  return buildPageMetadata({ path, title, ogTitle: heading, description, type: "article" });
}

interface GuideProps {
  info: GuideInfo;
  lead: string;
  note: string;
  answer: ReactNode;
  related: GuidePath[];
  children: ReactNode;
}

export function Guide({ info, lead, note, answer, related, children }: GuideProps) {
  const { path, heading, crumb, description, datePublished } = info;
  const jsonLd = buildJsonLdGraph({
    path,
    pageName: heading,
    breadcrumbs: [
      { name: "Home", item: `${SITE_URL}/` },
      { name: "Guides", item: `${SITE_URL}/guides` },
      { name: crumb, item: SITE_URL + path },
    ],
    article: { headline: heading, description, datePublished },
  });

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
            <span>{crumb}</span>
          </nav>
          <h1 id="guide-h1">{heading}.</h1>
          <p className="lead">{lead}</p>
          <p className="article-meta">Updated {longDate(updatedOn(path))} &middot; {note}</p>
        </div>
      </section>

      <section className="section">
        <div className="wrap">
          <article className="prose">
            <div className="answer-box"><p><strong>Short answer:</strong> {answer}</p></div>
            {children}
          </article>
        </div>
      </section>

      <section className="section section-surface" aria-labelledby="related-h2">
        <div className="wrap">
          <div className="section-header"><h2 id="related-h2">Related guides</h2></div>
          <div className="three-grid">
            {GUIDES.filter(([href]) => related.includes(href)).map(([href, title, blurb]) => (
              <article className="three-item" key={href}>
                <h3><Link href={href}>{title}</Link></h3>
                <p>{blurb}</p>
              </article>
            ))}
          </div>
        </div>
      </section>
    </>
  );
}

// A small table inside a guide: the first cell of every row is its label.
export function GuideTable({ label, head, rows }: { label: string; head: string[]; rows: ReactNode[][] }) {
  return (
    <div className="table-scroll" tabIndex={0} role="region" aria-label={`${label}, scrolls horizontally`}>
      <table className="data-table">
        <caption>{label}</caption>
        <thead><tr>{head.map(cell => <th scope="col" key={cell}>{cell}</th>)}</tr></thead>
        <tbody>
          {rows.map(([first, ...cells], row) => (
            <tr key={row}>
              <th scope="row">{first}</th>
              {cells.map((cell, column) => <td key={column}>{cell}</td>)}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
