"use client";

import Link from "@/components/IntentLink";
import { usePathname } from "next/navigation";
import { useEffect, useState } from "react";
import { GITHUB_URL } from "@/lib/seo";
import { ThemeToggle } from "./ThemeToggle";

const PRIMARY_LINKS = [
  { href: "/#listen", label: "Listen" },
  { href: "/#mac", label: "Mac" },
  { href: "/#iphone", label: "iPhone" },
  { href: "/#ipad", label: "iPad" },
  { href: "/features", label: "Features" },
  { href: "/compare", label: "Compare" },
];

const MOBILE_LINKS = [
  ...PRIMARY_LINKS,
  { href: "/faq", label: "FAQ" },
  { href: "/support", label: "Support" },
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
        <Link className="brand" href="/" onClick={() => setDrawerOpen(false)} aria-label="SonoKeep home">
          <img className="brand-icon" width="50" height="50" src="/assets/sonokeep-icon-128.png" alt="" />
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
          <ThemeToggle />
          <Link className="get-app" href="/#availability" onClick={() => setDrawerOpen(false)}>Get SonoKeep</Link>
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
          <Link href="/#availability" onClick={() => setDrawerOpen(false)}>
            <img className="inline-block mr-2" src="/assets/sonokeep-icon-128.png" width="30" height="30" alt="" />
            Get SonoKeep
          </Link>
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
            Source on GitHub
          </a>
        </div>
      </nav>
    </header>
  );
}
