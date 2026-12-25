// The sound of the error glitch, made from numbers when the app starts: a low thump under short bursts of
// broken tone and noise. It has the length, the fade and the stutter of the picture in Shaders.metal.
import AppKit

@MainActor final class GlitchSound {
    private static let rate = 44100.0, length = 0.42
    /// Several takes, so failures in a row do not sound like a recording.
    private let takes = (1...3).compactMap { NSSound(data: GlitchSound.wave(seed: UInt64($0))) }
    private var next = 0, last = -1.0

    /// `strength` is the picture's, 0 to 1.
    func play(strength: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        // A script full of failures should not become a machine gun.
        guard strength > 0, !takes.isEmpty, now - last > 0.25 else { return }
        last = now
        let take = takes[next % takes.count]
        next += 1
        take.stop()
        take.volume = Float(0.15 + 0.45 * strength)
        take.play()
    }

    /// One take as a WAV file.
    static func wave(seed: UInt64) -> Data {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func random() -> Double {  // the same take on every start
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        let count = Int(rate * length), slice = Int(rate / 34)  // the picture jumps 34 times a second
        var samples: [Int16] = []
        var tone = 0.0, kind = 0, held = 0.0, phase = 0.0, smooth = 0.0
        for i in 0..<count {
            if i % slice == 0 {
                kind = i == 0 ? 1 : [0, 1, 1, 2, 2][Int(random() * 5)]  // gap, tone or noise
                tone = 90 * pow(2, (random() * 4).rounded(.down)) * (1 + random())
            }
            let t = Double(i) / rate, fade = pow(1 - t / length, 2)
            phase += tone / rate
            if i % 9 == 0 { held = random() * 2 - 1 }  // coarse steps make it sound digital
            let burst = kind == 0 ? 0 : kind == 1 ? (phase.truncatingRemainder(dividingBy: 1) < 0.5 ? 0.5 : -0.5) : held * 0.6
            smooth += (burst - smooth) * 0.45  // takes the sting out of the highest tones
            let thump = sin(2 * .pi * (48 * t + 3 * (1 - exp(-t * 18)))) * exp(-t * 11)
            let attack = min(1, t / 0.002)
            samples.append(Int16(max(-1, min(1, (smooth * 0.75 + thump * 0.55) * fade * attack)) * 32000))
        }
        func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let size = UInt32(count * 2)
        var file = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        file += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(rate)) + bytes(UInt32(rate) * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
        file += Data("data".utf8) + bytes(size)
        samples.forEach { file += bytes($0) }
        return file
    }
}
