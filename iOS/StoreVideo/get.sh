#!/bin/bash
# Fetches recordings made on GitHub from the private store, all at the same time: get.sh FOLDER [PAGE-DEVICE-LANGUAGE ...]
# Without names it takes all. What is there already in the same version is not fetched again.
set -euo pipefail
to=$1; shift; mkdir -p "$to"
repo=$(git config --get remote.origin.url | sed -E 's#.*[/:]([^/]+/[^/]+)$#\1#; s#\.git$##')
one() {
  id=$1; name=$2
  [ "$(cat "$to/$name.id" 2>/dev/null)" = "$id" ] && exit 0
  gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" > "$to/$name.zip"
  rm -rf "${to:?}/$name"; unzip -qo "$to/$name.zip" -d "$to"; rm "$to/$name.zip"; echo "$id" > "$to/$name.id"; echo "new: $name"
}
export -f one; export to repo
for n in 1 2 3 4 5; do gh api "repos/$repo/releases/495869507/assets?per_page=100&page=$n"; done | jq -r '.[]|select(.name|test("^store-rec-.*[.]zip$"))|"\(.id) \(.name[10:-4])"' |
  while read -r id name; do [ $# -eq 0 ] || [[ " $* " == *" $name "* ]] || continue; echo "$id $name"; done |
  xargs -P 6 -L 1 bash -c 'one "$@"' _
