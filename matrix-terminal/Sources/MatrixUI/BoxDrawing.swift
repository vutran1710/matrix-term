// Draws box lines, blocks and Powerline arrows to the exact edges of a cell. The font's own versions
// are shorter than our line height and would leave gaps in every frame and progress bar.
import CoreGraphics

enum BoxDrawing {
    /// Weight of the arms up, right, down, left for U+2500...U+257F: 0 none, 1 light, 2 heavy, 3 double.
    /// Generated from the Unicode character names.
    private static let arms = """
    0101 0202 1010 2020 0101 0202 1010 2020 1101 2202 1010 2020 0110 0210 0120 0220 0011 0012 0021 0022 1100 1200 2100 2200 \
    1001 1002 2001 2002 1110 1210 2110 1120 2120 2210 1220 2220 1011 1012 2011 1021 2021 2012 1022 2022 0111 0112 0211 0212 \
    0121 0122 0221 0222 1101 1102 1201 1202 2101 2102 2201 2202 1111 1112 1211 1212 2111 1121 2121 2112 2211 1122 1221 2212 \
    1222 2122 2221 2222 0101 0202 1010 2020 0303 3030 0310 0130 0330 0013 0031 0033 1300 3100 3300 1003 3001 3003 1310 3130 \
    3330 1013 3031 3033 0313 0131 0333 1303 3101 3303 1313 3131 3333 0110 0011 1001 1100 0000 0000 0000 0001 1000 0100 0010 \
    0002 2000 0200 0020 0201 1020 0102 2010
    """.split(separator: " ").map { $0.compactMap(\.wholeNumberValue) }

    /// Fills the shape in white; the context's origin is the cell's bottom left. Returns false for anything else.
    static func draw(_ code: UInt32, in g: CGContext, width cw: Int, height ch: Int) -> Bool {
        let w = CGFloat(cw), h = CGFloat(ch), light = max(1, (w / 9).rounded())
        switch code {
        case 0x2571, 0x2572, 0x2573:
            g.setLineWidth(light)
            if code != 0x2572 { g.strokeLineSegments(between: [.zero, CGPoint(x: w, y: h)]) }
            if code != 0x2571 { g.strokeLineSegments(between: [CGPoint(x: 0, y: h), CGPoint(x: w, y: 0)]) }
        case 0x256D...0x2570: corner(arms[Int(code - 0x2500)], g, w, h, light)
        case 0x2500...0x257F: lines(code, g, w, h, light)
        case 0x2580...0x259F: block(code, g, w, h)
        case 0xE0B0, 0xE0B2:
            let (base, tip) = code == 0xE0B0 ? (0, w) : (w, 0)
            g.addLines(between: [CGPoint(x: base, y: 0), CGPoint(x: tip, y: h / 2), CGPoint(x: base, y: h)])
            g.fillPath()
        default: return false
        }
        return true
    }

    private static func lines(_ code: UInt32, _ g: CGContext, _ w: CGFloat, _ h: CGFloat, _ light: CGFloat) {
        let a = arms[Int(code - 0x2500)]
        func thickness(_ weight: Int) -> CGFloat { weight == 0 ? 0 : weight == 1 ? light : weight == 2 ? light * 2 : light * 3 }
        // Whole pixels, so the line meets the neighbouring cell's without a seam.
        func start(_ size: CGFloat, _ t: CGFloat) -> CGFloat { ((size - t) / 2).rounded(.down) }

        let dashes: Int = switch code {
        case 0x2504...0x2507: 3
        case 0x2508...0x250B: 4
        case 0x254C...0x254F: 2
        default: 0
        }
        if dashes > 0 {
            let horizontal = a[1] > 0, t = thickness(max(a[0], a[1])), length = horizontal ? w : h
            for i in 0..<dashes {
                let from = (length * (CGFloat(i) + 0.15) / CGFloat(dashes)).rounded(), to = (length * (CGFloat(i) + 0.85) / CGFloat(dashes)).rounded()
                g.fill(horizontal ? CGRect(x: from, y: start(h, t), width: to - from, height: t)
                    : CGRect(x: start(w, t), y: from, width: t, height: to - from))
            }
            return
        }

        // Each arm runs from its edge to the far side of whatever crosses it.
        let across = thickness(max(a[1], a[3])), down = thickness(max(a[0], a[2]))
        let x0 = start(w, max(down, light)), x1 = x0 + max(down, light), y0 = start(h, max(across, light)), y1 = y0 + max(across, light)
        for (i, weight) in a.enumerated() where weight > 0 {
            let t = thickness(weight)
            let rect: CGRect = switch i {
            case 0: CGRect(x: start(w, t), y: y0, width: t, height: h - y0)
            case 1: CGRect(x: x0, y: start(h, t), width: w - x0, height: t)
            case 2: CGRect(x: start(w, t), y: 0, width: t, height: y1)
            default: CGRect(x: 0, y: start(h, t), width: x1, height: t)
            }
            g.fill(rect)
        }
        // Hollow out double lines after every arm is in place, so their insides join up.
        g.setBlendMode(.clear)
        let isDouble = a.map { $0 == 3 }
        let cx = start(w, light), cy = start(h, light)
        if isDouble[0] { g.fill(CGRect(x: cx, y: isDouble[1] || isDouble[3] ? cy : y0 + (a[1] + a[3] > 0 && !isDouble[2] ? light : 0), width: light, height: h)) }
        if isDouble[2] { g.fill(CGRect(x: cx, y: 0, width: light, height: isDouble[1] || isDouble[3] ? cy + light : y1 - (a[1] + a[3] > 0 && !isDouble[0] ? light : 0))) }
        if isDouble[1] { g.fill(CGRect(x: isDouble[0] || isDouble[2] ? cx : x0 + (a[0] + a[2] > 0 && !isDouble[3] ? light : 0), y: cy, width: w, height: light)) }
        if isDouble[3] { g.fill(CGRect(x: 0, y: cy, width: isDouble[0] || isDouble[2] ? cx + light : x1 - (a[0] + a[2] > 0 && !isDouble[1] ? light : 0), height: light)) }
        g.setBlendMode(.normal)
    }

    private static func corner(_ a: [Int], _ g: CGContext, _ w: CGFloat, _ h: CGFloat, _ light: CGFloat) {
        let x = ((w - light) / 2).rounded(.down) + light / 2, y = ((h - light) / 2).rounded(.down) + light / 2, r = w / 2
        let edgeX = a[1] > 0 ? w : 0, edgeY = a[0] > 0 ? h : 0
        g.setLineWidth(light)
        g.move(to: CGPoint(x: x, y: edgeY))
        g.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: edgeX, y: y), radius: r - light / 2)
        g.addLine(to: CGPoint(x: edgeX, y: y))
        g.strokePath()
    }

    private static func block(_ code: UInt32, _ g: CGContext, _ w: CGFloat, _ h: CGFloat) {
        func fill(_ x: CGFloat, _ y: CGFloat, _ fw: CGFloat, _ fh: CGFloat) {  // fractions of the cell
            let x0 = (x * w).rounded(), y0 = (y * h).rounded()
            g.fill(CGRect(x: x0, y: y0, width: ((x + fw) * w).rounded() - x0, height: ((y + fh) * h).rounded() - y0))
        }
        switch code {
        case 0x2580: fill(0, 0.5, 1, 0.5)
        case 0x2581...0x2588: fill(0, 0, 1, CGFloat(code - 0x2580) / 8)
        case 0x2589...0x258F: fill(0, 0, CGFloat(0x2590 - code) / 8, 1)
        case 0x2590: fill(0.5, 0, 0.5, 1)
        case 0x2591...0x2593:
            g.setAlpha(CGFloat(code - 0x2590) / 4)
            fill(0, 0, 1, 1)
            g.setAlpha(1)
        case 0x2594: fill(0, 7 / 8, 1, 1 / 8)
        case 0x2595: fill(7 / 8, 0, 1 / 8, 1)
        default:
            // Quadrants for U+2596...U+259F as bits: upper left 1, upper right 2, lower left 4, lower right 8.
            let bits = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14][Int(code - 0x2596)]
            if bits & 1 != 0 { fill(0, 0.5, 0.5, 0.5) }
            if bits & 2 != 0 { fill(0.5, 0.5, 0.5, 0.5) }
            if bits & 4 != 0 { fill(0, 0, 0.5, 0.5) }
            if bits & 8 != 0 { fill(0.5, 0, 0.5, 0.5) }
        }
    }
}
