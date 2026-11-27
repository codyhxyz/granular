//
//  GranularCommon.h  -- Metal-side kernel contract.
//
//  #include this at the top of every kernel file. It pulls in the shared
//  CPU/GPU header, the property/reaction tables, and adds addressing helpers.
//  Everything here is inline and free; none of it constrains your algorithm.
//
//  ==========================================================================
//  BINDING CONTRACT -- IDENTICAL FOR EVERY COMPUTE KERNEL IN THIS PROJECT.
//  The host binds ALL of these on EVERY dispatch, for every scheme, whether or
//  not your kernel uses them. Never renumber. Never add a binding.
//  ==========================================================================
//
//    buffer(0)   device uchar4*        src      grid to READ this pass
//    buffer(1)   device uchar4*        dst      grid to WRITE this pass
//    buffer(2)   device uchar*         intent   scratch, ONE BYTE per cell
//    buffer(3)   constant GRUniforms&  u
//    buffer(4)   device atomic_uint*   dbg      16 counters, zeroed each step
//    buffer(5)   device const GRField* fieldA   THE MEDIUM, read  (see below)
//    buffer(6)   device GRField*       fieldB   THE MEDIUM, write
//    buffer(7)   device GRFieldSrc*    fsrc     the 16:1 reduction, per field cell
//    buffer(8)   device uchar*         fbias    the quantised push, per field cell
//
//    texture(0)  texture2d<uint, access::read_write>   srcTex     rgba8Uint
//    texture(1)  texture2d<uint, access::read_write>   dstTex     rgba8Uint
//    texture(2)  texture2d<uint, access::read_write>   intentTex  r8Uint
//
//  THE CELL IS FOUR BYTES (see GranularShaderTypes.h). The grid buffers are
//  `uchar4 *` and the grid textures are rgba8Uint LINEAR VIEWS OVER THE EXACT
//  SAME BYTES. The intent buffer is still one byte per cell and its texture
//  view is r8Uint. Zero copy, same physical pages, unified memory.
//  Use whichever view suits you; do not mix views of the same grid inside one
//  dispatch. Texture width is `u.width` (padded), NOT `u.stride`.
//  These are integer formats: use tex.read(uint2(x,y)) -- sample() is not
//  available and will not compile.
//
//  INDEXING IS IN CELLS, NOT BYTES. u.stride is CELLS PER ROW. `gr_index`
//  returns a cell index; it is correct for both `uchar4 *grid` and
//  `uchar *intent` because they have the same geometry.
//
//  IN-PLACE VS PING-PONG. If GR_FLAG_DOUBLE_BUFFER is clear in u.flags then
//  buffer(0) and buffer(1) ALIAS THE SAME ALLOCATION and you are updating in
//  place -- legal only if each cell is read and written by exactly one thread.
//  If the flag is set they are distinct and you MUST write every cell you are
//  responsible for, or matter silently vanishes.
//
//  ==========================================================================
//  DISPATCH CONTRACT
//  ==========================================================================
//
//  The host uses dispatchThreads (non-uniform threadgroups), so there is no
//  padding and no need to bounds-check against a rounded-up grid.
//
//    per-cell kernels (passthrough, propose, commit)
//        threadsPerGrid = (size, size, 1)
//        gid is an INTERIOR coordinate. Absolute cell = gid + halo.
//        Use gr_cell(u, gid).
//
//    Margolus
//        threadsPerGrid = (size/2 + 1, size/2 + 1, 1)
//        gid indexes a 2x2 BLOCK. Use gr_block_origin(u, gid).
//
//  threadsPerThreadgroup comes from --tg (default 32x8, Margolus 32x2).
//
//  ==========================================================================
//  THE BORDER
//  ==========================================================================
//  A ring of `halo` cells (default 16, always even, always >= chainDepth) on
//  all four sides is GR_STONE and is never dispatched over. So:
//    * every radius-<=halo read from an interior cell is in bounds
//    * "out of bounds reads as 0 == EMPTY" mass-sink bugs are structurally
//      impossible
//    * you need zero bounds branches in the hot path
//  Do not write into the halo. Nothing checks, but a checksum will drift.
//
//  ==========================================================================
//  THE MEDIUM'S GEOMETRY, AND WHY IT IS INDEXED THE WAY IT IS
//  ==========================================================================
//  The field is 4:1 (GR_FIELD_SHIFT) against the world, over the INTERIOR only:
//  field cell (cx, cy) summarises interior world cells
//  [4cx, 4cx+4) x [4cy, 4cy+4).  u.coarse is the interior edge in field cells
//  and u.cstride is that PLUS TWO -- a one-cell ring that is never written and
//  is therefore permanently zero. The ring is what makes the advection's 3x3
//  read footprint in bounds with no branch, and it acts as a fixed zero
//  boundary, which is the right physics for "the world ends here".
//
//  INDEXED ON INTERIOR COORDINATES, exactly like the hash. --halo therefore
//  cannot move a single bit of the field, which is a non-negotiable.
//
//  Y GROWS DOWNWARD. Gravity is +y. Row 0 is the top of the world.
//  A material with `rises` set has its OWN vertical sign flipped; see
//  gr_rung_dir(). Nothing else in the engine knows about up.
//
//  ==========================================================================
//  HASHING AND HALO INVARIANCE
//  ==========================================================================
//  Hash on INTERIOR coordinates (gid), never on absolute cell coordinates.
//  Halo thickness is an implementation detail with no physical meaning, so it
//  must not change a single tie-break. (This was FINDINGS defect 2; it is
//  fixed here and --verify must stay bit-identical across --halo.)
//

#ifndef GRANULAR_COMMON_H
#define GRANULAR_COMMON_H

#include <metal_stdlib>
#include "GranularShaderTypes.h"

/// The blocker column that marks a reaction row as a BUDGET rather than a
/// CONTACT. See "DECAY ROWS" further down for the full explanation; it is
/// defined up here, ahead of the data, because Materials.h writes it.
#define GR_DECAY GR_TAG_MATCH(0)

// ---------------------------------------------------------------------------
//  THE DISPERSION COLUMN -- ladder bits 5..7, and the one integer that makes a
//  liquid a liquid.
// ---------------------------------------------------------------------------
//  The contract's ladder byte names five rungs in bits 0..4 (GR_RUNG_V ..
//  GR_RUNG_R) and leaves bits 5..7 free. Those three bits are claimed here,
//  ahead of the data, exactly like GR_DECAY above: they are a LADDER COLUMN,
//  read by the one evaluator, never branched on by material id.
//
//      ladder bits 5..7  =  DISPERSION CLASS, 0..7
//      class             ->  DISPERSION DISTANCE in cells (gr_disp)
//        0  0    static / no lateral reach at all
//        1  1    one cell -- "wet sand"
//        2  2    SAND, LAVA, ASH,    repose arctan(1/2)  = 26.57 deg
//               SMOKE, STEAM        (the gases: see below)
//        3  4
//        4  8
//        5  16   OIL                 repose arctan(1/16) =  3.58 deg
//        6  64   --
//        7  256  WATER               repose arctan(1/256)=  0.22 deg
//
//  THE GASES ARE AT CLASS 2 AND THAT IS DELIBERATE, NOT AN OVERSIGHT. They sat
//  at class 6 (reach 64) on the reasoning that a gas is the least viscous thing
//  in the table. But this column is not viscosity: it is the LEVELLING reach,
//  how far a cell looks sideways for somewhere to keep going along its own
//  gravity, and the repose column above is what it sets. A buoyant plume does
//  not level. At 64 smoke reached the ceiling and then ran up to 64 cells per
//  step along it, settling into a sheet pressed against the roof -- the "the
//  chamber has been painted grey" defect of PRD_PARITY item 5. See the SMOKE
//  row in Materials.h for the sweep and the numbers.
//
//  THE DIFFERENCE BETWEEN A POWDER AND A LIQUID IS THIS ONE INTEGER: how many
//  cells sideways a cell may search, when it cannot go down, for the NEAREST
//  CELL IT COULD FALL FROM. It is a RANK, not a magnitude: the only thing the
//  evaluator does with it is walk that many cells, and there is no continuum
//  between "sees two cells" and "sees the whole basin".
//
//  IT SETS THE SETTLED ANGLE, AND IT IS THE ONLY THING THAT DOES. A heap stops
//  at arctan(1 / disp) -- see RULE 1 in ProposeCommit.metal for the derivation
//  and the proof that no probability can move it. Class 2 is a sand pile; class
//  7 is dead level across any basin narrower than 256 columns, which is the
//  whole of PRD criterion 5.
//
//  IT ALSO SETS THE SPEED, because the mover travels to the landing spot it
//  found rather than one cell per step. That is why the two used to be separate
//  numbers (a "look" and a "jump") and are now one: the old rule looked for a
//  reason to move and then hopped as FAR AS IT COULD, which is what threw
//  detached droplets 64 cells across an empty tank. Scanning for the NEAREST
//  landing spot makes the answer and the distance the same number.
#define GR_DISP_SHIFT 5
#define GR_DISP_MASK  (7u << GR_DISP_SHIFT)

/// Wrap a dispersion CLASS (0..7) for OR-ing into a ladder byte.
#define GR_DISP(c) (((c) & 7) << GR_DISP_SHIFT)

/// THE ARCHITECTURAL MAXIMUM TRAVEL, and the reason it is still a constant when
/// the per-material travel next to it is a column.
///
/// It is not a physics number. It is the WIDTH OF THE COMMIT-SIDE WINDOW: every
/// void cell in the world scans one intent slot per legal travel distance on
/// each side (L8), and the commit thread has no idea which material proposed, so
/// that scan is sized by the largest travel ANY row may name. Powers of two make
/// it six loads a side for a reach of 64; linear distances made it 64 loads and
/// measured +64% on the 2048 default bench.
///
/// So a per-material travel can only ever be a value BELOW this, and lowering
/// one costs commit nothing. Raising THIS costs every void cell in the world.
#define GR_HOP_JUMP 64

/// Number of quantised travel rungs: 2, 4, ... GR_HOP_JUMP.
#define GR_HOP_RUNGS 6

/// The smallest travel the scan may return. Two, and it is a CORRECTNESS floor,
/// not taste: pc_disperse's loop starts at k = 2, and a cap of 1 would let
/// pc_fit hand back a travel of 1 for a landing spot found at k = 5. The caller
/// reads travel 1 as "the ordinary distance-1 lateral" and moves into its
/// immediate neighbour -- which it never checked was enterable. gr_travel
/// clamps to this so no value in the table can express that.
#define GR_TRAVEL_MIN 2

#include "Materials.h"

using namespace metal;

// --- addressing -----------------------------------------------------------

/// CELL index of an ABSOLUTE (padded-grid) cell coordinate.
/// Uses stride, not width. Always use this.
inline uint gr_index(constant GRUniforms &u, uint x, uint y) {
    return y * u.stride + x;
}

inline uint gr_index(constant GRUniforms &u, uint2 p) {
    return p.y * u.stride + p.x;
}

/// Interior thread id -> absolute cell coordinate.
inline uint2 gr_cell(constant GRUniforms &u, uint2 gid) {
    return gid + uint2(u.halo, u.halo);
}

/// Margolus block id -> absolute coordinate of the block's top-left cell.
inline uint2 gr_block_origin(constant GRUniforms &u, uint2 gid, uint ox, uint oy) {
    return uint2(u.halo - ox + 2u * gid.x,
                 u.halo - oy + 2u * gid.y);
}

inline uint gr_phase_ox(constant GRUniforms &u) { return u.phase & 1u; }
inline uint gr_phase_oy(constant GRUniforms &u) { return (u.phase >> 1) & 1u; }

// --- the medium's addressing ----------------------------------------------

/// Index of FIELD cell (cx, cy), where cx, cy are INTERIOR field coordinates in
/// [0, u.coarse). The +1 skips the permanently-zero ring, so cx = -1 and
/// cx = u.coarse are legal and read as zero -- which is what lets the advection
/// and the Jacobi stencil be branch-free at the edge of the world.
inline uint gr_field_index(constant GRUniforms &u, int cx, int cy) {
    return (uint)((cy + 1) * (int)u.cstride + (cx + 1));
}

/// The field cell an INTERIOR world coordinate falls in.
inline uint gr_field_of_cell(constant GRUniforms &u, uint2 gid) {
    return gr_field_index(u, (int)(gid.x >> (uint)GR_FIELD_SHIFT),
                             (int)(gid.y >> (uint)GR_FIELD_SHIFT));
}

// --- cell field accessors -------------------------------------------------
//
//  byte 0 material | byte 1 regA | byte 2 regB | byte 3 flags

/// Material id, MASKED into the table's index range. A corrupt byte therefore
/// indexes an inert unused row instead of running off the end of the table.
inline uint gr_mat(uchar4 c)   { return (uint)c.x & (uint)(GR_MAT_MAX - 1); }
inline uint gr_regA(uchar4 c)  { return (uint)c.y; }
inline uint gr_regB(uchar4 c)  { return (uint)c.z; }
inline uint gr_flags(uchar4 c) { return (uint)c.w; }

inline bool gr_flow(uchar4 c)  { return (c.w & (uchar)GR_F_FLOW) != 0; }

inline uchar4 gr_with_flow(uchar4 c, bool right) {
    c.w = right ? (uchar)(c.w | (uchar)GR_F_FLOW)
                : (uchar)(c.w & (uchar)~GR_F_FLOW);
    return c;
}

// --- momentum -------------------------------------------------------------
//
//  THE RUNG THIS CELL LAST ACTUALLY TOOK. Three bits, read from the cell's own
//  immutable state at time t and written once, in commit, into the byte at its
//  new home. Never read from anything mutated mid-pass: L1 requires a strict
//  total order that BOTH threads evaluate identically, and a flag read from a
//  cell somebody else is writing would make them disagree.

inline uint gr_mom(uchar4 c) {
    return ((uint)c.w & (uint)GR_F_MOM_MASK) >> (uint)GR_F_MOM_SHIFT;
}

inline uchar4 gr_with_mom(uchar4 c, uint m) {
    c.w = (uchar)(((uint)c.w & ~(uint)GR_F_MOM_MASK)
                  | ((m << (uint)GR_F_MOM_SHIFT) & (uint)GR_F_MOM_MASK));
    return c;
}

/// KICKS SPENT (flags bits 4..5, GranularShaderTypes.h). How many
/// against-gravity moves the medium has already given this cell since it last
/// came to rest. ZERO IS FRESH; at GR_KICK_MAX the rung is refused; commit's
/// stay path clears it, and nothing else does.
inline uint gr_kick(uchar4 c) {
    return ((uint)c.w & (uint)GR_F_KICK_MASK) >> (uint)GR_F_KICK_SHIFT;
}
inline uchar4 gr_with_kick(uchar4 c, uint k) {
    c.w = (uchar)(((uint)c.w & ~(uint)GR_F_KICK_MASK)
                  | ((k << (uint)GR_F_KICK_SHIFT) & (uint)GR_F_KICK_MASK));
    return c;
}

/// Did the last move carry this cell SIDEWAYS at all? Rung V and "did not move"
/// are the same code and both answer no (see GR_M_NONE). When this is true,
/// gr_flow() says which side -- the side is stored once, not twice.
inline bool gr_mom_lateral(uchar4 c) { return gr_mom(c) != (uint)GR_M_NONE; }

/// Was the last move a multi-cell hop, i.e. did this cell actually TRAVEL
/// rather than merely lean? This is the difference between a front that is
/// running and a cell that took one diagonal, and it is the only case in which
/// momentum is allowed to outrank distance (RULE 3).
inline bool gr_mom_strong(uchar4 c) { return gr_mom(c) == (uint)GR_M_HOP; }

/// The rung a taken intent code corresponds to, for storing as momentum.
/// Directions 5,6,7 are the riser's V,VL,VR, so the sign is folded back out
/// here exactly as gr_rung_dir folded it in -- momentum is a RUNG, not a
/// direction, so a gas and a liquid store the same code for "I went straight".
inline uint gr_mom_of_dir(uint dir) { return (dir >= 5u) ? (dir - 5u) : dir; }

/// Replace the material of a cell in place. regA (the colour grain and the
/// probability decorrelator) rides along; regB is a budget belonging to the
/// OLD material and is cleared.
inline uchar4 gr_with_mat(uchar4 c, uint m) {
    c.x = (uchar)(m & 0xFFu);
    c.z = 0;
    return c;
}

/// A fully-empty cell. Use this when you must MANUFACTURE a void cell rather
/// than move an existing one, so the byte-level checksum stays meaningful.
inline uchar4 gr_void_cell() { return uchar4((uchar)GR_EMPTY, 0, 0, 0); }

// --- the property table ---------------------------------------------------

inline bool gr_is_void(uint m)        { return gMaterials[m].isVoid != 0; }
inline bool gr_displaceable(uint m)   { return gMaterials[m].displaceable != 0; }
inline uint gr_density(uint m)        { return (uint)gMaterials[m].density; }
inline uint gr_ladder(uint m)         { return (uint)gMaterials[m].ladder; }
inline bool gr_rises(uint m)          { return gMaterials[m].rises != 0; }
inline uint gr_topple_p(uint m)       { return (uint)gMaterials[m].toppleP; }
inline uint gr_lateral_p(uint m)      { return (uint)gMaterials[m].lateralP; }

// --- directions -----------------------------------------------------------
//
//      0  ( 0, +1)  down          4  (+1,  0)  right
//      1  (-1, +1)  down-left     5  ( 0, -1)  up
//      2  (+1, +1)  down-right    6  (-1, -1)  up-left
//      3  (-1,  0)  left          7  (+1, -1)  up-right

//  The eight deltas as ONE 32-BIT CONSTANT, one nibble per direction:
//      nibble(dir) = (dx + 1) | ((dy + 1) << 2)
//
//  Written as a switch this is an eight-way compare chain, and BOTH kernels
//  index it with a runtime direction (the rotated contact probe, the mirror-pair
//  selectors in pc_winner, the blocker scan). Two shifts and two masks instead
//  of eight compares, on every one of those, and it is the same numbers.
//
//      dir      0    1    2    3    4    5    6    7
//      (dx,dy) 0,1 -1,1  1,1 -1,0  1,0  0,-1 -1,-1 1,-1
//      nibble   9    8    A    4    6    1    0    2
#define GR_DIR_PACK 0x20164A89u

inline int2 gr_dir_delta(uint dir) {
    const uint n = (GR_DIR_PACK >> (dir * 4u)) & 0xFu;
    return int2((int)(n & 3u) - 1, (int)(n >> 2) - 1);
}

/// Rung k (0=V, 1=VL, 2=VR, 3=L, 4=R) of a material with vertical sign
/// `rises` -> direction index. THE ONLY PLACE THE SIGN IS APPLIED.
inline uint gr_rung_dir(uint k, bool rises) {
    return (k < 3u) ? (k + (rises ? 5u : 0u)) : k;
}

/// Bit of GR_RUNG_* for rung k.
inline uint gr_rung_bit(uint k) { return 1u << k; }

// --- intent codes ---------------------------------------------------------

inline uint gr_intent(uint dir, uint kind) { return 1u + dir * (uint)GR_I_KINDS + kind; }
inline uint gr_intent_dir(uint code)  { return (code - 1u) / (uint)GR_I_KINDS; }
inline uint gr_intent_kind(uint code) { return (code - 1u) % (uint)GR_I_KINDS; }

// --- lateral HOP codes -----------------------------------------------------
//
//  A SIXTH FAMILY OF INTENT CODES, disjoint from the 25 the contract names.
//  The contract's codes are 0 (NONE) and 1..24 (dir x kind); everything from
//  GR_I_CODE_COUNT up is a lateral hop, and hop DISTANCES ARE QUANTISED TO
//  POWERS OF TWO -- 2, 4, 8, 16, 32, 64:
//
//      code = GR_I_CODE_COUNT + (log2(k) - 1) * 2 + (moving right ? 1 : 0)
//
//  THE DISTANCE IS IN THE CODE, and that is what keeps the rungs unconfusable
//  (lemma L8 in ProposeCommit.metal). A destination looking for the cell that
//  hopped into it tests rung k against exactly the code for distance k, so a
//  cell at rung i is never mistaken for a cell at rung j. Since the sliding
//  layer (L12) lets a hop path cross the mover's own material, TWO cells on one
//  side really can both name the same destination, at two different rungs; the
//  destination resolves that by scanning the rungs NEAREST FIRST and taking the
//  first match, which is a strict total order and so still single-valued.
//
//  WHY QUANTISED. The destination has to test one slot per LEGAL DISTANCE, and
//  it pays that on every void cell in the world. Linear distances make the
//  commit scan O(jump) -- 64 loads a side, which measured +64% on the 2048
//  default bench. Powers of two make it O(log jump) -- SIX loads a side for the
//  same reach. The mover rounds its travel DOWN to the nearest rung and loses
//  at most half of one step's distance, which is a speed cost of well under 2x
//  against a scan cost of 10x. Cheapest trade in the file.
//
//  Distance 1 is deliberately NOT in this family: a one-cell lateral is an
//  ordinary dir 3 / dir 4 move and may be a SWAP, which a hop may never be.

#define GR_I_HOP_BASE ((uint)GR_I_CODE_COUNT)

/// `k` MUST be a power of two in [2, GR_HOP_JUMP] -- see gr_hop_round.
inline uint gr_hop_code(uint k, bool right) {
    return GR_I_HOP_BASE + (uint)(31 - clz(k) - 1) * 2u + (right ? 1u : 0u);
}
inline bool gr_is_hop(uint code)    { return code >= GR_I_HOP_BASE; }
inline uint gr_hop_dist(uint code)  { return 2u << ((code - GR_I_HOP_BASE) >> 1); }
inline bool gr_hop_right(uint code) { return ((code - GR_I_HOP_BASE) & 1u) != 0u; }

/// Round a travel distance DOWN onto the quantised ladder. 1 stays 1 (that is
/// the ordinary distance-1 rung, not a hop); anything above becomes the largest
/// power of two that fits.
///
/// CALLERS MUST NOT USE THIS RAW ON A TRAVEL DISTANCE. Rounding down is only
/// safe when every cell between the mover and the target is void; under L12 a
/// hop path may be matter, and a naively rounded travel would land inside the
/// body. ProposeCommit's pc_fit is the guarded form and is the only caller.
inline uint gr_hop_round(uint k) {
    return (k < 2u) ? k : (1u << (31u - clz(k)));
}

/// DISPERSION DISTANCE of `id`, in cells: how far along its own row it may scan
/// for the nearest cell it could fall from. Pure ladder-column read -- the
/// branch is on the CLASS, never on the material id, exactly as gr_ladder's
/// rung bits are.
///
/// The ladder 0,1,2,4,8,16,64,<world> is deliberately not a clean power series
/// at the top: classes 0..5 are the range where one cell of reach visibly
/// changes the repose angle, 6 is "a screenful", and 7 is the class that means
/// DEAD LEVEL. Spending codes on 32 / 128 / 512 would buy nothing anybody can
/// see.
///
/// CLASS 7 IS THE WORLD, NOT A NUMBER, and that is the whole reason `reach` is
/// an argument. A surface only flattens as far as it can see, so class 7 pinned
/// at a compile-time 256 did not mean "level" -- it meant "level, up to 256
/// columns, and a ramp of one cell per 256 beyond that", which at the shipped
/// 2048 default is every large body of water in the product. Reach is a
/// question about the world; the host answers it from --size (u.dispReach) and
/// the material only says whether it is the kind of thing that asks.
inline uint gr_disp(uint id, uint reach) {
    const uint c = (gr_ladder(id) & GR_DISP_MASK) >> GR_DISP_SHIFT;
    if (c == 0u) return 0u;
    if (c <= 5u) return 1u << (c - 1u);     // 1, 2, 4, 8, 16
    return (c == 6u) ? 64u : reach;
}

/// MAXIMUM CELLS `id` MAY TRAVEL LATERALLY IN ONE STEP -- the speed half of a
/// liquid, where gr_disp is the shape half. Pure table read; no branch on
/// material id.
///
/// CLAMPED AND ROUNDED HERE so the table cannot express an illegal travel:
///   * floor GR_TRAVEL_MIN, because a cap of 1 would make pc_fit hand back a
///     travel of 1 for a spot at distance 5 and the caller would move into an
///     unchecked neighbour (see GR_TRAVEL_MIN);
///   * ceiling GR_HOP_JUMP, because commit only scans that many rungs, so a
///     larger travel would emit an intent code nobody looks for -- the mover
///     would vanish from the winner scan and simply not move;
///   * rounded DOWN to a power of two, because the intent code encodes log2 of
///     the distance and a non-power-of-two has no code at all.
/// A wrong number in the table therefore degrades to a legal neighbouring
/// speed. It never corrupts.
inline uint gr_travel(uint id) {
    const uint t = (uint)gMaterials[id].travel;
    const uint c = clamp(t, (uint)GR_TRAVEL_MIN, (uint)GR_HOP_JUMP);
    return 1u << (31u - clz(c));            // largest power of two <= c
}

/// MAY A CELL BURIED INSIDE A BODY OF ITS OWN MATERIAL STILL CROSS THAT BODY
/// on the way to a void landing spot? Pure table read; no branch on material
/// id. This is L12's gate in ProposeCommit.metal and the full argument lives
/// there and in the column's comment in the contract header.
///
/// 1 for WATER only among the current ten. It is the difference between a dam
/// break that slopes and one that dissolves as a rectangle -- and it is NOT
/// `gr_disp(id) > 16`, which separates today's table correctly by coincidence
/// and would capture any future material that happens to reach far.
inline bool gr_interior_mobile(uint m) { return gMaterials[m].interiorMobile != 0; }

/// HOW OFTEN DOES THIS MATERIAL DEFER ITS FREE STRAIGHT RUNG AND ASK THE
/// DISPERSION SCAN INSTEAD? A probability /255; 0 on every row but the gases.
/// See the `wander` column in GranularShaderTypes.h for what it buys and why
/// the kernel ANDs it with `rises` -- that AND is a conservation guard, not a
/// taste one.
inline uint gr_wander(uint m) { return (uint)gMaterials[m].wander; }

// --- reaction table -------------------------------------------------------

//  ROW MATCHING IS ON THE HOT PATH AND IS WRITTEN FOR IT.
//
//  The naive form -- loop the table, call a matcher that re-reads
//  gMaterials[id].tags on every row -- costs one dependent constant load PER
//  ROW PER CALL, and the propose pass makes up to eight calls per cell. That
//  made a 13-row table 28% slower than a 3-row one. Measured, not guessed.
//
//  So the tag byte is loaded ONCE and passed in, and the (mover, blocker) match
//  is split in two: the mover half depends only on the cell's own material and
//  is hoisted out of the neighbour loop as a BITMASK OF CANDIDATE ROWS; the
//  blocker half then tests only those candidates. A cell whose material appears
//  on no mover column gets mask 0 and does no per-neighbour work at all.

/// A row column matches a material id either exactly or by tag class.
/// `tags` is gMaterials[id].tags, hoisted by the caller.
inline bool gr_row_match_t(uchar col, uint id, uint tags) {
    if ((col & (uchar)GR_MATCH_IS_TAG) != 0) {
        return (tags & (uint)(col & (uchar)0x7F)) != 0u;
    }
    return (uint)col == id;
}

inline bool gr_row_match(uchar col, uint id) {
    return gr_row_match_t(col, id, (uint)gMaterials[id].tags);
}

// ---------------------------------------------------------------------------
//  DECAY ROWS -- regB budgets, expressed in the reaction table
// ---------------------------------------------------------------------------
//
//  PRINCIPLES 7 asks for `transported-with-decrement` as the way a rule gets a
//  budget, and the contract gives us regB to hold it. It does NOT give
//  GRMaterial a column for "how long do I live" or "what do I become when the
//  timer runs out", and the header is frozen. So the budget is expressed in the
//  table we DO have room in:
//
//      A reaction row whose BLOCKER column is exactly GR_DECAY is a DECAY row,
//      not a contact row.
//
//          mover        the material (or tag class) the budget belongs to
//          lifetime     LIFETIME. regB counts UP once per step; the row becomes
//                       eligible to fire when regB reaches this.
//          p            probability /255 that it fires on each eligible step,
//                       so a lifetime is a hard floor plus a geometric tail.
//                       p = 255 is a crisp fixed lifetime.
//          newMover     what the material becomes. GR_KEEP makes the row a pure
//                       timer that never transforms (still useful: regB is then
//                       a saturating age the renderer can read).
//          newBlocker   unused.
//
//  WHY GR_DECAY CANNOT COLLIDE WITH A REAL ROW. It is GR_TAG_MATCH(0): "match
//  any material carrying none of the tag bits". `tags & 0` is zero for every
//  material, so a row with that blocker matches NOTHING and is already dead
//  weight as a contact row. Giving the one unreachable encoding a second
//  meaning takes nothing away from anybody. In particular it does NOT claim
//  rows like { FIRE, FIRE } or { SMOKE, SMOKE }, which are meaningful contact
//  rows (a flame suffocating in its own smoke) and stay meaningful.
//
//  Decay rows are skipped by gr_reaction_find / gr_can_be_mover /
//  gr_can_be_blocker so the contact scan never wastes a compare on them.
//
//  FOR THE DATA OWNER -- what a row looks like, copy-paste:
//
//      // fire burns for ~30 steps and then it is smoke, wherever it is and
//      // whatever it is touching.
//      { GR_FIRE,  GR_DECAY, 255, GR_SMOKE, GR_KEEP, { 30, 0, 0 } },
//      // smoke fades to nothing after ~90. AUTHORED destruction; cell counts
//      // still balance because EMPTY is a counted material.
//      { GR_SMOKE, GR_DECAY, 255, GR_EMPTY, GR_KEEP, { 90, 0, 0 } },
//      // a whole tag class on one row, and GR_KEEP makes it a PURE TIMER --
//      // regB just becomes a saturating age the renderer can shade by.
//      { GR_TAG_MATCH(GR_TAG_DOUSING), GR_DECAY, 255, GR_KEEP, GR_KEEP, { 0,0,0 } },
//
//  A decay row is the ONLY way to make a material's behaviour depend on how
//  long it has existed rather than on what it is next to. Everything else in
//  the engine is memoryless.
//
//  WHY COUNT UP AND NOT DOWN. regB is ZERO-INITIALISED by the contract, and
//  gr_with_mat() zeroes it on every identity change. Counting up therefore
//  means "a cell that has just been created, by the scene generator, by the
//  brush, or by a reaction, is newborn" with no cooperation from the host and
//  no stamping pass. Counting down would make every zero-initialised cell dead
//  on arrival. Same mechanism, opposite sign, one fewer thing to get wrong.
//
//  COST WHEN UNUSED IS ZERO-ISH: gr_decay_find returns -1 for every material if
//  the table has no decay rows, and the ageing helper then never touches regB,
//  so a table without decay rows is bit-identical to one that never had the
//  mechanism.

/// Is row `r` a decay row rather than a contact row?
inline bool gr_is_decay_row(uint r) {
    return (uint)gReactions[r].blocker == (uint)GR_DECAY;
}

/// The decay row for `id`, or -1. First match wins, as everywhere else, and the
/// mover column may be a tag so one row can budget a whole class.
inline int gr_decay_find(uint id) {
    const uint tags = (uint)gMaterials[id].tags;
    for (uint r = 0u; r < (uint)GR_REACTION_COUNT; ++r) {
        if (gr_is_decay_row(r) && gr_row_match_t(gReactions[r].mover, id, tags)) return (int)r;
    }
    return -1;
}

/// Lifetime of `id` in steps, 0 if it has no decay row. Exposed so the RENDER
/// pass can shade a cell by regB/lifetime -- PRINCIPLES 1 requires the fuel
/// channel to be visible, and this is the one number it needs.
inline uint gr_lifetime(uint id) {
    const int r = gr_decay_find(id);
    return (r < 0) ? 0u : (uint)gReactions[r].lifetime;
}

static_assert(GR_REACTION_COUNT <= 32,
              "gr_mover_rows packs one bit per reaction row into a uint; "
              "a table longer than 32 rows needs a wider mask.");

/// The set of CONTACT rows whose MOVER column matches `id`, as a bitmask over
/// row indices. Computed once per cell; `gr_reaction_pick` then costs one tag
/// load per neighbour plus one compare per CANDIDATE row instead of per row.
/// A mask of 0 means "reacts with nothing", which is most of the world.
inline uint gr_mover_rows(uint id) {
    const uint tags = (uint)gMaterials[id].tags;
    uint m = 0u;
    for (uint r = 0u; r < (uint)GR_REACTION_COUNT; ++r) {
        if (gr_is_decay_row(r)) continue;
        if (gr_row_match_t(gReactions[r].mover, id, tags)) m |= (1u << r);
    }
    return m;
}

/// FIRST MATCH WINS: the lowest set bit of `moverRows` whose blocker column
/// also matches. Table order is bit order, so `ctz` IS "first match".
inline int gr_reaction_pick(uint moverRows, uint blocker) {
    if (moverRows == 0u) return -1;
    const uint btags = (uint)gMaterials[blocker].tags;
    uint m = moverRows;
    while (m != 0u) {
        const uint r = (uint)ctz(m);
        if (gr_row_match_t(gReactions[r].blocker, blocker, btags)) return (int)r;
        m &= m - 1u;
    }
    return -1;
}

/// One neighbour of the contact probe: the void is not contact, everything else
/// is a row lookup. Split out so the propose pass can issue all eight of these
/// as straight-line, mutually independent work.
inline int gr_probe(uint moverRows, uint blocker) {
    return gr_is_void(blocker) ? -1 : gr_reaction_pick(moverRows, blocker);
}

/// Bit b set iff material b, used as a BLOCKER, matches some row in moverRows.
/// Every table index in here is a literal, so it folds to pure ALU.
static_assert(GR_MAT_MAX <= 32, "gr_blocker_accept returns one bit per material in a uint");
inline uint gr_blocker_accept(uint moverRows) {
    uint acc = 0u;
    for (uint b = 0u; b < (uint)GR_MAT_MAX; ++b) {
        if (gr_probe(moverRows, b) >= 0) acc |= (1u << b);
    }
    return acc;
}

/// FIRST MATCH WINS, in table order. Returns -1 for no row.
/// Pure function of (mover, blocker) so the mover's thread and the blocker's
/// thread reach the same row with no communication. Defined in terms of the two
/// helpers above so the fast path and the canonical path cannot drift.
inline int gr_reaction_find(uint mover, uint blocker) {
    return gr_reaction_pick(gr_mover_rows(mover), blocker);
}

/// Could `id` ever appear on the MOVER side of a contact row? Lets the propose
/// pass skip its whole contact probe for materials that react with nothing --
/// which, with a sane table, is most of the world (sand, stone, empty).
inline bool gr_can_be_mover(uint id) { return gr_mover_rows(id) != 0u; }

/// Could `id` ever appear on the BLOCKER side of any row? Lets the commit pass
/// skip its neighbour scan entirely for the overwhelming majority of cells.
inline bool gr_can_be_blocker(uint id) {
    const uint tags = (uint)gMaterials[id].tags;
    for (uint r = 0u; r < (uint)GR_REACTION_COUNT; ++r) {
        if (gr_is_decay_row(r)) continue;
        if (gr_row_match_t(gReactions[r].blocker, id, tags)) return true;
    }
    return false;
}

// --- misc -----------------------------------------------------------------

/// Deterministic 32-bit hash. Same mixing function the CPU scene generator
/// uses, so GPU-side and CPU-side jitter agree if you ever need them to.
inline uint gr_hash3(uint x, uint y, uint s) {
    uint h = x * 0x9E3779B9u ^ y * 0x85EBCA6Bu ^ s * 0xC2B2AE35u;
    h ^= h >> 16; h *= 0x7FEB352Du;
    h ^= h >> 15; h *= 0x846CA68Bu;
    h ^= h >> 16;
    return h;
}

/// Debug counter slots in buffer(4). 16 uints, zeroed by the host every step.
#define GR_DBG_SLOTS 16

#endif // GRANULAR_COMMON_H
