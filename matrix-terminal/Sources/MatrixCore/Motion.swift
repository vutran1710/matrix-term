// The effect settings: how strong and how long everything is, and which preset applies right now.
// The values live in reference/presets.json, tuned in the lab; times there are milliseconds, strengths percent.
import Foundation

public struct Motion: Codable, Equatable, Sendable {
    public var zone, rglow, drip, bind, boot, flash, glide, decode, stagger, scroll, tab, split, clear, err, idle, rain, react, glow: Double

    public enum Preset: String, CaseIterable, Sendable {
        case daily = "Daily", cinematic = "Cinematic", overload = "Overload", still = "Still"

        /// What to run given the system's wishes. The person's choice itself is never changed.
        public func adapted(reduceMotion: Bool, lowPower: Bool) -> Preset {
            if reduceMotion { return .still }
            return lowPower && (self == .cinematic || self == .overload) ? .daily : self
        }
    }

    public static func load(from url: URL) throws -> [Preset: Motion] {
        let named = try JSONDecoder().decode([String: Motion].self, from: Data(contentsOf: url))
        return Dictionary(uniqueKeysWithValues: Preset.allCases.map { ($0, named[$0.rawValue]!) })
    }
}
