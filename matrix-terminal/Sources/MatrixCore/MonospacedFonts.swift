// Which installed fonts can fill a grid. Drawing with them is GlyphAtlas's job.
import AppKit

/// Families whose printable ASCII characters all have the same width. Measured, because many such fonts do not
/// carry the system's fixed-pitch mark.
public func monospacedFamilies() -> [String] {
    NSFontManager.shared.availableFontFamilies.filter { family in
        guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 100) else { return false }
        let characters = (33...126).map { UniChar($0) }
        var glyphs = [CGGlyph](repeating: 0, count: characters.count), widths = [CGSize](repeating: .zero, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else { return false }
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &widths, characters.count)
        return widths[0].width > 0 && widths.allSatisfy { abs($0.width - widths[0].width) < 0.01 }
    }
}
