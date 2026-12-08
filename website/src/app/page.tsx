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
    "Play the music you own, as a wall of albums or a fast song list. Bring your playlists, ratings and play counts from the app you use now. No subscription, and your files stay untouched unless you say so.",
  path: "/",
});

const jsonLd = buildJsonLdGraph({
  path: "/",
  pageName: "SonoKeep: Your Music Library, Back on Your Mac",
  dateModified: "2026-12-08",
  softwareVersion: "1.1.0",
  faqs: HOME_FAQS,
  includeSoftwareMedia: true,
});

export default function HomePage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <HeroStage />

      <section className="section" id="story" aria-labelledby="story-home-h2">
        <div className="wrap">
          <div className="three-grid">
            <article className="three-item">
              <h2 id="story-home-h2" className="story-col-heading">
                A home for the music you already have
              </h2>
              <p>
                CDs you ripped, albums you bought, files you have kept for
                years. All in one place, on your own Mac.
              </p>
            </article>
            <article className="three-item">
              <h2 className="story-col-heading">Start in a minute</h2>
              <p>
                Tell SonoKeep where your music is. You can start playing while
                it finds the rest.
              </p>
            </article>
            <article className="three-item">
              <h2 className="story-col-heading">Bring your history with you</h2>
              <p>
                Import playlists, ratings, play counts and Date Added from Apple
                Music, MusicBee, foobar2000 and Swinsian 3. What carries over
                depends on what your old app can share.
              </p>
            </article>
          </div>
        </div>
      </section>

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
              500,000-track catalog.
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
                sandbox, with zero external binaries:
              </p>
              <p className="format-line mono">
                FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus,
                WavPack, APE
              </p>
            </div>

            <div className="split-col" id="availability">
              <h3>Price</h3>
              <p>
                Free. No subscription, no account. Every feature in 1.1 is free,
                including all 5 accents.
              </p>
              <p>
                Coming to the Mac App Store (free) for macOS 14 Sonoma+ Universal
                (Apple Silicon &amp; Intel). Apache-2.0 source on{" "}
                <a href={GITHUB_URL}>GitHub</a>.
              </p>
            </div>
          </div>

          <div className="split-grid split-grid-offset" id="whats-next">
            <div className="split-col">
              <h3>What&apos;s next</h3>
              <p>
                iPhone sync. Take your albums and playlists with you, without a
                streaming subscription. It is not in SonoKeep yet. I will give a
                date when it works.
              </p>
            </div>

            <div className="split-col">
              <h3>Portable devices today</h3>
              <p>
                Sync to DAPs, SD cards, USB drives, car drives, and Rockbox
                iPods today via{" "}
                <Link href="/features#portable-sync">Portable Sync</Link>.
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

      <section
        className="section section-surface closing-band"
        aria-labelledby="closing-title"
      >
        <div className="wrap closing-inner">
          <h2 id="closing-title">It&apos;s your music. Keep it.</h2>
          <div className="closing-actions">
            <Link className="text-link" href="/features">
              Explore all features
            </Link>
            <Link className="text-link" href="/changelog">
              Read 1.1.0 release notes
            </Link>
          </div>
        </div>
      </section>
    </>
  );
}
