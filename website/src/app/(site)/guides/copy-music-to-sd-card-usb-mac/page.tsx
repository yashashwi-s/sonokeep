import { Guide, GuideTable, guideMetadata, type GuideInfo } from "@/components/Guide";
import { LAUNCH, say } from "@/lib/seo";

const info: GuideInfo = {
  path: "/guides/copy-music-to-sd-card-usb-mac",
  title: "Copy Music and Playlists to an SD Card or USB Drive on Mac",
  heading: "Copy music and playlists to an SD card or USB drive",
  crumb: "SD cards and USB drives",
  description: "For the car, a portable player or a Rockbox iPod: how to put your music on a card from a Mac so that the playlists still work when you get there.",
  datePublished: "2026-12-23",
};
export const metadata = guideMetadata(info);

export default function CopyMusicGuide() {
  return (
    <Guide
      info={info}
      lead="For the car, a portable player or an old iPod with Rockbox. The songs are easy. The playlists are where it goes wrong."
      note="Steps for SonoKeep on macOS 14 or later"
      answer={<>You can drag album folders onto the card in the Finder, and the
        songs will play. Playlists usually break, because they still point to
        files on your Mac. SonoKeep copies the songs and writes playlists that
        point to the copies on the card. It can also make smaller versions for
        a small card and only copies what changed the next time.</>}
      related={["/guides/move-music-library-to-mac", "/guides/play-flac-on-mac", "/guides/check-lossless-audio-mac"]}
    >
      <h2>1. Check how the card is formatted</h2>
      <p>
        Many car stereos and older players only read cards in the FAT32
        format. Your player’s manual says which ones it takes. To see what you
        have, select the card in the Finder and press <kbd>⌘I</kbd>. If you
        need to change it, open Disk Utility, choose View ▸ Show All
        Devices, select the card itself and erase it as MS-DOS (FAT) with the
        scheme Master Boot Record.{" "}
        <strong>Formatting erases everything on the card.</strong>
      </p>

      <h2>2. Set up the card once</h2>
      <ol>
        <li>Connect the card or drive, then click <strong>Portable &amp; Folder Sync</strong> under Devices in the SonoKeep sidebar.</li>
        <li>Click <strong>Choose Sync Folder or Drive…</strong> and pick it. For a second card, click <strong>Add Device</strong>.</li>
        <li>Under Options, set <strong>Device preset</strong> to what it’s for. That sets sensible defaults, and you can change each of them.</li>
      </ol>
      <GuideTable
        label="What each choice is for"
        head={["Choice", "Good for", "What to know"]}
        rows={[
          ["Portable Player / DAP", "Portable hi-res players", "Songs go into Music, playlists into Playlists"],
          ["SD Card, USB Drive", "Anything that opens folders", "Same folders, for example Music/Artist/Album/02 Title"],
          ["Car Drive", "Car stereos with a USB port", "Lossless songs become AAC files at 256 kbps, and playlists sit at the top of the drive"],
          ["Rockbox iPod", "iPods running Rockbox", "Hi-res songs become CD-quality Apple Lossless"],
        ]}
      />

      <h2>3. Choose the music and copy</h2>
      <ol>
        <li>Tick the playlists you want, or the whole library if it fits. To copy a single album, put it in a playlist first. Smart playlists aren’t in the list.</li>
        <li>Decide what happens to big files: keep the originals, turn hi-res into CD quality, or turn lossless files into AAC at 256 or 320 kbps.</li>
        <li>Look at the plan. It counts the songs to copy, to convert and to leave alone, and warns you if the card is too small.</li>
        <li>Click <strong>Sync Now</strong>, and <strong>Eject Safely</strong> when it’s done.</li>
      </ol>
      <p>
        Next time, only new and changed songs are copied. If you unselect a
        playlist, its songs stay on the card unless you turn on the option to
        remove them. SonoKeep never
        deletes other files on the card.
      </p>

      <h2>If the car or player doesn’t show a song</h2>
      <ul>
        <li><strong>The file type.</strong> Plenty of car stereos can’t play FLAC. Turn lossless files into AAC instead.</li>
        <li><strong>The file name.</strong> FAT32 doesn’t accept characters like <code>?</code>, <code>:</code> or <code>&quot;</code>. Leave the FAT32-safe filenames option on, and SonoKeep replaces them on the card only.</li>
        <li><strong>The format of the card.</strong> If nothing shows up at all, go back to step 1.</li>
      </ul>

      <h2>The same thing for an iPhone</h2>
      <p>
        An iPhone isn’t a drive, so this doesn’t work there. SonoKeep for iPhone
        and iPad {say(`will copy music and playlists from your Mac over Wi-Fi. It’s coming ${LAUNCH}.`, "copies music and playlists from your Mac over Wi-Fi.")}
      </p>
    </Guide>
  );
}
