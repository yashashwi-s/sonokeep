import type { AppView } from "@/components/AppWindow";
import type { RivalId, RowId } from "./compare";

export interface Matchup {
  // One neutral sentence about the other player, shown beside SonoKeep on /compare.
  about: string;
  // Follows "SonoKeep vs NAME | " in the title.
  focus: string;
  description: string;
  lead: string;
  gain: string;
  gains: [heading: string, text: string][];
  picture: AppView;
  rows: RowId[];
  question: string;
  answer: string;
  // What the other player is and does that SonoKeep does not.
  kind: string;
  closing: string;
  // A feature on /features and another comparison to read next.
  link: string;
  related: RivalId;
}

export const MATCHUPS: Record<RivalId, Matchup> = {
  "apple-music": {
    about: "Apple’s music app, for local files and the Apple Music subscription catalog.",
    focus: "Play Your Own FLAC Files",
    description: "Play your FLAC albums and CD rips on a Mac without converting them. SonoKeep is free and brings playlists, ratings and play counts from Apple Music.",
    lead: "Your FLAC albums play without converting them first. SonoKeep opens them next to your old iTunes rips and brings your playlists and ratings over from Apple Music.",
    gain: "The albums you bought, in the format you bought",
    gains: [
      ["Your ratings and play counts come along", "Export your library from the Music app and open it in SonoKeep. Playlists, ratings, play counts and dates added come across for the songs you have as files. You see every change first."],
      ["One copy of each album is enough", "The Music app needs an Apple Lossless version of a FLAC file. SonoKeep plays the FLAC itself, so you can stop keeping a second set for listening."],
      ["The Music app keeps working as before", "SonoKeep is free, has no account and leaves your music in its folders. You can use both on the same Mac."],
    ],
    picture: "gallery",
    rows: ["flac", "migration", "edits", "inbox", "analysis", "offline", "streaming", "platform"],
    question: "I converted my FLACs for the Music app. Can I go back to the originals?",
    answer: "Yes. Add the folder with your FLAC files and SonoKeep plays them as they are. Your imported ratings and play counts belong to the files the Music app knew, so add that folder too. SonoKeep then shows both versions of an album side by side with their format and quality, and you choose which to keep.",
    kind: "Apple Music also has a subscription catalog and runs on iPhone, iPad, Windows and Android. SonoKeep has no catalog, and songs from a subscription only play in Apple’s app.",
    closing: "Find that folder of FLAC albums and play the first one.",
    link: "library-import", related: "doppler",
  },
  swinsian: {
    about: "A music library for Mac with a column browser and tag editing, sold as a one-time license.",
    focus: "Free, and It Reads Your Library",
    description: "SonoKeep reads your Swinsian 3 library on the same Mac, with playlists, ratings and play counts. It’s free and keeps tag edits out of your files by default.",
    lead: "Open your Swinsian library in SonoKeep and find your playlists, ratings and play counts there. It’s free, and the tags you correct stay out of your files until you decide to write them.",
    gain: "Your Swinsian library, open in SonoKeep tonight",
    gains: [
      ["There’s nothing to export", "If Swinsian is on the same Mac, SonoKeep reads its library directly and changes nothing in it. You see what will be imported and then confirm."],
      ["You can check what you’ve collected", "The spectrogram helps you spot a FLAC that may have started as an MP3. SonoKeep also reads your EAC and XLD rip logs, and ranks two copies of an album by quality."],
      ["Keep Swinsian while you try it", "SonoKeep is free and needs no account. Point both apps at the same folders and take as long as you like."],
    ],
    picture: "songs",
    rows: ["migration", "cost", "edits", "duplicates", "inbox", "analysis", "browser", "platform"],
    question: "Can I try it without giving up my Swinsian setup?",
    answer: "Yes. SonoKeep only reads the Swinsian library and plays your music from the folders it’s in. Normal playlists come across with their songs. Smart playlists don’t, so you set those up again. After the import, each app keeps its own ratings and play counts, and an edit made in SonoKeep shows up in Swinsian only if you write it to the file.",
    kind: "Swinsian 3 is a paid Mac app with pattern-based tag editing. It runs on macOS 10.13 or later, while SonoKeep needs macOS 14.",
    closing: "Open your Swinsian library and look at the preview. Nothing is imported until you apply it.",
    link: "tag-workbench", related: "musicbee",
  },
  roon: {
    about: "A music server with remote apps, for playing local files, TIDAL and Qobuz in several rooms.",
    focus: "Your Music on One Mac, No Server",
    description: "SonoKeep plays the music folders on your Mac or NAS through your DAC. No server, no account and no subscription. See how it compares with Roon.",
    lead: "Sit down at your Mac, choose an album and it plays through your DAC. SonoKeep is one free app that reads your folders on the Mac or a NAS, with no server and no account.",
    gain: "Your music plays from the Mac in front of you",
    gains: [
      ["Your music folders work as they are", "Add the folders Roon uses, on your Mac, an external drive or a NAS. Playlists, edits and play counts made in Roon stay in Roon, because SonoKeep has no import for them."],
      ["Your DAC switches to each song’s rate", "Play a CD rip and then a 96 kHz download, and SonoKeep sets a compatible DAC to match each one. The Signal Path display shows if anything changes the sound on the way."],
      ["No subscription", "SonoKeep is free. You can put it on your Mac next to Roon and play the same folders with the internet switched off."],
    ],
    picture: "classical",
    rows: ["cost", "offline", "rates", "dsd", "edits", "classical", "portable", "streaming"],
    question: "My albums are on a NAS. Do I need a server for them?",
    answer: "No. Connect to the shared folder in Finder and add it to SonoKeep like any other music folder. SonoKeep keeps its catalog on your Mac and plays the files from the NAS, which has to be switched on while you listen. For a trip, copy the albums you want to an SD card, a USB drive or a portable player.",
    kind: "Roon is a server with remote apps. It plays music in several rooms and adds TIDAL and Qobuz to your own files. SonoKeep does neither and plays your files on the Mac you’re using.",
    closing: "Pick the album you know by heart and hear it through your own DAC.",
    link: "audio-engine", related: "audirvana",
  },
} as Record<RivalId, Matchup>;
