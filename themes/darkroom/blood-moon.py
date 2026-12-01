#!/usr/bin/env python3
"""A darkroom wallpaper: the Moon in total eclipse, red on a black sky.

The surface is real: NASA's Lunar Reconnaissance Orbiter colour map (LROC WAC
mosaic, from the Scientific Visualization Studio's "CGI Moon Kit", public
domain), wrapped on a sphere and seen from Earth. The light is an eclipse's:
flat on, as at any full Moon, dimmest toward the middle of Earth's shadow and
brightening to the far limb, and red throughout.

    curl -O https://svs.gsfc.nasa.gov/vis/a000000/a004700/a004720/lroc_color_poles_8k.tif
    magick lroc_color_poles_8k.tif -colorspace Gray -depth 8 gray:moon-8k.gray
    blood-moon.py moon-8k.gray 8192 4096 out.ppm [WIDTH HEIGHT]
    magick out.ppm -quality 95 -sampling-factor 4:4:4 backgrounds/3-blood-moon.jpg

Needs numpy.
"""
import sys

import numpy as np

SIZE = 0.62            # the Moon's diameter, as a share of the picture's height
SHADOW = (-0.62, -0.78)  # which way the middle of Earth's shadow lies (x right, y down)


def main(argv):
    src, mw, mh, out = argv[1], int(argv[2]), int(argv[3]), argv[4]
    W, H = (int(argv[5]), int(argv[6])) if len(argv) > 6 else (5120, 3200)
    albedo = np.fromfile(src, dtype=np.uint8).reshape(mh, mw).astype(np.float32) / 255.0

    R = SIZE * H / 2
    cx, cy = (W - 1) / 2, (H - 1) / 2
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    x, y = (xx - cx) / R, (yy - cy) / R
    rr = x * x + y * y
    r = np.sqrt(rr)
    on = rr < 1.0
    z = np.sqrt(np.clip(1.0 - rr, 0.0, 1.0))

    # The point of the surface under each pixel, and that point in the map
    # (longitude 0, the middle of the near side, is the middle of the map).
    lon = np.arctan2(x, z)
    lat = np.arcsin(np.clip(-y, -1.0, 1.0))
    u = (lon / (2 * np.pi) + 0.5) * mw - 0.5
    v = (0.5 - lat / np.pi) * mh - 0.5
    u0 = np.floor(u).astype(np.int32)
    v0 = np.clip(np.floor(v).astype(np.int32), 0, mh - 2)
    fu, fv = u - u0, np.clip(v - v0, 0.0, 1.0)
    a = (albedo[v0, u0 % mw] * (1 - fu) + albedo[v0, (u0 + 1) % mw] * fu) * (1 - fv) \
        + (albedo[v0 + 1, u0 % mw] * (1 - fu) + albedo[v0 + 1, (u0 + 1) % mw] * fu) * fv

    # The seas are dark and the highlands bright; spread that out a little.
    lo, hi = np.percentile(a[on], (1.0, 99.7))
    a = np.clip((a - lo) / (hi - lo), 0.0, 1.0) ** 1.15

    # Earth's shadow: deepest toward SHADOW, thinning to the opposite limb,
    # where the light has come the short way through the atmosphere.
    sx, sy = np.array(SHADOW) / np.hypot(*SHADOW)
    across = (x * -sx + y * -sy) * 0.5 + 0.5                     # 0 deepest .. 1 brightest
    shade = 0.20 + 0.80 * np.clip(across, 0.0, 1.0) ** 1.7
    limb = 0.80 + 0.20 * np.sqrt(z)                               # a sphere, a little dimmer at its edge
    light = (0.10 + 0.90 * a) * shade * limb * 1.25

    red = np.clip(light, 0.0, 1.0)
    green = np.clip(light, 0.0, 1.0) ** 1.7 * 0.21                # copper where it is brightest, never orange
    blue = np.clip(light, 0.0, 1.0) ** 2.2 * 0.10

    # Outside the disc: the faintest breath of red on the sky around it.
    glow = np.where(on, 0.0, 0.045 * np.exp(-(r - 1.0) * 9.0) + 0.012 * np.exp(-(r - 1.0) * 2.2))
    glow *= 0.55 + 0.45 * np.clip(across, 0.0, 1.0)
    edge = np.clip((1.0 - r) * R + 0.5, 0.0, 1.0)                # one pixel of softness at the limb

    img = np.empty((H, W, 3), dtype=np.float32)
    for i, (chan, tint) in enumerate(((red, 1.0), (green, 0.10), (blue, 0.07))):
        img[..., i] = chan * edge + glow * tint * (1.0 - edge)
    # a grain of noise finer than one step of brightness, so the dark side
    # and the glow fade without banding
    rng = np.random.default_rng(1969)
    img += (rng.random(img.shape, dtype=np.float32) - 0.5) / 255.0
    data = (np.clip(img, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
    with open(out, "wb") as f:
        f.write(b"P6 %d %d 255\n" % (W, H))
        f.write(data.tobytes())


if __name__ == "__main__":
    main(sys.argv)
