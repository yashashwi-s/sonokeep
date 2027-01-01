import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "Bit-Perfect Audio on Mac: Set It Up and Check It | SonoKeep",
  ogTitle: "Bit-Perfect Audio on Mac: Set It Up and Check It",
  description:
    "macOS resamples music to one fixed rate unless the player takes over. What bit-perfect playback needs, how to turn it on, and how to check it on your DAC.",
  ogDescription:
    "Bypass macOS mixer resampling with direct CoreAudio HAL output, automatic sample-rate switching, Exclusive Hog Mode, and clean signal-path verification.",
  twitterDescription:
    "How CoreAudio HAL, automatic sample-rate switching, and Exclusive Hog Mode deliver bit-perfect audio to a USB DAC on Mac.",
  path: "/guides/bit-perfect-mac",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/bit-perfect-mac",
  pageName: "Bit-Perfect Audio on Mac: Set It Up and Check It",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/guides` },
    {
      name: "Bit-Perfect Audio Playback on Mac",
      item: `${SITE_URL}/guides/bit-perfect-mac`,
    },
  ],
  article: {
    headline: "Bit-Perfect Audio on Mac: Set It Up and Check It",
    description:
      "How bit-perfect audio playback works on macOS using direct CoreAudio HAL output, automatic hardware sample-rate switching, Exclusive Hog Mode, and DSP bypass.",
    datePublished: "2026-12-06",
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
            <Link href="/guides">Guides</Link>
            <span aria-hidden="true">/</span>
            <span>Bit-Perfect Audio on Mac</span>
          </nav>
          <h1 id="guide-h1">
            Bit-perfect audio on a Mac: set it up and check it.
          </h1>
          <p className="lead">
            Why macOS resamples audio by default, and how direct CoreAudio HAL
            output preserves every sample from FLAC, ALAC, WAV, AIFF, and DSD
            files to your USB DAC.
          </p>
          <p className="article-meta">
            Updated January 1, 2027 &middot; Applies to macOS 14.0 Sonoma or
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
                digital attenuation). When all three hold, stereo PCM up to 24 bits and 384 kHz and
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

            <h2>EQ, ReplayGain and volume change the bits</h2>
            <p>
              Any mathematical operation applied to audio samples changes their
              bit values. That includes software volume reduction, ReplayGain
              loudness normalization, and parametric equalization. A player
              claiming &ldquo;bit-perfect EQ&rdquo; is contradicting basic
              arithmetic.
            </p>
            <p>This is what SonoKeep does:</p>
            <ul>
              <li>
                <strong>
                  EQ off, ReplayGain off, volume at 100%:
                </strong>{" "}
                With Bit-Perfect Mode and Exclusive / Hog Mode on, stereo PCM up
                to 24 bits and 384 kHz reaches the DAC unchanged.
              </li>
              <li>
                <strong>
                  EQ or ReplayGain on:
                </strong>{" "}
                SonoKeep calculates the change in 64-bit floating point and sends
                the result to your DAC as PCM. It is no longer bit-perfect.
              </li>
              <li>
                <strong>DSD over DoP:</strong> EQ, ReplayGain and
                SonoKeep&apos;s volume have no effect. The DSD data goes to the
                DAC unchanged, and you set the volume on the DAC or amplifier.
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
                Turn your DAC or amplifier down and set SonoKeep&apos;s volume to
                100%. Do this first, because Exclusive Mode locks the slider.
              </li>
              <li>
                Open Settings ▸ Audio and select your USB DAC. Turn on{" "}
                <strong>Bit-Perfect Mode</strong>,{" "}
                <strong>Exclusive / Hog Mode</strong> and{" "}
                <strong>Auto Sample-Rate Switching</strong>. Set ReplayGain to{" "}
                <strong>Off</strong> on the same page (it starts on Auto). Turn off the equalizer, headphone
                profile and crossfeed.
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
                Turn on <strong>DSD over PCM (DoP v1.1)</strong> in Settings ▸
                Audio and play a{" "}
                <Link href="/guides/dsd-dop-mac">
                  DSD64 (.dsf or .dff) track over DoP v1.1
                </Link>
                . If the DAC displays <code>DSD 2.8 MHz</code> (or{" "}
                <code>DSD64</code>) instead of <code>PCM 176.4 kHz</code>,
                nothing on the way is resampling the stream, mixing into it or
                changing its volume. Any of those would destroy the DoP markers
                and the DAC would fall back to PCM.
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
                Twelve formats, tags you can put back, a view for classical music
                and everything else SonoKeep does.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
