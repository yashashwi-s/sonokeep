#!/bin/bash
# t.sh filter [env...]
cd /tmp/lab/lab-sync; f=$1; shift; e=(); for x in "$@"; do e+=(-e "$x"); done
docker run --rm --cpus 1 --name labsync "${e[@]}" -v "$PWD":/w -w /w lab swift test --filter "$f" > t.log 2>&1
grep -E "error:|warning: .*(Sendable|isolat)|passed|failed|Executed" t.log | sort -u | cut -c1-600 | head -${N:-40}
