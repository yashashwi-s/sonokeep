#!/bin/bash
# One self-contained part of a film that goes round: film-part.sh FILM.mp4 FROM SECONDS OUT.mp4   (LOUDER: dB, so that it comes to about -14 LUFS)
# The last 0.7 seconds run softly into the first picture. FROM and SECONDS are on the bars of the song.
# Part of the first film: from 1.55, 16.55 seconds (eight bars: the record, the tape, the disc, the file).
set -euo pipefail
soft=0.7; at=$(python3 -c "print($3-$soft)")
ffmpeg -v error -y -ss "$2" -t "$3" -i "$1" -filter_complex "[0:v]setpts=PTS-STARTPTS,split[a][b];[b]trim=end_frame=1,loop=-1:1,setpts=N/60/TB,fps=60,trim=duration=$soft,setpts=PTS-STARTPTS[first];\
[a]fps=60[a1];[a1][first]xfade=transition=fade:duration=$soft:offset=$at[v];[0:a]volume=${LOUDER:-3.5}dB,aresample=192000,alimiter=limit=0.70:level=0:attack=2:release=60,aresample=48000,afade=t=in:d=0.004,afade=t=out:st=$(python3 -c "print($3-0.004)"):d=0.004[s]" \
  -map "[v]" -map "[s]" -t "$3" -r 60 -c:v libx264 -profile:v high -preset faster -b:v 14M -maxrate 20M -bufsize 28M -pix_fmt yuv420p \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:a aac -b:a 256k -ar 48000 -map_metadata -1 -movflags +faststart "$4"
