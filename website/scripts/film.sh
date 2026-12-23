#!/bin/sh
# Source folder contains the Yours masters and covers. Keep the inline versions light.
set -eu
cd "$(dirname "$0")/.."
root=${1:-"$HOME/Movies/SonoKeep - Yours"}
cp "$root/SonoKeep - Yours - web.mp4" public/film/yours.mp4
encode() {
  nice -n 15 ffmpeg -v error -y -threads 2 -i "$root/SonoKeep - Yours - $1.mp4" -an -vf "fps=30,scale=$2:-2:flags=lanczos" -c:v libx264 -preset fast -threads 3 -crf "$3" -pix_fmt yuv420p -g 60 -movflags +faststart "public/film/$4.mp4"
}
encode wide 640 25 yours-640
encode wide 1024 25 yours-1024
encode tall 720 21 yours-portrait
encode teaser 720 21 yours-teaser
for shape in wide tall; do
  magick "$root/SonoKeep - Cover - $shape.png" -resize 1024x -quality 85 "public/film/yours-$shape.webp"
done
