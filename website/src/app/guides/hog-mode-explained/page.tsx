import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "CoreAudio Exclusive Hog Mode on macOS Explained | SonoKeep",
  ogTitle: "CoreAudio Exclusive Hog Mode on macOS Explained",
  description:
    "What CoreAudio Exclusive Hog Mode (kAudioDevicePropertyHogMode) does on macOS, why coreaudiod ownership release is crash-safe, and when to use it with a USB DAC.",
  ogDescription:
    "Understand kAudioDevicePropertyHogMode on macOS: exclusive USB DAC ownership, crash-safe coreaudiod release, and differences between USB DACs and built-in speakers.",
  twitterDescription:
    "How kAudioDevicePropertyHogMode gives a Mac music player exclusive USB DAC access with crash-safe coreaudiod release.",
  path: "/guides/hog-mode-explained",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/hog-mode-explained",
  pageName: "CoreAudio Exclusive Hog Mode on macOS Explained",
  dateModified: "2026-12-06",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/features#guides` },
    {
      name: "CoreAudio Exclusive Hog Mode Explained",
      item: `${SITE_URL}/guides/hog-mode-explained`,
    },
  ],
  article: {
    headline: "CoreAudio Exclusive Hog Mode on macOS Explained",
    description:
      "What kAudioDevicePropertyHogMode does at the CoreAudio HAL level, how macOS guarantees crash-safe release, and how USB DACs differ from built-in speakers.",
    datePublished: "2026-12-06",
    dateModified: "2026-12-06",
  },
});

export default function HogModeGuidePage() {
  return (
    <>
      <JsonLd data={jsonLd} />

      <section className="page-head" aria-labelledby="guide-h1">
        <div className="wrap">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <Link href="/">Home</Link>
            <span aria-hidden="true">/</span>
            <Link href="/features#guides">Guides</Link>
            <span aria-hidden="true">/</span>
            <span>Exclusive Hog Mode Explained</span>
          </nav>
          <h1 id="guide-h1">
            CoreAudio Exclusive Hog Mode on macOS explained.
          </h1>
          <p className="lead">
            What <code>kAudioDevicePropertyHogMode</code> actually does, why
            your DAC cannot stay stuck after a crash, and when to enable Hog
            Mode.
          </p>
          <p className="article-meta">
            Updated December 6, 2026 &middot; Applies to macOS 14.0 Sonoma or
            later (Universal: Apple Silicon &amp; Intel)
          </p>
        </div>
      </section>

      <section className="section">
        <div className="wrap">
          <article className="prose">
            <div className="answer-box">
              <p>
                <strong>Direct answer:</strong> CoreAudio Exclusive Hog Mode is
                a built-in macOS HAL property (
                <code>kAudioDevicePropertyHogMode</code>) that grants one
                process sole access to an audio hardware device. While active,
                macOS stops mixing other apps and notification sounds into your
                USB DAC, allowing uninterrupted sample-rate switching and
                bit-exact PCM or DoP DSD delivery. Ownership is tied to the
                app&apos;s process ID (PID) inside <code>coreaudiod</code>, so
                the OS releases it automatically if the player quits or crashes.
              </p>
            </div>

            <h2>
              What <code>kAudioDevicePropertyHogMode</code> does
            </h2>
            <p>
              Every CoreAudio output device exposes a property called{" "}
              <code>kAudioDevicePropertyHogMode</code> whose value is a POSIX
              process ID (<code>pid_t</code>). When no application owns the
              device exclusively, the value is <code>-1</code> and{" "}
              <code>coreaudiod</code> mixes audio from all running applications
              together.
            </p>
            <p>
              When a music player like SonoKeep acquires Hog Mode on your
              external USB DAC, it writes its own PID to{" "}
              <code>kAudioDevicePropertyHogMode</code> via{" "}
              <code>AudioObjectSetPropertyData</code>. Once accepted by the
              HAL:
            </p>
            <ul>
              <li>
                Other applications (web browsers, video calls, macOS alert
                chimes) cannot write audio frames to that DAC.
              </li>
              <li>
                The player can switch the DAC&apos;s physical stream format and
                nominal sample rate between tracks without fighting another
                app&apos;s stream configuration.
              </li>
              <li>
                Bit-sensitive payloads such as{" "}
                <Link href="/guides/dsd-dop-mac">
                  DoP v1.1 DSD64 and DSD128
                </Link>{" "}
                cannot be corrupted by an unexpected system alert chime mixed
                into the stream.
              </li>
            </ul>
            <p>
              Your Mac does not go silent for other apps if you set your
              built-in speakers or monitor as the macOS system default output
              and select your USB DAC specifically inside SonoKeep. System
              notifications continue playing through your Mac speakers while
              your DAC stays dedicated to music.
            </p>

            <h2>Why Hog Mode release is crash-safe</h2>
            <p>
              A common concern is whether an app crash can permanently lock a
              USB DAC until you reboot. On macOS, it cannot. Because{" "}
              <code>coreaudiod</code> tracks Hog Mode ownership by process ID
              and monitors the Mach port lifecycle of every connected client,
              the audio daemon immediately resets{" "}
              <code>kAudioDevicePropertyHogMode</code> back to <code>-1</code>{" "}
              the instant the owning process exits, crashes, or is force-quit.
            </p>
            <p>
              In normal use, SonoKeep also releases Hog Mode cleanly when you
              stop playback, switch output devices, or quit the app, restoring
              the DAC to shared mode right away.
            </p>

            <h2>USB DAC vs built-in speakers and wireless outputs</h2>
            <p>
              Exclusive Hog Mode behaves differently depending on the hardware
              endpoint:
            </p>
            <ul>
              <li>
                <strong>External USB / Thunderbolt DACs:</strong> The primary
                target for Hog Mode. USB Audio Class 2.0 devices accept direct
                sample-rate switching and exclusive stream ownership, giving you
                true bit-perfect playback when paired with hardware volume
                control on your DAC or amplifier.
              </li>
              <li>
                <strong>Built-in Mac speakers and headphone jack:</strong>{" "}
                Built-in speakers rely on Apple&apos;s internal crossover and
                thermal protection DSP, so Hog Mode does not bypass system
                speaker processing. For the 3.5 mm jack on recent Macs (which
                supports up to 96 kHz high-impedance output), automatic
                sample-rate switching still helps match track rates cleanly.
              </li>
              <li>
                <strong>Bluetooth headphones and AirPlay receivers:</strong>{" "}
                Wireless protocols do not support true hardware Hog Mode or
                bit-exact passthrough because the transport itself re-encodes or
                fixes the stream rate.
              </li>
            </ul>

            <h2>Troubleshooting: another app holds the USB DAC</h2>
            <p>
              If SonoKeep reports that Exclusive Hog Mode could not acquire your
              DAC, another process already holds{" "}
              <code>kAudioDevicePropertyHogMode</code> (commonly another
              audiophile player, a DAW such as Logic Pro or Ableton Live, or a
              browser tab with active WebAudio output).
            </p>
            <p>
              Quit the competing audio app, re-select your DAC in
              SonoKeep&apos;s output popover, and resume playback. If you run
              into a DAC-specific firmware quirk, check the{" "}
              <Link href="/support">Support page</Link> or export a local
              diagnostics report via <code>Help ▸ Report a Bug…</code>.
            </p>
          </article>
        </div>
      </section>

      <section
        className="section section-surface"
        aria-labelledby="related-h2"
      >
        <div className="wrap">
          <div className="section-header">
            <h2 id="related-h2">Related guides</h2>
          </div>
          <div className="three-grid">
            <article className="three-item">
              <h3>
                <Link href="/guides/bit-perfect-mac">
                  Bit-Perfect Audio Playback on Mac
                </Link>
              </h3>
              <p>
                Full walkthrough of CoreAudio HAL, automatic sample-rate
                switching, and verifying your USB DAC signal path.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/dsd-dop-mac">
                  Playing DSD64 and DSD128 over DoP v1.1
                </Link>
              </h3>
              <p>
                Why Exclusive Hog Mode is essential for keeping{" "}
                <code>0x05</code>/<code>0xFA</code> DoP markers intact.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/support">SonoKeep Support &amp; Troubleshooting</Link>
              </h3>
              <p>
                Quick fixes for USB DAC ownership, supported native formats, and
                macOS keyboard shortcuts.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
