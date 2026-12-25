#!/bin/bash
# One piece of music, cut into seven files without a pause. Each file has another format, all at 48 kHz.
# prepare/seven-files.sh MUSIC-FOLDER      The uncut piece is kept beside the folder (MUSIC-FOLDER-whole.wav) for joins.py.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); music=$1; to="$music/Harbour Trio/2024 - After Rain"; work=$(mktemp -d); mkdir -p "$to"
if [ -n "${CLIPS_SONG:-}" ]; then ffmpeg -v error -y -ss 60 -t 27.2 -i "$CLIPS_SONG" -ac 2 -ar 48000 -c:a pcm_s16le "$music-whole.wav"
else python3 "$here/song.py" "$work/song.wav" 32.2; ffmpeg -v error -y -ss 5 -i "$work/song.wav" -t 27.2 -ar 48000 -c:a pcm_s16le "$music-whole.wav"; fi
n=0
for kind in mp3 flac aac ogg alac opus wv; do
  n=$((n+1)); from=$(((n-1)*172800)); to_=$((n*172800)); [ $n = 7 ] && to_=99999999      # 3.6 seconds each, cut at the exact sample
  ffmpeg -v error -y -i "$music-whole.wav" -af "atrim=start_sample=$from:end_sample=$to_,asetpts=N/SR/TB" -c:a pcm_s16le "$work/$n.wav"
  case $kind in
    mp3) e=mp3; c="-c:a libmp3lame -b:a 320k -id3v2_version 3";; flac) e=flac; c="-c:a flac";; aac) e=m4a; c="-c:a aac -b:a 256k";;
    ogg) e=ogg; c="-c:a copy";; alac) e=m4a; c="-c:a alac";; opus) e=opus; c="-c:a copy";; wv) e=wv; c="-c:a wavpack";;
  esac
  in="$work/$n.wav"
  [ $kind != ogg ] || { oggenc -Q -q 8 -o "$work/$n.ogg" "$in"; in="$work/$n.ogg"; }        # ffmpeg from Homebrew cannot write these two
  [ $kind != opus ] || { opusenc --quiet --bitrate 192 "$in" "$work/$n.opus"; in="$work/$n.opus"; }
  if [ $kind = aac ] && command -v afconvert > /dev/null; then      # as most AAC files are made. Tagged in place: a copy by ffmpeg can lose where the music ends
    f="$to/$n After Rain, part $n.m4a"; afconvert -f m4af -d aac -b 256000 -q 127 "$in" "$f"
    python3 -c 'import sys; from mutagen.mp4 import MP4; f, n = sys.argv[1:]; a = MP4(f); a.update({"\xa9nam": "After Rain, part " + n, "\xa9ART": "Harbour Trio", "aART": "Harbour Trio", "\xa9alb": "After Rain", "\xa9day": "2024", "\xa9gen": "Jazz", "trkn": [(int(n), 0)]}); a.save()' "$f" $n
    continue
  fi
  ffmpeg -v error -y -i "$in" -map 0:a -map_metadata -1 -map_metadata:s:a -1 $c -metadata title="After Rain, part $n" -metadata artist="Harbour Trio" -metadata album_artist="Harbour Trio" \
    -metadata album="After Rain" -metadata date=2024 -metadata genre=Jazz -metadata track="$n" "$to/$n After Rain, part $n.$e"
done
ls -l "$to"
