import Link from "@/components/IntentLink";
import { JsonLd } from "@/components/JsonLd";
import { buildJsonLdGraph, buildPageMetadata, SITE_URL } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "How to Play DSD Files on a Mac: DSF, DFF and DoP | SonoKeep",
  ogTitle: "How to Play DSD Files on a Mac: DSF, DFF and DoP",
  description:
    "The Music app doesn’t play DSF or DFF files. What does, how DoP carries DSD64 and DSD128 to a DAC, which sample rates it needs, and why EQ has no effect.",
  ogDescription:
    "How DoP v1.1 streams 1-bit DSD64 and DSD128 from .dsf and .dff files to USB DACs on macOS using 176.4 kHz and 352.8 kHz PCM carriers.",
  twitterDescription:
    "DSF vs DFF, 0x05/0xFA DoP v1.1 markers, 176.4/352.8 kHz PCM carriers, and why EQ and volume have no effect on DoP.",
  path: "/guides/dsd-dop-mac",
  type: "article",
});

const jsonLd = buildJsonLdGraph({
  path: "/guides/dsd-dop-mac",
  pageName: "How to Play DSD Files on a Mac: DSF, DFF and DoP",
  breadcrumbs: [
    { name: "Home", item: `${SITE_URL}/` },
    { name: "Guides", item: `${SITE_URL}/guides` },
    {
      name: "How to Play DSD Files on a Mac: DSF, DFF and DoP",
      item: `${SITE_URL}/guides/dsd-dop-mac`,
    },
  ],
  article: {
    headline: "How to Play DSD Files on a Mac: DSF, DFF and DoP",
    description:
      "How .dsf and .dff files stream native 1-bit DSD64 and DSD128 to USB DACs on macOS via DoP v1.1 using 0x05/0xFA markers and 176.4/352.8 kHz PCM carriers.",
    datePublished: "2026-12-06",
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
            <Link href="/guides">Guides</Link>
            <span aria-hidden="true">/</span>
            <span>DSD64 &amp; DSD128 over DoP v1.1</span>
          </nav>
          <h1 id="guide-h1">
            How to play DSD files on a Mac.
          </h1>
          <p className="lead">
            How <code>.dsf</code> and <code>.dff</code> files reach a USB DAC as
            unmodified 1-bit DSD on macOS, and why EQ, ReplayGain and
            SonoKeep&apos;s volume have no effect on it.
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

            <h2>Why EQ, ReplayGain and volume have no effect on DoP</h2>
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
              So SonoKeep leaves the DSD data alone while DoP is playing. Your
              settings decide what the DAC gets:
            </p>
            <ul>
              <li>
                <strong>
                  DSD over PCM, Bit-Perfect Mode and Exclusive / Hog Mode on:
                </strong>{" "}
                SonoKeep sends DoP v1.1 at 176.4 kHz (DSD64) or 352.8 kHz
                (DSD128). EQ, ReplayGain and SonoKeep&apos;s volume have no
                effect, even if they are on.
              </li>
              <li>
                <strong>
                  DSD over PCM off, or a device that can&apos;t take the rate:
                </strong>{" "}
                SonoKeep converts DSD to PCM. EQ, ReplayGain and volume work as
                usual. To use EQ with a DSD album, turn DSD over PCM off.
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
                Open Settings ▸ Audio in SonoKeep, select your DAC and turn on{" "}
                <strong>Bit-Perfect Mode</strong>,{" "}
                <strong>Exclusive / Hog Mode</strong> and{" "}
                <strong>DSD over PCM (DoP v1.1)</strong>. The last one is off at
                first.
              </li>
              <li>
                Start the album again, because the switches count from the next
                start. Set the volume on your DAC or amplifier. SonoKeep&apos;s
                own volume has no effect on DoP.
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
