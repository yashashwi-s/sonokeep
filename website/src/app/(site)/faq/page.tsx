import Link from "@/components/IntentLink";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { ALL_FAQS, FAQ_SECTIONS } from "@/data/faqs";
import { buildJsonLdGraph, buildPageMetadata, say, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep FAQ: Price, Formats, iPhone, DACs and Privacy",
  description:
    "Is SonoKeep free? Which formats does it play, does it change your files, " + say("when does the iPhone app arrive", "does it run on the iPhone") + ", and what does it send over the internet? Short answers.",
  path: "/faq",
});

const jsonLd = buildJsonLdGraph({
  path: "/faq",
  pageName: "SonoKeep FAQ: Price, Formats, iPhone, DACs and Privacy",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "FAQ", item: `${SITE_URL}/faq` },
  ],
  faqs: ALL_FAQS,
});

export default function FaqPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="faq-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>FAQ</span>
          </nav>
          <h1 id="faq-h1">Frequently asked questions.</h1>
          <p className="lead">
            SonoKeep is a free Mac player for the music files you own. It works offline, needs no account and leaves your files alone unless you say otherwise. The details are below.
          </p>
          <nav className="jump-rail" aria-label="FAQ sections">
            {FAQ_SECTIONS.map((sec) => (
              <a key={sec.id} href={`#${sec.id}`}>
                {sec.heading}
              </a>
            ))}
          </nav>
        </div>
      </section>

      {FAQ_SECTIONS.map((sec, idx) => (
        <section
          key={sec.id}
          className={sec.surface ? "section section-surface" : "section"}
          aria-labelledby={sec.id}
        >
          <div className="wrap">
            <div className="section-header">
              <h2 id={sec.id}>{sec.heading}</h2>
            </div>
            <FaqAccordion items={sec.items} openFirst={idx === 0} />
          </div>
        </section>
      ))}
    </>
  );
}
