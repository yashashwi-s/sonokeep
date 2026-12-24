#!/bin/bash
# Makes App Store videos: make.sh PAGE|all DEVICE|all LANGUAGE|all [--cut] [--stills]. See README.md.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../.."
page=$1; device=$2; lang=$3; shift 3
again=1; stills=
for o in "$@"; do case $o in --cut) again=;; --stills) stills=--stills; again=;; *) echo "unknown: $o"; exit 1;; esac; done
[ "$page" = all ] && page="main own-your-music equalizer lyrics classical hires-dac mac-sync"
[ "$device" = all ] && device="iphone ipad"
[ "$lang" = all ] && lang="en de es fr ja ko zh-Hans"
kept=store-videos/kept; mkdir -p "$kept"
if [ ! -d "$kept/store" ] || [ ! -d "$kept/music" ]; then
  repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
  for f in store.tar.gz music.tar; do gh release download film-cloud -R "$repo" -p $f -O - | tar -x"$([ $f = store.tar.gz ] && echo z)"f - -C "$kept"; done
fi
if [ ! -d "$kept/fonts" ]; then
  mkdir -p "$kept/fonts.part"; g=https://raw.githubusercontent.com/google/fonts/main/ofl
  curl -fsSL -o "$kept/fonts.part/Inter.ttf" "$g/inter/Inter%5Bopsz%2Cwght%5D.ttf"
  curl -fsSL -o "$kept/fonts.part/InstrumentSerif-Italic.ttf" "$g/instrumentserif/InstrumentSerif-Italic.ttf"
  for x in notosansjp/NotoSansJP notosanskr/NotoSansKR notosanssc/NotoSansSC notoserifjp/NotoSerifJP notoserifkr/NotoSerifKR notoserifsc/NotoSerifSC; do
    curl -fsSL -o "$kept/fonts.part/${x#*/}.ttf" "$g/$x%5Bwght%5D.ttf"; done
  mv "$kept/fonts.part" "$kept/fonts"
fi
if [ -n "$again" ]; then
  [ -d walk-app/SonoKeep.app ] || "$here/app.sh" walk-app
  "$here/collection.sh" songs
fi
failed=
for l in $lang; do for d in $device; do for p in $page; do
  rec=recordings/$p-$d-$l
  if [ -n "$again" ]; then python3 "$here/record.py" "$p" "$d" "$l" walk-app/SonoKeep.app songs "$rec" || { echo "NOT RECORDED: $p $d $l"; failed=1; continue; }; fi
  python3 "$here/cut.py" "$p" "$d" "$l" "$rec" "$kept/store" "$kept/music/music" "$kept/fonts" store-videos $stills || { echo "NOT CUT: $p $d $l"; failed=1; }
done; done; done
[ -z "$failed" ]
