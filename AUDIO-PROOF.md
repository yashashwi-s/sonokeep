# Proof for the sound features

What the app says, what is true, how it was measured. "Lab" = the app's own Swift sound code compiled on Linux (swift:6.1 in Docker, small stand-ins for Accelerate, os, CryptoKit and the Core Audio types, kept outside the repository), its output analysed with numpy. "Mac" = a test in this repository that passed on GitHub's Macs. Nothing is called proven that is not listed with one of the two.

| Feature or claim | What is true | Measured | Result |
|---|---|---|---|
| Equalizer: the drawn curve is the curve in the sound | largest difference 0.08 dB from 20 Hz to 20 kHz, and that is at 30 to 100 Hz with 352.8/384 kHz, where the analysis itself is coarse | lab: impulse through 64 random set-ups, all 8 filter types, graphic bands, headphone corrections, 44.1 to 384 kHz, random block sizes | right |
| Equalizer: left stays left | left and right the same to 1e-11 dB, impulses at different places do not mix | lab, same run | right |
| Equalizer off changes nothing | 20,000 random samples bit-identical | lab | right |
| Built-in presets do not clip | Classical +0.023, Electronic +0.033, Vocal Clarity +0.003 dB at some sample rates | lab, 8 rates; own test | fixed, now at most -0.045 dB (Flat: 0); lab and Mac (9f0acad) |
| Ten built-in headphones "AutoEQ (Harman Over-Ear)" | none of them was an AutoEQ entry; largest difference to the matching entry 2 to 6 dB, 1 to 2 dB rms | lab, compared with the bundled catalogue | fixed: exact copies of catalogue entries, true source shown; lab and Mac (9f0acad) |
| Headphone catalogue (8,850): the entry's preamp prevents clipping | from 20 Hz up, 941 entries exceed full scale by more than 0.05 dB at 44.1 kHz (at most 0.33 dB) and 1,913 at 96 kHz (at most 0.65 dB); below 20 Hz more is possible (Sundara 1.5 dB from 10 Hz up) | lab, 150 points from 20 Hz to 20 kHz | left as published by AutoEQ; the limiter behind the equalizer is on unless the listener turns clipping prevention off, and holds true peaks at -0.15 dBTP |
| Moving an equalizer or crossfeed control never clicks | it did: what a 200 Hz tone at -12 dBFS got above 6 kHz was -20 dBFS (band removed), -42 (filter type), -53 (preamp, 32-frame blocks), -44 (crossfeed strength) | lab: 16 equalizer and 3 crossfeed changes, blocks of 32 and 512; own test, all 16 of its cases fail on the old code | fixed: -104 dBFS or lower in every case; lab and Mac (ec9c0e1) |
| Changing the headphone correction never thumps | it did: up to 22 dB above the music in the low bass for 22 of the tested changes. The tick test above takes low tones out and could not hear it. Found by claude/all (R-17) | lab: the test fails on this branch without the repair (22 failures), passes with it | fixed with the repair of claude/all (857af67a); Mac and iPhone (d0ad1a9d) |
| Low thumps of all other controls | peak after a change against the steady sound, tones of 40 Hz to 6 kHz: crossfeed below 1.0; Night Contour switched on 2.58 times; 40 random changes between extreme equalizers mostly below 1.4, worst 2.3 | lab; own test for Night Contour, fails on the old code | Night Contour fixed: 1.02 (off: 1.28); extreme equalizers left as they are; Mac and iPhone (d0ad1a9d) |
| iPhone: the first song begins with the room correction | began plain for up to 0.7 s and then jumped back by the filter's delay; found by claude/all (R-18) | their run with the real iPhone code; test in MobileFirstSoundTests | taken over; Mac and iPhone (d0ad1a9d) |
| Moving balance, width, polarity, night contour or ReplayGain never clicks | it did: -18 dBFS (polarity), -28 (balance), -32 (night contour off), -51 (ReplayGain). The channel block also went through untouched whenever its settings were being written at that moment | lab, blocks of 32 and 512; own test, all 10 of its cases fail on the old code | fixed: -127 dBFS or lower for the channel controls, about -90 for the night contour, -91 or lower for ReplayGain; lab and Mac (ec9c0e1) |
| Room correction: gain, mix, another file, off, file removed never click | all five did; swapping or removing a file cut straight from one sound to another | lab, blocks of 32 and 512; own test, all 10 cases fail on the old code | fixed; a new file starts once its main peak has passed, until then (at most 3 s for a very long file, usually 20 ms) the music plays uncorrected; lab and Mac (ec9c0e1) |
| Room correction computes exactly the filter in the file | error 131 dB below the music, both sides, random block sizes | lab against numpy | right |
| A room correction file made for another sample rate keeps its curve | 44.1 kHz file: 0.2 dB off at 20 kHz with 96 kHz music, 0.5 dB with 192 kHz, because only 32 frames of its converted beginning were kept | lab with a stand-in for Apple's converter; own test, uses Apple's on the Mac | fixed: 0.001 dB in the lab; the latency shown includes the 1.5 ms it needs; lab and Mac (ccac703) |
| Limiter | noise bursts and impulses 12 dB over, tones 3 to 6 dB over: true peak -0.15 dBTP or lower at 44.1 and 96 kHz; 40 Hz tone 6 dB over: distortion and noise -150 dB; -1 dBFS tone passes at its level; both sides get the same gain | lab, true peak read at 16 times the rate | right |
| Integer output for bit-perfect playback | all 16,777,216 values of 24 bits leave as they came, as 24 and as 32 bit; too large values stop at full scale | lab | right |
| DSD to PCM is flat in the audible range | it was not: 64 and 128 taps are too short. DSD64 at 20 kHz: -0.66 dB at 352.8 kHz, -0.42 dB at 176.4 kHz (the usual one), -1.62 dB at 88.2 kHz | lab: DSF with six tones from 100 Hz to 20 kHz; own test | fixed with 384 and 768 taps: within 0.012 dB at all three; DSD128 and DSD256 within 0.004 dB at 20 kHz; decoding costs 6 to 30 % of one core for both sides together; lab and Mac (ec9c0e1) |
| iPhone signal path: "64-tap FIR decimation on device" | wrong, it was 128 taps | read | fixed, no number any more |
| Compare A/B (equalizer off and on) is fair | on the iPhone the side without equalizer was up to 5.9 LU louder; the Mac had no such button | lab: all presets and built-in headphones with noise shaped like average music: within 0.28 LU; very bassy or bright sound: within 1.3 and 2.6 LU; own test | built on both; "about the same loudness" is what the help says; both apps built and tested (ec9c0e1) |
| Speed from 0.5x to 2x | pitch right within 0.001 cents, level within 0.001 dB, distortion -104 dB or lower (tape style) and -142 dB (pitch kept) for 100 Hz, 1 and 8 kHz; a tone too high for the new speed is removed, what folds back is below -97 dB; song length within 0.1 % (tape style) | lab, 44.1 and 96 kHz | right |
| Changing the speed never clicks | it did on the Mac: a 200 Hz tone at -12 dBFS got -30 to -43 dBFS above 6 kHz in tape style, -30 with pitch kept from 1.95x to normal | lab: nine changes, 44.1 and 96 kHz | fixed by claude/sound-library (cd39628), which is used here; measured again here: -61 dBFS or lower in tape style, below -140 with pitch kept, no frame lost. The player also fades and reads the music again 60 ms after a change, so even that is hardly heard; Mac and iPhone (78e4bd6) |
| Meters, waterfall and curves cost little to draw | no meter reaches the song list; one timer, none when hidden or paused; but scales were laid out 30 times a second and the waterfall was up to 3,072 shapes | counted in the code; pure parts timed in the lab | fixed: scales drawn once, waterfall one picture (0.15 ms); Mac and iPhone (78e4bd6), frame times on devices not measured |
| Headphone correction at launch | read all 8,850 entries on the main thread | lab, own test | fixed: only the line needed; Mac and iPhone (78e4bd6) |
| Goniometer labels (Mac) | +S and -S were swapped (S = L - R goes to the left) | read, geometry checked twice | fixed |
| iPad equalizer readout under the pointer | below 40 kHz sample rate it read the curve at a wrong frequency | calculated; own test | fixed; Mac and iPhone (78e4bd6) |
| Processing cost at 96 kHz, percent of one core of a cloud machine | 20 equalizer filters 0.9, limiter 0.8, crossfeed, balance and night contour below 0.1 each, room correction 0.8 (8,192 samples) to 7.9 (131,072) | lab | right |
| Mac: "Bit-perfect" | in no round did a sample change under this badge; an untouched, verified exclusive path is always called so | lab, 4,000 random combinations sent through the render code, bits compared (SignalPathTruthTests) | badge right |
| Mac: "Lossless" | was also shown for surround mixed to stereo, for 32-bit whole-number files (the app works in 32-bit float) and for devices with fewer bits than the file | lab, same test, fails on the old code | fixed; lab and Mac (ec9c0e1) |
| Mac: "1:1 Native Match" | a conversion inside the app was hidden when file and device had the same rate | lab, same test | fixed; lab and Mac (ec9c0e1) |
| Mac: no stage is missing | surround mix, peak limiter, A/B level match and sleep timer fade were missing; equalizer and headphone correction were named even when flat | lab for the list, what the player hands over only read | fixed; lab and Mac (ec9c0e1) |
| Mac: mute, speed with changed pitch | mute was "-120 dB", speed was called "Practice" | lab | fixed; lab and Mac (ec9c0e1) |
| AirPlay and CarPlay | nobody can see what is sent; it was called lossless | lab for the badge | fixed: "Not confirmed"; lab and Mac (ec9c0e1) |
| Bit-perfect from the first sample | every song start had a fade of up to 25 ms, also in bit-perfect mode | read; without the fade the render code passes bits unchanged (lab) | fixed for a start at 0:00; jumps and pauses still fade on purpose; lab and Mac (ec9c0e1) |
| iPhone signal path | ReplayGain missing for the first song; "Matched" wrong for converted DSD; lossless marks wrong for surround and AirPlay; speed 1.25 shown as 1.2 | lab for the logic, 6,000 combinations, no samples sent; the rest read | fixed; lab and iPhone (ec9c0e1) |
| "Enhanced", "Verified Lossless", "true hi-res", "macOS never resamples", "64-bit" for every effect and others | not provable or wrong | read, compared with the code | reworded in seven languages |
| Meter labels: 1 s hold, 20 dB/s, OVER at -0.1 dBFS, 0 VU = -18 dBFS; waveform bands 160 Hz and 2.5 kHz | the same in the code | read | right |
| Dynamic range score (DR) | ignored the rest after the last full 3 s and the 44.1 kHz block rule; up to 1 point off | lab: 17 made-up files against an own numpy version of dr14_t.meter; own test | fixed, equal within 0.02 dB; album DR averages whole-number scores as the TT log does; stored values stay until scanned again; lab and Mac (ccac703) |
| Spectrum: 0 dB is full scale | read -1.6 to -3.2 dB (-5.9 at 384 kHz), one side only -8 to -9, one side inverted nothing | lab: 40 tones at 8 rates; own test | fixed: 0.00 dB; low tones stay in their own band at high rates too; lab and Mac (ccac703) |
| VU, sample peak, true peak, OVER, correlation, balance | 0 VU = -18 dBFS RMS, 99 % after 300 ms; peaks right within 0.002 dB; +1, -1 and 0 | lab, 8 rates | right |
| "Suspected fake lossless" | 51 of 164 honest files were accused (radio, old records, early digital) | lab: 164 honest and 106 doubtful made-up files, real codecs through ffmpeg; own test | fixed: 0 of 164. Still found: 12 of 22 blown-up CDs, 4 of 6 for each low-bitrate codec; the rest is answered with "can't tell"; lab and Mac (ccac703) |
| ReplayGain with broken tags | "nan" or an endless cut made silence, a peak of 32767 turned the song down 90 dB | lab; own test fails on the old code | fixed: counted as missing; lab and Mac (ccac703) |
| Permanent gain | raised without looking at the peak (29 % of the samples clipped in the test), made 16-bit FLAC 24 bits | ffmpeg by hand; own test for the limit | fixed; the whole tool has not run yet, lab and Mac (ccac703) |
| Converter through ffmpeg | 96 to 44.1 kHz folded 23 kHz back at -20 dB and took 1.3 dB off 20 kHz; no dither at 16 bits; DSD became 16 bits | ffmpeg by hand with the new settings: -124 dB and 0.0 dB | fixed; the whole converter has not run yet, lab and Mac (ccac703) |
| Blind test statistics, edition alignment, bit comparison | probability equals scipy; alignment within 1 ms; one 24-bit step is found | lab | right; files with 32-bit whole numbers are compared at 24 bits only |
| Cost of meters and spectrum | 0.5 % of a core at 44.1 kHz, 4 % at 384 kHz | lab | right |
| Practice speed with changed pitch: noise | 88, 74, 68, 64 dB below a tone of 1, 5, 10, 15 kHz | lab; own test, fails on the old code | fixed: 123, 119, 114, 101 dB; Mac and iPhone (78e4bd6). 20 kHz loses 1.2 dB near normal speed |
| Night Contour "ISO 226:2023" | 2003 formula with wrong 10 kHz values: 2.04 dB instead of 1.20 at 60 phon; and only half of the shown boost was heard at 80 Hz and 10 kHz | lab: formula by two people independently, impulse at 5 volumes, 44.1 and 192 kHz; own tests, fail on the old code. The standard itself was not seen | fixed: shown = heard within 0.15 dB, ISO within 0.6 dB up to 1 kHz and 1.2 dB up to 12.5 kHz until the bass limit; Mac and iPhone (78e4bd6) |
| Equalizer APO and AutoEQ files: filters | wrong for LS/HS, shelves and notches without Q, BW, "1,000 Hz", several preamps | lab: 400 random files against numpy written from APO's source, 44.1 to 96 kHz; own tests | fixed: exact at 48 kHz (BW filters up to 9 dB off at 96 kHz in extreme cases); AutoEQ files 0.0 dB; Mac and iPhone (78e4bd6) |
| GraphicEQ files (127 points) | up to 13 dB off near 20 kHz | same | fixed: within 0.5 dB below 10 kHz (0.8 at 96 kHz), up to 1.8 dB above |
| What an equalizer file asks for and the app cannot do | left and right were mixed onto both ears, the rest ignored in silence | own tests | fixed: left out and named; both ears get the left settings if they differ. The Mac now shows the warnings; pages only read |
| Equalizer export and import again | up to 0.1 dB off | 20 random set-ups, own test | fixed, 0.01 dB. |
| Crossfeed | equals libbs2b to 3e-8, curve = sound within 0.0001 dB, delay shown is right | lab, 3 presets, 44.1 and 96 kHz | right |
| Width, polarity, swap, balance, headroom | as arithmetic says | lab | right |
| Ear-Match | level and balance right; "1/3-octave noise" was 0.64 of that width | lab; own test | fixed |
| Bit comparator | equal files above 10 minutes were never called equal; "24-bit tolerance" is -120 dBFS, about 8 steps | lab; own test, fails on the old code | fixed; Mac and iPhone (78e4bd6) |
| Hearing dose (iPhone) | ignored the loudness of the song (-8 LUFS counted 6 dB too low), said "dB(A)" and "SAFE"; NIOSH, WHO and 3 dB exchange are right | read, arithmetic; own test | fixed; Mac and iPhone (78e4bd6). How iOS volume maps to dB is an assumption |
| iPhone signal path: crossfade, sleep timer | were missing | own tests | built; Mac and iPhone (78e4bd6). |
| Edition compare, "Lossless (> 320)", low bitrate warning, USB DAC "up to 192 kHz", jog disc, ear test "safe" | not provable or wrong | read; own tests for the logic | fixed or reworded in seven languages; Mac and iPhone (78e4bd6) |
| Floating-point files above full scale: converter and permanent gain | clipped (+6 dB tone to FLAC: distortion at -12 dBFS); WavPack became 32-bit float; a song was replaced even if its tags could not be written | ffmpeg by hand, the rest read; own tests | fixed: WAV stays floating point, others are turned down just enough; Mac and iPhone (78e4bd6) |
| Conversion with Apple's converter, while playing and in files | right level at 1 and 20 kHz, nothing folded back, first and last sample there, length right, 16-bit results have dither at -95.1 dBFS as calculated | Mac (78e4bd6): RateConversionSoundTests, ConversionSoundTests | right. One test measured the harmonic of a tone wrongly and is corrected (ba04e5f) |
| Converting 5.1 with 24 bits to Apple Lossless | noise near full scale, 4,500 frames, came back empty although the conversion reported success; 16 bits and stereo are right. Whether Apple's writer or reader fails is unknown | Mac (78e4bd6) | fixed: an empty result is now reported as a failure; Mac (ba04e5f) |
| Room correction: normalization | 1/sqrt(energy of the louder side), only turns down, the same for both sides, both right within 0.02 dB; the gain shown went stale after a change | lab | fixed, the gain is shown in dB. It does not prevent a narrow boost from clipping, the limiter does |
| iPhone: next song, fine trim, level match, sleep fade called off never click | a 200 Hz tone at -12 dBFS got -24 to -32 dBFS above 6 kHz | lab: the iPhone's own render code, blocks of 32, 512, 4,096; own tests, fail on the old code | fixed: changes glide over 10 ms, ReplayGain travels with the song; Mac and iPhone (8db5dd57) |
| iPhone: jump inside a song with Night Contour on | clicked, -23 dBFS | lab, old code | fixed by leaving out a reset; no own test for the jump |
| iPhone: order of effects, limiter, all off | ReplayGain, level match, equalizer, Night Contour, room, matrix, crossfeed, limiter, trim; never above the limiter's ceiling; all off changes no bit after the 12 ms start fade; left stays left | lab | right |
| iPhone: sleep timer at the end of a song | jumped if set or called off while that part was decoded, and was not listed | lab; own tests | fixed; Mac and iPhone (8db5dd57) |
| iPhone: DSD | was decoded to twice the rate of the DAC and converted again; flat within 0.011 dB to 20 kHz | lab; own test for the choice of the rate | fixed where a factor fits; DSD64 to DSD256 cost 1.3 to 6.5 % of real time on a cloud core, not measured on a phone; Mac and iPhone (8db5dd57) |
| iPhone: equalizer for each output | own setup by device, then by kind, then flat; a device plugged in during a blind test kept the old one | read; own test | fixed; Mac and iPhone (8db5dd57). iOS reports a new device after switching, so the first moments may have the old setup |
| Turned down on conversion; headphone correction not exported | were not said | read; own test | said now in seven languages; Mac and iPhone (8db5dd57) |
| Several sound changes within a moment | equalizer changed within 15 ms of being switched off cut its filters off; room correction began with 11 ms of silence after a jump, jumped when a second file came quickly, and could keep the filter of the wrong sample rate | lab: 400 random rounds, blocks of 32, 64 and 512; own tests, all fail on the old code | fixed: no fade gets stuck, everything off ends bit-identical; Mac and iPhone (8db5dd57) |
| Untouched output from the first buffer | equalizer and crossfeed faded out into it for up to 30 ms; the untouched path skipped ReplayGain's 10 ms move (jump of 8 dB) | lab, own tests. The 4,000 combinations of SignalPathTruthTests reset the effects before each round and could not see it | fixed; Mac and iPhone (8db5dd57) |
| One broken sample (NaN, infinite) or number in a file | silenced equalizer, crossfeed or room correction after it; equalizer files with 1e-320 gave no usable number | lab, own tests | fixed; Mac and iPhone (8db5dd57) |
| Crossfade level | equal power: different songs within 0.1 dB, identical sound +2.9 dB in the middle | lab | right |
| Crossfade of two loud songs | reached +2.8 dBFS and clipped 0.4 % of the samples, because the limiter slept without an effect; at full volume the untouched path skipped it altogether | lab, Mac and iPhone render code; own tests | fixed: the limiter runs exactly while the overlap is heard, samples before and after are bit-identical; Mac and iPhone (02967f27) |
| Silence trimmer | cut 5 s of a -60 dBFS intro and of a soft fade-out, and songs inverted on one side | lab; own tests, fail on the old code | fixed; a perfectly steady quiet pad from the first sample on still counts as noise; Mac and iPhone (02967f27) |
| Sweet Fade | faded over silence at the end, so the next song only started too quietly; "Minimum Silence Gap" on the iPhone did nothing | own test; read | fixed, slider removed; Mac and iPhone (02967f27) |
| Musical key and its confidence | 398 made-up songs: 86 % exact, 13 % relative key or a fifth away; the same from -49 to +49 cents and 22 to 384 kHz; "high" was right 68 of 68 times, below 20 % 67 % | lab | right; real recordings will be less often right |
| Unsure key or tempo against the file's tag | a guess could replace a tag, and was written into files | read; own test | fixed: nothing below 35 %; Mac and iPhone (02967f27) |
| Tempo | within 2 % from 60 to 160 BPM with drums, above always half; without drums 17 of 36 right. A held tone read 114 BPM | lab; own test | held tone fixed, the half tempo is said on the Mac; Mac and iPhone (02967f27) |
| Blind test (ABX) | choice random (50.03 % of 200,000), never visible before the end; but the iPhone raised the quieter song into the limiter and started A and B at different moments | lab, read; own test for the start | fixed; Mac and iPhone (02967f27). The Mac's device list shows the rate, which gives X away if A and B differ in it; the page warns |
| Waveform | band colours equal numpy within 1e-7, 8 to 384 kHz; the RMS core was scaled to its own maximum | lab; own test | fixed: same scale as the peaks; Mac and iPhone (02967f27) |
| DSD over PCM: bits, order, markers, silence | DSF in both bit orders and DFF, DSD64 to DSD256, one and two channels, 24 and 32 bits: every bit in order; markers never break through start, pause, jump, mute, underrun, join and end; silence is 0x69. A last half word (under 16 bits) is dropped | lab: made files through decoder, buffer and output, compared with the bytes written; DoPOutputTruthTests; three faults put in on purpose were found | right |
| DSD over PCM: rate | 1/16 of the DSD rate (176.4, 352.8, 705.6 kHz); otherwise DSD becomes PCM and the texts say so, but not why | lab, read | right |
| Exclusive mode switched while paused; format of the device | resume went on in the old mode; the format was read before the device had changed; a format that silences other apps could be chosen | read; Mac tests for two of three | fixed; Mac (d0ad1a9d), no real DAC tried |
| Mono | was 0.707 x (L + R): the same signal on both sides became 3 dB louder and could pass full scale. Now 0.5 x (L + R) | arithmetic; changed test | fixed; lab and Mac (ec9c0e1) |
| Night contour cannot clip after the limiter (Mac) | bass boost and volume together stay at or below 0 dB at the 12 settings tried | lab: volume 1, 0.5, 0.1 with songs of -9 to -30 LUFS | right |
| Words about sound in seven languages | some translations said something else: resampled for upsampled (es), level for gain (de), crosstalk for crossfeed (fr, es, zh), lossless for non-destructive (zh); "Invert Phase" flips polarity; the blind test explained its probability wrongly | about 1,650 texts read in all languages; numbers, units and placeholders compared by script | fixed in both apps (c1453bd9, 06220c5b); not built yet |
| Equalizer and headphone changes at 192 and 384 kHz | thumped: up to 2.0 and 3.27 times the steady level (1.36 at 48 kHz) | lab: 90 changes between built-in headphones, two tones; own test, fails on the old code | fixed: at most 1.35, no extra cost measurable; a band moved between extremes can still reach 1.8 (4.35 before); Mac check open (679bc579) |
| Room correction chosen while stopped, or still being converted when a song starts | the song began with the old filter and jumped to the new one | lab; own tests, fail on the old code; 150 starts with two threads | fixed: right from the first sample; Mac check open (1a56a957, 9a61428b) |
| Mac: crossfade in the signal path | shown 2 to 3 s before it was heard, and gone before it ended, so "Lossless" could show during it | lab, the real player; own test, fails on the old code | fixed; Mac check open (024bd616) |
| Mac: pause, jump, resume in bit-perfect exclusive mode | about 32,000 frames with speed and effects were played while the path said untouched | lab, the real player; own tests, fail on the old code | fixed, also when the mode is switched off in pause; Mac check open (78413742, e341932b); no real DAC tried |
| Mac: Audio Units switched on or off | 2 to 3 s already processed were still heard, no longer named and without the limiter | lab, the real player with a stand-in for an Audio Unit; own test, fails on the old code | fixed; Mac check open (e6ab838f) |
| iPhone: ReplayGain changed in the last seconds of a song | was ignored for the whole next song | lab, the iPhone's own player; own test, fails on the old code | fixed; iPhone check open (de37c184) |
| Mac: Night Contour while the volume slider moves | the bass boost stayed at the quiet volume's value until the slider was let go: 15.8 dB too much at 40 Hz from 20 % to full, behind the limiter | lab, the real player; own test, fails on the old code | fixed; Mac check open (e44b8e32) |
| Integrated loudness, scanner and live meter | EBU Tech 3341 cases 1 to 6 (6 with 5.0 channels): within 0.05 LU at 44.1, 48, 96 and 192 kHz; both give the same number | lab | right |
| Integrated loudness of whole songs | 12 made-up songs of 40 s, -44 to -7 LUFS, 44.1 to 192 kHz, three of them 5.1: the same as ffmpeg's ebur128 to the 0.1 LU it prints; true peak within 0.3 dB, and never below the sample peak as ffmpeg's sometimes is | lab | right |
| Short-term and momentary loudness | Tech 3341 cases 9 and 12: -22.98 and -22.96 at the worst rate, wanted -23 | lab | right |
| Loudness range | Tech 3342 cases 1 to 4: exact at 4 rates | lab | right |
| True peak | Tech 3341 cases 15 to 19, tones with a 20 ms fade: within 0.03 dB at 44.1, 48 and 192 kHz (allowed +0.2/-0.4) | lab | right |

## What a listener from foobar2000, Roon, Audirvana or JRiver looks for (part D)
| Looked for | SonoKeep | Decision |
|---|---|---|
| Hearing an effect against the untouched sound at equal loudness | iPhone without loudness match, Mac not at all | built (HIFI-13) |
| A setup for each output device | there: headphone, crossfeed, bit-perfect, exclusive, highest rate on the Mac; equalizer for each output on the iPhone | nothing to do |
| Room correction files, convolution | there on the Mac | nothing to do |
| Headroom control, clipping warning | there | nothing to do |
| Signal path, exclusive mode, DoP | there | nothing to do |
| Choosing the output rate by hand, upsampling to a fixed rate | not there, only a highest rate | not now: more risk than use, and Apple's converter is used where rates differ |
| Dither for 16-bit outputs | not there; the player hands over 24 or 32 bits | not now: only matters for old 16-bit devices |
| Playing from memory | not there | not needed: files are read well ahead |

## Not possible in the lab
Apple's sample rate converter, file decoding, real devices. These need tests on the Mac.

## Suspicions from reading, not measured yet
- Room correction lets one block through uncorrected when its settings are being written at that very moment (read; a possible cause of one unsteady start in 150).
- 96 kHz copies of radio or early digital recordings may still be called "possibly upsampled".

## Faults for other runs
- claude/sound-library: a rehearsal left with a speed other than 1 keeps its reader for the next songs. At a gapless join it ignores the change of song: song two was heard in full while song one was shown, and only song one was reported as finished (lab, Mac player, `AudioPlaybackEngine.swift` about line 5337). The iPhone has the same code (`MobileAudioEngine.swift` about line 3333, read only). Idea: handle joins that are no loop repeats there, or set the speed back when the song changes.
- claude/sound-library: each song of a gapless album is converted alone when song and output rate differ, so the ends of the filter are lost at the join. In a numpy model (44.1 to 48 kHz, tone at -6 dBFS) this is a tick of about -34 dBFS. Idea: keep one converter while the next song has the same rate. Not measured with Apple's converter.
- claude/sound-library: an A-B loop with rate conversion throws away what the converter still holds at B, so the loop may end a little early (Mac and iPhone; read, not measured).
- claude/sound-library: `PortableFolderSyncEngine` tags converted files with `try?`; if that fails the file has no tags and nobody is told.
- claude/website: src/data/faqs.ts, guides/dsd-dop-mac and guides/bit-perfect-mac say EQ or ReplayGain switches DSD from DoP to PCM. The app never does that; while DoP is on, effects are skipped. "64-bit float PCM pipeline" is wrong too: 32-bit float audio, the equalizer filters calculate in 64 bits.

## Known limits
- iPhone Night Contour sits before the limiter, because iOS sets the volume after the app. With loud songs at low volume the limiter takes back part of the bass (calculated: 7 dB at 50 Hz at 10 % volume). The page says so now. The Mac has it after the limiter.
- "About the same loudness" when comparing: the plain side is never raised, because it could clip. When the equalizer makes the music 0.5 dB or more louder, both apps now say by how much while comparing (own test, within 1 dB).
- Night Contour switched off at 1 % volume leaves -80 dBFS (not -90) above 6 kHz with blocks of 32 frames.
- A volume jump from very low to full on the Mac can overload for some milliseconds, because the bass boost needs 30 ms to go (reasoned, not measured).
- An equalizer file with 100,000 filters takes 3.7 s to read; 5,000 take 0.2 s.

## Risks of exclusive mode that stay (read, no device here)
- With DSD over PCM a DSD song plays at the device's full level whatever the slider says; DoP cannot be scaled. The slider is locked and the texts say so.
- Pause and stop break DoP off without the 30 ms of DSD silence the sleep timer sends; some DACs may click.
- Devices with more than two channels use only the first stream and channels 1 and 2.
- After a crash macOS frees the device, but changed bits and rate stay.
- DSD to PCM on the Mac always divides by 16, so a DAC limited to 96 kHz gets a second conversion.

## Decisions
- The short list keeps its ids, so a chosen headphone stays chosen; its correction changes to the measured one. DT 1990 Pro uses the entry for balanced earpads, Sundara the one for earpads since 2020, AirPods Pro 2 the HypetheSonics entry (oratory1990 has none).

## Checks on GitHub's Macs, and what is next
Nothing is left to repair here that is known and safe before the launch. Open: one try with a real DAC (exclusive mode, DSD over PCM). The limits and risks that stay are listed above.

1. ec9c0e1: Mac and iPhone build and all tests pass.
2. Done: random test of all setting combinations (SignalPathTruthTests), and of changes one after another (SoundChangesInARowTests).
3. ccac703 (room correction at other rates, meters, DR, false lossless, ReplayGain, converter): Mac and iPhone build and all tests pass.
3b. 78e4bd6: iPhone build and all tests pass; Mac build passes, all tests pass but four: the two above, `testAtHalfSpeedTheNextSongIsShownWhenItIsHeard` (60,416 instead of 57,914 +/- 2,500, equally red on claude/sound-library) and `testAClearedLoopStopsRepeatingAtOnce` (a step of 0.89 once; not seen there). Both belong to claude/sound-library.
3c. ba04e5f: the conversion tests are green on the Mac, and the loop test too. Red: `testAtHalfSpeedTheNextSongIsShownWhenItIsHeard` (repaired since on claude/sound-library) and once on the iPhone `testWaveF1SyncIntegrityLyricsArtworkWatermarksAndPlaylists` (connection timed out after 15 s; green in 78e4bd6). Neither is about sound.
3d. 8db5dd57: Mac and iPhone build and all tests pass.
3e. 02967f27: iPhone build and all tests pass; Mac build passes, one test red: `testAClearedLoopStopsRepeatingAtOnce`, which is red on claude/sound-library (101f3323) too and belongs there.
3j. The review round of 25 December, 17:05 to 17:35, goes to the Macs at 18:30 (not sooner than two hours after 8c56fdf7).
3f. f38436e5: Mac and iPhone build and every test passes.
3g. d0ad1a9d: iPhone build and every test passes; on the Mac only the temporary picture test complained, about the machine's screen of single resolution. Seen on its pictures and right: waterfall, goniometer, loudness chart, equalizer, crossfeed curve, waveform. The VU dials do not show there, because the machine reduces motion.
3h. 36a6f574: iPhone build and every test passes; Mac build passes, all sound tests pass, the needle dials are seen (−20, −7, 0, +3, −3, +1 exactly on their marks). Red are two tests of claude/sound-library that came with the merge of b935877e: `RandomBackupTests.testSavingABackupNeverCostsTheOneBeforeOrTheLibrary` ("database disk image is malformed" when a library is opened) and `RandomExportTests.testSongsComeOutOfTheFilesAsTheyAre` (an invisible U+FEFF at the start of an artist is lost, round 53). For claude/sound-library.
3i. 8c56fdf7: everything together. iPhone build and every test passes; Mac build passes, all sound tests pass, the export test is repaired. Red: `RandomBackupTests.testSavingABackupNeverCostsTheOneBeforeOrTheLibrary` again. The database code is the same as on claude/sound-library. By reading: the test overwrites every third page of a library and then opens it outside of its `do`; when the damage lies where opening reads, `LibraryDatabase(url: damaged)` throws "malformed", which is right for the app. Repair of the test, for claude/sound-library: accept an error from opening too.

The lab also runs the repository's own test files: DSPTests, DSDAndDecoderTests, BroadcastLoudnessDetectorTests and AutoEQCatalogTests all pass there; in Wave4DSPLabTests one of its tests cannot run, because it needs Apple's file reader.

## Unfinished work on other branches
25 December, 17:35: the three reviews (effects, players, words) are merged; nothing is left on their branches.
None; all claude/audiophile-wip-* branches are merged.
