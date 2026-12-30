import Foundation
import Metal
import GranularShaderTypes

/// Owns the compute pipelines and turns "run N steps" into encoded dispatches.
///
/// The binding layout is identical for every pass of every scheme, so a kernel
/// author never has to think about which indices are live -- everything is
/// always bound. See GranularCommon.h for the contract as the kernels see it.
final class Simulator {
    struct CompiledPass {
        let spec: PassSpec
        let state: MTLComputePipelineState
        let threadgroup: MTLSize
        let threads: MTLSize
        let exactGroups: Bool
    }

    let ctx: GPUContext
    let grid: Grid
    let scheme: Scheme
    let seed: UInt32
    let chainDepth: Int
    let dispReach: Int
    let doubleBuffer: Bool
    /// Does the medium BIAS the ladder? The field is advanced and displayed
    /// either way; this is the positive control for every claim about coupling.
    let medium: Bool
    /// See Options.instrument.
    let instrument: Bool
    let passes: [CompiledPass]

    /// Monotonic sub-step counter. Reaches the kernels as u.stepLo / u.stepHi,
    /// with u.phase = step & 3 precomputed for Margolus.
    private(set) var step: UInt64 = 0
    /// The scene this world started from, so it can be restarted.
    private(set) var scene: SceneKind

    init(ctx: GPUContext, grid: Grid, opts: Options,
         threadgroupOverride: (w: Int, h: Int)? = nil) throws {
        self.ctx = ctx
        self.grid = grid
        self.scheme = opts.scheme
        self.scene = opts.scene
        self.seed = opts.seed
        self.chainDepth = opts.chainDepth
        // 0 means "the world", which is the only value that can never be the
        // binding constraint on levelling. See GRUniforms.dispReach.
        self.dispReach  = opts.dispReach > 0 ? opts.dispReach : opts.size
        self.doubleBuffer = opts.scheme.usesDoubleBuffer(forced: opts.doubleBuffer)
        self.medium = opts.medium
        self.instrument = opts.instrument

        let tgOverride = threadgroupOverride ?? opts.threadgroup
        var compiled: [CompiledPass] = []
        for spec in opts.scheme.passes(doubleBuffer: doubleBuffer) {
            let tgPair = tgOverride ?? spec.defaultThreadgroup
            let tg = MTLSize(width: tgPair.w, height: tgPair.h, depth: 1)
            let threads = spec.threads(grid.size)
            let built = try ctx.pipeline(spec.function, threadgroup: tg, threads: threads)
            compiled.append(CompiledPass(spec: spec, state: built.state,
                                         threadgroup: tg, threads: threads,
                                         exactGroups: built.exact))
        }
        self.passes = compiled
    }

    var executionWidth: Int { passes[0].state.threadExecutionWidth }
    var maxThreadsPerThreadgroup: Int { passes[0].state.maxTotalThreadsPerThreadgroup }

    private func bind(_ enc: MTLComputeCommandEncoder, pass: CompiledPass, passIndex: Int) {
        let srcIdx = grid.current
        let dstIdx = doubleBuffer ? (1 - srcIdx) : srcIdx

        enc.setComputePipelineState(pass.state)
        enc.setBuffer(grid.grids[srcIdx], offset: 0, index: 0)
        enc.setBuffer(grid.grids[dstIdx], offset: 0, index: 1)
        enc.setBuffer(grid.intent,        offset: 0, index: 2)
        var u = grid.uniforms(step: step, pass: passIndex, seed: seed,
                              chainDepth: chainDepth, dispReach: dispReach,
                              doubleBuffer: doubleBuffer, medium: medium,
                              instrument: instrument)
        enc.setBytes(&u, length: MemoryLayout<GRUniforms>.stride, index: 3)
        enc.setBuffer(grid.debug, offset: 0, index: 4)
        // THE MEDIUM. Bound on every dispatch of every scheme, like everything
        // else in the binding contract (GranularCommon.h).
        enc.setBuffer(grid.fields[grid.fieldCurrent],     offset: 0, index: 5)
        enc.setBuffer(grid.fields[1 - grid.fieldCurrent], offset: 0, index: 6)
        enc.setBuffer(grid.fieldSrc,                      offset: 0, index: 7)
        enc.setBuffer(grid.fieldBias,                     offset: 0, index: 8)
        // TEMPERATURE (docs/HEAT.md). Same contract: bound everywhere.
        enc.setBuffer(grid.temps[grid.tempCurrent],     offset: 0, index: 9)
        enc.setBuffer(grid.temps[1 - grid.tempCurrent], offset: 0, index: 10)

        enc.setTexture(grid.gridTextures[srcIdx], index: 0)
        enc.setTexture(grid.gridTextures[dstIdx], index: 1)
        enc.setTexture(grid.intentTexture,        index: 2)
    }

    /// Encodes `count` whole steps into ONE compute encoder with
    /// dispatchType .serial. Metal's implicit inter-dispatch barrier on a
    /// serial encoder is exactly the guarantee propose/commit needs between its
    /// two passes, and what a multi-sub-step frame needs between steps. Putting
    /// sub-steps in separate command buffers instead would pay tens of
    /// microseconds of submission overhead each.
    func encode(steps count: Int, into cb: MTLCommandBuffer) {
        guard let enc = cb.makeComputeCommandEncoder(dispatchType: .serial) else { return }
        enc.label = "\(scheme.name) x\(count)"
        for _ in 0..<count {
            for (pi, pass) in passes.enumerated() {
                bind(enc, pass: pass, passIndex: pi)
                enc.dispatchThreads(pass.threads, threadsPerThreadgroup: pass.threadgroup)
                if pass.spec.swapAfter { grid.swap() }
                if pass.spec.swapFieldAfter { grid.swapField() }
                if pass.spec.swapTempAfter { grid.swapTemp() }
            }
            step &+= 1
        }
        enc.endEncoding()
    }

    /// One encoder per pass, with timestamp sampling at the encoder boundaries.
    /// Used only by --per-pass; it costs extra encoders, which is exactly why
    /// it is not the default path.
    func encodePerPass(steps count: Int, into cb: MTLCommandBuffer,
                       sampleBuffer: MTLCounterSampleBuffer, sampleIndexBase: Int) -> Int {
        var sampleIndex = sampleIndexBase
        for _ in 0..<count {
            for (pi, pass) in passes.enumerated() {
                let desc = MTLComputePassDescriptor()
                desc.dispatchType = .serial
                desc.sampleBufferAttachments[0].sampleBuffer = sampleBuffer
                desc.sampleBufferAttachments[0].startOfEncoderSampleIndex = sampleIndex
                desc.sampleBufferAttachments[0].endOfEncoderSampleIndex = sampleIndex + 1
                sampleIndex += 2

                guard let enc = cb.makeComputeCommandEncoder(descriptor: desc) else { continue }
                enc.label = pass.spec.function
                bind(enc, pass: pass, passIndex: pi)
                enc.dispatchThreads(pass.threads, threadsPerThreadgroup: pass.threadgroup)
                enc.endEncoding()
                if pass.spec.swapAfter { grid.swap() }
                if pass.spec.swapFieldAfter { grid.swapField() }
                if pass.spec.swapTempAfter { grid.swapTemp() }
            }
            step &+= 1
        }
        return sampleIndex
    }

    // --- replacing the world. GPU must be idle on the grid. ---------------

    func snapshot() -> WorldSnapshot { WorldSnapshot(grid: grid, step: step, scene: scene) }

    func restore(_ s: WorldSnapshot) {
        s.restore(into: grid)
        step = s.step
        scene = s.scene
    }

    /// Exactly the state a fresh launch with `--scene kind` starts from.
    func load(_ kind: SceneKind) {
        Scene.generate(into: grid, seed: seed, kind: kind)
        grid.clearField()
        step = 0
        scene = kind
    }

    /// Encode, commit, and block. Used for warmup and for --verify.
    func runBlocking(steps count: Int, batch: Int) {
        var remaining = count
        while remaining > 0 {
            let b = min(batch, remaining)
            guard let cb = ctx.queue.makeCommandBuffer() else { return }
            grid.zeroDebugCounters()
            encode(steps: b, into: cb)
            cb.commit()
            cb.waitUntilCompleted()
            remaining -= b
        }
    }
}
