#!/bin/bash
# prep.sh <git ref> <dir>: the Core of that ref, buildable on Linux
set -e; K=$(cd "$(dirname "$0")" && pwd); R=$(git -C "$K" rev-parse --show-toplevel); W=${W:-/tmp/w}; D=$W/$2; mkdir -p $D/Tests/SonoKeepCoreTests; rm -rf $D/Sources; cp -r $K/shim $K/Package.swift $D/
git -C $R archive $1 Sources/SonoKeepCore | tar -x -C $D; cd $D/Sources/SonoKeepCore; cp $K/ZShim.swift .
git -C $R rev-parse --short $1 > $D/ref
rm -f Analytics/ArchiveEditionRenderer.swift Design/Artwork{PaletteExtractor,EdgeInk}.swift Models/KeyboardLayoutKeys.swift
L=$(grep -n '^public struct YearInReviewService' Analytics/YearInReviewService.swift | cut -d: -f1)
head -$((L-1)) Analytics/YearInReviewService.swift | grep -vE '^import (Core|Image|Uniform)' > y; mv y Analytics/YearInReviewService.swift
L=$(grep -n '^public enum ArtworkArchiveExtractor' Design/ArtworkArchiveSignature.swift | cut -d: -f1)
head -$((L-1)) Design/ArtworkArchiveSignature.swift > y; mv y Design/ArtworkArchiveSignature.swift
sed -i 's/URLError(URLError.Code(rawValue: nsError.code))/URLError(URLError.Code(rawValue: nsError.code)!)/' Support/UserFacingErrorFormatter.swift
sed -i 's/.map { SonicRadioQueueItem(track: $0.0, score: $0.1, sonicSimilarity: nil, reason:/.map { (p: (Track, Double)) -> SonicRadioQueueItem in SonicRadioQueueItem(track: p.0, score: p.1, sonicSimilarity: nil, reason:/' Radio/SonicRadioService.swift
