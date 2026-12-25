// How one tab is divided into panes: a tree of splits, and the cells each pane and dividing line gets.
import Foundation

public struct CellRect: Equatable, Sendable {
    public var x, y, width, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }

    public func contains(x: Int, y: Int) -> Bool {
        x >= self.x && y >= self.y && x < self.x + width && y < self.y + height
    }
}

public indirect enum PaneTree: Equatable, Sendable {
    public enum Direction: Sendable { case right, down }

    case pane(Int)
    case split(Direction, PaneTree, PaneTree)

    /// Pane ids in reading order.
    public var ids: [Int] {
        switch self {
        case .pane(let id): [id]
        case .split(_, let a, let b): a.ids + b.ids
        }
    }

    /// Shares the space out, leaving one row or column between neighbours for the dividing line.
    public func layout(in r: CellRect) -> (panes: [Int: CellRect], lines: [CellRect]) {
        switch self {
        case .pane(let id): return ([id: r], [])
        case .split(let direction, let a, let b):
            let first, line, second: CellRect
            if direction == .right {
                let w = max(0, r.width - 1) / 2
                first = CellRect(x: r.x, y: r.y, width: w, height: r.height)
                line = CellRect(x: r.x + w, y: r.y, width: 1, height: r.height)
                second = CellRect(x: r.x + w + 1, y: r.y, width: r.width - w - 1, height: r.height)
            } else {
                let h = max(0, r.height - 1) / 2
                first = CellRect(x: r.x, y: r.y, width: r.width, height: h)
                line = CellRect(x: r.x, y: r.y + h, width: r.width, height: 1)
                second = CellRect(x: r.x, y: r.y + h + 1, width: r.width, height: r.height - h - 1)
            }
            let (one, two) = (a.layout(in: first), b.layout(in: second))
            return (one.panes.merging(two.panes) { a, _ in a }, [line] + one.lines + two.lines)
        }
    }

    public func splitting(_ id: Int, _ direction: Direction, adding new: Int) -> PaneTree {
        switch self {
        case .pane(id): .split(direction, self, .pane(new))
        case .pane: self
        case .split(let d, let a, let b): .split(d, a.splitting(id, direction, adding: new), b.splitting(id, direction, adding: new))
        }
    }

    /// The tree without a pane; its neighbour takes over the space. nil when it was the last one.
    public func removing(_ id: Int) -> PaneTree? {
        switch self {
        case .pane(id): return nil
        case .pane: return self
        case .split(let d, let a, let b):
            guard let a = a.removing(id) else { return b }
            guard let b = b.removing(id) else { return a }
            return .split(d, a, b)
        }
    }
}
