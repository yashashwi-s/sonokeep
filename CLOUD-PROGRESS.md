# Progress of the cloud runs (iphone-ipad)

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

For this branch: The iPhone and iPad app.

Written on 24 December by a helper on the owner's Mac, who had to stop because that Mac went offline. Its lab, its folders and its files other than these commits are not reachable from the cloud: the first cloud run takes over here. The commits below are on this branch; the check on GitHub is their first build. Repair what is red first, then review them with a critical eye, then go on.


Commits are local only: branch `t3/ios-mobile-readiness`, on top of 31ab854. A cloud session can't see them until somebody pushes them.
GitHub: nothing pushed, no branch, no run. `walk/mobile-use` does not exist. Two read-only `git fetch` early on.

## Done, in order
NOT COMPILED, NOT TESTED for everything in iOS/. Only a syntax check (`swiftc -frontend -parse`) passed.
- 64d560d a stopped loudness scan ends at once (Sources/SonoKeepAudio/iOS/MobileLoudnessBackgroundScanner.swift).
  Tests: Tests/SonoKeepAudioTests/LoudnessBackgroundScannerTests.swift. Lab 14:34: package builds, 2 tests, 0 failures.
- e6056af loudness and mastering atlas scans wait while the app is in the background.
  New file iOS/Sources/Shared/MobileBackgroundWork.swift. Test: iOS/Tests/MobileRealDeviceTests.swift.
- 1fa52d9 the linked-folder bookmark is made from the picker's own URL (as in Apple's "Providing access to directories").
- 685a19f imports: songs still in iCloud are downloaded, saved every 25 songs, background time, Stop button, 4 new strings in 7 languages.
  Three tests in MobileRealDeviceTests.swift. Biggest change of the four (284 lines in MobileImportManager.swift): compile and review it first.
(The messages of e6056af and 1fa52d9 say "not compiled, not tested"; 685a19f does not say it, but it is just as true.)

## First thing to do next
Compile and run SonoKeepMobileTests, above all MobileRealDeviceTests and MobileImportTests.
`walk-temp.yml` here is an unused, untested workflow for walk/mobile-use with at most two Mac jobs. Before use: replace MATRIX, add
iOS/Walk/changed.txt (regex of file names) and iOS/Walk/tests.txt (lines like `iPhone_17 MobileRealDeviceTests MobileImportTests`), and
remove the normal walk.yml on that branch, or its 7 jobs start too. Never merge it.
Points I am least sure of in 685a19f:
- MobileImportManager.swift:1741 downloadFromICloud: real iCloud behaviour is unproven, tests use a stand-in. Third-party cloud folders are not covered.
- MobileImportManager.swift:1563 finalizeImportedTracks: songs saved on the way are read again, so ratings given meanwhile are kept.
- Songs copied after the last save and before iOS ends the app stay in the Music folder without a library row (at most 25).

## Found by reading, not fixed
- Leaving the app: no background time for pending database writes. SonoKeepMobileApp.swift:498 and MobilePlaybackController.swift:3782.
  Idea: hold a MobileBackgroundTime until waitForPendingQueueWrites() (:1127) is done. Same around LibraryChange.swift:24 perform().
  Reason: the database is in the app group container; iOS ends an app suspended while it holds a lock there (0xdead10cc).
- Play during a call shows a raw system error ("Unable to start audio output: ..."), MobileAudioEngine.swift:3485. Say that a call or another app uses the sound.
  MobileAudioEngine.swift:3728: if resuming after an interruption fails, one quiet retry about 0.8 s later.
- A song iOS moved back to iCloud says "This song's file can't be found." MobilePlaybackController.swift:3873, :3937, :4211.
  Idea: MobileImportManager.isOnlyInCloud(url) is there now; start the download and say the song is still in iCloud.
- Share extension uses developer words: "Staging for SonoKeep", "Staged", "index", "0 staged". ShareViewController.swift:77, :84, :152, :463, :470.
  A full iPhone only gives "failed", without the reason.
- Music app permission denied: text only, no "Open Settings" button. AppleMusicAppImporter.swift:162, shown at ImportHubView.swift:206.
- Nothing is excluded from the iCloud backup. The artwork cache safely can be (MobileSharedContainer.swift:34). For songs, first check whether sync loads missing files again.

## Only suspicions, look them up first
- NowPlayingController.swift:88-103: like, rating and bookmark commands beside previous/next may replace Previous on the Lock Screen.
- Info.plist: CADisableMinimumFrameDurationOnPhone (ProMotion), AVInitialRouteSharingPolicy.
- Apple's page on interruptions names new notifications for iOS 27 (didBecomeInactive, resumptionRecommendation). The app uses the older one.
- `unowned let player` MobilePrivateListenCoordinator.swift:13; assumeIsolated MobileHaptics.swift:33, MobileKeyboardCommands.swift:78 and :87.

## Read and fine
Route changes, unplugging, media reset, background task ids against Info.plist, moved container paths, no fatalError/try! in iOS code.
Harmonic Dial and Sound Map scans already stop in the background.

## Not looked at yet
Walk pictures of any screen, widgets, Live Activity, Shortcuts/Siri, pairing and sync when the Mac sleeps or the Wi-Fi is wrong,
Wi-Fi browser transfer, artwork memory, touch targets, double taps, 50,000 songs, iPad keyboard and pointer, privacy manifest.
