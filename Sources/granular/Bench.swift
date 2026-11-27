import Foundation
import Metal
import GranularShaderTypes

/// Headless timing. No window is ever created in this path.
///
/// Two clocks are reported because they answer different questions:
///
///   gpu_ms       GPU-BUSY time per step. Taken from every command buffer's
///                GPUStartTime/GPUEndTime, merged as a UNION of intervals
///                rather than summed -- consecutive command buffers overlap on
///                the GPU timeline, and summing them double-counts badly enough
///                to report a "GPU time" larger than the wall clock. This is
///                the number a kernel change should move.
///
///   gpu_span_ms  Last GPUEndTime minus first GPUStartTime, per step. Includes
///                idle gaps between command buffers, so gpu_span >= gpu_busy.
///                The gap between the two is GPU starvation.
///
///   ms_per_step  Wall clock across the measured region, per step. Includes
///                encoding, submission and scheduling. What a frame costs.
///
/// `overhead_ms` = ms_per_step - gpu_ms is the dispatch overhead. Timing with
/// wall clock alone would hide it; timing with GPU counters alone would pretend
/// it does not exist. Hence both.
enum Bench {

    static func run(opts: Options) throws {
        let ctx = try GPUContext()
        printDeviceInfo(ctx, opts: opts)
        Scheme.warnIfUnsupported(opts.scheme)

        let shapes: [(w: Int, h: Int)?]
        if opts.sweepThreadgroups {
            shapes = sweepShapes(for: opts.scheme).map { Optional($0) }
        } else {
            shapes = [opts.threadgroup]
        }

        for shape in shapes {
            try runOne(ctx: ctx, opts: opts, threadgroup: shape)
        }
    }

    private static func sweepShapes(for scheme: Scheme) -> [(w: Int, h: Int)] {
        switch scheme {
        case .margolus:
            // Margolus threads map to 2x2 blocks, so a 32-wide x-extent already
            // covers 64 contiguous cells per SIMD group. Short, wide groups are
            // the ones worth trying; (8,8) is included as the naive control.
            return [(32, 2), (32, 4), (32, 8), (64, 2), (8, 8)]
        default:
            return [(32, 4), (32, 8), (32, 16), (64, 4), (64, 8)]
        }
    }

    private static func runOne(ctx: GPUContext, opts: Options,
                               threadgroup: (w: Int, h: Int)?) throws {
        let grid = try Grid(device: ctx.device, size: opts.size, halo: opts.halo,
                            thermal: try Thermal(ctx: ctx))
        Scene.generate(into: grid, seed: opts.seed, kind: opts.scene)

        let sim = try Simulator(ctx: ctx, grid: grid, opts: opts,
                                threadgroupOverride: threadgroup)

        let tgDesc = sim.passes.map { "\($0.threadgroup.width)x\($0.threadgroup.height)" }
            .joined(separator: ",")

        // ---- warmup. The first dispatches carry pipeline warm-up, first-touch
        // page faults on freshly allocated shared memory, and clock ramp. None
        // of that is representative, so it is run and thrown away.
        if opts.warmup > 0 {
            sim.runBlocking(steps: opts.warmup, batch: opts.batch)
        }

        let before = opts.verifyEvery > 0 ? Verify.stats(of: grid) : nil
        if let b = before { print(b.line(step: sim.step)) }
        if opts.verifyEvery > 0 {
            // The in-loop verification blocks on the GPU and then walks 16.8 MB
            // on the CPU, inside the timed region. Correctness and timing
            // cannot both be measured in the same pass; say so rather than
            // quietly publishing a bad number.
            print("WARN timing_invalid reason=verify_every_blocks_inside_measured_region")
        }

        // ---- measured region ------------------------------------------------
        // Submission is pipelined behind a small in-flight window so the CPU is
        // not the thing being measured, then every retained command buffer is
        // interrogated for its GPU timestamps after the last one lands.
        let inFlight = DispatchSemaphore(value: 8)
        var buffers: [MTLCommandBuffer] = []
        buffers.reserveCapacity(opts.steps / opts.batch + 1)

        grid.zeroDebugCounters()
        let t0 = DispatchTime.now().uptimeNanoseconds

        var remaining = opts.steps
        var stepsSinceVerify = 0
        while remaining > 0 {
            let b = min(opts.batch, remaining)
            inFlight.wait()
            guard let cb = ctx.queue.makeCommandBuffer() else {
                throw GRError("could not create a command buffer")
            }
            cb.addCompletedHandler { _ in inFlight.signal() }
            sim.encode(steps: b, into: cb)
            cb.commit()
            buffers.append(cb)
            remaining -= b
            stepsSinceVerify += b

            if opts.verifyEvery > 0 && stepsSinceVerify >= opts.verifyEvery {
                cb.waitUntilCompleted()
                print(Verify.stats(of: grid).line(step: sim.step))
                stepsSinceVerify = 0
            }
        }
        buffers.last?.waitUntilCompleted()
        let t1 = DispatchTime.now().uptimeNanoseconds

        let wallSec = Double(t1 - t0) / 1e9

        // Consecutive command buffers from one queue CAN overlap on the GPU
        // timeline -- the next one starts before the previous one retires. So
        // naively summing (gpuEndTime - gpuStartTime) double-counts the overlap
        // and can produce a "GPU time" larger than the wall clock, which is
        // nonsense. Merge the intervals and measure the union: that is real
        // GPU-busy time.
        var intervals: [(s: Double, e: Double)] = []
        intervals.reserveCapacity(buffers.count)
        var errors = 0
        for cb in buffers {
            if cb.error != nil { errors += 1; continue }
            let s = cb.gpuStartTime, e = cb.gpuEndTime
            guard e > s else { continue }
            intervals.append((s, e))
        }
        if errors > 0 {
            print("WARN command_buffer_errors=\(errors) first=\(buffers.first?.error.map(String.init(describing:)) ?? "-")")
        }
        intervals.sort { $0.s < $1.s }

        var gpuBusy = 0.0
        var gpuFirstStart = 0.0
        var gpuLastEnd = 0.0
        if var cur = intervals.first {
            gpuFirstStart = cur.s
            for iv in intervals.dropFirst() {
                if iv.s > cur.e {
                    gpuBusy += cur.e - cur.s
                    cur = iv
                } else {
                    cur.e = max(cur.e, iv.e)
                }
            }
            gpuBusy += cur.e - cur.s
            gpuLastEnd = max(cur.e, intervals.map(\.e).max() ?? cur.e)
        }

        let steps = Double(opts.steps)
        let msPerStep = wallSec * 1000.0 / steps
        let gpuMs = gpuBusy * 1000.0 / steps
        let gpuSpanMs = (gpuLastEnd > gpuFirstStart)
            ? (gpuLastEnd - gpuFirstStart) * 1000.0 / steps : 0.0
        let stepsPerSec = steps / wallSec
        let cells = Double(opts.size) * Double(opts.size)
        let cellsPerSec = cells * stepsPerSec

        let after = (before != nil) ? Verify.stats(of: grid) : nil
        if let a = after { print(a.line(step: sim.step)) }
        if let b = before, let a = after { print(Verify.conservationLine(first: b, last: a)) }

        print(String(format:
            "RESULT scheme=%@ scene=%@ size=%d halo=%d steps=%d warmup=%d batch=%d passes=%d tg=%@ "
          + "mode=%@ ms_per_step=%.4f gpu_ms=%.4f gpu_span_ms=%.4f overhead_ms=%.4f "
          + "steps_per_sec=%.1f cells_per_sec=%.3e steps_per_frame_60hz=%.1f",
            opts.scheme.name, opts.scene.name,
            opts.size, opts.halo, opts.steps, opts.warmup, opts.batch,
            sim.passes.count, tgDesc,
            sim.doubleBuffer ? "pingpong" : "inplace",
            msPerStep, gpuMs, gpuSpanMs, max(0, msPerStep - gpuMs),
            stepsPerSec, cellsPerSec, 16.6667 / max(msPerStep, 1e-9)))

        if opts.dbg {
            let d = grid.debugCounters()
            print("DBG " + d.enumerated().map { "s\($0.offset)=\($0.element)" }.joined(separator: " "))
        }

        if opts.perPass {
            try runPerPass(ctx: ctx, grid: grid, sim: sim, opts: opts, tgDesc: tgDesc)
        }
    }

    // -----------------------------------------------------------------------
    // Per-pass attribution via MTLCounterSampleBuffer.
    //
    // Only useful for propose/commit, where the interesting question is which
    // of the two passes dominates. Sampling happens at ENCODER boundaries, so
    // this path puts each pass in its own encoder -- which removes the overlap
    // the fused serial encoder gets between consecutive dispatches. Measured
    // consequence: the PASS lines sum to roughly 1.5x the fused step time.
    // READ THESE AS A RATIO BETWEEN PASSES, NEVER AS A STEP COST. The step cost
    // is the RESULT line.
    // -----------------------------------------------------------------------
    private static func runPerPass(ctx: GPUContext, grid: Grid, sim: Simulator,
                                   opts: Options, tgDesc: String) throws {
        guard let set = ctx.device.counterSets?.first(where: {
            $0.name == MTLCommonCounterSet.timestamp.rawValue
        }) else {
            print("INFO per_pass=unsupported reason=no_timestamp_counter_set")
            return
        }
        guard ctx.device.supportsCounterSampling(.atStageBoundary) else {
            print("INFO per_pass=unsupported reason=no_stage_boundary_sampling")
            return
        }

        let n = min(opts.steps, 32)
        let samples = 2 * sim.passes.count * n

        let desc = MTLCounterSampleBufferDescriptor()
        desc.counterSet = set
        desc.storageMode = .shared
        desc.sampleCount = samples
        desc.label = "granular.timestamps"

        let sb: MTLCounterSampleBuffer
        do {
            sb = try ctx.device.makeCounterSampleBuffer(descriptor: desc)
        } catch {
            print("INFO per_pass=unsupported reason=sample_buffer_alloc_failed")
            return
        }

        guard let cb = ctx.queue.makeCommandBuffer() else { return }
        _ = sim.encodePerPass(steps: n, into: cb, sampleBuffer: sb, sampleIndexBase: 0)
        cb.commit()
        cb.waitUntilCompleted()

        guard let data = try? sb.resolveCounterRange(0..<samples), !data.isEmpty else {
            print("INFO per_pass=unsupported reason=resolve_failed")
            return
        }

        // GPU ticks -> nanoseconds, from a two-point CPU/GPU correlation.
        // On Apple silicon the two clocks are the same nanosecond timebase, so
        // this ratio comes out at 1.0 -- but deriving it rather than assuming
        // it costs 2 ms once and keeps the code honest on any other device.
        let c0 = ctx.device.sampleTimestamps()
        usleep(2000)
        let c1 = ctx.device.sampleTimestamps()
        let gpuDelta = Double(c1.gpu &- c0.gpu)
        let cpuDelta = Double(c1.cpu &- c0.cpu)      // nanoseconds
        let nsPerTick = gpuDelta > 0 ? cpuDelta / gpuDelta : 1.0

        let ts: [UInt64] = data.withUnsafeBytes { raw in
            raw.bindMemory(to: MTLCounterResultTimestamp.self).map(\.timestamp)
        }

        var totals = [Double](repeating: 0, count: sim.passes.count)
        var valid = 0
        for stepIdx in 0..<n {
            for p in 0..<sim.passes.count {
                let i = 2 * (stepIdx * sim.passes.count + p)
                guard i + 1 < ts.count else { continue }
                let a = ts[i], b = ts[i + 1]
                guard b > a, a != MTLCounterErrorValue, b != MTLCounterErrorValue else { continue }
                totals[p] += Double(b - a) * nsPerTick / 1e6   // ms
                if p == 0 { valid += 1 }
            }
        }

        guard valid > 0 else {
            print("INFO per_pass=unsupported reason=all_samples_invalid")
            return
        }
        for (p, pass) in sim.passes.enumerated() {
            print(String(format: "PASS scheme=%@ size=%d pass=%d name=%@ tg=%dx%d gpu_ms=%.4f",
                         opts.scheme.name, opts.size, p, pass.spec.function,
                         pass.threadgroup.width, pass.threadgroup.height,
                         totals[p] / Double(valid)))
        }
    }

    // -----------------------------------------------------------------------

    private static func printDeviceInfo(_ ctx: GPUContext, opts: Options) {
        let d = ctx.device
        print("INFO device=\"\(d.name)\" unified_memory=\(d.hasUnifiedMemory ? 1 : 0) "
            + "max_working_set_mb=\(d.recommendedMaxWorkingSetSize / (1024 * 1024)) "
            + "max_threadgroup_memory=\(d.maxThreadgroupMemoryLength)")

        // Mirror of Grid's stride derivation, so the reported geometry is the
        // geometry that will actually be allocated.
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let halo = opts.halo
        let padded = opts.size + 2 * halo
        let alignR8 = max(1, d.minimumLinearTextureAlignment(for: .r8Uint))
        let alignRGBA = max(1, d.minimumLinearTextureAlignment(for: .rgba8Uint))
        let needRGBA = max(1, alignRGBA / gcd(alignRGBA, Grid.cellBytes))
        let unit = alignR8 / gcd(alignR8, needRGBA) * needRGBA
        let stride = ((padded + unit - 1) / unit) * unit
        let gridMiB = Double(stride * padded * Grid.cellBytes) / (1024 * 1024)
        let intentMiB = Double(stride * padded) / (1024 * 1024)
        print(String(format: "INFO grid_interior=%dx%d padded=%dx%d stride_cells=%d "
                           + "cell_bytes=%d align_r8=%d align_rgba8=%d "
                           + "bytes_per_grid_mib=%.2f resident_mib=%.2f",
                     opts.size, opts.size, padded, padded, stride, Grid.cellBytes,
                     alignR8, alignRGBA, gridMiB, gridMiB * 2 + intentMiB))

        // The design assumes a 32-wide SIMD group throughout. Assert it rather
        // than trusting it.
        if let probe = try? ctx.device.makeComputePipelineState(
            function: try ctx.function("passthrough_step")) {
            print("INFO thread_execution_width=\(probe.threadExecutionWidth) "
                + "max_threads_per_threadgroup=\(probe.maxTotalThreadsPerThreadgroup)")
            if probe.threadExecutionWidth != 32 {
                print("WARN thread_execution_width is \(probe.threadExecutionWidth), "
                    + "not the 32 every threadgroup shape here assumes")
            }
        }
    }
}
