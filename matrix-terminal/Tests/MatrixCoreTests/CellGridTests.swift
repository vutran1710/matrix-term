// Which cells animate and how: only real changes do, movement carries animations along, and
// repaints, floods and full-screen programs stay calm.
@testable import MatrixCore
import Testing

private let motion = Motion(zone: 0, rglow: 0, drip: 0, bind: 0, boot: 0, flash: 400, glide: 0, decode: 200, stagger: 0, scroll: 100, tab: 0, split: 0,
                            clear: 800, err: 0, idle: 0, rain: 0, react: 0, glow: 0)

/// Row ids default to the line number, as if nothing had scrolled.
private func screen(_ lines: [String], ids: [Int]? = nil, cursorRow: Int = 0, alternate: Bool = false, fg: RGB = Theme.foreground) -> Snapshot {
    var s = Snapshot()
    (s.cols, s.rows, s.alternateScreen) = (8, lines.count, alternate)
    s.rowIDs = (ids ?? Array(1...lines.count)).map { RowID(UInt64($0)) }
    s.cursor = Cursor(x: 0, y: cursorRow, shape: .block, color: fg)
    s.scrollOffset = (ids ?? [1])[0]
    s.scrollTotal = s.scrollOffset + lines.count
    for line in lines {
        let glyphs = line.unicodeScalars.map { $0 == " " ? 0 : $0.value }
        s.cells += (0..<8).map { Cell(glyph: $0 < glyphs.count ? glyphs[$0] : 0, fg: fg, underlineColor: fg) }
    }
    return s
}

private func char(_ c: Cell) -> String { c.glyph == 0 ? " " : String(Unicode.Scalar(c.glyph)!) }

private func grid(showing s: Snapshot, at t: Double = 0) -> CellGrid {
    var g = CellGrid()
    _ = g.update(s, at: t, motion: motion, cause: .output)
    return g
}

@Suite struct CellDiffTests {
    @Test func repaintingTheSameTextChangesNothing() {
        var g = grid(showing: screen(["abc"]))
        let before = g.cells
        _ = g.update(screen(["abc"]), at: 5, motion: motion, cause: .output)
        #expect(g.cells == before)
    }

    @Test(arguments: [(.output, .decode), (.typing, .typed)] as [(CellGrid.Cause, AnimatedCell.Mode)])
    func newGlyphRemembersTheOldOneAndStartsItsClock(cause: CellGrid.Cause, mode: AnimatedCell.Mode) {
        var g = grid(showing: screen(["abc"]))
        _ = g.update(screen(["axc"]), at: 5, motion: motion, cause: cause)
        #expect(char(g[1, 0].now) == "x")
        #expect(char(g[1, 0].was) == "b")
        #expect(g[1, 0].mode == mode)
        #expect((5...5.1).contains(g[1, 0].start))
        #expect(g[0, 0].start < 5)
    }

    @Test func onlyNewOutputCountsAsWritten() {
        var g = grid(showing: screen(["abc", ""]))
        func written(_ s: Snapshot, at t: Double, _ cause: CellGrid.Cause = .output) -> Int {
            _ = g.update(s, at: t, motion: motion, cause: cause)
            return g.written
        }
        #expect(written(screen(["abc", "hello"]), at: 5) == 5)
        #expect(written(screen(["abc", "hello"]), at: 6) == 0)
        #expect(written(screen(["abc", "hellox"]), at: 7, .typing) == 0)
        #expect(written(screen(["abc", ""]), at: 8) == 0)  // text that goes
        #expect(written(screen(["abc", "|"]), at: 9) == 1 && g.startsLine)
        #expect(written(screen(["abc", "/"]), at: 9.1) == 0)  // a spinner
        #expect(written(screen(["abc", "-"]), at: 10) == 1 && !g.startsLine)  // a slow one
        #expect(written(screen(["one", "two"], ids: [50, 51]), at: 12) == 6)  // a flood, although it is not animated
        #expect(written(screen(["vim", "vim"], ids: [50, 51], alternate: true), at: 14) == 0)
    }

    @Test func cellChangingAgainQuicklyDoesNotScramble() {
        var g = grid(showing: screen(["|"]))
        _ = g.update(screen(["/"]), at: 5, motion: motion, cause: .output)
        #expect(g[0, 0].mode == .decode)
        for (i, c) in ["-", "+", "|"].enumerated() {
            _ = g.update(screen([c]), at: 5.1 + Double(i) * 0.1, motion: motion, cause: .output)
            #expect(char(g[0, 0].now) == c)
            #expect(g[0, 0].mode == .typed && g[0, 0].heat == 0)
        }
    }

    @Test func colourChangesTakeEffectAtOnce() {
        var g = grid(showing: screen(["abc"]))
        let start = g[0, 0].start
        _ = g.update(screen(["abc"], fg: RGB(255, 0, 0)), at: 5, motion: motion, cause: .output)
        #expect(g[0, 0].now.fg == RGB(255, 0, 0))
        #expect(g[0, 0].start == start)
    }

    @Test func textAfterAClearHidesTheOldGlyph() {
        var g = grid(showing: screen(["old"]))
        g.clear(at: 5, motion: motion)
        _ = g.update(screen(["new"]), at: 5.05, motion: motion, cause: .output)
        #expect(g[0, 0].mode == .fresh)
        #expect(char(g[0, 0].now) == "n")
        #expect(char(g[0, 0].was) == "o")  // still there to fall
    }

    @Test func fullScreenProgramsDrawWithoutEffects() {
        var g = grid(showing: screen(["abc"], alternate: true))
        _ = g.update(screen(["xyz"], alternate: true), at: 5, motion: motion, cause: .output)
        #expect(char(g[0, 0].now) == "x")
        #expect(g[0, 0].heat == 0)
    }

    @Test(arguments: [(12, true), (13, false)])
    func floodsDrawWithoutEffects(lines: Int, animated: Bool) {
        let text = { (from: Int) in (from..<from + 20).map { "l\($0)" } }
        var g = grid(showing: screen(text(10), ids: Array(10..<30)))
        let change = g.update(screen(text(10 + lines), ids: Array(10 + lines..<30 + lines)), at: 5, motion: motion, cause: .output)
        #expect(change == .init(scrolled: lines, smooth: animated))
        #expect((g[0, 19].mode == .decode) == animated)
    }
}

@Suite struct ScrollShiftTests {
    @Test(arguments: [
        (["b", "c", "d"], [2, 3, 4], 1, 0),  // up: the row that was second is now first
        (["z", "a", "b"], [0, 1, 2], -1, 2),  // down
    ])
    func rowsCarryTheirAnimation(lines: [String], ids: [Int], scrolled: Int, y: Int) {
        var g = grid(showing: screen(["a", "x", "c"]))
        _ = g.update(screen(["a", "b", "c"]), at: 5, motion: motion, cause: .output)
        let running = g[0, 1]
        let change = g.update(screen(lines, ids: ids), at: 5.02, motion: motion, cause: .output)
        #expect(change.scrolled == scrolled)
        #expect(g[0, y] == running)
    }

    @Test func rowHeldInPlaceKeepsItsState() {
        var g = grid(showing: screen(["a", "b", "c", "bar"]))
        let bar = g[0, 3]
        _ = g.update(screen(["b", "c", "d", "bar"], ids: [2, 3, 5, 4]), at: 5, motion: motion, cause: .output)
        #expect(g[0, 3] == bar)
    }

    @Test func rowsJustOffScreenAreKept() {
        var g = grid(showing: screen(["a", "b", "c", "d"]))
        _ = g.update(screen(["c", "d", "e", "f"], ids: [3, 4, 5, 6]), at: 5, motion: motion, cause: .output)
        #expect((-2..<4).map { char(g[0, $0].now) } == ["a", "b", "c", "d", "e", "f"])
    }

    @Test func jumpBeyondTheScreenDrawsWithoutEffects() {
        var g = grid(showing: screen(["a", "b"]))
        let change = g.update(screen(["y", "z"], ids: [50, 51]), at: 5, motion: motion, cause: .output)
        #expect(!change.smooth)
        #expect(char(g[0, 0].now) == "y")
        #expect(g[0, 0].heat == 0)
    }
}
