# Proof for the sound features

What the app says, what is true, how it was measured. "Lab" = the app's own Swift sound code compiled on Linux (swift:6.1 in Docker, small stand-ins for Accelerate, os, CryptoKit and the Core Audio types, kept outside the repository), its output analysed with numpy. "Mac" = a test in this repository that passed on GitHub's Macs. Nothing is called proven that is not listed with one of the two.

| Feature or claim | What is true | Measured | Result |
|---|---|---|---|
| Equalizer: the drawn curve is the curve in the sound | largest difference 0.08 dB from 20 Hz to 20 kHz, and that is at 30 to 100 Hz with 352.8/384 kHz, where the analysis itself is coarse | lab: impulse through 64 random set-ups, all 8 filter types, graphic bands, headphone corrections, 44.1 to 384 kHz, random block sizes | right |
| Equalizer: left stays left | left and right the same to 1e-11 dB, impulses at different places do not mix | lab, same run | right |
| Equalizer off changes nothing | 20,000 random samples bit-identical | lab | right |
| Built-in presets do not clip | Classical +0.023, Electronic +0.033, Vocal Clarity +0.003 dB at some sample rates | lab, 8 rates; own test | fixed, now at most -0.045 dB (Flat: 0); Mac check open |
| Ten built-in headphones "AutoEQ (Harman Over-Ear)" | none of them was an AutoEQ entry; largest difference to the matching entry 2 to 6 dB, 1 to 2 dB rms | lab, compared with the bundled catalogue | fixed: exact copies of catalogue entries, true source shown; own test; Mac check open |
| Headphone catalogue (8,850): the entry's preamp prevents clipping | from 20 Hz up, 941 entries exceed full scale by more than 0.05 dB at 44.1 kHz (at most 0.33 dB) and 1,913 at 96 kHz (at most 0.65 dB); below 20 Hz more is possible (Sundara 1.5 dB from 10 Hz up) | lab, 150 points from 20 Hz to 20 kHz | open: check that the limiter catches it, or lower the preamp in use |
| ReplayGain scanner: loudness of a tone | 997 Hz, -20 dBFS, both channels: -20.00 LUFS | lab | right; the official test cases are still to be run |

## Not possible in the lab
Apple's sample rate converter, file decoding, real devices. These need tests on the Mac.

## Suspicions from reading, not measured yet
- `EqualizerDSP.processWetStereoInPlace`: the preamp ramp is as long as one block at most, so with 64-frame blocks a change takes 1.3 ms instead of 10 ms. May tick.
- `ReplayGainScanner.applyPermanentGainAdjustment`: raises the level of a file without checking the peak first.
- Stereo impulse files converted to another sample rate: check the level of the result.

## Decisions
- The short list keeps its ids, so a chosen headphone stays chosen; its correction changes to the measured one. DT 1990 Pro uses the entry for balanced earpads, Sundara the one for earpads since 2020, AirPods Pro 2 the HypetheSonics entry (oratory1990 has none).

## Unfinished work on other branches
None.
