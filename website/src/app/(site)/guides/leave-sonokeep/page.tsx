import Link from "@/components/IntentLink";
import { Guide, GuideTable, guideMetadata, type GuideInfo } from "@/components/Guide";
import { GITHUB_URL, say } from "@/lib/seo";

const info: GuideInfo = {
  path: "/guides/leave-sonokeep",
  title: "Leave SonoKeep: Export Playlists, Ratings and Play Counts",
  heading: "How to leave SonoKeep",
  crumb: "Leave SonoKeep",
  description: "Your songs are already in your own folders. Here is how to take your playlists, ratings, play counts and tag edits to another player.",
  datePublished: "2027-01-01",
};
export const metadata = guideMetadata(info);

export default function LeaveSonoKeepGuide() {
  return (
    <Guide
      info={info}
      lead="You should know the way out of an app before you put years of ratings into it. This is the way out of SonoKeep."
      note="Steps for SonoKeep on macOS 14 or later"
      answer={<>Your songs are ordinary files in your own folders, so they
        need no export. Save your playlists as <strong>M3U8</strong> and your
        library as <strong>CSV or JSON</strong>, with ratings, play counts and
        tags. Then delete the app. There is no account to close and no
        subscription to cancel.</>}
      related={["/guides/move-music-library-to-mac", "/guides/musicbee-alternatives-mac", "/guides/copy-music-to-sd-card-usb-mac"]}
    >
      <h2>1. Save your playlists</h2>
      <p>
        Control-click a playlist in the sidebar and choose{" "}
        <strong>Export M3U8…</strong>. It works for smart playlists too.{say(" If you have more than 10,000 songs, open the playlist first and wait until you see its songs. Otherwise the file can be empty.", "")} Most
        players can open an M3U8 file.
      </p>
      <p>
        If your next player wants something else, choose{" "}
        <strong>Workbench ▸ Import &amp; Export</strong>, click{" "}
        <strong>Playlists</strong> and look for <strong>Export Playlist</strong>.
        There you can also pick PLS, XSPF or CUE. Keep{" "}
        <strong>Relative paths</strong> on if the music and the playlists are
        moving to another drive or computer together.
      </p>

      <h2>2. Save ratings, play counts and tags</h2>
      <p>
        Open <strong>Settings ▸ Library &amp; Backups</strong> and click{" "}
        <strong>Export CSV…</strong> or <strong>Export JSON…</strong>. Any
        spreadsheet app opens the CSV. It has one row for every song.
      </p>
      <GuideTable
        label="What the CSV file contains"
        head={["What", "In the file"]}
        rows={[
          ["Where the song is", "The full path to the file"],
          ["Tags", "Title, artists, album, genres, year, composers and more, with your edits"],
          ["Ratings", "0 to 100, so five stars is 100"],
          ["Listening", "Play count, skip count, loved songs and the date you last played each one"],
          ["Your collection", "The date you added each song"],
        ]}
      />
      <p>
        One thing to know about tag edits: SonoKeep starts in{" "}
        <strong>Library Only</strong> mode and keeps your edits out of the music
        files. Edits made that way are in the CSV, but another player won’t see
        them in the songs.
      </p>

      <h2>3. If you’re leaving later, keep ratings in the files</h2>
      <p>
        In <strong>Settings ▸ General</strong>, set the tag write policy to{" "}
        <strong>Safe Tag Writing</strong> and turn on{" "}
        <strong>Write Ratings &amp; Play Counts to Audio File Tags</strong>.
        From then on, new ratings are saved inside your MP3 and FLAC files as
        well, where other players can read them. An older rating is added the next time you play, skip or edit the song, so keep the CSV for the rest.
      </p>
      {say(<p>
        <strong>Do your files contain lyrics?</strong> Then wait for version 1.1
        before you turn this on. Version 1.0 can remove lyrics stored inside a
        song when it writes to the file.
      </p>, null)}

      <h2>4. Delete the app</h2>
      <p>
        Move SonoKeep to the Trash. Your music folders stay where they are. SonoKeep’s own library stays on your Mac too, in your home folder under Library/<wbr />Containers/<wbr />audio.<wbr />sonokeep.mac. Finder’s Go ▸ Go to Folder… takes you there. Delete that folder as well if you’re sure you won’t come back. If
        you connected Last.fm or ListenBrainz, you can remove the access on
        their websites too.
      </p>

      <h2>What doesn’t come along</h2>
      <ul>
        {say(<li>Lyrics you saved only in SonoKeep. The CSV just says whether a song has any.</li>, null)}
        <li>The rules of a smart playlist. The export is a list of the songs in it that day.</li>
        <li>The day-by-day listening history. You get the totals and the last date for each song.</li>
        <li>Equalizer and other sound settings, and how you set up the window.</li>
      </ul>

      <h2>What if SonoKeep stops one day?</h2>
      <p>
        Playing your files needs no account and no server of mine, so the copy
        on your Mac doesn’t depend on me staying around. The{" "}
        <a href={GITHUB_URL} target="_blank" rel="noopener noreferrer">source code is on GitHub</a>{" "}
        under the Apache 2.0 license. Anyone may build it, repair it and carry
        it on.
      </p>
      <p>
        If one missing thing made you leave, please{" "}
        <Link href="/support">tell me</Link>.
      </p>
    </Guide>
  );
}
