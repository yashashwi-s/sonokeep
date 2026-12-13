import Link from "@/components/IntentLink";
import { AppPreview } from "@/components/AppPreview";
import { FeatureIndex } from "@/components/FeatureIndex";
import "./features.css";
import { JsonLd } from "@/components/JsonLd";
import { GUIDES } from "@/data/features";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Features | Mac, iPhone and iPad",
  description: "Explore SonoKeep 1.2 for Mac, iPhone, and iPad. Bring over playlists, match streaming exports, write local album notes, edit tags safely, play 12 formats on Mac, and sync over local Wi-Fi with SKS2.",
  path: "/features",
});

const jsonLd = buildJsonLdGraph({
  path: "/features",
  pageName: "SonoKeep Features | Mac, iPhone and iPad",
  dateModified: "2026-12-13",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Features", item: `${SITE_URL}/features` },
  ],
});

export default function FeaturesPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section id="modes" aria-labelledby="features-h1" className="tour-stage">
        <div className="wrap">
          <AppPreview device="mac" tour />
          <nav className="tour-links" aria-label="Feature sections">
            <a href="#feature-index">All Mac features</a>
            <a href="#mobile">iPhone &amp; iPad (iOS 17+)</a>
            <a href="#guides">In-depth guides</a>
          </nav>
        </div>
      </section>
      <FeatureIndex />
      <section id="mobile" aria-labelledby="mobile-title" className="mobile-tour">
        <div className="wrap">
          <div className="portable-shots">
            <img className="tablet" src="/previews/padLyrics.webp" alt="iPad playback with lyrics next to the cover" width="960" height="667" loading="lazy" />
            <img className="handset" src="/previews/phoneNow.webp" alt="Now Playing on iPhone" width="384" height="835" loading="lazy" />
          </div>
          <div>
            <h2 id="mobile-title">Away from <em>your Mac.</em></h2>
            <p>Native iPhone and iPad apps for iOS 17.0 and iPadOS 17.0 or later, with direct local Wi-Fi sync over the open SKS2 protocol and zero cloud accounts. Android companion is coming soon.</p>
            <Link href="/#iphone">Explore iPhone</Link>
            <p>Reorder Home shelves, bring back a saved queue, read Local Album Notes, or keep different 10-band EQ settings for headphones and the car.</p>
            <Link href="/#ipad">Explore iPad</Link>
            <p>Browse albums from the sidebar with persistent playback controls below, or open split-screen Now Playing for synced lyrics and queue editing beside the artwork.</p>
          </div>
        </div>
      </section>
      <section className="wrap guide-list" id="guides" aria-labelledby="guides-h2">
        <h2 id="guides-h2">Read <em>further.</em></h2>
        <div>{GUIDES.map(([href, title]) => <Link key={href} href={href}>{title}</Link>)}</div>
      </section>
    </>
  );
}
