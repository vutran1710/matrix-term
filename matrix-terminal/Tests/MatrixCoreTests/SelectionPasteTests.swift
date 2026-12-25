// Copying gives back the text a person meant, and pasted text cannot act as commands to the terminal.
import Foundation
@testable import MatrixCore
import Testing

private let cell = GridSize(cols: 10, rows: 4, cellWidth: 10, cellHeight: 20)

private func terminal(_ text: String) -> Terminal {
    let t = Terminal(size: cell)
    t.write(text)
    return t
}

private func at(_ x: Double, _ y: Double) -> GridPoint { GridPoint(x: x * 10, y: y * 20 + 10) }

@Suite struct SelectionTests {
    @Test(arguments: [
        ("hey Việt ok", 5.5, 0.0, 2, "Việt"),  // double click: word
        ("hey Việt", 5.5, 0.0, 3, "hey Việt"),  // triple click: line
        ("one two three four", 1.5, 0.0, 3, "one two three four"),  // a wrapped line is one line
        ("a 日本語 b", 3.5, 0.0, 2, "日本語"),
    ])
    func clicks(text: String, x: Double, y: Double, count: Int, expected: String) {
        let t = terminal(text)
        for i in 1...count {
            t.mouseDown(at: at(x, y), time: UInt64(i) * 1_000_000, repeatInterval: 500_000_000)
            t.mouseUp()
        }
        #expect(t.selectedText == expected)
    }

    @Test(arguments: [
        ("hello you", (0.1, 0.0), (4.9, 0.0), "hello"),
        ("hello you", (4.9, 0.0), (0.1, 0.0), "hello"),  // dragging backwards
        ("one two three four", (4.1, 0.0), (2.9, 1.0), "two three"),  // no line break where it only wrapped
        ("ab\r\ncd", (0.1, 0.0), (1.9, 1.0), "ab\ncd"),
        ("日本語", (0.1, 0.0), (3.9, 0.0), "日本"),
    ] as [(String, (Double, Double), (Double, Double), String)])
    func drags(text: String, from: (Double, Double), to: (Double, Double), expected: String) {
        let t = terminal(text)
        t.mouseDown(at: at(from.0, from.1), time: 1, repeatInterval: 1)
        t.mouseDragged(to: at(to.0, to.1), rectangle: false)
        #expect(t.selectedText == expected)
    }
}

@Suite struct PasteTests {
    @Test(arguments: [
        (false, "Tiếng Việt", "Tiếng Việt"),
        (false, "a\nb", "a\rb"),
        (true, "a\nb", "\u{1b}[200~a\nb\u{1b}[201~"),
    ])
    func framing(bracketed: Bool, text: String, expected: String) {
        let t = terminal(bracketed ? "\u{1b}[?2004h" : "")
        #expect(String(decoding: t.encode(paste: text), as: UTF8.self) == expected)
    }

    @Test func embeddedEndMarkerCannotLeaveThePaste() {
        let sent = String(decoding: terminal("\u{1b}[?2004h").encode(paste: "x\u{1b}[201~rm -rf y"), as: UTF8.self)
        #expect(sent.components(separatedBy: "\u{1b}[201~").count == 2)
        #expect(sent.hasSuffix("\u{1b}[201~"))
    }
}
