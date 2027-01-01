import Link from "@/components/IntentLink";
import { Guide, GuideTable, guideMetadata, type GuideInfo } from "@/components/Guide";
import { APP_STORE_URL, LAUNCH, say, sayFixed } from "@/lib/seo";

const info: GuideInfo = {
  path: "/guides/play-flac-on-mac",
  title: "How to Play FLAC Files on a Mac Without Converting | SonoKeep",
  heading: "How to play FLAC files on a Mac",
  crumb: "Play FLAC on a Mac",
  description: "Apple’s Music app won’t add FLAC files, but your Mac can play them. Listen in the Finder, use a player that reads FLAC, or convert to Apple Lossless.",
  datePublished: "2026-12-23",
};
export const metadata = guideMetadata(info);

export default function PlayFlacGuide() {
  return (
    <Guide
      info={info}
      lead="The Music app turns FLAC files away. Your Mac doesn’t. Here is how to hear one file now, and how to keep a whole collection."
      note="Steps for macOS 14 or later"
      answer={<>For one file, select it in the Finder and press Space. For a
        collection, use a music player that reads FLAC. <strong>SonoKeep</strong>{" "}
        does it for free, and Swinsian, Doppler, Colibri and foobar2000 play
        FLAC too. You only need to convert if you want to stay with Apple’s
        Music app, and then Apple Lossless (ALAC) keeps the full quality.</>}
      related={["/guides/check-lossless-audio-mac", "/guides/move-music-library-to-mac", "/guides/bit-perfect-mac"]}
    >
      <h2>Play one file right away</h2>
      <p>
        Select the file in the Finder and press <kbd>Space</kbd>. It plays in a
        small preview window. QuickTime Player opens FLAC files as well. Both
        are fine for a quick listen, but neither knows albums, playlists or
        covers.
      </p>

      <h2>Keep a whole FLAC collection</h2>
      <p>A player with a library reads your folder and shows it as albums, artists and songs. In SonoKeep it goes like this:</p>
      <ol>
        <li>Get <a href={APP_STORE_URL}>SonoKeep from the Mac App Store</a>. {sayFixed(<>On macOS 14 and 15 you need version 1.0.1. If the store still shows 1.0.0, the update is waiting for Apple’s review (<Link href="/support">why</Link>).</>, null)}</li>
        <li>Choose <strong>File ▸ Add Music Folder…</strong> and pick the folder with your FLAC files. An external drive works too.</li>
        <li>Pick an album and press play.</li>
      </ol>
      <p>
        Nothing is converted, copied or moved. The files stay in your folders,
        and SonoKeep doesn’t write to them unless you change that in Settings.
        If you’d rather compare first, see{" "}
        <Link href="/compare">17 players side by side</Link>.
      </p>

      <h2>Stay with the Music app: convert to ALAC</h2>
      <p>
        Apple Lossless holds exactly the same sound as FLAC, and the Music app
        accepts it. Two things to watch:
      </p>
      <ul>
        <li><strong>Pick a converter that copies the tags.</strong> We tried <code>afconvert</code>, the converter that comes with macOS. The sound was identical, but the title, artist and album were gone. SonoKeep’s own converter (Workbench ▸ CUE Sheet Editor &amp; Format Converter) keeps them, and so does the free app XLD.</li>
        <li><strong>Keep the FLAC files</strong> until you’ve checked the result. Converting to MP3 or AAC instead makes smaller files, but some of the sound is thrown away for good.</li>
      </ul>

      <h2>FLAC, ALAC, MP3: what’s the difference?</h2>
      <GuideTable
        label="Common music file types on a Mac"
        head={["File type", "Sound", "Works in Apple’s Music app"]}
        rows={[
          ["FLAC", "Lossless, the same as the CD or master it was made from", "No"],
          ["ALAC (.m4a)", "Lossless, the same as FLAC", "Yes"],
          ["WAV, AIFF", "Uncompressed, the largest files", "Yes"],
          ["MP3, AAC", "Smaller, with some sound removed", "Yes"],
        ]}
      />
      <p>
        A FLAC is only as good as what it was made from. If one sounds dull,{" "}
        <Link href="/guides/check-lossless-audio-mac">check whether it’s really lossless</Link>.
      </p>

      <h2>And on an iPhone?</h2>
      <p>
        The same rule applies: Apple’s Music app won’t take FLAC, and other
        players will. SonoKeep for iPhone and iPad plays FLAC and copies albums
        from your Mac over Wi-Fi. {say(`It’s coming ${LAUNCH}.`, "It’s free too.")}
      </p>
    </Guide>
  );
}
