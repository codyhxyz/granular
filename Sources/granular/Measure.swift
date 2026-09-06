import Foundation
import Compression
import GranularShaderTypes

//
//  Measure.swift -- the instrument.
//
//  Everything in here reads the shared grid buffer directly (unified memory: no
//  readback, no blit) and turns behaviour into a NUMBER. The point is that
//  "sand piles nicely" and "the water stopped shimmering" stop being opinions.
//
//  Output convention: one line per fact, first token is the record type, every
//  field is `key=value`, no floats without a fixed format, no timestamps. Built
//  to be grepped and diffed.
//
//  NOTHING HERE MUTATES THE SIMULATION. Measurement is read-only by
//  construction, so it can never perturb the conservation or determinism
//  results it sits next to.
//

// ===========================================================================
//  READ-ONLY GRID VIEW
// ===========================================================================

/// Interior-coordinate reader. Interior cell (x,y) with x,y in [0,size).
struct GridView {
    let base: UnsafePointer<UInt32>
    let n: Int
    let halo: Int
    let stride: Int

    init(_ grid: Grid) {
        self.base = grid.liveCells()
        self.n = grid.size
        self.halo = grid.halo
        self.stride = grid.stride
    }

    @inline(__always) func cell(_ x: Int, _ y: Int) -> UInt32 {
        base[(y + halo) * stride + (x + halo)]
    }
    @inline(__always) func mat(_ x: Int, _ y: Int) -> Int {
        Cell.material(cell(x, y))
    }
}

/// Read-only view of THE MEDIUM (Kernels/Field.metal), in INTERIOR field
/// coordinates. Same unified-memory story as GridView: these are the exact
/// bytes the field advance wrote, with no readback.
struct FieldView {
    let base: UnsafePointer<Int16>
    /// Interior field cells per axis.
    let n: Int
    let cstride: Int
    /// World cells per field cell.
    let ratio: Int

    init(_ grid: Grid) {
        self.base = grid.liveField()
        self.n = grid.coarse
        self.cstride = grid.cstride
        self.ratio = Grid.fieldRatio
    }

    /// Q8 pressure. Out of range reads as 0, which is exactly what the
    /// permanently-zero ring holds, so callers need no bounds branch either.
    @inline(__always) func p(_ cx: Int, _ cy: Int) -> Int {
        guard cx >= 0, cy >= 0, cx < n, cy < n else { return 0 }
        return Int(base[((cy + 1) * cstride + (cx + 1)) * 4])
    }
    @inline(__always) func vx(_ cx: Int, _ cy: Int) -> Int {
        guard cx >= 0, cy >= 0, cx < n, cy < n else { return 0 }
        return Int(base[((cy + 1) * cstride + (cx + 1)) * 4 + 1])
    }
    @inline(__always) func vy(_ cx: Int, _ cy: Int) -> Int {
        guard cx >= 0, cy >= 0, cx < n, cy < n else { return 0 }
        return Int(base[((cy + 1) * cstride + (cx + 1)) * 4 + 2])
    }
}

// ===========================================================================
//  PRESSURE  --  "is the medium being driven, and does it fall off?"
// ===========================================================================

/// THE INSTRUMENT FOR PRD_PARITY ITEM 6, and it is deliberately two claims
/// rather than one, because the item's acceptance is two claims:
///
///   * DRIVEN. `peak` is the largest |p| anywhere in the field, in Q8. A field
///     that is not being driven reads peak=0, and every inert scene in this
///     repository does read exactly 0 at every step -- which is the same fact
///     that makes those scenes bit-identical to the pre-medium engine.
///   * FALLS OFF WITH DISTANCE. `r0_2`, `r3_5`, `r6_10` are mean |p| over the
///     field cells at those Chebyshev distances from the peak, and `falloff` is
///     1 only when the three are strictly decreasing. THAT is the difference
///     between "a bright region centred on the burst falling off with distance"
///     and a flat wash, and it is the half a still image cannot be trusted for.
///
/// A METRIC IS NECESSARY, NEVER SUFFICIENT -- the PNG view mode ships in the
/// same commit for exactly that reason.
struct PressureResult {
    let step: UInt64
    let peak: Int
    let peakX: Int          // INTERIOR WORLD coordinate of the peak field cell
    let peakY: Int
    let driven: Int         // field cells with |p| >= GR_F_DEAD_HOST
    let r0_2: Int
    let r3_5: Int
    let r6_10: Int
    let falloff: Bool

    func line() -> String {
        "PRESSURE step=\(step) peak=\(peak) peak_at=\(peakX),\(peakY) "
        + "driven=\(driven) r0_2=\(r0_2) r3_5=\(r3_5) r6_10=\(r6_10) "
        + "falloff=\(falloff ? 1 : 0)"
    }
}

/// THE COUPLING COUNTER. `lifts` and `steers` are the two -- and the only two
/// -- places the medium touches the simulation, tallied by the kernel itself
/// (GR_MEDIUM_COUNT, --verify only) rather than inferred from the world.
///
/// WHY THIS AND NOT A DISPLACEMENT DIFF. The obvious instrument -- snapshot the
/// world at the burst, count changed cells per annulus later -- was built first
/// and MEASURED USELESS, which is worth recording so nobody builds it again:
/// on `soup` it read far=3497 with the medium coupled and far=9390 with it
/// switched off. It is not measuring shove, it is measuring how far two
/// trajectories have diverged, and in a reaction-rich scene chaos dominates the
/// signal by a factor of three IN THE WRONG DIRECTION. This counts the events
/// themselves: exact, deterministic (an addition of ones), and EXACTLY ZERO
/// under GR_MEDIUM=0, which is what a positive control has to be.
///
/// `lifts` COUNTS RUNGS PROPOSED AND `lifts_won` COUNTS MOVES THAT HAPPENED,
/// and the two are kept side by side because the difference is the whole of an
/// independent verifier's objection to the first version of this instrument: a
/// proposal can lose its winner scan at the destination, so `lifts` is an UPPER
/// BOUND on displacement and must never be quoted as one. `lifts_won` is
/// tallied by COMMIT (GR_DBG_LIFT_WON), at the one place a moved byte is
/// written into its new home.
///
/// Neither says WHERE. The spatial claim is PRESSURE's three rings for the
/// FIELD and THROW's three rings for the MATTER.
struct MediumResult {
    let step: UInt64
    let lifts: Int
    let steers: Int
    let won: Int
    let liftsSeen: Int
    let steersSeen: Int
    let wonSeen: Int

    func line() -> String {
        "MEDIUM step=\(step) lifts=\(lifts) steers=\(steers) won=\(won) "
        + "lifts_seen=\(liftsSeen) steers_seen=\(steersSeen) "
        + "lifts_won=\(wonSeen)"
    }
}

/// THE DISPLACEMENT GRADIENT -- the medium's effect on MATTER, measured on the
/// world instead of on the field, and the instrument PRD_PARITY item 6's visual
/// test actually needs.
///
/// WHAT IT COUNTS. Cells of ONE tracer material standing ABOVE the row that
/// material's free surface started on, binned by horizontal distance from the
/// burst, with the greatest height reached in each bin. `n*` is how many cells,
/// `h*` is how far the furthest one got.
///
/// WHY A COUNT OF CELLS ABOVE A LINE IS PROOF AND NOT MERELY EVIDENCE. The
/// tracer is a FALLER, and a faller's ladder -- straight down, the two
/// down-diagonals, the laterals, the lateral hops -- HAS NO RUNG THAT DECREASES
/// ITS y. The only two ways it can end up higher are as the passive half of a
/// swap: a DENSER faller sinking through it, or a RISER ascending into it, and a
/// riser ascending into a faller carries the faller DOWN. So in a scene with
/// nothing denser than the tracer above it -- which is what `burst` is built to
/// be -- the ONLY thing in the engine that can raise a tracer cell is the
/// medium's against-gravity rung. The number is therefore identically zero with
/// GR_MEDIUM=0, for structural reasons rather than statistical ones, and
/// scenes-regress.sh asserts exactly that as the positive control.
///
/// AND WHY IT IS THE RIGHT ANSWER TO "COUNT WINS, NOT PROPOSALS". MEDIUM's
/// `lifts` counts rungs PROPOSED by the propose pass; a proposal can lose its
/// winner scan. This counts CELLS THAT ARE ACTUALLY SOMEWHERE THEY COULD NOT
/// HAVE REACHED, read off the committed world, so nothing about it is an upper
/// bound.
///
/// `falloff` is the item's own sentence turned into a bit: the nearest ring
/// threw matter furthest, and every ring further out threw it no further.
struct ThrowResult {
    let step: UInt64
    let material: Int
    let surfaceY: Int
    let above: Int          // tracer cells above the starting surface
    let top: Int            // topmost such row, or surfaceY if none
    let rise: Int           // surfaceY - top
    let n: [Int]            // per ring: how many
    let h: [Int]            // per ring: how high
    let falloff: Bool

    static let ringNames = ["0_2", "3_5", "6_10", "far"]

    func line() -> String {
        var s = "THROW step=\(step) mat=\(Cell.name(material)) "
              + "y0=\(surfaceY) above=\(above) top=\(top) rise=\(rise)"
        for (i, name) in ThrowResult.ringNames.enumerated() {
            s += " n\(name)=\(n[i]) h\(name)=\(h[i])"
        }
        return s + " falloff=\(falloff ? 1 : 0)"
    }
}

// ===========================================================================
//  QUIESCENCE  --  "has the field stopped, and if not, is it CYCLING?"
// ===========================================================================

/// A permanent period-2 surface shimmer was a real defect in both spike kernels
/// (FINDINGS §5.3: margolus locks to period 2, propose/commit to period 4) and
/// it looked settled in every screenshot. It has to be MEASURABLE, not
/// eyeballed.
///
/// Feed it one hash per step. It reports two different things and they are not
/// the same claim:
///
///   run     how many consecutive steps the hash has been IDENTICAL.
///           `run >= threshold` is a true fixed point: the field has stopped.
///   period  the smallest p in 1...maxPeriod for which the last `cycles * p`
///           hashes repeat with period p. period 1 is the fixed point;
///           period > 1 is a SHIMMER -- the thing that reads as a crawling
///           texture on a water surface and that no still image will show you.
///
/// Hash collisions could in principle fake a cycle. At 64 bits over a few
/// hundred samples that probability is negligible, and the failure direction is
/// "reports quiesced when it is not", so the ASCII dump is the tie-breaker.
struct QuiesceDetector {
    /// Consecutive identical hashes required before `quiesced` is true.
    let threshold: Int
    /// Longest cycle length searched.
    let maxPeriod: Int
    /// How many full cycles must be observed before a period is believed.
    let cycles: Int

    private var history: [UInt64] = []
    private var capacity: Int

    private(set) var run: Int = 0
    private(set) var stepsSeen: Int = 0
    /// The step index at which the run of identical hashes began, if quiesced.
    private(set) var quiescedAtStep: UInt64? = nil
    private var lastStep: UInt64 = 0
    private var runStartStep: UInt64 = 0

    init(threshold: Int = 8, maxPeriod: Int = 16, cycles: Int = 3) {
        self.threshold = max(2, threshold)
        self.maxPeriod = max(1, maxPeriod)
        self.cycles = max(2, cycles)
        self.capacity = self.maxPeriod * self.cycles + 1
    }

    mutating func push(_ hash: UInt64, step: UInt64) {
        lastStep = step
        stepsSeen += 1
        if let last = history.last, last == hash {
            run += 1
        } else {
            run = 1
            runStartStep = step
        }
        history.append(hash)
        if history.count > capacity { history.removeFirst(history.count - capacity) }
        if quiescedAtStep == nil && run >= threshold {
            quiescedAtStep = step
        }
    }

    var quiesced: Bool { run >= threshold }

    /// Smallest believable period, or nil if the tail is not periodic at any
    /// length up to `maxPeriod`.
    var period: Int? {
        for p in 1...maxPeriod {
            let need = p * cycles
            guard history.count >= need else { break }
            let tail = history.suffix(need)
            let arr = Array(tail)
            var ok = true
            for i in p..<need where arr[i] != arr[i - p] { ok = false; break }
            if ok { return p }
        }
        return nil
    }

    /// A shimmer is a stable cycle that is NOT a fixed point.
    var shimmer: Bool {
        if let p = period { return p > 1 }
        return false
    }

    func line(label: String) -> String {
        let p = period.map(String.init) ?? "none"
        // `run` counts SAMPLES, not steps -- at --verify-every 200 a run of 5
        // spans 800 steps. `run_steps` is the span, and it is the number to
        // quote.
        return "QUIESCE field=\(label) step=\(lastStep) samples=\(stepsSeen) "
             + "run=\(run) run_steps=\(lastStep &- runStartStep) "
             + "threshold=\(threshold) quiesced=\(quiesced ? 1 : 0) "
             + "period=\(p) shimmer=\(shimmer ? 1 : 0) "
             + "quiesced_at=\(quiescedAtStep.map(String.init) ?? "-")"
    }
}

// ===========================================================================
//  RESULT TYPES
// ===========================================================================

struct ReposeResult {
    var material: Int
    var cells: Int
    var peakHeight: Int
    var peakX: Int
    var baseX0: Int
    var baseX1: Int
    var leftDegrees: Double
    var rightDegrees: Double
    var leftSamples: Int
    var rightSamples: Int

    var meanDegrees: Double {
        let l = leftSamples >= 2 ? leftDegrees : Double.nan
        let r = rightSamples >= 2 ? rightDegrees : Double.nan
        if l.isNaN && r.isNaN { return .nan }
        if l.isNaN { return r }
        if r.isNaN { return l }
        return 0.5 * (l + r)
    }

    func line() -> String {
        func f(_ v: Double) -> String { v.isNaN ? "nan" : String(format: "%.2f", v) }
        return "REPOSE material=\(Cell.name(material)) cells=\(cells) "
             + "peak_h=\(peakHeight) peak_x=\(peakX) base=[\(baseX0),\(baseX1)) "
             + "base_w=\(max(0, baseX1 - baseX0)) "
             + "left_deg=\(f(leftDegrees)) right_deg=\(f(rightDegrees)) "
             + "mean_deg=\(f(meanDegrees)) "
             + "left_n=\(leftSamples) right_n=\(rightSamples)"
    }
}

struct LevelResult {
    var material: Int
    var cells: Int
    var columns: Int
    var wetColumns: Int
    var minTop: Int
    var maxTop: Int
    var meanTop: Double
    /// Max minus min surface height across wet columns, in cells. 0 = dead
    /// level. This is the number PRD criterion 5 is asking for.
    var spread: Int { maxTop - minTop }

    func line() -> String {
        "LEVEL material=\(Cell.name(material)) cells=\(cells) "
        + "cols=\(columns) wet_cols=\(wetColumns) "
        + "top_min=\(minTop) top_max=\(maxTop) "
        + String(format: "top_mean=%.2f ", meanTop)
        + "spread=\(spread) level=\((wetColumns == columns && spread <= 1) ? 1 : 0)"
    }
}

/// The SHAPE of a collapsing body, mid-transient -- PRD_PARITY item 2.
///
/// `LevelResult` looks at the fixed point, and a body that stands as a
/// rectangle for 400 steps and then levels satisfies every fixed-point
/// assertion in the repository. This is the assertion ON THE PATH: sampled at
/// one early step, is the face a WEDGE (fill width growing with depth) or a
/// WALL (the same width on every row)?
///
/// Per row of the basin, `width` is the number of cells of the profiled
/// material between the basin walls. It is used instead of the rightmost
/// column because a collapsing face throws single-cell droplets ahead of
/// itself, and the rightmost column of a row is then a droplet, not the face;
/// the count is unmoved by a droplet. The rightmost column is still reported,
/// per band, for a human reading the line -- it is not scored.
///
/// The wet span (topmost row holding the material down to the floor) is cut
/// into `bands` equal slices and each slice is summarised by its MEDIAN, so the
/// two-row film that drains along the floor under a wall cannot make the
/// bottom band read as a step up. Scores, top band to bottom band:
///
///   mono     band pairs where the lower band is at least as wide, within
///            `tol`, as the one above it. `mono == bands-1` is "monotonically
///            non-decreasing with depth" -- and a WALL satisfies it too, since a
///            constant profile is non-decreasing. Necessary, not sufficient.
///   rising   band pairs where the lower band is wider by at least `tol`. A
///            wedge rises on nearly every pair; a wall on none. This is the
///            number that separates the two.
///   wedge    bottom-band width minus top-band width, in cells.
struct SlopeResult {
    var material: Int
    var step: UInt64
    var bands: Int
    var tol: Int
    /// Topmost interior row holding the material within the basin, or -1.
    var wetTop: Int
    var floorY: Int
    /// Median fill width per band, top to bottom.
    var widths: [Int]
    /// Median rightmost basin-relative column per band, top to bottom (-1 =
    /// no material in the median row).
    var rights: [Int]

    var pairs: Int { max(0, bands - 1) }
    var mono: Int {
        guard widths.count >= 2 else { return 0 }
        var n = 0
        for k in 0..<(widths.count - 1) where widths[k + 1] >= widths[k] - tol { n += 1 }
        return n
    }
    var rising: Int {
        guard widths.count >= 2 else { return 0 }
        var n = 0
        for k in 0..<(widths.count - 1) where widths[k + 1] >= widths[k] + tol { n += 1 }
        return n
    }
    var wedge: Int { widths.isEmpty ? 0 : (widths[widths.count - 1] - widths[0]) }

    func line() -> String {
        "SLOPE material=\(Cell.name(material)) step=\(step) bands=\(bands) tol=\(tol) "
        + "wet_top=\(wetTop) wet_rows=\(wetTop < 0 ? 0 : floorY - wetTop) "
        + "width=[" + widths.map(String.init).joined(separator: ",") + "] "
        + "right=[" + rights.map(String.init).joined(separator: ",") + "] "
        + "mono=\(mono) rising=\(rising) pairs=\(pairs) wedge=\(wedge) "
        + "nondecreasing=\(pairs > 0 && mono == pairs ? 1 : 0)"
    }
}

/// IS THE BURNING REGION A FRONT, OR A SPRAY? (PRD_PARITY item 4.)
///
/// The item's own acceptance number is "the fraction of fire cells having at
/// least one fire cell in their 8-neighbourhood". That number is REPORTED here
/// but it is a WEAK discriminator and this comment says so rather than letting
/// the next agent rediscover it: on the pre-item build it already read 0.63,
/// not the "near-zero" the item predicted, and it is nearly FLAT across that
/// build's whole burn -- 0.58 at step 150, 0.62 at 220, 0.63 at 240, 0.65 at
/// 320 -- because a spray of isolated cells dense enough to fill a chamber has
/// plenty of accidental neighbours.
///
/// `largest` IS THE NUMBER THAT SEPARATES THE TWO, and it is why this struct
/// walks connected components rather than stopping at the adjacency count. A
/// probabilistic bloom of single cells has a largest connected piece of about
/// ten cells no matter how many cells are burning; a front that advances as a
/// band has one piece the length of the boundary it is lying along.
///
/// Components are 8-connected, matching the neighbourhood the adjacency
/// fraction uses and the neighbourhood the kernel's contact probe reads.
struct FrontResult {
    var material: Int
    var step: UInt64
    var cells: Int
    /// Cells with at least one same-material cell in their 8-neighbourhood.
    var adjacent: Int
    var components: Int
    var largest: Int
    var singletons: Int

    var adjFrac: Double { cells == 0 ? 0 : Double(adjacent) / Double(cells) }

    func line() -> String {
        "FRONT material=\(Cell.name(material)) peak_at=\(step) cells=\(cells) "
        + "adjacent=\(adjacent) adj_frac=\(String(format: "%.4f", adjFrac)) "
        + "components=\(components) largest=\(largest) singletons=\(singletons)"
    }
}

/// IS THE GAS A PLUME, OR DID IT PAINT THE CHAMBER? (PRD_PARITY item 5.)
///
/// Four numbers over one material's cells at a named step. Two of them are the
/// item's own stated acceptance and two are the ones that actually discriminate,
/// and the difference is recorded here rather than left for the next agent:
///
///   fill        cells / (bounding-box area). THE ITEM'S STATED NUMBER, with a
///               ceiling of 0.65. IT IS THE RIGHT NUMBER ON THE RIGHT SCENE AND
///               THE WRONG ONE ON THE OTHER, and which is which is the single
///               most important thing on this struct.
///               ON `oilfire` IT GATES: the item's "near-1.0 solid block" is a
///               literal description there (0.9921 with the pool filled to the
///               lid) and the scene's headroom repair took it to 0.2478. The
///               band `oilfire plume fill @220 (item)` is that, and
///               scenes-regress.sh runs `GR_OILFIRE_FULL=1` every time to watch
///               it fail on the old geometry.
///               ON `garden` IT CANNOT FAIL AND NEVER COULD: the pre-item build
///               reads 0.18, because the smoke's bounding box is the whole
///               chamber (a handful of cells drift down among the water) while
///               the dense mass is a triangle occupying a fifth of it. Banded
///               there as a non-regression only, and explicitly NOT the
///               discriminator on that scene.
///   spanFill    cells / (sum over occupied rows of leftmost..rightmost). The
///               row-adaptive hull instead of the rectangle, which is what makes
///               it survive a few outlying cells that would blow a bounding box
///               up. A slab of gas fills its own hull; a plume with ragged edges
///               and gaps between tendrils does not. THIS IS ONE OF THE TWO THAT
///               FAIL ON THE PRE-ITEM BUILD (0.58 / 0.61 at seeds 1 / 7).
///   widestRow   the most cells of the material in any single row. A COUNT, NOT
///               A WIDTH, and the two coincide only when the row is solid: the
///               pre-item garden build reads 175 in a chamber 175 cells wide --
///               one row, wall to wall, with no gap in it, and in fact THREE
///               such rows stacked (y=53,54,55, counted at 1:1). The shipped
///               build reads 126, which still SPANS 156 of the 175 columns at
///               about 81% density.
///               THE SECOND DISCRIMINATOR, and the most legible one, but do not
///               read the number as a width.
///   tall        1 when the bounding box is strictly taller than it is wide. A
///               column has it; a layer levelled under a ceiling does not. Also
///               the item's, also already 1 before the item: necessary, not
///               sufficient.
///   topRow      cells in the TOPMOST occupied row -- the head of the plume.
///   medRow      the median occupied row -- the body of the plume.
///               THESE TWO EXIST FOR ONE CLAUSE OF THE ITEM'S VISUAL TEXT: that
///               the smoke should "thin out near the ceiling". WHETHER THAT IS
///               TRUE DEPENDS ENTIRELY ON WHETHER THE HEAD HAS REACHED THE ROOF
///               YET, and both readings are worth having:
///                 garden @100, front still in free air:  top 2, med 36
///                 garden @200, sixty steps under a lid:  top 116, med 31
///                 oilfire @220, likewise under a lid:    top 93, med 44
///               A CONSERVED CELLULAR GAS CANNOT THIN BY DILUTION -- one cell
///               is one cell, and its only outs are to spread or to decay -- so
///               a riser under a sealed lid MUST pile up there. The clause is a
///               statement about a plume in free air, it is measured as one at
///               step 100, and the ceiling reading is reported rather than
///               engineered away. What DID have to move at the ceiling was the
///               wall-to-wall sheet, and `widestRow` is the number for that.
///
/// WHY NOT A COMPONENT WALK. FrontResult already walks components and `largest`
/// is the right discriminator THERE because fire is sparse and the question is
/// whether it coheres. Smoke is the opposite case: it is dense and essentially
/// always one component, so `largest` is blind to it. The question for a gas is
/// whether the cells it has are spread over a region LARGER than they fill,
/// which is a density question and not a connectivity one.
///
/// KNOWN WEAKNESS, stated rather than left to be rediscovered: neither fill nor
/// spanFill is scale-free, and both fall as the gas thins out with age, so a
/// reading is only meaningful at a NAMED STEP against another reading at the
/// same step. `cells` is on the line so that can be checked, and the regression
/// bands are two-sided -- a hull fill that collapses (a homogeneous haze, which
/// is what an over-large wander gives) is as wrong as one that saturates.
struct PlumeResult {
    var material: Int
    var step: UInt64
    var cells: Int
    /// Interior bounding box of the material, or nil when there are none.
    var x0: Int
    var y0: Int
    var w: Int
    var h: Int
    /// Number of interior ROWS that hold at least one cell of the material.
    var rows: Int
    /// Widest single row, in cells of the material (not span).
    var widestRow: Int
    /// Cells in the TOPMOST occupied row -- the head of the plume.
    var topRow: Int
    /// Median cells-per-occupied-row -- the body of the plume.
    var medRow: Int
    /// Sum over occupied rows of (rightmost - leftmost + 1): the area of the
    /// ROW-ADAPTIVE hull rather than the rectangle.
    var spanArea: Int
    /// Void cells with smoke on BOTH sides in their own row, summed: the holes
    /// the gas left behind inside its own outline.
    var holes: Int

    var area: Int { w * h }
    var fill: Double { area == 0 ? 0 : Double(cells) / Double(area) }
    var spanFill: Double { spanArea == 0 ? 0 : Double(cells) / Double(spanArea) }
    var tall: Int { h > w ? 1 : 0 }

    func line() -> String {
        "PLUME material=\(Cell.name(material)) step=\(step) cells=\(cells) "
        + "bbox=\(x0),\(y0),\(w),\(h) area=\(area) "
        + "fill=\(String(format: "%.4f", fill)) "
        + "span_area=\(spanArea) span_fill=\(String(format: "%.4f", spanFill)) "
        + "holes=\(holes) tall=\(tall) "
        + "rows=\(rows) widest_row=\(widestRow) "
        + "top_row=\(topRow) med_row=\(medRow)"
    }
}

struct LeakResult {
    /// Per-material count of cells OUTSIDE the sealed region, excluding EMPTY
    /// and STONE (the wall itself lives outside `|dx|+|dy| < r`).
    var outside: [UInt64]
    var inside: [UInt64]
    var total: UInt64 { outside.reduce(0, &+) }

    func line(step: UInt64) -> String {
        var parts = ["LEAK", "step=\(step)", "escaped=\(total)"]
        for id in 0..<Int(GR_MAT_COUNT) where outside[id] != 0 {
            parts.append("out_\(Cell.name(id))=\(outside[id])")
        }
        var held: UInt64 = 0
        for id in 0..<Int(GR_MAT_COUNT) where id != Int(GR_EMPTY) && id != Int(GR_STONE) {
            held &+= inside[id]
        }
        parts.append("held=\(held)")
        parts.append("sealed=\(total == 0 ? 1 : 0)")
        return parts.joined(separator: " ")
    }
}

struct OrderResult {
    /// Mean interior y per material. NaN where the material is absent.
    /// Interior y grows DOWNWARD, so a smaller mean y means "floats higher".
    var meanY: [Double]
    var counts: [UInt64]
    /// The expected top-to-bottom order that was checked.
    var expected: [Int]

    var ordered: Bool {
        var prev = -Double.infinity
        for m in expected {
            let v = meanY[m]
            if v.isNaN { return false }
            if !(v > prev) { return false }
            prev = v
        }
        return true
    }

    func line() -> String {
        var parts = ["ORDER"]
        for id in 0..<Int(GR_MAT_COUNT) where counts[id] != 0 {
            let v = meanY[id]
            parts.append("\(Cell.name(id))_meany="
                         + (v.isNaN ? "nan" : String(format: "%.2f", v)))
        }
        if !expected.isEmpty {
            parts.append("expect=" + expected.map { Cell.name($0) }.joined(separator: ">"))
            parts.append("ordered=\(ordered ? 1 : 0)")
        }
        return parts.joined(separator: " ")
    }
}

/// First / last / min / max per material across a run. For the reaction scenes,
/// where the counts moving IS the result: `fire` going up then to zero is
/// exactly PRD criterion 8.
struct CountTrajectory {
    private(set) var first: [UInt64] = Array(repeating: 0, count: Int(GR_MAT_MAX))
    private(set) var last: [UInt64] = Array(repeating: 0, count: Int(GR_MAT_MAX))
    private(set) var lo: [UInt64] = Array(repeating: .max, count: Int(GR_MAT_MAX))
    private(set) var hi: [UInt64] = Array(repeating: 0, count: Int(GR_MAT_MAX))
    /// The step at which each material hit its maximum.
    private(set) var hiStep: [UInt64] = Array(repeating: 0, count: Int(GR_MAT_MAX))
    private var seeded = false

    mutating func push(_ counts: [UInt64], step: UInt64) {
        if !seeded { first = counts; seeded = true }
        last = counts
        for i in 0..<Int(GR_MAT_MAX) {
            if counts[i] < lo[i] { lo[i] = counts[i] }
            if counts[i] > hi[i] { hi[i] = counts[i]; hiStep[i] = step }
        }
    }

    func lines() -> [String] {
        var out: [String] = []
        for id in 0..<Int(GR_MAT_COUNT) {
            guard hi[id] != 0 else { continue }
            let d = Int64(bitPattern: last[id]) - Int64(bitPattern: first[id])
            out.append("TRAJ material=\(Cell.name(id)) first=\(first[id]) last=\(last[id]) "
                     + "delta=\(d) min=\(lo[id] == .max ? 0 : lo[id]) max=\(hi[id]) "
                     + "max_at=\(hiStep[id]) "
                     + "burnout=\((hi[id] > 0 && last[id] == 0) ? 1 : 0)")
        }
        return out
    }
}

// ===========================================================================
//  THE MEASUREMENTS
// ===========================================================================

enum Measure {

    /// Mirror of GR_F_DEAD in Kernels/Field.metal. Only the "is this cell being
    /// driven at all" count uses it, so a drift between the two would blunt a
    /// number rather than corrupt one -- but keep them equal anyway.
    static let deadband = 24

    // -- the medium ---------------------------------------------------------

    /// PRESSURE: is the field driven, and does it fall off with distance?
    /// See PressureResult for what the two halves are for.
    static func pressure(_ f: FieldView, step: UInt64) -> PressureResult {
        var peak = 0, px = 0, py = 0, driven = 0
        for cy in 0..<f.n {
            for cx in 0..<f.n {
                let a = abs(f.p(cx, cy))
                if a >= deadband { driven += 1 }
                if a > peak { peak = a; px = cx; py = cy }
            }
        }
        // Mean |p| in three Chebyshev-distance bands around the peak. Rings,
        // not disks, so "falls off" is a statement about distance rather than
        // about the peak leaking into every average.
        func ring(_ lo: Int, _ hi: Int) -> Int {
            var sum = 0, cnt = 0
            for cy in (py - hi)...(py + hi) {
                for cx in (px - hi)...(px + hi) {
                    let d = max(abs(cx - px), abs(cy - py))
                    guard d >= lo, d <= hi else { continue }
                    guard cx >= 0, cy >= 0, cx < f.n, cy < f.n else { continue }
                    sum += abs(f.p(cx, cy)); cnt += 1
                }
            }
            return cnt == 0 ? 0 : sum / cnt
        }
        let a = ring(0, 2), b = ring(3, 5), c = ring(6, 10)
        return PressureResult(step: step, peak: peak,
                              peakX: px * f.ratio + f.ratio / 2,
                              peakY: py * f.ratio + f.ratio / 2,
                              driven: driven, r0_2: a, r3_5: b, r6_10: c,
                              falloff: peak > 0 && a > b && b > c)
    }

    /// THE THROW. One pass over the rows ABOVE the tracer's starting surface --
    /// which is the only region that can contain an answer, so an inert scene
    /// pays for a scan of the empty air and nothing else.
    ///
    /// RINGS ARE IN FIELD CELLS (four world cells each) and horizontal, because
    /// the burst is a slab under the bed and "distance from it" along the bed is
    /// distance in x. The bands match PRESSURE's 0-2 / 3-5 / 6-10 exactly, so
    /// the field's falloff and the matter's falloff are read on one scale.
    static func throwing(_ v: GridView, material: Int, surfaceY: Int,
                         centerX: Int, step: UInt64) -> ThrowResult {
        let bounds = [2, 5, 10]                 // field cells, inclusive upper
        var n = [0, 0, 0, 0]
        var h = [0, 0, 0, 0]
        var above = 0
        var top = surfaceY
        guard surfaceY > 0 else {
            return ThrowResult(step: step, material: material, surfaceY: surfaceY,
                               above: 0, top: surfaceY, rise: 0, n: n, h: h,
                               falloff: false)
        }
        for y in 0..<min(surfaceY, v.n) {
            for x in 0..<v.n where v.mat(x, y) == material {
                above += 1
                if y < top { top = y }
                let d = abs(x - centerX) / 4
                var k = 3
                for (i, b) in bounds.enumerated() where d <= b { k = i; break }
                n[k] += 1
                h[k] = max(h[k], surfaceY - y)
            }
        }
        // Monotone non-increasing, and the near ring has to have thrown
        // something -- "no throw anywhere" is not a falloff.
        let fall = h[0] > 0 && h[0] >= h[1] && h[1] >= h[2] && h[2] >= h[3]
        return ThrowResult(step: step, material: material, surfaceY: surfaceY,
                           above: above, top: top, rise: surfaceY - top,
                           n: n, h: h, falloff: fall)
    }

    // -- surface ------------------------------------------------------------

    /// Topmost interior y of `material` in each interior column, or -1 if the
    /// column holds none of it. Interior y grows downward, so this is the
    /// SURFACE of the heap or the pool.
    static func surfaceTop(_ v: GridView, material: Int,
                           x0: Int = 0, x1: Int = -1,
                           yMin: Int = 0, yMax: Int = -1) -> [Int] {
        let cx1 = x1 < 0 ? v.n : min(v.n, x1)
        let cx0 = max(0, x0)
        let ylo = max(0, yMin)
        let ylim = yMax < 0 ? v.n : min(v.n, yMax)
        guard cx0 < cx1, ylo < ylim else { return [] }
        var out = [Int](repeating: -1, count: cx1 - cx0)
        for x in cx0..<cx1 {
            var found = -1
            for y in ylo..<ylim where v.mat(x, y) == material { found = y; break }
            out[x - cx0] = found
        }
        return out
    }

    // -- repose -------------------------------------------------------------

    /// Angle of repose, in degrees, of a settled heap standing on `floorY`.
    ///
    /// METHOD, stated so the number can be argued with:
    ///   1. height(x) = floorY - topmostY(material, x), 0 where the column is
    ///      bare. Columns are interior columns; the floor is flat by
    ///      construction in the `pile` scene.
    ///   2. the peak is the highest column; ties break to the leftmost.
    ///   3. each flank is fitted by least squares over the band where the
    ///      height is between 15% and 85% of the peak. The band excludes the
    ///      rounded apex and the feathered toe, which are the two places a
    ///      cellular heap is not a straight line.
    ///   4. degrees = atan(|dh/dx|).
    ///
    /// A perfectly machined 45-degree pyramid returns 45.00 on both flanks;
    /// that is the calibration case, and it is what both spike kernels produced
    /// (FINDINGS §5.8).
    static func repose(_ v: GridView, material: Int, floorY: Int,
                       yMin: Int = 0) -> ReposeResult {
        let tops = surfaceTop(v, material: material, yMin: yMin, yMax: floorY)
        var height = [Int](repeating: 0, count: v.n)
        var cells = 0
        for x in 0..<v.n {
            let t = tops[x]
            height[x] = t < 0 ? 0 : (floorY - t)
        }
        // Count actual cells separately -- height() is a surface, not a volume,
        // and an overhang would make them differ.
        for y in max(0, yMin)..<floorY {
            for x in 0..<v.n where v.mat(x, y) == material { cells += 1 }
        }

        var peakX = 0, peakH = 0
        for x in 0..<v.n where height[x] > peakH { peakH = height[x]; peakX = x }

        var base0 = 0, base1 = 0
        if peakH > 0 {
            base0 = v.n; base1 = 0
            for x in 0..<v.n where height[x] > 0 {
                base0 = min(base0, x); base1 = max(base1, x + 1)
            }
        }

        var r = ReposeResult(material: material, cells: cells,
                             peakHeight: peakH, peakX: peakX,
                             baseX0: base0, baseX1: base1,
                             leftDegrees: .nan, rightDegrees: .nan,
                             leftSamples: 0, rightSamples: 0)
        guard peakH >= 4 else { return r }

        let loBand = Double(peakH) * 0.15
        let hiBand = Double(peakH) * 0.85

        func fit(_ xs: [Double], _ ys: [Double]) -> Double? {
            let n = Double(xs.count)
            guard xs.count >= 2 else { return nil }
            let sx = xs.reduce(0, +), sy = ys.reduce(0, +)
            var sxx = 0.0, sxy = 0.0
            for i in 0..<xs.count { sxx += xs[i] * xs[i]; sxy += xs[i] * ys[i] }
            let den = n * sxx - sx * sx
            guard abs(den) > 1e-9 else { return nil }
            return (n * sxy - sx * sy) / den
        }

        var lx: [Double] = [], ly: [Double] = []
        for x in base0...peakX where x < v.n {
            let h = Double(height[x])
            if h >= loBand && h <= hiBand { lx.append(Double(x)); ly.append(h) }
        }
        var rx: [Double] = [], ry: [Double] = []
        if peakX < base1 {
            for x in peakX..<base1 {
                let h = Double(height[x])
                if h >= loBand && h <= hiBand { rx.append(Double(x)); ry.append(h) }
            }
        }

        r.leftSamples = lx.count
        r.rightSamples = rx.count
        if let s = fit(lx, ly) { r.leftDegrees = atan(abs(s)) * 180.0 / .pi }
        if let s = fit(rx, ry) { r.rightDegrees = atan(abs(s)) * 180.0 / .pi }
        return r
    }

    // -- levelling ----------------------------------------------------------

    static func level(_ v: GridView, material: Int,
                      x0: Int, x1: Int, floorY: Int) -> LevelResult {
        let tops = surfaceTop(v, material: material, x0: x0, x1: x1, yMin: 0, yMax: floorY)
        var cells = 0
        for y in 0..<floorY {
            for x in max(0, x0)..<min(v.n, x1) where v.mat(x, y) == material { cells += 1 }
        }
        var lo = Int.max, hi = Int.min, sum = 0, wet = 0
        for t in tops where t >= 0 {
            let h = floorY - t
            lo = min(lo, h); hi = max(hi, h); sum += h; wet += 1
        }
        if wet == 0 { lo = 0; hi = 0 }
        return LevelResult(material: material, cells: cells,
                           columns: tops.count, wetColumns: wet,
                           minTop: lo, maxTop: hi,
                           meanTop: wet > 0 ? Double(sum) / Double(wet) : .nan)
    }

    // -- slope: the shape of the collapse ------------------------------------

    /// See `SlopeResult`. `x0..<x1` are the basin's interior columns, rows
    /// `yMin..<floorY` are the basin's playable rows.
    static func slope(_ v: GridView, material: Int,
                      x0: Int, x1: Int, yMin: Int, floorY: Int,
                      bands: Int = 8, tol: Int = 1, step: UInt64) -> SlopeResult {
        let cx0 = max(0, x0), cx1 = min(v.n, x1)
        let ylo = max(0, yMin), yhi = min(v.n, floorY)
        var r = SlopeResult(material: material, step: step, bands: bands, tol: tol,
                            wetTop: -1, floorY: yhi, widths: [], rights: [])
        guard cx0 < cx1, ylo < yhi, bands >= 2 else { return r }

        // Per-row fill width and rightmost column, basin-relative.
        var width = [Int](repeating: 0, count: yhi - ylo)
        var right = [Int](repeating: -1, count: yhi - ylo)
        for y in ylo..<yhi {
            var w = 0, rx = -1
            for x in cx0..<cx1 where v.mat(x, y) == material { w += 1; rx = x - cx0 }
            width[y - ylo] = w
            right[y - ylo] = rx
        }
        guard let firstWet = width.firstIndex(where: { $0 > 0 }) else { return r }
        r.wetTop = ylo + firstWet
        let wet = Array(firstWet..<width.count)
        guard wet.count >= bands else { return r }

        func median(_ a: [Int]) -> Int {
            let s = a.sorted()
            return s[s.count / 2]
        }
        for b in 0..<bands {
            let lo = wet.count * b / bands
            let hi = wet.count * (b + 1) / bands
            guard lo < hi else { r.widths.append(0); r.rights.append(-1); continue }
            let rows = wet[lo..<hi]
            r.widths.append(median(rows.map { width[$0] }))
            r.rights.append(median(rows.map { right[$0] }))
        }
        return r
    }

    // -- leak ---------------------------------------------------------------

    /// Split every interior cell by whether it is inside the Manhattan seal.
    /// STONE is excluded from the leak count -- the wall itself sits exactly on
    /// `|dx|+|dy| == r`, which is outside the strict interior by definition.
    static func leak(_ v: GridView, cx: Int, cy: Int, r: Int) -> LeakResult {
        var outside = [UInt64](repeating: 0, count: Int(GR_MAT_MAX))
        var inside = [UInt64](repeating: 0, count: Int(GR_MAT_MAX))
        for y in 0..<v.n {
            let dy = abs(y - cy)
            if dy >= r {
                for x in 0..<v.n {
                    let m = v.mat(x, y)
                    if m != Int(GR_EMPTY) && m != Int(GR_STONE) { outside[m] &+= 1 }
                }
                continue
            }
            let span = r - dy          // inside iff |x-cx| < span
            for x in 0..<v.n {
                let m = v.mat(x, y)
                if abs(x - cx) < span {
                    inside[m] &+= 1
                } else if m != Int(GR_EMPTY) && m != Int(GR_STONE) {
                    outside[m] &+= 1
                }
            }
        }
        return LeakResult(outside: outside, inside: inside)
    }

    // -- vertical ordering --------------------------------------------------

    static func order(_ v: GridView, expected: [Int]) -> OrderResult {
        var sum = [Double](repeating: 0, count: Int(GR_MAT_MAX))
        var cnt = [UInt64](repeating: 0, count: Int(GR_MAT_MAX))
        for y in 0..<v.n {
            let fy = Double(y)
            for x in 0..<v.n {
                let m = v.mat(x, y)
                sum[m] += fy
                cnt[m] &+= 1
            }
        }
        var mean = [Double](repeating: .nan, count: Int(GR_MAT_MAX))
        for i in 0..<Int(GR_MAT_MAX) where cnt[i] > 0 {
            mean[i] = sum[i] / Double(cnt[i])
        }
        return OrderResult(meanY: mean, counts: cnt, expected: expected)
    }

    // -- ASCII --------------------------------------------------------------

    /// Material -> glyph. Chosen so a dump is readable at a glance: solids are
    /// heavy, liquids are wavy, gases are light.
    static let glyphs: [Character] = [
        ".",  // 0 empty
        "#",  // 1 stone
        "o",  // 2 sand
        "~",  // 3 water
        "x",  // 4 oil
        "$",  // 5 lava
        "*",  // 6 fire
        ",",  // 7 smoke
        "\"", // 8 steam
        "+",  // 9 plant
        "a",  // 10 ash -- fire's solid residue. A letter rather than another
              //    punctuation mark on purpose: ash and smoke are the two ends
              //    of the same event and "a" next to "," cannot be misread the
              //    way ";" next to "," could.
    ]
    static func glyph(_ m: Int) -> Character { m < glyphs.count ? glyphs[m] : "?" }

    /// ASCII dump of an interior region, downsampled to at most `maxCols` x
    /// `maxRows` character cells.
    ///
    /// Downsampling takes the MODE of the non-empty materials in each block,
    /// not the top-left sample, so a one-cell-wide leak through a wall still
    /// shows up in a 1:16 reduction instead of being sampled away. That matters:
    /// the Margolus wall leak was a thin stream.
    static func ascii(_ v: GridView, x0: Int, y0: Int, w: Int, h: Int,
                      maxCols: Int = 120, maxRows: Int = 60) -> String {
        let ax0 = max(0, x0), ay0 = max(0, y0)
        let ax1 = min(v.n, x0 + w), ay1 = min(v.n, y0 + h)
        guard ax0 < ax1, ay0 < ay1 else { return "" }
        let rw = ax1 - ax0, rh = ay1 - ay0
        let kx = max(1, (rw + maxCols - 1) / maxCols)
        let ky = max(1, (rh + maxRows - 1) / maxRows)
        let cols = (rw + kx - 1) / kx
        let rows = (rh + ky - 1) / ky

        var out = "ASCII region=[\(ax0),\(ay0) \(rw)x\(rh)] "
                + "chars=\(cols)x\(rows) scale=1:\(kx)x\(ky) "
                + "legend=" + (0..<Int(GR_MAT_COUNT))
                    .map { "\(glyph($0))\(Cell.name($0))" }.joined(separator: ",") + "\n"

        var tally = [Int](repeating: 0, count: Int(GR_MAT_MAX))
        for r in 0..<rows {
            var lineOut = String()
            lineOut.reserveCapacity(cols)
            for c in 0..<cols {
                for i in 0..<tally.count { tally[i] = 0 }
                let bx0 = ax0 + c * kx, bx1 = min(ax1, bx0 + kx)
                let by0 = ay0 + r * ky, by1 = min(ay1, by0 + ky)
                for y in by0..<by1 {
                    for x in bx0..<bx1 { tally[v.mat(x, y)] += 1 }
                }
                // Mode over the NON-EMPTY materials; empty only if the block is
                // entirely empty.
                var best = Int(GR_EMPTY), bestN = 0
                for m in 1..<Int(GR_MAT_MAX) where tally[m] > bestN {
                    bestN = tally[m]; best = m
                }
                lineOut.append(glyph(best))
            }
            out += lineOut + "\n"
        }
        return out
    }

    // -- PNG ----------------------------------------------------------------

    /// Base colours. PRESENTATION ONLY and DUMP ONLY.
    ///
    /// THIS IS NOT THE SOURCE OF TRUTH AND MUST NOT BE TREATED AS ONE.
    /// `Palette.install(ctx:)` overwrites it at startup with the real colour
    /// column read off the GPU by the `palette_dump` kernel, so a PNG dump shows
    /// exactly what the window shows. The literals below are a fallback for a
    /// hypothetical GPU-less path only, and every mode that can write a PNG has
    /// a device and therefore replaces them.
    ///
    /// They were previously a hand-copied mirror of Kernels/Materials.h, and
    /// they drifted: nine of the ten rows disagreed with the table after the
    /// tuner's recolour, smoke worst of all (a light grey recorded as a dark
    /// one). Since `GR_PNG=` is the documented pre-flight check on the render
    /// path, that drift made a correct renderer look broken. Hence the live
    /// read. Do not add an eleventh entry here -- add it to Materials.h.
    static var palette: [(UInt8, UInt8, UInt8)] = [
        ( 14,  14,  18),  // empty
        ( 96,  94,  90),  // stone
        (214, 184, 112),  // sand
        ( 48, 108, 208),  // water
        ( 74,  54,  30),  // oil
        (226,  88,  26),  // lava
        (255, 214,  92),  // fire
        (168, 164, 170),  // smoke
        (206, 224, 236),  // steam
        ( 68, 158,  66),  // plant
    ]

    /// The DECAY column: per material, how many steps its budget lasts and what
    /// it turns into. Same status as `palette` above -- PRESENTATION ONLY, NOT
    /// the source of truth, overwritten by `Palette.install(ctx:)` with the real
    /// column read off the GPU.
    ///
    /// The fallback below is deliberately ALL ZEROS rather than a hand-copied
    /// mirror of the three decay rows in Materials.h. A stale lifetime would
    /// make the dump fade cells at the wrong rate -- a false alarm against a
    /// correct renderer, which is precisely the bug `palette` had. Zeros mean
    /// "no material decays", so a GPU-less dump loses the fade entirely and
    /// obviously, instead of showing a plausible wrong one.
    static var decay: [(lifetime: Int, product: Int)] =
        Array(repeating: (lifetime: 0, product: 0), count: Int(GR_MAT_MAX))

    /// WHICH ROWS EMIT LIGHT, read off the GPU by `Palette.install` for exactly
    /// the reason `decay` above is. The fallback is all-false for the same
    /// reason it is all-zero there: a GPU-less dump loses the halo entirely and
    /// obviously, rather than drawing a plausible wrong one.
    static var emissive: [Bool] = Array(repeating: false, count: Int(GR_MAT_MAX))

    /// One 8-connected component walk over the interior for `material`.
    ///
    /// O(cells) with an explicit stack -- no recursion, so a chamber-filling
    /// component cannot blow the stack -- and it is only ever called on a
    /// sampled step of a `--verify` run, never from `--bench`.
    static func front(_ v: GridView, material: Int, step: UInt64) -> FrontResult {
        let n = v.n
        var isMat = [Bool](repeating: false, count: n * n)
        var cells = 0
        for y in 0..<n {
            for x in 0..<n where v.mat(x, y) == material {
                isMat[y * n + x] = true
                cells += 1
            }
        }
        var r = FrontResult(material: material, step: step, cells: cells,
                            adjacent: 0, components: 0, largest: 0, singletons: 0)
        if cells == 0 { return r }

        var seen = [Bool](repeating: false, count: n * n)
        var stack: [Int] = []
        stack.reserveCapacity(64)
        for y0 in 0..<n {
            for x0 in 0..<n {
                let i0 = y0 * n + x0
                guard isMat[i0], !seen[i0] else { continue }
                seen[i0] = true
                stack.removeAll(keepingCapacity: true)
                stack.append(i0)
                var size = 0
                while let i = stack.popLast() {
                    size += 1
                    let x = i % n, y = i / n
                    var touched = false
                    for dy in -1...1 {
                        for dx in -1...1 where !(dx == 0 && dy == 0) {
                            let nx = x + dx, ny = y + dy
                            if nx < 0 || ny < 0 || nx >= n || ny >= n { continue }
                            let j = ny * n + nx
                            guard isMat[j] else { continue }
                            touched = true
                            if !seen[j] { seen[j] = true; stack.append(j) }
                        }
                    }
                    if touched { r.adjacent += 1 }
                }
                r.components += 1
                if size > r.largest { r.largest = size }
                if size == 1 { r.singletons += 1 }
            }
        }
        return r
    }

    /// One linear pass for the bounding box and the per-row occupancy of
    /// `material` (PRD_PARITY item 5). O(cells), and only ever called on a
    /// sampled step of a `--verify` run.
    static func plume(_ v: GridView, material: Int, step: UInt64) -> PlumeResult {
        let n = v.n
        var minX = n, minY = n, maxX = -1, maxY = -1
        var cells = 0, rows = 0, widest = 0, spanArea = 0
        var perRow: [Int] = []
        for y in 0..<n {
            var inRow = 0, rowLo = -1, rowHi = -1
            for x in 0..<n where v.mat(x, y) == material {
                inRow += 1
                if rowLo < 0 { rowLo = x }
                rowHi = x
                if x < minX { minX = x }
                if x > maxX { maxX = x }
            }
            if inRow > 0 {
                rows += 1
                perRow.append(inRow)
                cells += inRow
                spanArea += rowHi - rowLo + 1
                if inRow > widest { widest = inRow }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else {
            return PlumeResult(material: material, step: step, cells: 0,
                               x0: 0, y0: 0, w: 0, h: 0, rows: 0, widestRow: 0,
                               topRow: 0, medRow: 0,
                               spanArea: 0, holes: 0)
        }
        // `perRow` is built in increasing y, and y increases DOWNWARD, so
        // element 0 is the highest occupied row -- the head of the plume.
        let med = perRow.sorted()[perRow.count / 2]
        return PlumeResult(material: material, step: step, cells: cells,
                           x0: minX, y0: minY,
                           w: maxX - minX + 1, h: maxY - minY + 1,
                           rows: rows, widestRow: widest,
                           topRow: perRow[0], medRow: med,
                           spanArea: spanArea, holes: spanArea - cells)
    }

    /// RGB8 raster of an interior region, nearest-neighbour downsampled so the
    /// output is at most `maxDim` on its long side. Per-cell brightness is
    /// modulated by regA, the cell is faded toward its decay product by regB,
    /// and it is lit by any emissive cell within two cells -- the same three
    /// things the renderer does, so a pile has grain, a dying flame is visibly
    /// dying, a flame has a halo, and a dump does not look like poster paint.
    ///
    /// THIS MUST TRACK `gr_cell_colour()` IN Kernels/Render.metal. `GR_PNG=` is
    /// the documented pre-flight check on the render path, so any arithmetic
    /// here that the shader does not do (or vice versa) makes a correct renderer
    /// look broken. The numbers both sides use come from the one GPU table via
    /// `Palette.install`; only the two lines of arithmetic are duplicated.
    static func raster(_ v: GridView, x0: Int, y0: Int, w: Int, h: Int,
                       maxDim: Int = 1024) -> (px: [UInt8], w: Int, h: Int) {
        let ax0 = max(0, x0), ay0 = max(0, y0)
        let ax1 = min(v.n, x0 + w), ay1 = min(v.n, y0 + h)
        guard ax0 < ax1, ay0 < ay1 else { return ([], 0, 0) }
        let rw = ax1 - ax0, rh = ay1 - ay0
        let k = max(1, (max(rw, rh) + maxDim - 1) / maxDim)
        let ow = (rw + k - 1) / k, oh = (rh + k - 1) / k

        var px = [UInt8](repeating: 0, count: ow * oh * 3)
        px.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: oh) { r in
                let y = min(ay1 - 1, ay0 + r * k)
                for c in 0..<ow {
                    let x = min(ax1 - 1, ax0 + c * k)
                    let cell = v.cell(x, y)
                    let m = Cell.material(cell)
                    let base = m < palette.count ? palette[m] : (255, 0, 255)
                    let regA = Double((cell >> 8) & 0xFF) / 255.0
                    // MUST match gr_cell_colour() in Kernels/Render.metal, which
                    // is regA -> +/-12% brightness, void left flat. This read
                    // +/-18% and so gave the dump more grain than the window --
                    // the second half of the same drift the palette above had.
                    let gain = m == Int(GR_EMPTY) ? 1.0 : (0.88 + 0.24 * regA)
                    var cr = min(255.0, Double(base.0) * gain)
                    var cg = min(255.0, Double(base.1) * gain)
                    var cb = min(255.0, Double(base.2) * gain)

                    // regB -> fade toward the decay product. The shader's
                    // `mix(c, dest, t*t*0.7)`, with the same squared ramp and
                    // the same 0.7 cap; see the long note above gr_cell_colour.
                    let d = m < decay.count ? decay[m] : (lifetime: 0, product: m)
                    if d.lifetime > 0 {
                        let t = min(1.0, Double((cell >> 16) & 0xFF) / Double(d.lifetime))
                        let f = t * t * 0.7
                        let p = d.product
                        let dst: (Double, Double, Double)
                        if p == m {
                            dst = (cr * 0.35, cg * 0.35, cb * 0.35)
                        } else {
                            let q = p < palette.count ? palette[p] : (255, 0, 255)
                            dst = (Double(q.0), Double(q.1), Double(q.2))
                        }
                        cr += (dst.0 - cr) * f
                        cg += (dst.1 - cg) * f
                        cb += (dst.2 - cb) * f
                    }

                    // EMISSIVE HALO. Mirrors gr_glow_at() + the two gains in
                    // Kernels/Render.metal: every cell within two cells that
                    // sets `emissive` adds its own base rgb attenuated by
                    // 1/d^2, and the sum is added at one gain into a void cell
                    // and a lower one into matter. Like the shader, this runs
                    // only at 1:1 (k == 1) -- a one-to-two-cell halo is below
                    // the resolution of a downsampled dump, and computing it
                    // there would disagree with the window rather than match it.
                    if k == 1, !(m < emissive.count && emissive[m]) {
                        // An emitter is not lit by other emitters -- see the
                        // note at the same test in Render.metal.
                        var gr = 0.0, gg = 0.0, gb = 0.0
                        for dy in -2...2 {
                            for dx in -2...2 where !(dx == 0 && dy == 0) {
                                let nx = x + dx, ny = y + dy
                                if nx < 0 || ny < 0 || nx >= v.n || ny >= v.n { continue }
                                let nm = v.mat(nx, ny)
                                guard nm < emissive.count, emissive[nm] else { continue }
                                let q = nm < palette.count ? palette[nm] : (255, 0, 255)
                                let wgt = 1.0 / Double(dx * dx + dy * dy) / 255.0
                                gr += Double(q.0) * wgt
                                gg += Double(q.1) * wgt
                                gb += Double(q.2) * wgt
                            }
                        }
                        // GR_GLOW_VOID / GR_GLOW_MATTER in Render.metal.
                        let gain = (m == Int(GR_EMPTY) ? 0.38 : 0.16) * 255.0
                        cr = min(255.0, cr + gr * gain)
                        cg = min(255.0, cg + gg * gain)
                        cb = min(255.0, cb + gb * gain)
                    }

                    let o = (r * ow + c) * 3
                    buf[o + 0] = UInt8(max(0.0, min(255.0, cr)))
                    buf[o + 1] = UInt8(max(0.0, min(255.0, cg)))
                    buf[o + 2] = UInt8(max(0.0, min(255.0, cb)))
                }
            }
        }
        return (px, ow, oh)
    }

    /// THE PRESSURE VIEW MODE, host side.
    ///
    /// Draws EITHER half of the medium: `velocity: false` is the pressure view
    /// and `velocity: true` is the direction-as-hue, speed-as-brightness view.
    /// Both live in one function because they share the region walk, the
    /// sampling rule, the sqrt ramp, the 512 normaliser and the dimmed-rock
    /// treatment; only the colour differs.
    ///
    /// MUST TRACK `gr_pressure_colour()` AND `gr_velocity_colour()` IN Kernels/Render.metal, for exactly
    /// the reason `raster` must track `gr_cell_colour()`: `GR_PNG=` is the
    /// documented pre-flight check on the render path, and a dump that draws a
    /// different picture from the window makes a correct renderer look broken.
    /// The two ramps, the two colours and the 512 normaliser are duplicated;
    /// there is nothing table-driven here to read off the GPU.
    ///
    /// SAMPLED, NOT AVERAGED, when a pixel covers more than one cell. The field
    /// is already a 4:1 average of the world -- averaging an average is how a
    /// falloff turns into a wash -- and the point of this mode is the SHAPE.
    static func rasterPressure(_ v: GridView, _ f: FieldView,
                               x0: Int, y0: Int, w: Int, h: Int,
                               maxDim: Int = 1024,
                               velocity: Bool = false) -> (px: [UInt8], w: Int, h: Int) {
        let ax0 = max(0, x0), ay0 = max(0, y0)
        let ax1 = min(v.n, x0 + w), ay1 = min(v.n, y0 + h)
        guard ax0 < ax1, ay0 < ay1 else { return ([], 0, 0) }
        let rw = ax1 - ax0, rh = ay1 - ay0
        let k = max(1, (max(rw, rh) + maxDim - 1) / maxDim)
        let ow = (rw + k - 1) / k, oh = (rh + k - 1) / k

        var px = [UInt8](repeating: 0, count: ow * oh * 3)
        px.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: oh) { r in
                let y = min(ay1 - 1, ay0 + r * k)
                for c in 0..<ow {
                    let x = min(ax1 - 1, ax0 + c * k)
                    let m = v.mat(x, y)
                    let solid = m != Int(GR_EMPTY) && Measure.isStatic(m)
                    let fx = x / f.ratio, fy = y / f.ratio
                    let o = (r * ow + c) * 3
                    let g = (0.055, 0.055, 0.075)
                    var rgb: (Double, Double, Double)
                    if solid {
                        rgb = (0.30, 0.29, 0.28)
                    } else if velocity {
                        let vx = Double(f.vx(fx, fy)), vy = Double(f.vy(fx, fy))
                        let wr = max(vx, 0.0), wl = max(-vx, 0.0)
                        let wd = max(vy, 0.0), wu = max(-vy, 0.0)
                        let sum = wr + wl + wd + wu
                        if sum <= 0 {
                            rgb = g
                        } else {
                            let d = ((wr * 1.00 + wl * 0.42 + wu * 0.20 + wd * 1.00) / sum,
                                     (wr * 0.72 + wl * 0.36 + wu * 0.95 + wd * 0.28) / sum,
                                     (wr * 0.20 + wl * 1.00 + wu * 0.62 + wd * 0.48) / sum)
                            let t = min(1.0, (sum / 512.0).squareRoot())
                            rgb = (g.0 + (d.0 - g.0) * t,
                                   g.1 + (d.1 - g.1) * t,
                                   g.2 + (d.2 - g.2) * t)
                        }
                    } else {
                        let p = f.p(fx, fy)
                        let t = min(1.0, (Double(abs(p)) / 512.0).squareRoot())
                        let d = p >= 0 ? (1.00, 0.35, 0.12) : (0.22, 0.55, 1.00)
                        rgb = (g.0 + (d.0 - g.0) * t,
                               g.1 + (d.1 - g.1) * t,
                               g.2 + (d.2 - g.2) * t)
                    }
                    buf[o + 0] = UInt8(max(0.0, min(255.0, rgb.0 * 255.0)))
                    buf[o + 1] = UInt8(max(0.0, min(255.0, rgb.1 * 255.0)))
                    buf[o + 2] = UInt8(max(0.0, min(255.0, rgb.2 * 255.0)))
                }
            }
        }
        return (px, ow, oh)
    }

    /// Is this material STATIC matter, i.e. an obstruction to the medium? The
    /// kernel reads `gr_ladder(m) == 0`; the host has no ladder column, so it
    /// reads the two materials that have no ladder out of `Cell.names`' order.
    /// KEEP THIS IN STEP WITH Materials.h -- it is presentation only (it decides
    /// which pixels the pressure view draws as rock), so a drift dulls a picture
    /// rather than corrupting a result, but a dull picture is the whole failure
    /// mode PRINCIPLES 1 is about.
    static func isStatic(_ m: Int) -> Bool {
        m == Int(GR_STONE) || m == Int(GR_PLANT)
    }

    /// Minimal PNG writer. Hand-rolled on purpose: no ImageIO, no CoreGraphics,
    /// no package dependency, and no third view of the cell format to keep in
    /// sync. Real DEFLATE via the system Compression framework where it works
    /// (a 4096-step flipbook is otherwise hundreds of MB), falling back to
    /// STORED blocks -- which are still a valid zlib stream -- if it does not.
    static func writePNG(_ px: [UInt8], w: Int, h: Int, to path: String) throws {
        guard w > 0, h > 0, px.count == w * h * 3 else {
            throw GRError("writePNG: raster is \(px.count) bytes, expected \(w * h * 3)")
        }

        // --- filtered scanlines (filter type 0 = None on every row) ---
        var raw = [UInt8]()
        raw.reserveCapacity(h * (1 + w * 3))
        for y in 0..<h {
            raw.append(0)
            raw.append(contentsOf: px[(y * w * 3)..<((y + 1) * w * 3)])
        }

        // --- zlib stream: 0x78 0x01 header, DEFLATE body, adler32 footer ---
        var z: [UInt8] = [0x78, 0x01]
        if let deflated = rawDeflate(raw) {
            z.append(contentsOf: deflated)
        } else {
            var i = 0
            repeat {
                let n = min(65535, raw.count - i)
                let final: UInt8 = (i + n >= raw.count) ? 1 : 0
                z.append(final)
                z.append(UInt8(n & 0xFF)); z.append(UInt8((n >> 8) & 0xFF))
                let inv = ~UInt16(n)
                z.append(UInt8(inv & 0xFF)); z.append(UInt8((inv >> 8) & 0xFF))
                if n > 0 { z.append(contentsOf: raw[i..<(i + n)]) }
                i += n
            } while i < raw.count
        }
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in raw {
            a = (a &+ UInt32(byte)) % 65521
            b = (b &+ a) % 65521
        }
        let adler = (b << 16) | a
        z.append(contentsOf: be32(adler))

        // --- chunks ---
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = be32(UInt32(w)) + be32(UInt32(h))
        ihdr += [8, 2, 0, 0, 0]           // bit depth 8, colour type 2 (RGB)
        out += chunk("IHDR", ihdr)
        out += chunk("IDAT", z)
        out += chunk("IEND", [])

        try Data(out).write(to: URL(fileURLWithPath: path))
    }

    /// Raw DEFLATE (no zlib wrapper) via the system Compression framework.
    /// nil on any failure, including "it did not get smaller", so the caller
    /// falls back to stored blocks and the file is still a valid PNG.
    private static func rawDeflate(_ input: [UInt8]) -> [UInt8]? {
        guard !input.isEmpty else { return nil }
        let cap = input.count + input.count / 2 + 1024
        var out = [UInt8](repeating: 0, count: cap)
        let n = input.withUnsafeBufferPointer { src -> Int in
            out.withUnsafeMutableBufferPointer { dst -> Int in
                compression_encode_buffer(dst.baseAddress!, cap,
                                          src.baseAddress!, input.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < cap else { return nil }
        return Array(out[0..<n])
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF),
         UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
    }()

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        return be32(UInt32(payload.count)) + t + payload + be32(crc32(t + payload))
    }
}

// ===========================================================================
//  RUNTIME CONFIGURATION
// ===========================================================================

/// Dump / measurement knobs read from the ENVIRONMENT.
///
/// WHY ENVIRONMENT AND NOT FLAGS: `Options.swift` is owned by another agent in
/// this build and rejects unknown arguments, so adding `--ascii` here would be
/// a cross-file edit and a merge conflict. Every knob below is a pure
/// pass-through to a typed field, so promoting them to real flags later is a
/// mechanical change in `Options.parse` plus one line in `MeasureConfig.init`.
/// The handoff carries the exact patch.
struct MeasureConfig {
    /// Run the scene's measurements even on a scene that declares none.
    var force: Bool = false
    /// Consecutive identical hashes required to call a field quiesced.
    var quiesceN: Int = 8
    /// Emit ASCII at the end of the run, downsampled to at most this many
    /// character columns. 0 = off.
    var asciiCols: Int = 0
    var asciiRows: Int = 40
    /// Exact interior region for the dumps: "x,y,w,h". nil = whole interior.
    var region: (x: Int, y: Int, w: Int, h: Int)? = nil
    /// Write a PNG to this path at the end of the run. nil = off.
    var pngPath: String? = nil
    /// Also write `<png>.NNNNNN.png` every N steps. 0 = only at the end.
    /// NOTE: dumps can only happen at SAMPLED steps, so this rides on the
    /// `--verify-every` cadence -- `GR_PNG_EVERY=1 --verify-every 500` gives a
    /// frame every 500 steps, not every step.
    var pngEvery: Int = 0
    /// Long side of a PNG dump, in pixels.
    var pngMaxDim: Int = 1024
    /// Emit the per-step measurement lines, not just the summary.
    var perStep: Bool = false
    /// POSITIVE CONTROL for the leak counter. Shrinks the radius the LEAK check
    /// treats as sealed, without touching the scene. A detector that has never
    /// been seen to fire is not evidence of anything; `GR_SEAL_SHRINK=20` on
    /// `--scene vessel` must report a large non-zero `escaped`, and if it
    /// reports zero the instrument is broken, not the kernel.
    var sealShrink: Int = 0
    /// WHICH VIEW MODE THE PNG DUMP DRAWS (GR_VIEW). Mirrors GR_VIEW_* in
    /// Kernels/Render.metal and `Controls.viewMode`.
    ///   0  material -- the world, exactly as the window draws it
    ///   1  pressure -- THE MEDIUM's own state (PRD_PARITY item 6). A field
    ///      whose effects are real and whose state is invisible has NEGATIVE
    ///      value under PRINCIPLES 1, so this ships in the same commit.
    ///   2  velocity -- the OTHER TWO of the medium's three numbers, which the
    ///      pressure view does not draw. Direction is hue, speed is brightness.
    var view: Int = 0

    static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment)
    -> MeasureConfig {
        var c = MeasureConfig()
        func int(_ k: String) -> Int? { env[k].flatMap(Int.init) }
        if let v = env["GR_MEASURE"], v != "0" { c.force = true }
        if let v = env["GR_PER_STEP"], v != "0" { c.perStep = true }
        if let v = int("GR_QUIESCE_N"), v >= 2 { c.quiesceN = v }
        if let v = int("GR_ASCII"), v > 0 { c.asciiCols = v }
        if let v = int("GR_ASCII_ROWS"), v > 0 { c.asciiRows = v }
        if let v = env["GR_REGION"] {
            let f = v.split(separator: ",").compactMap { Int($0) }
            if f.count == 4 { c.region = (f[0], f[1], f[2], f[3]) }
        }
        if let v = env["GR_PNG"], !v.isEmpty { c.pngPath = v }
        if let v = int("GR_PNG_EVERY"), v > 0 { c.pngEvery = v }
        if let v = int("GR_PNG_MAXDIM"), v > 0 { c.pngMaxDim = v }
        if let v = int("GR_SEAL_SHRINK"), v > 0 { c.sealShrink = v }
        if let v = env["GR_VIEW"] {
            switch v.lowercased() {
            case "pressure", "medium", "1": c.view = 1
            case "velocity", "flow", "2":   c.view = 2
            default:                        c.view = 0
            }
        }
        return c
    }

    var anyDump: Bool { asciiCols > 0 || pngPath != nil }

    func describe() -> String {
        "INFO measure force=\(force ? 1 : 0) quiesce_n=\(quiesceN) "
        + "seal_shrink=\(sealShrink) "
        + "view=\(view == 1 ? "pressure" : "material") "
        + "ascii=\(asciiCols) png=\(pngPath ?? "-") png_every=\(pngEvery) "
        + "region=" + (region.map { "\($0.x),\($0.y),\($0.w),\($0.h)" } ?? "full")
        + " per_step=\(perStep ? 1 : 0)"
        + "  (env: GR_MEASURE GR_PER_STEP GR_QUIESCE_N GR_ASCII GR_ASCII_ROWS"
        + " GR_REGION GR_PNG GR_PNG_EVERY GR_PNG_MAXDIM GR_VIEW)"
    }
}

// ===========================================================================
//  THE PER-SCENE MEASUREMENT RUN
// ===========================================================================

/// Accumulates every measurement a scene declares, one `observe` per sampled
/// step, and prints the summary at the end.
struct SceneProbe {
    let kind: SceneKind
    let geom: SceneGeometry
    let wanted: SceneMeasurements
    let config: MeasureConfig

    private var quiesceMat: QuiesceDetector
    private var quiesceByte: QuiesceDetector
    private var traj = CountTrajectory()
    private var worstLeak: LeakResult? = nil
    private var worstLeakStep: UInt64 = 0
    private var everLeaked: UInt64 = 0
    /// The step of the last `observe`, so the summary SLOPE line can say
    /// which step it describes.
    private var lastStep: UInt64 = 0
    /// The FRONT reading at the step where FIRE was most numerous, which is the
    /// moment PRD_PARITY item 4 states its acceptance at. Kept as the run goes,
    /// because the peak step is not known in advance.
    private var peakFront: FrontResult?
    private var peakFire: Int = -1
    /// THE MEDIUM. `peakEver` is the largest |p| seen anywhere at any sampled
    /// step; `lastPressure` is the reading at the last sampled step, which is
    /// the one the summary reports (the same convention PLUME uses).
    private var peakEver: Int = 0
    private var lastPressure: PressureResult?
    /// The medium's coupling counters. `seen` is the sum over SAMPLED steps,
    /// which is the true total at --verify-every 1 and a sample otherwise --
    /// the kernel zeroes the debug buffer once per command buffer and --verify
    /// runs one step per buffer.
    private var lastMedium: MediumResult?
    private var liftsSeen: Int = 0
    private var steersSeen: Int = 0
    private var wonSeen: Int = 0
    /// THE THROW at the last sampled step, and the best reading over the run --
    /// a burst is a transient, so the summary has to say both where it ended and
    /// how far it got.
    private var lastThrow: ThrowResult?
    private var bestThrow: (rise: Int, above: Int, step: UInt64) = (0, 0, 0)
    private var everAbove: Int = 0

    init(kind: SceneKind, size: Int, config: MeasureConfig) {
        self.kind = kind
        self.geom = kind.geometry(size: size)
        self.config = config
        var w = kind.measurements
        if config.force {
            // Force mode: everything the geometry can support.
            w.insert(.reaction)
            if geomHasSeal(kind, size) { w.insert(.leak) }
        }
        self.wanted = w
        self.quiesceMat = QuiesceDetector(threshold: config.quiesceN)
        self.quiesceByte = QuiesceDetector(threshold: config.quiesceN)
    }

    /// The radius the LEAK check treats as sealed, after GR_SEAL_SHRINK.
    private var sealRadius: Int? {
        geom.seal.map { max(1, $0.r - config.sealShrink) }
    }

    /// Called once per sampled step, with the stats the verify pass already
    /// computed (so the hash is not recomputed) and the live grid.
    mutating func observe(grid: Grid, stats: VerifyStats, step: UInt64) -> [String] {
        var out: [String] = []
        lastStep = step

        // THE MEDIUM, on every scene. It costs one pass over a grid 1/16th the
        // world's area per axis, and it is what makes "the field is identically
        // zero on every inert scene" a measured fact rather than an argument.
        let pr = Measure.pressure(FieldView(grid), step: step)
        lastPressure = pr
        if pr.peak > peakEver { peakEver = pr.peak }
        if config.perStep { out.append(pr.line()) }
        let dbg = grid.debugCounters()
        liftsSeen += Int(dbg[Int(GR_DBG_LIFT)])
        steersSeen += Int(dbg[Int(GR_DBG_STEER)])
        wonSeen += Int(dbg[Int(GR_DBG_LIFT_WON)])
        let md = MediumResult(step: step,
                              lifts: Int(dbg[Int(GR_DBG_LIFT)]),
                              steers: Int(dbg[Int(GR_DBG_STEER)]),
                              won: Int(dbg[Int(GR_DBG_LIFT_WON)]),
                              liftsSeen: liftsSeen, steersSeen: steersSeen,
                              wonSeen: wonSeen)
        lastMedium = md
        if config.perStep { out.append(md.line()) }

        // THE THROW, on the one scene whose geometry can carry it.
        if wanted.contains(.throwing) {
            let tr = Measure.throwing(GridView(grid),
                                      material: geom.throwMaterial,
                                      surfaceY: geom.throwSurfaceY,
                                      centerX: geom.throwCenterX, step: step)
            lastThrow = tr
            if tr.rise > bestThrow.rise
                || (tr.rise == bestThrow.rise && tr.above > bestThrow.above) {
                bestThrow = (rise: tr.rise, above: tr.above, step: step)
            }
            everAbove = max(everAbove, tr.above)
            if config.perStep { out.append(tr.line()) }
        }

        quiesceMat.push(stats.matHash, step: step)
        quiesceByte.push(stats.byteHash, step: step)
        traj.push(stats.counts, step: step)

        // FRONT, at the step of peak fire count (PRD_PARITY item 4). Only on
        // scenes that have a reaction to watch, and only while there IS fire,
        // so an inert scene pays nothing and a burnt-out one stops paying.
        if wanted.contains(.reaction) {
            let fire = Int(stats.counts[Int(GR_FIRE)])
            if fire > peakFire && fire > 0 {
                peakFire = fire
                peakFront = Measure.front(GridView(grid),
                                          material: Int(GR_FIRE), step: step)
            }
        }

        if wanted.contains(.leak), let s = geom.seal, let rad = sealRadius {
            let v = GridView(grid)
            let r = Measure.leak(v, cx: s.cx, cy: s.cy, r: rad)
            if r.total > everLeaked {
                everLeaked = r.total
                worstLeak = r
                worstLeakStep = step
            }
            if config.perStep || r.total > 0 { out.append(r.line(step: step)) }
        }

        // GR_PER_STEP turns the summary numbers into CONVERGENCE CURVES, which
        // is what fitting a knob against a target needs: "repose settles at
        // 34 degrees" is one number, "repose vs step" is the evidence.
        if config.perStep {
            let v = GridView(grid)
            if wanted.contains(.repose) {
                out.append("step=\(step) " + Measure.repose(
                    v, material: geom.reposeMaterial,
                    floorY: geom.floorY, yMin: geom.reposeY0).line())
            }
            if wanted.contains(.level), let b = geom.basin {
                out.append("step=\(step) " + Measure.level(
                    v, material: geom.levelMaterial,
                    x0: b.x0, x1: b.x1, floorY: geom.floorY).line())
            }
            if wanted.contains(.level), let b = geom.basin {
                out.append("step=\(step) " + Measure.slope(
                    v, material: geom.levelMaterial,
                    x0: b.x0, x1: b.x1, yMin: geom.basinTop, floorY: geom.floorY,
                    step: step).line())
            }
            if wanted.contains(.order) {
                out.append("step=\(step) "
                           + Measure.order(v, expected: geom.orderTopToBottom).line())
            }
            if wanted.contains(.reaction) {
                out.append("step=\(step) " + Measure.plume(
                    v, material: Int(GR_SMOKE), step: step).line())
            }
        }
        return out
    }

    /// Final report. `grid` is the settled world.
    func summary(grid: Grid) -> [String] {
        var out: [String] = []
        let v = GridView(grid)

        out.append(quiesceMat.line(label: "mathash"))
        out.append(quiesceByte.line(label: "bytehash"))

        if let pr = lastPressure {
            out.append(pr.line() + " peak_ever=\(peakEver)")
        }
        if let md = lastMedium { out.append(md.line()) }

        if wanted.contains(.repose) {
            out.append(Measure.repose(v, material: geom.reposeMaterial,
                                      floorY: geom.floorY,
                                      yMin: geom.reposeY0).line())
        }
        if wanted.contains(.level), let b = geom.basin {
            out.append(Measure.level(v, material: geom.levelMaterial,
                                     x0: b.x0, x1: b.x1, floorY: geom.floorY).line())
        }
        if wanted.contains(.level), let b = geom.basin {
            out.append(Measure.slope(v, material: geom.levelMaterial,
                                     x0: b.x0, x1: b.x1, yMin: geom.basinTop,
                                     floorY: geom.floorY, step: lastStep).line())
        }
        if wanted.contains(.order) {
            out.append(Measure.order(v, expected: geom.orderTopToBottom).line())
        }
        if wanted.contains(.leak), let s = geom.seal, let rad = sealRadius {
            let now = Measure.leak(v, cx: s.cx, cy: s.cy, r: rad)
            out.append(now.line(step: 0).replacingOccurrences(of: "LEAK step=0",
                                                              with: "LEAK final"))
            out.append("LEAK worst step=\(worstLeakStep) escaped=\(everLeaked) "
                     + "seal_r=\(rad) "
                     + "sealed_throughout=\(everLeaked == 0 ? 1 : 0)")
        }
        if let tr = lastThrow {
            out.append(tr.line())
            out.append("THROW best rise=\(bestThrow.rise) above=\(bestThrow.above) "
                     + "at_step=\(bestThrow.step) ever_above=\(everAbove)")
        }
        if wanted.contains(.reaction) {
            out.append(contentsOf: traj.lines())
        }
        if let f = peakFront { out.append(f.line()) }
        // PLUME at the LAST sampled step, which is the step the item's
        // acceptance command names (`--steps 200` -> step 200). Not at a peak:
        // a gas's peak count says how much was made, and the question here is
        // what SHAPE the gas that exists is in.
        if wanted.contains(.reaction) {
            out.append(Measure.plume(v, material: Int(GR_SMOKE),
                                     step: lastStep).line())
        }
        return out
    }

    // -- dumps --------------------------------------------------------------

    func regionOrFull(_ n: Int) -> (x: Int, y: Int, w: Int, h: Int) {
        config.region ?? (0, 0, n, n)
    }

    func asciiDump(grid: Grid) -> String? {
        guard config.asciiCols > 0 else { return nil }
        let v = GridView(grid)
        let r = regionOrFull(v.n)
        return Measure.ascii(v, x0: r.x, y0: r.y, w: r.w, h: r.h,
                             maxCols: config.asciiCols, maxRows: config.asciiRows)
    }

    func pngDump(grid: Grid, path: String) -> String {
        let v = GridView(grid)
        let r = regionOrFull(v.n)
        let img = config.view >= 1
            ? Measure.rasterPressure(v, FieldView(grid), x0: r.x, y0: r.y,
                                     w: r.w, h: r.h, maxDim: config.pngMaxDim,
                                     velocity: config.view == 2)
            : Measure.raster(v, x0: r.x, y0: r.y, w: r.w, h: r.h,
                             maxDim: config.pngMaxDim)
        do {
            try Measure.writePNG(img.px, w: img.w, h: img.h, to: path)
            return "PNG path=\(path) size=\(img.w)x\(img.h) "
                 + "view=\(["material", "pressure", "velocity"][min(config.view, 2)]) "
                 + "region=[\(r.x),\(r.y) \(r.w)x\(r.h)]"
        } catch {
            return "PNG path=\(path) ERROR=\(error)"
        }
    }
}

private func geomHasSeal(_ kind: SceneKind, _ size: Int) -> Bool {
    kind.geometry(size: size).seal != nil
}
