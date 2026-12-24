"""Songs in and out: what jumpsound.py and eqsound.py share."""
import math, os, subprocess
import numpy as np
import scipy.signal

RATE = 48000            # what the phone plays at
FPS = 60
FADE = 0.015            # equal power, and over exactly when the bar begins, so the first beat stays whole


def find(music, song):
    """A song by its number, or any sound file by its path."""
    if os.path.exists(str(song)):
        return str(song)
    return next(os.path.join(music, x) for x in sorted(os.listdir(music)) if x.startswith(f"{song}_") and x.endswith(".mp3"))


def read(file):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", file, "-map", "0:a", "-ac", "2", "-ar", str(RATE), "-f", "f32le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32).reshape(-1, 2).astype(np.float64)


def write(file, x):
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(RATE), "-ac", "2", "-i", "-", "-c:a", "pcm_f32le", file],
                   input=x.astype(np.float32).tobytes(), check=True)


def part(song, a, b):
    """Samples a to b, silent where the song has not begun or is over."""
    out = np.zeros((b - a, 2))
    i, j = max(a, 0), min(b, len(song))
    if j > i:
        out[i - a:j - a] = song[i:j]
    return out


def joint(old, new, fade=FADE):
    """The last moment of `old` goes over into `new`, the sound just before the place the music goes to."""
    n = round(fade * RATE)
    k = (np.arange(n) + 0.5)[:, None] / n * math.pi / 2
    old = old.copy()
    old[-n:] = old[-n:] * np.cos(k) + new[-n:] * np.sin(k)
    return old


def play(song, start, seconds, jumps=(), loop=False, fade=FADE):
    """jumps: [[second of the clip, second of the song], ...]. loop: the end goes over into the beginning."""
    n = round(fade * RATE)
    out, at, here = [], 0, round(start * RATE)
    for when, to in [*jumps, (seconds, start if loop else None)]:
        when = round(when * RATE)
        piece = part(song, here, here + when - at)
        if to is not None:
            here_next = round(to * RATE)
            piece = joint(piece, part(song, here_next - n, here_next), fade)
            here = here_next
        out.append(piece)
        at = when
    return np.concatenate(out)


def whole_pictures(x):
    """A loop has to end with a picture. Stretches by less than one part in a thousand, which nobody hears."""
    frames = round(len(x) / RATE * FPS)
    want = frames * RATE // FPS
    if want != len(x):
        if abs(want / len(x) - 1) > 0.001:
            raise SystemExit("too far from a whole number of pictures")
        x = scipy.signal.resample(x, want)      # as if the sound went round for ever, which a loop does
    return x, frames


def click(x, at):
    """How much sharper the sound bends within 2 ms of sample `at` than the sharpest bend in the 200 ms around it. Over 1: listen."""
    n, w = RATE // 500, RATE // 10
    y = np.abs(np.diff(np.roll(x, len(x) // 2 - at, 0), 3, axis=0)).max(1)
    m = len(x) // 2
    near = y[m - n - 3:m + n].max()
    around = max(y[m - w:m - n - 3].max(), y[m + n:m + w].max())
    return near / (around + 1e-9)
