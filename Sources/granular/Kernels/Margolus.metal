//
//  Margolus.metal
//
//  ##########################################################################
//  ##  OWNED BY THE MARGOLUS AGENT. This is the ONLY file edited here.     ##
//  ##########################################################################
//
//  Margolus block-cellular falling sand. One dispatch per sim step. One thread
//  per 2x2 block. The 2x2 partition is shifted every step by a phase offset so
//  that, over the 4-step cycle, every cell occupies every role in a block and
//  the lattice loses its meaning.
//
//  Clean-room: derived from first principles (Margolus/Toffoli block-CA
//  partitioning, a textbook technique) for this project. No code, rule tables,
//  or constants taken from any falling-sand implementation.
//
//  ===========================================================================
//  WHY THIS IS DETERMINISTIC  (structural, not earned)
//  ===========================================================================
//  1. The partition is a pure function of u.phase (= stepLo & 3). Nothing
//     depends on wall clock, occupancy, frame time or host state.
//  2. DISJOINT OWNERSHIP. Block origins are `halo - o + 2*gid`, so consecutive
//     gids are 2 cells apart and blocks tile the covered region with no
//     overlap. A thread reads only its own 4 cells and writes only its own 4
//     cells. There is no cross-thread RAW, WAR or WAW anywhere in the
//     dispatch, so the result is invariant under any thread scheduling, any
//     threadgroup shape, any SIMD divergence pattern and any core count.
//     That invariance is exactly what makes the in-place update legal.
//  3. No atomics on simulation state. No simd_ / quad_ cross-lane ops.
//  4. No floating point anywhere in this file. Integer only.
//  5. The only stochastic input (roughness, off by default) is a counter-based
//     hash of (block origin, step, seed) -- a pure function, no carried state.
//
//  Falsifiable consequence: `--tg 32x2`, `--tg 8x8` and `--tg 64x2` must emit
//  byte-identical VERIFY streams, and so must `--double-buffer`. A kernel that
//  reads a neighbour's cell shows up there and essentially nowhere else.
//
//  ===========================================================================
//  WHY MASS IS CONSERVED  (by the SHAPE of the code, not the rule table)
//  ===========================================================================
//  The kernel never computes "what material belongs in slot i". It loads the
//  four cell BYTES into four named scalars and every physics rule is expressed
//  as `mg_swap(vA, vB)`. A composition of transpositions is a bijection, so the
//  output multiset of bytes is identically the input multiset -- material
//  counts AND the 5-bit TINT payload are conserved per block for every input
//  pattern, including patterns nobody thought about. You cannot write a
//  conservation bug in this shape; only a physics bug.
//
//  Blocks tile disjointly, and cells covered by no block are simply not written
//  (in-place => "untouched" is "unchanged"), so per-block conservation lifts to
//  global conservation.
//
//  WALLS ARE FIXED POINTS. Every rule requires the moving cell to be mobile
//  (WATER or SAND) and the destination to be non-WALL, so a WALL byte is never
//  an argument to a transposition. The halo ring is WALL, therefore nothing
//  ever enters or leaves the halo and no bounds check is needed.
//
//  THE ONE NON-PERMUTATION, STATED PRECISELY. Water's FLOW bit (bit 2) is
//  rewritten in place in Pass C via gr_with_flow(), which touches bit 2 only.
//  Bits [1:0] are written by the permutation and by nothing else, so the
//  MATERIAL multiset is exactly conserved. The byte multiset is conserved
//  modulo FLOW flips, which is why --verify reports both a material count and a
//  byte hash.
//
//  ===========================================================================
//  PHASE SCHEDULE -- the derivation matters more than the table
//  ===========================================================================
//     step&3 :   0       1       2       3
//     (ox,oy): (0,0)   (1,1)   (1,0)   (0,1)
//
//  * oy MUST alternate every single step. A cell can move down only when it is
//    in the TOP row of its block, i.e. when y == oy (mod 2) -- halo is even, so
//    block origin y = halo - oy + 2g has parity oy. With oy = 0,1,0,1 a falling
//    grain is in the top row on EVERY step and free-falls at exactly 1
//    cell/step. The "obvious" ordering (0,0),(1,0),(0,1),(1,1) gives oy =
//    0,0,1,1 and falls 2 cells per 3 steps -- a 33% loss of fall speed for
//    nothing. This is why the table is A,D,B,C and not A,B,C,D, and it is why
//    this kernel derives its own (ox,oy) instead of using gr_phase_ox/oy(),
//    which decode u.phase as the stalling order. GranularCommon.h explicitly
//    says the phase policy is ours.
//  * ox takes both values, so every horizontally adjacent pair is inside some
//    block on some phase.
//  * ox and oy are DECORRELATED. Classic 2-phase Margolus uses only (0,0) and
//    (1,1); a cell at (even,even) is then permanently either TL or BR and can
//    only ever take one diagonal family, which channels avalanches and prints a
//    static 2-cell checkerboard into flowing material. Here a cell at
//    (even,even) is TL, BR, TR, BL over the four phases -- all four roles.
//  * ox = 0,1,1,0 is palindromic and balanced, and for even size the mirror
//    x -> N-1-x maps a block origin to one of the same parity, so every
//    partition is self-mirror-symmetric. With roughness off (the default) the
//    rule table below is exactly mirror-symmetric too, so the whole step
//    operator commutes with x-mirroring and centroid drift is exactly zero
//    rather than merely small.
//
//  ===========================================================================
//  PERFORMANCE NOTES
//  ===========================================================================
//  * Four NAMED SCALARS, never `uchar c[4]` indexed by a runtime value. A
//    runtime-indexed local array does not stay in registers on Apple GPUs; it
//    spills and costs several times more. Every swap below is a named-variable
//    swap, which is a register move.
//  * IN-PLACE WRITE SKIP. Because src and dst alias by default, a block whose
//    four bytes are unchanged can simply return. On a settled 4096^2 world most
//    blocks are pure air, pure wall or packed sand, so write traffic collapses
//    from 16.7 MB/step to a small fraction of that. The comparison is on BYTES,
//    not on the permutation, which is strictly better: swapping two identical
//    bytes is genuinely a no-op on memory and is correctly skipped.
//  * Under --double-buffer (GR_FLAG_DOUBLE_BUFFER set) all four cells are
//    written unconditionally, because unwritten cells in the destination would
//    otherwise keep data from two steps ago.
//  * No threadgroup memory and no barriers. Margolus has ZERO data reuse
//    between threads -- every cell is read by exactly one thread -- so staging
//    through threadgroup memory would add a load, a barrier and a store to buy
//    nothing.
//

#include "GranularCommon.h"

// ---------------------------------------------------------------------------
// ROUGHNESS -- compile-time only, and 0 (off) for the spike.
//
// 0  = exactly mirror-symmetric reference sim. This is the configuration the
//      zero-drift argument above applies to, and the one to measure with.
// k>0 = a grain that just fell straight down, with the far diagonal free and
//      lateral contact, instead goes diagonally with probability 2^-k. It
//      roughens pile flanks so they stop looking like perfect crystals. Still
//      deterministic (pure hash of origin/step/seed) and still conservative
//      (it only picks a different permutation).
//
// There is no roughness field in GRUniforms and this file may not change the
// shared header, so it is a constexpr. At 0 the compiler folds the guard away
// and every line that only feeds it -- the hash, the landed flags -- is dead
// code eliminated, so the default path pays nothing for it.
// ---------------------------------------------------------------------------
constexpr constant uint kRoughness = 0u;

// --- local predicates. Prefixed mg_ so they cannot collide with anything the
// --- other kernel files define.
static inline bool  mg_wall  (uchar c) { return gr_mat(c) == (uint)GR_WALL;  }
static inline bool  mg_empty (uchar c) { return gr_mat(c) == (uint)GR_EMPTY; }
static inline bool  mg_water (uchar c) { return gr_mat(c) == (uint)GR_WATER; }
/// WATER or SAND. Density-ordered ids make this one unsigned compare.
static inline bool  mg_mobile(uchar c) { return (gr_mat(c) - 1u) < 2u; }

static inline void  mg_swap(thread uchar &a, thread uchar &b) {
    uchar t = a; a = b; b = t;
}

kernel void margolus_step(device uchar               *src     [[buffer(0)]],
                          device uchar               *dst     [[buffer(1)]],
                          device uchar               *intent  [[buffer(2)]],
                          constant GRUniforms        &u       [[buffer(3)]],
                          device atomic_uint         *dbg     [[buffer(4)]],
                          uint2 gid [[thread_position_in_grid]])
{
    (void)intent;   // propose/commit scratch; unused here
    (void)dbg;      // instrumentation only; kept out of the hot path

    // ---- partition -------------------------------------------------------
    // (ox,oy) = { (0,0), (1,1), (1,0), (0,1) }[step & 3], branchlessly.
    //   oy = ph & 1                 -> 0,1,0,1   (never stalls a fall)
    //   ox = ((ph + 1) >> 1) & 1    -> 0,1,1,0   (balanced, palindromic)
    const uint ph = u.phase;                    // == stepLo & 3
    const uint oy = ph & 1u;
    const uint ox = ((ph + 1u) >> 1) & 1u;

    // Top-left ABSOLUTE cell of this thread's block. The offsets are
    // SUBTRACTED, and halo is even and >= 2, so the shifted lattice is always
    // inside the allocation and always lands on WALL when it pokes outside the
    // interior. No bounds branch is needed or wanted.
    const uint2 o   = gr_block_origin(u, gid, ox, oy);
    const uint  i00 = gr_index(u, o);           // slot 0: top-left
    const uint  i10 = i00 + 1u;                 // slot 1: top-right
    const uint  i01 = i00 + u.stride;           // slot 2: bottom-left
    const uint  i11 = i01 + 1u;                 // slot 3: bottom-right

    // Read all four BEFORE writing anything. Mandatory under in-place aliasing.
    const uchar c0 = src[i00];
    const uchar c1 = src[i10];
    const uchar c2 = src[i01];
    const uchar c3 = src[i11];

    const bool db = (u.flags & (uint)GR_FLAG_DOUBLE_BUFFER) != 0u;

    // Nothing in the block can move: all EMPTY, all WALL, or any mix of the
    // two. This is the common case over most of a large world.
    if (!(mg_mobile(c0) || mg_mobile(c1) || mg_mobile(c2) || mg_mobile(c3))) {
        if (db) { dst[i00] = c0; dst[i10] = c1; dst[i01] = c2; dst[i11] = c3; }
        return;
    }

    // The working set. From here on the ONLY mutation of bits [1:0] is
    // mg_swap, which is why conservation is structural.
    uchar v0 = c0, v1 = c1, v2 = c2, v3 = c3;

    // =======================================================================
    // PASS A -- VERTICAL GRAVITY, PER COLUMN.
    //
    // Denser material above lighter material falls into it. Because the ids
    // are density-ordered (EMPTY<WATER<SAND<WALL) one comparison covers every
    // case at once:
    //     SAND over EMPTY  -> falls
    //     SAND over WATER  -> sinks, the water is displaced upward
    //     WATER over EMPTY -> falls
    // mg_mobile(t) is what stops WALL (the maximum) from "falling" into
    // anything. !mg_wall(b) is implied by mat(t) > mat(b) for mobile t, and is
    // kept because it is the guard the conservation argument names.
    //
    // The two columns are independent, so evaluating both is trivially
    // conflict-free and trivially mirror-symmetric.
    // =======================================================================
    bool landedBL = mg_mobile(v0) && !mg_wall(v2) && gr_mat(v0) > gr_mat(v2);
    if (landedBL) mg_swap(v0, v2);

    bool landedBR = mg_mobile(v1) && !mg_wall(v3) && gr_mat(v1) > gr_mat(v3);
    if (landedBR) mg_swap(v1, v3);

    // Post-condition of Pass A, used by Pass B's proof below:
    //     mobile(v0) => mat(v0) <= mat(v2)     (TL cannot fall any further)
    //     mobile(v1) => mat(v1) <= mat(v3)

    // =======================================================================
    // PASS B -- DIAGONAL SLIDE. Pile collapse, and water running down a slope.
    //
    // A top grain that could not fall straight down slides into the free
    // diagonal. This single rule is what gives sand a rest angle at all, and
    // the diagonal move lives entirely inside the block so it needs no
    // conflict resolution. It relaxes piles to 45 degrees: on a 45-degree
    // flank the down-diagonal cell is already occupied, so the grain is
    // stable; on anything steeper it is free, so the grain slides.
    //
    // Both predicates are evaluated against the SAME frozen post-Pass-A state
    // and only then applied. Re-reading between them would make the rule
    // order-dependent and destroy the exact mirror symmetry.
    //
    // BOTH FIRING IS PROVABLY IMPOSSIBLE, so no tie-break exists or is needed:
    //   L needs mobile(TL) and mat(TL) > mat(BR); by the Pass A post-condition
    //     mobile(TL) also gives mat(TL) <= mat(BL).
    //   R needs mobile(TR) and mat(TR) > mat(BL), and mat(TR) <= mat(BR).
    //   Chaining: mat(TR) > mat(BL) >= mat(TL) > mat(BR) >= mat(TR).  Absurd.
    // And even if it could happen, (v0,v3) and (v1,v2) are disjoint
    // transpositions, so applying both would still be a valid permutation --
    // conservation does not depend on the proof being right.
    // =======================================================================
    {
        const uchar tl = v0, tr = v1, bl = v2, br = v3;

        const bool L = mg_mobile(tl) && !mg_wall(br) && gr_mat(tl) > gr_mat(br);
        const bool R = mg_mobile(tr) && !mg_wall(bl) && gr_mat(tr) > gr_mat(bl);

        if (L) { mg_swap(v0, v3); landedBR = false; }
        if (R) { mg_swap(v1, v2); landedBL = false; }
    }

    // =======================================================================
    // PASS C -- WATER LATERAL FLOW. How water finds its level instead of just
    // falling.
    //
    // A block cannot see outside itself, so it cannot know whether a
    // BOTTOM-row cell is supported. Allowing bottom-row lateral motion would
    // make water walk on air for one step at every leading edge -- a visible
    // fizz along every falling front. So LATERAL MOVES ARE TOP ROW ONLY, where
    // support is verifiable inside the block. After Pass A a top-row water
    // cell that is still there is necessarily supported (it would have fallen
    // otherwise); the explicit !mg_empty(bl) / !mg_empty(br) test states that
    // rather than relying on it.
    //
    // That halves lateral throughput, but oy alternates every step so every
    // row is a top row on half of all steps: net spreading ~0.5 cells/step.
    //
    // DIRECTION IS STATE, NOT A COIN FLIP. Each water cell carries a FLOW bit
    // and keeps flowing that way until blocked, then reverses. That is
    // ballistic O(L) leveling instead of diffusive O(L^2), and it is the whole
    // reason water reads as water rather than as slowly-relaxing jelly. The
    // bit lives in the cell byte, so the permutation carries it for free.
    //
    // The two directions are mutually exclusive -- goR requires TR to be
    // EMPTY, goL requires TR to be WATER -- so again no tie-break.
    // =======================================================================
    {
        const uchar tl = v0, tr = v1, bl = v2, br = v3;

        const bool tlWater = mg_water(tl);
        const bool trWater = mg_water(tr);
        const bool tlWantsRight =  gr_flow(tl);   // FLOW: 0 = left, 1 = right
        const bool trWantsLeft  = !gr_flow(tr);

        const bool goR = tlWater && tlWantsRight && mg_empty(tr) && !mg_empty(bl);
        const bool goL = trWater && trWantsLeft  && mg_empty(tl) && !mg_empty(br);

        if (goR || goL) {
            mg_swap(v0, v1);
        } else {
            // Blocked in the direction it wanted: reverse. This is what makes
            // water bounce off walls and pile-ups and thereby equalise,
            // instead of every parcel drifting one way forever.
            //
            // gr_with_flow touches bit 2 and nothing else, so bits [1:0] are
            // untouched and the material multiset is unaffected.
            if (tlWater && tlWantsRight && !mg_empty(tr)) v0 = gr_with_flow(v0, false);
            if (trWater && trWantsLeft  && !mg_empty(tl)) v1 = gr_with_flow(v1, true);
        }
    }

    // =======================================================================
    // PASS D -- ROUGHNESS. Compiled out at kRoughness == 0 (the default).
    //
    // A grain that fell straight down this step, where the other bottom slot
    // is free and there is lateral contact, occasionally goes diagonally
    // instead. The contact term matters: without it, isolated grains in free
    // fall random-walk sideways and a falling curtain visibly fans out.
    //
    // landedBL/landedBR are exactly the design's `p == 0/1` provenance test:
    // set by Pass A, cleared by Pass B if it moved that slot again. Pass C only
    // touches the top row, so it cannot invalidate them.
    // =======================================================================
    if (kRoughness != 0u) {
        const uint mask = (1u << kRoughness) - 1u;
        const uint h = gr_hash3(o.x ^ u.seed, o.y, u.stepLo);
        if ((h & mask) == 0u) {
            if (landedBL && gr_mat(v2) == (uint)GR_SAND && mg_empty(v3) && !mg_empty(v1)) {
                mg_swap(v2, v3);
            } else if (landedBR && gr_mat(v3) == (uint)GR_SAND && mg_empty(v2) && !mg_empty(v0)) {
                mg_swap(v3, v2);
            }
        }
    }
    (void)landedBL;
    (void)landedBR;

    // =======================================================================
    // WRITE-BACK.
    //
    // In-place: if the four bytes are identical to what was read, the store is
    // a no-op and is skipped. This is the entire reason for preferring
    // in-place over ping-pong -- on a mostly-settled world it removes most of
    // the write traffic, and the write side is where this kernel is bound.
    //
    // Ping-pong: write unconditionally, or the destination keeps data from two
    // steps ago. Both modes must produce identical VERIFY streams.
    // =======================================================================
    if (!db && v0 == c0 && v1 == c1 && v2 == c2 && v3 == c3) return;

    dst[i00] = v0;
    dst[i10] = v1;
    dst[i01] = v2;
    dst[i11] = v3;
}
