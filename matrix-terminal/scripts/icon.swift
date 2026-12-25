// Draws the app icon: an M made of the terminal's own rain, on a square tile. Small sizes get plain blocks,
// because glyphs would turn to mud there. Usage: swift scripts/icon.swift   (writes Resources/AppIcon.icns)
import AppKit

let letter = [
    "###.........###",
    "####.......####",
    "#####.....#####",
    "###.##...##.###",
    "###..##.##..###",
    "###...###...###",
    "###....#....###",
    "###.........###",
    "###.........###",
]
let cols = 23, rows = 14, left = 4, top = 2
let glyphs = (0xFF71...0xFF9D).map { String(Character(Unicode.Scalar($0)!)) } + "0123456789".map(String.init)
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let fontFile = root.appendingPathComponent("Resources/Fonts/UDEVGothic35NF-Bold.ttf")
let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(fontFile as CFURL) as! [CTFontDescriptor])[0]

func noise(_ x: Int, _ y: Int) -> Double {
    let v = sin(Double(x) * 127.1 + Double(y) * 311.7) * 43758.5453
    return v - v.rounded(.down)
}

func green(_ light: Double) -> NSColor {  // 0 dark, 0.7 the terminal's green, 1 nearly white
    let (a, b, t) = light < 0.7 ? ((0.01, 0.05, 0.03), (0.30, 0.86, 0.50), light / 0.7) : ((0.30, 0.86, 0.50), (0.84, 1.0, 0.91), (light - 0.7) / 0.3)
    return NSColor(srgbRed: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t, alpha: 1)
}

func draw(_ size: Int) -> NSBitmapImageRep {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let g = NSGraphicsContext.current!.cgContext, side = CGFloat(size)
    // The margin other Mac icons have, so ours looks the same size next to them.
    let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: (side * 0.09).rounded(), dy: (side * 0.09).rounded())
    NSGradient(starting: NSColor(srgbRed: 0.02, green: 0.10, blue: 0.07, alpha: 1), ending: NSColor(srgbRed: 0.006, green: 0.026, blue: 0.019, alpha: 1))!.draw(in: tile, angle: -90)
    g.setStrokeColor(green(0.32).cgColor)
    let edge = max(1, side / 128)
    g.stroke(tile.insetBy(dx: edge / 2, dy: edge / 2), width: edge)

    if size < 64 {
        let unit = (tile.width * 0.72 / 15), height = tile.height * 0.62 / 9
        g.setFillColor(green(0.85).cgColor)
        for (y, line) in letter.enumerated() {
            for (x, c) in line.enumerated() where c == "#" {
                g.fill(CGRect(x: tile.minX + tile.width * 0.14 + CGFloat(x) * unit, y: tile.maxY - tile.height * 0.19 - CGFloat(y + 1) * height, width: unit * 1.05, height: height * 1.05))
            }
        }
        return image
    }

    g.clip(to: tile.insetBy(dx: edge, dy: edge))
    let w = tile.width / CGFloat(cols), h = tile.height / CGFloat(rows), font = CTFontCreateWithFontDescriptor(descriptor, h * 0.86, nil)
    func put(_ x: Int, _ y: Int, _ light: Double, glow: CGFloat) {
        let text = glyphs[Int(noise(x + 7, y + 3) * Double(glyphs.count))]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: green(light)]))
        g.saveGState()
        g.setShadow(offset: .zero, blur: glow * side / 40, color: glow > 0 ? green(0.7).cgColor : nil)
        g.translateBy(x: tile.minX + (CGFloat(x) + 0.5) * w, y: tile.maxY - (CGFloat(y) + 0.78) * h)
        g.scaleBy(x: -1.12, y: 1)  // mirrored, like the rain
        g.textPosition = CGPoint(x: -CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: 0)
        CTLineDraw(line, g)
        g.restoreGState()
    }
    for x in 0..<cols {
        for y in 0..<rows {
            let on = letter.indices.contains(y - top) && (0..<15).contains(x - left) && Array(letter[y - top])[x - left] == "#"
            if on { continue }
            // Faint rain everywhere, and drips that run out of the legs.
            let below = y - top - letter.count, leg = (0..<15).contains(x - left) && Array(letter[8])[x - left] == "#"
            if leg, below >= 0, Double(below) < 1 + noise(x, 50) * 3 { put(x, y, 0.5 - Double(below) * 0.14, glow: 0.3) }
            else if noise(x, 1) > 0.35 { put(x, y, 0.10 + 0.14 * noise(x, y), glow: 0) }
        }
    }
    for pass in 0..<2 {  // twice, so the light adds up
        for (y, line) in letter.enumerated() {
            for (x, c) in line.enumerated() where c == "#" { put(x + left, y + top, 0.72 + 0.28 * pow(noise(x, y + 20), 2), glow: pass == 0 ? 1.6 : 0.5) }
        }
    }
    return image
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try draw(points * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let tool = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path])
tool.waitUntilExit()
print(set.path)
