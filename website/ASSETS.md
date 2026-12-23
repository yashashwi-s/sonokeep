# Website assets

The three listening-room tracks are original synthesizer recordings for this demo. The artist and record names are fictional. Audio loads only after a listener presses play. `src/data/waveforms.json` contains the amplitude envelopes in playback order, keyed by filename.

The record sleeves combine custom typography, textures and color separations with the following Unsplash photography. The background and artwork are served locally, not hotlinked.

| Asset | Original photograph |
| --- | --- |
| Dunes | https://images.unsplash.com/photo-1513569771920-c9e1d31714af |
| Solstice | https://images.unsplash.com/photo-1519681393784-d120267933ba |
| Undertow | https://images.unsplash.com/photo-1518837695005-2083093ee35b |
| Offset | https://images.unsplash.com/photo-1511818966892-d7d671e672a2 |

Inter and Instrument Serif Italic are self-hosted Latin WOFF2 builds from Fontsource. Their SIL Open Font Licenses are included in `public/fonts`.

## Yours

The 46.5-second silent launch film combines app UI renders, Mac screenshots and iOS simulator captures. The album transfer is a motion graphic. Generate the streams and covers with `sh scripts/film.sh` (FFmpeg and ImageMagick). Run `node scripts/studio.mjs` to crop app captures for the site. Both scripts accept an optional source directory. Keep the English captions and chapter times in sync with the master. The widescreen preview plays when visible, subject to reduced-motion and data preferences. The full player opens the portrait cut on phones.

## Needle Drop (archived links)

The 40-second film uses the 1024px SonoKeep press icon, Mac app captures, and iPhone and iPad simulator captures. Mobile and desktop H.264 versions are served from `public/film` with a still and English sound captions. The original score uses CC0 percussion, piano, brass and strings from [VCSL](https://github.com/sgossner/VCSL) and [VSCO 2 CE](https://github.com/sgossner/VSCO-2-CE). The device galleries use WebP copies of the same app captures in `public/screens`. The demo player keeps the selected local file in the browser via an object URL.

## Web previews

Run `node scripts/previews.mjs` from the website directory after updating screenshots or record artwork. It uses Sharp from the Next.js install to regenerate the small WebP files in `public/previews`. Keep the full-size captures for zoom and press downloads. The homepage loads nearby device previews ahead of selection. The Tags and Classical views use screenshots 03 and 05 from the Mac press kit. The Mac backdrop uses a 1440 × 800 crop of the same ocean photograph as Undertow, with no sleeve lettering.


## Comparison pages

The facts and recommendations live in `src/data/compare.ts` and `src/data/decisions.ts`. Run `node scripts/comparisons.mjs` from this directory on Node 22.18+ to refresh the sitemap and link directory. Pass `--cards` to regenerate the 1200 × 630 JPEGs in `public/social` with Chrome and playwright-core. You can point `PLAYWRIGHT_CORE` to its installed index.mjs. The images are static assets and the production build needs no browser. Update the expected roster in `verify.mjs` if players change, then run `npm run build && npm run verify`.
