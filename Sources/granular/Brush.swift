import Foundation

/// A CPU-side view of the live grid buffer, in cells.
///
/// UNIFIED MEMORY IS WHY THE BRUSH NEEDS NO KERNEL. Every grid allocation is
/// `.storageModeShared` (Grid.swift), so the pointer below IS the memory the
/// compute kernel reads. Painting is a handful of 32-bit stores into pages the
/// GPU already owns -- no staging buffer, no upload, no paint kernel, no extra
/// binding on the frozen compute contract. A radius-96 stamp is ~29k stores,
/// which is under 30 microseconds and happens once per frame at most.
///
/// The synchronisation rule is stated in WindowMode.draw() and is the only
/// thing that makes this safe: the host writes here ONLY at a point where the
/// previous command buffer has completed and the next has not been encoded.
struct World {
    let cells: UnsafeMutablePointer<UInt32>
    /// CELLS per row, not bytes (GRUniforms.stride).
    let stride: Int
    /// Halo ring thickness. Interior cell (x,y) lives at (x+halo, y+halo).
    let halo: Int
    /// Interior edge length. Interior coordinates are [0, size).
    let size: Int
    /// The live temperature plane, same indexing as `cells` (docs/HEAT.md).
    let temps: UnsafeMutablePointer<UInt16>
    /// The one authoring rule (Thermal.author). A closure, not the Thermal
    /// type, so this file still compiles standalone for camera_selftest.
    let authorTemp: (UInt32) -> UInt16
}

/// Brush state, and the one function in the project that AUTHORS matter.
///
/// PRINCIPLES 7 classes every write as transported, authored, or
/// transported-with-decrement. The brush is the pure AUTHORED case and it is
/// the only one -- which is exactly why it lives here, in host code, outside
/// the conserving kernel, instead of being smuggled into the evaluator. The
/// conservation proof in ProposeCommit.metal is a statement about the kernel;
/// the brush changes the world between steps, in full view, because a human
/// asked it to.
struct Brush {

    /// GR_EMPTY. Not imported from GranularShaderTypes so this file stays
    /// compilable standalone for `Tools/camera_selftest.swift`; WindowMode
    /// asserts it against the contract at startup.
    static let emptyMaterial = 0

    /// Radius bounds, in cells. 0 is a single cell -- you need that to place one
    /// grain and watch exactly one thing happen (PRINCIPLES 1).
    static let minRadius = 0
    static let maxRadius = 96

    /// Currently selected material id, chosen with the number keys.
    var material: Int = 2      // SAND: the material that most obviously falls.
    /// Radius in cells; the painted disc is radius+0.5 cells across the centre.
    var radius: Int = 6

    /// xorshift64*, seeded from the world seed. Painting does not have to be
    /// deterministic -- --verify never paints -- but a fixed seed means two
    /// runs of the same demo look the same, which is worth having for free.
    private var rng: UInt64

    init(seed: UInt32 = 1) {
        rng = UInt64(seed) &* 0x9E3779B97F4A7C15 | 1
    }

    private mutating func next() -> UInt64 {
        rng ^= rng >> 12
        rng ^= rng << 25
        rng ^= rng >> 27
        return rng &* 2685821657736338717
    }

    mutating func adjustRadius(by delta: Int) {
        radius = min(max(radius + delta, Brush.minRadius), Brush.maxRadius)
    }

    /// The cell a stamp writes.
    ///
    /// regA IS RANDOMISED, and that is not cosmetic garnish. It is the per-grain
    /// colour grain the fragment shader modulates by, and it is the decorrelating
    /// input to every probability roll in the evaluator. Painted material with a
    /// constant regA would look like flat plastic sitting next to simulated
    /// material AND would roll its topple/lateral chances in lockstep across the
    /// whole stroke -- a slab of sand that moves as one object.
    ///
    /// regB is left ZERO, matching `gr_with_mat()`: it is a budget belonging to
    /// a material and nothing in the engine reads it yet. See the handoff note
    /// -- the moment regB becomes a fuel budget, painted FIRE needs seeding here
    /// or it will die on the frame it is born.
    ///
    /// The FLOW bit is randomised so a freshly painted body of liquid does not
    /// spread every cell the same way on its first step.
    private mutating func packedCell(_ m: Int) -> UInt32 {
        if m == Brush.emptyMaterial { return 0 }   // == gr_void_cell()
        let r = next()
        let regA = UInt32((r >> 24) & 0xFF)
        let flags = UInt32((r >> 40) & 1)          // GR_F_FLOW
        return UInt32(UInt8(truncatingIfNeeded: m))
            | (regA << 8)
            | (flags << 24)
    }

    /// Stamp one filled disc centred on the fractional interior cell (cx, cy).
    /// Cells outside [0, size) are dropped: THE BRUSH NEVER WRITES THE HALO.
    /// Punching a hole in the stone ring would open the world to a mass leak
    /// that no --verify run would ever see, because --verify never paints.
    @discardableResult
    mutating func stamp(into w: World, cellX cx: Double, cellY cy: Double,
                        erase: Bool) -> Int {
        let m = erase ? Brush.emptyMaterial : material
        let r = radius
        let rr = Double(r) + 0.5
        let rr2 = rr * rr

        guard cx.isFinite, cy.isFinite else { return 0 }
        let icx = Int(cx.rounded(.down))
        let icy = Int(cy.rounded(.down))

        let x0 = max(0, icx - r), x1 = min(w.size - 1, icx + r)
        let y0 = max(0, icy - r), y1 = min(w.size - 1, icy + r)
        guard x0 <= x1, y0 <= y1 else { return 0 }

        var written = 0
        for y in y0...y1 {
            let dy = Double(y - icy)
            let dy2 = dy * dy
            let rowBase = (y + w.halo) * w.stride + w.halo
            for x in x0...x1 {
                let dx = Double(x - icx)
                if dx * dx + dy2 > rr2 { continue }
                let cell = packedCell(m)
                w.cells[rowBase + x] = cell
                w.temps[rowBase + x] = w.authorTemp(cell)
                written += 1
            }
        }
        return written
    }

    /// Stamp along the segment from `from` to `to`, so a fast drag paints a
    /// continuous stroke instead of a dotted line. `from` is NOT re-stamped:
    /// it was the previous frame's `to`.
    @discardableResult
    mutating func stroke(into w: World,
                         from: (x: Double, y: Double)?,
                         to: (x: Double, y: Double),
                         erase: Bool) -> Int {
        guard let a = from else {
            return stamp(into: w, cellX: to.x, cellY: to.y, erase: erase)
        }
        let dx = to.x - a.x, dy = to.y - a.y
        let dist = (dx * dx + dy * dy).squareRoot()
        guard dist.isFinite else { return 0 }
        // Half a radius between stamps keeps the discs overlapping. 0.5 cells is
        // the floor, and that floor is what makes a radius-0 brush draw a
        // CONNECTED line: consecutive stamp centres are then at most 0.5 cells
        // apart on each axis, so the cells they land in are either the same cell
        // or 8-adjacent, and the painted set is a single 8-connected component.
        // That is exactly the density Bresenham produces. It does NOT paint the
        // full supercover -- a line that clips the corner of a cell for a sliver
        // of its length may skip it -- and it should not: a supercover line is
        // fatter than the line the user drew.
        let step = max(0.5, Double(radius) * 0.5)
        let n = max(1, min(4096, Int((dist / step).rounded(.up))))
        var written = 0
        for i in 1...n {
            let t = Double(i) / Double(n)
            written += stamp(into: w, cellX: a.x + dx * t, cellY: a.y + dy * t,
                             erase: erase)
        }
        return written
    }
}
