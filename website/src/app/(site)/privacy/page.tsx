import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import {
  AUTHOR_NAME,
  AUTHOR_URL,
  buildJsonLdGraph,
  buildPageMetadata,
  SITE_URL,
  SUPPORT_EMAIL,
  say,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Privacy Policy for Mac, iPhone and iPad",
  description:
    "What SonoKeep stores, what it sends and when. No account, no tracking, and no connection until you use a feature that needs one.",
  ogDescription:
    "What SonoKeep stores, what it sends and when, on Mac, iPhone and iPad. No account and no tracking.",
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
            SonoKeep works offline. It has no accounts and no tracking, and it
            leaves your music files alone unless you say otherwise. This policy
            covers SonoKeep for Mac, iPhone and iPad. Updated January 1, 2027.
          </p>
        </div>
      </section>

      <section className="section" aria-labelledby="privacy-guarantees-h2">
        <div className="wrap">
          <div className="section-header">
            <h2 id="privacy-guarantees-h2">What stays with you</h2>
          </div>

          <div className="feature-grid">
            <article className="feature-item">
              <h3>No telemetry, accounts, or tracking</h3>
              <p>
                SonoKeep doesn’t collect what you play, your file names, device
                identifiers, IP addresses or crash reports. Your play history
                stays on your devices unless you turn on Last.fm or ListenBrainz
                in Settings. The app contains no analytics and no third-party
                code packages.
              </p>
            </article>

            <article className="feature-item">
              <h3>Your library stays on your devices</h3>
              <p>
                Your library, search index, playlists, ratings, play counts,
                waveforms and tag backups are kept in the app&apos;s own storage
                on your Mac, iPhone or iPad. If you turn on sync, SonoKeep
                copies what you choose to your paired devices.
              </p>
            </article>

            <article className="feature-item">
              <h3>Read-only file access by default</h3>
              <p>
                SonoKeep accesses only the files and folders you choose in the system’s file picker, drop on its window or open with it. It doesn’t change them unless you turn on Safe Tag Writing.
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
                SonoKeep makes no network connection until you use a feature that
                needs one. Sonic Radio, Collection Insights, Year in Review, the
                spectrogram, the New Music Inbox and Portable Sync all work on
                your own device.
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
              Everything below is off, or stays idle, until you turn it on or use it. You don’t need any of it to play and organize your music.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Paired devices and displays</h3>
              <p>{say("All of this comes with version 1.1. ", "")}Direct Wi-Fi Sync sends music and library changes to paired devices. SKS3 can also transfer notes, bookmarks, loops, queues, hearing dose and listening history. Studio Link allows a paired iPad to control playback on Mac. A browser paired as a living-room display can see what is playing. Only share its QR code with people you trust.</p>
            </article>
            <article className="three-item">
              <h3>OpenSubsonic</h3>
              <p>{say("This comes with version 1.1. ", "")}If you connect a server, that server receives requests for the music you browse, stream or cache. Its operator controls server logs. Pinned music stays available offline until you remove it.{say("", " On a Mac you can also let Subsonic apps on your network play your library. This is off until you start it, and it needs the name and password you set.")}</p>
            </article>
            {say(null, <article className="three-item">
              <h3>Internet radio</h3>
              <p>SonoKeep connects to a radio station only when you press Play. The station can see your IP address, like any website. Its operator controls its logs.</p>
            </article>)}
            <article className="three-item">
              <h3>Last.fm and ListenBrainz</h3>
              <p>
                Sending your plays to <strong>Last.fm</strong> or{" "}
                <strong>ListenBrainz</strong> is off until you sign in and turn
                it on in Settings. The service then receives the title, artist,
                album, track details such as the length, and the time of each
                play, and also the song you are playing now. If you import your play counts from Last.fm, it receives your user name and API key.
              </p>
            </article>

            <article className="three-item">
              <h3>Tags, covers, lyrics and rip checks</h3>
              <p>
                SonoKeep looks something up online only when you ask for it.{" "}
                <strong>MusicBrainz</strong> and <strong>Discogs</strong> (tags)
                receive search words such as the title, artist, album, barcode
                or catalog number. <strong>Cover Art Archive</strong> receives
                the MusicBrainz ID of the release. If you take a cover from a Discogs result, it is downloaded from Discogs. <strong>LRCLIB</strong>{" "}
                (lyrics) receives the title, artist, album and length of the
                song. An <strong>AccurateRip</strong> check is off until you
                turn it on and sends the ID of the disc. Your audio is never
                sent. Like any website, each service can see your IP address.
                Reading EAC and XLD rip logs needs no connection.
              </p>
            </article>

            <article className="three-item">
              <h3>Finding speakers on your network</h3>
              <p>
                When you open the output picker or Settings ▸ Audio, SonoKeep looks for speakers on
                your local network with <strong>Bonjour</strong> and{" "}
                <strong>SSDP</strong>. It stops when you close them. The
                search is never sent to a server on the internet.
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
                The web player uses a temporary local URL to play the file you select. Your file stays on your device. This website has no ads, no ad trackers, no cookies and no fonts from other servers. It counts page views and measures loading speed with Vercel Web Analytics and Vercel Speed Insights, which work without cookies. The appearance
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
