// Draws a snapshot into a Metal layer in one full-window pass. It decides nothing about when to draw;
// TerminalView does that.
import AppKit
import MatrixCore
import Metal
import QuartzCore

final class Renderer {
    /// Space around the grid, in points.
    static let padding: CGFloat = 12

    private struct GPUCell {
        var glyph, fg, bg, line, flags: UInt32
    }

    private struct Uniforms {
        var background, cursorColor: SIMD4<Float>
        var origin, cell, grid, cursor: SIMD2<Int32>
        var cursorShape, cursorWidth, thickness, baseline: Int32
    }

    let device = MTLCreateSystemDefaultDevice()!
    private(set) var atlas: GlyphAtlas
    private let commands: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var cells: [GPUCell] = []

    init(fontPixels: CGFloat) {
        atlas = GlyphAtlas(device: device, pixelSize: fontPixels)
        commands = device.makeCommandQueue()!
        do {
            let library = try device.makeLibrary(source: String(contentsOf: resource("Shaders.metal"), encoding: .utf8), options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fullscreen")
            d.fragmentFunction = library.makeFunction(name: "scene")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            fatalError("shaders did not compile: \(error)")
        }
    }

    func setFont(pixels: CGFloat) {
        atlas = GlyphAtlas(device: device, pixelSize: pixels)
    }

    /// Returns false if no drawable was free, so the caller has to try again.
    func draw(_ s: Snapshot, into layer: CAMetalLayer, focused: Bool, presented: ((CFTimeInterval) -> Void)?) -> Bool {
        if !encodeCells(s) {
            // Tiles still being drawn from cannot be overwritten, so a full atlas is replaced, not reused.
            atlas = GlyphAtlas(device: device, pixelSize: atlas.pixelSize)
            _ = encodeCells(s)
        }
        guard !cells.isEmpty, let drawable = layer.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return false }

        let inset = Int32((Self.padding * layer.contentsScale).rounded())
        var u = Uniforms(background: float(s.background), cursorColor: .zero, origin: SIMD2(inset, inset),
                         cell: SIMD2(Int32(atlas.cellWidth), Int32(atlas.cellHeight)), grid: SIMD2(Int32(s.cols), Int32(s.rows)),
                         cursor: .zero, cursorShape: 0, cursorWidth: 1, thickness: Int32(atlas.thickness), baseline: Int32(atlas.baseline))
        if let c = s.cursor {
            u.cursor = SIMD2(Int32(c.x), Int32(c.y))
            u.cursorColor = float(c.color)
            u.cursorWidth = s.cells[c.y * s.cols + c.x].flags.contains(.wide) ? 2 : 1
            let shape = focused ? c.shape : .hollow
            u.cursorShape = switch shape {
            case .block: 1
            case .bar: 2
            case .underline: 3
            case .hollow: 4
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBuffer(device.makeBuffer(bytes: cells, length: cells.count * MemoryLayout<GPUCell>.stride), offset: 0, index: 1)
        encoder.setFragmentTexture(atlas.mono, index: 0)
        encoder.setFragmentTexture(atlas.color, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        if let presented { drawable.addPresentedHandler { presented($0.presentedTime) } }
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

    /// Returns false if the atlas ran out of room.
    private func encodeCells(_ s: Snapshot) -> Bool {
        cells.removeAll(keepingCapacity: true)
        cells.reserveCapacity(s.cells.count)
        for cell in s.cells {
            guard let slot = atlas.slot(for: cell, text: { s.text(of: cell.glyph) }) else { return false }
            var bg = cell.bg.map { pack($0) | 1 << 24 } ?? 0
            if cell.flags.contains(.selected) { bg = pack(Self.selection) | 1 << 24 }
            cells.append(GPUCell(glyph: slot, fg: pack(cell.fg), bg: bg,
                                 line: pack(cell.underlineColor) | UInt32(cell.underline.rawValue) << 24,
                                 flags: (cell.flags.contains(.strikethrough) ? 1 : 0) | (cell.flags.contains(.overline) ? 2 : 0)))
        }
        return true
    }

    private static let selection = RGB(24, 84, 56)

    private func pack(_ c: RGB) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }

    private func float(_ c: RGB) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), 255) / 255 }
}

func resource(_ path: String) -> URL { Bundle.main.resourceURL!.appendingPathComponent(path) }
