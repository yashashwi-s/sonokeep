"use client";

import Link from "next/link";
import { GITHUB_URL } from "@/lib/seo";
import { useThemeDarkMedia } from "@/lib/useThemeDarkMedia";

export function HeroStage() {
  const darkMedia = useThemeDarkMedia();

  return (
    <section className="hero" aria-labelledby="hero-title">
      <div className="wrap">
        <div className="hero-inner">
          <h1 id="hero-title">Your music library, back on your Mac.</h1>
          <p className="hero-lead">
            Play the music you own, as a wall of albums or a fast song list.
            Bring your playlists, ratings and play counts from the app you use
            now. No subscription, and your files stay untouched unless you say
            so.
          </p>
          <div className="hero-actions">
            <span className="status-badge">
              <span className="indicator-dot" aria-hidden="true" />
              Coming soon to the Mac App Store
            </span>
            <Link className="text-link" href="/compare">
              Compare 17 players
            </Link>
            <a
              className="star-inline-link"
              href={GITHUB_URL}
              target="_blank"
              rel="noopener noreferrer"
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
                  strokeWidth="1.35"
                  strokeLinejoin="round"
                />
              </svg>
              <span>Star on GitHub (Apache-2.0)</span>
            </a>
          </div>
          <p className="hero-meta">
            Free &middot; macOS 14 Sonoma+ Universal (Apple Silicon &amp; Intel)
            &middot;{" "}
            <span className="whitespace-nowrap">
              41 MB installed (17 MB download)
            </span>{" "}
            &middot; Zero telemetry
          </p>
        </div>
      </div>

      <div className="wrap-wide hero-stage">
        <div className="hero-shot">
          <picture>
            <source
              media={darkMedia}
              srcSet="/assets/screenshot-dark-1000.webp?v=5 1000w, /assets/screenshot-dark.webp?v=5 2000w"
              sizes="(max-width: 1240px) 100vw, 1180px"
              type="image/webp"
            />
            <source
              media={darkMedia}
              srcSet="/assets/screenshot-dark.png?v=5"
              type="image/png"
            />
            <source
              srcSet="/assets/screenshot-light-1000.webp?v=5 1000w, /assets/screenshot-light.webp?v=5 2000w"
              sizes="(max-width: 1240px) 100vw, 1180px"
              type="image/webp"
            />
            <img
              src="/assets/screenshot-light.png?v=5"
              width={2908}
              height={1814}
              alt="SonoKeep native macOS desktop window showing the Gallery album view, Now Playing, and Up Next"
              fetchPriority="high"
            />
          </picture>
        </div>
        <p className="stage-caption">
          Shown in Light or Dark to match your system. Use the toggle above to
          preview the other.
        </p>
      </div>
    </section>
  );
}
