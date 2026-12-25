// The facts behind the app's warnings and conveniences: what is running, where, and what a paste would do.
import Foundation
@testable import MatrixCore
import Testing

@Suite struct SafetyTests {
    @Test(arguments: [
        ("", "ls", false),
        ("", "ls\n", true),
        ("", "a\nb", true),
        ("\u{1b}[?2004h", "a\nb", false),  // the program takes pastes as one piece
    ])
    func pasteRunsLines(modes: String, text: String, expected: Bool) {
        let t = Terminal(size: GridSize(cols: 20, rows: 3))
        t.write(modes)
        #expect(t.pasteRunsLines(text) == expected)
    }

    @Test(arguments: ["/tmp/plain.txt", "/tmp/Ảnh chụp (1) & 'more' $HOME.png", "/tmp/two\nlines's"])
    func escapedPathsSurviveTheShell(path: String) throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-fc", "printf %s \(shellEscaped(path))"]
        p.standardOutput = out
        try p.run()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == path)
    }

    @Test func knowsWhatRunsAndWhere() async throws {
        let size = GridSize(cols: 40, rows: 5)
        let session = try TerminalSession(
            command: ShellCommand(path: "/bin/zsh", arguments: ["-zsh", "-f"], environment: ["PATH": "/usr/bin:/bin", "HOME": "/"], directory: "/usr"),
            size: size, handlers: .init())
        defer { session.close() }
        func eventually(_ wanted: String?) async throws -> Bool {
            for _ in 0..<400 where session.foregroundProgram != wanted { try await Task.sleep(for: .milliseconds(5)) }
            return session.foregroundProgram == wanted
        }
        for _ in 0..<400 where session.folder != "/usr" { try await Task.sleep(for: .milliseconds(5)) }  // it moves there as it starts
        #expect(session.folder == "/usr")
        #expect(try await eventually(nil))
        session.insert("cd /usr/bin; sleep 30\n")
        #expect(try await eventually("sleep"))
        #expect(session.folder == "/usr/bin")
    }
}
