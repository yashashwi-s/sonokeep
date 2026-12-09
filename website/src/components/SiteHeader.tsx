"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useEffect, useState } from "react";
import { GITHUB_URL } from "@/lib/seo";
import { ThemeToggle } from "./ThemeToggle";

const PRIMARY_LINKS = [
  { href: "/features", label: "Features" },
  { href: "/compare", label: "Compare" },
  { href: "/faq", label: "FAQ" },
  { href: "/support", label: "Support" },
];

const MOBILE_LINKS = [
  ...PRIMARY_LINKS,
  { href: "/privacy", label: "Privacy" },
];

export function SiteHeader() {
  const pathname = usePathname();
  const [scrolled, setScrolled] = useState(false);
  const [drawerOpen, setDrawerOpen] = useState(false);

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 10);
    onScroll();
    window.addEventListener("scroll", onScroll, { passive: true });
    return () => window.removeEventListener("scroll", onScroll);
  }, []);

  useEffect(() => {
    setDrawerOpen(false);
  }, [pathname]);

  useEffect(() => {
    if (!drawerOpen) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") setDrawerOpen(false);
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [drawerOpen]);

  return (
    <header
      className="site-header"
      data-scrolled={scrolled || drawerOpen ? "true" : "false"}
    >
      <div className="wrap header-inner">
        <Link className="brand" href="/" aria-label="SonoKeep home">
          <img
            className="brand-icon"
            src="/assets/sonokeep-icon-128.png"
            width={26}
            height={26}
            alt=""
          />
          <span>SonoKeep</span>
        </Link>

        <nav className="nav-links" aria-label="Primary">
          {PRIMARY_LINKS.map((item) => (
            <Link
              key={item.href}
              href={item.href}
              aria-current={pathname === item.href ? "page" : undefined}
            >
              {item.label}
            </Link>
          ))}
        </nav>

        <div className="header-controls">
          <a
            className="star-repo-btn"
            href={GITHUB_URL}
            target="_blank"
            rel="noopener noreferrer"
            aria-label="Star SonoKeep on GitHub"
          >
            <svg
              width="14"
              height="14"
              viewBox="0 0 16 16"
              fill="none"
              aria-hidden="true"
            >
              <path
                d="M8 1.75l1.87 3.79 4.18.61-3.02 2.95.71 4.16L8 11.3l-3.74 1.96.71-4.16-3.02-2.95 4.18-.61L8 1.75z"
                stroke="currentColor"
                strokeWidth="1.3"
                strokeLinejoin="round"
              />
            </svg>
            <span>Star</span>
          </a>
          <ThemeToggle />
          <button
            className="icon-btn menu-toggle"
            type="button"
            id="mobile-menu-toggle"
            aria-expanded={drawerOpen ? "true" : "false"}
            aria-controls="mobile-drawer"
            aria-label="Toggle navigation menu"
            onClick={() => setDrawerOpen((prev) => !prev)}
          >
            <svg
              width="16"
              height="16"
              viewBox="0 0 16 16"
              fill="none"
              aria-hidden="true"
            >
              <path
                d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"
                stroke="currentColor"
                strokeWidth="1.4"
                strokeLinecap="round"
              />
            </svg>
          </button>
        </div>
      </div>

      <nav
        className="mobile-drawer"
        id="mobile-drawer"
        aria-label="Mobile navigation"
        data-open={drawerOpen ? "true" : "false"}
      >
        <div className="mobile-drawer-inner">
          {MOBILE_LINKS.map((item) => (
            <Link
              key={item.href}
              href={item.href}
              aria-current={pathname === item.href ? "page" : undefined}
              onClick={() => setDrawerOpen(false)}
            >
              {item.label}
            </Link>
          ))}
          <a
            href={GITHUB_URL}
            target="_blank"
            rel="noopener noreferrer"
            onClick={() => setDrawerOpen(false)}
          >
            Star on GitHub
          </a>
        </div>
      </nav>
    </header>
  );
}
