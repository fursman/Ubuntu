#!/usr/bin/env python3
"""hypr-mandala: the desktop's screensaver, a mandala written as one GPU shader for mpv.

    mandala.py build                     write build/mandala.glsl
    mandala.py still <seconds> <out.png> [WxH]
                                         render one moment off-screen (ffmpeg + libplacebo);
                                         still-smooth does the same without the text pass
    mandala.py sheet <out.png> <seconds>...
                                         several moments side by side

Everything that shapes the piece is in the tables below: the words, how long
the loop is, the palettes it passes through, and how many times each ring
turns per loop (negative turns the other way). Turns are whole numbers, which
is what makes the loop close exactly. The drawing itself is mandala.glsl.in.

Needs ImageMagick and numpy to build, ffmpeg (with libplacebo) for stills.
"""
import os
import string
import subprocess
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))

# ------------------------------------------------------------------ words ----
# The great word, and the small line under it. A machine names itself in
# ~/.config/screensaver/words: two lines, the word and then the small line
# (setup.sh seeds it). Capitals only: that is all the lettering face has.
WORDS = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"),
                     "screensaver", "words")


def _words(default=("HYPRLAND", "ON UBUNTU")):
    try:
        with open(WORDS, encoding="utf-8") as f:
            got = [l.strip().upper() for l in f if l.strip() and not l.lstrip().startswith("#")]
    except OSError:
        return default
    ok = len(got) >= 2 and all(l.isascii() and l.isprintable() for l in got[:2])
    return (got[0], got[1]) if ok else default


LINES = _words()
FONT = os.path.join(HERE, "fonts", "Bungee.ttf")
TEXT_WIDTH = 1.80                         # how wide the great word is (radius 1 = half the screen height)
SUB_WIDTH = 0.80                          # and the small line, when it is drawn as lettering
TEXT_HALF_W, TEXT_HALF_H = 0.96, 0.48     # the box the lettering and its glow live in

# ------------------------------------------------------------------- time ----
PERIOD = 1800            # seconds for the whole piece to come round
ZOOM = 0.98              # 1.0 puts radius 1 on the top and bottom edge; the flames reach about 1.04
FEVER_CYCLES = 3         # swings from calm to wild and back, per loop

# ---------------------------------------------------------------- colours ----
# Each palette: ground, red, gold, green, blue, white, accent -- the roles the
# drawing asks for (gold is every outline; red, green and blue fill most of the
# petals and walls). The piece holds each palette for a while and melts into
# the next, so a set of five is five moods of one family.
PALETTE_SETS = {
    # Synthwave: hot pink, magenta, violet and electric blue on deep indigo,
    # with dark green and light orange coming round from time to time. Chosen
    # by eye for that look, not sampled from anything.
    "synthwave": {
        "neon":        ("0a0318", "ff2e97", "ff9bd9", "8b3dff", "3d5bff", "f6eaff", "45c8ff"),
        # touches of light orange: the accent (flame tips, beads, the field's jewels)
        "sunset":      ("120428", "ff4f8b", "ffc4dd", "7a2bd6", "3a4fd9", "fff0e6", "ffa35c"),
        # dark green comes in under the pink
        "jungle":      ("04140f", "ff3fa4", "ff9bd9", "0f6b4f", "2b6bff", "eafff5", "2fd6a8"),
        "orchid":      ("0d0221", "c43bd8", "f0a8ff", "5b2bbf", "4f7dff", "f3ecff", "ff4fb0"),
        # blue leads, over a deep sea green
        "lagoon":      ("031018", "e83fb0", "a9c8ff", "0c5a52", "2f7dff", "e8f6ff", "38d0ff"),
        "peach":       ("160520", "ff6fae", "ffd3e6", "9a3fe0", "4a78ff", "fff3ea", "ffb47a"),
        "ultraviolet": ("070213", "ff3cac", "b892ff", "7a34e0", "2b86ff", "e9e4ff", "9d6bff"),
        "miami":       ("100526", "ff5fa8", "ffc2f0", "a04dff", "3aa0ff", "fdf0ff", "6fd6ff"),
    },
    # Pigment: sampled from photographs of the works named, then pushed a
    # little for a lit screen.
    "pigment": {
        # Chenrezig sand mandala: the five sands on a dark table
        "sand":    ("0c120e", "cf4229", "e8ae38", "2f9e63", "2c5fbb", "f3eee5", "45b8b2"),
        # Vajradhatu thangka: vermilion and gold inside a ring of night
        "thangka": ("131222", "d9572a", "e2a750", "3e8f66", "2b3f93", "f1e3c6", "f58a3c"),
        # Chartres, north rose: cobalt and ruby glass against the dark
        "glass":   ("05050b", "b9232d", "cda74c", "2c8460", "2c4fbd", "dce9f7", "7c48c0"),
        # Sri Yantra painting: crimson, turquoise and yellow on indigo
        "yantra":  ("1a1531", "b81d25", "dfca42", "3fa66d", "3f4cac", "e6eef9", "3db6dc"),
        # Sheikh Lotfollah dome: gold arabesque, lapis and turquoise tile
        "dome":    ("140e08", "ad562a", "deb654", "2ea492", "1f3f96", "f0e4c3", "f0d27a"),
    },
}
PALETTES = PALETTE_SETS["synthwave"]
PALETTE_CYCLES = 2           # times round the whole set per loop (a whole number, so the loop still closes)
PALETTE_HOLD = 0.60          # the share of its turn a palette is held pure before it melts into the next

# ----------------------------------------------------------------- flower ----
# A ghost of a flower over the whole picture: rings of petals that are born at
# the centre and open outward for ever, each ring larger than the one inside.
FLOWER_COLOUR = "86c8ff"     # pale electric blue
FLOWER_STRENGTH = 0.55       # 0 hides it; about 1 is as bright as the wheel's own lines
FLOWER_N = 8                 # petals in a ring
FLOWER_GROWTH = 1.9          # each ring is this many times larger than the one inside
FLOWER_BLOOM = 150           # rings born per loop; must be even for the loop to close
FLOWER_TURNS = -3            # and it drifts round, this many turns per loop

# ------------------------------------------------------------------ ascii ----
# The finished picture can be shown as text: a second pass cuts the screen
# into character cells and puts in each the character whose weight matches the
# picture there, in the picture's colour. The small line of words is then
# typed straight into the grid instead of being drawn.
ASCII = True
ASCII_COLS = 213             # characters across the screen (a cell is twice as tall as wide)
# The characters: a heavy monospace face, since more ink means more light.
# The desktop's own Nerd Font when it is there, else whatever bold monospace
# fontconfig offers.
ASCII_FONT = os.path.expanduser("~/.local/share/fonts/JetBrainsMonoNerdFont-ExtraBold.ttf")
if not os.path.exists(ASCII_FONT):
    ASCII_FONT = subprocess.run(["fc-match", "-f", "%{file}", "monospace:bold"],
                                capture_output=True, text=True).stdout.strip()
ASCII_LEVELS = 20            # how many characters the ramp from dark to bright uses
ASCII_DETAIL = 0.5           # 0: one colour per character; 1: the picture's own pixels show through the strokes
ASCII_GAIN = 1.4             # how hard the picture drives the ramp; higher is denser and brighter
ASCII_BACKGROUND = 0.12      # how much of the picture glows behind the characters
SUB_TYPED = "   ".join(" ".join(w) for w in LINES[1].split())     # the small line as it is typed: O N   U B U N T U

# ------------------------------------------------------------------ rings ----
# name: (fold, turns per loop). Neighbours turn against each other.
RINGS = {
    "OUTER":   (12, -6),     # the great lotus beyond the wheel
    "RAYS":    (48, 1),      # two fans of rays, one each way: their beat sweeps round
    "FIRE":    (36, 18),
    "PENNANT": (64, -30),    # fold must divide by 4 (four colours)
    "LOTUS2":  (24, 24),
    "FIELD":   (18, 24),     # spiral arms each way; turns = how fast cells stream
    "PALACE":  (4, -14),
    "LOTUS1":  (8, 32),
    "BEAD":    (42, -48),    # fold must divide by 3
    "BURST":   (36, 1),      # the quiet rays behind the words
}
FIELD_PITCH = 9.0            # how tightly the field's spirals wind
BAND_TURNS = 300             # the rainbow bands step outward this many times per loop
TIDE_TURNS = 90              # the slow wave of light and dark, likewise

# -------------------------------------------------------------- lettering ----
TEX_W, TEX_H = 1024, 512
_HI = 2                      # the mask is drawn this many times larger, then reduced
_REACH = 22                  # how far (in mask pixels) the distance field sees


def _label(text, width):
    """One line of text as a float mask exactly `width` pixels wide."""
    raw = subprocess.run(
        ["magick", "-background", "black", "-fill", "white", "-font", FONT, "-density", "72",
         "-pointsize", "300", "label:" + text, "-trim", "+repage",
         "-resize", f"{width}x", "-depth", "8", "pgm:-"],
        capture_output=True, check=True).stdout
    parts = raw.split(None, 4)
    w, h = int(parts[1]), int(parts[2])
    return np.frombuffer(parts[4][-w * h:], dtype=np.uint8).reshape(h, w) > 127


def lettering():
    """The words as a signed distance field, TEX_H x TEX_W, 0.5 on the outline,
    and the top and bottom of each line as fractions of the box's height. It
    takes a minute to work out, so it is kept until the words, the font or
    the box change."""
    import hashlib
    key = repr((LINES, TEXT_WIDTH, SUB_WIDTH, TEXT_HALF_W, TEXT_HALF_H, TEX_W, TEX_H, _HI, _REACH, os.path.getsize(FONT)))
    cache = os.path.join(HERE, "build", "letters-%s.npz" % hashlib.sha1(key.encode()).hexdigest()[:12])
    if os.path.exists(cache):
        z = np.load(cache)
        return z["field"], z["rows"]
    field, rows = _lettering()
    os.makedirs(os.path.dirname(cache), exist_ok=True)
    np.savez(cache, field=field, rows=rows)
    return field, rows


def _lettering():
    W, H = TEX_W * _HI, TEX_H * _HI
    mask = np.zeros((H, W), dtype=bool)
    full = int(W * TEXT_WIDTH / (2 * TEXT_HALF_W))
    top, sub = _label(LINES[0], full), _label(LINES[1], int(W * SUB_WIDTH / (2 * TEXT_HALF_W)))
    gap = int(top.shape[0] * 0.36)
    y = (H - (top.shape[0] + gap + sub.shape[0])) // 2
    rows = []
    for bm in (top, sub):
        h, w = bm.shape
        x = (W - w) // 2
        mask[y:y + h, x:x + w] |= bm
        rows.append((y / H, (y + h) / H))
        if bm is sub:                                    # a bar either side of the small line
            by, bh = y + h // 2 - h // 9, max(2, h // 4)
            edge = (W - full) // 2
            mask[by:by + bh, edge:x - int(h * 0.9)] = True
            mask[by:by + bh, x + w + int(h * 0.9):W - edge] = True
        y += h + gap

    pad = np.pad(mask, _REACH)
    inside = np.full(pad.shape, np.inf, dtype=np.float32)     # distance to the nearest ink
    outside = np.full(pad.shape, np.inf, dtype=np.float32)    # distance to the nearest paper
    for dy in range(-_REACH, _REACH + 1):
        for dx in range(-_REACH, _REACH + 1):
            dist = (dx * dx + dy * dy) ** 0.5
            if dist > _REACH:
                continue
            shifted = np.roll(pad, (dy, dx), axis=(0, 1))
            np.minimum(inside, np.where(shifted, dist, np.inf), out=inside)
            np.minimum(outside, np.where(~shifted, dist, np.inf), out=outside)
    signed = np.where(pad, np.minimum(outside, _REACH) - 0.5, -(np.minimum(inside, _REACH) - 0.5))
    signed = signed[_REACH:-_REACH, _REACH:-_REACH]
    signed = signed.reshape(TEX_H, _HI, TEX_W, _HI).mean(axis=(1, 3))
    return np.clip(0.5 + signed / (2 * _REACH), 0.0, 1.0), np.array(rows, dtype=np.float32)


# ----------------------------------------------------------------- glyphs ----
GLYPH_W, GLYPH_H = 20, 40                   # one character in the sheet
_FIRST, _LAST = 32, 126                     # printable ASCII


def glyph_sheet():
    """Every printable ASCII character side by side, GLYPH_H x (95 * GLYPH_W),
    and the ramp: sheet positions from the emptiest character to the fullest."""
    import hashlib
    key = repr((ASCII_FONT, os.path.getsize(ASCII_FONT), GLYPH_W, GLYPH_H, ASCII_LEVELS))
    cache = os.path.join(HERE, "build", "glyphs-%s.npz" % hashlib.sha1(key.encode()).hexdigest()[:12])
    if os.path.exists(cache):
        z = np.load(cache)
        return z["sheet"], [int(i) for i in z["ramp"]]
    n = _LAST - _FIRST + 1
    sheet = np.zeros((GLYPH_H, n * GLYPH_W), dtype=np.uint8)
    escape = {"%": "%%", "\\": "\\\\", "@": "\\@"}          # what label: would otherwise interpret
    for i in range(1, n):                                       # 0 is the space
        ch = chr(_FIRST + i)
        raw = subprocess.run(
            ["magick", "-background", "black", "-fill", "white", "-font", ASCII_FONT,
             "-density", "72", "-pointsize", str(GLYPH_W * 1.5), "label:" + escape.get(ch, ch),
             "-gravity", "center", "-extent", f"{GLYPH_W}x{GLYPH_H}", "-depth", "8", "pgm:-"],
            capture_output=True, check=True).stdout
        sheet[:, i * GLYPH_W:(i + 1) * GLYPH_W] = np.frombuffer(
            raw[-GLYPH_W * GLYPH_H:], dtype=np.uint8).reshape(GLYPH_H, GLYPH_W)
    weight = sheet.reshape(GLYPH_H, n, GLYPH_W).mean(axis=(0, 2)) / 255.0
    order = np.argsort(weight, kind="stable")
    # ASCII_LEVELS characters whose weights are spread as evenly as the font allows
    targets = np.linspace(0.0, weight.max(), ASCII_LEVELS)
    ramp = []
    for tgt in targets:
        best = min((i for i in order if int(i) not in ramp), key=lambda i: abs(weight[i] - tgt))
        ramp.append(int(best))
    ramp.sort(key=lambda i: weight[i])
    os.makedirs(os.path.dirname(cache), exist_ok=True)
    np.savez(cache, sheet=sheet, ramp=np.array(ramp))
    return sheet, ramp


def word_cuts():
    """Where one letter of the great word ends and the next begins, as
    fractions of the lettering box's width: the gaps between letters, found
    in the drawn word. One span for the whole word if they cannot be found."""
    W = TEX_W * _HI
    full = int(W * TEXT_WIDTH / (2 * TEXT_HALF_W))
    top = _label(LINES[0], full)
    x0 = (W - top.shape[1]) // 2
    ink = np.concatenate(([False], top.any(axis=0), [False]))
    starts = np.flatnonzero(ink[1:] & ~ink[:-1])
    ends = np.flatnonzero(~ink[1:] & ink[:-1])
    if len(starts) != len(LINES[0]) or " " in LINES[0]:
        return [x0 / W, (x0 + top.shape[1]) / W], "@"
    cuts = [starts[0]] + [(ends[i] + starts[i + 1]) / 2 for i in range(len(starts) - 1)] + [ends[-1]]
    return [(x0 + c) / W for c in cuts], LINES[0]


def ascii_pass(rows):
    sheet, ramp = glyph_sheet()
    cuts, letters = word_cuts()
    typed = [ord(c) - _FIRST for c in SUB_TYPED]
    values = {
        "SHEET_W": sheet.shape[1], "SHEET_H": sheet.shape[0], "SHEET_HEX": sheet.tobytes().hex(),
        "NGLYPH": _LAST - _FIRST + 1,
        "NRAMP": len(ramp), "RAMP": ", ".join(map(str, ramp)),
        "NTYPED": len(typed), "TYPED": ", ".join(map(str, typed)),
        "COLS": "%.1f" % ASCII_COLS, "GAIN": "%.3f" % ASCII_GAIN, "DETAIL": "%.3f" % ASCII_DETAIL, "BACKGROUND": "%.3f" % ASCII_BACKGROUND,
        # where the great word ends, as a fraction of the screen's height
        "WORD_FOOT": "%.5f" % (0.5 + (float(rows[0][1]) - 0.5) * TEXT_HALF_H * ZOOM),
        # the great word, for the pass to set in its own letters
        "NWORD": len(letters), "WORD": ", ".join(str(ord(c) - _FIRST) for c in letters),
        "NCUTS": len(cuts), "CUTS": ", ".join("%.5f" % c for c in cuts),
        "ZOOM": "%.3f" % ZOOM, "TEXT_HALF_W": "%.4f" % TEXT_HALF_W, "TEXT_HALF_H": "%.4f" % TEXT_HALF_H,
        "SDF_SPAN": "%.6f" % (2 * _REACH * (2 * TEXT_HALF_W) / (TEX_W * _HI)),
        "ROW_TOP": "vec2(%.5f, %.5f)" % tuple(rows[0]),
    }
    src = open(os.path.join(HERE, "ascii.glsl.in"), encoding="utf-8").read()
    return string.Template(src).substitute(values), "".join(chr(_FIRST + i) for i in ramp)


# ------------------------------------------------------------------ build ----
def _vec3(hexcol):
    return "vec3(%.4f, %.4f, %.4f)" % tuple(int(hexcol[i:i + 2], 16) / 255 for i in (0, 2, 4))


def shader(pts_default=0.0, ascii_mode=False):
    """The picture. With ascii_mode the text pass is appended and the small
    line is left for it to type."""
    field, rows = lettering()
    tex_hex = (field * 255 + 0.5).astype(np.uint8).tobytes().hex()
    pal_rows = []
    for name, cols in PALETTES.items():
        assert len(cols) == 7, name
        pal_rows.append("    " + ", ".join(_vec3(c) for c in cols))
    values = {
        "PTS_DEFAULT": "%.3f" % pts_default,
        "TEX_W": TEX_W, "TEX_H": TEX_H, "TEX_HEX": tex_hex,
        "PERIOD": "%.1f" % PERIOD, "ZOOM": "%.3f" % ZOOM,
        "NPAL": len(PALETTES), "NPAL7": len(PALETTES) * 7,
        "PALETTES": ",\n".join(pal_rows),
        "FEVER_CYCLES": FEVER_CYCLES, "BAND_TURNS": BAND_TURNS, "TIDE_TURNS": TIDE_TURNS,
        "FIELD_PITCH": "%.2f" % FIELD_PITCH,
        "TEXT_HALF_W": "%.4f" % TEXT_HALF_W, "TEXT_HALF_H": "%.4f" % TEXT_HALF_H,
        # one whole texture-width of distance field spans this much of the screen
        "SDF_SPAN": "%.6f" % (2 * _REACH * (2 * TEXT_HALF_W) / (TEX_W * _HI)),
        # where the three lines sit in the box, top and bottom, 0..1
        "ROW_TOP": "vec2(%.5f, %.5f)" % tuple(rows[0]), "ROW_SUB": "vec2(%.5f, %.5f)" % tuple(rows[1]),
        "TEXTMODE_DEFAULT": "1.0" if ascii_mode else "0.0",
        "PALETTE_HOLD": "%.3f" % PALETTE_HOLD, "PALETTE_CYCLES": int(PALETTE_CYCLES),
        "FLOWER_COLOUR": _vec3(FLOWER_COLOUR), "FLOWER_STRENGTH": "%.3f" % FLOWER_STRENGTH,
        "FLOWER_N": FLOWER_N, "FLOWER_GROWTH": "%.4f" % FLOWER_GROWTH,
        "FLOWER_BLOOM": FLOWER_BLOOM, "FLOWER_TURNS": FLOWER_TURNS,
    }
    assert FLOWER_BLOOM % 2 == 0, "FLOWER_BLOOM must be even or the loop will not close"
    assert RINGS["PENNANT"][0] % 4 == 0 and RINGS["BEAD"][0] % 3 == 0
    for name, (fold, turns) in RINGS.items():
        values[name + "_N"] = fold
        values[name + "_TURNS"] = turns
    src = open(os.path.join(HERE, "mandala.glsl.in"), encoding="utf-8").read()
    out = string.Template(src).substitute(values)
    if ascii_mode:
        text, _ = ascii_pass(rows)
        out += "\n" + text
    return out


def build(path=None, pts_default=0.0, ascii_mode=None):
    """Write the shader. With no path, both forms are written to build/:
    mandala.glsl (the picture) and mandala-ascii.glsl (the picture as text)."""
    if path is None:
        os.makedirs(os.path.join(HERE, "build"), exist_ok=True)
        for name, mode in (("mandala.glsl", False), ("mandala-ascii.glsl", True)):
            with open(os.path.join(HERE, "build", name), "w", encoding="utf-8") as f:
                f.write(shader(pts_default, mode))
        return os.path.join(HERE, "build")
    with open(path, "w", encoding="utf-8") as f:
        f.write(shader(pts_default, ASCII if ascii_mode is None else ascii_mode))
    return path


def still(seconds, out, size=None, ascii_mode=None):
    """Render one moment without a window. ffmpeg has no clock to give the
    shader, so the moment is written in as the parameter's default. As text
    the picture is drawn small and the characters at the full size asked for."""
    ascii_mode = ASCII if ascii_mode is None else ascii_mode
    size = size or ("2560x1600" if ascii_mode else "1280x800")
    w, h = (int(v) for v in size.split("x"))
    src = f"{w // 2 // 2 * 2}x{h // 2 // 2 * 2}" if ascii_mode else size
    with tempfile.TemporaryDirectory() as tmp:
        glsl = build(os.path.join(tmp, "m.glsl"), pts_default=float(seconds), ascii_mode=ascii_mode)
        subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
             "-i", f"color=c=black:s={src}:r=30", "-vf",
             f"libplacebo=w={w}:h={h}:format=gbrp:custom_shader_path={glsl},format=rgb24", "-frames:v", "1",
             "-update", "1", out], check=True)


def main(argv):
    if len(argv) >= 2 and argv[1] == "build":
        print(build())
    elif len(argv) >= 4 and argv[1] in ("still", "still-smooth"):
        still(float(argv[2]), argv[3], *(argv[4:5]), ascii_mode=None if argv[1] == "still" else False)
    elif len(argv) >= 4 and argv[1] == "sheet":
        with tempfile.TemporaryDirectory() as tmp:
            shots = []
            for i, s in enumerate(argv[3:]):
                shots.append(os.path.join(tmp, f"{i}.png"))
                still(float(s), shots[-1], "1920x1200" if ASCII else "960x600")
            subprocess.run(["magick", "montage", *shots, "-tile", "2x", "-geometry", "+4+4",
                            "-background", "black", argv[2]], check=True)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
