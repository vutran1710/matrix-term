// Brings the colours programs choose into the app's world: brightness becomes a shade of its main colour,
// while reds stay red and yellows stay amber, because those carry meaning.
import Foundation

public enum Tint: Sendable {
    case world(Palette), original(Palette)

    /// The colours to draw a cell's text and background with.
    public func apply(fg: RGB, bg: RGB?) -> (fg: RGB, bg: RGB?) {
        let palette: Palette
        switch self {
        case .world(let p): palette = p
        case .original(let p):
            // Cells without colours of their own still take the main one, also when inverted.
            func own(_ c: RGB) -> RGB { c == Theme.foreground ? p.foreground : c == Theme.background ? p.background : c }
            return (own(fg), bg.map(own))
        }
        let back = bg.map { Self.shade($0, floor: 0.35, palette) }
        var front = Self.shade(fg, floor: 0.6, palette)
        // The mapping may bring two colours closer. Where the program had readable text, keep it readable.
        let behind = back ?? palette.background
        if Self.contrast(fg, bg ?? Theme.background) >= Self.readable {
            let target = Self.luminance(behind) < 0.18 ? palette.hot : RGB(0, 0, 0)
            var step = 0.0
            let start = front
            while Self.contrast(front, behind) < Self.readable, step < 1 {
                step += 0.1
                front = start.mixed(with: target, step)
            }
        }
        return (front, back)
    }

    static let readable = 3.0

    /// `floor` is how much of its strongest channel a saturated colour counts for, so pure blue is not lost in the dark.
    private static func shade(_ c: RGB, floor: Double, _ palette: Palette) -> RGB {
        let r = Double(c.r) / 255, g = Double(c.g) / 255, b = Double(c.b) / 255
        let top = max(r, g, b), low = min(r, g, b)
        let light = max(0.2126 * r + 0.7152 * g + 0.0722 * b, floor * top)
        var hue = 0.0
        if top > low {
            let d = top - low
            hue = top == r ? (g - b) / d : top == g ? (b - r) / d + 2 : (r - g) / d + 4
            hue = hue * 60 > 180 ? hue * 60 - 360 : hue * 60  // -180...180, red at 0
        }
        func ramp(_ a: Double, _ b: Double, _ x: Double) -> Double { min(max((x - a) / (b - a), 0), 1) }
        let strong = ramp(0.2, 0.45, top > 0 ? (top - low) / top : 0)
        let red = strong * ramp(-45, -15, hue) * (1 - ramp(12, 35, hue)), amber = strong * ramp(12, 35, hue) * (1 - ramp(62, 80, hue))

        func scale(_ full: RGB, _ at: Double, _ pale: RGB) -> RGB {  // black, the family's own colour at `at`, then its palest tone
            light <= at ? RGB(0, 0, 0).mixed(with: full, light / at) : full.mixed(with: pale, (light - at) / (1 - at))
        }
        return scale(palette.foreground, 0.7152, palette.hot)
            .mixed(with: scale(RGB(255, 84, 71), 0.6, RGB(255, 214, 205)), red)
            .mixed(with: scale(RGB(242, 204, 84), 0.75, RGB(255, 244, 190)), amber)
    }

    static func luminance(_ c: RGB) -> Double {
        func linear(_ v: UInt8) -> Double {
            let s = Double(v) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
