// The app's sounds as numbers: the opening theme is made here from nothing, the others from short recordings.
// Everything here is plain arithmetic: the same input gives the same sound.
import Foundation

public struct Sound: Sendable {
    public static let rate = 44100.0

    public private(set) var left: [Float], right: [Float]
    public var seconds: Double { Double(left.count) / Self.rate }

    init(seconds: Double) {
        left = Array(repeating: 0, count: Int(seconds * Self.rate))
        right = left
    }

    /// Samples at `rate`, as many on the left as on the right.
    public init(left: [Float], right: [Float]) { (self.left, self.right) = (left, right) }

    var peak: Float { max(left.lazy.map(abs).max() ?? 0, right.lazy.map(abs).max() ?? 0) }

    /// The sound as a 16-bit stereo WAV file.
    public var wav: Data {
        var samples: [Int16] = []
        samples.reserveCapacity(left.count * 2)
        for (l, r) in zip(left, right) {
            samples.append(Int16(max(-1, min(1, l)) * 32000).littleEndian)
            samples.append(Int16(max(-1, min(1, r)) * 32000).littleEndian)
        }
        func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let size = UInt32(samples.count * 2), rate = UInt32(Self.rate)
        var file = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        file += bytes(UInt16(1)) + bytes(UInt16(2)) + bytes(rate) + bytes(rate * 4) + bytes(UInt16(4)) + bytes(UInt16(16))
        file += Data("data".utf8) + bytes(size)
        return file + samples.withUnsafeBytes { Data($0) }
    }

    // MARK: The sounds

    /// How long the opening theme goes on after its hit.
    static let afterHit = 10.5

    /// The opening theme. It climbs for `rise` seconds, while the rain falls over the empty window, hits as the
    /// first prompt stands there, then drives on for four bars and dies away.
    public static func opening(rise: Double) -> Sound {
        var s = Sound(seconds: rise + afterHit), random = Random(seed: 7)
        let step = 60.0 / 132 / 4, bar = step * 16, end = rise + bar * 4

        // The climb: a cluster of low brass that opens up, breath behind it and code trickling faster and faster.
        for (i, note) in [38, 45, 50, 51, 57].enumerated() {
            for detune in [-0.09, 0.08] {
                s.saw(note: Double(note) + detune, at: 0, for: rise, gain: 0.15, pan: Double(i - 2) * 0.3 + detune * 3,
                      cutoff: { 140 + 2600 * $0 * $0 }, level: { 0.1 * min(1, $0 * 30) + 0.9 * pow($0, 2.2) })
            }
        }
        s.noise(at: 0, for: rise, gain: 0.3, cutoff: { 400 + 7000 * $0 }, level: { pow($0, 3) }, &random)
        for i in 0..<Int(rise * 16) {
            let at = rise * sqrt(Double(i) / (rise * 16))
            s.drip(at: at, gain: 0.05 + 0.07 * at / rise, &random)
        }

        // The drive: one hammering bass line under two slow, dark chords.
        s.saw(note: 26, at: 0, for: rise + afterHit, gain: 0.16, pan: 0, cutoff: { _ in 130 },
              level: { [length = rise + afterHit] x in min(1, x * length / rise) * min(1, (1 - x) * 3) })
        let line = [0, 0, 12, 0, 0, 10, 0, 7, 0, 0, 12, 0, 13, 12, 7, 3]
        for i in 0..<64 {
            let root = i < 32 ? 38 : 34, accent = i % 4 == 0 ? 1.0 : 0.7
            s.saw(note: Double(root + line[i % 16]), at: rise + Double(i) * step, for: step * 1.5, gain: 0.3 * accent, pan: i % 2 == 0 ? -0.2 : 0.2,
                  cutoff: { 180 + (900 + 28 * Double(i)) * exp(-$0 * 5) }, level: { min(1, $0 * 40) * pow(1 - $0, 1.5) })
            s.noise(at: rise + Double(i) * step, for: 0.04, gain: i % 4 == 2 ? 0.16 : 0.06, cutoff: { _ in 9000 }, level: { pow(1 - $0, 3) }, &random)
        }
        for (k, chord) in [[50, 53, 57, 64], [50, 53, 57, 65], [46, 53, 58, 64], [45, 52, 58, 61]].enumerated() {
            for (i, note) in chord.enumerated() {
                for detune in [-0.07, 0.07] {
                    s.saw(note: Double(note) + detune, at: rise + Double(k) * bar, for: bar * 1.04, gain: 0.1, pan: Double(i) * 0.4 - 0.6 + detune * 3,
                          cutoff: { 300 + (1300 + 500 * Double(k)) * $0 }, level: { min(1, $0 * 12) * (0.35 + 0.65 * $0 * $0) * min(1, (1 - $0) * 25) })
                }
            }
        }
        // The end rings out on an open fifth, with a last few drops.
        for (i, note) in [38, 45, 50, 57].enumerated() {
            for detune in [-0.06, 0.06] {
                s.saw(note: Double(note) + detune, at: end, for: rise + afterHit - end, gain: 0.17, pan: Double(i) * 0.4 - 0.6,
                      cutoff: { 160 + 2200 * exp(-$0 * 4) }, level: { min(1, $0 * 200) * pow(1 - $0, 2) })
            }
        }
        for _ in 0..<14 { s.drip(at: end + 2.2 * random.next(), gain: 0.06, &random) }
        s.boom(at: 0, gain: 0.4, &random)  // the first drops fall
        for (at, gain) in [(0, 1), (bar * 2, 0.8), (bar * 3.5, 0.5), (bar * 3.75, 0.65), (bar * 4, 1)] { s.boom(at: rise + at, gain: gain, &random) }

        s.reverberate(0.3)
        s.finish(peak: 0.9, fadeOut: 1)
        return s
    }

    /// Code up close, for text that arrives: the falling code slowed to a mutter, with a thin edge of two voices a half-step
    /// apart. Nothing in it is low or echoes for long, or it would turn to mud.
    public static func mutter(code: Sound) -> Sound {
        var s = code.stretched(by: 1.9).without(below: 320)
        let top = max(s.peak, 0.001)
        for i in s.left.indices {
            s.left[i] /= top
            s.right[i] /= top
        }
        for (note, pan) in [(62.0, -0.6), (63.0, 0.6)] {
            s.saw(note: note, at: 0, for: s.seconds, gain: 0.09, pan: pan, cutoff: { 1100 + 400 * sin($0 * 60 + note) }, level: { 0.75 + 0.25 * sin($0 * 95 + note * 2) })
        }
        s.reverberate(0.05)
        s.finish(peak: 0.6, fadeOut: 0)
        return s
    }

    /// The dive between tabs, from a recorded whoosh: about as long as the picture, and lower on the way back.
    public static func dive(seconds: Double, back: Bool, whoosh: Sound) -> Sound {
        // Within limits, because the pitch changes with the length.
        let stretch = min(max(seconds * 1.2 / whoosh.seconds, 0.65), 1.3) * (back ? 1.18 : 1)
        return whoosh.stretched(by: stretch)
    }

    // MARK: Voices

    /// Calls `body` for each sample of a stretch, with how far along it is, 0 to 1, and adds what it returns.
    private mutating func add(at: Double, for length: Double, pan: Double, _ body: (Double) -> Double) {
        let from = Int(at * Self.rate), count = Int(length * Self.rate)
        let l = Float(min(1, 1 - pan)), r = Float(min(1, 1 + pan))
        for i in 0..<max(0, min(count, left.count - from)) {
            let v = Float(body(Double(i) / Double(count)))
            left[from + i] += v * l
            right[from + i] += v * r
        }
    }

    private mutating func saw(note: Double, at: Double, for length: Double, gain: Double, pan: Double, cutoff: (Double) -> Double, level: (Double) -> Double) {
        let dt = 440 * pow(2, (note - 69) / 12) / Self.rate
        var phase = (note * 0.37).truncatingRemainder(dividingBy: 1), a = 0.0, b = 0.0, k = 0.0, amount = 0.0, n = 0
        add(at: at, for: length, pan: max(-1, min(1, pan))) { x in
            // The slow parts are worked out only now and then.
            if n % 32 == 0 { (k, amount) = (1 - exp(-2 * .pi * cutoff(x) / Self.rate), level(x) * gain) }
            n += 1
            phase += dt
            if phase >= 1 { phase -= 1 }
            var v = 2 * phase - 1
            if phase < dt { let p = phase / dt; v -= 2 * p - p * p - 1 }  // rounds the jump, which would whistle
            else if phase > 1 - dt { let p = (phase - 1) / dt; v -= p * p + 2 * p + 1 }
            a += (v - a) * k
            b += (a - b) * k
            return b * amount
        }
    }

    private mutating func noise(at: Double, for length: Double, gain: Double, pan: Double = 0, cutoff: (Double) -> Double, level: (Double) -> Double, _ random: inout Random) {
        var low = 0.0, deep = 0.0
        add(at: at, for: length, pan: pan) { x in
            low += (random.next() * 2 - 1 - low) * (1 - exp(-2 * .pi * cutoff(x) / Self.rate))
            deep += (low - deep) * 0.02  // no rumble
            return (low - deep) * gain * level(x)
        }
    }

    private mutating func sine(at: Double, for length: Double, gain: Double, pan: Double, pitch: (Double) -> Double, level: (Double) -> Double) {
        var phase = 0.0
        add(at: at, for: length, pan: pan) { x in
            phase += pitch(x) / Self.rate
            return sin(2 * .pi * phase) * gain * level(x)
        }
    }

    /// One glyph of rain: a high, falling, glassy blip.
    private mutating func drip(at: Double, gain: Double, _ random: inout Random) {
        let scale = [0.0, 3, 5, 7, 10], note = 86 + scale[Int(random.next() * 5)] + 12 * (random.next() * 2).rounded(.down)
        let tone = 440 * pow(2, (note - 69) / 12)
        sine(at: at, for: 0.09 + 0.12 * random.next(), gain: gain, pan: random.next() * 1.8 - 0.9, pitch: { tone * (1 - 0.18 * $0) },
             level: { min(1, $0 * 50) * exp(-$0 * 6) * (1 - $0) })
    }

    private mutating func boom(at: Double, gain: Double, _ random: inout Random) {
        sine(at: at, for: 1.8, gain: 0.95 * gain, pan: 0, pitch: { 36 + 90 * exp(-$0 * 40) }, level: { min(1, $0 * 500) * exp(-$0 * 5) * (1 - $0) })
        noise(at: at, for: 0.5, gain: 0.8 * gain, cutoff: { 200 + 2500 * exp(-$0 * 12) }, level: { exp(-$0 * 9) * (1 - $0) }, &random)
    }

    // MARK: The whole

    /// The sound played slower, and so deeper, when `factor` is above 1.
    public func stretched(by factor: Double) -> Sound {
        var s = Sound(seconds: seconds * factor)
        for i in s.left.indices {
            let at = Double(i) / factor, k = Int(at), part = Float(at - Double(k))
            guard k + 1 < left.count else { break }
            s.left[i] = left[k] + (left[k + 1] - left[k]) * part
            s.right[i] = right[k] + (right[k + 1] - right[k]) * part
        }
        return s
    }

    /// The sound without its rumble: what lies below `pitch`, in hertz, fades away.
    public func without(below pitch: Double) -> Sound {
        let k = Float(1 - exp(-2 * .pi * pitch / Self.rate))
        func thin(_ side: [Float]) -> [Float] {
            var a: Float = 0, b: Float = 0
            return side.map { v in
                a += (v - a) * k
                let once = v - a
                b += (once - b) * k
                return once - b
            }
        }
        return Sound(left: thin(left), right: thin(right))
    }

    /// The first `seconds` of it.
    public func prefix(seconds: Double) -> Sound {
        let count = min(left.count, Int(seconds * Self.rate))
        return Sound(left: Array(left[..<count]), right: Array(right[..<count]))
    }

    /// Puts the sound in a large room.
    private mutating func reverberate(_ wet: Float) {
        func room(_ dry: [Float], _ delays: [Int]) -> [Float] {
            var out = [Float](repeating: 0, count: dry.count)
            for d in delays {
                var line = [Float](repeating: 0, count: d), at = 0, soft: Float = 0
                for i in dry.indices {
                    let v = line[at]
                    soft += (v - soft) * 0.45
                    line[at] = dry[i] + soft * 0.82
                    out[i] += v
                    at = at + 1 == d ? 0 : at + 1
                }
            }
            return out
        }
        let l = room(left, [1557, 1871, 2411, 3067]), r = room(right, [1613, 1949, 2333, 3181])
        for i in left.indices {
            left[i] += l[i] * wet
            right[i] += r[i] * wet
        }
    }

    /// Blends the last `seam` seconds into the first and drops them, so the end runs on into the start.
    public mutating func loop(seam: Double) {
        let n = min(Int(seam * Self.rate), left.count / 2), count = left.count - n
        for i in 0..<n {
            let x = Float(i) / Float(n), fadeIn = x.squareRoot(), fadeOut = (1 - x).squareRoot()
            left[i] = left[i] * fadeIn + left[count + i] * fadeOut
            right[i] = right[i] * fadeIn + right[count + i] * fadeOut
        }
        left.removeLast(n)
        right.removeLast(n)
    }

    /// Rounds off the loudest moments, sets the peak and fades out the end.
    private mutating func finish(peak: Float, fadeOut: Double) {
        let top = self.peak
        guard top > 0 else { return }
        let drive = 1.4 / top, level = peak / tanh(1.4), fade = Float(max(1, fadeOut * Self.rate)), count = left.count
        for i in 0..<count {
            let end = fadeOut > 0 ? min(1, Float(count - 1 - i) / fade) : 1
            left[i] = tanh(left[i] * drive) * level * end
            right[i] = tanh(right[i] * drive) * level * end
        }
    }

    private struct Random {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        /// 0 up to 1.
        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
    }
}
