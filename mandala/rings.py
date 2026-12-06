#!/usr/bin/env python3
"""rings.py: find where a mandala picture comes apart into rings.

    rings.py <picture>...            print what was found
    rings.py --draw <out.png> <picture>
                                     the picture unrolled, with the seams drawn on it

A picture of a mandala is rows of motifs round a centre. To turn the rows
against each other the wheel has to be cut between them, and a cut at a fixed
radius goes straight through petals. So the cuts are found in the picture:
it is unrolled (angle across, radius down), its repeat is measured, and
between the rows a path is traced that stays in the dark and crosses as
little change of colour as it can -- the outline of a row of petals, the gap
between two bands, the middle of a plain rim. Each path is then written as a
short Fourier series in the picture's own repeat, which is all the shader
needs to cut along it.

Needs ImageMagick and numpy.
"""
import os
import subprocess
import sys

import numpy as np

SIZE = 1024              # the picture is read at this size, whatever it is on disk
NR = 400                 # rows in the unrolled picture: radius 0 to the edge of the square
HARMONICS = 4            # terms in a seam's series
MAX_SEAMS = 4
REACH = 0.055            # how far a seam may wander either side of where it started (1 = half the picture)
APART = 0.035            # the least clear space between one seam's wanderings and the next
THICK = 0.09             # and the least between their middles: a ring thinner than this is not worth turning
DARK = 0.5               # what a seam pays for brightness, against what it pays for change of colour
STEEP = 0.012            # and for each row it climbs or falls in one step


def load(path):
    raw = subprocess.run(["magick", path, "-resize", f"{SIZE}x{SIZE}!", "-depth", "8", "rgb:-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(SIZE, SIZE, 3).astype(np.float32) / 255


def unroll(img, cx, cy, nr=NR, na=1440, radius=SIZE / 2):
    """The picture in polar form: row i is radius (i + 0.5) / nr, column j is
    angle j / na of a turn."""
    r = (np.arange(nr) + 0.5) / nr * radius
    a = np.arange(na) / na * 2 * np.pi
    x = cx + r[:, None] * np.cos(a)[None]
    y = cy + r[:, None] * np.sin(a)[None]
    x0 = np.clip(np.floor(x).astype(int), 0, img.shape[1] - 2)
    y0 = np.clip(np.floor(y).astype(int), 0, img.shape[0] - 2)
    fx = np.clip(x - x0, 0, 1)[..., None]
    fy = np.clip(y - y0, 0, 1)[..., None]
    return (img[y0, x0] * (1 - fx) * (1 - fy) + img[y0, x0 + 1] * fx * (1 - fy)
            + img[y0 + 1, x0] * (1 - fx) * fy + img[y0 + 1, x0 + 1] * fx * fy)


def centre(img):
    """Where the wheel's centre is: the point about which its circles are
    sharpest when everything at one radius is averaged together."""
    small = img[::2, ::2].mean(2)
    half = small.shape[0] / 2
    r = (np.arange(120) + 0.5) / 120 * (half - 8)
    a = np.arange(96) / 96 * 2 * np.pi
    dx, dy = r[:, None] * np.cos(a)[None], r[:, None] * np.sin(a)[None]

    def sharp(cx, cy):
        x = np.clip(np.rint(cx + dx).astype(int), 0, small.shape[1] - 1)
        y = np.clip(np.rint(cy + dy).astype(int), 0, small.shape[0] - 1)
        return float((np.diff(small[y, x].mean(1)) ** 2).sum())
    cx = cy = half - 0.5
    for step, span in ((4, 5), (1, 4), (0.25, 4)):
        _, cx, cy = max((sharp(cx + i * step, cy + j * step), cx + i * step, cy + j * step)
                        for i in range(-span, span + 1) for j in range(-span, span + 1))
    return cx * 2 + 0.5, cy * 2 + 0.5


def fold(lum, lo, hi):
    """How many times the picture repeats in a turn: the largest count whose
    multiples hold nearly all of what varies with angle. 0 if nothing does."""
    spec = np.abs(np.fft.rfft(lum[lo:hi] - lum[lo:hi].mean(1, keepdims=True), axis=1)) ** 2
    power = spec.sum(0)
    total = power[3:].sum()
    if total <= 0:
        return 0
    share = {n: power[n::n].sum() / total for n in range(3, 49)}
    best = max(share.values())
    if best < 0.5:
        return 0
    return max(n for n, s in share.items() if s >= 0.7 * best)


def extent(lum):
    """Where the dark middle ends and where the wheel itself ends, as radii.
    A glow or flames beyond the rim are not counted."""
    mean = np.convolve(lum.mean(1), np.ones(5) / 5, mode="same")
    body = np.median(mean[mean > 0.5 * mean.max()])
    lit = np.flatnonzero(mean > 0.4 * body)
    return (lit[0] + 0.5) / len(mean), (lit[-1] + 0.5) / len(mean)


def _trace(tile, mids, reach, first, last):
    """For each row in `mids`, the cheapest path across `tile` (rows x columns
    x 3) that stays within `reach` rows of it and between rows first..last:
    one row for every column. All the paths are worked out together."""
    rows, cols = tile.shape[:2]
    lum = DARK * tile.mean(2).astype(np.float64)
    lum[:first] = lum[last + 1:] = np.inf
    steps = (-2, -1, 0, 1, 2)
    # what it costs to arrive at (row, column) from (row + d, column - 1)
    change = np.full((len(steps), rows, cols), np.inf)
    for k, d in enumerate(steps):
        lo, hi = max(0, -d), min(rows, rows - d)
        change[k, lo:hi, 1:] = np.abs(tile[lo:hi, 1:] - tile[lo + d:hi + d, :-1]).sum(2) + STEEP * abs(d)
    span = np.arange(-reach, reach + 1)
    at = np.clip(np.asarray(mids)[:, None] + span[None], 0, rows - 1)        # paths x window
    n = len(span)
    cost = lum[at, 0]
    back = np.zeros((cols, len(mids), n), dtype=np.int8)
    for j in range(1, cols):
        best = np.full(cost.shape, np.inf)
        for k, d in enumerate(steps):
            lo, hi = max(0, -d), min(n, n - d)
            c = cost[:, lo + d:hi + d] + change[k, at[:, lo:hi], j]
            better = c < best[:, lo:hi]
            best[:, lo:hi][better] = c[better]
            back[j, :, lo:hi][better] = d
        cost = best + lum[at, j]
    paths = np.zeros((len(mids), cols), dtype=np.int64)
    i = np.argmin(cost, axis=1)
    every = np.arange(len(mids))
    for j in range(cols - 1, -1, -1):
        paths[:, j] = at[every, i]
        i = i + back[j, every, i]
    return paths


def _series(path, nr):
    """One period of a traced path as (middle, a[1..], b[1..]) in radius units."""
    r = (path + 0.5) / nr
    spec = np.fft.rfft(r) / len(r)
    a = [2 * spec[k].real if k < len(spec) else 0.0 for k in range(1, HARMONICS + 1)]
    b = [-2 * spec[k].imag if k < len(spec) else 0.0 for k in range(1, HARMONICS + 1)]
    return float(spec[0].real), a, b


def seam_radius(seam, n, angle):
    """The seam's radius at `angle` (radians; an array is fine)."""
    mid, a, b = seam
    r = np.full(np.shape(angle), mid, dtype=np.float64)
    for k in range(HARMONICS):
        r += a[k] * np.cos((k + 1) * n * angle) + b[k] * np.sin((k + 1) * n * angle)
    return r


def _price(pol, seam, n):
    """What the seam as the shader will cut it really costs, on the picture
    itself and not the average of its repeats: the change of colour met
    along it, and how bright it is."""
    nr, na = pol.shape[:2]
    ang = np.arange(na) / na * 2 * np.pi
    rows = seam_radius(seam, n, ang) * nr - 0.5
    i0 = np.clip(np.floor(rows).astype(int), 0, nr - 2)
    f = np.clip(rows - i0, 0, 1)[:, None]
    cols = np.arange(na)
    along = pol[i0, cols] * (1 - f) + pol[i0 + 1, cols] * f
    change = np.abs(along - np.roll(along, 1, axis=0)).sum(1).mean()
    return float(change + DARK * along.mean())


def analyse(path):
    """Everything the shader needs to know about one picture."""
    img = load(path)
    cx, cy = centre(img)
    lum = unroll(img, cx, cy).mean(2)
    hole, rim = extent(lum)
    n = fold(lum, int(hole * NR), int(rim * NR))
    # one period wide enough to trace in; a picture with no repeat gets
    # circles, which are the one seam that needs none
    period = max(48, round(1440 / n)) if n else 1440
    pol = unroll(img, cx, cy, na=period * max(n, 1))
    if n:
        one = pol.reshape(NR, n, period, 3).mean(1)
        tile = np.concatenate([one, one, one], axis=1)
    found = []
    first, last = int((hole + 0.07) * NR), int((rim - 0.07) * NR)
    mids = list(range(first, last, 3))
    if n:
        reach = int(REACH * NR)
        traced = _trace(tile, mids, reach, max(0, first - reach // 2), min(NR - 1, last + reach // 2))
        candidates = [_series(t[period:2 * period], NR) for t in traced]
    else:
        candidates = [((m + 0.5) / NR, [0.0] * HARMONICS, [0.0] * HARMONICS) for m in mids]
    for seam in candidates:
        r = seam_radius(seam, max(n, 1), np.arange(720) / 720 * 2 * np.pi)
        found.append((_price(pol, seam, max(n, 1)), float(r.min()), float(r.max()), seam))
    found.sort(key=lambda f: f[0])
    typical = np.median([f[0] for f in found]) if found else 0.0
    seams = []
    for price, lo, hi, seam in found:
        if len(seams) >= MAX_SEAMS or (len(seams) >= 2 and price > 0.8 * typical):
            break
        if all((lo > h + APART or hi < l - APART) and abs(seam[0] - s[0]) >= THICK for _, l, h, s in seams):
            seams.append((price, lo, hi, seam))
    seams.sort(key=lambda f: f[3][0])
    # how light the wheel is at the scale of a character: the middle value of
    # its 8-pixel blocks, between the dark middle and the rim
    blocks = (img @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)).reshape(SIZE // 8, 8, SIZE // 8, 8).mean(axis=(1, 3))
    by, bx = np.mgrid[0:SIZE // 8, 0:SIZE // 8]
    far = np.hypot(bx * 8 + 4 - cx, by * 8 + 4 - cy) / (SIZE / 2)
    light = float(np.median(blocks[(far > hole) & (far < rim)]))
    return {
        "centre": (cx / SIZE, cy / SIZE), "hole": hole, "rim": rim, "fold": n, "light": light,
        "seams": [s for _, _, _, s in seams], "prices": [p for p, _, _, _ in seams],
        "typical": float(typical),
    }


def draw(path, out):
    """The picture unrolled, half a turn of it, with the seams in white."""
    img = load(path)
    info = analyse(path)
    cx, cy = info["centre"][0] * SIZE, info["centre"][1] * SIZE
    pol = unroll(img, cx, cy, na=1440)[:, :720].copy()
    ang = np.arange(720) / 1440 * 2 * np.pi
    for seam in info["seams"]:
        rows = np.clip((seam_radius(seam, max(info["fold"], 1), ang) * NR).astype(int), 0, NR - 1)
        pol[rows, np.arange(720)] = 1.0
    for edge in (info["hole"], info["rim"]):
        pol[min(NR - 1, int(edge * NR)), ::4] = (1.0, 0.2, 0.2)
    subprocess.run(["magick", "-size", f"720x{NR}", "-depth", "8", "rgb:-", out],
                   input=(np.clip(pol, 0, 1) * 255).astype(np.uint8).tobytes(), check=True)


def main(argv):
    if len(argv) == 4 and argv[1] == "--draw":
        draw(argv[3], argv[2])
    elif len(argv) >= 2 and not argv[1].startswith("-"):
        for p in argv[1:]:
            info = analyse(p)
            print("%s: centre %.4f %.4f, middle to %.3f, rim %.3f, repeats %d times, light %.2f" % (
                os.path.basename(p), *info["centre"], info["hole"], info["rim"], info["fold"], info["light"]))
            for seam, price in zip(info["seams"], info["prices"]):
                swing = np.ptp(seam_radius(seam, max(info["fold"], 1), np.arange(720) / 720 * 2 * np.pi))
                print("    seam at %.3f, swings %.3f, costs %.3f (typical %.3f)" % (
                    seam[0], swing, price, info["typical"]))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
