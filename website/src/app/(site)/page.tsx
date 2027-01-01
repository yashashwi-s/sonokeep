import { AVAILABILITY } from "@/data/launch";
import "./collection.css";
import { PictureTour } from "@/components/PictureTour";
import Link from "@/components/IntentLink";
import { HeroStage } from "@/components/HeroStage";
import { AppPreview } from "@/components/AppPreview";
import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { HOME_FAQS } from "@/data/faqs";
import { APP_STORE_URL, buildJsonLdGraph, buildPageMetadata, GITHUB_URL, homeAlternates, LAUNCH, say } from "@/lib/seo";

const title = "SonoKeep: Music Player for Mac, iPhone and iPad";
export const metadata = buildPageMetadata({
  title,
  description: `A free music player for the files you own. Play FLAC, MP3 and hi-res audio and tidy a huge library offline on your Mac${say(`. iPhone and iPad arrive ${LAUNCH}`, ", iPhone and iPad")}.`,
  path: "/",
  languages: homeAlternates(),
});
const jsonLd = buildJsonLdGraph({
  path: "/", pageName: title,
  faqs: HOME_FAQS, includeSoftwareMedia: true,
});

const TOOLS = [
  ["map", "Sound Map", "Similar songs sit close together. Draw a line across the map and play it as a playlist."],
  ["compare", "Edition Compare", "Switch between the original and the remaster at the same loudness, and see what changed."],
  ["lines", "Session Lines", "Follow a drummer, a producer or a label from one album to the next."],
  ["rehearsal", "Rehearsal", "Loop a hard passage, slow it down and speed it up again one pass at a time."],
] as const;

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
            <p className="source-note">{say(`Record Rack and Studio Link are coming ${LAUNCH} in version 1.1. The Mac App Store has 1.0 today.`, "Record Rack and Studio Link are new in version 1.1.")}</p>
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
      <PictureTour id="tools" title={<>Take a<br /> <em>closer listen.</em></>} intro={`Four tools for the music you already own.${say(` Coming ${LAUNCH}.`, "")}`}
        label="Listening tools" views={TOOLS} link={["/features#collecting", "Explore the tools"]} />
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
              <Link className="text-link" href="/guides/play-flac-on-mac">Playing FLAC on a Mac</Link>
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
            <br />
            <Link className="text-link" href="/guides">Guides for your own files</Link>
          </div>
          <FaqAccordion items={HOME_FAQS} />
        </div>
      </section>
      <section className="section section-surface closing-band" id="availability" aria-labelledby="closing-title">
        <div className="wrap closing-inner">
          <img className="closing-logo" src="/assets/icon-512.png" alt="" loading="lazy" width="140" height="140" />
          <h2 id="closing-title">Get SonoKeep. <em>Free.</em></h2>
          <p>SonoKeep for Mac is on the Mac App Store now.<br />{say(`iPhone and iPad are coming ${LAUNCH}.`, "The iPhone and iPad apps are on the App Store.")} The source for both is on GitHub.</p>
          <div className="closing-actions">
            <a className="btn discover" href={APP_STORE_URL}>Download on the Mac App Store</a>
            <a className="text-link" href="#listen">Try the web player</a>
            <a className="text-link" href={GITHUB_URL + "#building--testing"}>Build from source</a>
            <Link className="text-link" href="/changelog">Release notes</Link>
          </div>
          <p className="release-info">{AVAILABILITY} Runs on Apple silicon and Intel Macs. Open source.</p>
        </div>
      </section>
    </>
  );
}
