import "./collection.css";
import { ListeningStages } from "@/components/ListeningStages";
import Link from "@/components/IntentLink";
import { HeroStage } from "@/components/HeroStage";
import { AppPreview } from "@/components/AppPreview";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { HOME_FAQS } from "@/data/faqs";
import { APP_STORE_URL, buildJsonLdGraph, buildPageMetadata, GITHUB_URL } from "@/lib/seo";

const title = "SonoKeep: Music Player for Mac, iPhone and iPad";
export const metadata = buildPageMetadata({
  title,
  description: "A free music player for the files you own. Search and tidy a huge music library offline, play FLAC and hi-res audio, and sync with the coming iPhone and iPad apps.",
  path: "/",
});
const jsonLd = buildJsonLdGraph({
  path: "/", pageName: title, dateModified: "2026-12-23",
  faqs: HOME_FAQS, includeSoftwareMedia: true,
});

export default function HomePage() {
  return (
    <>
      <JsonLd data={jsonLd} />
      <HeroStage />
      <section className="collection-tour" aria-labelledby="collection-heading">
        <div className="wrap">
          <img src="/studio/rack.webp" width="1440" height="585" alt="Record Rack showing two shelves of album spines and the selected Bill Evans record" loading="lazy" decoding="async" />
          <div>
            <h2 id="collection-heading">Recognize it<br /> <em>by the spine?</em></h2>
            <p>Pull a record off the shelf. Flip it over for the liner notes, compare two pressings or follow the drummer to another album in your collection.</p>
            <Link href="/features#record-rack">Browse the collection ↗</Link>
            <Link href="/changelog#latest">What’s new ↗</Link>
            <p className="source-note">Record Rack, Listening Room and Studio Link are in the latest source build. The Mac App Store edition is 1.0.0.</p>
          </div>
        </div>
      </section>
      <section id="mac" aria-labelledby="mac-title">
        <div className="wrap"><AppPreview device="mac" /></div>
      </section>
      <div className="portable">
        <div className="wrap device-pair">
          <section id="iphone" aria-labelledby="iphone-title"><AppPreview device="iphone" /></section>
          <section id="ipad" aria-labelledby="ipad-title"><AppPreview device="ipad" /></section>
        </div>
      </div>
      <ListeningStages />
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
          <p>SonoKeep for Mac is on the Mac App Store now.<br />iPhone and iPad are coming soon to the App Store. Explore the latest tools and mobile apps in the source build on GitHub.</p>
          <div className="closing-actions">
            <a className="btn discover" href={APP_STORE_URL}>Download on the Mac App Store</a>
            <a className="text-link" href="#listen">Try the web player</a>
            <a className="text-link" href={GITHUB_URL + "#building--testing"}>Build from source</a>
            <Link className="text-link" href="/changelog">Release notes</Link>
          </div>
          <p className="release-info">macOS 14 Sonoma+ (Apple Silicon &amp; Intel) · iOS &amp; iPadOS 17.0+ · Open source · No account or subscription</p>
        </div>
      </section>
    </>
  );
}
