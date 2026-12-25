#!/bin/bash
# One song as two masters: the first with all its peaks, the second pushed 10 dB into a limiter. prepare/two-masters.sh MUSIC-FOLDER
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); music=$1; work=$(mktemp -d)
if [ -n "${CLIPS_SONG:-}" ]; then ffmpeg -v error -y -ss 60 -t 60 -i "$CLIPS_SONG" -ac 2 -ar 44100 -sample_fmt s16 "$work/song.wav"
else python3 "$here/song.py" "$work/song.wav" 60 free; fi      # a song with a steady beat cannot be lined up by the app, it warns then
python3 - "$work" <<'P'
import sys, wave
import numpy as np
from scipy.ndimage import minimum_filter1d, uniform_filter1d
work = sys.argv[1]
with wave.open(f"{work}/song.wav") as w: rate = w.getframerate(); x = np.frombuffer(w.readframes(w.getnframes()), "<i2").reshape(-1, 2) / 32768
def save(name, y):
    y = y + (np.random.default_rng(1).random(y.shape) - .5) / 32768
    with wave.open(f"{work}/{name}.wav", "wb") as w: w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate); w.writeframes((np.clip(y, -1, 1) * 32767).astype("<i2").tobytes())
first = x / np.abs(x).max() * .89
save("a", first)
loud = first * 10 ** (10 / 20)                       # a limiter as every studio has one: it looks 2 ms ahead and holds the peaks at -0.3 dB
need = np.minimum(1, .966 / np.maximum(np.abs(loud).max(1), 1e-9)); n = int(rate * .004)
save("b", loud * uniform_filter1d(minimum_filter1d(need, n), n // 2)[:, None])
P
n=0
for f in a b; do
  [ $f = a ] && { title="Winter Quay"; album="Winter Quay"; year=1987; } || { title="Winter Quay (2012 Remaster)"; album="Winter Quay (2012 Remaster)"; year=2012; }
  to="$music/Harbour Trio/$year - Winter Quay"; mkdir -p "$to"; file="$to/1 Winter Quay.flac"
  ffmpeg -v error -y -i "$work/$f.wav" -c:a flac "$file"
  metaflac --remove-all-tags --set-tag="TITLE=$title" --set-tag="ARTIST=Harbour Trio" --set-tag="ALBUMARTIST=Harbour Trio" --set-tag="ALBUM=$album" --set-tag="DATE=$year" --set-tag="GENRE=Jazz" --set-tag="TRACKNUMBER=1" "$file"
  ffmpeg -hide_banner -i "$file" -af ebur128=peak=true -f null - 2>&1 | grep -E ' I:| Peak:' | tail -2
done
