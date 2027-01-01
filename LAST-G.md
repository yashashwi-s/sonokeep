# Part G: sound, measured once more

Work in progress, 1 January, 15:20. The app's own sound code from claude/all runs on Linux and is compared with references written from the published standards. Nothing below has run on a Mac yet.

| Commit here | What | Proof so far | For |
|---|---|---|---|
| see `git log`, "six sentences about sound" | six sentences about hi-res, lossy and clipping said more than was measured; seven languages, no keys changed | read against the code and measured signals | 1.1 |
| "the spectrogram shows levels" | a full-scale tone read +4.18 dB, now -0.08 dB; verdicts stay the same | lab, 27 signals, test | 1.1 once green on the Mac |
| "the colored waveform is measured" | Neon's faster waveform (f0c8298d) | lab, 60,048 inputs: nothing visible differs, 2.6 to 7 times faster | next version |

Right as they are (lab): ABX chance value, DR value, the Mac signal path in 819,072 combinations (never a false "bit-perfect" or "lossless").

Still being measured: equalizer and crossfeed; loudness and ReplayGain; DSD and DoP; room correction and resampling; gapless and crossfade.
