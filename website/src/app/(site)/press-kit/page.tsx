import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import {
  AUTHOR_NAME,
  AUTHOR_URL,
  buildJsonLdGraph,
  buildPageMetadata,
  GITHUB_URL,
    LAUNCH,
  say,

  SITE_URL,
  SUPPORT_EMAIL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Press Kit: App Icon, Screenshots & Fact Sheet",
  description:
    "Icon, screenshots, launch film, facts and ready-made descriptions of SonoKeep, the free music player for your own files on Mac, iPhone and iPad. Press contact included.",
  path: "/press-kit",
});

const jsonLd = buildJsonLdGraph({
  path: "/press-kit",
  pageName: "SonoKeep Press Kit: App Icon, Screenshots & Fact Sheet",
  includeSoftwareMedia: true,
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Press Kit", item: `${SITE_URL}/press-kit` },
  ],
});

export default function PressKitPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="press-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Press Kit</span>
          </nav>
          <h1 id="press-h1">SonoKeep Press Kit.</h1>
          <p className="lead">
            The app icon, launch film and screenshots to download, the facts about SonoKeep, and who to ask.
          </p>
        </div>
      </section>

      <section className="section section-surface" aria-labelledby="media-heading">
        <div className="wrap spread">
          <div>
            <h2 id="media-heading"><em>Yours.</em></h2>
            <p>A 46.5-second silent tour of SonoKeep on Mac, iPhone and iPad. Made with Mac screenshots, simulator captures and animated app renders. The album transfer illustrates Wi-Fi sync.</p>
            <p>The film shows version 1.1{say(`, coming ${LAUNCH}`, "")}. <Link href="/changelog#latest">Read what’s new</Link>.</p>
            <div className="cta-row">
              <a href="/film/yours.mp4" download className="btn btn-secondary">Download film</a>
              <a href="/film/yours-portrait.mp4" download className="btn btn-secondary">Vertical film</a>
              <a href="/film/yours-teaser.mp4" download className="btn btn-secondary">15-second teaser</a>
              <a href="/film/yours-wide.webp" download className="btn btn-secondary">Cover</a>
              <a href="/screens/phoneNow.webp" download className="btn btn-secondary">iPhone image</a>
              <a href="/screens/padAlbum.webp" download className="btn btn-secondary">iPad image</a>
            </div>
          </div>
          <video aria-label="Yours" controls playsInline preload="none" poster="/film/yours-wide.webp" width="1440" height="810">
            <source src="/film/yours-1024.mp4" media="(max-width: 760px)" type="video/mp4" />
            <source src="/film/yours.mp4" type="video/mp4" />
            <track kind="captions" src="/film/yours.vtt" srcLang="en" label="English"/>
          </video>
        </div>
      </section>

      <section className="section" id="assets" aria-labelledby="assets-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="assets-h2">Brand assets and screenshots</h2>
            <p>
              You may use these images in articles, reviews and app directories. Please don’t alter them.
            </p>
          </div>

          <div className="feature-grid">
            <article className="feature-item">
              <h3>App Icon (1024 x 1024 PNG)</h3>
              <p>
                The Mac app icon on a transparent background.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/sonokeep-icon.png"
                >
                  Download Icon PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Social Card (1200 x 630 PNG)</h3>
              <p>
                A wide image for link previews and posts, with the SonoKeep logo and all three devices.
              </p>
              <div className="cta-row">
                <a className="btn btn-secondary" href="/assets/og-image.png">
                  Download Social Card PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Mac screenshot, dark (2908 x 1814 PNG)</h3>
              <p>
                Albums in the Gallery view, the song that is playing and what comes next, in Dark appearance.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/screenshot-dark.png?v=5"
                >
                  Download Dark PNG
                </a>
              </div>
            </article>

            <article className="feature-item">
              <h3>Mac screenshot, light (2908 x 1814 PNG)</h3>
              <p>
                Albums in the Gallery view, the song that is playing and what comes next, in Light appearance.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-secondary"
                  href="/assets/screenshot-light.png?v=5"
                >
                  Download Light PNG
                </a>
              </div>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="fact-sheet"
        aria-labelledby="facts-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="facts-h2">Fact sheet</h2>
            <p>
              {say(`These facts describe version 1.1, coming ${LAUNCH} for Mac, iPhone and iPad. The Mac App Store has version 1.0 today.`, "These facts describe version 1.1 for Mac, iPhone and iPad.")}
            </p>
          </div>

          <div
            className="table-scroll"
            tabIndex={0}
            role="region"
            aria-label="SonoKeep verified fact sheet"
          >
            <table className="data-table">
              <caption>
                Facts about SonoKeep 1.1.0
              </caption>
              <thead>
                <tr>
                  <th scope="col">Item</th>
                  <th scope="col">Detail</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <th scope="row">Product Name &amp; Version</th>
                  <td>SonoKeep 1.1.0</td>
                </tr>
                <tr>
                  <th scope="row">Headline</th>
                  <td>Your music. Yours to keep.</td>
                </tr>
                <tr>
                  <th scope="row">Developer</th>
                  <td>
                    <a className="author-link" href={AUTHOR_URL}>
                      {AUTHOR_NAME}
                    </a>
                  </td>
                </tr>
                <tr>
                  <th scope="row">Category</th>
                  <td>
                    Music player and library for Mac, iPhone and iPad
                  </td>
                </tr>
                <tr>
                  <th scope="row">Platforms</th>
                  <td>
                    macOS 14.0 Sonoma or later (Universal: Apple Silicon &amp;
                    Intel); iPhone &amp; iPad on iOS 17.0 / iPadOS 17.0 or
                    later
                  </td>
                </tr>
                <tr>
                  <th scope="row">Pricing &amp; Distribution</th>
                  <td>
                    Free on Mac, iPhone, and iPad with no account or
                    subscription. {say(`Mac App Store now, iPhone and iPad App Store from ${LAUNCH}.`, "On the App Store for all three.")}
                  </td>
                </tr>
                <tr>
                  <th scope="row">iPhone, iPad &amp; Wi-Fi Sync</th>
                  <td>
                    Apps for iPhone and iPad that sync directly with the Mac over an encrypted local Wi-Fi connection, using the open <code>SKS2</code> protocol. Original files or smaller AAC copies, with a limit of up to 512 GB if you set one. Play counts and edits go both ways.
                  </td>
                </tr>
                <tr>
                  <th scope="row">New on the Mac in 1.1</th>
                  <td>
                    Digital Mixtape turns a playlist into a folder with cover and liner notes. Streaming Playlist Matcher finds the songs you own from an exported playlist (CSV, TXT, M3U, M3U8). Local Album Notes holds your own liner notes, also on iPhone and iPad. Settings can be searched (<code>⌘F</code>).
                  </td>
                </tr>
                <tr>
                  <th scope="row">Source License</th>
                  <td>
                    Open source under Apache-2.0 (
                    <a href={GITHUB_URL}>github.com/yashashwi-s/sonokeep</a>)
                  </td>
                </tr>
                <tr>
                  <th scope="row">Size &amp; Build</th>
                  <td>
                    41 MB installed (12 MB download) in version 1.0. Written in Swift for Apple Silicon and Intel Macs, without third-party code packages.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Layouts</th>
                  <td>
                    Choose what the sidebar shows, how tall the rows are, which columns you see and what sits beside the music: queue, lyrics, artwork or nothing. Save your own layouts, or switch between the 4 built-in ones with <code>⌃⌘1</code> to <code>⌃⌘4</code>.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Sound on the Mac</th>
                  <td>
                    Bit-perfect playback to a USB DAC in Exclusive Mode, with the sample rate set to match each track (up to 384 kHz). DSD64 and DSD128 over DoP, with Exclusive Mode and DSD over PCM switched on; EQ and ReplayGain have no effect then. Parametric EQ, headphone profiles and ReplayGain for everything else.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Audio Formats on the Mac</th>
                  <td>
                    12 built-in formats: FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack and APE. Nothing else to install.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Speed with 500,000 Tracks (Apple M2, 8 GB)</th>
                  <td>
                    The library opens in 20.1 ms and a broad search typically takes 0.55 ms. The song list needs 18.8 MiB of memory. Measured on the library itself, without the app window.
                  </td>
                </tr>
                <tr>
                  <th scope="row">Your Files &amp; Privacy</th>
                  <td>
                    SonoKeep only reads your files unless you choose otherwise. {say("Edited tags stay in SonoKeep. If you switch on Safe Tag Writing, which new covers need, it saves", "Edited tags and covers stay in SonoKeep. If you switch on Safe Tag Writing, it saves")} a backup before it writes to a file, so you can undo the edit. Works offline, no account, no tracking.
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </section>

      <section
        className="section"
        id="boilerplate"
        aria-labelledby="boiler-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="boiler-h2">Boilerplate descriptions</h2>
            <p>
              Text you can use as it is in articles, newsletters and app directories.
            </p>
          </div>

          <div className="split-grid">
            <div className="split-col">
              <h3>Short description</h3>
              <div className="quote-box">
                {say(`SonoKeep is a free, open-source Mac player for the music you own. The iPhone and iPad apps, coming ${LAUNCH}, sync directly over Wi-Fi without a cloud account.`, "SonoKeep is a free, open-source player for the music you own, on Mac, iPhone and iPad. The three sync directly over Wi-Fi without a cloud account.")}
              </div>
            </div>

            <div className="split-col">
              <h3>Long description</h3>
              <div className="quote-box">
                SonoKeep is a free, open-source (Apache-2.0) music player for
                people who own their music. On a Mac with macOS 14.0 Sonoma or
                later it turns folders of ripped CDs, downloads and old MP3s
                into one library, and brings playlists, ratings and play counts
                along from Apple Music, MusicBee, foobar2000 or Swinsian. It
                plays 12 built-in formats, works offline without an account, and
                doesn’t write to a file unless you ask it to. For listeners with
                a USB DAC there is bit-perfect output, DSD and a parametric EQ.
                Version 1.1{say(`, coming ${LAUNCH},`, "")} adds apps for iPhone and iPad that
                sync over your own Wi-Fi, plus Record Rack, which shows your
                albums by their spines.
              </div>
            </div>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="press-contact"
        aria-labelledby="contact-h2"
      >
        <div className="wrap">
          <div className="split-grid">
            <div className="split-col">
              <h2 id="contact-h2">Press and review inquiries</h2>
              <p>
                For interviews, technical questions, review builds or other screenshots, email{" "}
                <a href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</a>.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-primary"
                  href={`mailto:${SUPPORT_EMAIL}`}
                >
                  Email support
                </a>
              </div>
            </div>

            <div className="split-col">
              <h2>Source code &amp; release notes</h2>
              <p>
                Read the full source code (Apache-2.0) on{" "}
                <a href={GITHUB_URL}>GitHub</a>, read the{" "}
                <Link href="/changelog">1.1.0 Changelog</Link>, or see our{" "}
                <Link href="/privacy">Privacy Policy</Link>.
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
