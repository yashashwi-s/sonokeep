// When each page last changed in a way a reader would notice. The visible
// date, the structured data and sitemap.xml all read it from here.
const COMPARISONS_CHECKED = "2026-12-23";

export const PAGES: Record<string, string> = {
  "/": "2026-12-23",
  "/features": "2026-12-23",
  "/compare": COMPARISONS_CHECKED,
  "/guides": "2026-12-23",
  "/guides/play-flac-on-mac": "2026-12-23",
  "/guides/move-music-library-to-mac": "2026-12-23",
  "/guides/leave-sonokeep": "2027-01-01",
  "/guides/check-lossless-audio-mac": "2026-12-23",
  "/guides/copy-music-to-sd-card-usb-mac": "2026-12-23",
  "/guides/musicbee-alternatives-mac": "2027-01-01",
  "/guides/sonokeep-vs-swinsian-doppler-colibri": "2027-01-01",
  "/guides/bit-perfect-mac": "2026-12-23",
  "/guides/hog-mode-explained": "2026-12-23",
  "/guides/dsd-dop-mac": "2026-12-23",
  "/faq": "2026-12-23",
  "/support": "2026-12-23",
  "/privacy": "2026-12-21",
  "/changelog": "2026-12-23",
  "/press-kit": "2026-12-23",
  "/de": "2026-12-23",
  "/es": "2026-12-23",
  "/fr": "2026-12-23",
  "/ja": "2026-12-23",
  "/ko": "2026-12-23",
  "/zh-hans": "2026-12-23",
};

export function updatedOn(path: string): string {
  const date = path.startsWith("/compare/") ? COMPARISONS_CHECKED : PAGES[path];
  if (!date) throw new Error("Add " + path + " to src/lib/pages.ts");
  return date;
}

export function longDate(date: string, language = "en-US"): string {
  return new Date(date + "T00:00:00Z").toLocaleDateString(language, {
    year: "numeric", month: "long", day: "numeric", timeZone: "UTC",
  });
}
