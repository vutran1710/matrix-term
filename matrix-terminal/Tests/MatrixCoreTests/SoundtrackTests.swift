// The sounds are safe to play, and the theme and the dive keep time with the picture.
@testable import MatrixCore
import Foundation
import Testing

private func loudness(_ s: Sound, _ from: Double, _ to: Double) -> Float {
    let part = s.left[Int(from * Sound.rate)..<Int(to * Sound.rate)]
    return (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
}

@Suite struct SoundtrackTests {
    @Test(arguments: [1.1, 2.4, 3.4])
    func themeClimbsHitsAndEndsInSilence(rise: Double) {
        let s = Sound.opening(rise: rise)
        #expect((s.left + s.right).allSatisfy { $0.isFinite && abs($0) <= 0.95 })
        #expect(abs(s.seconds - rise - Sound.afterHit) < 0.01)
        let start = loudness(s, 0, rise * 0.25), climb = loudness(s, rise * 0.7, rise * 0.95), hit = loudness(s, rise, rise + 0.2)
        #expect(start < climb && climb < hit)
        #expect(abs(s.left.last!) < 0.001 && abs(s.right.last!) < 0.001)
    }

    /// A second of a tone that fades in and out, in place of a recording.
    private var recording: Sound {
        let tone = (0..<44100).map { Float(sin(Double($0) * 0.05) * sin(Double($0) / 44100 * .pi) * 0.3) }
        return Sound(left: tone, right: tone)
    }

    @Test func loopsRunOnWithoutAClick() {
        let ramp = (0..<44100).map { Float($0) / 44100 }
        var s = Sound(left: ramp, right: ramp)
        s.loop(seam: 0.25)
        #expect(abs(s.seconds - 0.75) < 0.001)
        #expect(abs(s.left.last! - s.left.first!) < 0.001 && abs(s.right.last! - s.right.first!) < 0.001)
    }

    @Test func theMutterIsSafeToPlay() {
        let s = Sound.mutter(code: recording)
        #expect((s.left + s.right).allSatisfy { $0.isFinite && abs($0) <= 0.65 } && s.peak > 0.5)
        #expect(abs(s.seconds - 1.9) < 0.001)
    }

    @Test func onlyTheRumbleGoes() {  // the recording is a tone of 351 Hz
        #expect(loudness(recording.without(below: 3000), 0, 1) < loudness(recording, 0, 1) * 0.05)
        #expect(loudness(recording.without(below: 20), 0, 1) > loudness(recording, 0, 1) * 0.95)
    }

    @Test func stretchingMakesItLongerAndDeeper() {
        func crossings(_ s: Sound) -> Double { Double(zip(s.left, s.left.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count) / s.seconds }
        let slow = recording.stretched(by: 2)
        #expect(abs(slow.seconds - 2) < 0.001 && abs(crossings(slow) / crossings(recording) - 0.5) < 0.02)
        #expect(abs(slow.prefix(seconds: 0.5).seconds - 0.5) < 0.001)
    }

    @Test func divesFollowThePictureWithinLimits() {
        func length(_ seconds: Double, back: Bool = false) -> Double { Sound.dive(seconds: seconds, back: back, whoosh: recording).seconds }
        #expect(abs(length(0.95) - 1.14) < 0.01)
        #expect(abs(length(0.1) - 0.65) < 0.01 && abs(length(5) - 1.3) < 0.01)
        #expect(length(0.95, back: true) > length(0.95))
    }

    @Test func wavHeaderMatchesItsContent() {
        let s = recording, file = s.wav
        #expect(file.count == 44 + s.left.count * 4)
        #expect(file.prefix(4) == Data("RIFF".utf8) && file[8..<12] == Data("WAVE".utf8))
    }
}
