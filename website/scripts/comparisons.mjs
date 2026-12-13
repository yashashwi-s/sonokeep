// Run from website/ with Node 22.18+ after changing the comparison roster.
// Pass --cards to refresh the checked-in JPEGs (requires playwright-core and Chrome).
import { readFile, writeFile, mkdir } from "node:fs/promises";
import { RIVALS, comparisonPath } from "../src/data/compare.ts";
import { DECISIONS } from "../src/data/decisions.ts";

const site = "https://sonokeep.com";
const pages = RIVALS.map(({ id, name }) => ({
  title: "SonoKeep vs " + name, url: site + comparisonPath(id),
  label: DECISIONS[id].focus, file: comparisonPath(id).split("/").pop(),
}));
const sitemap = (await readFile("public/sitemap.xml", "utf8")).replace(/  <url>\s*<loc>https:\/\/sonokeep\.com\/compare\/sonokeep-vs-[^<]+<\/loc>[\s\S]*?<\/url>\n/g, "");
await writeFile("public/sitemap.xml", sitemap.replace("</urlset>", pages.map(page =>
  `  <url>\n    <loc>${page.url}</loc>\n    <lastmod>2026-12-13</lastmod>\n  </url>\n`
).join("") + "</urlset>"));
const llms = (await readFile("public/llms.txt", "utf8")).replace(/## Individual comparisons\n[\s\S]*?## Author/, "## Author");
await writeFile("public/llms.txt", llms.replace("## Author", "## Individual comparisons\n\n" +
  pages.map(page => `- [${page.title}](${page.url}): ${page.label}`).join("\n") + "\n\n## Author"));

if (process.argv.includes("--cards")) {
  const { chromium } = await import(process.env.PLAYWRIGHT_CORE || "playwright-core");
  const asset = async (path, mime = "image/webp") =>
    `data:${mime};base64,${(await readFile("public/" + path)).toString("base64")}`;
  const browser = await chromium.launch({channel: "chrome"});
  try {
    await mkdir("public/social", {recursive:true});
    const canvas = await browser.newPage({viewport:{width:1200,height:630}});
    await canvas.setContent(`<!doctype html><style>
      @font-face{font-family:Inter;src:url("${await asset("fonts/inter.woff2","font/woff2")}") }
      @font-face{font-family:Instrument;src:url("${await asset("fonts/instrument-italic.woff2","font/woff2")}") }
      body{overflow:hidden;margin:0;padding:65px 70px;background:#111 url("${await asset("records/dunes.webp")}") center/cover;color:#fffaf1;font:520 32px Inter;letter-spacing:-.045em}
      header{display:flex;align-items:center;gap:8px} img{margin-left:-8px}
      h1{font:550 100px/1 Inter;letter-spacing:-.07em;margin:65px 0 0}
      em{color:#ff794c;font:112px/1.08 Instrument;letter-spacing:-.025em;display:block;width:max-content}
      p{font-size:27px;letter-spacing:-.026em;position:absolute;bottom:44px}
      aside{position:absolute;right:-164px;top:-6px;width:644px;height:644px;background:url("${await asset("records/vinyl.webp")}") center/cover;border-radius:50%;box-shadow:0 0 0 1px #fff5,0 20px 80px #0008;display:grid;place-items:center}
      aside img{margin:0;width:41%;transform:rotate(-14deg)}
    </style><header><img width="71" height="71" src="${await asset("assets/sonokeep-icon-128.png","image/png")}">SonoKeep</header>
    <h1>SonoKeep vs<em>Apple Music</em></h1><p></p><aside><img src="${await asset("social/label.svg","image/svg+xml")}"></aside>`);
    await canvas.evaluate(()=>document.fonts.ready);
    for (const entry of pages) {
      await canvas.evaluate(({ title, label }) => {
        const name = document.querySelector("em");
        name.textContent = title.slice("SonoKeep vs ".length);
        name.style.fontSize = "112px";
        if (name.offsetWidth > 615) name.style.fontSize = 112 * 615 / name.offsetWidth + "px";
        document.querySelector("p").textContent = label;
      }, entry);
      await canvas.screenshot({path: "public/social/" + entry.file + ".jpg", quality: 91});
    }
  } finally { await browser.close(); }
}
