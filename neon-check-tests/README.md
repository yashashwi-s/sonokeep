# Tests that prove open faults

Written by the check, by reading. 23 of them were run on Linux on 25 December (see `linux/README.md`); the others were never built. Copy a file into the test target it names, see it fail, repair, see it pass. The numbers are those in `NEON-CHECK.md`.

New on 25 December, 21:20 Indian time. Red until repaired: `MixedSpellingRootRenameTests` (92), `UndoFilingPairsAndPartTests` (93, 94), `DriveCopyKeepsLibraryOnlyValuesTests` (96), `LongVirtualTagChainStillWorksTests` (99); all four ran on Linux. `PauseDuringFadeInDoesNotJumpTests` (100) needs a Mac and was not built yet. Guards, green: `QueueAlbumFactsMatchTheSongsTests` (79), `VirtualTagSameKeyCoreTests` (70).
