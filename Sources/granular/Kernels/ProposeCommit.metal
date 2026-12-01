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
//  THE DISPERSION SCAN -- L8, L9, L10, L11, L12
//  ---------------------------------------------------------------------------
//  WHY A BODY OF LIQUID IS RIGID, WHICH IS THE PROBLEM THIS SECTION SOLVES.
//  Take a cell in the middle of a pool. Down is its own material; both diagonals
//  are; both laterals are. Equal density means pc_can_enter refuses every one of
//  them, so that cell HAS NO LEGAL MOVE AT ALL. Only the skin of a body can act,
//  and the skin is one cell thick. Two consequences follow and both were visible
//  in the tank as "the wall stands there shedding droplets for four hundred
//  steps":
//
//    * A FLAT TOP SURFACE OF WIDTH W DRAINS AT ONE CELL PER STEP, because the
//      only void cell on that row that any of its W cells can reach is the ONE
//      at the end of it. Everything else on the row is its own kind. So a 65-wide
//      plateau takes 65 steps to fall by ONE ROW, which is O(W) per row and O(W)
//      rows: the peak of the tank came down at 1 row per 60 steps and the shape
//      read as a standing wall.
//    * THE FACE IS ONLY A CONVEYOR. Every cell of a vertical face can take its
//      diagonal, so 148 cells move per step -- and the net transport is still one
//      cell per step, because the face just carries away whatever the plateau
//      lets go of. High flux, zero throughput. Measuring "cells that moved" hides
//      this completely; only top_max shows it.
//
//  So the mechanism has to answer TWO questions, and they are different:
//    HOW FAR does a cell travel when it can move?   -> the dispersion column
//    WHICH cells are allowed to move at all?        -> the sliding layer, L12
//
//  A liquid never CHAINS laterally, before or after this change:
//
//      a lateral CHAIN moves into a cell that is OCCUPIED and is claimed to be
//      "provably vacating". That claim rests on L3, which holds only for
//      direction 0, so the chain is unsound and stays forbidden. Nothing below
//      claims that anybody vacates.
//
//      a lateral HOP moves into a cell that is ALREADY VOID. It asserts only
//      that nobody ARRIVES. It needs no part of L3 and cannot be falsified by
//      anybody losing a race. L12 widens what a hop may CROSS; it does not
//      touch what a hop may LAND ON, which is void and only ever void.
//
//  L8  THE HOP CLASS IS SINGLE-VALUED, BY A STRICT ORDER RATHER THAN BY LUCK.
//      THE DISTANCE IS PART OF THE CODE: a destination d tests rung k on each
//      side against exactly gr_hop_code(k, side), the code only a cell k cells
//      away could have written, so rung i and rung j are never confusable.
//
//      While every path had to be VOID this gave uniqueness for free -- a nearer
//      candidate would have had to be a void cell holding an intent byte, and the
//      void proposes nothing ever. L12 breaks that argument, because matter on a
//      path DOES propose: two cells at two different rungs on one side can both
//      hold a code naming d. Uniqueness is therefore now WON rather than
//      inherited: pc_hop_slot scans the six rungs in a FIXED ORDER, nearest
//      first, and returns the first match. One winner per side, chosen by a
//      strict total order that the destination thread and every candidate's own
//      thread evaluate identically over the same immutable intent bytes. The
//      losers simply do not move, exactly as a lateral that loses class 4 does.
//      The two sides remain a mirror pair ordered by ONE hash bit. L1 holds.
//
//      Note what is still NOT re-verified at the destination: the path. It does
//      not have to be. The path condition decides whether a proposal is MADE; the
//      winner scan only decides WHOSE proposal is honoured, and both threads read
//      the same immutable intent byte. Two evaluations of one pure function agree.
//
//  L9  A HOP NEVER PASSES THROUGH FOREIGN MATTER, so containment (criterion 10)
//      is untouched. Every cell it crosses is either VOID or THE MOVER'S OWN
//      MATERIAL at time t, and the cell it lands in is VOID. STONE is neither, so
//      a hop stops dead at a wall; and it is purely horizontal, so it cannot cut
//      a diagonal seam. The sealed vessel holds every material for 2000 steps
//      with escaped = 0, and the GR_SEAL_SHRINK positive control still fires.
//
//      A cell on the path may itself be MOVED INTO, or may move away, this step.
//      That is a rendering curiosity, not a conservation event: the hopper is
//      transported from its own cell to its own destination, and each path cell
//      is written by its own thread from its own winner. No byte is shared.
//
//  L10 A HOP IS FREE-ONLY. It never carries a SWAP, so a hop code is never
//      matched under swapOK and the hop class is skipped outright unless the
//      destination is genuinely void. Distance 1 remains an ordinary dir 3 /
//      dir 4 move and is the ONLY lateral that may swap (L5b).
//
//  L11 THE SCAN IS SUPPORT-FOLLOWING, SO IT CANNOT MANUFACTURE A DROPLET.
//      This is the lemma the previous rule did not have, and the one the flying
//      droplets came from. Walking outward, every VOID cell is classified by the
//      cell BELOW it, and there are exactly three kinds:
//
//          FLAT REST      below is not enterable. The mover stands on ground.
//          ONE-CELL LIP   below is enterable, below-below is not. It drops one.
//          DEEP LIP       both are enterable. The ground has fallen away.
//
//      The walk runs over rests and one-cell lips and STOPS DEAD at the first
//      deep lip, taking it as the target. So the target is always either ground
//      the mover comes to rest on, or the single cell at which the ground it was
//      running along ends. A mover therefore never leaves supported ground except
//      by stepping onto the edge of the drop that ends it -- which is water
//      pouring over a lip, not a cell teleporting into mid-air. The old rule
//      asked "is there ANYWHERE along this row worth going" and then travelled as
//      far as the clear run allowed, so the answer and the distance were two
//      unrelated numbers, and a cell at the face of a body in an empty tank left
//      as a detached droplet sixty-four cells downrange.
//
//      THE FLAT REST IS THE COMPLETE ANSWER TO "READS AS WET SAND". The rule this
//      replaces recognised only drops, and on a floor NOTHING is a drop, so the
//      scan came back empty every step and the only motion left was a one-cell
//      squeeze: O(width) to spread a puddle. A liquid must be able to run the
//      length of a floor in one step, and a supported cell being a destination
//      worth having is exactly what lets it.
//
//      TRAVEL IS STILL QUANTISED to the rungs 1, 2, 4 ... GR_HOP_JUMP, and
//      pc_fit does that quantising INSIDE the walk, clamped to the contiguous
//      void run the target was found in. That clamp is a conservation guard, not
//      a refinement: rounding a travel down was only ever safe because everything
//      between mover and target was vacuum, and under L12 a naively rounded
//      travel could land INSIDE the body -- a move into an occupied cell, i.e.
//      the lateral chain, i.e. duplicated mass. Every distance this scan returns
//      names a cell the scan itself read as void.
//
//  L12 THE SLIDING LAYER -- WHICH CELLS MAY CROSS THEIR OWN KIND, AND WHY THAT
//      IS BOTH SOUND AND AFFORDABLE. A hop path may now include a run of the
//      mover's OWN material id, but only for a mover that is in one of the two
//      skins a real liquid actually flows in:
//
//          FREE SURFACE   nothing along -gravity (the cell above is void), or
//          CONTACT LAYER  resting on ground that is not its own kind: the cell
//                         along +gravity is not enterable and has a different id.
//
//      SOUND, because nothing in L8-L11 or L1-L7 mentions what a path is made
//      of except L9, and L9 only needs the path to exclude matter the mover could
//      not legally be inside. Own-material is the one class that trivially
//      satisfies that: STONE is never the mover's own id (a hopper always has a
//      non-empty ladder), a foreign liquid ends the walk, and the LANDING cell is
//      still VOID and still FREE-only. The mover leaves a one-step hole behind it
//      inside its own body; that hole is filled by the ordinary straight-down
//      rung on the next step, and conservation never depended on it being filled
//      at all.
//
//      AFFORDABLE, because both skins are O(PERIMETER) and never O(AREA). The
//      pressure-locked interior -- which is most cells in every dense scene -- is
//      excluded by two register compares before any walking happens, so the 92%
//      packed `soup` pays the walk on a one-cell-thick subset. That is the whole
//      reason the gate exists; without it, every cell of a large pool would walk
//      sixty-four of its own neighbours twice per step.
//
//      WHAT IT BUYS. The flat plateau limit at the top of this section is
//      dissolved: the top row of the tank's block no longer has to hand its cells
//      one at a time to the single void at its end, because each of its cells can
//      reach a DIFFERENT void beyond that end. And the bottom row of the block --
//      the contact layer, standing on stone -- surges the length of the floor
//      instead of squeezing one cell, which undermines the column so the straight
//      rung and the chain can bring it down. Measured on --scene tank --size 256,
//      top_max (the height of the standing wall, 148 at the start):
//
//          step        40    120    400    800   1600   fixed point
//          before     153    151    139    119     79      2481
//          after      148    136     99     70     51      1232
//
//      The `before` column is a WALL with a skin running off it. The `after`
//      column is a wedge whose top surface descends.
//
//  ---------------------------------------------------------------------------
//  WHY A HEAP STOPS AT AN ANGLE THAT IS NOT 45
//  ---------------------------------------------------------------------------
//  A probability can only change the RATE at which a transition fires. It can
//  never change the SET OF STATES IN WHICH NO TRANSITION IS LEGAL, and that set
//  is what a settled pile IS. So the repose angle is decided here, in the scan,
//  and nowhere in Materials.h. Three rules decide it.
//
//  RULE 1 -- A REST NEEDS PRESSURE, A LIP DOES NOT. Write h_x for the height of
//  the matter column at x. A mover at (x, y) may take a landing spot at (x+k, y):
//
//      LIP     the cell below the target is enterable, so the target column's top
//              is at y+2 or lower: h_{x+k} <= h_x - 2. Unconditionally productive.
//      REST    the cell below the target is occupied, so h_{x+k} = h_x - 1 if the
//              mover is at the top of its own column. That is a pure HEIGHT
//              TRADE and is refused -- doing it anyway is the permanent surface
//              shimmer of FINDINGS defect 3. It is allowed only when the mover is
//              LOADED (something rests on it along its own gravity), because then
//              h_x is at least one greater and h_{x+k} <= h_x - 2 again.
//
//  Both admitted cases are exactly "this move strictly reduces sum of h^2". So
//  sum over liquid cells of h^2 is a MONOVARIANT: a non-negative integer that no
//  legal move can raise and every landing move lowers. Free fall lowers sum h.
//  Neither can run forever, and when neither is legal the world is at a fixed
//  point. THAT is why settled water stops moving instead of churning: not a
//  damping term, an exclusion. --scene tank reaches a byte-identical fixed point
//  at step 1232 and never moves again.
//
//  ONE MOVE IS NOT COVERED BY sum h^2 AND NEEDS ITS OWN ARGUMENT: travelling
//  TOWARD a lip that is further away than the rung ladder can reach, and landing
//  short of it on a rest. sum h^2 is then unchanged rather than lowered. It still
//  cannot churn, because the travel is at least half the remaining distance
//  whenever the lip is within GR_HOP_JUMP and a fixed GR_HOP_JUMP otherwise, so
//  the distance to the chosen lip STRICTLY decreases every time; and RULE 3
//  always picks a side that has a lip when one exists. The monovariant is
//  therefore lexicographic: (sum h^2, distance to the nearest reachable lip).
//
//  RULE 2 -- THE DISPERSION DISTANCE SETS THE ANGLE, THE TRAVEL CAP SETS THE
//  SPEED, AND THEY ARE DIFFERENT NUMBERS. The walk runs out to `disp` cells and
//  the mover travels at most GR_HOP_JUMP. With reach D the terminal condition on
//  a slope descending to the right is: no column within D columns of a walkable
//  run may be 2 or more below. The steepest slope that survives is one cell down
//  per D across, so the settled angle is arctan(1/D) and nothing else:
//
//      D = 1      45.00 deg   the machined pyramid -- what the old ladder gave
//      D = 2      26.57 deg   SAND    (measured 26.10 at 256, 28.37 at 512)
//      D = 256     0.22 deg   WATER -- dead level across any basin narrower
//                             than D, which is the whole of criterion 5
//
//  It is not fitted and it is not tunable: to move the repose angle you change
//  the DISPERSION CLASS, which is a ladder column, not a probability. toppleP and
//  lateralP still set the RATE at which a pile relaxes onto that angle.
//
//  The two numbers have to be separate because a reach long enough to flatten a
//  basin (256) is far too long to pay on the COMMIT side, where every void cell
//  in the world runs the winner scan. Reach is paid in propose, by cells that
//  have a walkable run along their own row; travel is paid in commit, by every
//  void cell, as six intent bytes a side.
//
//  RULE 3 -- PRODUCTIVE, THEN MOMENTUM, THEN FARTHER, THEN FLOW. A side that
//  lowers the mover is preferred to one that merely relieves pressure, and that
//  clause is first and must stay first: RULE 1's termination argument needs
//  "always picks a side that has a lip when one exists". Between two sides of
//  equal productivity the LONGER run wins, because dispersal distance is the
//  entire point of the column and a liquid that always takes the short move is
//  the wet sand this replaced.
//
//  MOMENTUM SITS BETWEEN THOSE TWO, and only when it is STRONG -- when the cell
//  actually TRAVELLED last step (a hop) rather than leaning one diagonal. Then
//  it keeps going the way it was going even if the other side is longer this
//  step. Without that, "farther wins" re-decides the side every step from
//  whatever the surface roughness happens to be, and a spreading front DITHERS
//  cell by cell instead of running: every cell is individually taking a correct
//  move and the result does not read as water moving. Three flag bits hold the
//  rung last taken; the SIDE is not stored twice, FLOW already has it.
//
//  MEASURED, --scene tank --size 256 --seed 7, wet columns of 244 -- i.e. how
//  far the front has reached:
//
//      step        8    16    20    24    28    32    36    40
//      before    153   174   188   203   214   225   241   244
//      after     157   186   207   224   233   239   241   244
//
//  The front runs up to 21 columns ahead of where it used to be and arrives 4
//  steps sooner. It costs 1.3% (2048^2, alternated, min of four).
//
//  IT CANNOT MAKE THE WORLD CHURN, which is the only real hazard: momentum
//  never ADMITS a move, it only REORDERS moves RULE 1 has already admitted, and
//  every admitted move strictly lowers the monovariant. A bias over a set of
//  moves that all decrease a well-founded quantity cannot cycle. The tank still
//  reaches a BYTE-identical fixed point (step 1305, period 1, shimmer 0) and
//  the bytehash quiesces on the same step as the mathash, which is the test
//  that the momentum bits themselves settle rather than shimmering forever.
//
//  ---------------------------------------------------------------------------
//  WHAT THIS COSTS, MEASURED
//  ---------------------------------------------------------------------------
//  --bench --size 2048 --steps 200 --batch 8, alternated against a build of the
//  tree it is compared with so machine drift cancels, min of four rounds.
//
//  L12's two skins, measured against commit 49e8f44's kernel:
//
//      scene     49e8f44    L12       delta
//      default   1.4932 ms  1.4471 ms  -3%    691 steps/s
//      soup      4.0859 ms  4.4037 ms  +8%    227 steps/s
//
//  That soup cost is L12 and is two things: the commit-side class-5 prune had to
//  weaken from "the neighbour is VOID" to "the neighbour is not STATIC", because
//  a slider's path is matter; and contact-layer cells now walk their own material.
//  `default` is slightly FASTER because the scan now stops at the first deep lip
//  instead of running the old 256-cell look.
//
//  `interiorMobile` (WATER may walk its own interior), measured against the
//  commit immediately before it, same protocol, same machine:
//
//      scene     before     this       delta
//      default   1.2820 ms  2.0659 ms  +61%   780 -> 484 steps/s
//      soup      3.8331 ms  3.8532 ms  +0.5%  261 -> 259 steps/s
//      tank      1.1065 ms  1.2009 ms  +9%    904 -> 833 steps/s
//
//  The cost lands where the water is and NOT where occupancy is: `default` pays
//  the most because its water bodies are large and homogeneous, so every interior
//  cell now runs a walk that used to be skipped; `soup` at 92% occupancy is
//  nearly free because an interior walk there breaks on foreign material almost
//  at once. PRD criterion 11 asks for 60 steps/s at 2048^2 and the worst scene in
//  the repository delivers 259, a 4.3x margin.
//
//  `wander` (a gas may defer its free straight rung), measured against the
//  commit immediately before it, same protocol, same machine, min of four:
//
//      scene     before     this       delta
//      default   2.2835 ms  2.2918 ms  +0.4%  438 -> 436 steps/s
//      soup      4.3373 ms  4.3556 ms  +0.4%  231 -> 230 steps/s
//      tank      1.3159 ms  1.3235 ms  +0.6%  760 -> 756 steps/s
//      garden    1.5997 ms  1.6187 ms  +1.2%  625 -> 618 steps/s
//      oilfire   2.0204 ms  2.0418 ms  +1.1%  495 -> 490 steps/s
//
//  It is one extra hash and one extra compare, taken only by a riser whose
//  straight rung is free, so the scenes with no gas pay only the branch. The
//  1.2% on garden is the real cost: a wandering gas runs pc_disperse on a step
//  it used to skip entirely. Worst scene 230 steps/s against a requirement of
//  60 is a 3.8x margin.
//
//  THE MEDIUM (a coarse pressure field biases the ladder), measured against the
//  commit immediately before it, same protocol, same machine, min of SIX at
//  --steps 150:
//
//      scene     before     this       delta
//      soup      3.8439 ms  4.0860 ms  +6.3%   260 -> 245 steps/s
//      default   2.0803 ms  2.2739 ms  +9.3%   481 -> 440 steps/s
//      tank      1.2034 ms  1.3835 ms  +15.0%  831 -> 723 steps/s
//      oilfire   1.2446 ms  1.4319 ms  +15.0%  804 -> 698 steps/s
//
//  ALMOST NONE OF THAT IS THIS FILE. The coupling here is one byte loaded in the
//  dispersion branch plus two compares; the delta is the two new dispatches, and
//  it is FLAT IN CELLS rather than in activity, because the 16:1 reduction
//  sweeps the world whether or not anything is happening in it -- which is why
//  the percentage is worst on the CHEAPEST scenes. See Kernels/Field.metal's
//  WHAT THIS COSTS for the per-pass split and the vector-gather measurement.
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
//    return) or swapOK is cleared at every vacuum cell.
//  * pc_age is called at exactly the four transporting writes and no others (L7).
//  * A HOP MUST STAY FREE-ONLY AND LAND ONLY ON VOID (L10). The moment a hop is
//    allowed to enter an occupied cell it becomes the lateral chain, and the
//    lateral chain duplicates mass. Note the shape of the L12 change: it widened
//    what a hop may CROSS and touched nothing about what it may LAND ON.
//  * pc_fit's `lo` argument is a CONSERVATION GUARD. Every travel must be a rung
//    lying inside the contiguous void run its target was seen in. Round a travel
//    down without that clamp and, with L12's matter paths, it lands inside the
//    body: that is a move into an occupied cell, i.e. duplicated mass.
//  * THE MEDIUM IS READ IN THE DISPERSION BRANCH AND NOWHERE ELSE, and that
//    placement is a conservation guard rather than a cost saving. A faller that
//    skipped a free straight rung, or a chain it had already earned, would be
//    claimed-as-vacating by the cell above (L3) and matter would be DESTROYED
//    with no visual symptom. The dispersion branch is provably out of that
//    reach -- pc_can_fall_chain is downward-closed, so any cell a neighbour
//    could depend on has already taken the chain branch -- and the full argument
//    is written at the read itself. Hoisting the read is a mass leak.
//  * THE FIELD ADVANCE IS A SEPARATE DISPATCH, STRICTLY AFTER COMMIT AND
//    STRICTLY BEFORE THE NEXT PROPOSE, in the same serial encoder. L1 requires
//    propose and commit to evaluate one strict total order over the SAME
//    immutable inputs, and the field is now one of those inputs. A field that
//    moved between the two passes produces no visual artifact and no immediate
//    error -- only an eventual mass discrepancy or a hash that diverges under a
//    different threadgroup shape. Scheme.swift's pass list is where it is
//    enforced; Kernels/Field.metal's header is where it is argued.
//  * pc_disperse's path test is `mt != myId -> break`. Widening it to "any
//    displaceable material" would let a hop cross a FOREIGN liquid, which is a
//    swap disguised as a free move and breaks both L9 and the density order.
//  * ONLY A RISER MAY DEFER ITS FREE STRAIGHT RUNG (the `wander` column). The
//    kernel ANDs the column with `rises` and that AND is a conservation guard:
//    a faller's free straight rung is gr_intent(0, GR_K_FREE), the one code L2
//    case (b) treats as "this cell provably vacates", and pc_can_fall_chain
//    hands that code to the cell above by reading MATERIALS rather than intents.
//    Let a faller skip it and the cell above still claims the vacancy, wins it
//    at Q1, and overwrites an occupant that did not leave. See the wander block
//    in propose for the full argument.
//  * pc_hop_slot must keep a FIXED rung order and return the FIRST match (L8).
//    Two candidates per side are now possible; a scan that returned "some" match
//    rather than a deterministically ordered one would break L1.
//  * gr_hop_code's distance encoding is what keeps rungs unconfusable. If a
//    future edit ever collapses the codes so several distances share one, the
//    winner scan must go back to verifying the path, which is a dependent walk.
//  * THE HALO'S INTENT BYTES ARE NEVER WRITTEN and both the class-4 slots and
//    the class-5 hop scan read them (up to GR_HOP_JUMP cells for the hop, one
//    cell for the laterals). They must read as GR_I_NONE == 0. That holds because
//    the buffer is a fresh shared allocation -- the OS hands out zeroed pages --
//    and propose only ever dispatches over the interior. This was already
//    load-bearing at distance 1; the hop only widens the window.
//  * The class-5 prune in pc_winner may only ever exclude a side that CANNOT
//    hold a hopper. It is now "the immediate neighbour is void or has a ladder",
//    because a slider's path is matter and only STATIC matter is impossible on
//    a path. Tightening it back to "void" silently deletes L12's moves.
//
//  ---------------------------------------------------------------------------
//  KNOWN CRUDENESS, AND ONE THING THAT IS NOT FIXABLE HERE
//  ---------------------------------------------------------------------------
//  * THE LATERAL CHAIN IS FORBIDDEN UNDER THIS SCHEME AS IT STANDS, AND THAT IS
//    A CLOSED QUESTION RATHER THAN A THEOREM. This entry used to say "AND ALWAYS
//    WILL BE"; the "always" is over-strong and is corrected here. What is true:
//    L3 depends on the chained code being scanned FIRST and being UNIQUE at its
//    destination. UNIQUENESS holds for every direction -- it is a property of the
//    code encoding, not of direction 0. Only the FIRST-SCAN PRIVILEGE is special
//    to direction 0, and that is a scheduling choice: it could be rotated per
//    sub-step as a pure function of u.stepLo without losing determinism. So the
//    obstruction is a contract change to the intent kinds, not an impossibility.
//    DO NOT BUILD IT ANYWAY, and the reason is physics rather than plumbing:
//    worked out concretely, a lateral chain translates a packed block sideways
//    at a UNIFORM RATE PER ROW, which leaves the face exactly as VERTICAL as it
//    found it. It costs most of the vertical chain's throughput and fixes
//    nothing the owner complained about. The thing that actually slopes a face
//    is interior mobility, and that shipped -- see `interiorMobile` below.
//    As it stands today: laterals live in classes 4 and 5, are scanned last, and
//    can lose, so a lateral "provably vacating" claim would sometimes be false
//    and MASS WOULD BE DUPLICATED. Neither the hop nor L12's sliding layer is
//    that: both enter VOID, so they claim only that nobody ARRIVES, never that
//    somebody LEAVES.
//  * THE PRESSURE-LOCKED INTERIOR IS UNLOCKED FOR MATERIALS THAT AUTHOR IT, and
//    still locked for everything else. This entry used to end "which was measured
//    to be the wrong trade"; THAT CLAIM IS FALSE AND IS RETRACTED -- it is not
//    reproducible. The trade was measured properly (numbers under WHAT THIS
//    COSTS, above) and it is 259 steps/s on the worst scene in the repository
//    against PRD criterion 11's requirement of 60. Note also that the cost is
//    NOT where the old note predicted: `soup` at 92% occupancy is nearly free,
//    because an interior walk there breaks on foreign material almost at once;
//    `default` pays the most, because its water bodies are large and
//    homogeneous. The gate is now `!loaded || onGround || gr_interior_mobile(id)`
//    and the third term is an authored one-bit column, set for WATER alone.
//    A POWDER STAYS LOCKED ON PURPOSE (BCRE two-phase: a granular medium really
//    does flow in a thin rolling layer over a static bulk), and so does a gas,
//    whose shape comes from dispersing into void rather than from a packed body.
//    "The scene feels like it has a medium in it" -- wind, explosions,
//    displacement -- IS A DIFFERENT WANT, and it has now SHIPPED as a different
//    thing: the coarse pressure field in Kernels/Field.metal. Read that file's
//    header before assuming it does anything here. It is not what makes a body
//    of liquid slump, it generates no hydrostatic term at all, and it will never
//    level water -- TPT itself is the evidence, its liquids generate no
//    hydrostatic pressure and do not level via pressure. What it does to this
//    file is exactly two things, both in the dispersion branch and both a
//    REORDERING rather than a legality: it can pick the side, and above a
//    threshold it can offer the against-gravity rung. It never adds a
//    displacement and it never consults, let alone overrides, pc_can_enter.
//  * A SLIDER LEAVES A ONE-STEP HOLE inside its own body, which the straight rung
//    fills on the next step. At 120 sub-steps/s it is a single frame and nobody
//    has reported seeing it; at low frame rates a dam break will look slightly
//    aerated while it is collapsing. This was measured at ~20% voids inside the
//    tank's body around step 100 when only the two skins could slide; with WATER
//    now interior-mobile the tank fills to a solid body and reaches its level
//    fixed point at step 211 instead of 1299, so the window it is visible in is
//    six times shorter.
//  * A hop crosses cells that another mover may be entering the same step, so at
//    a high frame rate a fast liquid front can read as "passing through" a single
//    stray grain. It is one cell wide and one step long and it conserves exactly.
//  * FIXED, AND KEPT HERE BECAUSE THE MEASUREMENT IS WORTH MORE THAN THE ENTRY.
//    This used to read: "GR_HOP_JUMP is a compile-time 64 and the dispersion
//    reach is a compile-time ladder topping out at 256. The reach is the only
//    number in this kernel sized against a SCENE rather than derived: a basin
//    wider than 256 columns settles into a ramp of one cell per 256. The honest
//    fix if that ever matters is to make the reach a uniform the host sets from
//    --size." It mattered -- at the shipped 2048 default that is EVERY large
//    body -- and that is now what happens (u.dispReach, set from --size).
//    The prediction was also exactly right, which is worth recording because it
//    turns a plausible argument into a law. --scene tank, 244-wide basin, 20000
//    steps, sweeping --disp-reach (the flag exists so this is measurable and so
//    the reach has a positive control):
//
//        reach        8    16    32    64   128   256
//        predicted   30    15     7     3     1     0     (244 / reach)
//        measured    30    14     7     4     2     1
//
//    Travel is now a per-material COLUMN (gr_travel) and GR_HOP_JUMP is what it
//    always really was: the width of the commit-side window, i.e. the largest
//    travel any row may name. Lowering a material's travel is free; raising
//    GR_HOP_JUMP is not.
//  * The walk is clamped to the INTERIOR, not to the halo, because 256 is far
//    wider than any sane halo. That clamp is what keeps it in bounds; it is also
//    exactly what running into the STONE halo would have done, so it costs no
//    behaviour and it keeps --halo invariance (verified: bit-identical mathash
//    and bytehash at --halo 16 / 24 / 32 / 64).
//  * The chainDepth seam (FINDINGS defect 6) and corner fraying (defect 7) are
//    untouched.
//

#include "GranularCommon.h"
#include "Thermal.h"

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
/// pc_hash_wander is a FOURTH stream for a plainer reason: the first one has
/// only bits 8..11 and 15 left, which is five bits, and a probability column is
/// /255. Taking eight correlated bits would have coupled the wander roll to the
/// topple roll -- and a wandering cell rolls toppleP in the very same step, in
/// the dispersion scan it was just handed to. Same keying as pc_hash_roll
/// (interior gid, sub-step, seed, the cell's own regA), different constant.
inline uint pc_hash_roll(constant GRUniforms &u, uint2 gid, uint regA) {
    return gr_hash3(gid.x, gid.y ^ (regA * 0x9E3779B9u), u.stepLo ^ (u.seed * 0x2545F491u));
}

/// Tie-break hash. MUST NOT depend on any per-cell payload: the destination
/// thread and the source thread both evaluate it for the SAME destination
/// coordinate, and they must agree.
inline uint pc_hash_tie(constant GRUniforms &u, uint2 gid) {
    return gr_hash3(gid.x, gid.y, u.stepLo ^ (u.seed * 0x2545F491u) ^ 0x5BD1E995u);
}

/// The wander roll. Evaluated ONLY by the propose pass, only at the source
/// cell's own gid, only from the source cell's own regA and the sub-step -- so
/// it is exactly the "source cell's own state at time t" the flags contract in
/// GranularShaderTypes.h demands, and --halo cannot see it because the gid is
/// the INTERIOR coordinate.
inline uint pc_hash_wander(constant GRUniforms &u, uint2 gid, uint regA) {
    return gr_hash3(gid.x ^ 0x1B873593u,
                    gid.y ^ (regA * 0x85EBCA6Bu),
                    u.stepLo ^ (u.seed * 0x2545F491u) ^ 0x27220A95u);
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
    if (age < (uint)gReactions[row].lifetime) return b;   // still burning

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

/// The rung a landing spot at distance `k` is actually TRAVELLED at: the
/// largest ladder rung (1, 2, 4, ... GR_HOP_JUMP) that is <= k and >= `lo`,
/// where `lo` is the first cell of the contiguous VOID run the spot sits in.
/// 0 means no rung lands inside that run at or before k.
///
/// THE `lo` BOUND IS A CONSERVATION GUARD, NOT A REFINEMENT. Rounding a travel
/// down is only safe while everything between the mover and the target is void,
/// which was automatic when a hop path had to be vacuum. The sliding layer (L12)
/// lets the walk cross the mover's own material, so a naively rounded travel can
/// land INSIDE the body -- a move into an occupied cell, which is exactly the
/// lateral chain that duplicates mass. Clamping the rung to the run the target
/// was seen in makes the landing cell one this scan personally read as void.
/// `cap` is the MOVER'S OWN travel (gr_travel), not GR_HOP_JUMP. Lowering it
/// per material is free on the commit side: commit does not know who proposed,
/// so it always scans all GR_HOP_RUNGS slots, and a material that never emits
/// the far ones simply never wins them.
inline uint pc_fit(uint k, uint lo, uint cap) {
    const uint hi = min(k, cap);
    if (hi < lo || lo == 0u) return 0u;
    const uint v = gr_hop_round(hi);        // largest rung <= hi
    return (v >= lo) ? v : 0u;
}

/// THE DISPERSION SCAN, walked outward on ONE side from distance 2. Returns the
/// TRAVEL DISTANCE (0 = do not move on this side) and, in `isDrop`, whether the
/// scan found a DROP within reach.
///
/// TWO KINDS OF LANDING SPOT, AND THE SECOND ONE IS THE WHOLE FIX (L11). Every
/// cell the scan walks over is VOID; what distinguishes them is the cell BELOW:
///
///     DROP   the cell below the target is ENTERABLE -- the mover can carry on
///            falling once it lands there. This is a lip, a hole, a step down.
///     REST   the cell below the target is NOT enterable -- the mover comes to
///            a stop there, standing on ground. This is a floor, a ledge, the
///            surface of a pool one cell lower than the mover's own.
///
/// The rule this replaced knew only about DROPS. That is why water crawled: on
/// a flat floor NOTHING is a drop, so the scan came back empty every step and
/// the only motion left was the one-cell LOADED squeeze -- O(width) to spread,
/// which is exactly the corpus's "reads as wet sand". A liquid on a floor must
/// run the length of the floor in one step, and it can only do that if a
/// SUPPORTED cell counts as somewhere worth going.
///
/// NEAREST DROP, FARTHEST REST. Those are not two policies, they are the same
/// one: GO AS FAR AS YOU CAN WHILE STAYING ON THE GROUND, AND STOP THE MOMENT
/// THE GROUND FALLS AWAY. A mover therefore never leaves the ground it is
/// standing on except by stepping onto the one cell where that ground ends --
/// so it can never be launched into mid-air, which is what threw detached
/// droplets sixty-four cells across an empty tank (L11).
///
/// DISTANCE 1 IS THE CALLER'S JOB and is not scanned here. The five distance-1
/// neighbours are already in the caller's registers (re-loading them measured
/// 2.1x on this pass), distance 1 is the only distance that may SWAP rather than
/// enter a void, and a distance-1 DROP is a DIAGONAL rather than a lateral. The
/// caller enters this function only when distance 1 is VOID and is not a drop,
/// which is exactly the precondition the k >= 2 path needs: every cell this loop
/// walks over is VOID, so the travel it authorises crosses vacuum only (L9,L10).
/// `best` carries the distance-1 verdict in (1 = it was a REST, 0 = nothing).
///
/// THE SEARCH RUNS TO `disp`; THE TRAVEL IS CAPPED AT `cap`. They are different
/// numbers because they buy different things, and they are now different
/// COLUMNS because they buy them per material:
///
///     disp = gr_disp(id, u.dispReach)   the SETTLED ANGLE, arctan(1/disp).
///            Paid in propose, only by cells with a clear run along their own
///            row. This is the shape a material comes to rest in.
///     cap  = gr_travel(id)              the SPEED, in cells per step. Bounded
///            by GR_HOP_JUMP because commit scans one slot per legal distance
///            on every void cell in the world (L8) and cannot know who
///            proposed. This is how long it takes to get there.
///
/// Splitting them is what lets viscosity exist on screen. Water and oil settle
/// at 0.22 and 3.58 degrees, which is a difference you have to wait seconds to
/// read; water and oil travelling 64 and 4 cells a step is a difference you can
/// see in a glance. Both halves are real viscosity and the table now says both.
/// A LOADED mover stops scanning once it holds a full-cap REST, because a drop
/// found beyond that point would round to the same travel anyway.
///
/// `dx` is +1 or -1. `vs` is the mover's own gravity step in cells (already
/// signed by `rises`), so "the cell below the target" is written once and means
/// the right thing for a gas.
///
/// IN BOUNDS BY THE CALLER'S CLAMP, not by the halo: `disp` may exceed the halo
/// thickness, so the caller clamps it to the INTERIOR distance. That clamp is
/// exactly equivalent to letting the scan run into the halo and breaking on the
/// STONE there, and unlike the halo it cannot vary with --halo.
inline uint pc_disperse(device const uchar4 *src,
                        int ii, int dx, int vs,
                        uint den, bool rises, uint disp, uint cap, uint myId,
                        bool loaded, bool slider, bool crossed,
                        uint best, bool bestProd, thread bool &prodOut)
{
    uint bestAny = best;        // best TRAVEL so far -- already a legal rung
    bool anyProd = bestProd;    // ...and whether its target is productive
    // `runStart` is the distance at which the current contiguous VOID run
    // begins, or 0 while the walk is inside matter. Every travel this function
    // returns is a rung lying INSIDE that run, so the cell it lands on was seen
    // to be void with its own eyes. That is the whole bounds argument.
    uint runStart = crossed ? 0u : 1u;

    for (uint k = 2u; k <= disp; ++k) {
        const uint ti = (uint)(ii + dx * (int)k);
        const uint mt = gr_mat(src[ti]);

        if (!gr_is_void(mt)) {
            // THE SLIDING LAYER (L12). A run of the mover's OWN material is a
            // PATH, not a wall -- but only for a slider, and only as far as the
            // travel cap can reach. Anything that is not the mover's own kind
            // ends the walk, which is what keeps STONE opaque and containment
            // (L9) intact.
            if (!slider || mt != myId || k >= cap) break;
            runStart = 0u;                  // a new void run starts after this
            continue;                       // matter is never a landing spot
        }
        if (runStart == 0u) runStart = k;

        // The rung this k would actually be travelled at. 0 means "no rung of
        // the ladder lands inside this void run at or before k", i.e. the spot
        // exists but is unreachable in one step.
        const uint t = pc_fit(k, runStart, cap);

        // Does landing here LOWER the mover? That is the whole of RULE 1's
        // productivity test, and it is one load.
        const bool prodHere = pc_passable(den, rises,
                                          gr_mat(src[(uint)((int)ti + vs)]));

        if (prodHere && pc_passable(den, rises,
                                    gr_mat(src[(uint)((int)ti + 2 * vs)]))) {
            // DEEP LIP -- the ground has fallen away by TWO or more. The walk
            // ENDS here: a mover never steps over a lip to reach something
            // beyond it, which is the clause that makes a detached droplet
            // impossible (L11).
            if (t != 0u) { prodOut = true; return t; }
            prodOut = anyProd;
            return bestAny;
        }

        // ONE-CELL LIP (prodHere) or FLAT REST (!prodHere). Either is a landing
        // spot and the walk runs on over both. FARTHEST WINS, and at equal
        // travel a lip beats a rest because it needs no pressure. The flat rest
        // is the case the old rule had no name for, and the whole reason water
        // crawled: on a floor EVERY cell is one of these.
        if (t != 0u && (t > bestAny || (t == bestAny && prodHere))) {
            bestAny = t;
            anyProd = prodHere;
        }
        if (k > cap && (loaded || anyProd)) break;
    }
    prodOut = anyProd;
    return bestAny;
}

kernel void propose_step(device const uchar4        *src     [[buffer(0)]],
                         device uchar4              *dst     [[buffer(1)]],
                         device uchar               *intent  [[buffer(2)]],
                         constant GRUniforms        &u       [[buffer(3)]],
                         device atomic_uint         *dbg     [[buffer(4)]],
                         device const uchar         *fbias   [[buffer(8)]],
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

        // ---- THE WANDER (PRD_PARITY item 5) -------------------------------
        // A GAS THAT CAN RISE ALWAYS DOES, AND THAT IS WHY A PLUME IS A SLAB.
        // The straight rung is deterministic (PRINCIPLES 6 -- only toppling is
        // rolled), so a riser with void above it takes the same move every
        // step until something is in the way. In a chamber the only thing ever
        // in the way is the CEILING, so the whole of the sideways machinery --
        // the diagonal rungs, the FLOW bit, the momentum bits, pc_disperse --
        // is dead code for a gas until it has already finished rising, at
        // which point it levels out under the roof and paints the room. Smoke
        // therefore read as a recolour of whatever burned rather than as
        // anything plume-shaped.
        //
        // `wander` is the authored probability that this cell DEFERS the free
        // straight rung for one step and asks the dispersion scan instead. The
        // scan then answers with a diagonal (or a short hop), momentum keeps
        // the answer coherent step to step, and a rising column widens with a
        // ragged edge instead of extruding a rectangle.
        //
        // THE `rises` AND IS A CONSERVATION GUARD, NOT A STYLE CHOICE, and it
        // is the only subtle thing in this item. Read L3 again: the commit pass
        // treats gr_intent(0, GR_K_FREE) -- and ONLY that code -- as "this cell
        // provably vacates", and pc_can_fall_chain hands that code to the cell
        // above by reading MATERIALS, not intents. Suppose a FALLER skipped its
        // free straight rung. The cell above it has already emitted the chain
        // code on the strength of the material run below; at commit, pc_winner
        // at the skipping cell finds slot 0 valid (case b) and moves the upper
        // occupant IN, while the skipping cell's own occupant leaves sideways
        // -- or, worse, does not, and Q1's "receive takes precedence" overwrites
        // it. Either way a cell's worth of matter is destroyed. A RISER cannot
        // be in that position: its straight rung is direction 5, L3 says in as
        // many words that nobody may ever depend on a riser vacating, and
        // pc_can_fall_chain is itself restricted to rises == 0. So the gate is
        // sound exactly for risers, and it is enforced HERE rather than left as
        // a warning on the table, so that a future author who sets the column
        // on a liquid gets nothing instead of a silent mass leak.
        const bool wander = rises && okV && freeV
                          && (pc_hash_wander(u, gid, gr_regA(self)) & 0xFFu)
                             < gr_wander(id);

        // ===================================================================
        //  THE MEDIUM (PRD_PARITY item 6, Kernels/Field.metal)
        // ===================================================================
        //  ONE BYTE, READ HERE AND NOWHERE ELSE IN THE SIMULATION. It is the
        //  local pressure gradient already quantised to A SIGN PER AXIS WITH A
        //  DEADBAND, so what crosses this line cannot name a distance and
        //  cannot name a legality -- only a preference. `u.medium` is the kill
        //  switch (GR_MEDIUM=0): the field is still advanced and still
        //  displayed under it and only this read stops, which is the positive
        //  control for every claim made about coupling out.
        //
        //  It is read HERE, ahead of the ladder, and it used to be read in the
        //  dispersion branch below. THAT MOVE IS THE DIFFERENCE BETWEEN A
        //  SURFACE THAT JITTERS AND A BURST THAT THROWS, and it was made
        //  because the old placement was MEASURED INSUFFICIENT rather than
        //  because it looked tidier here:
        //
        //    In the dispersion branch the lift can only reach a mover that
        //    CANNOT FALL -- i.e. one still resting on the body. It hops one
        //    cell into the air, and on the very next step it is a mover WITH
        //    VOID BELOW IT, which is the first branch, so it falls straight
        //    back. The ceiling on the whole mechanism was therefore ONE CELL,
        //    forever, at any field strength. Measured on `burst`, 400 steps,
        //    5031 lifts proposed: the topmost ash cell reached row 231 against
        //    a starting surface of row 232. One row. That is a shimmer, and it
        //    is exactly the "only the cells at the reaction changed" picture
        //    the item names as WRONG.
        //
        //  Offered ahead of the fall, the same one-cell rung REPEATS while the
        //  gradient holds, so a grain climbs one cell per step for as long as
        //  the burst can push it and then falls back when it cannot. That is a
        //  throw with a range set by the FIELD's own falloff -- which is why
        //  the displacement gradient this buys falls off with distance without
        //  anything having to say so.
        //
        //  IT STILL ADDS NO DISPLACEMENT (one cell, like every other rung),
        //  STILL NEVER OVERRIDES pc_can_enter, and still cannot touch the
        //  density order, the lateral passability guard or the sealed vessel.
        //  What it DOES suspend, and this is stated rather than hidden, is the
        //  sum-h^2 monovariant: an against-gravity move raises it, so a scene
        //  under a live source is not required to quiesce. It resumes the
        //  moment the source stops, because the field decays geometrically to
        //  exactly zero and an inert scene's field is identically zero.
        //
        //  ---- WHY THE HOIST IS SAFE FOR L3, WHICH IS THE ONLY THING IT COULD
        //  ---- HAVE BROKEN, AND THE ARGUMENT CHANGED WHEN THE CODE MOVED.
        //
        //  L3: commit treats gr_intent(0, GR_K_FREE) -- and only that code --
        //  as "this cell provably vacates", and pc_can_fall_chain hands that
        //  code to the cell ABOVE by reading MATERIALS rather than intents. A
        //  faller that skipped a rung it had been claimed on would be
        //  claimed-as-vacating and would not go: matter destroyed, silently,
        //  with no visual symptom. In the dispersion branch that was excluded
        //  by REACHABILITY -- a claimed cell takes the chain branch, not that
        //  one. Here it is excluded by the LIFT'S OWN PRECONDITION, which is
        //  strictly stronger and does not depend on where this block sits:
        //
        //    A cell P claims the cell C below it vacates only via
        //    pc_can_fall_chain(P), whose loop refuses at the FIRST cell whose
        //    material is not P's own. So P claims C only if mat(C) == mat(P).
        //    C's lift target is that same cell P, and the lift is offered only
        //    if pc_can_enter(den(C), rises, mat(P)) -- which for equal
        //    materials is equal density, and pc_can_enter demands STRICTLY
        //    less dense (strictly more, rising). So a claimed cell can never
        //    satisfy the lift, in this branch or any other. QED, and note the
        //    proof never mentions the ladder order, which is why the hoist is
        //    the same proof and not a weaker one.
        //
        //  Two corollaries worth writing down because a future edit will want
        //  to know them. FIRST, the emitted direction cannot be mistaken for
        //  the chain code: a faller's against-gravity rung is direction 5, and
        //  the chain code is direction 0. A riser's IS direction 0 with
        //  GR_K_FREE, and that is sound for the reason L3 gives -- it is
        //  emitted only into VOID, slot 0 at the target is scanned first, so
        //  the move cannot lose and the cell really does vacate -- and no
        //  riser is ever claimed anyway, since pc_can_fall_chain is only
        //  reached under !rises. SECOND, a lift that LOSES its winner scan is
        //  harmless precisely because nobody may depend on this cell: that is
        //  the same fact, used in the other direction.
        // ===================================================================
        const uint push = ((u.medium & (uint)GR_MEDIUM_ON) != 0u)
                        ? (uint)fbias[gr_field_of_cell(u, gid)] : 0u;

        // The against-gravity rung, offered only when |grad p| along the
        // gravity axis is at or over GR_F_LIFT. The material ABOVE is loaded
        // ONLY on the strong-push path: it is one extra byte of grid for the
        // few cells the burst is actually shoving, instead of one for every
        // mover in the world on every step.
        //
        //  AND IT IS BOUNDED BY THE KICK BUDGET (flags bits 4..5). A cell may
        //  take this rung at most GR_KICK_MAX times before it has to come to
        //  REST, and only staying put clears the count. Without that bound the
        //  hoisted rung is not a throw, it is gravity switched off: measured,
        //  `oilfire` ended step 220 with its whole oil pool hanging in the top
        //  half of a sealed chamber over a bare floor, because a continuous
        //  fire holds the gradient over the threshold indefinitely. See the
        //  bit's own note in GranularShaderTypes.h.
        bool thrown = false;
        if ((push & (uint)GR_PUSH_YSTRONG) != 0u
            && gr_kick(self) < (uint)GR_KICK_MAX
            && (!rises || !(okV && freeV))
            && (rises ? ((push & (uint)GR_PUSH_YD) != 0u)
                      : ((push & (uint)GR_PUSH_YU) != 0u))) {
            bool frA = false;
            const uint mAbove = gr_mat(src[(uint)(ii - vs)]);
            if (pc_can_enter(den, rises, mAbove, frA)) {
                out = gr_intent(gr_rung_dir(0u, !rises),
                                frA ? (uint)GR_K_FREE : (uint)GR_K_SWAP);
                thrown = true;
                // THE INSTRUMENT, and read its name literally: this counts
                // rungs PROPOSED, not moves that won. A proposal can still
                // lose its winner scan at the destination. The count of moves
                // that WON is GR_DBG_LIFT_WON, tallied in commit; the count of
                // cells actually displaced upward is the THROW instrument in
                // Measure.swift, which reads the world instead of the kernel.
                // --verify only (GR_MEDIUM_COUNT): an atomic whose contention
                // scales with how busy the medium is has no business inside a
                // --bench number. It is an ADDITION OF ONES, so the total is
                // order-independent, and it feeds nothing back, so it cannot
                // perturb the run it is measuring.
                if ((u.medium & (uint)GR_MEDIUM_COUNT) != 0u) {
                    atomic_fetch_add_explicit(&dbg[GR_DBG_LIFT], 1u,
                                              memory_order_relaxed);
                }
            }
        }

        if (thrown) {
            // The medium has already answered for this cell.
        } else if (okV && freeV && !wander) {
            // Free fall is DETERMINISTIC (PRINCIPLES 6): only toppling is rolled.
            out = gr_intent(dirV, (uint)GR_K_FREE);
        } else if (hasV && !rises && pc_can_fall_chain(src, u, i, id)) {
            out = gr_intent(0u, (uint)GR_K_FREE);          // chain-through
        } else if (okV && !freeV) {
            // Sink / rise THROUGH a less dense occupant. The `!freeV` is new
            // and is behaviour-preserving when `wander` is false: the first
            // branch has already taken every (okV && freeV) case. It exists so
            // that a wandering riser falls through to the scan instead of
            // emitting a SWAP into a cell it has just decided not to enter.
            out = gr_intent(dirV, (uint)GR_K_SWAP);
        } else {
            // ===============================================================
            //  THE DISPERSION SCAN -- ONE decision, not two.
            // ===============================================================
            //  It cannot go down. So it asks its row ONE question: HOW FAR CAN I
            //  GO WHILE STAYING ON THE GROUND, AND WHERE DOES THAT GROUND END?
            //  The answer is a side and a rung, and everything else follows:
            //
            //      distance 1, LIP  -> the DIAGONAL on that side. That test is
            //                      EXACTLY the old okDL / okDR (target enterable
            //                      AND the cell below it enterable), so nothing
            //                      about the diagonal's legality has changed --
            //                      but WHICH diagonal a cell takes is now decided
            //                      by the scan rather than by a coin. See RULE 3.
            //      distance 1, REST -> an ordinary lateral, and the only lateral
            //                      that may SWAP (L5b). Needs pressure (RULE 1).
            //      rung k >= 2  -> a lateral hop of exactly k cells. pc_fit has
            //                      already quantised it and already proved the
            //                      landing cell void (L11).
            //      no answer    -> it does not move at all.
            //
            //  The three rungs are one mechanism because they are one question.
            //  The old ladder asked the diagonals first and only reached the
            //  lateral scan when BOTH diagonals were blocked, which meant a
            //  liquid at the face of a body -- diagonal open into the void --
            //  never ran the scan at all, and its whole dispersion column was
            //  dead code exactly where a liquid needs it most.
            const bool hasVL = (ladder & (uint)GR_RUNG_VL) != 0u;
            const bool hasVR = (ladder & (uint)GR_RUNG_VR) != 0u;
            const bool hasL  = (ladder & (uint)GR_RUNG_L)  != 0u;
            const bool hasR  = (ladder & (uint)GR_RUNG_R)  != 0u;

            // LOADED: something rests on this cell along its OWN gravity. For a
            // gas that reads "something is under me", which is the same sentence
            // with the sign applied once. It is the pressure term, and RULE 1
            // is what it licenses: a loaded mover may take a REST, an unloaded
            // one may not.
            const uint mA = gr_mat(src[(uint)(ii - vs)]);
            const bool loaded = !gr_is_void(mA);

            // THE MEDIUM'S bias byte for this cell was read ABOVE, ahead of
            // the ladder, and `push` is still in scope here. The steering use
            // of it is in the dispersion scan below; the against-gravity rung
            // it can add has already been decided, and if it fired this branch
            // was never reached.

            // THE SLIDING LAYER (L12). A cell in the middle of a body of its own
            // material is pressure-locked: down is its own kind, both diagonals
            // are, both laterals are, and equal density forbids every swap. It
            // has no move AT ALL, which is why a body of liquid is rigid and only
            // its skin can act. Two skins are not rigid, and they are the two a
            // granular medium flows in:
            //     the FREE SURFACE -- nothing along -gravity, and
            //     the CONTACT LAYER -- resting on ground that is not its own kind.
            // These may always cross their own material on the way to a landing
            // spot, and they are cheap: both sets are O(perimeter), never O(area),
            // so the walk is paid by a one-cell-thick subset of the world.
            //
            // AND THE INTERIOR, FOR A MATERIAL THAT AUTHORS IT. Two skins are the
            // right answer for a POWDER and the wrong one for a LIQUID, and the
            // difference is physics rather than budget: the BCRE two-phase model
            // of granular media has a powder flowing in a thin rolling layer over
            // a static bulk, so perimeter-speed collapse IS a sand pile -- while
            // for water it is the defect the owner reported. With the skins alone,
            // `loaded` is true for every row of a tank but the top and `onGround`
            // false for every row but the bottom, so exactly TWO rows of a
            // ~100-row body are sliders, ~98% of the interior never enters
            // pc_disperse at all, and the dam break's right face stays DEAD
            // VERTICAL: nothing makes the bottom of the face move faster than the
            // top. `interiorMobile` is the authored one-bit column that says which
            // materials are the second kind. It is 1 for WATER alone today.
            //
            // WHY THIS IS SOUND, restated because widening a gate looks alarming:
            // it changes what a hop may CROSS and NOTHING about what it may LAND
            // ON. A hop still lands only on VOID (L10), so it claims only that
            // nobody arrives, never that somebody leaves; pc_fit's `lo` clamp
            // still requires the landing rung to lie in a void run the walk read
            // itself; pc_disperse's `mt != myId -> break` still stops dead at
            // foreign material, so L9 containment is untouched; and pc_hop_slot
            // still scans rungs nearest-first, so L8 uniqueness does not care how
            // many cells are eligible to propose.
            //
            // WHY IT IS NOT A DISPERSION THRESHOLD. `gr_disp(id) > 16` selects
            // exactly WATER, SMOKE and STEAM out of the current table, which is
            // close enough to look principled and is a coincidence: it would
            // capture any future material that merely reaches far, and it gives
            // the two gases a walk that buys their shape nothing (a plume is not
            // a packed homogeneous body). PRINCIPLES 2 wants a column; PRINCIPLES
            // 12 wants a rank, not a guess. This is the column.
            const bool onGround = !pc_passable(den, rises, mV) && (mV != id);
            const bool slider   = !loaded || onGround || gr_interior_mobile(id);

            // ---- distance 1, entirely from registers ----------------------
            // The lateral cell must be ENTERABLE -- the corner-touch guard that
            // stops matter tunnelling through a diagonal wall seam -- and then
            // the cell below it decides which KIND of landing spot it is:
            //     LIP   the cell below the target is enterable. At distance 1
            //           that IS the diagonal rung, and it is productive without
            //           pressure because the target column is two lower.
            //     REST  otherwise. An ordinary distance-1 lateral, and a pure
            //           height trade unless the mover is LOADED (RULE 1).
            // `deep` additionally asks whether the ground at the lip is TWO or
            // more below; only a deep lip ENDS the run (see pc_disperse).
            bool fL1 = false, fR1 = false;
            const bool tgtL = pc_can_enter(den, rises, mL, fL1);
            const bool tgtR = pc_can_enter(den, rises, mR, fR1);
            const bool lipL = tgtL && pc_passable(den, rises, mVL);
            const bool lipR = tgtR && pc_passable(den, rises, mVR);
            const bool deepL = lipL && pc_passable(den, rises,
                                     gr_mat(src[(uint)(ii + 2 * vs - 1)]));
            const bool deepR = lipR && pc_passable(den, rises,
                                     gr_mat(src[(uint)(ii + 2 * vs + 1)]));

            // ---- distances 2..disp ---------------------------------------
            // Only reachable when distance 1 is VOID (fL1 / fR1) and is not
            // itself a drop: the scan crosses vacuum only, and a drop ends it.
            // A material with no lateral rung on a side is clamped to 1 there,
            // so it keeps its diagonal and gains nothing.
            //
            // CLAMP THE SCAN TO THE INTERIOR, not to the halo. `disp` is up to
            // 256 and the halo is 16, so this is a real bound and not a
            // formality -- but it is also HALO-INVARIANT, which clamping to the
            // padded edge would not be. It gives the same answer as running
            // into the STONE halo and stopping.
            const uint disp  = gr_disp(id, u.dispReach);
            const uint cap   = gr_travel(id);
            const uint dispL = min(hasL ? disp : 1u, gid.x);
            const uint dispR = min(hasR ? disp : 1u, u.size - 1u - gid.x);

            // A slider may ALSO start the scan when distance 1 is its own
            // material -- that is the whole point of L12 -- and it then enters
            // the loop with `crossed` already true, so nothing it lands on can
            // be rounded back inside the body.
            const bool pathL = slider && (mL == id);
            const bool pathR = slider && (mR == id);

            bool prodL = lipL, prodR = lipR;
            // 0 UNLESS THE SCAN RUNS. The scan is skipped outright when the
            // medium has already handed this cell its against-gravity rung --
            // that is what "reorders what a mover TRIES FIRST" means -- and
            // leaving both rungs at 0 makes every clause below inert without
            // re-indenting the block.
            uint kL = 0u, kR = 0u;
            if (out == (uint)GR_I_NONE) {
            if      (deepL)        { kL = 1u; }
            else if (fL1 || pathL) { kL = pc_disperse(src, ii, -1, vs, den, rises,
                                                      dispL, cap, id, loaded, slider, !fL1,
                                                      fL1 ? 1u : 0u, lipL, prodL); }
            else                   { kL = tgtL ? 1u : 0u; }   // a distance-1 SWAP
            if      (deepR)        { kR = 1u; }
            else if (fR1 || pathR) { kR = pc_disperse(src, ii, +1, vs, den, rises,
                                                      dispR, cap, id, loaded, slider, !fR1,
                                                      fR1 ? 1u : 0u, lipR, prodR); }
            else                   { kR = tgtR ? 1u : 0u; }
            }

            // RULE 1 -- A REST NEEDS PRESSURE, A LIP DOES NOT. Landing on
            // supported ground exactly level with the mover's own column is a
            // pure HEIGHT TRADE unless something is pushing from above; doing it
            // anyway is the permanent surface shimmer of FINDINGS defect 3.
            // Landing at a lip is unconditionally productive because the target
            // column is at least two lower. Filter here, BEFORE the side is
            // chosen, or the choice can pick a side it is not allowed to take.
            if (!loaded) {
                if (!prodL) kL = 0u;
                if (!prodR) kR = 0u;
            }

            if (kL != 0u || kR != 0u) {
                // RULE 3 -- PRODUCTIVE, THEN MOMENTUM, THEN FARTHER, THEN FLOW.
                //
                // A side that lowers the mover is preferred to one that merely
                // relieves pressure. That clause is FIRST and stays first: RULE
                // 1's termination argument needs "always picks a side that has
                // a lip when one exists", so nothing may outrank productivity.
                //
                // MOMENTUM IS SECOND, AND ONLY WHEN IT IS STRONG. A cell that
                // HOPPED last step -- that actually travelled, rather than
                // leaning one diagonal -- keeps going the way it was going even
                // when the other side offers a longer run this step. Without
                // it, "farther wins" re-decides the side every step from
                // whatever the surface roughness happens to be, and a spreading
                // front DITHERS left/right cell by cell instead of running: the
                // cells are each individually taking a correct move, and the
                // result does not read as water moving. A weak momentum (one
                // diagonal, one lateral) only breaks exact ties, which is what
                // the single FLOW bit already did.
                //
                // WHY THIS CANNOT MAKE THE WORLD CHURN, which is the only real
                // hazard: momentum never admits a move: it only REORDERS moves
                // RULE 1 has already admitted, and every admitted move strictly
                // lowers the monovariant (sum of h^2, then distance to the
                // nearest reachable lip). A bias over a set of moves that all
                // decrease a well-founded quantity cannot cycle. Conservation
                // and the seal are untouched for the same reason from the other
                // side: this changes what a mover TRIES FIRST, never what it
                // may LAND ON -- that is pc_can_enter, and it is not consulted
                // here. --scene tank still reaches a byte-identical fixed point.
                //
                // THE MEDIUM SITS BETWEEN PRODUCTIVITY AND MOMENTUM, which is
                // exactly where GR_F_MOM already feeds in, and it is above
                // momentum for the reason momentum is above distance: a cell
                // that is being shoved should go where it is shoved, not where
                // it happened to be going. It is BELOW productivity and must
                // stay there -- RULE 1's termination argument needs "always
                // picks a side that has a lip when one exists", and nothing may
                // outrank that. It also only ever chooses BETWEEN TWO SIDES
                // THE SCAN HAS ALREADY ADMITTED (this whole arm requires both
                // kL and kR non-zero), so it cannot manufacture a move.
                bool goRight;
                if (kL != 0u && kR != 0u) {
                    const bool momR = gr_flow(self);
                    const bool pushR = (push & (uint)GR_PUSH_XR) != 0u;
                    const bool pushL = (push & (uint)GR_PUSH_XL) != 0u;
                    if (prodL != prodR)          goRight = prodR;
                    else if (pushR != pushL) {
                        goRight = pushR;
                        if ((u.medium & (uint)GR_MEDIUM_COUNT) != 0u) {
                            atomic_fetch_add_explicit(&dbg[GR_DBG_STEER], 1u,
                                                      memory_order_relaxed);
                        }
                    }
                    else if (gr_mom_strong(self)) goRight = momR;
                    else if (kL != kR)           goRight = (kR > kL);
                    else                         goRight = momR;
                } else {
                    goRight = (kR != 0u);
                }
                const uint k   = goRight ? kR : kL;
                const bool lip = goRight ? lipR : lipL;

                if (k == 1u && lip && (goRight ? hasVR : hasVL)) {
                    // toppleP is the RATE knob (PRINCIPLES 6): free fall along
                    // the straight rung is deterministic, toppling is not. It
                    // cannot move the settled angle -- that is the dispersion
                    // column, and only the dispersion column.
                    if ((h & 0xFFu) < gr_topple_p(id)) {
                        bool frD = false;
                        pc_can_enter(den, rises, goRight ? mVR : mVL, frD);
                        out = gr_intent(goRight ? dirVR : dirVL,
                                        frD ? (uint)GR_K_FREE : (uint)GR_K_SWAP);
                    }
                } else if (goRight ? hasR : hasL) {
                    if (((h >> 16) & 0xFFu) < gr_lateral_p(id)) {
                        // `k` IS ALREADY A LEGAL RUNG. pc_fit did the quantising
                        // inside the scan, where the void run it must land in
                        // was still known; there is nothing left to round here.
                        const bool sw = (k == 1u) && !(goRight ? fR1 : fL1);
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
    //  gr_blocker_accept(), which answers "which of the GR_MAT_MAX materials would
    //  match, as a blocker, for THIS mover?" in one 32-bit mask over indices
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

                // THE CONNECTED FRONT (PRD_PARITY item 4, second half).
                //
                // Count how many of the eight neighbours are the SAME MATERIAL
                // as the one this cell picked to react with, and let the row's
                // `clustering` column raise `p` by that much per EXTRA one:
                //
                //     p_eff = min(255, p + clustering * (nSame - 1))
                //
                // nSame is at least 1 by construction -- bm IS m[bDir] -- so
                // the term is zero for an isolated contact and the row keeps
                // its authored rate exactly. `clustering` is 0 on every row but
                // the four ignition rows, so every other reaction in the world
                // is bit-identical.
                //
                // WHY IT IS THE FIX FOR "fire is scattered pixels". Ignition
                // was an INDEPENDENT per-cell probability: an oil cell with one
                // flame beside it and an oil cell with four lit at exactly the
                // same rate, so the burning region propagated as a probabilistic
                // bloom and, measured at oilfire's peak, broke into 732 separate
                // components of which 470 were single cells. Making fuel that is
                // already surrounded by fire go FIRST is what turns a spray into
                // a band: the cells behind the front, which have the most fire
                // neighbours, burn before the loners deep in the pool do.
                //
                // COUNTING EQUALITY WITH `bm`, NOT ROW MATCHES. bm is a concrete
                // material id, already in a register, so this is eight compares
                // and no table read at all. On a TAG row whose class has more
                // than one member -- FLAMMABLE is OIL and PLANT -- a mixed
                // neighbourhood undercounts, which is a deliberate cheapness:
                // the term is a shape bias, not a rate to be conserved, and it
                // errs toward the authored `p`.
                //
                // FREE ON EVERY CELL THAT IS NOT REACTING. It sits inside the
                // `hits != 0` arm, which the candidate-row mask already keeps
                // off the hot path for sand, stone and every material on no
                // row's mover column.
                const uint nSame = (uint)((m0 == bm) + (m1 == bm) + (m2 == bm)
                                        + (m3 == bm) + (m4 == bm) + (m5 == bm)
                                        + (m6 == bm) + (m7 == bm));
                const uint pEff  = min(255u, (uint)gReactions[row].p
                                           + (uint)gReactions[row].clustering
                                             * (nSame - 1u));

                if (((h >> 24) & 0xFFu) < pEff) {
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

/// The cell on the given side that wins `di` among the hop rungs, or 0 for
/// none. `fromLeft` means the hopper sits to the LEFT of di and moved RIGHT.
///
/// NEAREST RUNG WINS, and that is now a DECISION rather than a coincidence.
/// While every hop path was VOID, L8 could prove at most one candidate existed
/// per side. The sliding layer (L12) lets a hop path cross the mover's own
/// material, and matter DOES propose, so two cells at two different rungs can
/// both claim `di` -- with two DIFFERENT codes, because the distance is in the
/// code. That does not weaken L1 one bit: this function scans the rungs in a
/// FIXED ORDER, nearest first, and returns the first match. One winner, decided
/// by a strict total order, computed identically by the destination thread and
/// by every candidate's own thread. The losers simply do not move.
///
/// NO EARLY BREAK, deliberately, and for the reason the contact probe gives:
/// a break turns the loads into a dependent chain. These are six bytes of one
/// intent row -- one or two cache lines -- so issuing them all and folding the
/// result is the cheap shape.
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
        const bool hit = ok && ((uint)intent[si] == gr_hop_code(k, fromLeft));
        found = (found == 0u && hit) ? si : found;   // NEAREST rung wins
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
    // has the cell at di-1 on its path, and every path cell was either VOID or
    // the hopper's own material when the hop was proposed (L9, L12). A hopper is
    // by construction a cell with a non-empty ladder -- the ladder block is the
    // only place a hop is emitted -- so a path cell is never STATIC matter.
    // A static immediate neighbour therefore rules out that whole side with one
    // load instead of six, and that is what keeps the inside of every wall,
    // vessel and floor off the scan. It is weaker than the void-only prune it
    // replaces, and that is the price L12 charges.
    //
    // THE CLAMP IS A BOUNDS GUARANTEE, not an optimisation. GR_HOP_JUMP (64) is
    // far larger than any sane --halo, so the scan is clamped to the INTERIOR
    // exactly as the propose-side look is. It can never exclude a real source,
    // because a real source is itself an interior cell.
    const uint maxL = min((uint)GR_HOP_JUMP, gidD.x);
    const uint maxR = min((uint)GR_HOP_JUMP, u.size - 1u - gidD.x);

    const uint sL = (gr_ladder(gr_mat(src[di - 1u])) != 0u || gr_is_void(gr_mat(src[di - 1u])))
                  ? pc_hop_slot(intent, di, true,  maxL) : 0u;   // hopper left
    const uint sR = (gr_ladder(gr_mat(src[di + 1u])) != 0u || gr_is_void(gr_mat(src[di + 1u])))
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
///
/// TWO FIELDS, ONE WRITE: the SIDE goes in FLOW and the RUNG goes in momentum.
/// Storing the rung is what separates "this cell is running" from "this cell
/// leaned once", which one bit cannot say and which is the whole of RULE 3's
/// momentum term. A straight move along gravity stores GR_M_NONE, so a falling
/// stream arrives at the floor with no sideways bias and fans by distance,
/// while a front that hopped arrives still going the way it was going.
/// Is this code the mover's AGAINST-GRAVITY straight rung -- i.e. a lift?
///
/// EXACT, NOT HEURISTIC, and it needs no extra flag: a faller's own rungs are
/// directions 0..4 plus the hops, so direction 5 is unreachable for it except
/// through the medium; a riser's are the mirror, and direction 0 is unreachable
/// for IT except through the medium. Reads only the byte and the code, so
/// propose and commit answer it identically, which L1 requires.
inline bool pc_is_lift(uchar4 b, uint code) {
    if (code == (uint)GR_I_NONE || gr_is_hop(code)) return false;
    if (gr_intent_kind(code) == (uint)GR_K_REACT) return false;
    return gr_intent_dir(code) == gr_rung_dir(0u, !gr_rises(gr_mat(b)));
}

inline uchar4 pc_retag_motion(uchar4 b, uint code) {
    if (gr_is_hop(code)) {
        return gr_with_mom(gr_with_flow(b, gr_hop_right(code)), (uint)GR_M_HOP);
    }
    const uint  dir = gr_intent_dir(code);
    const int2  dl  = gr_dir_delta(dir);
    // A REACT code is not a move: the cell stays where it is, so it has no new
    // momentum and its old momentum is spent. Same treatment as a lost move.
    if (gr_intent_kind(code) == (uint)GR_K_REACT) {
        return gr_with_mom(b, (uint)GR_M_NONE);
    }
    // THE KICK IS SPENT HERE, at the one place a moved byte is written into its
    // new home. A mover's AGAINST-GRAVITY straight rung is the only way it can
    // ever propose the direction opposite its own gravity -- a faller's rungs
    // are 0/1/2/3/4 and the hops, and 5 is reachable for it only through the
    // medium's lift; a riser's are the mirror of that, and direction 0 is
    // reachable for IT only through the lift. So this test identifies a lift
    // exactly, with no new flag and nothing for propose to hand over. The
    // count SATURATES rather than wrapping: 3 + 1 must not read as 0, or the
    // bound it exists to enforce would come off every fourth step.
    // `dir` and `dl` are already in hand here and the hop and REACT cases are
    // already returned above, so this is pc_is_lift() with the two redundant
    // tests dropped -- it is on the path of EVERY moved byte in the world and
    // the cheapest correct form is the one that belongs here. Straight against
    // gravity: no horizontal component, and the vertical one pointing the way
    // this material does not fall.
    if (dl.x == 0 && dl.y != 0 && ((dl.y > 0) == gr_rises(gr_mat(b)))) {
        b = gr_with_kick(b, min(gr_kick(b) + 1u, (uint)GR_KICK_MAX));
    }
    b = gr_with_mom(b, gr_mom_of_dir(dir));
    if (dl.x > 0) return gr_with_flow(b, true);
    if (dl.x < 0) return gr_with_flow(b, false);
    return b;   // straight along gravity: momentum is NONE, FLOW is irrelevant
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

// ---------------------------------------------------------------------------
//  pc_emit -- THE ONLY WRITE IN commit_step. Cell and temperature together.
//
//  `from` is the index the output cell's MATTER came from: the winner w, the
//  swap partner di, or ci itself. The temperature written is th_diffused(from)
//  (Kernels/Thermal.h): that cell's time-t temperature after one conserving
//  diffusion step, so heat is diffused and then carried by exactly the
//  permutation that carries matter. Called from ONE site, at the end of
//  commit_step -- see Thermal.h for why that is a measured requirement. A VOID output
//  (manufactured by a departure, or by a decay to EMPTY inside pc_age) is
//  forced to GR_T_AMBIENT: the void is vacuum and holds no heat. That rule is
//  keyed on the OUTPUT material, so no branch above has to remember it.
// ---------------------------------------------------------------------------
inline void pc_emit(device uchar4 *dst, device ushort *tdst,
                    device const uchar4 *src, device const ushort *tsrc,
                    constant GRUniforms &u, uint ci, uchar4 cell, uint from)
{
    const uint m = gr_mat(cell);
    if (gr_is_void(m)) { dst[ci] = cell; tdst[ci] = (ushort)GR_T_AMBIENT; return; }
    const uint2 g = uint2(from % u.stride - u.halo, from / u.stride - u.halo);
    uint t = (uint)th_diffused(src, tsrc, u, from, g);

    // A REACTION PRODUCT is born at no less than its own `born` floor. "Made
    // by a reaction this step" is exactly "material differs from the source's
    // at time t", so no branch above has to report it. Combustion CREATES heat
    // here; that is the point, and it is the one place heat is not conserved.
    if (m != gr_mat(src[from])) t = max(t, (uint)gThermal[m].born);

    // PHASE TRANSITION, on the temperature this cell will hold at t+1. Keeps
    // T, so diffusion's conservation survives it. One transition per step;
    // strict compares make 0xFFFF / 0 "never" without a sentinel branch.
    if      (t > (uint)gThermal[m].high) cell = gr_with_mat(cell, (uint)gThermal[m].highTo);
    else if (t < (uint)gThermal[m].low)  cell = gr_with_mat(cell, (uint)gThermal[m].lowTo);

    dst[ci]  = cell;
    tdst[ci] = (ushort)t;
}

struct PcOut { uchar4 cell; uint from; };
inline PcOut pc_out(uchar4 cell, uint from) { PcOut o; o.cell = cell; o.from = from; return o; }

/// commit_step's DECISION: what lands at ci, and the index its matter came
/// from. Every former write site is now a `return pc_out(cell, from)`, so the
/// kernel below has exactly ONE write site and the temperature arithmetic is
/// inlined once, not once per branch.
inline PcOut pc_commit_decide(device const uchar4 *src, device const uchar *intent,
                              constant GRUniforms &u, device atomic_uint *dbg,
                              uint2 gid)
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
        //
        // AND THIS IS WHERE A LIFT IS COUNTED AS A WIN. Every winning move --
        // free or swap -- is written into its destination exactly here and
        // exactly once, so a tally taken here is a count of MOVES THAT
        // HAPPENED, not of rungs proposed. --verify only, same reason as
        // GR_DBG_LIFT, and it is an addition of ones so the total is
        // order-independent.
        if ((u.medium & (uint)GR_MEDIUM_COUNT) != 0u
            && pc_is_lift(src[w], (uint)intent[w])) {
            atomic_fetch_add_explicit(&dbg[GR_DBG_LIFT_WON], 1u,
                                      memory_order_relaxed);
        }
        return pc_out(pc_age(pc_retag_motion(src[w], (uint)intent[w]), u, gid), w);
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
            return pc_out(gr_void_cell(), ci);   // MANUFACTURED void: nothing to age.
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
                return pc_out(gr_with_mat(self, (uint)gReactions[row].newMover), ci);
            } else {
                return pc_out(pc_age(self, u, gid), ci);   // GR_KEEP: same matter, ages
            }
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
            if (kind == (uint)GR_K_SWAP) return pc_out(pc_age(src[di], u, gid), di);
            else                         return pc_out(gr_void_cell(), ci);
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
            return pc_out(gr_with_mat(self, (uint)gReactions[row].newBlocker), ci);
        }
    }

    // A cell that TRIED to move and lost re-seeds its FLOW bit, so a parcel
    // pinned against a wall retries the other side next step instead of
    // stalling forever, and SPENDS ITS MOMENTUM: it did not go anywhere, so
    // there is no direction to carry. Clearing it here is what stops momentum
    // from being a way to keep shoving against a wall forever, and it is the
    // same argument the FLOW re-seed already made. Deterministic, payload-only.
    //
    // `ic != GR_I_NONE` IS LOAD-BEARING AND IS NOT AN OPTIMISATION. This used
    // to fire for every lateral-capable cell every step, which rewrote the
    // flags byte of every settled water cell forever: the world could reach a
    // fixed point in MATERIAL and never in BYTES, and --verify's bytehash
    // shimmered for eternity on a dead pond. A cell that proposed nothing has
    // nothing to retry, so there is nothing to re-seed.
    //
    // MOMENTUM MUST BE CLEARED ON THE SAME CONDITION, and for the same reason.
    // Clearing it unconditionally would rewrite the flags byte of every cell
    // that has ever moved, once -- harmless -- but clearing it under a
    // different condition than the FLOW re-seed would give the two fields
    // different fixed points and re-open exactly that bytehash shimmer. One
    // condition, both fields.
    if (ic != (uint)GR_I_NONE && gr_lateral_p(myId) != 0u) {
        self = gr_with_mom(
                   gr_with_flow(self, ((pc_hash_tie(u, gid) >> 2) & 1u) != 0u),
                   (uint)GR_M_NONE);
    }
    // LANDING IS WHAT BUYS THE NEXT KICK, and this is the only place it is
    // bought. It is written UNCONDITIONALLY on purpose: the field counts UP
    // from zero, so on every cell that has never been lifted -- which is every
    // cell in every scene with no reaction in it -- this stores a zero over a
    // zero and the byte is unchanged. That is what keeps the inert scenes
    // bit-identical to the pre-medium engine, bytehash included, and it is why
    // the field could not have been a budget counting down.
    self = gr_with_kick(self, 0u);
    return pc_out(pc_age(self, u, gid), ci);   // TRANSPORTED in place: still ages.
}

kernel void commit_step(device const uchar4        *src     [[buffer(0)]],
                        device uchar4              *dst     [[buffer(1)]],
                        device const uchar         *intent  [[buffer(2)]],
                        constant GRUniforms        &u       [[buffer(3)]],
                        device atomic_uint         *dbg     [[buffer(4)]],
                        device const ushort        *tsrc    [[buffer(9)]],
                        device ushort              *tdst    [[buffer(10)]],
                        uint2 gid [[thread_position_in_grid]])
{
    const PcOut o = pc_commit_decide(src, intent, u, dbg, gid);
    pc_emit(dst, tdst, src, tsrc, u, gr_index(u, gr_cell(u, gid)), o.cell, o.from);
}
