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
        var background, cursorColor: SIMD4<Float>
        var place, grid, cursor: SIMD4<Int32>
        var time, pane, trail, tune, more: SIMD4<Float>
    }

    private struct GPUZone {
        var area, light: SIMD4<Float>
    }

    let device = MTLCreateSystemDefaultDevice()!
    var tint = Tint.world { didSet { uploaded = nil } }
    private(set) var atlas: GlyphAtlas { didSet { uploaded = nil } }

    private let commands: MTLCommandQueue
    private let glowPass, scenePass, downPass, blurPass, addPass: MTLRenderPipelineState
    private var cells: MTLBuffer?
    private var uploaded: (version: Int, epoch: Double)?
    /// Frames handed over but not on screen yet. Asking for a fourth would block the main thread, and with it typing.
    private let queued = OSAllocatedUnfairLock(initialState: 0)
    private var glow, sharp, soft, spare: MTLTexture?

    init(fontPixels: CGFloat) {
        atlas = GlyphAtlas(device: device, pixelSize: fontPixels)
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

    func setFont(pixels: CGFloat) {
        atlas = GlyphAtlas(device: device, pixelSize: pixels)
    }

    var isBusy: Bool { queued.withLock { $0 >= 3 } }

    /// Returns false if no drawable was free, so the caller has to try again.
    func draw(_ world: World, _ s: Snapshot, into layer: CAMetalLayer, focused: Bool, presented: ((CFTimeInterval) -> Void)?) -> Bool {
        // Shader times are 32-bit floats, so they count from a recent moment instead of from the start.
        let epoch = (world.time / 1024).rounded(.down) * 1024
        if uploaded?.version != world.version || uploaded?.epoch != epoch {
            // Frames in flight still read the old tiles, so a full atlas is replaced, not emptied.
            if !upload(world.grid, s, epoch: epoch) {
                atlas = GlyphAtlas(device: device, pixelSize: atlas.pixelSize)
                _ = upload(world.grid, s, epoch: epoch)
            }
            uploaded = (world.version, epoch)
        }
        let asked = CACurrentMediaTime()
        guard let cells, let drawable = layer.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return false }
        Stats.shared?.blocked(CACurrentMediaTime() - asked)
        let motion = world.motion, target = drawable.texture
        var u = uniforms(world, s, epoch: epoch, focused: focused, scale: Float(layer.contentsScale))
        var keys = (0..<12).map { i -> SIMD4<Float> in
            guard i < world.drops.count, world.time >= world.drops[i].start else { return SIMD4(0, 0, -1, 0) }
            let k = world.drops[i]
            return SIMD4(Float(k.x), Float(k.y), Float(world.time - k.start), 0)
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

        fit(&glow, s.cols, s.rows * 2, .rgba8Unorm)
        if motion.rglow > 0, world.rain > 0 || world.idle > 0 {
            pass(glowPass, to: glow!) { $0.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0) }
        }
        let blooms = motion.glow > 0
        if blooms {
            fit(&sharp, target.width, target.height)
            fit(&soft, max(1, target.width / 4), max(1, target.height / 4))
            fit(&spare, max(1, target.width / 4), max(1, target.height / 4))
        }
        pass(scenePass, to: blooms ? sharp! : target) { e in
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentBuffer(cells, offset: 0, index: 1)
            e.setFragmentBytes(&keys, length: keys.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            e.setFragmentBytes(&zones, length: zones.count * MemoryLayout<GPUZone>.stride, index: 3)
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

    private func uniforms(_ w: World, _ s: Snapshot, epoch: Double, focused: Bool, scale: Float) -> Uniforms {
        let inset = Int32((Float(Self.padding) * scale).rounded()), m = w.motion
        var u = Uniforms(
            background: float(s.background), cursorColor: float(s.cursor?.color ?? Theme.cursor),
            place: SIMD4(inset, inset, Int32(atlas.cellWidth), Int32(atlas.cellHeight)),
            grid: SIMD4(Int32(s.cols), Int32(s.rows), Int32(CellGrid.overscan), Int32(atlas.thickness)),
            cursor: SIMD4(0, 1, Int32(atlas.baseline), Int32(w.zones.count)),
            time: SIMD4(Float(w.time - epoch), Float(w.rainTime.truncatingRemainder(dividingBy: 16384)), Float(w.rain), Float(w.idle)),
            pane: SIMD4(Float(w.scroll), focused ? 1 : 0.5, Float(w.clearing), s.cursor == nil ? 0 : 1),
            trail: SIMD4(Float(w.cursorTail.x), Float(w.cursorTail.y + w.scroll), Float(w.cursorHead.x), Float(w.cursorHead.y + w.scroll)),
            tune: SIMD4(Float(m.drip / 100), Float(m.bind / 100), Float(m.rglow / 100), scale),
            more: SIMD4(Float(w.rowsScrolled), 0, 0, 0)
        )
        if let c = s.cursor {
            let shape = focused ? c.shape : .hollow
            u.cursor.x = switch shape {
            case .block: 1
            case .bar: 2
            case .underline: 3
            case .hollow: 4
            }
            if s.cells[c.y * s.cols + c.x].flags.contains(.wide) { u.cursor.y = 2 }
        }
        return u
    }

    /// Returns false if the atlas ran out of room.
    private func upload(_ grid: CellGrid, _ s: Snapshot, epoch: Double) -> Bool {
        var out: [GPUCell] = []
        out.reserveCapacity(grid.cells.count)
        // Neighbouring cells nearly always share colours, so remembering one answer saves most of the work.
        var last: (fg: RGB, bg: RGB?, out: (fg: UInt32, bg: UInt32))?
        func colors(_ c: Cell) -> (fg: UInt32, bg: UInt32) {
            if let last, last.fg == c.fg, last.bg == c.bg { return last.out }
            let t = tint.apply(fg: c.fg, bg: c.bg)
            let packed = (pack(t.fg), t.bg.map { pack($0) | 1 << 24 } ?? 0)
            last = (c.fg, c.bg, packed)
            return packed
        }
        for cell in grid.cells {
            let now = cell.now, was = cell.was
            guard let glyph = atlas.slot(for: now.glyph, flags: now.flags, text: { s.text(of: now.glyph) }),
                  let old = atlas.slot(for: was.glyph, flags: was.flags, text: { s.text(of: was.glyph) }) else { return false }
            let c = colors(now)
            var line: UInt32 = 0
            if now.underline != .none { line = pack(tint.apply(fg: now.underlineColor, bg: now.bg).fg) | UInt32(now.underline.rawValue) << 24 }
            var flags = UInt32(cell.mode.rawValue) << 8
            if now.flags.contains(.strikethrough) { flags |= 1 }
            if now.flags.contains(.overline) { flags |= 2 }
            if glyph & GlyphAtlas.colorBit != 0 { flags |= 4 }
            out.append(GPUCell(glyph: glyph, fg: c.fg, bg: now.flags.contains(.selected) ? pack(Self.selection) | 1 << 24 : c.bg, line: line,
                               was: old, wasFg: was.glyph == 0 ? c.fg : colors(was).fg,
                               start: Float(max(cell.start - epoch, -1000)), duration: Float(cell.duration), heat: Float(cell.heat), flags: flags))
        }
        cells = out.isEmpty ? nil : device.makeBuffer(bytes: out, length: out.count * MemoryLayout<GPUCell>.stride)
        return true
    }

    private static let selection = RGB(24, 84, 56)

    private func pack(_ c: RGB) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }

    private func float(_ c: RGB) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), 255) / 255 }
}

func resource(_ path: String) -> URL { Bundle.main.resourceURL!.appendingPathComponent(path) }
