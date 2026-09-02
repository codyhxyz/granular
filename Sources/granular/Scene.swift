import Foundation
import Metal
import GranularShaderTypes

/// Deterministic initial world, a pure function of (size, seed).
///
/// A static grid benchmarks nothing, so this scene is built to keep moving for
/// thousands of steps:
///
///   * a tall, narrow WATER column on the left that must collapse and then
///     find its level rightward along the floor -- this is the O(L) lateral
///     flow path, and it is what will expose a water rule that diffuses
///     instead of flowing;
///   * a SAND blob suspended high on the right that free-falls the full height
///     of the world, so the chain-scan / multi-cell-fall paths get exercised;
///   * a wide SAND slab across the top that rains down and has to build a rest
///     angle on the floor and on the ledges;
///   * WALL ledges and a basin divider, so sand piles against something and
///     water is contained rather than running off the edge and settling flat
///     in ten steps.
///
/// Everything is written straight into the shared MTLBuffer the GPU will read.
/// Unified memory: no staging allocation, no blit, no upload.
enum Scene {

    /// Same mixing function as `gr_hash3` in GranularCommon.h, so CPU-side and
    /// GPU-side jitter agree if a kernel ever needs to reproduce it.
    @inline(__always)
    static func hash3(_ x: UInt32, _ y: UInt32, _ s: UInt32) -> UInt32 {
        var h = (x &* 0x9E37_79B9) ^ (y &* 0x85EB_CA6B) ^ (s &* 0xC2B2_AE35)
        h ^= h >> 16; h = h &* 0x7FEB_352D
        h ^= h >> 15; h = h &* 0x846C_A68B
        h ^= h >> 16
        return h
    }

    static func generate(into grid: Grid, seed: UInt32) {
        let n = grid.size
        let halo = grid.halo
        let stride = grid.stride

        // The whole allocation starts as WALL. That covers the halo ring and
        // the unused stride padding past `width` in one go, and means a kernel
        // that wanders out of the interior hits immovable matter rather than
        // the EMPTY that an accidental zero-fill would give it.
        let base = grid.grids[0].contents().bindMemory(to: UInt8.self, capacity: grid.bytes)
        memset(base, Int32(GR_WALL), grid.bytes)

        // --- layout, all derived from n so any --size gives the same scene ---
        let groundH   = max(4, n / 64)
        let floorY    = n - groundH

        let dividerX  = n * 46 / 100
        let dividerW  = max(2, n / 256)
        let dividerY0 = n * 60 / 100

        let waterX0   = n *  6 / 100
        let waterX1   = n * 22 / 100
        let waterY0   = n * 30 / 100

        let slabX0    = n * 28 / 100
        let slabX1    = n * 80 / 100
        let slabY0    = n *  4 / 100
        let slabY1    = n *  9 / 100

        let blobCX    = n * 66 / 100
        let blobCY    = n * 20 / 100
        let blobR     = n * 13 / 100
        let blobR2    = blobR * blobR

        // Three ledges for sand to pile on and water to spill around.
        let ledges: [(x0: Int, x1: Int, y0: Int, h: Int)] = [
            (n * 30 / 100, n * 52 / 100, n * 46 / 100, max(2, n / 256)),
            (n * 58 / 100, n * 88 / 100, n * 60 / 100, max(2, n / 256)),
            (n * 12 / 100, n * 34 / 100, n * 74 / 100, max(2, n / 256)),
        ]

        DispatchQueue.concurrentPerform(iterations: n) { iy in
            let rowBase = (iy + halo) * stride + halo
            let uy = UInt32(iy)

            for ix in 0..<n {
                var mat: Int32 = GR_EMPTY

                if iy >= floorY {
                    mat = GR_WALL
                } else if ix >= dividerX && ix < dividerX + dividerW && iy >= dividerY0 {
                    mat = GR_WALL
                } else {
                    var onLedge = false
                    for l in ledges where ix >= l.x0 && ix < l.x1 && iy >= l.y0 && iy < l.y0 + l.h {
                        onLedge = true
                        break
                    }
                    if onLedge {
                        mat = GR_WALL
                    } else if ix >= waterX0 && ix < waterX1 && iy >= waterY0 && iy < floorY {
                        mat = GR_WATER
                    } else if ix >= slabX0 && ix < slabX1 && iy >= slabY0 && iy < slabY1 {
                        // 85% fill: a porous slab starts moving immediately
                        // instead of behaving like one rigid block.
                        let h = hash3(UInt32(ix), uy, seed &+ 0x51)
                        mat = (h % 100) < 85 ? GR_SAND : GR_EMPTY
                    } else {
                        let dx = ix - blobCX, dy = iy - blobCY
                        if dx * dx + dy * dy < blobR2 {
                            let h = hash3(UInt32(ix), uy, seed &+ 0xA7)
                            mat = (h % 100) < 90 ? GR_SAND : GR_EMPTY
                        }
                    }
                }

                var cell = UInt8(truncatingIfNeeded: mat)
                if mat != GR_EMPTY {
                    let h = hash3(UInt32(ix), uy, seed)
                    // bits [7:3] static colour jitter
                    cell |= UInt8(truncatingIfNeeded: (h >> 7) & UInt32(GR_TINT_MASK)) << UInt8(GR_TINT_SHIFT)
                    // bit [2] initial lateral preference, water only
                    if mat == GR_WATER && (h & 0x40) != 0 {
                        cell |= UInt8(truncatingIfNeeded: GR_FLOW_BIT)
                    }
                }
                base[rowBase + ix] = cell
            }
        }

        // The back buffer starts as an exact copy. A ping-pong scheme whose
        // first pass fails to write some cell then reveals itself as a
        // checksum drift rather than as a screenful of garbage, and an
        // in-place scheme is unaffected either way.
        memcpy(grid.grids[1].contents(), grid.grids[0].contents(), grid.bytes)
        memset(grid.intent.contents(), Int32(GR_I_NONE), grid.bytes)
    }
}
