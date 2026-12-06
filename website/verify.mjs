import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { gzipSync } from "node:zlib";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const HTML_PAGES = [
  { file: "index.html", canonical: "https://sonokeep.com/", subpage: false, hasFaq: true, expectedFaqCount: 6 },
  { file: "features.html", canonical: "https://sonokeep.com/features", subpage: true, hasFaq: false },
  { file: "compare.html", canonical: "https://sonokeep.com/compare", subpage: true, hasFaq: false },
  { file: "faq.html", canonical: "https://sonokeep.com/faq", subpage: true, hasFaq: true, expectedFaqCount: 12 },
  { file: "support.html", canonical: "https://sonokeep.com/support", subpage: true, hasFaq: false },
  { file: "privacy.html", canonical: "https://sonokeep.com/privacy", subpage: true, hasFaq: false }
];

const TEXT_FILES = [
  ...HTML_PAGES.map((p) => p.file),
  "styles.css",
  "app.js",
  "favicon.svg",
  "robots.txt",
  "sitemap.xml",
  "site.webmanifest"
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

// 1. No forbidden llms files or unused old assets
for (const forbidden of [
  "llms.txt",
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
pass("No llms.txt, llms-full.txt, or 3 removed unused screenshot assets present");

// 2. Zero em dashes (\u2014), zero en dashes (\u2013), and zero Fadeo references across all text files
for (const rel of TEXT_FILES) {
  const content = fs.readFileSync(path.join(__dirname, rel), "utf8");
  assert.equal(content.includes("\u2014"), false, `Em dash found in ${rel}`);
  assert.equal(content.includes("\u2013"), false, `En dash found in ${rel}`);
  assert.equal(/fadeo/i.test(content), false, `Fadeo reference found in ${rel}`);
}
pass("Zero em dashes, zero en dashes, and zero Fadeo links across all text assets");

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
assert.equal(css.includes("--ink-subtle: #6b6e75;"), true, "Missing light muted contrast token #6b6e75");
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

// 6. Inspect every HTML page
const referencedLocalAssets = new Set();

for (const page of HTML_PAGES) {
  const html = fs.readFileSync(path.join(__dirname, page.file), "utf8");

  // No external CDN stylesheets or scripts
  assert.equal(/<script\b[^>]*\bsrc=["']https?:\/\//i.test(html), false, `External script CDN tag in ${page.file}`);
  assert.equal(/<link\b[^>]*rel=["']stylesheet["'][^>]*href=["']https?:\/\//i.test(html), false, `External CSS CDN tag in ${page.file}`);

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
  assert.equal(html.includes('/assets/sonokeep-icon-128.png'), true, `Missing real SonoKeep icon in ${page.file}`);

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

  // Collect local asset paths
  const assetRx = /\b(?:src|href)="(\/[^"#?]+)"/g;
  let am;
  while ((am = assetRx.exec(html)) !== null) {
    const p = am[1];
    if (/\.(css|js|svg|png|jpg|jpeg|webp|webmanifest|xml|txt)$/i.test(p)) {
      referencedLocalAssets.add(p);
    }
  }

  // Footer author + required links
  assert.equal(html.includes('class="author-link" href="https://yashashwi.me"'), true, `Missing ununderlined author-link in ${page.file}`);
  assert.equal(html.includes('href="https://tryarras.tech"'), true, `Missing Arras footer link in ${page.file}`);
  assert.equal(html.includes('href="https://github.com/yashashwi-s/sonokeep"'), true, `Missing GitHub footer link in ${page.file}`);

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

  const person = parsedLd["@graph"].find((n) => n["@type"] === "Person");
  assert.equal(person.name, "Yashashwi Singhania");
  assert.equal(person.url, "https://yashashwi.me");
  assert.deepEqual(person.sameAs, [
    "https://yashashwi.me",
    "https://github.com/yashashwi-s"
  ]);

  const software = parsedLd["@graph"].find((n) => n["@type"] === "SoftwareApplication");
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
pass("All 6 HTML pages passed dual theme-color, fixed theme ARIA, SEO, single H1, unique IDs, PreOrder, clean sameAs, and 1:1 FAQPage Q&A checks");

// 7. Homepage dual-theme screenshots, lazy dark shot, and sentence-case headings
const indexHtml = fs.readFileSync(path.join(__dirname, "index.html"), "utf8");
assert.equal(indexHtml.includes('/assets/screenshot-light.png'), true, "index.html missing screenshot-light.png");
assert.equal(/class="shot-dark"[^>]*loading="lazy"/i.test(indexHtml), true, "index.html missing loading=\"lazy\" on .shot-dark");
assert.equal(indexHtml.includes("The Mac library for music you own."), true, "index.html missing expected hero H1");
assert.equal(indexHtml.includes("Mac App Store (free)"), true, "index.html missing sentence-case Mac App Store (free)");
assert.equal(indexHtml.includes("Supported formats"), true, "index.html missing sentence-case Supported formats");
pass("Homepage hero headline, lazy dark screenshot, and sentence-case headings verified");

// 8. Privacy & FAQ honesty checks
const privacyHtml = fs.readFileSync(path.join(__dirname, "privacy.html"), "utf8");
for (const term of [
  "Optional connected features",
  "Last.fm",
  "ListenBrainz",
  "MusicBrainz",
  "Discogs",
  "Cover Art Archive",
  "LRCLIB",
  "Bonjour",
  "SSDP"
]) {
  assert.equal(privacyHtml.includes(term), true, `privacy.html missing required disclosure term: ${term}`);
}
const faqHtml = fs.readFileSync(path.join(__dirname, "faq.html"), "utf8");
for (const term of ["offline by default", "Last.fm", "ListenBrainz", "output picker"]) {
  assert.equal(faqHtml.toLowerCase().includes(term.toLowerCase()), true, `faq.html missing honest network disclosure: ${term}`);
}
pass("privacy.html and faq.html optional connected feature disclosures verified");

// 9. Compare & Features honesty, scroll region ARIA, and sample-rate consistency
const compareHtml = fs.readFileSync(path.join(__dirname, "compare.html"), "utf8");
const featuresHtml = fs.readFileSync(path.join(__dirname, "features.html"), "utf8");
assert.equal(
  compareHtml.includes('role="region" aria-label="Feature matrix, scrolls horizontally"'),
  true,
  "compare.html missing scroll region ARIA"
);
assert.equal(compareHtml.includes("Partial (Lossless)"), true, "compare.html missing Apple Music Partial (Lossless)");
assert.equal(compareHtml.includes("Not documented"), true, "compare.html missing Not documented for unverified rival claims");
assert.equal(compareHtml.includes("Up to 384 kHz PCM and DSD128 DoP"), true, "compare.html missing unified sample-rate wording");
assert.equal(featuresHtml.includes("Up to 384 kHz PCM and DSD128 DoP"), true, "features.html missing unified sample-rate wording");
pass("compare.html and features.html verified for scroll ARIA, rival honesty, and unified sample-rate wording");

// 10. Support page shortcuts completeness, wording, and kbd-group
const supportHtml = fs.readFileSync(path.join(__dirname, "support.html"), "utf8");
assert.equal(supportHtml.includes("Common keyboard shortcuts"), true, "support.html missing 'Common keyboard shortcuts' heading");
assert.equal(supportHtml.includes("Help ▸ Keyboard Shortcuts"), true, "support.html missing Help menu shortcut catalog note");
assert.equal(supportHtml.includes('<span class="kbd-group">'), true, "support.html missing .kbd-group wrapper");
const requiredShortcuts = [
  "⌘N", "⌥⌘N", "⇧⌘N", "⌘T", "⌘W", "⌘F", "⌘K", "⌘L",
  "⌥⌘S", "⇧⌘B", "⌘I", "⌥⌘I", "⇧⌘T", "⇧⌘H",
  "Space", "⌥⌘P", "⌘→", "⌘←", "⌘0..5", "[", "]", "\\", "⌘?", "⌘/"
];
for (const key of requiredShortcuts) {
  assert.equal(supportHtml.includes(`<kbd>${key}</kbd>`), true, `Missing ShortcutCatalog key <kbd>${key}</kbd> in support.html`);
}
pass(`support.html verified (${requiredShortcuts.length} common shortcuts, kbd-group wrappers, Help catalog note)`);

// 11. Verify robots.txt, sitemap.xml, site.webmanifest, and all local assets
const robots = fs.readFileSync(path.join(__dirname, "robots.txt"), "utf8");
assert.ok(robots.includes("Sitemap: https://sonokeep.com/sitemap.xml"), "robots.txt missing sitemap declaration");

const sitemap = fs.readFileSync(path.join(__dirname, "sitemap.xml"), "utf8");
for (const page of HTML_PAGES) {
  assert.ok(sitemap.includes(`<loc>${page.canonical}</loc>`), `sitemap.xml missing URL ${page.canonical}`);
}
assert.ok(sitemap.includes("<image:image>"), "sitemap.xml missing image:image tags");
assert.ok(sitemap.includes("<lastmod>"), "sitemap.xml missing lastmod tags");

const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, "site.webmanifest"), "utf8"));
assert.ok(Array.isArray(manifest.icons) && manifest.icons.length >= 4, "site.webmanifest icons missing");
for (const icon of manifest.icons) {
  referencedLocalAssets.add(icon.src);
}

for (const assetUrl of referencedLocalAssets) {
  const localPath = path.join(__dirname, assetUrl.replace(/^\//, ""));
  assert.ok(fs.existsSync(localPath), `Missing referenced local asset: ${assetUrl}`);
  assert.ok(fs.statSync(localPath).size > 0, `Empty referenced local asset: ${assetUrl}`);
}
pass(`robots.txt, sitemap.xml (6 pages), site.webmanifest, and all ${referencedLocalAssets.size} referenced local assets verified`);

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
