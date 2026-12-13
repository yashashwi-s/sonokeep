// Static export has no image server. Keep the large screenshots for zoom and press.
import { mkdir, readdir } from "node:fs/promises";
import sharp from "sharp";

const out = "public/previews";
await mkdir(out, { recursive: true });
async function preview(source, name, width, quality) {
  await sharp("public/" + source).resize({ width, withoutEnlargement: true })
    .webp({ quality, effort: 6 }).toFile(out + "/" + name + ".webp");
}

for (const file of await readdir("public/screens")) {
  if (!file.endsWith(".webp")) continue;
  const name = file.slice(0, -5);
  const { width } = await sharp("public/screens/" + file).metadata();
  await preview("screens/" + file, name, width === 828 ? 384 : 960, 88);
}
for (const theme of ["light", "dark"]) {
  await preview("assets/screenshot-" + theme + ".png", "mac-" + theme, 640, 85);
}
for (const record of ["solstice", "undertow", "offset"]) {
  await preview("records/" + record + ".webp", record, 480, 78);
}
await preview("records/vinyl.webp", "vinyl", 512, 79);
await preview("records/dunes.webp", "dunes", 1440, 79);
