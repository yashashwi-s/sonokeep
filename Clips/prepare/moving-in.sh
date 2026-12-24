#!/bin/bash
# The library file an older player exports, for the songs of the collection: MUSIC-FOLDER-export/Library.xml
exec python3 "$(dirname "$0")/files.py" "$1" moving-in
