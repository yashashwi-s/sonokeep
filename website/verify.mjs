import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const OUT_DIR = path.join(__dirname, "out");
const SRC_DIR = path.join(__dirname, "src");

assert.ok(
  fs.existsSync(OUT_DIR),
  "Missing website/out/ directory. Run `npm run build` in website/ before `node verify.mjs`."
);

// The two switches of src/lib/seo.ts decide which version the pages speak of.
const SEO_SOURCE = fs.readFileSync(path.join(SRC_DIR, "lib/seo.ts"), "utf8");
const isOn = (name) => SEO_SOURCE.includes(`export const ${name}: boolean = true`);
const MAC_VERSION = isOn("LAUNCHED") ? "1.1.0" : isOn("FIXED_ON_SONOMA") ? "1.0.1" : "1.0.0";

const HTML_PAGES = [
  { file: "index.html", canonical: "https://sonokeep.com/", subpage: false, isGuide: false, hasFaq: true, expectedFaqCount: 8 },
  { file: "features.html", canonical: "https://sonokeep.com/features", subpage: true, isGuide: false, hasFaq: false },
  { file: "compare.html", canonical: "https://sonokeep.com/compare", subpage: true, isGuide: false, hasFaq: false },
  { file: "faq.html", canonical: "https://sonokeep.com/faq", subpage: true, isGuide: false, hasFaq: true, expectedFaqCount: 15 },
  { file: "support.html", canonical: "https://sonokeep.com/support", subpage: true, isGuide: false, hasFaq: false },
  { file: "privacy.html", canonical: "https://sonokeep.com/privacy", subpage: true, isGuide: false, hasFaq: false },
  { file: "changelog.html", canonical: "https://sonokeep.com/changelog", subpage: true, isGuide: false, hasFaq: false },
  { file: "press-kit.html", canonical: "https://sonokeep.com/press-kit", subpage: true, isGuide: false, hasFaq: false },
  { file: "guides.html", canonical: "https://sonokeep.com/guides", subpage: true, isGuide: false, hasFaq: false },
  ...["play-flac-on-mac", "move-music-library-to-mac", "leave-sonokeep", "check-lossless-audio-mac", "copy-music-to-sd-card-usb-mac"].map((slug) => ({
    file: `guides/${slug}.html`, canonical: `https://sonokeep.com/guides/${slug}`, subpage: true, isGuide: true, hasFaq: false
  })),
  { file: "guides/bit-perfect-mac.html", canonical: "https://sonokeep.com/guides/bit-perfect-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/hog-mode-explained.html", canonical: "https://sonokeep.com/guides/hog-mode-explained", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/dsd-dop-mac.html", canonical: "https://sonokeep.com/guides/dsd-dop-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/musicbee-alternatives-mac.html", canonical: "https://sonokeep.com/guides/musicbee-alternatives-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/sonokeep-vs-swinsian-doppler-colibri.html", canonical: "https://sonokeep.com/guides/sonokeep-vs-swinsian-doppler-colibri", subpage: true, isGuide: true, hasFaq: false }
];

const comparisons = [
  "apple-music", "swinsian", "fidelia", "pine-player", "roon", "audirvana",
  "foobar2000-mac", "musicbee", "doppler", "colibri", "melody-haven",
  "petrichor", "tonal", "vespertine", "trove", "sonora-hifi"
].map((id) => {
  const slug = "sonokeep-vs-" + id;
  return {
    file: "compare/" + slug + ".html", canonical: "https://sonokeep.com/compare/" + slug,
    subpage: true, isGuide: true, hasFaq: false, image: "/social/" + slug + ".jpg"
  };
});
HTML_PAGES.push(...comparisons);

// One overview page per language, linked to the English home page by hreflang.
const LOCALES = { de: "de", es: "es", fr: "fr", ja: "ja", ko: "ko", "zh-hans": "zh-Hans" };
HTML_PAGES.push(...Object.entries(LOCALES).map(([code, hreflang]) => ({
  file: code + ".html", canonical: "https://sonokeep.com/" + code, hreflang,
  subpage: false, isGuide: false, hasFaq: true, expectedFaqCount: 5
})));
const titles = new Set(), descriptions = new Set();

const HREFLANG = [
  "en https://sonokeep.com/", "x-default https://sonokeep.com/",
  ...Object.entries(LOCALES).map(([code, hreflang]) => `${hreflang} https://sonokeep.com/${code}`)
].sort();

const INDEXNOW_KEY = "4d55311d619e492a8e05d55c2a0f869e";
const INDEXNOW_FILE = `${INDEXNOW_KEY}.txt`;
const GOOGLE_VERIFY_FILE = "google25ead573451c6022.html";
const GOOGLE_VERIFY_CONTENT = "google-site-verification: google25ead573451c6022.html";
const SMART_BANNER_RX = /<meta\s+name="apple-itunes-app"\s+content="app-id=6843581481"\s*\/?>/i;

const OUT_TEXT_FILES = [
  ...HTML_PAGES.map((p) => p.file),
  "404.html",
  "favicon.svg",
  "robots.txt",
  "sitemap.xml",
  "site.webmanifest",
  "llms.txt",
  INDEXNOW_FILE,
  GOOGLE_VERIFY_FILE
];

let checksPassed = 0;
function pass(label) {
  checksPassed += 1;
  console.log(`PASS [${checksPassed}]: ${label}`);
}

function decodeHtmlEntities(str) {
  return str
    .replace(/<!--[\s\S]*?-->/g, "")
    .replace(/<[^>]+>/g, "")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&#x27;/g, "'")
    .replace(/\s+/g, " ")
    .trim();
}

function walkSourceFiles(dir) {
  const results = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...walkSourceFiles(full));
    } else if (/\.(ts|tsx|css)$/.test(entry.name)) {
      results.push(full);
    }
  }
  return results;
}

function assertFooterCrossLinks(html, label) {
  assert.equal(html.includes('class="author-link" href="https://yashashwi.me"'), true, `Missing author-link in ${label}`);
  assert.equal(html.includes("Also by Yashashwi"), true, `Missing Also by Yashashwi footer label in ${label}`);
  for (const href of [
    "https://tryarras.tech",
    "https://yashashwi.me",
    "/changelog",
    "/guides",
    "https://github.com/yashashwi-s/sonokeep"
  ]) {
    assert.equal(html.includes(`href="${href}"`), true, `Missing footer link ${href} in ${label}`);
  }
  const footer = html.slice(html.indexOf("<footer"));
  assert.equal(footer.includes('href="/press-kit"'), true, `Footer should link Press Kit in ${label}`);
  assert.equal(footer.includes(">yashashwi.me</a>"), false, `Footer should link author name, not bare yashashwi.me, in ${label}`);
}

// 1. Forbidden files absent; required verification, llms.txt, 404.html, and IndexNow files present in out/
for (const forbidden of [
  "llms-full.txt",
  "assets/screenshot-empty-dark.png",
  "assets/screenshot-inspector-dark.png",
  "assets/screenshot-mobile-dark.png"
]) {
  assert.equal(
    fs.existsSync(path.join(OUT_DIR, forbidden)),
    false,
    `Forbidden or unused file exists in out/: ${forbidden}`
  );
}
for (const required of ["llms.txt", "404.html", INDEXNOW_FILE, GOOGLE_VERIFY_FILE]) {
  assert.equal(fs.existsSync(path.join(OUT_DIR, required)), true, `Missing required file in out/: ${required}`);
}
assert.equal(
  fs.readFileSync(path.join(OUT_DIR, INDEXNOW_FILE), "utf8"),
  INDEXNOW_KEY,
  "IndexNow key file must contain exact key without extra text"
);
assert.equal(
  fs.readFileSync(path.join(OUT_DIR, GOOGLE_VERIFY_FILE), "utf8"),
  GOOGLE_VERIFY_CONTENT,
  "Google verification file must preserve exact content"
);
pass("Required static files verified in out/: exact Google verification, exact IndexNow key, llms.txt, 404.html");

// 2. Zero em/en dashes, zero banned AI-slop words, zero stale claims across out/ text files and src/ files
const sourceFiles = walkSourceFiles(SRC_DIR);
const allChecked = [
  ...OUT_TEXT_FILES.map((rel) => ({ label: `out/${rel}`, content: fs.readFileSync(path.join(OUT_DIR, rel), "utf8"), isHtml: rel.endsWith(".html") && rel !== GOOGLE_VERIFY_FILE })),
  ...sourceFiles.map((full) => ({ label: path.relative(__dirname, full), content: fs.readFileSync(full, "utf8"), isHtml: false })),
  { label: "vercel.json", content: fs.readFileSync(path.join(__dirname, "vercel.json"), "utf8"), isHtml: false }
];

for (const item of allChecked) {
  const { label, content, isHtml } = item;
  assert.equal(content.includes("\u2014"), false, `Em dash found in ${label}`);
  assert.equal(content.includes("\u2013"), false, `En dash found in ${label}`);
  assert.equal(/fadeo/i.test(content), false, `Fadeo reference found in ${label}`);
  assert.equal(/free\s+forever/i.test(content), false, `Forbidden "free forever" phrasing found in ${label}`);
  assert.equal(/\b(seamless(?:ly)?|powerful|elevate[ds]?|reimagined|effortless(?:ly)?)\b/i.test(content), false, `Forbidden AI-slop word found in ${label}`);
  assert.equal(/aggregateRating/i.test(content), false, `Forbidden aggregateRating found in ${label}`);
  // 13.5 is what Tonal needs, in the comparison.
  assert.equal(/macOS\s*13(?!\.5 or later)|Ventura/i.test(content), false, `Stale macOS 13 / Ventura reference found in ${label}`);
  assert.equal(/\b14\s*MB\b|\b6\.2\s*MB\b/i.test(content), false, `Stale 14 MB / 6.2 MB app size found in ${label}`);
  assert.equal(/8\s+native\s+formats\s+only|not\s+played\s+in\s+the\s+App\s+Store\s+build/i.test(content), false, `Stale v1 8-format exclusion claim found in ${label}`);
  assert.equal(/optional\s+local\s+FFmpeg/i.test(content), false, `Stale optional local FFmpeg claim found in ${label}`);
  assert.equal(/13\s+built-in\s+formats/i.test(content), false, `Stale 13 built-in formats claim found in ${label}`);
  assert.equal(/Supported\s+formats\s*\(13\)/i.test(content), false, `Stale Supported formats (13) heading found in ${label}`);
  assert.equal(/Version\s+2\.0\.0|"softwareVersion":\s*"2\.0\.0"/i.test(content), false, `Stale 2.0.0 version mismatch found in ${label}`);
  assert.equal(/kernel\s+(ownership\s+)?release/i.test(content), false, `Inaccurate Hog Mode kernel release phrasing found in ${label}`);
  assert.equal(/Braun\s+(Paper|Graphite)/i.test(content), false, `Trademarked Braun theme name found in ${label}`);
  assert.equal(content.includes("og-card.png"), false, `Stale og-card.png reference found in ${label}`);
  if (isHtml) {
    assert.equal(content.includes('class="eyebrow"'), false, `Decorative eyebrow found in ${label}`);
  }
}
pass(`Zero em/en dashes, banned words, eyebrows, or stale claims across ${allChecked.length} built and source files`);

// 3. CSS & Layout checks: WCAG AA tokens, zero transition:all, reduced motion, Vercel Analytics/SpeedInsights
const css = fs.readFileSync(path.join(SRC_DIR, "app/globals.css"), "utf8");
assert.equal(/transition\s*:\s*[^;]*\ball\b/i.test(css), false, "Found forbidden transition: all in globals.css");
assert.equal(/@media\s*\(prefers-reduced-motion:\s*reduce\)/i.test(css), true, "Missing prefers-reduced-motion block");
assert.equal(/@media\s*\(prefers-color-scheme:\s*dark\)/i.test(css), true, "Missing prefers-color-scheme: dark block");
assert.equal(css.includes(':root[data-theme="dark"]'), true, "Missing [data-theme=dark] override");
assert.equal(css.includes("--bg: #faf9f6;"), true, "Missing crisp gallery paper #faf9f6");
assert.equal(css.includes("--bg: #101113;"), true, "Missing anodized graphite #101113");
assert.equal(css.includes("--accent: #b83e12;"), true, "Missing WCAG AA light accent #b83e12");
assert.equal(css.includes("--accent-hover: #96310d;"), true, "Missing light accent hover #96310d");
assert.equal(css.includes("--accent: #ef622e;"), true, "Missing WCAG AA dark accent #ef622e");
assert.equal(css.includes("--accent-hover: #f57343;"), true, "Missing dark accent hover #f57343");
assert.equal(css.includes("--accent-ink: #18191b;"), true, "Missing dark button ink #18191b");
assert.equal(css.includes("--ink-subtle: #5f626a;"), true, "Missing light muted contrast token #5f626a");
assert.equal(css.includes("--ink-subtle: #8b8e96;"), true, "Missing dark muted contrast token #8b8e96");
assert.equal(css.includes(".compare-table th.col-sonokeep"), true, "Missing .compare-table th.col-sonokeep contrast rule");
assert.equal(css.includes("width: 200px;"), true, "Missing widened 200px SonoKeep column");
assert.equal(/\.btn\s*\{[^}]*text-decoration:\s*none;/s.test(css), true, "Missing text-decoration: none on .btn");
assert.equal(css.includes(".kbd-group"), true, "Missing .kbd-group styling");
assert.equal(/@media\s*\(min-width:\s*876px\)\s*\{[^}]*\.mobile-drawer[^}]*display:\s*none;/s.test(css), true, "Missing desktop hide rule for .mobile-drawer");
assert.equal(/#e2a03f|#38b87c/i.test(css), false, "Found rejected amber/emerald palette remnants in globals.css");

const shellTsx = fs.readFileSync(path.join(SRC_DIR, "components/Shell.tsx"), "utf8");
assert.equal(shellTsx.includes("@vercel/analytics/next"), true, "Shell.tsx missing @vercel/analytics/next");
assert.equal(shellTsx.includes("@vercel/speed-insights/next"), true, "Shell.tsx missing @vercel/speed-insights/next");
pass("globals.css (WCAG AA tokens, 200px sticky SonoKeep column, zero transition:all) and Shell.tsx (@vercel/analytics + @vercel/speed-insights) verified");

// 4. Real SonoKeep icon in favicon.svg
const faviconSvg = fs.readFileSync(path.join(OUT_DIR, "favicon.svg"), "utf8");
assert.equal(faviconSvg.includes("#df511c"), true, "favicon.svg missing real vermilion #df511c label");
assert.equal(/#e2a03f|#38b87c/i.test(faviconSvg), false, "favicon.svg contains old amber/emerald colors");
pass("favicon.svg matches real SonoKeep icon palette");

// 5. Inspect all indexable HTML pages in out/
const referencedLocalAssets = new Set();

for (const page of HTML_PAGES) {
  const html = fs.readFileSync(path.join(OUT_DIR, page.file), "utf8");

  // Zero external scripts or stylesheets
  assert.equal(/<script\b[^>]*\bsrc=["']https?:\/\//i.test(html), false, `External script CDN tag in ${page.file}`);
  assert.equal(/<link\b[^>]*rel=["']stylesheet["'][^>]*href=["']https?:\/\//i.test(html), false, `External CSS CDN tag in ${page.file}`);

  // Apple Smart App Banner required on all indexable pages
  assert.equal(SMART_BANNER_RX.test(html), true, `Missing Apple Smart App Banner in ${page.file}`);

  // Dual theme-color meta tags
  assert.equal(
    /<meta\s+name="theme-color"\s+media="\(prefers-color-scheme:\s*light\)"\s+content="#faf9f6"\s*\/?>/i.test(html),
    true,
    `Missing light theme-color meta in ${page.file}`
  );
  assert.equal(
    /<meta\s+name="theme-color"\s+media="\(prefers-color-scheme:\s*dark\)"\s+content="#101113"\s*\/?>/i.test(html),
    true,
    `Missing dark theme-color meta in ${page.file}`
  );

  // Fixed theme toggle aria-label and zero-FOUC script
  assert.equal(
    page.hreflang ? /data-theme-toggle=""[^>]*aria-label="[^"]+"/.test(html) : html.includes('aria-label="Dark appearance"'),
    true,
    `Missing fixed aria-label="Dark appearance" on theme toggle in ${page.file}`
  );
  assert.equal(
    html.includes('localStorage.getItem("sonokeep-theme")'),
    true,
    `Missing zero-FOUC theme init script in ${page.file}`
  );

  // Real brand icon in header
  assert.equal(html.includes("/assets/sonokeep-icon-128.png"), true, `Missing real SonoKeep icon in ${page.file}`);

  // Single <h1>
  const h1Matches = html.match(/<h1\b[^>]*>[\s\S]*?<\/h1>/gi) || [];
  assert.equal(h1Matches.length, 1, `Expected 1 <h1> in ${page.file}, got ${h1Matches.length}`);

  // Title, description, canonical, OG, Twitter
  const titleMatch = /<title>([^<]+)<\/title>/i.exec(html);
  assert.ok(titleMatch && titleMatch[1].trim().length >= 20, `Missing or short <title> in ${page.file}`);

  const descMatch = /<meta\s+name="description"\s+content="([^"]+)"/i.exec(html);
  assert.ok(descMatch && descMatch[1].trim().length >= (/^(ja|ko|zh)/.test(page.hreflang) ? 50 : 80), `Missing or short meta description in ${page.file}`);

  const canonMatch = /<link\s+rel="canonical"\s+href="([^"]+)"/i.exec(html);
  assert.equal(canonMatch?.[1], page.canonical, `Canonical mismatch in ${page.file}: ${canonMatch?.[1]}`);

  const ogUrlMatch = /<meta\s+property="og:url"\s+content="([^"]+)"/i.exec(html);
  assert.equal(ogUrlMatch?.[1], page.canonical, `og:url mismatch in ${page.file}: ${ogUrlMatch?.[1]}`);

  for (const prop of ["og:title", "og:description", "og:url", "og:image"]) {
    assert.ok(new RegExp(`<meta\\s+property="${prop}"\\s+content="[^"]+"`, "i").test(html), `Missing ${prop} in ${page.file}`);
  }
  const imageUrl = "https://sonokeep.com" + (page.image ?? "/assets/og-image.png");
  assert.ok(!titles.has(titleMatch[1]) && !descriptions.has(descMatch[1]), `Duplicate metadata in ${page.file}`);
  titles.add(titleMatch[1]);
  descriptions.add(descMatch[1]);
  assert.ok(html.includes(`<meta property="og:image" content="${imageUrl}"`), `Wrong og:image in ${page.file}`);
  for (const tw of ["twitter:card", "twitter:title", "twitter:description", "twitter:image"]) {
    assert.ok(new RegExp(`<meta\\s+name="${tw}"\\s+content="[^"]+"`, "i").test(html), `Missing ${tw} in ${page.file}`);
  }
  assert.ok(html.includes(`<meta name="twitter:image" content="${imageUrl}"`), `Wrong twitter:image in ${page.file}`);

  // Unique DOM IDs (excluding Next.js internal script blocks)
  const bodyHtml = html.slice(html.indexOf("<body"));
  const bodyWithoutScripts = bodyHtml.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, "");
  const idRx = /\bid="([^"]+)"/g;
  const seenIds = new Set();
  let idm;
  while ((idm = idRx.exec(bodyWithoutScripts)) !== null) {
    assert.equal(seenIds.has(idm[1]), false, `Duplicate DOM id "${idm[1]}" in ${page.file}`);
    seenIds.add(idm[1]);
  }

  // Collect local asset paths
  const assetRx = /\b(?:src|href)="(\/[^"#?]+)(?:[?#][^"]*)?"/g;
  let am;
  while ((am = assetRx.exec(html)) !== null) {
    const p = am[1];
    if (!p.startsWith("/_vercel/") && /\.(css|js|svg|png|jpg|jpeg|webp|mp4|vtt|avif|webmanifest|xml|txt)$/i.test(p)) {
      referencedLocalAssets.add(p);
    }
  }

  // Every image keeps its space and says what it shows (alt="" if it is only decoration)
  for (const tag of bodyWithoutScripts.match(/<img\b[^>]+>/g) ?? []) {
    assert.ok(/\bwidth="\d+"/.test(tag) && /\bheight="\d+"/.test(tag) && /\balt="/.test(tag), `Image without size or alt in ${page.file}: ${tag}`);
  }

  // Document language, and the same hreflang set on the home page and every translation
  assert.ok(html.includes(`<html lang="${page.hreflang ?? "en"}"`), `Wrong document language in ${page.file}`);
  const alternates = [...html.matchAll(/<link\s+rel="alternate"\s+hrefLang="([^"]+)"\s+href="([^"]+)"/gi)].map(([, language, href]) => language + " " + href).sort();
  assert.deepEqual(alternates, page.hreflang || page.file === "index.html" ? HREFLANG : [], `Wrong hreflang links in ${page.file}`);

  // Footer author + family cross-links
  if (page.hreflang) assert.ok(html.includes('class="author-link" href="https://yashashwi.me"'), `Missing author-link in ${page.file}`);
  else assertFooterCrossLinks(html, page.file);
  for (const code of Object.keys(LOCALES)) assert.ok(html.includes(`href="/${code}"`), `Missing link to /${code} in ${page.file}`);

  // Parse JSON-LD @graph
  const ldRx = /<script\s+type="application\/ld\+json">([\s\S]*?)<\/script>/gi;
  const ldMatches = [...html.matchAll(ldRx)];
  assert.equal(ldMatches.length, 1, `Expected 1 JSON-LD script in ${page.file}, got ${ldMatches.length}`);
  const parsedLd = JSON.parse(ldMatches[0][1]);
  assert.ok(Array.isArray(parsedLd["@graph"]), `Expected @graph array in ${page.file}`);

  const types = new Set(parsedLd["@graph"].map((n) => n["@type"]));
  for (const reqType of ["WebSite", "Organization", "Person", "SoftwareApplication", "WebPage"]) {
    assert.ok(types.has(reqType), `Missing ${reqType} in JSON-LD of ${page.file}`);
  }
  if (page.subpage) {
    assert.ok(types.has("BreadcrumbList"), `Missing BreadcrumbList in JSON-LD of ${page.file}`);
  }
  if (page.isGuide) {
    assert.ok(types.has("Article"), `Missing Article JSON-LD in guide ${page.file}`);
    const article = parsedLd["@graph"].find((n) => n["@type"] === "Article");
    assert.ok(article.headline && article.datePublished && article.dateModified, `Incomplete Article JSON-LD in ${page.file}`);
  }

  if (page.image) {
    const article = parsedLd["@graph"].find((node) => node["@type"] === "Article");
    assert.equal(article.image, imageUrl);
    assert.ok(article.citation?.length >= 2, `Missing sources in ${page.file}`);
    const rows = (bodyWithoutScripts.match(/<th scope="row">/g) || []).length;
    assert.ok(rows >= 6 && rows <= 8, `Expected 6 to 8 comparison rows in ${page.file}, got ${rows}`);
    assert.equal((bodyWithoutScripts.match(/class="get-sonokeep"/g) || []).length, 2, `Missing App Store button at the top or the end of ${page.file}`);
    const sharp = (await import("sharp")).default;
    const { width, height } = await sharp(path.join(OUT_DIR, page.image)).metadata();
    assert.deepEqual([width, height], [1200, 630], page.image);
  }
  if (page.file === "compare.html") {
    const list = parsedLd["@graph"].find((node) => node["@type"] === "WebPage").mainEntity;
    assert.equal(list["@type"], "ItemList");
    assert.equal(list?.itemListElement.length, comparisons.length);
    for (const { canonical } of comparisons) {
      assert.ok(bodyWithoutScripts.includes(`href="${new URL(canonical).pathname}"`), `Missing static link to ${canonical}`);
    }
  }
  if (page.file === "features.html") {
    assert.equal((bodyWithoutScripts.match(/<article id=/g) || []).length, 34);
  }
  const person = parsedLd["@graph"].find((n) => n["@type"] === "Person");
  assert.equal(person.name, "Yashashwi Singhania");
  assert.equal(person.url, "https://yashashwi.me");
  assert.deepEqual(person.sameAs, [
    "https://yashashwi.me",
    "https://github.com/yashashwi-s"
  ]);

  const software = parsedLd["@graph"].find((n) => n["@type"] === "SoftwareApplication");
  assert.equal(software.softwareVersion, MAC_VERSION);
  assert.ok(software.operatingSystem.startsWith("macOS 14.0 or later"), `OperatingSystem mismatch in JSON-LD of ${page.file}`);
  assert.equal(software.offers.price, "0", `Missing free offer in ${page.file}`);
  assert.equal(software.offers.availability, "https://schema.org/InStock", `Missing store availability in ${page.file}`);
  assert.equal(software.downloadUrl, "https://apps.apple.com/app/sonokeep/id6843581481", `Missing Mac App Store downloadUrl in ${page.file}`);

  // 1:1 FAQPage match (questions and answers)
  if (page.hasFaq) {
    const faqNode = parsedLd["@graph"].find((n) => n["@type"] === "FAQPage");
    assert.ok(faqNode && Array.isArray(faqNode.mainEntity), `Missing FAQPage mainEntity in ${page.file}`);
    const ldQuestions = faqNode.mainEntity.map((q) => decodeHtmlEntities(q.name));
    const ldAnswers = faqNode.mainEntity.map((q) => decodeHtmlEntities(q.acceptedAnswer.text));

    const detailRx = /<details class="faq-item"[^>]*>\s*<summary>([\s\S]*?)<\/summary>\s*<div class="faq-body">([\s\S]*?)<\/div>\s*<\/details>/gi;
    const domItems = [...bodyWithoutScripts.matchAll(detailRx)];

    assert.equal(domItems.length, page.expectedFaqCount, `Expected ${page.expectedFaqCount} FAQs in ${page.file}, got ${domItems.length}`);
    assert.equal(domItems.length, ldQuestions.length, `FAQ count mismatch in ${page.file}`);
    for (let i = 0; i < domItems.length; i += 1) {
      assert.equal(decodeHtmlEntities(domItems[i][1]), ldQuestions[i], `FAQ question mismatch at ${i} in ${page.file}`);
      assert.equal(decodeHtmlEntities(domItems[i][2]), ldAnswers[i], `FAQ answer mismatch at ${i} in ${page.file}`);
    }
  }
}
pass("All indexable HTML pages passed Smart App Banner, dual theme-color, SEO, JSON-LD, Article/BreadcrumbList, footer cross-links, and 1:1 FAQ checks");

// 6. Verify 404.html (single noindex meta, excludes Smart App Banner, has footer cross-links)
const notFoundHtml = fs.readFileSync(path.join(OUT_DIR, "404.html"), "utf8");
const notFoundRobotsMatches = notFoundHtml.match(/<meta\s+name="robots"\s+content="[^"]*"\s*\/?>/gi) || [];
assert.equal(notFoundRobotsMatches.length, 1, `Expected exactly 1 robots meta tag in 404.html, got ${notFoundRobotsMatches.length}`);
assert.equal(/noindex/i.test(notFoundRobotsMatches[0]), true, "404.html robots meta must include noindex");
assert.equal(notFoundHtml.includes("apple-itunes-app"), false, "404.html must exclude Apple Smart App Banner");
assert.equal(/<script\b[^>]*\bsrc=["']https?:\/\//i.test(notFoundHtml), false, "External script in 404.html");
assertFooterCrossLinks(notFoundHtml, "404.html");
pass("404.html verified: noindex, excludes Smart App Banner, zero external scripts, standardized footer cross-links");

// 7. Homepage content, device previews, film and player checks
const indexHtml = fs.readFileSync(path.join(OUT_DIR, "index.html"), "utf8");
const indexText = decodeHtmlEntities(indexHtml.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, ""));
assert.equal(indexHtml.includes("/assets/screenshot-light.webp"), true, "index.html missing screenshot-light.webp");
assert.equal(indexHtml.includes("/assets/screenshot-light.png"), true, "index.html missing screenshot-light.png");
assert.equal(/screenshot-dark[^"]*\.webp/.test(indexHtml), true, "index.html missing dark WebP hero");
assert.equal(indexHtml.includes(".avif"), false, "index.html should not reference AVIF heroes");
assert.match(indexHtml, /<title>SonoKeep: .*Mac, iPhone and iPad<\/title>/);
for (const id of ["iphone", "ipad", "mac", "availability", "listen"]) {
  assert.ok(indexHtml.includes(`id="${id}"`), `Missing #${id} section`);
  assert.ok(indexHtml.includes(`href="/#${id}"`) || indexHtml.includes(`href="#${id}"`), `Missing #${id} link`);
}
for (const text of [
  "open SKS2 protocol", "SonoKeep for Mac is on the Mac App Store now", "Download on the Mac App Store", "iOS 17 or iPadOS 17",
  "Watch full film", "Play your own file", "12 built-in formats", "macOS 14 or later",
  "20.1 ms", "0.55 ms", "18.8 MiB",
]) assert.ok(indexText.includes(text), `Missing homepage detail: ${text}`);
assert.ok(indexHtml.includes('href="https://apps.apple.com/app/sonokeep/id6843581481"'), "Missing Mac App Store link on homepage");
assert.match(indexHtml, /class="brand-icon"[^>]*sonokeep-icon-128.png/);
assert.match(indexHtml, /<video\b(?![^>]*\b(?:autoplay|src)=)[^>]*preload="none"/);
assert.match(indexHtml, /<track[^>]*kind="captions"/);
assert.match(indexHtml, /<input[^>]*type="file"[^>]*accept="audio/);
assert.ok(indexHtml.includes('"@type":"VideoObject"') && indexHtml.includes('"duration":"PT46.5S"'));
for (const file of ["yours-wide.webp", "yours-640.mp4", "yours-1024.mp4", "yours.mp4", "yours-portrait.mp4", "yours-teaser.mp4", "yours-tall.webp", "yours.vtt"]) {
  referencedLocalAssets.add("/film/" + file);
}
for (const shot of ["phoneNow","phoneQueue","phoneAlbum","lyricA","home","pair","padAlbum","padSongs","padLyrics","padQueue","songs","tags","classical","electronic"]) {
  referencedLocalAssets.add("/screens/" + shot + ".webp");
  referencedLocalAssets.add("/previews/" + shot + ".webp");
}
pass("Three app galleries, logo, film, local player, release status and Mac benchmarks verified");

const waveforms = JSON.parse(fs.readFileSync(path.join(SRC_DIR, "data/waveforms.json"), "utf8"));
assert.equal(Object.keys(waveforms).length, 3, "Expected three demo recordings");
for (const [track, samples] of Object.entries(waveforms)) {
  assert.ok(samples.length && samples.every(height => height > 0 && height <= 44), `Invalid waveform: ${track}`);
  referencedLocalAssets.add(`/records/${track}.webp`);
  referencedLocalAssets.add(`/previews/${track}.webp`);
  referencedLocalAssets.add(`/records/${track}.mp3`);
}
for (const asset of ["records/dunes.webp", "records/vinyl.webp", "fonts/inter.woff2", "fonts/instrument-italic.woff2"]) {
  referencedLocalAssets.add(`/${asset}`);
}
for (const image of ["mac-dark", "mac-light", "vinyl", "dunes", "ocean"]) {
  referencedLocalAssets.add(`/previews/${image}.webp`);
}
assert.match(indexHtml, /<link[^>]+href="\/previews\/dunes.webp"[^>]+fetchpriority="high"/i);
assert.match(indexHtml, /<video[^>]+muted[^>]+playsInline[^>]+loop[^>]+poster="\/film\/yours-wide.webp"/i, "Inline film needs a muted loop and a fallback still");
assert.match(indexHtml, /<video[^>]+controls[^>]+preload="none"/i, "Load the full film only on request");
assert.match(indexHtml, /class="inline-play"/, "Inline film needs a play and pause control");
for (const tag of indexHtml.match(/<img\b[^>]+>/g) ?? []) {
  assert.ok(tag.includes('width="') && tag.includes('height="'), "Reserve image space: " + tag);
}
assert.match(indexHtml, /<audio\b(?![^>]*\bautoplay)/, "Sample player must not autoplay");

// 8. Privacy, FAQ, Support, Changelog, Press Kit, and llms.txt checks
const privacyHtml = fs.readFileSync(path.join(OUT_DIR, "privacy.html"), "utf8");
for (const term of [
  "Optional connected features",
  "Last.fm",
  "ListenBrainz",
  "MusicBrainz",
  "Discogs",
  "Cover Art Archive",
  "LRCLIB",
  "AccurateRip",
  "Bonjour",
  "SSDP",
  "mailto:yashashwisinghania@gmail.com"
]) {
  assert.equal(privacyHtml.includes(term), true, `privacy.html missing required term: ${term}`);
}

const faqHtml = fs.readFileSync(path.join(OUT_DIR, "faq.html"), "utf8");
for (const term of ["offline by default", "Last.fm", "ListenBrainz", "output picker", "Universal binary", "macOS 14.0 Sonoma", "12 built-in formats", "41 MB installed", "20.1 ms", "18.8 MiB"]) {
  assert.equal(faqHtml.toLowerCase().includes(term.toLowerCase()), true, `faq.html missing required disclosure: ${term}`);
}

const supportHtml = fs.readFileSync(path.join(OUT_DIR, "support.html"), "utf8");
assert.equal(supportHtml.includes("Common keyboard shortcuts"), true, "support.html missing 'Common keyboard shortcuts' heading");
assert.equal(supportHtml.includes("Help ▸ Keyboard Shortcuts"), true, "support.html missing Help menu shortcut catalog note");
assert.equal(supportHtml.includes("Help ▸ Report a Bug"), true, "support.html missing in-app local diagnostics export note");
assert.equal(supportHtml.includes("mailto:yashashwisinghania@gmail.com"), true, "support.html missing mailto:yashashwisinghania@gmail.com");
assert.equal(supportHtml.includes('<span class="kbd-group">'), true, "support.html missing .kbd-group wrapper");
const requiredShortcuts = [
  "⌘N", "⌥⌘N", "⇧⌘N", "⌘T", "⌘W", "⌘F", "⌘K", "⌘L",
  "⌃⌘S", "⇧⌘B", "⌘I", "⌥⌘I", "⇧⌘T", "⇧⌘H",
  "Space", "⌥⌘P", "⌘→", "⌘←", "⌘0..5", "[", "]", "\\", "⌘?", "⌘/"
];
for (const key of requiredShortcuts) {
  assert.equal(supportHtml.includes(`<kbd>${key}</kbd>`), true, `Missing ShortcutCatalog key <kbd>${key}</kbd> in support.html`);
}

const changelogHtml = fs.readFileSync(path.join(OUT_DIR, "changelog.html"), "utf8");
for (const term of [
  "1.1.0",
  "iOS 17.0",
  "SKS2",
  "searchable Settings",
  "Digital Mixtape",
  "Streaming Playlist Matcher",
  "Local Album Notes",
  "read-only edit preservation",
  "one-screen setup",
  "play while scanning",
  "unified layouts",
  "5 accents",
  "Vermilion",
  "Slate Blue",
  "Forest",
  "Graphite",
  "Album Grid arrow navigation",
  "SQLite Album scaling",
  "iPad",
  "1.0.0", "12 built-in formats", "New Music Inbox", "Spectrogram", "Portable", "500,000", "macOS 14", "41 MB", "12 MB", "0.95 s", "304 MiB", "Hog Mode", "DoP v1.1", ".sktagbak", "⌘K", "collapsible sidebar", "Grouping-aware", "Report a Bug"
]) {
  assert.equal(changelogHtml.toLowerCase().includes(term.toLowerCase()), true, `changelog.html missing release note item: ${term}`);
}

const pressKitHtml = fs.readFileSync(path.join(OUT_DIR, "press-kit.html"), "utf8");
for (const term of [
  "/assets/sonokeep-icon.png",
  "/assets/og-image.png",
  "/assets/screenshot-dark.png",
  "/assets/screenshot-light.png",
  "1.1.0",
  "iOS 17.0",
  "SKS2",
  "Digital Mixtape",
  "Streaming Playlist Matcher",
  "Local Album Notes",
  "/film/yours.mp4", "/screens/phoneNow.webp", "/screens/padAlbum.webp",
  "Apache-2.0",
  "macOS 14.0 Sonoma",
  "12 built-in formats",
  "41 MB installed (12 MB download)",
  "20.1 ms",
  "18.8 MiB",
  "mailto:yashashwisinghania@gmail.com",
  "https://yashashwi.me"
]) {
  assert.equal(pressKitHtml.includes(term), true, `press-kit.html missing required asset/info: ${term}`);
}

const llmsTxt = fs.readFileSync(path.join(OUT_DIR, "llms.txt"), "utf8");
for (const page of HTML_PAGES) {
  assert.equal(llmsTxt.includes(page.canonical), true, `llms.txt missing canonical URL ${page.canonical}`);
}
for (const term of ["1.1.0", "iOS/iPadOS 17.0+", "SKS2", "Digital Mixtape", "Streaming Playlist Matcher", "Local Album Notes", "iPad", "Yashashwi Singhania", "https://yashashwi.me", "yashashwisinghania@gmail.com", "Apache-2.0", "macOS 14.0 Sonoma", "12 built-in formats", "41 MB", "12 MB", "20.1 ms", "18.8 MiB"]) {
  assert.equal(llmsTxt.includes(term), true, `llms.txt missing required detail: ${term}`);
}
const PRESS_DIR = path.join(__dirname, "../press-kit");
for (const file of [
  ...HTML_PAGES.map((p) => path.join(OUT_DIR, p.file)), path.join(OUT_DIR, "llms.txt"),
  ...fs.readdirSync(PRESS_DIR).filter((name) => name.endsWith(".md")).map((name) => path.join(PRESS_DIR, name))
]) {
  const body = fs.readFileSync(file, "utf8");
  for (const term of ["Studio Pass", "Universal Purchase", "Family Sharing", "Supporter", "CarPlay"]) {
    assert.equal(body.includes(term), false, `${path.basename(file)} mentions something that isn't available: ${term}`);
  }
}
pass("privacy.html, faq.html, support.html (shortcuts + local diagnostics), changelog.html (1.1.0 + 1.0.0), press-kit.html, and llms.txt verified");

// 9. Compare (all 17 players!) & Features honesty
const compareHtml = fs.readFileSync(path.join(OUT_DIR, "compare.html"), "utf8");
const featuresHtml = fs.readFileSync(path.join(OUT_DIR, "features.html"), "utf8");
for (const term of ["Record Rack", "SKS3", "Studio Link", "Sound Map", "goniometer", "OpenSubsonic", "Edition Compare"]) {
  assert.ok(featuresHtml.includes(term), "Missing feature " + term);
}
for (const image of ["rack", "map", "lines", "flow", "reel", "meters", "scope", "eq", "compare", "rehearsal", "folio"]) {
  referencedLocalAssets.add("/studio/" + image + ".webp");
}
assert.equal(
  compareHtml.includes('role="region" aria-label="Feature matrix, scrolls horizontally"'),
  true,
  "compare.html missing scroll region ARIA"
);
assert.equal(compareHtml.includes("Automatic switching not stated"), true, "compare.html must not guess how Apple Music switches rates");
assert.equal(compareHtml.includes("Nothing found on the maker’s pages") && compareHtml.includes("A dash means we found nothing about it"), true, "compare.html missing the dash for unverified claims, or its explanation");
assert.equal((compareHtml.match(/class="get-sonokeep"/g) || []).length, 2, "compare.html missing an App Store button at the top or the end");
for (const rival of [
  "Vespertine",
  "Trove",
  "Sonora HiFi",
  "https://vespertineapp.com/",
  "https://www.troveplayer.com/",
  "https://apps.apple.com/app/id6795033590",
  "https://sonora-hifi.com/"
]) {
  assert.equal(compareHtml.includes(rival), true, `compare.html missing required rival or primary source URL: ${rival}`);
}
assert.ok(compareHtml.includes("up to 384 kHz") && compareHtml.includes("DSD128 over DoP"), "compare.html missing unified sample-rate wording");
assert.equal(featuresHtml.includes("Up to 384 kHz PCM and DSD128 DoP"), true, "features.html missing unified sample-rate wording");
for (const guidePath of [
  "/guides/play-flac-on-mac",
  "/guides/move-music-library-to-mac",
  "/guides/leave-sonokeep",
  "/guides/check-lossless-audio-mac",
  "/guides/copy-music-to-sd-card-usb-mac",
  "/guides/bit-perfect-mac",
  "/guides/hog-mode-explained",
  "/guides/dsd-dop-mac",
  "/guides/musicbee-alternatives-mac",
  "/guides/sonokeep-vs-swinsian-doppler-colibri"
]) {
  assert.equal(featuresHtml.includes(`href="${guidePath}"`), true, `features.html missing 1-click guide link ${guidePath}`);
}
pass("compare.html (all 17 players, Trove App Store link, sticky 200px SonoKeep, honesty) and features.html verified");

// 10. Verify vercel.json, robots.txt, sitemap.xml (all canonical URLs), site.webmanifest, and all referenced local assets in out/
const vercel = JSON.parse(fs.readFileSync(path.join(__dirname, "vercel.json"), "utf8"));
assert.equal(vercel.framework, "nextjs", "vercel.json must specify framework: nextjs");
assert.equal(vercel.outputDirectory, undefined, "vercel.json must not override outputDirectory when framework is nextjs (Vercel reads .next/routes-manifest.json and exports out/ automatically)");
assert.equal(vercel.cleanUrls, true, "vercel.json must keep cleanUrls: true");
assert.equal(vercel.trailingSlash, false, "vercel.json must keep trailingSlash: false");
const headerSources = new Set((vercel.headers || []).map((h) => h.source));
assert.equal(headerSources.has("/llms.txt"), true, "vercel.json missing /llms.txt header rule");
assert.equal(headerSources.has(`/${INDEXNOW_FILE}`), true, `vercel.json missing /${INDEXNOW_FILE} header rule`);

const robots = fs.readFileSync(path.join(OUT_DIR, "robots.txt"), "utf8");
assert.ok(robots.includes("Allow: /"), "robots.txt missing Allow: /");
assert.ok(robots.includes("Sitemap: https://sonokeep.com/sitemap.xml"), "robots.txt missing sitemap declaration");

const sitemap = fs.readFileSync(path.join(OUT_DIR, "sitemap.xml"), "utf8");
const locMatches = sitemap.match(/<loc>[^<]+<\/loc>/g) || [];
assert.equal(locMatches.length, HTML_PAGES.length, `Expected ${HTML_PAGES.length} URLs in sitemap.xml, got ${locMatches.length}`);
for (const page of HTML_PAGES) {
  assert.ok(sitemap.includes(`<loc>${page.canonical}</loc>`), `sitemap.xml missing URL ${page.canonical}`);
}
assert.ok(sitemap.includes("<lastmod>2027-01-01</lastmod>"), "sitemap.xml missing <lastmod>2027-01-01</lastmod>");
assert.equal(sitemap.includes("<lastmod>2026-12-06</lastmod>"), false, "sitemap.xml still contains stale 2026-12-06 lastmod");
assert.ok(sitemap.includes("<image:image>"), "sitemap.xml missing image:image tags");

const manifest = JSON.parse(fs.readFileSync(path.join(OUT_DIR, "site.webmanifest"), "utf8"));
assert.ok(Array.isArray(manifest.icons) && manifest.icons.length >= 4, "site.webmanifest icons missing");
assert.ok(manifest.description.includes("macOS 14"), "site.webmanifest missing macOS 14 Universal description");
for (const icon of manifest.icons) {
  referencedLocalAssets.add(icon.src);
}

for (const assetUrl of referencedLocalAssets) {
  const localPath = path.join(OUT_DIR, decodeURIComponent(assetUrl).replace(/^\//, ""));
  assert.ok(fs.existsSync(localPath), `Missing referenced local asset in out/: ${assetUrl}`);
  assert.ok(fs.statSync(localPath).size > 0, `Empty referenced local asset in out/: ${assetUrl}`);
}
pass(`vercel.json, robots.txt, sitemap.xml (${HTML_PAGES.length} pages), site.webmanifest, and all ${referencedLocalAssets.size} referenced local assets in out/ verified`);

// 11. Verify og-image.png exists in out/assets/og-image.png and has exact 1200x630 PNG dimensions
const ogImagePath = path.join(OUT_DIR, "assets/og-image.png");
assert.equal(fs.existsSync(ogImagePath), true, "Missing out/assets/og-image.png");
const ogBuf = fs.readFileSync(ogImagePath);
assert.equal(ogBuf.subarray(0, 8).toString("hex"), "89504e470d0a1a0a", "out/assets/og-image.png is not a valid PNG");
const ogWidth = ogBuf.readUInt32BE(16);
const ogHeight = ogBuf.readUInt32BE(20);
assert.equal(ogWidth, 1200, `Expected og-image.png width 1200, got ${ogWidth}`);
assert.equal(ogHeight, 630, `Expected og-image.png height 630, got ${ogHeight}`);
assert.equal(fs.existsSync(path.join(OUT_DIR, "assets/og-card.png")), false, "Stale out/assets/og-card.png should be removed");
pass(`Social card out/assets/og-image.png verified (${ogWidth}x${ogHeight} PNG)`);

console.log(`\nALL ${checksPassed} CHECKS PASSED.`);
