// The social pictures of the single comparisons. Run from website/ after
// `npm run build`, when a player or the title of a page has changed.
import { mkdir, readFile, readdir } from "node:fs/promises";
import { createRequire } from "node:module";

const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT || "playwright");
const text = html => html.replaceAll("&amp;", "&").replaceAll("&#x27;", "'");
const pages = [];
for (const file of (await readdir("out/compare")).filter(name => name.endsWith(".html"))) {
  const [, name, label] = /<title>SonoKeep vs (.+?) \| (.+?)<\/title>/.exec(await readFile("out/compare/" + file, "utf8"));
  pages.push({ name: text(name), label: text(label), file: file.slice(0, -5) });
}

const asset = async (path, mime = "image/webp") =>
  `data:${mime};base64,${(await readFile("public/" + path)).toString("base64")}`;
const browser = await chromium.launch(process.env.CHANNEL ? { channel: process.env.CHANNEL } : {});
try {
  await mkdir("public/social", { recursive: true });
  const canvas = await browser.newPage({ viewport: { width: 1200, height: 630 } });
  await canvas.setContent(`<!doctype html><style>
    @font-face{font-family:Inter;src:url("${await asset("fonts/inter.woff2", "font/woff2")}");font-weight:100 900}
    @font-face{font-family:Instrument;src:url("${await asset("fonts/instrument-italic.woff2", "font/woff2")}")}
    html{height:100%} body{box-sizing:border-box;height:100%;overflow:hidden;margin:0;padding:65px 70px;background:#111 url("${await asset("records/dunes.webp")}") center/cover;color:#fffaf1;font:520 32px Inter;letter-spacing:-.045em}
    header{display:flex;align-items:center;gap:8px} img{margin-left:-8px}
    h1{font:550 100px/1 Inter;letter-spacing:-.07em;margin:52px 0 0}
    em{color:#ff794c;font:112px/1.08 Instrument;letter-spacing:-.025em;display:block;width:max-content}
    p{font-size:32px;font-weight:600;letter-spacing:-.03em;position:absolute;bottom:80px;margin:0}
    small{font-size:25px;letter-spacing:-.02em;position:absolute;bottom:40px;opacity:.82}
    aside{position:absolute;right:-164px;top:-6px;width:644px;height:644px;background:url("${await asset("records/vinyl.webp")}") center/cover;border-radius:50%;box-shadow:0 0 0 1px #fff5,0 20px 80px #0008;display:grid;place-items:center}
    aside img{margin:0;width:41%;transform:rotate(-14deg)}
  </style><header><img width="71" height="71" src="${await asset("assets/sonokeep-icon-128.png", "image/png")}">SonoKeep</header>
  <h1>SonoKeep vs<em></em></h1><p></p><small>Free on the Mac App Store</small><aside><img src="${await asset("social/label.svg", "image/svg+xml")}"></aside>`);
  await canvas.evaluate(() => document.fonts.ready);
  for (const { name, label, file } of pages) {
    await canvas.evaluate(async ({ name, label }) => {
      const title = document.querySelector("em");
      title.textContent = name;
      title.style.fontSize = "112px";
      document.querySelector("p").textContent = label;
      await document.fonts.ready;
      if (title.offsetWidth > 615) title.style.fontSize = 112 * 615 / title.offsetWidth + "px";
    }, { name, label });
    await canvas.screenshot({ path: "public/social/" + file + ".jpg", quality: 91 });
  }
} finally { await browser.close(); }
