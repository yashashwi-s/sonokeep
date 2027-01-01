# Part G: sound, measured once more

Work in progress, 1 January, 15:20. The app's own sound code from claude/all runs on Linux and is compared with references written from the published standards. Nothing below has run on a Mac yet.

| Commit here | What | Proof so far | For |
|---|---|---|---|
| 8bd3fbca | six sentences about hi-res, lossy and clipping said more than was measured; seven languages, no keys changed | read against the code and measured signals | 1.1 |
| 3b8b04d7 | a full-scale tone read +4.18 dB, now -0.08 dB; verdicts stay the same | lab, 27 signals, test | 1.1 once green on the Mac |
| 5e0e3af1 | Neon's faster waveform (f0c8298d) | lab, 60,048 inputs: nothing visible differs, 2.6 to 7 times faster | next version |
| f09ba469 | the Mac's own loudness scan gave albums with quiet songs 1.4 to 3 dB too much album gain. It averaged the songs; now the quiet parts are left out over the whole album, as EBU R128 asks. Albums scanned before keep the old number until they are scanned again | lab: -12.78 LUFS before, -11.52 now, reference -11.52. The window's own code is only read | 1.1 once green on the Mac, most important of this list |
| f08a4bde | a peak in the last 16 samples of a song was missed, by up to 3 dB | lab, test | 1.1 once green |
| 34382d37 | Neon's weights for 6.1 and 7.1 (33c308b5) are right: 7.1 measured 0.44 dB too loud | lab, test | 1.1 once green |
| b8346f25 | WavPack with 6.1 or 7.1 channels: speakers were swapped | decoder in the lab, the rest only read | next version |

Right as they are (lab): loudness, range and true peak on the EBU test signals, at 8 to 768 kHz and 1 to 8 channels; the ReplayGain formula in 903,168 combinations and the gain that is heard; the downmix; the limiter up to 0.45 of the sample rate (white noise above that reaches +0.9 dBTP); ABX chance value, DR value, the Mac signal path in 819,072 combinations (never a false "bit-perfect" or "lossless").

Still being measured: equalizer and crossfeed; DSD and DoP; room correction and resampling; gapless and crossfade.
