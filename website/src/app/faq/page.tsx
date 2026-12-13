import Link from "@/components/IntentLink";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { ALL_FAQS, FAQ_SECTIONS } from "@/data/faqs";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep FAQ | Mac, iPhone, iPad and the web player",
  description:
    "Answers on SonoKeep 1.2 for Mac, iPhone, and iPad (iOS/iPadOS 17.0+), SKS2 Direct Wi-Fi Sync, browser playback, 12 built-in formats, USB DAC Hog Mode, Digital Mixtape, Safe Tag Writing, privacy, and pricing.",
  ogDescription:
    "Answers on browsing modes, library import, 12 built-in formats, CoreAudio HAL USB DACs, Safe Tag Writing, privacy, and Mac App Store availability.",
  twitterDescription:
    "Answers on browsing styles, library migration, 12 built-in formats, 500,000-track scale, CoreAudio HAL USB DACs, Safe Tag Writing, and offline privacy.",
  path: "/faq",
});

const jsonLd = buildJsonLdGraph({
  path: "/faq",
  pageName: "SonoKeep FAQ | Mac, iPhone, iPad and the web player",
  dateModified: "2026-12-12",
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
            Find out how to play a local file, sync directly with iPhone and iPad over SKS2 Wi-Fi, and move your library to SonoKeep on Mac.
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
