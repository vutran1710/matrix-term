// The heart of the look: every cell remembers what it showed before and when it changed, and the shader
// works out the rest from the time. This file decides which cells changed, how, and what merely moved.
import Foundation

public struct AnimatedCell: Equatable, Sendable {
    /// Raw values are read by the shader.
    public enum Mode: UInt8, Sendable {
        /// The new glyph is up at once, with an afterglow.
        case typed
        /// Scrambles through code glyphs, then settles.
        case decode
        /// A falling front passes, then the new glyph shows.
        case wipe
        /// Like `decode`, but the old glyph is not shown.
        case fresh
    }

    public var now: Cell
    public var was: Cell
    public var mode: Mode = .typed
    public var start = -1000.0
    public var duration = 0.001
    public var heat = 0.0
    /// When the glyph last changed, whatever the effect.
    public var changed = -1000.0

    init(blank: Cell) { (now, was) = (blank, blank) }
}

public struct CellGrid: Sendable {
    /// Rows kept above the visible ones, so a smooth scroll has something to show there.
    public static let overscan = 3
    /// More new lines than this in one step and effects only get in the way.
    static let heavyLines = 12
    /// A cell that changes again this soon is being repainted by a program, not written.
    static let settle = 0.15

    public enum Cause: Equatable, Sendable {
        case typing, output
        /// The app drew this itself. Changes show at once, except in one row that decodes.
        case drawing(decoding: Int)
    }

    public struct Change: Equatable, Sendable {
        /// Lines the content moved up; negative when it moved down.
        public var scrolled = 0
        /// Whether that movement may be eased. False for floods, jumps and full-screen programs.
        public var smooth = false
    }

    public private(set) var cols = 0, rows = 0
    /// `overscan` rows, then the visible ones.
    public private(set) var cells: [AnimatedCell] = []
    /// How many characters a program wrote with the last update. Typing, repaints, full-screen programs and old text
    /// that only comes back into view do not count.
    public private(set) var written = 0
    /// Whether some of it stands on a line that was empty. A clock or a counter only changes a line that is there.
    public private(set) var startsLine = false
    /// Nothing in the grid moves after this time.
    public private(set) var activeUntil = 0.0

    private var ids: [RowID] = []
    private var offset = 0, total = 0
    private var alternate = false
    private var freshUntil = -1.0

    /// How long rain falls over the grid before its first text, in milliseconds.
    private let opening: Double

    public init(opening: Double = 0) { self.opening = opening }

    public subscript(x: Int, y: Int) -> AnimatedCell { cells[(y + Self.overscan) * cols + x] }

    // MARK: Changes

    /// Takes over a new picture of the terminal at time `t`.
    public mutating func update(_ s: Snapshot, at t: Double, motion: Motion, cause: Cause) -> Change {
        let first = cells.isEmpty, resized = s.cols != cols || s.rows != rows, switched = s.alternateScreen != alternate
        var change = Change(), instant = resized || switched || s.alternateScreen
        var isNews = cause == .output && !instant, isFlood = false
        (written, startsLine) = (0, false)
        if resized {
            (cols, rows) = (s.cols, s.rows)
            cells = Array(repeating: AnimatedCell(blank: Cell(fg: s.foreground, underlineColor: s.foreground)), count: cols * (rows + Self.overscan))
        } else if !switched {
            let moved = move(to: s)
            change = moved.change
            // Looking back through history shows old text, and old text does not arrive again.
            let isOld = s.scrollTotal == total && s.scrollOffset != offset
            isFlood = moved.isJump || abs(change.scrolled) > Self.heavyLines
            isNews = isNews && !isOld
            instant = instant || isFlood || isOld
            change.smooth = change.scrolled != 0 && !s.alternateScreen && !moved.isJump && abs(change.scrolled) <= Self.heavyLines
        }
        (ids, offset, total, alternate) = (s.rowIDs, s.scrollOffset, s.scrollTotal, s.alternateScreen)
        if first, opening > 0 {
            open(at: t)
            instant = false
        }

        for y in 0..<rows {
            let start = (y + Self.overscan) * cols, wasEmpty = isNews && cells[start..<start + cols].allSatisfy { $0.now.glyph == 0 }
            for x in 0..<cols {
                let i = start + x, new = s.cells[y * cols + x]
                if new == cells[i].now { continue }
                if isNews, new.glyph != 0, new.glyph != cells[i].now.glyph, isFlood || t - cells[i].changed >= Self.settle {
                    written += 1
                    startsLine = startsLine || wasEmpty
                }
                let typed = switch cause {
                case .typing: y == s.cursor?.y
                case .output: false
                case .drawing(let row): y != row
                }
                put(new, at: i, x: x, y: y, time: t, effect: instant ? .cut : typed ? .type : t < freshUntil ? .fresh : .decode, motion)
            }
        }
        return change
    }

    /// Lets all text go. The shader makes the old glyphs fall; what the shell writes next decodes in behind them.
    public mutating func clear(at t: Double, motion: Motion) {
        guard motion.clear > 0, !cells.isEmpty else { return }
        freshUntil = t + motion.clear / 1000
        for y in 0..<rows {
            for x in 0..<cols {
                let i = (y + Self.overscan) * cols + x
                cells[i].was = cells[i].now
                cells[i].now.glyph = 0
                cells[i].now.bg = nil
                cells[i].now.underline = .none
                cells[i].now.flags = []
                time(i, x: x, y: y, t, .fresh, motion)
            }
        }
    }

    private enum Effect { case cut, type, decode, fresh }

    private mutating func put(_ new: Cell, at i: Int, x: Int, y: Int, time t: Double, effect: Effect, _ motion: Motion) {
        let shape: Cell.Flags = [.bold, .italic, .wide, .wideTail]
        let old = cells[i]
        cells[i].now = new
        // A change of colour alone is a highlight or a shimmer. It takes effect at once and leaves the clock alone.
        guard new.glyph != old.now.glyph || new.flags.intersection(shape) != old.now.flags.intersection(shape) else { return }
        // The front of a wipe has not passed here yet: it will reveal the new text when it does.
        if old.mode == .wipe, t < old.start + old.duration * 0.3, effect != .type { return }
        if effect != .fresh { cells[i].was = old.now }
        time(i, x: x, y: y, t, effect == .decode && t - old.changed < Self.settle ? .cut : effect, motion)
        cells[i].changed = t
    }

    private mutating func time(_ i: Int, x: Int, y: Int, _ t: Double, _ effect: Effect, _ m: Motion) {
        // Both halves of a wide character have to run on one clock.
        let x = cells[i].now.flags.contains(.wideTail) ? x - 1 : x
        let decode = m.decode / 1000, sweep = Double(x) * m.stagger / 1000
        switch effect {
        case .type where m.flash > 0: set(i, .typed, t, m.flash / 1000, 1)
        case .decode where m.decode > 0: set(i, .decode, t + sweep + noise(x, y, t) * decode / 3, decode, 1)
        case .fresh where m.decode > 0: set(i, .fresh, t + m.clear / 4000 + sweep, decode, 1)
        default: set(i, .typed, t, 0.001, 0)
        }
    }

    private mutating func set(_ i: Int, _ mode: AnimatedCell.Mode, _ start: Double, _ duration: Double, _ heat: Double) {
        cells[i].mode = mode
        (cells[i].start, cells[i].duration, cells[i].heat) = (start, duration, heat)
        activeUntil = max(activeUntil, start + duration * 3.5)
    }

    /// Rain falls over the empty grid and leaves the first prompt behind.
    private mutating func open(at t: Double) {
        let d = opening / 1000
        for y in 0..<rows {
            for x in 0..<cols {
                set((y + Self.overscan) * cols + x, .wipe, t + d * (0.34 * noise(x, 0, 0) + 0.36 * Double(y) / Double(rows)), d * 0.3, 1)
            }
        }
    }

    private func noise(_ x: Int, _ y: Int, _ t: Double) -> Double {
        let v = sin(Double(x) * 91.7 + Double(y) * 47.3 + t * 13.1) * 43758.5
        return v - v.rounded(.down)
    }

    // MARK: Movement

    /// Carries every row's animation to where the row is now.
    private mutating func move(to s: Snapshot) -> (change: Change, isJump: Bool) {
        let before = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sources = s.rowIDs.map { before[$0] }
        var votes: [Int: Int] = [:]
        for (y, from) in sources.enumerated() { if let from { votes[from - y, default: 0] += 1 } }
        guard let n = votes.max(by: { ($0.value, -abs($0.key)) < ($1.value, -abs($1.key)) })?.key else {
            return (Change(), true)
        }
        guard n != 0 else { return (Change(), false) }

        let old = cells, blank = AnimatedCell(blank: Cell(fg: s.foreground, underlineColor: s.foreground))
        for y in -Self.overscan..<rows {
            // A row the program holds in place, such as a status line, keeps its own animation.
            let from = (y >= 0 ? sources[y] : nil) ?? y + n
            let to = (y + Self.overscan) * cols
            if from >= -Self.overscan, from < rows {
                let at = (from + Self.overscan) * cols
                cells.replaceSubrange(to..<to + cols, with: old[at..<at + cols])
            } else {
                cells.replaceSubrange(to..<to + cols, with: repeatElement(blank, count: cols))
            }
        }
        return (Change(scrolled: n), false)
    }
}
