#!/usr/bin/env python3
"""Writes our own small piece of music as a lossless recording: song.py OUT.wav [SECONDS] [free]     "free": the tempo breathes and the accents change, as when people play
Bass, electric piano, a plucked melody, ride cymbal and brushes, all calculated here, so nobody else has rights in it.
CD quality (44.1 kHz, 16 bit). The cymbal reaches the top of what a CD holds, much weaker than the low tones, as a real one does."""
import sys
import numpy as np
from scipy.signal import butter, sosfilt, resample_poly

R, OVER = 44100, 1
out, length = sys.argv[1], float(sys.argv[2]) if len(sys.argv) > 2 else 40.0
rng = np.random.default_rng(7)
beat = 60 / 88
N = int(R * length)
mix = np.zeros((N + R * 8, 2))
room = np.zeros_like(mix)
hz = lambda m: 440 * 2 ** ((m - 69) / 12)


free = len(sys.argv) > 3 and sys.argv[3] == "free"
wind = np.random.default_rng(8); points = np.arange(0, length + 40, beat * 2)
moved = np.cumsum(np.r_[0, beat * 2 * wind.uniform(.72, 1.35, len(points) - 1)]); accent = 10 ** (wind.uniform(-5, 1, len(points)) / 20)


def put(sound, at, gain=1.0, pan=0.0, wet=0.2):
    if free: gain *= np.interp(at, points, accent); at = float(np.interp(at, points, moved))
    i = int(max(0, at) * R)
    if i >= N: return
    a = (pan + 1) * np.pi / 4
    s = np.outer(sound, [np.cos(a), np.sin(a)]) * gain
    s = s[: len(mix) - i]
    mix[i:i + len(s)] += s; room[i:i + len(s)] += s * wet


def band(x, lo, hi=None):
    return sosfilt(butter(2, [lo, hi], "band", fs=R, output="sos") if hi else butter(2, lo, "high", fs=R, output="sos"), x)


def keys(m, dur, vel):
    t = np.arange(int(R * (dur + .6))) / R; f = hz(m)
    env = np.exp(-t * (1.1 + m / 60)) * np.minimum(1, t / .004) * np.where(t > dur, np.exp(-(t - dur) * 12), 1)
    tine = np.sin(2 * np.pi * f * 14 * t) * np.exp(-t * 22) * .35 * vel
    return env * np.sin(2 * np.pi * f * t + (1.1 * vel * np.exp(-t * 3)) * np.sin(2 * np.pi * f * t) + tine) * vel * (1 + .10 * np.sin(2 * np.pi * 4.6 * t))


def pluck(m, dur, vel, bright):
    n = R / hz(m); k = int(n); L = int(R * dur); burst = rng.uniform(-1, 1, k)
    kernel = np.ones(1 + int((1 - bright) * 14)); burst = np.convolve(np.r_[burst, burst], kernel / kernel.sum(), "same")[:k]
    y = np.zeros(L + k); y[:k] = burst
    for i in range(k, L + k, k):                       # one period after the other, each a little softer than the last
        last = y[i - k:i]; new = .5 * last + .25 * np.roll(last, 1) + .25 * np.roll(last, -1) if bright < .5 else .72 * last + .28 * np.roll(last, 1)
        y[i:i + k] = (new * .9985)[: len(y[i:i + k])]
    y = resample_poly(y, 1, 1)[:L]; t = np.arange(L) / R
    return y / (np.abs(y).max() + 1e-9) * vel * np.exp(-t * (1.4 if bright < .5 else 2.2)) * np.minimum(1, (L - np.arange(L)) / 900)


def ride(vel, dur=2.2):
    t = np.arange(int(R * dur)) / R
    parts = np.exp(rng.uniform(np.log(420), np.log(20500), 160)); y = np.zeros_like(t)
    for f in parts: y += np.sin(2 * np.pi * f * t + rng.uniform(0, 6.28)) * np.exp(-t * (1.0 + f / 5200)) * rng.uniform(.3, 1) * (f / 5000) ** .1
    stick = band(rng.normal(0, 1, len(t)), 3000) * np.exp(-t * 55) * 9
    wash = band(rng.normal(0, 1, len(t)), 6000) * np.exp(-t * 3.4) * 2.6 * np.minimum(1, t / .02)
    return (y + stick + wash) / 40 * vel


def brush(vel, dur=.34):
    t = np.arange(int(R * dur)) / R
    return band(rng.normal(0, 1, len(t)), 900) * np.sin(np.pi * np.minimum(1, t / dur)) ** 1.6 * np.exp(-t * 5) * .22 * vel


def kick():
    t = np.arange(int(R * .4)) / R
    return np.sin(2 * np.pi * (46 * t + 5 * (1 - np.exp(-t * 32)))) * np.exp(-t * 11)


CHORDS = [(38, [53, 57, 60, 64]), (43, [53, 57, 59, 64]), (36, [52, 55, 59, 62]), (45, [52, 55, 60, 64]),
          (41, [52, 57, 60, 64]), (47, [50, 53, 57, 62]), (40, [50, 56, 59, 62]), (45, [49, 55, 58, 64])]
TUNE = [(0, 76), (1, 74), (1.67, 72), (3, 69), (4, 71), (5.67, 74), (8, 67), (9, 71), (9.67, 74), (11, 76), (12, 72), (14.67, 69),
        (16, 77), (17, 76), (17.67, 72), (19, 69), (20, 74), (21.67, 77), (24, 71), (25, 74), (25.67, 80), (27, 76), (28, 73), (30, 69)]
bars = int(length / beat / 4) + 2
hum = lambda k=.007: rng.normal(0, k)
rides = [ride(1) for _ in range(6)]
for b in range(bars):
    t0 = b * 4 * beat; root, chord = CHORDS[b % 8]; nxt = CHORDS[(b + 1) % 8][0]
    line = [root, chord[1] - 12, chord[2] - 12 if b % 2 else root + 7, nxt + (1 if rng.random() < .5 else -1)]
    for q in range(4):
        put(pluck(line[q], beat * 1.25, .8, .1), t0 + q * beat + hum(.004), .62, -.05, .05)
        put(rides[rng.integers(6)], t0 + q * beat + hum(), .30 if q % 2 else .24, .38, .25)
        if q % 2: put(rides[rng.integers(6)], t0 + (q + .66) * beat + hum(), .17, .38, .25)
        put(brush(1 if q % 2 else .5), t0 + q * beat - .04, .8, -.25, .3)
    put(kick(), t0 + hum(.003), .32, 0, .02)
    for start, dur in ((.02, 1.6), (2.66, .9)):
        for i, m in enumerate(chord): put(keys(m, beat * dur, .55 + .2 * rng.random()), t0 + start * beat + i * .009, .085, -.32 + .1 * i, .4)
    if b >= 2:
        for at, m in TUNE:
            if (b - 2) % 8 == int(at // 4): put(pluck(m, 1.5, .8, .85), t0 + (at % 4) * beat + hum(), .20, .14, .5)
tail = rng.normal(0, 1, (int(R * 1.3), 2)) * np.exp(-np.arange(int(R * 1.3)) / R * 5)[:, None]
size = len(room) + len(tail)
wet = np.fft.irfft(np.fft.rfft(room, size, axis=0) * np.fft.rfft(tail, size, axis=0), size, axis=0)[: len(mix)]
y = (mix + wet * .035)[:N]
# High tones get weaker in air and in real instruments: level up to 3.5 kHz, 9 dB less for each octave above that.
f = np.fft.rfftfreq(len(y), 1 / R)
y = np.fft.irfft(np.fft.rfft(y, axis=0) * (1 / np.maximum(1, f / 3500) ** 1.5)[:, None], len(y), axis=0)
y[-R * 2:] *= np.linspace(1, 0, R * 2)[:, None] ** 1.5
y = np.tanh(y * 1.1); y *= .80 / np.abs(y).max()
y += (rng.random(y.shape) - rng.random(y.shape)) / 32768         # dither, as in every honest CD
import wave
with wave.open(out, "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(R); w.writeframes((y * 32767).astype("<i2").tobytes())
