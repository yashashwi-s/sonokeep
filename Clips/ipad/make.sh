#!/bin/bash
# One command makes one clip: Clips/ipad/make.sh NAME [--record|--edit]. NAME is ipad-wide or across. See NOTES.md.
#   --record   only record, into clips-out/NAME        --edit   only cut again what is there
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../.."; root=$PWD
name=${1:?which clip: ipad-wide or across}; what=${2:-all}; out=$root/clips-out/$name
case $what in all|--record|--edit) ;; *) echo "unknown: $what"; exit 1;; esac
[ -f "$here/pages/$name.txt" ] || { echo "no such clip: $name"; exit 1; }
unset SONOKEEP_STUDIO_PREVIEW_ALLOW   # only what everybody has
if [ "$what" != --edit ]; then
  [ -d clips-app/ios/SonoKeep.app ] || "$here/app.sh" clips-app/ios
  Clips/collection.sh clips-app/songs
  if [ "$name" = across ]; then
    "$here/across/record.sh" "$out"
  else
    python3 "$here/record.py" "$name" clips-app/ios/SonoKeep.app clips-app/songs "$out" || echo "some steps failed, see $out/steps.tsv"
  fi
  [ -f "$out/clips.json" ] || { echo "nothing was recorded"; exit 1; }
fi
[ "$what" = --record ] && exit 0
if [ "$name" = across ]; then python3 "$here/across/cut.py" "$out"; exit; fi
failed=0
for cut in "$here/cuts/$name"*.json; do   # the clip itself and its other versions
  python3 "$here/cut.py" "$(basename "$cut" .json)" "$out" || { echo "NOT CUT: $cut"; failed=1; }
done
exit $failed
