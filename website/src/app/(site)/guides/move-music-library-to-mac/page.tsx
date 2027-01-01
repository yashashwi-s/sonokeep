import Link from "@/components/IntentLink";
import { Guide, GuideTable, guideMetadata, type GuideInfo } from "@/components/Guide";

const info: GuideInfo = {
  path: "/guides/move-music-library-to-mac",
  title: "Move a Music Library to Mac: iTunes, MusicBee, foobar2000",
  heading: "Move your playlists, ratings and play counts to a new Mac player",
  crumb: "Move your music library",
  description: "Copying the files is easy. Here is how to bring playlists, ratings and play counts from Apple Music, iTunes, MusicBee, foobar2000 or Swinsian as well.",
  datePublished: "2026-12-23",
};
export const metadata = guideMetadata(info);

export default function MoveLibraryGuide() {
  return (
    <Guide
      info={info}
      lead="Copying the files is the easy part. The years of ratings, playlists and play counts are what people lose. They don’t have to be."
      note="Steps for SonoKeep on macOS 14 or later"
      answer={<>Copy the music folder to your Mac first. Then export a library
        file from your old app and import it into the new one. SonoKeep reads
        exports from <strong>Apple Music and iTunes</strong>,{" "}
        <strong>MusicBee</strong>, <strong>foobar2000</strong> and{" "}
        <strong>Swinsian 3</strong>, and shows a preview before it saves
        anything. Songs from a streaming subscription can’t come along, because
        they aren’t files you own.</>}
      related={["/guides/musicbee-alternatives-mac", "/guides/play-flac-on-mac", "/guides/copy-music-to-sd-card-usb-mac"]}
    >
      <h2>1. Get the files onto your Mac</h2>
      <p>
        Copy the music folder over, or connect the drive it’s on. Keep the
        folders inside it as they are, because that’s how old entries find
        their songs again. You add the folder to SonoKeep with{" "}
        <strong>File ▸ Add Music Folder…</strong>. Whether that comes before or
        after the import depends on your old app. The table shows your order.
      </p>

      <h2>2. Export from your old app</h2>
      <GuideTable
        label="What to export from each app"
        head={["Coming from", "What to do there", "What SonoKeep reads", "Order in SonoKeep"]}
        rows={[
          ["Apple Music, iTunes", "File ▸ Library ▸ Export Library…", "The XML file, with playlists and smart playlists", "Add the folder, then import"],
          ["MusicBee", "Edit ▸ Edit Preferences ▸ Library: turn on the iTunes XML export. Export playlists as .m3u8", "The XML file, plus .m3u8 or .xspf playlists", "Import, then add the folder"],
          ["foobar2000", "Save playlists as .m3u8, not .fpl. Export your statistics as XML if you use Playback Statistics", "The playlists, plus the statistics file", "Add the folder, then import"],
          ["Swinsian 3", "Nothing, if it’s on the same Mac", "Its library, opened read-only", "Import, then add the folder"],
        ]}
      />

      <p>
        In this order, SonoKeep connects the songs in the folder with the
        ratings and play counts from your old app. If you add the folder first, wait until SonoKeep has read it.
      </p>

      <h2>3. Preview, then import</h2>
      <ol>
        <li>Choose <strong>File ▸ Import Library…</strong> and pick the app you’re coming from.</li>
        <li>
          Choose the exported file.
          <ul>
            <li><strong>MusicBee:</strong> you can add your playlists in the same step.</li>
            <li><strong>foobar2000:</strong> import one playlist at a time. Then import the statistics file on its own.</li>
            <li><strong>Swinsian:</strong> press <kbd>⇧⌘G</kbd> in the file window, enter <code>~/Library/Application Support/Swinsian</code> and pick <code>Library.sqlite</code>.</li>
          </ul>
        </li>
        <li>Coming from Windows? Fill in the two path fields, for example from <code>C:\Music</code> to <code>/Volumes/Music</code>.</li>
        <li>Click <strong>Preview Changes</strong>. You see how many songs and playlists would be added or changed. For up to 40 changed songs, you can open the old and new values.</li>
        <li>Click <strong>Continue to Options</strong>. Coming from Apple Music or iTunes, choose whose play counts to keep: the higher number, the old app’s or SonoKeep’s.</li>
        <li>Click <strong>Apply Import</strong>. Coming from MusicBee or Swinsian, add your music folder now.</li>
      </ol>
      <p>
        Your music files aren’t touched by any of this. If you already have
        songs in SonoKeep, choose <strong>File ▸ Create Database Backup Now</strong>{" "}
        first. Coming from MusicBee or Swinsian, songs that are in both places
        may appear twice.
      </p>

      <h2>If songs don’t match</h2>
      <p>
        It’s nearly always the path. The old app remembers{" "}
        <code>D:\Music\Miles Davis\Kind of Blue</code>, and on your Mac the same
        album is in <code>/Volumes/Music/Miles Davis/Kind of Blue</code>. Look
        at where the two start to be the same. Everything before that goes into
        the path fields: <code>D:\Music</code> on the left,{" "}
        <code>/Volumes/Music</code> on the right. Then preview again. Coming from MusicBee, check both
        fields twice: your library is still empty, so the preview can’t tell
        you that a path is wrong.
      </p>

      <h2>What doesn’t come along</h2>
      <ul>
        <li>Songs you streamed or downloaded with a subscription. Only files you own can move.</li>
        <li>Skins, plug-ins and sound settings of the old app.</li>
        <li>Anything your old app leaves out of its export. The preview shows what it found.</li>
      </ul>
      <p>
        Still choosing where to go? Read{" "}
        <Link href="/compare/sonokeep-vs-apple-music">SonoKeep and Apple Music</Link>,{" "}
        <Link href="/compare/sonokeep-vs-musicbee">SonoKeep and MusicBee</Link> or{" "}
        <Link href="/compare/sonokeep-vs-foobar2000-mac">SonoKeep and foobar2000</Link>.
      </p>
    </Guide>
  );
}
