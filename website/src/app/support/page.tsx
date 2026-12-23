import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { KEYBOARD_SHORTCUTS } from "@/data/guides";
import {
  AUTHOR_NAME,
  AUTHOR_URL,
  buildJsonLdGraph,
  buildPageMetadata,
  GITHUB_URL,
  SITE_URL,
  SUPPORT_EMAIL,
} from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "SonoKeep Support: Troubleshooting, Shortcuts & Bug Reports",
  description:
    "Official SonoKeep support hub: USB DAC troubleshooting, Exclusive Hog Mode & DoP v1.1 tips, verified macOS keyboard shortcuts, and bug reporting.",
  ogDescription:
    "Troubleshoot USB DAC Exclusive Hog Mode, DSD DoP playback, and external drives, view keyboard shortcuts, or report an issue directly to the developer.",
  twitterDescription:
    "USB DAC troubleshooting, macOS keyboard shortcuts, and direct bug reporting for SonoKeep.",
  path: "/support",
});

const jsonLd = buildJsonLdGraph({
  path: "/support",
  pageName: "SonoKeep Support: Troubleshooting, Shortcuts & Bug Reports",
  dateModified: "2026-12-21",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Support", item: `${SITE_URL}/support` },
  ],
});

export default function SupportPage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="support-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <span>Support</span>
          </nav>
          <h1 id="support-h1">
            Troubleshooting, shortcuts, and bug reports.
          </h1>
          <p className="lead">
            Find help with the web player, iPhone and iPad Wi-Fi sync (iOS 17.0+), USB DAC playback, macOS keyboard shortcuts, and library backups.
          </p>
        </div>
      </section>

      <section className="section" aria-labelledby="getting-started">
        <div className="wrap split-grid">
          <div className="split-col">
            <h2 id="getting-started">Playing a file here</h2>
            <p>Open the <Link href="/#listen">web player</Link>, choose Play your own file and pick one track. Try an MP3 if your browser can’t decode it. Use either track arrow to return to the samples.</p>
          </div>
          <div className="split-col">
            <h2>iPhone, iPad and direct Wi-Fi sync</h2>
            <p>The <Link href="/#iphone">iPhone</Link> and <Link href="/#ipad">iPad</Link> apps run on iOS 17.0 / iPadOS 17.0 or later and pair directly with Mac over local Wi-Fi using the open <code>SKS2</code> protocol (with up to 512 GB custom limits). Portable Sync on Mac also handles SD cards, USB drives, and DAPs.</p>
            <p>For the source builds, allow Local Network access on both devices and put them on the same Wi-Fi network. Open Devices on Mac, choose Pair iPhone or iPad and enter the pairing code. A guest network may block communication between devices.</p>
            <p>If audio arrives without bookmarks or notes, check that both builds support <Link href="/features#direct-sync">SKS3</Link>. Use <Link href="/features#studio-link">Studio Link</Link> for iPad control of the Mac. The TV browser display is read-only.</p>
          </div>
        </div>
      </section>
      <section
        className="section"
        id="shortcuts"
        aria-labelledby="shortcuts-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="shortcuts-h2">Common keyboard shortcuts</h2>
            <p>
              Frequently used macOS commands. View the full catalog inside
              SonoKeep under <code>Help ▸ Keyboard Shortcuts</code> (
              <kbd>⌘/</kbd>).
            </p>
          </div>

          <div className="shortcut-grid">
            {KEYBOARD_SHORTCUTS.map((item) => (
              <div key={item.action} className="shortcut-row">
                <span>{item.action}</span>
                {item.keys.length > 1 ? (
                  <span className="kbd-group">
                    {item.keys.map((k) => (
                      <kbd key={k}>{k}</kbd>
                    ))}
                  </span>
                ) : (
                  <kbd>{item.keys[0]}</kbd>
                )}
              </div>
            ))}
          </div>
        </div>
      </section>

      <section
        className="section section-surface"
        id="troubleshooting"
        aria-labelledby="trouble-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="trouble-h2">Common troubleshooting</h2>
            <p>
              Quick fixes for USB DAC ownership, DSD DoP playback, supported
              native formats, and external drives.
            </p>
          </div>

          <div className="three-grid">
            <article className="three-item">
              <h3>Another app holds the USB DAC</h3>
              <p>
                If Exclusive Hog Mode cannot acquire your DAC, quit other DAWs,
                browsers, or players using that device, then re-select the DAC
                in SonoKeep&apos;s output popover.
              </p>
            </article>
            <article className="three-item">
              <h3>DSD plays as PCM instead of DoP</h3>
              <p>
                Confirm Exclusive Hog Mode and hardware sample-rate switching
                are enabled, bypass EQ and ReplayGain, and verify your USB DAC
                supports DoP v1.1.
              </p>
            </article>
            <article className="three-item">
              <h3>Supported formats (12)</h3>
              <p>
                The Mac App Store edition decodes 12 built-in formats inside the
                sandbox with zero external binaries: FLAC, ALAC, MP3, AAC, WAV,
                AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE. It does not
                bundle or run FFmpeg, <span className="mono">fpcalc</span>, or
                Discord IPC.
              </p>
            </article>
            <article className="three-item">
              <h3>Portable and Folder Sync</h3>
              <p>
                Sync to portable players (DAPs), SD cards, USB drives, car
                drives, and Rockbox iPods with FAT32-safe filenames, AAC 256/320
                or 16/44.1 ALAC transcoding, relative{" "}
                <span className="mono">.m3u8</span> playlists, and
                manifest-tracked incremental updates (
                <span className="mono">.sonokeep-sync-manifest.json</span>)
                that never touch unrelated drive files.
              </p>
            </article>
            <article className="three-item">
              <h3>Disconnected external drives</h3>
              <p>
                SonoKeep keeps your database records intact when an external SSD
                or NAS disconnects. Remount the volume and run Library Health if
                the mount path changed.
              </p>
            </article>
            <article className="three-item">
              <h3>Read-only edits &amp; Safe Tag Writing undo</h3>
              <p>
                SonoKeep reads your folders in read-only mode by default, and
                edited tags and covers stay in SonoKeep through rescans and file
                changes. If you choose to write tags with Safe Tag Writing, it
                saves a <span className="mono">.sktagbak</span> backup first so
                you can undo the edit from Tag Workbench.
              </p>
            </article>
            <article className="three-item">
              <h3>Back up your SQLite catalog</h3>
              <p>
                Use <code>File &rarr; Create Database Backup Now</code> before
                major disk migrations or macOS upgrades to save a clean copy of
                playlists, ratings, and metadata.
              </p>
            </article>
          </div>
        </div>
      </section>

      <section className="section" id="bug-report" aria-labelledby="bug-h2">
        <div className="wrap">
          <div className="split-grid">
            <div className="split-col">
              <h2 id="bug-h2">What to include in a bug report</h2>
              <p>
                Because SonoKeep has zero crash telemetry, a clear report is the
                fastest way to get hardware-specific fixes shipped. Inside
                SonoKeep, use <code>Help ▸ Report a Bug…</code> to export a
                local-only diagnostics bundle to disk (never uploaded
                automatically) and attach it to your report.
              </p>
              <ul className="plain-list">
                <li>
                  macOS version (macOS 14.0 Sonoma or later) and Mac chip (Apple
                  Silicon M1, M2, M3, M4, or Intel Universal)
                </li>
                <li>
                  Exact USB DAC model and whether Exclusive Hog Mode was enabled
                </li>
                <li>
                  Audio format, sample rate, and bit depth (for example FLAC
                  96kHz/24-bit or DSD64)
                </li>
                <li>Steps to reproduce and what happened</li>
              </ul>
            </div>

            <div className="split-col">
              <h2>Contact the developer</h2>
              <p>
                Email <a href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</a> or
                reach out directly to{" "}
                <a className="author-link" href={AUTHOR_URL}>
                  {AUTHOR_NAME}
                </a>{" "}
                for USB DAC compatibility notes, tag parser edge cases, or bug
                reports.
              </p>
              <div className="cta-row">
                <a
                  className="btn btn-primary"
                  href={`mailto:${SUPPORT_EMAIL}`}
                >
                  Email support
                </a>
              </div>
              <p>
                You can also open an issue on <a href={GITHUB_URL}>GitHub</a>.
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
