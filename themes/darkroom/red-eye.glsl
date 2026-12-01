// A darkroom wallpaper: a single red lens, lit from within, centred on black.
// Drawn rather than photographed, so it can be rendered at any size:
//
//   ffmpeg -f lavfi -i color=c=black:s=5120x3200 -frames:v 1 -update 1 \
//     -vf "libplacebo=format=gbrp:custom_shader_path=red-eye.glsl,format=rgb24" eye.png
//   magick eye.png -quality 95 -sampling-factor 4:4:4 backgrounds/2-red-eye.jpg
//
// Lengths are in half screen heights; the lens is LENS across its glass.

//!HOOK MAIN
//!BIND HOOKED
//!DESC red eye

#define PI 3.14159265359
const float LENS  = 0.44;     // radius of the glass
const float BEZEL = 0.082;    // width of the metal ring round it
const vec3  RED   = vec3(1.00, 0.085, 0.060);
const vec3  HOT   = vec3(1.00, 0.62, 0.16);    // the pupil: the one place that is not red
const vec3  METAL = vec3(0.78, 0.115, 0.095);

float hash(float x) { return fract(sin(x * 127.1) * 43758.5453); }
float sat(float x) { return clamp(x, 0.0, 1.0); }
float gauss(float x, float s) { return exp(-x * x / (2.0 * s * s)); }

vec3 eye(vec2 p, float w) {
    float r = length(p);
    float a = atan(p.y, p.x);
    vec3 col = vec3(0.0);

    // the room: the lens throws a little red on the dark around it
    float outer = LENS + BEZEL;
    col += RED * 0.11 * exp(-max(r - outer, 0.0) * 5.5);
    col += RED * 0.035 * exp(-max(r - outer, 0.0) * 1.4);

    // the bezel: turned metal, two soft highlights where the room's light
    // catches it, and a fine grain running round it from the lathe
    if (r < outer + w && r > LENS - w) {
        float t = (r - LENS) / BEZEL;                                  // 0 inner edge .. 1 outer
        float grain = 0.82 + 0.18 * hash(floor(r * 2600.0)) + 0.06 * hash(floor(r * 700.0) + 9.0);
        float light = 0.15
                    + 0.95 * pow(sat(cos(a + 2.25)), 5.0)              // upper left
                    + 0.42 * pow(sat(cos(a - 0.85)), 8.0)              // lower right
                    + 0.14 * pow(sat(cos(2.0 * a + 0.4)), 3.0);
        float bevel = 0.55 + 0.45 * sin(PI * sat(t));                  // rounded across its width
        bevel *= 1.0 - 0.55 * smoothstep(0.78, 1.0, t) - 0.65 * smoothstep(0.16, 0.0, t);
        vec3 ring = METAL * light * grain * bevel;
        ring += METAL * 0.55 * gauss(t - 0.86, 0.035) * (0.35 + light);     // a bright lip at the rim
        ring += RED * 0.20 * smoothstep(0.35, 0.0, t);                      // the glass glowing on its inner wall
        float cover = smoothstep(w, -w, r - outer) * smoothstep(-w, w, r - LENS);
        col = mix(col, ring, cover);
    }

    // the glass
    if (r < LENS + w) {
        float k = r / LENS;                                             // 0 centre .. 1 edge
        // light from within: a wide ember, a brighter iris, a hot heart
        float ember = 0.50 * gauss(k, 0.52);
        float iris = 0.62 * gauss(k, 0.24);
        float heart = 1.00 * gauss(k, 0.085);
        vec3 glass = RED * (ember + iris) + mix(RED, HOT, 0.55) * heart;
        // the elements of the lens, seen edge on: faint rings, closer toward the rim
        float rings = 0.5 + 0.5 * cos(42.0 * pow(k, 1.35) + 0.6);
        glass *= 0.86 + 0.14 * rings * smoothstep(0.10, 0.45, k);
        glass += RED * 0.10 * gauss(k - 0.62, 0.012) + RED * 0.07 * gauss(k - 0.80, 0.008);
        // the dome darkens to its edge, then catches a thin line of light
        glass *= 1.0 - 0.88 * smoothstep(0.55, 1.0, k);
        glass += RED * 0.16 * gauss(k - 0.965, 0.012);
        // the pupil
        glass += HOT * 1.15 * gauss(k, 0.040) + vec3(1.0, 0.93, 0.72) * 0.95 * gauss(k, 0.017);

        // what the dome reflects: the room's light as a soft crescent along
        // the upper left, a thinner one inside it, and a faint answer opposite
        float ul = pow(sat(cos(a + 2.30)), 3.0);
        float lr = pow(sat(cos(a - 0.80)), 5.0);
        glass += vec3(1.0, 0.34, 0.28) * 0.30 * ul * gauss(k - 0.83, 0.035);
        glass += vec3(1.0, 0.40, 0.34) * 0.22 * pow(ul, 2.5) * gauss(k - 0.70, 0.012);
        glass += vec3(1.0, 0.24, 0.20) * 0.10 * lr * gauss(k - 0.88, 0.022);
        // a small hard glint
        vec2 q = p / LENS;
        glass += vec3(1.0, 0.62, 0.52) * 0.70 * gauss(length(q - vec2(-0.37, -0.44)), 0.011);
        glass += vec3(1.0, 0.40, 0.34) * 0.16 * gauss(length(q - vec2(-0.37, -0.44)), 0.035);

        col = mix(col, glass, smoothstep(w, -w, r - LENS));
        // the dark seam where glass meets metal
        col *= 1.0 - 0.75 * gauss(r - LENS, 0.0035);
    }
    return col;
}

vec4 hook() {
    vec2 res = HOOKED_size;
    float w = 1.0 / res.y;                                              // half a pixel, in these units
    // four samples a pixel: the rings and the bezel's grain are finer than one
    vec3 col = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        vec2 o = (vec2(float(i & 1), float(i >> 1)) - 0.5) * 0.5;
        vec2 p = ((HOOKED_pos * res + o) / res - 0.5) * vec2(res.x / res.y, 1.0) * 2.0;
        col += eye(p, 2.0 * w);
    }
    col *= 0.25;
    col = col / (1.0 + 0.10 * max(col.r, max(col.g, col.b)));          // ease the brightest part
    return vec4(clamp(col, 0.0, 1.0), 1.0);
}
