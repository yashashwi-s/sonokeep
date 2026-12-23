import Link from "@/components/IntentLink";
import { notFound } from "next/navigation";
import { JsonLd } from "@/components/JsonLd";
import { COMPARE_ROWS, RIVALS, MATCHUPS, VENDOR_SOURCES, comparisonPath } from "@/data/compare";
import { DECISIONS } from "@/data/decisions";
import { FEATURES } from "@/data/features";
import { APP_STORE_URL, AUTHOR_NAME, AUTHOR_URL, GITHUB_URL, SITE_URL, buildJsonLdGraph, buildPageMetadata } from "@/lib/seo";
import "../compare.css";
import "./decision.css";

type Props = { params: Promise<{ matchup: string }> };
export const dynamicParams = false;
export function generateStaticParams() {
  return RIVALS.map(({ id }) => ({ matchup: comparisonPath(id).split("/").pop()! }));
}

const updated = "2026-12-21";

async function getComparison({ params }: Props) {
  const { matchup } = await params;
  const path = "/compare/" + matchup;
  const player = RIVALS.find(p => comparisonPath(p.id) === path);
  if (!player) notFound();
  const decision = DECISIONS[player.id];
  const title = "SonoKeep vs " + player.name + " | " + decision.focus;
  const image = "/social/" + matchup + ".jpg";
  return { player, decision, path, title, image };
}

export async function generateMetadata(props: Props) {
  const { decision, path, title, image } = await getComparison(props);
  return buildPageMetadata({ path, title, description: decision.answer, type: "article", image });
}

export default async function Comparison(props: Props) {
  const { player, decision, path, title, image } = await getComparison(props);
  const { id, name } = player;
  const headline = "SonoKeep vs " + name;
  const choice = MATCHUPS[id];
  const source = VENDOR_SOURCES.find(item => item.id === id)!;
  const more = RIVALS.find(item => item.id === decision.related)!;
  const feature = FEATURES.flatMap(section => section.items).find(item => item.id === decision.link)!;
  const jsonLd = buildJsonLdGraph({
    path, pageName: title, dateModified: updated,
    breadcrumbs: [
      { name: "Home", item: SITE_URL + "/" },
      { name: "Compare", item: SITE_URL + "/compare" },
      { name: headline, item: SITE_URL + path },
    ],
    article: {
      headline, description: decision.answer, datePublished: "2026-12-13", dateModified: updated,
      image, sources: [GITHUB_URL, source.href, ...(source.secondary ? [source.secondary.href] : [])],
    },
  });
  return (
    <article className="decision">
      <JsonLd data={jsonLd} />
      <header className="decision-lead">
        <div className="wrap">
          <nav aria-label="Breadcrumb">
            <Link href="/">Home</Link> / <Link href="/compare">Compare</Link> / <span>{name}</span>
          </nav>
          <h1>SonoKeep <em>vs <br />{name}</em></h1>
          <p>{decision.answer}</p>
          <aside aria-hidden="true" className="versus" />
        </div>
      </header>

      <div className="wrap listening-choice">
        <div><h2>Choose SonoKeep if</h2><p>{choice.here}</p></div>
        <div><h2>Choose {name} if</h2><p>{choice.there}</p></div>
      </div>
      <section className="wrap decision-test">
        <div>
          <h2>{decision.question}</h2>
          <p>{decision.explanation}</p>
        </div>
        <aside><h3>Try it with your music</h3><p>{decision.test}</p></aside>
      </section>
      <section className="wrap pair-facts">
        <h2>{decision.focus}</h2>
        <table className="duel-table">
          <caption className="sr-only">{headline} for {decision.focus.toLowerCase()}</caption>
          <thead><tr><th scope="col">Feature</th><th scope="col">SonoKeep</th><th scope="col">{name}</th></tr></thead>
          <tbody>
            {decision.features.map(key => {
              const row = COMPARE_ROWS.find(item => item.id === key)!;
              return (
                <tr key={key}>
                  <th scope="row"><details className="explain"><summary>{row.question}<span aria-hidden="true">?</span></summary><p>{row.explanation}</p></details></th>
                  <td>{row.values.sonokeep}</td><td>{row.values[id]}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
        <p className="compare-note">Select a question for an explanation. “Not documented” means the sources didn’t confirm a feature. Prices vary by region.</p>
      </section>
      <footer className="wrap decision-sources">
        <h2>About this comparison</h2>
        <p>By <a href={AUTHOR_URL}>{AUTHOR_NAME}</a>, developer of SonoKeep. Updated <time dateTime={updated}>December 21, 2026</time>.</p>
        <p>Based on the published documentation below. SonoKeep for Mac is free on the Mac App Store. The table includes mobile previews and features from the latest source build. <Link href="/changelog#latest">Check the latest features and store availability.</Link></p>
        <div className="source-links">
          <a href={APP_STORE_URL}>SonoKeep on the Mac App Store</a>
          <a href={GITHUB_URL}>SonoKeep on GitHub</a>
          <a href={source.href}>{source.label}</a>
          {source.secondary && <a href={source.secondary.href}>{source.secondary.label}</a>}
        </div>
      </footer>
      <section className="compare-outro">
        <div className="wrap">
          <h2>Take a <em>closer look.</em></h2>
          <nav aria-label="Related reading">
            <Link href={"/features#" + decision.link}>{feature.title}</Link>
            <Link href={comparisonPath(more.id)}>SonoKeep vs {more.name}</Link>
            <Link href="/compare">Compare all 17 players</Link>
            <Link href="/#listen">Try the web player</Link>
          </nav>
        </div>
      </section>
    </article>
  );
}
