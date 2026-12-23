import type { Metadata } from "next";

export const SITE_URL = "https://sonokeep.com";
export const AUTHOR_NAME = "Yashashwi Singhania";
export const AUTHOR_URL = "https://yashashwi.me";
export const GITHUB_URL = "https://github.com/yashashwi-s/sonokeep";
export const SUPPORT_EMAIL = "yashashwisinghania@gmail.com";
export const APP_STORE_ID = "6843581481";
export const APP_STORE_URL = `https://apps.apple.com/app/sonokeep/id${APP_STORE_ID}`;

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
}: PageMetaInput): Metadata {
  const canonical = path === "/" ? `${SITE_URL}/` : `${SITE_URL}${path}`;
  const resolvedOgTitle = ogTitle ?? title;
  const resolvedOgDesc = ogDescription ?? description;
  const resolvedTwDesc = twitterDescription ?? description;

  return {
    title,
    description,
    alternates: indexable ? { canonical } : undefined,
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
          locale: "en_US",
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
  dateModified: string;
  breadcrumbs?: BreadcrumbItem[];
  faqs?: FaqEntry[];
  links?: { name: string; path: string }[];
  article?: {
    image?: string;
    sources?: string[];
    headline: string;
    description: string;
    datePublished: string;
    dateModified: string;
  };
  includeSoftwareMedia?: boolean;
}

export function buildJsonLdGraph({
  path,
  pageName,
  dateModified,
  breadcrumbs,
  faqs,
  article,
  links,
  includeSoftwareMedia = false,
}: GraphOptions) {
  const url = path === "/" ? `${SITE_URL}/` : `${SITE_URL}${path}`;
  const softwareNode: Record<string, unknown> = {
    "@type": "SoftwareApplication",
    "@id": `${SITE_URL}/#software`,
    name: "SonoKeep",
    alternateName: "SonoKeep: Music Player",
    url: `${SITE_URL}/`,
    applicationCategory: "MultimediaApplication",
    operatingSystem: "macOS 14.0 or later",
    softwareVersion: "1.0.0",
    author: { "@id": `${SITE_URL}/#author` },
    downloadUrl: APP_STORE_URL,
    installUrl: APP_STORE_URL,
    offers: {
      "@type": "Offer",
      price: "0",
      priceCurrency: "USD",
      url: APP_STORE_URL,
      availability: "https://schema.org/InStock",
    },
  };

  // The linked offer is the Mac App Store build. Source previews have separate notes.

  if (includeSoftwareMedia) {
    softwareNode.image = `${SITE_URL}/assets/sonokeep-icon.png`;
    softwareNode.screenshot = [
      `${SITE_URL}/assets/screenshot-light.png`,
      `${SITE_URL}/assets/screenshot-dark.png`,
      `${SITE_URL}/screens/phoneNow.webp`,
      `${SITE_URL}/screens/padAlbum.webp`,
    ];
    softwareNode.video = {
      "@type": "VideoObject",
      name: "Yours | SonoKeep",
      description: "Follow a local music collection from Mac to iPhone and iPad, with Record Rack, Sound Map, direct Wi-Fi sync and Edition Compare.",
      thumbnailUrl: `${SITE_URL}/film/yours-wide.webp`,
      contentUrl: `${SITE_URL}/film/yours.mp4`,
      duration: "PT46.5S",
      uploadDate: "2026-12-21",
    };
    softwareNode.description = "A free, open-source music player and music library organizer for Mac that works offline. The latest source build adds Record Rack, Sound Map, Edition Compare and Wi-Fi sync with upcoming iPhone and iPad apps.";
  }

  const graph: Record<string, unknown>[] = [
    {
      "@type": "WebSite",
      "@id": `${SITE_URL}/#website`,
      name: "SonoKeep",
      url: `${SITE_URL}/`,
      publisher: { "@id": `${SITE_URL}/#author` },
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
      description: article.description,
      image: SITE_URL + (article.image ?? "/assets/og-image.png"),
      citation: article.sources,
      url,
      datePublished: article.datePublished,
      dateModified: article.dateModified,
      author: { "@id": `${SITE_URL}/#author` },
      publisher: { "@id": `${SITE_URL}/#author` },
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
