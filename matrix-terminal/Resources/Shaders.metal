// The look: glow (one texel per half cell), scene (text, rain, cursor, zones) and bloom (quarter size).
// Ported from the lab, reference/shaders/. Compiled when the app starts.
// `Cell` and `Uniforms` mirror the structs in Renderer.swift.
#include <metal_stdlib>
using namespace metal;

struct Cell {
    uint glyph, fg, bg, line, was, wasFg;
    float start, duration, heat;
    uint flags;  // 1 strike, 2 overline, 4 colour glyph, 8 selected, 16 robot part with its kind in bits 5 and 6; mode from bit 8
};

struct Uniforms {
    float4 background;
    int4 place;    // origin, cell size, in pixels
    int4 grid;     // columns, rows, rows kept above, line thickness
    int4 count;    // panes and lines of this tab, then of the one being left
    int4 more;     // baseline, zones in use, dimming in percent, agent windows
    float4 time;   // now, rain clock, rain strength, idle
    float4 tune;   // key drops, rain lights text, random glow, pixels per point
    float4 zoom;   // 0 none, 1 forwards, 2 back; progress; centre of the doorway
    float4 view;   // size in pixels, dividing lines' growth 0...1, cursor blink
    float4 door;   // size of the doorway when the zoom starts
    float4 rain;   // density; whether it only began to fall when the app started
    float4 main, pale;  // colours
    float4 title;  // the opening's name: how far it has formed (1 when complete), how far it has gone, turn, flash
};

struct Agent {
    int4 area;     // in cells
    int4 data;     // first cell, columns
    float4 look;   // own rain clock, alert, red, flash
    float4 more;   // how far it has appeared
};

struct Pane {
    int4 area;     // in cells
    int4 data;     // first cell, columns, rows, id
    float4 state;  // scroll offset in pixels, focus, clear progress or -1, error glitch
    float4 trail;  // cursor's tail and head, in pixels of the window's grid
    float4 cursor; // colour, brightness
    float4 shape;  // cursor: 1 block, 2 bar, 3 underline; width in cells; rows scrolled since the start; dim
};

struct Key { float x, y, age, pane; };
struct Zone { float4 area; float fill, border; float2 _; };

// Everything `shade` needs to draw one tab.
struct World {
    constant Uniforms &u;
    const device Cell *cells;
    constant Pane *panes;
    constant int4 *lines;
    int paneCount, lineCount;
    constant Key *keys;
    constant float4 *ripples;  // cell, age or -1
    constant Zone *zones;
    constant uint *rain;
    texture2d<float> mono, color, glow;
    float2 cell;
};

constant uint COLOR_GLYPH = 1u << 31, HAS_BG = 1u << 24;
// The main colour and its palest tone, designed in green. Wherever they are used, `u` is at hand.
#define GREEN u.main.rgb
#define HOT u.pale.rgb
constant int RAIN_GLYPHS = 61, KEYS = 12, RIPPLES = 4;

vertex float4 fullscreen(uint id [[vertex_id]]) {
    return float4(float2((id << 1) & 2, id & 2) * 2 - 1, 0, 1);
}

static float3 rgb(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255) / 255.0; }
static float h1(float n) { return fract(sin(n * 127.1) * 43758.5453); }
static float h2(float2 p) {
    p = fract(p * float2(.1031, .1030));
    p += dot(p, p.yx + 33.33);
    return fract((p.x + p.y) * p.x * 7.13);
}

// Rows a column's rain falls per second: 4 to 60. Each doubling is equally likely, so half the columns stay below 16.
static float speed(float x, float seed) { return 4 * pow(15.0, h1(x * 3.1 + seed)); }

// How likely each drop is to exist, for rain of the given strength.
static float density(float amt, constant Uniforms &u) { return min(1.0, (.18 + .62 * amt) * u.rain.x); }

// After the app starts, a column holds only drops that came in from the top edge, `rows` being what has scrolled by since.
static bool fell(float n, float h, float per, float rows, constant Uniforms &u) { return u.rain.y < .5 || (h * 7 - n) * per <= rows; }

// MARK: Glow

// Some drops carry a charge and glow, each with its own strength and flicker. y is continuous, so the light is smooth.
static float charge(float x, float y, float dens, float t, float rt, float rows, constant Uniforms &u) {
    float h = h1(x + 3), per = 26 + 44 * h1(x * 1.7 + 3), sp = speed(x, 3), z = (rt * sp - y) / per + h * 7, n = floor(z), d = fract(z) * per;
    if (h2(float2(x + 3, n)) >= dens || !fell(n, h, per, rows, u)) return 0;
    float r = h2(float2(x * 1.9 + 11, n + 5));
    if (r < .62) return 0;
    return (r - .45) * 1.8 * (.72 + .28 * sin(t * (1.5 + 4 * h) + r * 40)) * exp(-d / (3.5 + 6 * h)) * smoothstep(0.0, .8, d);
}

// Now and then a single character flares up by itself.
static float flare(float2 c, constant Uniforms &u) {
    float t = u.time.x * .36 + h2(c) * 13;
    return h2(c + floor(t) * 7.7) > 1 - .01 * u.rain.x ? pow(sin(fract(t) * 3.1416), 2) : 0;
}

static int paneAt(float2 c, constant Pane *panes, int count) {
    for (int i = 0; i < count; i++) {
        float4 a = float4(panes[i].area);
        if (all(c >= a.xy) && all(c < a.xy + a.zw)) return i;
    }
    return -1;
}

fragment float4 glow(float4 position [[position]], constant Uniforms &u [[buffer(0)]], constant Pane *panes [[buffer(5)]]) {
    float2 q = float2(position.x - .5, position.y * .5), gc = float2(q.x, floor(q.y));
    int pane = paneAt(gc, panes, u.count.x);
    float off = pane >= 0 ? panes[pane].shape.z : 0, y = q.y + off, cy = gc.y + off, dens = density(min(1.0, max(u.time.z, u.time.w)), u), fh = 0;
    // Light runs up and down its own column, never sideways.
    float halo = charge(gc.x, y, dens, u.time.x, u.time.y, off, u);
    for (int k = -7; k <= 7; k++) {
        float n = cy + k, dy = y - n - .5;
        fh += flare(float2(gc.x, n), u) * exp(-dy * dy * .085);
    }
    return float4(halo * .5, fh * .5, charge(gc.x, cy + .5, dens, u.time.x, u.time.y, off, u), flare(float2(gc.x, cy), u));
}

// MARK: Text

// Tiles are read with smoothing, which changes nothing at rest and keeps scrolling and zooming soft.
constexpr sampler tiles(coord::pixel, filter::linear, address::clamp_to_edge);

static float2 inTile(uint slot, float2 l, float2 cell) {
    return float2(slot & 0xFFF, (slot >> 12) & 0xFFF) * cell + clamp(l, float2(.5), cell - .5);
}

static float mask(uint slot, float2 l, thread const World &w) { return w.mono.sample(tiles, inTile(slot, l, w.cell)).r; }
static uint code(float r, thread const World &w) { return w.rain[min(int(r * RAIN_GLYPHS), RAIN_GLYPHS - 1)]; }
static uint scramble(float2 c, float rate, thread const World &w) { return code(h2(c + floor(w.u.time.x * rate + h2(c) * 9) * 17.3), w); }
static uint rainGlyph(float2 c, float seed, thread const World &w) {
    float rt = w.u.time.y;
    return code(h2(c + seed + floor(rt * (1 + 3 * h2(c)) + h1(c.x + seed) * 9) * 3.7), w);
}

// The cell at window position c, whose content is moved by the pane's scrolling; null outside the pane.
static const device Cell *cellAt(float2 c, constant Pane &p, thread const World &w) {
    int2 at = int2(c) - p.area.xy;
    if (at.x < 0 || at.x >= min(p.area.z, p.data.y) || at.y < -w.u.grid.z || at.y >= p.data.z) return nullptr;
    return w.cells + p.data.x + (at.y + w.u.grid.z) * p.data.y + at.x;
}

// style: 1 single, 2 double, 3 curly, 4 dotted, 5 dashed
static bool underlined(uint style, int2 l, int x, constant Uniforms &u) {
    int w = u.grid.w, ch = u.place.w, cw = u.place.z, top = min(u.more.x + 2 * w, ch - w), y = l.y - top;
    switch (style) {
        case 1: return y >= 0 && y < w;
        case 2: return (y >= 0 && y < w) || (y >= -2 * w && y < -w);
        case 3: {
            float wave = sin((float(l.x) + .5) / float(cw) * 2 * M_PI_F) * float(w) * 1.2;
            return abs(float(l.y) + .5 - float(min(top, ch - 3 * w)) - wave) < float(w) * .8;
        }
        case 4: return y >= 0 && y < w && (x / w) % 2 == 0;
        case 5: return y >= 0 && y < w && (l.x * 3 / cw) != 1;
        default: return false;
    }
}

// Premultiplied colour of the text at l inside cell c. occ: whether the cell holds text at all.
static float4 text(const device Cell *k, float2 c, float2 l, thread float &occ, thread const World &w) {
    if (!k) return 0;
    constant Uniforms &u = w.u;
    float t = w.u.time.x - k->start, a = t / max(k->duration, 1e-4), r = h2(c + k->start), s = 1;
    float3 now = rgb(k->fg), was = rgb(k->wasFg), col = now;
    uint mode = k->flags >> 8, glyph = 0;
    occ = max(occ, k->glyph != 0 ? 1.0 : 0.0);
    if (mode == 0) {                         // typed: the new glyph is up on the very first frame
        glyph = k->glyph;
        col = mix(now, HOT, exp(-a * 3) * k->heat);
        if (!glyph) { glyph = k->was; col = mix(was, HOT, .3); s = k->heat * exp(-a * 7); }
    } else if (a < 0) {                      // waiting for its turn
        if (mode == 3) return 0;
        glyph = k->was;
        col = was;
    } else if (mode != 2) {                  // decode
        if (a < 1) {
            glyph = k->glyph || k->was ? scramble(c + k->start, 26, w) : 0;
            col = mix(HOT, now, a * .8);
            s = k->glyph ? .55 + .45 * a : 1 - a;
        } else { glyph = k->glyph; col = mix(now, HOT, .8 * exp(-(a - 1) * 2.2)); }
    } else {                                 // a rain front passes through
        if (a >= .3 + .6 * r && k->glyph) { glyph = k->glyph; col = mix(now, HOT, .6 * exp(-(a - .3) * 2)); }
        else if (a < 1) {
            glyph = scramble(c, 14, w);
            float q = 1 - a;
            col = mix(GREEN, HOT, smoothstep(.16, .0, a));
            s = a < .1 ? 1 : q * q * .8;
        }
    }
    float4 out = 0;
    if (glyph && s >= .004) {
        if (glyph & COLOR_GLYPH) out = w.color.sample(tiles, inTile(glyph, l, w.cell)) * s;
        else { float m = mask(glyph, l, w) * s; out = float4(col * m, m); }
    }
    int2 li = int2(l);
    int middle = w.u.more.x * 2 / 3;
    if (underlined(k->line >> 24, li, int(c.x) * w.u.place.z + li.x, w.u)) out = float4(rgb(k->line), 1);
    if (((k->flags & 1) && li.y >= middle && li.y < middle + w.u.grid.w) || ((k->flags & 2) && li.y < w.u.grid.w)) out = float4(now, 1);
    return out;
}

// MARK: Rain, keys and light

// One light field over one glyph grid. x: brightness, y: head of a drop.
static float2 drops(float2 c, float seed, float dens, float rt, float rows, constant Uniforms &u) {
    float h = h1(c.x + seed), per = 26 + 44 * h1(c.x * 1.7 + seed), sp = speed(c.x, seed);
    float z = (rt * sp - c.y) / per + h * 7, d = fract(z) * per;
    if (h2(float2(c.x + seed, floor(z))) >= dens || !fell(floor(z), h, per, rows, u)) return 0;
    return float2(exp(-d / (5 + 9 * h)), step(d, 1.0));
}

// The light around the same drops. y is continuous, so it has no steps and fades in at the front.
static float halo(float2 c, float seed, float dens, float rt, float rows, constant Uniforms &u) {
    float h = h1(c.x + seed), per = 26 + 44 * h1(c.x * 1.7 + seed), sp = speed(c.x, seed);
    float z = (rt * sp - c.y + .5) / per + h * 7, d = fract(z) * per;
    if (h2(float2(c.x + seed, floor(z))) >= dens || !fell(floor(z), h, per, rows, u)) return 0;
    return exp(-d / (5 + 9 * h)) * smoothstep(0.0, 1.4, d);
}

// Sparks inside a highlighted zone: about one character in four at a time.
static float spark(float2 c, float time) {
    float t = time * 1.7 + h2(c + 3.3) * 9;
    return h2(c + floor(t) * 5.1) > .74 ? pow(sin(fract(t) * 3.1416), 1.4) : 0;
}

// The app's name, one byte per column, the top row in the lowest bit.
constant uchar TITLE[] = {0x7F, 0x02, 0x0C, 0x02, 0x7F, 0, 0x7E, 0x11, 0x11, 0x11, 0x7E, 0, 0x01, 0x01, 0x7F, 0x01, 0x01, 0,
                          0x7F, 0x09, 0x19, 0x29, 0x46, 0, 0x41, 0x7F, 0x41, 0, 0x63, 0x14, 0x08, 0x14, 0x63};
constant float2 TITLE_SIZE = float2(33, 7);

// The name as solid letters. Their fronts stand on the grid; their sides run back smoothly and turn. `p` is in cells.
// x: light, y: how white, z: how solid the face behind the glyphs is, w: 1 on the letters.
static float4 title(float2 p, constant Uniforms &u) {
    float2 c = floor(p);
    float2 grid = float2(u.grid.xy);
    float wide = floor(grid.x * .84 / TITLE_SIZE.x), tall = min(wide, floor(grid.y * .6 / TITLE_SIZE.y));
    if (wide < 1 || tall < 1) return 0;      // no room for it
    float2 unit = float2(wide, tall), corner = floor((grid - TITLE_SIZE * unit) * .5);
    float formed = u.title.x, gone = u.title.y, late = max(0.0, gone * 1.5 - .5 * h1(c.x * 1.3 + 5));
    float fallen = floor(late * late * grid.y * .8);  // column by column it lets go and falls
    c.y -= fallen;
    p.y -= fallen;
    if (h2(c + 17) < gone * gone) return 0;
    float2 back = float2(u.title.z * 1.3, .75) * unit;  // from the front of a letter to its back
    const int depth = 16;
    for (int k = 0; k <= depth; k++) {       // the first layer met is the one in front
        float deep = float(k) / depth;
        float2 at = p - corner - back * deep, px = floor(at / unit);
        if (any(px < 0) || any(px >= TITLE_SIZE) || !(TITLE[int(px.x)] >> int(px.y) & 1)) continue;
        // The rain that passes leaves it behind.
        float since = formed - (.06 + .36 * h1(c.x * 2.3 + 1) + .5 * c.y / grid.y);
        if (since < 0) return 0;
        float fresh = exp(-since * 9);
        if (k > 0) return float4(.34 - .26 * deep + fresh * .5, fresh * .7, .17 - .14 * deep, 1);
        return float4(1.15, max(max(fresh, u.title.w), .25 + .45 * (1 - at.y / (unit.y * TITLE_SIZE.y))), .27 + .35 * u.title.w, 1);
    }
    return 0;
}

// Each keystroke lands from above, drips on below, and sends a ring through the grid.
static float2 keyLight(float2 c, int pane, thread const World &w) {
    float2 r = 0;
    for (int i = 0; i < KEYS; i++) {
        Key k = w.keys[i];
        if (k.age < 0 || int(k.pane) != pane) continue;
        float2 d = c - float2(k.x, k.y);
        float t = k.age;
        if (abs(d.x) < .5) {
            float q = t * 26 - d.y, f = exp(-t * 2.4);
            if (d.y < 0) r.x = max(r.x, exp(d.y / 5) * exp(-t * 5));
            else if (d.y > 0 && q > 0) r = max(r, float2(exp(-q / 5) * f, step(q, 1.3) * f));
        }
        float ring = abs(length(d * float2(.55, 1)) - t * 20);
        r.x = max(r.x, .5 * (1 - smoothstep(.4, 1.6, ring)) * exp(-t * 5) * step(.35, h2(c)));
    }
    return r * w.u.tune.x;
}

// Rings that run outwards from a click. xy: how far they push the rain aside, in cells; z: their light.
static float3 ripple(float2 screen, thread const World &w) {
    float3 r = 0;
    for (int i = 0; i < RIPPLES; i++) {
        float4 k = w.ripples[i];
        if (k.z < 0) continue;
        float2 d = (screen - k.xy) * float2(w.cell.x / w.cell.y, 1);  // in rows, so the rings are round
        float far = length(d), behind = k.z * 13 - far;
        if (behind < 0) continue;
        float wave = cos(behind * .85) * exp(-behind * .17) * smoothstep(0.0, .8, behind) * exp(-k.z * 3.2);
        r.xy += d / max(far, .5) * float2(4, 2.4) * wave;
        r.z += max(0.0, wave);
    }
    return float3(floor(r.xy * w.u.tune.x + .5), min(1.0, r.z) * w.u.tune.x);
}

static bool holds(const device Cell *k) { return k && k->glyph != 0; }

// One tab at grid position g. live: false for the tab being left, whose cursor is already gone.
static float4 shade(float2 g, bool live, thread const World &w) {
    constant Uniforms &u = w.u;
    float2 cell = w.cell, screen = floor(g / cell);
    float T = u.time.x, RT = u.time.y, idle = u.time.w, drip = u.tune.x, bind = u.tune.y, dpr = u.tune.w;
    int at = paneAt(screen, w.panes, w.paneCount);
    bool inside = at >= 0;
    constant Pane &P = w.panes[max(at, 0)];
    float focus = inside ? P.state.y : 1, rows = inside ? P.shape.z : 0;

    float2 tg = g - float2(0, inside ? P.state.x : 0), gc = floor(tg / cell), l = tg - gc * cell;
    const device Cell *k = inside ? cellAt(gc, P, w) : nullptr;
    float occ = 0, boost = u.zoom.x > 0 ? sin(clamp(u.zoom.y, 0.0, 1.0) * 3.1416) * .5 : 0;
    float4 tx = text(k, gc, l, occ, w);

    if (inside && P.state.z >= 0) {          // clear: the old text lets go and falls, column by column
        float t = P.state.z, late = t - .38 * h2(float2(screen.x, 3)), dy = max(late, 0.0);
        dy = floor(dy * dy * P.area.w * 2.3);
        const device Cell *from = gc.y - dy >= P.area.y ? cellAt(gc - float2(0, dy), P, w) : nullptr;
        if (from && from->was && !(from->was & COLOR_GLYPH)) {
            occ = 1;
            float m = mask(from->was, l, w);
            float3 c = mix(rgb(from->wasFg), HOT, clamp(late * 1.6, 0.0, .55));
            tx += float4(c * m, m) * (1 - smoothstep(.65, 1.0, t));
        }
        boost = max(boost, (1 - t) * .25);
    }
    if (!inside) {                           // lines between panes grow from their middle
        for (int i = 0; i < w.lineCount; i++) {
            float4 r = float4(w.lines[i]);
            if (any(screen < r.xy) || any(screen >= r.xy + r.zw)) continue;
            float2 along = (screen - r.xy + .5) / r.zw, off = abs(l - floor(cell * .5));
            bool tall = r.w > r.z;
            if (abs((tall ? along.y : along.x) - .5) * 2 > u.view.z) continue;
            occ = 1;
            if ((tall ? off.x : off.y) < u.grid.w * .5 + .01) tx = float4(GREEN * .53, 1);
        }
    }
    tx *= 1 - idle * .93;
    tx.rgb *= focus;
    occ *= 1 - idle;

    bool painted = k && (k->bg & HAS_BG);
    float3 c = painted ? mix(rgb(k->bg), u.background.rgb, idle * .93) : u.background.rgb;
    float open = painted ? 0 : 1;            // rain and light stay off cells a program has painted

    float amt = min(1.0, max(u.time.z, idle) + boost), dn = density(amt, u);
    float2 rc = gc + float2(0, rows), kb = inside ? keyLight(rc, P.data.w, w) : 0;
    float3 ring = ripple(screen, w);
    float2 fc = rc - ring.xy, rb = amt > .002 ? drops(fc, 3, dn, RT, rows, u) : 0;  // where the rain here comes from
    if (inside) {                            // the cursor is the head of a standing stream
        float2 d = floor((P.trail.zw - float2(0, P.state.x)) / cell + .5) - gc;
        if (abs(d.x) < .5 && d.y > 0) kb.x = max(kb.x, .5 * drip * P.cursor.w * exp(-d.y / 4) * (.75 + .25 * sin(T * 5 + d.y * 1.6)));
    }
    float gain = (.38 + .62 * amt * amt) * min(1.0, amt * 12), far = amt > .002 ? drops(fc, 71, dn, RT, rows, u).x * .35 : 0;

    // An empty cell: the light shows a rain glyph. A cell with text: the same light falls on the text.
    float beside = inside && (holds(cellAt(gc - float2(1, 0), P, w)) || holds(cellAt(gc + float2(1, 0), P, w))) ? 1 : 0;
    float room = (1 - occ) * (1 - min(1.0, tx.a)) * (1 - .8 * beside * (1 - idle)) * open;
    // The rain shines brighter than in the lab and every stream has a halo. The light it throws on text is unchanged.
    float lit = max(rb.x, far) * gain * 1.45 + kb.x, head = max(rb.y * min(1.0, gain * 1.6), kb.y), pool = 0, across = l.x / cell.x - .5;
    c += GREEN * halo(float2(fc.x, tg.y / cell.y + rows - ring.y), 3, dn, RT, rows, u) * .24 * min(1.0, gain * 1.6) * exp(-across * across * 7) * (1 - .7 * occ) * (1 - idle * .3) * open;

    if (u.tune.z > 0 && amt > .002) {        // random glow: rg a soft halo, ba this cell's own charge and flare
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float2 hl = w.glow.sample(smooth, float2(gc.x + .5, tg.y / cell.y) / float2(u.grid.xy)).rg * 2;
        float fx = l.x / cell.x - .5, s = min(1.0, amt * 6) * u.tune.z;
        float4 own = all(gc >= 0) && all(gc < float2(u.grid.xy)) ? w.glow.read(uint2(uint(gc.x), uint(gc.y) * 2)) : 0;
        pool = min(1.3, hl.y * 1.15 + hl.x * .42) * s;  // lights every letter it touches, rain and text alike
        // Stronger than in the lab, except behind text, which has to stay readable.
        c += GREEN * (hl.x * .42 + hl.y * .46) * exp(-fx * fx * 7) * s * (1 - .7 * occ) * open;
        lit = max(lit, max(pool, max(own.b * 2.3, own.a * 2.1) * s));
        head = max(head, max(smoothstep(.55, .95, own.b), smoothstep(.3, .9, own.a)) * s);
    }
    if (u.title.x > 0) {
        float4 name = title(g / cell, u);
        // Beside the letters the rain steps back a little; on them it keeps falling, and lights them as it goes.
        lit = name.w > 0 ? name.x * (1 + rb.x * .5) : lit * mix(.4, 1.0, u.title.y);
        head = name.w > 0 ? max(name.y, rb.y * .9 * step(.25, name.z)) : head * mix(.6, 1.0, u.title.y);
        c += GREEN * name.z * room;
    }
    lit = max(lit, ring.z * 1.9);
    head = max(head, smoothstep(.3, .75, ring.z));
    pool = max(pool, ring.z * .8);
    c += GREEN * ring.z * .2 * open;
    for (int i = 0; i < u.more.y; i++) {   // a zone of cells lights up inside a blinking border
        Zone z = w.zones[i];
        if (z.fill <= .001) continue;
        float2 half_ = z.area.zw * cell * .5, pad = cell * float2(2, 1), q = abs(tg - z.area.xy * cell - half_) - half_;
        float d = max(q.x, q.y), D = abs(max(q.x - pad.x, q.y - pad.y));
        bool within = q.x < pad.x && q.y < pad.y;
        if (d < 0) {                         // characters burn, and random ones flare up and down their column
            float fz = 0, cx = l.x / cell.x - .5;
            for (int n = -2; n <= 2; n++) {
                float dy = l.y / cell.y - .5 - n;
                fz += spark(float2(gc.x, rc.y + n), T) * exp(-dy * dy * .7);
            }
            fz = min(fz, 1.4);
            lit = max(lit, z.fill * (.72 + .75 * fz));
            head = max(head, z.fill * smoothstep(.3, .9, spark(rc, T)));
            pool = max(pool, z.fill * (.3 + .6 * fz));
            c += GREEN * z.fill * (.05 + .42 * fz) * exp(-cx * cx * 6) * (1 - smoothstep(-.75 * cell.y, 0.0, q.y)) * open;
        } else if (within) lit *= 1 - .85 * z.fill;  // a clear gap between the characters and the border
        if (within) c += GREEN * z.fill * .02 * open;
        c += GREEN * (.50 * (1 - smoothstep(dpr * .5, dpr * .5 + 1, D)) + .07 * exp(-D / (cell.y * .2))) * z.border * open;
    }
    if (lit * room > .004) c += mix(GREEN * lit, HOT * max(lit, head), min(1.0, head * 1.2)) * mask(rainGlyph(fc, 3, w), l, w) * room;

    // Emoji and text on a painted background keep their own colours.
    bool own = painted || (k && (k->flags & 4));
    float light = own ? 0 : clamp(max(rb.x * .75, rb.y) * bind + kb.x + kb.y + pool * .7, 0.0, 1.0) * (1 - idle);
    tx.rgb = mix(tx.rgb * (own ? 1 : 1 - .24 * bind), HOT * tx.a, light * .8);
    c = painted ? tx.rgb + c * (1 - min(1.0, tx.a)) : c + tx.rgb;

    if (live && inside && P.cursor.w > 0) {  // the cursor: a solid box that blinks, with a swept trail
        float2 size = cell * float2(P.shape.y, 1), a = P.trail.xy, b = P.trail.zw, h = size * .5, d = b - a;
        float D = dot(d, d), along = D > .5 ? clamp(dot(g - h - a, d) / D, 0.0, 1.0) : 1;
        float2 q = abs(g - h - a - d * along) - h, in = g - b;
        float m = (1 - clamp(max(q.x, q.y) + .5, 0.0, 1.0)) * mix(.15, 1.0, along * along) * (1 - idle);
        if (P.shape.x == 2) m *= in.x < max(2.0, 2 * dpr) ? 1 : 0;
        if (P.shape.x == 3) m *= in.y >= cell.y - max(2.0, 2 * dpr) ? 1 : 0;
        if (m > 0) {                         // between blinks the glyph behind it shows, ever changing like the rain
            float over = all(in >= 0) && all(in < size) ? 1 : 0, lit = u.view.w;
            float3 behind = c + HOT * over * (1 - occ) * mask(scramble(gc, 9, w), clamp(in, float2(0), cell - 1), w);
            float3 solid = mix(mix(u.background.rgb, P.cursor.rgb, .35 + .65 * P.cursor.w), u.background.rgb, min(1.0, tx.a));
            c = mix(c, P.shape.x == 1 ? mix(behind, solid, lit) : mix(c, P.cursor.rgb, lit), m);
        }
    }
    if (!(k && (k->flags & 8))) c *= 1 - .65 * float(u.more.z) / 100;  // while searching only the match stays lit
    // Alpha tells bloom to go easy: a large painted area or an emoji would flood the text on it with light.
    return float4(c, own ? 0 : 1);
}

// An agent window lives on the terminal's grid: every part of it is a character, and the same rain falls through it.
// Robot cells show the very glyph the rain has there; they just stay lit.
static float3 agentWindow(float2 g, int i, constant Agent &a, const device Cell *cells, constant Pane *panes, thread const World &w) {
    constant Uniforms &u = w.u;
    float2 cell = w.cell, gc = floor(g / cell), f = g - gc * cell, c = gc - float2(a.area.xy), size = float2(a.area.zw);
    int at = paneAt(gc, panes, u.count.x);
    float2 rc = gc + float2(0, at >= 0 ? panes[at].shape.z : 0);
    float alert = a.look.y, red = a.look.z, flash = a.look.w, T = u.time.x, amt = min(1.0, max(u.time.z, u.time.w));
    float3 key = mix(GREEN, float3(1, .33, .28), red), hot = mix(HOT, float3(1, .78, .74), red), col = u.background.rgb;
    float gain = (.38 + .62 * amt * amt) * min(1.0, amt * 12);
    float2 rb = amt > .002 ? drops(rc, 3, density(amt, u), u.time.y, rc.y - gc.y, u) : 0;
    float h = h1(gc.x * 1.3 + i * 31), per = 11 + 9 * h, q = fract((a.look.x * (6 + 8 * h) - c.y) / per + h * 5) * per;  // extra fall, driven by the agent's work
    float own = exp(-q / 3) * step(.35, h), ownHead = step(q, 1.0) * step(.35, h);
    float lit = max(rb.x * gain, own * .45), head = max(rb.y * gain, ownHead * .8), m = mask(rainGlyph(rc, 3, w), f, w);
    const device Cell *k = cells + a.data.x + int(c.y) * a.data.y + int(c.x);

    if (c.y < size.y - 2.5) {                // light spilling from the lit cells: eyes strong, shell soft
        float eyes = 0, shell = 0;
        for (int y = -1; y <= 1; y++) for (int x = -3; x <= 3; x++) {
            float2 n = c + float2(x, y);
            if (n.x < 1 || n.y < 1 || n.x > size.x - 2 || n.y > size.y - 4) continue;
            uint part = cells[a.data.x + int(n.y) * a.data.y + int(n.x)].flags;
            if (!(part & 16) || ((part >> 5) & 3) == 0) continue;
            float2 d = (f - (float2(x, y) + .5) * cell) / cell.y;
            float s = exp(-dot(d, d) * 4.5);
            if (((part >> 5) & 3) == 2) eyes += s; else shell += s;
        }
        // It breathes, and beats when it needs you.
        col += (key * (shell * .055 + eyes * .15) + hot * eyes * .035) * (.85 + .15 * sin(T * 2.2) + alert * .45 * sin(T * 5));
    }
    if (k->flags & 16) {
        uint kind = (k->flags >> 5) & 3;
        if (kind == 0) return col + key * m * .10;  // inside of the head
        bool eye = kind == 2;
        float fresh = exp(-max(T - k->start, 0.0) * 5) * .6;
        float3 base = eye ? mix(rgb(k->fg), float3(1, .74, .68), red) : rgb(k->fg) * .92;
        return col + mix(base, mix(HOT, float3(1, .82, .78), red), clamp(max(eye ? .75 : 0.0, max(fresh, max(lit * .4, head * .7))), 0.0, 1.0)) * m * (eye ? 1.6 : 1.15);
    }
    float occ = 0;
    float4 t = text(k, c, f, occ, w);
    bool edge = c.x < .5 || c.y < .5 || c.x > size.x - 1.5 || c.y > size.y - 1.5;
    if (occ > .5 || t.a > 0) {
        float pulse = edge ? max(alert * alert * (.5 + .5 * sin(T * 5)), flash) : 0;
        float3 tc = edge ? mix(t.rgb, float3(1, .33, .28) * t.a, red) * 1.35 : t.rgb;
        return col + mix(tc, HOT * t.a, clamp(max(lit * .5, pulse), 0.0, 1.0));
    }
    m *= c.y > size.y - 3.5 ? .12 : .6;      // keep the face, name and status readable
    return col + mix(key * lit, hot * max(lit, head), min(1.0, head * 1.2)) * m;
}

fragment float4 scene(float4 position [[position]], constant Uniforms &u [[buffer(0)]], const device Cell *cells [[buffer(1)]],
                      constant Key *keys [[buffer(2)]], constant Zone *zones [[buffer(3)]], constant uint *rain [[buffer(4)]],
                      constant Pane *panes [[buffer(5)]], constant int4 *lines [[buffer(6)]],
                      const device Cell *leftCells [[buffer(7)]], constant Pane *leftPanes [[buffer(8)]], constant int4 *leftLines [[buffer(9)]],
                      const device Cell *agentCells [[buffer(10)]], constant Agent *agents [[buffer(11)]], constant float4 *ripples [[buffer(12)]],
                      texture2d<float> mono [[texture(0)]], texture2d<float> color [[texture(1)]], texture2d<float> glowing [[texture(2)]]) {
    float2 cell = float2(u.place.zw), g = position.xy - float2(u.place.xy);
    World now = {u, cells, panes, lines, u.count.x, u.count.y, keys, ripples, zones, rain, mono, color, glowing, cell};
    float2 g0 = g;
    int at = paneAt(floor(g / cell), panes, u.count.x);
    float e = at >= 0 ? panes[at].state.w : 0;
    if (e > .004) {                          // error: bands of cells jump sideways in whole steps
        float band = floor(g.y / (cell.y * (1 + floor(h1(floor(u.time.x * 22)) * 3)))), n = h2(float2(band, floor(u.time.x * 34)));
        if (n > .45) g.x += floor((n - .72) * e * 22 + .5) * cell.x;
    }
    float4 c;
    if (u.zoom.x < .5) c = shade(g, true, now);
    else {                                   // zoom: the cursor opens into a glowing doorway, and the next tab is inside it
        World left = {u, leftCells, leftPanes, leftLines, u.count.z, u.count.w, keys, ripples, zones, rain, mono, color, glowing, cell};
        bool back = u.zoom.x > 1.5;
        float2 res = u.view.xy, m = res * .5 - float2(u.place.xy), f = u.zoom.zw, door = u.door.xy;
        float p = clamp(u.zoom.y, 0.0, 1.0), z = 1 - pow(1 - pow(p, 1.25), 2.6), dpr = u.tune.w;
        if (back) z = 1 - z;                 // going back: the same move, reversed
        float S = exp(z * log(res.y * 1.12 / door.y));
        float2 P = mix(f, m, smoothstep(0.0, .8, z)), q = g - P;
        float2 H = float2(mix(door.x / door.y, res.x / res.y, smoothstep(.05, .75, z)), 1) * door.y * S * .5, d2 = abs(q) - H;
        float inner = clamp(.5 - max(d2.x, d2.y), 0.0, 1.0);
        float3 A = u.background.rgb, B = A;
        if (inner < 1) A = mix(A, shade(f + q / S, back, back ? now : left).rgb, 1 - .7 * smoothstep(.2, .9, z));
        if (inner > 0) {
            float2 from = m + (g - mix(P, m, step(res.y * .5, H.y))) * max(1.0, res.y * .5 / H.y);
            B = mix((GREEN * .75 + HOT * .25) * (door.y > cell.y * 2 ? .3 : 1), shade(from, !back, back ? left : now).rgb, smoothstep(.22, .6, z));
        }
        c = float4(mix(A, B, inner), 1);
        float fade = 1 - smoothstep(.88, 1.0, z), lw = dpr * (1 + 2.5 * z), gw = cell.y * (.25 + 1.3 * z);
        for (int i = 0; i < 3; i++) {        // the frame, then two echoes already rushing past
            float2 e2 = abs(q) - H * (1 + float(i) * (.28 + .5 * z));
            float D = abs(length(max(e2, 0.0)) + min(max(e2.x, e2.y), 0.0)), s = i == 0 ? 1.0 : (i == 1 ? .34 : .15) * smoothstep(.05, .3, z);
            c.rgb += (HOT * (1 - smoothstep(lw * .5, lw * .5 + 1, D)) + GREEN * .7 * exp(-D / gw)) * s * fade;
        }
    }
    for (int i = 0; i < u.more.w; i++) {     // agent windows float above every tab, and appear cell by cell
        float2 gc = floor(g0 / cell), q = gc - float2(agents[i].area.xy), size = float2(agents[i].area.zw);
        if (size.x < 1 || any(q < 0) || any(q >= size)) continue;
        // While the camera dives through one, it makes way.
        float there = u.zoom.x > 0 && u.door.y > cell.y * 2 ? pow(abs(2 * clamp(u.zoom.y, 0.0, 1.0) - 1), 3) : 1;
        if (h2(gc + 7) * .7 + .3 * q.y / size.y < min(agents[i].more.x * 1.02, there)) {
            c = float4(agentWindow(g0, i, agents[i], agentCells, panes, now) * (1 - .65 * float(u.more.z) / 100), 1);
        }
    }
    if (e > .004) c.rgb = mix(c.rgb, float3(1, .2, .16) * (dot(c.rgb, float3(.4)) + .05), min(1.0, e * .85));
    return c;
}

// MARK: Bloom

fragment float4 bloomDown(float4 position [[position]], constant float2 &step_ [[buffer(0)]], texture2d<float> from [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 at = position.xy * 4 / float2(from.get_width(), from.get_height());
    float3 c = 0;
    for (int i = 0; i < 4; i++) {
        float4 p = from.sample(s, at + (float2(i & 1, i >> 1) - .5) * step_);
        c += p.rgb * (.2 + .8 * p.a) * .25;
    }
    return float4(c * smoothstep(.04, .6, max(c.r, max(c.g, c.b))), 1);
}

fragment float4 bloomBlur(float4 position [[position]], constant float2 &d [[buffer(0)]], texture2d<float> from [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 at = position.xy / float2(from.get_width(), from.get_height());
    float3 c = from.sample(s, at).rgb * .227;
    c += (from.sample(s, at + d * 1.385).rgb + from.sample(s, at - d * 1.385).rgb) * .316;
    c += (from.sample(s, at + d * 3.231).rgb + from.sample(s, at - d * 3.231).rgb) * .0703;
    return float4(c, 1);
}

fragment float4 bloomAdd(float4 position [[position]], constant float2 &gain [[buffer(0)]], texture2d<float> sharp [[texture(0)]], texture2d<float> soft [[texture(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 at = position.xy / float2(sharp.get_width(), sharp.get_height());
    float4 p = sharp.read(uint2(position.xy));
    return float4(p.rgb + soft.sample(s, at).rgb * gain.x * (.15 + .85 * p.a), 1);
}
