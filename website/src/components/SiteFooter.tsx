import Link from "@/components/IntentLink";
import { LanguageLinks } from "@/components/LanguageLinks";
import { AUTHOR_NAME, AUTHOR_URL, GITHUB_URL } from "@/lib/seo";

export function SiteFooter() {
  return (
    <footer className="site-footer">
      <div className="wrap">
        <div className="footer-row">
          <div className="footer-credit">
            <Link href="/" aria-label="SonoKeep home">
              <img src="/assets/sonokeep-icon-128.png" width="44" height="44" alt="" loading="lazy" />
            </Link>
            <span>
              Built by{" "}
              <a className="author-link" href={AUTHOR_URL}>
                {AUTHOR_NAME}
              </a>
            </span>
          </div>
          <nav className="footer-links" aria-label="Footer">
            <Link href="/#iphone">iPhone</Link>
            <Link href="/#ipad">iPad</Link>
            <Link href="/#mac">Mac</Link>
            <Link href="/press-kit">Press kit</Link>
            <Link href="/features">Features</Link>
            <Link href="/compare">Compare</Link>
            <Link href="/guides">Guides</Link>
            <Link href="/faq">FAQ</Link>
            <Link href="/changelog">Changelog</Link>
            <Link href="/support">Support</Link>
            <Link href="/privacy">Privacy</Link>
            <a href={GITHUB_URL} target="_blank" rel="noopener noreferrer">
              Star on GitHub
            </a>
          </nav>
        </div>
        <p className="footer-family">
          <span>Also by Yashashwi:</span>
          <a href="https://tryarras.tech">Arras</a>
          <span aria-hidden="true">&middot;</span>
          <a href="https://brimdrop.vercel.app">Brimdrop</a>
        </p>
        <LanguageLinks />
      </div>
    </footer>
  );
}
