// The agent windows at the top right, shown on every tab: which runs there are, where each window
// sits, and how it moves. Status files written by hooks are watched here.
import Foundation
import MatrixCore

final class AgentWindow {
    fileprivate(set) var run: AgentRun
    let pane: Int
    fileprivate(set) var state = AgentRun.State.working
    fileprivate(set) var grid = CellGrid()
    fileprivate(set) var version = 0
    /// Where it is, in cells; nil when there is no room.
    fileprivate(set) var box: CellRect?
    /// The robot's own rain clock, how strongly it asks for attention, how red it is, a flash, and how far it has appeared.
    fileprivate(set) var clock = Double.random(in: 0...50), alert = 0.0, red = 0.0, flash = 0.0, open = 0.0
    fileprivate var speed = 0.0, seenSince: Double?
    fileprivate var file: DispatchSourceFileSystemObject?

    fileprivate init(run: AgentRun, pane: Int) { (self.run, self.pane) = (run, pane) }
}

final class AgentDeck {
    /// Where runs leave their status. Private to this run of the app.
    let folder: URL
    private(set) var windows: [AgentWindow] = []
    /// An agent has started to wait for the person.
    var needsPerson: () -> Void = {}
    /// A tool of the agent in this pane failed.
    var toolFailed: (Int) -> Void = { _ in }
    /// Something about a tab's agent changed.
    var changed: () -> Void = {}

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func receive(_ message: AgentMessage, from pane: Int) {
        switch message {
        case .started(let id, let name, let command):
            windows.removeAll { $0.pane == pane }
            if windows.count > 2 { windows.remove(at: windows.firstIndex { $0.run.ended != nil } ?? 0) }
            let window = AgentWindow(run: AgentRun(id: id, name: name, command: command, at: now), pane: pane)
            watch(folder.appendingPathComponent(id), for: window)
            windows.append(window)
        case .ended(let id, let status):
            guard let w = windows.first(where: { $0.run.id == id && $0.pane == pane }) else { return }
            w.run.end(status: status, at: now)
            w.flash = 1
            w.file = nil
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        }
        changed()
    }

    private func watch(_ file: URL, for window: AgentWindow) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self, weak window] in
            guard let self, let window else { return }
            let reports = String(decoding: handle.availableData, as: UTF8.self).split(separator: "\n").compactMap { AgentRun.Report(rawValue: String($0)) }
            guard let report = reports.last else { return }
            if reports.contains(.failure) { toolFailed(window.pane) }
            let before = window.run
            window.run.reported(report)
            if window.run != before, report == .waiting {
                window.flash = 1
                needsPerson()
            }
            changed()
        }
        source.setCancelHandler { try? handle.close() }
        source.resume()
        window.file = source
    }

    func answered(in pane: Int) { windows.first { $0.pane == pane }?.run.answered() }

    func paneClosed(_ pane: Int) { windows.removeAll { $0.pane == pane } }

    func window(for panes: [Int]) -> AgentWindow? { windows.first { panes.contains($0.pane) } }

    func window(atX x: Int, y: Int) -> AgentWindow? { windows.first { $0.box?.contains(x: x, y: y) ?? false } }

    /// `visible` are the panes on screen; `lastOutput` tells when a pane last printed something.
    func step(_ dt: Double, time: Double, cols: Int, rows: Int, motion: Motion, visible: [Int], lastOutput: (Int) -> Double) {
        guard !windows.isEmpty else { return }
        func ease(_ v: Double, _ to: Double, _ tau: Double) -> Double { to + (v - to) * exp(-dt / tau) }
        // If not every face fits, the one that matters most keeps its face and the others fold to a label.
        let count = windows.count, allFit = count * AgentPanel.height <= rows
        let main = windows.first { $0.state == .waiting } ?? windows.last { $0.run.ended == nil } ?? windows.last
        var y = 0
        for w in windows {
            let state = w.run.state(at: now, lastOutput: lastOutput(w.pane))
            if state != w.state {
                w.state = state
                changed()
            }
            let (speed, alert): (Double, Double) = switch state {
            case .thinking, .quiet: (0.55, 0)
            case .working: (2.4, 0)
            case .ready: (0.35, 0)
            case .waiting: (0.2, 1)
            case .finished: (0.35, 0.2)
            case .failed: (0.1, 0)
            }
            w.speed = ease(w.speed, speed, 0.3)
            w.clock += w.speed * dt
            w.alert = ease(w.alert, alert, 0.2)
            w.red = ease(w.red, state == .failed ? 0.85 : 0, 0.15)
            w.flash = ease(w.flash, 0, 0.5)

            // A finished run leaves six seconds after its result could be seen.
            if let ended = w.run.ended, visible.contains(w.pane) { w.seenSince = w.seenSince ?? max(ended, now) } else { w.seenSince = nil }
            let leaving = w.seenSince.map { now - $0 > 6 } ?? false
            w.open = motion.split > 0 ? min(1, max(0, w.open + dt * (leaving ? -2.6 : 2.2))) : leaving ? 0 : 1

            let height = (allFit || w === main) && rows >= AgentPanel.height + AgentPanel.folded * (count - 1) ? AgentPanel.height : AgentPanel.folded
            w.box = y + height <= rows && cols >= AgentPanel.width ? CellRect(x: cols - AgentPanel.width, y: y, width: AgentPanel.width, height: height) : nil
            y += height
            let picture = AgentPanel.draw(w.run, state: state, at: now, height: height), before = w.grid
            _ = w.grid.update(picture, at: time, motion: motion, cause: .drawing(decoding: height - 2))
            if w.grid.cells != before.cells { w.version += 1 }
        }
        windows.removeAll { $0.open <= 0 && $0.seenSince != nil }
        if windows.count != count { changed() }
    }
}
