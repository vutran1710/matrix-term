// What the agent window claims has to follow from evidence: reports first, then exit, output and silence.
import Foundation
@testable import MatrixCore
import Testing

private func run(_ command: String, name: String = "") -> AgentRun { AgentRun(id: "1", name: name, command: command, at: 100) }

@Suite struct AgentStateTests {
    @Test(arguments: [
        ("make", 100.5, .working),
        ("make", 102, .quiet),  // silence proves nothing about an ordinary command
        ("claude", 102, .thinking),
        ("/opt/homebrew/bin/claude", 102, .thinking),
    ] as [(String, Double, AgentRun.State)])
    func withoutReportsOutputDecides(command: String, now: Double, expected: AgentRun.State) {
        #expect(run(command).state(at: now, lastOutput: 100) == expected)
    }

    @Test(arguments: [
        (.waiting, 60, .waiting),  // it waits as long as it takes
        (.ready, 60, .ready),
        (.working, 2, .working),
        (.thinking, 2, .thinking),
        (.failure, 2, .thinking),  // a failed tool is not a failed agent
        (.working, 10, .ready),  // its spinner has stopped: interrupted
    ] as [(AgentRun.Report, Double, AgentRun.State)])
    func reportsWin(report: AgentRun.Report, silence: Double, expected: AgentRun.State) {
        var r = run("claude")
        r.reported(report)
        #expect(r.state(at: 200, lastOutput: 200 - silence) == expected)
    }

    @Test func anAnswerEndsTheWait() {
        var r = run("claude")
        r.reported(.waiting)
        r.answered()
        #expect(r.state(at: 101, lastOutput: 100.9) == .working)
    }

    @Test(arguments: [(0, .finished), (1, .failed), (130, .failed)] as [(Int32, AgentRun.State)])
    func exitDecidesTheEnd(status: Int32, expected: AgentRun.State) {
        var r = run("claude")
        r.reported(.waiting)
        r.end(status: status, at: 120)
        #expect(r.state(at: 121, lastOutput: 121) == expected)
    }

    @Test(arguments: [
        ("7770;start;12-3;c2NvdXQ=;Y2xhdWRl", .started(id: "12-3", name: "scout", command: "claude")),
        ("7770;start;12-3;;bWFrZQ==", .started(id: "12-3", name: "", command: "make")),
        ("7770;end;12-3;7", .ended(id: "12-3", status: 7)),
        ("7770;end;../../x;0", nil),  // ids become file names
        ("7771;end;1;0", nil),
        ("7770;start;1", nil),
    ] as [(String, AgentMessage?)])
    func messages(osc: String, expected: AgentMessage?) {
        #expect(AgentMessage(osc: osc) == expected)
    }
}

@Suite struct AgentPanelTests {
    @Test(arguments: [("scout", 11), ("a very long name for an agent", 11), ("scout", 4)])
    func everyRowFillsTheFrame(name: String, height: Int) {
        for state in [AgentRun.State.working, .thinking, .quiet, .ready, .waiting, .finished, .failed] {
            let s = AgentPanel.draw(run("claude", name: name), state: state, at: 165, height: height)
            #expect(s.cells.count == AgentPanel.width * height)
            let rows = (0..<height).map { y in s.cells[y * s.cols..<(y + 1) * s.cols].map { $0.glyph == 0 ? " " : s.text(of: $0.glyph) }.joined() }
            #expect(rows[height - 3].hasSuffix("1m05 │"))
            #expect(rows[height - 2].contains(AgentPanel.label(state)))
            #expect(rows.dropFirst().dropLast().allSatisfy { $0.hasPrefix("│") && $0.hasSuffix("│") })
        }
    }
}

/// The real shell scripts in a real shell, with a stand-in for Claude Code.
@Suite(.timeLimit(.minutes(1))) struct ShellIntegrationTests {
    private static let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/shell").standardized

    private func messages(_ shell: String, _ line: String) throws -> (output: String, sent: [AgentMessage]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("claude")
        try "#!/bin/sh\necho \"args:$*\"\necho waiting >> \"$MATRIX_AGENT_FILE\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", ". '\(Self.scripts.path)/agent.sh'\n\(line)"]
        p.environment = ["PATH": "\(dir.path):/usr/bin:/bin", "MATRIX_AGENT_DIR": dir.path, "MATRIX_AGENT_HOOKS": "/hooks.json"]
        (p.standardOutput, p.standardError) = (out, out)
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let sent = text.components(separatedBy: "\u{1b}]").dropFirst().compactMap { AgentMessage(osc: $0.components(separatedBy: "\u{7}")[0]) }
        return (text, sent)
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func announcesNameCommandAndExit(shell: String) throws {
        let sent = try messages(shell, "@agent --name scout sh -c 'exit 3'").sent
        guard sent.count == 2, case .started(let id, "scout", "sh") = sent[0] else { return #expect(Bool(false), "\(sent)") }
        #expect(sent[1] == .ended(id: id, status: 3))
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func claudeGetsHooksForThisRunOnly(shell: String) throws {
        #expect(try messages(shell, "@agent claude 'fix the tests' -c").output.contains("args:--settings /hooks.json fix the tests -c"))
        #expect(try messages(shell, "claude hi").output.contains("args:hi"))
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func mistakesGetAHint(shell: String) throws {
        let (output, sent) = try messages(shell, "@agent `echo some output`")
        #expect(output.contains("without backticks"))
        #expect(sent.isEmpty)
        #expect(try messages(shell, "@agent").output.contains("usage:"))
    }

    @Test func zshAliasesStillApply() throws {
        #expect(try messages("/bin/zsh", "alias claude='claude --model x'; @agent claude hi").output.contains("args:--model x --settings /hooks.json hi"))
    }
}
