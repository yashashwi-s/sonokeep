import Link from "@/components/IntentLink";
import { Guide, GuideTable, guideMetadata, type GuideInfo } from "@/components/Guide";

const info: GuideInfo = {
  path: "/guides/check-lossless-audio-mac",
  title: "Is Your FLAC Really Lossless? How to Check on a Mac | SonoKeep",
  heading: "Is your FLAC really lossless? How to check on a Mac",
  crumb: "Check lossless files",
  description: "An MP3 saved as FLAC looks like a lossless file but isn’t. How to spot one with a spectrogram on a Mac, what the cutoffs mean, and when not to trust them.",
  datePublished: "2026-12-23",
};
export const metadata = guideMetadata(info);

export default function CheckLosslessGuide() {
  return (
    <Guide
      info={info}
      lead="Anyone can save an MP3 as a FLAC. The file gets bigger, the sound doesn’t get better. A picture of the sound usually gives it away."
      note="Steps for SonoKeep on macOS 14 or later"
      answer={<>Look at a <strong>spectrogram</strong>, a picture of how high
        the sound reaches. MP3 encoders remove the highest frequencies, and
        saving the result as FLAC doesn’t bring them back. A flat, straight
        edge at about 16 kHz or 20 kHz through the whole song points to an old
        MP3. A song from a CD normally reaches close to 22 kHz. It’s strong
        evidence, not proof.</>}
      related={["/guides/play-flac-on-mac", "/guides/bit-perfect-mac", "/guides/copy-music-to-sd-card-usb-mac"]}
    >
      <h2>Check one song</h2>
      <ol>
        <li>Right-click the song in SonoKeep and choose <strong>Show Spectrogram</strong>, or select it and press <kbd>⇧⌘Y</kbd>.</li>
        <li>Look at the top edge of the picture. Dashed lines mark where a CD ends and where typical MP3 files stop.</li>
        <li>Read the sentence with it. It says what the file looks like and how sure that is: high, moderate or low confidence.</li>
      </ol>
      <p>You can save the picture as a PNG, for example to show it to the shop you bought the file from.</p>

      <h2>What the edge tells you</h2>
      <GuideTable
        label="Reading the top edge of a spectrogram"
        head={["What you see", "What it usually means"]}
        rows={[
          ["Fades out naturally up to about 22 kHz", "A normal CD-quality file"],
          ["Straight edge near 16 kHz", "Made from a small MP3, around 128 kbps"],
          ["Straight edge near 19.5 to 20 kHz", "Often made from a 320 kbps MP3"],
          ["A 96 kHz file with nothing above 22 kHz", "A CD-quality recording saved in a hi-res file"],
          ["A 48 kHz file that stops at 22 kHz", "Probably converted from a 44.1 kHz CD"],
        ]}
      />

      <h2>When not to trust it</h2>
      <p>
        Old tapes, mono records, spoken word and quiet solo pieces may hold
        nothing up there to begin with. A low edge is normal for them, and
        SonoKeep says so when there isn’t enough high sound to judge. It works
        the other way too: a high-bitrate AAC can reach above 20 kHz and look
        clean. A good result means nothing suspicious was found.
      </p>

      <h2>Check the whole library</h2>
      <ol>
        <li>Press <kbd>⌘K</kbd> and run <strong>Scan Library Spectral Integrity</strong>. A large library takes a while.</li>
        <li>Search for <code>integrity:suspect</code> to list every file worth a second look.</li>
      </ol>
      <p>
        The check runs on your Mac. Nothing is uploaded, and no file is changed.
      </p>

      <h2>You found one. Now what?</h2>
      <p>
        Don’t delete it yet. Look for a better copy first: rip the CD again, or
        ask the shop you bought it from. If you have the album twice, SonoKeep’s duplicate finder puts both copies next
        to each other and ranks a genuine lossless file above one that was
        blown up from something smaller. See{" "}
        <Link href="/features#feature-index">everything it can check</Link>.
      </p>
    </Guide>
  );
}
