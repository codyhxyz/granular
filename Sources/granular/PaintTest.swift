import AppKit
import Metal
import GranularShaderTypes

/// `--paint-test`: the brush path, exercised headlessly.
///
/// ---------------------------------------------------------------------------
///  WHY THIS EXISTS (an integration gap, not a feature)
/// ---------------------------------------------------------------------------
///
/// The brush is the ONLY code in the project that authors matter into a live
/// grid, and until this file it was the only major path with zero headless
/// coverage: `--verify` never paints and the window may not be opened by an
/// agent. The brush was tested against its own arithmetic (Tools/camera_selftest
/// asserts the disc, the halo guard, the stroke connectivity) and the kernel was
/// tested against scene-generated worlds, but NOTHING had ever run the two
/// together. That is precisely the seam class that survives four correct
/// workstreams: each side is right about the contract, and nobody executes the
/// join.
///
/// It matters because the PRD's value proposition is "a world ... that you can
/// paint into". Three specific things could be wrong and none would be caught
/// anywhere else:
///
///   1. CELL FORMAT. `Brush.packedCell` builds a UInt32 by hand rather than
///      through `Cell.pack`, so a shifted field would put regA where the kernel
///      reads material. Checked here by painting and then reading back through
///      the same accessors --verify uses.
///
///   2. regB POLARITY. The brush leaves regB = 0. Whether that is right depends
///      entirely on which way the kernel's budget counts, and the two were
///      decided by different agents at different times: the interface author
///      warned that "painted FIRE will be born with zero fuel and die on its
///      first step", which is true for a COUNT-DOWN budget. The kernel that
///      shipped counts UP (regB is an age; a decay row fires once the age
///      reaches the decay row's `lifetime`), so regB = 0 means NEWBORN and the brush is correct
///      by construction. That is a coincidence of two independent choices and it
///      deserves a test rather than a comment, because inverting either one
///      silently makes painted fire vanish on the frame it is born.
///
///   3. CONSERVATION ACROSS AN AUTHORED WRITE. The kernel's conservation proof
///      is a statement about the kernel. The brush changes the world BETWEEN
///      steps. The invariant that must survive is: after a paint, the world is
///      still a legal world -- total cell count exact, no stray material ids, and
///      the STONE halo untouched. A brush that wrote one cell into the halo
///      would open a mass leak that no --verify run could ever see.
///
/// This mode paints, steps, and asserts. It opens no window and makes no timing
/// claim. Exit code is 0 only if every check passed.
enum PaintTest {

    private struct Check {
        let name: String
        let ok: Bool
        let detail: String
    }

    static func run(opts: Options) throws {
        let ctx = try GPUContext()
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                            thermal: try Thermal(ctx: ctx))
        Scene.generate(into: grid, seed: opts.seed, kind: opts.scene)
        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts)

        print("INFO mode=paint-test scheme=\(opts.scheme.name) scene=\(opts.scene.name) "
            + "size=\(opts.size) halo=\(opts.halo) seed=\(opts.seed)")

        var checks: [Check] = []

        // The brush writes through the same zero-copy pointer the scene builder
        // uses. In window mode this is legal only between a completed command
        // buffer and the next encode; here nothing is in flight at all.
        func world() -> World {
            grid.world()
        }

        // -- 1. cell format ---------------------------------------------------
        // Paint a disc of every material in turn and read it back through the
        // accessors --verify uses. A shifted field shows up immediately.
        var brush = Brush(seed: opts.seed)
        brush.radius = 5
        var formatOK = true
        var formatDetail = ""
        for m in 0..<Int(GR_MAT_COUNT) {
            brush.material = m
            let cx = Double(20 + m * 13) + 0.5
            let cy = 20.5
            let n = brush.stamp(into: world(), cellX: cx, cellY: cy, erase: false)
            guard n > 0 else {
                formatOK = false; formatDetail = "material \(m) painted 0 cells"; break
            }
            let p = grid.liveCells()
            let idx = (Int(cy) + grid.halo) * grid.stride + Int(cx) + grid.halo
            let cell = p[idx]
            let readBack = Cell.material(cell)
            let regB = Int((cell >> 16) & 0xFF)
            if readBack != m {
                formatOK = false
                formatDetail = "painted \(m), read back \(readBack)"
                break
            }
            if regB != 0 {
                formatOK = false
                formatDetail = "material \(m) painted with regB=\(regB), expected 0"
                break
            }
        }
        // regA must VARY across a stroke, or the whole disc rolls its topple and
        // lateral chances in lockstep and moves as one slab.
        brush.material = Int(GR_SAND)
        brush.radius = 12
        brush.stamp(into: world(), cellX: 120.5, cellY: 60.5, erase: false)
        var regAValues = Set<UInt32>()
        do {
            let p = grid.liveCells()
            for y in 48..<72 {
                for x in 108..<132 {
                    let c = p[(y + grid.halo) * grid.stride + x + grid.halo]
                    if Cell.material(c) == Int(GR_SAND) { regAValues.insert((c >> 8) & 0xFF) }
                }
            }
        }
        checks.append(Check(name: "cell_format",
                            ok: formatOK,
                            detail: formatOK ? "all \(GR_MAT_COUNT) materials round-trip, regB=0"
                                             : formatDetail))
        checks.append(Check(name: "regA_varies",
                            ok: regAValues.count > 20,
                            detail: "distinct regA in one stamp = \(regAValues.count) (want > 20)"))

        // -- 2. erase writes the canonical void cell --------------------------
        brush.stamp(into: world(), cellX: 120.5, cellY: 60.5, erase: true)
        var eraseOK = true
        do {
            let p = grid.liveCells()
            for y in 52..<68 where eraseOK {
                for x in 112..<128 {
                    let c = p[(y + grid.halo) * grid.stride + x + grid.halo]
                    if Cell.material(c) == Int(GR_EMPTY) && c != 0 { eraseOK = false; break }
                }
            }
        }
        checks.append(Check(name: "erase_canonical_void",
                            ok: eraseOK,
                            detail: eraseOK ? "erased cells are all-zero (== gr_void_cell())"
                                            : "an erased cell was EMPTY but not all-zero"))

        // -- 3. the halo is never written -------------------------------------
        // Stamp hard into all four corners and along every edge with a radius
        // wider than the halo, then check the stone ring survived.
        brush.material = Int(GR_SAND)
        brush.radius = min(Brush.maxRadius, grid.halo * 3)
        let n = Double(grid.size)
        for t in stride(from: 0.0, through: 1.0, by: 0.05) {
            let e = t * (n - 1) + 0.5
            brush.stamp(into: world(), cellX: e,       cellY: 0.5,     erase: false)
            brush.stamp(into: world(), cellX: e,       cellY: n - 0.5, erase: false)
            brush.stamp(into: world(), cellX: 0.5,     cellY: e,       erase: false)
            brush.stamp(into: world(), cellX: n - 0.5, cellY: e,       erase: false)
        }
        // And a stroke that starts and ends far outside the world entirely.
        brush.stroke(into: world(), from: (x: -500.0, y: -500.0),
                     to: (x: n + 500.0, y: n + 500.0), erase: false)
        let afterPaint = Verify.stats(of: grid)
        checks.append(Check(name: "halo_intact_after_paint",
                            ok: afterPaint.haloIntact,
                            detail: afterPaint.haloIntact ? "stone ring untouched by edge and "
                                                          + "out-of-bounds strokes"
                                                          : "THE BRUSH WROTE INTO THE HALO"))
        checks.append(Check(name: "no_stray_after_paint",
                            ok: afterPaint.strayCount == 0,
                            detail: "stray=\(afterPaint.strayCount)"))

        // -- 4. the kernel accepts a painted world ----------------------------
        // Step it and require the same invariants --verify requires: exact cell
        // count, no strays, halo intact, EVERY step.
        let total0 = afterPaint.total
        var stepOK = true
        var stepDetail = "\(opts.steps) steps, total=\(total0) constant"
        for _ in 0..<opts.steps {
            sim.runBlocking(steps: 1, batch: 1)
            let s = Verify.stats(of: grid)
            if s.total != total0 || s.strayCount != 0 || !s.haloIntact {
                stepOK = false
                stepDetail = "step \(sim.step): total=\(s.total) (want \(total0)) "
                           + "stray=\(s.strayCount) halo=\(s.haloIntact ? "ok" : "BROKEN")"
                break
            }
        }
        checks.append(Check(name: "conservation_after_paint",
                            ok: stepOK, detail: stepDetail))

        // -- 5. painted FIRE is born with a full life -------------------------
        // THE regB POLARITY TEST. Paint a body of oil, drop fire into it, and
        // require that the fire is still alive several steps later and that it
        // has produced smoke. Under a count-DOWN budget with regB = 0 the flame
        // would be dead on step 1 and smoke would never appear.
        let g2 = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                            thermal: try Thermal(ctx: ctx))
        Scene.generate(into: g2, seed: opts.seed, kind: .standard)
        let sim2 = try Simulator(ctx: ctx, grid: g2, opts: opts)
        func w2() -> World {
            g2.world()
        }
        // Wipe a pocket, fill it with oil, and light it in the middle.
        var b2 = Brush(seed: opts.seed &+ 1)
        let mid = Double(opts.size / 2) + 0.5
        b2.radius = min(30, opts.size / 6)
        b2.material = Int(GR_EMPTY)
        b2.stamp(into: w2(), cellX: mid, cellY: mid, erase: true)
        b2.material = Int(GR_OIL)
        b2.stamp(into: w2(), cellX: mid, cellY: mid, erase: false)
        b2.radius = 2
        b2.material = Int(GR_FIRE)
        b2.stamp(into: w2(), cellX: mid, cellY: mid, erase: false)

        let lit = Verify.stats(of: g2)
        let fire0 = lit.counts[Int(GR_FIRE)]
        var firePeak: UInt64 = fire0
        var smokePeak: UInt64 = 0
        var fireAliveAt10: UInt64 = 0
        var paintTotal = lit.total
        var paintConserved = true
        for i in 1...60 {
            sim2.runBlocking(steps: 1, batch: 1)
            let s = Verify.stats(of: g2)
            if s.total != paintTotal || s.strayCount != 0 || !s.haloIntact {
                paintConserved = false
            }
            paintTotal = s.total
            firePeak = max(firePeak, s.counts[Int(GR_FIRE)])
            smokePeak = max(smokePeak, s.counts[Int(GR_SMOKE)])
            if i == 10 { fireAliveAt10 = s.counts[Int(GR_FIRE)] }
        }
        checks.append(Check(name: "painted_fire_is_newborn",
                            ok: fire0 > 0 && fireAliveAt10 > 0,
                            detail: "painted fire=\(fire0), still alive at step 10 = "
                                  + "\(fireAliveAt10) (0 would mean regB is a COUNT-DOWN "
                                  + "budget and the brush must seed it)"))
        checks.append(Check(name: "painted_fire_ignites_painted_oil",
                            ok: firePeak > fire0 && smokePeak > 0,
                            detail: "fire peak=\(firePeak) from \(fire0), smoke peak=\(smokePeak)"))
        checks.append(Check(name: "conservation_in_painted_world",
                            ok: paintConserved,
                            detail: paintConserved ? "total constant over 60 steps"
                                                   : "conservation broke in the painted world"))

        // -- 6. undo, redo, and a new world -----------------------------------
        // sim2 is mid-fire: moving matter, live pressure, hot cells. Rewinding
        // must be complete, so the test is not "do the cells match" but "does
        // the FUTURE match" -- any state the snapshot missed diverges it. Odd
        // step counts leave the ping-pong pairs on the other half.
        func future(_ s: Simulator) -> (cells: Data, temps: Data) {
            s.runBlocking(steps: 41, batch: 1)
            let snap = s.snapshot()
            return (snap.cells, snap.temps)
        }
        var history = History()
        history.record(sim2.snapshot())
        let want = future(sim2)
        b2.radius = 20
        b2.stamp(into: w2(), cellX: mid, cellY: mid, erase: false)
        let painted = sim2.snapshot()
        sim2.restore(history.undo(now: sim2.snapshot())!)
        let got = future(sim2)
        checks.append(Check(name: "undo_replays_identically",
                            ok: got == want && !history.canUndo,
                            detail: "cells and temperatures 41 steps after an undo match the original run"))
        sim2.restore(history.redo(now: sim2.snapshot())!)
        let redone = sim2.snapshot()
        checks.append(Check(name: "redo_returns_to_the_painted_world",
                            ok: redone.cells == painted.cells && redone.temps == painted.temps
                                && redone.step == painted.step,
                            detail: "step \(redone.step)"))

        let g3 = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                          thermal: try Thermal(ctx: ctx))
        Scene.generate(into: g3, seed: opts.seed, kind: .oilfire)
        let fresh = future(try Simulator(ctx: ctx, grid: g3, opts: opts))
        sim2.load(.oilfire)
        checks.append(Check(name: "new_world_matches_a_fresh_launch",
                            ok: future(sim2) == fresh,
                            detail: "no pressure, heat or step count leaks from the old world"))

        sim2.load(.empty)
        let empty = Verify.stats(of: g2)
        checks.append(Check(name: "empty_world_is_empty",
                            ok: empty.counts[Int(GR_EMPTY)] == UInt64(opts.size * opts.size)
                                && empty.haloIntact,
                            detail: "empty=\(empty.counts[Int(GR_EMPTY)])"))

        // -- 7. the material list is clickable, and only the list -------------
        // Views only: no window, no app. Points are in top-left terms, the way
        // the list reads: row 0 is the first name on screen.
        let names = (0..<Int(GR_MAT_COUNT)).map { Cell.name($0) }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let hud = HUDView(frame: host.bounds, palette: [], names: names)
        host.addSubview(hud)
        hud.layout()
        let rowCentres = names.indices.map { NSPoint(x: 80, y: 700 - 14 - 8 - 17 * (Double($0) + 0.5)) }
        checks.append(Check(name: "every_material_row_picks_its_own_id",
                            ok: rowCentres.map { hud.material(at: $0) } == names.indices.map { $0 }
                                && rowCentres.allSatisfy { hud.hitTest($0) === hud },
                            detail: "\(names.count) rows"))
        checks.append(Check(name: "clicks_off_the_list_reach_the_world",
                            ok: [NSPoint(x: 450, y: 350), NSPoint(x: 80, y: 100), NSPoint(x: 200, y: 600)]
                                .allSatisfy { hud.hitTest($0) == nil },
                            detail: "centre, below the list, beside the list"))

        // -- report -----------------------------------------------------------
        var failures = 0
        for c in checks {
            if !c.ok { failures += 1 }
            print("PAINT \(c.ok ? "ok  " : "FAIL") \(c.name) -- \(c.detail)")
        }
        print("PAINT-TEST checks=\(checks.count) failures=\(failures) "
            + "ok=\(failures == 0 ? 1 : 0)")
        if failures > 0 { exit(1) }
    }
}
