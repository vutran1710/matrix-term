// Prints measurements to stderr when MATRIX_STATS=1: key-to-screen time per keystroke, and frames drawn per second with their GPU time.
import Foundation

final class Stats: @unchecked Sendable {
    static let shared: Stats? = ProcessInfo.processInfo.environment["MATRIX_STATS"] == "1" ? Stats() : nil
    private let lock = NSLock()
    private var frames = 0, gpu = 0.0, waited = 0.0

    private init() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            let (n, busy, blocked) = lock.withLock { defer { (frames, gpu, waited) = (0, 0, 0) }; return (frames, gpu, waited) }
            log(String(format: "frames %d, gpu %.2f ms each, blocked %.0f ms", n, n > 0 ? busy / Double(n) * 1000 : 0, blocked * 1000))
        }
    }

    func frame(gpu seconds: Double) {
        lock.withLock { (frames, gpu) = (frames + 1, gpu + seconds) }
    }

    /// Time the main thread spent waiting for a free frame buffer.
    func blocked(_ seconds: Double) { lock.withLock { waited += seconds } }

    func key(at pressed: TimeInterval, shownAt shown: TimeInterval) {
        if shown > 0 { log(String(format: "key %.1f ms", (shown - pressed) * 1000)) }
    }

    private func log(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
}
