import Link from "@/components/IntentLink";
import { HeroStage } from "@/components/HeroStage";
import { AppPreview } from "@/components/AppPreview";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { HOME_FAQS } from "@/data/faqs";
import { APP_STORE_URL, buildJsonLdGraph, buildPageMetadata, GITHUB_URL } from "@/lib/seo";

const title = "SonoKeep | Music for Mac, iPhone and iPad";
export const metadata = buildPageMetadata({
  title,
  description: "A free, open-source player for the music you own across Mac (macOS 14+), iPhone, and iPad (iOS/iPadOS 17+) with direct Wi-Fi sync over the open SKS2 protocol. Play a file in your browser.",
  path: "/",
});
const jsonLd = buildJsonLdGraph({
  path: "/", pageName: title, dateModified: "2026-12-14",
  softwareVersion: "1.1.0", faqs: HOME_FAQS, includeSoftwareMedia: true,
});

export default function HomePage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <HeroStage />
      <section id="mac" aria-labelledby="mac-title">
        <div className="wrap"><AppPreview device="mac" /></div>
      </section>
      <div className="portable">
        <div className="wrap device-pair">
          <section id="iphone" aria-labelledby="iphone-title"><AppPreview device="iphone" /></section>
          <section id="ipad" aria-labelledby="ipad-title"><AppPreview device="ipad" /></section>
        </div>
      </div>
      <section className="section section-surface" id="scale" aria-labelledby="scale-title">
        <div className="wrap">
          <div className="spread">
            <h2 id="scale-title">Half a million tracks. <em>One Mac.</em></h2>
            <p>Bring over playlists, ratings and play counts from Apple Music, MusicBee, foobar2000 or Swinsian. We tested a 500,000-track catalog on an Apple M2 with 8 GB of memory.</p>
          </div>
          <div className="proof-grid">
            <div className="proof-cell"><span className="spec-value">20.1 ms</span><span className="spec-label">to open the catalog</span></div>
            <div className="proof-cell"><span className="spec-value">0.55 ms</span><span className="spec-label">median search time</span></div>
            <div className="proof-cell"><span className="spec-value">18.8 MiB</span><span className="spec-label">memory for the track list</span></div>
          </div>
          <div className="format-row">
            <div><h3>12 built-in formats on Mac</h3>
              <Link className="text-link" href="/features">Explore all features</Link>
            </div>
            <p className="format-line mono">FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE</p>
          </div>
        </div>
      </section>
      <section className="section" id="faq" aria-labelledby="faq-title">
        <div className="wrap spread">
          <div>
            <h2 id="faq-title">A few <em>questions.</em></h2>
            <Link className="text-link" href="/faq">Read the full FAQ</Link>
          </div>
          <FaqAccordion items={HOME_FAQS} />
        </div>
      </section>
      <section className="section section-surface closing-band" id="availability" aria-labelledby="closing-title">
        <div className="wrap closing-inner">
          <img className="closing-logo" src="/assets/icon-512.png" alt="" loading="lazy" width="140" height="140" />
          <h2 id="closing-title">Get SonoKeep. <em>Free.</em></h2>
          <p>SonoKeep for Mac is on the Mac App Store now.<br />The iPhone and iPad apps are coming soon. Their source and the open SKS2 sync protocol are on GitHub.</p>
          <div className="closing-actions">
            <a className="btn discover" href={APP_STORE_URL}>Download on the Mac App Store</a>
            <a className="text-link" href="#listen">Try the web player</a>
            <a className="text-link" href={GITHUB_URL + "#building--testing"}>Build from source</a>
            <Link className="text-link" href="/changelog">Release notes</Link>
          </div>
          <p className="release-info">macOS 14 Sonoma+ (Apple Silicon &amp; Intel) · iOS &amp; iPadOS 17.0+ · Open source · Optional $19.99 Studio Pass (cosmetics only, synced across devices)</p>
        </div>
      </section>
    </>
  );
}
