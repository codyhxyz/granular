import AppKit
import Metal
import MetalKit
import QuartzCore
import GranularShaderTypes

/// Live visual inspection, and the only surface a human ever touches.
///
/// NEVER RUN THIS AS AN AUTOMATED CHECK -- it opens a window, needs a
/// foreground session, and produces no measurement. Every performance claim in
/// this project comes from `--bench`. The `ms/step` in the readout below is a
/// courtesy number that includes the render pass; it is not a bench result and
/// must never be quoted as one.
///
/// Rendering is zero-copy: the fragment shader reads the rgba8Uint linear
/// texture view over the very buffer the compute kernel just wrote. No blit, no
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
        // The brush is the only place in the project that manufactures matter,
        // and it hardcodes the void id so that Brush.swift stays free of the
        // shader-types import. Check that assumption against the contract here,
        // where the contract IS imported, rather than trusting a comment.
        precondition(Brush.emptyMaterial == Int(GR_EMPTY),
                     "Brush.emptyMaterial must equal GR_EMPTY")

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.mainMenu = makeMenu()

        let ctx = try GPUContext()
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                            thermal: try Thermal(ctx: ctx))
        Scene.generate(into: grid, seed: opts.seed, kind: opts.scene)
        Scheme.warnIfUnsupported(opts.scheme)
        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts)

        // Swatch colours come OUT OF THE PROPERTY TABLE. Materials.h is not
        // visible to Swift (Kernels/ is excluded from the Swift target), so the
        // GPU reads the colour column for us once, at startup. The alternative
        // -- retyping ten RGB triples here -- is a second palette that silently
        // stops matching the first time the data owner retunes a colour.
        let palette = try readPalette(ctx: ctx)

        let side = min(opts.size * opts.windowScale, 1400)
        let rect = NSRect(x: 0, y: 0, width: side, height: side)

        let view = GranularMTKView(frame: rect, device: ctx.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false

        let camera = Camera(size: opts.size,
                            viewW: Double(view.drawableSize.width),
                            viewH: Double(view.drawableSize.height))
        let controls = Controls(camera: camera,
                                brush: Brush(seed: opts.seed),
                                materialCount: Int(GR_MAT_COUNT))
        view.controls = controls

        let names = (0..<Int(GR_MAT_COUNT)).map { Cell.name($0) }
        let hud = HUDView(frame: view.bounds, palette: palette, names: names)
        hud.onPick = { controls.selectMaterial($0) }
        view.addSubview(hud)

        let renderer = try Renderer(ctx: ctx, grid: grid, sim: sim, view: view,
                                    opts: opts, controls: controls, hud: hud)
        retainedRenderer = renderer
        view.delegate = renderer

        let window = NSWindow(contentRect: rect,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "granular"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        retainedWindow = window

        let delegate = AppDelegate()
        retainedAppDelegate = delegate
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }

    /// The scenes worth playing in. The rest are instruments; `--scene` has them.
    private static let worlds: [(String, SceneKind)] = [
        ("Empty",                .empty),
        ("Sand and Water",       .standard),
        ("A Bit of Everything",  .mixed),
        ("Hourglass",            .pile),
        ("Oil Fire",             .oilfire),
        ("Burning Garden",       .garden),
        ("Lava Meets Water",     .lavawater),
        ("Hot and Cold",         .thermal),
    ]

    /// The standard shortcuts (⌘Q, ⌘H, ⌘W, ⌘M) exist only if a menu carries them.
    private static func makeMenu() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide granular",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit granular",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo",
                         action: #selector(GranularMTKView.undoWorld(_:)), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo",
                         action: #selector(GranularMTKView.redoWorld(_:)), keyEquivalent: "Z")

        let worldMenu = NSMenu(title: "New World")
        for (title, kind) in worlds {
            let item = worldMenu.addItem(withTitle: title,
                                         action: #selector(GranularMTKView.newWorld(_:)),
                                         keyEquivalent: kind == .empty ? "n" : "")
            item.representedObject = kind
            if kind == .empty { worldMenu.addItem(.separator()) }
        }
        worldMenu.addItem(.separator())
        worldMenu.addItem(withTitle: "Restart This World",
                          action: #selector(GranularMTKView.restartWorld(_:)), keyEquivalent: "r")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close",
                           action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize",
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        let main = NSMenu()
        for menu in [appMenu, editMenu, worldMenu, windowMenu] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// The HUD swatch colours. This used to be a THIRD hand-rolled dispatch of
    /// `palette_dump` sitting beside Palette.read's -- which is the same shape of
    /// duplication Palette.swift exists to delete, one level up: two copies of
    /// the reader rather than two copies of the table. It now calls the one
    /// reader, and installs the live columns into `Measure` on the way past so a
    /// PNG dumped from the window agrees with the window.
    private static func readPalette(ctx: GPUContext) throws
        -> [(r: UInt8, g: UInt8, b: UInt8)] {
        Palette.install(ctx: ctx)
        return try Palette.read(ctx: ctx).rgb.map { (r: $0.0, g: $0.1, b: $0.2) }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

// ===========================================================================
//  Renderer -- one frame.
// ===========================================================================
//
//  FRAME ORDER, AND WHY IT IS THIS ORDER:
//
//    1. wait on inFlight        the previous command buffer has COMPLETED
//    2. harvest last frame's    counters and timings (written by the completion
//                               handler BEFORE it signalled, so the semaphore
//                               is the happens-before edge; no extra lock)
//    3. advance the camera      easing, using measured wall dt
//    4. MENU, THEN BRUSH        CPU stores into grid.src -- legal only here,
//                               between "GPU finished" and "next encode"
//    5. encode sim steps        reads grid.src, so it sees the paint
//    6. encode the live count   over the post-swap grid, a few times a second
//    7. encode the render pass  same command buffer, so hazard tracking orders
//                               it after the compute work with no manual sync
//    8. commit
//
//  Step 4 is the whole reason the brush needs no kernel and no new binding on
//  the frozen compute contract: unified memory plus one semaphore.
//
private final class Renderer: NSObject, MTKViewDelegate {

    /// Simulation sub-steps per displayed frame.
    ///
    /// THIS IS A FEEL KNOB AND IT BELONGS TO WHOEVER TUNES THE MATERIALS.
    /// A grain moves exactly one cell per step (PRINCIPLES 11), so this number
    /// IS the fall speed. At 1 step/frame and fit zoom on a 2048 world, sand
    /// crosses a 1400px window in ~34 seconds, which reads as a screensaver
    /// stuck in treacle. At 2 it is visibly alive at fit zoom and still legible
    /// grain-by-grain when zoomed in, which is the range PRINCIPLES 1 cares
    /// about: you have to be able to read the causal chain off the screen.
    ///
    /// The cost is measured, not guessed (--bench, propose-commit, this
    /// machine): 1.03 ms/step at 2048² and 3.78 at 4096², so 2 steps is 2.1 ms
    /// and 7.6 ms of a 16.67 ms frame. There is room. At 8192² (9.4 ms/step)
    /// there is not, and the window will drop frames -- the readout says so.
    private static let stepsPerFrame = 2

    /// How often the full-grid live-cell count runs. It is a whole extra read
    /// pass over the world, and a readout does not need 60 Hz.
    private static let countEvery = 15

    let ctx: GPUContext
    let grid: Grid
    let sim: Simulator
    let opts: Options
    let controls: Controls
    let hud: HUDView

    private let pipeline: MTLRenderPipelineState
    private let countPSO: MTLComputePipelineState
    private let countTG: MTLSize
    private let counterBuf: MTLBuffer

    /// Depth 1: the CPU may only touch the grid when nothing is in flight.
    private let inFlight = DispatchSemaphore(value: 1)

    private var history = History()

    private var lastTime = CACurrentMediaTime()
    private var frameIndex = 0
    /// MTKView only calls drawableSizeWillChange when the size CHANGES, and the
    /// delegate is attached after the view already has its size. Lay the HUD out
    /// once on the first frame rather than relying on a callback that may never
    /// come.
    private var didLayoutHUD = false

    // Written by the completion handler before it signals; read after wait().
    private var lastGPUSeconds: Double = 0
    private var lastStepsEncoded: Int = 0
    private var lastCountRan = false
    private var countPending = false

    // Readout accumulators, reset every `countEvery` frames.
    private var accWall: Double = 0
    private var accSteps: Int = 0
    private var accGPU: Double = 0
    private var accGPUSteps: Int = 0
    private var liveCount: UInt32 = 0
    private var shownStepsPerSec: Double = 0
    private var shownMsPerStep: Double = 0

    init(ctx: GPUContext, grid: Grid, sim: Simulator, view: MTKView, opts: Options,
         controls: Controls, hud: HUDView) throws {
        self.ctx = ctx
        self.grid = grid
        self.sim = sim
        self.opts = opts
        self.controls = controls
        self.hud = hud

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = try ctx.function("render_vertex")
        desc.fragmentFunction = try ctx.function("render_fragment")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        self.pipeline = try ctx.device.makeRenderPipelineState(descriptor: desc)

        self.countPSO = try ctx.device.makeComputePipelineState(function: ctx.function("count_live"))
        let w = min(32, countPSO.maxTotalThreadsPerThreadgroup)
        let h = max(1, min(8, countPSO.maxTotalThreadsPerThreadgroup / w))
        self.countTG = MTLSize(width: w, height: h, depth: 1)

        guard let cbuf = ctx.device.makeBuffer(length: MemoryLayout<UInt32>.stride,
                                               options: .storageModeShared) else {
            throw GRError("could not allocate the live-cell counter")
        }
        cbuf.label = "hud.liveCount"
        self.counterBuf = cbuf
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        controls.camera.setViewport(w: Double(size.width), h: Double(size.height))
        hud.frame = view.bounds
        hud.needsLayout = true
    }

    // --- the frame --------------------------------------------------------

    func draw(in view: MTKView) {
        inFlight.wait()

        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTime, 0), 0.25)
        lastTime = now

        // Harvest the previous frame. Safe without a lock: the completion
        // handler wrote these before signalling the semaphore we just took.
        if countPending {
            liveCount = counterBuf.contents().bindMemory(to: UInt32.self, capacity: 1).pointee
            countPending = false
        }
        if lastStepsEncoded > 0 && !lastCountRan {
            accGPU += lastGPUSeconds
            accGPUSteps += lastStepsEncoded
        }

        if !didLayoutHUD {
            didLayoutHUD = true
            hud.frame = view.bounds
            hud.needsLayout = true
        }

        // Viewport can change without a delegate callback (display scale
        // changes); compare rather than assume.
        let dw = Double(view.drawableSize.width), dh = Double(view.drawableSize.height)
        if dw != controls.camera.viewW || dh != controls.camera.viewH {
            controls.camera.setViewport(w: dw, h: dh)
            hud.frame = view.bounds
            hud.needsLayout = true
        }
        controls.camera.advance(dt: dt)

        applyWorldActions()
        applyBrush()

        // Pause and single-step. Holding a stroke down while paused still
        // paints -- that is how you build a scene before letting it run.
        var steps = Renderer.stepsPerFrame
        if controls.singleStepPending {
            steps = 1
            controls.singleStepPending = false
        } else if controls.paused {
            steps = 0
        }

        guard let cb = ctx.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }

        grid.zeroDebugCounters()
        if steps > 0 { sim.encode(steps: steps, into: cb) }

        frameIndex += 1
        let doCount = frameIndex % Renderer.countEvery == 0
        if doCount { encodeLiveCount(into: cb) }

        encodeWorld(into: cb, view: view)

        cb.addCompletedHandler { [weak self] b in
            guard let self else { return }
            self.lastGPUSeconds = max(0, b.gpuEndTime - b.gpuStartTime)
            self.lastStepsEncoded = steps
            self.lastCountRan = doCount
            self.inFlight.signal()          // must be last: it publishes the above
        }

        if let drawable = view.currentDrawable { cb.present(drawable) }
        cb.commit()

        accWall += dt
        accSteps += steps
        countPending = countPending || doCount
        if doCount || controls.hudDirty { refreshHUD(force: doCount) }
    }

    /// Same slot as the brush: the GPU is idle on the grid.
    private func applyWorldActions() {
        guard !controls.worldActions.isEmpty else { return }
        for action in controls.worldActions {
            switch action {
            case .load(let kind):
                history.record(sim.snapshot())
                sim.load(kind)
            case .restart:
                history.record(sim.snapshot())
                sim.load(sim.scene)
            case .undo:
                if let s = history.undo(now: sim.snapshot()) { sim.restore(s) }
            case .redo:
                if let s = history.redo(now: sim.snapshot()) { sim.restore(s) }
            }
        }
        controls.worldActions.removeAll()
        // A stroke held across the change must not carry on into the new world.
        controls.strokeErasing = nil
        controls.strokeLastCell = nil
        publishHistory()
    }

    private func publishHistory() {
        controls.canUndo = history.canUndo
        controls.canRedo = history.canRedo
    }

    private func applyBrush() {
        guard let erasing = controls.strokeErasing else { return }
        guard let c = controls.cursorCell() else {
            // Pointer left the view mid-stroke: break the segment so re-entering
            // does not draw a line across everything in between.
            controls.strokeLastCell = nil
            return
        }
        if controls.strokeNeedsSnapshot {
            // A stroke that has not touched the world yet has nothing to undo.
            let r = Double(controls.brush.radius), n = Double(grid.size)
            guard c.x >= -r, c.y >= -r, c.x < n + r, c.y < n + r else { return }
            history.record(sim.snapshot())
            controls.strokeNeedsSnapshot = false
            publishHistory()
        }
        let world = grid.world()
        controls.brush.stroke(into: world, from: controls.strokeLastCell,
                              to: c, erase: erasing)
        controls.strokeLastCell = c
    }

    private func encodeLiveCount(into cb: MTLCommandBuffer) {
        // Zeroing on the CPU is legal here for the same reason painting is:
        // nothing is in flight.
        memset(counterBuf.contents(), 0, MemoryLayout<UInt32>.stride)
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.label = "count_live"
        enc.setComputePipelineState(countPSO)
        enc.setTexture(grid.srcTexture, index: 0)
        enc.setBuffer(counterBuf, offset: 0, index: 1)
        var u = grid.uniforms(step: sim.step, pass: 0, seed: opts.seed,
                              chainDepth: opts.chainDepth, dispReach: sim.dispReach,
                              doubleBuffer: sim.doubleBuffer)
        enc.setBytes(&u, length: MemoryLayout<GRUniforms>.stride, index: 3)
        enc.dispatchThreads(MTLSize(width: grid.size, height: grid.size, depth: 1),
                            threadsPerThreadgroup: countTG)
        enc.endEncoding()
    }

    private func encodeWorld(into cb: MTLCommandBuffer, view: MTKView) {
        guard let rpd = view.currentRenderPassDescriptor,
              let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.label = "world"
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(grid.srcTexture, index: 0)

        var u = grid.uniforms(step: sim.step, pass: 0, seed: opts.seed,
                              chainDepth: opts.chainDepth, dispReach: sim.dispReach,
                              doubleBuffer: sim.doubleBuffer)
        enc.setFragmentBytes(&u, length: MemoryLayout<GRUniforms>.stride, index: 3)

        let cur = controls.cursorCell()
        // THE MEDIUM. The fragment shader reads it directly for the pressure
        // view mode -- same unified-memory pages the field advance just wrote.
        enc.setFragmentBuffer(grid.field, offset: 0, index: 5)
        // THE TEMPERATURE PLANE, for the heat view. The live half of the pair:
        // commit_step just wrote it, and the swap already happened.
        enc.setFragmentBuffer(grid.temps[grid.tempCurrent], offset: 0, index: 6)

        let block = controls.camera.gpuBlock(cursorCellX: cur?.x ?? 0,
                                             cursorCellY: cur?.y ?? 0,
                                             brushRadius: Double(controls.brush.radius),
                                             cursorValid: cur != nil,
                                             view: controls.viewMode)
        block.withUnsafeBytes { raw in
            enc.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 4)
        }

        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // --- readout ----------------------------------------------------------

    private func refreshHUD(force: Bool) {
        controls.hudDirty = false
        hud.setActive(controls.brush.material)

        if force {
            if accWall > 0 { shownStepsPerSec = Double(accSteps) / accWall }
            if accGPUSteps > 0 { shownMsPerStep = accGPU * 1000.0 / Double(accGPUSteps) }
            accWall = 0; accSteps = 0; accGPU = 0; accGPUSteps = 0
        }

        // Main screen: only world state the player caused.
        var status: [String] = []
        if controls.paused { status.append("PAUSED") }
        if controls.viewMode != 0 {
            status.append("view: " + Controls.viewModeNames[controls.viewMode])
        }
        if opts.scheme != .proposeCommit {
            status.append("scheme has no physics -- run with --scheme propose-commit")
        }
        hud.setStatus(status.joined(separator: "   ·   "))

        // Settings panel: the dev numbers.
        hud.setSettingsVisible(controls.settingsOpen)
        hud.setStats([
            ("resolution", "\(grid.size)x\(grid.size)"),
            ("live",       Renderer.grouped(Int(liveCount))),
            ("scheme",     opts.scheme.name),
            ("ms/step",    String(format: "%.2f", shownMsPerStep)),
            ("steps/s",    String(format: "%.0f", shownStepsPerSec)),
            ("zoom",       String(format: "%.2f px/cell", controls.camera.zoom)),
            ("brush",      "r\(controls.brush.radius)"),
        ])
    }

    private static func grouped(_ n: Int) -> String {
        var s = String(n)
        var i = s.count - 3
        while i > 0 {
            s.insert(",", at: s.index(s.startIndex, offsetBy: i))
            i -= 3
        }
        return s
    }
}
