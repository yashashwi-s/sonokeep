SonoKeepCore on Linux, for proofs in seconds. Made from sound-library 7dfcb0b.
1. Copy the repository (without .build) to a folder of its own and apply lab/core-for-linux.patch with `patch -p1`.
2. Put lab/Stubs, lab/Probe and lab/Package.swift into that copy.
3. Build the image from lab/Dockerfile: swift:6.2-noble with libsqlite3-dev (its .deb files go into deb/).
4. `docker run --rm --cpus 3 -v "$PWD":/w -w /w <image> swift build --product Probe -j 3`, then run .build/debug/Probe.
Probe/main.swift proves the faults R-7 and R-8. The app's windows, sound and pictures cannot run here.
lab/ProbeSync proves R-21 to R-29, lab/ProbeUndo R-12: put one of them in the place of Probe.
