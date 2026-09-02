import Foundation
import Metal

/// Headless correctness mode. No window, no warmup (verification has to see
/// step 0), no timing claims.
///
/// Output is one VERIFY line per sampled step in a fixed field order, followed
/// by a CONSERVATION summary. It is built to be diffed:
///
///   granular --verify --scheme margolus --steps 200 --seed 1 > a.txt
///   granular --verify --scheme margolus --steps 200 --seed 1 --double-buffer > b.txt
///   diff a.txt b.txt        # must be empty, or the in-place path has an
///                           # ownership bug
///
/// and across schemes, where the step-0 lines must match exactly (same scene)
/// even though the streams diverge afterwards.
enum VerifyMode {

    static func run(opts: Options) throws {
        let ctx = try GPUContext()
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo)
        Scene.generate(into: grid, seed: opts.seed)

        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts)

        // Unset --verify-every means "every step" here; that is the stream the
        // mass-conservation check wants. Pass --verify-every N to thin it out
        // on long runs.
        let every = opts.verifyEvery > 0 ? opts.verifyEvery : 1

        print("INFO mode=verify scheme=\(opts.scheme.name) size=\(opts.size) halo=\(opts.halo) "
            + "seed=\(opts.seed) steps=\(opts.steps) verify_every=\(every) "
            + "mode_buffers=\(sim.doubleBuffer ? "pingpong" : "inplace")")

        let first = Verify.stats(of: grid)
        print(first.line(step: sim.step))

        var remaining = opts.steps
        var last = first
        while remaining > 0 {
            let n = min(every, remaining)
            sim.runBlocking(steps: n, batch: 1)
            remaining -= n
            last = Verify.stats(of: grid)
            print(last.line(step: sim.step))
        }

        print(Verify.conservationLine(first: first, last: last))

        if opts.dbg {
            let d = grid.debugCounters()
            print("DBG " + d.enumerated().map { "s\($0.offset)=\($0.element)" }.joined(separator: " "))
        }
    }
}
