#!/bin/bash
# Makes the sample collection in a folder, once: collection.sh FOLDER
# The list of songs and the covers are those of the App Store pictures. They are kept in one commit of this repository.
set -euo pipefail
commit=368983e8e55db86f296360e104ede73efdb7641c
here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; to=$(cd "$1" && pwd)
cd "$here"
now=$(cat songs.py lyrics/* | cksum)
[ "$(cat "$to.done" 2>/dev/null)" = "$now" ] && exit 0
rm -rf "${to:?}"/* "$to-more"
git cat-file -e "$commit" 2>/dev/null || git fetch -q --depth 1 origin "$commit"
git show "$commit:shots/library.sqlite" > "$to-library.sqlite"
python3 songs.py "$to-library.sqlite" "$to"
echo "$now" > "$to.done"
