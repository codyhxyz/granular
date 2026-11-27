//
//  Field.metal -- THE MEDIUM. A coarse fixed-point pressure/velocity field.
//
//  ##########################################################################
//  ##  THE PASS-ORDERING CONSTRAINT. READ THIS BEFORE THE FIRST LINE OF    ##
//  ##  CODE BELOW, BECAUSE IT WAS WRITTEN BEFORE THE FIRST LINE OF CODE    ##
//  ##  BELOW.                                                              ##
//  ##                                                                      ##
//  ##  THE FIELD ADVANCE RUNS STRICTLY AFTER COMMIT AND STRICTLY BEFORE    ##
//  ##  THE NEXT PROPOSE, IN THE SAME SERIAL ENCODER, NEVER INTERLEAVED     ##
//  ##  WITH EITHER.                                                        ##
//  ##########################################################################
//
//  Why that sentence is the one silent bug this file can introduce. Propose and
//  commit BOTH evaluate the move ordering -- L1 in ProposeCommit.metal requires
//  "a strict total order evaluated identically by both threads", and the two
//  threads never communicate, they just evaluate the same pure function over the
//  same immutable inputs. The moment the field is an input to that function, the
//  field is part of "the same immutable inputs". A field that changed between
//  propose and commit would produce NO VISUAL ARTIFACT AND NO IMMEDIATE ERROR:
//  its only symptoms are an eventual mass discrepancy, or a hash that diverges
//  under a different threadgroup shape or batch size, weeks later, in somebody
//  else's pass. So the schedule is:
//
//      propose  ->  commit  ->  field_reduce  ->  field_advance  ->  propose ...
//
//  and it is enforced by Scheme.swift's pass list plus Metal's implicit
//  inter-dispatch barrier on a .serial MTLComputeCommandEncoder. Both field
//  passes come after the grid swap, so buffer(0) is the world commit just wrote
//  and the intent buffer still holds the step that produced it (nothing clears
//  intent until the next propose -- see "THINGS A FUTURE EDIT MUST NOT BREAK").
//
//  As it stands, commit reads no field at all: the field's whole influence is
//  the one intent byte propose already wrote. That is a second, independent
//  reason the two passes cannot disagree -- but it is NOT the reason to rely on,
//  because it is one edit away from being false, and the edit that falsifies it
//  will look harmless. The schedule is the guarantee.
//
//  ---------------------------------------------------------------------------
//  WHAT THIS IS, AND -- MORE IMPORTANTLY -- WHAT IT IS NOT
//  ---------------------------------------------------------------------------
//  THIS IS NOT INCOMPRESSIBLE FLOW. There is ONE Jacobi-style divergence
//  relaxation per step. Not a solve to convergence, not a multigrid V-cycle, not
//  a projection: one sweep. What comes out is a LOCALLY-RELAXED SCALAR that
//  behaves qualitatively like pressure over a few cells and does not conserve
//  anything. That is stated plainly because the alternative -- calling it a
//  pressure solve -- would invite somebody to trust it for something it cannot
//  do. It suffices because the product here is DISTURBANCE, not accuracy: a
//  channel that carries "something happened over there" across the scene at
//  four cells per step, which is 4x the automaton's own information speed.
//
//  IT DOES NOT LEVEL WATER AND MUST NEVER BE REACHED FOR TO DO SO. TPT liquids
//  generate no hydrostatic pressure at all; `interiorMobile` is what makes a
//  body of liquid slump and level. Nothing in this file is a hydrostatic term:
//  gravity does not appear here, and a still body of water produces exactly zero
//  source, so a settled pond has a field of exactly zero.
//
//  ---------------------------------------------------------------------------
//  THE THREE STAGES, IN ORDER, ALL IN Q8 FIXED POINT
//  ---------------------------------------------------------------------------
//  1. SEMI-LAGRANGIAN ADVECT, WITH THE BACKTRACE CLAMPED TO +/-1 FIELD CELL.
//     One clamp buys three separate things and that is why it is a clamp rather
//     than a CFL check: it bounds the read footprint to a STATIC 3x3 (so the
//     kernel has no data-dependent addressing at all), it enforces the CFL
//     condition unconditionally, and it IS the one-field-cell-per-step
//     propagation speed that is the product feature. The bilinear sample is
//     written out by hand in integers -- see GranularShaderTypes.h for why a
//     hardware sampler is a cross-device determinism hazard.
//
//  2. ONE JACOBI-STYLE DIVERGENCE RELAXATION. p moves a fraction of the way
//     toward its four neighbours' mean, minus the divergence of the advected
//     velocity, plus this step's source. A STATIC field cell (>= GR_F_SOLID of
//     its 16 world cells are static matter) is a wall: it holds zero and it
//     REFLECTS -- a neighbour reads its own p in the wall's place, which is a
//     no-flux boundary, and it is what puts an obstruction shadow behind a stone
//     wall instead of letting pressure diffuse through it.
//
//  3. v' = v - k*grad(p), THEN DAMP. Velocity into a wall is zeroed, so the
//     medium does not advect itself through rock. The damp is what makes the
//     field a transient: with the source gone it decays geometrically and the
//     world returns bit-for-bit to the pre-medium engine.
//
//  ---------------------------------------------------------------------------
//  THE SOURCE, AND WHY IT COMES OUT OF THE INTENT BUFFER
//  ---------------------------------------------------------------------------
//  The source is the count of GR_K_REACT intent bytes in the field cell's own
//  16 world cells. A REACT code is emitted exactly where a move FAILED and a
//  reaction row fired (PRINCIPLES 5) -- i.e. at a site where matter is changing
//  identity. Steam boiling off a lava/water contact, oil igniting, a flame
//  taking a plant: those are the moments a real medium gets shoved, and they are
//  precisely the cells the reaction machinery has already found for free.
//
//  IT IS A DISTURBANCE MODEL, NOT CHEMISTRY, and the cheapness is deliberate:
//  every reaction contributes the SAME quantum, whether or not its products are
//  actually a gas. Grading it per row would be a dimensional number with no
//  instrument in this repository to fit it against (PRINCIPLES 12), and the
//  thing being bought -- "the scene reacts to the reaction" -- does not need it.
//
//  THREE PROPERTIES OF THAT CHOICE ARE LOAD-BEARING:
//    * IT IS A RATE, NOT A LEVEL. A chamber that fills with smoke does not stay
//      pressurised; only the burning front is a source. So the field decays to
//      zero whenever the chemistry stops.
//    * IT IS ZERO IN EVERY INERT SCENE. No reaction row can fire in `default`,
//      `pile`, `tank`, `tankoil`, `layers` or `vessel`, so their field is
//      identically zero at every step and their bias byte is identically zero,
//      so those scenes are BIT-IDENTICAL to the pre-medium engine -- verified,
//      mathash and bytehash, over 600 steps at two seeds.
//    * IT COSTS COMMIT NOTHING. The intent buffer is a pure function of `src`
//      and is still live after commit, so no pass had to grow an output.
//
//  ---------------------------------------------------------------------------
//  THE REDUCTIONS ARE GATHERS, NOT SCATTERS
//  ---------------------------------------------------------------------------
//  Both 16:1 summaries -- the obstruction map and the divergence source -- are
//  computed by ONE THREAD PER FIELD CELL READING ITS OWN 16 WORLD CELLS IN FIXED
//  INDEX ORDER and summing in integers. No atomics, no cross-lane ops, no
//  scatter, and therefore nothing whose result depends on thread order.
//
//  THEY ARE FOLDED INTO ONE PASS, and that is a budget decision, not tidiness:
//  the reduction reads 16 x 4 bytes of grid and 16 x 1 byte of intent per field
//  cell, which is A FULL SWEEP OF BOTH BUFFERS, and it is the single largest
//  cost item here -- LARGER THAN THE FIELD ADVANCE ITSELF, which touches 1/16th
//  as much memory and is 5x cheaper. Two separate reduction passes would have
//  cost the larger number twice.
//
//  --per-pass at 2048^2 --batch 8 on `soup`, three rounds, attributes:
//
//      pass            ms/step
//      propose_step    2.466  2.467  2.476
//      commit_step     1.690  1.690  1.684
//      field_reduce    0.182  0.178  0.188
//      field_advance   0.033  0.033  0.033
//
//  READ THAT TABLE AS A SPLIT, NOT AS A TOTAL. --per-pass gives every pass its
//  own encoder, so it charges each one a fixed overhead; the four numbers sum to
//  4.37 ms while the same build's ordinary --bench total is 4.09. The end-to-end
//  alternated number under WHAT THIS COSTS is the one to quote.
//
//  The advance is a separate dispatch from the reduce for one reason only: the
//  Jacobi stencil and the wall test need the reduction of the FOUR NEIGHBOURS,
//  which is cross-field-cell data, and recomputing a neighbour's gather inline
//  would be five times the work of the pass it saves.
//
//  ---------------------------------------------------------------------------
//  WHAT THIS COSTS, MEASURED
//  ---------------------------------------------------------------------------
//  --bench --size 2048 --steps 150 --batch 8, alternated round for round against
//  a build of the commit immediately before this one so machine drift cancels,
//  min of six each:
//
//      scene     before     after      delta
//      soup      3.8439 ms  4.0860 ms  +6.3%   260 -> 245 steps/s
//      default   2.0803 ms  2.2739 ms  +9.3%   481 -> 440 steps/s
//      tank      1.2034 ms  1.3835 ms  +15.0%  831 -> 723 steps/s
//      oilfire   1.2446 ms  1.4319 ms  +15.0%  804 -> 698 steps/s
//
//  +0.242 ms on the worst scene in the repository, against the PRD's ~+0.2 ms
//  estimate, and 245 steps/s against PRD_PARITY item 6's requirement of 240 and
//  PRD criterion 11's requirement of 60. THAT 245 WAS OVERSTATED AND AN
//  INDEPENDENT VERIFIER RE-MEASURED IT AT 241.6 steps/s BEST-OF-SIX on the same
//  tree -- a 0.67% margin over the requirement, not 1.9%. Quote 241.6. The
//  repair above then costs a further ~+0.06 ms in `propose` and ~+0.05 ms in
//  `commit` (--per-pass, alternated against a build of the commit before it),
//  and NOTHING in either field pass -- field_reduce and field_advance are
//  untouched by it and read 0.184-0.204 and 0.033-0.035 ms in both builds. THE COST IS FLAT IN CELLS AND NOT IN
//  ACTIVITY -- it is the same 0.18-0.24 ms on every scene, because the reduction
//  sweeps the world whether or not anything is happening in it. That is why the
//  PERCENTAGE is worst on the cheapest scenes and why `soup`, the scene the
//  budget is stated on, absorbs it best.
//
//  THE VECTOR GATHER IS 0.13 ms OF THAT DELTA. The first working version read
//  the sixteen cells and sixteen intent bytes one at a time; alternated against
//  the same baseline in the same session it cost +0.374 ms on soup, against
//  +0.245 ms for the four-uint4-plus-four-uint form that shipped. (--per-pass
//  attributes ~0.18 ms to field_reduce in BOTH, which is per-encoder overhead
//  swamping the pass; that is why the end-to-end number is the one recorded.)
//
//  ---------------------------------------------------------------------------
//  THE REPAIR: WHAT AN INDEPENDENT VERIFIER FAILED, AND WHAT CHANGED
//  ---------------------------------------------------------------------------
//  The first version of this item SHIPPED WITH ITS OWN VISUAL TEST FAILING and
//  said so. The item asks for two dumps either side of a reaction in which
//  "matter several cells away has visibly moved outward", and names the WRONG
//  picture as "only the cells at the reaction site changed". A verifier
//  re-rendered the two mandated `lavawater` dumps and got the wrong picture
//  verbatim: rows 10-16, the whole water body, character-for-character
//  IDENTICAL between step 60 and step 90.
//
//  THE DIAGNOSIS IN THAT REPORT WAS RIGHT AND THE FIX WAS NOT "MORE FIELD".
//  Three things were wrong and each one is now closed:
//
//  1. THE SCENE COULD NOT SHOW IT. `lavawater`'s chamber is packed solid and a
//     cell whose neighbours are all its own material has no legal move under
//     any ladder ordering. `burst` (Scene.swift) is the scene built for the
//     test: a flat sand bed with a FREE SURFACE in open air, a burning column
//     under the MIDDLE of it, and nothing that moves on its own.
//
//  2. THE RUNG COULD NOT REACH FURTHER THAN ONE CELL, at any field strength.
//     It was offered only inside the dispersion branch -- i.e. only to a mover
//     that was ALREADY STUCK. Such a mover hops one cell into the air and is
//     then a mover WITH VOID BELOW IT, which is the free-fall branch, so it
//     comes straight back. Measured on `burst`: best rise ONE ROW. The read is
//     now hoisted AHEAD OF THE LADDER in ProposeCommit.metal, where the same
//     one-cell rung can repeat while the gradient holds, and the L3 argument
//     that licenses the move sits at the read.
//
//  3. AND HOISTED WITH NOTHING TO STOP IT, THAT IS NOT A THROW, IT IS
//     ANTIGRAVITY. `oilfire` ended step 220 with its entire oil pool hanging in
//     the top half of a sealed chamber over a bare floor, and its own
//     acceptance band caught it (oil consumed -7905 -> -5153). Fixed by the
//     KICK BUDGET, three flag bits: at most GR_KICK_MAX against-gravity moves
//     before the cell has to come to REST, and only staying put clears the
//     count. See GranularShaderTypes.h, which carries the sweep.
//
//  WHAT IS NOW MEASURED, AND ON MATTER RATHER THAN ON THE FIELD. PRESSURE's
//  rings only ever proved the FIELD falls off with distance. THROW (Measure.swift)
//  counts sand cells standing ABOVE the row the bed's surface started on, in
//  rings by distance from the burst, and reports the greatest height in each:
//
//      burst, seed 7, step 45:  above=132 rise=6  h0_2=6 h3_5=6 h6_10=3 hfar=0
//      burst, seed 7, GR_MEDIUM=0, 200 steps at --verify-every 1:  above=0
//
//  The zero is STRUCTURAL, not statistical: sand is a faller, a faller has no
//  rung that decreases its y, nothing in that scene is denser than sand, a
//  riser ascending into sand carries it DOWN, and sand is on no reaction row.
//  So the medium's rung is the only thing in the engine that can put a grain
//  above that line, and scenes-regress.sh CONTROL 5 asserts it.
//
//  AND THE COUNTS NOW SEPARATE PROPOSALS FROM WINS. `lifts` counts rungs
//  PROPOSED; a proposal can lose its winner scan, so it is an upper bound and
//  was being read as displacement. `lifts_won` is tallied in COMMIT at the one
//  place a moved byte is written into its new home (GR_DBG_LIFT_WON).
//
//  THE VELOCITY HALF IS VISIBLE TOO. vx and vy were computed, clamped, stored,
//  readable and drawn by nothing, which is the same PRINCIPLES 1 debt this item
//  exists to pay. GR_VIEW=velocity (and `v` in the window, which now cycles
//  three modes) draws direction as hue and speed as brightness.
//
//  ---------------------------------------------------------------------------
//  THINGS A FUTURE EDIT MUST NOT BREAK
//  ---------------------------------------------------------------------------
//  * THE PASS ORDER AT THE TOP OF THIS FILE.
//  * NO FLOAT MAY APPEAR IN THIS FILE. Not for a weight, not for a clamp, not
//    "just for the view mode". Integer addition is associative; float addition
//    is not, and a driver is free to contract a*b+c into an FMA with a different
//    rounding on one threadgroup shape and not another.
//  * NO HARDWARE SAMPLER. The bilinear weights are computed here on purpose.
//  * THE RING IS NEVER WRITTEN. gr_field_index()'s +1 and the branch-free 3x3
//    both rest on it being permanently zero.
//  * EVERY STORED VALUE IS CLAMPED TO +/-GR_F_CLAMP. The bilinear sum is a
//    32-bit intermediate of the form v * 256 * 256, so a value above ~32000
//    would overflow int; the clamp is 8192 and leaves a 4x margin.
//  * THE BIAS BYTE IS THE ONLY THING THE SIMULATION READS. Anything that wants
//    the field itself must be a view mode, not a rung.
//

#include "GranularCommon.h"

// ===========================================================================
//  THE CONSTANTS. All Q8: the named integer is /256 of the factor it applies.
// ===========================================================================
//
//  PRINCIPLES 12 asks every value to be a rank, a ratio, or fitted against a
//  named target. These are the second and third kinds, and the annotations say
//  which; the two that are FITTED were fitted against the PRESSURE instrument in
//  Measure.swift and the sweeps are recorded in that file beside the band.

/// Ceiling on every stored value. See the overflow note above.
#define GR_F_CLAMP  8192

/// Pressure added per reacting world cell, per step, Q8 -- so 128 is 0.5 units
/// and a field cell whose entire 4x4 block reacts gains 8.0 in one step.
///
/// fitted:P6-range -- THE LARGEST SOURCE AT WHICH NO SCENE IN THE REPOSITORY
/// SATURATES GR_F_CLAMP. Saturation is the one thing this number can get wrong
/// that nothing else can fix: a clipped field has a FLAT TOP, so the view mode
/// shows a plateau instead of a peak and the gradient across the plateau is
/// ZERO -- which switches the coupling off exactly where the disturbance is
/// strongest. Sweep, --verify --size 256 --steps 200 --verify-every 2, largest
/// `peak` over the run (the clamp is 8192):
///
///     SRC        16     32     64    128    256    512
///     lavawater  72    148    314    637   1429   3122
///     garden    381    752   1491   2823   5541   8192  <- clipped
///     oilfire   700   1693   3893   8071   8192   8192  <- clipped
///     soup      142    285    570   1141   2282   4964
///
/// 128 is the last column with no clip anywhere; 256 clips oilfire and 512 clips
/// garden as well. Re-checked after GR_F_SOLID moved to 4 (which CONTAINS the
/// field instead of letting it leak through walls, and therefore raises peaks):
/// over 300 steps the maxima are lavawater 568, lavaash 649, soup 1238, garden
/// 2147, mixed 3381, oilfire 8062, and the number of saturated steps is 0.
#define GR_F_SRC    128

/// How far p moves toward its four neighbours' mean in the one Jacobi sweep.
/// RATIO: 1/4. Higher is a wider, flatter blob per step and a slower decay;
/// 1.0 would be a pure average and would erase the peak the view mode is for.
#define GR_F_RELAX  64

/// How hard the divergence of the advected velocity pushes p. RATIO: 1/4, tied
/// to GR_F_RELAX -- the two are the two halves of one relaxation and there is no
/// instrument that could separate them.
#define GR_F_DIVK   64

/// How hard -grad(p) accelerates the velocity. RATIO: 1/4, tied to the two
/// above for the same reason.
#define GR_F_GRADK  64

/// Geometric decay per step, /256. RATIO: 0.9375, i.e. a disturbance is down to
/// 1% of its peak after 72 steps -- under a second at the window's rate, which
/// is what makes this a TRANSIENT rather than a second static world. It is also
/// what makes an inert scene bit-identical to the pre-medium engine: zero source
/// times any damp is still zero, and 0.9375 pulls a residue to zero exactly (in
/// integers) rather than leaving a permanent floor.
#define GR_F_DAMP   240

/// How many of a field cell's 16 world cells must be STATIC matter before the
/// field cell is a WALL. There is no FRACTIONAL obstruction anywhere in this
/// file -- a field cell is rock or it is not -- because a graded one is a
/// dimensional number with no instrument to fit it against.
///
/// 4 OF 16, AND THE NUMBER IS STRUCTURAL RATHER THAN A TASTE CALL: it is what a
/// ONE-CELL-THICK WALL LOOKS LIKE AFTER A 4:1 REDUCTION. Every wall in this
/// repository is one cell thick -- the box walls in every chamber scene, and the
/// vessel's 45-degree diagonal -- so a straight wall crossing a 4x4 block fills
/// exactly one of its four rows or columns, i.e. 4 cells, and a diagonal fills
/// 4 as well. The majority rule (8) was tried first and MEASURED WRONG: at 8, no
/// wall in the repository is opaque at all, and the pressure view of `oilfire`
/// showed the burning chamber's field spread straight through the box and out
/// into the world beyond it. A medium that diffuses through rock has no
/// obstruction shadows, and the shadows are half of what the view mode is for.
#define GR_F_SOLID  4

/// THE DEADBAND, in Q8 units of the central difference (p[+1] - p[-1]). Below
/// this the medium pushes nothing at all, which is what keeps numerical crumbs
/// off the ladder.
///
/// THE SWEEP IS MONOTONE WITH NO KNEE, so this is set by a RELATION and not by a
/// fit -- the same treatment PRD_PARITY item 3 gave the WATER+FIRE row. Steering
/// events over 200 steps at --verify-every 2, and the largest `driven` count:
///
///     DEAD              4     12     24     48     96
///     lavawater steer 1066    543    356    197     91
///     lavawater driven 241    241    240    243    234
///     soup steer     66317  34698  20787  11503   4348
///
/// Steering halves as the deadband doubles, forever, and `driven` does not move
/// at all: there is nothing in the curve to fit to. The relation that sets it:
/// ONE reacting world cell must be able to steer its own neighbourhood, and one
/// reacting cell contributes GR_F_SRC = 128, which after a damp is a central
/// difference of about 120 across its own field cell. 24 is a fifth of that. Any
/// value from 4 to 96 is defensible on this evidence; what is NOT defensible is
/// claiming the sweep chose it.
#define GR_F_DEAD   24

/// THE LIFT THRESHOLD. |p[+1] - p[-1]| along the gravity axis at or above this
/// offers the mover its AGAINST-GRAVITY rung -- the only rung the medium ADDS
/// rather than reorders, and the one that makes a burst throw matter instead of
/// merely steering it.
///
/// RATIO: 2x GR_F_DEAD. The one rung that adds a move costs twice the evidence
/// of a bias that only reorders moves the ladder already offered. It must be
/// STRICTLY greater than the deadband, or GR_PUSH_YSTRONG carries no information
/// the two push bits do not already carry.
///
/// The sweep is why it is 2x and not 8x. Lift events over 200 steps at
/// --verify-every 2, GR_F_SRC = 128:
///
///     LIFT           24     48     96    192    384
///     lavawater     499    318    138     25      0
///     oilfire     13191   8402   5493   3209   1738
///     soup        55382  30342  10838   2013     80
///
/// `lavawater` is the scene PRD_PARITY item 6's own visual test names, and at
/// 192 -- the value this shipped with for one afternoon -- the medium lifts 25
/// cells in two hundred steps there, which is not a thing anybody can see. 24 is
/// excluded because it equals the deadband.
#define GR_F_LIFT   48

/// WHICH MATERIALS ARE OBSTRUCTION, as a 32-bit mask (one bit per GR_MAT_MAX), computed with LITERAL
/// indices so it folds to a constant at compile time and the gather does zero
/// table loads. Same trick, and the same reason, as gr_blocker_accept() in
/// GranularCommon.h: the alternative is two `constant` reads per world cell,
/// i.e. thirty-two per thread, in the pass the whole medium's budget hinges on.
///
/// STILL NOT A BRANCH ON A MATERIAL ID (PRINCIPLES 2): the predicate is the
/// ladder column, evaluated for every row of the table without naming one.
#define GR_SM_BIT(k) (((!gr_is_void(k) && gr_ladder(k) == 0u) ? 1u : 0u) << (k))
inline uint gr_static_mask() {
    return GR_SM_BIT(0)  | GR_SM_BIT(1)  | GR_SM_BIT(2)  | GR_SM_BIT(3)
         | GR_SM_BIT(4)  | GR_SM_BIT(5)  | GR_SM_BIT(6)  | GR_SM_BIT(7)
         | GR_SM_BIT(8)  | GR_SM_BIT(9)  | GR_SM_BIT(10) | GR_SM_BIT(11)
         | GR_SM_BIT(12) | GR_SM_BIT(13) | GR_SM_BIT(14) | GR_SM_BIT(15)
         | GR_SM_BIT(16) | GR_SM_BIT(17) | GR_SM_BIT(18) | GR_SM_BIT(19)
         | GR_SM_BIT(20) | GR_SM_BIT(21) | GR_SM_BIT(22) | GR_SM_BIT(23)
         | GR_SM_BIT(24) | GR_SM_BIT(25) | GR_SM_BIT(26) | GR_SM_BIT(27)
         | GR_SM_BIT(28) | GR_SM_BIT(29) | GR_SM_BIT(30) | GR_SM_BIT(31);
}
static_assert(GR_MAT_MAX == 32, "gr_static_mask lists literal ids 0..31; keep it in step with GR_MAT_MAX");

// ===========================================================================
//  PASS A -- THE 16:1 REDUCTION (obstruction + divergence source, one gather)
// ===========================================================================
kernel void field_reduce(device const uchar4      *src     [[buffer(0)]],
                         device uchar4            *dst     [[buffer(1)]],
                         device const uchar       *intent  [[buffer(2)]],
                         constant GRUniforms      &u       [[buffer(3)]],
                         device atomic_uint       *dbg     [[buffer(4)]],
                         device const GRField     *fieldA  [[buffer(5)]],
                         device GRField           *fieldB  [[buffer(6)]],
                         device GRFieldSrc        *fsrc    [[buffer(7)]],
                         device uchar             *fbias   [[buffer(8)]],
                         uint2 gid [[thread_position_in_grid]])
{
    // gid is an INTERIOR FIELD coordinate.
    const uint x0 = gid.x << (uint)GR_FIELD_SHIFT;
    const uint y0 = gid.y << (uint)GR_FIELD_SHIFT;

    int solid = 0;
    int source = 0;

    // FOUR CELLS AT A TIME, IN FIXED INDEX ORDER, AND NO BOUNDS LOGIC AT ALL.
    // Three things make that legal and they are all enforced elsewhere:
    //
    //   ALIGNMENT. A block's row starts at cell index (y+halo)*stride + halo +
    //   4*cx, and Grid.swift rounds `stride` to a multiple of GR_FIELD_RATIO
    //   while Options.validate requires the same of `halo`, so that index is
    //   always a multiple of four. A grid cell is one uint (uchar4) and an
    //   intent byte is one uchar, so four of each are exactly one uint4 and one
    //   uint, naturally aligned.
    //
    //   THE OVERRUN IS THE HALO, AND THE HALO IS THE RIGHT ANSWER. When --size
    //   is not a multiple of four the last block reaches up to three cells past
    //   the interior. Those cells are STONE with a never-written (zero) intent
    //   byte for ANY halo >= 4, so they read as obstruction and as no source --
    //   which is exactly what the edge of the world is. Halo invariance is
    //   therefore preserved, and it is verified rather than argued: --halo
    //   16/32/64 are bit-identical.
    //
    //   IT IS 4x FEWER LOADS AND IT IS WHY THIS PASS FITS THE BUDGET. Sixteen
    //   scalar cell loads plus sixteen scalar intent loads cost +0.374 ms on
    //   soup at 2048^2; these four plus four cost +0.245 ms, alternated against
    //   the same baseline in the same session. See the header's WHAT THIS COSTS
    //   for why that end-to-end figure is quoted rather than a --per-pass one.
    const device uint4 *g4 = (const device uint4 *)src;
    const device uint  *i4 = (const device uint  *)intent;
    const uint staticMask = gr_static_mask();

    for (uint dy = 0u; dy < (uint)GR_FIELD_RATIO; ++dy) {
        const uint q = (gr_index(u, u.halo, y0 + dy + u.halo) + x0) >> 2;
        const uint4 cells = g4[q];
        const uint  ints  = i4[q];
        for (uint dx = 0u; dx < (uint)GR_FIELD_RATIO; ++dx) {
            // OBSTRUCTION: static matter, which is exactly "a mover can never
            // be here and neither can the medium". Read off the ladder column,
            // so there is no branch on a material id (PRINCIPLES 2) and a
            // future static material is obstruction for free.
            const uint m = cells[dx] & (uint)(GR_MAT_MAX - 1);
            solid += (int)((staticMask >> m) & 1u);

            // SOURCE: a reaction fired here this step. See the header.
            // gr_is_hop MUST be excluded before gr_intent_kind is applied --
            // the hop family is codes >= GR_I_CODE_COUNT and is disjoint from
            // the dir x kind encoding, so kind() on a hop code is nonsense that
            // would occasionally read as REACT and make every fast liquid front
            // a pressure source.
            const uint ic = (ints >> (dx * 8u)) & 0xFFu;
            source += (ic != (uint)GR_I_NONE && !gr_is_hop(ic)
                       && gr_intent_kind(ic) == (uint)GR_K_REACT) ? 1 : 0;
        }
    }

    GRFieldSrc o;
    o.solid  = (GR_I16)solid;
    o.source = (GR_I16)source;
    fsrc[gr_field_index(u, (int)gid.x, (int)gid.y)] = o;
}

// ===========================================================================
//  PASS B -- THE FIELD ADVANCE. One dispatch, one thread per field cell,
//  reads buffer A, writes buffer B. Advect, relax, accelerate, damp.
// ===========================================================================

/// A field cell's pressure, or `fallback` if that cell is a WALL. The fallback
/// is the caller's own p, which makes the wall REFLECTIVE (no flux) rather than
/// a zero sink -- a zero sink would suck pressure into rock instead of casting
/// a shadow behind it.
inline int gr_f_p(device const GRField *f, device const GRFieldSrc *s,
                  constant GRUniforms &u, int cx, int cy, int fallback)
{
    const uint i = gr_field_index(u, cx, cy);
    return ((int)s[i].solid >= GR_F_SOLID) ? fallback : (int)f[i].p;
}

/// Hand-written bilinear over four corner values with Q8 weights. Integers
/// only; the sum is exact and the single division truncates toward zero, which
/// is defined behaviour and therefore identical on every device.
inline int gr_f_bilerp(int v00, int v10, int v01, int v11, int wx, int wy)
{
    const int top = v00 * (GR_FQ - wx) + v10 * wx;   // <= 8192*256 = 2.1e6
    const int bot = v01 * (GR_FQ - wx) + v11 * wx;
    return (top * (GR_FQ - wy) + bot * wy) / (GR_FQ * GR_FQ);   // <= 1.1e9
}

kernel void field_advance(device const uchar4      *src     [[buffer(0)]],
                          device uchar4            *dst     [[buffer(1)]],
                          device const uchar       *intent  [[buffer(2)]],
                          constant GRUniforms      &u       [[buffer(3)]],
                          device atomic_uint       *dbg     [[buffer(4)]],
                          device const GRField     *fieldA  [[buffer(5)]],
                          device GRField           *fieldB  [[buffer(6)]],
                          device const GRFieldSrc  *fsrc    [[buffer(7)]],
                          device uchar             *fbias   [[buffer(8)]],
                          uint2 gid [[thread_position_in_grid]])
{
    const int  cx = (int)gid.x;
    const int  cy = (int)gid.y;
    const uint ci = gr_field_index(u, cx, cy);

    // ---- A WALL HOLDS NOTHING AND PUSHES NOTHING ---------------------------
    if ((int)fsrc[ci].solid >= GR_F_SOLID) {
        GRField w;
        w.p = 0; w.vx = 0; w.vy = 0; w._pad = 0;
        fieldB[ci] = w;
        fbias[ci]  = 0;
        return;
    }

    const GRField me = fieldA[ci];
    const int pSelf = (int)me.p;

    // =======================================================================
    //  STAGE 1 -- SEMI-LAGRANGIAN ADVECT, BACKTRACE CLAMPED TO +/-1 CELL
    // =======================================================================
    //  Backtrace by -v. The +GR_FQ bias turns a signed offset into an unsigned
    //  one so the integer division and remainder are unambiguous for negative
    //  velocities (C truncates toward zero, which would fold -0.5 and +0.5 onto
    //  the same cell); the clamp to [0, 2*GR_FQ-1] is the +/-1 field cell bound,
    //  and it is what keeps the four corners inside the static 3x3.
    const int tx = clamp(GR_FQ - (int)me.vx, 0, 2 * GR_FQ - 1);
    const int ty = clamp(GR_FQ - (int)me.vy, 0, 2 * GR_FQ - 1);
    const int ix = tx / GR_FQ - 1;      // -1 or 0
    const int wx = tx % GR_FQ;          // 0..255
    const int iy = ty / GR_FQ - 1;
    const int wy = ty % GR_FQ;

    const uint i00 = gr_field_index(u, cx + ix,     cy + iy);
    const uint i10 = gr_field_index(u, cx + ix + 1, cy + iy);
    const uint i01 = gr_field_index(u, cx + ix,     cy + iy + 1);
    const uint i11 = gr_field_index(u, cx + ix + 1, cy + iy + 1);

    const int pA  = gr_f_bilerp((int)fieldA[i00].p,  (int)fieldA[i10].p,
                                (int)fieldA[i01].p,  (int)fieldA[i11].p,  wx, wy);
    const int vxA = gr_f_bilerp((int)fieldA[i00].vx, (int)fieldA[i10].vx,
                                (int)fieldA[i01].vx, (int)fieldA[i11].vx, wx, wy);
    const int vyA = gr_f_bilerp((int)fieldA[i00].vy, (int)fieldA[i10].vy,
                                (int)fieldA[i01].vy, (int)fieldA[i11].vy, wx, wy);

    // =======================================================================
    //  STAGE 2 -- ONE JACOBI-STYLE DIVERGENCE RELAXATION (not a solve)
    // =======================================================================
    const int pL = gr_f_p(fieldA, fsrc, u, cx - 1, cy, pSelf);
    const int pR = gr_f_p(fieldA, fsrc, u, cx + 1, cy, pSelf);
    const int pU = gr_f_p(fieldA, fsrc, u, cx, cy - 1, pSelf);
    const int pD = gr_f_p(fieldA, fsrc, u, cx, cy + 1, pSelf);

    const uint iL = gr_field_index(u, cx - 1, cy);
    const uint iR = gr_field_index(u, cx + 1, cy);
    const uint iU = gr_field_index(u, cx, cy - 1);
    const uint iD = gr_field_index(u, cx, cy + 1);

    const bool wallL = (int)fsrc[iL].solid >= GR_F_SOLID;
    const bool wallR = (int)fsrc[iR].solid >= GR_F_SOLID;
    const bool wallU = (int)fsrc[iU].solid >= GR_F_SOLID;
    const bool wallD = (int)fsrc[iD].solid >= GR_F_SOLID;

    // Divergence of the advected velocity, central difference. A wall
    // contributes this cell's own velocity, i.e. no flux across the face.
    const int vxL = wallL ? vxA : (int)fieldA[iL].vx;
    const int vxR = wallR ? vxA : (int)fieldA[iR].vx;
    const int vyU = wallU ? vyA : (int)fieldA[iU].vy;
    const int vyD = wallD ? vyA : (int)fieldA[iD].vy;
    const int div = ((vxR - vxL) + (vyD - vyU)) / 2;

    const int pAvg = (pL + pR + pU + pD) / 4;
    int p = pA
          + ((pAvg - pA) * GR_F_RELAX) / GR_FQ
          - (div * GR_F_DIVK) / GR_FQ
          + (int)fsrc[ci].source * GR_F_SRC;

    // =======================================================================
    //  STAGE 3 -- v' = v - k*grad(p), THEN DAMP
    // =======================================================================
    const int gx = (pR - pL) / 2;
    const int gy = (pD - pU) / 2;

    int vx = vxA - (gx * GR_F_GRADK) / GR_FQ;
    int vy = vyA - (gy * GR_F_GRADK) / GR_FQ;

    // The medium does not flow into rock.
    if (wallR && vx > 0) vx = 0;
    if (wallL && vx < 0) vx = 0;
    if (wallD && vy > 0) vy = 0;
    if (wallU && vy < 0) vy = 0;

    p  = (p  * GR_F_DAMP) / GR_FQ;
    vx = (vx * GR_F_DAMP) / GR_FQ;
    vy = (vy * GR_F_DAMP) / GR_FQ;

    GRField o;
    o.p    = (GR_I16)clamp(p,  -GR_F_CLAMP, GR_F_CLAMP);
    o.vx   = (GR_I16)clamp(vx, -GR_F_CLAMP, GR_F_CLAMP);
    o.vy   = (GR_I16)clamp(vy, -GR_F_CLAMP, GR_F_CLAMP);
    o._pad = 0;
    fieldB[ci] = o;

    // =======================================================================
    //  THE BIAS BYTE -- the gradient, quantised to A SIGN PER AXIS WITH A
    //  DEADBAND. This is the ENTIRE interface between the medium and the
    //  simulation, and its narrowness is the point: a sign cannot add
    //  displacement, cannot name a distance, and cannot override pc_can_enter.
    //  The push is DOWN-GRADIENT, i.e. -grad(p): matter is shoved away from
    //  high pressure.
    // =======================================================================
    uint b = 0u;
    if (-gx >  GR_F_DEAD) b |= (uint)GR_PUSH_XR;
    if (-gx < -GR_F_DEAD) b |= (uint)GR_PUSH_XL;
    if (-gy >  GR_F_DEAD) b |= (uint)GR_PUSH_YD;
    if (-gy < -GR_F_DEAD) b |= (uint)GR_PUSH_YU;
    if (abs(gy) >= GR_F_LIFT) b |= (uint)GR_PUSH_YSTRONG;
    fbias[ci] = (uchar)b;
}
