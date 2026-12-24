import { LAUNCH, LAUNCHED } from "@/lib/seo";

// Every sentence of the comparisons that changes on launch day, before and
// after. LAUNCHED in src/lib/seo.ts switches all of them.
const say = (before: string, after: string) => LAUNCHED ? after : before;

export const AVAILABILITY = say(
  `Free, no account. For macOS 14 or later. iPhone and iPad arrive ${LAUNCH}.`,
  "Free, no account. For macOS 14 or later, iOS 17 and iPadOS 17.",
);
export const VERSION_NOTE = say(
  "What we say about SonoKeep describes version 1.0, the one on the Mac App Store today.",
  "What we say about SonoKeep describes version 1.1 for Mac, iPhone and iPad.",
);
export const DEVICES = say(
  `Mac today. iPhone and iPad from ${LAUNCH}.`,
  "Mac, iPhone and iPad.",
);
export const DEVICES_DETAIL = say(
  "The Mac app runs on Apple silicon and Intel with macOS 14 or later. On macOS 14 and 15 you need version 1.0.1, which went to Apple for review on December 23, 2026. The iPhone and iPad apps will need iOS 17 or iPadOS 17.",
  "The Mac app runs on Apple silicon and Intel with macOS 14 or later. The iPhone and iPad apps need iOS 17 or iPadOS 17.",
);
export const PORTABLE = say(
  "Yes. On SD cards, USB drives and portable players.",
  "Yes. On iPhone, iPad, SD cards and portable players.",
);
export const PORTABLE_DETAIL = say(
  "SonoKeep copies albums and playlists to SD cards, USB drives, portable music players and iPods running Rockbox. It can make smaller AAC copies for a small card, and the originals stay as they are. Wi-Fi sync with iPhone and iPad comes with version 1.1.",
  "SonoKeep syncs with iPhone and iPad over your own Wi-Fi. It also copies albums and playlists to SD cards, USB drives, portable music players and iPods running Rockbox. It can make smaller AAC copies for a small card, and the originals stay as they are.",
);
