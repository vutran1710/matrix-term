// The look: glow (one texel per half cell), scene (text, rain, cursor, zones) and bloom (quarter size).
// Ported from the lab, reference/shaders/. Compiled when the app starts.
// `Cell` and `Uniforms` mirror the structs in Renderer.swift.
#include <metal_stdlib>
using namespace metal;

struct Cell {
    uint glyph, fg, bg, line, was, wasFg;
    float start, duration, heat;
    uint flags;  // 1 strike, 2 overline, 4 colour glyph; mode from bit 8
};

struct Uniforms {
    float4 background, cursorColor;
    int4 place;    // origin, cell size, in pixels
    int4 grid;     // columns, rows, rows kept above, line thickness
    int4 cursor;   // shape (1 block, 2 bar, 3 underline), width in cells, baseline, zones in use
    float4 time;   // now, rain clock, rain strength, idle
    float4 pane;   // scroll offset in pixels, focus, clear progress or -1, cursor visible
    float4 trail;  // cursor's tail and head, in pixels
    float4 tune;   // key drops, rain lights text, random glow, pixels per point
    float4 more;   // rows scrolled since the start, cursor blink
};

struct Key { float x, y, age, _; };
struct Zone { float4 area; float fill, border; float2 _; };

struct World {
    constant Uniforms &u;
    const device Cell *cells;
    constant Key *keys;
    constant Zone *zones;
    constant uint *rain;
    texture2d<float> mono, color, glow;
    float2 cell;
};

constant uint COLOR_GLYPH = 1u << 31, HAS_BG = 1u << 24;
constant float3 GREEN = float3(.30, .86, .50), HOT = float3(.84, 1, .91);
constant int RAIN_GLYPHS = 61, KEYS = 12;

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

// MARK: Glow

// Some drops carry a charge and glow, each with its own strength and flicker. y is continuous, so the light is smooth.
static float charge(float x, float y, float dens, float t, float rt) {
    float h = h1(x + 3), per = 26 + 44 * h1(x * 1.7 + 3), sp = 8 + 15 * h1(x * 3.1 + 3), z = (rt * sp - y) / per + h * 7, n = floor(z), d = fract(z) * per;
    if (h2(float2(x + 3, n)) > dens) return 0;
    float r = h2(float2(x * 1.9 + 11, n + 5));
    if (r < .62) return 0;
    return (r - .45) * 1.8 * (.72 + .28 * sin(t * (1.5 + 4 * h) + r * 40)) * exp(-d / (3.5 + 6 * h)) * smoothstep(0.0, .8, d);
}

// Now and then a single character flares up by itself.
static float flare(float2 c, float time) {
    float t = time * .36 + h2(c) * 13;
    return h2(c + floor(t) * 7.7) > .990 ? pow(sin(fract(t) * 3.1416), 2) : 0;
}

fragment float4 glow(float4 position [[position]], constant Uniforms &u [[buffer(0)]]) {
    float2 q = float2(position.x - .5, position.y * .5), gc = float2(q.x, floor(q.y));
    float off = u.more.x, y = q.y + off, cy = gc.y + off, dens = .18 + .62 * min(1.0, max(u.time.z, u.time.w)), fh = 0;
    // Light runs up and down its own column, never sideways.
    float halo = charge(gc.x, y, dens, u.time.x, u.time.y);
    for (int k = -7; k <= 7; k++) {
        float n = cy + k, dy = y - n - .5;
        fh += flare(float2(gc.x, n), u.time.x) * exp(-dy * dy * .085);
    }
    return float4(halo * .5, fh * .5, charge(gc.x, cy + .5, dens, u.time.x, u.time.y), flare(float2(gc.x, cy), u.time.x));
}

// MARK: Text

static uint2 tile(uint slot, float2 l, float2 cell) {
    return uint2(slot & 0xFFF, (slot >> 12) & 0xFFF) * uint2(cell) + uint2(clamp(l, float2(0), cell - 1));
}

static float mask(uint slot, float2 l, thread const World &w) { return w.mono.read(tile(slot, l, w.cell)).r; }
static uint code(float r, thread const World &w) { return w.rain[min(int(r * RAIN_GLYPHS), RAIN_GLYPHS - 1)]; }
static uint scramble(float2 c, float rate, thread const World &w) { return code(h2(c + floor(w.u.time.x * rate + h2(c) * 9) * 17.3), w); }
static uint rainGlyph(float2 c, float seed, thread const World &w) {
    float rt = w.u.time.y;
    return code(h2(c + seed + floor(rt * (1 + 3 * h2(c)) + h1(c.x + seed) * 9) * 3.7), w);
}

// The cell at column x, row y of the moving content; null outside it.
static const device Cell *cellAt(float2 c, thread const World &w) {
    if (c.x < 0 || c.x >= w.u.grid.x || c.y < -w.u.grid.z || c.y >= w.u.grid.y) return nullptr;
    return w.cells + (int(c.y) + w.u.grid.z) * w.u.grid.x + int(c.x);
}

// style: 1 single, 2 double, 3 curly, 4 dotted, 5 dashed
static bool underlined(uint style, int2 l, int x, constant Uniforms &u) {
    int w = u.grid.w, ch = u.place.w, cw = u.place.z, top = min(u.cursor.z + 2 * w, ch - w), y = l.y - top;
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
        if (glyph & COLOR_GLYPH) out = w.color.read(tile(glyph, l, w.cell)) * s;
        else { float m = mask(glyph, l, w) * s; out = float4(col * m, m); }
    }
    int2 li = int2(l);
    int middle = w.u.cursor.z * 2 / 3;
    if (underlined(k->line >> 24, li, int(c.x) * w.u.place.z + li.x, w.u)) out = float4(rgb(k->line), 1);
    if (((k->flags & 1) && li.y >= middle && li.y < middle + w.u.grid.w) || ((k->flags & 2) && li.y < w.u.grid.w)) out = float4(now, 1);
    return out;
}

// MARK: Rain, keys and light

// One light field over one glyph grid. x: brightness, y: head of a drop.
static float2 drops(float2 c, float seed, float dens, float rt) {
    float h = h1(c.x + seed), per = 26 + 44 * h1(c.x * 1.7 + seed), sp = 8 + 15 * h1(c.x * 3.1 + seed);
    float z = (rt * sp - c.y) / per + h * 7, d = fract(z) * per;
    if (h2(float2(c.x + seed, floor(z))) > dens) return 0;
    return float2(exp(-d / (5 + 9 * h)), step(d, 1.0));
}

// Sparks inside a highlighted zone: about one character in four at a time.
static float spark(float2 c, float time) {
    float t = time * 1.7 + h2(c + 3.3) * 9;
    return h2(c + floor(t) * 5.1) > .74 ? pow(sin(fract(t) * 3.1416), 1.4) : 0;
}

// Each keystroke lands from above, drips on below, and sends a ring through the grid.
static float2 keyLight(float2 c, thread const World &w) {
    float2 r = 0;
    for (int i = 0; i < KEYS; i++) {
        Key k = w.keys[i];
        if (k.age < 0) continue;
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

static bool holds(const device Cell *k) { return k && k->glyph != 0; }

fragment float4 scene(float4 position [[position]], constant Uniforms &u [[buffer(0)]], const device Cell *cells [[buffer(1)]],
                      constant Key *keys [[buffer(2)]], constant Zone *zones [[buffer(3)]], constant uint *rain [[buffer(4)]],
                      texture2d<float> mono [[texture(0)]], texture2d<float> color [[texture(1)]], texture2d<float> glowing [[texture(2)]]) {
    float2 cell = float2(u.place.zw), g = position.xy - float2(u.place.xy);
    World w = {u, cells, keys, zones, rain, mono, color, glowing, cell};
    float T = u.time.x, RT = u.time.y, idle = u.time.w, drip = u.tune.x, bind = u.tune.y, dpr = u.tune.w;
    float2 screen = floor(g / cell);
    bool inside = all(screen >= 0) && all(screen < float2(u.grid.xy));

    float2 tg = g - float2(0, inside ? u.pane.x : 0), gc = floor(tg / cell), l = tg - gc * cell;
    const device Cell *k = inside ? cellAt(gc, w) : nullptr;
    float occ = 0, boost = 0;
    float4 tx = text(k, gc, l, occ, w);

    if (inside && u.pane.z >= 0) {           // clear: the old text lets go and falls, column by column
        float t = u.pane.z, late = t - .38 * h2(float2(screen.x, 3)), dy = max(late, 0.0);
        dy = floor(dy * dy * u.grid.y * 2.3);
        const device Cell *from = gc.y - dy >= 0 ? cellAt(gc - float2(0, dy), w) : nullptr;
        if (from && from->was && !(from->was & COLOR_GLYPH)) {
            occ = 1;
            float m = mask(from->was, l, w);
            float3 c = mix(rgb(from->wasFg), HOT, clamp(late * 1.6, 0.0, .55));
            tx += float4(c * m, m) * (1 - smoothstep(.65, 1.0, t));
        }
        boost = (1 - t) * .25;
    }
    tx *= 1 - idle * .93;
    occ *= 1 - idle;

    bool painted = k && (k->bg & HAS_BG);
    float3 c = painted ? mix(rgb(k->bg), u.background.rgb, idle * .93) : u.background.rgb;
    float open = painted ? 0 : 1;            // rain and light stay off cells a program has painted

    float amt = min(1.0, max(u.time.z, idle) + boost), dn = .18 + .62 * amt;
    float2 rc = gc + float2(0, inside ? u.more.x : 0), rb = amt > .002 ? drops(rc, 3, dn, RT) : 0, kb = inside ? keyLight(rc, w) : 0;
    if (inside) {                            // the cursor is the head of a standing stream
        float2 d = floor((u.trail.zw - float2(0, u.pane.x)) / cell + .5) - gc;
        if (abs(d.x) < .5 && d.y > 0) kb.x = max(kb.x, .5 * drip * u.pane.w * u.pane.y * exp(-d.y / 4) * (.75 + .25 * sin(T * 5 + d.y * 1.6)));
    }
    float gain = (.38 + .62 * amt * amt) * min(1.0, amt * 12), far = amt > .002 ? drops(rc, 71, dn, RT).x * .35 : 0;

    // An empty cell: the light shows a rain glyph. A cell with text: the same light falls on the text.
    float beside = inside && (holds(cellAt(gc - float2(1, 0), w)) || holds(cellAt(gc + float2(1, 0), w))) ? 1 : 0;
    float room = (1 - occ) * (1 - min(1.0, tx.a)) * (1 - .8 * beside * (1 - idle)) * open;
    float lit = max(rb.x, far) * gain + kb.x, head = max(rb.y * gain, kb.y), pool = 0;

    if (u.tune.z > 0 && amt > .002) {        // random glow: rg a soft halo, ba this cell's own charge and flare
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float2 hl = w.glow.sample(smooth, float2(gc.x + .5, tg.y / cell.y) / float2(u.grid.xy)).rg * 2;
        float fx = l.x / cell.x - .5, s = min(1.0, amt * 6) * u.tune.z;
        float4 own = all(gc >= 0) && all(gc < float2(u.grid.xy)) ? w.glow.read(uint2(uint(gc.x), uint(gc.y) * 2)) : 0;
        pool = min(1.3, hl.y * 1.15 + hl.x * .42) * s;  // lights every letter it touches, rain and text alike
        c += GREEN * (hl.x * .20 + hl.y * .24) * exp(-fx * fx * 9) * s * (1 - .35 * occ) * open;
        lit = max(lit, max(pool, max(own.b * 1.7, own.a * 1.5) * s));
        head = max(head, max(smoothstep(.75, 1.0, own.b) * .8, smoothstep(.4, 1.0, own.a) * .9) * s);
    }
    for (int i = 0; i < u.cursor.w; i++) {   // a zone of cells lights up inside a blinking border
        Zone z = zones[i];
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
    if (lit * room > .004) c += mix(GREEN * lit, HOT * max(lit, head), min(1.0, head * 1.2)) * mask(rainGlyph(rc, 3, w), l, w) * room;

    // Emoji and text on a painted background keep their own colours.
    bool own = painted || (k && (k->flags & 4));
    float light = own ? 0 : clamp(max(rb.x * .75, rb.y) * bind + kb.x + kb.y + pool * .7, 0.0, 1.0) * (1 - idle);
    tx.rgb = mix(tx.rgb * (own ? 1 : 1 - .24 * bind), HOT * tx.a, light * .8);
    c = painted ? tx.rgb + c * (1 - min(1.0, tx.a)) : c + tx.rgb;

    if (inside && u.pane.w > 0 && u.cursor.x > 0) {  // cursor: a lit glyph that never settles, with a swept trail
        float2 size = cell * float2(u.cursor.y, 1), a = u.trail.xy, b = u.trail.zw, h = size * .5, d = b - a;
        float D = dot(d, d), along = D > .5 ? clamp(dot(g - h - a, d) / D, 0.0, 1.0) : 1;
        float2 q = abs(g - h - a - d * along) - h;
        float m = (1 - clamp(max(q.x, q.y) + .5, 0.0, 1.0)) * mix(.15, 1.0, along * along) * (1 - idle) * u.pane.w * (u.pane.y < 1 ? .4 : 1);
        float2 at = g - b;
        if (u.cursor.x == 2) m *= at.x < max(2.0, 2 * dpr) ? 1 : 0;
        if (u.cursor.x == 3) m *= at.y >= cell.y - max(2.0, 2 * dpr) ? 1 : 0;
        if (m > 0) {
            // A solid box that blinks; between blinks the glyph behind it shows, ever changing like the rain.
            float over = all(at >= 0) && all(at < size) ? 1 : 0;
            float3 behind = c + HOT * over * (1 - occ) * mask(scramble(gc, 9, w), clamp(at, float2(0), cell - 1), w);
            float3 solid = mix(u.cursorColor.rgb, u.background.rgb, min(1.0, tx.a));
            c = mix(c, u.cursor.x == 1 ? mix(behind, solid, u.more.y) : mix(c, u.cursorColor.rgb, u.more.y), m);
        }
    }
    // Alpha tells bloom to go easy: a large painted area or an emoji would flood the text on it with light.
    return float4(c, own ? 0 : 1);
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
