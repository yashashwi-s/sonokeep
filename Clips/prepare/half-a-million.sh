#!/bin/bash
# A library with very many songs, as a file the app opens at its start: prepare/half-a-million.sh MUSIC-FOLDER
# CLIPS_SONGS says how many, 20000 if it is not set. The first time the app finishes the file itself (indexes, numbers, its first backup).
# That file is kept in clips-app/songs-NUMBER, and every take gets a fresh copy in MUSIC-FOLDER-library. The app's own library is not touched.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); top=$(dirname "$here"); music=$1; n=${CLIPS_SONGS:-20000}
keep="$top/clips-app/songs-$n"; app="$top/clips-app/SonoKeep.app"; songs="$HOME/Music/Clips-library"; version=$(cat "$here/app-version")
[[ $n =~ ^[1-9][0-9]*$ ]] || { echo "CLIPS_SONGS must be a number"; exit 1; }
mkdir -p "$songs"            # empty, but it must exist: without it the app shows every song as offline
if [ "$(cat "$keep/done" 2>/dev/null)" != "$version $songs" ]; then
  rm -rf "$keep"; mkdir -p "$keep"
  git -C "$top" cat-file -e "$version" 2>/dev/null || git -C "$top" fetch -q --depth 1 origin "$version"
  git -C "$top" show "$version:Sources/SonoKeepCore/Database/LibraryDatabase.swift" > "$keep/source.swift"
  python3 "$here/prepare/library.py" "$keep/source.swift" "$keep/library.sqlite" "$songs" "$n"
  begin=$SECONDS; open -n "$app" --args --data-dir "$keep" --suppress-onboarding
  finished() { [ "$(sqlite3 -readonly "$keep/library.sqlite" 'SELECT initialized FROM library_stats_totals' 2>/dev/null)" = 1 ]; }
  until finished; do
    [ $((SECONDS - begin)) -lt 1500 ] || { echo "the app did not finish the library in 25 minutes"; exit 1; }
    [ $((SECONDS - begin)) -lt 30 ] || pgrep -x SonoKeep > /dev/null || { echo "the app closed before the library was finished"; exit 1; }
    sleep 1
  done
  echo "the app finished the library in $((SECONDS - begin)) s"
  # One minute after its start the app makes its first backup. It is made now, so that it does not fall into the recording.
  for _ in $(seq 240); do ls "$keep"/Backups/library-backup-*.sqlite > /dev/null 2>&1 && break; sleep 1; done
  ls "$keep"/Backups/library-backup-*.sqlite > /dev/null 2>&1 || echo "no backup yet, it may fall into the recording"
  sleep 10; pkill -x SonoKeep || true; while pgrep -x SonoKeep > /dev/null; do sleep 0.5; done
  sqlite3 "$keep/library.sqlite" 'PRAGMA wal_checkpoint(TRUNCATE)' > /dev/null
  echo "$version $songs" > "$keep/done"
fi
rm -rf "$music-library"; cp -Rc "$keep" "$music-library" 2>/dev/null || { rm -rf "$music-library"; cp -R "$keep" "$music-library"; }
echo "$(sqlite3 -readonly "$music-library/library.sqlite" 'SELECT total_tracks FROM library_stats_totals') songs, $(du -sh "$keep" | cut -f1) on the disk"
