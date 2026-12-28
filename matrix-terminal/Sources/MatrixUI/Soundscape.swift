// Plays the opening theme, the falling code, text as it arrives and the dive between tabs. All of it happens on a queue of its own, because
// waking the audio hardware can take a moment and a keystroke must never wait for it.
import AVFoundation
import MatrixCore
import QuartzCore

final class Soundscape: @unchecked Sendable {
    // Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "sound", qos: .userInitiated)
    private var theme: AVAudioPlayer?
    private var rain: AVAudioPlayer?
    private var rainLevel = 0.0
    /// The same code again, deeper, for text that arrives; and when it is to stop.
    private var code: AVAudioPlayer?
    private var codeEnds = 0.0
    /// Forwards and back, made for the length of the picture in use.
    private var dives: [Bool: AVAudioPlayer] = [:], diveLength = 0.0

    /// The level last asked for. Belongs to the main thread.
    private var asked = 0.0

    /// Gets the theme, which climbs for `rise` seconds, and the code ready, so nothing has to wait for them later.
    func prepare(rise: Double) {
        queue.async { [self] in
            if rise > 0 { theme = Self.player(Sound.opening(rise: rise).wav) }
            if let code = Self.recording("rain") {
                // At its own pitch it is shrill, and rather cheerful.
                var falling = code.prefix(seconds: 20).stretched(by: 1 / 0.6).without(below: 250), near = Sound.mutter(code: code.prefix(seconds: 8))
                near.loop(seam: 1)
                falling.loop(seam: 1)
                (rain, self.code) = (Self.player(falling.wav), Self.player(near.wav))
                for player in [rain, self.code] {
                    player?.numberOfLoops = -1
                    player?.volume = 0
                }
            }
        }
    }

    /// Starts the theme, in time with the picture.
    func open() {
        let start = CACurrentMediaTime()
        queue.async { [self] in
            guard let theme else { return }
            theme.volume = 0.6
            // If it was not ready yet, joining in late keeps the hit where the picture has it.
            let late = CACurrentMediaTime() - start
            if late > 0.05 { theme.currentTime = late }
            theme.play()
            queue.asyncAfter(deadline: .now() + theme.duration + 1) { [self] in self.theme = nil }
        }
    }

    func stopOpening() {
        queue.async { [self] in
            theme?.setVolume(0, fadeDuration: 0.3)
            queue.asyncAfter(deadline: .now() + 0.35) { [self] in theme = nil }
        }
    }

    /// Lets the code be heard falling; 0 is silence, 1 a downpour. Cheap to call for every frame.
    func setRain(_ level: Double) {
        guard abs(level - asked) > 0.03 || (level == 0) != (asked == 0) else { return }
        asked = level
        queue.async { [self] in
            rainLevel = level
            if level > 0 {
                if rain?.isPlaying == false { rain?.play() }
                rain?.setVolume(Float(0.22 * level.squareRoot()), fadeDuration: 0.5)
            } else {
                rain?.setVolume(0, fadeDuration: 0.5)
                // A silent player would still keep the audio hardware, and so the Mac, awake.
                queue.asyncAfter(deadline: .now() + 0.6) { [self] in if rainLevel == 0 { rain?.pause() } }
            }
        }
    }

    /// Text starts to appear: the code comes forward for `seconds`. Text that keeps coming keeps it going, but it
    /// steps back after the first moment.
    func text(seconds: Double) {
        queue.async { [self] in
            guard let code else { return }
            let now = CACurrentMediaTime(), isGoing = now < codeEnds
            codeEnds = max(codeEnds, now + seconds)
            guard !isGoing else { return }
            if !code.isPlaying {
                code.currentTime = .random(in: 0..<max(0.1, code.duration - 2))  // another piece of it each time
                code.play()
            }
            code.setVolume(0.34, fadeDuration: 0.02)
            queue.asyncAfter(deadline: .now() + 0.4) { code.setVolume(0.15, fadeDuration: 1.2) }
            endText(after: seconds)
        }
    }

    private func endText(after seconds: Double) {
        queue.asyncAfter(deadline: .now() + seconds) { [self] in
            let left = codeEnds - CACurrentMediaTime()
            if left > 0.01 { return endText(after: left) }
            codeEnds = 0
            code?.setVolume(0, fadeDuration: 0.25)
            queue.asyncAfter(deadline: .now() + 0.3) { [self] in if codeEnds == 0 { code?.pause() } }
        }
    }

    /// The camera crosses to another tab, which takes `seconds`.
    func dive(seconds: Double, back: Bool) {
        queue.async { [self] in
            if diveLength != seconds { (dives, diveLength) = ([:], seconds) }
            if dives[back] == nil, let whoosh = Self.recording("dive") {
                dives[back] = Self.player(Sound.dive(seconds: seconds, back: back, whoosh: whoosh).wav)
            }
            // Tabs flicked through quickly: only the last dive is heard.
            dives[!back]?.stop()
            guard let dive = dives[back] else { return }
            dive.currentTime = 0
            dive.volume = 0.5
            dive.play()
        }
    }

    /// A bundled recording. They are all stereo, at the rate of `Sound`.
    private static func recording(_ name: String) -> Sound? {
        guard let file = try? AVAudioFile(forReading: resource("Sounds/\(name).m4a")),
              file.processingFormat.channelCount == 2, file.processingFormat.sampleRate == Sound.rate,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let sides = buffer.floatChannelData else { return nil }
        let count = Int(buffer.frameLength)
        return Sound(left: Array(UnsafeBufferPointer(start: sides[0], count: count)), right: Array(UnsafeBufferPointer(start: sides[1], count: count)))
    }

    private static func player(_ file: Data) -> AVAudioPlayer? {
        let player = try? AVAudioPlayer(data: file)
        player?.prepareToPlay()
        return player
    }
}
