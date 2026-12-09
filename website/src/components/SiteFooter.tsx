import Link from "next/link";
import { AUTHOR_NAME, AUTHOR_URL, GITHUB_URL } from "@/lib/seo";

export function SiteFooter() {
  return (
    <footer className="site-footer">
      <div className="wrap">
        <div className="footer-row">
          <span>
            Built by{" "}
            <a className="author-link" href={AUTHOR_URL}>
              {AUTHOR_NAME}
            </a>
          </span>
          <nav className="footer-links" aria-label="Footer">
            <Link href="/features">Features</Link>
            <Link href="/compare">Compare</Link>
            <Link href="/guides/bit-perfect-mac">Guides</Link>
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
      </div>
    </footer>
  );
}
