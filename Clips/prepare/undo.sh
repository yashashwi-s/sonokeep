#!/bin/bash
# An album with bad tags beside the collection: eight files, five spellings of the album, four of the artist.
# prepare/undo.sh MUSIC-FOLDER      The Finder shows the folder as a plain list, with dates of 2011 that would change if a file were written.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); music=$1
python3 "$here/prepare/files.py" "$music" undo
command -v defaults >/dev/null || exit 0
defaults export com.apple.finder - > "$music-finder.plist"
python3 - "$music-finder.plist" <<'P'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
wide = {"name": 158, "dateModified": 170}
names = ["name", "dateModified", "size", "kind", "dateCreated", "dateLastOpened", "dateAdded", "comments", "label", "version"]
common = dict(sortColumn="name", textSize=14.0, iconSize=16.0, showIconPreview=False, calculateAllSizes=False, useRelativeDates=False, viewOptionsVersion=1)
columns = {n: dict(index=i, visible=n in wide, width=wide.get(n, 100), ascending=True) for i, n in enumerate(names)}
p["StandardViewSettings"] = {**p.get("StandardViewSettings", {}), "ListViewSettings": dict(common, columns=columns),
    "ExtendedListViewSettingsV2": dict(common, columns=[dict(identifier=n, visible=n in wide, width=wide.get(n, 100), ascending=True) for n in names])}
p.update(FXPreferredViewStyle="Nlsv", ShowStatusBar=False, ShowPathbar=False, ShowSidebar=False)
plistlib.dump(p, open(sys.argv[1], "wb"))
P
defaults import com.apple.finder "$music-finder.plist"
defaults write NSGlobalDomain AppleShowAllExtensions -bool true
