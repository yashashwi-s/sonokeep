// When each page last changed in a way a reader would notice. The visible
// date, the structured data and sitemap.xml all read it from here.
const COMPARISONS_CHECKED = "2026-12-23";

export const PAGES: Record<string, string> = {
  "/": "2027-01-01",
  "/features": "2027-01-01",
  "/compare": COMPARISONS_CHECKED,
  "/guides": "2027-01-01",
  "/guides/play-flac-on-mac": "2027-01-01",
  "/guides/move-music-library-to-mac": "2027-01-01",
  "/guides/leave-sonokeep": "2027-01-01",
  "/guides/check-lossless-audio-mac": "2027-01-01",
  "/guides/copy-music-to-sd-card-usb-mac": "2027-01-01",
  "/guides/musicbee-alternatives-mac": "2027-01-01",
  "/guides/sonokeep-vs-swinsian-doppler-colibri": "2027-01-01",
  "/guides/bit-perfect-mac": "2027-01-01",
  "/guides/hog-mode-explained": "2027-01-01",
  "/guides/dsd-dop-mac": "2027-01-01",
  "/faq": "2027-01-01",
  "/support": "2027-01-01",
  "/privacy": "2027-01-01",
  "/changelog": "2027-01-01",
  "/press-kit": "2027-01-01",
  "/de": "2027-01-01",
  "/es": "2027-01-01",
  "/fr": "2027-01-01",
  "/ja": "2027-01-01",
  "/ko": "2027-01-01",
  "/zh-hans": "2027-01-01",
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
