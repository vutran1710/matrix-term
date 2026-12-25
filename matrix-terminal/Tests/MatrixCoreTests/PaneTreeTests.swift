// Splitting and closing panes keeps every cell of the window in exactly one place.
@testable import MatrixCore
import Testing

private let window = CellRect(x: 0, y: 0, width: 81, height: 25)
private let nested = PaneTree.pane(1).splitting(1, .right, adding: 2).splitting(2, .down, adding: 3)

@Suite struct PaneTreeTests {
    @Test(arguments: [.pane(1), nested, nested.splitting(1, .down, adding: 4)] as [PaneTree])
    func everyCellBelongsToOnePaneOrLine(tree: PaneTree) {
        let (panes, lines) = tree.layout(in: window)
        let parts = Array(panes.values) + lines
        for y in 0..<window.height {
            for x in 0..<window.width { #expect(parts.count { $0.contains(x: x, y: y) } == 1) }
        }
    }

    @Test func splitsHalveTheSpace() {
        let panes = nested.layout(in: window).panes
        #expect(panes[1] == CellRect(x: 0, y: 0, width: 40, height: 25))
        #expect(panes[2] == CellRect(x: 41, y: 0, width: 40, height: 12))
        #expect(panes[3] == CellRect(x: 41, y: 13, width: 40, height: 12))
    }

    @Test(arguments: [(3, [1, 2]), (1, [2, 3]), (9, [1, 2, 3])])
    func closingAPaneGivesItsSpaceToTheNeighbour(id: Int, left: [Int]) {
        #expect(nested.removing(id)?.ids == left)
    }

    @Test func closingTheLastPaneLeavesNothing() {
        #expect(PaneTree.pane(1).removing(1) == nil)
    }
}

@Suite struct SearchTests {
    @Test func walksFromTheNewestMatchAndWraps() {
        let t = Terminal(size: GridSize(cols: 20, rows: 3))
        t.write("Error one\r\nfine\r\nfine\r\nfine\r\nerror two\r\n")
        #expect(t.search("error", backwards: false) == .init(index: 1, count: 2))
        #expect(t.selectedText == "error")
        #expect(t.search("error", backwards: false) == .init(index: 2, count: 2))
        #expect(t.selectedText == "Error")
        #expect(t.search("error", backwards: false).index == 1)
        #expect(t.search("absent", backwards: false) == .init(index: 0, count: 0))
        #expect(t.selectedText == nil)
    }
}
