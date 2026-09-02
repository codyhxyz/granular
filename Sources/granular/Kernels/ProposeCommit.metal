//
//  ProposeCommit.metal
//
//  ##########################################################################
//  ##  OWNED BY THE PROPOSE/COMMIT AGENT. This is the ONLY file you edit.  ##
//  ##  Do not touch any Swift file, any other .metal file, GranularCommon.h ##
//  ##  or GranularShaderTypes.h. Everything you need is already bound.     ##
//  ##########################################################################
//
//  Two-pass, pull-based, single-winner-per-destination falling sand.
//
//      pass 0  propose_step   reads src, writes ONE intent byte per cell
//      pass 1  commit_step    reads src + intent, writes every dst cell
//
//  Both dispatches live in one MTLComputeCommandEncoder with dispatchType
//  .serial, so Metal's implicit inter-dispatch barrier is the propose->commit
//  guarantee. There is no atomic and no cross-lane op anywhere below.
//
//  ---------------------------------------------------------------------------
//  WHY THIS IS DETERMINISTIC
//  ---------------------------------------------------------------------------
//  Within a pass there is exactly one writer per output address and zero
//  read-of-another-thread's-write, so each pass is a pure function of its
//  (immutable) inputs and thread order cannot matter.
//
//  The load-bearing trick is that a source cell s and its destination cell d
//  are two different threads that must agree on whether s moved -- and they
//  never communicate. Instead both evaluate the SAME pure function
//  pc_winner(d) over the SAME immutable inputs. Two evaluations of a pure
//  integer function on identical inputs give identical results, so there is no
//  consensus protocol to get wrong.
//
//  The tie-break is integer-only and keyed on (x, y, step, seed) via gr_hash3.
//  No float appears in either kernel, so fast-math reassociation, FMA
//  contraction and denormal flushing cannot perturb anything.
//
//  ---------------------------------------------------------------------------
//  WHY MASS IS CONSERVED  (the argument, stated so a reviewer can check it)
//  ---------------------------------------------------------------------------
//  Density order is the material id itself: EMPTY 0 < WATER 1 < SAND 2 < WALL 3.
//
//  L1  pc_winner(d) is single-valued. It scans five distinct source slots in a
//      strict total order (class 0 = {S0}, class 1 = {S1,S2}, class 2 =
//      {S3,S4}; each mirror pair ordered by one hash BIT, never by a hash
//      comparison, so a tie is impossible) and returns the FIRST slot that
//      passes validity. Filtering happens BEFORE ranking -- ranking first and
//      validating after would let an invalid high-priority candidate shadow a
//      valid lower-priority one and silently delete matter.
//
//  L2  A slot is valid only in three cases:
//        (a) d is EMPTY                      -- move into vacuum
//        (b) intent[d] == GR_I_D             -- chain-through, d provably vacates
//        (c) the mover is a SWAP and intent[d] == GR_I_NONE -- closed transposition
//      So a cell is overwritten only when it is empty, when its occupant is
//      provably leaving, or when its occupant is provably being written back
//      into the source.
//
//  L3  Case (b) really does vacate. propose emits GR_I_D only when the cell
//      directly below is EMPTY, or when pc_can_fall_chain finds an unbroken run
//      of the SAME material below terminating in EMPTY within u.chainDepth.
//      That predicate is downward-closed (it holds at c+(0,1) with a strictly
//      smaller budget), and propose tests straight-down-free BEFORE diagonals
//      and before swaps, so every cell of the run also emits GR_I_D. Induct
//      upward from the bottom of the run: the bottom cell occupies slot S0 at
//      an EMPTY destination, S0 is the unique class-0 slot and is scanned
//      first, so it always wins and vacates; each cell above then satisfies
//      case (b) and wins for the same reason. A cell has exactly one cell
//      directly above it, which is what turns "will d vacate?" from a recursive
//      dependency on tie-break outcomes into a state-only predicate.
//
//  L4  No cycles. The chained link is strictly +y and the world does not wrap
//      in y (WALL halo), so a dependency cycle would need a strictly increasing
//      y-sequence returning to its start.
//
//  L5  A swap partner is never contended. If intent[s] is a swap code then
//      intent[s] is neither GR_I_NONE nor GR_I_D and s is occupied, so every
//      clause of pc_slot_valid fails for anything aiming at s: winner(s) is
//      NONE and s's own thread takes the swap branch. The transposition is
//      closed and each half is written by exactly one thread.
//
//  Together: the map "cell -> where its occupant ends up" is injective (L1 +
//  L2) and onto the occupied set at t+1 (every non-empty dst byte came from a
//  receive, a swap or a stay), and every write copies a whole source byte, so
//  per-material counts are exactly invariant -- cell for cell, not merely in
//  aggregate. TINT rides along for free and acts as the tracer that --verify's
//  bytehash uses.
//
//  ---------------------------------------------------------------------------
//  THINGS A FUTURE EDIT MUST NOT BREAK
//  ---------------------------------------------------------------------------
//  * propose writes intent[i] on EVERY path, including GR_I_NONE. The host does
//    not clear the buffer; a stale intent from step t-1 is a phantom move and
//    WILL duplicate or delete matter.
//  * GR_I_D and GR_I_D_S must stay distinct codes. Chain-through legality is
//    the exact test intent[d] == GR_I_D; a swap-down sharing that code would
//    turn a conditional vacate into an unconditional one and destroy mass.
//  * The check order in propose (straight-down-free, then chain, then swap-down,
//    then diagonals, then lateral) is a CORRECTNESS invariant, not style.
//    Reordering breaks the downward closure that L3 inducts on.
//  * commit must write every interior cell: this scheme is always ping-pong.
//  * Filter before rank in pc_winner (see L1).
//

#include "GranularCommon.h"

// ===========================================================================
//  Small pure predicates
// ===========================================================================

/// Only WATER and SAND ever move. WALL is the density maximum, so it is never
/// passable and needs no separate guard anywhere below.
inline bool pc_movable(uint m) {
    return m == (uint)GR_WATER || m == (uint)GR_SAND;
}

/// May a mover of density `den` enter a cell holding material `mt`?
/// Density ordering is the material id itself, so "a sinks through b" is a
/// plain `<`.
inline bool pc_passable(uint mt, uint den) {
    return (mt == (uint)GR_EMPTY) || (pc_movable(mt) && mt < den);
}

inline bool pc_is_swap(uint code) { return code >= (uint)GR_I_D_S; }

/// Displacement of an intent code. Never called with GR_I_NONE.
inline int2 pc_delta(uint code) {
    switch (code) {
        case GR_I_D:   case GR_I_D_S:   return int2( 0,  1);
        case GR_I_DL:  case GR_I_DL_S:  return int2(-1,  1);
        case GR_I_DR:  case GR_I_DR_S:  return int2( 1,  1);
        case GR_I_L:                    return int2(-1,  0);
        case GR_I_R:                    return int2( 1,  0);
        default:                        return int2( 0,  0);
    }
}

/// The one hash used by both passes. Pure function of (x, y, sub-step, seed):
/// no float, no cross-lane op, no data-dependent iteration count.
///
/// Bit budget, disjoint so the decisions stay independent after gr_hash3's
/// avalanche:
///     bit 0  propose: both diagonals legal, pick one
///     bit 1  (reserved -- lateral choice is momentum-driven, not random)
///     bit 2  commit:  re-seed a stalled water cell's FLOW bit
///     bit 8  commit:  order the class-1 mirror pair {S1, S2}
///     bit 9  commit:  order the class-2 mirror pair {S3, S4}
inline uint pc_hash(constant GRUniforms &u, uint x, uint y) {
    return gr_hash3(x, y, u.stepLo ^ (u.seed * 0x2545F491u));
}

// ===========================================================================
//  PASS 0 -- PROPOSE
// ===========================================================================

/// True iff there is an unobstructed run of cells of the SAME material running
/// downward from `i` and terminating in EMPTY within `u.chainDepth` cells.
///
/// DOWNWARD-CLOSED BY CONSTRUCTION: if it holds at c it holds at c+(0,1) with a
/// strictly smaller budget, so every cell of the run also emits GR_I_D. That
/// closure is exactly what L3 inducts on. Restricting the run to a single
/// material keeps swaps (whose success is conditional) out of chains, which L5
/// needs.
///
/// Conservative when the budget runs out: returns false, which can only make a
/// tall column rarefy, never lose or duplicate matter.
///
/// In bounds unconditionally: u.halo >= u.chainDepth and the halo is WALL, so
/// the deepest read from the lowest interior row lands on the last allocated
/// row at worst.
inline bool pc_can_fall_chain(device const uchar *src,
                              constant GRUniforms &u,
                              uint i, uint id)
{
    const uint K = u.chainDepth;
    uint p = i + u.stride;
    for (uint j = 0; j < K; ++j) {
        uint m = gr_mat(src[p]);
        if (m == (uint)GR_EMPTY) return true;   // the run reaches vacuum
        if (m != id)             return false;  // WALL, or a different material
        p += u.stride;
    }
    return false;                               // depth exhausted -> refuse
}

kernel void propose_step(device const uchar         *src     [[buffer(0)]],
                         device uchar               *dst     [[buffer(1)]],
                         device uchar               *intent  [[buffer(2)]],
                         constant GRUniforms        &u       [[buffer(3)]],
                         device atomic_uint         *dbg     [[buffer(4)]],
                         uint2 gid [[thread_position_in_grid]])
{
    const uint2 c = gr_cell(u, gid);
    const uint  i = gr_index(u, c);

    const uchar self = src[i];
    const uint  id   = gr_mat(self);

    // EMPTY and WALL never propose. Note the write: propose owns every intent
    // byte every step, and an early return that skipped it would let commit
    // read last step's intent.
    if (id == (uint)GR_EMPTY || id == (uint)GR_WALL) {
        intent[i] = (uchar)GR_I_NONE;
        return;
    }

    const uint s   = u.stride;
    const uint mD  = gr_mat(src[i + s]);
    const uint mDL = gr_mat(src[i + s - 1u]);
    const uint mDR = gr_mat(src[i + s + 1u]);
    const uint mL  = gr_mat(src[i - 1u]);
    const uint mR  = gr_mat(src[i + 1u]);

    uint out = (uint)GR_I_NONE;

    // ---- CHECK ORDER IS LOAD-BEARING -------------------------------------
    // Straight-down-free must be tested before diagonals and before swaps, or
    // pc_can_fall_chain's downward closure breaks, which breaks L3, which
    // breaks conservation for chains.
    // -----------------------------------------------------------------------
    if (mD == (uint)GR_EMPTY) {
        out = (uint)GR_I_D;                                   // fall into vacuum
    } else if (pc_can_fall_chain(src, u, i, id)) {
        out = (uint)GR_I_D;                                   // chain-through
    } else if (pc_movable(mD) && mD < id) {
        out = (uint)GR_I_D_S;                                 // sink through lighter
    } else {
        // ---- class 1: diagonals ------------------------------------------
        // The lateral cell must also be passable, otherwise grains tunnel
        // through a diagonal wall seam.
        const bool okDL = pc_passable(mDL, id) && pc_passable(mL, id);
        const bool okDR = pc_passable(mDR, id) && pc_passable(mR, id);

        if (okDL || okDR) {
            // Only consult the hash when the choice is genuinely contested;
            // short-circuiting here keeps settled pile surfaces from
            // shimmering more than they have to.
            bool goLeft = okDL;
            if (okDL && okDR) {
                goLeft = ((pc_hash(u, c.x, c.y) >> 0) & 1u) != 0u;
            }
            if (goLeft) out = (mDL == (uint)GR_EMPTY) ? (uint)GR_I_DL : (uint)GR_I_DL_S;
            else        out = (mDR == (uint)GR_EMPTY) ? (uint)GR_I_DR : (uint)GR_I_DR_S;
        }
        // ---- class 2: lateral levelling, water only -----------------------
        // Only EMPTY is a legal lateral target: there is no lateral swap, so
        // there is no lateral code with a swap variant.
        else if (id == (uint)GR_WATER) {
            const bool okL = (mL == (uint)GR_EMPTY);
            const bool okR = (mR == (uint)GR_EMPTY);
            if (okL || okR) {
                // FLOW is one bit of persistent momentum. Without it an
                // unbiased per-step coin makes water diffuse (O(n^2) to level
                // a basin) instead of flow.
                const bool wantRight = gr_flow(self);
                if      ( wantRight && okR) out = (uint)GR_I_R;
                else if (!wantRight && okL) out = (uint)GR_I_L;
                else if ( okR)              out = (uint)GR_I_R;  // preferred side blocked
                else                        out = (uint)GR_I_L;
            }
        }
    }

    intent[i] = (uchar)out;
}

// ===========================================================================
//  PASS 1 -- COMMIT
// ===========================================================================
//
//  Each thread answers two independent questions about ITS OWN cell:
//      "who, if anyone, moves INTO me?"   -> pc_winner(c)
//      "did MY move succeed?"             -> pc_winner(dest) == me
//  Both are pure functions of the same immutable inputs, so the source thread
//  and the destination thread reach identical conclusions with zero
//  communication. That is why this is two passes and not three.
//
//  The five source slots that can possibly target d, and the ONLY intent codes
//  that map each slot onto d. The slot index alone determines priority class:
//
//    k   source offset   free code    swap code    class
//    0   ( 0, -1)        GR_I_D       GR_I_D_S     0  straight down -- UNIQUE
//    1   (+1, -1)        GR_I_DL      GR_I_DL_S    1  mirror pair, hash bit 8
//    2   (-1, -1)        GR_I_DR      GR_I_DR_S    1
//    3   (+1,  0)        GR_I_L       (none)       2  mirror pair, hash bit 9
//    4   (-1,  0)        GR_I_R       (none)       2
//
//  Class 0 having exactly one member is what makes a straight-down move
//  unconditionally win: a cell has exactly one cell directly above it, so two
//  straight-down proposals can never contend. Each class above 0 is one mirror
//  pair ordered by a single hash bit, so the expected lateral drift is exactly
//  zero -- unlike "always prefer the left proposer", which biases every
//  contested cell the same way and shows up as visible sand drift.
//
//  Encoded arithmetically rather than as constant tables so a dynamic slot
//  index never becomes an indexed load.

inline int2 pc_slot_off(uint k) {
    const int dx = (k == 0u) ? 0 : (((k & 1u) != 0u) ? 1 : -1);
    const int dy = (k < 3u) ? -1 : 0;
    return int2(dx, dy);
}
inline uint pc_slot_free(uint k) { return k + 1u; }                     // 1..5
inline uint pc_slot_swap(uint k) { return (k < 3u) ? (k + 6u) : 255u; }  // 6..8, else never

/// FILTER, then rank (the caller does the ranking). `freeOK` / `swapOK` are the
/// destination-side halves of L2, hoisted out of the slot loop because they do
/// not depend on k:
///     freeOK = d is EMPTY (case a)  ||  intent[d] == GR_I_D (case b)
///     swapOK = intent[d] == GR_I_NONE                        (case c)
/// GR_I_NONE is 0 and never equals pc_slot_free(k) (>=1) or pc_slot_swap(k)
/// (>=6), so the "is there any intent at all" test is implicit.
inline bool pc_slot_valid(device const uchar *intent,
                          constant GRUniforms &u,
                          uint di, bool freeOK, bool swapOK,
                          uint k, thread uint &sOut)
{
    const int2 off = pc_slot_off(k);
    const uint si  = uint(int(di) + off.x + off.y * int(u.stride));
    const uint ic  = (uint)intent[si];

    if (ic == pc_slot_free(k)) { if (!freeOK) return false; sOut = si; return true; }
    if (ic == pc_slot_swap(k)) { if (!swapOK) return false; sOut = si; return true; }
    return false;
}

/// Exactly one winner, chosen by a strict total order. Note that a hash BIT
/// selects an index; hashes are never compared, so a tie cannot arise.
inline bool pc_winner(device const uchar *src,
                      device const uchar *intent,
                      constant GRUniforms &u,
                      uint2 d, uint di, thread uint &wOut)
{
    const bool dEmpty = (gr_mat(src[di]) == (uint)GR_EMPTY);
    const uint idd    = (uint)intent[di];

    const bool freeOK = dEmpty || (idd == (uint)GR_I_D);
    const bool swapOK = (idd == (uint)GR_I_NONE);

    // Provably equivalent early-out: with both false, no slot of any kind can
    // pass pc_slot_valid, so the five loads would be wasted. This is the
    // "d is an ordinary occupied cell that is itself moving somewhere" case.
    if (!freeOK && !swapOK) return false;

    // class 0 -- unique, always first.
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 0u, wOut)) return true;

    const uint h = pc_hash(u, d.x, d.y);

    // class 1 -- the diagonal mirror pair, ordered by one bit.
    const uint a1 = (((h >> 8) & 1u) != 0u) ? 1u : 2u;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, a1,       wOut)) return true;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 3u - a1,  wOut)) return true;

    // Slots 3 and 4 carry free codes only (there is no lateral swap), so they
    // cannot be valid unless freeOK. Same equivalence argument as above.
    if (!freeOK) return false;

    // class 2 -- the lateral mirror pair, ordered by one bit.
    const uint a2 = (((h >> 9) & 1u) != 0u) ? 3u : 4u;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, a2,       wOut)) return true;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 7u - a2,  wOut)) return true;

    return false;
}

/// Water momentum bookkeeping, applied when a byte is written into its new
/// home. Payload bits only -- FLOW never affects material counts, so
/// conservation is untouched and --verify's mathash cannot see it. bytehash
/// can, which is the point: it is the stronger fingerprint.
inline uchar pc_retag_flow(uchar b, uint movedWith) {
    if (gr_mat(b) != (uint)GR_WATER) return b;
    if (movedWith == (uint)GR_I_R || movedWith == (uint)GR_I_DR || movedWith == (uint)GR_I_DR_S)
        return gr_with_flow(b, true);
    if (movedWith == (uint)GR_I_L || movedWith == (uint)GR_I_DL || movedWith == (uint)GR_I_DL_S)
        return gr_with_flow(b, false);
    return b;
}

kernel void commit_step(device const uchar         *src     [[buffer(0)]],
                        device uchar               *dst     [[buffer(1)]],
                        device const uchar         *intent  [[buffer(2)]],
                        constant GRUniforms        &u       [[buffer(3)]],
                        device atomic_uint         *dbg     [[buffer(4)]],
                        uint2 gid [[thread_position_in_grid]])
{
    const uint2 c  = gr_cell(u, gid);
    const uint  ci = gr_index(u, c);

    // ---- Q1: does anything move INTO me? RECEIVE TAKES PRECEDENCE. --------
    // Correct even when c is itself chaining away: c must become the incoming
    // material, not EMPTY. c's own occupant is simultaneously being written
    // into c+(0,1) by that cell's thread, so the bijection still holds.
    uint w;
    if (pc_winner(src, intent, u, c, ci, w)) {
        dst[ci] = pc_retag_flow(src[w], (uint)intent[w]);
        return;
    }

    const uint ic = (uint)intent[ci];

    if (ic == (uint)GR_I_NONE) {
        uchar self = src[ci];
        // A water cell that is going nowhere re-seeds its FLOW bit, so a grain
        // pinned against a wall retries the other side next step instead of
        // stalling forever. Deterministic (pure function of coord, step, seed)
        // and payload-only, so it cannot affect mass.
        if (gr_mat(self) == (uint)GR_WATER) {
            self = gr_with_flow(self, ((pc_hash(u, c.x, c.y) >> 2) & 1u) != 0u);
        }
        dst[ci] = self;
        return;
    }

    const int2 dl = pc_delta(ic);
    const uint2 d = uint2(int2(c) + dl);
    const uint  di = uint(int(ci) + dl.x + dl.y * int(u.stride));

    // ---- Q2: did MY move succeed? ----------------------------------------
    bool won;
    if (ic == (uint)GR_I_D || ic == (uint)GR_I_D_S) {
        // FAST PATH. c sits in slot S0 at d, the unique class-0 slot, which
        // pc_winner scans first -- so c wins iff its own proposal is valid, and
        // no gather is needed. This branch reproduces pc_slot_valid(k=0)
        // exactly; keep the two in step. Falling sand is overwhelmingly
        // GR_I_D, which is why the commit pass is cheap.
        const bool dEmpty = (gr_mat(src[di]) == (uint)GR_EMPTY);
        const uint idd    = (uint)intent[di];
        won = (ic == (uint)GR_I_D_S) ? (idd == (uint)GR_I_NONE)
                                     : (dEmpty || (idd == (uint)GR_I_D));
    } else {
        // Diagonal or lateral: re-derive the destination's full decision. Same
        // pure function the destination thread runs, so the two agree.
        uint wv = 0u;
        won = pc_winner(src, intent, u, d, di, wv) && (wv == ci);
    }

    if (!won) { dst[ci] = src[ci]; return; }

    if (pc_is_swap(ic)) {
        // Closed transposition (L5). d's thread wrote src[c] into d; we write
        // src[d] into c. Nobody else can win at c, because intent[c] is
        // neither GR_I_NONE nor GR_I_D, which fails every clause of
        // pc_slot_valid.
        dst[ci] = src[di];
    } else {
        dst[ci] = gr_empty_cell();
    }
}
