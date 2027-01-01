import Link from "@/components/IntentLink";
import { notFound } from "next/navigation";
import { AppWindow } from "@/components/AppWindow";
import { DuelRows, TABLE_NOTE } from "@/components/CompareCells";
import { GetSonoKeep } from "@/components/GetSonoKeep";
import { JsonLd } from "@/components/JsonLd";
import { COMPARE_ROWS, RIVALS, VENDOR_SOURCES, comparisonPath } from "@/data/compare";
import { FEATURES } from "@/data/features";
import { AVAILABILITY_SHORT, VERSION_NOTE } from "@/data/launch";
import { MATCHUPS } from "@/data/matchups";
import { longDate, updatedOn } from "@/lib/pages";
import { APP_STORE_URL, AUTHOR_NAME, AUTHOR_URL, GITHUB_URL, SITE_URL, buildJsonLdGraph, buildPageMetadata } from "@/lib/seo";
import "../compare.css";
import "./decision.css";

type Props = { params: Promise<{ matchup: string }> };
export const dynamicParams = false;
export function generateStaticParams() {
  return RIVALS.map(({ id }) => ({ matchup: comparisonPath(id).split("/").pop()! }));
}

async function getComparison({ params }: Props) {
  const { matchup } = await params;
  const path = "/compare/" + matchup;
  const player = RIVALS.find(p => comparisonPath(p.id) === path);
  if (!player) notFound();
  const words = MATCHUPS[player.id];
  const title = "SonoKeep vs " + player.name + " | " + words.focus;
  const image = "/social/" + matchup + ".jpg";
  return { player, words, path, title, image };
}

export async function generateMetadata(props: Props) {
  const { words, path, title, image } = await getComparison(props);
  return buildPageMetadata({ path, title, description: words.description, type: "article", image });
}

export default async function Comparison(props: Props) {
  const { player, words, path, title, image } = await getComparison(props);
  const { id, name } = player;
  const headline = "SonoKeep vs " + name;
  const source = VENDOR_SOURCES.find(item => item.id === id)!;
  const more = RIVALS.find(item => item.id === words.related)!;
  const feature = FEATURES.flatMap(section => section.items).find(item => item.id === words.link)!;
  const rows = words.rows.map(key => COMPARE_ROWS.find(row => row.id === key)!);
  const jsonLd = buildJsonLdGraph({
    path, pageName: title,
    breadcrumbs: [
      { name: "Home", item: SITE_URL + "/" },
      { name: "Compare", item: SITE_URL + "/compare" },
      { name: headline, item: SITE_URL + path },
    ],
    article: {
      headline, description: words.description, datePublished: "2026-12-13",
      image, sources: [GITHUB_URL, source.href, ...(source.secondary ?? []).map(item => item.href)],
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
          <p className="lead">{words.lead}</p>
          <GetSonoKeep />
          <aside aria-hidden="true" className="versus" />
        </div>
      </header>

      <section className="wrap gain" aria-labelledby="gain-title">
        <h2 id="gain-title">{words.gain}</h2>
        <div className="gain-list">
          {words.gains.map(([heading, text]) => <div key={heading}><h3>{heading}</h3><p>{text}</p></div>)}
        </div>
        <AppWindow view={words.picture} sizes="(max-width: 760px) 85vw, 46vw" />
      </section>

      <section className="wrap pair-facts" aria-labelledby="facts-title">
        <h2 id="facts-title">SonoKeep and {name}, <em>side by side</em></h2>
        <table className="duel-table">
          <caption className="sr-only">{headline}: {words.focus}</caption>
          <thead><tr><th scope="col">Your question</th><th scope="col">SonoKeep</th><th scope="col">{name}</th></tr></thead>
          <DuelRows rows={rows} rival={id} />
        </table>
        <p className="compare-note">{TABLE_NOTE} Prices vary by region. <Link href={"/compare?with=" + id}>See every row</Link></p>
      </section>

      <section className="wrap asked">
        <h2>{words.question}</h2>
        <div>
          <p>{words.answer}</p>
          <p className="kind">{words.kind}</p>
        </div>
      </section>

      <section className="compare-outro">
        <div className="wrap">
          <div>
            <h2>{words.closing}</h2>
            <GetSonoKeep note={AVAILABILITY_SHORT} />
          </div>
          <nav aria-label="Related reading">
            <Link href={"/features#" + words.link}>{feature.title}</Link>
            <Link href={comparisonPath(more.id)}>SonoKeep vs {more.name}</Link>
            <Link href="/compare">Compare all 17 players</Link>
          </nav>
        </div>
      </section>
      <footer className="wrap decision-sources">
        <h2>About this comparison</h2>
        <p>By <a href={AUTHOR_URL}>{AUTHOR_NAME}</a>, developer of SonoKeep. Updated <time dateTime={updatedOn(path)}>{longDate(updatedOn(path))}</time>. {VERSION_NOTE} <Link href="/changelog#latest">What each version includes</Link></p>
        <div className="source-links">
          <a href={APP_STORE_URL}>SonoKeep on the Mac App Store</a>
          <a href={GITHUB_URL}>SonoKeep on GitHub</a>
          <a href={source.href}>{source.label}</a>
          {source.secondary?.map(({ label, href }) => <a key={href} href={href}>{label}</a>)}
        </div>
      </footer>
    </article>
  );
}
