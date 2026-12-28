// Turns characters into cell-sized tiles on two textures: greyscale for text, colour for emoji.
// Wide characters take two neighbouring tiles. What the chosen font lacks comes from the bundled one, then from CoreText.
import AppKit
import MatrixCore
import Metal

final class GlyphAtlas {
    private struct Key: Hashable {
        var glyph: MatrixCore.GlyphID
        var style: Int  // index into `fonts`
        var mirrored = false
    }

    /// The rain: the same font and size as the text, only mirrored. Half-width katakana, digits and a few symbols.
    private static let rainCharacters = (0xFF71...0xFF9D).map { MatrixCore.GlyphID($0) } + "0123456789:=*+<>".unicodeScalars.map(\.value)

    static let colorBit: UInt32 = 1 << 31
    let family: String?
    let pixelSize: CGFloat
    let cellWidth, cellHeight, thickness, baseline: Int
    let mono, color: MTLTexture

    private(set) var rain: [UInt32] = []
    private let fonts: [CTFont]  // indexed by bold (1) + italic (2)
    private var slots: [Key: UInt32] = [:]
    private var next = (mono: 1, color: 1)  // tile 0 stays empty: it means "no glyph"

    /// Side lengths of the two textures. They start small, because most people never need more.
    private let sides: (mono: Int, color: Int)

    init(device: MTLDevice, family: String?, pixelSize: CGFloat, sides: (mono: Int, color: Int) = (2048, 512)) {
        (self.family, self.pixelSize, self.sides) = (family, pixelSize, sides)
        fonts = Self.faces(of: family, size: pixelSize)
        var m = CGGlyph(0), char = UniChar(UInt8(ascii: "M")), advance = CGSize.zero
        CTFontGetGlyphsForCharacters(fonts[0], &char, &m, 1)
        CTFontGetAdvancesForGlyphs(fonts[0], .horizontal, &m, &advance, 1)
        cellWidth = Int(advance.width.rounded())
        thickness = max(1, Int((pixelSize / 14).rounded()))
        let ascent = CTFontGetAscent(fonts[0]), descent = CTFontGetDescent(fonts[0])
        cellHeight = Int(max(pixelSize * 1.42, ascent + descent).rounded())  // the lab's line height, more for tall fonts
        baseline = Int(((CGFloat(cellHeight) - ascent - descent) / 2 + ascent).rounded())

        func texture(_ format: MTLPixelFormat, _ side: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
            d.usage = .shaderRead
            return device.makeTexture(descriptor: d)!
        }
        mono = texture(.r8Unorm, sides.mono)
        color = texture(.bgra8Unorm, sides.color)
        rain = Self.rainCharacters.map { rasterize(Key(glyph: $0, style: 0, mirrored: true), String(Character(Unicode.Scalar($0)!)), tiles: 1)! }
    }

    /// Regular, bold, italic and both, of an installed family. The bundled font stands in for nil or one that is gone.
    static func faces(of family: String?, size: CGFloat) -> [CTFont] {
        let bundled = ["Regular", "Bold", "Italic", "BoldItalic"].map { face in
            let url = resource("Fonts/UDEVGothic35NF-\(face).ttf")
            guard let found = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first else {
                fatalError("missing font \(url.path)")
            }
            return CTFontCreateWithFontDescriptor(found, size, nil)
        }
        func installed(_ traits: NSFontTraitMask) -> NSFont? {
            family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: traits, weight: traits.contains(.boldFontMask) ? 9 : 5, size: size) }
        }
        guard let regular = installed([]) else { return bundled }
        return zip([[], .boldFontMask, .italicFontMask, [.boldFontMask, .italicFontMask]] as [NSFontTraitMask], bundled).map { traits, spare in
            // Few fonts have the rain's half-width katakana.
            let fallback = CTFontDescriptorCreateWithAttributes([kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(spare)]] as CFDictionary)
            return CTFontCreateCopyWithAttributes(installed(traits) ?? regular, size, nil, fallback)
        }
    }

    /// An empty atlas with more room, or nil if this is as large as they get.
    func larger() -> GlyphAtlas? {
        guard sides.mono < 8192 else { return nil }
        return GlyphAtlas(device: mono.device, family: family, pixelSize: pixelSize, sides: (sides.mono * 2, sides.color * 2))
    }

    /// The tile for what a cell shows, or nil when the atlas is full.
    func slot(for glyph: MatrixCore.GlyphID, flags: Cell.Flags, text: () -> String) -> UInt32? {
        guard glyph != 0 else { return 0 }
        let key = Key(glyph: glyph, style: (flags.contains(.bold) ? 1 : 0) + (flags.contains(.italic) ? 2 : 0))
        let base: UInt32
        if let known = slots[key] { base = known } else {
            guard let new = rasterize(key, text(), tiles: flags.isDisjoint(with: [.wide, .wideTail]) ? 1 : 2) else { return nil }
            slots[key] = new
            base = new
        }
        return base != 0 && flags.contains(.wideTail) ? base + 1 : base
    }

    private func rasterize(_ key: Key, _ text: String, tiles: Int) -> UInt32? {
        let font = fonts[key.style]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let isColor = (CTLineGetGlyphRuns(line) as! [CTRun]).contains { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            return CTFontGetSymbolicTraits(attributes[kCTFontAttributeName] as! CTFont).contains(.traitColorGlyphs)
        }

        let texture = isColor ? color : mono
        let perRow = texture.width / cellWidth
        var index = isColor ? next.color : next.mono
        if index % perRow + tiles > perRow { index += perRow - index % perRow }  // keep both halves on one row
        guard index / perRow < texture.height / cellHeight else { return nil }
        if isColor { next.color = index + tiles } else { next.mono = index + tiles }

        let width = cellWidth * tiles, bytesPerPixel = isColor ? 4 : 1
        var pixels = [UInt8](repeating: 0, count: width * cellHeight * bytesPerPixel)
        pixels.withUnsafeMutableBytes { raw in
            let g = isColor
                ? CGContext(data: raw.baseAddress, width: width, height: cellHeight, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                : CGContext(data: raw.baseAddress, width: width, height: cellHeight, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
            g.setFillColor(gray: 1, alpha: 1)
            g.setStrokeColor(gray: 1, alpha: 1)
            if BoxDrawing.draw(key.glyph, in: g, width: width, height: cellHeight) { return }
            g.setShouldSmoothFonts(false)
            let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
            let scale = min(1, CGFloat(width) / max(natural, 1))  // fallback fonts can be wider than our cells
            if key.mirrored {
                g.translateBy(x: CGFloat(width), y: 0)
                g.scaleBy(x: -1, y: 1)
            }
            let bottom = CGFloat(cellHeight - baseline)
            g.translateBy(x: ((CGFloat(width) - natural * scale) / 2).rounded(.down), y: bottom)
            g.scaleBy(x: scale, y: scale)
            g.textPosition = .zero
            CTLineDraw(line, g)
        }
        texture.replace(region: MTLRegionMake2D(index % perRow * cellWidth, index / perRow * cellHeight, width, cellHeight),
                        mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * bytesPerPixel)
        return UInt32(index % perRow) | UInt32(index / perRow) << 12 | (isColor ? Self.colorBit : 0)
    }
}
