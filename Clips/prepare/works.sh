#!/bin/bash
# A small box of classical music beside the collection: one symphony in two recordings, and three more works. Composers and works are real and old, all players are made up.
exec python3 "$(dirname "$0")/files.py" "$1" works
