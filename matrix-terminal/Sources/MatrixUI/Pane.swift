// One shell on screen: its session, its animated cells, and the movement that belongs to it alone,
// such as smooth scrolling, the gliding cursor and falling text after a clear.
import Foundation
import MatrixCore

final class Pane {
    let id: Int
    let session: TerminalSession
    var title = ""
    /// The cells of the window this pane covers.
    var area = CellRect(x: 0, y: 0, width: 0, height: 0)

    /// The newest picture as the session sent it.
    var latest: Snapshot?
    /// The same, with any text still being composed on top.
    private(set) var shown = Snapshot()
    private(set) var grid: CellGrid
    /// Grows with every change to the grid, so the renderer knows when to upload it again.
    private(set) var version = 0
    /// Pixels the content still has to glide, and whole rows it has moved since the start.
    private(set) var scroll = 0.0, rowsScrolled = 0.0
    /// In pixels from the pane's corner.
    private(set) var cursorHead = SIMD2(0.0, 0.0), cursorTail = SIMD2(0.0, 0.0)
    private(set) var focus = 0.0
    private var cursorTarget: SIMD2<Double>?
    private var clearedAt = -100.0, failedAt = -100.0

    init(id: Int, session: TerminalSession, opening: Double) {
        (self.id, self.session) = (id, session)
        grid = CellGrid(opening: opening)
    }

    /// Returns how many lines arrived or scrolled by, and whether the cursor moved.
    func show(_ s: Snapshot, typed: Bool, time: Double, motion: Motion, cell: SIMD2<Double>) -> (lines: Int, cursorMoved: Bool) {
        let change = grid.update(s, at: time, motion: motion, cause: typed ? .typing : .output), before = shown.cursor
        shown = s
        version += 1
        if change.scrolled != 0 {
            let old = scroll, reach = Double(CellGrid.overscan) * cell.y
            scroll = change.smooth && motion.scroll > 0 ? min(max(scroll + Double(change.scrolled) * cell.y, -reach), reach) : 0
            rowsScrolled += change.smooth ? ((scroll - old) / cell.y).rounded() : 0
        }
        if let c = s.cursor {
            let to = SIMD2(Double(c.x), Double(c.y)) * cell
            if cursorTarget == nil { (cursorHead, cursorTail) = (to, to) }
            cursorTarget = to
        }
        return (abs(change.scrolled), s.cursor?.x != before?.x || s.cursor?.y != before?.y)
    }

    /// Puts the cursor where it belongs at once, for a pane that comes into view.
    func settle() {
        scroll = 0
        if let to = cursorTarget { (cursorHead, cursorTail) = (to, to) }
    }

    func clear(at time: Double, motion: Motion) {
        grid.clear(at: time, motion: motion)
        version += 1
        scroll = 0
        if motion.clear > 0 { clearedAt = time }
    }

    func fail(at time: Double) { failedAt = time }

    /// 0 to 1 while cleared text falls, else -1.
    func clearing(at time: Double, _ motion: Motion) -> Double {
        let p = motion.clear > 0 ? (time - clearedAt) / (motion.clear / 1000) : 1
        return p < 1 ? p : -1
    }

    /// Strength of the error glitch.
    func glitch(at time: Double, _ motion: Motion) -> Double {
        let left = max(0, 1 - (time - failedAt) / 0.42)
        return left * left * motion.err / 100
    }

    /// Returns whether anything here is still moving.
    func step(_ dt: Double, time: Double, motion: Motion, active: Bool) -> Bool {
        func ease(_ v: Double, _ to: Double, _ tau: Double) -> Double { tau > 0 ? to + (v - to) * exp(-dt / tau) : to }
        var moving = time < grid.activeUntil || clearing(at: time, motion) >= 0 || glitch(at: time, motion) > 0

        scroll = ease(scroll, 0, motion.scroll / 2500)
        if abs(scroll) < 0.3 { scroll = 0 } else { moving = true }

        let level = active ? 1 : 0.5
        focus = ease(focus, level, motion.split > 0 ? 0.09 : 0)
        if abs(focus - level) > 0.01 { moving = true } else { focus = level }

        guard let to = cursorTarget else { return moving }
        for i in 0..<2 {
            cursorHead[i] = ease(cursorHead[i], to[i], motion.glide / 7000)
            cursorTail[i] = ease(cursorTail[i], to[i], motion.glide / 2200)
        }
        if abs(cursorTail.x - to.x) + abs(cursorTail.y - to.y) > 0.5 { return true }
        (cursorHead, cursorTail) = (to, to)
        return moving
    }
}
