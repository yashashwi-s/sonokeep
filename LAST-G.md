# Part G: sound, measured once more

1 January. The app's own sound code from claude/all runs on Linux and is compared with references written from the published standards.

| Commit here | What | Proof so far | For |
|---|---|---|---|
| 8bd3fbca | six sentences about hi-res, lossy and clipping said more than was measured; seven languages, no keys changed | read against the code and measured signals | 1.1 |
| 3b8b04d7 | a full-scale tone read +4.18 dB, now -0.08 dB; verdicts stay the same | lab, 27 signals, test | 1.1 once green on the Mac |
| 5e0e3af1 | Neon's faster waveform (f0c8298d) | lab, 60,048 inputs: nothing visible differs, 2.6 to 7 times faster | next version |
| f09ba469 | the Mac's own loudness scan gave albums with quiet songs 1.4 to 3 dB too much album gain. It averaged the songs; now the quiet parts are left out over the whole album, as EBU R128 asks. Albums scanned before keep the old number until they are scanned again | lab: -12.78 LUFS before, -11.52 now, reference -11.52. The window's own code is only read | 1.1 once green on the Mac, most important of this list |
| f08a4bde | a peak in the last 16 samples of a song was missed, by up to 3 dB | lab, test | 1.1 once green |
| 34382d37 | Neon's weights for 6.1 and 7.1 (33c308b5) are right: 7.1 measured 0.44 dB too loud | lab, test | 1.1 once green |
| b8346f25, taken out again | WavPack with 6.1 or 7.1 channels has its speakers swapped. The repair is right for playing, but the converter would then swap others in rare layouts, and a converted WAV may be read back wrongly | second reader; open | next version |
| 5292691d | one damaged sample in a 32-bit float file kept ringing in the equalizer and crossfeed | lab, test red before | 1.1 once green, rare |
| bde1e495 | Neon's faster equalizer (d1fb3345) | lab on x86: differs by at most -130 dB in 1,200 runs, twice as fast with ten bands or more | next version |
| be58e86f | a DSF that ends inside a byte clicked before the next song (-27 dBFS) | lab, test red before | 1.1 once green, rare |
| e409e05c | a linear-phase room correction file delays the music by up to 0.74 s, but only 0.01 s was counted, so the end of the last song was cut off | delay measured in the lab, test red before; the cut itself is only read. Mac only: the iPhone still does not wait | 1.1 once green |
| 81a4fa85 | short room correction files made for another sample rate were up to 4 dB off | lab with a stand-in for Apple's converter | next version |
| 2e580007 | practice speed with changed pitch clicked where music begins or ends at full level (replaces Neon's a56a8f23, which was 8 dB worse at the end at 1.25x) | lab, test red before | next version |
| 7a67c1d9 | test: Apple's sample rate converter against the standards, 46 pairs from 8 to 768 kHz | red on the Mac, see below | test only, do not take yet |
| 4e9f764c | moving the fine volume, or the level of a blind test, ticked; now it glides for 10 ms (Neon 56d7aa96 and 47ccec76 with a shorter test) | lab, test red before; bit-perfect, DSD and 0 dB unchanged to the bit | 1.1 once green |
| 34cae27c | the limiter slept in the crossfade before a song of about two seconds, up to 2.6 dB over full scale | lab, test red before | 1.1 once green, rare |
| 52d033ad | a tick between the songs of an album when the output has another sample rate (44.1 kHz music on a 48 kHz output), Mac and iPhone | lab with a stand-in for Apple's converter: now bit-identical to one file | next version: 190 lines in the heart of both players |

Right as they are (lab): loudness, range and true peak on the EBU test signals, at 8 to 768 kHz and 1 to 8 channels; the ReplayGain formula in 903,168 combinations and the gain that is heard; the downmix; 60,060 equalizer filters and the drawn curve; crossfeed against the bs2b formulas; mono, balance, swap, width; all 8,850 AutoEQ rows; DSD level, response, noise, length, seeking and joins; every DoP word; room correction from 1 to 131,072 samples; speed with kept and changed pitch; 16-bit dither of conversions; gapless at the same rate in about 9,000 joins per player, mono and stereo bit-identical; the crossfade curve, also with ReplayGain; volume and mute without steps; the limiter up to 0.45 of the sample rate (white noise above that reaches +0.9 dBTP); ABX chance value, DR value, the Mac signal path in 819,072 combinations (never a false "bit-perfect" or "lossless").

**Check of d842ec6b, everything above together.** iPhone: green, 792 tests, 0 failures, 2 skipped. Mac: builds, but the tests are **red**.

- The failures that can be seen are all in one new test, testStartEndAndLengthAreRightToTheSample in 7a67c1d9. It found a real loss: when music is raised to at least eight times its rate (48 to 384 or 768 kHz, 44.1 to 384 or 768 kHz), the last 1 to 50 ms of a song played on its own are missing. The converter code was the same before, so this is not new. With 44.1 or 48 kHz music it needs an output at 384 kHz or more, with 8 or 11 kHz recordings one at 96 kHz or more. Whether our code or Apple's converter drops it is not known. At the other pairs length and timing are right, and noise and folding are right at all 46.
- **What cannot be seen:** the result file keeps only its last 80 lines, and this test filled them. Failures in SonoKeepAudioTests files that come earlier in the alphabet (A to Q, among them crossfade, DSD, gapless and loudness) would have been cut off. Part A later found three tests that still expected the old sentences (5b638639, now here too); this check did not show them, so the gap is real. The tests of the other parts of the app show no failure.
- So nothing here is proven green on the Mac. "1.1 once green" still stands open and needs a check by part A. Leave 7a67c1d9 out of it, or its long messages hide the rest again.

**For part A:** these fit onto claude/all-wip-last d2a29fc1 without a conflict, in this order: f09ba469 f08a4bde 34382d37 5292691d be58e86f e409e05c 4e9f764c d842ec6b 34cae27c. The one that matters most is f09ba469 (album gain). If only a few can go in: f09ba469, e409e05c, and 4e9f764c with d842ec6b. 8bd3fbca and 3b8b04d7 are in the forty-ninth version (claude/all, green on the Mac and the iPhone), which was finished before this check. The nine are not in it.

## Neon's sound work (claude/neon-audio ee7ab7e2): not taken

- **b2f727cc (faster DSD decoder) must not be joined as it is.** When a DFF gets shorter while it plays, 7 of 8 tries ended in a crash on Linux. Today's code plays the same files to the end.
- c3cf170f (50 kHz filter for very fast DSD) does what it says, but nothing audible was wrong, and DSD512 costs four to five times as much processor time; DSD1024 would stutter.
- b566a0cd (faster Equalizer APO import) is right, but 1,100 more lines save 0.4 ms per import.

## Second reader

Read again by somebody who tried to disprove them, and they hold: 8bd3fbca, 3b8b04d7, f09ba469, f08a4bde, 34382d37. Small things left: a nearly silent song still has its spectrogram drawn 4 dB too bright; a 7.1 WAV that does not name its speakers gets the extra 1.5 dB on the rear pair instead of the sides.

Also read again and not disproved: e409e05c (on the Mac), 5292691d, be58e86f, 81a4fa85, 2e580007, bde1e495, 7a67c1d9, 34cae27c, 52d033ad and 4e9f764c. The last one needs d842ec6b too, or a song after a DSD song starts too loud for 10 ms. Left with a linear-phase file: pausing in the last 0.74 s, or choosing "stop after this song" late, still loses the tail, and position and title run 0.74 s early.

## Not measured

- The original bs2b program was not run beside the app, only its formulas were. Crossfeed while its strength changes, in protected output and with "not a number" was not measured.
- The join of two MP3 or AAC files (Apple's reader removes their padding), the start and end trimming of Opus, and CUE parts. No test covers the join of two MP3 or AAC files.
