export interface FeatureGuideCard {
  href: string;
  title: string;
  description: string;
}

export const GUIDE_CARDS: FeatureGuideCard[] = [
  {
    href: "/guides/bit-perfect-mac",
    title: "Bit-Perfect Audio Playback on Mac",
    description:
      "How CoreAudio HAL, hardware sample-rate switching, and DSP bypass preserve your original signal path to an external USB DAC.",
  },
  {
    href: "/guides/hog-mode-explained",
    title: "CoreAudio Exclusive Hog Mode Explained",
    description:
      "What kAudioDevicePropertyHogMode does inside macOS, why coreaudiod release is crash-safe, and USB DAC vs built-in speakers.",
  },
  {
    href: "/guides/dsd-dop-mac",
    title: "Playing DSD64 and DSD128 over DoP v1.1 on Mac",
    description:
      "How .dsf and .dff files wrap 1-bit DSD inside 176.4 kHz and 352.8 kHz PCM carriers with 0x05/0xFA markers.",
  },
  {
    href: "/guides/musicbee-alternatives-mac",
    title: "MusicBee Alternatives for Mac in 2026",
    description:
      "Honest breakdown of SonoKeep, Swinsian 3, Foobar2000 Mac, Petrichor, Colibri, Doppler, Roon, and Audirvana for former MusicBee users.",
  },
  {
    href: "/guides/sonokeep-vs-swinsian-doppler-colibri",
    title: "SonoKeep vs Swinsian 3, Doppler, and Colibri",
    description:
      "Verified pricing, exclusive USB DAC output, DSD support, tag rollback safety, and clear criteria for when each player wins.",
  },
  {
    href: "/changelog",
    title: "Version 1.1.0 Changelog",
    description:
      "Release notes for 1.1.0: read-only edit preservation, one-screen setup, Albums/Songs picker, play while scanning, unified layouts and customisation, 5 free accents, album grid arrow navigation, and SQLite album scaling.",
  },
];

export const FEATURE_JUMP_LINKS = [
  { href: "#audio-engine", label: "Audio engine" },
  { href: "#tag-workbench", label: "Tag safety" },
  { href: "#classical-cue", label: "Classical & CUE" },
  { href: "#library-health", label: "Library health" },
  { href: "#inbox", label: "Inbox" },
  { href: "#spectral-integrity", label: "Spectrogram" },
  { href: "#insights", label: "Insights" },
  { href: "#sonic-radio", label: "Sonic Radio" },
  { href: "#portable-sync", label: "Portable Sync" },
  { href: "#guides", label: "Guides" },
];
