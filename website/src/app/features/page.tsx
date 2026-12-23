import Link from "@/components/IntentLink";
import { AppPreview } from "@/components/AppPreview";
import { FeatureIndex } from "@/components/FeatureIndex";
import "./features.css";
import { JsonLd } from "@/components/JsonLd";
import { GUIDES } from "@/data/features";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Features | Mac, iPhone and iPad",
  description: "Explore SonoKeep for Mac, iPhone and iPad. Browse Record Rack, draw playlists, compare masterings and control your Mac from an iPad with Studio Link.",
  path: "/features",
});

const jsonLd = buildJsonLdGraph({
  path: "/features",
  pageName: "SonoKeep Features | Mac, iPhone and iPad",
  dateModified: "2026-12-21",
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
            <a href="#feature-index">Feature index</a>
            <a href="#mobile">iPhone &amp; iPad (iOS 17+)</a>
            <a href="#guides">In-depth guides</a>
          </nav>
        </div>
      </section>
      <div className="wrap build-note">
        <p>The Mac App Store has version 1.0.0. This tour also covers the latest open-source build, including the upcoming iPhone and iPad apps.</p>
        <Link href="/changelog#latest">See what’s new ↗</Link>
      </div>
      <FeatureIndex />
      <section id="mobile" aria-labelledby="mobile-title" className="mobile-tour">
        <div className="wrap">
          <div className="portable-shots">
            <img className="tablet" src="/previews/padLyrics.webp" alt="iPad playback with lyrics next to the cover" width="960" height="667" loading="lazy" />
            <img className="handset" src="/previews/phoneNow.webp" alt="Now Playing on iPhone" width="384" height="835" loading="lazy" />
          </div>
          <div>
            <h2 id="mobile-title">Away from <em>your Mac.</em></h2>
            <p>Choose what fits with Travel Vault, then sync music, playlists and notes over local Wi-Fi. No cloud account needed.</p>
            <Link href="/#iphone">Explore iPhone</Link>
            <p>Pin an album for offline listening, set the EQ for your headphones and find it again in CarPlay.</p>
            <Link href="/#ipad">Explore iPad</Link>
            <p>Keep the score open while you practice, use Studio Link to control the Mac or send Now Playing to a 4K display.</p>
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
