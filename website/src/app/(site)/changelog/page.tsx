import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import {
  buildJsonLdGraph,
  buildPageMetadata,
  GITHUB_URL,
    LAUNCH,
  say,

  SITE_URL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Changelog: Versions 1.0, 1.0.1 and 1.1",
  description:
    say(`What is in SonoKeep 1.0 on the Mac App Store, what 1.0.1 fixes, and what arrives with version 1.1 for Mac, iPhone and iPad on ${LAUNCH}.`, "What is new in SonoKeep 1.1 for Mac, iPhone and iPad, what 1.0.1 fixed, and what came with the first version."),
  path: "/changelog",
});

const jsonLd = buildJsonLdGraph({
  path: "/changelog",
  pageName: "SonoKeep Changelog: Versions 1.0, 1.0.1 and 1.1",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Changelog", item: `${SITE_URL}/changelog` },
  ],
});

export default function ChangelogPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="changelog-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Changelog</span>
          </nav>
          <h1 id="changelog-h1">SonoKeep Changelog.</h1>
          <p className="lead">
            {say(`SonoKeep 1.0 for Mac is on the App Store. Version 1.1 for Mac, iPhone and iPad is coming ${LAUNCH}.`, "SonoKeep 1.1 for Mac, iPhone and iPad is on the App Store.")} Every change is public on{" "}
            <a href={GITHUB_URL}>GitHub</a>.
          </p>
          <nav className="jump-rail" aria-label="Release versions">
            <a href="#latest">New in 1.1</a>
            <a href="#v1-1-0">1.1 in detail</a>
            <a href="#v1-0-1">Version 1.0.1</a>
            <a href="#v1-0-0">Version 1.0.0</a>
          </nav>
        </div>
      </section>

      <section className="section section-surface" id="latest" aria-labelledby="source-heading">
        <div className="wrap">
          <article className="prose">
            <h2 id="source-heading">New in 1.1 · {say("Coming ", "")}{LAUNCH}</h2>
            {say(<p>None of this is in the Mac App Store version yet. It is already in <a href={GITHUB_URL}>the source on GitHub</a>, together with the iPhone and iPad apps.</p>, null)}
            <h3>A different way to find a record</h3>
            <p>Browse your albums by spine or color in <Link href="/features#record-rack">Record Rack</Link>, and flip a sleeve to read the credits. Follow a session player from album to album. Draw a route through your music on <Link href="/features#sound-map">Sound Map</Link>, or let Harmonic Flow put the queue in an order where the keys fit together. Import your Discogs collection, group the editions of an album and pin a note to a moment in a track.</p>
            <h3>Lyrics and rehearsal</h3>
            <p>Follow the lyrics word by word. Loop a passage, give the loop a name and practice it at rising speed. Link a moment in the music to a page of the score in a PDF booklet. A TV with a browser can show what is playing.</p>
            <h3>Compare recordings at the same volume</h3>
            <p><Link href="/features#edition-compare">Edition Compare</Link> lines up two versions of a recording so you can switch between them at the same spot. Mastering Atlas plots the dynamic range of your albums by release year, Pressing Forensics tells you whether two files hold the same sound, and the Vault Integrity Ledger checks whether files are still intact. There are more meters, and Hold Bench freezes the waveform and spectrum so you can look closely. Night Contour adjusts the sound for quiet listening, next to Mastering EQ, crossfeed for headphones and an output level control.</p>
            <h3>More control on Mac</h3>
            <p>Search more precisely, put Smart Playlists inside each other, and set rules for where files are filed. Play a random album, choose the track to stop after, fade out, or listen to a file without importing it. AppleScript and tag writing can do more too. See the <Link href="/features#workflow">desktop changes</Link>.</p>
            <h3>iPhone and iPad</h3>
            <p>Pick up a paused queue, retry a failed import or keep music from your OpenSubsonic server offline. The collector views, meters and practice tools are here too, with swipe actions, widgets and Control Center. On iPad, <Link href="/features#studio-link">Studio Link</Link> controls the Mac and shows its meters. Keep a booklet open beside the music, use Apple Pencil or connect a second screen.</p>
            <h3>Sync beyond the audio files</h3>
            <p>Travel Vault works out what fits on your device before a trip. Sync also carries your notes, physical editions, saved queues, bookmarks, practice loops, hearing dose and listening history. It is encrypted and uses the new SKS3 format, alongside SKS2 for the music itself.</p>
          </article>
        </div>
      </section>
      <section className="section" id="v1-1-0" aria-labelledby="v11-h2">
        <div className="wrap">
          <article className="prose">
            <h2 id="v11-h2">Version 1.1.0 in detail</h2>
            <p>
              SonoKeep 1.1.0 brings your own music to iPhone and iPad and keeps
              it in step with your Mac over your own Wi-Fi. On the Mac it adds a
             searchable Settings window, Customisation Studio, Audio Units
              effects, a Raw Tag Inspector,
              more than one library, undo when you replace the queue, and a
              pause when headphones or a DAC are disconnected. SonoKeep is
              free on all three platforms, with no account and no subscription.
            </p>

            <h3>iPhone and iPad apps, with direct Wi-Fi sync</h3>
            <ul>
              <li>
                <strong>iPhone and iPad apps (iOS 17.0 and iPadOS 17.0 or later):</strong>{" "}
                Arrange the Home screen your way, save queues, follow synced lyrics,
                set a 10-band EQ for each output and edit tags. Search finds the
                song even with a typo. You can also send music from a browser on
                your Wi-Fi, protected by a PIN. There are Home Screen widgets, and
                the iPad has a split layout that keeps the playback controls in
                view.
              </li>
              <li>
                <strong>Direct Wi-Fi sync:</strong>{" "}
                Your Mac, iPhone and iPad sync directly, over an encrypted connection
                and without a cloud account. Send the original files or smaller AAC
                copies, and set a limit of up to 512 GB. Tags, play counts,
                playlists and the look of the app sync both ways. The protocol,
                SKS2, is open.
              </li>
            </ul>

            <h3>Mac Settings and themes</h3>
            <ul>
              <li>
                <strong>Searchable Settings window:</strong>{" "}
                Press <kbd>⌘F</kbd> in Settings to find any option. The choices for
                your audio device are clearer, and everything works from the
                keyboard.
              </li>
              <li>
                <strong>The same themes everywhere:</strong>{" "}
                Paper, Graphite Dark, Studio and Studio Mono look the same on Mac,
                iPhone and iPad, and buttons are easier to read in Light and Dark.
                On the Mac you can also choose where the Column Browser sits and
                show an A-Z index or a status bar.
              </li>
            </ul>

            <h3>Digital Mixtape, Streaming Playlist Matcher and Local Album Notes</h3>
            <ul>
              <li>
                <strong>Digital Mixtape:</strong>{" "}
                Turn a playlist into a folder you can hand to someone, with the music,
                the cover and liner notes.
              </li>
              <li>
                <strong>Streaming Playlist Matcher:</strong>{" "}
                Open a playlist exported from a streaming service (CSV, TXT, M3U or
                M3U8) and find the songs you already own. You review the matches.
              </li>
              <li>
                <strong>Local Album Notes:</strong>{" "}
                Write your own liner notes for an album on Mac, iPhone or iPad. They
                stay private, and Settings can export them as Markdown text.
              </li>
            </ul>

            <h3>First start and browsing</h3>
            <ul>
              <li>
                <strong>One-screen setup:</strong>{" "}
                Tell SonoKeep where your music is and choose how to start: a wall of
                albums or a fast song list. Next time it opens where you left off.
              </li>
              <li>
                <strong>Play while scanning:</strong>{" "}
                Play the first tracks as soon as they appear. SonoKeep goes on reading
                your folders in the background.
              </li>
              <li>
                <strong>Album Grid arrow navigation:</strong>{" "}
                Home and End jump to the first and the last album. The arrow keys move from cover to cover as before.
              </li>
            </ul>

            <h3>Unified layouts and 5 accents</h3>
            <ul>
              <li>
                <strong>Your sidebar:</strong>{" "}
                Show, hide and reorder its items, so only the views you use are there.
              </li>
              <li>
                <strong>Your song list:</strong>{" "}
                Choose Compact, Standard or Comfortable rows, the columns for each
                layout, and what sits beside the music: the queue, lyrics, artwork
                and details, or nothing.
              </li>
              <li>
                <strong>Your own layouts:</strong>{" "}
                Save a layout under a name. <kbd>⌃⌘1</kbd> to <kbd>⌃⌘4</kbd> switch
                between the 4 built-in ones.
              </li>
              <li>
                <strong>5 accents:</strong>{" "}
                System, Vermilion, Slate Blue, Forest and Graphite.
              </li>
            </ul>

            <h3>Your edits and large libraries</h3>
            <ul>
              <li>
                <strong>Read-only edit preservation:</strong>{" "}
                Tags and covers you change stay in SonoKeep, even when it scans your
                folders again, and your files stay untouched. A cover search shows
                you the matches before you pick one. If you switch on Safe Tag
                Writing, SonoKeep saves a <code>.sktagbak</code> backup before it
                writes to a file, so you can undo the edit.
              </li>
              <li>
                <strong>SQLite Album scaling:</strong>{" "}
                Albums stay quick to browse and light on memory with 50,000 or 200,000
                tracks.
              </li>
            </ul>
          </article>
        </div>
      </section>

      <section className="section section-surface" id="v1-0-1" aria-labelledby="v101-h2">
        <div className="wrap">
          <article className="prose">
            <h2 id="v101-h2">Version 1.0.1 (Mac App Store, January 1, 2027)</h2>
            <p>
              Fixes a crash that stopped SonoKeep from opening on macOS 14
              Sonoma and macOS 15 Sequoia. If you were affected, we&apos;re
              sorry. Your library, playlists and settings stay as they were.
            </p>
          </article>
        </div>
      </section>

      <section
        className="section"
        id="v1-0-0"
        aria-labelledby="v1-h2"
      >
        <div className="wrap">
          <article className="prose">
            <h2 id="v1-h2">
              Version 1.0.0 (Mac App Store, December 15, 2026)
            </h2>
            <p>
              The first release, for macOS 14.0 Sonoma or later on Apple Silicon
              and Intel Macs. It plays 12 built-in formats, sends music
              unchanged to a USB DAC, sorts new downloads, helps you spot fake
              lossless files and copies music to portable players.
            </p>

            <h3>Formats and large libraries</h3>
            <ul>
              <li>
                <strong>12 built-in formats:</strong>{" "}
                FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack
                and Monkey’s Audio (APE). Nothing else to install.
              </li>
              <li>
                <strong>Made for big collections:</strong>{" "}
                On an Apple Silicon Mac, a library of 500,000 tracks opens in{" "}
                <code>20.1 ms</code>, a broad search typically takes{" "}
                <code>0.55 ms</code> and the song list needs{" "}
                <code>18.8 MiB</code> of memory. With 200,000 tracks, the Albums,
                Artists and Radio views load in <code>0.95 s</code> and the app
                uses <code>304 MiB</code>.
              </li>
              <li>
                <strong>A small app:</strong>{" "}
                <code>12 MB</code> to download, <code>41 MB</code> installed.
              </li>
            </ul>

            <h3>Listening</h3>
            <ul>
              <li>
                <strong>Bit-perfect playback on a USB DAC:</strong>{" "}
                SonoKeep can take sole control of the DAC (Exclusive or Hog Mode) and
                sets the sample rate to match each track, up to 384 kHz.
              </li>
              <li>
                <strong>DSD64 and DSD128:</strong>{" "}
                Switch on Exclusive Mode and DSD over PCM (DoP v1.1), and a DAC that
                supports it gets the DSD signal unchanged. EQ and ReplayGain have no
                effect then. For every other output, SonoKeep converts DSD to PCM.
              </li>
              <li>
                <strong>Albums without gaps:</strong>{" "}
                Live albums and mixes play straight through. Scrub along the waveform,
                loop a passage or set a sleep timer. SonoKeep also plays and edits CUE
                sheets.
              </li>
            </ul>

            <h3>New music, fake lossless and duplicates</h3>
            <ul>
              <li>
                <strong>New Music Inbox:</strong>{" "}
                SonoKeep watches your download folder and opens Bandcamp and Qobuz{" "}
                <code>.zip</code> files. See where each album will go before anything
                moves. With Safe Tag Writing on, SonoKeep files it for you, and you can
                undo the move.
              </li>
              <li>
                <strong>Spectrogram (<kbd>⇧⌘Y</kbd>):</strong>{" "}
                A picture of the sound that helps you spot a “lossless” file made from
                an MP3, or a 48 kHz file made from 44.1.
              </li>
              <li>
                <strong>Duplicates:</strong>{" "}
                SonoKeep compares the copies and ranks a genuine lossless file above a
                fake hi-res one.
              </li>
              <li>
                <strong>Check your CD rips:</strong>{" "}
                Compare lossless rips with the AccurateRip database, if you switch it
                on, or read the <code>.log</code> files from EAC and XLD offline.
              </li>
            </ul>

            <h3>Your library, your history and music to go</h3>
            <ul>
              <li>
                <strong>Your files stay as they are:</strong>{" "}
                SonoKeep only reads your folders unless you switch on Safe Tag Writing.
                Then it saves a <code>.sktagbak</code> backup before it writes a tag,
                so you can go back.
              </li>
              <li>
                <strong>Year in Review and Insights:</strong>{" "}
                See what you played this year and save it as a picture. Charts show the
                formats, quality and size of your collection. All of it is worked out
                on your Mac.
              </li>
              <li>
                <strong>Sonic Radio:</strong>{" "}
                Plays songs that sound alike, once 10,000 tracks are analyzed on your
                Mac. Smaller libraries get a mix by genre, era, artist and rating.
              </li>
              <li>
                <strong>Bring your old library:</strong>{" "}
                Import from Apple Music, MusicBee, foobar2000 and Swinsian 3, with a
                preview first. You can import from Apple Music again later without
                losing your own covers.
              </li>
              <li>
                <strong>Portable and Folder Sync:</strong>{" "}
                Copy playlists or the whole library to a portable player, SD card, USB
                drive, car drive or Rockbox iPod. SonoKeep can make smaller AAC or ALAC
                copies, and next time it only copies what changed.
              </li>
              <li>
                <strong>Find your way:</strong>{" "}
                Press <kbd>⌘K</kbd> for any command, <kbd>⇧⌘B</kbd> for the Column
                Browser and <kbd>⌃⌘S</kbd> for the collapsible sidebar. There are 4
                layouts and 4 themes, and <kbd>⌘=</kbd> and <kbd>⌘-</kbd> change the
                text size. Filter albums by type, or see On This Day for records with
                an anniversary.
              </li>
              <li>
                <strong>Care for your collection:</strong>{" "}
                Edit many tags at once in Tag Workbench (<kbd>⇧⌘T</kbd>), look for
                problems in Library Health (<kbd>⇧⌘H</kbd>), measure Dynamic Range and
                open PDF booklets (<kbd>⌥⌘B</kbd>). Classical works get Grouping-aware
                track numbers.
              </li>
            </ul>

            <h3>Privacy</h3>
            <ul>
              <li>
                <strong>Offline by default:</strong>{" "}
                No account, no tracking, no analytics.
              </li>
              <li>
                <strong>Reporting a problem:</strong>{" "}
                <code>Help ▸ Report a Bug…</code> saves a report on your Mac. You can
                read it and decide whether to send it. Nothing is uploaded by itself.
              </li>
            </ul>
          </article>
        </div>
      </section>
    </>
  );
}
