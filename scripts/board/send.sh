#!/bin/bash
# Sends pictures and films to the owner's board and private store:
#   scripts/board/send.sh AREA FILE "caption" [FILE "caption" ...]
# AREA is mac, ios, sound, film or launch (the website). The files are encrypted here (this repository is public) and only the
# job "Board" on GitHub can open them. It takes a few minutes until they are on the board. The name of the
# file is its name on the board: letters, digits, dot, minus and underscore only. A file sent again under
# the same name replaces the older one.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
area=$1; shift
case $area in mac|ios|sound|film|launch) ;; *) echo "unknown area $area"; exit 1;; esac
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export GIT_INDEX_FILE=$work/index
add() { git update-index --add --cacheinfo "100644,$(git hash-object -w "$1"),$2"; }
list=$work/list; : > "$list"
n=0
while [ $# -gt 0 ]; do
  file=$1; caption=${2:-}; shift; [ $# -gt 0 ] && shift
  name=$(basename "$file"); [[ $name =~ ^[A-Za-z0-9._-]{3,110}$ ]] || { echo "bad name: $name"; exit 1; }
  n=$((n+1)); mkdir "$work/$n"
  openssl rand -hex 32 > "$work/$n/key"
  openssl enc -aes-256-ctr -pbkdf2 -pass "file:$work/$n/key" -in "$file" | split -b 40m - "$work/$n/part-"
  openssl pkeyutl -encrypt -pubin -inkey scripts/board/files.pub -pkeyopt rsa_padding_mode:oaep -in "$work/$n/key" -out "$work/$n/key.enc"
  sum=$(openssl dgst -sha256 -r "$file" | cut -d' ' -f1)
  printf '%s\t%s\t%s\t%s\n' "$n" "$name" "$sum" "$(printf %s "$caption" | tr '\t\n' '  ')" >> "$list"
  add "$work/$n/key.enc" "$n/key.enc"
  for p in "$work/$n"/part-*; do add "$p" "$n/$(basename "$p")"; done
done
printf '%s\n' "$area" > "$work/area"; add "$work/area" area
echo '{ "git": { "deploymentEnabled": false } }' > "$work/off"; add "$work/off" website/vercel.json
openssl enc -aes-256-ctr -pbkdf2 -pass "file:$work/1/key" -in "$list" -out "$list.enc"; add "$list.enc" list.enc
plain=$(git write-tree)
[ -f .github/workflows/board.yml ] && add .github/workflows/board.yml .github/workflows/board.yml  # starts the job at once
quick=$(git write-tree)
ref=refs/heads/claude/files-$area-$(date -u +%Y%m%d%H%M%S)-$RANDOM
for tree in "$quick" "$plain" "$plain"; do
  commit=$(git commit-tree "$tree" -m "Files for the board")
  git push -q origin "$commit:$ref" && { echo "sent $n file(s); the job on GitHub fetches them and then deletes $ref"; exit 0; }
  sleep 5
done
echo "could not send"; exit 1
