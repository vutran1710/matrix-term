// A running login shell joined to a Terminal. Owns the serial queue that is the only place either is
// touched, and hands finished snapshots to the renderer through a mailbox, so drawing never waits on parsing.
import CPty
import Foundation
import GhosttyVt

public struct ShellCommand: Sendable {
    public var path: String
    public var arguments: [String]
    public var environment: [String: String]
    public var directory: String

    public init(path: String, arguments: [String], environment: [String: String], directory: String) {
        (self.path, self.arguments, self.environment, self.directory) = (path, arguments, environment, directory)
    }

    /// The person's own shell, started the way Terminal.app starts it. `integration` is the folder with our shell
    /// scripts, which add `@agent`; `agents` is where agent runs leave their status.
    public static func login(integration: URL, agents: URL, directory: String?, from inherited: [String: String] = ProcessInfo.processInfo.environment) -> ShellCommand {
        let user = getpwuid(getuid())!.pointee
        let shell = String(cString: user.pw_shell), home = String(cString: user.pw_dir)
        // Leftovers of whatever launched the app would mislead programs about where they run.
        let foreign = ["TERM", "MATRIX_", "ITERM_", "LC_TERMINAL", "CLAUDE", "TMUX", "COLORFGBG", "NO_COLOR", "SHLVL", "OLDPWD", "PWD"]
        var env = inherited.filter { key, _ in !foreign.contains { key.hasPrefix($0) } }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "MatrixTerminal"
        env["SHELL"] = shell
        env["HOME"] = home
        env["USER"] = String(cString: user.pw_name)
        env["LOGNAME"] = env["USER"]
        // Apps opened from the Finder have no locale, and without UTF-8 the shell garbles Vietnamese.
        if env["LANG"] == nil, env["LC_ALL"] == nil {
            let own = Locale.current.identifier(.icu).prefix(5) + ".UTF-8"
            env["LANG"] = FileManager.default.fileExists(atPath: "/usr/share/locale/\(own)") ? String(own) : "en_US.UTF-8"
        }
        env["MATRIX_AGENT_DIR"] = agents.path
        env["MATRIX_AGENT_HOOKS"] = integration.appendingPathComponent("agent-hooks.json").path
        let name = (shell as NSString).lastPathComponent
        var arguments = ["-" + name]
        if name == "zsh" {
            // zsh reads its first file from here; that file puts everything back and loads the person's own.
            env["MATRIX_ZDOTDIR"] = env["ZDOTDIR"]
            env["ZDOTDIR"] = integration.appendingPathComponent("zsh").path
        } else if name == "bash" {
            // A login bash cannot be given an extra file, so ours does what a login shell would.
            arguments = ["bash", "--init-file", integration.appendingPathComponent("bash/init.bash").path, "-i"]
        }
        return ShellCommand(path: shell, arguments: arguments, environment: env, directory: directory ?? home)
    }
}

public final class TerminalSession: @unchecked Sendable {
    public struct Handlers: Sendable {
        /// A new snapshot can be taken. Called on the session's queue.
        public var ready: @Sendable () -> Void
        public var event: @Sendable (TerminalEvent) -> Void
        /// The exit status, or 128 plus the signal number.
        public var exited: @Sendable (Int32) -> Void
        public init(ready: @escaping @Sendable () -> Void = {}, event: @escaping @Sendable (TerminalEvent) -> Void = { _ in },
                    exited: @escaping @Sendable (Int32) -> Void = { _ in }) {
            (self.ready, self.event, self.exited) = (ready, event, exited)
        }
    }

    public let pid: pid_t
    private let queue = DispatchQueue(label: "terminal", qos: .userInteractive)
    private let terminal: Terminal
    private let handlers: Handlers
    private let master: Int32

    // Queue only.
    private var reader: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var child: DispatchSourceProcess?
    private var unsent = Data()
    private var buffer = [UInt8](repeating: 0, count: 64 << 10)
    /// The hold that already has a timeout running.
    private var deadlineHold = 0
    private var closed = false
    private static let quiet = 2.0
    private var willCompress = false

    // The mailbox.
    private let lock = NSLock()
    private var latest: Snapshot?
    private var stale = false
    private var outputAt = 0.0
    private var isOpen = true

    /// When the program last wrote something, on the clock of `ProcessInfo.systemUptime`.
    public var lastOutput: TimeInterval { lock.withLock { outputAt } }

    /// The shell's current folder.
    public var folder: String? { ProcessInspection.folder(of: pid) }

    /// What is running in front of the shell, or nil while it sits at its prompt.
    public var foregroundProgram: String? {
        lock.withLock {
            guard isOpen else { return nil }
            let group = tcgetpgrp(master)
            return group > 0 && group != pid ? ProcessInspection.name(of: group) ?? "a program" : nil
        }
    }

    public init(command: ShellCommand, size: GridSize, handlers: Handlers) throws {
        self.handlers = handlers
        terminal = Terminal(size: size)
        var argv = command.arguments.map { strdup($0) } + [nil]
        var envp = command.environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var fd: Int32 = -1
        pid = cpty_spawn(command.path, &argv, &envp, command.directory, size.c, &fd)
        guard pid > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        master = fd

        terminal.onReply = { [unowned self] in send($0) }
        terminal.onEvent = handlers.event
        queue.async { [self] in start() }
    }

    private func start() {
        let reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        reader.setEventHandler { [unowned self] in read() }
        reader.setCancelHandler { [master] in Darwin.close(master) }
        reader.resume()
        self.reader = reader

        // Holding self until the child is reaped is what guarantees no zombie is left behind.
        let child = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        child.setEventHandler { [self] in finish() }
        child.resume()
        self.child = child
        if kill(pid, 0) != 0 { finish() }
    }

    // MARK: Program output

    /// Parses for at most about 2 ms at a time, so a flood of output cannot hold up a keystroke.
    private func read() {
        let deadline = DispatchTime.now() + .milliseconds(2)
        var total = 0
        while DispatchTime.now() < deadline {
            if let n = readOnce() { total += n } else {
                // The kernel passes on about 1 KB at a time. Mid-flood, waiting for the next piece beats
                // going back to sleep for it; a short reply such as an echoed key is shown at once.
                var next = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
                guard total >= 1024, reader != nil, poll(&next, 1, 1) > 0 else { break }
            }
        }
        if total > 0 {
            lock.withLock { outputAt = ProcessInfo.processInfo.systemUptime }
            compressWhenQuiet()
        }
        publish()
    }

    /// History can take 64 MB in every pane. Once the program has been quiet for a while it is compressed in
    /// small steps, with room for input in between; new output starts the wait again.
    private func compressWhenQuiet() {
        guard !willCompress else { return }
        willCompress = true
        queue.asyncAfter(deadline: .now() + Self.quiet) { [weak self] in
            guard let self else { return }
            willCompress = false
            if ProcessInfo.processInfo.systemUptime - lastOutput < Self.quiet { compressWhenQuiet() } else { compress() }
        }
    }

    private func compress() {
        guard !willCompress, terminal.compressHistory() else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in self?.compress() }
    }

    /// The number of bytes read, or nil when there is nothing more for now.
    private func readOnce() -> Int? {
        let n = Darwin.read(master, &buffer, buffer.count)
        guard n > 0 else {
            if n == 0 || (errno != EAGAIN && errno != EINTR) { closeMaster() }
            return nil
        }
        buffer.withUnsafeBufferPointer { terminal.write(UnsafeBufferPointer(rebasing: $0[..<n])) }
        return n
    }

    private func publish() {
        if terminal.isHeld, deadlineHold != terminal.holdCount {
            let hold = terminal.holdCount
            deadlineHold = hold
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, terminal.isHeld, terminal.holdCount == hold else { return }
                terminal.releaseHold()
                publish()
            }
        }
        // While the renderer has not collected the last picture, making another would be wasted work.
        let waiting = lock.withLock {
            stale = latest != nil
            return stale
        }
        guard !waiting else { return }
        let snapshot = terminal.snapshot()
        lock.withLock { latest = snapshot }
        handlers.ready()
    }

    /// The newest picture, if there is one the caller has not seen.
    public func takeSnapshot() -> Snapshot? {
        let (snapshot, refresh) = lock.withLock {
            defer { (latest, stale) = (nil, false) }
            return (latest, stale)
        }
        if refresh { queue.async { [self] in publish() } }
        return snapshot
    }

    // MARK: Input

    private func send(_ data: Data) {
        guard !data.isEmpty, reader != nil else { return }
        unsent += data
        flush()
    }

    private func flush() {
        while !unsent.isEmpty {
            let n = unsent.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
            if n > 0 { unsent.removeFirst(n) } else if errno != EINTR { break }
        }
        if unsent.isEmpty || errno != EAGAIN {
            unsent.removeAll()
            writer?.cancel()
            writer = nil
        } else if writer == nil {
            let source = DispatchSource.makeWriteSource(fileDescriptor: master, queue: queue)
            source.setEventHandler { [unowned self] in flush() }
            source.resume()
            writer = source
        }
    }

    /// Runs a change on the terminal, sends whatever bytes it returns, and shows the result.
    private func perform(_ change: @escaping @Sendable (Terminal) -> Data?) {
        queue.async { [self] in
            if let data = change(terminal) { send(data) }
            publish()
        }
    }

    public func key(_ input: KeyInput) {
        type { $0.encode(input) }
    }

    /// Text that did not come from a single key, such as a word an input method just finished.
    public func insert(_ text: String) {
        type { _ in Data(text.utf8) }
    }

    public func paste(_ text: String) {
        type { $0.encode(paste: text) }
    }

    public func pasteRunsLines(_ text: String) async -> Bool {
        await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: terminal.pasteRunsLines(text)) } }
    }

    /// Input that belongs at the prompt: it brings the prompt back into view and drops the selection.
    private func type(_ bytes: @escaping @Sendable (Terminal) -> Data) {
        perform { t in
            let data = bytes(t)
            if !data.isEmpty {
                t.clearSelection()
                t.scrollToBottom()
            }
            return data
        }
    }

    public func focus(_ focused: Bool) {
        perform { $0.encode(focused: focused) }
    }

    public func resize(_ size: GridSize) {
        perform { [master] t in
            guard t.size != size else { return nil }
            t.resize(size)
            _ = cpty_resize(master, size.c)
            return nil
        }
    }

    public func clear() {
        perform { [master, pid] t in
            guard !t.isAlternateScreen else { return nil }
            t.clear()
            // Form feed asks a shell at its prompt to draw it again; other programs would read it as input.
            return tcgetpgrp(master) == pid ? Data([0x0C]) : nil
        }
    }

    // MARK: Mouse, selection and links

    public enum MouseButton: Sendable { case left, middle, right }

    /// `bypass` (Shift) selects text even when the program is listening to the mouse.
    public func mouseDown(_ button: MouseButton, at point: GridPoint, mods: GhosttyMods, bypass: Bool, repeatInterval: TimeInterval) {
        let now = DispatchTime.now().uptimeNanoseconds
        perform { t in
            if t.isTrackingMouse, !bypass {
                return t.encode(mouse: GHOSTTY_MOUSE_ACTION_PRESS, button: button.c, at: point, mods: mods)
            }
            if button == .left { t.mouseDown(at: point, time: now, repeatInterval: UInt64(repeatInterval * 1e9)) }
            return nil
        }
    }

    public func mouseMoved(_ button: MouseButton?, to point: GridPoint, mods: GhosttyMods, bypass: Bool, rectangle: Bool) {
        perform { t in
            if t.isTrackingMouse, !bypass {
                return t.encode(mouse: GHOSTTY_MOUSE_ACTION_MOTION, button: button?.c, at: point, mods: mods)
            }
            if button == .left { t.mouseDragged(to: point, rectangle: rectangle) }
            return nil
        }
    }

    public func autoscroll(at point: GridPoint, rectangle: Bool) {
        perform { t in
            _ = t.autoscroll(at: point, rectangle: rectangle)
            return nil
        }
    }

    public func mouseUp(_ button: MouseButton, at point: GridPoint, mods: GhosttyMods, bypass: Bool) {
        perform { t in
            if t.isTrackingMouse, !bypass {
                return t.encode(mouse: GHOSTTY_MOUSE_ACTION_RELEASE, button: button.c, at: point, mods: mods)
            }
            if button == .left { t.mouseUp() }
            return nil
        }
    }

    public func scroll(lines: Int, at point: GridPoint, mods: GhosttyMods) {
        perform { $0.scroll(lines: lines, at: point, mods: mods) }
    }

    public func selectAll() {
        perform {
            $0.selectAll()
            return nil
        }
    }

    public func selectedText() async -> String? {
        await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: terminal.selectedText) } }
    }

    public func link(at point: GridPoint) async -> URL? {
        await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: terminal.link(at: point)) } }
    }

    public func search(_ text: String, backwards: Bool) async -> Terminal.SearchResult {
        await withCheckedContinuation { done in
            queue.async { [self] in
                done.resume(returning: terminal.search(text, backwards: backwards))
                publish()
            }
        }
    }

    public func endSearch() {
        perform {
            $0.endSearch()
            $0.clearSelection()
            return nil
        }
    }

    // MARK: Ending

    /// Hangs up, as closing a terminal window does. A shell that ignores that is killed after a second.
    public func close() {
        queue.async { [self] in
            guard !closed, child != nil else { return }
            closed = true
            let foreground = tcgetpgrp(master)
            for group in Set([pid, foreground]) where group > 1 { kill(-group, SIGHUP) }
            closeMaster()
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                if child != nil { kill(-pid, SIGKILL) }
            }
        }
    }

    private func closeMaster() {
        lock.withLock { isOpen = false }  // before the descriptor's number can be given to something else
        writer?.cancel()
        writer = nil
        reader?.cancel()
        reader = nil
    }

    private func finish() {
        guard child != nil else { return }
        // The last output can still be in the pipe when the exit arrives.
        while reader != nil, readOnce() != nil {}
        publish()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        // A child forked just as the hang-up went out can have missed it.
        if closed { kill(-pid, SIGKILL) }
        child?.cancel()
        child = nil
        closeMaster()
        let signal = status & 0x7F
        handlers.exited(signal == 0 ? (status >> 8) & 0xFF : 128 + signal)
    }
}

private extension GridSize {
    var c: cpty_size {
        cpty_size(cols: UInt16(cols), rows: UInt16(rows), width_px: UInt16(clamping: cols * cellWidth), height_px: UInt16(clamping: rows * cellHeight))
    }
}

private extension TerminalSession.MouseButton {
    var c: GhosttyMouseButton {
        switch self {
        case .left: GHOSTTY_MOUSE_BUTTON_LEFT
        case .middle: GHOSTTY_MOUSE_BUTTON_MIDDLE
        case .right: GHOSTTY_MOUSE_BUTTON_RIGHT
        }
    }
}
