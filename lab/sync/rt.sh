# rt.sh folder seed rounds filter -> own container, tests already built
docker run --rm --cpus 1 -e SONOKEEP_SYNC_SEED=$2 -e SONOKEEP_SYNC_ROUNDS=$3 -v "$1":/w:ro -v /tmp/lab/tmp-$2-$(basename $1):/tmp -w /w lab timeout 100 .build/debug/LabPackageTests.xctest "LabTests.$4" 2>&1 | grep -E "error:|Executed|rror" | sort -u | cut -c1-400 | sed "s|^|[$(basename $1) $2 $4] |" | head -8
