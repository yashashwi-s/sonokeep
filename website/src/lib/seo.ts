import type { Metadata } from "next";
import { longDate, updatedOn } from "./pages";

export const SITE_URL = "https://sonokeep.com";
export const AUTHOR_NAME = "Yashashwi Singhania";
export const AUTHOR_URL = "https://yashashwi.me";
export const GITHUB_URL = "https://github.com/yashashwi-s/sonokeep";
export const SUPPORT_EMAIL = "yashashwisinghania@gmail.com";
export const APP_STORE_ID = "6843581481";
export const APP_STORE_URL = `https://apps.apple.com/app/sonokeep/id${APP_STORE_ID}`;



// SonoKeep 1.1 for Mac, iPhone and iPad. If the date moves, change it here and
// in public/llms.txt, public/site.webmanifest and press-kit/*.md.
export const LAUNCH_DATE = "2027-01-18";
export const LAUNCH = longDate(LAUNCH_DATE);
// Version 1.0.0 closes right after opening on macOS 14 and 15. True since 1.0.1
// is on the Mac App Store (January 1, 2027).
export const FIXED_ON_SONOMA: boolean = true;
// Turn this to true on launch day. Every page then speaks of version 1.1 and the
// iPhone and iPad apps in the present. By hand on that day: public/llms.txt,
// press-kit/*.md and the dates in src/lib/pages.ts (see LAST-F.md).
export const LAUNCHED: boolean = false;
// The sentence before launch day and the one after it.
export const say = <T,>(before: T, after: T): T => LAUNCHED ? after : before;
// The same for version 1.0.1. Whoever has 1.1 is past that too.
export const sayFixed = <T,>(before: T, after: T): T => FIXED_ON_SONOMA || LAUNCHED ? after : before;

// What the Mac App Store has today, for the structured data. Pages say "1.0".
export const MAC_VERSION = say(sayFixed("1.0.0", "1.0.1"), "1.1.0");

// One overview page per language. English is the default and has no prefix.
export const LOCALES = [
  { code: "de", hreflang: "de", og: "de_DE", name: "Deutsch" },
  { code: "es", hreflang: "es", og: "es_ES", name: "Español" },
  { code: "fr", hreflang: "fr", og: "fr_FR", name: "Français" },
  { code: "ja", hreflang: "ja", og: "ja_JP", name: "日本語" },
  { code: "ko", hreflang: "ko", og: "ko_KR", name: "한국어" },
  { code: "zh-hans", hreflang: "zh-Hans", og: "zh_CN", name: "简体中文" },
] as const;
export type LocaleCode = typeof LOCALES[number]["code"];

// hreflang set shared by the English home page and every translated overview.
export function homeAlternates(): Record<string, string> {
  const languages: Record<string, string> = { en: `${SITE_URL}/`, "x-default": `${SITE_URL}/` };
  for (const locale of LOCALES) languages[locale.hreflang] = `${SITE_URL}/${locale.code}`;
  return languages;
}

export interface PageMetaInput {
  title: string;
  description: string;
  path: string;
  image?: string;
  ogTitle?: string;
  ogDescription?: string;
  twitterDescription?: string;
  type?: "website" | "article";
  indexable?: boolean;
  languages?: Record<string, string>;
  ogLocale?: string;
}

export function buildPageMetadata({
  title,
  description,
  path,
  image,
  ogTitle,
  ogDescription,
  twitterDescription,
  type = "website",
  indexable = true,
  languages,
  ogLocale = "en_US",
}: PageMetaInput): Metadata {
  const canonical = path === "/" ? `${SITE_URL}/` : `${SITE_URL}${path}`;
  const resolvedOgTitle = ogTitle ?? title;
  const resolvedOgDesc = ogDescription ?? description;
  const resolvedTwDesc = twitterDescription ?? description;

  return {
    title,
    description,
    alternates: indexable ? { canonical, languages } : undefined,
    robots: indexable
      ? {
          index: true,
          follow: true,
          googleBot: {
            index: true,
            follow: true,
            "max-video-preview": -1,
            "max-image-preview": "large",
            "max-snippet": -1,
          },
        }
      : { index: false, follow: true },
    openGraph: indexable
      ? {
          type,
          siteName: "SonoKeep",
          locale: ogLocale,
          url: canonical,
          title: resolvedOgTitle,
          description: resolvedOgDesc,
          images: [
            {
              url: SITE_URL + (image ?? "/assets/og-image.png"),
              width: 1200,
              height: 630,
              alt: image ? title : "SonoKeep for Mac, iPhone, and iPad. Your music. Yours to keep.",
            },
          ],
        }
      : undefined,
    twitter: indexable
      ? {
          card: "summary_large_image",
          title: resolvedOgTitle,
          description: resolvedTwDesc,
          images: [
            {
              url: SITE_URL + (image ?? "/assets/og-image.png"),
              alt: image ? title : "SonoKeep for Mac, iPhone, and iPad. Your music. Yours to keep.",
            },
          ],
        }
      : undefined,
    other: indexable
      ? {
          "apple-itunes-app": `app-id=${APP_STORE_ID}`,
        }
      : undefined,
  };
}

export interface BreadcrumbItem {
  name: string;
  item: string;
}

export interface FaqEntry {
  question: string;
  answer: string;
}

export interface GraphOptions {
  path: string;
  pageName: string;
  breadcrumbs?: BreadcrumbItem[];
  faqs?: FaqEntry[];
  links?: { name: string; path: string }[];
  article?: {
    image?: string;
    sources?: string[];
    headline: string;
    description: string;
    datePublished: string;
  };
  includeSoftwareMedia?: boolean;
  inLanguage?: string;
}

export function buildJsonLdGraph({
  path,
  pageName,
  breadcrumbs,
  faqs,
  article,
  links,
  includeSoftwareMedia = false,
  inLanguage = "en",
}: GraphOptions) {
  const url = path === "/" ? `${SITE_URL}/` : `${SITE_URL}${path}`;
  const dateModified = updatedOn(path);
  // Only what the Mac App Store has today. iPhone and iPad join at launch.
  const softwareNode: Record<string, unknown> = {
    "@type": "SoftwareApplication",
    "@id": `${SITE_URL}/#software`,
    name: "SonoKeep",
    alternateName: "SonoKeep: Music Player",
    url: `${SITE_URL}/`,
    applicationCategory: "MultimediaApplication",
    operatingSystem: say("macOS 14.0 or later", "macOS 14.0 or later, iOS 17.0 or later, iPadOS 17.0 or later"),
    softwareVersion: MAC_VERSION,
    description: "A free, open-source music player and library organizer for " + say("Mac", "Mac, iPhone and iPad") + ". It plays the music files you own, offline and without an account.",
    featureList: [
      "Plays FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack and APE",
      "Imports playlists, ratings and play counts from Apple Music, MusicBee, foobar2000 and Swinsian 3",
      "Edits tags and artwork without changing the audio files by default",
      "Bit-perfect USB DAC output with automatic sample-rate switching, and DSD over DoP",
      "Copies playlists or the whole library to SD cards, USB drives and portable players",
      "Works offline without an account",
    ],
    isAccessibleForFree: true,
    license: "https://www.apache.org/licenses/LICENSE-2.0",
    author: { "@id": `${SITE_URL}/#author` },
    publisher: { "@id": `${SITE_URL}/#organization` },
    downloadUrl: APP_STORE_URL,
    installUrl: APP_STORE_URL,
    sameAs: [APP_STORE_URL, GITHUB_URL],
    offers: {
      "@type": "Offer",
      price: "0",
      priceCurrency: "USD",
      url: APP_STORE_URL,
      availability: "https://schema.org/InStock",
    },
  };

  if (includeSoftwareMedia) {
    softwareNode.image = `${SITE_URL}/assets/sonokeep-icon.png`;
    softwareNode.screenshot = [
      `${SITE_URL}/assets/screenshot-light.png`,
      `${SITE_URL}/assets/screenshot-dark.png`,
    ];
    softwareNode.video = {
      "@type": "VideoObject",
      name: "Yours | SonoKeep",
      description: "Follow a local music collection from Mac to iPhone and iPad, with Record Rack, Sound Map, direct Wi-Fi sync and Edition Compare.",
      thumbnailUrl: `${SITE_URL}/film/yours-wide.webp`,
      contentUrl: `${SITE_URL}/film/yours.mp4`,
      duration: "PT46.5S",
      uploadDate: "2026-12-21T00:00:00+05:30",
    };
  }

  const graph: Record<string, unknown>[] = [
    {
      "@type": "WebSite",
      "@id": `${SITE_URL}/#website`,
      name: "SonoKeep",
      url: `${SITE_URL}/`,
      publisher: { "@id": `${SITE_URL}/#organization` },
    },
    {
      "@type": "Organization",
      "@id": `${SITE_URL}/#organization`,
      name: "SonoKeep",
      url: `${SITE_URL}/`,
      logo: { "@type": "ImageObject", url: `${SITE_URL}/assets/icon-512.png`, width: 512, height: 512 },
      founder: { "@id": `${SITE_URL}/#author` },
      email: SUPPORT_EMAIL,
      sameAs: [GITHUB_URL, APP_STORE_URL],
    },
    {
      "@type": "Person",
      "@id": `${SITE_URL}/#author`,
      name: AUTHOR_NAME,
      url: AUTHOR_URL,
      sameAs: [AUTHOR_URL, "https://github.com/yashashwi-s"],
    },
    softwareNode,
  ];

  const pageId = path === "/" ? `${SITE_URL}/#webpage` : `${url}#webpage`;
  const breadcrumbId = `${url}#breadcrumb`;
  const articleId = `${url}#article`;
  const faqId = path === "/" ? `${SITE_URL}/#faqpage` : `${url}#faqpage`;

  if (breadcrumbs && breadcrumbs.length > 0) {
    graph.push({
      "@type": "BreadcrumbList",
      "@id": breadcrumbId,
      itemListElement: breadcrumbs.map((crumb, idx) => ({
        "@type": "ListItem",
        position: idx + 1,
        name: crumb.name,
        item: crumb.item,
      })),
    });
  }

  const webPageNode: Record<string, unknown> = {
    "@type": "WebPage",
    "@id": pageId,
    url,
    name: pageName,
    isPartOf: { "@id": `${SITE_URL}/#website` },
    inLanguage,
    dateModified,
  };

  if (breadcrumbs && breadcrumbs.length > 0) {
    webPageNode.breadcrumb = { "@id": breadcrumbId };
  }

  if (links?.length) {
    webPageNode.mainEntity = {
      "@type": "ItemList",
      numberOfItems: links.length,
      itemListElement: links.map((entry, index) => ({
        "@type": "ListItem", position: index + 1, name: entry.name, url: SITE_URL + entry.path,
      })),
    };
  } else if (article) {
    webPageNode.mainEntity = { "@id": articleId };
  } else if (faqs && faqs.length > 0 && path !== "/") {
    webPageNode.mainEntity = { "@id": faqId };
  } else {
    webPageNode.mainEntity = { "@id": `${SITE_URL}/#software` };
  }

  graph.push(webPageNode);

  if (article) {
    graph.push({
      "@type": "Article",
      "@id": articleId,
      headline: article.headline,
      inLanguage,
      description: article.description,
      image: SITE_URL + (article.image ?? "/assets/og-image.png"),
      citation: article.sources,
      url,
      datePublished: article.datePublished,
      dateModified,
      author: { "@id": `${SITE_URL}/#author` },
      publisher: { "@id": `${SITE_URL}/#organization` },
      mainEntityOfPage: { "@id": pageId },
    });
  }

  if (faqs && faqs.length > 0) {
    graph.push({
      "@type": "FAQPage",
      "@id": faqId,
      mainEntity: faqs.map((item) => ({
        "@type": "Question",
        name: item.question,
        acceptedAnswer: {
          "@type": "Answer",
          text: item.answer,
        },
      })),
    });
  }

  return {
    "@context": "https://schema.org",
    "@graph": graph,
  };
}
