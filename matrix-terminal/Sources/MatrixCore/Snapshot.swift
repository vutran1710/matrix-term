// An immutable picture of one terminal at one moment: all the renderer ever sees.
// Terminal.swift fills it in; colours are already resolved (inverse, dim, defaults) here.
import Foundation
import GhosttyVt

public struct RGB: Equatable, Hashable, Sendable {
    public var r, g, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { (self.r, self.g, self.b) = (r, g, b) }
    init(_ c: GhosttyColorRgb) { self.init(c.r, c.g, c.b) }
    var c: GhosttyColorRgb { GhosttyColorRgb(r: r, g: g, b: b) }
    public func mixed(with o: RGB, _ t: Double) -> RGB {
        func m(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * t).rounded()) }
        return RGB(m(r, o.r), m(g, o.g), m(b, o.b))
    }
}

/// What a cell shows. Values below `clusterBase` are a code point; above it, an index into `Snapshot.clusters`.
public typealias GlyphID = UInt32
public let clusterBase: GlyphID = 0x11_0000

public struct Cell: Equatable, Sendable {
    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }
        public static let bold = Flags(rawValue: 1 << 0)
        public static let italic = Flags(rawValue: 1 << 1)
        public static let strikethrough = Flags(rawValue: 1 << 2)
        public static let overline = Flags(rawValue: 1 << 3)
        public static let wide = Flags(rawValue: 1 << 4)
        /// Right half of a wide character; it repeats the glyph of the cell to its left.
        public static let wideTail = Flags(rawValue: 1 << 5)
        public static let selected = Flags(rawValue: 1 << 6)
    }
    /// Raw values match SGR 4:n.
    public enum Underline: UInt8, Sendable { case none, single, double, curly, dotted, dashed }

    public var glyph: GlyphID = 0
    public var fg: RGB
    /// nil means the terminal's own background.
    public var bg: RGB?
    public var underlineColor: RGB
    public var underline: Underline = .none
    public var flags: Flags = []
}

public struct Cursor: Equatable, Sendable {
    public enum Shape: Sendable { case bar, block, underline, hollow }
    public var x, y: Int
    public var shape: Shape
    public var color: RGB
}

/// Stays with a row as it scrolls, so movement can be told from rewriting.
public struct RowID: Hashable, Sendable {
    public var a, b: UInt64
    public init(_ a: UInt64, _ b: UInt64 = 0) { (self.a, self.b) = (a, b) }
}

public struct Snapshot: Sendable {
    public var cols = 0, rows = 0
    public var cells: [Cell] = []
    public var rowIDs: [RowID] = []
    public var clusters: [String] = []
    /// nil while hidden by the program or scrolled out of view.
    public var cursor: Cursor?
    public var background = Theme.background
    public var foreground = Theme.foreground
    public var alternateScreen = false
    /// Lines of history above the visible part, and the total including it.
    public var scrollOffset = 0, scrollTotal = 0

    public init() {}

    public func text(of glyph: GlyphID) -> String {
        glyph >= clusterBase ? clusters[Int(glyph - clusterBase)]
            : Unicode.Scalar(glyph).map { String(Character($0)) } ?? "\u{FFFD}"
    }

    /// Shows text an input method is still composing, on top of the cells at the cursor.
    public mutating func overlay(composing text: String) {
        guard let at = cursor, !text.isEmpty else { return }
        var x = at.x, y = at.y
        for ch in text {
            let scalars = ch.unicodeScalars.map(\.value)
            var width: UInt8 = 0
            _ = ghostty_unicode_grapheme_width(scalars, scalars.count, &width)
            let w = max(1, Int(width))
            if x + w > cols { (x, y) = (0, y + 1) }
            guard y < rows else { break }
            var cell = Cell(fg: foreground, bg: background, underlineColor: foreground, underline: .single)
            if scalars.count == 1 { cell.glyph = scalars[0] } else {
                cell.glyph = clusterBase + GlyphID(clusters.count)
                clusters.append(String(ch))
            }
            if w == 2 { cell.flags = .wide }
            cells[y * cols + x] = cell
            if w == 2 {
                cell.flags = .wideTail
                cells[y * cols + x + 1] = cell
            }
            x += w
        }
        cursor?.x = min(x, cols - 1)
        cursor?.y = min(y, rows - 1)
    }
}

public enum Theme {
    // The lab's background and base green (`bg` and PAL[0]).
    public static let background = RGB(2, 7, 5)
    public static let foreground = RGB(77, 219, 128)
    public static let cursor = RGB(160, 255, 199)
}
