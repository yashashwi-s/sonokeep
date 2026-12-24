import type { MetadataRoute } from "next";
import { RIVALS, comparisonPath } from "@/data/compare";
import { PAGES, updatedOn } from "@/lib/pages";
import { LOCALES, SITE_URL, homeAlternates } from "@/lib/seo";

export const dynamic = "force-static";

const IMAGES: Record<string, string[]> = {
  "/": ["/assets/og-image.png", "/assets/screenshot-light.png", "/assets/screenshot-dark.png", "/screens/phoneNow.webp", "/screens/padAlbum.webp"],
  "/features": ["/previews/padLyrics.webp", "/previews/phoneNow.webp", "/studio/rack.webp", "/studio/map.webp"],
  "/press-kit": ["/assets/sonokeep-icon.png", "/assets/og-image.png", "/assets/screenshot-dark.png", "/assets/screenshot-light.png"],
};

export default function sitemap(): MetadataRoute.Sitemap {
  const homes = ["/", ...LOCALES.map(({ code }) => "/" + code)];
  const paths = [...Object.keys(PAGES), ...RIVALS.map(({ id }) => comparisonPath(id))];
  return paths.map(path => ({
    url: SITE_URL + path,
    lastModified: updatedOn(path),
    images: IMAGES[path]?.map(image => SITE_URL + image),
    alternates: homes.includes(path) ? { languages: homeAlternates() } : undefined,
  }));
}
