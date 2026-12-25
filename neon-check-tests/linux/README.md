# The Core and the tag code on Linux

Apple's frameworks do not exist on Linux, but `SonoKeepCore` and most of `SonoKeepMetadata` need little of them. These two scripts copy the
sources of any branch into a folder of their own and put small stand-ins beside them. With Swift 6.0 (the Docker image `swift:6.0-noble`,
plus `libsqlite3-dev`) the tests run in about a minute, without a Mac.

    bash neon-check-tests/linux/core.sh origin/claude/neon-library lib      # /tmp/w/lib, tests go to Tests/SonoKeepCoreTests
    bash neon-check-tests/linux/tags.sh origin/claude/neon-library tags     # /tmp/w/tags, tests go to Tests/SonoKeepMetadataTests
    cd /tmp/w/lib && swift build --build-tests && swift test --skip-build

What it cannot show: everything with pictures, sound decoding, ZIP files, the Sound Map, the app itself and the iPhone. Speed is not
comparable, because the stand-ins are slow. Linux has another Foundation and another SQLite, so green here is a good sign and no replacement for the
check on a Mac. Red here has to be read first: it can come from the stand-ins.
