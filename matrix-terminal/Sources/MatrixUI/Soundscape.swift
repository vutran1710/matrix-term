// Plays the opening theme, the falling code, the keys and the dive between tabs. All of it happens on a queue of its own, because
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
    private var keys: [AVAudioPlayer] = [], returns: [AVAudioPlayer] = []
    private var lastKey = 0
    /// Forwards and back, made for the length of the picture in use.
    private var dives: [Bool: AVAudioPlayer] = [:], diveLength = 0.0

    /// The level last asked for. Belongs to the main thread.
    private var asked = 0.0

    /// Gets the theme, which climbs for `rise` seconds, and the keys ready, so nothing has to wait for them later.
    func prepare(rise: Double) {
        queue.async { [self] in
            if rise > 0 { theme = Self.player(Sound.opening(rise: rise).wav) }
            guard let press = Self.recording("key") else { return }
            keys = (0..<10).compactMap { Self.player(Sound.key(take: $0, press: press).wav) }
            returns = (0..<2).compactMap { Self.player(Sound.key(take: $0, isReturn: true, press: press).wav) }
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
                if rain == nil {
                    guard var falling = Self.recording("rain") else { return }
                    falling.loop(seam: 1)
                    rain = Self.player(falling.wav)
                    rain?.numberOfLoops = -1
                    rain?.volume = 0
                }
                if rain?.isPlaying == false { rain?.play() }
                rain?.setVolume(Float(0.22 * level.squareRoot()), fadeDuration: 0.5)
            } else {
                rain?.setVolume(0, fadeDuration: 0.5)
                // A silent player would still keep the audio hardware, and so the Mac, awake.
                queue.asyncAfter(deadline: .now() + 0.6) { [self] in if rainLevel == 0 { rain?.pause() } }
            }
        }
    }

    func key(isReturn: Bool) {
        queue.async { [self] in
            let takes = isReturn ? returns : keys
            guard !takes.isEmpty else { return }
            // Any note but the one just heard. The takes run through the scale's five notes again and again.
            let choices = takes.indices.filter { isReturn || $0 % 5 != lastKey % 5 }, next = choices.randomElement()!
            if !isReturn { lastKey = next }
            let take = takes[next]
            take.currentTime = 0
            take.volume = .random(in: 0.22...0.32)
            take.play()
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
