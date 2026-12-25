// What a program writes becomes the right cells: colours, styles, Unicode, reflow and held frames.
@testable import MatrixCore
import Testing

private func screen(_ bytes: String, cols: Int = 20, rows: Int = 4) -> Snapshot {
    let t = Terminal(size: GridSize(cols: cols, rows: rows))
    t.write(bytes)
    return t.snapshot()
}

private func lines(_ s: Snapshot) -> [String] {
    (0..<s.rows).map { y in
        var line = ""
        for cell in s.cells[y * s.cols..<(y + 1) * s.cols] where !cell.flags.contains(.wideTail) {
            line += cell.glyph == 0 ? " " : s.text(of: cell.glyph)
        }
        while line.last == " " { line.removeLast() }
        return line
    }
}

@Suite struct SnapshotTests {
    @Test(arguments: [
        ("38;2;1;2;3", RGB(1, 2, 3), nil),
        ("48;2;9;8;7", Theme.foreground, RGB(9, 8, 7)),
        ("38;5;196", RGB(255, 0, 0), nil),
        ("48;5;21", Theme.foreground, RGB(0, 0, 255)),
        ("38;5;16;48;5;231", RGB(0, 0, 0), RGB(255, 255, 255)),
        ("7", Theme.background, Theme.foreground),
        ("38;2;1;2;3;48;2;9;8;7;7", RGB(9, 8, 7), RGB(1, 2, 3)),
        ("0", Theme.foreground, nil),
    ] as [(String, RGB, RGB?)])
    func colours(sgr: String, fg: RGB, bg: RGB?) {
        let cell = screen("\u{1b}[\(sgr)mx").cells[0]
        #expect(cell.fg == fg)
        #expect(cell.bg == bg)
    }

    @Test func sixteenColourCodesUseThePalette() {
        #expect(screen("\u{1b}[31mx").cells[0].fg == screen("\u{1b}[38;5;1mx").cells[0].fg)
        #expect(screen("\u{1b}[92mx").cells[0].fg == screen("\u{1b}[38;5;10mx").cells[0].fg)
        #expect(screen("\u{1b}[44mx").cells[0].bg == screen("\u{1b}[48;5;4mx").cells[0].bg)
    }

    @Test(arguments: [
        ("1", .bold, .none),
        ("3", .italic, .none),
        ("9", .strikethrough, .none),
        ("1;3", [.bold, .italic], .none),
        ("4", [], .single),
        ("21", [], .double),
        ("4:3", [], .curly),
    ] as [(String, Cell.Flags, Cell.Underline)])
    func styles(sgr: String, flags: Cell.Flags, underline: Cell.Underline) {
        let cell = screen("\u{1b}[\(sgr)mx").cells[0]
        #expect(cell.flags == flags)
        #expect(cell.underline == underline)
    }

    @Test func dimTextMovesTowardsTheBackground() {
        let cell = screen("\u{1b}[2;38;2;200;200;200;48;2;0;0;0mx").cells[0]
        #expect(cell.fg == RGB(110, 110, 110))
    }

    @Test(arguments: [
        ("ệ", 1),  // one code point
        ("e\u{302}\u{323}", 1),  // the same letter as a base and two combining marks
        ("語", 2),
        ("🙂", 2),
        ("👨‍👩‍👧", 2),
        ("🇻🇳", 2),
        ("ｱ", 1),
    ])
    func charactersKeepTheirWidth(text: String, width: Int) {
        let s = screen(text + "|")
        #expect(s.text(of: s.cells[0].glyph).unicodeScalars.elementsEqual(text.unicodeScalars))
        #expect(s.cells[0].flags.contains(.wide) == (width == 2))
        #expect(s.cells[1].flags.contains(.wideTail) == (width == 2))
        #expect(s.text(of: s.cells[width].glyph) == "|")
    }

    @Test func resizingReflowsWrappedLines() {
        let t = Terminal(size: GridSize(cols: 10, rows: 4))
        t.write("Tiếng Việt đẹp")
        #expect(lines(t.snapshot())[..<2] == ["Tiếng Việt", " đẹp"])
        t.resize(GridSize(cols: 20, rows: 4))
        #expect(lines(t.snapshot())[0] == "Tiếng Việt đẹp")
        t.resize(GridSize(cols: 5, rows: 4))
        #expect(lines(t.snapshot())[0] == "Tiếng")
    }

    @Test func compressedHistoryReadsTheSame() {
        let t = Terminal(size: GridSize(cols: 20, rows: 4))
        t.write((1...20000).map { "line \($0)" }.joined(separator: "\r\n"))
        while t.compressHistory() {}
        _ = t.scroll(lines: -100_000, at: GridPoint(x: 0, y: 0), mods: 0)
        #expect(lines(t.snapshot()) == ["line 1", "line 2", "line 3", "line 4"])
    }

    @Test func heldScreenKeepsTheLastFinishedFrame() {
        let t = Terminal(size: GridSize(cols: 20, rows: 2))
        t.write("old\u{1b}[?2026h\u{1b}[2J\u{1b}[Hhalf")
        #expect(lines(t.snapshot())[0] == "old")
        t.write(" done\u{1b}[?2026l")
        #expect(lines(t.snapshot())[0] == "half done")
    }
}
