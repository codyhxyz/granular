import Foundation
import Metal
import GranularShaderTypes

/// THE COLOUR COLUMN, READ OFF THE GPU.
///
/// ---------------------------------------------------------------------------
///  WHY THIS FILE EXISTS (an integration seam, not a feature)
/// ---------------------------------------------------------------------------
///
/// `Kernels/Materials.h` is the one property table. It is compiled into the
/// metallib and is NOT visible to Swift -- `Kernels/` is excluded from the Swift
/// target, because the same file has to be `constant` on the Metal side. So any
/// host code that wants a material's colour has exactly two options: dispatch
/// `palette_dump` and read the real column, or retype the triples.
///
/// The window already did the right thing (WindowMode.readPalette). The debug
/// PNG writer did not: `Measure.palette` was a hand-copied list, and by the time
/// the four concurrent workstreams landed, NINE of its TEN rows disagreed with
/// the table -- smoke had drifted from (168,164,170) to (74,72,78), a light grey
/// recorded as a dark one. That is not cosmetic. `GR_PNG=` is documented as the
/// pre-flight check on the render path ("if the window looks materially
/// different from the PNG, the render path is wrong, not the sim"), and a stale
/// palette makes that check report a false alarm against a correct renderer.
///
/// The fix is not to re-copy the numbers -- they would drift again on the next
/// recolour. It is to delete the second source: `Measure.palette` is now a `var`
/// that this function overwrites at startup, so the dump and the window and the
/// fragment shader all read the one table on the GPU. The literals left in
/// Measure.swift are a fallback for a GPU-less path and are never used by any
/// mode that has a device.
enum Palette {

    /// One dispatch of `palette_dump`, 2*GR_MAT_MAX threads. Returns the (r,g,b)
    /// colour column of `gMaterials`, the decay column (lifetime in steps, and
    /// the material id the row turns this one into) AND the `emissive` bit, all
    /// in material-id order, all straight off the one table.
    ///
    /// The decay column is here for exactly the reason the colour column is.
    /// `gr_cell_colour()` fades a cell toward its decay product as regB climbs
    /// (PRINCIPLES 1 -- the fuel channel has to be visible), so the PNG dump has
    /// to do the same arithmetic, so it needs the same two numbers. Retyping
    /// them into Swift would re-create the second source this file was written
    /// to delete.
    static func read(ctx: GPUContext) throws -> (rgb: [(UInt8, UInt8, UInt8)],
                                                 decay: [(lifetime: Int, product: Int)],
                                                 emissive: [Bool],
                                                 initTemp: [UInt16]) {
        let n = Int(GR_MAT_MAX)
        let pso = try ctx.device.makeComputePipelineState(function: ctx.function("palette_dump"))
        guard let buf = ctx.device.makeBuffer(length: n * 3 * 4, options: .storageModeShared),
              let cb = ctx.queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            throw GRError("could not dispatch palette_dump")
        }
        enc.setComputePipelineState(pso)
        enc.setBuffer(buf, offset: 0, index: 0)
        enc.dispatchThreads(MTLSize(width: n * 3, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(
                                width: min(n * 3, pso.maxTotalThreadsPerThreadgroup),
                                height: 1, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        let p = buf.contents().bindMemory(to: UInt8.self, capacity: n * 3 * 4)
        var rgb: [(UInt8, UInt8, UInt8)] = []
        var decay: [(lifetime: Int, product: Int)] = []
        var emissive: [Bool] = []
        var initTemp: [UInt16] = []
        rgb.reserveCapacity(n)
        decay.reserveCapacity(n)
        emissive.reserveCapacity(n)
        for i in 0..<n {
            rgb.append((p[i * 4], p[i * 4 + 1], p[i * 4 + 2]))
            let o = (n + i) * 4
            // Fourth component is "this material has a decay row"; without it a
            // row with lifetime 0 would be indistinguishable from no row.
            decay.append(p[o + 3] == 0 ? (0, i)
                                       : (Int(p[o]), Int(p[o + 1])))
            // Third component is the `emissive` bit. Same argument as the decay
            // column: Measure.raster() has to reproduce the halo the fragment
            // shader draws, so it needs to be told which rows glow rather than
            // keeping a second list that drifts.
            emissive.append(p[o + 2] != 0)
            let t = (2 * n + i) * 4
            initTemp.append(UInt16(p[t]) | (UInt16(p[t + 1]) << 8))
        }
        return (rgb, decay, emissive, initTemp)
    }

    /// Point `Measure.palette`, `Measure.decay` and `Measure.emissive` at the
    /// real table. Call once,
    /// after the context exists and before anything can dump a PNG.
    ///
    /// Deliberately non-throwing: a debug dump losing its colours must never be
    /// able to fail a `--verify` run, which is a correctness instrument. On the
    /// (unreachable in practice) failure path the literals stay in place and the
    /// dump is merely stale, exactly as it was before.
    static func install(ctx: GPUContext) {
        guard let live = try? read(ctx: ctx) else { return }
        Measure.palette  = live.rgb
        Measure.decay    = live.decay
        Measure.emissive = live.emissive
    }
}
