//
//  Materials.h -- THE DATA. Two tables, no code.
//
//  This file is the CONTENT of the game. Every material and every reaction the
//  player can observe is a row below. There is no material logic anywhere else:
//  ProposeCommit.metal contains zero branches on material id (PRD criterion 14).
//
//  Clean-room: invented for this project from first principles. No table,
//  constant, colour or ordering was taken from any GPL falling-sand
//  implementation. The density column is a rank over textbook bulk densities;
//  nothing else has a real-world source at all.
//
//  ==========================================================================
//  READ THIS BEFORE TRUSTING ANY `oilfire` NUMBER IN THIS FILE.
//  ==========================================================================
//  THE `oilfire` SCENE CHANGED SHAPE, and this file quotes it more than any
//  other scene. Until the PRD_PARITY item 5 repair its chamber was filled with
//  oil to the underside of the lid -- 32534 oil cells in 32550 interior cells,
//  99.95% fuel. Scene.swift now gives it HEADROOM: the pool is the bottom
//  QUARTER of the chamber, 8050 cells, and the rest is free space. The reason
//  is in the scene's own header and in GAPS.md D9, and it is not a tuning
//  choice: a gas in a box that full never has a free rung of any kind, so the
//  entire gas ladder was unreachable and the smoke could only ever be the
//  silhouette of the fuel.
//
//  WHAT THAT DOES TO THE RECORD BELOW, said plainly:
//
//    * Every sweep in this file that used `oilfire` as its instrument -- the
//      OIL and SMOKE lateralP re-sweeps, the fireP/fireLateralP sweep, the
//      AC8 ignition sweep, the clustering table -- was taken on the FULL-BOX
//      geometry. Their SHAPES (monotone / non-monotone / flat) are what those
//      notes conclude from and those conclusions stand. Their ABSOLUTE counts
//      are four times too large for the shipped scene.
//
//    * THEY ARE STILL EXACTLY RE-RUNNABLE, which is why they are kept rather
//      than deleted. `GR_OILFIRE_FULL=1` reconstructs the pre-repair geometry
//      at scene-construction time, and it is bit-identical to commit f05408c
//      on all 601 VERIFY lines of a 600-step --verify-every 1 run at seeds 1
//      and 7 -- counts, mathash and bytehash. Any sweep quoted below can be
//      reproduced verbatim by exporting that variable.
//
//    * The two places that describe the SHIPPED build rather than a sweep --
//      the AC8 fire-lifetime note and the PRD_PARITY 5 gas note -- were
//      re-measured on the new geometry and say so at the point of use.
//
//  The scale factor, for reading an old absolute number: the pool went 32534
//  -> 8050, a factor of 4.04, and the fire front scales with it (peak 907 ->
//  241 cells, 2.8% -> 3.0% of the pool).
//
//  ==========================================================================
//  VALUE DISCIPLINE (PRINCIPLES 12 / PRD criterion 15)
//  ==========================================================================
//  Every number below carries one of three annotations, and any number that
//  could not carry one was deleted rather than guessed:
//
//    /* rank */          ORDINAL. Read only through `<` / `>`. Derived by
//                        looking up real values, sorting, and DISCARDING the
//                        magnitudes. Not tunable: changing a rank changes what
//                        a material IS. The source values are in the density
//                        table comment below.
//
//    /* ratio */         DIMENSIONLESS. A probability in [0,255] == [0,1], with
//                        one family member pinned to the reference value. 255
//                        ("always") and 0 ("never") are the two structural ends
//                        of the family and are not tuning knobs -- 0 means the
//                        transition does not exist for this material.
//
//    /* fitted:<AC> */   DIMENSIONAL. A rate or a duration. Cannot be derived;
//                        it has to be FITTED against the named PRD acceptance
//                        criterion with the measurement harness. Every one of
//                        them carries the reasoning that produced it, in steps,
//                        next to the number -- never "feels right".
//
//                        There are NO `TODO` fits left. Every dimensional value
//                        below was swept over its whole range against a named
//                        scene, and the measured curve is quoted next to the
//                        number. Where a sweep showed that NO instrument in the
//                        repository responds to a byte, the knob was NOT left as
//                        a tuned-looking guess: it was pinned to a structural
//                        end of its family and the fact is recorded here and in
//                        the handoff. That happened five times, one of which
//                        (OIL's lateralP) has since acquired an instrument and
//                        a fit; the list is at the bottom of this comment.
//
//  Colour columns are exempt: the contract header calls them "presentation
//  only", they are read by nothing but Render.metal, and they are marked
//  /* presentation */.
//
//  ==========================================================================
//  THE TIME BASE. EVERY DURATION BELOW IS IN SUB-STEPS; THIS CONVERTS THEM.
//  ==========================================================================
//  `Renderer.stepsPerFrame` in WindowMode.swift is 2, and the window runs at
//  60 Hz, so the world advances at
//
//                       120 SUB-STEPS PER WALL-CLOCK SECOND.
//
//  That is the ONLY bridge between a probability byte and "watchable", and
//  before this pass it was written down nowhere -- which is why several values
//  below used to be justified as "~4 steps" with no statement of whether four
//  steps is a blink or a minute. It is 33 ms. Every fit below quotes seconds as
//  well as steps, and if stepsPerFrame ever changes, every duration here has to
//  be re-read against the new rate (the RATIOS between them stay right).
//
//  ==========================================================================
//  VALUES THAT COULD NOT BE FITTED, AND WHAT WAS DONE INSTEAD (PRD crit. 15)
//  ==========================================================================
//  Each of these was swept over its full range and NO number reported by any
//  scene in the repository moved. Per PRINCIPLES 12 a knob with no rule behind
//  it and no acceptance criterion in front of it is not a parameter, so each was
//  pinned to a structural family value rather than left at a tuned-looking
//  magnitude. All five are called out again at their rows. Entry 1 has since
//  been fitted and is kept here as a record of the dead end, not as a warning.
//
//    1. OIL lateralP        -- NO LONGER ON THIS LIST, and the entry is kept so
//                              nobody re-derives the dead end. It could not be
//                              pinned (a real ordinal, viscosity, constrains it
//                              from BOTH sides) and it had no instrument. It has
//                              one now -- the tank levelling curve run with
//                              water's lateralP set to the candidate oil value,
//                              which is exact because oil and water differ in
//                              exactly two columns and the tank reads neither.
//                              Fitted to 128 against that curve; see the row for
//                              the numbers AND for why the fit does not reach
//                              the behavioural target.
//    2. SMOKE toppleP/lateralP  swept 0/128/224/255, `oilfire` unmoved -> 255.
//    3. STEAM toppleP/lateralP  same family, same argument           -> 255.
//    4. STEAM / SMOKE decay p   the "soft tail" it claimed to buy was 0.3 steps
//                              out of 96. Provably did nothing         -> 255.
//    5. LAVA toppleP        -- swept 0/32/128/255 against `lavawater`: a <=10%
//                              effect, entirely dominated by lateralP -> 255.
//
//  THOSE SWEEPS PREDATED THE DISPERSION SCAN (RULE 1 in
//  ProposeCommit.metal) that replaced the one-cell lateral rung, and a lateral
//  move is now refused unless it is worth something, so a knob measured as dead
//  under the old rule might have woken up. RE-RUN AGAINST THE NEW RULE, all of
//  them, and the answers did not change:
//
//     OIL lateralP,  0/128/176/255 on `oilfire`: oil residue at step 3000 is
//        357/347/391/465, fire peak 1081/1156/1086/1259. Non-monotone and ~1%
//        of a 32534-cell pool -- decorrelation, not dispersion. (It is NOT
//        bit-identical any more, which is why the old wording is gone; it is
//        still not an instrument. The tank proxy at the row is.)
//     SMOKE lateralP, 0/128/255 on `oilfire`: smoke peak 23907/24063/24159,
//        oil residue 320/341/391. Same 1%, same conclusion.
//     STEAM lateralP, 0/128/255 on `lavawater`: steam peak 238/209/230, stone
//        made 1145/1097/1174, and water returns to exactly 18200 in all three.
//        Non-monotone. Same conclusion.
//
//  So 2, 3 and 4 stay pinned at the structural family end, now on evidence that
//  post-dates the rule change rather than on evidence that predates it. LAVA's
//  toppleP (5) was independently re-confirmed from the other direction: the
//  same knob is dead on the TANK too (255/128/64/32/16 all level at step 2500),
//  so "the diagonal rung is not a viscosity knob" is a statement about the
//  engine, not about lava.
//
//  AND ONE VALUE MOVED THE OTHER WAY: LAVA's lateralP WAS a fit against AC7,
//  with a factor-of-two curve behind it, and the rule change KILLED that curve.
//  Re-swept 8..192 on `lavawater`: terminal lava is 449-514 at every value,
//  non-monotone, and the reaction stops by 25 s at every value. So it is a
//  sixth entry on this list now rather than a fit -- see the LAVA row for the
//  before/after tables and for what to reach for instead (the quench p).
//
//  And one edge with no instrument AT ALL: no scene ever brings LAVA into
//  contact with a FLAMMABLE, so the (LAVA, FLAMMABLE) rows are unexercised.
//  Swept 8/96/255 on `mixed`: bit-identical. That is a SCENE gap, not a data
//  gap, and it is the single most valuable thing the scenes owner could add.
//
//  ==========================================================================
//  WHAT IS LOAD-BEARING AND MUST SURVIVE RETUNING
//  ==========================================================================
//  * `isVoid` = 1 for EMPTY and NOTHING ELSE. The conservation argument in
//    ProposeCommit.metal reads "a move into a void cell is unconditionally
//    free"; a second void material silently duplicates matter.
//  * `displaceable` = 0 for STONE, PLANT and FIRE. Static matter that other
//    matter can swap through is not a wall, and every containment test fails.
//  * Rows GR_MAT_COUNT .. GR_MAT_MAX-1 are UNUSED and must stay inert:
//    ladder 0, displaceable 0, isVoid 0, tags 0. A corrupt material byte is
//    masked into this range rather than indexing out of bounds, and it must
//    land on something immovable and unreactive, not on a fake void.
//  * The `default` scene contains STONE / SAND / WATER only. NO ROW BELOW MAY
//    MATCH A (mover, blocker) PAIR DRAWN FROM {EMPTY, STONE, SAND, WATER}, or
//    the scene stops being reaction-free and the per-material mass-conservation
//    claim (PRD criterion 1) loses the world it is made on. Checked: every row
//    names LAVA, FIRE, SMOKE, STEAM or PLANT on at least one side, and
//    `--verify --scene default` reports reactions=0. Same for the `vessel`,
//    `layers`, `tank` and `pile` instrument scenes: all four are reaction-free,
//    so their leak / order / level / repose measurements are never contaminated
//    by matter changing identity underneath them.
//  * STONE and SAND appear on NO row in either column. That keeps
//    gr_can_be_blocker() false for them, which is what keeps the commit pass off
//    its 8-neighbour scan for every wall cell and every grain of sand.
//    THE MELT ROW BELOW WAS THE FIRST SERIOUS PRESSURE ON THIS AND IT WAS
//    REFUSED FOR BOTH OF THEM, on two separate grounds that are worth writing
//    down because the next agent will want to melt stone:
//      - STONE. The halo ring and every box wall are stone. A reaction rewrites
//        the BLOCKER cell from the blocker's own thread, and halo cells are
//        never dispatched, so a lava-melts-stone row would rewrite interior
//        walls (the vessel non-negotiable) while leaving the halo alone. A wall
//        lava can eat is not a wall.
//      - SAND. Sand is the only material on no reaction row, and that is not a
//        coincidence any more -- it is what makes it the SUBJECT of nonneg.sh's
//        STRONG per-material min==max conservation test on the five reactive
//        scenes. Put sand on a row and the strong test loses its only witness
//        there. PRD_PARITY item 3's acceptance says in as many words that no
//        material that was invariant may stop being invariant.
//    So the meltable class is ASH, which is new and therefore costs neither.
//
//  ==========================================================================
//  THE ONE COUPLING THAT IS NOT OBVIOUS: MOBILITY SUPPRESSES REACTIONS
//  ==========================================================================
//  PRINCIPLES 5: a reaction IS a failed move. The propose pass reaches the
//  contact scan ONLY for a cell that emitted no movement intent at all.
//  Therefore:
//
//      raising toppleP / lateralP makes a material react LESS OFTEN.
//
//  A material that can always move can never react. That is why FIRE below is
//  ANCHORED (see the FIRE note) and why the gases' dispersion knobs and the
//  reaction probabilities have to be fitted together, not one at a time. A cell
//  that is geometrically boxed in -- the interior of a pool, the interior of a
//  cloud -- reacts at the row's full `p`, because the rolls are never reached.
//  A GR_LADDER_STATIC material is the limiting case: it never emits an intent,
//  so it reaches the scan every single step. PLANT is one, and that is what
//  makes it able to catch fire on its own account through the
//  (FLAMMABLE, FIRE) and (FLAMMABLE, LAVA) rows rather than only being lit.
//
//  The scan itself probes all EIGHT neighbours, not the material's own ladder
//  rungs, so a material's reach is independent of the directions it can move.
//
//  ==========================================================================
//  WHAT THIS TABLE COSTS, MEASURED
//  ==========================================================================
//  Paired A/B against the 3-row placeholder table: two binaries built from the
//  same tree, runs alternated so machine drift cancels. propose/commit, 2048^2,
//  --steps 100 --warmup 20 --batch 8, min of 4.
//
//  RATIOS ONLY ARE QUOTABLE. `null_step` at 4096^2 read 0.2138 ms during this
//  session against the 0.1345 ms calibration figure, so the machine was ~1.6x
//  contended by the other agents and NONE of the absolute numbers here are
//  comparable to FINDINGS.md.
//
//    scene     3 rows      12 rows     delta
//    default   0.9819 ms   1.1232 ms   +14%   (no row can fire in this scene)
//    soup      2.8222 ms   4.1190 ms   +46%   (maximum reaction pressure)
//
//  RE-MEASURED WHEN THE TABLE WENT FROM 12 ROWS TO 15 AND FROM 10 MATERIALS TO
//  11 (PRD_PARITY item 3: the three back-edges and ASH). Same protocol, A/B
//  against a worktree build of the previous commit, runs alternated, min of 4,
//  2048^2 --steps 100 --warmup 20 --batch 8:
//
//    scene     12 rows     15 rows     delta
//    default   2.1179 ms   2.1197 ms   +0.1%
//    soup      3.8381 ms   3.9932 ms   +4.0%   261 -> 250 steps/s
//    tank      1.3202 ms   1.2979 ms   -1.7%   (noise; tank has no ash and no
//                                               reaction, so this is drift)
//    oilfire   1.9873 ms   2.0188 ms   +1.6%
//
//  +4.0% on the worst scene in the repository, which is 250 steps/s against
//  PRD criterion 11's 60 -- a 4.2x margin. The shape predicted below holds:
//  the three new rows land on LAVA, WATER and ASH, and ASH is the only new
//  material that pays (it is on the mover AND blocker side of the melt pair),
//  so `soup` -- the only bench scene that grows a large ash population while
//  lava is still alive -- is where the cost shows up.
//
//  Split by pass on soup: propose +46%, commit +5%. It is almost entirely the
//  propose pass, which is where the eight-neighbour contact scan lives. The
//  kernel's candidate-row bitmask already did the big optimisation on the
//  commit side; what is left is proportional to the number of CONTACT rows a
//  reacting material's mask selects, so:
//
//      * decay rows are free to the scan (they are filtered out of the mask);
//      * a material on no mover column -- SAND, STONE, SMOKE, STEAM, EMPTY --
//        gets mask 0 and pays nothing at all;
//      * the price is paid by WATER, OIL, LAVA, FIRE and PLANT, and it is paid
//        per contact row they match.
//
//  That is the shape of the lever if the cost ever has to come down: fewer
//  CONTACT rows on the busiest movers, not fewer materials and not fewer
//  decay rows.
//
//  It is still a large margin. 4.12 ms at 2048^2 on the worst scene in the
//  repository is 243 steps/sec against PRD criterion 11's 60, on a contended
//  machine, before anyone fuses the two passes.
//
#ifndef GRANULAR_MATERIALS_H
#define GRANULAR_MATERIALS_H

#include "GranularShaderTypes.h"

#ifdef __METAL_VERSION__
    #define GR_TABLE constant
#else
    #define GR_TABLE static const
#endif

// ---------------------------------------------------------------------------
//  A LADDER SHAPE THE CONTRACT DOES NOT NAME, BUILT FROM CONTRACT RUNG BITS.
//
//  ANCHORED = the four rungs that are PROBABILITY-GATED, and not the one that
//  is not. The straight rung V is deterministic free-fall (PRINCIPLES 6): a
//  material that owns V moves into any void neighbour along gravity,
//  unconditionally, every step, forever -- no probability can slow it and no
//  density can stop it, because void is always enterable.
//
//  Drop V and the whole of the material's mobility becomes toppleP/lateralP,
//  which means it becomes TUNABLE, from "drifts a little" down to "never moves"
//  at 0. That is the only shape in which a mobile-looking material can be made
//  to stay where it was put. FIRE is the one material that needs it: see its
//  row. Everything else either owns V or is genuinely static.
//
//  Note this is NOT about reacting: the propose pass probes all eight
//  neighbours for a reaction regardless of ladder, so GR_LADDER_STATIC reacts
//  as a mover perfectly well. It is only about not floating away.
// ---------------------------------------------------------------------------
#define GR_LADDER_ANCHORED (GR_RUNG_VL | GR_RUNG_VR | GR_RUNG_L | GR_RUNG_R)

// ---------------------------------------------------------------------------
//  TWO MORE LADDER SHAPES, AND THE ONE COLUMN THAT NOW SETS THE REPOSE ANGLE.
//
//  The contract's GR_LADDER_POWDER is [V, VL, VR] -- no lateral rung at all --
//  and that is exactly why a sand pile used to settle at 45 degrees at EVERY
//  value of toppleP. Read the long note on the SAND row below: the settled
//  angle is a property of the RUNG SET, not of any probability, and with no
//  lateral rung the steepest slope on which no grain has a legal move is 45.
//
//  So every mobile class below owns the lateral rung, and they differ by ONE
//  NUMBER -- the DISPERSION CLASS in ladder bits 5..7 (see GranularCommon.h):
//
//      GR_LADDER_GRANULAR    dispersion 2    -> 26.57 degrees   SAND
//      GR_LADDER_LIQ(5)      dispersion 16   ->  3.58 degrees   OIL
//      GR_LADDER_LIQ(7)      dispersion 256  ->  0.22 degrees   WATER
//
//  arctan(1/dispersion). See "RULE 1" in ProposeCommit.metal for the
//  derivation. It is the DISPERSION that sets the angle and nothing else does;
//  toppleP and lateralP set only the RATE at which a heap relaxes onto it.
//  This is a RANK-like structural value, not a fitted one: the evaluator does
//  nothing with it but walk that many cells.
//
//  MEASURED, --scene pile --seed 7, carried to a hash fixed point:
//
//      --size 256    25.85 deg   (left 25.67, right 26.03)
//      --size 512    28.32 deg   (left 28.36, right 28.28)
//
//  Predicted arctan(1/2) = 26.57, and the scatter around it is the staircase:
//  the fit is a straight line through a profile that is only piecewise 1-in-2,
//  so it lands within about +-1.5 degrees and the two SIZES disagree by more
//  than any knob in this file moves it. Quote a size with the angle or the
//  number means nothing.
// ---------------------------------------------------------------------------
//  GR_LADDER_LIQ IS ALSO THE GAS CLASS. The contract's GR_LADDER_GAS was
//  never a different rung set from GR_LADDER_LIQUID -- it is the same five
//  rungs with `rises` set, and the sign is applied once, in gr_rung_dir(). So
//  SMOKE and STEAM take GR_LADDER_LIQ with rises = 1 and there is no third
//  macro. A gas reads "LOADED" as "something is underneath me", which is the
//  same sentence with the sign applied, and is why a cloud still disperses.
#define GR_LADDER_GRANULAR (GR_LADDER_POWDER | GR_RUNG_L | GR_RUNG_R | GR_DISP(2))

/// The five liquid/gas rungs plus an explicit dispersion class. Every liquid
/// names its own: that is the whole point of the column.
#define GR_LADDER_LIQ(c)   (GR_LADDER_LIQUID | GR_DISP(c))

// ---------------------------------------------------------------------------
//  THE PROPERTY TABLE.  One row per material id, sized GR_MAT_MAX.
//
//  Column order is fixed by GRMaterial in the frozen contract header:
//     density, ladder, rises, displaceable, isVoid, toppleP, lateralP, tags,
//     r, g, b, travel, interiorMobile, emissive, wander
//
//  DENSITY IS A RANK (PRINCIPLES 12). Looked up, sorted, magnitudes discarded.
//  Source values, kg/m^3, textbook bulk densities at the state each material is
//  in:
//
//      rank  material  real value            note
//        0   EMPTY     -- (void by contract)
//        1   FIRE      ~0.23   flame gas at ~1500 K   lightest thing there is
//        2   SMOKE     ~0.5    soot-laden gas ~600 K
//        3   STEAM     0.60    saturated vapour, 373 K
//        4   PLANT     ~700    green plant tissue / softwood
//        5   OIL       ~900    light crude / vegetable oil
//        6   WATER     1000    the reference
//        7   ASH       ~2300   ash PARTICLE, not bulk -- see below
//        8   SAND      2650    quartz GRAIN, not bulk -- a cell is one grain
//        9   LAVA      2800    basaltic melt
//       10   STONE     3000    solid basalt   (denser than its own melt: true)
//
//  ASH'S RANK IS THE ONE THAT LOOKS WRONG AND IS NOT. A shovel of wood ash has
//  a BULK density of 400-700 kg/m^3, which would put it under water and float
//  it. That number is mostly the air between the flakes, and this column has
//  never been a bulk column: the SAND row says so in as many words ("quartz
//  GRAIN, not bulk -- a cell is one grain"). One cell is one particle, and an
//  ash particle is mineral residue at ~2100-2600 kg/m^3. So ash sinks in water
//  and sand sinks through ash, which is also what the screen wants: a burnt-out
//  chamber should end with a floor of ash, not a raft of it.
//
//  RANKS 7..9 WERE RENUMBERED TO OPEN THE SLOT (sand 7->8, lava 8->9, stone
//  9->10, and the unused rows with them). The column is read only through `<`
//  and `>` (gr_density, pc_can_enter), never as a magnitude, so the renumber is
//  behaviour-preserving BY CONSTRUCTION -- and it was checked, not assumed:
//  `layers` still reports ordered=1, and default / pile / tank / tankoil are
//  bit-identical (mathash AND bytehash) across the change.
//
//  The four consequences that are the game (all free, all pure rank):
//      OIL < WATER   -> oil floats on water                    (PRD crit. 6)
//      SAND > WATER  -> sand sinks through water               (PRD crit. 6)
//      LAVA > WATER  -> water sits on lava and quenches it     (PRD crit. 7)
//      SAND > ASH    -> sand sinks through a bed of ash
//
//  Two ranks are UNREAD by the engine and are recorded for honesty only:
//  PLANT and FIRE are `displaceable = 0`, and pc_can_enter() rejects on
//  displaceable BEFORE it compares density, so nothing ever asks how dense they
//  are. STONE's rank is likewise unread. They still have to be right, because
//  making any of them displaceable later must not silently reorder the world.
// ---------------------------------------------------------------------------

GR_TABLE GRMaterial gMaterials[GR_MAT_MAX] = {

//  ---- 0  EMPTY -- the void. isVoid is 1 here and nowhere else. -------------
    {   0 /* rank */, GR_LADDER_STATIC, 0, 1, 1,
          0 /* ratio: never */,   0 /* ratio: never */, 0,
         14,  14,  18,
          2 /* travel: unread -- static ladder, never enters the scan */,
          0 /* interiorMobile: unread -- the void is never a mover */,
          0 /* emissive: 0 -- the void has no colour to give. */,
          0 /* wander: 0 -- unread. The void is never a mover. */ },

//  ---- 1  STONE -- the halo ring, the floor, and lava's product. ------------
//  Not displaceable: this is what makes a vessel a vessel (PRD crit. 10).
//  Appears on NO reaction row, in either column, on purpose: a stone wall that
//  can be consumed is not a wall, and gr_can_be_blocker(STONE) staying false
//  keeps the commit pass off the 8-neighbour scan for every wall cell.
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */, 0,
         96,  94,  90,
          2 /* travel: unread -- static ladder, never enters the scan */,
          0 /* interiorMobile: unread -- static ladder, never a mover */,
          0 /* emissive: 0 -- rock is lit, it does not light. */,
          0 /* wander: 0 -- unread. Static ladder, never a mover. */ },

//  ---- 2  SAND -- the powder, and the only one. -----------------------------
//
//  ==========================================================================
//  PRD CRITERION 4 IS MET NOW, AND NOT BY ANY VALUE IN THIS FILE. THE ANGLE
//  MOVED WHEN THE LADDER MOVED. THE PREVIOUS VERSION OF THIS NOTE WAS A KERNEL
//  BUG REPORT AND IT WAS RIGHT; THE KERNEL BUG IS FIXED.
//  ==========================================================================
//  What it used to say, and it was correct: the settled repose is the steepest
//  slope on which NO grain has a legal move, a probability can only change the
//  RATE a transition fires and never the SET of states in which none is legal,
//  and for the contract's GR_LADDER_POWDER -- [V, VL, VR], no lateral rung --
//  that slope is 45 degrees at every value of toppleP. Machined pyramid.
//
//  SAND NOW OWNS THE LATERAL RUNG (GR_LADDER_GRANULAR) with a DISPERSION of 2, and
//  the settled slope is arctan(1/2) = 26.57 degrees. The old note said this was
//  impossible -- "any non-zero lateralP on a powder makes every surface step
//  decay and the pile flattens all the way to 0; 45 and 0 are the only two
//  settled angles this ladder can produce" -- and that was true of the lateral
//  rung AS IT THEN WAS, which entered any void neighbour. It no longer is: a
//  lateral move must now be WORTH SOMETHING (the mover must be able to carry on
//  falling from somewhere within its look, or be under load), and a grain on a
//  1-in-2 staircase can see nowhere worth going. See RULE 1 and RULE 2 in
//  ProposeCommit.metal. 0 degrees is what look = infinity gives, which is water.
//
//  MEASURED. --scene pile --size 256 --seed 7, REPOSE mean_deg, every run
//  carried to a hash fixed point (16000 steps), toppleP held at 32. `base_w` is
//  the width of the cone's footprint; the box interior is 254 wide, so a base_w
//  approaching that means the cone has reached the walls and the flank fit has
//  stopped measuring a cone at all:
//
//    lateralP  settled  base_w  quiesced_at (mat AND byte)   verdict
//         0     44.72     92     7500      45 -- MACHINED PYRAMID, crit 4 fails
//         4     26.37    131    20500      angle right, 171 s to settle
//         8     26.32    131    11750      angle right, 98 s to settle
//        16     26.40    131     7500      in the window
//        32     26.35    132     5250      SHIPPED
//        64     26.22    133     4250      in the window
//       128     25.85    135     3500      in the window, edge of it
//       192     24.76    137     3250      slumping: 1.8 deg off the structure
//       224     23.79    172     3250      spilling: footprint +30%
//       255     18.71    221     3250      cone is wall-to-wall; not a cone
//
//  THE WINDOW, WHICH IS THE THING TO KNOW BEFORE TOUCHING THIS BYTE:
//
//    LOWER EDGE = 0, and it is a cliff, not a slope. Zero is the contract's
//    bare GR_LADDER_POWDER and gives 44.72 degrees; the FIRST non-zero value
//    tested, 4, already gives 26.37. The angle is structural (look = 2), so the
//    probability only decides HOW LONG the pile takes to find it: 4 needs 20500
//    steps (171 s of watch time), 8 needs 11750 (98 s), 16 needs 7500 (63 s).
//    The usable lower edge is therefore set by patience, not by angle, and it
//    is about 16.
//
//    UPPER EDGE = about 128, and this one IS a slope. Above it the pile stops
//    being a heap that happens to relax and starts being a liquid that happens
//    to be granular: 192 has lost 1.8 degrees, 224 has spread its footprint by
//    30%, and 255 flattens to 18.71 degrees wall to wall. THAT IS NOT A BOX
//    ARTEFACT -- re-measured at --size 512, where the cone never touches a
//    wall, lateralP 255 settles at 21.45 degrees against lateralP 32's 26.43.
//    High rates let a grain keep taking productive moves through the transient
//    and freeze the surface further down the staircase than the terminal
//    condition requires.
//
//    So: usable window [16, 128], with [16, 64] holding the structural angle to
//    within 0.2 degrees. 32 is shipped and sits in the middle of it.
//
//  THE SETTLED ANGLE IS ~26.4 AT EVERY USABLE VALUE, exactly as arctan(1/2)
//  predicts, and it is 45 for nobody. Criterion 4 asks for "measurably not 45"
//  and "settles to a fixed point": 26.35 degrees, and the fixed point is EXACT
//  -- at --verify-every 1, the last step on which either the material hash or
//  the byte hash changes is STEP 3446 (28.7 s), identical for both, and neither
//  moves again for the remaining 12554 steps of the run. (The QUIESCE line
//  reports 5250 for the same run: that detector needs 8 identical SAMPLES, so
//  at --verify-every 250 it confirms 1750 steps after the fact. Quote 3446 as
//  the fixed point and 5250 as the confirmation.)
//
//  toppleP IS NO LONGER THE ANGLE KNOB AND MUST NOT BE QUOTED AS ONE. Swept at
//  lateralP = 32, same scene: settled 26.25 / 26.44 / 26.35 / 26.54 / 26.44 /
//  26.40 at toppleP 8 / 16 / 32 / 64 / 128 / 255, and quiesced_at 7500 / 7500 /
//  7000 / 7000 / 7000 / 7000. It moves the POUR (76.8 -> 52.0 degrees at step
//  1000) and nothing else. Both bytes below are now fitted to the same
//  secondary target, and the target is honest: the steepest visible pour that
//  still reaches its fixed point in a bounded time.
    {   8 /* rank */, GR_LADDER_GRANULAR, 0, 1, 0,
         32 /* fitted:AC4-pour -- curve above. The POUR knob, not the angle
               knob: 75.6 deg at step 1000 (8.3 s), slumping through 43 at
               2000. 255 collapses the cone before anyone can see it stand;
               8 and 16 delay the fixed point without looking different. */,
         32 /* fitted:AC4 -- curve above, and the value the criterion actually
               rests on. 16 takes 9500 steps (79 s) to a fixed point, which is
               a long time to watch nothing; 128 is already settled by 2000
               (17 s), so there is no avalanche; 255 flattens the cone into the
               box walls and stops being a cone at all. 32 gives a visible
               steep pour, a real slump, and a fixed point at 7000 (58 s),
               which is the same settling time the old 45-degree pile had.
               NOTE: this is a RATE. The 26.57-degree angle it settles ONTO is
               structural (look = 2) and no value here can move it. */, 0,
        214, 184, 112,
          2 /* travel: 1/32 of water. A powder has no speed knob to spend --
                 dispersion 2 already bounds every landing spot it can find to
                 distance 2, so this column can only agree with it. Set
                 explicitly rather than left to gr_travel's floor, so that a
                 future powder with a wider dispersion has to make a decision
                 here instead of inheriting one. */,
          0 /* interiorMobile: A POWDER MUST STAY 0, AND NOT AS A TASTE CALL.
                 The BCRE two-phase model of granular media has the medium
                 flowing in a thin ROLLING LAYER over a static bulk -- so
                 perimeter-speed collapse is what a real sand pile does, and a
                 buried grain having no legal move is the model, not a defect.
                 Setting this to 1 would make a heap behave like a liquid;
                 the pile's 28.33 deg repose is bit-identical with it at 0. */,
          0 /* emissive: 0 -- sand is not hot. */,
          0 /* wander: 0 -- STRUCTURAL, not a fit. The kernel ANDs this
                 column with `rises` and sand falls, so a non-zero value here
                 would be ignored -- which is exactly the point: a faller may
                 not skip its straight rung without destroying matter (the L3
                 argument at the wander block in ProposeCommit.metal). */ },

//  ---- 3  WATER -- the reference liquid, and the reference for lateralP. ----
//  DOUSING: quenches lava and puts fire out.
//
//  lateralP IS A FIT, NOT JUST A FAMILY REFERENCE, AND IT IS MONOTONE.
//  --scene tank --size 256 --seed 7 (a 244-column basin with all 12393 water
//  cells loaded into its left third), LEVEL spread, re-measured against the
//  lateral RUN (look 256 / jump 64) that replaced the one-cell lateral rung:
//
//   lateralP  spread@1000  @2000  @3000   level=1 at   FIXED POINT at
//      32         126        76     40       7000          8750
//      64         110        50     12       4250          6000
//     128          96        26      1       3000          4750
//     192          89        17      1       2750          4500
//     255          91        16      1       2500          4250
//
//  Strictly monotone on both columns, with no knee to trade against, so 255 is
//  the fitted optimum for PRD criterion 5 and the knob has NO HEADROOM LEFT.
//
//  IT NOW QUIESCES, AND THAT IS THE HALF OF CRITERION 5 THAT USED TO FAIL.
//  What this note used to say, and it was an accurate description of a real
//  defect: the tank levelled at ~18000 steps (150 s) and then the material hash
//  changed every single step forever, aperiodically, because 12393 cells do not
//  divide evenly by 244 columns and the leftover top row is a PARTIAL MONOLAYER
//  -- 193 cells with 51 gaps -- every one of whose cells has a void lateral
//  neighbour and therefore moves, forever, for no change in the surface at all.
//
//     y=200  ~~~~~~~~~~~.~~~~.~~.~~~~~~~~~~..~~~~~~~~~~.~~.~~.~~~~~~   step 20000
//     y=200  ~~~~~~~~~~.~~~~~~..~~~~~~~~~~.~~.~~~~~~~~~~..~~.~~~~~~~   step 20001
//
//  The old note ended "it needs the kernel to stop a lateral move that only
//  exchanges a cell with a void at the same height (a no-op for the surface
//  profile), which is a rule change, not a number." That is exactly the rule
//  change that was made -- RULE 1 in ProposeCommit.metal -- and the numbers are
//  above: level=1 at step 2500 (21 s, was 150 s), and a TRUE FIXED POINT on the
//  BYTE hash as well as the material hash.
//
//  RE-MEASURED AT --verify-every 1, WHICH PINS BOTH EVENTS TO ONE STEP AND
//  SHOWS THEY ARE THE SAME EVENT: the last step on which the material hash
//  changes is STEP 2461, the last step on which the BYTE hash changes is STEP
//  2461, and the first step at which LEVEL reports spread=1 with all 244
//  columns wet is STEP 2461. The tank does not level and then settle; the last
//  cell to move is the one that levels it, and after it nothing moves again,
//  forever. (The QUIESCE detector reports 4250 for the same run because it
//  wants 8 identical samples at --verify-every 250. 2461 is the fixed point,
//  4250 is the confirmation.)
//
//  IN WATCH TIME THAT IS 20.5 SECONDS at the window's 120 sub-steps/s, and the
//  fitting target this pass was given was "under about 10". IT IS NOT MET, AND
//  NOT BY THIS BYTE: 255 is the top of the range and the sweep above is
//  strictly monotone, so there is no value left to spend. The remaining lever
//  is GR_HOP_JUMP in GranularCommon.h (levelling is O(n^2 / jump); the kernel's
//  own trade table reads jump 2/8/32/64 -> level=1 at 22500/7000/3250/2500
//  steps, so the curve is flattening and even jump 256 would not obviously buy
//  a factor of two) -- or a smaller basin, since 244 columns from a standing
//  start in the left third is the worst case in the repository, not the typical
//  thing a player paints. PRD criterion 5 itself -- levels across a 256 tank
//  AND quiesces -- is met outright; it is only the 10-second stretch target
//  that is not, and it is 7x better than the 142 s the same scene used to need.
    {   6 /* rank */, GR_LADDER_LIQ(7) /* disp 256 */, 0, 1, 0,
        255 /* ratio: always -- a liquid never refuses a diagonal */,
        255 /* fitted:AC5 -- sweep above, monotone; also the lateralP family
               reference at 1.00. No headroom: lower is strictly slower, on
               BOTH numbers. */,
        GR_TAG_DOUSING,
         48, 108, 208,
         64 /* travel: THE FAMILY REFERENCE AT 1.00, and the architectural
                 maximum (GR_HOP_JUMP). Water is the least viscous liquid in
                 the table, so it gets the whole window and every other liquid
                 is a ratio below it. Raising it is not a data change -- it
                 would widen the commit-side winner scan for every void cell in
                 the world. */,
          1 /* interiorMobile: THE ONLY 1 IN THIS TABLE, and the column exists
                 for this row. Without it a tank of water is ~98% frozen --
                 `loaded` is true for every row but the top and `onGround`
                 false for every row but the bottom, so exactly two rows of a
                 ~100-row body are sliders -- and the dam break's right face
                 is DEAD VERTICAL while a film drains along the floor.
                 MEASURED, --scene tank --size 256: spread@400 106 -> 1,
                 level@400 0 -> 1, quiesced_at 1299 -> 211 with period=1
                 shimmer=0 retained, conservation total_delta=0 every step.
                 Water is the material whose whole intent is "a liquid that
                 levels", so it is the material that pays for it. */,
          0 /* emissive: 0 -- water is not hot. */,
          0 /* wander: 0 -- a faller. Same structural reason as SAND. */ },

//  ---- 4  OIL -- lighter than water, so it floats. Flammable. ---------------
//  AC6 IS A PURE RANK RESULT AND IT PASSES: --scene layers loads oil / water /
//  sand deliberately inverted and reports ordered=1 by step 80, final at step
//  140 (1.2 s), oil_meany 139 < water 184 < sand 229, frozen thereafter. That
//  comes entirely from the density column. NO lateralP value changes it, because
//  the layers box is full-width and sorts column by column with no lateral
//  motion at all.
//
//  lateralP: THE TARGET IS "OIL VISIBLY LAGS WATER", AND IT IS NOT MET. Read
//  the numbers before changing the byte, because the reason is structural and
//  no value in this file fixes it.
//
//  Its ORDER is a real ordinal, from dynamic viscosity at working temperature:
//  water 1 mPa.s < oil ~50 < lava ~1e5, so water > oil > lava as spreading rates
//  and that is not a choice. Its MAGNITUDE used to have no instrument at all --
//  the old note here said so and pinned it to the midpoint of the interval the
//  rank leaves. THERE IS AN INSTRUMENT NOW, and it needed no new scene:
//
//     OIL AND WATER DIFFER IN EXACTLY TWO COLUMNS, density and lateralP, and
//     `--scene tank` exercises neither density nor any reaction. So the tank
//     run WITH WATER'S lateralP SET TO A CANDIDATE OIL VALUE is oil's levelling
//     curve, in oil's own geometry, measured against water's on the same seed,
//     same scene, same everything else. That is a proxy and it is named as one,
//     but it is an exact one: nothing else in the scene reads either column.
//
//  --scene tank --size 256 --seed 7, GR_PER_STEP=1 --verify-every 100, LEVEL
//  spread, and the step at which spread first reaches 1 (all 244 columns wet):
//
//     lateralP   spread@1000  @1500  @2000  @2500   level=1 at   lag vs water
//        255         91         52     16      1       2500          --
//        176         91         50     17      2       2600         +4%
//        144         93         55     22      4       2900        +16%
//        128         96         58     26      7       3000        +20%
//        112         98         61     29      9       3200        +28%
//         96        101         65     33     13       3400        +36%
//
//  Monotone, and USELESS. The whole interval the rank leaves open (above lava,
//  below water) spans 2500 to 4250 steps -- 21 s to 35 s of watch time to level
//  a 244-column basin, and the useful part of it, above 96, is 21 s to 28 s.
//  Nobody will see 7 seconds of difference in a fluid that takes 20 to arrive. The knob saturates because of the KERNEL, not because of the table:
//  a lateral move is a HOP of up to GR_HOP_JUMP = 64 cells, so lateralP gates
//  how OFTEN a front hops and never how FAR, and above ~96 the surface, not the
//  probability, is the rate limit.
//
//  WHAT WAS TRIED AND REJECTED, both measured:
//    * toppleP. Swept 255/128/64/32/16 on the tank at lateralP 255: level=1 at
//      step 2500 at EVERY value. The diagonal rung is not a viscosity knob for
//      anybody -- the same thing LAVA's row found.
//    * dropping the dispersion class to 2 (the bare GR_LADDER_LIQUID shape). This
//      is a dramatic lag and it is the WRONG BEHAVIOUR: the tank freezes at
//      spread 110 forever, i.e. oil would settle at sand's 26.5-degree repose
//      and NEVER level. It also inverts the viscosity rank on screen, because
//      lava keeps the hop and would then level while oil never does.
//
//  So 128 -- half of water's 255, which is a real family ratio and not a
//  midpoint, and the middle rung of the liquid ladder water 1.00 / oil 0.50 /
//  lava 0.25 (see the LAVA row: its 64 reads 4250 steps on this same curve).
//  It buys a 20% lag and that lag is still not visible. THE REMAINING LEVER IS A LADDER COLUMN, NOT A
//  PROBABILITY: a per-material JUMP (oil hops 4 cells where water hops 64)
//  would separate them by the factor the viscosity rank actually claims. That
//  lives in GranularCommon.h beside GR_HOP_JUMP, and it is the same shape of
//  fix as the LOOK column that gave sand its repose angle.
//
//  Effect on the scenes oil actually appears in, re-swept under the new lateral
//  rule (0/128/176/255, --scene oilfire --seed 7): oil residue at step 3000 is
//  357/347/391/465 and fire peak 1081/1156/1086/1259 -- non-monotone, ~1% of a
//  32534-cell pool, i.e. hash decorrelation, not dispersion. `layers` is
//  insensitive by construction (above). The byte is visible in the window and
//  nowhere else.
    {   5 /* rank */, GR_LADDER_LIQ(5) /* disp 16 */, 0, 1, 0,
        255 /* ratio: always */,
        255 /* ratio: always -- the liquid family value, same as water and lava.
               THE KNOB IS DELETED, AND ITS JOB HAS MOVED TO `travel`.
               It was 128, annotated "0.50 of water, the largest lag the rank
               allows", with the row's own verdict attached: "measured 3000
               steps to level the tank against water's 2500. NOT ENOUGH TO SEE.
               The target 'oil visibly lags' is NOT MET by any value of this
               byte and the lever is a per-material JUMP." That lever now
               exists, three columns down, and it is worth 15x where this byte
               was worth 1.2x. Measured on --scene tankoil (added for exactly
               this question, because until now the only levelling scene in the
               repository was water-only and so no instrument could see the
               claim): at 128 oil reached spread 85 by step 3000; at 255 it
               reaches 49. Water is DEAD LEVEL at step 1500. A 1.7x rate
               difference nested inside a 15x one is not attributable to a
               cause by anybody watching, which is rejection test 1.
               PRINCIPLES 12 says delete such a byte rather than tune it, and
               expressing one property -- viscosity -- through two independent
               columns is the redundancy 6 exists to prevent.
               NOTE WHY LAVA KEEPS ITS 64 AND THIS DOES NOT, because it looks
               inconsistent and is not: oil's slowness moved into `travel`
               (64 -> 4), so this byte became redundant. Lava's `travel` is
               already at the ladder's FLOOR of 2 -- it cannot go slower -- so
               for lava the lateral probability is the only remaining way to
               say "much slower than oil", and it keeps its job. A column is
               deleted where it has nothing left to express, not everywhere. */,
        GR_TAG_FLAMMABLE,
         74,  54,  30,
          4 /* travel: 1/16 of water. THE LEVER THE ROW ABOVE ASKED FOR, and
                 the number it asked for by name. Oil's viscosity rank (~50
                 mPa.s against water's 1) is real data that was invisible in
                 the product because both liquids moved at the same maximum
                 speed; the only thing separating them on screen was a settled
                 angle you have to wait seconds to see. Note the shape half is
                 UNCHANGED at dispersion 16 -- oil still settles at 3.58 deg,
                 it just takes visibly longer to get there, which is what
                 viscosity actually is. */,
          0 /* interiorMobile: OIL IS DELIBERATELY 0 AND THIS IS THE NON-OBVIOUS
                 ROW. Oil is a liquid, so the naive reading is that it should
                 match water. It does not, because oil's whole product identity
                 is "visibly lags water" -- that is what the `travel` note above
                 spent a column buying. Interior mobility is the strongest
                 accelerant in the kernel; giving it to oil would hand back the
                 lag and make the two liquids read alike again. Held at 0 and
                 CHECKED: --scene tankoil spread@3000 is 50 either way, bit
                 identical, so oil's settled shape is untouched by this. */,
          0 /* emissive: 0 -- unlit oil is not hot; it is FUEL. */,
          0 /* wander: 0 -- a faller. Same structural reason as SAND. */ },

//  ---- 5  LAVA -- denser than water, and by far the most viscous. -----------
//  BOTH OF THESE WERE `TODO` AND BOTH ARE NOW SETTLED, IN OPPOSITE DIRECTIONS.
//  Swept as a 4x4 grid, --scene lavawater --size 256 --seed 7 --steps 12000,
//  reading the LAVA count (starts at 1653) and the steam peak:
//
//     toppleP\lateralP    0      24      96     255      <- terminal lava count
//            0          1551    1112     906     851
//           32          1469    1112     850     707
//          128          1413    1074     837     732
//          255          1431    1166     813     825
//
//  lateralP moves the outcome by a factor of two; toppleP moves it by <=10% and
//  not even monotonically. THE DIAGONAL RUNG IS NOT LAVA'S VISCOSITY KNOB, the
//  lateral one is -- which makes sense: what makes lava creep instead of sheet
//  is that it does not LEVEL, and levelling is the lateral rung.
//
//  toppleP is therefore PINNED to the liquid family's structural value, 255,
//  exactly like water and oil, and stops being a knob at all. Expressing
//  "viscous" through two bytes when only one of them has a measurement behind it
//  is precisely the guess PRINCIPLES 12 forbids. One knob per material for
//  viscosity, and it is the one that can be fitted.
//
//  lateralP WAS fitted against AC7, TO 96, ON THE TABLE BELOW -- AND THAT TABLE
//  IS STALE. Keep it, because it is the evidence for what changed:
//
//     lateralP   lava@1s  @3s   @5s   @10s  @25s  @50s  @100s   steam pk
//        16       1576    1426  1374  1331  1273  1222  1188      121
//        32       1572    1421  1359  1273  1171  1121  1104      141
//        48       1569    1417  1326  1226  1074  1016  1009      140
//        64       1573    1409  1320  1163  1001   921   903      132
//        96       1575    1387  1251  1069   855   813   813      135
//       128       1574    1380  1244  1054   910   891   888      131
//
//  Every one of those runs predates RULE 1 in ProposeCommit.metal (a lateral
//  move is now refused unless it is DOWNHILL or LOADED). RE-MEASURED against
//  the current kernel, same scene, same seed, same 12000 steps, with the steam
//  peak taken at --verify-every 5 so it is a real peak and not a coarse sample:
//
//     lateralP   lava@1s  @5s   @10s  @25s  @50s  @100s   steam pk   stopped by
//         8       1471     667   495   481   481    481      ~9(*)      10 s
//        16       1440     556   499   499   499      499      78(*)    10 s
//        32       1422     475   449   449   449    449       441       10 s
//        64       1407     533   514   514   514    514       429        8 s
//        96       1376     513   482   479   479    479       470       16 s
//       128       1387     483   459   459   459    459       438       10 s
//       192       1405     520   473   473   473    473        --       10 s
//     (*) coarse sample; the fine peaks are all 429-470.
//
//  THE FACTOR OF TWO IS GONE. Terminal lava is 449-514 at EVERY value -- a
//  non-monotone +-7% band -- the steam peak is 429-470 at every value, water
//  returns to exactly 18200 at every value, and the reaction has STOPPED by
//  25 s at every value. RULE 1 is why: what used to make a low-lateralP lava
//  keep creeping for 100 s was precisely the unproductive same-height lateral
//  that is now an illegal move. The knob that distinguished the rows is the
//  knob the kernel deleted.
//
//  So AC7 no longer selects a value, and this stops claiming to be a fit.
//  What it still is, is the SLOWEST member of a spreading-rate rank that is
//  real (dynamic viscosity: water 1 mPa.s < oil ~50 < lava ~1e5). With no
//  instrument to fit against, PRINCIPLES 12 says express it as a RATIO with one
//  family member pinned to 1, so the liquid family is now a clean ladder:
//
//        water 255 = 1.00      oil 128 = 0.50      lava 64 = 0.25
//
//  and each halving is worth ~1.4x on the one instrument that CAN see the
//  column -- the tank levelling proxy at the OIL row reads 2500 / 3000 / 4250
//  steps for 255 / 128 / 64. The rank is preserved, the magnitudes are now
//  derived rather than fitted, and AC7 is unaffected: 1653 -> 514 lava, +1139
//  stone, steam peaking at 429 and every cell of it back to water, done in 8 s.
//  IF AC7 EVER NEEDS SHAPING AGAIN, THE KNOB IS THE QUENCH PROBABILITY ON THE
//  REACTION ROW, NOT THIS BYTE.
    {   9 /* rank */, GR_LADDER_LIQ(2) /* disp 2 */, 0, 1, 0,
        255 /* ratio: always -- the liquid family value, same as water and oil.
               Was 128; swept 0/32/128/255 and the effect is <=10% and
               non-monotone, so it was an unfittable knob and is now pinned. */,
         64 /* ratio: 0.25 of water, the slow end of the liquid family. Was 96
               and annotated fitted:AC7; the re-measurement above shows AC7 can
               no longer see this byte at all, so the fit was retired rather
               than left looking like one. Keeps lava < oil < water. */,
        0,
        226,  88,  26,
          2 /* travel: 1/32 of water, the floor. Lava is the most viscous
                 thing in the table by four orders of magnitude, so it takes
                 the slowest speed the ladder can express. Its dispersion of 2
                 already implied this; saying it here makes the viscosity rank
                 water > oil > lava true in the SPEED column as well as in the
                 shape column, which is the one a viewer reads first. */,
          0 /* interiorMobile: lava is the most viscous thing in the table by
                 four orders of magnitude. A mobile interior is the opposite
                 statement. */,
          1 /* emissive: LAVA AND FIRE ARE THE TWO EMITTERS. One bit, not a
                 magnitude -- the light a cell casts is its OWN rgb row, so
                 lava's deep orange and fire's pale yellow already differ
                 without a second number that no instrument here could fit. */,
          0 /* wander: 0 -- a faller. Same structural reason as SAND. */ },

//  ---- 6  FIRE -- ANCHORED, AND BUDGETED. READ THIS BEFORE CHANGING IT. ----
//
//  WHAT THE PRD ASKED FOR: a gas with a fuel budget that dies out.
//  Two of those three are now available and one is not.
//
//  THE BUDGET IS REAL. The decay row at the bottom of the reaction table gives
//  fire a 24-step regB lifetime, after which it becomes SMOKE with no partner
//  required. That is what makes "dies out" unconditional -- including for a
//  single flame painted into open air with nothing to touch, which under a
//  contact-only rule burned forever.
//
//  THE GAS LADDER IS STILL NOT AVAILABLE, and this is not a matter of taste.
//  Fire's V rung would be straight up; the cell above an open flame is void; a
//  move into void is unconditionally legal and is never probability-gated. So a
//  gas-laddered fire rises exactly one cell every step it is alive, which means
//  every flame walks 24 cells straight up and out of the fuel that lit it. It
//  would also never react on its own account: fire is the LEAST dense material,
//  so it swaps upward through oil and water rather than being blocked by them,
//  and a mover that can always move never reaches the reaction scan at all.
//  Ignition would fall entirely on the (FLAMMABLE, FIRE) row, i.e. on the fuel
//  noticing the fire, which only works for fuel that is itself stuck.
//
//  So: no V rung, and the two remaining gates set LOW rather than to zero.
//  24/255 = 0.09 per gate leaves fire stuck ~82% of steps -- so it still finds
//  its neighbours nearly every step -- while drifting two or three cells over
//  its whole life. That is flicker, not flight, and it is the entire budget of
//  motion fire gets.
//
//  THE SWEEP, because the previous version of this note asserted a failure
//  threshold that turns out to be in the wrong place. --scene oilfire --seed 7,
//  32534 oil cells, both gates moved together:
//
//     fireP    oil left @300 (2.5 s)   @800 (6.7 s)   fire peak   fire out
//        0            937                  569           1106     step 350
//        8            530                  374           1176     step 325
//       24            357                  185           1248     step 325
//       64            511                  119           1480     step 350
//      128            727                  183           1653     step 350
//      255           4075                 2565           2063     step 375
//
//  The stated failure direction is REAL but the old "much above ~64" was too
//  strong: 64 and 128 burn out fine. 255 is where it breaks, and it breaks
//  exactly as predicted -- 2565 cells of oil left unburnt because the flame
//  front walks off its fuel, and a fire peak inflated to 2063 by flames that are
//  spreading through void instead of igniting anything. 0 is the other end:
//  a static flame cannot reach round an obstacle and leaves 569 behind.
//  24 minimises unburnt oil AT THE PEAK OF THE BURN (357 at 2.5 s, the moment a
//  player is actually looking), which is the target, and it sits in the middle
//  of a flat, forgiving basin. Keep the two gates equal: they are one knob.
//
//  displaceable = 0 is load-bearing, not cosmetic. If fire could be swapped
//  through, falling water would sink past it instead of being blocked by it,
//  and (WATER, FIRE) -- the extinguish row -- would never match.
//
//  What it costs: fire is an obstacle. A column of falling sand will rest on a
//  flame for the flame's 24 steps. That is cheap, brief, and reads fine.
//
//  The density rank is honest and completely unread (displaceable = 0 makes
//  pc_can_enter reject before it ever compares densities).
    {   1 /* rank -- unread, see the density note above */,
        GR_LADDER_ANCHORED | GR_DISP(2) /* disp 2 */, 1, 0, 0,
         24 /* fitted:AC8 -- sweep above. Flicker, not flight. 0 leaves 569
               cells unburnt, 255 leaves 2565; 24 leaves 357. */,
         24 /* fitted:AC8 -- same knob, same sweep; keep the two equal */,
        0,
        255, 214,  92,
          2 /* travel: 1/32. Fire is ANCHORED and disperses 2; it must stay
                 where its fuel is (see the lifetime note below), and a flame
                 that could slide 64 cells would leave the fuel it is burning. */,
          0 /* interiorMobile: fire is ANCHORED -- same argument as `travel`. */,
          1 /* emissive: THE REFERENCE EMITTER. Its halo is the entire reason
                 the column exists: at 1:1 a fire pixel used to be lit exactly
                 like a sand pixel, so a flame read as a coloured dot rather
                 than as a source of light. */,
          0 /* wander: 0 -- UNREACHABLE, and for a second reason on top of the
                 usual one. Fire rises, so the `rises` guard would let it
                 through; but GR_LADDER_ANCHORED deliberately omits GR_RUNG_V,
                 so `hasV` is false, `okV` is false, and the wander test can
                 never be reached. Fire must stay on its fuel (see the ladder
                 note above); a fire that wandered would be a fire that flew. */ },

//  ---- 7  SMOKE -- fire's product, and the visible proof fire ran. ---------
//  A real gas: it rises, it wanders, it disperses, and it fades on a regB budget
//  (decay row, 230 steps) rather than only where it happens to pile up. It is
//  the LONGEST-lived thing in the table on purpose -- smoke is the evidence, and
//  evidence that vanishes with the flame proves nothing.
//
//  THE THREE MOVEMENT COLUMNS WERE RE-FITTED BY PRD_PARITY ITEM 5, AND THE
//  PRECONDITION THIS ROW ITSELF NAMED IS WHY THEY COULD BE. The paragraph that
//  used to sit here deleted a fake `plume spread` fit and ended: "If a plume
//  ever needs shaping, the instrument has to come first: a measured plume WIDTH
//  at a fixed height above a fixed source." That instrument now exists --
//  Measure.plume / the PLUME line, cells over the area of the row-adaptive hull,
//  plus the widest single row -- so these three bytes are fittable for the first
//  time. Kept from the old note, because it is still true and still the reason
//  toppleP and lateralP below are pinned rather than tuned: nothing in the
//  repository responds to those two on a gas (the 0/128/224/255 sweep on oilfire
//  moved smoke peak by 15 cells out of 24500).
//
//  WHAT WAS WRONG. disp 64 and travel 64 -- the full architectural window, the
//  same reach WATER has -- said "a gas LEVELS", and levelling is exactly what
//  it did: smoke rose to the ceiling, ran up to 64 cells sideways per step
//  along it, and settled into a sheet pressed against the roof. Measured on the
//  pre-item build, --scene garden --size 256 --steps 200: a bounding box 175
//  cells wide in a chamber 175 cells wide, with a row of 175 smoke cells in it,
//  i.e. wall to wall, and a hull fill of 0.58/0.61 (seeds 1/7). The chamber read
//  as having been painted grey. The dispersion class is the LEVELLING reach --
//  how far a cell looks sideways for somewhere to keep going along its own
//  gravity -- and a buoyant plume does not level; the old justification ("a gas
//  is less viscous than any liquid so nothing may out-run it") was reasoning
//  about viscosity, which this column is not.
//
//  MEASURED, --scene garden --size 256 --steps 200 --seed 1, PLUME at step 200,
//  sweeping the wander with disp/travel at 2 (the shipped pair):
//
//      wander   bbox w   widest row   hull fill   reads as
//         0       167       125         0.659     a slab with a straight edge
//         8       168       118         0.511
//        16       169       118         0.466
//        32       156       126         0.427     a plume  <-- shipped
//        64       166       139         0.362
//       128       175       161         0.292     a homogeneous haze
//
//  and sweeping the dispersion class at wander 32, same command. `widest row`
//  is the number that matters here: the garden chamber is 175 cells wide
//  between its walls, so 175 is one row of smoke stretching WALL TO WALL:
//
//      disp   travel   bbox w   widest row   hull fill
//         2      2       156       126        0.427   <-- shipped
//         3      8       174       135        0.399
//         4     16       175       160        0.386
//         6     64       175       175        0.355   (the pre-item reach)
//
//  SO THE WANDER ALONE IS NOT ENOUGH AND THAT IS THE LAST ROW OF THAT TABLE.
//  At the old reach the hull fill does fall to 0.355 -- the gas is no longer a
//  solid slab -- but a row of it still spans the room, because a cell that
//  wanders into the ceiling layer can still run 64 cells along it in one step.
//  The wander decides whether the gas is ragged; the dispersion class decides
//  whether it is a plume or a ceiling sheet. Both were needed.
//
//  THE WANDER IS MONOTONE WITH NO KNEE, SO IT IS NOT A FIT (PRINCIPLES 12); it
//  is pinned by a RELATION, and the relation is geometric and checkable. A gas
//  rises one cell per step, so a wander of w/255 spends that fraction of its
//  steps leaning instead of climbing and the plume's half-angle is bounded by
//  arctan(w/255). At 32 that is 7.1 deg, which over the garden chamber's 196
//  rows is 25 cells of spread per side -- a column inside a 175-wide room. At
//  128 it is 26.6 deg and 98 cells per side, i.e. the whole room, and the
//  measurement agrees: the bounding box goes to 175, the full chamber width.
//  So the constraint is "the plume must still be a column when it reaches the
//  ceiling", and the number it is analogous to is the repose angle arctan(1/D)
//  -- a structural consequence of the geometry, not a taste setting.
//  64 SATISFIES THE CONSTRAINT TOO (widest row 139, bounding box 166, both
//  still inside the room) and was not taken, and the reason is stated rather
//  than hidden: at 64 the hull fill has already fallen to 0.362, a third of the
//  way from the shipped 0.427 to the 0.292 that reads as fog, and nothing in
//  the relation asks for that margin to be spent. 32 is the conservative
//  power of two in the window; a later agent with a picture-based argument for
//  64 is not contradicting a measurement.
//
//  THE LIFETIME WAS RE-CHECKED AND NEEDED NO CHANGE, which is worth recording
//  because item 5 asked for a re-fit. Smoke's last non-zero step on garden is
//  348 (seed 1) / 351 (seed 7) both before and after -- IDENTICAL, because the
//  budget is a per-cell age and the wander does not touch regB. The plume still
//  clears; 230 stays. On oilfire the clearance step moved 479 -> 435 (seed 7)
//  when that SCENE was given headroom, which is a quarter as much fuel making a
//  quarter as much smoke, not a change of decay rate; the decay row is untouched
//  and `oilfire smoke @500 (cleared)` still reads 0.
//
//  WHAT THIS ROW COULD NOT BUY ON ITS OWN, AND WHAT FIXED THAT. When these
//  three bytes were fitted, --scene oilfire was BIT-IDENTICAL under them --
//  counts, mathash and bytehash on every step of 3000 -- and that was correctly
//  diagnosed as arithmetic rather than mechanism: the chamber interior was
//  175 x 186 = 32550 cells and the oil pool 32534 of them, 99.95% fuel, so one
//  oil cell became one smoke cell in place and a gas in a box that full never
//  had a free rung of any kind. NO VALUE IN THIS ROW COULD MOVE IT, and none
//  was changed to try. GAPS.md D9 named the remedy and the PRD_PARITY 5 repair
//  applied it in Scene.swift: the pool is now the bottom quarter of the chamber
//  and the free space above it is three times the fuel. With the ladder values
//  below UNCHANGED, oilfire's PLUME at step 220 went
//
//      fill 0.9921 -> 0.2478   span_fill 0.9937 -> 0.4057
//      widest_row  175 -> 93   med_row     175 -> 44
//
//  so these three bytes were always right and were always starved of input.
//  `GR_OILFIRE_FULL=1` reconstructs the starved geometry on demand and
//  scenes-regress.sh runs it as the positive control for those four bands.
    {   2 /* rank */,
        GR_LADDER_LIQ(2) /* disp 2 -- fitted:P5-plume, table above. Was 6
               (reach 64). A gas does not LEVEL; 64 made it settle into a sheet
               under the ceiling, which is the defect item 5 exists to fix. */,
        1, 1, 0,
        255 /* ratio: always -- a gas never refuses an opening. Was 224; see
               the note above, no instrument responds to this byte. */,
        255 /* ratio: always -- same */,
        0,
        168, 164, 170,
          2 /* travel: fitted:P5-plume. Was 64, the full window. Reach and speed
                 are the two halves of the same statement here and they move
                 together: a plume that may not SEE 64 cells along the ceiling
                 must not be able to CROSS them either. 2 is GR_TRAVEL_MIN, the
                 floor gr_travel clamps to. */,
          0 /* interiorMobile: a gas fills a room by DISPERSING into void, and
                 a plume is never the packed homogeneous body this column is
                 about -- so it would buy shape nothing and cost the walk on
                 every cell of a dense cloud. A dispersion threshold would have
                 set this to 1 by accident; an authored column says no. */,
          0 /* emissive: 0 -- smoke is lit BY fire, it is not fire. */,
         32 /* wander: 1/8. NOT a fit -- the sweep above is monotone with no
                 knee -- but pinned by the arctan(w/255) plume-angle relation
                 spelled out above, exactly as the repose angle is pinned by
                 arctan(1/D). This is the byte that puts a rising gas into
                 pc_disperse AT ALL: without it the straight rung is taken
                 deterministically every step and the diagonals, the FLOW bit
                 and the momentum bits are dead code for a gas. */ },

//  ---- 8  STEAM -- lava+water's product, and water's way home. -------------
//  Condensation is a regB budget (decay row, 96 steps), NOT a contact rule, so
//  a single wisp of steam finds its way back to water exactly like a thick
//  cloud does. That is what closes the water -> steam -> water loop of PRD
//  criterion 7 no matter what the geometry is.
//  Dispersion pinned to the gas family value for the same reason as smoke, and
//  on the same evidence -- see the SMOKE row. What used to be here was 192
//  against smoke's 224, justified as "lower than smoke so plumes stay dense";
//  no instrument in the repository can see the difference, so it was a guess.
//
//  THE THREE MOVEMENT COLUMNS TRACK SMOKE'S, AT 1.00, AND THAT IS A RATIO AND
//  NOT A SECOND FIT. Steam is the second member of the gas family and the only
//  instrument that measures a plume shape (PLUME, on --scene garden) loads
//  SMOKE, exactly as the only repose instrument loads SAND and ASH therefore
//  takes SAND's two bytes at 1.00. Pinning rather than inventing is PRINCIPLES
//  12. THE MISSING INSTRUMENT, named so the next agent does not have to find it:
//  a plume measurement on a STEAM source -- `lavawater` has one (a lava/water
//  contact line, a genuine point-ish source rather than garden's wide bed), but
//  its steam population peaks at ~200 cells, which is far too few for a hull
//  fill to mean anything.
//
//  WHAT THE CHANGE IS WORTH HERE, measured rather than assumed: on --scene
//  lavawater the steam peak moves 187 -> 187 at seed 7 (the value the AC7 record
//  and the lavawater band both carry) and terminal lava, water delta and steam
//  burnout are all unchanged. The steam cloud in that scene is small and sits
//  directly over its source, so the reach it lost was reach it was not using.
    {   3 /* rank */,
        GR_LADDER_LIQ(2) /* disp 2 -- ratio: 1.00 of SMOKE, see above. Was 6. */,
        1, 1, 0,
        255 /* ratio: always -- a gas never refuses an opening. Was 192. */,
        255 /* ratio: always -- same */,
        0,
        206, 224, 236,
          2 /* travel: ratio: 1.00 of SMOKE -- same argument. Was 64. */,
          0 /* interiorMobile: 0 -- same argument as smoke. */,
          0 /* emissive: 0 -- steam is hot, but water vapour is not incandescent. */,
         32 /* wander: ratio: 1.00 of SMOKE -- same argument, same missing
                 instrument. */ },

//  ---- 9  PLANT -- static, flammable, and it grows. ------------------------
//  Not displaceable, so it is a wall that water cannot wash through -- which is
//  exactly what makes the (WATER, PLANT) growth row fire: the water beside a
//  plant face is blocked, and a blocked move is a reaction.
//  Growth is the COPY verb of PRINCIPLES 7 expressed in the reaction table: the
//  WATER cell is the one that is rewritten, so the plant advances into the
//  water one cell at a time and the water is consumed doing it.
    {   4 /* rank -- unread, displaceable = 0 */,
        GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */,
        GR_TAG_FLAMMABLE,
         68, 158,  66,
          2 /* travel: unread -- static ladder, never enters the scan */,
          0 /* interiorMobile: unread -- static ladder, never a mover */,
          0 /* emissive: 0 -- plant is not hot. */,
          0 /* wander: 0 -- unread. Static ladder, never a mover. */ },

//  ---- 10  ASH -- what fire leaves. THE ROW THAT STOPS COMBUSTION BEING A
//  ---- MASS SINK (PRD_PARITY item 3, back-edge 1).
//
//  WHY A MATERIAL AND NOT JUST A LONGER SMOKE LIFETIME. Before this row the
//  terminal edge of the whole combustion chain was SMOKE -> EMPTY, so every
//  burn DELETED matter: --scene oilfire turned a 32534-cell oil pool into 656
//  cells of litter in a black chamber, empty 30860 -> 55688 by step 400. The
//  world could only run down. Smoke now condenses into a falling powder
//  instead, and the chain FLAMMABLE -> FIRE -> SMOKE -> ASH conserves matter
//  end to end: after this row NO reaction row in the file names EMPTY at all,
//  so the empty count is invariant on every scene, exactly like sand's.
//
//  IT EARNS ITS SLOT UNDER PRINCIPLES 4, which is the bar a new material has to
//  clear: it is what fire leaves (a product nothing else produces), it BURIES
//  things (a powder that lands on top of whatever burned), and it is the first
//  material to make lava a two-way street -- see GR_TAG_MELTABLE below.
//
//  MOBILITY IS A RATIO, NOT A FIT, AND THE MISSING INSTRUMENT IS NAMED. Ash is
//  the second member of the powder family, and the only repose instrument in
//  the repository is `--scene pile`, which loads SAND. There is therefore no
//  measurement that can distinguish an ash pile from a sand pile today, so per
//  PRINCIPLES 12 both bytes are pinned to the powder family reference (SAND's
//  fitted 32) rather than given tuned-looking magnitudes. THE MISSING
//  INSTRUMENT, for whoever owns Scene.swift: `pile` with a material argument.
//  Real angles of repose do differ -- dry sand ~34 deg, wood ash ~40 deg,
//  because ash is cohesive -- and expressing that means moving the DISPERSION
//  CLASS (the angle is arctan(1/disp) and is structural), not these two bytes.
    {   7 /* rank -- see the ash note in the density table above; this is a
               PARTICLE density, so ash sinks in water and sand sinks
               through ash */,
        GR_LADDER_GRANULAR /* disp 2 -> 26.57 deg, sand's class */, 0, 1, 0,
         32 /* ratio: 1.00 of SAND, the powder family reference. No instrument
               in the repository measures an ash pile; see the note above. */,
         32 /* ratio: 1.00 of SAND, same argument, same missing instrument. */,
        GR_TAG_MELTABLE,
        134, 122, 112 /* presentation: a warm mid grey. Separated from STONE
               (96,94,90 -- cooler and darker) and from SMOKE (168,164,170 --
               lighter and bluer) on purpose, because ash is the thing smoke
               becomes and the two must not read as the same material. */,
          2 /* travel: 1/32 of water, the powder value. Dispersion 2 already
                 bounds every landing spot to distance 2; same argument as the
                 SAND row. */,
          0 /* interiorMobile: 0. A POWDER, so the BCRE two-phase argument on
                 the SAND row applies verbatim -- a buried grain having no legal
                 move is the model, not a defect. */,
          0 /* emissive: 0 -- ash is the COLD residue of a fire, not the fire. */,
          0 /* wander: 0 -- a faller. Same structural reason as SAND. */ },

//  ---- 11  ICE -- water's solid phase. The first material that exists only
//  because of temperature: nothing in the reaction table names it, and it
//  comes and goes purely through gThermal's transition columns (WATER below
//  271 K, back to WATER above 275 K). Static, like STONE: a solid is a solid,
//  and an ice block that slumped like sand would be wrong in a way nothing
//  later could repair. Not displaceable, so a frozen pond is a lid.
    {  10 /* rank -- unread, static ladder */, GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */, 0,
        176, 214, 236,
          2 /* travel: unread -- static ladder, never enters the scan */,
          0 /* interiorMobile: unread -- static ladder, never a mover */,
          0 /* emissive: 0 */,
          0 /* wander: 0 -- unread. Static ladder, never a mover. */ },

//  ---- 12  METAL -- the conductor. Inert in every other column on purpose:
//  its whole job is to be the highest `conduct` in gThermal, so a bar dipped
//  in lava carries a front you can watch (docs/HEAT.md, --scene thermal).
//  On no reaction row, and no transition: it does not melt. A metal that
//  became lava would make every vessel built of it a leak at 1450 K.
    {  10 /* rank -- unread, static ladder */, GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */, 0,
        132, 142, 156,
          2 /* travel: unread -- static ladder, never enters the scan */,
          0 /* interiorMobile: unread -- static ladder, never a mover */,
          0 /* emissive: 0 -- the heat view shows its temperature */,
          0 /* wander: 0 -- unread. Static ladder, never a mover. */ },

//  ---- 13..31  UNUSED. Inert, non-void, non-displaceable, untagged, and
//  ---- magenta so a corrupt material byte is instantly visible on screen.
//  ---- gr_mat() masks a corrupt byte into this range; it must land here.
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
    {  10 /* rank */, GR_LADDER_STATIC, 0, 0, 0, 0 /* ratio */, 0 /* ratio */, 0, 255, 0, 255, 2, 0, 0 },
};

// ---------------------------------------------------------------------------
//  THE THERMAL TABLE.  One row per material id, sized GR_MAT_MAX. See
//  GRThermal in the contract header and docs/HEAT.md.
//
//  `init` is physical, in kelvin, at the state the material is in.
//
//  `conduct` is an ORDINAL fitted to nothing yet: real thermal DIFFUSIVITY in
//  mm^2/s, times ~50, rounded. The ranking is the claim; the scale is a first
//  guess, to be fitted against `--scene thermal` (docs/HEAT.md step 5):
//
//      material   alpha mm^2/s   k     note
//      STONE      ~1.2           60    granite/basalt
//      LAVA       ~0.6           30    melt; poorer than the rock it cools to
//      SAND       ~0.25          12    dry, grain contacts dominate
//      ASH        ~0.15           8
//      WATER       0.14           7    still water; convection is the ladder's job
//      PLANT      ~0.1            5    green wood
//      OIL        ~0.08           4
//      gases      --             16    FIRE/SMOKE/STEAM. Real gas diffusivity is
//                                      ~20 but a gas cell is sparse and mostly
//                                      moves; it carries heat by TRANSPORT.
//      EMPTY      --              2    SURFACE exchange to ambient. Slow on
//                                      purpose: a lava pool should crust, not flash.
//
//  Unused rows conduct nothing: a corrupt id must not become a heat path.
//      ICE        ~1.1           55
//      METAL      23 (iron)     200    off the scale; capped below the stability
//                                      bound. Its RANK is the point.
//
//  TRANSITIONS (high/low -> product), each with a hysteresis gap so no cell
//  sits on a threshold and flips every step:
//
//      WATER  < 271 K -> ICE      ICE   > 275 K -> WATER   (gap 4 K round 273)
//      WATER  > 383 K -> STEAM    STEAM decays to WATER on its timer (the
//                                 existing row). Steam that is STILL over 383 K
//                                 when it decays re-boils at once, so hot steam
//                                 stays steam and only cooled steam rains. The
//                                 10 K over the real 373 K is the gap: contact-
//                                 made steam is born at 373 and must condense.
//      LAVA   < 1000 K -> STONE   a basaltic solidus is ~1270 K; the gap below it
//                                 stands in for the latent heat this model does
//                                 not have (below), without which a cell crusts
//                                 the moment it touches cold rock and a lava pool
//                                 on an ash bed walls itself off (measured: at
//                                 1100 K, 16361 of 18200 ash never melts). STONE has
//                                 no reverse: a lava pool must not melt the
//                                 vessel it sits in.
//
//  NO LATENT HEAT, deliberately, like heat capacity (docs/HEAT.md): a
//  transition keeps T, so T alone stays the conserved quantity and the
//  GR_SURFACE=0 sum check keeps working through a phase change. The visible
//  cost is that ice melts as fast as it warms.
//
//  `born` is the reaction-product floor (GRThermal). Non-zero only on the
//  products whose formation releases heat: FIRE, SMOKE, STEAM, and LAVA (melt
//  of ash). Each is its own `init`.
// ---------------------------------------------------------------------------
#define GR_TH(k, c, hiK, hiTo, loK, loTo, bornK) \
    { GR_T_K(k), (c), (hiTo), (loTo), (GR_U16)(hiK), (GR_U16)(loK), (GR_U16)(bornK) }
/// Readability for the threshold columns: a kelvin value, or "never".
#define K_(k)     GR_T_K(k)
#define NO_HI     0xFFFF
#define NO_LO     0
#define NONE_     GR_KEEP
GR_TABLE GRThermal gThermal[GR_MAT_MAX] = {
    //       init  k    high          ->       low          ->       born
    GR_TH( 295,  2,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  //  0 EMPTY  -- T unread; k = SURFACE
    GR_TH( 295, 60,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  //  1 STONE  -- never melts: walls stay walls
    GR_TH( 295, 12,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  //  2 SAND
    GR_TH( 295,  7,   K_(383),   GR_STEAM, K_(271),  GR_ICE,   0        ),  //  3 WATER
    GR_TH( 295,  4,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  //  4 OIL
    GR_TH(1450, 30,   NO_HI,     NONE_,    K_(1000), GR_STONE, K_(1450) ),  //  5 LAVA
    GR_TH(1300, 16,   NO_HI,     NONE_,    NO_LO,    NONE_,    K_(1300) ),  //  6 FIRE
    GR_TH( 600, 16,   NO_HI,     NONE_,    NO_LO,    NONE_,    K_(600)  ),  //  7 SMOKE
    GR_TH( 373, 16,   NO_HI,     NONE_,    NO_LO,    NONE_,    K_(373)  ),  //  8 STEAM
    GR_TH( 295,  5,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  //  9 PLANT
    GR_TH( 295,  8,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  // 10 ASH
    GR_TH( 253, 55,   K_(275),   GR_WATER, NO_LO,    NONE_,    0        ),  // 11 ICE
    GR_TH( 295,200,   NO_HI,     NONE_,    NO_LO,    NONE_,    0        ),  // 12 METAL
#define GR_TH_UNUSED GR_TH(295, 0, NO_HI, NONE_, NO_LO, NONE_, 0)
    GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED,   // 13..17
    GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED,   // 18..22
    GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED,   // 23..27
    GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED, GR_TH_UNUSED,                 // 28..31
#undef GR_TH_UNUSED
};
#undef GR_TH
#undef K_
#undef NO_HI
#undef NO_LO
#undef NONE_

// ---------------------------------------------------------------------------
//  THE REACTION TABLE.  FIRST MATCH WINS, IN TABLE ORDER.
//
//  Column order is fixed by GRReaction in the frozen contract header:
//     mover, blocker, p, newMover, newBlocker, lifetime, clustering, _pad
//
//  TWO KINDS OF ROW LIVE HERE, and the blocker column says which:
//
//    CONTACT ROWS  keyed on the ordered pair (mover, blocker). Fire when the
//                  mover could not move AND the blocker is one of its eight
//                  neighbours (PRINCIPLES 5). TWELVE of them, below.
//
//    DECAY ROWS    blocker == GR_DECAY. Not a contact at all: a regB budget.
//                  `lifetime` is the LIFETIME in steps, `p` the chance the row
//                  fires on each step past it, `newMover` the product.
//                  Three of them, at the bottom. See GranularCommon.h.
//
//  Decay rows are skipped by every contact scan, so the twelve contact rows
//  are all the per-neighbour work in the world.
//
//  Rows are authored over TAG CLASSES wherever the class has more than one
//  member (PRINCIPLES 8): GR_TAG_FLAMMABLE covers OIL and PLANT with one row
//  each way, so adding an 11th flammable material costs zero rows.
//
//  SPECIFIC ROWS SIT ABOVE TAG ROWS. As it stands NO row is shadowed by any
//  other -- every (mover, blocker) pair in the game matches at most one row,
//  and that was checked pair by pair. The rule still governs any row added
//  later: a specific pair that a tag row would also match MUST go above it.
//
//  CONTACT ROWS COME IN PAIRS, ONE PER DIRECTION, and that is not redundancy.
//  The key is the ORDERED pair, and which partner is the mover is decided by
//  geometry, not by the designer: whichever one is STUCK this step is the one
//  that reaches the scan, and the other one may be flowing freely past it. A
//  falling lava blob is not stuck and cannot be the mover; the oil it is
//  falling through, boxed in by its own body, is. Deleting either half of a
//  pair silently removes a direction of the interaction, and it shows up as an
//  intermittent bug rather than as a missing row.
//
//  EVERY `p` AND EVERY LIFETIME BELOW IS `fitted:<AC>`. They are per-SUB-STEP
//  probabilities out of 255, and the sim runs many sub-steps per frame, so the
//  useful mental model is the expected delay for a cell in continuous contact:
//      delay in steps ~= 256 / p        (p=255 -> 1 step, p=1 -> 256 steps)
//  Every number below was chosen by picking that delay, not by feel, and the
//  delay it was chosen for is written next to it.
//
//  THE ONE RELATION THE TUNER MUST NOT INVERT:
//      ignite delay (~4 steps)  <  fire lifetime (24 steps)
//  A flame must get several chances to pass the fire on before its budget
//  expires, or a burn front dies faster than it spreads and criterion 8 fails
//  in a way that looks like "fire does nothing".
// ---------------------------------------------------------------------------

#define GR_REACTION_COUNT 15

GR_TABLE GRReaction gReactions[GR_REACTION_COUNT] = {

    // =====================================================================
    //  CONTACT ROWS
    // =====================================================================

    // ---- QUENCH (PRD criterion 7). Both directions. ----------------------
    // Lava is denser-ranked than water, so lava dropped into a pool SINKS
    // through it and is quenched from above and from the side once it
    // grounds -- which also means a big blob crusts over and preserves its
    // core, exactly like pillow lava.
    //
    // THIS ROW USED TO BE 192, JUSTIFIED AS "contact should look
    // instantaneous". THE MEASUREMENT SAYS THAT WAS BACKWARDS. Swept against
    // --scene lavawater --seed 7 with lava's fitted mobility (topple 255,
    // lateral 96); lava starts at 1653, times in wall-clock at 120 steps/s:
    //
    //    p     @1s    @3s    @5s   @10s   @25s   @50s   @100s   steam peak
    //    16   1215    693    559    497    489    489     489      556
    //    32   1355    854    712    677    677    677     677      347
    //    64   1492   1060    841    663    657    657     657      242
    //    96   1514   1223   1073    859    653    617     615      173
    //   128   1531   1267   1131    946    753    731     731      150
    //   192   1575   1387   1251   1069    855    813     813      135
    //
    // A HIGH p CONVERTS LESS LAVA AND MAKES LESS STEAM, which is the opposite
    // of what "instantaneous" suggests. The mechanism is that the row is what
    // BUILDS the crust: fire it on first contact and every interface cell
    // turns to stone at once, sealing the blob before it can deform into
    // fresh water. Fire it slowly and the interface stays live, the blob
    // keeps working its way in, and the reaction runs for seconds with a
    // steam plume you can actually see.
    //
    // AC7 asks for a rate that "reads as a reaction rather than an instant
    // swap or a slow fizzle". 64 satisfies all three. The sweep above is the
    // evidence for WHY it is 64 and is kept; the numbers it quoted for the
    // SHIPPED build were stale and are replaced here.
    //
    // ===================================================================
    //  RE-MEASURED ON THE SHIPPED BUILD. The old text claimed "657 at 25 s,
    //  657 at 50 s, 657 at 100 s ... 40% of the lava surviving" and a steam
    //  peak of 242. None of those describes what runs today, and nobody
    //  sanctioned the change: the dispersion rewrite made lava mobile, and
    //  Materials.h's own coupling note ("mobility suppresses reactions")
    //  predicts exactly this. THIS IS THE ROT THE HARNESS COULD NOT SEE,
    //  which is why scenes-regress.sh now asserts these numbers instead of
    //  printing them.
    //
    //  Protocol, unchanged and quoted so it can be re-run verbatim:
    //     --verify --scene lavawater --size 256 --seed 7 --steps 12000
    //              --verify-every 5
    //  (1 s = 120 steps; "stopped by" is the last step the lava count
    //  changed, read off the VERIFY stream; the steam peak is TRAJ max.)
    //
    //     lava @1s  @5s  @10s  @25s  @50s  @100s   steam pk    stopped by
    //          1511  934   835   835   835    835    182 @115   step 1165 (9.7 s)
    //
    //  * not an instant swap -- 8.6% of the blob converted after one second;
    //  * reads as a reaction -- 43% converted by 5 s, with a steam plume
    //    peaking at 182 cells (11% of the blob) one second in;
    //  * not a fizzle -- 835 at 10 s and unchanged at 25, 50 and 100 s.
    //    Stopped dead, 50.5% of the lava surviving as a crusted persistent
    //    hazard, +818 stone, and WATER RETURNS TO EXACTLY ITS STARTING
    //    18200 -- the quench cycle closes to the cell.
    //
    //  RE-FITTED AGAIN after interior mobility (P1, 08532b9; PRD_PARITY
    //  item 2 sub-item 4). The previous record of this exact protocol read
    //  1509 / 952 / 815 ... / 815, steam 184, +838 stone. Water's interior
    //  now moves, so the blob's water jacket refreshes a little faster; the
    //  numbers moved by +2.5% lava and -1% steam, and scenes-regress.sh's
    //  lavawater bands were re-centred on these values in the same commit.
    //
    //  The criterion is met and the SHAPE of the result is the same; the
    //  magnitudes moved (more lava survives, a smaller plume) because the
    //  crust now forms around a blob that deforms faster. 64 still selects.
    // ===================================================================
    // 256/64 = ~4 sub-steps = 33 ms of contact before it fires. That is a
    // hiss, and it is deliberately NOT instantaneous.
    { GR_TAG_MATCH(GR_TAG_DOUSING), GR_LAVA,
      64 /* fitted:AC7 -- curve above; ~4 steps = 33 ms */, GR_STEAM, GR_STONE, 0, 0, 0 },
    { GR_LAVA,  GR_TAG_MATCH(GR_TAG_DOUSING),
      64 /* fitted:AC7 -- curve above; ~4 steps = 33 ms */, GR_STONE, GR_STEAM, 0, 0, 0 },

    // ---- WATER PUTS FIRE OUT (PRD criterion 8). Both directions. ---------
    // "Water wins the race against a spreading flame front" is a DESIGN
    // STATEMENT, not a rate, and 255 states it exactly: a flame with water in
    // any of its eight neighbours is out on the next step it fails to move.
    // It used to be 224 -- annotated `fitted:AC8 -- ~1.1 steps`, which was not
    // fitted to anything. Swept 16 / 224 / 255 on --scene garden --seed 7:
    // 16 lets the fire eat three times as much of the plant bed before the
    // water reaches it (plant 19 vs 64 at step 250), which confirms the row
    // matters; 224 and 255 are indistinguishable (64 vs 62, steam peak 84 vs
    // 82). So the top of the range is free, and taking it turns an unfitted
    // magnitude into a structural claim with no measured cost.
    // Fire leaves as STEAM rather than SMOKE: a quenched flame hisses, and it
    // costs the world no water, because the steam decays back to water below.
    { GR_FIRE,  GR_TAG_MATCH(GR_TAG_DOUSING),
      255 /* ratio: always -- water wins by construction, not by a rate */,
      GR_STEAM, GR_KEEP,  0, 0, 0 },
    // ---- STILL WATER BESIDE A FLAME BOILS (PRD_PARITY item 3, back-edge 3).
    // THE EDGE THAT CLOSES THE WATER LOOP FROM THE HEAT SIDE. The two rows
    // above already turn the FIRE into steam; nothing turned the WATER into
    // steam, so heat could not move water anywhere and the only steam in the
    // world came from lava. With this row the loop water -> steam -> water has
    // a second, common driver, and steam made at the waterline rises ~96 cells
    // (the STEAM decay lifetime) before raining back.
    //
    // IT IS DELIBERATELY ONE-SIDED, WHICH THE PAIRING RULE ABOVE FORBIDS BY
    // DEFAULT, so here is the exemption and its reason. The mirror
    // { FIRE, WATER, p, STEAM, STEAM } would sit above { FIRE, DOUSING } and
    // shadow it, which would replace the extinguish's structural 255 -- "water
    // wins by construction, not by a rate" -- with a rate. Extinguishing stays
    // two-sided and unconditional; only the BOILING is one-sided, and it is the
    // same asymmetry, for the same reason, as the PLANT growth row: the mover
    // has to be stuck to reach the scan, so only STILL water boils. Water
    // flowing past a flame is quenching it, not sitting in it.
    //
    // MASS: 1 water + 1 fire -> 2 steam -> 2 water. The water count is
    // therefore UNCHANGED by a flash in the long run (it spends one cell and
    // gets the flame's cell back), which is the same +1 water per extinguished
    // flame the { FIRE, DOUSING } row already produced. No new source.
    //
    // THE FIT. --scene garden --size 256 --seed 7 --steps 3000
    //          --verify-every 5, reading the steam TRAJ peak (what the row
    //          BUYS: water lifted into the air as a plume) against the plant
    //          TRAJ min (what it COSTS: bed the fire ate while a water cell
    //          that would have quenched it boiled away instead).
    //
    //     p      steam pk   plant min   plant@3000   fire pk   fire out
    //     0         75         38          1258        532       yes
    //     8         77         39          1420        532       yes
    //    24         81         39          1170        532       yes
    //    64         94         38          1227        532       yes
    //   128        103         36          1432        532       yes
    //   255        116         35          1496        532       yes
    //
    // p = 0 IS NOT THE SAME AS NOT HAVING THE ROW, which is why it is on the
    // curve: a specific row shadows the tag row below it whatever its p, so
    // even at 0 water-as-mover stops extinguishing and only fire-as-mover
    // does. The baseline (no row at all) reads steam pk 77, plant min 38.
    //
    // Monotone on both columns and NO KNEE, so the value is not chosen by an
    // optimum -- there isn't one -- but by the RELATION the file has to keep
    // true. The delay model at the head of this table is delay ~= 256/p:
    //
    //        EXTINGUISH  p=255  ~1 step      a flame beside water is out
    //        BOIL        p=128  ~2 steps     the water it was standing in
    //
    // Boiling must be STRICTLY SLOWER than extinguishing or "water wins by
    // construction" stops being true of the file, and 255 is exactly the value
    // that erases the ordering. 128 is the largest value that keeps it, and it
    // takes 68% of the available steam gain (28 of the 41 cells between p=0
    // and p=255). The plant-min column shows no signal to trade against: it
    // moves 38 -> 36 across the whole sweep, on a bed the fire burns from 6214
    // to under 40 at every value, and plant@3000 is non-monotone noise.
    { GR_WATER, GR_FIRE,
      128 /* fitted:P3-rain -- curve above; ~2 steps = 17 ms, deliberately
             SLOWER than the 1-step extinguish directly below */,
      GR_STEAM, GR_STEAM, 0, 0, 0 },

    { GR_TAG_MATCH(GR_TAG_DOUSING), GR_FIRE,
      255 /* ratio: always -- same row, other direction. Still reached by every
             DOUSING material except WATER, which is claimed by the specific
             boiling row above; and still reached for water whenever the flash
             roll fails. */,
      GR_KEEP,  GR_STEAM, 0, 0, 0 },

    // ---- PLANT GROWS INTO WATER (PRD criterion 9). ------------------------
    // The COPY verb, and the only row in the file that MAKES a solid.
    // Deliberately keyed with WATER as the mover, not PLANT: the mover has to
    // be stuck to reach the scan, so only STILL water becomes plant. A plant
    // on a riverbank grows; a plant in the current does not. That is a
    // feature, it is legible on screen, and it is also what stops the growth
    // rate scaling with the length of the plant's whole perimeter.
    // p = 1 IS THE FLOOR OF THE KNOB (1/256 per sub-step). Re-measured this
    // pass, --scene garden --size 256 --seed 7, plant count against wall-clock
    // at 120 steps/s (the bed is burnt down to 64 cells by the ignition source
    // in the first 2 s, so this is regrowth from almost nothing):
    //
    //    4 s  192      21 s  2057      50 s  2810      83 s  3007
    //    8 s  713      25 s  2473      67 s  2926     100 s  3072
    //   17 s 1591                                  (water 3010 -> 15)
    //
    // Visible growth inside 4 s, an order of magnitude in 20 s, and it stops
    // when the water runs out. That is AC9's "watchable" on both sides, and it
    // is the whole reservoir eventually -- water beside a plant is water you
    // have spent. This is FITTED but with NO HEADROOM DOWNWARD: the value is
    // already the smallest non-zero byte, growth is p-limited rather than
    // geometry-limited (~0.25-1.0 conversions per step against a 100-200 cell
    // interface, which is what p=1/256 predicts), and anyone who wants it
    // slower has run out of probability. Slower needs growth to become a regB
    // budget of its own -- engine work. See the handoff.
    { GR_WATER, GR_PLANT,
      1 /* fitted:AC9 -- curve above; THE MINIMUM NON-ZERO VALUE, no headroom */,
      GR_PLANT, GR_KEEP,  0, 0, 0 },

    // ---- FIRE SPREADS THROUGH FLAMMABLES (PRD criteria 8, 9). ------------
    // The mover is spent and the blocker catches: the front advances one cell
    // and leaves smoke behind it. This single pair of rows burns OIL and
    // PLANT and would burn an 11th flammable for free.
    // ~4 steps, six times shorter than the flame's 24-step budget, so a flame
    // gets several attempts before it burns out. Do not invert that ratio.
    //
    // THIS IS THE IGNITION FAMILY REFERENCE = 1.00, and what it actually buys,
    // measured rather than asserted: --scene oilfire --seed 7, a 32534-cell oil
    // body ignited from 16 cells at its centre, sampled every 25 steps and read
    // in wall-clock at 120 steps/s:
    //
    //     0.2 s  fire   99  smoke    304        2.1 s  fire 1061  smoke 24543
    //     0.6 s  fire  460  smoke   2696        2.5 s  fire  252  smoke 22906
    //     1.0 s  fire  726  smoke   7372        2.9 s  fire    0  smoke 15201
    //     1.9 s  fire 1248  smoke  22183 (pk)   4.4 s  fire    0  smoke     0
    //
    // A clean rise-peak-fall. The table above is the evidence for the VALUE, and
    // it was taken on the FULL-BOX oilfire (see the notice at the head of this
    // file); reproduce it with GR_OILFIRE_FULL=1.
    //
    // FOR THE SHIPPED BUILD AND THE SHIPPED SCENE the numbers are these,
    // re-measured at --verify-every 5 on --scene oilfire --seed 7 so the peaks
    // are real peaks. 1 s = 120 steps; the pool is 8050 cells:
    //
    //     fire  peak 241 @ 0.54 s (3.0% of the pool -- a thin front, not a
    //                              sheet of flame), out by 1.7 s
    //     smoke peak 8065 @ 1.7 s, 297 still standing at 3.3 s,
    //                              cleared by 3.6 s
    //     oil   8050 -> 1, i.e. a single cell of residue in a floor corner
    //
    // Spreads, smokes, dies -- criterion 8, with burnout=1 reported by the
    // harness, and the smoke outliving the flame by 2.1x so it still reads as
    // the EVIDENCE that fire ran.
    //
    // AND THE IGNITION GEOMETRY CHANGED WITH THE SCENE, which matters to this
    // pair more than to any other row in the file. The full box lit because
    // FIRE was the stuck partner (packed against the lid, every rung refused).
    // An open pool lights because OIL is: a surface oil cell has its own
    // material below and to both sides and `up` is not a rung for a faller, so
    // it probes every step, and the ignition block gives it two or three FIRE
    // neighbours, which the clustering column turns into certainty. The pool
    // burns from 8050 to 1 either way. THE PAIRING RULE AT THE HEAD OF THIS
    // TABLE IS WHAT MADE THAT SCENE EDIT POSSIBLE WITHOUT TOUCHING A NUMBER.
    //
    // TWO CORRECTIONS TO WHAT THIS USED TO SAY. It claimed the fire was "out at
    // 2.9 s ... with the smoke clearing by 4.4 s", and elsewhere in this file
    // that oilfire finishes "with no unburnt island left". Both were measured
    // before the dispersion rewrite. Burnout is now 4.0 s, clearance 5.0 s, and
    // 656 cells DO survive -- oil that reached the walls and the floor corners
    // ahead of the front, which is a consequence of oil being mobile, not of the
    // fire being weak. The residue is stable and stays 656 out to 20 s.
    //
    // THE `clustering` COLUMN IS 255 ON BOTH HALVES, AND 255 IS A STRUCTURAL
    // END RATHER THAN A FIT (PRD_PARITY item 4, the connected-front half).
    // The engine adds `clustering * (matching neighbours - 1)` to `p`, so at
    // 255 the row says exactly one thing:
    //
    //     ONE flame beside a fuel cell leaves the authored p untouched.
    //     TWO or more make ignition CERTAIN.
    //
    // That is a relation, not a magnitude -- the ~4-step delay above is
    // unchanged for an isolated contact, and the only new number is the "or
    // never" / "or always" end of the family, which this file already treats as
    // structural. A swept intermediate would have been a dimensional value with
    // nothing to fit it against beyond the same connectivity readout.
    //
    // WHAT IT BUYS, MEASURED on --scene oilfire --size 256, at the step of peak
    // fire count, from a 1:1 ASCII dump of the whole world. TAKEN ON THE
    // FULL-BOX GEOMETRY (GR_OILFIRE_FULL=1); on the shipped pool, which is a
    // quarter the size, the same control gives largest 8 -> 60 and adj_frac
    // 0.6316 -> 0.7386, i.e. the same shape at a quarter the scale, and
    // scenes-regress.sh's re-fitted bands are on those:
    //
    //                          clustering 0        clustering 255
    //     fire cells                  1263 @240             871 @175
    //     with a fire neighbour      0.6279                0.6992
    //     connected components          732                   378
    //       largest                      11                   216
    //       single cells                 470                   262
    //     stranded oil singletons        310                     9
    //
    // The number the item names (the adjacent fraction) moves only 0.63 -> 0.70
    // and it is a WEAK discriminator -- it reads 0.63 on the build the item
    // calls "near-zero", and it is nearly flat across the baseline's whole burn
    // (0.58 to 0.65 from step 120 to 320). The component structure is what
    // actually changed: the largest connected piece of fire goes from 11 cells
    // to 216, and the "stray unburned oil singletons stranded in the smoke"
    // the item also names go from 310 to 9.
    //
    // THE MOST LEGIBLE NUMBER, and the one to re-measure if this row is ever
    // touched: in the 100x40 window the item's visual test names, take each row
    // that still has an oil edge and ask whether the cell immediately in front
    // of it is FIRE. While the front crosses that window it is 1 or 2 rows out
    // of 35-39 before (0.03-0.06, at steps 180/200/220/240) and 38-40 out of 40
    // after (0.95-1.00, at steps 110/120/130/140/150). The flame stops being
    // sprinkled through the smoke behind the fuel and becomes a line lying on
    // it.
    //
    // THE COUPLING THIS BUYS IT WITH, stated because it is real and it is not
    // free: a connected front is a FASTER front. Every cell along it lights on
    // the same sub-step instead of waiting its own dice roll, so the burn
    // finishes sooner -- fire peaks at step 175 rather than 240 and the pool is
    // spent by ~step 200. Lowering `p` does not undo it (swept p = 4..64 at
    // clustering 255: the peak stays 838..912 and the peak step 175..185),
    // because `p` governs the FIRST light and the isolated ember, not the
    // speed of a front that is already connected. The `oilfire fire peak` band
    // in scenes-regress.sh is re-fitted for this.
    { GR_FIRE,  GR_TAG_MATCH(GR_TAG_FLAMMABLE),
      64 /* fitted:AC8 -- ~4 steps (33 ms); the isolated-contact rate, and
             unchanged by the clustering column beside it */,
      GR_SMOKE, GR_FIRE,  0,
      255 /* ratio: the structural "always" end -- see the note above */, 0 },
    { GR_TAG_MATCH(GR_TAG_FLAMMABLE), GR_FIRE,
      64 /* fitted:AC8 -- same row, other direction; the ignition reference */,
      GR_FIRE,  GR_SMOKE, 0,
      255 /* ratio: same row, other direction */, 0 },

    // ---- LAVA IGNITES FLAMMABLES (PRD criterion 9). ----------------------
    // Lava is NOT consumed: it is the persistent hazard in the world, and a
    // lava blob that burned itself out on the first plant it met would be a
    // worse toy.
    //
    // NO SCENE IN THE REPOSITORY EVER BRINGS LAVA INTO CONTACT WITH A
    // FLAMMABLE. `mixed` is the only scene holding lava, oil and plant at once
    // and its pockets never touch: swept 8 / 96 / 255 and all three runs are
    // BIT-IDENTICAL over 3000 steps (oil -147, lava -153, plant 0, fire out,
    // smoke peak 227 -- the same numbers three times). So this p cannot be
    // fitted today, and the previous `fitted:AC9 -- ~2.7 steps` was not a fit.
    // Rather than leave a magnitude nobody can defend, it is tied to the
    // ignition family reference above at 1.00: LAVA LIGHTS THINGS AT THE SAME
    // RATE FIRE DOES. That is a ratio, it is one fewer number in the world, and
    // it is falsifiable the moment a scene exists to falsify it.
    // THE MISSING SCENE, for whoever owns Scene.swift: a lava blob resting on a
    // plant bed inside the standard box, reporting the plant and fire count
    // trajectories. It is the only PRD edge with no instrument at all.
    { GR_LAVA,  GR_TAG_MATCH(GR_TAG_FLAMMABLE),
      64 /* ratio: 1.00 of the ignition reference. UNEXERCISED BY EVERY SCENE. */,
      GR_KEEP,  GR_FIRE,  0,
      255 /* clustering: ratio, tied to the FIRE ignition rows above at 1.00,
             on the same argument their `p` is tied on -- lava lights things
             the way fire does, and a front of lava is a front. Like that `p`,
             UNEXERCISED BY EVERY SCENE, and that is MEASURED rather than
             assumed: with these two bytes at 255 and at 0, all twelve scenes
             are bit-identical (counts, mathash and bytehash on every VERIFY
             line of a 600-step --verify-every 1 run). `mixed` DOES change
             under this commit, but it changes under the FIRE rows above --
             setting only the lava pair back to 0 leaves it changed. */, 0 },
    { GR_TAG_MATCH(GR_TAG_FLAMMABLE), GR_LAVA,
      64 /* ratio: 1.00 of the ignition reference. UNEXERCISED BY EVERY SCENE. */,
      GR_FIRE,  GR_KEEP,  0,
      255 /* clustering: ratio 1.00 -- same row, other direction. */, 0 },

    // ---- LAVA RE-MELTS WHAT IS SOFT ENOUGH (PRD_PARITY item 3, back-edge 2).
    // THE ONLY BACK-EDGE ON THE ROCK SIDE OF THE GRAPH. LAVA + DOUSING ->
    // STONE is one-way and STONE is on no row, so before this pair lava was a
    // CONSUMABLE: every scene spent its lava once and then had none. It is
    // supposed to be the persistent hazard in the world (see the LAVA/FLAMMABLE
    // note above, which says so and was not true of the graph).
    //
    // WHAT IS MELTABLE IS A TAG, AND IT IS A ONE-BIT HARDNESS. See
    // GR_TAG_MELTABLE in GranularShaderTypes.h for why the bit is one bit and
    // why STONE and SAND may never carry it (the halo/vessel seal, and the
    // strong conservation test's only witness). Today the class is ASH alone,
    // so the cycle that closes is
    //     flammable -> fire -> smoke -> ASH -> lava -> stone
    // and the rock half of it -- stone -> lava -- is still open. That is stated
    // rather than glossed: this pair makes lava a hazard that GROWS on the
    // residue of a fire, not a full rock cycle.
    //
    // BOTH DIRECTIONS, per the pairing rule. A lava blob creeping over a bed of
    // ash is the stuck one; a grain of ash resting on a lava surface is the
    // stuck one. Deleting either half loses a direction.
    // THE FIT, AND THE SCENE THAT MAKES IT POSSIBLE. `--scene lavaash` was
    // added with this row (Scene.swift) for the reason this file has asked for
    // twice: a lava row with no scene behind it cannot be fitted and has to be
    // pinned and labelled UNEXERCISED, which is what happened to the two
    // LAVA/FLAMMABLE rows above. lavaash is a 244-wide bed of 18200 ASH cells
    // with a 1653-cell lava blob dropped into it and NO WATER, so the quench
    // row cannot fire and the lava count is a direct read of the melt rate --
    // it can only go up, and only by melting ash.
    //
    //   --verify --scene lavaash --size 256 --seed 7 --steps 12000
    //            --verify-every 5     (1 s = 120 steps; the bed is 18200 cells
    //                                  and lava saturates at 19853)
    //
    //     p     lava@1s  @5s    @10s   @25s   @100s   bed gone at
    //     1      2259    3399    4448   7557  19768   not by 100 s
    //     2      2873    5533    7712  13925  19853   5700  (47 s)
    //     4      4075   11269   16142  19853  19853   2100  (17.5 s)
    //     8      5978   17793   19853  19853  19853   1015  (8.5 s)
    //    16      8554   19853   19853  19853  19853    490  (4.1 s)
    //    32     12495   19853   19853  19853  19853    205  (1.7 s)
    //    64     16284   19853   19853  19853  19853    170  (1.4 s)
    //
    // THE MELT IS AUTOCATALYTIC -- every melted cell is new lava that melts
    // more -- so this is a FRONT SPEED, not a per-cell delay, and the curve is
    // far steeper than the 256/p model at the head of the table. That is why
    // it lands two family steps below the ignition reference instead of at it:
    // at 64, the rate lava lights a flammable, a whole bed is gone in 1.4 s,
    // which is the "instant swap" AC7 rejects in as many words.
    //
    // 4 SELECTS on the same three-part test AC7 states for the quench:
    //   * not an instant swap -- 13% of the bed at 1 s, and a front you can
    //     watch cross the box;
    //   * reads as a reaction -- 53% at 5 s;
    //   * not a fizzle -- finished at 17.5 s, against p=2's 47 s and p=1's
    //     never.
    // It is also the physical ordering: melting a solid is far more expensive
    // than lighting a fuel, so melt (4) << ignite (64) is the right sign, and
    // 1/16 is a clean ratio to it.
    { GR_LAVA,  GR_TAG_MATCH(GR_TAG_MELTABLE),
      4 /* fitted:P3-melt -- curve above; a front, not a flash */,
      GR_KEEP,  GR_LAVA,  0, 0, 0 },
    { GR_TAG_MATCH(GR_TAG_MELTABLE), GR_LAVA,
      4 /* fitted:P3-melt -- same row, other direction */,
      GR_LAVA,  GR_KEEP,  0, 0, 0 },

    // =====================================================================
    //  DECAY ROWS -- blocker == GR_DECAY, the `lifetime` column in steps.
    //  These are the three transitions that must happen with NO PARTNER.
    //  Before the budget channel existed they had to be faked as self-contact
    //  rows ({FIRE,FIRE}, {STEAM,STEAM}, {SMOKE,SMOKE}), which only fired for
    //  a cell that was packed against its own kind -- so a single flame in
    //  open air burned forever and a thin wisp of steam never came home.
    //  Three rows deleted, three defects with them.
    // =====================================================================

    // ---- FIRE DIES OUT (PRD criterion 8). --------------------------------
    // THE FLAME LIFETIME, and the reason a burn terminates instead of leaving
    // a permanent glowing scar. p = 255 makes it a crisp fixed 24 steps
    // rather than a geometric tail, because "fire lasts a moment and then it
    // is smoke" is a rule a player can actually read off the screen, and a
    // long random tail is not.
    // 24 steps is six ignite-attempts (see the ratio warning above) and, at
    // fire's mobility, a drift of only two or three cells -- so a flame stays
    // where the fuel is instead of walking off it.
    { GR_FIRE,  GR_DECAY,
      255 /* ratio: crisp, not a tail -- and the reference the other two decay
             rows were pulled up to match */, GR_SMOKE, GR_KEEP,
      24 /* fitted:AC8 -- lifetime, 24 steps = 0.2 s. Six ignite attempts at
             the family's ~4-step delay; measured burnout at 2.9 s in
             --scene oilfire with no unburnt island left. */, 0, 0 },

    // ---- STEAM RETURNS TO WATER (PRD criterion 7). -----------------------
    // The other half of the quench cycle: water -> steam -> water, closed.
    // 96 steps = 0.8 s at 120 steps/s, deliberately LONG next to fire's 24: the
    // steam has to be a visible plume that rises a good distance before it rains
    // back, or the "returns to water" half of criterion 7 happens inside the
    // splash and nobody sees it. A gas with the V rung rises one cell per step
    // unconditionally, so 96 steps is ~96 cells of travel -- a plume, on any
    // screen. Confirmed alive: --scene lavawater holds a standing steam
    // population that peaks at 242 cells and then decays, never reaching zero
    // while lava and water are still in contact.
    //
    // p = 255 AND NOT THE OLD 192. The 192 was annotated "soft edge" and it
    // could not have produced one: a decay row fires with probability p/255 per
    // step once regB reaches the lifetime, so the geometric tail it adds has
    // mean 255/p steps -- 1.3 steps at p=192, against a 96-step lifetime. That
    // is 1.4%, i.e. nothing, and the comment describing it was false. The cloud
    // already thins from its edges for a real reason: its cells were CREATED at
    // different times, so they expire at different times. A tail that actually
    // softened anything would need p ~ 32 (mean tail 8 steps) and nothing has
    // asked for one. Crisp, and honest about it.
    { GR_STEAM, GR_DECAY,
      255 /* ratio: crisp. p<255 buys a mean 255/p tail; at the old 192 that
             was 1.3 steps out of 96 and did nothing. */, GR_WATER, GR_KEEP,
      96 /* fitted:AC7 -- lifetime, 96 steps = 0.8 s = ~96 cells of rise */, 0, 0 },

    // ---- SMOKE SETTLES INTO ASH (PRD_PARITY item 3, back-edge 1). ---------
    // THIS ROW USED TO DESTROY MATTER AND NO LONGER DOES. It read
    // { GR_SMOKE, GR_DECAY, 255, GR_EMPTY, ... } and was described as "the only
    // row in this file that destroys matter ... without it a sealed box fills
    // with permanent smoke and every burn leaves a monument". The monument was
    // the right worry and the wrong fix: deleting the matter made the whole
    // combustion chain a MASS SINK, so every scene drained to void -- oilfire
    // ran 32534 oil cells down to 656 in 3.3 s and ended empty=55688 out of
    // 65536, a black chamber you cannot build anything in. Smoke now condenses
    // into ASH, a falling powder, so a burn leaves a floor rather than a hole.
    // AFTER THIS CHANGE NO ROW IN THE FILE NAMES GR_EMPTY, which makes the
    // empty count invariant on every scene -- a second witness for nonneg.sh's
    // strong per-material test, where sand used to be the only one.
    // Longest lifetime in the table: smoke is the EVIDENCE that fire ran
    // (PRD, material 7), so it has to outlive the fire by a lot. 160 steps is
    // ~7 flame lifetimes = 1.3 s, and the measurement backs it: in --scene
    // oilfire the fire is out at 2.9 s and the smoke is still 15201 cells at
    // that instant, only clearing at 4.4 s. The evidence outlives the event by
    // 1.5x, which is the point of the row.
    // p = 255 for the same reason as steam: the "soft edge" the old 192
    // claimed was a mean tail of 1.3 steps out of 160 (0.8%), i.e. nothing.
    // NOTE FOR THE INTEGRATOR, NOW OBSOLETE AND KEPT AS A RECORD: this row used
    // to leave an EMPTY cell carrying the old regA and flags bytes rather than
    // a canonical all-zero void, which meant "empty implies zero bytes" was no
    // longer true outside a freshly generated scene. It produces ASH now, so
    // the row manufactures no void at all and the caveat is gone.
    { GR_SMOKE, GR_DECAY,
      255 /* ratio: crisp. Was 192; see the STEAM row for why that bought
             nothing. */, GR_ASH, GR_KEEP,
      230 /* fitted:AC8, RE-FITTED AS P3-ash BECAUSE THE ROW'S PRODUCT
               CHANGED, AND RE-FITTED AGAIN AS P4b BECAUSE THE BURN GOT
               FASTER. 24 -> 160 -> 230; both re-fits are recorded below in
               order, because a lifetime is a duration and this row's target is
               a PICTURE AT A FIXED STEP, so it is a function of how long the
               fire takes. This byte used to decide only how long the evidence
               hung in the air; it now also decides when the FLOOR appears,
               because the smoke that expires is the ash that lands. Both
               halves have to be true at the moment a viewer looks, which the
               PRD_PARITY item 3 visual test pins at step 400 (3.3 s):

                 --verify --scene oilfire --size 256 --seed 7 --steps 3000
                          --verify-every 5

                 life   smoke pk   smoke@400   ash@400   ash>smoke at
                   40      8149           2     31900     step 145
                   80     14771         164     31730     step 270
                  160     24393        7067     24827     step 355
                  240     29944       21358     10536     step 435

               40 and 80 dump the whole burn onto the floor before the flame is
               even out -- smoke peaks at a third of its proper size and there
               is nothing left in the air to see. 240 is the opposite: at step
               400 the chamber is 21358 cells of smoke over a floor that has
               barely started, so the visual test would show a grey room and
               not a burnt one. 160 is the only value tested at which BOTH are
               true at step 400 -- a 24827-cell ash floor AND 7067 cells of
               smoke still standing over it -- and it keeps AC8's original
               claim unchanged (the smoke outlives the flame; fire is out at
               step ~480 and smoke burns out on every row of the sweep).
               Terminal ash is 31894 at every value from 80 up.

               P4b RE-FIT, 160 -> 230. The connected-front `clustering` column
               on the ignition rows above makes the burn finish sooner: fire
               peaks at step 175 instead of 240 and the pool is spent by ~200.
               At 160 the step-400 picture the fit above was CHOSEN for stopped
               being true -- 36 cells of smoke over a finished 32507-cell floor,
               i.e. the grey is gone before the viewer looks. Same protocol,
               same command, same seed, re-run on the connected front:

                 life   smoke@400   ash@400   ash>smoke at
                  160          36     32507      step 300
                  180         280     32263      step 320
                  200        1542     31001      step 340
                  210        2723     29820      step 350
                  220        4425     28118      step 360
                  230        6890     25653      step 370
                  240        9837     22706      step 380

               230 reproduces the P3 fit's own chosen balance (7067 smoke over
               24827 ash, crossing at step 355) as closely as the grid allows:
               6890 over 25653, crossing at 370. It is picked by matching the
               target the previous fit set, not by taste, and NOT from the flat
               top of the curve -- 240 and above saturate at "no smoke has
               expired yet" and stop being fittable.

               Smoke peak rises with it, 24393 -> 32443, because at this
               lifetime essentially all the oil is smoke at once before any of
               it settles. The `oilfire smoke peak` band in scenes-regress.sh is
               widened for that. Terminal ash is now 32543: the connected front
               leaves 7 unburnt oil cells instead of 557, so almost the whole
               pool reaches the floor. */,
      0, 0 },
};

#endif // GRANULAR_MATERIALS_H
