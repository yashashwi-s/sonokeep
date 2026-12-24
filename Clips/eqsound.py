#!/usr/bin/env python3
"""What the app's graphic equalizer does to a song while somebody moves the bands.

    eqsound.py SONG FROM SECONDS GAINS.json OUT.wav [--music FOLDER] [--loop]
    eqsound.py SONG FROM SECONDS touches.tsv OUT.wav --zero CLOCK --graph LEFT TOP WIDTH [--speed 10]
    eqsound.py --test

GAINS.json: [[second, band, dB], ...] or {"preamp": dB, "gains": [...]}. Bands 0 to 9 are 31 Hz to 16 kHz. Between two points of
a band the gain moves softly; before the first point it is 0 dB, after the last it stays.
touches.tsv comes from the robot. CLOCK is the time at the clip's first picture (its mark in steps.tsv), LEFT TOP WIDTH the place
of the graph on the screen in points, --speed the slowing of the recording. Every finger that lands in the graph moves the band
next to it, as in EQResponseGraph.

Same as EqualizerDSP, BiquadFilter and ReplayGainProcessor in Sources/SonoKeepAudio/DSP: ten peaking filters with Q 1.414 in a row,
10 ms from one set of coefficients to the next, the preamp only when the user sets one, then the limiter (from -0.5 dB, never over
-0.3 dB between the samples). Two things are simpler: the limiter's delay of 1.2 ms is taken out again, and it is on from the start."""
import argparse, json, math, sys
import numpy as np
import scipy.signal
from cutsound import FPS, RATE, click, find, play, read, whole_pictures, write

BANDS = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
Q = math.sqrt(2)
STEP = RATE // 100              # coefficients move for 10 ms, then the next set
GRAPH = (30, 12, 40, 48, 196)   # left and top of the plot, what width and height lose to its scales, height of the graph
RANGE = 18


def clamp(db):
    return min(RANGE, max(-RANGE, db))


def design(band, db):
    if abs(db) < 1e-4:
        return np.array([1.0, 0, 0, 0, 0])
    w = 2 * math.pi * min(BANDS[band], RATE * 0.495) / RATE
    alpha, cos, A = math.sin(w) / (2 * Q), math.cos(w), 10 ** (db / 40)
    return np.array([1 + alpha * A, -2 * cos, 1 - alpha * A, -2 * cos, 1 - alpha / A]) / (1 + alpha / A)


# ---- gains over time

def soft(t):
    return t * t * t * (t * (6 * t - 15) + 10)


def from_list(points):
    """A function: second -> ten gains."""
    line = [sorted((s, clamp(db)) for s, b, db in points if b == i) for i in range(10)]

    def gains(t):
        out = np.zeros(10)
        for i, p in enumerate(line):
            if not p or t < p[0][0]:
                continue
            out[i] = p[-1][1]
            for (s0, a), (s1, b) in zip(p, p[1:]):
                if s0 <= t < s1:
                    out[i] = a + (b - a) * soft((t - s0) / (s1 - s0))
                    break
        return out
    return gains


def from_touches(file, zero, graph, speed=1.0, start=None):
    """The gains the app sets while the fingers of touches.tsv are in the graph, rounded to 0.1 dB as it does."""
    left, top, width = graph
    x0, y0, less_w, less_h, height = GRAPH
    plot_w, plot_h = width - less_w, height - less_h
    at = [left + x0 + plot_w * math.log10(hz / 20) / 3 for hz in BANDS]
    now, moves = list(start or [0.0] * 10), [[] for _ in BANDS]
    for l in open(file):
        begin, _, _, _, _, path = l.rstrip("\n").split("\t")
        path = [tuple(map(float, p.split(":"))) for p in path.split(" ")]
        _, x, y = path[0]
        if not (left <= x <= left + width and top <= y <= top + height):
            continue
        band = min(range(10), key=lambda i: abs(at[i] - x))
        base = now[band]
        for t, _, yy in path:
            now[band] = clamp(round((base - (yy - y) / plot_h * 36) * 10) / 10)
            moves[band].append(((float(begin) + t - zero) / speed, now[band]))
    first = list(start or [0.0] * 10)

    def gains(t):
        return np.array([np.interp(t, [m[0] for m in p], [m[1] for m in p]) if p and t >= p[0][0] else f for p, f in zip(moves, first)])
    return gains


# ---- the sound

def filter_band(x, sets):
    """Direct form II transposed, one set of coefficients for each STEP; as StereoBiquadFilter does it."""
    y = np.empty_like(x)
    z = np.zeros((2, 2))
    now = sets[0]
    for k, want in enumerate(sets):
        a = k * STEP
        piece = x[a:a + STEP]
        if np.array_equal(want, now):
            y[a:a + STEP], z = scipy.signal.lfilter(now[:3], [1, now[3], now[4]], piece, axis=0, zi=z)
            continue
        ramp = now + (want - now) * (np.arange(1, STEP + 1) / STEP)[:, None]
        for c in (0, 1):
            z1, z2 = z[:, c]
            out = []
            for v, (b0, b1, b2, a1, a2) in zip(piece[:, c].tolist(), ramp.tolist()):
                w = b0 * v + z1
                z1 = b1 * v - a1 * w + z2
                z2 = b2 * v - a2 * w
                out.append(w)
            y[a:a + STEP, c] = out
            z[:, c] = z1, z2
        now = want
    return y


KNEE, CEILING, ATTACK = 0.94406088, 0.9660509, 32


def allowed(peak):
    if peak <= KNEE:
        return 1.0
    room = CEILING - KNEE
    return (KNEE + room * math.tanh((peak - KNEE) / room)) / peak


def limiter(x):
    """The gain goes down over 32 samples before a true peak, stays 30 ms, comes back in 80 ms."""
    peaks = np.abs(x).max(1)
    taps = np.arange(-23, 25)
    for part in (0.25, 0.5, 0.75):
        d = taps - part
        h = np.sinc(d) * np.i0(6 * np.sqrt(np.maximum(0, 1 - (d / 24) ** 2)))
        between = scipy.signal.fftconvolve(np.pad(x, ((24, 24), (0, 0))), (h / h.sum())[::-1, None], axes=0)
        peaks = np.maximum(peaks, np.abs(between[48:48 + len(x)]).max(1))
    if peaks.max() <= KNEE:
        return x, 0.0
    back, stay = math.exp(-1 / (0.080 * RATE)), round(0.030 * RATE)
    g, hold, gains = 1.0, 0, []
    for p in peaks.tolist():
        want = allowed(p)
        if want < 1 and want <= g * 1.0116:
            hold, g = stay, min(g, want)
        elif hold > 0:
            hold -= 1
        else:
            g = back * g + (1 - back) * want
        gains.append(g)
    g = np.array(gains + [gains[-1]] * ATTACK)
    low = np.lib.stride_tricks.sliding_window_view(g, ATTACK + 1).min(1)            # the lowest of now and the next 32
    smooth = np.convolve(np.pad(low, (ATTACK, 0), mode="edge"), np.ones(ATTACK + 1) / (ATTACK + 1), "valid")
    return np.clip(x * smooth[:len(x), None], -CEILING, CEILING), -20 * math.log10(smooth.min())


def equalize(x, gains, preamp=0.0, limit=True, lead=0.0):
    """gains(second) -> ten gains. The first `lead` seconds of x come before second 0."""
    n = -(-len(x) // STEP)
    y = np.pad(x, ((0, n * STEP - len(x)), (0, 0))) * 10 ** (preamp / 20)
    table = np.array([gains((k + 1) * STEP / RATE - lead) for k in range(n)])
    for i in range(10):
        if np.any(np.abs(table[:, i]) > 1e-4):
            y = filter_band(y, [design(i, db) for db in table[:, i]])
    y = y[:len(x)]
    return limiter(y) if limit else (y, 0.0)


# ---- the test

def test():
    """A swept sine with gains that stand still, against the peaking filter as it is defined in the analogue world."""
    def curve(gains, hz):
        total = np.zeros(len(hz))
        for f0, db in zip(BANDS, gains):
            s, A = 1j * np.tan(np.pi * hz / RATE) / np.tan(np.pi * f0 / RATE), 10 ** (db / 40)
            total += 20 * np.log10(np.abs((s * s + s * A / Q + 1) / (s * s + s / (A * Q) + 1)))
        return total

    n = 20 * RATE
    t = np.arange(n) / RATE
    k = math.log(20000 / 20)
    sweep = 0.05 * np.sin(2 * np.pi * 20 * 20 / k * (np.exp(t / 20 * k) - 1))
    x = np.pad(np.column_stack([sweep, sweep]), ((RATE, RATE), (0, 0)))
    hz = np.geomspace(25, 18000, 400)
    worst = 0
    for gains in ([0, -18, 0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0, 18, 0], [-18, -18, -18, 0, 0, 0, 0, 0, 0, 0],
                  [0, 0, 0, 0, 0, 0, -6, -12, -18, -18], [6, 4, 2, 0, -2, -3, 0, 2, 5, 7]):
        y, _ = equalize(x, lambda _: np.array(gains, float), limit=False)
        f = np.fft.rfftfreq(len(x), 1 / RATE)
        H = 20 * np.log10(np.abs(np.fft.rfft(y[:, 0])) / np.abs(np.fft.rfft(x[:, 0])))
        off = np.abs(np.interp(hz, f, H) - curve(gains, hz)).max()
        worst = max(worst, off)
        print(f"{gains}: at most {off:.3f} dB from the curve")
    # a sine while a band is pulled down as fast as a finger can: nothing may be added far away from it
    s = 0.3 * np.sin(2 * np.pi * 200 * np.arange(2 * RATE) / RATE)
    y, _ = equalize(np.column_stack([s, s]), from_list([[0.8, 3, 0], [1.0, 3, -18]]), limit=False)
    high = scipy.signal.sosfilt(scipy.signal.butter(8, 3000, "high", fs=RATE, output="sos"), y[:, 0])[RATE // 2:-RATE // 4]
    noise = 20 * np.log10(np.abs(high).max() / 0.3)
    print(f"200 Hz pulled down by 18 dB in 0.2 s: what is added above 3 kHz is {noise:.0f} dB")
    loud, held = limiter(np.column_stack([1.4 * np.sin(2 * np.pi * 997 * np.arange(RATE) / RATE)] * 2))
    over = np.abs(scipy.signal.resample_poly(loud[:, 0], 8, 1)[RATE:-RATE]).max()
    print(f"a sine 2.9 dB too loud: held back by {held:.2f} dB, true peak {20 * math.log10(over):.2f} dB")
    if worst > 0.5 or noise > -60 or over > 0.98:
        sys.exit("FAIL")
    print("good")


if __name__ == "__main__":
    if sys.argv[1:] == ["--test"]:
        test()
        sys.exit()
    p = argparse.ArgumentParser()
    p.add_argument("song"); p.add_argument("start", type=float); p.add_argument("seconds", type=float); p.add_argument("gains"); p.add_argument("out")
    p.add_argument("--music", default="store-videos/music")
    p.add_argument("--loop", action="store_true")
    p.add_argument("--zero", type=float)
    p.add_argument("--graph", nargs=3, type=float, metavar=("LEFT", "TOP", "WIDTH"))
    p.add_argument("--speed", type=float, default=1.0)
    a = p.parse_args()
    x = play(read(find(a.music, a.song)), a.start, a.seconds, loop=a.loop)
    if a.loop:
        x, _ = whole_pictures(x)
    preamp = 0.0
    if a.gains.endswith(".tsv"):
        gains = from_touches(a.gains, a.zero, a.graph, a.speed)
    else:
        given = json.load(open(a.gains))
        if isinstance(given, dict):
            preamp, given = given.get("preamp", 0.0), given["gains"]
        gains = from_list(given)
    seconds = len(x) / RATE
    if a.loop and np.abs(gains(0) - gains(seconds)).max() > 0.11:
        print("the bands do not end where they began: the loop will be heard")
    lead = RATE if a.loop else 0            # a loop is already running when it begins
    both = np.concatenate([x[-lead:], x]) if lead else x
    y, held = equalize(both, (lambda t: gains(t % seconds)) if a.loop else gains, preamp, lead=lead / RATE)
    y = y[lead:]
    write(a.out, y)
    print(f"{a.out}: {seconds:.4f} s, {seconds * FPS:.2f} pictures, limiter at most {held:.1f} dB" + (f", end to beginning: click {click(y, 0):.2f}" if a.loop else ""))
