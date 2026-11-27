import Foundation
import GranularShaderTypes

/// Whole-world fingerprint, computed on the CPU straight off the shared buffer.
///
/// Unified memory means this needs no readback, no `didModifyRange`, no blit
/// and no staging allocation -- after `waitUntilCompleted` the pointer is
/// simply valid.
struct VerifyStats {
    /// Indexed by material id, 0 ..< GR_MAT_MAX. Ids at or above GR_MAT_COUNT
    /// are unused rows and MUST stay at zero; a nonzero one is a corrupt
    /// material byte, which the mask in gr_mat() turns into a silent bug
    /// unless somebody counts them.
    var counts: [UInt64] = Array(repeating: 0, count: Int(GR_MAT_MAX))
    /// Hash over material ids only -- the mass-conservation fingerprint.
    var matHash: UInt64 = 0
    /// Hash over whole 32-bit cells -- also catches regA/regB/flags
    /// corruption, which is a stricter test: regA rides along with whatever
    /// moves a cell, so a scheme that duplicates matter usually duplicates a
    /// grain colour too.
    var byteHash: UInt64 = 0
    /// False if anything has written into the STONE border.
    var haloIntact: Bool = true

    var total: UInt64 { counts.reduce(0, &+) }

    /// Cells whose material id is outside the declared catalogue.
    var strayCount: UInt64 {
        (Int(GR_MAT_COUNT)..<Int(GR_MAT_MAX)).reduce(UInt64(0)) { $0 &+ counts[$1] }
    }

    /// Fixed field order, no timestamps, no floats -- built to be diffed
    /// line-for-line between steps and between runs.
    func line(step: UInt64) -> String {
        var parts = ["VERIFY", "step=\(step)"]
        for id in 0..<Int(GR_MAT_COUNT) {
            parts.append("\(Cell.name(id))=\(counts[id])")
        }
        parts.append("stray=\(strayCount)")
        parts.append("total=\(total)")
        parts.append(String(format: "mathash=0x%016llx", matHash))
        parts.append(String(format: "bytehash=0x%016llx", byteHash))
        parts.append("halo=\(haloIntact ? "ok" : "BROKEN")")
        return parts.joined(separator: " ")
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
        let base = grid.liveCells()
        let n = grid.size
        let halo = grid.halo
        let stride = grid.stride
        let slots = Int(GR_MAT_MAX)

        let lock = NSLock()
        var counts = [UInt64](repeating: 0, count: slots)
        var matHash: UInt64 = 0
        var byteHash: UInt64 = 0

        DispatchQueue.concurrentPerform(iterations: n) { iy in
            var c = [UInt64](repeating: 0, count: slots)
            var mh: UInt64 = 0
            var bh: UInt64 = 0
            let rowBase = (iy + halo) * stride + halo
            // Cell index is interior-relative so the fingerprint does not
            // change if --halo changes.
            let idxBase = UInt64(iy) &* UInt64(n)

            for ix in 0..<n {
                let cell = base[rowBase + ix]
                let m = Cell.material(cell)
                c[m] &+= 1
                let idx = idxBase &+ UInt64(ix)
                mh = mh &+ mix(idx, UInt64(m))
                bh = bh &+ mix(idx, UInt64(cell))
            }

            lock.lock()
            for k in 0..<slots { counts[k] &+= c[k] }
            matHash = matHash &+ mh
            byteHash = byteHash &+ bh
            lock.unlock()
        }

        var s = VerifyStats()
        s.counts = counts
        s.matHash = matHash
        s.byteHash = byteHash
        s.haloIntact = haloIsStone(grid)
        return s
    }

    /// THE TEMPERATURE PLANE, one line per sample (docs/HEAT.md).
    ///
    ///   temphash  position-keyed fingerprint of every interior temperature, so
    ///             determinism checks cover the plane exactly as bytehash covers
    ///             the cells.
    ///   sum       over NON-VOID interior cells, in GR_T_ONE units. Pure
    ///             transport conserves it except when matter becomes void.
    ///   void_bad  void cells whose temperature is not ambient. Must be 0 always.
    ///   mismatch  GR_TEMP_PROBE=1 only: non-void cells with temp !=
    ///             probeTemp(regA). Must be 0 at every step while the plane is
    ///             transport-only; it is the per-cell proof that heat moves
    ///             with matter. "-" when the probe is off.
    static func thermalLine(of grid: Grid, step: UInt64) -> String {
        let cells = grid.liveCells()
        let temps = grid.liveTemps()
        let n = grid.size, halo = grid.halo, stride = grid.stride
        let probe = grid.thermal.probe
        let ambient = Thermal.ambient
        let lock = NSLock()
        var hash: UInt64 = 0, sum: UInt64 = 0, voidBad = 0, mismatch = 0
        var lo = UInt16.max, hi = UInt16.min

        DispatchQueue.concurrentPerform(iterations: n) { iy in
            var h: UInt64 = 0, sm: UInt64 = 0, vb = 0, mm = 0
            var l = UInt16.max, u = UInt16.min
            let rowBase = (iy + halo) * stride + halo
            let idxBase = UInt64(iy) &* UInt64(n)
            for ix in 0..<n {
                let cell = cells[rowBase + ix]
                let t = temps[rowBase + ix]
                h = h &+ mix(idxBase &+ UInt64(ix), UInt64(t))
                if Cell.material(cell) == Int(GR_EMPTY) {
                    if t != ambient { vb += 1 }
                    continue
                }
                sm &+= UInt64(t)
                l = min(l, t); u = max(u, t)
                if probe && t != Thermal.probeTemp(regA: (cell >> 8) & 0xFF) { mm += 1 }
            }
            lock.lock()
            hash = hash &+ h; sum &+= sm; voidBad += vb; mismatch += mm
            lo = min(lo, l); hi = max(hi, u)
            lock.unlock()
        }
        let k = Double(GR_T_ONE)
        let range = lo > hi ? "-" : String(format: "%.3f..%.3f", Double(lo) / k, Double(hi) / k)
        return "THERMAL step=\(step) temphash=0x\(String(hash, radix: 16)) sum=\(sum) "
            + "range_k=\(range) void_bad=\(voidBad) mismatch=\(probe ? String(mismatch) : "-")"
    }

    /// The border is supposed to be immovable STONE. If a kernel writes into
    /// it, interior counts alone would not notice, so check it explicitly.
    private static func haloIsStone(_ grid: Grid) -> Bool {
        let base = grid.liveCells()
        let w = grid.width, h = grid.height, halo = grid.halo, stride = grid.stride
        let stone = Int(GR_STONE)

        func rowOK(_ y: Int, _ x0: Int, _ x1: Int) -> Bool {
            let r = y * stride
            for x in x0..<x1 where Cell.material(base[r + x]) != stone {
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

    /// Comparison summary printed at the end of a run.
    ///
    /// TWO SEPARATE CLAIMS, and conflating them is how a reaction bug hides:
    ///
    ///   total_delta      MUST be 0 always, for every scene. Every interior
    ///                    cell is written by exactly one thread every step, so
    ///                    a nonzero total is a plumbing bug, not physics.
    ///   per-material     Invariant only when no reaction row fires. The
    ///                    default scene contains no tagged material, so it is
    ///                    invariant there and `ok=1` means the movement
    ///                    bijection held. In --scene soup reactions author new
    ///                    matter on purpose and the deltas are DATA, not a
    ///                    failure; `reactions=1` says so.
    static func conservationLine(first: VerifyStats, last: VerifyStats) -> String {
        var deltas: [String] = []
        var anyMaterialDelta = false
        for id in 0..<Int(GR_MAT_COUNT) {
            let d = Int64(bitPattern: last.counts[id]) - Int64(bitPattern: first.counts[id])
            if d != 0 { anyMaterialDelta = true }
            deltas.append("\(Cell.name(id))=\(d)")
        }
        let totalDelta = Int64(bitPattern: last.total) - Int64(bitPattern: first.total)
        let strayOK = last.strayCount == 0
        let ok = totalDelta == 0 && last.haloIntact && strayOK

        return "CONSERVATION total_delta=\(totalDelta) "
             + "delta[" + deltas.joined(separator: " ") + "] "
             + "reactions=\(anyMaterialDelta ? 1 : 0) "
             + "stray=\(last.strayCount) "
             + "halo=\(last.haloIntact ? "ok" : "BROKEN") ok=\(ok ? 1 : 0)"
    }
}
