import Foundation
import Metal
import GranularShaderTypes

/// Deterministic initial worlds, each a pure function of (scene, size, seed).
///
/// Everything is written straight into the shared MTLBuffer the GPU will read.
/// Unified memory: no staging allocation, no blit, no upload.
///
/// ---------------------------------------------------------------------------
///  THE SCENE SET, AND WHAT EACH ONE IS FOR
/// ---------------------------------------------------------------------------
///
///   empty      Nothing but the border. A blank canvas for the window.
///
///   default    STONE / SAND / WATER only. No material in it carries a reaction
///              tag, so NO REACTION ROW CAN FIRE and per-material counts are
///              exactly invariant. This is the scene the mass-conservation
///              claim is made on, and it MUST stay reaction-free.
///              Its bytes are frozen: step-0 mathash at size 256 seed 7 is
///              0xd0cc59e93228733c and at size 512 seed 7 is 0x0f9a8e4cecee84c6.
///
///   mixed      The old `soup`: the default layout plus lava / oil / fire /
///              plant pockets. Reactions fire. Kept because it is the cheapest
///              end-to-end smoke test that the reaction path runs at all.
///
///   soup       Dense random mix at 92% occupancy over nine materials (ash is
///              a product, not a seed -- soup grows its own; see soupTable).
///              Maximal write contention and maximal reaction pressure; this is
///              the conservation stress scene and the bench worst case.
///
///   pile       A hopper: a sand reservoir on a full-width stone shelf with a
///              single small hole, draining as a stream onto a flat floor far
///              below. Measures ANGLE OF REPOSE (PRD criterion 4).
///
///   tank       A 256-wide stone basin, water loaded entirely into the left
///              third so levelling is actually exercised. Measures LEVELLING
///              and QUIESCENCE (PRD criterion 5).
///
///   tankoil    THE SAME BASIN, THE SAME VOLUME, THE SAME SEED, loaded with OIL
///              instead of water. It exists to make one long-stated and
///              long-unmeasured acceptance target measurable: "oil visibly lags
///              water". That target has been recorded as NOT MET in Materials.h
///              since the viscosity sweep, and there was no instrument that
///              could see it -- the only levelling scene in the repository was
///              water-only, so every oil viscosity number was fitted by
///              argument. Diff `tank` against `tankoil` at matched steps and
///              the lag is a number.
///
///              A SECOND SCENE RATHER THAN A FLAG ON THE FIRST, because the
///              regression battery iterates scenes: a flag would have to be
///              remembered, and a scene is run by everything automatically.
///
///   vessel     A sealed diamond drawn with SINGLE-CELL-THICK 45-degree walls
///              (`|dx| + |dy| == R`), holding sand, water and oil. Consecutive
///              wall cells touch only at their corners, and a diagonal move
///              changes `|dx|+|dy|` by 0 or +-2 -- so a kernel without a
///              lateral-passability guard steps straight from inside (R-1) to
///              outside (R+1). This is the exact geometry that drained under
///              the Margolus kernel while looking perfect. (PRD criterion 10.)
///
///   layers     Oil / water / sand loaded DELIBERATELY INVERTED inside a stone
///              box. The sim has to re-sort them. Measures density ordering by
///              mean-y per material (PRD criterion 6).
///
///   lavawater  A water pool with a lava blob dropped into it, under a lid.
///   lavaash    An ash bed with a lava blob dropped into it, and no water, so
///              the melt back-edge is the only reaction that can fire.
///              Measures the stone + steam reaction (PRD criterion 7).
///
///   oilfire    A pool of oil in the bottom quarter of a sealed stone box,
///              with an ignition block resting on its surface and three times
///              the pool's volume of headroom above it. Measures fire spread
///              and burnout (PRD criterion 8) and, because the gas has
///              somewhere to go, whether combustion reads as a fire rather
///              than a recolour (PRD_PARITY 5). `GR_OILFIRE_FULL=1` restores
///              the pre-headroom full box as a positive control.
///
///   garden     A plant bed with a water reservoir draining into it and an
///              ignition source at the far end. Measures growth and burning
///              (PRD criterion 9).
///
///   burst      A flat sand bed with a free surface in open air over a burning
///              plant column, lit at the bottom so the front climbs. THE SCENE
///              PRD_PARITY ITEM 6'S OWN VISUAL TEST NEEDS: the medium throws
///              the bed's surface into the air, the throw falls off with
///              distance from the column, and sand cannot rise without it --
///              so the count of grains above the starting surface is exactly
///              zero under GR_MEDIUM=0. Measures THROW.
///
/// Scenes carry GEOMETRY (`SceneKind.geometry`) and a list of WHICH
/// MEASUREMENTS APPLY (`SceneKind.measurements`), so `--verify` can report the
/// right numbers without anyone hand-specifying a region on the command line.
enum SceneKind: String, CaseIterable {
    case empty
    case standard
    case mixed
    case soup
    case pile
    case tank
    case tankoil
    case vessel
    case layers
    case lavawater
    case lavaash
    case oilfire
    case garden
    case burst
    case thermal

    init?(argument: String) {
        switch argument.lowercased() {
        case "empty", "blank":          self = .empty
        case "default", "standard":     self = .standard
        case "mixed", "pockets", "react": self = .mixed
        case "soup":                    self = .soup
        case "pile", "repose":          self = .pile
        case "tank", "basin":           self = .tank
        case "tankoil", "oiltank", "viscosity": self = .tankoil
        case "vessel", "sealed", "diamond": self = .vessel
        case "layers", "density":       self = .layers
        case "lavawater", "lava-water", "quench": self = .lavawater
        case "lavaash", "lava-ash", "melt": self = .lavaash
        case "oilfire", "oil-fire", "burn": self = .oilfire
        case "garden", "plant":         self = .garden
        case "burst", "blast", "throw": self = .burst
        case "thermal", "heat":         self = .thermal
        default: return nil
        }
    }

    var name: String { self == .standard ? "default" : rawValue }

    static let allNames = SceneKind.allCases.map(\.name).joined(separator: ", ")
}

// ---------------------------------------------------------------------------
//  SCENE GEOMETRY -- what the measurement pass needs to know about a world.
//  Every field is a pure function of `size`, so it can be recomputed anywhere
//  without the grid.
// ---------------------------------------------------------------------------

struct SceneGeometry {
    /// Interior y of the FIRST floor row. Interior rows [0, floorY) are the
    /// playable column; a heap's height at column x is `floorY - topmostY`.
    var floorY: Int
    /// Interior column range a liquid level is measured across, if the scene
    /// has a basin.
    var basin: (x0: Int, x1: Int)?
    /// First interior row of the basin's playable column (the top of its side
    /// walls). Rows [basinTop, floorY) are what the SLOPE profile reads.
    var basinTop: Int = 0
    /// Manhattan-disc seal: interior cell (x,y) is INSIDE iff
    /// `abs(x-cx) + abs(y-cy) < r`. Every mobile cell starts inside and must
    /// stay inside forever.
    var seal: (cx: Int, cy: Int, r: Int)?
    /// The material whose heap profile the repose measurement fits.
    var reposeMaterial: Int = Int(GR_SAND)
    /// First interior row the repose fit may look at. Everything above it is
    /// out of the measured band. In `pile` this is the row under the hopper
    /// shelf: a hopper on a flat shelf ARRESTS -- the residue on the shelf
    /// stands at its own angle of repose around the hole and stops feeding --
    /// and that stranded residue would otherwise be read as a 160-cell-tall
    /// "peak" and destroy the fit.
    var reposeY0: Int = 0
    /// The material whose surface the LEVEL measurement profiles. Water for
    /// every basin scene except `tankoil`, which is the same basin filled with
    /// oil so the two can be diffed.
    var levelMaterial: Int = Int(GR_WATER)
    /// Materials whose vertical order is asserted, densest LAST.
    /// `layers` expects oil above water above sand.
    var orderTopToBottom: [Int] = []
    /// THE THROW TRACER: a FALLING material whose free surface starts at
    /// `throwSurfaceY`, with the reaction that shoves it centred on
    /// `throwCenterX`. A faller has no rung that decreases its y, so any cell
    /// of this material above `throwSurfaceY` was put there by the medium.
    var throwMaterial: Int = Int(GR_SAND)
    var throwSurfaceY: Int = 0
    var throwCenterX: Int = 0

    static func flat(_ size: Int) -> SceneGeometry { SceneGeometry(floorY: size) }
}

struct SceneMeasurements: OptionSet {
    let rawValue: Int
    static let repose  = SceneMeasurements(rawValue: 1 << 0)
    static let level   = SceneMeasurements(rawValue: 1 << 1)
    static let leak    = SceneMeasurements(rawValue: 1 << 2)
    static let order   = SceneMeasurements(rawValue: 1 << 3)
    /// Per-material count trajectory (first -> last, min, max). For the
    /// reaction scenes, where the counts moving IS the result.
    static let reaction = SceneMeasurements(rawValue: 1 << 4)
    /// THE DISPLACEMENT GRADIENT (PRD_PARITY item 6). Only `burst` carries the
    /// geometry it needs -- a faller with a free surface, a localised source,
    /// and a control that cannot move.
    static let throwing = SceneMeasurements(rawValue: 1 << 5)
}

extension SceneKind {

    /// Floor thickness used by every scene that has a floor. Kept in one place
    /// so `geometry()` and the painter cannot disagree.
    static func floorHeight(_ n: Int) -> Int { max(3, n / 64) }
    static func wallThickness(_ n: Int) -> Int { max(2, n / 128) }

    func geometry(size n: Int) -> SceneGeometry {
        let floorH = SceneKind.floorHeight(n)
        switch self {
        case .standard, .mixed:
            // The default layout's floor is n/64 thick, not n/32.
            return SceneGeometry(floorY: n - max(4, n / 64))
        case .empty, .soup:
            return .flat(n)
        case .pile:
            let s = SceneKind.pileShelf(n)
            return SceneGeometry(floorY: n - floorH,
                                 reposeMaterial: Int(GR_SAND),
                                 reposeY0: s.y + s.h)
        case .tank, .tankoil:
            let b = SceneKind.tankBasin(n)
            var g = SceneGeometry(floorY: n - floorH)
            g.basin = (b.x0, b.x1)
            g.basinTop = SceneKind.tankBasinTop(n)
            g.levelMaterial = (self == .tankoil) ? Int(GR_OIL) : Int(GR_WATER)
            return g
        case .vessel:
            var g = SceneGeometry(floorY: n)
            let r = max(8, n * 35 / 100)
            g.seal = (n / 2, n / 2, r)
            return g
        case .layers:
            var g = SceneGeometry(floorY: n - floorH)
            let b = SceneKind.boxInterior(n)
            g.basin = (b.x0, b.x1)
            g.orderTopToBottom = [Int(GR_OIL), Int(GR_WATER), Int(GR_SAND)]
            return g
        case .lavawater, .lavaash, .oilfire, .garden, .thermal:
            var g = SceneGeometry(floorY: n - floorH)
            let b = SceneKind.boxInterior(n)
            g.basin = (b.x0, b.x1)
            return g
        case .burst:
            var g = SceneGeometry(floorY: n - floorH)
            let b = SceneKind.boxInterior(n)
            g.basin = (b.x0, b.x1)
            // THROW reads these three and nothing else: which material is the
            // tracer, where its surface started, and where the burst is.
            let bed = SceneKind.burstColumn(n)
            g.throwMaterial = Int(GR_SAND)
            g.throwSurfaceY = bed.bedTop
            g.throwCenterX = (bed.fx0 + bed.fx1) / 2
            return g
        }
    }

    var measurements: SceneMeasurements {
        switch self {
        case .empty, .standard, .mixed: return []
        case .soup:             return [.reaction]
        case .pile:             return [.repose]
        case .tank, .tankoil:   return [.level]
        case .vessel:           return [.leak]
        case .layers:           return [.order]
        case .lavawater, .lavaash, .oilfire, .garden, .thermal: return [.reaction]
        case .burst:            return [.reaction, .throwing]
        }
    }

    /// The interior column range of the generic stone box used by layers /
    /// lavawater / lavaash / oilfire / garden.
    static func boxInterior(_ n: Int) -> (x0: Int, x1: Int) {
        let wall = wallThickness(n)
        let x0 = n * 15 / 100
        let x1 = n * 85 / 100
        return (x0 + wall, x1 - wall)
    }

    /// `burst`'s chamber and bed, as a pure function of `size` so the painter,
    /// `geometry()` and the THROW instrument cannot disagree about where the
    /// starting surface is or where the burst is.
    ///
    /// EVERY ROW AND COLUMN IS ROUNDED TO A MULTIPLE OF FOUR, and that is not
    /// tidiness: the medium's field cells are 4x4 blocks aligned to the
    /// interior origin, so an interface on a multiple of four lands in ONE row
    /// of field cells instead of being smeared across two, and a chamber wall
    /// on one fills whole field cells with stone instead of half-filling two.
    /// `burst`'s fuel column and bed, as a pure function of `size` so the
    /// painter, `geometry()` and the THROW instrument cannot disagree about
    /// where the tracer's surface started or where the burst is.
    ///
    /// EVERY ROW AND COLUMN IS ROUNDED TO A MULTIPLE OF FOUR, and that is not
    /// tidiness: the medium's field cells are 4x4 blocks aligned to the
    /// interior origin, so an interface on a multiple of four lands in ONE row
    /// of field cells instead of being smeared across two.
    static func burstColumn(_ n: Int) -> (ix0: Int, ix1: Int, bedTop: Int,
                                          fuelTop: Int, fx0: Int, fx1: Int,
                                          ig: Int) {
        let r = 4
        func down(_ v: Int) -> Int { (v / r) * r }
        let b = boxInterior(n)
        let floorY = down(n - floorHeight(n))
        let fuelH = max(4 * r, down(n * 5 / 32))      // 40 at 256
        let bedH  = max(2 * r, down(n / 32))          //  8 at 256
        let fuelW = max(4 * r, down(n * 3 / 16))      // 48 at 256
        let fuelTop = floorY - fuelH
        let iw = b.x1 - b.x0
        let fx0 = down(b.x0 + (iw - fuelW) / 2)
        return (b.x0, b.x1, fuelTop - bedH, fuelTop, fx0, fx0 + fuelW,
                max(2, down(n / 64)))
    }

    /// The pile scene's hopper shelf: first row and thickness.
    static func pileShelf(_ n: Int) -> (y: Int, h: Int) {
        (n * 34 / 100, max(2, n / 128))
    }

    /// The tank's basin INTERIOR columns. 256 wide where the grid allows it,
    /// because PRD criterion 5 names 256.
    static func tankBasin(_ n: Int) -> (x0: Int, x1: Int) {
        let wall = wallThickness(n)
        let want = min(256, n - 4 * wall - 4)
        let w = max(16, want)
        let x0 = (n - w) / 2
        return (x0, x0 + w)
    }

    /// The tank basin's top row: where its side walls start. Shared by the
    /// painter and `geometry()` so the SLOPE profile reads exactly the rows
    /// the walls enclose.
    static func tankBasinTop(_ n: Int) -> Int {
        let floorY = n - floorHeight(n)
        return max(wallThickness(n), floorY - max(16, n * 60 / 100))
    }
}

// ---------------------------------------------------------------------------
//  THE PAINTER
// ---------------------------------------------------------------------------

/// Interior-coordinate writer over the shared grid buffer. Every scene below is
/// written through this; nothing else knows about halo or stride.
///
/// `put` is where the CELL FORMAT CONTRACT is honoured: regA is
/// RANDOM-INITIALISED (per-grain colour and the decorrelating input to every
/// probability roll), regB is ZERO, and flags carries an initial lateral
/// preference. EMPTY is written as an all-zero cell so an empty world has one
/// canonical byte pattern.
private struct Canvas {
    let p: UnsafeMutablePointer<UInt32>
    let n: Int
    let halo: Int
    let stride: Int
    let seed: UInt32

    @inline(__always) func offset(_ x: Int, _ y: Int) -> Int {
        (y + halo) * stride + (x + halo)
    }

    @inline(__always) static func cell(_ mat: Int32, _ x: Int, _ y: Int, _ seed: UInt32) -> UInt32 {
        if mat == GR_EMPTY { return Cell.pack(material: GR_EMPTY) }
        let h = Scene.hash3(UInt32(truncatingIfNeeded: x), UInt32(truncatingIfNeeded: y), seed)
        let regA = UInt8(truncatingIfNeeded: h >> 7)
        let flags: UInt8 = (h & 0x40) != 0 ? UInt8(truncatingIfNeeded: GR_F_FLOW) : 0
        return Cell.pack(material: mat, regA: regA, regB: 0, flags: flags)
    }

    @inline(__always) func put(_ x: Int, _ y: Int, _ mat: Int32) {
        guard x >= 0, x < n, y >= 0, y < n else { return }
        p[offset(x, y)] = Canvas.cell(mat, x, y, seed)
    }

    /// Half-open rectangle, clipped to the interior.
    func rect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ mat: Int32) {
        let ax0 = max(0, x0), ax1 = min(n, x1)
        let ay0 = max(0, y0), ay1 = min(n, y1)
        guard ax0 < ax1, ay0 < ay1 else { return }
        for y in ay0..<ay1 {
            let row = offset(0, y)
            for x in ax0..<ax1 { p[row + x] = Canvas.cell(mat, x, y, seed) }
        }
    }

    /// Rectangle filled to `percent` occupancy. A porous body starts moving
    /// immediately instead of behaving like one rigid block.
    func rect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ mat: Int32,
              percent: Int, salt: UInt32) {
        let ax0 = max(0, x0), ax1 = min(n, x1)
        let ay0 = max(0, y0), ay1 = min(n, y1)
        guard ax0 < ax1, ay0 < ay1 else { return }
        for y in ay0..<ay1 {
            let row = offset(0, y)
            for x in ax0..<ax1 {
                let h = Scene.hash3(UInt32(truncatingIfNeeded: x),
                                    UInt32(truncatingIfNeeded: y), seed &+ salt)
                let m = (h % 100) < UInt32(percent) ? mat : GR_EMPTY
                p[row + x] = Canvas.cell(m, x, y, seed)
            }
        }
    }

    func clearInterior() { rect(0, 0, n, n, GR_EMPTY) }

    /// A hollow stone box: walls of thickness `t` on the left, right and bottom
    /// of [x0,x1) x [y0,y1), optionally lidded.
    func box(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, thickness t: Int, lid: Bool) {
        rect(x0, y0, x0 + t, y1, GR_STONE)
        rect(x1 - t, y0, x1, y1, GR_STONE)
        rect(x0, y1 - t, x1, y1, GR_STONE)
        if lid { rect(x0, y0, x1, y0 + t, GR_STONE) }
    }

    /// The single-cell-thick 45-degree ring `|dx| + |dy| == r`.
    ///
    /// Consecutive ring cells share only a CORNER. A 4-connected path from
    /// inside to outside must land on the ring, but a DIAGONAL step changes
    /// `|dx|+|dy|` by 0 or +-2, so an unguarded diagonal move goes from r-1
    /// straight to r+1. That is the leak this scene exists to catch.
    func manhattanRing(cx: Int, cy: Int, r: Int, _ mat: Int32) {
        guard r > 0 else { return }
        for d in 0...r {
            let e = r - d
            put(cx + d, cy + e, mat)
            put(cx + d, cy - e, mat)
            put(cx - d, cy + e, mat)
            put(cx - d, cy - e, mat)
        }
    }

    /// Fill the Manhattan disc `|dx| + |dy| <= rInner` restricted to rows
    /// [y0, y1).
    func manhattanFill(cx: Int, cy: Int, rInner: Int, y0: Int, y1: Int, _ mat: Int32) {
        guard rInner >= 0 else { return }
        for y in max(0, max(y0, cy - rInner))..<min(n, min(y1, cy + rInner + 1)) {
            let span = rInner - abs(y - cy)
            guard span >= 0 else { continue }
            rect(cx - span, y, cx + span + 1, y + 1, mat)
        }
    }

    func disc(cx: Int, cy: Int, r: Int, _ mat: Int32, percent: Int = 100, salt: UInt32 = 0) {
        let r2 = r * r
        for y in max(0, cy - r)..<min(n, cy + r + 1) {
            let dy = y - cy
            let row = offset(0, y)
            for x in max(0, cx - r)..<min(n, cx + r + 1) {
                let dx = x - cx
                guard dx * dx + dy * dy <= r2 else { continue }
                var m = mat
                if percent < 100 {
                    let h = Scene.hash3(UInt32(truncatingIfNeeded: x),
                                        UInt32(truncatingIfNeeded: y), seed &+ salt)
                    if (h % 100) >= UInt32(percent) { m = GR_EMPTY }
                }
                p[row + x] = Canvas.cell(m, x, y, seed)
            }
        }
    }
}

// ---------------------------------------------------------------------------

enum Scene {

    /// Same mixing function as `gr_hash3` in GranularCommon.h.
    @inline(__always)
    static func hash3(_ x: UInt32, _ y: UInt32, _ s: UInt32) -> UInt32 {
        var h = (x &* 0x9E37_79B9) ^ (y &* 0x85EB_CA6B) ^ (s &* 0xC2B2_AE35)
        h ^= h >> 16; h = h &* 0x7FEB_352D
        h ^= h >> 15; h = h &* 0x846C_A68B
        h ^= h >> 16
        return h
    }

    static func generate(into grid: Grid, seed: UInt32, kind: SceneKind = .standard) {
        // The whole allocation starts as STONE. That covers the halo ring and
        // the unused stride padding past `width` in one go, and means a kernel
        // that wanders out of the interior hits immovable matter rather than
        // the EMPTY that an accidental zero-fill would give it.
        let base = grid.cellPointer(0)
        let stoneCell = Cell.pack(material: GR_STONE)
        for i in 0..<grid.cells { base[i] = stoneCell }

        switch kind {
        case .standard:  legacy(grid, base, seed, isMixed: false)
        case .mixed:     legacy(grid, base, seed, isMixed: true)
        default:
            let c = Canvas(p: base, n: grid.size, halo: grid.halo,
                           stride: grid.stride, seed: seed)
            switch kind {
            case .empty:     c.clearInterior()
            case .soup:      soup(c)
            case .pile:      pile(c)
            case .tank:      tank(c, GR_WATER)
            case .tankoil:   tank(c, GR_OIL)
            case .vessel:    vessel(c)
            case .layers:    layers(c)
            case .lavawater: lavawater(c)
            case .lavaash:   lavaash(c)
            case .oilfire:   oilfire(c)
            case .garden:    garden(c)
            case .burst:     burst(c)
            case .thermal:   thermal(c)
            case .standard, .mixed: break
            }
        }

        // The back buffer starts as an exact copy. A ping-pong scheme whose
        // first pass fails to write some cell then reveals itself as a checksum
        // drift rather than as a screenful of garbage.
        memcpy(grid.grids[1].contents(), grid.grids[0].contents(), grid.bytes)

        // TEMPERATURE: authored from the finished cells, over the WHOLE
        // allocation (halo and stride padding included -- commit never writes
        // them, so they must be right from the start), then copied, for the
        // same reason as the grid above.
        grid.thermal.authorAll(cells: grid.cellPointer(0), temps: grid.tempPointer(0),
                               count: grid.cells)
        memcpy(grid.temps[1].contents(), grid.temps[0].contents(), grid.cells * 2)

        // propose writes every intent byte every step, but the HALO is never
        // dispatched over, so its intent bytes are read by commit and never
        // written. They must be GR_I_NONE forever.
        memset(grid.intent.contents(), Int32(GR_I_NONE), grid.intentBytes)
    }

    // -----------------------------------------------------------------------
    //  default / mixed -- BYTE-FROZEN. Do not restructure this loop; the
    //  default scene's step-0 hashes are a published baseline.
    // -----------------------------------------------------------------------

    private static func legacy(_ grid: Grid, _ base: UnsafeMutablePointer<UInt32>,
                               _ seed: UInt32, isMixed: Bool) {
        let n = grid.size
        let halo = grid.halo
        let stride = grid.stride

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

        let ledges: [(x0: Int, x1: Int, y0: Int, h: Int)] = [
            (n * 30 / 100, n * 52 / 100, n * 46 / 100, max(2, n / 256)),
            (n * 58 / 100, n * 88 / 100, n * 60 / 100, max(2, n / 256)),
            (n * 12 / 100, n * 34 / 100, n * 74 / 100, max(2, n / 256)),
        ]

        let lavaX0 = n * 24 / 100, lavaX1 = n * 40 / 100
        let lavaY0 = n * 84 / 100, lavaY1 = floorY
        let oilX0  = n * 60 / 100, oilX1  = n * 78 / 100
        let oilY0  = n * 62 / 100, oilY1  = n * 68 / 100
        let fireX0 = n * 62 / 100, fireX1 = n * 66 / 100
        let fireY0 = n * 69 / 100, fireY1 = n * 72 / 100
        let plantX0 = n * 84 / 100, plantX1 = n * 94 / 100
        let plantY0 = floorY - max(2, n / 64), plantY1 = floorY

        let isSoup = isMixed

        DispatchQueue.concurrentPerform(iterations: n) { iy in
            let rowBase = (iy + halo) * stride + halo
            let uy = UInt32(iy)

            for ix in 0..<n {
                var mat: Int32 = GR_EMPTY

                if iy >= floorY {
                    mat = GR_STONE
                } else if ix >= dividerX && ix < dividerX + dividerW && iy >= dividerY0 {
                    mat = GR_STONE
                } else {
                    var onLedge = false
                    for l in ledges where ix >= l.x0 && ix < l.x1 && iy >= l.y0 && iy < l.y0 + l.h {
                        onLedge = true
                        break
                    }
                    if onLedge {
                        mat = GR_STONE
                    } else if isSoup && ix >= plantX0 && ix < plantX1
                                     && iy >= plantY0 && iy < plantY1 {
                        mat = GR_PLANT
                    } else if isSoup && ix >= lavaX0 && ix < lavaX1
                                     && iy >= lavaY0 && iy < lavaY1 {
                        mat = GR_LAVA
                    } else if isSoup && ix >= oilX0 && ix < oilX1
                                     && iy >= oilY0 && iy < oilY1 {
                        mat = GR_OIL
                    } else if isSoup && ix >= fireX0 && ix < fireX1
                                     && iy >= fireY0 && iy < fireY1 {
                        mat = GR_FIRE
                    } else if ix >= waterX0 && ix < waterX1 && iy >= waterY0 && iy < floorY {
                        mat = GR_WATER
                    } else if ix >= slabX0 && ix < slabX1 && iy >= slabY0 && iy < slabY1 {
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

                var regA: UInt8 = 0
                var flags: UInt8 = 0
                if mat != GR_EMPTY {
                    let h = hash3(UInt32(ix), uy, seed)
                    regA = UInt8(truncatingIfNeeded: h >> 7)
                    if (h & 0x40) != 0 { flags = UInt8(truncatingIfNeeded: GR_F_FLOW) }
                }
                base[rowBase + ix] = Cell.pack(material: mat, regA: regA, regB: 0, flags: flags)
            }
        }
    }

    // -----------------------------------------------------------------------
    //  soup -- 92% occupancy, nine materials, no free space to relax into.
    //  Written in parallel because it is the whole grid and it is the scene the
    //  bench uses at 4096 for the worst case.
    // -----------------------------------------------------------------------

    /// Cumulative weights in permille of the OCCUPIED cells. Sand and water
    /// dominate so the scene is mostly a granular/liquid contention test; the
    /// rest are present in enough quantity that every reaction row fires within
    /// a few steps.
    ///
    /// ASH IS DELIBERATELY NOT SEEDED HERE, and it is not an oversight. Ash is
    /// a PRODUCT -- the thing smoke becomes -- and soup grows 3866 cells of it
    /// on its own inside 1500 steps from the smoke and fire it does seed, so
    /// the melt row and the ash ladder are both exercised without a weight.
    /// Adding one would change every recorded soup number (the bench baseline,
    /// the 17900-cell sand figure the strong conservation test quotes) to buy
    /// coverage the scene already has.
    private static let soupTable: [(cum: UInt32, mat: Int32)] = [
        (300, GR_SAND), (580, GR_WATER), (700, GR_OIL), (780, GR_STONE),
        (860, GR_LAVA), (910, GR_PLANT), (940, GR_FIRE), (970, GR_SMOKE),
        (1000, GR_STEAM),
    ]

    private static func soup(_ c: Canvas) {
        let n = c.n, halo = c.halo, stride = c.stride, seed = c.seed
        let p = c.p
        let table = soupTable
        DispatchQueue.concurrentPerform(iterations: n) { y in
            let row = (y + halo) * stride + halo
            for x in 0..<n {
                let h = hash3(UInt32(truncatingIfNeeded: x),
                              UInt32(truncatingIfNeeded: y), seed &+ 0x5007)
                var mat: Int32 = GR_EMPTY
                if (h % 100) < 92 {
                    let pick = (h >> 9) % 1000
                    mat = table.first(where: { pick < $0.cum })?.mat ?? GR_SAND
                }
                p[row + x] = Canvas.cell(mat, x, y, seed)
            }
        }
    }

    // -----------------------------------------------------------------------
    //  pile -- the repose instrument.
    //
    //  A full-width stone shelf with ONE small hole, a sand reservoir sitting on
    //  it, and a long drop to a flat floor. The hole makes the sand arrive as a
    //  stream from a point source, which is what produces a cone with a
    //  well-defined slope instead of a collapsed block.
    // -----------------------------------------------------------------------

    private static func pile(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let shelf = SceneKind.pileShelf(n)
        let shelfY = shelf.y, shelfH = shelf.h
        c.rect(0, shelfY, n, shelfY + shelfH, GR_STONE)

        // One aperture, centred. Small enough to be a point source, wide enough
        // that the reservoir drains inside a few thousand steps.
        let holeW = max(3, n / 128)
        let holeX = (n - holeW) / 2
        c.rect(holeX, shelfY, holeX + holeW, shelfY + shelfH, GR_EMPTY)

        // The reservoir: TALL AND NARROW. A wide flat layer on a flat shelf
        // arrests -- once the crater around the hole reaches the angle of
        // repose the sand stops feeding, and whatever is outside that crater
        // never drains. Keeping the reservoir barely wider than its own repose
        // crater puts ~90% of the sand on the floor instead of leaving it
        // stranded up top.
        let resW  = max(6, n * 12 / 100)
        let resX0 = (n - resW) / 2
        let resH  = max(8, n * 30 / 100)
        let wall  = SceneKind.wallThickness(n)
        c.rect(resX0 - wall, shelfY - resH, resX0, shelfY, GR_STONE)
        c.rect(resX0 + resW, shelfY - resH, resX0 + resW + wall, shelfY, GR_STONE)
        c.rect(resX0, shelfY - resH, resX0 + resW, shelfY, GR_SAND)
    }

    // -----------------------------------------------------------------------
    //  tank -- levelling and quiescence. All the water starts in the LEFT third
    //  of the basin, so a scheme that cannot transport laterally fails visibly.
    // -----------------------------------------------------------------------

    private static func tank(_ c: Canvas, _ fill: Int32) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let b = SceneKind.tankBasin(n)
        let basinTop = SceneKind.tankBasinTop(n)

        c.rect(b.x0 - wall, basinTop, b.x0, floorY, GR_STONE)
        c.rect(b.x1, basinTop, b.x1 + wall, floorY, GR_STONE)

        // 55% of the basin's volume, all of it stacked in the left third.
        let basinH = floorY - basinTop
        let volume = (b.x1 - b.x0) * basinH * 55 / 100
        let loadW  = max(1, (b.x1 - b.x0) / 3)
        let loadH  = min(basinH, volume / loadW)
        c.rect(b.x0, floorY - loadH, b.x0 + loadW, floorY, fill)
    }

    // -----------------------------------------------------------------------
    //  vessel -- the leak probe. See the doc comment on manhattanRing.
    // -----------------------------------------------------------------------

    private static func vessel(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let cx = n / 2, cy = n / 2
        let r = max(8, n * 35 / 100)
        c.manhattanRing(cx: cx, cy: cy, r: r, GR_STONE)

        // Three non-reacting mobile materials, loaded in the WRONG density
        // order so they churn against the walls for the whole run instead of
        // settling in twenty steps and sitting still.
        //   band 1 (top)    sand   -- densest, has to fall through everything
        //   band 2 (middle) oil    -- lightest, has to rise through everything
        //   band 3 (bottom) water
        let inner = r - 2
        let top   = cy - inner
        let h     = 2 * inner
        c.manhattanFill(cx: cx, cy: cy, rInner: inner,
                        y0: top + h * 20 / 100, y1: top + h * 45 / 100, GR_SAND)
        c.manhattanFill(cx: cx, cy: cy, rInner: inner,
                        y0: top + h * 45 / 100, y1: top + h * 70 / 100, GR_OIL)
        c.manhattanFill(cx: cx, cy: cy, rInner: inner,
                        y0: top + h * 70 / 100, y1: top + h,            GR_WATER)
    }

    // -----------------------------------------------------------------------
    //  layers -- density ordering, loaded inverted.
    // -----------------------------------------------------------------------

    private static func layers(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 10 / 100
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)

        let ix0 = bx0 + wall, ix1 = bx1 - wall
        let innerH = floorY - boxTop
        let band = innerH / 5

        // INVERTED on purpose: sand on top, water in the middle, oil at the
        // bottom. Correct behaviour is a full inversion of this stack.
        c.rect(ix0, floorY - band,     ix1, floorY,             GR_OIL)
        c.rect(ix0, floorY - 2 * band, ix1, floorY - band,      GR_WATER)
        c.rect(ix0, floorY - 3 * band, ix1, floorY - 2 * band,  GR_SAND)
    }

    // -----------------------------------------------------------------------
    //  lavawater -- the quench reaction.
    // -----------------------------------------------------------------------

    private static func lavawater(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 8 / 100
        // Lidded: steam is a riser and would otherwise leave the measured
        // region entirely, which makes "steam returns to water" untestable.
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)

        let ix0 = bx0 + wall, ix1 = bx1 - wall
        let poolH = (floorY - boxTop) * 45 / 100
        c.rect(ix0, floorY - poolH, ix1, floorY, GR_WATER)

        // A lava blob suspended above the pool. It arrives as a falling body,
        // so the first contact is lava-into-water (the tag row) and the later
        // contacts are water-onto-lava (the specific row): both rows fire.
        let cx = (ix0 + ix1) / 2
        let r = max(4, n * 9 / 100)
        c.disc(cx: cx, cy: floorY - poolH - 2 * r, r: r, GR_LAVA)
    }

    // -----------------------------------------------------------------------
    //  lavaash -- THE MELT BACK-EDGE, and the instrument that fits its rate.
    //
    //  WHY IT EXISTS. Materials.h has said twice, for two different rows, that
    //  the most valuable thing the scenes owner could add is a scene that puts
    //  LAVA in contact with something it reacts with other than water --
    //  because without one, a probability on such a row cannot be fitted and
    //  has to be pinned to a family ratio and labelled UNEXERCISED. The melt
    //  row (LAVA + GR_TAG_MELTABLE -> LAVA, PRD_PARITY item 3) is exactly that
    //  shape, and neither `mixed` nor `soup` brings the two together reliably:
    //  measured, `mixed` holds ash at a flat 205 cells from step 1000 to step
    //  3000 with lava 40 cells away, and in `soup` the lava is quenched by
    //  water down to 30 cells inside 500 steps before much ash exists.
    //
    //  So: a bed of ASH on the floor, and a lava blob dropped into the middle
    //  of it. No water anywhere, so the quench row cannot fire and the ONLY
    //  reaction in the scene is the melt pair. The lava count is then a direct
    //  read of the melt rate: it can only go up, and only by melting ash.
    //
    //  IT IS AN INSTRUMENT SCENE, like `tankoil`. It is not a nice thing to
    //  look at and it is not meant to be.
    // -----------------------------------------------------------------------

    private static func lavaash(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 8 / 100
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)

        let ix0 = bx0 + wall, ix1 = bx1 - wall
        let bedH = (floorY - boxTop) * 45 / 100
        c.rect(ix0, floorY - bedH, ix1, floorY, GR_ASH)

        // The blob arrives as a falling body, exactly as in `lavawater`, so
        // both directions of the pair are exercised: lava-into-ash on the way
        // down (lava is the stuck mover once it grounds) and ash-onto-lava
        // afterwards (a grain resting on the melt is the stuck one).
        let cx = (ix0 + ix1) / 2
        let r = max(4, n * 9 / 100)
        c.disc(cx: cx, cy: floorY - bedH - 2 * r, r: r, GR_LAVA)
    }

    // -----------------------------------------------------------------------
    //  oilfire -- spread and burnout, with HEADROOM over the pool.
    //
    //  THE POOL IS A POOL, NOT A FULL BOX, AND THAT IS THE WHOLE POINT OF THIS
    //  SCENE'S SHAPE. It used to fill the chamber to the underside of the lid.
    //  That made a good ignition story and a useless picture: 175 x 186 = 32550
    //  interior cells holding 32534 oil, so the box was 99.95 % fuel, and since
    //  combustion is 1:1 (PRD_PARITY item 3) the burn produced ~32500 smoke
    //  cells in a 32550-cell sealed box. A gas in a box that full never has a
    //  free rung of ANY kind, so it never reaches the dispersion scan, the
    //  wander byte, the momentum bits or the diagonals -- and PLUME read
    //  fill=0.9921 span_fill=0.9937 widest_row=175 at step 220, i.e. the smoke
    //  was exactly the silhouette of the oil it replaced. PRD_PARITY item 5
    //  names that picture as its worse example and GAPS.md D9 established that
    //  NOTHING in the gas ladder can fix it, because the arithmetic of a full
    //  box denies the ladder its input. D9's remedy (a) is this edit.
    //
    //  THE POOL DEPTH IS SET BY A RATIO, NOT BY EYE, and the ratio is stated
    //  before the picture is looked at. Combustion is 1:1, so a pool of P cells
    //  makes at most P cells of smoke, and the smoke lifetime (230 steps)
    //  outlasts the burn, so essentially all of it exists at once. If the free
    //  space above the pool is H, the densest the chamber can ever get is
    //  P / (P + H). THE POOL TAKES THE BOTTOM QUARTER OF THE CHAMBER, i.e.
    //  H = 3P and that bound is 0.25 -- three times as much room as there is
    //  fuel. Swept over H = 5P / 3P / 2P (pool 1/6, 1/4, 1/3 of the chamber),
    //  PLUME at step 220 reads span_fill 0.3443 / 0.4057 / 0.4635 and
    //  widest_row 78 / 93 / 105, so the relation predicts the picture
    //  monotonically and 3P is the value that keeps the fire front large enough
    //  to remain the fitting instrument for PRD_PARITY items 3 and 4 (peak fire
    //  151 / 241 / 323 cells) while the gas still reads as a plume.
    //
    //  IGNITION STILL HAS TO BE A FAILED MOVE (PRINCIPLES 5), AND WITH A FREE
    //  SURFACE THE STUCK PARTNER IS THE OIL, NOT THE FIRE. The old scene worked
    //  the other way: fire packed against the lid could not rise, so it probed
    //  and the (FIRE, FLAMMABLE) row fired. A fire cell resting on an open pool
    //  rises away immediately and never probes at all. What lights this pool is
    //  the OTHER half of that pair -- (FLAMMABLE, FIRE) -- because a surface oil
    //  cell IS stuck: down and both down-diagonals are its own equal-density
    //  material, both laterals likewise, and up is not a rung for a faller. It
    //  probes on every step, and the ignition block gives it two or three FIRE
    //  neighbours, which the clustering column (255) turns into certainty.
    //  THIS IS WHY BOTH DIRECTIONS OF A CONTACT PAIR EXIST -- Materials.h says
    //  so in the abstract; this scene is the concrete case.
    //
    //  If this scene reports no spread, that is a statement about the TABLE
    //  (fire's density relative to its fuel, and the (FLAMMABLE, FIRE) row's
    //  p and clustering), not about the scene.
    // -----------------------------------------------------------------------

    private static func oilfire(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 25 / 100
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)

        let ix0 = bx0 + wall, ix1 = bx1 - wall
        let iy0 = boxTop + wall

        // THE POSITIVE CONTROL FOR THIS SCENE'S OWN SHAPE. `GR_OILFIRE_FULL=1`
        // restores the pre-headroom geometry exactly -- pool to the underside
        // of the lid, ignition packed against it -- so scenes-regress.sh can
        // WATCH the plume bands below fail instead of taking a past agent's
        // word that they can. Read once, at construction; with the variable
        // unset this is the shipped scene bit for bit.
        let full = (ProcessInfo.processInfo.environment["GR_OILFIRE_FULL"] ?? "0") != "0"

        // The pool fills the bottom QUARTER of the chamber; the rest is
        // headroom for the gas the burn makes.
        let chamberH = floorY - iy0
        let poolH = full ? chamberH : max(4, chamberH / 4)
        let oilTop = floorY - poolH
        c.rect(ix0, oilTop, ix1, floorY, GR_OIL)

        // One ignition block at the far left, RESTING ON the oil surface --
        // or, under the control, packed against the lid as it used to be.
        let ig = max(2, n / 64)
        if full {
            c.rect(ix0, iy0, ix0 + ig, iy0 + ig, GR_FIRE)
        } else {
            c.rect(ix0, oilTop - ig, ix0 + ig, oilTop, GR_FIRE)
        }
    }

    // -----------------------------------------------------------------------
    //  thermal -- the first scene with a THERMAL phase boundary (docs/HEAT.md).
    //
    //  Two sealed compartments split by a stone divider. Left: a LAVA pool.
    //  Right: a WATER pool holding a block of ICE authored at 253 K (a freezer).
    //  A METAL bar runs from the middle of the lava, through the divider, into
    //  the water. Lava and water never touch, so NO CONTACT ROW CAN FIRE and
    //  every change of material in this scene is a gThermal transition:
    //
    //      heat crosses the bar  -> water at its tip boils     (WATER -> STEAM)
    //      steam that cools      -> rains back on its timer    (STEAM -> WATER)
    //      the ice warms         -> melts at its faces         (ICE   -> WATER)
    //      the water beside it   -> may freeze first           (WATER -> ICE)
    //      the lava's surface    -> crusts                     (LAVA  -> STONE)
    //
    //  WHICH IS WHAT MAKES IT AN INSTRUMENT. With no contact rows the scene has
    //  exact invariants a per-step fold can hold it to: METAL and EMPTY never
    //  move; WATER+ICE+STEAM is constant (a transition is 1:1); LAVA+STONE is
    //  constant. And under GR_SURFACE=0 the temperature sum is exactly constant,
    //  because a transition keeps T and no reaction authors a `born` product.
    //  Those are the STRONG checks the symmetric create/destroy hazard of
    //  TPT_ARCHITECTURE A.1.5 needs, run on a boundary where both directions
    //  (freeze and melt) are live. scenes-regress.sh holds it to them.
    // -----------------------------------------------------------------------

    private static func thermal(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 8 / 100, bx1 = n * 92 / 100
        let boxTop = n * 30 / 100
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)
        let ix0 = bx0 + wall, ix1 = bx1 - wall

        // The divider runs floor to lid: two sealed compartments.
        let dx0 = n * 42 / 100, dx1 = dx0 + wall
        c.rect(dx0, boxTop, dx1, floorY, GR_STONE)

        let poolH = (floorY - boxTop) * 45 / 100
        c.rect(ix0, floorY - poolH, dx0, floorY, GR_LAVA)
        c.rect(dx1, floorY - poolH, ix1, floorY, GR_WATER)

        // The bar, painted last so it replaces the divider where it crosses:
        // metal is static and not displaceable, so the seal holds.
        let barH = max(2, n / 64)
        let by = floorY - poolH / 2 - barH / 2
        let barX0 = (ix0 + dx0) / 2
        let barX1 = dx1 + (ix1 - dx1) / 4
        c.rect(barX0, by, barX1, by + barH, GR_METAL)

        // The ice: a block at the far end of the water, its top proud of the
        // surface so one face is exposed to the (ambient) air as well.
        let iceW = max(4, (ix1 - dx1) / 4)
        let icx1 = ix1 - (ix1 - dx1) / 10
        let icy0 = floorY - poolH - iceW / 4
        c.rect(icx1 - iceW, icy0, icx1, icy0 + iceW, GR_ICE)
    }

    // -----------------------------------------------------------------------
    //  garden -- growth and burning.
    // -----------------------------------------------------------------------

    private static func garden(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 20 / 100
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)

        let ix0 = bx0 + wall, ix1 = bx1 - wall
        let w = ix1 - ix0
        let bedTop = floorY - max(4, (floorY - boxTop) * 35 / 100)

        // Plant bed in the middle half of the box, standing on the floor.
        let pX0 = ix0 + w / 4, pX1 = ix1 - w / 4
        c.rect(pX0, bedTop, pX1, floorY, GR_PLANT)

        // Water reservoir on the LEFT, resting directly against the bed so
        // growth (when it exists) has a wet face from step 0.
        c.rect(ix0, bedTop, pX0, floorY, GR_WATER)

        // Ignition BURIED IN the far end of the bed, not resting beside it.
        // A reaction is a failed move: fire that can rise does not probe its
        // neighbours at all. PLANT is static and NOT displaceable, so a fire
        // cell walled in by plant on every side has every rung refused and is
        // forced to probe -- which is the condition the (FIRE, FLAMMABLE) row
        // keys on. Fire parked in the open air beside the bed would simply
        // float away without ever igniting anything.
        let ig = max(2, n / 64)
        c.rect(pX1 - 2 * ig, bedTop + ig, pX1 - ig, bedTop + 2 * ig, GR_FIRE)
    }

    // -----------------------------------------------------------------------
    //  burst -- THE SCENE THE MEDIUM'S OWN ACCEPTANCE TEST NEEDS.
    //
    //  WHY IT EXISTS. PRD_PARITY item 6 states its visual test as two dumps
    //  either side of a reaction in which "matter several cells away has
    //  visibly moved outward", and names the WRONG picture as "only the cells
    //  directly adjacent to the reaction site changed". The item named
    //  `lavawater` as the scene to run it on, and `lavawater` CANNOT SHOW IT:
    //  its water chamber is packed solid to the brim, and a cell whose
    //  neighbours are all its own material has no legal move under any ladder
    //  ordering. The medium reorders rungs and adds one; it cannot manufacture
    //  a destination inside a solid block. An independent verifier re-rendered
    //  those two dumps and failed the item on exactly that. This scene is the
    //  repair: a geometry in which the shove is LEGIBLE, and -- the harder
    //  half -- in which the dump PROVES the shove is the medium's.
    //
    //  THE SHAPE. A stone chamber standing on the floor, deep and narrow, open
    //  at the top. Water in the bottom of it, lava filling the rest. A SAND
    //  BED lies over the whole floor and over the chamber's mouth, with a FLAT
    //  FREE SURFACE wall to wall and open air above it. The quench in the
    //  chamber is the burst; the mouth is its nozzle; the bed is what gets
    //  thrown.
    //
    //  FOUR THINGS IT IS BUILT TO MAKE TRUE, and each cost a rejected design.
    //
    //  1. A FREE POWDER SURFACE IN OPEN AIR. The against-gravity rung is
    //     offered only into a cell `pc_can_enter` already admits, and a grain
    //     buried in its own kind is refused by equal density. ONLY A FREE
    //     SURFACE CAN BE THROWN AT ALL, so the bed has nothing above it.
    //
    //  2. A LOCALISED SOURCE, so there is a NEAR and a FAR. The chamber is
    //     under the MIDDLE, about a third of the bed's width. The bed spans
    //     wall to wall at one level, so the same material at the same height
    //     exists over the mouth and sixty cells away from it, and the only
    //     difference between them is distance.
    //
    //  3. A STARTING STATE THAT DOES NOT MOVE ON ITS OWN. The bed is flat and
    //     full-width, so no grain has a rung: nothing below it, nothing
    //     diagonally below it, and nowhere worth going sideways. Over the
    //     mouth it rests on LAVA, which outranks sand, so it cannot sink in
    //     either. Whatever the dump shows moving was moved.
    //
    //  4. AND THE ONE THAT DECIDES THE ARGUMENT: SAND CANNOT RISE ON ITS OWN.
    //     Sand is a FALLER, and a faller's ladder -- straight down, the two
    //     down-diagonals, the laterals and the lateral hops -- HAS NO RUNG
    //     THAT DECREASES ITS y. It can be carried up only as the passive half
    //     of a swap, and only two things can swap it upward: a DENSER FALLER
    //     sinking through it, or a RISER ascending into it. A riser ascending
    //     into sand carries the sand DOWN, not up, so gases are harmless here
    //     -- the steam this scene makes cannot lift a grain. That leaves
    //     denser fallers, and the only material in the table denser than sand
    //     is LAVA, which is why the lava is sealed in a chamber UNDER the bed
    //     and never above it. Sand is also THE ONLY MATERIAL ON NO REACTION
    //     ROW, so no sand can be created either.
    //
    //     Therefore: A SINGLE SAND CELL ABOVE THE BED'S STARTING SURFACE IS
    //     NOT EVIDENCE OF THE MEDIUM, IT IS PROOF OF IT. The count is
    //     identically zero under GR_MEDIUM=0 for structural reasons, not
    //     statistical ones, and that is what THROW in Measure.swift reports --
    //     per distance ring, which is the displacement gradient the item asks
    //     for, measured on MATTER rather than on the field.
    //
    //  DESIGNS THAT WERE TRIED AND REJECTED, so the next author does not spend
    //  the afternoon again:
    //    * A LAVA BLOB DROPPED INTO A BED (the `lavaash` shape) is
    //      disqualified by 4: measured, `lavaash` raises its topmost ash cell
    //      from row 148 to row 106 by step 200 WITH THE MEDIUM SWITCHED OFF,
    //      because every sinking swap lifts a grain.
    //    * A MELT-ONLY SOURCE (lava slab under an ash bed, no water, no gas)
    //      gives a perfectly frozen control and A SOURCE TOO WEAK TO SEE: the
    //      melt row fires at 4/255 per contact, so a 48-cell interface is
    //      under one reaction per step, the peak wanders, and the bed's top
    //      cell moved three rows in 200 steps.
    //    * A MATTER-TIGHT, PRESSURE-TRANSPARENT MEMBRANE over the chamber
    //      DOES NOT EXIST at GR_F_SOLID = 4. Matter-tightness forces the wall
    //      to be 8-connected, which is one cell per column, which is four
    //      cells in a 4x4 block, which is exactly the obstruction threshold.
    //      Any wall that stops sand also stops the field.
    //
    //  NOT A PRETTY SCENE AND NOT MEANT TO BE. It is an instrument, like
    //  `tankoil` and `lavaash`.
    // -----------------------------------------------------------------------

    private static func burst(_ c: Canvas) {
        let n = c.n
        c.clearInterior()

        let floorH = SceneKind.floorHeight(n)
        let floorY = n - floorH
        c.rect(0, floorY, n, n, GR_STONE)

        let wall = SceneKind.wallThickness(n)
        let bx0 = n * 15 / 100, bx1 = n * 85 / 100
        let boxTop = n * 8 / 100
        // Lidded, like every other chamber scene: a thrown grain has to come
        // back down inside the measured region.
        c.rect(bx0, boxTop, bx0 + wall, floorY, GR_STONE)
        c.rect(bx1 - wall, boxTop, bx1, floorY, GR_STONE)
        c.rect(bx0, boxTop, bx1, boxTop + wall, GR_STONE)

        let g = SceneKind.burstColumn(n)

        // The bed first, wall to wall, floor to its flat top.
        c.rect(g.ix0, g.bedTop, g.ix1, floorY, GR_SAND)

        // The fuel column, punched through the middle of it down to the floor.
        c.rect(g.fx0, g.fuelTop, g.fx1, floorY, GR_PLANT)

        // The fuse: one ignition block at the BOTTOM of the column. Buried in
        // plant on every side, which is the condition the (FIRE, FLAMMABLE)
        // row keys on -- a reaction is a failed move, so a flame with anywhere
        // to go never probes its neighbours. Lighting the bottom is also what
        // sets the TIMING: the front has to climb the column before it is
        // under the bed, which is why nothing is thrown before step 38.
        let mid = (g.fx0 + g.fx1) / 2
        c.rect(mid - g.ig / 2, floorY - g.ig - 2,
               mid + g.ig / 2, floorY - 2, GR_FIRE)
    }
}
