import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import {
  AUTHOR_NAME,
  AUTHOR_URL,
  buildJsonLdGraph,
  buildPageMetadata,
  SITE_URL,
  SUPPORT_EMAIL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Privacy Policy for Mac, iPhone and iPad",
  description:
    "SonoKeep privacy policy: local SQLite library, zero telemetry, zero accounts, zero third-party SDKs, offline by default with transparent opt-in connected features.",
  ogDescription:
    "Offline by default on Mac, iPhone and iPad. Zero telemetry, zero accounts, zero idle network sockets, and transparent opt-in lookups, local-network discovery, and scrobbling.",
  twitterDescription:
    "Offline-by-default privacy policy for SonoKeep on Mac, iPhone and iPad.",
  path: "/privacy",
});

const jsonLd = buildJsonLdGraph({
  path: "/privacy",
  pageName: "SonoKeep Privacy Policy for Mac, iPhone and iPad",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Privacy", item: `${SITE_URL}/privacy` },
  ],
});

export default function PrivacyPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="privacy-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Privacy</span>
          </nav>
          <h1 id="privacy-h1">Your library stays local.</h1>
          <p className="lead">
            Updated December 24, 2026. This policy covers SonoKeep for Mac, iPhone and iPad. SonoKeep is offline by default, collects
            no telemetry, ships with zero third-party packages, opens zero idle
            network sockets, and leaves audio files read-only by default.
          </p>
        </div>
      </section>

      <section className="section" aria-labelledby="privacy-guarantees-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="privacy-guarantees-h2">Core privacy guarantees</h2>
          </div>

          <div className="feature-grid">
            <article className="feature-item">
              <h3>No telemetry, accounts, or tracking</h3>
              <p>
                SonoKeep does not collect usage metrics, filenames, device
                identifiers, IP addresses, or crash dumps. Play history stays on your devices unless you explicitly opt into
                Last.fm or ListenBrainz scrobbling in Settings. The Mac App
                Store build compiles with zero third-party SwiftPM packages,
                zero analytics SDKs, and zero external binaries (no FFmpeg,{" "}
                <span className="mono">fpcalc</span>, or Discord IPC).
              </p>
            </article>

            <article className="feature-item">
              <h3>Local SQLite storage only</h3>
              <p>
                Your catalog metadata, FTS5 search index, playlists, ratings,
                play counts, waveform caches, and{" "}
                <span className="mono">.sktagbak</span> rollback snapshots live
                inside the app&apos;s own storage on your Mac, iPhone or iPad. Enabling sync copies selected library data to paired devices.
              </p>
            </article>

            <article className="feature-item">
              <h3>Read-only file access by default</h3>
              <p>
                SonoKeep accesses only folders you explicitly grant through
                the system&apos;s own file picker. Files remain read-only unless
                you explicitly opt into Safe Tag Writing.
              </p>
            </article>

            <article className="feature-item" id="iphone-ipad">
              <h3>What iPhone and iPad ask for</h3>
              <p>
                <strong>Local network:</strong> to sync with your Mac, control
                it, connect to a music server you add, and receive files from a
                browser on the same Wi-Fi. The browser page needs a PIN shown on
                your device. <strong>Music library:</strong> only if you choose
                to import songs you own from the Music app.{" "}
                <strong>Photos:</strong> only to save a picture you share.
                SonoKeep never asks for your location, contacts, camera or
                microphone.
              </p>
            </article>

            <article className="feature-item">
              <h3>Offline by default</h3>
              <p>
                SonoKeep opens zero idle network sockets and never phones home
                in the background. Sonic Radio, Collection Insights, Year in
                Review, spectrogram analysis, the New Music Inbox, and Portable
                Sync all compute locally on your device. Network activity depends on the services, local displays and sync options you enable.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="optional-connected"
        aria-labelledby="connected-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="connected-h2">Optional connected features</h2>
            <p>
              Every network feature below is off by default or triggered only
              when you open or invoke it directly. None are required to manage
              or play your local library.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Paired devices and displays</h3>
              <p>Direct Wi-Fi Sync sends music and library changes to paired devices. From version 1.1, SKS3 can also transfer notes, bookmarks, loops, queues, hearing dose and listening history. Studio Link allows a paired iPad to control playback on Mac. A browser paired as a living-room display can see what is playing. Only share its QR code with people you trust.</p>
            </article>
            <article className="three-item">
              <h3>OpenSubsonic</h3>
              <p>If you connect a server, that server receives requests for the music you browse, stream or cache. Its operator controls server logs. Pinned music stays available offline until you remove it.</p>
            </article>
            <article className="three-item">
              <h3>Last.fm and ListenBrainz</h3>
              <p>
                Optional play-history scrobbling to <strong>Last.fm</strong> or{" "}
                <strong>ListenBrainz</strong> is disabled by default. Track
                titles, artists, albums, and timestamps are sent only if you
                explicitly sign in and enable scrobbling in Settings.
              </p>
            </article>

            <article className="three-item">
              <h3>
                MusicBrainz, Discogs, Cover Art Archive, LRCLIB, and AccurateRip
              </h3>
              <p>
                Online lookups to <strong>MusicBrainz</strong> and{" "}
                <strong>Discogs</strong> (release metadata),{" "}
                <strong>Cover Art Archive</strong> (album artwork),{" "}
                <strong>LRCLIB</strong> (synced and plain lyrics), and opt-in{" "}
                <strong>AccurateRip</strong> rip verification run only when you
                explicitly turn them on or trigger a lookup. Local EAC and XLD{" "}
                <span className="mono">.log</span> parsing runs completely
                offline.
              </p>
            </article>

            <article className="three-item">
              <h3>Local-network Bonjour/SSDP renderer discovery</h3>
              <p>
                Discovery of local-network audio renderers over{" "}
                <strong>Bonjour</strong> and <strong>SSDP</strong> stays idle
                until you open the output picker. Discovery traffic remains on
                your local network and is never sent to external servers.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section className="section" aria-labelledby="website-privacy-h2">
        <div className="wrap">
          <div className="split-grid">
            <div className="split-col">
              <h2 id="website-privacy-h2">Website privacy (sonokeep.com)</h2>
              <p>
                The web player uses a temporary local URL to play the file you select. Your file stays on your device. This static website loads zero third-party ad trackers, zero
                external fonts, and zero cookies. It uses first-party,
                cookieless Vercel Web Analytics and Vercel Speed Insights to
                measure aggregate page views and Core Web Vitals. The appearance
                toggle stores only <code>dark</code> or <code>light</code> in
                browser <code>localStorage</code>.
              </p>
            </div>

            <div className="split-col">
              <h2>Privacy contact</h2>
              <p>
                SonoKeep is built and maintained by{" "}
                <a className="author-link" href={AUTHOR_URL}>
                  {AUTHOR_NAME}
                </a>
                . For privacy or security questions, email{" "}
                <a href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</a>, or
                check the <Link href="/support">Support page</Link>.
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
