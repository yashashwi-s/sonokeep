import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title:
    "Bit-Perfect Audio Playback on Mac: CoreAudio HAL & Signal Path | SonoKeep",
  ogTitle: "Bit-Perfect Audio Playback on Mac: CoreAudio HAL & Signal Path",
  description:
    "How bit-perfect audio playback works on macOS: bypassing CoreAudio resampling, automatic hardware sample-rate switching, Exclusive Hog Mode, and verifying your USB DAC signal path.",
  ogDescription:
    "Bypass macOS mixer resampling with direct CoreAudio HAL output, automatic sample-rate switching, Exclusive Hog Mode, and clean signal-path verification.",
  twitterDescription:
    "How CoreAudio HAL, automatic sample-rate switching, and Exclusive Hog Mode deliver bit-perfect audio to a USB DAC on Mac.",
  path: "/guides/bit-perfect-mac",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/bit-perfect-mac",
  pageName: "Bit-Perfect Audio Playback on Mac: CoreAudio HAL & Signal Path",
  dateModified: "2026-12-06",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/features#guides` },
    {
      name: "Bit-Perfect Audio Playback on Mac",
      item: `${SITE_URL}/guides/bit-perfect-mac`,
    },
  ],
  article: {
    headline:
      "Bit-Perfect Audio Playback on Mac: CoreAudio HAL, Sample-Rate Switching & Signal Path",
    description:
      "How bit-perfect audio playback works on macOS using direct CoreAudio HAL output, automatic hardware sample-rate switching, Exclusive Hog Mode, and DSP bypass.",
    datePublished: "2026-12-06",
    dateModified: "2026-12-06",
  },
});

export default function BitPerfectMacGuidePage() {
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
            <span>Bit-Perfect Audio on Mac</span>
          </nav>
          <h1 id="guide-h1">
            Bit-perfect audio playback on Mac: CoreAudio HAL, sample-rate
            switching, and signal path.
          </h1>
          <p className="lead">
            Why macOS resamples audio by default, and how direct CoreAudio HAL
            output preserves every sample from FLAC, ALAC, WAV, AIFF, and DSD
            files to your USB DAC.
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
                <strong>Direct answer:</strong> Achieving bit-perfect playback
                on macOS requires three conditions at once: (1) a player that
                talks directly to CoreAudio HAL and updates the DAC&apos;s
                hardware nominal sample rate per track, (2) Exclusive Hog Mode
                so macOS does not mix system sounds or apply software volume
                scaling, and (3) zero active DSP (no software EQ, ReplayGain, or
                digital attenuation). When all three hold, PCM up to 384 kHz and
                DSD64/128 via DoP v1.1 reach your USB DAC bit-for-bit intact.
              </p>
            </div>

            <h2>Why macOS is not bit-perfect by default</h2>
            <p>
              Out of the box, macOS routes every application through the system
              audio mixer inside <code>coreaudiod</code>. That mixer runs at a
              single fixed sample rate configured in{" "}
              <strong>Audio MIDI Setup</strong> (typically 44.1 kHz or 48 kHz).
            </p>
            <p>
              When your library contains a mix of 44.1 kHz CD rips, 96 kHz
              studio masters, and 192 kHz hi-res PCM albums, standard apps using
              high-level frameworks like AVFoundation hand their decoded stream
              to the shared mixer. macOS resamples every track whose native rate
              differs from the Audio MIDI Setup setting, mixes in system alert
              chimes, and scales samples by the software volume slider.
            </p>

            <h2>How CoreAudio HAL delivers a bit-perfect signal path</h2>
            <p>
              A bit-perfect player bypasses the shared mixer path by addressing
              the output device directly through the CoreAudio Hardware
              Abstraction Layer (HAL):
            </p>
            <ol>
              <li>
                <strong>Query hardware stream formats:</strong> The player
                inspects the connected USB DAC&apos;s supported physical stream
                formats and nominal sample rates (44.1, 48, 88.2, 96, 176.4,
                192, 352.8, and 384 kHz).
              </li>
              <li>
                <strong>Acquire Exclusive Hog Mode:</strong> Setting{" "}
                <code>kAudioDevicePropertyHogMode</code> to the player&apos;s
                process ID grants sole access to the DAC so no other app or
                system alert can alter the stream. See{" "}
                <Link href="/guides/hog-mode-explained">
                  CoreAudio Exclusive Hog Mode explained
                </Link>{" "}
                for how <code>coreaudiod</code> manages and safely releases
                ownership.
              </li>
              <li>
                <strong>Switch nominal sample rate per track:</strong> Before
                audio frames start streaming, the player sets{" "}
                <code>kAudioDevicePropertyNominalSampleRate</code> to match the
                incoming track&apos;s exact rate. If the DAC supports
                integer-mode physical formats, the player writes integer PCM
                frames directly without float-to-int mixer conversion.
              </li>
              <li>
                <strong>Maintain gapless buffering across identical rates:</strong>{" "}
                When consecutive tracks on an album share the same sample rate
                and bit depth (for example a live concert or classical
                symphony), SonoKeep keeps the hardware stream locked and buffers
                cleanly so there is zero gap or relay click between movements.
              </li>
            </ol>

            <h2>When bit-perfect mode intentionally yields to DSP</h2>
            <p>
              Any mathematical operation applied to audio samples changes their
              bit values. That includes software volume reduction, ReplayGain
              loudness normalization, and parametric equalization. A player
              claiming &ldquo;bit-perfect EQ&rdquo; is contradicting basic
              arithmetic.
            </p>
            <p>In SonoKeep, the signal path is explicit and transparent:</p>
            <ul>
              <li>
                <strong>
                  DSP bypassed (EQ off, ReplayGain off, hardware volume):
                </strong>{" "}
                PCM frames up to 384 kHz and DSD64/128 DoP v1.1 frames pass
                untouched to CoreAudio HAL.
              </li>
              <li>
                <strong>
                  DSP active (10-band Parametric EQ or ReplayGain 2.0 enabled):
                </strong>{" "}
                SonoKeep processes audio in a 64-bit floating-point pipeline for
                headroom and precision before delivering clean PCM to your DAC.
                For DSD files, enabling EQ or ReplayGain transparently switches
                from DoP to 64-bit float PCM so DoP markers are never corrupted
                into white noise.
              </li>
            </ul>

            <h2>How to verify bit-perfect output on your Mac</h2>
            <p>
              You do not need to take any player&apos;s badge on faith. Verify
              your actual hardware signal path in two minutes:
            </p>
            <ol>
              <li>
                Connect an external USB DAC that displays the incoming sample
                rate (via an OLED screen or color-coded LED).
              </li>
              <li>
                In SonoKeep&apos;s output popover, select your USB DAC and
                enable <strong>Exclusive Hog Mode</strong> and{" "}
                <strong>Automatic sample-rate switching</strong>. Confirm
                Parametric EQ and ReplayGain are bypassed.
              </li>
              <li>
                Play a 44.1 kHz FLAC track and confirm the DAC displays{" "}
                <code>44.1 kHz</code>.
              </li>
              <li>
                Skip to a 96 kHz or 192 kHz track and confirm the DAC display
                switches immediately without opening Audio MIDI Setup.
              </li>
              <li>
                Play a{" "}
                <Link href="/guides/dsd-dop-mac">
                  DSD64 (.dsf or .dff) track over DoP v1.1
                </Link>
                . If the DAC displays <code>DSD 2.8 MHz</code> (or{" "}
                <code>DSD64</code>) instead of <code>PCM 176.4 kHz</code>,
                your Mac&apos;s signal path is provably bit-exact because even a
                single altered bit breaks DoP marker detection.
              </li>
            </ol>

            <h2>What about AirPlay, Bluetooth, and built-in speakers?</h2>
            <p>
              Built-in MacBook speakers apply Apple&apos;s internal speaker DSP
              and software volume control. Bluetooth codecs (AAC, SBC) always
              re-encode audio for wireless transmission, and AirPlay resamples
              to 44.1 kHz or 48 kHz depending on protocol version. True
              bit-perfect output applies specifically to wired USB, Thunderbolt,
              or S/PDIF optical/coaxial DAC connections.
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
                <Link href="/guides/hog-mode-explained">
                  CoreAudio Exclusive Hog Mode Explained
                </Link>
              </h3>
              <p>
                How <code>kAudioDevicePropertyHogMode</code> works, why{" "}
                <code>coreaudiod</code> release is crash-safe, and USB DAC vs
                built-in speakers.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/dsd-dop-mac">
                  Playing DSD64 and DSD128 over DoP v1.1
                </Link>
              </h3>
              <p>
                How <code>.dsf</code> and <code>.dff</code> files stream over
                176.4 and 352.8 kHz PCM carriers with intact <code>0x05</code>/
                <code>0xFA</code> markers.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/features">Explore SonoKeep Features</Link>
              </h3>
              <p>
                CoreAudio HAL, 12 built-in formats, Safe Tag Writing rollback
                snapshots, Classical Works, CUE sheets, and 500k-track SQLite
                WAL performance.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
