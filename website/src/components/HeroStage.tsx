import Link from "next/link";

export function HeroStage() {
  return (
    <section className="hero" aria-labelledby="hero-title">
      <div className="wrap">
        <div className="hero-inner">
          <h1 id="hero-title">Your music library, back on your Mac.</h1>
          <p className="hero-lead">
            Browse albums, song lists, or folders in one native Mac app. Import
            from Apple Music, MusicBee, foobar2000, or Swinsian. Your files stay
            read-only.
          </p>
          <div className="hero-actions">
            <span className="btn btn-primary" aria-disabled="true">
              Coming soon to the Mac App Store
            </span>
            <Link className="text-link" href="/compare">
              Compare 17 players
            </Link>
          </div>
          <p className="hero-meta">
            Free (Coming to the Mac App Store) &middot; macOS 14 Sonoma+
            Universal (Apple Silicon &amp; Intel) &middot;{" "}
            <span className="whitespace-nowrap">
              41 MB installed (17 MB download)
            </span>{" "}
            &middot; Zero telemetry
          </p>
        </div>
      </div>

      <div className="wrap-wide hero-stage">
        <div className="hero-shot">
          <picture className="shot-light">
            <source
              srcSet="/assets/screenshot-light-1000.webp 1000w, /assets/screenshot-light.webp 2000w"
              sizes="(max-width: 1240px) 100vw, 1180px"
              type="image/webp"
            />
            <img
              src="/assets/screenshot-light.png"
              width={2908}
              height={1814}
              alt="SonoKeep native macOS desktop window in Light appearance showing the Gallery album view, Now Playing, and Up Next"
              fetchPriority="high"
            />
          </picture>
          <picture className="shot-dark">
            <source
              srcSet="/assets/screenshot-dark-1000.webp 1000w, /assets/screenshot-dark.webp 2000w"
              sizes="(max-width: 1240px) 100vw, 1180px"
              type="image/webp"
            />
            <img
              src="/assets/screenshot-dark.png"
              width={2908}
              height={1814}
              alt="SonoKeep native macOS desktop window in Dark appearance showing the Gallery album view, Now Playing, and Up Next"
              loading="lazy"
            />
          </picture>
        </div>
        <p className="stage-caption">
          Light and dark appearances. Switch anytime in the top right.
        </p>
      </div>
    </section>
  );
}
