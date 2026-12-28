// Draws the world into a Metal layer: a glow pass, the scene, then bloom. It decides nothing about
// when to draw; TerminalView does that.
import AppKit
import MatrixCore
import Metal
import os
import QuartzCore

final class Renderer {
    /// Space around the grid, in points.
    static let padding: CGFloat = 12

    // Mirrors of the structs in Shaders.metal.
    private struct GPUCell {
        var glyph, fg, bg, line, was, wasFg: UInt32
        var start, duration, heat: Float
        var flags: UInt32
    }

    private struct Uniforms {
        var background: SIMD4<Float>
        var place, grid, count, more: SIMD4<Int32>
        var time, tune, zoom, view, door, rain, main, pale, title: SIMD4<Float>
    }

    private struct GPUAgent {
        var area, data: SIMD4<Int32>
        var look, more: SIMD4<Float>
    }

    private struct GPUPane {
        var area, data: SIMD4<Int32>
        var state, trail, cursor, shape: SIMD4<Float>
    }

    private struct GPUZone {
        var area, light: SIMD4<Float>
    }

    let device = MTLCreateSystemDefaultDevice()!
    var tint = Tint.world(Palette()) { didSet { encoded = [:] } }
    var palette = Palette()
    private(set) var atlas: GlyphAtlas { didSet { encoded = [:] } }

    private let commands: MTLCommandQueue
    private let glowPass, scenePass, downPass, blurPass, addPass: MTLRenderPipelineState
    /// Each pane's cells as last encoded, so only panes that changed are done again.
    private var encoded: [Int: (version: Int, epoch: Double, cells: [GPUCell])] = [:]
    /// Frames handed over but not on screen yet. Asking for a fourth would block the main thread, and with it typing.
    private let queued = OSAllocatedUnfairLock(initialState: 0)
    private var glow, sharp, soft, spare: MTLTexture?

    init(font: String?, pixels: CGFloat) {
        atlas = GlyphAtlas(device: device, family: font, pixelSize: pixels)
        commands = device.makeCommandQueue()!
        do {
            let library = try device.makeLibrary(source: String(contentsOf: resource("Shaders.metal"), encoding: .utf8), options: nil)
            func pipeline(_ name: String, _ format: MTLPixelFormat = .bgra8Unorm) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: "fullscreen")
                d.fragmentFunction = library.makeFunction(name: name)
                d.colorAttachments[0].pixelFormat = format
                return try library.device.makeRenderPipelineState(descriptor: d)
            }
            glowPass = try pipeline("glow", .rgba8Unorm)
            scenePass = try pipeline("scene")
            downPass = try pipeline("bloomDown")
            blurPass = try pipeline("bloomBlur")
            addPass = try pipeline("bloomAdd")
        } catch {
            fatalError("shaders did not compile: \(error)")
        }
    }

    func setFont(_ family: String?, pixels: CGFloat) {
        atlas = GlyphAtlas(device: device, family: family, pixelSize: pixels)
    }

    var isBusy: Bool { queued.withLock { $0 >= 3 } }

    /// Returns false if no drawable was free, so the caller has to try again.
    func draw(_ world: World, into layer: CAMetalLayer, focused: Bool, presented: ((CFTimeInterval) -> Void)?) -> Bool {
        // Shader times are 32-bit floats, so they count from a recent moment instead of from the start.
        let epoch = (world.time / 1024).rounded(.down) * 1024
        let panes = world.scene.panes + (world.zoom?.leaving.panes ?? [])
        while !panes.allSatisfy({ encode($0, epoch: epoch) }) {
            // Frames in flight still read the old tiles, so a full atlas is replaced, not emptied.
            if let larger = atlas.larger() { atlas = larger } else {
                atlas = GlyphAtlas(device: device, family: atlas.family, pixelSize: atlas.pixelSize)
                break
            }
        }
        encoded = encoded.filter { id, _ in panes.contains { $0.id == id } }

        let asked = CACurrentMediaTime()
        guard let drawable = layer.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return false }
        Stats.shared?.blocked(CACurrentMediaTime() - asked)
        let motion = world.motion, target = drawable.texture
        let inset = Int32((Float(Self.padding) * Float(layer.contentsScale)).rounded())
        let cols = (target.width - 2 * Int(inset)) / atlas.cellWidth, rows = (target.height - 2 * Int(inset)) / atlas.cellHeight
        guard cols > 0, rows > 0 else { return false }
        let now = gpuScene(world.scene, world, focused: focused)
        let left = gpuScene(world.zoom?.leaving ?? World.Scene(), world, focused: false)
        let background = world.scene.active?.shown.background ?? Theme.background
        var u = Uniforms(
            background: float(background == Theme.background ? palette.background : background),
            place: SIMD4(inset, inset, Int32(atlas.cellWidth), Int32(atlas.cellHeight)),
            grid: SIMD4(Int32(cols), Int32(rows), Int32(CellGrid.overscan), Int32(atlas.thickness)),
            count: SIMD4(Int32(world.scene.panes.count), Int32(world.scene.lines.count),
                         Int32(world.zoom?.leaving.panes.count ?? 0), Int32(world.zoom?.leaving.lines.count ?? 0)),
            more: SIMD4(Int32(atlas.baseline), Int32(world.zones.count), Int32(world.dim * 100), Int32(world.agents.windows.count)),
            time: SIMD4(Float(world.time - epoch), Float(world.rainTime.truncatingRemainder(dividingBy: 16384)), Float(world.rain), Float(world.idle)),
            tune: SIMD4(Float(motion.drip / 100), Float(motion.bind / 100), Float(motion.rglow / 100), Float(layer.contentsScale)),
            zoom: world.zoom.map { SIMD4($0.back ? 2 : 1, Float((world.time - $0.start) / $0.duration), Float($0.center.x), Float($0.center.y)) } ?? .zero,
            view: SIMD4(Float(target.width), Float(target.height),
                        motion.split > 0 ? Float((world.time - world.linesStart) / (motion.split / 1000)) : 1, Float(world.blink)),
            door: world.zoom.map { SIMD4(Float($0.size.x), Float($0.size.y), 0, 0) } ?? .zero,
            rain: SIMD4(Float(world.density), world.isFirstRain ? 1 : 0, 0, 0), main: float(palette.foreground), pale: float(palette.hot),
            title: SIMD4<Float>(world.title)
        )
        let agents = gpuAgents(world.agents, epoch: epoch)
        var keys = (0..<12).map { i -> SIMD4<Float> in
            guard i < world.drops.count, world.time >= world.drops[i].start else { return SIMD4(0, 0, -1, 0) }
            let k = world.drops[i]
            guard let area = world.scene.panes.first(where: { $0.id == k.pane })?.area else { return SIMD4(0, 0, -1, 0) }
            return SIMD4(Float(k.x) + Float(area.x), Float(k.y) + Float(area.y), Float(world.time - k.start), Float(k.pane))
        }
        let ripples = (0..<4).map { i -> SIMD4<Float> in
            guard i < world.ripples.count else { return SIMD4(0, 0, -1, 0) }
            let r = world.ripples[i]
            return SIMD4(Float(r.x), Float(r.y), Float(world.time - r.start), 0)
        }
        var zones = (0..<2).map { i -> GPUZone in
            guard i < world.zones.count else { return GPUZone(area: .zero, light: .zero) }
            let z = world.zones[i], age = world.time - z.start
            let fill = Float(max(0, min(1, age / 0.12, (z.life - age) / 0.35)))
            return GPUZone(area: SIMD4(Float(z.x), Float(z.y), Float(z.width), Float(z.height)),
                           light: SIMD4(fill, age.truncatingRemainder(dividingBy: 0.22) < 0.12 ? fill : 0, 0, 0))
        }

        func pass(_ pipeline: MTLRenderPipelineState, to: MTLTexture, _ setup: (MTLRenderCommandEncoder) -> Void) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = to
            d.colorAttachments[0].loadAction = .dontCare
            let e = buffer.makeRenderCommandEncoder(descriptor: d)!
            e.setRenderPipelineState(pipeline)
            setup(e)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }

        fit(&glow, cols, rows * 2, .rgba8Unorm)
        if motion.rglow > 0, world.rain > 0 || world.idle > 0 {
            pass(glowPass, to: glow!) {
                $0.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                $0.setFragmentBytes(now.panes, length: now.panes.count * MemoryLayout<GPUPane>.stride, index: 5)
            }
        }
        let blooms = motion.glow > 0
        if blooms {
            fit(&sharp, target.width, target.height)
            fit(&soft, max(1, target.width / 4), max(1, target.height / 4))
            fit(&spare, max(1, target.width / 4), max(1, target.height / 4))
        }
        pass(scenePass, to: blooms ? sharp! : target) { e in
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            for (tab, first) in [(now, (1, 5, 6)), (left, (7, 8, 9))] {
                e.setFragmentBuffer(tab.cells, offset: 0, index: first.0)
                e.setFragmentBytes(tab.panes, length: tab.panes.count * MemoryLayout<GPUPane>.stride, index: first.1)
                e.setFragmentBytes(tab.lines, length: tab.lines.count * MemoryLayout<SIMD4<Int32>>.stride, index: first.2)
            }
            e.setFragmentBytes(&keys, length: keys.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            e.setFragmentBytes(&zones, length: zones.count * MemoryLayout<GPUZone>.stride, index: 3)
            e.setFragmentBytes(ripples, length: ripples.count * MemoryLayout<SIMD4<Float>>.stride, index: 12)
            e.setFragmentBuffer(agents.cells, offset: 0, index: 10)
            e.setFragmentBytes(agents.windows, length: agents.windows.count * MemoryLayout<GPUAgent>.stride, index: 11)
            e.setFragmentBytes(atlas.rain, length: atlas.rain.count * 4, index: 4)
            e.setFragmentTexture(atlas.mono, index: 0)
            e.setFragmentTexture(atlas.color, index: 1)
            e.setFragmentTexture(glow, index: 2)
        }
        if blooms, let sharp, let soft, let spare {
            func filter(_ pipeline: MTLRenderPipelineState, _ from: MTLTexture, _ to: MTLTexture, _ x: Int, _ y: Int) {
                var d = SIMD2(Float(x) / Float(from.width), Float(y) / Float(from.height))
                pass(pipeline, to: to) {
                    $0.setFragmentBytes(&d, length: 8, index: 0)
                    $0.setFragmentTexture(from, index: 0)
                }
            }
            filter(downPass, sharp, soft, 2, 2)
            for reach in [1, 2] {
                filter(blurPass, soft, spare, reach, 0)
                filter(blurPass, spare, soft, 0, reach)
            }
            var gain = SIMD2(Float(motion.glow / 100 * 1.5), 0)
            pass(addPass, to: target) {
                $0.setFragmentBytes(&gain, length: 8, index: 0)
                $0.setFragmentTexture(sharp, index: 0)
                $0.setFragmentTexture(soft, index: 1)
            }
        }

        queued.withLock { $0 += 1 }
        drawable.addPresentedHandler { [queued] in
            queued.withLock { $0 -= 1 }
            presented?($0.presentedTime)
        }
        if let stats = Stats.shared { buffer.addCompletedHandler { stats.frame(gpu: $0.gpuEndTime - $0.gpuStartTime) } }
        if layer.presentsWithTransaction {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
        return true
    }

    private func fit(_ texture: inout MTLTexture?, _ width: Int, _ height: Int, _ format: MTLPixelFormat = .bgra8Unorm) {
        guard texture?.width != width || texture?.height != height else { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        texture = device.makeTexture(descriptor: d)
    }

    /// The buffers for one tab. Never empty, because Metal wants something bound even when the count is zero.
    private func gpuScene(_ scene: World.Scene, _ w: World, focused: Bool) -> (cells: MTLBuffer, panes: [GPUPane], lines: [SIMD4<Int32>]) {
        var cells: [GPUCell] = []
        let panes = scene.panes.map { p -> GPUPane in
            let first = cells.count, corner = SIMD2(Double(p.area.x), Double(p.area.y)) * w.cell + SIMD2(0, p.scroll)
            cells += encoded[p.id]?.cells ?? []
            let tail = p.cursorTail + corner, head = p.cursorHead + corner, active = p === scene.active
            var gpu = GPUPane(
                area: SIMD4(Int32(p.area.x), Int32(p.area.y), Int32(p.area.width), Int32(p.area.height)),
                data: SIMD4(Int32(first), Int32(p.grid.cols), Int32(p.grid.rows), Int32(p.id)),
                state: SIMD4(Float(p.scroll), Float(p.focus), Float(p.clearing(at: w.time, w.motion)), Float(p.glitch(at: w.time, w.motion))),
                trail: SIMD4(Float(tail.x), Float(tail.y), Float(head.x), Float(head.y)),
                cursor: .zero, shape: SIMD4(1, 1, Float(p.rowsScrolled), 0)
            )
            if let c = p.shown.cursor {
                gpu.cursor = float(c.color == Theme.cursor ? palette.cursor : c.color)
                gpu.cursor.w = active && focused ? 1 : 0.4
                gpu.shape.x = switch c.shape {
                case .block, .hollow: 1
                case .bar: 2
                case .underline: 3
                }
                if p.shown.cells[c.y * p.shown.cols + c.x].flags.contains(.wide) { gpu.shape.y = 2 }
            }
            return gpu
        }
        if cells.isEmpty { cells = [Self.noCell] }
        let empty = GPUPane(area: .zero, data: .zero, state: .zero, trail: .zero, cursor: .zero, shape: .zero)
        return (device.makeBuffer(bytes: cells, length: cells.count * MemoryLayout<GPUCell>.stride)!, panes.isEmpty ? [empty] : panes,
                scene.lines.isEmpty ? [.zero] : scene.lines.map { SIMD4(Int32($0.x), Int32($0.y), Int32($0.width), Int32($0.height)) })
    }

    private func gpuAgents(_ deck: AgentDeck, epoch: Double) -> (cells: MTLBuffer, windows: [GPUAgent]) {
        var cells: [GPUCell] = [], turned: [RGB: UInt32] = [:]
        func color(_ c: RGB) -> UInt32 {
            if turned[c] == nil { turned[c] = pack(palette.color(c)) }
            return turned[c]!
        }
        let windows = deck.windows.map { w -> GPUAgent in
            let box = w.box ?? CellRect(x: 0, y: 0, width: 0, height: 0), first = cells.count
            for (i, cell) in w.grid.cells.enumerated() where i >= CellGrid.overscan * w.grid.cols {
                let part = AgentPanel.Part(rawValue: cell.now.glyph), was = AgentPanel.Part(rawValue: cell.was.glyph)
                func slot(_ glyph: MatrixCore.GlyphID) -> UInt32 { atlas.slot(for: glyph, flags: []) { String(Character(Unicode.Scalar(glyph) ?? " ")) } ?? 0 }
                // Robot parts are drawn with the rain's glyphs, so they have none of their own.
                let kind: UInt32 = part.map { 16 | [.inside: 0, .shell: 1, .lit: 2][$0]! << 5 } ?? 0
                cells.append(GPUCell(glyph: part == nil ? slot(cell.now.glyph) : 0, fg: color(cell.now.fg), bg: 0, line: 0,
                                     was: was == nil ? slot(cell.was.glyph) : 0, wasFg: color(cell.was.fg), start: Float(max(cell.start - epoch, -1000)),
                                     duration: Float(cell.duration), heat: Float(cell.heat), flags: UInt32(cell.mode.rawValue) << 8 | kind))
            }
            return GPUAgent(area: SIMD4(Int32(box.x), Int32(box.y), Int32(box.width), Int32(box.height)), data: SIMD4(Int32(first), Int32(w.grid.cols), 0, 0),
                            look: SIMD4(Float(w.clock), Float(w.alert), Float(w.red), Float(w.flash)), more: SIMD4(Float(w.open), 0, 0, 0))
        }
        if cells.isEmpty { cells = [Self.noCell] }
        return (device.makeBuffer(bytes: cells, length: cells.count * MemoryLayout<GPUCell>.stride)!,
                windows.isEmpty ? [GPUAgent(area: .zero, data: .zero, look: .zero, more: .zero)] : windows)
    }

    private static let noCell = GPUCell(glyph: 0, fg: 0, bg: 0, line: 0, was: 0, wasFg: 0, start: 0, duration: 1, heat: 0, flags: 0)

    /// Returns false if the atlas ran out of room.
    private func encode(_ pane: Pane, epoch: Double) -> Bool {
        if let done = encoded[pane.id], done.version == pane.version, done.epoch == epoch { return true }
        let s = pane.shown
        let selection = pack(palette.color(RGB(24, 84, 56)))
        var out: [GPUCell] = []
        out.reserveCapacity(pane.grid.cells.count)
        // Neighbouring cells nearly always share colours, so remembering one answer saves most of the work.
        var last: (fg: RGB, bg: RGB?, out: (fg: UInt32, bg: UInt32))?
        func colors(_ c: Cell) -> (fg: UInt32, bg: UInt32) {
            if let last, last.fg == c.fg, last.bg == c.bg { return last.out }
            let t = tint.apply(fg: c.fg, bg: c.bg)
            let packed = (pack(t.fg), t.bg.map { pack($0) | 1 << 24 } ?? 0)
            last = (c.fg, c.bg, packed)
            return packed
        }
        for cell in pane.grid.cells {
            let now = cell.now, was = cell.was
            guard let glyph = atlas.slot(for: now.glyph, flags: now.flags, text: { s.text(of: now.glyph) }),
                  let old = atlas.slot(for: was.glyph, flags: was.flags, text: { s.text(of: was.glyph) }) else { return false }
            let c = colors(now)
            var line: UInt32 = 0
            if now.underline != .none { line = pack(tint.apply(fg: now.underlineColor, bg: now.bg).fg) | UInt32(now.underline.rawValue) << 24 }
            var flags = UInt32(cell.mode.rawValue) << 8
            if now.flags.contains(.strikethrough) { flags |= 1 }
            if now.flags.contains(.overline) { flags |= 2 }
            if now.flags.contains(.selected) { flags |= 8 }
            if glyph & GlyphAtlas.colorBit != 0 { flags |= 4 }
            out.append(GPUCell(glyph: glyph, fg: c.fg, bg: now.flags.contains(.selected) ? selection | 1 << 24 : c.bg, line: line,
                               was: old, wasFg: was.glyph == 0 ? c.fg : colors(was).fg,
                               start: Float(max(cell.start - epoch, -1000)), duration: Float(cell.duration), heat: Float(cell.heat), flags: flags))
        }
        encoded[pane.id] = (pane.version, epoch, out)
        return true
    }

    private func pack(_ c: RGB) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }

    private func float(_ c: RGB) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), 255) / 255 }
}

func resource(_ path: String) -> URL { Bundle.main.resourceURL!.appendingPathComponent(path) }
