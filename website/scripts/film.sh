#!/bin/sh
# Produce inline, silent versions of the complete launch film. Keep the original
# 30 fps and put the MP4 index first so playback can start on a partial response.
set -eu
cd "$(dirname "$0")/.."
for width in 640 1024; do
  ffmpeg -hide_banner -loglevel error -y -i public/film/needle-drop.mp4 \
    -an -vf "scale=$width:-2:flags=lanczos" -c:v libx264 -preset slow -crf 25 \
    -pix_fmt yuv420p -g 60 -movflags +faststart "public/film/inline-$width.mp4"
done
# A still with all three devices for motion preferences and blocked autoplay.
ffmpeg -hide_banner -loglevel error -ss 36.8 -i public/film/needle-drop.mp4 \
  -frames:v 1 -vf scale=1024:-2 -f image2pipe -vcodec png - | \
  node -e 'process.stdin.pipe(require("sharp")().webp({quality:84})).pipe(process.stdout)' > public/film/still.webp
