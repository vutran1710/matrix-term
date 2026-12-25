// Prints measurements to stderr when MATRIX_STATS=1: key-to-screen time per keystroke, and frames drawn per second.
import Foundation

final class Stats: @unchecked Sendable {
    static let shared: Stats? = ProcessInfo.processInfo.environment["MATRIX_STATS"] == "1" ? Stats() : nil
    private let lock = NSLock()
    private var frames = 0

    private init() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            let n = lock.withLock { defer { frames = 0 }; return frames }
            log("frames \(n)")
        }
    }

    func frame() { lock.withLock { frames += 1 } }

    func key(at pressed: TimeInterval, shownAt shown: TimeInterval) {
        if shown > 0 { log(String(format: "key %.1f ms", (shown - pressed) * 1000)) }
    }

    private func log(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
}
