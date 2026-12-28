// The app's own colours. They are designed in green, and a chosen hue turns all of them together.
import Foundation

public struct Palette: Equatable, Sendable {
    /// The hue the look was designed in, in degrees.
    public static let green = 142.0
    /// From lime to violet. Beyond lie amber and red, which are kept for warnings and errors.
    public static let hues = 75.0...285.0

    public let foreground, background, cursor, hot: RGB
    private let shift: Double

    public init(hue: Double = green) {
        shift = min(max(hue, Self.hues.lowerBound), Self.hues.upperBound) - Self.green
        foreground = Self.turn(Theme.foreground, shift)
        background = Self.turn(Theme.background, shift)
        cursor = Self.turn(Theme.cursor, shift)
        hot = Self.turn(RGB(214, 255, 232), shift)
    }

    /// One of the design's greens in the chosen hue. Its reds and ambers, white and black stay as they are.
    public func color(_ c: RGB) -> RGB { Self.turn(c, shift) }

    private static func turn(_ c: RGB, _ shift: Double) -> RGB {
        guard shift != 0, c.g > c.r, c.g >= c.b else { return c }
        let top = Double(c.g), low = Double(min(c.r, c.b)), spread = top - low
        let hue = 120 + 60 * (Double(c.b) - Double(c.r)) / spread + shift
        func channel(_ from: Double) -> UInt8 {  // red, green and blue are the same curve a third of a turn apart
            let k = (from + hue / 60).truncatingRemainder(dividingBy: 6)
            return UInt8((top - spread * max(0, min(k, 4 - k, 1))).rounded())
        }
        let turned = RGB(channel(5), channel(3), channel(1)), white = RGB(255, 255, 255)
        // Blue looks far darker than green, so it is mixed with white until some of the brightness is back; more would wash it out.
        let wanted = Tint.luminance(c) * 0.6
        var part = 0.0, step = 0.5
        while Tint.luminance(turned) < wanted, step > 0.004 {
            if Tint.luminance(turned.mixed(with: white, part + step)) <= wanted { part += step }
            step /= 2
        }
        return turned.mixed(with: white, part)
    }
}
