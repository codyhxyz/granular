//
//  GranularShaderTypes.h
//
//  THE authoritative definition of everything shared between CPU (Swift) and
//  GPU (Metal). Included by every .metal file and imported by the Swift target.
//  If you change anything here, both sides change together by construction.
//
//  Clean-room: derived from first principles for this project. No code, tables,
//  or constants copied from any GPL falling-sand implementation.
//

#ifndef GRANULAR_SHADER_TYPES_H
#define GRANULAR_SHADER_TYPES_H

#ifdef __METAL_VERSION__
    #define GR_UINT uint
    #define GR_U8   uchar
    #define GR_I16  short
    #define GR_U16  ushort
#else
    #include <stdint.h>
    #define GR_UINT uint32_t
    #define GR_U8   uint8_t
    #define GR_I16  int16_t
    #define GR_U16  uint16_t
#endif

// ===========================================================================
//  CELL FORMAT -- 32 BITS, ONE RGBA8 TEXEL
// ===========================================================================
//
//      byte 0 (R)   material   material id, 0 .. GR_MAT_COUNT-1
//      byte 1 (G)   regA       RANDOM-INITIALISED. Per-grain colour grain and
//                              the decorrelating input to every probability
//                              roll, so two adjacent grains of the same
//                              material do not roll in lockstep.
//      byte 2 (B)   regB       ZERO-INITIALISED. Fuel, timers, budgets.
//                              LIVE. It is a saturating AGE: pc_age() advances
//                              it by one every step for any material with a
//                              DECAY ROW, and the row fires when it reaches the
//                              row's lifetime (GranularCommon.h, "DECAY ROWS").
//                              That is PRINCIPLES §7's transported-with-decrement,
//                              and it decides FIRE->SMOKE, STEAM->WATER and
//                              SMOKE->EMPTY. Render.metal shades by it.
//                              (This paragraph previously read "Nothing in the
//                              engine reads it yet". It has been false since the
//                              decay rows shipped, in the header every other file
//                              includes, and it cost at least one agent a wasted
//                              pass. If you change the engine, change this.)
//      byte 3 (A)   flags      bit 0    = FLOW, the last lateral spread
//                                         direction (0 = left, 1 = right).
//                              bits 1-3 = MOMENTUM, the rung last taken.
//                              bits 4-7 reserved.
//
//  The material field is NO LONGER density-ordered. Density is a COLUMN in the
//  property table (Kernels/Materials.h), which is what lets material ids be
//  assigned for legibility while density stays an independent ordinal rank.
//
//  Metal side: a cell is a `uchar4`. Buffers are `device uchar4 *`, textures
//  are `rgba8Uint` linear views over the identical bytes.
//  Swift side: a cell is a little-endian `UInt32` (byte 0 in the low 8 bits).

#define GR_EMPTY  0
#define GR_STONE  1
#define GR_SAND   2
#define GR_WATER  3
#define GR_OIL    4
#define GR_LAVA   5
#define GR_FIRE   6
#define GR_SMOKE  7
#define GR_STEAM  8
#define GR_PLANT  9
#define GR_ASH    10
#define GR_ICE    11
#define GR_METAL  12

#define GR_MAT_COUNT 13
/// Property tables are sized to this and material ids are masked with
/// GR_MAT_MAX-1 before indexing, so a corrupt byte can never index out of
/// bounds. Must be a power of two >= GR_MAT_COUNT.
///
/// 32 IS A HARD CEILING, NOT A DEFAULT. The byte holds 256 ids, but
/// gr_blocker_accept() (GranularCommon.h) and gr_static_mask() (Field.metal)
/// each return one bit per material in a `uint`; at 33 the first silently
/// mis-accepts on the propose hot path. Past 32 is a structural change (split
/// masks), not an edit here. The static_assert below enforces it.
#define GR_MAT_MAX   32

// ---------------------------------------------------------------------------
//  FLAGS BYTE
// ---------------------------------------------------------------------------
//  Read from the SOURCE cell's own state at time t and never from anything
//  mutated mid-pass. That is not a style rule: propose and commit both evaluate
//  the move ordering, and L1 in ProposeCommit.metal requires "a strict total
//  order evaluated identically by both threads". A flag read from a mutated
//  cell would make the two disagree, which is a determinism bug.

#define GR_F_FLOW 1     // bit 0: 0 = prefers left, 1 = prefers right

/// bits 1..3 -- MOMENTUM: which rung this cell last actually took, so the
/// ladder can be biased toward repeating it. Values are the rung indices
/// 0..4 (V, VL, VR, L, R) plus GR_M_HOP for a multi-cell lateral. Which SIDE
/// is not stored twice -- FLOW above already holds it.
///
/// GR_M_NONE IS DELIBERATELY 0, WHICH IS ALSO RUNG V, and that is not a
/// collision to be tidied up later. The only thing anything asks this field is
/// "did the last move have a horizontal component, and how much", and "I fell
/// straight down" and "I did not move" are the same answer: none. Making them
/// one code means a ZERO-INITIALISED cell -- from the scene generator, from the
/// brush, from a reaction product -- is already correct with no cooperation
/// from the host and no stamping pass, which is the same argument regB's
/// count-up direction rests on.
///
/// A bias only touches what a mover TRIES FIRST, never what it may LAND ON --
/// containment lives in pc_can_enter, so the sealed vessel is safe by
/// construction, and reordering rungs changes WHICH permutation you get, not
/// WHETHER it is one, so conservation is untouched.
#define GR_F_MOM_SHIFT 1
#define GR_F_MOM_MASK  (7 << GR_F_MOM_SHIFT)
#define GR_M_NONE 0
#define GR_M_HOP  5

/// bits 4..5 -- KICKS SPENT. How many consecutive AGAINST-GRAVITY moves the
/// medium has already given this cell since the last time it came to rest.
/// It is stored as a count UP rather than a budget down for the same reason
/// regB is: ZERO MUST MEAN "FRESH", so a cell written by the scene generator,
/// the brush or a reaction is correct with no cooperation and no stamping pass.
///
/// WHY A BUDGET EXISTS AT ALL, AND IT IS THE DIFFERENCE BETWEEN A BLAST AND
/// ANTIGRAVITY. The medium's one added rung (Field.metal, and the read in
/// ProposeCommit.metal) lets a mover go UP one cell when the pressure gradient
/// under it is over GR_F_LIFT. Offered once to a mover that is already stuck,
/// that is a one-cell shimmer and nothing more -- MEASURED: `burst` threw its
/// bed's topmost grain exactly ONE row in 400 steps. Offered ahead of the fall
/// so it can repeat, it throws properly -- and, WITH NOTHING TO STOP IT,
/// IT ALSO NEVER STOPS. MEASURED, and this is why these two bits exist:
/// `oilfire` at step 220 had its entire oil pool hanging in the upper half of
/// a sealed chamber, suspended, with bare floor underneath, because a
/// continuous fire keeps the gradient over the threshold forever and every
/// droplet took the up-rung every step for hundreds of steps. That is not a
/// medium shoving matter, it is gravity switched off, and the harness caught
/// it: `oilfire oil consumed` fell from -7905 to -5153 because the fuel was
/// never in contact with the flame long enough to burn.
///
/// SO: A KICK IS SPENT, AND ONLY LANDING BUYS ANOTHER. The count starts at
/// zero, EVERY LIFT ADDS ONE, the rung is refused at GR_KICK_MAX, and the
/// count is cleared ONLY when the cell STAYS PUT -- not when it moves, and
/// specifically not when it falls. A grain
/// therefore goes up at most GR_KICK_MAX cells, comes down ballistically
/// however far it has to, and is only thrown again once it has landed. A cell
/// hanging in open air has nothing under it, so it lands on the floor of
/// whatever it is over, and a burst cannot hold anything up.
///
/// IT COSTS NO BYTES AND NO BIT-IDENTITY. These were free bits; the field is
/// INCREMENTED only by a lift and CLEARED to zero by staying put, so in a scene
/// where nothing is ever lifted -- which is every scene with no reaction in it,
/// since their field is identically zero -- every cell holds 0 forever, every
/// clear writes a zero over a zero, and every byte is exactly what the
/// pre-medium engine wrote. Verified, bytehash included, on all six.
#define GR_F_KICK_SHIFT 4
#define GR_F_KICK_MASK  (7 << GR_F_KICK_SHIFT)
/// fitted:P6-throw -- THE LARGEST CAP AT WHICH `oilfire` STILL BURNS ITS POOL.
/// This is a real fit against two named targets pulling in opposite directions,
/// and both of them are existing acceptance bands rather than taste:
///
///     GR_KICK_MAX   burst best rise / cells thrown   oilfire oil delta
///     0 (no rung)         --                             -8046   (control)
///     1 (as shipped)       1 /  40                        -7905
///     3                    2 /  40                        -7512
///     7                    6 / 144                        -7145   <-- taken
///    15                   11 / 120                        -6296   FAILS
///  no cap                 11 / 120                        -5153   FAILS
///
/// scenes-regress.sh's `oilfire oil consumed` band is [-8050..-6800] and it is
/// the thing that fails first: past 7 the medium throws the fuel clear of its
/// own flame often enough that the pool stops burning down. Below 7 the throw
/// stops being visible -- at 3 the bed's furthest grain stands TWO rows proud
/// of a surface it is eight cells above, which nobody would call an eruption.
/// 7 is the last value that clears both, and it needs three bits (4..6); bit 7
/// is still free.
#define GR_KICK_MAX 7

// ---------------------------------------------------------------------------
//  MOVEMENT LADDER (PRINCIPLES §3)
// ---------------------------------------------------------------------------
//  ONE movement rule: an ordered list of relative offsets, tried in order,
//  first legal one wins. The list is expressed as a 5-bit mask over RUNGS plus
//  a vertical sign, so every class in the game is one byte of data:
//
//      powder = V | VL | VR                    ( = GR_LADDER_POWDER )
//      liquid = V | VL | VR | L | R            ( = GR_LADDER_LIQUID )
//      gas    = liquid, with rises = 1         ( = GR_LADDER_GAS )
//      static = 0                              ( = GR_LADDER_STATIC )
//
//  "V" is the gravity direction: +y for ordinary matter, -y when `rises` is
//  set. The evaluator applies the sign; a material never names a direction.

#define GR_RUNG_V   1    // straight along gravity
#define GR_RUNG_VL  2    // diagonal, left
#define GR_RUNG_VR  4    // diagonal, right
#define GR_RUNG_L   8    // lateral, left
#define GR_RUNG_R   16   // lateral, right

#define GR_LADDER_STATIC 0
#define GR_LADDER_POWDER (GR_RUNG_V | GR_RUNG_VL | GR_RUNG_VR)
#define GR_LADDER_LIQUID (GR_LADDER_POWDER | GR_RUNG_L | GR_RUNG_R)
#define GR_LADDER_GAS    GR_LADDER_LIQUID

// ---------------------------------------------------------------------------
//  DIRECTIONS -- the 8 neighbour offsets, and the rung -> direction map
// ---------------------------------------------------------------------------
//
//      0  ( 0, +1)  down          4  (+1,  0)  right
//      1  (-1, +1)  down-left     5  ( 0, -1)  up
//      2  (+1, +1)  down-right    6  (-1, -1)  up-left
//      3  (-1,  0)  left          7  (+1, -1)  up-right
//
//  Rung k of a material with vertical sign `rises` maps to direction
//      k < 3 : k + 5*rises        (0,1,2 downward / 5,6,7 upward)
//      k >= 3: k                  (laterals are sign-independent)
//  That map is `gr_rung_dir()` and it is the only place the sign is applied.

#define GR_DIR_COUNT 8

// ---------------------------------------------------------------------------
//  INTENT BYTE  (propose/commit only). One byte per cell, same geometry.
// ---------------------------------------------------------------------------
//
//      0                        no proposal
//      1 + dir*3 + kind         a proposal in direction `dir` of kind `kind`
//
//      kind 0  GR_K_FREE   move into a void cell (or one provably vacating)
//      kind 1  GR_K_SWAP   transpose with a strictly less dense occupant
//      kind 2  GR_K_REACT  the move was BLOCKED and a reaction row fired
//
//  Codes therefore run 1..24 and NONE is 0.
//
//  THE THREE KINDS MUST STAY DISTINCT CODES. Chain-through legality is the
//  exact test `intent[d] == free code for direction 0`; if a swap or a reaction
//  shared that code, a conditional vacate would read as an unconditional one
//  and mass would be destroyed.

#define GR_I_NONE  0
#define GR_K_FREE  0
#define GR_K_SWAP  1
#define GR_K_REACT 2
#define GR_I_KINDS 3
#define GR_I_CODE_COUNT (1 + GR_DIR_COUNT * GR_I_KINDS)   // 25

// ---------------------------------------------------------------------------
//  PROPERTY TABLE ROW  (the data is in Kernels/Materials.h)
// ---------------------------------------------------------------------------
//
//  PRINCIPLES §2: materials are rows, never code. Every column below is read by
//  the single stencil evaluator; none of them is branched on by material id.
//  PRINCIPLES §12: every value is annotated `rank`, `ratio` or `fitted:<target>`
//  in the data file. A value that is none of those is deleted, not tuned.

typedef struct {
    /// ORDINAL rank only, never a magnitude. `density[a] > density[b]` is
    /// exactly "a sinks through b". Void is 0.
    GR_U8 density;
    /// Bitmask over GR_RUNG_*. 0 means the material never moves.
    GR_U8 ladder;
    /// 1 = gravity points -y for this material (the gas classes).
    GR_U8 rises;
    /// 1 = a denser mover may enter or swap with this cell. Void and every
    /// mobile material are displaceable; static matter is not.
    GR_U8 displaceable;
    /// 1 for exactly the void material. A move into a void cell is FREE; a move
    /// into any other displaceable cell is a SWAP.
    GR_U8 isVoid;
    /// Probability /255 that a DIAGONAL rung is taken when it is legal.
    /// This is the angle-of-repose knob (PRINCIPLES §6): free-fall along the
    /// straight rung is deterministic, toppling is not.
    GR_U8 toppleP;
    /// Probability /255 that a LATERAL rung is taken when it is legal.
    ///
    /// THIS IS A RATE, NOT A DISTANCE, AND IT IS NOT VISCOSITY. It used to be
    /// documented as "viscosity / dispersion, expressed the only way PRINCIPLES
    /// §6 allows: as a probability, not as a multi-cell hop", and the shipped
    /// engine has been a multi-cell hop since 49e8f44. Worse, the claim was
    /// self-defeating: a probability cannot change the SET of states in which no
    /// transition is legal, so it can never move a settled shape. Dispersion is
    /// the `ladder` field's top three bits and speed is `travel` below; all this
    /// byte does is decide how often a legal lateral is taken, i.e. how fast a
    /// body relaxes onto a shape those two already fixed.
    GR_U8 lateralP;
    /// Tag-class bitmask (GR_TAG_*). Reaction rows may match a tag instead of a
    /// material id, so one row covers a whole class (PRINCIPLES §8).
    GR_U8 tags;
    /// Base colour. Presentation only; modulated per-cell by regA.
    GR_U8 r, g, b;
    /// MAXIMUM CELLS TRAVELLED LATERALLY IN ONE STEP. The speed half of the
    /// liquid; the dispersion class in `ladder` is the shape half.
    ///
    /// They are different questions and they were one number until this column
    /// existed: HOW FLAT does this material settle (arctan(1/dispersion)) versus
    /// HOW FAST does it get there. Without the split, every liquid moved at the
    /// same maximum speed and the only thing separating water from oil on screen
    /// was a settled angle you have to wait seconds to see -- so a viscosity rank
    /// that exists in the data was invisible in the product.
    ///
    /// Powers of two in [2, GR_HOP_JUMP]; `gr_travel` clamps and rounds, so a
    /// bad value here degrades rather than corrupting. It is a RATIO against
    /// water, which is the family reference at the architectural maximum.
    GR_U8 travel;
    /// 1 = THIS MATERIAL'S INTERIOR IS MOBILE. A cell buried inside a body of
    /// its own kind may still cross that body on the way to a void landing
    /// spot; it is not restricted to the two one-cell-thick skins (free
    /// surface, contact layer) that L12 in ProposeCommit.metal admits by
    /// default.
    ///
    /// THIS IS THE COLUMN THAT DECIDES WHETHER A BODY SLUMPS OR DISSOLVES.
    /// With it 0, only the perimeter of a body can act, so a dam break widens
    /// and lowers at perimeter speed and its face stays VERTICAL -- nothing
    /// makes the bottom of the face move faster than the top. With it 1 the
    /// same dam break shows a monotonic wedge and settles into a level pool.
    ///
    /// IT IS A PHYSICS COLUMN, NOT A PERFORMANCE ONE, AND THAT IS WHY IT IS
    /// AUTHORED PER MATERIAL RATHER THAN THRESHOLDED OFF `ladder`'s dispersion
    /// class. Powders must keep the skin restriction for a reason that is not
    /// taste: the BCRE two-phase model of granular media says a granular
    /// medium really does flow only in a thin rolling layer over a static
    /// bulk, so perimeter-speed collapse is CORRECT for sand and WRONG for
    /// water. A threshold over dispersion happens to separate the current ten
    /// materials the right way and would silently capture any future material
    /// that merely has a long reach.
    ///
    /// SOUNDNESS IS UNAFFECTED, which is the reason this may be a one-bit
    /// switch at all: widening the gate changes what a hop may CROSS and
    /// nothing about what it may LAND ON. A hop still lands only on VOID
    /// (L10), `pc_fit`'s `lo` clamp still proves the landing cell was read as
    /// void by the walk, `pc_disperse` still breaks on foreign material (L9),
    /// and `pc_hop_slot` still resolves rungs nearest-first (L8).
    ///
    /// COST is paid only by large homogeneous bodies of a material that sets
    /// it -- see the L12 note in ProposeCommit.metal for the measured numbers.
    GR_U8 interiorMobile;
    /// 1 = THIS MATERIAL EMITS LIGHT. Presentation only -- no kernel in the
    /// simulation path reads it, and the propose/commit hashes cannot move
    /// because of it. A cell whose material sets this bit adds its OWN base
    /// colour, attenuated by 1/d^2, to every cell within two cells of it, so a
    /// flame has a halo and reads as a source rather than as a coloured pixel.
    ///
    /// ONE BIT, NOT A MAGNITUDE, AND THAT IS VALUE DISCIPLINE (PRINCIPLES 12).
    /// A graded emission ("lava glows 0.5 as hard as fire") is a DIMENSIONAL
    /// number, and there is no instrument in this repository that could fit
    /// one -- no photometry, no reference image, nothing to be wrong against.
    /// So the strength is not per material at all: the emitter contributes its
    /// own rgb row, which already differs between fire and lava, and the ONE
    /// gain that converts "is an emitter" into pixels is a presentation
    /// constant next to the +/-12% regA jitter and the 0.7 decay-fade cap in
    /// Render.metal, where the other two presentation constants already live.
    ///
    /// The halo is computed only when a screen pixel covers ONE cell. It is a
    /// one-to-two-CELL effect, so at any zoom coarser than 1:1 it is below the
    /// resolution of the screen; skipping it there also keeps the fragment
    /// path's neighbour gather off the zoomed-out box filter, which would
    /// otherwise multiply by up to 16 taps.
    GR_U8 emissive;
    /// PROBABILITY /255 THAT THIS MATERIAL DEFERS ITS FREE STRAIGHT RUNG FOR
    /// ONE STEP AND ASKS THE DISPERSION SCAN INSTEAD. 0 -- the value on every
    /// row but the two gases -- leaves the ladder exactly as it was, so this
    /// column can never perturb a material that does not ask for it.
    ///
    /// WHAT IT BUYS, and it is a SHAPE, not a rate. A riser whose straight rung
    /// is free takes it unconditionally and deterministically, every step, for
    /// as long as there is void above it. So a column of gas rises as a column
    /// of exactly the width of its source and only starts moving sideways when
    /// it hits something -- which for a chamber means the ceiling. That is why
    /// smoke reads as a slab pressed against the roof rather than as a plume:
    /// nothing between the source and the ceiling ever asks the question that
    /// the sideways machinery answers. Deferring the straight rung sometimes
    /// puts a gas cell into pc_disperse WHILE IT IS STILL RISING, which is the
    /// only place the diagonal rungs, the FLOW bit and the momentum bits are
    /// read at all. The column widens as it climbs, its edge goes ragged, and
    /// a cell that leaned one way keeps leaning that way (RULE 3's momentum
    /// term), so the raggedness is coherent tendrils rather than per-cell
    /// noise.
    ///
    /// IT IS RESTRICTED TO RISERS BY THE KERNEL, NOT BY THE TABLE, and that
    /// restriction is a CONSERVATION GUARD -- see the L3 note in
    /// ProposeCommit.metal's ladder. In one line: a FALLER's free straight rung
    /// is gr_intent(0, GR_K_FREE), which is the one code the commit pass treats
    /// as "this cell provably vacates", and pc_can_fall_chain hands that code
    /// to the cell above by reading MATERIALS, not intents. Let a faller skip
    /// its straight rung and the cell above it still claims the vacancy, wins
    /// it, and the occupant of the skipping cell is overwritten: matter is
    /// DESTROYED. A riser's straight rung is direction 5, which nothing may
    /// depend on (L3 says so in as many words), so a riser may skip freely.
    /// The kernel therefore ANDs this column with `rises`; a future author who
    /// sets it on a liquid gets no effect rather than a silent mass leak.
    ///
    /// Conservation and the seal are otherwise untouched for the reason the
    /// momentum bits already document: this changes what a mover TRIES FIRST,
    /// never what it may LAND ON. Containment is pc_can_enter and the ladder
    /// does not consult it; reordering rungs changes WHICH permutation you get,
    /// not WHETHER it is one.
    GR_U8 wander;
    /// PAD TO A 4-BYTE MULTIPLE. Not cosmetic: `gMaterials` lives in Metal's
    /// `constant` address space and is indexed by a runtime material id, so a
    /// row size that is not a multiple of 4 is a MISCOMPILE HAZARD -- observed
    /// concretely at 13 bytes, where every material read back as static and the
    /// entire world froze at step 0 with no diagnostic from the compiler.
    /// GRReaction carries the same padding for the same reason. If you add a
    /// column, take a byte from here; when you run out, add four more.
    GR_U8 _pad[1];
} GRMaterial;

// ---------------------------------------------------------------------------
//  TEMPERATURE -- A SECOND PLANE, NOT A FIFTH BYTE  (docs/HEAT.md)
// ---------------------------------------------------------------------------
//
//  One GR_U16 per cell in its own ping-pong pair of buffers, bound at indices
//  9 (src) and 10 (dst) on every dispatch. The 32-bit cell is untouched: every
//  existing conservation lemma, hash and texture view is textually unchanged.
//
//  UNITS: 1/GR_T_ONE kelvin, unsigned, so 0 .. 8191.875 K. Integer only, for the
//  same reason the field is: no float may enter a kernel (determinism).
//  16 bits rather than 8 because DIFFUSION needs sub-degree headroom: at 8 bits
//  a neighbour difference below one unit truncates to zero and every gradient
//  stalls. Thresholds and the colour ramp alone would be happy with 8.
//
//  TRANSPORT RULE (commit_step): a cell's temperature is read from the SAME
//  source index its cell is, so heat travels with matter for free. An output
//  cell whose material is VOID gets GR_T_AMBIENT regardless of source: the
//  void is vacuum, holds no heat, and conducts none.
#define GR_T_ONE       8
#define GR_T_K(k)      ((GR_U16)((k) * GR_T_ONE))
/// Plain integer so Swift imports it (Swift drops macros containing casts).
#define GR_T_AMBIENT_K 295
#define GR_T_AMBIENT   GR_T_K(GR_T_AMBIENT_K)

/// Per-material thermal columns, in a table of their own (gThermal in
/// Kernels/Materials.h) rather than appended to GRMaterial: GRMaterial rows
/// are positional initialisers, and a new trailing column would silently
/// zero-fill on every existing row -- i.e. author everything at 0 K.
typedef struct {
    /// Temperature a cell of this material is AUTHORED at (scene generation,
    /// the brush). Never read by a kernel: authoring is host code (PRINCIPLES 7).
    GR_U16 init;
    /// CONDUCTANCE, 0..255, per sub-step. The flux across an edge is
    /// min(k_a, k_b) * (T_b - T_a) / GR_T_FLUX_DEN, so 255 moves ~25% of the
    /// difference per edge per step. STABILITY BOUND: four edges at the maximum
    /// must stay below one whole difference, i.e. 4 * 255 < GR_T_FLUX_DEN --
    /// static_asserted in Kernels/Thermal.h. On the VOID row this is the SURFACE
    /// exchange rate: a void neighbour is an ambient reservoir (pc_emit holds
    /// every void at GR_T_AMBIENT), so an exposed surface cools toward ambient
    /// and nothing else in the engine has to know.
    GR_U8 conduct;
    /// PHASE TRANSITIONS, evaluated in commit on the temperature the output
    /// cell will hold (pc_emit): T > `high` becomes `highTo`, T < `low` becomes
    /// `lowTo`. STRICT compares, so `high` = 0xFFFF and `low` = 0 are "never"
    /// with no sentinel branch. A transition keeps T (heat is conserved through
    /// it) and zeroes regB like every identity change. HYSTERESIS IS THE
    /// AUTHOR'S JOB: the reverse transition's threshold must leave a gap, or a
    /// cell sitting on the boundary flips every step.
    GR_U8 highTo;
    GR_U8 lowTo;
    GR_U16 high;
    GR_U16 low;
    /// PRODUCT FLOOR. A cell AUTHORED BY A REACTION (contact or decay row --
    /// its material differs from its source's at time t) is written at
    /// max(T, born). This is where combustion's heat comes from: fire made from
    /// 295 K oil is 1300 K fire. 0 = the product keeps its reactant's T
    /// (water condensed from steam does not warm up). Never applied to a phase
    /// transition, which must conserve.
    GR_U16 born;
} GRThermal;

#define GR_T_FLUX_SHIFT 10
#define GR_T_FLUX_DEN   (1 << GR_T_FLUX_SHIFT)

/// GRUniforms.thermal bits.
/// SURFACE -- edges to the void exchange heat (the void row's `conduct`).
/// Cleared by GR_SURFACE=0: the POSITIVE CONTROL for diffusion's conservation
/// claim. With it clear, every edge in the world is matter-to-matter or
/// insulating, and the non-void temperature sum must be EXACTLY constant in any
/// scene where no matter becomes void.
#define GR_THERMAL_SURFACE 1

// Tag classes. Keep this list short -- PRINCIPLES §8 budgets design attention
// on the ~10 tags, not the ~20 materials.
#define GR_TAG_FLAMMABLE  1   // ignites on contact with fire or lava
#define GR_TAG_DOUSING    2   // quenches lava and fire
/// MELTABLE -- lava re-melts this material back into lava. It is the PRD's
/// "hardness column", expressed as the ONE BIT the reaction table can read with
/// zero engine work: hard enough to survive lava, or not. A graded hardness
/// would need a magnitude comparison inside the kernel, which is engine work
/// and a branch on a material property the evaluator does not have.
/// WHO MAY CARRY IT IS CONSTRAINED, and both exclusions are load-bearing:
///   * STONE must NOT, ever. The halo ring and every box wall are STONE, and a
///     wall lava can eat is not a wall -- the sealed-vessel non-negotiable and
///     the halo-integrity check both die with it.
///   * SAND must NOT, either. SAND is the only material on no reaction row,
///     which is what makes it the subject of nonneg.sh's STRONG per-material
///     min==max conservation test on every reactive scene. Tagging it deletes
///     that instrument.
#define GR_TAG_MELTABLE   4

// ---------------------------------------------------------------------------
//  REACTION TABLE ROW  (the data is in Kernels/Materials.h)
// ---------------------------------------------------------------------------
//
//  PRINCIPLES §5: a reaction IS a failed move. Rows are keyed on the ORDERED
//  pair (mover, blocker) and evaluated exactly where the propose pass has
//  already rejected the move, on materials already in registers. There is no
//  second grid pass and no adjacency scan.
//
//  `mover` and `blocker` each hold either a material id, or GR_TAG_MATCH(t)
//  meaning "any material carrying tag bit t".
//  `newMover` / `newBlocker` hold a material id, or GR_KEEP for "unchanged".
//  `p` is the probability /255 that the row fires once it matches, before the
//  `clustering` term below is added.
//
//  FIRST MATCH WINS, in table order. Put specific rows above tag rows.

#define GR_KEEP 255
/// Wrap a GR_TAG_* bit for use in a row's mover/blocker column.
#define GR_TAG_MATCH(t) ((GR_U8)(0x80u | (t)))
#define GR_MATCH_IS_TAG 0x80

typedef struct {
    GR_U8 mover;
    GR_U8 blocker;
    GR_U8 p;
    GR_U8 newMover;
    GR_U8 newBlocker;
    /// DECAY ROWS ONLY (blocker == GR_DECAY): the regB budget in steps. Was
    /// `_pad[0]`, which is why the header above and GranularCommon.h both had to
    /// explain that a field named pad was live data. Naming it costs nothing and
    /// the two live columns below stop pretending to be padding.
    GR_U8 lifetime;
    /// CONTACT ROWS ONLY: how much this row's `p` rises per EXTRA neighbour of
    /// the same material as the one it is reacting against.
    ///
    ///     p_effective = min(255, p + clustering * (matching neighbours - 1))
    ///
    /// 0 -- the value on every row but the four ignition rows -- leaves the row
    /// exactly as it was, so this column can never perturb a row that does not
    /// ask for it.
    ///
    /// WHAT IT BUYS, and it is a shape, not a rate. Ignition was an INDEPENDENT
    /// per-cell probability: a fuel cell with one flame beside it and a fuel
    /// cell with four lit at the same speed, so combustion propagated as a
    /// probabilistic bloom of isolated cells rather than as a front. The term
    /// makes fuel that is already surrounded by fire go first, so the burning
    /// region advances as a connected band instead of dissolving into a spray.
    /// See ProposeCommit.metal's contact block for the one expression, and the
    /// FIRE/FLAMMABLE rows in Materials.h for the fit.
    GR_U8 clustering;
    GR_U8 _pad;
} GRReaction;

// ===========================================================================
//  UNIFORMS  -- bound at BUFFER INDEX 3 on every compute kernel, via setBytes.
// ===========================================================================

typedef struct {
    // --- geometry ---------------------------------------------------------
    GR_UINT width;      // PADDED grid width  in cells (= size + 2*halo)
    GR_UINT height;     // PADDED grid height in cells (= size + 2*halo)
    GR_UINT stride;     // CELLS PER ROW (not bytes -- the cell is 4 bytes now).
                        // >= width, rounded up so both the rgba8Uint grid view
                        // and the r8Uint intent view are legally aligned.
                        // ALWAYS index with y*stride + x, NEVER y*width + x.
    GR_UINT halo;       // STONE ring thickness. Interior (simulated) cells are
                        // x,y in [halo, halo+size). Always >= 1 and EVEN.
    GR_UINT size;       // interior edge length -- the number the bench reports

    // --- time -------------------------------------------------------------
    GR_UINT stepLo;     // low 32 bits of the monotonic sub-step counter
    GR_UINT stepHi;     // high 32 bits
    GR_UINT phase;      // stepLo & 3, precomputed for Margolus convenience
    GR_UINT pass;       // 0-based pass index within this step
                        //   propose/commit: 0 = propose, 1 = commit

    // --- world ------------------------------------------------------------
    GR_UINT seed;       // world seed, for any hash the kernel wants
    GR_UINT chainDepth; // propose/commit downward scan depth (default 16). The
                        // halo is guaranteed >= chainDepth.
    GR_UINT dispReach;  // HOW FAR THE WIDEST-DISPERSING MATERIAL MAY SEE along
                        // its own row, in cells. The host sets it from --size,
                        // because it is a question about the WORLD and not about
                        // the material: a surface only flattens as far as it can
                        // see, so a basin wider than the reach settles into a
                        // ramp of one cell per `reach` columns instead of
                        // levelling. It was a compile-time 256 -- the only number
                        // in the kernel sized against a SCENE rather than derived
                        // -- which meant every body wider than 256 cells ramped,
                        // i.e. every large body at the shipped 2048 default.
                        // Only dispersion class 7 reads it; every other class is
                        // an absolute distance in cells and stays one.
    GR_UINT flags;      // see GR_FLAG_* below

    // --- THE MEDIUM (the coarse pressure field; see Kernels/Field.metal) ---
    GR_UINT coarse;     // INTERIOR coarse cells per axis = ceil(size / 4)
    GR_UINT cstride;    // PADDED coarse cells per row = coarse + 2. The ring is
                        // never written and is therefore permanently zero, which
                        // is what makes the 3x3 read footprint in bounds without
                        // a single branch. ALWAYS index with gr_field_index().
    GR_UINT medium;     // GR_MEDIUM_* bits. The field is advanced and displayed
                        // whatever this holds; these bits only decide whether
                        // propose READS it, and whether the coupling is counted.
    GR_UINT thermal;    // GR_THERMAL_* bits (docs/HEAT.md).
} GRUniforms;

#define GR_FLAG_DOUBLE_BUFFER 1   // set when src and dst are DIFFERENT buffers

// ===========================================================================
//  THE MEDIUM -- A COARSE FIXED-POINT PRESSURE / VELOCITY FIELD
// ===========================================================================
//
//  4:1 against the cell grid: one field cell per 4x4 block of world cells, so
//  2048^2 interior is 512^2 field cells. Per field cell: an int16 Q8 pressure
//  and an int16 Q8 velocity pair, double-buffered. 8 bytes x 512^2 x 2 = 4.2 MB.
//
//  FIXED-POINT INTEGERS, NEVER FLOATS, AND THAT IS THE WHOLE DETERMINISM
//  ARGUMENT. Integer addition is associative and integer division truncates
//  toward zero by definition, so no reordering, no threadgroup shape, no halo
//  thickness and no driver-level instruction contraction (an FMA folded out of
//  a multiply-add is the classic one) can change a bit. Q8 means the stored
//  integer is the real value times 256.
//
//  THE BILINEAR SAMPLE IS DONE BY HAND (Field.metal). A hardware sampler's
//  interpolation precision is implementation-defined -- it is documented as at
//  least 8 bits of sub-texel precision, not exactly 8 -- so a sampler is a
//  cross-device determinism hazard even when it is bit-stable on one machine.
//
//  WHAT IT IS FOR, stated so nobody reaches for it to fix the wrong thing:
//  DISTURBANCE, not accuracy, and NOT LEVELLING WATER. TPT liquids generate no
//  hydrostatic pressure at all and do not level via pressure; `interiorMobile`
//  (above) is what levels water. This field buys the one thing no local rule
//  can supply -- a channel that propagates at ~4x the automaton's information
//  speed, so one part of the scene reacts to another part NOW.

#define GR_FIELD_SHIFT 2                        // 4:1
#define GR_FIELD_RATIO (1 << GR_FIELD_SHIFT)    // 4
#define GR_FIELD_CELLS (GR_FIELD_RATIO * GR_FIELD_RATIO)   // 16 world cells

/// Q8 unity. Every scalar below is /256 of the thing it multiplies.
#define GR_FQ 256

typedef struct {
    GR_I16 p;    ///< Q8 pressure.
    GR_I16 vx;   ///< Q8 velocity, +x, in COARSE CELLS PER STEP.
    GR_I16 vy;   ///< Q8 velocity, +y (downward in world terms).
    GR_I16 _pad; ///< 8 bytes so a field cell is one aligned short4.
} GRField;

/// The 16:1 REDUCTION, one entry per field cell, rebuilt every step by a GATHER
/// (one thread reads its own 16 world cells in fixed index order and sums in
/// integers -- no atomics, no cross-lane ops, no scatter).
typedef struct {
    GR_I16 solid;   ///< how many of the 16 world cells are STATIC matter
    GR_I16 source;  ///< how many of the 16 hold a GR_K_REACT intent byte
} GRFieldSrc;

// ---------------------------------------------------------------------------
//  THE BIAS BYTE -- the ONLY thing the simulation kernel reads from the field.
// ---------------------------------------------------------------------------
//  One byte per field cell, written by the field advance, read by propose. The
//  gradient is quantised to A SIGN PER AXIS WITH A DEADBAND before it crosses
//  this line, and that is deliberate: it makes the coupling a REORDERING of
//  rungs the ladder already offers, never a displacement and never a new
//  legality. `pc_can_enter` is not consulted here and cannot be overridden by
//  anything here, so the sealed vessel and the density order are safe by
//  construction, exactly as the momentum bits already are.
#define GR_PUSH_XR  1   // the medium pushes toward +x
#define GR_PUSH_XL  2   // ...toward -x
#define GR_PUSH_YD  4   // ...toward +y (down, in world terms)
#define GR_PUSH_YU  8   // ...toward -y (up)
#define GR_PUSH_YSTRONG 16  // |grad p| along y is over the LIFT threshold, so
                            // the against-gravity rung may be offered

/// u.medium bits.
///   ON     -- propose reads the bias byte. Clearing it is GR_MEDIUM=0, the
///             POSITIVE CONTROL for every claim about the medium coupling out:
///             the field is still advanced, still displayed, still measured,
///             and every MEDIUM count must go to exactly zero.
///   COUNT  -- tally the two coupling events into the debug counters. Set only
///             by --verify, never by --bench: the tally is a device atomic, and
///             an atomic whose contention scales with a scene's activity has no
///             business inside a performance claim.
#define GR_MEDIUM_ON    1
#define GR_MEDIUM_COUNT 2

/// Debug counter slots the medium owns (buffer(4)).
///
/// LIFT AND LIFT_WON ARE TWO DIFFERENT NUMBERS AND THE PAIR IS THE POINT. A
/// rung PROPOSED by propose can still lose the winner scan at its destination,
/// so LIFT alone is an UPPER BOUND on cells thrown and must never be quoted as
/// displacement -- an independent verifier of PRD_PARITY item 6 called that out
/// by name. LIFT_WON is tallied in COMMIT, at the one place a moved byte is
/// written into its new home, so it counts moves that actually happened.
#define GR_DBG_LIFT     0   // against-gravity rungs PROPOSED this step
#define GR_DBG_STEER    1   // dispersion side choices DECIDED by the medium
#define GR_DBG_LIFT_WON 2   // against-gravity moves that WON at commit

#endif // GRANULAR_SHADER_TYPES_H
