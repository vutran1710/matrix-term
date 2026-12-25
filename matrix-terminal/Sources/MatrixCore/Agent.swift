// One `@agent` run: what it is doing, judged from its output, its exit, and for Claude Code from the
// states its hooks report. How it looks is AgentPanel's job; when it is told anything, TerminalView's.
import Foundation

/// What the shell's `@agent` command tells the app, as OSC 7770.
public enum AgentMessage: Equatable, Sendable {
    case started(id: String, name: String, command: String)
    case ended(id: String, status: Int32)

    /// `content` is everything between the introducer and the terminator. Names travel as base64.
    init?(osc content: String) {
        let parts = content.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        // The id becomes a file name, so nothing but letters, digits and dashes gets through.
        guard parts.count >= 4, parts[0] == "7770", !parts[2].isEmpty,
              parts[2].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        func text(_ s: String) -> String {
            let raw = String(decoding: Data(base64Encoded: s) ?? Data(), as: UTF8.self)
            return String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        }
        switch parts[1] {
        case "start" where parts.count == 5: self = .started(id: parts[2], name: text(parts[3]), command: text(parts[4]))
        case "end": self = .ended(id: parts[2], status: Int32(parts[3]) ?? 1)
        default: return nil
        }
    }
}

public struct AgentRun: Equatable, Sendable {
    public enum State: Sendable { case working, thinking, quiet, ready, waiting, finished, failed }

    /// Written by the hooks in Resources/shell/agent-hooks.json.
    public enum Report: String, Sendable {
        case working, thinking, waiting, ready
        /// One of its tools failed. The agent itself goes on.
        case failure
    }

    public let id: String
    public let name: String
    public let started: Double
    public private(set) var ended: Double?
    private var status: Int32 = 0
    private var report: Report?
    /// Programs for which silence means they are thinking. For anything else it only means silence.
    private let thinks: Bool

    static let recent = 0.9
    /// Claude Code draws a moving spinner for as long as it works, so this much silence means it was interrupted.
    static let interrupted = 4.0
    static let agents: Set = ["claude", "codex", "gemini", "aider", "opencode", "cursor-agent", "copilot", "goose", "amp"]

    public init(id: String, name: String, command: String, at time: Double) {
        let program = (command as NSString).lastPathComponent
        (self.id, self.started, thinks) = (id, time, Self.agents.contains(program))
        self.name = name.isEmpty ? program : name
    }

    public mutating func reported(_ new: Report) { report = new }

    /// Someone typed into it, which is the answer it was waiting for.
    public mutating func answered() { if report == .waiting { report = .working } }

    public mutating func end(status: Int32, at time: Double) { (self.status, ended) = (status, time) }

    public func state(at time: Double, lastOutput: Double) -> State {
        if ended != nil { return status == 0 ? .finished : .failed }
        let silence = time - max(lastOutput, started)
        switch report {
        case .waiting: return .waiting
        case .ready: return .ready
        case .working, .thinking, .failure:
            if silence > Self.interrupted { return .ready }
            return report == .working ? .working : .thinking
        case nil: return silence < Self.recent ? .working : thinks ? .thinking : .quiet
        }
    }
}
