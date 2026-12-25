// Everything that moves besides the cells: the clocks, rain strength, cursor glide, smooth scroll,
// key drops, zones and the idle state. Advances with time and says how often it needs drawing.
import Foundation
import MatrixCore

final class World {
    /// How soon the next frame is needed.
    enum Pace { case still, ambient, moving }

    struct KeyDrop { var x, y, start: Double }
    struct Zone { var x, y, width, height, start, life: Double }

    var motion: Motion
    private(set) var grid: CellGrid
    /// Grows with every change to the grid, so the renderer knows when to upload it again.
    private(set) var version = 0
    private(set) var time = 0.0, rainTime = 0.0, rain = 0.0, idle = 0.0
    /// Pixels the content still has to glide, and whole rows it has moved since the start.
    private(set) var scroll = 0.0, rowsScrolled = 0.0
    private(set) var cursorHead = SIMD2(0.0, 0.0), cursorTail = SIMD2(0.0, 0.0)
    private(set) var drops: [KeyDrop] = []
    private(set) var zones: [Zone] = []

    private var energy = 0.0, busyUntil = 0.0, clearedAt = -100.0, lastActivity = 0.0, nextZone = 1.5
    private var cursorTarget: SIMD2<Double>?
    private var cursorCell = SIMD2(0, 0)
    private var alternate = false

    init(motion: Motion) { (self.motion, grid) = (motion, CellGrid(opening: motion.boot)) }

    // MARK: Events

    func show(_ s: Snapshot, typed: Bool, cellHeight: Double, cellWidth: Double) {
        let change = grid.update(s, at: time, motion: motion, cause: typed ? .typing : .output)
        version += 1
        wake()
        alternate = s.alternateScreen
        if change.scrolled != 0 {
            energy = min(1, energy + 0.035 * Double(abs(change.scrolled)))
            let before = scroll, reach = Double(CellGrid.overscan) * cellHeight
            scroll = change.smooth && motion.scroll > 0 ? min(max(scroll + Double(change.scrolled) * cellHeight, -reach), reach) : 0
            rowsScrolled += change.smooth ? ((scroll - before) / cellHeight).rounded() : 0
        }
        guard let c = s.cursor else { return }
        let to = SIMD2(Double(c.x) * cellWidth, Double(c.y) * cellHeight)
        if cursorTarget == nil { (cursorHead, cursorTail) = (to, to) }
        if typed, SIMD2(c.x, c.y) != cursorCell { drop(x: c.x - 1, y: c.y) }
        cursorTarget = to
        cursorCell = SIMD2(c.x, c.y)
    }

    func wake() { lastActivity = time }

    /// Return: the whole line drips, from its end backwards.
    func submitLine() {
        guard !alternate else { return }
        let count = min(9, cursorCell.x)
        for k in 0..<count { drop(x: cursorCell.x - 1 - k * cursorCell.x / count, y: cursorCell.y, after: Double(k) * 0.018) }
    }

    func clear() {
        grid.clear(at: time, motion: motion)
        version += 1
        scroll = 0
        if motion.clear > 0 {
            clearedAt = time
            busyUntil = max(busyUntil, time + motion.clear / 1000 + 0.05)
        }
    }

    /// 0 to 1 while cleared text falls, else -1.
    var clearing: Double {
        let p = motion.clear > 0 ? (time - clearedAt) / (motion.clear / 1000) : 1
        return p < 1 ? p : -1
    }

    private func drop(x: Int, y: Int, after: Double = 0) {
        guard motion.drip > 0 else { return }
        drops.append(KeyDrop(x: Double(max(0, x)), y: Double(y) + rowsScrolled, start: time + after))
        if drops.count > 12 { drops.removeFirst() }
        busyUntil = max(busyUntil, time + after + 1.6)
    }

    /// 1 while the cursor's box is lit, 0 between blinks. It stays lit while someone types.
    var blink: Double {
        let quiet = time - lastActivity
        guard rain > 0, quiet > 0.6 else { return 1 }
        let phase = (quiet - 0.6).truncatingRemainder(dividingBy: 1.06)
        return phase < 0.5 ? min(1, max(0, (0.5 - phase) / 0.06)) : phase > 1 ? (phase - 1) / 0.06 : 0
    }

    // MARK: Time

    /// How fast the rain falls compared with the lab.
    private static let fall = 0.6

    func step(_ elapsed: Double) -> Pace {
        let dt = min(0.05, elapsed)
        time += dt
        var moving = time < busyUntil || time < grid.activeUntil
        func ease(_ v: Double, _ to: Double, _ tau: Double) -> Double { tau > 0 ? to + (v - to) * exp(-dt / tau) : to }

        scroll = ease(scroll, 0, motion.scroll / 2500)
        if abs(scroll) < 0.3 { scroll = 0 }
        if let to = cursorTarget {
            for i in 0..<2 {
                cursorHead[i] = ease(cursorHead[i], to[i], motion.glide / 7000)
                cursorTail[i] = ease(cursorTail[i], to[i], motion.glide / 2200)
            }
            if abs(cursorTail.x - to.x) + abs(cursorTail.y - to.y) > 0.5 { moving = true } else { (cursorHead, cursorTail) = (to, to) }
        }

        // The lab lets rain take over after half a minute. Real reading takes longer, so text stays at least five.
        let resting = motion.idle > 0 && time - lastActivity > max(motion.idle, 300) ? 1.0 : 0
        idle = ease(idle, resting, resting > 0 ? 0.8 : 0.07)
        if abs(idle - resting) < 0.004 { idle = resting } else { moving = true }

        energy *= exp(-dt / 1.1)
        if energy < 0.01 { energy = 0 }
        let load = energy * motion.react / 100, base = motion.rain / 100
        rainTime += dt * Self.fall * (1 + load * 1.8 + idle * 0.3)
        rain = min(1, base + load * 0.4 * min(1, base * 10 + 0.2))
        if alternate { rain = min(rain, 0.08) }

        drops.removeAll { time - $0.start > 1.6 }
        stepZones()
        if moving || scroll != 0 || load > 0 { return .moving }
        return rain > 0 || idle > 0 ? .ambient : .still
    }

    /// Now and then a random block of cells lights up for a couple of seconds.
    private func stepZones() {
        zones.removeAll { time - $0.start > $0.life }
        guard motion.zone > 0, rain > 0, !alternate else {
            nextZone = time + 1
            if alternate { zones = [] }
            return
        }
        guard time >= nextZone, zones.count < 2 else { return }
        nextZone = time + (13 - 10.8 * motion.zone / 100) * .random(in: 0.6...1.4)
        let w = min(grid.cols - 4, .random(in: 8...23)), h = min(grid.rows - 2, .random(in: 3...7))
        guard w >= 4, h >= 2 else { return }
        let z = Zone(x: Double(2 + Int.random(in: 0...max(0, grid.cols - w - 4))), y: Double(1 + Int.random(in: 0...max(0, grid.rows - h - 2))),
                     width: Double(w), height: Double(h), start: time, life: .random(in: 2.2...3.8))
        let apart = zones.allSatisfy { z.x >= $0.x + $0.width + 5 || $0.x >= z.x + z.width + 5 || z.y >= $0.y + $0.height + 3 || $0.y >= z.y + z.height + 3 }
        if apart { zones.append(z) }
    }
}
