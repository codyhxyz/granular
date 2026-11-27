import Foundation
import Metal

/// Headless correctness mode. No window, no warmup (verification has to see
/// step 0), no timing claims.
///
/// Output is one VERIFY line per sampled step in a fixed field order, followed
/// by a CONSERVATION summary. It is built to be diffed:
///
///   granular --verify --scheme propose-commit --steps 200 --seed 1 > a.txt
///   granular --verify --scheme propose-commit --steps 200 --seed 1 --halo 32 > b.txt
///   diff a.txt b.txt        # must be empty, or the tie-break hash is keyed on
///                           # absolute coordinates (FINDINGS bug 2)
///
/// and across schemes, where the step-0 lines must match exactly (same scene)
/// even though the streams diverge afterwards.
///
/// ---------------------------------------------------------------------------
///  MEASUREMENT
/// ---------------------------------------------------------------------------
///
/// On top of the conservation stream, `--verify` now runs whatever measurements
/// the SCENE declares (`SceneKind.measurements`). Nothing has to be asked for:
///
///   --scene pile       -> REPOSE   angle of repose in degrees, both flanks
///   --scene tank       -> LEVEL    surface spread across the basin
///   --scene vessel     -> LEAK     mobile cells outside the sealed diamond,
///                                  every step and worst-over-run
///   --scene layers     -> ORDER    mean y per material, and whether the
///                                  expected density order holds
///   --scene soup / lavawater / oilfire / garden
///                      -> TRAJ     per-material first/last/min/max counts
///
/// and EVERY scene gets QUIESCE, which reports both "the field stopped" and
/// "the field is cycling with period p" -- the second is the permanent surface
/// shimmer that both spike kernels had and that no still image reveals.
///
/// Dumps are env-configured (see MeasureConfig): GR_ASCII, GR_PNG, GR_REGION,
/// GR_MEASURE, GR_PER_STEP, GR_QUIESCE_N, GR_PNG_EVERY, GR_PNG_MAXDIM.
enum VerifyMode {

    static func run(opts optsIn: Options) throws {
        // THE MEDIUM'S COUPLING COUNTERS ARE A --verify FACILITY. They are a
        // device atomic in the propose pass, so they are switched on here and
        // nowhere else -- never under --bench, where they would put an
        // instrument whose cost scales with the scene inside a timing claim.
        var opts = optsIn
        opts.instrument = true
        let ctx = try GPUContext()
        // Point the PNG writer's palette at the real property table, so a dump
        // and the window can never disagree about a colour. See Palette.swift.
        Palette.install(ctx: ctx)
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                            thermal: try Thermal(ctx: ctx))
        Scene.generate(into: grid, seed: opts.seed, kind: opts.scene)

        Scheme.warnIfUnsupported(opts.scheme)

        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts)

        // Unset --verify-every means "every step" here; that is the stream the
        // mass-conservation check wants. Pass --verify-every N to thin it out
        // on long runs.
        let every = opts.verifyEvery > 0 ? opts.verifyEvery : 1

        let cfg = MeasureConfig.fromEnvironment()
        var probe = SceneProbe(kind: opts.scene, size: opts.size, config: cfg)

        print("INFO mode=verify scheme=\(opts.scheme.name) scene=\(opts.scene.name) "
            + "size=\(opts.size) halo=\(opts.halo) "
            + "seed=\(opts.seed) steps=\(opts.steps) verify_every=\(every) "
            + "mode_buffers=\(sim.doubleBuffer ? "pingpong" : "inplace")")
        print("INFO geometry floor_y=\(probe.geom.floorY) "
            + "basin=" + (probe.geom.basin.map { "[\($0.x0),\($0.x1))" } ?? "-") + " "
            + "seal=" + (probe.geom.seal.map { "(\($0.cx),\($0.cy),r=\($0.r))" } ?? "-"))
        print(cfg.describe())

        let first = Verify.stats(of: grid)
        print(first.line(step: sim.step))
        print(Verify.thermalLine(of: grid, step: sim.step))
        for l in probe.observe(grid: grid, stats: first, step: sim.step) { print(l) }
        maybeDumpPNG(probe: probe, grid: grid, cfg: cfg, step: sim.step, force: false)

        var remaining = opts.steps
        var last = first
        while remaining > 0 {
            let n = min(every, remaining)
            sim.runBlocking(steps: n, batch: 1)
            remaining -= n
            last = Verify.stats(of: grid)
            print(last.line(step: sim.step))
            print(Verify.thermalLine(of: grid, step: sim.step))
            for l in probe.observe(grid: grid, stats: last, step: sim.step) { print(l) }
            maybeDumpPNG(probe: probe, grid: grid, cfg: cfg, step: sim.step, force: false)
        }

        print(Verify.conservationLine(first: first, last: last))

        // ---- measurement summary ------------------------------------------
        for l in probe.summary(grid: grid) { print(l) }

        if let a = probe.asciiDump(grid: grid) {
            print(a, terminator: "")
        }
        maybeDumpPNG(probe: probe, grid: grid, cfg: cfg, step: sim.step, force: true)

        if opts.dbg {
            let d = grid.debugCounters()
            print("DBG " + d.enumerated().map { "s\($0.offset)=\($0.element)" }.joined(separator: " "))
        }
    }

    /// `force` = the end-of-run dump. Otherwise this only fires on the
    /// GR_PNG_EVERY cadence, and writes a step-suffixed file so a run produces
    /// a flipbook.
    private static func maybeDumpPNG(probe: SceneProbe, grid: Grid,
                                     cfg: MeasureConfig, step: UInt64, force: Bool) {
        guard let path = cfg.pngPath else { return }
        if force {
            print(probe.pngDump(grid: grid, path: path))
            return
        }
        guard cfg.pngEvery > 0, step % UInt64(cfg.pngEvery) == 0 else { return }
        let ext = (path as NSString).pathExtension
        let stem = ext.isEmpty ? path : (path as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "png" : ext
        let numbered = String(format: "%@.%06llu.%@", stem, step, suffix)
        print(probe.pngDump(grid: grid, path: numbered))
    }
}
