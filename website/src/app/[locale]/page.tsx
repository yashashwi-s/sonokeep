import { FaqAccordion } from "@/components/FaqAccordion";
import { JsonLd } from "@/components/JsonLd";
import { APP_STORE_URL, buildJsonLdGraph, buildPageMetadata, homeAlternates } from "@/lib/seo";
import { overviewFor } from "./overview";

interface Props { params: Promise<{ locale: string }> }

export async function generateMetadata({ params }: Props) {
  const { locale, text } = overviewFor((await params).locale);
  return buildPageMetadata({
    title: text.title,
    description: text.description,
    path: "/" + locale.code,
    languages: homeAlternates(),
    ogLocale: locale.og,
  });
}

function Heading({ text: [plain, accent] }: { text: [string, string] }) {
  // Japanese and Chinese have no spaces between words.
  return <>{plain}{/[\u3040-\u30ff\u4e00-\u9fff、，]$/.test(plain) ? <wbr /> : " "}<em>{accent}</em></>;
}

export default async function OverviewPage({ params }: Props) {
  const { locale, text } = overviewFor((await params).locale);
  const { features, mobile, faq, closing, links } = text;
  const jsonLd = buildJsonLdGraph({
    path: "/" + locale.code,
    pageName: text.title,
    faqs: faq.items,
    inLanguage: locale.hreflang,
  });

  return (
    <div className="overview">
      <JsonLd data={jsonLd} />
      <section className="hero" aria-labelledby="hero-title">
        <div className="wrap hero-layout">
          <div className="intro">
            <h1 id="hero-title">{text.heading[0]}<br /><em>{text.heading[1]}<span>.</span></em></h1>
            <p>{text.lead}</p>
            <div className="hero-actions">
              <a className="btn listen-button" href={APP_STORE_URL}>{text.download}</a>
            </div>
            <p className="language-note">{text.languageNote}</p>
          </div>
          <div className="desktop">
            <img className="on-dark" src="/assets/screenshot-dark-1000.webp" srcSet="/previews/mac-dark.webp 640w, /assets/screenshot-dark-1000.webp 1000w, /assets/screenshot-dark.webp 2000w"
              sizes="(max-width: 850px) 90vw, 54vw" width="2908" height="1814" alt={text.screenshot} fetchPriority="high" />
            <img className="on-light" src="/assets/screenshot-light-1000.webp" srcSet="/previews/mac-light.webp 640w, /assets/screenshot-light-1000.webp 1000w, /assets/screenshot-light.webp 2000w"
              sizes="(max-width: 850px) 90vw, 54vw" width="2908" height="1814" alt={text.screenshot} loading="lazy" />
          </div>
        </div>
      </section>

      <section className="section" aria-labelledby="features-title">
        <div className="wrap">
          <div className="spread">
            <h2 id="features-title"><Heading text={features.heading} /></h2>
            <p>{features.intro}</p>
          </div>
          <div className="three-grid">
            {features.items.map(([name, description]) => (
              <article className="three-item" key={name}><h3>{name}</h3><p>{description}</p></article>
            ))}
          </div>
          <div className="format-row">
            <h3>{text.formats}</h3>
            <p className="format-line mono">FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE</p>
          </div>
        </div>
      </section>

      <section className="section section-surface" aria-labelledby="mobile-title">
        <div className="wrap overview-mobile">
          <div className="portable-shots">
            <img className="tablet" src="/previews/padLyrics.webp" alt={mobile.ipad} width="960" height="667" loading="lazy" />
            <img className="handset" src="/previews/phoneNow.webp" alt={mobile.iphone} width="384" height="835" loading="lazy" />
          </div>
          <div className="spread">
            <h2 id="mobile-title"><Heading text={mobile.heading} /></h2>
            <p>{mobile.text}</p>
          </div>
        </div>
      </section>

      <section className="section" aria-labelledby="faq-title">
        <div className="wrap spread">
          <h2 id="faq-title"><Heading text={faq.heading} /></h2>
          <FaqAccordion items={faq.items} openFirst />
        </div>
      </section>

      <section className="section section-surface closing-band" aria-labelledby="closing-title">
        <div className="wrap closing-inner">
          <img className="closing-logo" src="/assets/icon-512.png" alt="" loading="lazy" width="140" height="140" />
          <h2 id="closing-title"><Heading text={closing.heading} /></h2>
          <p>{closing.text}</p>
          <div className="closing-actions">
            <a className="btn discover" href={APP_STORE_URL}>{text.download}</a>
          </div>
          <p>{text.english}</p>
          <div className="closing-actions">
            <a className="text-link" href="/features" hrefLang="en">{links.features}</a>
            <a className="text-link" href="/compare" hrefLang="en">{links.compare}</a>
            <a className="text-link" href="/guides" hrefLang="en">{links.guides}</a>
            <a className="text-link" href="/faq" hrefLang="en">{links.faq}</a>
          </div>
          <p className="release-info">{closing.requirements}</p>
        </div>
      </section>
    </div>
  );
}
