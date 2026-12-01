# hypr-mandala

The desktop's screensaver: HYPRLAND in large letters, "on Ubuntu" small beneath
it, over a wheel whose rings turn against each other, the whole of it shown
as coloured ASCII characters. It is a GPU shader played fullscreen by mpv and
a pure function of time, so it loops exactly (every 30 minutes) while never
looking the same from one minute to the next.

    ./hypr-mandala                     run it; any key ends it
    ./hypr-mandala --picture           the smooth picture instead of text
    ./hypr-mandala --scale 1 --at 300  pin-sharp, starting five minutes in
    ./mandala.py sheet out.png 0 300 600 900   stills, rendered off-screen

## Changing it

`mandala.py` holds the tables: the words, the loop length, the palettes, the
flower, the text settings, and how many turns each ring makes per loop
(negative turns the other way; whole numbers keep the loop exact).
`mandala.glsl.in` is the drawing itself, one block per ring, outermost first;
`ascii.glsl.in` turns the finished picture into characters. The launcher
rebuilds when any of them changes.

## As text

A second pass cuts the screen into character cells (`ASCII_COLS` across) and
puts in each the character whose weight matches the picture there, in the
picture's colour, from a ramp of `ASCII_LEVELS` characters measured from the
font. The great word is set by that pass itself, each giant letter built from
its own small letter with the cells round it cleared, and the small line is
typed straight into the grid. `ASCII = False`, or `--picture`, shows the
smooth picture, where the small line is drawn as lettering instead.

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

Needs mpv (`--vo=gpu-next`), and to rebuild: python3 with numpy, ImageMagick.
Stills need ffmpeg with libplacebo. The lettering is Bungee (SIL Open Font
Licence); the characters are JetBrains Mono, read from the installed Nerd Font.
