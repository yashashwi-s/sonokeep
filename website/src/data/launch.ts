import { FIXED_ON_SONOMA, LAUNCH, say } from "@/lib/seo";

// Every sentence of the comparisons that changes on launch day, before and
// after. LAUNCHED in src/lib/seo.ts switches all of them.


const SYSTEM = FIXED_ON_SONOMA ? "For macOS 14 or later." : "For macOS 14 or later. On 14 and 15, please wait for version 1.0.1, now in review.";

export const AVAILABILITY = say(
  `Free, no account. ${SYSTEM} iPhone and iPad arrive ${LAUNCH}.`,
  "Free, no account. For macOS 14 or later, iOS 17 and iPadOS 17.",
);
// Beside the last button of a page, where the date has been read already.
export const AVAILABILITY_SHORT = say(
  "Free, no account. " + SYSTEM,
  "Free, no account. For Mac, iPhone and iPad.",
);
export const VERSION_NOTE = say(
  "The SonoKeep answers are for version 1.0, the one on the Mac App Store today.",
  "The SonoKeep answers are for version 1.1 for Mac, iPhone and iPad.",
);
export const DEVICES = say(
  `Mac today. iPhone and iPad from ${LAUNCH}.`,
  "Mac, iPhone and iPad.",
);
export const DEVICES_DETAIL = say(
  "The Mac app runs on Apple silicon and Intel with macOS 14 or later. On macOS 14 and 15 it has to be version 1.0.1 or newer. The iPhone and iPad apps will need iOS 17 or iPadOS 17.",
  "The Mac app runs on Apple silicon and Intel with macOS 14 or later. The iPhone and iPad apps need iOS 17 or iPadOS 17.",
);
export const PORTABLE = say(
  "Yes. On SD cards, USB drives and portable players.",
  "Yes. On iPhone, iPad, SD cards and portable players.",
);
export const PORTABLE_DETAIL = say(
  "SonoKeep copies playlists or your whole library to SD cards, USB drives, portable music players and iPods running Rockbox. It can make smaller AAC copies for a small card, and the originals stay as they are. Wi-Fi sync with iPhone and iPad comes with version 1.1.",
  "SonoKeep syncs with iPhone and iPad over your own Wi-Fi. It also copies playlists or your whole library to SD cards, USB drives, portable music players and iPods running Rockbox. It can make smaller AAC copies for a small card, and the originals stay as they are.",
);
// 1.1 opens .fpl playlists and hosts Audio Units on the Mac.
export const FPL_ANSWER = say(
  "Open them in foobar2000 and save each one as M3U8, which SonoKeep can read. XSPF works as well.",
  "SonoKeep opens them. It also reads M3U8 and XSPF playlists.",
);
export const FIDELIA_KIND = say(
  "Fidelia 2 plays Qobuz with a separate account and has slots for Audio Unit plug-ins. SonoKeep has neither. Its equalizer, headphone profiles and crossfeed are built in.",
  "Fidelia 2 plays Qobuz with a separate account. SonoKeep plays the files you own and has no streaming services.",
);
export const FOOBAR_CLOSING = say(
  "Save your favorite playlist as M3U8 and play it with the covers in view.",
  "Import your favorite playlist and play it with the covers in view.",
);
export const MUSICBEE_KIND = say(
  "MusicBee runs on Windows, takes plug-ins and can sync with Android phones. SonoKeep is a Mac app and has no Android sync. If you have WMA files, convert them in MusicBee before you move, because SonoKeep doesn’t play them.",
  "MusicBee runs on Windows, takes plug-ins and can sync with Android phones. SonoKeep runs on Mac, iPhone and iPad and has no Android sync. If you have WMA files, convert them in MusicBee before you move, because SonoKeep doesn’t play them.",
);
const NO_CATALOG = "SonoKeep does not connect to Apple Music, Spotify, Qobuz or TIDAL. Albums you buy as downloads, from Bandcamp or Qobuz for example, play like any other file.";
export const STREAMING_DETAIL = say(
  NO_CATALOG,
  NO_CATALOG + " On iPhone and iPad it can also play from your own OpenSubsonic server.",
);
