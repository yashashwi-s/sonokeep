import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "Playing DSD64 and DSD128 over DoP v1.1 on Mac | SonoKeep",
  ogTitle: "Playing DSD64 and DSD128 over DoP v1.1 on Mac",
  description:
    "Technical guide to DSD64 and DSD128 playback over DoP v1.1 on macOS: .dsf vs .dff containers, 0x05/0xFA markers, 176.4/352.8 kHz PCM carriers, and EQ fallback to 64-bit float PCM.",
  ogDescription:
    "How DoP v1.1 streams 1-bit DSD64 and DSD128 from .dsf and .dff files to USB DACs on macOS using 176.4 kHz and 352.8 kHz PCM carriers.",
  twitterDescription:
    "DSF vs DFF, 0x05/0xFA DoP v1.1 markers, 176.4/352.8 kHz PCM carriers, and why EQ switches transparently to 64-bit float PCM.",
  path: "/guides/dsd-dop-mac",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/dsd-dop-mac",
  pageName: "Playing DSD64 and DSD128 over DoP v1.1 on Mac",
  dateModified: "2026-12-06",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/features#guides` },
    {
      name: "Playing DSD64 and DSD128 over DoP v1.1 on Mac",
      item: `${SITE_URL}/guides/dsd-dop-mac`,
    },
  ],
  article: {
    headline: "Playing DSD64 and DSD128 over DoP v1.1 on Mac",
    description:
      "How .dsf and .dff files stream native 1-bit DSD64 and DSD128 to USB DACs on macOS via DoP v1.1 using 0x05/0xFA markers and 176.4/352.8 kHz PCM carriers.",
    datePublished: "2026-12-06",
    dateModified: "2026-12-06",
  },
});

export default function DsdDopMacGuidePage() {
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
            <span>DSD64 &amp; DSD128 over DoP v1.1</span>
          </nav>
          <h1 id="guide-h1">
            Playing DSD64 and DSD128 over DoP v1.1 on Mac.
          </h1>
          <p className="lead">
            How <code>.dsf</code> and <code>.dff</code> files reach a USB DAC as
            unmodified 1-bit DSD on macOS, and why EQ or ReplayGain switches
            transparently to 64-bit float PCM.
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
                <strong>Direct answer:</strong> macOS CoreAudio does not expose
                a native raw 1-bit DSD stream type over standard USB Audio Class
                2.0, so Mac players send unmodified 1-bit DSD using{" "}
                <strong>DoP v1.1 (DSD over PCM)</strong>. Each 24-bit PCM frame
                carries 16 consecutive DSD bits in the lower two bytes plus
                alternating <code>0x05</code> and <code>0xFA</code> marker bytes
                in the top byte. DSD64 (2.8224 MHz) rides on a 176.4 kHz PCM
                carrier; DSD128 (5.6448 MHz) rides on a 352.8 kHz PCM carrier.
                The DAC strips the markers and decodes pure 1-bit DSD with zero
                PCM conversion.
              </p>
            </div>

            <h2>.dsf vs .dff containers</h2>
            <p>
              Both <code>.dsf</code> and <code>.dff</code> store identical 1-bit
              pulse-density modulation (PDM) audio streams, and SonoKeep decodes
              both natively with zero external binaries. The practical
              difference is metadata:
            </p>
            <ul>
              <li>
                <strong>.dsf (DSD Stream File, Sony):</strong> Stores
                channel-blocked DSD samples and includes a native ID3v2 metadata
                chunk at the end of the file. Tags for title, artist, album,
                composer, track number, and embedded cover art work cleanly
                across tools.
              </li>
              <li>
                <strong>.dff (DSDIFF, Philips):</strong> Uses an IFF chunk
                layout originally built for mastering workflows. Standard DSDIFF
                files have limited built-in metadata support, though some
                editors append non-standard ID3 chunks.
              </li>
            </ul>
            <p>
              If you archive SACD rips for long-term library management,{" "}
              <code>.dsf</code> is usually easier to tag and organize, while
              SonoKeep indexes and plays both formats natively.
            </p>

            <h2>How DoP v1.1 packing works</h2>
            <p>
              DoP v1.1 is a lossless transport wrapper, not a conversion to PCM.
              The audio stays 1-bit DSD from disk to DAC chip:
            </p>
            <ol>
              <li>
                <strong>Packet framing:</strong> Every 24-bit PCM sample slot
                holds 16 raw DSD bits in its lower 16 bits.
              </li>
              <li>
                <strong>Alternating markers:</strong> The most significant 8
                bits alternate between <code>0x05</code> on frame <em>N</em> and{" "}
                <code>0xFA</code> on frame <em>N+1</em>.
              </li>
              <li>
                <strong>DAC detection:</strong> A DoP-capable USB DAC watches
                consecutive incoming 24-bit frames. As soon as it sees the
                alternating <code>0x05</code>/<code>0xFA</code> pattern across
                multiple frames, it enters native DSD decoding mode and discards
                the marker bytes.
              </li>
            </ol>

            <div
              className="table-scroll"
              tabIndex={0}
              role="region"
              aria-label="DSD to DoP carrier mapping"
              style={{ marginBlock: "24px" }}
            >
              <table className="data-table">
                <caption>
                  DSD sample rates and corresponding DoP v1.1 24-bit PCM carrier
                  rates
                </caption>
                <thead>
                  <tr>
                    <th scope="col">DSD Format</th>
                    <th scope="col">1-Bit DSD Rate</th>
                    <th scope="col">DoP v1.1 Carrier</th>
                    <th scope="col">Marker Bytes</th>
                  </tr>
                </thead>
                <tbody>
                  <tr>
                    <th scope="row">DSD64 (SACD rate)</th>
                    <td>2.8224 MHz (64x 44.1 kHz)</td>
                    <td>176.4 kHz / 24-bit PCM</td>
                    <td>
                      <code>0x05</code> / <code>0xFA</code>
                    </td>
                  </tr>
                  <tr>
                    <th scope="row">DSD128 (Double DSD)</th>
                    <td>5.6448 MHz (128x 44.1 kHz)</td>
                    <td>352.8 kHz / 24-bit PCM</td>
                    <td>
                      <code>0x05</code> / <code>0xFA</code>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>

            <h2>Why EQ, ReplayGain, and software volume switch to 64-bit float PCM</h2>
            <p>
              DoP v1.1 relies on every single bit in the 24-bit carrier arriving
              completely untouched. If macOS software volume or an EQ filter
              multiplies a DoP frame by even 0.999, two things break
              immediately:
            </p>
            <ul>
              <li>
                The <code>0x05</code> and <code>0xFA</code> header markers
                change values, so the DAC drops out of DSD mode and plays the
                raw 1-bit bitstream as loud digital noise.
              </li>
              <li>
                Even inside the 16 payload bits, PCM arithmetic does not operate
                linearly on 1-bit delta-sigma modulation.
              </li>
            </ul>
            <p>
              To prevent bursts of static while still letting you use room or
              headphone correction, SonoKeep inspects your DSP state before
              streaming:
            </p>
            <ul>
              <li>
                <strong>
                  DSP off + DoP-capable USB DAC in Exclusive Hog Mode:
                </strong>{" "}
                SonoKeep streams bit-exact DoP v1.1 at 176.4 kHz (DSD64) or
                352.8 kHz (DSD128).
              </li>
              <li>
                <strong>
                  Parametric EQ or ReplayGain 2.0 enabled (or output lacks DoP
                  support):
                </strong>{" "}
                SonoKeep transparently decodes DSD into a 64-bit floating-point
                PCM pipeline, applies your EQ or ReplayGain cleanly with zero
                marker corruption, and outputs PCM at your DAC&apos;s supported
                rate.
              </li>
            </ul>

            <h2>Checklist for clean DoP playback</h2>
            <ol>
              <li>
                Confirm your USB DAC supports 24-bit/176.4 kHz (for DSD64) and
                24-bit/352.8 kHz (for DSD128) plus DoP v1.1 in its hardware
                manual.
              </li>
              <li>
                Enable <strong>Exclusive Hog Mode</strong> and{" "}
                <strong>Automatic sample-rate switching</strong> in
                SonoKeep&apos;s output popover.
              </li>
              <li>
                Bypass Parametric EQ and ReplayGain, and adjust listening level
                using your DAC or amplifier&apos;s hardware volume control.
              </li>
            </ol>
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
                CoreAudio HAL architecture, hardware sample-rate switching, and
                verifying your signal path.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/guides/hog-mode-explained">
                  CoreAudio Exclusive Hog Mode Explained
                </Link>
              </h3>
              <p>
                Why exclusive ownership via{" "}
                <code>kAudioDevicePropertyHogMode</code> prevents system alerts
                from breaking DoP streams.
              </p>
            </article>
            <article className="three-item">
              <h3>
                <Link href="/faq">SonoKeep FAQ</Link>
              </h3>
              <p>
                Direct answers on DSD, formats, Safe Tag Writing rollback, and
                Mac App Store availability.
              </p>
            </article>
          </div>
        </div>
      </section>
    </>
  );
}
