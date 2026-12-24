#!/bin/bash
# The cover picture of a film: one of its own frames, 1080 by 1920.
#   Clips/film-covers.sh FILMS OUT                       all five, from FILMS/film-N-vertical.mp4
#   Clips/film-covers.sh FILMS OUT NUMBER SECOND [FILE]  one, at another second or from another file
set -euo pipefail
films=$1; out=$2
mkdir -p "$out"
cover() {
    local file=${3:-$films/film-$1-vertical.mp4}
    ffmpeg -v error -y -ss "$2" -i "$file" -frames:v 1 -vf "scale=in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb24" "$out/film-$1-cover.png"
    local size; size=$(ffprobe -v error -show_entries stream=width,height -of csv=p=0 "$out/film-$1-cover.png")
    echo "film $1 at $2 s: $size"
    [ "$size" = 1080,1920 ] || { echo "too small, use the film in full quality" >&2; exit 1; }
}
if [ $# -ge 4 ]; then cover "$3" "$4" "${5:-}"; exit; fi
cover 1 1.7       # the record plays: You bought this song. (needs the film in full quality, or its first part)
cover 2 0.3       # track01_final_REAL.mp3 and its friends
cover 3 26.9      # the record with the iPhone in its middle
cover 4 20.95     # the tape keeps the time
cover 5 21.6      # make it look like yours
