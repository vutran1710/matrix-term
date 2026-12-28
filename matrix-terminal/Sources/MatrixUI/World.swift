// What all panes share: the clocks, one rain, key drops, zones, the idle state and the zoom between tabs.
// Advances with time and says how often it needs drawing.
import Foundation
import MatrixCore

final class World {
    /// How soon the next frame is needed.
    enum Pace { case still, ambient, moving }

    /// The panes and dividing lines of one tab.
    struct Scene {
        var panes: [Pane] = []
        var lines: [CellRect] = []
        var active: Pane?
    }

    struct KeyDrop { var pane: Int, x, y, start: Double }
    /// Rings around a click, in cells of the window.
    struct Ripple { var x, y, start: Double }
    struct Zone { var x, y, width, height, start, life: Double }

    /// The dive from one tab into the next, or the same move backwards.
    struct Zoom {
        var back: Bool
        var start, duration: Double
        /// Where the doorway opens or closes: a cursor or an agent window, in pixels.
        var center, size: SIMD2<Double>
        var leaving: Scene
    }

    let agents: AgentDeck
    var motion: Motion
    /// How many drops fall, compared with what the preset was tuned with.
    var density = 1.0
    /// Size of the window's grid, in cells.
    var cols = 0, rows = 0
    /// Size of a cell in pixels.
    var cell = SIMD2(1.0, 1.0)
    private(set) var scene = Scene()
    private(set) var zoom: Zoom?
    private(set) var time = 0.0, rainTime = 0.0, rain = 0.0, idle = 0.0
    /// Whether everything but the selected text steps back, as while searching; and how far it has, 0 to 1.
    var isDimmed = false
    private(set) var dim = 0.0
    private(set) var drops: [KeyDrop] = []
    private(set) var ripples: [Ripple] = []
    private(set) var zones: [Zone] = []
    /// When the dividing lines started to grow.
    private(set) var linesStart = -100.0

    /// When a pane, also one on another tab, last printed something.
    var lastOutput: (Int) -> Double = { _ in 0 }

    /// The opening: when it began, how long its first rain takes, and when its title lets go.
    private var opened = -100.0, rise = 0.0, titleEnds = -100.0, titleFall = 0.9

    private var energy = 0.0, busyUntil = 0.0, lastActivity = 0.0, lastKey = -10.0, nextZone = 1.5

    init(motion: Motion, agents: AgentDeck) { (self.motion, self.agents) = (motion, agents) }

    private var alternate: Bool { scene.active?.shown.alternateScreen ?? false }

    // MARK: The opening

    /// The first frame: the window is empty, rain comes in from the top and the app's name forms in it.
    func open() {
        guard motion.boot > 0 else { return }
        (opened, rise) = (time, motion.boot / 1000)
        titleEnds = time + rise + 1.7
        rainTime = 0
    }

    /// Whether the rain on screen is still that of the opening. Later every column has long been full.
    var isFirstRain: Bool { rise > 0 && rainTime < 600 }

    /// 0 when the opening starts, 1 once its first rain has fallen.
    var arrival: Double { rise > 0 ? min(1, (time - opened) / rise) : 1 }

    /// As the shader wants it: how far the name has formed, how far it has gone, its turn, and the flash at the end of the first rain.
    var title: SIMD4<Double> {
        let gone = max(0, (time - titleEnds) / titleFall)
        guard rise > 0, gone < 1 else { return .zero }
        let t = time - opened, whole = rise + 2.6
        return SIMD4(max(0.001, t / rise), gone, 1.15 * cos(.pi * min(1, t / whole)), t < rise ? 0 : exp(-(t - rise) * 3.5))
    }

    /// The person has work to do: the name makes way at once.
    private func endTitle() {
        guard time < titleEnds else { return }
        (titleEnds, titleFall) = (time, 0.35)
    }

    // MARK: Scenes

    /// Redraws the same tab with another arrangement of panes.
    func arrange(_ new: Scene) {
        if new.lines != scene.lines { linesStart = time }
        scene = new
        (drops, ripples, zones, zoom) = ([], [], [], nil)
        busyUntil = max(busyUntil, time + motion.split / 1000)
    }

    /// Crosses to another tab: forwards through this tab's cursor or an agent window, or backwards out of the other's cursor.
    func cross(to new: Scene, back: Bool, through box: CellRect? = nil) {
        let from = scene
        new.panes.forEach { $0.settle() }
        arrange(new)
        linesStart = -100
        guard motion.tab > 0, let door = (back ? new : from).active else { return }
        var corner = SIMD2(Double(door.area.x), Double(door.area.y)) * cell + door.cursorHead, size = cell
        if let box {
            corner = SIMD2(Double(box.x), Double(box.y)) * cell
            size = SIMD2(Double(box.width), Double(box.height)) * cell
        }
        zoom = Zoom(back: back, start: time, duration: motion.tab / 1000, center: corner + size / 2, size: size, leaving: from)
        busyUntil = max(busyUntil, time + motion.tab / 1000 + 0.05)
    }

    // MARK: Events

    /// Returns for how long the new text should be heard, in seconds; 0 when hardly anything was written.
    func show(_ s: Snapshot, in pane: Pane, typed: Bool) -> Double {
        let (lines, cursorMoved) = pane.show(s, typed: typed, time: time, motion: motion, cell: cell)
        wake()
        energy = min(1, energy + 0.035 * Double(lines))
        if typed, cursorMoved, let c = s.cursor { drop(in: pane, x: c.x - 1, y: c.y) }
        let written = pane.grid.written
        return motion.decode > 0 && (written >= 3 || pane.grid.startsLine) ? min(1.1, 0.3 + motion.decode / 1000 + Double(written) / 500) : 0
    }

    func wake() { lastActivity = time }

    /// How long nobody has typed and nothing was printed, in seconds.
    var quiet: Double { time - lastActivity }

    func keyPressed() {
        wake()
        endTitle()
        lastKey = time
    }

    /// Return: the whole line drips, from its end backwards.
    func submitLine() {
        guard let pane = scene.active, let c = pane.shown.cursor, !alternate else { return }
        let count = min(9, c.x)
        for k in 0..<count { drop(in: pane, x: c.x - 1 - k * c.x / count, y: c.y, after: Double(k) * 0.018) }
    }

    /// 1 while the cursor's box is lit, 0 between blinks. Only typing holds it lit; output and focus do not matter.
    var blink: Double {
        let pause = 0.4, period = 0.7, fade = 0.05, sinceKey = time - lastKey
        guard rain > 0, sinceKey > pause else { return 1 }
        let phase = (sinceKey - pause).truncatingRemainder(dividingBy: period), half = period / 2
        return phase < half ? min(1, (half - phase) / fade) : max(0, (phase - period + fade) / fade)
    }

    private func drop(in pane: Pane, x: Int, y: Int, after: Double = 0) {
        guard motion.drip > 0 else { return }
        drops.append(KeyDrop(pane: pane.id, x: Double(max(0, x)), y: Double(y) + pane.rowsScrolled, start: time + after))
        if drops.count > 12 { drops.removeFirst() }
        busyUntil = max(busyUntil, time + after + 1.6)
    }

    func clicked(x: Int, y: Int) {
        wake()
        guard motion.drip > 0 else { return }
        ripples = ripples.suffix(3) + [Ripple(x: Double(x), y: Double(y), start: time)]
        busyUntil = max(busyUntil, time + Self.rippleLife)
    }

    private static let rippleLife = 1.3

    // MARK: Time

    /// How fast the rain falls compared with the lab.
    private static let fall = 0.9

    func step(_ elapsed: Double) -> Pace {
        let dt = min(0.05, elapsed)
        time += dt
        var moving = time < busyUntil || title.x > 0
        for pane in scene.panes where pane.step(dt, time: time, motion: motion, active: pane === scene.active) { moving = true }
        if let z = zoom, time - z.start >= z.duration { zoom = nil }

        agents.step(dt, time: time, cols: cols, rows: rows, motion: motion, visible: scene.panes.map(\.id)) { lastOutput($0) }

        // The lab lets rain take over after half a minute. Real reading takes longer, so text stays at least five.
        let resting = motion.idle > 0 && time - lastActivity > max(motion.idle, 300) ? 1.0 : 0
        idle = resting + (idle - resting) * exp(-dt / (resting > 0 ? 0.8 : 0.07))
        if abs(idle - resting) < 0.004 { idle = resting } else { moving = true }

        let shade = isDimmed ? 1.0 : 0
        dim = motion.tab > 0 ? shade + (dim - shade) * exp(-dt / 0.06) : shade
        if abs(dim - shade) < 0.01 { dim = shade } else { moving = true }

        energy *= exp(-dt / 1.1)
        if energy < 0.01 { energy = 0 }
        let load = energy * motion.react / 100, base = motion.rain / 100
        // The first rain falls faster, to fill the window while the music climbs.
        let rush = rise > 0 ? 2.2 * exp(-max(0, time - opened - rise) * 1.5) : 0
        rainTime += dt * Self.fall * (1 + load * 1.8 + idle * 0.3 + rush)
        rain = min(1, base + load * 0.4 * min(1, base * 10 + 0.2))
        if alternate { rain = min(rain, 0.08) }

        drops.removeAll { time - $0.start > 1.6 }
        ripples.removeAll { time - $0.start > Self.rippleLife }
        stepZones()
        if moving || load > 0 { return .moving }
        return rain > 0 || idle > 0 || !agents.windows.isEmpty ? .ambient : .still
    }

    /// Now and then a random block of cells lights up for a couple of seconds.
    private func stepZones() {
        zones.removeAll { time - $0.start > $0.life }
        guard motion.zone > 0, rain > 0, !alternate, title.x == 0 else {
            nextZone = time + 1
            if alternate { zones = [] }
            return
        }
        guard time >= nextZone, zones.count < 2, let area = scene.panes.randomElement()?.area else { return }
        nextZone = time + (13 - 10.8 * motion.zone / 100) * .random(in: 0.6...1.4)
        let w = min(area.width - 4, .random(in: 8...23)), h = min(area.height - 2, .random(in: 3...7))
        guard w >= 4, h >= 2 else { return }
        let z = Zone(x: Double(area.x + 2 + Int.random(in: 0...max(0, area.width - w - 4))),
                     y: Double(area.y + 1 + Int.random(in: 0...max(0, area.height - h - 2))),
                     width: Double(w), height: Double(h), start: time, life: .random(in: 2.2...3.8))
        let apart = zones.allSatisfy { z.x >= $0.x + $0.width + 5 || $0.x >= z.x + z.width + 5 || z.y >= $0.y + $0.height + 3 || $0.y >= z.y + z.height + 3 }
        if apart { zones.append(z) }
    }
}
