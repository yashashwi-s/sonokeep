#!/bin/bash
# Makes the sample collection in a folder, once: collection.sh FOLDER
# The list of songs and the covers are those of the App Store pictures. They are kept in one commit of this repository.
set -euo pipefail
commit=368983e8e55db86f296360e104ede73efdb7641c
here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; to=$(cd "$1" && pwd)
[ -f "$to.done" ] && exit 0
cd "$here"
git cat-file -e "$commit" 2>/dev/null || git fetch -q --depth 1 origin "$commit"
git show "$commit:shots/library.sqlite" > "$to-library.sqlite"
python3 collection.py "$to-library.sqlite" "$to"
touch "$to.done"
