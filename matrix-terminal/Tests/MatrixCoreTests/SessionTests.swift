// A real shell on a real pseudo-terminal: output, window size, exit status and clean-up.
import Foundation
@testable import MatrixCore
import Testing

private final class Run: @unchecked Sendable {
    private(set) var session: TerminalSession!
    private let exit: AsyncStream<Int32>

    init(_ script: String, size: GridSize = GridSize(cols: 40, rows: 5)) throws {
        let (stream, feed) = AsyncStream.makeStream(of: Int32.self)
        exit = stream
        session = try TerminalSession(
            command: ShellCommand(path: "/bin/sh", arguments: ["sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"], directory: "/"),
            size: size, handlers: .init(exited: { feed.yield($0) })
        )
    }

    func status() async -> Int32? { await exit.first { _ in true } }

    func waitForText(_ wanted: String) async throws {
        let deadline = Date.now + 5
        while Date.now < deadline {
            if let s = session.takeSnapshot(), s.cells.map({ $0.glyph == 0 ? " " : s.text(of: $0.glyph) }).joined().contains(wanted) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("never saw \(wanted)")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SessionTests {
    @Test func outputReachesTheScreen() async throws {
        let run = try Run("echo 'Xin chào'; sleep 5")
        try await run.waitForText("Xin chào")
        run.session.close()
    }

    @Test func windowSizeReachesTheShell() async throws {
        let run = try Run("stty size; read go; stty size; sleep 5", size: GridSize(cols: 40, rows: 5))
        try await run.waitForText("5 40")
        run.session.resize(GridSize(cols: 33, rows: 7))
        run.session.insert("\n")
        try await run.waitForText("7 33")
        run.session.close()
    }

    @Test(arguments: [("exit 0", 0), ("exit 3", 3), ("kill -TERM $$", 143)] as [(String, Int32)])
    func exitStatus(script: String, expected: Int32) async throws {
        #expect(try await Run(script).status() == expected)
    }

    @Test(arguments: ["echo ready; sleep 60", "trap '' HUP; echo ready; while :; do sleep 60; done"])
    func closingLeavesNoProcess(script: String) async throws {
        let run = try Run(script)
        try await run.waitForText("ready")
        run.session.close()
        _ = await run.status()
        // Killed children stay listed until the system has collected them.
        let deadline = Date.now + 2
        while killpg(run.session.pid, 0) == 0, Date.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(killpg(run.session.pid, 0) == -1)
    }
}
