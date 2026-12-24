#!/bin/bash
# What a critic looks at: sheets.sh CLIP.mp4 PREFIX : one picture each half second, the first picture in the size of a phone, and the differences between neighbours
ffmpeg -v error -y -i "$1" -vf "fps=2,scale=300:-2,tile=8x2" "$2-%02d.jpg" &
ffmpeg -v error -y -i "$1" -vf "scale=393:-2" -frames:v 1 "$2-first.jpg" &
ffmpeg -v error -y -i "$1" -vf "tblend=all_mode=difference,scale=200:-2,fps=2,eq=brightness=0.1:contrast=3,tile=10x4" -frames:v 1 "$2-diff.jpg" & wait
