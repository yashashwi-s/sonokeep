import Link from "next/link";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { ALL_FAQS, FAQ_SECTIONS } from "@/data/faqs";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep FAQ: Getting Started, Formats, USB DACs & Pricing",
  description:
    "Direct answers about SonoKeep for macOS: album and song-list browsing, switching from Apple Music or MusicBee, 12 built-in formats, USB DAC Hog Mode, Portable Sync, Safe Tag Writing, privacy, and pricing.",
  ogDescription:
    "Answers on browsing modes, library import, 12 built-in formats, CoreAudio HAL USB DACs, Safe Tag Writing, privacy, and Mac App Store availability.",
  twitterDescription:
    "Answers on browsing styles, library migration, 12 built-in formats, 500,000-track scale, CoreAudio HAL USB DACs, Safe Tag Writing, and offline privacy.",
  path: "/faq",
});

const jsonLd = buildJsonLdGraph({
  path: "/faq",
  pageName: "SonoKeep FAQ: Getting Started, Formats, USB DACs & Pricing",
  dateModified: "2026-12-08",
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
            Plain answers on browsing your music, switching from Apple Music,
            MusicBee, or Swinsian, 12 built-in formats, folder safety, USB DAC
            playback, Portable Sync, and pricing on macOS 14.0 Sonoma or later
            (Universal: Apple Silicon &amp; Intel).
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
