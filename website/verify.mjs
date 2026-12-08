import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { gzipSync } from "node:zlib";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const HTML_PAGES = [
  { file: "index.html", canonical: "https://sonokeep.com/", subpage: false, isGuide: false, hasFaq: true, expectedFaqCount: 7 },
  { file: "features.html", canonical: "https://sonokeep.com/features", subpage: true, isGuide: false, hasFaq: false },
  { file: "compare.html", canonical: "https://sonokeep.com/compare", subpage: true, isGuide: false, hasFaq: false },
  { file: "faq.html", canonical: "https://sonokeep.com/faq", subpage: true, isGuide: false, hasFaq: true, expectedFaqCount: 12 },
  { file: "support.html", canonical: "https://sonokeep.com/support", subpage: true, isGuide: false, hasFaq: false },
  { file: "privacy.html", canonical: "https://sonokeep.com/privacy", subpage: true, isGuide: false, hasFaq: false },
  { file: "changelog.html", canonical: "https://sonokeep.com/changelog", subpage: true, isGuide: false, hasFaq: false },
  { file: "press-kit.html", canonical: "https://sonokeep.com/press-kit", subpage: true, isGuide: false, hasFaq: false },
  { file: "guides/bit-perfect-mac.html", canonical: "https://sonokeep.com/guides/bit-perfect-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/hog-mode-explained.html", canonical: "https://sonokeep.com/guides/hog-mode-explained", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/dsd-dop-mac.html", canonical: "https://sonokeep.com/guides/dsd-dop-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/musicbee-alternatives-mac.html", canonical: "https://sonokeep.com/guides/musicbee-alternatives-mac", subpage: true, isGuide: true, hasFaq: false },
  { file: "guides/sonokeep-vs-swinsian-doppler-colibri.html", canonical: "https://sonokeep.com/guides/sonokeep-vs-swinsian-doppler-colibri", subpage: true, isGuide: true, hasFaq: false }
];

const INDEXNOW_KEY = "4d55311d619e492a8e05d55c2a0f869e";
const INDEXNOW_FILE = `${INDEXNOW_KEY}.txt`;
const SMART_BANNER = '<meta name="apple-itunes-app" content="app-id=6843581481">';

const TEXT_FILES = [
  ...HTML_PAGES.map((p) => p.file),
  "404.html",
  "styles.css",
  "app.js",
  "favicon.svg",
  "robots.txt",
  "sitemap.xml",
  "site.webmanifest",
  "vercel.json",
  "llms.txt",
  INDEXNOW_FILE
];

let checksPassed = 0;
function pass(label) {
  checksPassed += 1;
  console.log(`PASS [${checksPassed}]: ${label}`);
}

function decodeHtmlEntities(str) {
  return str
    .replace(/<[^>]+>/g, "")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/\s+/g, " ")
    .trim();
}

function assertFooterCrossLinks(html, label) {
  assert.equal(html.includes('class="author-link" href="https://yashashwi.me"'), true, `Missing ununderlined author-link in ${label}`);
  assert.equal(html.includes("Also by Yashashwi"), true, `Missing Also by Yashashwi footer label in ${label}`);
  for (const href of [
    "https://tryarras.tech",
    "https://brimdrop.vercel.app",
    "https://yashashwi.me",
    "/changelog",
    "/guides/bit-perfect-mac",
    "https://github.com/yashashwi-s/sonokeep"
  ]) {
    assert.equal(html.includes(`href="${href}"`), true, `Missing footer link ${href} in ${label}`);
  }
  const footer = html.slice(html.indexOf('<footer'));
  assert.equal(footer.includes('href="/press-kit"'), false, `Footer should not link Press Kit in ${label}`);
  assert.equal(footer.includes('>yashashwi.me</a>'), false, `Footer should link the author name, not a bare yashashwi.me, in ${label}`);
}

// 1. Forbidden files absent; intentional llms.txt, 404.html, and IndexNow key present
for (const forbidden of [
  "llms-full.txt",
  "assets/screenshot-empty-dark.png",
  "assets/screenshot-inspector-dark.png",
  "assets/screenshot-mobile-dark.png"
]) {
  assert.equal(
    fs.existsSync(path.join(__dirname, forbidden)),
    false,
    `Forbidden or unused file exists: ${forbidden}`
  );
}
for (const required of ["llms.txt", "404.html", INDEXNOW_FILE]) {
  assert.equal(fs.existsSync(path.join(__dirname, required)), true, `Missing required file: ${required}`);
}
const indexNowContent = fs.readFileSync(path.join(__dirname, INDEXNOW_FILE), "utf8");
assert.equal(indexNowContent, INDEXNOW_KEY, `IndexNow key file must contain exact key without extra text`);
pass("No llms-full.txt or unused PNGs; intentional llms.txt, 404.html, and exact IndexNow key file verified");

// 2. Zero em/en dashes, zero Fadeo, zero "free forever", zero fake aggregateRating, zero stale macOS 13 / Ventura / 14 MB / 6.2 MB / optional local FFmpeg / 13 formats
for (const rel of TEXT_FILES) {
  const content = fs.readFileSync(path.join(__dirname, rel), "utf8");
  assert.equal(content.includes("\u2014"), false, `Em dash found in ${rel}`);
  assert.equal(content.includes("\u2013"), false, `En dash found in ${rel}`);
  assert.equal(/fadeo/i.test(content), false, `Fadeo reference found in ${rel}`);
  assert.equal(/free\s+forever/i.test(content), false, `Forbidden "free forever" phrasing found in ${rel}`);
  assert.equal(/\b(seamless(?:ly)?|powerful|elevate[ds]?|reimagined)\b/i.test(content), false, `Forbidden AI-slop word found in ${rel}`);
  assert.equal(/aggregateRating/i.test(content), false, `Forbidden aggregateRating found in ${rel}`);
  assert.equal(/macOS\s*13|Ventura/i.test(content), false, `Stale macOS 13 / Ventura reference found in ${rel}`);
  assert.equal(/\b14\s*MB\b|\b6\.2\s*MB\b/i.test(content), false, `Stale 14 MB / 6.2 MB app size found in ${rel}`);
  assert.equal(/8\s+native\s+formats\s+only|not\s+played\s+in\s+the\s+App\s+Store\s+build/i.test(content), false, `Stale v1 8-format exclusion claim found in ${rel}`);
  assert.equal(/optional\s+local\s+FFmpeg/i.test(content), false, `Stale optional local FFmpeg claim found in ${rel}`);
  assert.equal(/13\s+built-in\s+formats/i.test(content), false, `Stale 13 built-in formats claim found in ${rel}`);
  assert.equal(/Supported\s+formats\s*\(13\)/i.test(content), false, `Stale Supported formats (13) heading found in ${rel}`);
  assert.equal(/Version\s+2\.0\.0|"softwareVersion":\s*"2\.0\.0"/i.test(content), false, `Stale 2.0.0 version mismatch found in ${rel}`);
  assert.equal(/kernel\s+(ownership\s+)?release/i.test(content), false, `Inaccurate Hog Mode kernel release phrasing found in ${rel}`);
  assert.equal(/Braun\s+(Paper|Graphite)/i.test(content), false, `Trademarked Braun theme name found in ${rel}`);
}
pass(`Zero em/en dashes, Fadeo, "free forever", aggregateRating, or stale macOS 13 / size / FFmpeg claims across all ${TEXT_FILES.length} text files`);

// 3. CSS checks: contrast tokens, zero transition: all, reduced motion, no opacity:0 reveal, desktop drawer hide
const css = fs.readFileSync(path.join(__dirname, "styles.css"), "utf8");
assert.equal(/transition\s*:\s*[^;]*\ball\b/i.test(css), false, "Found forbidden transition: all in styles.css");
assert.equal(/@media\s*\(prefers-reduced-motion:\s*reduce\)/i.test(css), true, "Missing prefers-reduced-motion block");
assert.equal(/@media\s*\(prefers-color-scheme:\s*dark\)/i.test(css), true, "Missing prefers-color-scheme: dark block");
assert.equal(css.includes(':root[data-theme="dark"]'), true, "Missing [data-theme=dark] override");
assert.equal(css.includes("--accent: #c54314;"), true, "Missing WCAG AA light accent #c54314");
assert.equal(css.includes("--accent-hover: #a83810;"), true, "Missing light accent hover #a83810");
assert.equal(css.includes("--accent: #ef622e;"), true, "Missing WCAG AA dark accent #ef622e");
assert.equal(css.includes("--accent-hover: #f57343;"), true, "Missing dark accent hover #f57343");
assert.equal(css.includes("--accent-ink: #18191b;"), true, "Missing dark button ink #18191b");
assert.equal(css.includes("--ink-subtle: #5f626a;"), true, "Missing light muted contrast token #5f626a");
assert.equal(css.includes("--ink-subtle: #8b8e96;"), true, "Missing dark muted contrast token #8b8e96");
assert.equal(css.includes(".compare-table th.col-sonokeep"), true, "Missing .compare-table th.col-sonokeep contrast rule");
assert.equal(/\.btn\s*\{[^}]*text-decoration:\s*none;/s.test(css), true, "Missing text-decoration: none on .btn");
assert.equal(css.includes(".kbd-group"), true, "Missing .kbd-group styling");
assert.equal(/@media\s*\(min-width:\s*681px\)\s*\{[^}]*\.mobile-drawer[^}]*display:\s*none;/s.test(css), true, "Missing desktop hide rule for .mobile-drawer");
assert.equal(/\.reveal[^{]*\{[^}]*opacity:\s*0/s.test(css), false, "Found forbidden opacity: 0 on .reveal");
assert.equal(/#e2a03f|#38b87c/i.test(css), false, "Found rejected amber/emerald palette remnants in styles.css");
pass("styles.css verified: WCAG AA contrast tokens, compare header, .btn no-underline, .kbd-group, desktop drawer hide, zero opacity:0 reveal");

// 4. Valid & ultra-lean JS (< 4 KB) + fixed theme toggle ARIA
const appJsPath = path.join(__dirname, "app.js");
execFileSync(process.execPath, ["--check", appJsPath], { stdio: "pipe" });
const appJs = fs.readFileSync(appJsPath, "utf8");
const appJsBytes = Buffer.byteLength(appJs, "utf8");
assert.ok(appJsBytes < 4096, `app.js must be under 4 KB, got ${appJsBytes} bytes`);
assert.equal(appJs.includes('"aria-label"'), false, "app.js must not dynamically overwrite theme toggle aria-label");
assert.equal(appJs.includes('"aria-pressed"'), true, "app.js must update aria-pressed on theme toggle");
pass(`Valid JS syntax via node --check, fixed theme ARIA, and lean size (${appJsBytes} bytes < 4096 bytes)`);

// 5. Real SonoKeep icon in favicon.svg
const faviconSvg = fs.readFileSync(path.join(__dirname, "favicon.svg"), "utf8");
assert.equal(faviconSvg.includes("#df511c"), true, "favicon.svg missing real vermilion #df511c label");
assert.equal(/#e2a03f|#38b87c/i.test(faviconSvg), false, "favicon.svg contains old amber/emerald colors");
pass("favicon.svg matches real SonoKeep icon palette");

// 6. Inspect all 13 indexable HTML pages
const referencedLocalAssets = new Set();

for (const page of HTML_PAGES) {
  const html = fs.readFileSync(path.join(__dirname, page.file), "utf8");

  // Zero external scripts or stylesheets; require first-party Vercel Web Analytics & Speed Insights
  assert.equal(/<script\b[^>]*\bsrc=["']https?:\/\//i.test(html), false, `External script CDN tag in ${page.file}`);
  assert.equal(/<link\b[^>]*rel=["']stylesheet["'][^>]*href=["']https?:\/\//i.test(html), false, `External CSS CDN tag in ${page.file}`);
  assert.equal(html.includes('src="/_vercel/insights/script.js"'), true, `Missing first-party Vercel Web Analytics script in ${page.file}`);
  assert.equal(html.includes('src="/_vercel/speed-insights/script.js"'), true, `Missing first-party Vercel Speed Insights script in ${page.file}`);

  // Apple Smart App Banner required on all 13 indexable HTML pages
  assert.equal(html.includes(SMART_BANNER), true, `Missing Apple Smart App Banner in ${page.file}`);

  // Dual theme-color meta tags
  assert.equal(
    html.includes('<meta name="theme-color" media="(prefers-color-scheme: light)" content="#ffffff">'),
    true,
    `Missing light theme-color meta in ${page.file}`
  );
  assert.equal(
    html.includes('<meta name="theme-color" media="(prefers-color-scheme: dark)" content="#111214">'),
    true,
    `Missing dark theme-color meta in ${page.file}`
  );

  // Fixed theme toggle aria-label
  assert.equal(
    html.includes('data-theme-toggle aria-pressed="false" aria-label="Dark appearance"'),
    true,
    `Missing fixed aria-label="Dark appearance" on theme toggle in ${page.file}`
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
  assert.ok(descMatch && descMatch[1].trim().length >= 80, `Missing or short meta description in ${page.file}`);

  const canonMatch = /<link\s+rel="canonical"\s+href="([^"]+)"/i.exec(html);
  assert.ok(canonMatch && canonMatch[1] === page.canonical, `Canonical mismatch in ${page.file}: ${canonMatch?.[1]}`);

  for (const prop of ["og:title", "og:description", "og:url", "og:image"]) {
    assert.ok(new RegExp(`<meta\\s+property="${prop}"\\s+content="[^"]+"`, "i").test(html), `Missing ${prop} in ${page.file}`);
  }
  for (const tw of ["twitter:card", "twitter:title", "twitter:description", "twitter:image"]) {
    assert.ok(new RegExp(`<meta\\s+name="${tw}"\\s+content="[^"]+"`, "i").test(html), `Missing ${tw} in ${page.file}`);
  }

  // Unique DOM IDs
  const idRx = /\bid="([^"]+)"/g;
  const seenIds = new Set();
  let idm;
  while ((idm = idRx.exec(html)) !== null) {
    assert.equal(seenIds.has(idm[1]), false, `Duplicate DOM id "${idm[1]}" in ${page.file}`);
    seenIds.add(idm[1]);
  }

  // Collect local asset paths (excluding Vercel edge-injected /_vercel/* endpoints)
  const assetRx = /\b(?:src|srcset|href)="(\/[^"#?]+)"/g;
  let am;
  while ((am = assetRx.exec(html)) !== null) {
    const p = am[1];
    if (!p.startsWith("/_vercel/") && /\.(css|js|svg|png|jpg|jpeg|webp|avif|webmanifest|xml|txt)$/i.test(p)) {
      referencedLocalAssets.add(p);
    }
  }

  // Footer author + family cross-links
  assertFooterCrossLinks(html, page.file);

  // Parse JSON-LD @graph
  const ldRx = /<script\s+type="application\/ld\+json">([\s\S]*?)<\/script>/gi;
  const ldMatches = [...html.matchAll(ldRx)];
  assert.equal(ldMatches.length, 1, `Expected 1 JSON-LD script in ${page.file}`);
  const parsedLd = JSON.parse(ldMatches[0][1]);
  assert.ok(Array.isArray(parsedLd["@graph"]), `Expected @graph array in ${page.file}`);

  const types = new Set(parsedLd["@graph"].map((n) => n["@type"]));
  for (const reqType of ["WebSite", "Person", "SoftwareApplication", "WebPage"]) {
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

  const person = parsedLd["@graph"].find((n) => n["@type"] === "Person");
  assert.equal(person.name, "Yashashwi Singhania");
  assert.equal(person.url, "https://yashashwi.me");
  assert.deepEqual(person.sameAs, [
    "https://yashashwi.me",
    "https://github.com/yashashwi-s"
  ]);

  const software = parsedLd["@graph"].find((n) => n["@type"] === "SoftwareApplication");
  assert.equal(
    software.operatingSystem,
    "macOS 14.0 or later",
    `OperatingSystem mismatch in JSON-LD of ${page.file}`
  );
  assert.equal(software.offers.availability, "https://schema.org/PreOrder", `Missing PreOrder availability in ${page.file}`);

  // 1:1 FAQPage match (questions and answers)
  if (page.hasFaq) {
    const faqNode = parsedLd["@graph"].find((n) => n["@type"] === "FAQPage");
    assert.ok(faqNode && Array.isArray(faqNode.mainEntity), `Missing FAQPage mainEntity in ${page.file}`);
    const ldQuestions = faqNode.mainEntity.map((q) => decodeHtmlEntities(q.name));
    const ldAnswers = faqNode.mainEntity.map((q) => decodeHtmlEntities(q.acceptedAnswer.text));

    const detailRx = /<details\b[^>]*>\s*<summary>([\s\S]*?)<\/summary>\s*<div class="faq-body">([\s\S]*?)<\/div>\s*<\/details>/gi;
    const domItems = [...html.matchAll(detailRx)];

    assert.equal(domItems.length, page.expectedFaqCount, `Expected ${page.expectedFaqCount} FAQs in ${page.file}, got ${domItems.length}`);
    assert.equal(domItems.length, ldQuestions.length, `FAQ count mismatch in ${page.file}`);
    for (let i = 0; i < domItems.length; i += 1) {
      assert.equal(decodeHtmlEntities(domItems[i][1]), ldQuestions[i], `FAQ question mismatch at ${i} in ${page.file}`);
      assert.equal(decodeHtmlEntities(domItems[i][2]), ldAnswers[i], `FAQ answer mismatch at ${i} in ${page.file}`);
    }
  }
}
pass("All 13 indexable HTML pages passed Smart App Banner, dual theme-color, SEO, macOS 14.0+ JSON-LD, Article/BreadcrumbList, footer cross-links, and 1:1 FAQ checks");

// 7. Verify 404.html (noindex, excludes Smart App Banner, has footer cross-links)
const notFoundHtml = fs.readFileSync(path.join(__dirname, "404.html"), "utf8");
assert.equal(notFoundHtml.includes('<meta name="robots" content="noindex, follow">'), true, "404.html missing noindex, follow");
assert.equal(notFoundHtml.includes("apple-itunes-app"), false, "404.html must exclude Apple Smart App Banner");
assert.equal(/<script\b[^>]*\bsrc=["']https?:\/\//i.test(notFoundHtml), false, "External script in 404.html");
assertFooterCrossLinks(notFoundHtml, "404.html");
pass("404.html verified: noindex, excludes Smart App Banner, zero external scripts, standardized footer cross-links");

// 8. Homepage dual-theme screenshots, WebP heroes, macOS 14 Universal copy, 12 built-in formats, 41 MB/17 MB, honest 500k numbers, and sentence-case headings
const indexHtml = fs.readFileSync(path.join(__dirname, "index.html"), "utf8");
assert.equal(indexHtml.includes("/assets/screenshot-light.webp"), true, "index.html missing screenshot-light.webp");
assert.equal(indexHtml.includes("/assets/screenshot-light.png"), true, "index.html missing screenshot-light.png");
assert.equal(/screenshot-dark[^"]*\.webp/.test(indexHtml), true, "index.html missing dark WebP hero");
assert.equal(indexHtml.includes(".avif"), false, "index.html should not reference grid AVIF heroes (they fail to decode in some browsers)");
assert.equal(indexHtml.includes("Your music library, back on your Mac."), true, "index.html missing expected hero H1");
assert.equal(indexHtml.includes("Coming soon to the Mac App Store"), true, "index.html missing Coming soon to the Mac App Store CTA");
assert.equal(indexHtml.includes("macOS 14 Sonoma+ Universal (Apple Silicon &amp; Intel)"), true, "index.html missing macOS 14 Sonoma+ Universal copy");
assert.equal(indexHtml.includes("41 MB installed (17 MB download)"), true, "index.html missing 41 MB installed (17 MB download) size copy");
assert.equal(indexHtml.includes("12 built-in formats"), true, "index.html missing 12 built-in formats copy");
assert.equal(indexHtml.includes("20.1 ms"), true, "index.html missing 20.1 ms cold open 500k metric");
assert.equal(indexHtml.includes("0.55 ms"), true, "index.html missing 0.55 ms median broad search 500k metric");
assert.equal(indexHtml.includes("18.8 MiB"), true, "index.html missing 18.8 MiB steady footprint 500k metric");
assert.equal(indexHtml.includes("Mac App Store (free)"), true, "index.html missing sentence-case Mac App Store (free)");
assert.equal(indexHtml.includes("Supported formats"), true, "index.html missing sentence-case Supported formats");
pass("Homepage hero headline, WebP+PNG dual-theme shots, macOS 14 Sonoma+ Universal copy, 12 built-in formats, 41 MB/17 MB size, honest 500k metrics, and sentence-case headings verified");

// 9. Privacy, FAQ, Support, Changelog, Press Kit, and llms.txt checks
const privacyHtml = fs.readFileSync(path.join(__dirname, "privacy.html"), "utf8");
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

const faqHtml = fs.readFileSync(path.join(__dirname, "faq.html"), "utf8");
for (const term of ["offline by default", "Last.fm", "ListenBrainz", "output picker", "Universal binary", "macOS 14.0 Sonoma", "12 built-in formats", "41 MB installed", "20.1 ms", "18.8 MiB"]) {
  assert.equal(faqHtml.toLowerCase().includes(term.toLowerCase()), true, `faq.html missing required disclosure: ${term}`);
}

const supportHtml = fs.readFileSync(path.join(__dirname, "support.html"), "utf8");
assert.equal(supportHtml.includes("Common keyboard shortcuts"), true, "support.html missing 'Common keyboard shortcuts' heading");
assert.equal(supportHtml.includes("Help ▸ Keyboard Shortcuts"), true, "support.html missing Help menu shortcut catalog note");
assert.equal(supportHtml.includes("Help ▸ Report a Bug"), true, "support.html missing in-app local diagnostics export note");
assert.equal(supportHtml.includes("mailto:yashashwisinghania@gmail.com"), true, "support.html missing mailto:yashashwisinghania@gmail.com");
assert.equal(supportHtml.includes('<span class="kbd-group">'), true, "support.html missing .kbd-group wrapper");
const requiredShortcuts = [
  "⌘N", "⌥⌘N", "⇧⌘N", "⌘T", "⌘W", "⌘F", "⌘K", "⌘L",
  "⌥⌘S", "⇧⌘B", "⌘I", "⌥⌘I", "⇧⌘T", "⇧⌘H",
  "Space", "⌥⌘P", "⌘→", "⌘←", "⌘0..5", "[", "]", "\\", "⌘?", "⌘/"
];
for (const key of requiredShortcuts) {
  assert.equal(supportHtml.includes(`<kbd>${key}</kbd>`), true, `Missing ShortcutCatalog key <kbd>${key}</kbd> in support.html`);
}

const changelogHtml = fs.readFileSync(path.join(__dirname, "changelog.html"), "utf8");
for (const term of ["1.0.0", "12 built-in formats", "New Music Inbox", "Spectrogram", "Portable", "500,000", "macOS 14", "41 MB", "17 MB", "0.95 s", "304 MiB", "Hog Mode", "DoP v1.1", ".sktagbak", "⌘K", "collapsible sidebar", "Grouping-aware", "Report a Bug"]) {
  assert.equal(changelogHtml.toLowerCase().includes(term.toLowerCase()), true, `changelog.html missing release note item: ${term}`);
}

const pressKitHtml = fs.readFileSync(path.join(__dirname, "press-kit.html"), "utf8");
for (const term of [
  "/assets/sonokeep-icon.png",
  "/assets/screenshot-dark.png",
  "/assets/screenshot-light.png",
  "Apache-2.0",
  "macOS 14.0 Sonoma",
  "12 built-in formats",
  "41 MB installed (17 MB download)",
  "20.1 ms",
  "18.8 MiB",
  "mailto:yashashwisinghania@gmail.com",
  "https://yashashwi.me"
]) {
  assert.equal(pressKitHtml.includes(term), true, `press-kit.html missing required asset/info: ${term}`);
}

const llmsTxt = fs.readFileSync(path.join(__dirname, "llms.txt"), "utf8");
for (const page of HTML_PAGES) {
  assert.equal(llmsTxt.includes(page.canonical), true, `llms.txt missing canonical URL ${page.canonical}`);
}
for (const term of ["Yashashwi Singhania", "https://yashashwi.me", "yashashwisinghania@gmail.com", "Apache-2.0", "macOS 14.0 Sonoma", "12 built-in formats", "41 MB", "17 MB", "20.1 ms", "18.8 MiB"]) {
  assert.equal(llmsTxt.includes(term), true, `llms.txt missing required detail: ${term}`);
}
pass("privacy.html, faq.html, support.html (24 shortcuts + local diagnostics), changelog.html, press-kit.html, and llms.txt verified");

// 10. Compare & Features honesty, scroll ARIA, unified sample-rate wording, and 1-click guide links
const compareHtml = fs.readFileSync(path.join(__dirname, "compare.html"), "utf8");
const featuresHtml = fs.readFileSync(path.join(__dirname, "features.html"), "utf8");
assert.equal(
  compareHtml.includes('role="region" aria-label="Feature matrix, scrolls horizontally"'),
  true,
  "compare.html missing scroll region ARIA"
);
assert.equal(compareHtml.includes("Partial (Lossless)"), true, "compare.html missing Apple Music Partial (Lossless)");
assert.equal(compareHtml.includes("Not documented"), true, "compare.html missing Not documented for unverified rival claims");
for (const rival of ["Vespertine", "Trove", "Sonora HiFi", "https://vespertineapp.com/", "https://www.troveplayer.com/", "https://sonora-hifi.com/"]) {
  assert.equal(compareHtml.includes(rival), true, `compare.html missing required rival or primary source URL: ${rival}`);
}
assert.equal(compareHtml.includes("Up to 384 kHz PCM and DSD128 DoP"), true, "compare.html missing unified sample-rate wording");
assert.equal(featuresHtml.includes("Up to 384 kHz PCM and DSD128 DoP"), true, "features.html missing unified sample-rate wording");
for (const guidePath of [
  "/guides/bit-perfect-mac",
  "/guides/hog-mode-explained",
  "/guides/dsd-dop-mac",
  "/guides/musicbee-alternatives-mac",
  "/guides/sonokeep-vs-swinsian-doppler-colibri"
]) {
  assert.equal(featuresHtml.includes(`href="${guidePath}"`), true, `features.html missing 1-click guide link ${guidePath}`);
}
pass("compare.html and features.html verified for scroll ARIA, rival honesty, unified sample-rate wording, and 1-click guide index");

// 11. Verify vercel.json, robots.txt, sitemap.xml (all 13 URLs), site.webmanifest, and all local assets
const vercel = JSON.parse(fs.readFileSync(path.join(__dirname, "vercel.json"), "utf8"));
assert.equal(vercel.cleanUrls, true, "vercel.json must keep cleanUrls: true");
assert.equal(vercel.trailingSlash, false, "vercel.json must keep trailingSlash: false");
const headerSources = new Set((vercel.headers || []).map((h) => h.source));
assert.equal(headerSources.has("/llms.txt"), true, "vercel.json missing /llms.txt header rule");
assert.equal(headerSources.has(`/${INDEXNOW_FILE}`), true, `vercel.json missing /${INDEXNOW_FILE} header rule`);

const robots = fs.readFileSync(path.join(__dirname, "robots.txt"), "utf8");
assert.ok(robots.includes("Allow: /"), "robots.txt missing Allow: /");
assert.ok(robots.includes("Sitemap: https://sonokeep.com/sitemap.xml"), "robots.txt missing sitemap declaration");

const sitemap = fs.readFileSync(path.join(__dirname, "sitemap.xml"), "utf8");
const locMatches = sitemap.match(/<loc>[^<]+<\/loc>/g) || [];
assert.equal(locMatches.length, HTML_PAGES.length, `Expected ${HTML_PAGES.length} URLs in sitemap.xml, got ${locMatches.length}`);
for (const page of HTML_PAGES) {
  assert.ok(sitemap.includes(`<loc>${page.canonical}</loc>`), `sitemap.xml missing URL ${page.canonical}`);
}
assert.ok(sitemap.includes("<lastmod>2026-12-06</lastmod>"), "sitemap.xml missing <lastmod>2026-12-06</lastmod>");
assert.ok(sitemap.includes("<image:image>"), "sitemap.xml missing image:image tags");

const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, "site.webmanifest"), "utf8"));
assert.ok(Array.isArray(manifest.icons) && manifest.icons.length >= 4, "site.webmanifest icons missing");
assert.ok(manifest.description.includes("macOS 14"), "site.webmanifest missing macOS 14 Universal description");
for (const icon of manifest.icons) {
  referencedLocalAssets.add(icon.src);
}

for (const assetUrl of referencedLocalAssets) {
  const localPath = path.join(__dirname, assetUrl.replace(/^\//, ""));
  assert.ok(fs.existsSync(localPath), `Missing referenced local asset: ${assetUrl}`);
  assert.ok(fs.statSync(localPath).size > 0, `Empty referenced local asset: ${assetUrl}`);
}
pass(`vercel.json, robots.txt, sitemap.xml (${HTML_PAGES.length} pages), site.webmanifest, and all ${referencedLocalAssets.size} referenced local assets verified`);

// 12. Lean payload budget check
const coreBuf = Buffer.concat([
  fs.readFileSync(path.join(__dirname, "index.html")),
  fs.readFileSync(path.join(__dirname, "styles.css")),
  fs.readFileSync(path.join(__dirname, "app.js"))
]);
const coreBytes = coreBuf.length;
const coreGzipBytes = gzipSync(coreBuf).length;
console.log(
  `INFO: Core homepage payload (index.html + styles.css + app.js) = ${(coreBytes / 1024).toFixed(1)} KB uncompressed / ${(coreGzipBytes / 1024).toFixed(1)} KB gzipped`
);
assert.ok(coreBytes < 50 * 1024, `Core raw payload exceeded 50 KB: ${coreBytes}`);
assert.ok(coreGzipBytes < 12 * 1024, `Core gzipped payload exceeded 12 KB: ${coreGzipBytes}`);
pass("Core homepage HTML+CSS+JS payload ultra-lean (under 50 KB raw / 12 KB gzipped)");

console.log(`\nALL ${checksPassed} CHECKS PASSED.`);
