#!/bin/bash
# One self-contained part of a film, cut on the borders of its song: film-part.sh FILM.mp4 FROM SECONDS OUT.mp4   (LOUDER: dB, so that it comes to about -14 LUFS)
# Part of the first film: from 1.042, 18.62 seconds (nine bars: the record, the tape, the disc, the file).
set -euo pipefail
ffmpeg -v error -y -ss "$2" -t "$3" -i "$1" -vf "setpts=PTS-STARTPTS" -r 60 -c:v libx264 -profile:v high -preset faster -b:v 14M -maxrate 20M -bufsize 28M -pix_fmt yuv420p \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -af "volume=${LOUDER:-3.5}dB,aresample=192000,alimiter=limit=0.72:level=0:attack=2:release=60,aresample=48000,afade=t=in:d=0.004,afade=t=out:st=$(python3 -c "print($3-0.004)"):d=0.004" -c:a aac -b:a 256k -ar 48000 -map_metadata -1 -movflags +faststart "$4"
