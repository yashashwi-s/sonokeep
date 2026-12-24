#!/bin/bash
# The small version of a clip, and its cover: preview.sh CLIP.mp4 NAME FOLDER [SECOND OF THE COVER]
set -euo pipefail
cp "$1" "$3/$2.mp4"
ffmpeg -v error -y -i "$1" -c:v libx264 -preset faster -b:v 3M -vf scale=720:-2 -c:a aac -b:a 160k -movflags +faststart "$3/$2-preview.mp4" &
ffmpeg -v error -y -ss "${4:-0}" -i "$1" -frames:v 1 -q:v 2 "$3/$2-cover.jpg" & wait
