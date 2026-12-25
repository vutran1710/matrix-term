// The agent's little window: a frame, a flat robot face, a name and a status line, as terminal cells.
// The face is made of markers; the shader fills them with whatever glyph the rain has there and keeps them lit.
import Foundation

public enum AgentPanel {
    public static let width = 22, height = 11
    /// Height when only the name and status fit.
    public static let folded = 4

    /// Robot parts, as glyph ids from the end of Unicode's private use area.
    public enum Part: GlyphID { case inside = 0x10_FFF0, shell, lit }

    static let green = Theme.foreground, dim = RGB(33, 117, 71), bright = RGB(115, 255, 158), mint = RGB(163, 255, 199), red = RGB(255, 84, 71)

    /// The panel as it looks at `time`. Row ids never change, so only cells that differ animate.
    public static func draw(_ run: AgentRun, state: AgentRun.State, at time: Double, height: Int) -> Snapshot {
        let elapsed = Int((run.ended ?? time) - run.started)
        let clock = elapsed < 60 ? "\(elapsed)s" : "\(elapsed / 60)m" + String(format: "%02d", elapsed % 60)
        let room = width - 4 - clock.count - 1, name = run.name.count > room ? run.name.prefix(room - 1) + "…" : run.name[...]
        let line = String(repeating: "─", count: width - 2)
        func row(_ text: String) -> [Character] { Array("│ " + text.padding(toLength: width - 4, withPad: " ", startingAt: 0) + " │") }

        let face = height == Self.height ? robot(state, time) : []
        var s = Snapshot()
        (s.cols, s.rows) = (width, height)
        s.rowIDs = (0..<height).map { RowID(UInt64($0) + 1) }
        for y in 0..<height {
            let text: [Character] = switch y {
            case 0: Array("┌" + line + "┐")
            case height - 1: Array("└" + line + "┘")
            case height - 3: row(String(name).padding(toLength: width - 4 - clock.count, withPad: " ", startingAt: 0) + clock)
            case height - 2: row(label(state))
            default: row("")
            }
            for x in 0..<width {
                let edge = x == 0 || x == width - 1 || y == 0 || y == height - 1
                var glyph = text[x] == " " ? 0 : text[x].unicodeScalars.first!.value, color = green
                if !edge {
                    if y == height - 2 { color = [.waiting: mint, .failed: red, .finished: bright][state] ?? green }
                    if y == height - 3 { color = x >= width - 2 - clock.count ? dim : mint }
                    if face.indices.contains(y - 1), (2..<20).contains(x), let part = [".": Part.inside, "#": .shell, "@": .lit][face[y - 1][x - 2]] {
                        glyph = part.rawValue
                        color = part == .lit ? mint : part == .shell && state == .failed ? red : green
                    }
                }
                s.cells.append(Cell(glyph: glyph, fg: color, underlineColor: color))
            }
        }
        return s
    }

    public static func label(_ state: AgentRun.State) -> String {
        switch state {
        case .working: "working"
        case .thinking: "thinking"
        case .quiet: "quiet"
        case .ready: "ready"
        case .waiting: "needs you"
        case .finished: "finished"
        case .failed: "failed"
        }
    }

    /// Seven rows of eighteen: # shell, . inside of the head, @ lit (eyes, mouth, antenna).
    static func robot(_ state: AgentRun.State, _ t: Double) -> [[Character]] {
        func phase(_ length: Double, _ count: Int) -> Int { Int(t / length) % count }
        let blinks = [.working, .thinking, .quiet, .ready].contains(state) && t.truncatingRemainder(dividingBy: 3.7) < 0.15
        let eyes: [String] = switch state {
        case _ where blinks: ["", "", ""]
        case .thinking, .quiet: phase(1.6, 2) == 0 ? ["", " @@@  @@@", ""] : ["", "@@@  @@@ ", ""]
        case .working, .ready: ["", "@@@  @@@", ""]
        case .waiting: ["@@@  @@@", "@@@  @@@", "@@@  @@@"]
        case .finished: [" @    @ ", "@ @  @ @", ""]
        case .failed: ["@ @  @ @", " @    @ ", "@ @  @ @"]
        }
        let mouth: String = switch state {
        case .thinking: String(repeating: "@", count: 1 + phase(0.5, 4)).padding(toLength: 4, withPad: " ", startingAt: 0)
        case .working: phase(0.18, 2) == 0 ? " @ @" : "@ @ "
        case .waiting: " @@ "
        case .finished: "@@@@@@"
        case .failed, .quiet, .ready: "@@@@"
        }
        let lamp = switch state {
        case .waiting: t.truncatingRemainder(dividingBy: 0.8) < 0.4
        case .working: t.truncatingRemainder(dividingBy: 0.36) < 0.18
        default: true
        }
        func center(_ s: String, _ width: Int) -> String {
            let left = (width - s.count) / 2
            return (String(repeating: " ", count: left) + s).padding(toLength: width, withPad: " ", startingAt: 0)
        }
        func wall(_ inside: String, ear: Bool = false) -> String {
            let e = ear ? "##" : "  "
            return e + "##" + center(inside, 10).replacingOccurrences(of: " ", with: ".") + "##" + e
        }
        let cap = "  " + String(repeating: "#", count: 14) + "  "
        return [center(lamp ? "@@" : "##", 18), cap, wall(eyes[0]), wall(eyes[1], ear: true), wall(eyes[2], ear: true), wall(mouth), cap].map(Array.init)
    }
}
