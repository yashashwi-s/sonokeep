cd $1; timeout 115 docker run --cpus 2 --rm -v "$PWD":/w -w /w lab swift build --build-tests 2>&1 | grep -E "error|Build|Compiling Lab" | sort -u | grep -v warning | tail -${2:-22}
