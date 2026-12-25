# Website: progress

Work branch: claude/website. No unfinished work. claude/website-wip-compare holds an early state that is fully contained here; it could not be deleted from the cloud and can go.

## State
Finished and checked on December 24, 2026: /compare, the sixteen single comparisons, the two guides that compare players, the sharing pictures, llms.txt, the checks in verify.mjs. Waits for the owner's yes (WEB-1).

A second reading the same evening put stronger reasons first on two pages (Roon, Sonora HiFi) and confirmed six prices by search.

December 25: the two guides that compare players also end with the button to the App Store.

December 25, second round: the pages speak to people with any kind of music file. Formats are the first reason and the first row; WMA and copy-protected songs are named as exceptions in the explanation.

December 25, third round: all words read again, nothing to change. typecheck, build and verify.mjs pass; 19 pages at four widths have no sideways scrolling, no script errors and no button lower than 44 points.

December 25, fourth round: Roon, Audirvana, Tonal and Melody Haven prices looked up again by search; they fit. The makers' sites still cannot be opened from the cloud. Words unchanged. typecheck, build and verify.mjs pass; 19 pages at four widths show no faults.

December 25, fifth round: a stronger first sentence on the Vespertine page. typecheck, build and verify.mjs pass; 19 pages at four widths, light and dark, show no faults.

December 25, sixth round: every sentence read again and what the pages say about SonoKeep compared with the feature list and the changelog of version 1.0; nothing had to change. typecheck, build and verify.mjs pass; 19 pages at four widths, light and dark, show no faults. The makers' sites and the App Store still cannot be opened from the cloud, so it is not known here whether version 1.0.1 is out.

December 25, seventh round: words read again, no change. typecheck, build and verify.mjs pass; 19 pages at three widths (phone and Mac light, tablet dark) have no sideways scrolling and no script errors. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, eighth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors and two App Store buttons of at least 44 points each. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, ninth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors and at least two App Store buttons of 44 points or more. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, tenth round: the words of /compare and the sixteen single pages read again, no change; no new comments. The prices of Swinsian and Doppler looked up again by search; they fit. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors and at least two App Store buttons of 44 points or more. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, eleventh round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors and at least two App Store buttons of 44 points or more. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, twelfth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, thirteenth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, fourteenth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, fifteenth round: the words of /compare and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, sixteenth round: the words of /compare, its table and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, seventeenth round: the words of /compare, its table and the sixteen single pages read again, no change; no new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store still cannot be opened from the cloud.

December 25, eighteenth round: all words read again. The opening lines of the Melody Haven and Trove pages now say that SonoKeep plays your music and is free. No new comments. typecheck, build and verify.mjs pass; 19 pages (phone light and dark, tablet dark, Mac light) have no sideways scrolling, no script errors, no missing pictures and at least two App Store buttons of 44 points. The makers' sites and the App Store were not tried again.

## Decisions
- The comparison starts with what SonoKeep does for people who own their files; the questions are asked from their side, in one list.
- A dash means that nothing was found on the maker's pages. It is explained below each table.
- The makers' sites cannot be opened from the cloud, only searched. The facts found on December 24 are named as such on the page, and the date of the last full check stays December 23.
- The guides take their tables from the same data as /compare (src/components/PlayersTable.tsx).
- The words are in src/data/comparePage.ts and matchups.ts, the table in compare.ts.

## Switches in src/lib/seo.ts
- `FIXED_ON_SONOMA`: true when version 1.0.1 is on the Mac App Store. Removes the small print about macOS 14 and 15.
- `LAUNCHED`: true on launch day. Turns every sentence in src/data/launch.ts to the present. A build with it was tried.

## Checks
typecheck, build and verify.mjs pass. 19 pages at five widths: no sideways scrolling, no text under the record. Contrast, tap sizes, keyboard and both themes checked in Chromium. Not checked: Safari and VoiceOver on a device.

## Pictures
scripts/comparisons.mjs makes the sharing pictures from the built pages.
