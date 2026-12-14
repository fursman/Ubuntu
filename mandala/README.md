# hypr-mandala

The desktop's screensaver: HYPRLAND in large letters, "on Ubuntu" small beneath
it, over a wheel whose rings turn against each other, the whole of it shown
as coloured ASCII characters. It is a GPU shader played fullscreen by mpv and
a pure function of time, so it loops exactly (every 30 minutes) while never
looking the same from one minute to the next.

    ./hypr-mandala                     run it, with a wheel made from one of the pictures; any key ends it
    ./hypr-mandala --image 4           the wheel made from the fourth picture in images/ (or part of its name)
    ./hypr-mandala --classic           the drawn wheel instead
    ./hypr-mandala --picture           the smooth picture instead of text
    ./hypr-mandala --at 300            starting five minutes in
    ./hypr-mandala --fine              the strokes coloured more finely, at several times the cost
    ./hypr-mandala --fps 15            fewer frames a second than the 25 to 30 it chooses
    ./mandala.py sheet out.png 0 300 600 900   stills, rendered off-screen (add --image 4 for a picture's wheel)
    ./mandala.py gallery out.png 300   one still of every picture
    ./rings.py images/*.jpg            what was found in each picture

## Two wheels

There is a drawn wheel and there are wheels made from pictures; the flower,
the words, the palettes and the text pass are the same for both.

The drawn wheel is `mandala.glsl.in`, one block per ring, outermost first.

The others are made from the pictures in `images/`, each a mandala on a dark
ground. A picture is not sliced at fixed radii, which would cut straight
through its petals. `rings.py` looks at it first: it finds the centre and the
rim, measures how many times the design repeats in a turn, unrolls it, and
traces between its rows of motifs the path that stays darkest and crosses the
least change of colour -- the outline of a row of petals, the gap between two
bands, the middle of a plain rim. Those seams are what `image.glsl.in` cuts
along. Each ring turns against its neighbours, lies over the ring outside it
and throws a little shadow on it, so where two rings part the eye sees one
row of petals sliding over another and not a cut. Behind the wheel the same
wheel stands again, vast and dim, to fill a wide screen.

Any screen shape works. Everything is sized to the largest 16:9 frame that
fits the screen, characters included: a 32:9 panel shows the same picture as
a 16:9 one with more of the wheel behind at the sides, and a portrait screen
sees all of it, smaller.

The picture's own hues are then led through the palette: each hue takes a
place on a ring of the palette's five colours, the ring turns as time passes
and with distance from the centre, and the palettes melt one into the next,
so colour travels outward through the wheel and every picture passes through
the whole family. Lightness and shading stay the picture's own.

To add a wheel, put a square picture of a mandala in `images/`; the next
start finds its rings (a couple of seconds). Ten are there now. Seven are
generated images; `08`, `09` and `10` were rendered from shaders and are
plainer.

## Changing it

`mandala.py` holds the tables: the words, the loop length, the palettes, the
flower, the text settings, how many turns each ring makes per loop (negative
turns the other way; whole numbers keep the loop exact), and for the picture
wheels the ring speeds, the shadow, the wheel behind, and how hard the
palette grips (`COLOUR_GRIP`: 0 leaves a picture its own colours).
`overlay.glsl.in` is what lies over either wheel: the flower, the words and
the finish. `ascii.glsl.in` turns it into characters, and `cells.glsl.in` is
what those passes agree on: what each cell shows. The launcher rebuilds when
any of them changes.

## As text

The screen is cut into character cells (`ASCII_COLS` across the largest 16:9
frame that fits, each a whole number of pixels wide) and each gets the
character whose weight matches the picture there, in the picture's colour,
from a ramp of `ASCII_LEVELS` characters measured from the font. The great
word is set in the same grid, each giant letter built from its own small
letter with the cells round it cleared, and the small line is typed straight
into it. `ASCII = False`, or `--picture`, shows the smooth picture, where the
small line is drawn as lettering instead.

## How it is kept cheap

Nearly everything on the screen is the same all over a character, so it is
decided once per character and not once per pixel. The shader is a short chain
of passes, each the size of what it has to decide:

| pass | size | what it does |
|---|---|---|
| CELLW | as wide as one cell | draws nothing; its width tells the others how large a cell is on this panel |
| WHEEL | 2 x 2 points a cell | the wheel, the flower, the light round the word |
| CELLS | one point a cell | which character, and the colour behind it |
| INK | 2 x 2 points a cell | the colour of the strokes |
| text | every pixel | three lookups and a mix |

On a 3440x1440 panel the wheel is worked out at 68,640 points where drawing it
as a picture takes over a million. The four points are the four places in a
cell the character was always chosen from. `ASCII_POINTS` sets how many there
are, but more of them is a different average, and other characters. `--fine`
leaves the characters alone and colours the strokes from 6 x 12 points
instead; the difference takes a magnifying glass, and it costs nearly the
whole picture again (too much for a Raspberry Pi).

- **Nothing is made per screen by hand.** mpv works the grid out from the
  window it is given, and the launcher reads the panel's refresh rate. The one
  thing prepared ahead is the picture at half the panel's height, made in
  under a second the first time a picture meets a new panel and kept in
  `build/`. It is part of the shader, so it goes to the graphics card once.
- **The film is only a clock**: 16 x 16 black pixels, 30 times a second or the
  nearest rate below that goes into the panel's refresh a whole number of
  times (25 on a 75 Hz panel). Each frame is drawn once. At that rate
  about 99 in 100 characters still change by one step of the ramp at a time, as
  they do at 60; below 20 they begin to jump.
- **OpenGL ES on Mesa's drivers** (Intel, the Raspberry Pi). On Intel it takes
  a third less of the chip than Vulkan. On the Pi nothing else works: mpv on
  Vulkan draws in half the screen there, and on desktop OpenGL it leaks a file
  handle with every upload and dies after 100 seconds. With NVIDIA's driver
  mpv chooses for itself.

What is left is mostly the price of filling a screen: mpv draws the text into
a buffer, copies it to the window, and the compositor copies it to the panel.
Ways round that were measured on 2026-12-13 and left. A film of the whole loop
made in advance, a few pixels a character, saves only the WHEEL pass and needs
0.4 to 2 GB and ten minutes of work for each picture on each shape of screen.
The same characters as real text in a terminal took more power than the old
shader.

## Colour, the flower, the words

Two palette sets live in `mandala.py` and `PALETTES` picks one. "synthwave"
(the one in use) is eight moods of one family: hot pink, magenta, violet and
electric blue on indigo, with dark green and touches of light orange coming
round from time to time, chosen by eye. "pigment" is five palettes sampled
from photographs and brightened for a lit screen: a Chenrezig sand mandala, a
Vajradhatu thangka, the north rose of Chartres, a painted Sri Yantra, and the
dome of the Sheikh Lotfollah mosque.

The layout follows the sand mandala: a heart, a lotus, a square palace with
four gates, a field, a second lotus, pennants, rainbow bands and a ring of
fire. The field's counter-wound spirals are the dome's.

Over all of it lies a pale blue flower: rings of petals born at the centre
that open outward for ever (`FLOWER_*`; strength 0 hides it). The words are
drawn last and hold still; `TEXT_WIDTH` and `SUB_WIDTH` set their sizes.

## As the desktop's screensaver

`setup.sh` copies this directory to `~/.local/share/hypr-mandala`, builds the
shader there, and `screensaver` runs it whenever mpv is installed. The words
are each machine's own: `~/.config/screensaver/words`, the great word on one
line and the small line on the next (capitals; seeded as HYPRLAND / ON
UBUNTU). Changing them rebuilds the lettering, which takes about a minute,
the next time the screensaver starts.

Needs mpv (`--vo=gpu-next`, with its lavfi input for the clock), and to
rebuild: python3 with numpy, ImageMagick, ffmpeg.
Stills need an ffmpeg with libplacebo. The lettering is Bungee (SIL Open Font
Licence); the characters are JetBrains Mono, read from the installed Nerd Font.
