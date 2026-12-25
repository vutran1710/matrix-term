// Draws the whole window in one pass: each pixel finds its cell and works out its colour.
// Compiled when the app starts. `Cell` and `Uniforms` mirror the structs in Renderer.swift.
#include <metal_stdlib>
using namespace metal;

struct Cell { uint glyph, fg, bg, line, flags; };
struct Uniforms {
    float4 background, cursorColor;
    int2 origin, cell, grid, cursor;
    int cursorShape, cursorWidth, thickness, baseline;
};

constant uint COLOR_GLYPH = 1u << 31, HAS_BG = 1u << 24, STRIKE = 1u, OVER = 2u;

static float3 rgb(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255) / 255.0; }

vertex float4 fullscreen(uint id [[vertex_id]]) {
    return float4(float2((id << 1) & 2, id & 2) * 2 - 1, 0, 1);
}

// style: 1 single, 2 double, 3 curly, 4 dotted, 5 dashed
static bool underlined(uint style, int2 l, int x, constant Uniforms &u) {
    int w = u.thickness, top = min(u.baseline + 2 * w, u.cell.y - w), y = l.y - top;
    switch (style) {
        case 1: return y >= 0 && y < w;
        case 2: return (y >= 0 && y < w) || (y >= -2 * w && y < -w);
        case 3: {
            float wave = sin((float(l.x) + 0.5) / float(u.cell.x) * 2 * M_PI_F) * float(w) * 1.2;
            return abs(float(l.y) + 0.5 - float(min(top, u.cell.y - 3 * w)) - wave) < float(w) * 0.8;
        }
        case 4: return y >= 0 && y < w && (x / w) % 2 == 0;
        case 5: return y >= 0 && y < w && (l.x * 3 / u.cell.x) != 1;
        default: return false;
    }
}

fragment float4 scene(float4 position [[position]],
                      constant Uniforms &u [[buffer(0)]],
                      const device Cell *cells [[buffer(1)]],
                      texture2d<float> mono [[texture(0)]],
                      texture2d<float> color [[texture(1)]]) {
    int2 p = int2(position.xy) - u.origin;
    if (any(p < 0) || any(p >= u.grid * u.cell)) return u.background;
    int2 c = p / u.cell, l = p - c * u.cell;
    Cell k = cells[c.y * u.grid.x + c.x];

    float3 bg = (k.bg & HAS_BG) ? rgb(k.bg) : u.background.rgb, fg = rgb(k.fg), line = rgb(k.line);
    int2 fromCursor = p - u.cursor * u.cell;
    int2 cursorSize = int2(u.cursorWidth * u.cell.x, u.cell.y);
    bool inCursor = u.cursorShape > 0 && all(fromCursor >= 0) && all(fromCursor < cursorSize);
    if (inCursor && u.cursorShape == 1) {
        fg = line = bg;
        bg = u.cursorColor.rgb;
    }

    float3 out = bg;
    if (underlined(k.line >> 24, l, p.x, u)) out = line;
    uint2 tile = uint2(k.glyph & 0xFFF, (k.glyph >> 12) & 0xFFF) * uint2(u.cell) + uint2(l);
    if (k.glyph & COLOR_GLYPH) {
        float4 g = color.read(tile);
        out = g.rgb + out * (1 - g.a);
    } else if (k.glyph != 0) {
        out = mix(out, fg, mono.read(tile).r);
    }
    int middle = u.baseline * 2 / 3;
    if ((k.flags & STRIKE) && l.y >= middle && l.y < middle + u.thickness) out = fg;
    if ((k.flags & OVER) && l.y < u.thickness) out = fg;

    if (inCursor && u.cursorShape > 1) {
        int w = max(u.thickness, 2);
        bool on = u.cursorShape == 2 ? fromCursor.x < w
                : u.cursorShape == 3 ? fromCursor.y >= cursorSize.y - w
                : any(fromCursor < u.thickness) || any(fromCursor >= cursorSize - u.thickness);
        if (on) out = u.cursorColor.rgb;
    }
    return float4(out, 1);
}
