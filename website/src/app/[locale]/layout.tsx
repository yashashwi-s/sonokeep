import type { ReactNode } from "react";
import { LanguageLinks } from "@/components/LanguageLinks";
import { Shell } from "@/components/Shell";
import { ThemeToggle } from "@/components/ThemeToggle";
import { APP_STORE_URL, AUTHOR_NAME, AUTHOR_URL, GITHUB_URL, LOCALES } from "@/lib/seo";
import { overviewFor } from "./overview";
import "./overview.css";

export const dynamicParams = false;
export function generateStaticParams() {
  return LOCALES.map(({ code }) => ({ locale: code }));
}

interface Props { children: ReactNode; params: Promise<{ locale: string }> }

export default async function OverviewLayout({ children, params }: Props) {
  const { locale, text } = overviewFor((await params).locale);
  const home = "/" + locale.code;

  const header = (
    <header className="site-header overview-header">
      <div className="wrap header-inner">
        <a className="brand" href={home}>
          <img className="brand-icon" width="50" height="50" src="/assets/sonokeep-icon-128.png" alt="" />
          <span>SonoKeep</span>
        </a>
        <div className="header-controls">
          <ThemeToggle label={text.dark} />
          <a className="get-app" href={APP_STORE_URL}>{text.get}</a>
        </div>
      </div>
    </header>
  );

  const footer = (
    <footer className="site-footer">
      <div className="wrap">
        <div className="footer-row">
          <div className="footer-credit">
            <img src="/assets/sonokeep-icon-128.png" width="44" height="44" alt="" loading="lazy" />
            <span>{text.builtBy} <a className="author-link" href={AUTHOR_URL}>{AUTHOR_NAME}</a></span>
          </div>
          <nav className="footer-links" aria-label={text.footer}>
            <a href="/support" hrefLang="en">{text.links.support}</a>
            <a href="/privacy" hrefLang="en">{text.links.privacy}</a>
            <a href={GITHUB_URL}>{text.links.source}</a>
          </nav>
        </div>
        <LanguageLinks current={locale.code} />
      </div>
    </footer>
  );

  return <Shell lang={locale.hreflang} skipLabel={text.skip} header={header} footer={footer}>{children}</Shell>;
}
