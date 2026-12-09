import type { Metadata } from "next";

export const SITE_URL = "https://sonokeep.com";
export const AUTHOR_NAME = "Yashashwi Singhania";
export const AUTHOR_URL = "https://yashashwi.me";
export const GITHUB_URL = "https://github.com/yashashwi-s/sonokeep";
export const SUPPORT_EMAIL = "yashashwisinghania@gmail.com";
export const APP_STORE_ID = "6843581481";

export interface PageMetaInput {
  title: string;
  description: string;
  path: string;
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
              url: `${SITE_URL}/assets/og-image.png`,
              width: 1200,
              height: 630,
              alt: "SonoKeep: Your music library, back on your Mac.",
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
              url: `${SITE_URL}/assets/og-image.png`,
              alt: "SonoKeep: Your music library, back on your Mac.",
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
  article?: {
    headline: string;
    description: string;
    datePublished: string;
    dateModified: string;
  };
  softwareVersion?: string;
  includeSoftwareMedia?: boolean;
}

export function buildJsonLdGraph({
  path,
  pageName,
  dateModified,
  breadcrumbs,
  faqs,
  article,
  softwareVersion,
  includeSoftwareMedia = false,
}: GraphOptions) {
  const url = path === "/" ? `${SITE_URL}/` : `${SITE_URL}${path}`;
  const softwareNode: Record<string, unknown> = {
    "@type": "SoftwareApplication",
    "@id": `${SITE_URL}/#software`,
    name: "SonoKeep",
    url: `${SITE_URL}/`,
    applicationCategory: "MultimediaApplication",
    operatingSystem: "macOS 14.0 or later",
    author: { "@id": `${SITE_URL}/#author` },
    offers: {
      "@type": "Offer",
      price: "0",
      priceCurrency: "USD",
      availability: "https://schema.org/PreOrder",
    },
  };

  if (softwareVersion) {
    softwareNode.softwareVersion = softwareVersion;
  }

  if (includeSoftwareMedia) {
    softwareNode.image = `${SITE_URL}/assets/sonokeep-icon.png`;
    softwareNode.screenshot = [
      `${SITE_URL}/assets/screenshot-light.png`,
      `${SITE_URL}/assets/screenshot-dark.png`,
    ];
    softwareNode.description =
      "Play the music you own, as a wall of albums or a fast song list. Free, native macOS 14 Sonoma+ Universal (Apple Silicon and Intel) music player with 12 built-in formats, 500,000-track scale, CoreAudio HAL Exclusive Mode, DoP v1.1 DSD64/128, customizable layouts, and read-only default with Safe Tag Writing.";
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

  if (article) {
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
      image: `${SITE_URL}/assets/og-image.png`,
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
