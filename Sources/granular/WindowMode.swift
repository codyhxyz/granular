import AppKit
import Metal
import MetalKit
import GranularShaderTypes

/// Live visual inspection. THIS IS FOR A HUMAN TO LOOK AT.
///
/// Never run this as an automated check -- it opens a window, needs a
/// foreground session, and produces no measurement. Every performance claim
/// comes from --bench. This code exists so that a person can confirm the sand
/// looks like sand.
///
/// Rendering is zero-copy: the fragment shader reads the r8Uint linear texture
/// view over the very buffer the compute kernel just wrote. No blit, no
/// staging texture, no readback. Metal's automatic hazard tracking orders the
/// compute dispatch before the render pass within the single command buffer.
final class WindowMode {

    // MTKView.delegate and NSApplication.delegate are both WEAK. Holding these
    // only in locals would let them deallocate the moment run() stops using
    // them, leaving a window that never draws. Strong statics, deliberately.
    private static var retainedRenderer: AnyObject?
    private static var retainedAppDelegate: AnyObject?
    private static var retainedWindow: NSWindow?

    static func run(opts: Options) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let ctx = try GPUContext()
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo)
        Scene.generate(into: grid, seed: opts.seed)
        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts)

        let side = min(opts.size * opts.windowScale, 1400)
        let rect = NSRect(x: 0, y: 0, width: side, height: side)

        let view = MTKView(frame: rect, device: ctx.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false

        let renderer = try Renderer(ctx: ctx, grid: grid, sim: sim, view: view, opts: opts)
        retainedRenderer = renderer
        view.delegate = renderer

        let window = NSWindow(contentRect: rect,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "granular \(opts.size)x\(opts.size) \(opts.scheme.name)"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        retainedWindow = window

        let delegate = AppDelegate()
        retainedAppDelegate = delegate
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

private final class Renderer: NSObject, MTKViewDelegate {
    let ctx: GPUContext
    let grid: Grid
    let sim: Simulator
    let opts: Options
    let pipeline: MTLRenderPipelineState

    init(ctx: GPUContext, grid: Grid, sim: Simulator, view: MTKView, opts: Options) throws {
        self.ctx = ctx
        self.grid = grid
        self.sim = sim
        self.opts = opts

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = try ctx.function("render_vertex")
        desc.fragmentFunction = try ctx.function("render_fragment")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        self.pipeline = try ctx.device.makeRenderPipelineState(descriptor: desc)
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let cb = ctx.queue.makeCommandBuffer() else { return }

        // One simulation step per displayed frame. Raise this once a real
        // kernel exists and --bench says there is headroom for K sub-steps.
        grid.zeroDebugCounters()
        sim.encode(steps: 1, into: cb)

        // Read the grid the simulation just finished writing.
        let liveTexture = grid.srcTexture

        if let rpd = view.currentRenderPassDescriptor,
           let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(liveTexture, index: 0)
            var u = grid.uniforms(step: sim.step, pass: 0, seed: opts.seed,
                                  chainDepth: opts.chainDepth,
                                  doubleBuffer: sim.doubleBuffer)
            enc.setFragmentBytes(&u, length: MemoryLayout<GRUniforms>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        if let drawable = view.currentDrawable {
            cb.present(drawable)
        }
        cb.commit()
    }
}
