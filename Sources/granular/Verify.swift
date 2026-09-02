import Foundation
import GranularShaderTypes

/// Whole-world fingerprint, computed on the CPU straight off the shared buffer.
///
/// Unified memory means this needs no readback, no `didModifyRange`, no blit
/// and no staging allocation -- after `waitUntilCompleted` the pointer is
/// simply valid. At 4096^2 that is a 16.8 MB scan, which is why it is cheap
/// enough to leave enabled every N steps during a bench run.
struct VerifyStats {
    /// Indexed by material id: EMPTY, WATER, SAND, WALL.
    var counts: [UInt64] = [0, 0, 0, 0]
    /// Hash over material bits only -- the mass-conservation fingerprint.
    var matHash: UInt64 = 0
    /// Hash over whole bytes -- also catches TINT corruption, which is a
    /// stricter test: TINT rides along with whatever moves a cell, so a scheme
    /// that duplicates matter usually duplicates a tint too.
    var byteHash: UInt64 = 0
    /// False if anything has written into the WALL border.
    var haloIntact: Bool = true

    var total: UInt64 { counts.reduce(0, &+) }

    /// Fixed field order, no timestamps, no floats -- built to be diffed
    /// line-for-line between steps and between runs.
    func line(step: UInt64) -> String {
        String(format: "VERIFY step=%llu empty=%llu water=%llu sand=%llu wall=%llu total=%llu mathash=0x%016llx bytehash=0x%016llx halo=%@",
               step, counts[0], counts[1], counts[2], counts[3], total,
               matHash, byteHash, haloIntact ? "ok" : "BROKEN")
    }
}

enum Verify {

    /// Order-independent so a GPU reduction can reproduce it later without
    /// caring about thread scheduling: the per-cell contributions are combined
    /// with wrapping addition, which is commutative and associative.
    @inline(__always)
    private static func mix(_ index: UInt64, _ value: UInt64) -> UInt64 {
        var z = index &* 0x9E37_79B9_7F4A_7C15 &+ (value &+ 1) &* 0xD6E8_FEB8_6659_FD93
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    static func stats(of grid: Grid) -> VerifyStats {
        let base = grid.liveBytes()
        let n = grid.size
        let halo = grid.halo
        let stride = grid.stride

        let lock = NSLock()
        var counts: [UInt64] = [0, 0, 0, 0]
        var matHash: UInt64 = 0
        var byteHash: UInt64 = 0

        DispatchQueue.concurrentPerform(iterations: n) { iy in
            var c: [UInt64] = [0, 0, 0, 0]
            var mh: UInt64 = 0
            var bh: UInt64 = 0
            let rowBase = (iy + halo) * stride + halo
            // Cell index is interior-relative so the fingerprint does not
            // change if --halo changes.
            let idxBase = UInt64(iy) &* UInt64(n)

            for ix in 0..<n {
                let b = base[rowBase + ix]
                let m = UInt64(b & UInt8(truncatingIfNeeded: GR_MAT_MASK))
                c[Int(m)] &+= 1
                let idx = idxBase &+ UInt64(ix)
                mh = mh &+ mix(idx, m)
                bh = bh &+ mix(idx, UInt64(b))
            }

            lock.lock()
            for k in 0..<4 { counts[k] &+= c[k] }
            matHash = matHash &+ mh
            byteHash = byteHash &+ bh
            lock.unlock()
        }

        var s = VerifyStats()
        s.counts = counts
        s.matHash = matHash
        s.byteHash = byteHash
        s.haloIntact = haloIsWall(grid)
        return s
    }

    /// The border is supposed to be immovable WALL. If a kernel writes into it,
    /// interior counts alone would not notice, so check it explicitly -- it is
    /// a few hundred thousand cells, which is nothing.
    private static func haloIsWall(_ grid: Grid) -> Bool {
        let base = grid.liveBytes()
        let w = grid.width, h = grid.height, halo = grid.halo, stride = grid.stride
        let wall = UInt8(truncatingIfNeeded: GR_WALL)

        func rowOK(_ y: Int, _ x0: Int, _ x1: Int) -> Bool {
            let r = y * stride
            for x in x0..<x1 where (base[r + x] & UInt8(truncatingIfNeeded: GR_MAT_MASK)) != wall {
                return false
            }
            return true
        }

        for y in 0..<halo where !rowOK(y, 0, w) { return false }
        for y in (h - halo)..<h where !rowOK(y, 0, w) { return false }
        for y in halo..<(h - halo) {
            if !rowOK(y, 0, halo) { return false }
            if !rowOK(y, w - halo, w) { return false }
        }
        return true
    }

    /// Comparison summary printed at the end of a run. Deltas are signed so a
    /// leak and a duplication read differently at a glance.
    static func conservationLine(first: VerifyStats, last: VerifyStats) -> String {
        func d(_ i: Int) -> Int64 {
            Int64(bitPattern: last.counts[i]) - Int64(bitPattern: first.counts[i])
        }
        let dw = d(1), ds = d(2), dl = d(3)
        let ok = dw == 0 && ds == 0 && dl == 0 && last.haloIntact
        return "CONSERVATION water_delta=\(dw) sand_delta=\(ds) wall_delta=\(dl) "
             + "halo=\(last.haloIntact ? "ok" : "BROKEN") ok=\(ok ? 1 : 0)"
    }
}
