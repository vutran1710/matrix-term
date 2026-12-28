// The colour tint keeps meaning and readability, and the preset in use respects the system's wishes.
@testable import MatrixCore
import Testing

private func text(_ c: RGB) -> RGB { Tint.world(Palette()).apply(fg: c, bg: nil).fg }

@Suite struct TintTests {
    @Test func brighterInputStaysBrighter() {
        let greys = stride(from: UInt8(60), through: 250, by: 10).map { Tint.luminance(text(RGB($0, $0, $0))) }
        #expect(zip(greys, greys.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test(arguments: [RGB(255, 0, 0), RGB(204, 102, 102), RGB(255, 107, 128)])
    func redStaysRed(c: RGB) {
        let t = text(c)
        #expect(Int(t.r) > Int(t.g) + 60 && Int(t.r) > Int(t.b) + 60)
    }

    @Test(arguments: [RGB(255, 255, 0), RGB(255, 193, 7), RGB(240, 198, 116)])
    func yellowDiffersFromGreen(c: RGB) {
        let t = text(c)
        #expect(t.r > t.g && Int(t.g) > Int(t.b) + 40)
    }

    @Test(arguments: [RGB(0, 0, 255), RGB(128, 128, 128), RGB(138, 190, 183), RGB(200, 100, 255)])
    func everythingElseTurnsGreen(c: RGB) {
        let t = text(c)
        #expect(t.g > t.r && t.g > t.b)
    }

    @Test(arguments: [RGB(30, 30, 46), RGB(61, 1, 0), RGB(2, 40, 0)])
    func darkBackgroundsStayDark(c: RGB) {
        #expect(Tint.luminance(Tint.world(Palette()).apply(fg: RGB(255, 255, 255), bg: c).bg!) < 0.05)
    }

    @Test(arguments: [
        (RGB(255, 255, 255), RGB(0, 0, 255)),
        (RGB(0, 0, 0), RGB(255, 255, 0)),
        (RGB(0, 0, 0), RGB(138, 190, 183)),
        (RGB(255, 255, 255), RGB(204, 0, 0)),
        (RGB(0, 0, 0), RGB(255, 80, 80)),
    ])
    func readableTextStaysReadable(fg: RGB, bg: RGB) {
        let t = Tint.world(Palette()).apply(fg: fg, bg: bg)
        #expect(Tint.contrast(t.fg, t.bg!) >= 3)
    }

    @Test func originalColoursStillFollowTheMainColour() {
        let p = Palette(hue: 230), t = Tint.original(p).apply(fg: Theme.background, bg: Theme.foreground)
        #expect(t.fg == p.background && t.bg == p.foreground)
    }

    @Test func originalColoursPassThrough() {
        let t = Tint.original(Palette()).apply(fg: RGB(1, 2, 3), bg: RGB(4, 5, 6))
        #expect(t.fg == RGB(1, 2, 3) && t.bg == RGB(4, 5, 6))
    }
}

@Suite struct PresetTests {
    @Test(arguments: [
        (.cinematic, false, false, .cinematic),
        (.cinematic, true, false, .still),
        (.overload, true, true, .still),
        (.cinematic, false, true, .daily),
        (.overload, false, true, .daily),
        (.daily, false, true, .daily),
        (.still, false, true, .still),
    ] as [(Motion.Preset, Bool, Bool, Motion.Preset)])
    func presetInUse(chosen: Motion.Preset, reduceMotion: Bool, lowPower: Bool, expected: Motion.Preset) {
        #expect(chosen.adapted(reduceMotion: reduceMotion, lowPower: lowPower) == expected)
    }
}

@Suite struct FontTests {
    @Test(arguments: [("Menlo", true), ("Courier New", true), ("Helvetica", false), ("Times New Roman", false)])
    func onlyMonospacedFamiliesAreOffered(family: String, offered: Bool) {
        #expect(monospacedFamilies().contains(family) == offered)
    }
}

@Suite struct PaletteTests {
    private static let greens = [Theme.foreground, Theme.background, Theme.cursor, RGB(214, 255, 232), RGB(24, 84, 56)]

    @Test(arguments: greens)
    func theDesignsOwnHueChangesNothing(c: RGB) { #expect(Palette().color(c) == c) }

    @Test(arguments: [RGB(255, 84, 71), RGB(242, 204, 84), RGB(255, 255, 255), RGB(0, 0, 0)])
    func colorsWithAMeaningStay(c: RGB) { #expect(Palette(hue: 230).color(c) == c) }

    /// Channels by index: red, green, blue.
    @Test(arguments: [(80.0, 1, 2), (200, 2, 0), (230, 2, 0), (280, 2, 1)])
    func hueDecidesWhichChannelLeads(hue: Double, strongest: Int, weakest: Int) {
        let c = Palette(hue: hue).foreground, channels = [c.r, c.g, c.b]
        #expect(channels[strongest] == channels.max() && channels[weakest] == channels.min())
    }

    @Test(arguments: Array(stride(from: 75.0, through: 285, by: 15)))
    func textIsReadableInEveryHue(hue: Double) {
        let p = Palette(hue: hue)
        #expect(Tint.contrast(p.foreground, p.background) >= 6)
    }
}
