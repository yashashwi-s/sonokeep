import Link from "next/link";
import { HeroStage } from "@/components/HeroStage";
import { ListeningModesShowcase } from "@/components/ListeningModesShowcase";
import { MigrationStrip } from "@/components/MigrationStrip";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { HOME_FAQS } from "@/data/faqs";
import { buildJsonLdGraph, buildPageMetadata, GITHUB_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep: Your Music Library, Back on Your Mac",
  description:
    "A free, native Mac player for music you own. Browse by albums, song lists, folders, or Classical works. 12 built-in formats, USB DAC bit-perfect output, read-only and offline by default.",
  path: "/",
});

const jsonLd = buildJsonLdGraph({
  path: "/",
  pageName: "SonoKeep: Your Music Library, Back on Your Mac",
  dateModified: "2026-12-08",
  faqs: HOME_FAQS,
  includeSoftwareMedia: true,
});

export default function HomePage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <HeroStage />
      <ListeningModesShowcase />
      <MigrationStrip />

      <section
        className="section section-surface"
        id="scale"
        aria-labelledby="scale-title"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="scale-title">
              Fast at 500,000 tracks, light on your Mac.
            </h2>
            <p>
              Measured on an Apple M2 (8 GB) Release build against a
              500,000-track catalog. 41 MB Universal app (17 MB download), 12
              built-in formats.
            </p>
          </div>

          <div className="proof-grid">
            <div className="proof-cell">
              <span className="spec-value">20.1 ms</span>
              <span className="spec-label">
                to open a 500,000-track library
              </span>
            </div>
            <div className="proof-cell">
              <span className="spec-value">0.55 ms</span>
              <span className="spec-label">median search (2.28 ms p95)</span>
            </div>
            <div className="proof-cell">
              <span className="spec-value">18.8 MiB</span>
              <span className="spec-label">memory for the full track list</span>
            </div>
          </div>

          <div className="split-grid split-grid-offset">
            <div className="split-col">
              <h3>Supported formats</h3>
              <p>
                12 built-in formats decoded in-process inside the Mac App Store
                sandbox, with zero external binaries.
              </p>
              <ul className="format-list">
                <li>
                  <strong>Formats:</strong>{" "}
                  <span className="mono">
                    FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus,
                    WavPack, APE
                  </span>
                </li>
              </ul>
            </div>

            <div className="split-col" id="availability">
              <h3>Mac App Store (free)</h3>
              <p>
                Coming free for macOS 14 Sonoma+ Universal (Apple Silicon &amp;
                Intel), 41 MB installed (17 MB download). Apache-2.0 source on{" "}
                <a href={GITHUB_URL}>GitHub</a>.
              </p>
              <p>
                Sync to DAPs, SD cards, USB drives, car drives, and Rockbox
                iPods today via{" "}
                <Link href="/features#portable-sync">Portable Sync</Link>.
                iPhone and Android companion sync coming soon.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section className="section" id="faq" aria-labelledby="faq-title">
        <div className="wrap">
          <div className="section-header">
            <h2 id="faq-title">Frequently asked questions</h2>
          </div>
          <FaqAccordion items={HOME_FAQS} />
          <div className="section-foot">
            <Link className="text-link" href="/faq">
              Read full FAQ
            </Link>
          </div>
        </div>
      </section>
    </>
  );
}
