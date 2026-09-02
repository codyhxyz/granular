//
//  ProposeCommit.metal -- the one movement evaluator.
//
//  ##########################################################################
//  ##  It is correct, it is conserving, it is deterministic, and it is not  ##
//  ##  clever. Read the ten lemmas before changing anything below them.     ##
//  ##########################################################################
//
//  Two-pass, pull-based, single-winner-per-destination falling sand, now over
//  the 32-bit cell and the property table:
//
//      pass 0  propose_step   reads src, writes ONE intent byte per cell
//      pass 1  commit_step    reads src + intent, writes every dst cell
//
//  Both dispatches live in one MTLComputeCommandEncoder with dispatchType
//  .serial, so Metal's implicit inter-dispatch barrier is the propose->commit
//  guarantee. There is no atomic and no cross-lane op anywhere below.
//
//  ZERO BRANCHES ON MATERIAL ID (PRD criterion 14). Every material-specific
//  decision below is a column read out of gMaterials[]. Grep this file for
//  GR_SAND / GR_WATER / GR_LAVA and so on: there are none.
//
//  ---------------------------------------------------------------------------
//  WHY THIS IS DETERMINISTIC
//  ---------------------------------------------------------------------------
//  Within a pass there is exactly one writer per output address and zero
//  read-of-another-thread's-write, so each pass is a pure function of its
//  (immutable) inputs and thread order cannot matter.
//
//  A source cell s and its destination cell d are two different threads that
//  must agree on whether s moved -- and they never communicate. Both evaluate
//  the SAME pure function pc_winner(d) over the SAME immutable inputs. Two
//  evaluations of a pure integer function on identical inputs agree, so there
//  is no consensus protocol to get wrong.
//
//  Every hash is keyed on the INTERIOR coordinate, never the absolute one, so
//  --halo cannot change a result. No float appears in either kernel.
//
//  ---------------------------------------------------------------------------
//  WHY MASS IS CONSERVED  (restated for the 10-material / 8-direction case)
//  ---------------------------------------------------------------------------
//  L1  pc_winner(d) is single-valued. It scans the eight source slots that can
//      target d in a strict total order and returns the FIRST that passes
//      validity. Mirror pairs are ordered by one hash BIT, never by a hash
//      comparison, so a tie is impossible. Filtering happens BEFORE ranking.
//
//  L2  A slot is valid only in three cases:
//        (a) d is VOID                                -- move into vacuum
//        (b) intent[d] == gr_intent(0, GR_K_FREE)     -- d provably vacates
//        (c) the mover is a SWAP and intent[d] == GR_I_NONE -- transposition
//
//  L3  Case (b) really does vacate, and this is the ONLY place the argument
//      changed shape when gases arrived. Direction 0 is straight DOWN in world
//      terms. Its source slot -- the cell directly above d -- is scanned FIRST
//      and is UNIQUE, so a cell holding gr_intent(0, GR_K_FREE) always wins at
//      its destination:
//         it emitted that code only because d is void (freeOK) or because
//         intent[d] is itself gr_intent(0, GR_K_FREE) (freeOK), and in either
//         case slot 0 passes, and slot 0 is first.
//      Consequently a RISER never emits a "provably vacating" code: gases use
//      direction 5 (up), which is scanned in class 2 and CAN lose to a falling
//      cell above. A riser only ever moves into a cell that is void at time t,
//      or swaps. Nobody is ever allowed to depend on a riser vacating.
//      pc_can_fall_chain is likewise restricted to rises == 0.
//
//  L4  No cycles. The chained link is strictly +y and the world does not wrap
//      in y (STONE halo).
//
//  L5  A swap partner is never contended. If intent[s] is a swap code then it
//      is neither GR_I_NONE nor gr_intent(0, GR_K_FREE) and s is occupied, so
//      freeOK and swapOK are both false at s: winner(s) is NONE and s's own
//      thread takes the swap branch. The transposition is closed.
//
//  L5b A LATERAL swap is closed by exactly the same argument, and nothing in L5
//      mentions a direction. Read it again: the whole of it is a statement
//      about the SOURCE cell s of a swap -- intent[s] is a swap code, therefore
//      it is neither GR_I_NONE nor gr_intent(0, GR_K_FREE), therefore freeOK
//      and swapOK are both false at s, therefore pc_winner(s) is NONE and s's
//      own thread is free to write the partner. Direction never enters. The
//      lateral swap was not unsound, it was untaken; it is taken now.
//      (What a lateral may still NEVER do is CHAIN -- see KNOWN CRUDENESS.)
//
//  L6  REACT codes are inert to the movement bijection. gr_intent(d, GR_K_REACT)
//      is a third, distinct code: pc_slot_valid never matches it, so a reacting
//      cell never wins a destination; and it is neither NONE nor the free-down
//      code, so nothing can win INTO a reacting cell either. A reaction
//      therefore rewrites two cells in place and moves nothing.
//
//  Together: the map "cell -> where its occupant ends up" is injective and
//  every dst byte is written exactly once. Material counts are exactly
//  invariant UNLESS a reaction row fires or a regB budget expires, which are
//  AUTHORED writes and are the only two places in the engine matter changes
//  identity. CELL counts are invariant unconditionally.
//
//  L7  Ageing is exactly-once. commit writes dst from six places; the four
//      that TRANSPORT an existing occupant call pc_age and the two that AUTHOR
//      a new one do not (gr_with_mat zeroes regB: a product is newborn).
//      Because the movement map is a bijection, every occupant in the world
//      passes through exactly one of the four.
//
//  ---------------------------------------------------------------------------
//  THE MULTI-CELL LATERAL HOP -- L8, L9, L10
//  ---------------------------------------------------------------------------
//  A liquid front used to advance ONE cell per step, which is O(n^2) to level
//  an n-wide basin: the 244-column tank took ~17000 steps to reach spread 1 and
//  then churned forever. It now reaches spread 1 at step 2500 and a TRUE FIXED
//  POINT -- byte hash included -- at step 4250. The fix is a lateral
//  move of distance k >= 2 into a VOID cell whose k-1 intervening cells are all
//  VOID at time t. This is NOT the lateral chain that KNOWN CRUDENESS forbids
//  and the difference is the entire point:
//
//      a lateral CHAIN moves into a cell that is OCCUPIED and is claimed to be
//      "provably vacating". That claim rests on L3, which holds only for
//      direction 0, so the chain is unsound and stays forbidden.
//
//      a lateral HOP moves into a cell that is ALREADY VOID, and over cells
//      that are ALREADY VOID. It asserts that nobody vacates. It needs no part
//      of L3 and cannot be falsified by anybody losing a race.
//
//  What it DOES break is pc_winner's old assumption that every proposal comes
//  from a distance-1 neighbour, so the winner scan grows a sixth class and L1
//  has to be re-proved for it. That is L8.
//
//  L8  THE HOP CLASS IS SINGLE-VALUED, and cheaply so, because THE DISTANCE IS
//      PART OF THE CODE. A destination d tests slot k (k = 2..jump) on each
//      side against exactly gr_hop_code(k, side): the code that only a cell k
//      cells away could have written. Two candidates on the same side would
//      need cells at distances i < j to BOTH hold hop codes -- but the cell at
//      distance i lies on the cell at distance j's path, and a hop is proposed
//      only when every path cell is VOID, while the void proposes nothing ever
//      (propose's one early return). So the cell at distance i would have to be
//      simultaneously void and the author of an intent code. At most one
//      candidate per side, and the two sides are a mirror pair ordered by ONE
//      hash bit exactly like the other three pairs. L1 holds unchanged.
//
//      Note what is NOT re-verified at the destination: the path. It does not
//      have to be. The path condition decides whether a proposal is MADE; the
//      winner scan only decides WHOSE proposal is honoured, and both threads
//      read the same immutable intent byte. Two evaluations of one pure
//      function agree, which is the same argument as everywhere else here.
//
//  L9  A HOP NEVER PASSES THROUGH MATTER, so containment (criterion 10) is
//      untouched. Every cell it crosses, and the cell it lands in, tested
//      gr_is_void at time t. STONE is not void, so a hop stops dead at a wall,
//      and it is purely horizontal, so it cannot cut a diagonal seam. The
//      corner-touch guard that protects the diagonals has no analogue to need.
//
//      A cell on the path may itself be MOVED INTO by somebody else this step.
//      That is a rendering curiosity, not a conservation event: the hopper is
//      transported from its own cell to its own destination, and the path cell
//      is written by its own thread from its own winner. No byte is shared.
//
//  L10 A HOP IS FREE-ONLY. It never carries a SWAP, so a hop code is never
//      matched under swapOK and the hop class is skipped outright unless the
//      destination is genuinely void. Distance 1 remains an ordinary dir 3 /
//      dir 4 move and is the ONLY lateral that may swap (L5b).
//
//  ---------------------------------------------------------------------------
//  THE LATERAL RUN, AND WHY A HEAP NOW STOPS AT AN ANGLE THAT IS NOT 45
//  ---------------------------------------------------------------------------
//  A probability can only change the RATE at which a transition fires. It can
//  never change the SET OF STATES IN WHICH NO TRANSITION IS LEGAL, and that set
//  is what a settled pile IS. So the repose angle is decided here, in the rung
//  test, and nowhere in Materials.h. Two rules decide it.
//
//  RULE 1 -- A LATERAL MOVE MUST BE PRODUCTIVE. Write h_x for the height of the
//  matter column at x. A mover at (x, y) may take a lateral rung to (x+k, y)
//  only if one of these holds:
//
//      DOWNHILL   the cell BELOW the target (along the mover's own gravity) is
//                 enterable -- the mover can carry on falling when it lands.
//      LOADED     the cell ABOVE the mover (along its own gravity) is not void
//                 -- something is resting on it and it is being squeezed out.
//
//  Both are exactly the condition "this move strictly reduces sum of h^2".
//  Assuming settled columns are contiguous, target (x+k, y) void gives
//  h_{x+k} < y and the mover occupying (x, y) gives h_x >= y, so the move
//  always runs from a taller column to a shorter one; sum h^2 falls strictly
//  iff h_{x+k} <= h_x - 2. DOWNHILL says h_{x+k} <= y - 2 <= h_x - 2. LOADED
//  says y < h_x, and with h_{x+k} < y that is h_{x+k} <= h_x - 2 again. The
//  move that is excluded -- unloaded mover, occupied cell below the target --
//  is exactly h_{x+k} = h_x - 1: the two columns TRADE HEIGHTS and the surface
//  profile is unchanged. That is a no-op, and doing it forever is the
//  permanent surface shimmer of FINDINGS defect 3.
//
//  So sum over liquid cells of h^2 is a MONOVARIANT: a non-negative integer
//  that no legal lateral can raise and every legal lateral lowers. Free fall
//  lowers sum h. Neither can run forever, and when neither is legal the world
//  is at a fixed point. THAT is why settled water now stops moving instead of
//  churning: not a damping term, an exclusion.
//
//  RULE 2 -- THE LOOK SETS THE ANGLE, THE JUMP SETS THE SPEED, AND THEY ARE
//  DIFFERENT NUMBERS. The scan walks out to `look` cells and asks ONE question:
//  is there anywhere along this row I could carry on falling from? If yes the
//  cell moves, at most `jump` cells, in that direction. If no it does not move
//  at all.
//
//  With look L the terminal condition on a slope descending to the right is:
//  h_{x+1} >= h_x - 1, and no column within L columns of a clear same-row path
//  may be 2 or more below. The steepest slope that survives is one cell down
//  per L across, so the settled angle is arctan(1/L) and nothing else:
//
//      L = 1     45.00 deg   the machined pyramid -- what the old ladder gave
//      L = 2     26.57 deg   SAND
//      L = 256    0.22 deg   WATER -- dead level across any basin narrower
//                            than L, which is the whole of criterion 5
//
//  It is not fitted and it is not tunable: to move the repose angle you change
//  the LOOK, which is a ladder column (GR_RUNG_HOP), not a probability. toppleP
//  and lateralP still set the RATE at which a pile relaxes onto that angle --
//  the pour, the avalanche -- which is the honest thing PRINCIPLES 6 can
//  actually deliver.
//
//  THE SPLIT IS NOT A REFINEMENT, IT IS THE FIX. Look and jump were one number
//  in the first cut of this and the tank froze, dead still and quiesced, at
//  spread = 16 on a 256-wide basin: a ramp of exactly one cell per `reach`
//  columns, which is precisely what arctan(1/R) predicts. A surface only
//  flattens as far as it can SEE. But a look of 256 cannot be paid on the
//  commit side, where every void cell in the world runs the winner scan -- so
//  the two numbers came apart:
//
//      LOOK  is paid in propose, by SURFACE cells only, and the walk stops at
//            the first occupied cell. A settled pool pays one or two loads per
//            surface cell; only a genuinely long free surface pays more, and
//            the walk stops as soon as it has both an answer and a full jump.
//      JUMP  is paid in commit, by every void cell, as `jump` contiguous intent
//            bytes. It is the number that has to stay small, and it only ever
//            buys SPEED: basin levelling is O(n^2 / jump).
//
//  A move toward a drop that is further away than `jump` lands somewhere that
//  is not itself productive. That is deliberate -- it is a liquid flowing along
//  a channel toward a fall -- and it costs the strict monovariant: sum h^2 is
//  unchanged by such a move rather than lowered. It cannot churn, because each
//  one strictly closes the gap to a drop that is at most L away, so at most
//  L/jump of them can separate two moves that DO lower sum h^2, and sum h^2 is
//  a non-negative integer. FLOW carries the direction across steps so a cell
//  with a drop on both sides commits to one of them instead of dithering.
//
//  ---------------------------------------------------------------------------
//  THINGS A FUTURE EDIT MUST NOT BREAK
//  ---------------------------------------------------------------------------
//  * propose writes intent[i] on EVERY path, including GR_I_NONE. The host does
//    not clear the buffer; a stale intent from step t-1 is a phantom move and
//    WILL duplicate or delete matter.
//  * The three intent KINDS must stay distinct codes (contract header).
//  * Direction 0's slot must stay first in pc_winner, and only direction 0's
//    FREE code may be trusted as "provably vacating" (L3).
//  * The check order in propose (straight-free, then chain, then straight-swap,
//    then diagonals, then lateral) is a CORRECTNESS invariant, not style.
//  * commit must write every interior cell: this scheme is always ping-pong.
//  * Filter before rank in pc_winner (L1).
//  * The VOID must never carry a non-NONE intent byte (see propose's one early
//    return) or swapOK is cleared at every vacuum cell -- AND L8's uniqueness
//    proof reads exactly that sentence. A void cell that carried a hop code
//    would put two candidates on one side of a destination.
//  * pc_age is called at exactly the four transporting writes and no others (L7).
//  * A hop must stay FREE-only and VOID-path-only (L9, L10). The moment a hop
//    is allowed to enter an occupied cell it becomes the lateral chain, and the
//    lateral chain duplicates mass.
//  * gr_hop_code's distance encoding is what makes L8 a one-line argument. If a
//    future edit ever collapses the codes so several distances share one, the
//    winner scan must go back to verifying the path, which is a dependent walk.
//  * THE HALO'S INTENT BYTES ARE NEVER WRITTEN and both the class-4 slots and
//    the class-5 hop scan read them (up to `jump` cells for the hop, one cell
//    for the laterals). They must read as GR_I_NONE == 0. That holds because
//    the buffer is a fresh shared allocation -- the OS hands out zeroed pages --
//    and propose only ever dispatches over the interior. This was already
//    load-bearing at distance 1; the hop only widens the window.
//
//  ---------------------------------------------------------------------------
//  WHAT THIS COSTS, MEASURED
//  ---------------------------------------------------------------------------
//  --bench --size 2048 --steps 200 --batch 8, against the same tree with the
//  whole lateral run reverted to the old one-cell VOID-only rung, runs
//  alternated so machine drift cancels, min of four:
//
//      scene     before     after     delta
//      default   1.04 ms    1.48 ms   +43%    674 steps/s
//      soup      3.25 ms    4.08 ms   +26%    245 steps/s
//
//  Split by pass on `default`: propose 0.43 -> 0.43 ms (+2%), commit 0.77 ->
//  1.06 ms (+38%). It is entirely the commit pass,
//  and inside it, it is the class-5 gather over void cells -- which is most of
//  a `default` world. The two prunes in pc_winner and the power-of-two
//  quantisation already took that from +64%; what is left is the price of the
//  mechanism. PRD criterion 11 asks for 60 steps/s at 2048^2 and the worst
//  scene in the repository delivers 245, so this was the right side of the
//  trade to be on -- but it IS the largest single cost anyone has added to this
//  kernel, and the next person to need headroom should look here first.
//
//  ---------------------------------------------------------------------------
//  KNOWN CRUDENESS, AND ONE THING THAT IS NOT FIXABLE HERE
//  ---------------------------------------------------------------------------
//  * THE LATERAL CHAIN IS STILL FORBIDDEN AND ALWAYS WILL BE under this scheme.
//    L3 depends on the chained code being scanned FIRST and being UNIQUE at its
//    destination, which is true only of direction 0. Laterals live in classes 4
//    and 5, are scanned last, and can lose -- so a lateral "provably vacating"
//    claim would sometimes be false, and MASS WOULD BE DUPLICATED. The hop
//    (L8-L10) is not that: it enters and crosses VOID, so it claims only that
//    nobody ARRIVES, never that somebody LEAVES.
//  * A hop crosses cells that another mover may be entering the same step, so
//    at a high frame rate a fast liquid front can read as "passing through" a
//    single stray grain. It is one cell wide and one step long and it conserves
//    exactly; nobody has yet seen it on screen.
//  * The JUMP is u.chainDepth, so --chain-depth is now two knobs in one coat:
//    the downward chain scan AND the lateral jump. They want the same bound
//    (both are limited by the halo) but they are not the same idea.
//  * The LOOK is a compile-time 256 (GR_HOP_LOOK) and it is the only number in
//    this kernel that is sized against a SCENE rather than derived. A basin
//    wider than 256 columns settles into a ramp of one cell per 256, which is
//    invisible but is not zero. The honest fix if that ever matters is to make
//    the look a uniform the host sets from --size, not to raise the constant.
//  * The look scan is clamped to the INTERIOR, not to the halo, because 256 is
//    far wider than any sane halo. That clamp is what keeps it in bounds; it is
//    also exactly what running into the STONE halo would have done, so it costs
//    no behaviour and it keeps --halo invariance.
//  * The chainDepth seam (FINDINGS defect 6) and corner fraying (defect 7) are
//    untouched.
//

#include "GranularCommon.h"

// ===========================================================================
//  Small pure predicates
// ===========================================================================

/// May a mover of density `den` with vertical sign `rises` enter the cell
/// holding material `targetId`?
///
/// `isFree` distinguishes the two legal outcomes: entering the void (FREE) and
/// transposing with a displaceable occupant (SWAP). The density test is
/// signed by `rises` and that is the ONLY concession gases require:
///     falling matter displaces what is LESS dense than it
///     rising  matter displaces what is MORE dense than it
/// which are the same statement -- the partner that ends up lower is denser.
inline bool pc_can_enter(uint den, bool rises, uint targetId, thread bool &isFree) {
    if (gr_is_void(targetId)) { isFree = true; return true; }
    isFree = false;
    if (!gr_displaceable(targetId)) return false;
    const uint td = gr_density(targetId);
    return rises ? (td > den) : (td < den);
}

/// The same question with the answer thrown away -- used for the lateral
/// passability guard on diagonals, which is what stops matter tunnelling
/// through two wall cells that touch only at a corner.
inline bool pc_passable(uint den, bool rises, uint targetId) {
    bool dummy = false;
    return pc_can_enter(den, rises, targetId, dummy);
}

/// The one hash. Pure function of (INTERIOR x, y, sub-step, seed) plus the
/// cell's own regA, which is the per-grain decorrelator the contract asks for:
/// without it two adjacent grains of one material roll in lockstep.
///
/// Bit budget, disjoint so the decisions stay independent after the avalanche:
///     bits  0..7   propose: the toppleP roll
///     bits 12..14  propose: rotation of the 8-neighbour contact probe
///     bits 16..23  propose: the lateralP roll
///     bits 24..31  propose: the reaction p roll
/// pc_hash_tie (regA-free, so both threads can reproduce it) supplies:
///     bit 2   commit:  re-seed a stalled cell's FLOW bit
///     bit 8   commit:  order the class-1 mirror pair
///     bit 9   commit:  order the class-3 mirror pair
///     bit 10  commit:  order the class-4 mirror pair
///     bit 12  propose: choose between two legal diagonals
/// pc_hash_decay is a THIRD stream rather than more bits of the first, because
/// commit may evaluate it at a different gid than propose used (the thread that
/// writes a moved byte is the DESTINATION's), and reusing bits across two
/// different keyings is how you get a correlation nobody can see.
inline uint pc_hash_roll(constant GRUniforms &u, uint2 gid, uint regA) {
    return gr_hash3(gid.x, gid.y ^ (regA * 0x9E3779B9u), u.stepLo ^ (u.seed * 0x2545F491u));
}

/// Tie-break hash. MUST NOT depend on any per-cell payload: the destination
/// thread and the source thread both evaluate it for the SAME destination
/// coordinate, and they must agree.
inline uint pc_hash_tie(constant GRUniforms &u, uint2 gid) {
    return gr_hash3(gid.x, gid.y, u.stepLo ^ (u.seed * 0x2545F491u) ^ 0x5BD1E995u);
}

/// Budget-expiry roll. Only ever evaluated by the single thread that writes the
/// byte, so nothing has to agree with anything.
inline uint pc_hash_decay(constant GRUniforms &u, uint2 gid, uint regA) {
    return gr_hash3(gid.x ^ 0x7ED55D16u,
                    gid.y ^ (regA * 0x27D4EB2Fu),
                    u.stepLo ^ (u.seed * 0x2545F491u) ^ 0x165667B1u);
}

// ===========================================================================
//  regB -- THE BUDGET CHANNEL  (PRINCIPLES 7, transported-with-decrement)
// ===========================================================================
//
//  regB is an AGE. It rides along with its cell for free -- movement copies the
//  whole uchar4, so the budget is TRANSPORTED by construction -- and pc_age()
//  advances it by exactly one per step. See the long comment on decay rows in
//  GranularCommon.h for why it counts up rather than down, and for where the
//  lifetime and the product come from.
//
//  EXACTLY-ONCE IS THE WHOLE CORRECTNESS ARGUMENT. commit writes every interior
//  cell from one of six places; pc_age() is applied at the four that TRANSPORT
//  an existing occupant, and at none of the two that AUTHOR a new one (an
//  authored byte goes through gr_with_mat, which zeroes regB: newborn). Because
//  the movement map is a bijection, every occupant in the world passes through
//  exactly one of those four writes, so every occupant ages exactly once.
//
//  It is also inert for any material without a decay row: regB is not written
//  at all, so the byte-level checksum of a world whose table has no decay rows
//  is bit-identical to one built before this mechanism existed.

/// Advance one step of `b`'s budget, and fire its decay row if the budget is
/// spent. Pure function of (b, gid, u).
inline uchar4 pc_age(uchar4 b, constant GRUniforms &u, uint2 gid) {
    const uint id = gr_mat(b);
    if (gr_is_void(id)) return b;

    const int row = gr_decay_find(id);
    if (row < 0) return b;                      // no budget -> regB untouched

    const uint age = gr_regB(b);
    if (age < 255u) b.z = (uchar)(age + 1u);    // saturating, so the renderer
                                                // can always read a fuel level
    if (age < (uint)gReactions[row]._pad[0]) return b;   // still burning

    // Spent. Roll the row's p; on success the material becomes its product.
    // GR_KEEP makes the row a pure timer.
    const uint hd = pc_hash_decay(u, gid, gr_regA(b));
    if ((hd & 0xFFu) >= (uint)gReactions[row].p) return b;

    const uint nm = (uint)gReactions[row].newMover;
    return (nm == (uint)GR_KEEP) ? b : gr_with_mat(b, nm);
}

// ===========================================================================
//  PASS 0 -- PROPOSE
// ===========================================================================

/// True iff there is an unobstructed run of cells of the SAME material running
/// downward from `i` and terminating in VOID within `u.chainDepth` cells.
///
/// DOWNWARD-CLOSED BY CONSTRUCTION, which is exactly what L3 inducts on.
/// Callers must guarantee rises == 0.
///
/// In bounds unconditionally: u.halo >= u.chainDepth and the halo is STONE.
inline bool pc_can_fall_chain(device const uchar4 *src,
                              constant GRUniforms &u,
                              uint i, uint id)
{
    const uint K = u.chainDepth;
    uint p = i + u.stride;
    for (uint j = 0u; j < K; ++j) {
        const uint m = gr_mat(src[p]);
        if (gr_is_void(m)) return true;    // the run reaches vacuum
        if (m != id)       return false;   // a wall, or a different material
        p += u.stride;
    }
    return false;                          // depth exhausted -> refuse
}

/// The lateral rung, scanned outward on ONE side. Returns the distance to move
/// (0 = do not move) and whether that target is a swap rather than a void.
///
/// LOOK AND JUMP ARE DIFFERENT NUMBERS AND THIS IS THE FUNCTION WHERE THAT
/// MATTERS. The scan walks out to `look` cells to answer ONE yes/no question --
/// "is there anywhere along this row worth going?" -- and then moves the cell
/// at most `jump`. The answer sets the SETTLED ANGLE and the distance sets the
/// SPEED, and they have to be decoupled because a look long enough to flatten
/// a basin (256) is far too long to pay on the commit side (see L8 and the
/// LATERAL RUN section of the header).
///
/// `dx` is +1 or -1. `vs` is the mover's own gravity step in cells (already
/// signed by `rises`), so "below the target" and "above the mover" are written
/// once and mean the right thing for a gas.
///
/// IN BOUNDS BY THE CALLER'S CLAMP, not by the halo: `look` may exceed the halo
/// thickness, so the caller clamps it to the INTERIOR distance. That clamp is
/// exactly equivalent to letting the scan run into the halo and breaking on the
/// STONE there, and unlike the halo it cannot vary with --halo.
inline uint pc_lateral_run(device const uchar4 *src,
                           int ii, int dx, int vs,
                           uint den, bool rises,
                           uint look, uint jump, bool loaded,
                           thread bool &swapOut)
{
    uint run = 0u;               // length of the clear run, in cells
    bool swap1 = false;          // is the distance-1 target a swap?
    bool worth = loaded;         // LOADED settles the question before we start

    for (uint k = 1u; k <= look; ++k) {
        const uint ti = (uint)(ii + dx * (int)k);
        const uint mt = gr_mat(src[ti]);

        bool freeT = false;
        if (k == 1u) {
            // Distance 1 is an ordinary rung and MAY SWAP (L5b).
            if (!pc_can_enter(den, rises, mt, freeT)) break;
        } else {
            // Every cell past the first must be VOID, both as a path cell and
            // as a target: a hop is FREE-only and crosses vacuum only (L9/L10).
            if (!gr_is_void(mt)) break;
            freeT = true;
        }

        run   = k;
        swap1 = !freeT;

        // WORTH IT? -- somewhere along this row the mover could carry on
        // falling. Anything else is the height-trading no-op that never
        // terminates. See RULE 1 in the header.
        worth = worth
             || pc_passable(den, rises, gr_mat(src[(uint)((int)ti + vs)]));

        if (!freeT) break;              // an occupant is a target, not a path
        if (worth && k >= jump) break;  // nothing left to learn: stop looking
    }

    swapOut = swap1;
    // FARTHEST FIRST, then rounded DOWN onto the quantised ladder. Farthest is
    // free and is the whole levelling speed-up; the rounding is what keeps the
    // commit-side winner scan at six slots a side instead of sixty-four.
    return worth ? gr_hop_round(min(run, jump)) : 0u;
}

kernel void propose_step(device const uchar4        *src     [[buffer(0)]],
                         device uchar4              *dst     [[buffer(1)]],
                         device uchar               *intent  [[buffer(2)]],
                         constant GRUniforms        &u       [[buffer(3)]],
                         device atomic_uint         *dbg     [[buffer(4)]],
                         uint2 gid [[thread_position_in_grid]])
{
    const uint2 c = gr_cell(u, gid);
    const uint  i = gr_index(u, c);

    const uchar4 self = src[i];
    const uint   id   = gr_mat(self);
    const uint   ladder = gr_ladder(id);

    // The void proposes nothing, ever. This is the one early return, and it is
    // structural rather than an optimisation: a non-NONE intent byte on a void
    // cell would clear `swapOK` at that cell in pc_winner and silently veto
    // transpositions into vacuum.
    //
    // Note the write on every path below. propose owns every intent byte every
    // step; an early return that skipped it would let commit read step t-1's
    // intent, which is a phantom move.
    if (gr_is_void(id)) {
        intent[i] = (uchar)GR_I_NONE;
        return;
    }

    const bool rises = gr_rises(id);
    const uint den   = gr_density(id);

    // The vertical step in CELLS, signed by the material's own gravity.
    const int vs = rises ? -(int)u.stride : (int)u.stride;
    const int ii = (int)i;

    const uint h = pc_hash_roll(u, gid, gr_regA(self));

    uint out = (uint)GR_I_NONE;

    // The five rung neighbours, and the three directions the rungs map onto.
    // Hoisted out of the ladder block because the CONTACT PROBE below reuses
    // them: re-loading them there cost 2.1x on the propose pass, measured.
    // Untouched (and unread) when the ladder is empty.
    uint mV = 0u, mVL = 0u, mVR = 0u, mL = 0u, mR = 0u;
    const uint dirV  = gr_rung_dir(0u, rises);
    const uint dirVL = gr_rung_dir(1u, rises);
    const uint dirVR = gr_rung_dir(2u, rises);

    // =======================================================================
    //  THE MOVEMENT LADDER. Static matter (ladder 0) skips the whole thing and
    //  goes straight to the contact probe -- for it, EVERY direction is a move
    //  it cannot make, which is exactly the premise of PRINCIPLES 5.
    // =======================================================================
    if (ladder != 0u) {
        const uint iV  = (uint)(ii + vs);
        const uint iVL = (uint)(ii + vs - 1);
        const uint iVR = (uint)(ii + vs + 1);
        const uint iL  = (uint)(ii - 1);
        const uint iR  = (uint)(ii + 1);

        mV  = gr_mat(src[iV]);
        mVL = gr_mat(src[iVL]);
        mVR = gr_mat(src[iVR]);
        mL  = gr_mat(src[iL]);
        mR  = gr_mat(src[iR]);

        // ---- CHECK ORDER IS LOAD-BEARING ---------------------------------
        // Straight-free must be tested before the chain, and both before
        // diagonals and swaps, or pc_can_fall_chain's downward closure breaks,
        // which breaks L3, which breaks conservation for chains.
        // -------------------------------------------------------------------
        bool freeV = false;
        const bool hasV  = (ladder & (uint)GR_RUNG_V) != 0u;
        const bool okV   = hasV && pc_can_enter(den, rises, mV, freeV);

        if (okV && freeV) {
            // Free fall is DETERMINISTIC (PRINCIPLES 6): only toppling is rolled.
            out = gr_intent(dirV, (uint)GR_K_FREE);
        } else if (hasV && !rises && pc_can_fall_chain(src, u, i, id)) {
            out = gr_intent(0u, (uint)GR_K_FREE);          // chain-through
        } else if (okV) {
            out = gr_intent(dirV, (uint)GR_K_SWAP);        // sink / rise through
        } else {
            // ---- rungs 1,2: the diagonals --------------------------------
            // The lateral cell must ALSO be passable, or grains tunnel through
            // a diagonal wall seam.
            bool freeDL = false, freeDR = false;
            bool okDL = ((ladder & (uint)GR_RUNG_VL) != 0u)
                        && pc_can_enter(den, rises, mVL, freeDL)
                        && pc_passable(den, rises, mL);
            bool okDR = ((ladder & (uint)GR_RUNG_VR) != 0u)
                        && pc_can_enter(den, rises, mVR, freeDR)
                        && pc_passable(den, rises, mR);

            // toppleP is the angle-of-repose knob, and regA is inside the hash,
            // so two grains sitting side by side do not roll in lockstep. One
            // roll gates both diagonals: a refused topple is a refusal to move
            // sideways at all this step, not a biased choice of side.
            if ((h & 0xFFu) >= gr_topple_p(id)) { okDL = false; okDR = false; }

            if (okDL || okDR) {
                bool goLeft = okDL;
                if (okDL && okDR) goLeft = ((pc_hash_tie(u, gid) >> 12) & 1u) != 0u;
                const uint dd = goLeft ? dirVL : dirVR;
                const bool fr = goLeft ? freeDL : freeDR;
                out = gr_intent(dd, fr ? (uint)GR_K_FREE : (uint)GR_K_SWAP);
            } else {
                // ---- rungs 3,4: the LATERAL RUN. ---------------------------
                // Distance 1 may be a void (FREE) or a strictly-less-dense
                // displaceable occupant (SWAP, L5b). Distances 2..jump are
                // FREE-only and cross vacuum only (L8-L10). The move must be
                // WORTH SOMETHING or it is the surface no-op that never
                // terminates -- see RULE 1 and RULE 2 in the header; the
                // settled slope is arctan(1/look) and it is decided right here,
                // not in the table.
                const bool hasL = (ladder & (uint)GR_RUNG_L) != 0u;
                const bool hasR = (ladder & (uint)GR_RUNG_R) != 0u;

                if (hasL || hasR) {
                    // LOADED: something rests on this cell along its OWN
                    // gravity. For a gas that reads "something is under me",
                    // which is the same statement with the sign applied once.
                    const bool loaded = !gr_is_void(gr_mat(src[(uint)(ii - vs)]));
                    const uint jump   = gr_hop_jump(id);
                    const uint look   = gr_hop_look(id);

                    // CLAMP THE LOOK TO THE INTERIOR, not to the halo. `look`
                    // is 256 and the halo is 16, so this is a real bound and
                    // not a formality -- but it is also HALO-INVARIANT, which
                    // clamping to the padded edge would not be. It gives the
                    // same answer as running into the STONE halo and breaking.
                    const uint lookL = min(look, gid.x);
                    const uint lookR = min(look, u.size - 1u - gid.x);

                    bool swL = false, swR = false;
                    uint kL = hasL ? pc_lateral_run(src, ii, -1, vs, den, rises,
                                                    lookL, jump, loaded, swL) : 0u;
                    uint kR = hasR ? pc_lateral_run(src, ii, +1, vs, den, rises,
                                                    lookR, jump, loaded, swR) : 0u;

                    if (((h >> 16) & 0xFFu) >= gr_lateral_p(id)) { kL = 0u; kR = 0u; }

                    if (kL != 0u || kR != 0u) {
                        // FLOW is one bit of persistent momentum. Without it an
                        // unbiased per-step coin makes liquids diffuse instead
                        // of flow. It only decides SYMMETRIC cases now: on any
                        // real slope exactly one side is productive.
                        bool goRight = (kR != 0u);
                        if (kL != 0u && kR != 0u) goRight = gr_flow(self);

                        const uint k  = goRight ? kR : kL;
                        const bool sw = goRight ? swR : swL;
                        out = (k == 1u)
                            ? gr_intent(goRight ? 4u : 3u,
                                        sw ? (uint)GR_K_SWAP : (uint)GR_K_FREE)
                            : gr_hop_code(k, goRight);
                    }
                }
            }
        }
    }

    // =======================================================================
    //  CONTACT IS A FAILED MOVE (PRINCIPLES 5)
    // =======================================================================
    //  Nothing moved. Probe the EIGHT neighbours and fire one matching
    //  reaction row. Four things about that sentence are decisions:
    //
    //  ALL EIGHT NEIGHBOURS, not just the five ladder rungs. A riser's rungs
    //  are up / up-left / up-right / left / right, so a ladder-limited probe
    //  makes it structurally impossible for fire to react with the fuel
    //  BENEATH it -- and fire sits on top of its fuel, which is the whole of
    //  acceptance criterion 8. The same restriction leaves a static material,
    //  whose ladder is empty, unable to react at all -- which silently kills
    //  every row written with PLANT on the mover side. One probe set fixes
    //  both; PRINCIPLES 13 says the engine eats that, not the material.
    //
    //  BRANCH-FREE, and that is a MEASURED decision, not a style one. The
    //  obvious form -- rotate the eight directions, load one, look it up, break
    //  on the first match -- turns the gather into a chain of eight DEPENDENT
    //  device loads, each waiting on the last, and ran 2.15x slower on this
    //  pass in the 92%-packed soup scene. Issuing all eight loads at once lets
    //  them pipeline. Five of the eight are already in registers when the
    //  ladder is non-empty, so only three are genuinely new.
    //
    //  The row lookups are then folded out of the neighbour loop entirely by
    //  gr_blocker_accept(), which answers "which of the sixteen materials would
    //  match, as a blocker, for THIS mover?" in one 16-bit mask over indices
    //  that are all literals -- so it compiles to arithmetic, with no table
    //  loads at all. Testing a neighbour becomes one shift. That took the pass
    //  from 8.89 ms to 6.00 ms at 4096 soup.
    //
    //  THE PICK IS UNBIASED. Among the neighbours that DO match, one is chosen
    //  by rotating the hit mask by the hash and taking the lowest set bit. A
    //  fixed scan order would make a plant with fire on two sides always burn
    //  from the same side and a fire in a pool of oil always ignite the same
    //  neighbour; the rotation costs three instructions and removes that.
    //
    //  A MATCHING ROW, not merely an occupied neighbour: a fire pinned under a
    //  stone ledge must still find the oil beside it, and stone shadowing the
    //  scan would make that impossible.
    //
    //  The CANDIDATE-ROW MASK is the gate that keeps all of this off the hot
    //  path. It depends only on this cell's own material, so it is computed
    //  once, before any neighbour work; a material that appears on no row's
    //  mover column -- sand, stone -- gets mask 0 and does nothing here at all.
    if (out == (uint)GR_I_NONE) {
        const uint moverRows = gr_mover_rows(id);
        if (moverRows != 0u) {
            // The eight neighbours are gathered UNCONDITIONALLY and the eight
            // row lookups are done UNCONDITIONALLY, into a bitmask of which
            // directions have a matching row. There is no early break, and
            // that is the point: a break turns the gather into a chain of
            // eight DEPENDENT device loads, one latency after another, and
            // measured 2.15x slower on this pass than issuing all eight at
            // once and letting them pipeline.
            //
            // Five of the eight are already in registers when the ladder is
            // non-empty. `gr_probe` is the one that has to load, and the three
            // it adds beyond the rungs are what let a riser react DOWNWARD and
            // a static material react at all.
            const int  ss = (int)u.stride;
            const uint m0 = (ladder != 0u && !rises) ? mV  : gr_mat(src[(uint)(ii + ss)]);
            const uint m1 = (ladder != 0u && !rises) ? mVL : gr_mat(src[(uint)(ii + ss - 1)]);
            const uint m2 = (ladder != 0u && !rises) ? mVR : gr_mat(src[(uint)(ii + ss + 1)]);
            const uint m3 = (ladder != 0u)           ? mL  : gr_mat(src[(uint)(ii - 1)]);
            const uint m4 = (ladder != 0u)           ? mR  : gr_mat(src[(uint)(ii + 1)]);
            const uint m5 = (ladder != 0u &&  rises) ? mV  : gr_mat(src[(uint)(ii - ss)]);
            const uint m6 = (ladder != 0u &&  rises) ? mVL : gr_mat(src[(uint)(ii - ss - 1)]);
            const uint m7 = (ladder != 0u &&  rises) ? mVR : gr_mat(src[(uint)(ii - ss + 1)]);

            const uint accept = gr_blocker_accept(moverRows);
            uint hits = 0u;
            hits |= ((accept >> m0) & 1u) << 0;
            hits |= ((accept >> m1) & 1u) << 1;
            hits |= ((accept >> m2) & 1u) << 2;
            hits |= ((accept >> m3) & 1u) << 3;
            hits |= ((accept >> m4) & 1u) << 4;
            hits |= ((accept >> m5) & 1u) << 5;
            hits |= ((accept >> m6) & 1u) << 6;
            hits |= ((accept >> m7) & 1u) << 7;

            if (hits != 0u) {
                // Pick one contacting neighbour, WITHOUT a directional bias: a
                // fixed scan order would make a plant with fire on two sides
                // always choose the same side, and a fire in a pool of oil
                // always ignite the same neighbour. Rotate the hit mask by the
                // hash, take the lowest set bit, rotate the index back.
                const uint rot  = (h >> 12) & 7u;
                const uint spun = ((hits >> rot) | (hits << (8u - rot))) & 0xFFu;
                const uint bDir = ((uint)ctz(spun) + rot) & 7u;

                uint bm = m0;
                bm = (bDir == 1u) ? m1 : bm;   bm = (bDir == 2u) ? m2 : bm;
                bm = (bDir == 3u) ? m3 : bm;   bm = (bDir == 4u) ? m4 : bm;
                bm = (bDir == 5u) ? m5 : bm;   bm = (bDir == 6u) ? m6 : bm;
                bm = (bDir == 7u) ? m7 : bm;
                const int row = gr_reaction_pick(moverRows, bm);

                if (((h >> 24) & 0xFFu) < (uint)gReactions[row].p) {
                    out = gr_intent(bDir, (uint)GR_K_REACT);
                }
            }
        }
    }

    intent[i] = (uchar)out;
}

// ===========================================================================
//  PASS 1 -- COMMIT
// ===========================================================================
//
//  Each thread answers three questions about ITS OWN cell:
//      "who, if anyone, moves INTO me?"    -> pc_winner(c)
//      "did MY move succeed?"              -> pc_winner(dest) == me
//      "is anyone reacting AGAINST me?"    -> the blocker scan
//
//  The eight source slots that can target d. The source for direction `dir`
//  sits at d - delta(dir). Slot priority classes:
//
//    class 0   dir 0  ( source above, falling )     UNIQUE -- always first
//    class 1   dir 1, dir 2   ( falling diagonals )  mirror pair, hash bit 8
//    class 2   dir 5  ( source below, rising )       unique
//    class 3   dir 6, dir 7   ( rising diagonals )   mirror pair, hash bit 9
//    class 4   dir 3, dir 4   ( laterals )           mirror pair, hash bit 10
//
//  Class 0 having exactly one member is what makes a straight fall
//  unconditionally win, which is the whole chain-through argument (L3).
//  Each mirror pair is ordered by a single hash BIT, so expected lateral drift
//  is exactly zero.

/// FILTER, then rank (the caller ranks). `freeOK` / `swapOK` are the
/// destination-side halves of L2, hoisted out of the slot loop.
inline bool pc_slot_valid(device const uchar *intent,
                          constant GRUniforms &u,
                          uint di, bool freeOK, bool swapOK,
                          uint dir, thread uint &sOut)
{
    const int2 dl = gr_dir_delta(dir);
    const uint si = uint((int)di - dl.x - dl.y * (int)u.stride);
    const uint ic = (uint)intent[si];

    if (ic == gr_intent(dir, (uint)GR_K_FREE)) { if (!freeOK) return false; sOut = si; return true; }
    if (ic == gr_intent(dir, (uint)GR_K_SWAP)) { if (!swapOK) return false; sOut = si; return true; }
    return false;   // GR_K_REACT is deliberately unmatched (L6)
}

/// The ONE cell on the given side that could have hopped into `di`, or 0 for
/// none. `fromLeft` means the hopper sits to the LEFT of di and moved RIGHT.
///
/// Single-valued by L8: the distance is part of the code, and a nearer
/// candidate would have to be a void cell holding an intent byte.
///
/// NO EARLY BREAK, deliberately, and for the reason the contact probe gives:
/// a break turns `jump` independent byte loads into a dependent chain. These
/// are `jump` consecutive bytes of one intent row -- one or two cache lines --
/// so issuing them all and folding the result is the cheap shape.
///
/// 0 is a safe "none" sentinel: cell 0 is the top-left halo corner, which is
/// STONE, is never dispatched over, and can never be anybody's source.
inline uint pc_hop_slot(device const uchar *intent,
                        uint di, bool fromLeft, uint maxK)
{
    const int dx = fromLeft ? -1 : 1;
    uint found = 0u;

    // FIXED TRIP COUNT so this unrolls: the range clamp folds the OFFSET back
    // to zero rather than shortening the loop. Reading intent[di] instead is
    // always safe AND always fails the compare, because di is void here and the
    // void carries GR_I_NONE by construction -- but the `ok` guard is kept
    // anyway, because "it happens to fail the compare" is not a thing to rest a
    // conservation argument on.
    for (uint r = 0u; r < (uint)GR_HOP_RUNGS; ++r) {
        const uint k  = 2u << r;
        const bool ok = (k <= maxK);
        const uint si = uint((int)di + dx * (int)(ok ? k : 0u));
        found = (ok && (uint)intent[si] == gr_hop_code(k, fromLeft)) ? si : found;
    }
    return found;
}

/// Exactly one winner, chosen by a strict total order. A hash BIT selects an
/// index; hashes are never compared, so a tie cannot arise.
/// `gidD` is the INTERIOR coordinate of d (halo invariance).
inline bool pc_winner(device const uchar4 *src,
                      device const uchar  *intent,
                      constant GRUniforms &u,
                      uint2 gidD, uint di, thread uint &wOut)
{
    const bool dVoid = gr_is_void(gr_mat(src[di]));
    const uint idd   = (uint)intent[di];

    const bool freeOK = dVoid || (idd == gr_intent(0u, (uint)GR_K_FREE));
    const bool swapOK = (idd == (uint)GR_I_NONE);

    // Provably equivalent early-out: with both false no slot of any kind can
    // pass, so the eight loads would be wasted.
    if (!freeOK && !swapOK) return false;

    // class 0 -- unique, always first.
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 0u, wOut)) return true;

    const uint h = pc_hash_tie(u, gidD);

    // class 1 -- falling diagonals.
    const uint a1 = (((h >> 8) & 1u) != 0u) ? 1u : 2u;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, a1,      wOut)) return true;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 3u - a1, wOut)) return true;

    // class 2 -- unique, the riser directly below.
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 5u, wOut)) return true;

    // class 3 -- rising diagonals.
    const uint a3 = (((h >> 9) & 1u) != 0u) ? 6u : 7u;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, a3,       wOut)) return true;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 13u - a3, wOut)) return true;

    // class 4 -- laterals at distance 1. These now carry SWAP codes as well as
    // FREE ones (L5b), so the old "laterals cannot be valid unless freeOK"
    // early-out is gone: it would veto every lateral transposition.
    const uint a4 = (((h >> 10) & 1u) != 0u) ? 3u : 4u;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, a4,      wOut)) return true;
    if (pc_slot_valid(intent, u, di, freeOK, swapOK, 7u - a4, wOut)) return true;

    // class 5 -- LATERAL HOPS, distance 2..jump, one candidate per side (L8).
    // Weakest claim in the world, so it is scanned last.
    //
    // Skipped outright unless d is GENUINELY void, and that is not an
    // optimisation, it is the same test the hopper made: a hop is proposed only
    // into gr_is_void (L10). Both threads read the same immutable src byte, so
    // they cannot disagree about whether to scan.
    if (!dVoid) return false;

    // AN EXACT PRUNE, NOT A HEURISTIC. A hop of distance k >= 2 from the left
    // has the cell at di-1 on its path, and every path cell was VOID when the
    // hop was proposed. So a non-void immediate neighbour rules out that whole
    // side with one load instead of six. This is what keeps a packed world
    // (soup, the interior of any pool) off the scan entirely.
    //
    // THE CLAMP IS A BOUNDS GUARANTEE, not an optimisation. GR_HOP_JUMP (64) is
    // far larger than any sane --halo, so the scan is clamped to the INTERIOR
    // exactly as the propose-side look is. It can never exclude a real source,
    // because a real source is itself an interior cell.
    const uint maxL = min((uint)GR_HOP_JUMP, gidD.x);
    const uint maxR = min((uint)GR_HOP_JUMP, u.size - 1u - gidD.x);

    const uint sL = gr_is_void(gr_mat(src[di - 1u]))
                  ? pc_hop_slot(intent, di, true,  maxL) : 0u;   // hopper left
    const uint sR = gr_is_void(gr_mat(src[di + 1u]))
                  ? pc_hop_slot(intent, di, false, maxR) : 0u;   // hopper right

    // Mirror pair, ordered by ONE hash bit, exactly like classes 1, 3 and 4, so
    // expected drift is zero and a tie is impossible.
    const bool leftFirst = (((h >> 11) & 1u) != 0u);
    const uint first  = leftFirst ? sL : sR;
    const uint second = leftFirst ? sR : sL;
    if (first  != 0u) { wOut = first;  return true; }
    if (second != 0u) { wOut = second; return true; }

    return false;
}

/// Momentum bookkeeping, applied when a byte is written into its new home.
/// Payload bits only, so material counts cannot see it. The byte hash can,
/// which is the point: it is the stronger fingerprint.
inline uchar4 pc_retag_flow(uchar4 b, uint code) {
    if (gr_is_hop(code)) return gr_with_flow(b, gr_hop_right(code));
    const int2 dl = gr_dir_delta(gr_intent_dir(code));
    if (dl.x > 0) return gr_with_flow(b, true);
    if (dl.x < 0) return gr_with_flow(b, false);
    return b;
}

/// Is some neighbour reacting against me, and if so which row? Only called for
/// materials that appear on a blocker column at all, which is nearly nobody.
inline int pc_blocker_row(device const uchar4 *src,
                          device const uchar  *intent,
                          constant GRUniforms &u,
                          uint ci, uint myId)
{
    for (uint dir = 0u; dir < (uint)GR_DIR_COUNT; ++dir) {
        const int2 dl = gr_dir_delta(dir);
        const uint si = uint((int)ci - dl.x - dl.y * (int)u.stride);
        if ((uint)intent[si] == gr_intent(dir, (uint)GR_K_REACT)) {
            return gr_reaction_find(gr_mat(src[si]), myId);
        }
    }
    return -1;
}

kernel void commit_step(device const uchar4        *src     [[buffer(0)]],
                        device uchar4              *dst     [[buffer(1)]],
                        device const uchar         *intent  [[buffer(2)]],
                        constant GRUniforms        &u       [[buffer(3)]],
                        device atomic_uint         *dbg     [[buffer(4)]],
                        uint2 gid [[thread_position_in_grid]])
{
    const uint2 c  = gr_cell(u, gid);
    const uint  ci = gr_index(u, c);

    // ---- Q1: does anything move INTO me? RECEIVE TAKES PRECEDENCE. --------
    // Correct even when c is itself chaining away: c must become the incoming
    // material, not void. c's own occupant is simultaneously being written
    // into c + gravity by that cell's thread, so the bijection still holds.
    uint w;
    if (pc_winner(src, intent, u, gid, ci, w)) {
        // TRANSPORTED (+ its budget). The arriving occupant ages here and
        // nowhere else -- its old cell writes void or a swap partner below.
        dst[ci] = pc_age(pc_retag_flow(src[w], (uint)intent[w]), u, gid);
        return;
    }

    const uint ic = (uint)intent[ci];

    // ---- I am a HOPPER. Distance k, purely lateral, FREE-only (L8-L10). -----
    // No fast path: c is in the class-5 slot, which is scanned LAST, so the
    // full winner gather at the destination is the only honest answer.
    if (gr_is_hop(ic)) {
        const int  off  = (gr_hop_right(ic) ? 1 : -1) * (int)gr_hop_dist(ic);
        const uint di   = uint((int)ci + off);
        const uint2 gidD = uint2((uint)((int)gid.x + off), gid.y);
        uint wv = 0u;
        if (pc_winner(src, intent, u, gidD, di, wv) && wv == ci) {
            dst[ci] = gr_void_cell();   // MANUFACTURED void: nothing to age.
            return;
        }
        // Lost. Fall through to the stay path.
    } else if (ic != (uint)GR_I_NONE) {
        const uint kind = gr_intent_kind(ic);
        const uint dir  = gr_intent_dir(ic);
        const int2 dl   = gr_dir_delta(dir);
        const uint di   = uint((int)ci + dl.x + dl.y * (int)u.stride);

        // ---- I am the MOVER half of a reaction. No motion.
        if (kind == (uint)GR_K_REACT) {
            const int row = gr_reaction_find(gr_mat(src[ci]), gr_mat(src[di]));
            const uchar4 self = src[ci];
            if (row >= 0 && (uint)gReactions[row].newMover != (uint)GR_KEEP) {
                // AUTHORED. gr_with_mat zeroes regB, so the product is newborn
                // and must NOT also be aged this step.
                dst[ci] = gr_with_mat(self, (uint)gReactions[row].newMover);
            } else {
                dst[ci] = pc_age(self, u, gid);   // GR_KEEP: same matter, ages
            }
            return;
        }

        // ---- Q2: did MY move succeed? -------------------------------------
        bool won;
        if (dir == 0u) {
            // FAST PATH. c sits in the unique class-0 slot at d, which
            // pc_winner scans first, so c wins iff its own proposal is valid
            // and no gather is needed. Reproduces pc_slot_valid(dir 0)
            // exactly; keep the two in step.
            const bool dVoid = gr_is_void(gr_mat(src[di]));
            const uint idd   = (uint)intent[di];
            won = (kind == (uint)GR_K_SWAP)
                ? (idd == (uint)GR_I_NONE)
                : (dVoid || (idd == gr_intent(0u, (uint)GR_K_FREE)));
        } else {
            const uint2 gidD = uint2(int2(gid) + dl);
            uint wv = 0u;
            won = pc_winner(src, intent, u, gidD, di, wv) && (wv == ci);
        }

        if (won) {
            // Closed transposition (L5) or a vacate. The swap partner is
            // TRANSPORTED into this cell, so it ages here; manufactured void
            // has no budget to age.
            dst[ci] = (kind == (uint)GR_K_SWAP) ? pc_age(src[di], u, gid)
                                                : gr_void_cell();
            return;
        }
        // Lost. Fall through to the stay path.
    }

    // ---- I am staying put. -------------------------------------------------
    uchar4 self = src[ci];
    const uint myId = gr_mat(self);

    // Am I the BLOCKER half of somebody's reaction?
    if (gr_can_be_blocker(myId)) {
        const int row = pc_blocker_row(src, intent, u, ci, myId);
        if (row >= 0 && (uint)gReactions[row].newBlocker != (uint)GR_KEEP) {
            // AUTHORED, exactly as on the mover side: newborn, not aged.
            // This is also the COPY verb -- a row with newMover GR_KEEP and a
            // newBlocker equal to the mover's own id is how plant grows into
            // water without the engine knowing what a plant is.
            dst[ci] = gr_with_mat(self, (uint)gReactions[row].newBlocker);
            return;
        }
    }

    // A cell that TRIED to move and lost re-seeds its FLOW bit, so a parcel
    // pinned against a wall retries the other side next step instead of
    // stalling forever. Deterministic and payload-only.
    //
    // `ic != GR_I_NONE` IS LOAD-BEARING AND IS NOT AN OPTIMISATION. This used
    // to fire for every lateral-capable cell every step, which rewrote the
    // flags byte of every settled water cell forever: the world could reach a
    // fixed point in MATERIAL and never in BYTES, and --verify's bytehash
    // shimmered for eternity on a dead pond. A cell that proposed nothing has
    // nothing to retry, so there is nothing to re-seed.
    if (ic != (uint)GR_I_NONE && gr_lateral_p(myId) != 0u) {
        self = gr_with_flow(self, ((pc_hash_tie(u, gid) >> 2) & 1u) != 0u);
    }
    dst[ci] = pc_age(self, u, gid);   // TRANSPORTED in place: still ages.
}
