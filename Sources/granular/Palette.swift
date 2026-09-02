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

    /// One dispatch of `palette_dump`, GR_MAT_MAX threads. Returns the (r,g,b)
    /// column of `gMaterials`, in material-id order.
    static func read(ctx: GPUContext) throws -> [(UInt8, UInt8, UInt8)] {
        let n = Int(GR_MAT_MAX)
        let pso = try ctx.device.makeComputePipelineState(function: ctx.function("palette_dump"))
        guard let buf = ctx.device.makeBuffer(length: n * 4, options: .storageModeShared),
              let cb = ctx.queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            throw GRError("could not dispatch palette_dump")
        }
        enc.setComputePipelineState(pso)
        enc.setBuffer(buf, offset: 0, index: 0)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(
                                width: min(n, pso.maxTotalThreadsPerThreadgroup),
                                height: 1, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        let p = buf.contents().bindMemory(to: UInt8.self, capacity: n * 4)
        var out: [(UInt8, UInt8, UInt8)] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let r: UInt8 = p[i * 4]
            let g: UInt8 = p[i * 4 + 1]
            let b: UInt8 = p[i * 4 + 2]
            out.append((r, g, b))
        }
        return out
    }

    /// Point `Measure.palette` at the real table. Call once, after the context
    /// exists and before anything can dump a PNG.
    ///
    /// Deliberately non-throwing: a debug dump losing its colours must never be
    /// able to fail a `--verify` run, which is a correctness instrument. On the
    /// (unreachable in practice) failure path the literals stay in place and the
    /// dump is merely stale, exactly as it was before.
    static func install(ctx: GPUContext) {
        guard let live = try? read(ctx: ctx) else { return }
        Measure.palette = live
    }
}
