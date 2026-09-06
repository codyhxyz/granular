# ELEMENTS — what can be added, ranked by cost

An investigation, not a plan of record. Nothing here has been implemented and nothing in the
repo was changed to produce it. Every claim about the engine below was read out of the source
and is cited by file and line so it can be checked rather than trusted.

Written against commit `59c07e4a`, table version: 11 materials, 15 reaction rows.

---

## 0 — THE CONSTRAINT, VERIFIED. Four of the six premises are right and two are wrong.

The brief asked for independent verification of `ROADMAP.md` §3. Here is what the source says.

### Confirmed

| claim | verdict | evidence |
|---|---|---|
| `GR_MAT_MAX` is 16 | **true** | `GranularShaderTypes.h:77` |
| ids 0..10 used, 5 free | **true** | `GranularShaderTypes.h:61-73`, `Materials.h:1175-1182` |
| `regA` is live and must not be stolen | **true** | three hashes (`pc_hash_roll/_wander/_decay`, `ProposeCommit.metal:630/646/654`) plus the ±12% render jitter (`Render.metal:158`) |
| `regB` is the live decay age | **true** | `pc_age`, `ProposeCommit.metal:684-702` |
| flags 1-3 = `GR_F_MOM` | **true** | `GranularShaderTypes.h:108-111` |
| flags 4-6 = `GR_F_KICK` | **true** | mask is `7 << 4`, `GranularShaderTypes.h:150-151`. Note the *prose* two lines above it says "bits 4..5", which is stale; the mask and the `GR_KICK_MAX` note ("it needs three bits (4..6); bit 7 is still free") are right. |

### Correction 1 — **the material id is not four bits in the cell. It is a full byte.**

This is the one that changes the recommendation, so it is first.

The cell is `uchar4` and **byte 0 is the material, all eight bits of it**
(`GranularShaderTypes.h:30`). The four-bit limit comes from exactly two places:

```
#define GR_MAT_MAX   16                                    GranularShaderTypes.h:77
inline uint gr_mat(uchar4 c) { return c.x & (GR_MAT_MAX - 1); }   GranularCommon.h:246
```

`GR_MAT_MAX` is a *table sizing and corruption-masking* constant, not a packing constant.
Raising it to 32 costs **no cell-format change, no lost bit, and no save-format break** — the
byte already holds the value. What it costs is:

* `gMaterials[GR_MAT_MAX]` grows 256 → 512 bytes of Metal `constant`. Irrelevant.
* the arrays in `Verify.swift:14` and `Measure.swift:642-647` grow. Irrelevant.
* **`gr_blocker_accept()` (`GranularCommon.h:640-646`) is the real wall.** It returns a
  *one bit per material* acceptance mask in a `uint`:

  ```c
  for (uint b = 0u; b < (uint)GR_MAT_MAX; ++b)
      if (gr_probe(moverRows, b) >= 0) acc |= (1u << b);
  ```

  At `GR_MAT_MAX == 32` this fits exactly (`1u << 31`). At 33 it is undefined behaviour and
  the propose pass silently mis-accepts. Its consumer is the eight-way `(accept >> mN) & 1u`
  in the contact block (`ProposeCommit.metal:1466-1473`), which is on the hot path.

**So the real ceiling is 32, not 16, and it is set by a bitmask in a helper function, not by
the cell format.** Going past 32 is the genuine subsystem change (an accept mask split across
two uints, or a different contact-probe structure); going 16 → 32 is one `#define` plus one
measurement. `ROADMAP.md:190-217` costs the wrong thing — "widen the cell to 64 bits" and
"take regB down" are both answers to a question that is not being asked.

### Correction 2 — **flags bit 0 is NOT free.**

`ROADMAP.md:206` says "flags bit 0 — free". It is `GR_F_FLOW` and it is live in three places:
written by `gr_with_flow` on every hop (`ProposeCommit.metal:1736`) and every diagonal
(`:1764-1765`); read as `momR` in RULE 3's side selection (`:1348`); and re-seeded from a
hash bit when a cell comes to rest (`:1923`). It is the side half of the momentum pair —
`GranularCommon.h:292` says so in as many words ("the side is stored once, not twice").

**Only flags bit 7 is free.** One bit. That matters for Tier 3 (electricity, a sub-cell speed
accumulator), not for element count.

### Correction 3 — the tag byte has **seven** usable bits, not eight.

```c
#define GR_TAG_MATCH(t) ((GR_U8)(0x80u | (t)))     GranularShaderTypes.h:439
#define GR_DECAY GR_TAG_MATCH(0)                   GranularCommon.h:112
```

`GR_TAG_MATCH(128)` is `0x80 | 0x80 == 0x80 == GR_DECAY`, and `gr_row_match_t` masks the
column with `0x7F` (`GranularCommon.h:504`) so a 0x80 tag matches nothing anyway. Bits
1 / 2 / 4 are `FLAMMABLE` / `DOUSING` / `MELTABLE`; **8, 16, 32, 64 are free; 128 can never
appear in a match column** — which incidentally makes it the one perfectly safe place to put a
pure *grouping* bit that no reaction row can ever accidentally name (see §4).

### Correction 4 — a decay lifetime cannot exceed 255 steps ≈ 2.1 seconds.

`GRReaction.lifetime` is a `GR_U8` (`GranularShaderTypes.h:452`) and `pc_age` saturates regB
at 255 (`ProposeCommit.metal:692`). SMOKE's 230 is already 90% of the range.

**"Slow ambient processes" are therefore unreachable through the decay channel** — the longest
crisp lifetime is 2.1 s. They *are* reachable through a low-`p` **contact** row: PLANT's growth
at `p = 1` takes ~100 s to consume a reservoir (`Materials.h:1418-1420`) and is the existing
proof. Any proposal below that says "slow" and means it uses a contact row, not a lifetime.

A decay row can buy a *little* more than 2.1 s with a geometric tail: at `lifetime = 255,
p = 1` the mean total life is ~510 steps (4.3 s), the 90th percentile ~840 (7 s) and the 99th
~1430 (12 s). That is not "while you are not looking", but it *is* a visibly uneven, patchy
expiry — which is exactly what melting looks like, and it is the best the channel can do.

### Correction 5 — "decay rows are free" is true of the contact scan only.

`Materials.h:271` says decay rows "are free to the scan (they are filtered out of the mask)".
True of `gr_mover_rows`. **Not** true of `pc_age`, which calls `gr_decay_find`
(`GranularCommon.h:583-589`) — a loop over **all** `GR_REACTION_COUNT` rows, run for every
transported occupant in commit, every step. Every new row of either kind lengthens a per-cell
loop. The measured 12 → 15 row delta (+4.0% on `soup`, `Materials.h:250-256`) already includes
this; it is small, but "free" is the wrong word and the next person adding twenty rows should
know which loop they are lengthening.

### Correction 6 — minor. STONE *is* on reaction rows, as a product.

`Materials.h:189` and `:428` both say STONE "appears on NO row in either column". It is the
`newBlocker` of `{DOUSING, LAVA}` and the `newMover` of `{LAVA, DOUSING}` (`:1317-1320`). The
invariant that actually holds, and the one that matters, is narrower: **STONE is on no
*mover* or *blocker* match column**, which is what keeps `gr_can_be_blocker(STONE)` false and
keeps the wall inviolable. Worth fixing the wording, because the distinction is exactly what
licenses a decay row's *product* to be STONE (proposal T1-2 below).

### What the corrections do to the recommendation

Slots are not the scarce resource. **The scarce resource is the propose pass's contact scan**,
and `ROADMAP.md` §0 already records the standing debt: `soup` at 239.7 steps/s against a
240.0 floor. The cost of a material is not its id, it is:

* `gr_mover_rows(id) != 0` → the cell runs an 8-neighbour gather and probe **every step it
  fails to move** (`ProposeCommit.metal:1440-1541`). A `GR_LADDER_STATIC` material never moves,
  so it pays this **on every cell, every step, forever** — this is what PLANT costs today.
* `gr_can_be_blocker(id)` → the commit pass runs its neighbour scan for that cell.
* every reaction row → one more iteration of `gr_decay_find`'s per-cell loop.

A material with `tags = 0` that appears on no contact row costs **nothing at all** beyond one
table row. That is the cheapest thing in this document (RUBBLE), and it is worth knowing before
reading the rest.

---

## 1 — THE BILL FOR ONE NEW ELEMENT

Six files. Five of them are one line. This is the whole cost; there is no hidden registry.

| file | what |
|---|---|
| `GranularShaderTypes.h` | `#define GR_<NAME> <id>` and bump `GR_MAT_COUNT` |
| `Kernels/Materials.h` | replace one inert row in `gMaterials`; add any reaction rows and bump `GR_REACTION_COUNT` |
| `Grid.swift:283` | one string in `Cell.names` |
| `Measure.swift:983` | one char in `Measure.glyphs` |
| `nonneg.sh:49` | the literal `delta[...]` string for the `default` scene |
| `nonneg.sh:96` | the `ALL` material list inside `strong_fold` |

Everything else is derived: the palette comes off the GPU (`Palette.swift`), the HUD row list
is `(0..<GR_MAT_COUNT)` (`WindowMode.swift:70`), and the picker already cycles generically with
`[` `]` (`Input.swift:256-259`) so it does not care that there are more than ten.

`GR_REACTION_COUNT` has headroom: `static_assert(GR_REACTION_COUNT <= 32)`
(`GranularCommon.h:599`), 15 used, **17 rows free**.

---

## 2 — TIER 1: PURE TABLE ROWS

Everything in this tier is a row in `gMaterials` plus at most a couple of reaction rows. No
kernel change, no new column, no new tag class, no new mechanism.

Ordered **cheapest first**, which is what the brief asked for. The density column below assumes
the full re-rank in §2.7; if only some of these land, re-derive the ranks from the real values
in the same table — the column is read only through `<` and `>` (`gr_density`, `pc_can_enter`)
so a renumber is behaviour-preserving by construction, and `Materials.h:396-400` records that
this was checked, not assumed, the last time it happened.

Column order throughout is the `GRMaterial` order:
`density, ladder, rises, displaceable, isVoid, toppleP, lateralP, tags, r, g, b, travel,
interiorMobile, emissive, wander`.

---

### T1-1 · METHANE — a flammable gas. **1 row. 0 reaction rows.**

```c
//  ---- 13  METHANE -- the gas that fills a room and then is not a gas.
    {   4 /* rank -- 0.657 kg/m^3 at STP; heavier than steam's 0.60, which is
               why steam floats over it, and four orders lighter than plant */,
        GR_LADDER_LIQ(2) /* ratio: 1.00 of SMOKE. A gas does not LEVEL; the
               argument is the SMOKE row's and it is not re-derived here. */, 1, 1, 0,
        255 /* ratio: always -- the gas family value */,
        255 /* ratio: always -- same */,
        GR_TAG_FLAMMABLE,
        150, 176, 120 /* presentation: a pale sick green. Separated from PLANT
               (68,158,66 -- saturated), SMOKE (168,164,170 -- neutral) and
               STEAM (206,224,236 -- much paler). */,
          2 /* travel: ratio 1.00 of SMOKE */,
          0 /* interiorMobile: 0 -- a plume is not a packed body (SMOKE's note) */,
          0 /* emissive: 0 -- unlit gas is fuel, not fire (the OIL argument) */,
         32 /* wander: ratio 1.00 of SMOKE */ },
```

**Reaction rows: none.** It inherits four, for free, from `GR_TAG_FLAMMABLE`:
`{FIRE, FLAMMABLE}`, `{FLAMMABLE, FIRE}`, `{LAVA, FLAMMABLE}`, `{FLAMMABLE, LAVA}` — including
the `clustering = 255` connected-front term on the ignition pair, so a lit volume goes up as a
**band, not a spray** (`Materials.h:1488-1532`). This is PRINCIPLES §8 doing exactly what it
was written for: a fourth tag member costs zero rows.

**What it visibly does.** Painted into a chamber it rises and fills the ceiling downward
(`wander` gives it a ragged front rather than a slab). Touch one flame to it and a connected
ignition front crosses the whole volume in a fraction of a second, leaving smoke, which settles
into an ash floor. Mass is conserved end to end: methane → fire → smoke → ash.

**Composes with:** FIRE and LAVA (four inherited rows), SMOKE and ASH (as products of the
chain it enters), and geometrically with every liquid and solid, because it is the first gas
you can *deliberately accumulate*.

**The honest caveat, which is a feature.** `Materials.h:209-228` — mobility suppresses
reactions. A wisp of methane drifting freely past a flame rarely reaches the contact scan as
the mover, so it lights mostly via `{FIRE, FLAMMABLE}` (fire is ANCHORED and stuck ~82% of
steps, so it *does* find its neighbours) and via its own cells being boxed in. Practically:
**it has to pool before it goes up.** That is legible and correct, and it is the same asymmetry
that makes only still water grow plants.

**Missing instrument:** a `firedamp` scene — sealed chamber, methane above a small ignition
source. Bands: fire peak, burnout step, and `terminal ash == initial methane` (which is the
conservation claim, not a taste claim).

---

### T1-2 · RUBBLE — the quench product. **1 row. 1 decay row. 2 product-column edits.**

This is the element-shaped fix for a **named** gap. `PRD_PARITY.md:633-636`:

> **Cooled lava as floating architecture.** LAVA+DOUSING→STONE and STONE is static, so lava
> quenching mid-air becomes an immovable wall forever. `lavawater` shows a rock raft held above
> the waterline. Item 3's ASH gives this a cheap fix later (a rubble product on the granular
> ladder) but it is not scoped here.

```c
//  ---- 12  RUBBLE -- what lava becomes when water hits it, before it sets.
    {  12 /* rank -- ~2400 kg/m^3, water-quenched basaltic glass
               (hyaloclastite, 2400-2600). Between ASH (2300) and SAND (2650).
               TWO CONSEQUENCES ARE LOAD-BEARING: rubble is LESS dense than
               LAVA (2800), so a quench crust floats on the blob it came from
               and keeps AC7's pillow-lava mechanism; and it is MORE dense than
               WATER, so it sinks rather than rafting. */,
        GR_LADDER_GRANULAR /* disp 2 -- ratio 1.00 of SAND/ASH. See below for
               why class 1 (45 deg, angular crushed rock) is the defensible
               alternative and why it is not taken without an instrument. */,
        0, 1, 0,
         32 /* ratio: 1.00 of SAND, the powder family reference */,
         32 /* ratio: 1.00 of SAND, same */,
          0 /* tags: NONE, AND THAT IS DELIBERATE -- see the runaway below */,
         66,  64,  62 /* presentation: fresh basaltic glass, the DARK end of a
               three-step grey ramp -- RUBBLE 66 < STONE 96 < ASH 134 -- so the
               three rock-family materials read as fresh / weathered / burnt. */,
          2 /* travel: 1/32, the powder value */,
          0 /* interiorMobile: 0. A powder; the BCRE argument on SAND applies. */,
          0 /* emissive: 0 -- it is quenched, that is the whole point */,
          0 /* wander: 0 -- a faller */ },
```

**Reaction rows: one decay row, plus two edits to existing rows' PRODUCT columns.**

```c
// the two quench rows, unchanged except for the product:
{ GR_TAG_MATCH(GR_TAG_DOUSING), GR_LAVA, 64, GR_STEAM,  GR_RUBBLE, 0, 0, 0 },
{ GR_LAVA, GR_TAG_MATCH(GR_TAG_DOUSING), 64, GR_RUBBLE, GR_STEAM,  0, 0, 0 },

// and the new decay row: rubble SETS.
{ GR_RUBBLE, GR_DECAY, 255 /* ratio: crisp */, GR_STONE, GR_KEEP,
  255 /* the architectural maximum, 2.1 s. Fit target: a mid-air quench must
         LAND before it sets. Free fall is one cell per step, so 255 steps is
         255 cells -- taller than any 256 scene, and the right order for 2048. */,
  0, 0 },
```

**This is legal and it costs the contact scan nothing.** `tags = 0` means
`gr_mover_rows(RUBBLE) == 0`, so a rubble cell does no per-neighbour work at all — it is the
cheapest possible new material. STONE as a *decay product* is fine: decay rows are skipped by
`gr_mover_rows` / `gr_can_be_blocker` (`GranularCommon.h:611/666`), so this does not put STONE
on a match column and does not touch the halo argument.

**What it visibly does.** Three things, and all three are new:

1. **Floating architecture is gone.** Lava quenched in mid-air now falls, piles at the repose
   angle, *and then sets into stone*. The `lavawater` rock raft becomes a talus slope.
2. **Lava becomes a building tool.** Pour lava into water and you get a stone pile where it
   landed, shaped like a real spoil heap instead of a rectangle. That is a genuinely new play
   affordance from a data edit.
3. **The budget is visible for free.** `Render.metal` fades a cell toward its decay product's
   colour as regB climbs (`Render.metal:96-120`), so rubble visibly *greys toward stone* as it
   sets. No extra work, and it satisfies PRINCIPLES §1's obligation in the same edit.

**Composes with:** LAVA and WATER (it replaces their shared product), STONE (its own product),
SAND and ASH (density order in a pile), and every powder scene.

**The cost, stated rather than hidden.** This changes the product of a **fitted** row.
`Materials.h:1277-1313` records the shipped `lavawater` numbers (1511/934/835 lava, steam peak
182, stopped at step 1165) and `scenes-regress.sh` **asserts** them. A granular crust does not
behave identically to a rigid shell: expect terminal lava to move and the `lavawater` bands to
need re-centring in the same commit. That is a Tier-1 data edit with a Tier-2 sized
re-measurement bill, and it should be costed as such. The band to *add* is the one the gap
never had: **"no rubble or stone cell is unsupported at step N"** — an assertion on the
floating-architecture claim itself.

**The runaway you must not build.** It is tempting to also give RUBBLE `GR_TAG_MELTABLE` and
close the rock cycle (`Materials.h:1599-1603` calls the open half out by name). **Do not.**
`{LAVA, MELTABLE}` rewrites the blocker to LAVA, so:

```
lava + water  -> rubble + steam        (p = 64, fast)
lava + rubble -> lava   + lava         (p = 4,  autocatalytic)
net:  lava + water -> lava + steam -> lava + water
```

Water becomes a **catalyst** and lava becomes immortal. AC7's "stopped dead, 50.5% of the lava
surviving" becomes "never stops, 100% surviving", and the quench crust can never be stable
because the crust is by construction always adjacent to lava. This is not a tuning problem; it
is structural. See §5 for why the rock cycle cannot be closed at all with the current algebra.

**The dispersion class question.** Real angle of repose for angular crushed rock (~40-45°) is
genuinely above rounded sand (~34°), and the engine expresses that as a *rank* — the dispersion
class, `arctan(1/D)` — not a probability (`ProposeCommit.metal:294-308`). Class 1 gives 45°,
which would make rubble the only 45° material and would look correct. It is **not** proposed
here because `--scene pile` loads SAND and there is no instrument that can tell an ash pile
from a sand pile from a rubble pile — the same gap ASH's row already records
(`Materials.h:1144-1153`). Per PRINCIPLES §12, pin to the family reference until the
instrument exists. **The instrument is `pile` with a material argument**, which `Materials.h`
has now asked for twice.

---

### T1-3 · BRICK — the wall lava *can* eat. **1 row. 0 reaction rows.**

`GAPS.md:430` (D6): *"No hardness column, so nothing can 'open a path'."* Rejection test 3's
third limb is unsatisfied by every material in the game, and the reason is structural rather
than lazy: STONE may never be on a match column, because a reaction rewrites the blocker cell
from the *blocker's own thread* and halo cells are never dispatched — so a lava-eats-stone row
would eat interior walls while leaving the halo alone (`Materials.h:195-199`).

The fix is not a hardness column. It is **a second wall material that is not the halo.**

```c
//  ---- 10  BRICK -- structure you can build and lava can breach.
//  THE HALO STAYS STONE. That is the entire point: the sealed-vessel
//  non-negotiable rests on "no row names STONE", and this row does not.
    {  10 /* rank -- fired clay ~1900. UNREAD (displaceable = 0 makes
               pc_can_enter reject before it compares densities), recorded for
               honesty exactly as PLANT's and FIRE's are. */,
        GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */,
        GR_TAG_MELTABLE,
        150,  92,  70 /* presentation: fired-clay red. Separated from LAVA
               (226,88,26 -- brighter, and EMISSIVE so it carries a halo),
               from OIL (74,54,30 -- much darker) and from SAND. */,
          2 /* travel: unread -- static ladder */,
          0 /* interiorMobile: unread */,
          0 /* emissive: 0 */,
          0 /* wander: 0 -- unread */ },
```

**Reaction rows: none.** It inherits `{LAVA, MELTABLE}` and `{MELTABLE, LAVA}` at `p = 4`, the
fitted melt-front rate (`Materials.h:1621-1645`).

**What it visibly does.** You build a wall out of it. Lava reaches it and eats through as a
**front** — the fitted `p = 4` was chosen against exactly this shape ("13% of the bed at 1 s, a
front you can watch cross the box, 53% at 5 s") — and, because `{LAVA, MELTABLE}` rewrites the
blocker to LAVA, the breach *produces more lava*. A wall does not merely fail; it becomes the
thing that failed it. That is the first "open a path" in the game and it is one table row.

**Composes with:** LAVA (both directions), ASH (its tag-class sibling — the class stops being a
class of one), and every containment scene, because it is a wall you can lose.

**Cost.** `GR_LADDER_STATIC` + non-zero `gr_mover_rows` means every brick cell reaches the
contact scan **every step** (`Materials.h:222-225`). This is exactly PLANT's cost profile, and
`garden` — a 6214-cell plant bed — runs at 618 steps/s (`ProposeCommit.metal:391`). A large
brick structure is affordable; a brick *world* is not. Say so in the row.

**Missing instrument:** a `breach` scene — a lava blob over a brick wall over a void chamber.
Bands: the step of first breach, and `terminal lava > initial lava` (the autocatalysis claim).

---

### T1-4 · COAL — a flammable *powder*. **1 row. 0 reaction rows.**

```c
//  ---- 9  COAL -- the fuel that stays where you put it.
    {   9 /* rank -- anthracite PARTICLE ~1500 kg/m^3, not bulk; the ASH row's
               "one cell is one particle" argument applies verbatim. Denser
               than water (it sinks), lighter than its own ash (2300), so a
               burning pile's residue settles UNDER the unburnt fuel. */,
        GR_LADDER_GRANULAR /* ratio: 1.00 of SAND -- no instrument distinguishes
               powders today; see the ASH row */, 0, 1, 0,
         32 /* ratio: 1.00 of SAND */,
         32 /* ratio: 1.00 of SAND */,
        GR_TAG_FLAMMABLE,
         28,  26,  24 /* presentation: near-black, warm. The darkest thing in
               the table; RUBBLE (66,64,62) is the nearest neighbour and is
               2.4x brighter and cooler. */,
          2 /* travel: 1/32, the powder value */,
          0 /* interiorMobile: 0 -- BCRE, same as SAND and ASH */,
          0 /* emissive: 0 -- unlit fuel */,
          0 /* wander: 0 -- a faller */ },
```

**Reaction rows: none.** Four inherited from `GR_TAG_FLAMMABLE`.

**What it visibly does.** It is the only fuel you can *pour*. Oil spreads and thins; plant is
static but grows into your water and eats the reservoir; coal piles at 26°, stays put, and
burns down **in place** into an ash pile occupying the same footprint. Draw a line of it and it
is a fuse. Pile it and it is a bonfire that leaves a mound.

**Composes with:** FIRE and LAVA (four inherited rows), ASH (its own end state, and the density
order between them is the visible detail), SAND (sinks through it).

**Honest §4 score: this is the weakest of the five.** It changes the behaviour of no existing
material that OIL does not already change. Its argument is a different one: **it completes the
FLAMMABLE class across all three ladder shapes** — liquid (OIL), static (PLANT), powder (COAL)
— and a tag class whose members span the ladder is strictly more expressive than one that does
not. That is a real design claim, but it is weaker than the other four and it should be the
first thing cut if the perf budget bites.

---

### T1-5 · ICE — a wall that melts. **1 row. 1 decay row. (Optionally 1 more.)**

`GAPS.md:427` (D6): *"`GR_TAG_DOUSING` has exactly one member, so four rows are raw WATER pairs
in a tag costume."* This is the element that makes that untrue — **four existing rows start
doing new work for zero authoring.**

```c
//  ---- 7  ICE -- water you can build with, for a while.
    {   7 /* rank -- 917 kg/m^3, between OIL (900) and WATER (1000). UNREAD
               (displaceable = 0), recorded for honesty. */,
        GR_LADDER_STATIC, 0, 0, 0,
          0 /* ratio: never */,   0 /* ratio: never */,
        GR_TAG_DOUSING,
        150, 200, 232 /* presentation: pale blue-white. Deliberately between
               WATER (48,108,208) and STEAM (206,224,236) and not confusable
               with either -- it is the thing water becomes and the thing that
               makes steam, so it must not read as either. */,
          2 /* travel: unread -- static ladder */,
          0 /* interiorMobile: unread */,
          0 /* emissive: 0 */,
          0 /* wander: 0 -- unread */ },
```

**Reaction rows: one decay row.**

```c
{ GR_ICE, GR_DECAY,
  1 /* fitted:<new AC> -- THE MINIMUM NON-ZERO VALUE, and it is chosen for the
       TAIL, not for the mean. A decay row's life is `lifetime` steps plus a
       geometric tail of mean 255/p, so p = 1 on a 255 lifetime gives a mean of
       ~510 steps (4.3 s), a 90th percentile of ~840 (7.0 s) and a 99th of
       ~1430 (12 s). The point is the SPREAD: an ice wall does not vanish, it
       thins unevenly and the last of it lingers, which is what melting looks
       like. p = 255 would make the whole wall disappear on one step. */,
  GR_WATER, GR_KEEP,
  255 /* the architectural maximum lifetime; see correction 4 above */, 0, 0 },
```

**The four rows it inherits, checked one at a time against the shipped table order:**

| existing row | with ICE | correct? |
|---|---|---|
| `{DOUSING, LAVA} → STEAM, RUBBLE` | ice beside lava flashes to steam, lava sets | yes |
| `{LAVA, DOUSING} → RUBBLE, STEAM` | other direction | yes |
| `{FIRE, DOUSING} → STEAM, KEEP` | a flame beside ice is out, ice unchanged | yes |
| `{DOUSING, FIRE} → KEEP, STEAM` | ice-as-mover snuffs the flame | yes |
| `{WATER, FIRE} → STEAM, STEAM` | **specific row, sits above** — ice does not take it | correct by design |
| `{WATER, PLANT} → PLANT, KEEP` | specific to WATER — ice does not grow plants | correct |

Every one lands right side up with **no new authoring**. This is the cleanest demonstration of
PRINCIPLES §8 available in the current table, and it is worth shipping partly for that.

**What it visibly does.** It is a **wall** — `GR_LADDER_STATIC`, `displaceable = 0`, so water
does not wash through it and the containment tests treat it as solid. Then it melts, and the
water you dammed goes where it was going. **Blocks you, then opens a path** — the only material
in the game that does both, and the only one that answers rejection test 3 on two limbs. It
also gives the fire/lava vocabulary a solid extinguisher: you can *build* a firebreak.

The regB obligation is paid for free again: the cell fades from ice-blue toward water-blue as
it ages (`Render.metal:96-120`).

**Composes with:** WATER (product), FIRE, LAVA, STEAM (four inherited rows), and every liquid
in the game geometrically, because it is the first *temporary* wall.

**Optional fifth edge, one row, and it is a good one:**

```c
// Steam condenses on cold. Put it above nothing in particular -- STEAM is on no
// contact row today, so there is nothing to shadow.
{ GR_STEAM, GR_ICE, p, GR_WATER, GR_KEEP, 0, 0 },
```

Steam hitting an ice wall runs back down it as water. That is a visible, legible, physically
obvious edge and it gives STEAM its first contact row. Cost: `gr_mover_rows(STEAM)` becomes
non-zero, so steam cells run the contact probe when stuck — steam populations are small
(`lavawater` peaks at 182 cells) so this is cheap, but it stops being cheap if a steam-heavy
scene ever exists.

**Cost.** Same profile as BRICK and PLANT: static + non-zero mover mask = the 8-neighbour
probe on every cell, every step.

**Missing instrument:** an `icewall` scene — a stone box with an ice partition and water on one
side. Bands: the step at which the first water crosses the partition line, the ice count
trajectory, and `terminal water == initial water + initial ice`.

---

### T1-6 · The rest of Tier 1, in one paragraph each

**SNOW** — a DOUSING *powder* with a decay row to WATER. Everything ICE is, except it falls and
piles instead of walling. Completes the DOUSING class across the ladder the way COAL completes
FLAMMABLE. Weaker than ICE because the `{DOUSING, FIRE}` row is contact-based, not
smothering — so snow behaves identically to water against a fire, and its only new property is
that it piles. **Take ICE over SNOW; they are competing for the same design idea and ICE has
the stronger game object.**

**TAR / PITCH** — a FLAMMABLE liquid at `GR_LADDER_LIQ(3)` (dispersion 4 → `arctan(1/4)` =
14.0°) and `travel = 2`. Zero reaction rows. The only thing it adds is a *shape*: a liquid that
visibly holds a slope, which no current liquid does (water 0.22°, oil 3.6°, lava 26.6° but lava
is a hazard rather than a fluid you build with). Genuinely fills a gap in the shape vocabulary
and exercises dispersion class 3, which is unused. Rejected from the top five on two grounds:
§4 gives it zero new edges, and its colour cannot be made distinct from OIL (74,54,30) and COAL
(28,26,24) without one of the three becoming implausible.

**WOOD** — a static FLAMMABLE. Differs from PLANT only in *not* having the growth row, which
means it is a burnable structure that does not eat your reservoir. Real, small, and very close
to being a colour. Reject under §4 unless PLANT's growth turns out to be a nuisance in play.

**MUD** — `{WATER, ASH, p, MUD, MUD}` makes wet ash into a viscous liquid. Attractive because
it gives ASH its first non-lava edge and it is genuinely slow at low `p`. **Rejected**: MUD has
no way back, so it is a terminal sink for both water and ash, and killing terminal sinks is the
entire point of PRD_PARITY item 3 (`Materials.h:1130-1137`). Two materials go in, nothing comes
out, and the world runs down again — differently, but down.

---

### T1-7 · Three table edits that cost **zero slots**

These are not new elements. They are the answer to "which existing gaps close cheaply", and two
of them are better value than half the elements above.

**(a) `{WATER, ASH, p = 1, PLANT, GR_KEEP}` — this closes the carbon cycle.**

The reaction graph's cycles today are: `water → steam → water` (closed) and
`flammable → fire → smoke → ash → lava → stone` (open at both ends). One row closes the organic
half:

```
plant --(fire)--> smoke --(decay)--> ash --(+water, slowly)--> plant
```

Ash is potash. Wet ash grows things. `p = 1` is the same rate PLANT's own growth row uses and
is the only genuinely slow process the engine can express (`Materials.h:1413-1430`: visible
growth in 4 s, an order of magnitude in 20 s, ~100 s to consume a reservoir). **On `garden`
this means a burnt bed regrows out of its own ash while you watch** — which is simultaneously
a closed cycle, a slow ambient process, and the single most legible causal chain the world
could contain. It costs one row, no slot, and one re-fit of the `garden` bands.

Legality checked: the pair is (WATER, ASH); ASH is not in the protected `{EMPTY, STONE, SAND,
WATER}` set, and none of the six reaction-free instrument scenes (`default`, `pile`, `tank`,
`tankoil`, `vessel`, `layers`) contains ash, so they stay reaction-free. No existing row is
shadowed — `{WATER, PLANT}` and `{WATER, FIRE}` have different blockers.

**(b) `{SMOKE, GR_TAG_MATCH(GR_TAG_DOUSING), p, GR_ASH, GR_KEEP}` — rain washes the air.**

SMOKE is currently on no contact row and `GAPS.md:436` notes it "fails all three limbs of
rejection test 3 and was swept three times anyway". This gives it one edge and gives DOUSING a
fifth job: water (or ice) falling through a smoke cloud precipitates it out as ash instead of
waiting for the 230-step decay. Visible, physical, one row. **Cost is the real objection**:
`gr_mover_rows(SMOKE)` becomes non-zero and `oilfire` carries 32k smoke cells, so this puts the
8-neighbour probe on the largest population in the repository. Measure before committing.

**(c) `{GR_STEAM, GR_ICE, p, GR_WATER, GR_KEEP}` — condensation.** Described under T1-5; needs
ICE, so it is not strictly zero-slot, but it is zero *extra* slot.

---

## 3 — TIER 2: needs a column, a tag class, or a small kernel predicate

| # | thing | what has to be added | what it risks |
|---|---|---|---|
| 2.1 | **`GR_TAG_HOT` = 8**, carried by LAVA and FIRE | one tag bit; the `tags` column on two existing rows | Nothing structural. It halves the row count for every future "melts near heat / catches near heat / cures near heat" material — today those need two rows (one for FIRE, one for LAVA), and with `HOT` they need one. **This is the cheapest thing in Tier 2 and it should probably land before any of Tier 1**, because it changes what Tier-1 rows are cheap. Watch the ordering rule: a `{X, HOT}` row must sit *above* the DOUSING/FLAMMABLE tag rows it would otherwise shadow, and shadowing `{FIRE, DOUSING}`'s structural 255 is exactly the mistake `Materials.h:1346-1354` documents. |
| 2.2 | **ACID**, plus `GR_TAG_CORRODIBLE` = 16 | one tag bit, one material row, two contact rows | The obvious form is `{CORRODIBLE, ACID, p, SMOKE, WATER}` — the acid is *spent* becoming water, so a drop does not eat the world and mass conserves. **The limitation is fundamental and must be stated: acid can never eat STONE**, for the halo reason in §0/correction 6, so without BRICK (T1-3) it can only dissolve plant, oil, ash and coal. Acid + brick together are what actually deliver "open a path"; acid alone is half a feature. |
| 2.3 | **A `hardness` / permeability rank instead of the MELTABLE bit** | one `GR_U8` column on `GRMaterial` plus one comparison in the contact block | `GranularShaderTypes.h:405-409` already argues against it ("a graded hardness would need a magnitude comparison inside the kernel"). The counter-argument is that the comparison is two instructions in a block that already does eight table reads, and one column replaces N tag bits. Real risk: it introduces the first *magnitude* read of a material property in the evaluator, which is a precedent the file has deliberately refused so far. |
| 2.4 | **A second decay row per material** | `gr_decay_find` returns the FIRST match (`GranularCommon.h:583`); a material can therefore have exactly one budget | This is what blocks "ice melts fast near heat and slow otherwise". The fix is either a per-material decay-row *list* (a loop, not a first-match) or moving the fast case to a contact row — the latter is free and is what T1-5 should do. |
| 2.5 | **An `ageP` column — a probabilistic age tick** | one `GR_U8` on `GRMaterial`; one hash and one compare in `pc_age` | **This is the real fix for "nothing is slow or ambient".** With `ageP = 8`, regB advances on ~3% of steps, so a 255-step lifetime becomes ~8100 steps ≈ 68 seconds, and 255 stays bit-identical to today. It is one column, it degrades safely (0 or 255 = current behaviour), and it unlocks a whole class of elements the table cannot currently hold. Risk: `pc_age` runs on every transported occupant, so it adds one hash to the busiest write path in commit. Measure on `soup`. |
| 2.6 | **GLASS / OBSIDIAN** (sand + lava) | no new mechanism — but it requires SAND on a reaction row | `Materials.h:200-205` forbids it because SAND is the only witness for `nonneg.sh`'s STRONG per-material `min == max` test on the five reactive scenes. **This is not an absolute prohibition**: `nonneg.sh:67` explicitly sanctions changing the witness list ("if a future row makes empty again, this line has to lose it and the test gets weaker, which is the sanction"). So the cost of GLASS is precisely: the strong conservation test loses a witness on `mixed`, `soup`, `lavawater`, `lavaash` and `oilfire`, and EMPTY becomes the only one. Costable, and probably not worth it. |
| 2.7 | **Per-material lateral `jump`** | a column beside `GR_HOP_JUMP` | Not an element, but the OIL row asks for it by name (`Materials.h:698-702`) and it is what would make a *sixth* liquid distinguishable from the five that exist. Relevant here only because it bounds how many liquids are worth adding: without it, TAR and OIL are one shape apart and that is all. |

---

## 4 — TIER 3: needs a new mechanism, a field, per-cell state, or a format change

| thing | what it costs | what it depends on |
|---|---|---|
| **Anything with a temperature** — ice that refreezes, a bar glowing from the dipped end, a gradient | `PRD_PARITY.md:600-609` costs it at ~+0.3 ms plus **a second full-resolution 8-bit plane, and there is no free byte** (regB is the decay age, regA must not be stolen, flags has one bit). Plus a thermal verify scene and a display mode. | A cell-format change, i.e. 64-bit cells or a parallel plane. Note the specific hazard it names: a symmetric transition at a boundary creates in one cell and destroys in another, and `total_delta` **cannot see it** — which is why the STRONG per-material test is a prerequisite. |
| **Explosives, splash, ejecta, spray** | The ballistic particle layer, `GAPS.md:387` (D2) and PRINCIPLES §11. A fixed-capacity buffer beside the CA, swept collision against the occupancy grid, matched eject/reinsert for conservation, stable index-ordered compaction for determinism. | Nothing blocks it; no requirement stands in front of it. `PRD_PARITY.md:610-613` calls splash "the most-recognised *this feels like liquid* cue in the genre and there is none". |
| **Electricity, wire, logic** | A state that propagates faster than one cell per step, is not a material, and is per-cell. flags bit 7 is the only free bit and one bit is not enough for a direction. | Either the medium's machinery re-used as a second scalar field (`ROADMAP.md:234-241` makes exactly this argument for light) or a format change. |
| **A reaction product computed from a third cell** (`ctype`, "returns to what it was") | `GAPS.md:429` (D6) — no pointer slot exists. The natural home is regA, which is spoken for. | A format change, or stealing regA and accepting crystallised pile flanks. |
| **Closing the rock cycle** (`stone → lava`) | See §5. Not a slot problem and not a mechanism problem in the usual sense — it is an expressiveness gap in the reaction algebra. | A predicate the table cannot state. |
| **More than 32 materials** | Restructuring `gr_blocker_accept`'s single-`uint` acceptance mask, on the hot path of the propose pass. | Nothing else. Note again: 16 → 32 is **not** in this tier. |

---

## 5 — THE ROCK CYCLE CANNOT BE CLOSED, AND THAT IS A STRUCTURAL RESULT

`Materials.h:1599-1603` states the open half plainly:

```
flammable -> fire -> smoke -> ASH -> lava -> stone
                                              ^ open
```

Three routes exist and all three fail for the same reason. Recording it here so the next agent
does not rediscover it.

1. **Put STONE on a match column.** Refused: a reaction rewrites the blocker from the blocker's
   own thread, halo cells are never dispatched, so the row would eat interior walls and leave
   the halo — and a wall lava can eat is not a wall (`Materials.h:195-199`).
2. **Make the quench product meltable** (RUBBLE or a static BASALT). Refused: `{LAVA, MELTABLE}`
   rewrites the blocker to LAVA, so the crust is always adjacent to the thing that re-melts it
   and can never be stable. Water becomes a catalyst, lava becomes immortal, AC7's "stopped
   dead" becomes "never stops". Worked through in T1-2.
3. **Race the two probabilities** — make rubble meltable *and* give it a fast decay to stone, so
   most rubble sets before it re-melts. This one is not obviously wrong. At melt `p = 1`
   (mean 256 steps to re-melt) against a decay lifetime of 128 (mean 128 steps to set), the
   crust wins most of the time and you get a slow, partial, *watchable* rock cycle. It is a
   legitimate fit with a real instrument (`lavawater` terminal lava, water return to 18200, and
   a new stone@N band). **It is also fragile**, because the two rates are competing on a front
   whose geometry changes as it forms, and it is the kind of thing that reads fine at one scene
   size and runs away at another.

**What the table is actually missing** is a predicate it cannot state: *"melt only if you are
not adjacent to your own kind"*, or a temperature that falls off with distance. Both are
Tier 3. Until then, the honest position is: the organic cycle can close (T1-7a, one row, zero
slots) and the rock cycle cannot, and the reason is the halo, not the slot count.

---

## 6 — THE ANSWERS

### Q1. How many genuinely good elements fit in five slots? **Four, and leave one.**

Ranked, and the fifth is a deliberate abstention.

| # | element | rows | inherited edges | what it changes about an *existing* material |
|---|---|---|---|---|
| 1 | **ICE** | 1 + 1 decay (+1 optional) | 4 (DOUSING) | Makes `GR_TAG_DOUSING` a real class for the first time — four rows in a tag costume start doing new work. Gives WATER a solid phase, gives FIRE and LAVA a solid extinguisher, gives the world its first temporary wall. Blocks you *and* opens a path. |
| 2 | **RUBBLE** | 1 + 1 decay + 2 product edits | 0 | Fixes a **named** gap (`PRD_PARITY.md:633`). Changes what LAVA + WATER *makes*, turns lava into a building tool, and costs the contact scan literally nothing (`tags = 0` ⇒ mask 0). |
| 3 | **METHANE** | 1 + 0 | 4 (FLAMMABLE) | The first material you can *accumulate* into a hazard. Extends FIRE's and LAVA's reach into the air itself. Zero reaction rows for four edges is the best ratio in the document. |
| 4 | **BRICK** | 1 + 0 | 2 (MELTABLE) | The first "open a path" in the game, and the only way to get one without breaking the halo rule. Rescues `GR_TAG_MELTABLE` from being a class of one. |
| — | *(slot 15 left empty)* | — | — | See Q4. Filling it deletes the `stray` instrument. |
| 5* | **COAL** | 1 + 0 | 4 (FLAMMABLE) | *If* the 32-material change lands. Completes FLAMMABLE across all three ladder shapes. Weakest on §4 — it changes no existing material's behaviour — and the first thing to cut. |

**The cut, defended.** SNOW loses to ICE because they are the same idea and ICE is the better
object. TAR loses because §4 scores it zero and its colour cannot be separated from OIL and
COAL. WOOD loses because it is PLANT minus a row. MUD loses because it is a terminal sink and
killing terminal sinks was the whole of PRD_PARITY item 3. ACID loses to Tier 2 because it
needs a tag bit — and it is the strongest Tier-2 candidate precisely because BRICK, in Tier 1,
is what makes it worth having.

**Composition over count, per the brief.** Three of the four take an existing tag class from
one or two members up to two or three, which means each of them makes **existing rows do new
work at zero authoring cost**. That is PRINCIPLES §8's thesis actually paying out, and it is
the reason to prefer these over, say, five more powders.

**The single highest-value change in this whole document is not an element.** It is
`{WATER, ASH, 1, PLANT, KEEP}` — one row, zero slots, closes the organic cycle, and delivers
the only genuinely slow ambient process the engine can express.

### Q2. Which existing gaps do new elements close?

| gap, as named | source | closed by | how completely |
|---|---|---|---|
| Cooled lava as floating architecture | `PRD_PARITY.md:633-636` | **RUBBLE** (T1-2) | Fully, and by the exact fix the gap itself proposes ("a rubble product on the granular ladder"). |
| `GR_TAG_DOUSING` has one member; four rows are WATER pairs in a tag costume | `GAPS.md:427` | **ICE** (T1-5) | Fully. Also fixes `GR_TAG_MELTABLE`'s class of one, via BRICK. |
| Nothing can "open a path"; no hardness | `GAPS.md:430` | **BRICK** (T1-3), and ACID in Tier 2 | Fully for player-built structure. Never for the halo, and that is by design. |
| SMOKE fails all three limbs of rejection test 3 | `GAPS.md:436` | **T1-7b**, one row, zero slots | Fully, at a real perf cost on `oilfire`. |
| The reaction graph has few cycles / the world runs down | `Materials.h:1130-1142`, `PRD_PARITY.md:637` | **T1-7a**, one row, zero slots | The **organic** cycle closes completely. The **rock** cycle cannot close — §5. |
| Slow ambient processes; nothing changes while you are not looking | `PRD_PARITY.md:637-639` | **T1-7a** (contact `p = 1`, ~100 s) partially; **Tier 2.5** (`ageP`) properly | Partially. Correction 4: this is *not* reachable through decay lifetimes at all, and anyone who plans it as one will discover the 255 ceiling after they have written the row. |
| SAND and STONE have zero reaction edges | `GAPS.md:425` | **Nothing here, deliberately** | Both are structurally load-bearing as non-reactants (the strong conservation witness, and the wall). Tier 2.6 costs the SAND half honestly. |
| Blobs and droplets; buoyancy is correct and illegible | `PRD_PARITY.md:624-627` | **Nothing here** | Not element-shaped. It is a probability column plus the momentum bits. |
| Splash, ejecta, per-particle velocity, true communicating vessels, per-cell heat | `PRD_PARITY.md:600-623` | **Nothing here** | All Tier 3. No element closes any of them and none should claim to. |

### Q3. Grouping — and **you are right, it needs no format change.**

Two ways, and the cheaper one is not the tags column.

**The natural grouping of 11 + 4 is six classes, and every one of them is already derivable
from columns the table has:**

| group | predicate over existing columns | members (11 today + the four proposed) |
|---|---|---|
| VOID | `isVoid` | empty |
| STRUCTURE | `ladder == 0 && !displaceable` | stone, plant, **ice**, **brick** |
| POWDER | `!rises && disp <= 2 && !emissive && ladder != 0` | sand, ash, **rubble**, *(coal)* |
| LIQUID | `!rises && disp >= 3` | water, oil |
| GAS | `rises` | smoke, steam, **methane** |
| ENERGY | `emissive` | fire, lava |

The only awkward case is LAVA, which is dispersion class 2 and would fall out as a powder — so
`emissive` has to be tested **first**. With that one precedence rule the derivation is exact for
all fifteen rows and requires no new state whatsoever.

**Cost of the derived form: three extra bytes in `palette_dump`.** `Render.metal:428-459`
already exports two blocks of `GR_MAT_MAX` — rgb+density, and (lifetime, product, emissive,
has-decay). Adding `ladder` and `rises` to the second block's spare component is a one-line
change to a *presentation* kernel, on the frozen-binding side of nothing. `Palette.swift`
already reads it back.

**The alternative — authoring a 3-bit group enum into free tag bits — works and is safe** (a
tag bit that no reaction row names is completely inert, since `gr_mover_rows` and
`gr_can_be_blocker` only ever match against row columns), and bit 128 is *perfectly* safe
because it can never appear in a match column at all (correction 3). But it puts two different
meanings in one byte, which is the redundancy PRINCIPLES §6 and §12 exist to prevent, and it
spends scarce tag bits on presentation. **Derive it; do not author it.**

Either way: **confirmed, grouping costs no format change and no cell bit.** `ROADMAP.md:219`
is right and it should be done regardless of the ceiling decision — a live picker (ROADMAP §2)
grouped by behaviour is a better argument for the architecture than a flat list of fifteen.

### Q4. Is the 16-element ceiling worth breaking? **Not yet — but for a completely different reason than the one on file, and it is much cheaper than you think.**

**The cost is not what `ROADMAP.md` §3 says it is.** There is no cell-format change (correction
1). 16 → 32 is:

* `#define GR_MAT_MAX 32` — one line;
* `gMaterials` and `gReactions`-adjacent arrays grow by a few hundred bytes;
* `gr_blocker_accept`'s loop doubles from 16 to 32 iterations of constant-indexed table work,
  **paid once per cell that is on some mover column** (water, oil, lava, fire, plant, ash and
  any new tagged material). Everything else is untouched. `1u << 31` still fits.

That is a one-constant change plus one A/B measurement. It is not a subsystem.

**The reasons to do it anyway are two, and the second is better than "more elements":**

1. It restores 16 spare rows, so the magenta corruption canary comes back.
2. **It restores the `stray` instrument, which filling all five slots would delete.**
   `VerifyStats.strayCount` is `(GR_MAT_COUNT..<GR_MAT_MAX).reduce(...)` (`Verify.swift:27-30`).
   At `GR_MAT_COUNT == GR_MAT_MAX` that range is empty and `stray` is **structurally zero** —
   and `nonneg.sh`'s `strong_fold` asserts `stray == 0` on every VERIFY line of thirteen
   scenes. The assertion would keep passing while measuring nothing. That is a live instrument
   silently becoming a tautology, which is exactly the class of rot `scenes-regress.sh` was
   written to prevent (`Materials.h:1282-1285`).

**The reasons not to, and they win today:**

1. **The perf budget, not the slot budget, is what binds.** `ROADMAP.md:11-22`: `soup` measures
   239.7 steps/s against PRD criterion 11's 240.0 floor. `Materials.h:246-263` measures the
   last table growth — 12 → 15 rows and 10 → 11 materials — at **+4.0% on `soup`**, and
   localises it: *"the price is paid by WATER, OIL, LAVA, FIRE and PLANT, and it is paid per
   CONTACT row they match."* Four new tagged materials adds contact-scan work to the busiest
   movers on a scene that is already under its floor. **Adding slots does not add capacity;
   adding *tagged* materials removes it.**
2. **PRINCIPLES §4 and §8 argue against it and they are right.** Every element in Q1's top four
   earns its place by joining an existing tag class or replacing an existing product. That is
   the design working. A 32-slot table invites elements that sit there, and the whole thesis is
   that twenty well-connected beat 195 disconnected.
3. **Nothing has run out.** After four proposals, one slot remains. The ceiling is not binding
   on any actual plan.

**Recommendation.** Take **four** of the five slots, leave one spare so `stray` keeps measuring
something, and revisit the ceiling only when a *designed* list — not an aspiration — actually
exceeds fifteen. When that day comes, the change is one `#define` and one benchmark, not a
format migration, so there is no reason to pay for it in advance.

**And do §0 first.** `ROADMAP.md`'s own sequence says re-measure `soup` on a quiet machine
before adding any per-mover cost. Three of the four proposals add per-mover cost. That
measurement gates this entire document.

---

## 7 — WHAT WOULD HAVE TO BE MEASURED, PER PROPOSAL

Stated because this repository's standard is that a value with no instrument gets pinned rather
than tuned, and a row with no scene gets labelled UNEXERCISED (`Materials.h:1558-1570`).

| proposal | new scene needed | bands |
|---|---|---|
| METHANE | `firedamp` — sealed chamber, gas over an ignition source | fire peak; burnout step; `terminal ash == initial methane` |
| RUBBLE | none new; re-fit `lavawater` | re-centre 6 existing lava/steam/stone bands; **add** "no rubble or stone cell is unsupported at step N" |
| BRICK | `breach` — lava blob over a brick wall over void | step of first breach; `terminal lava > initial lava` |
| ICE | `icewall` — stone box, ice partition, water on one side | step first water crosses; ice count trajectory; `terminal water == initial water + initial ice` |
| COAL | `pile` with a material argument (already requested twice in `Materials.h`) | repose angle; plus a `coalfire` burn-down trajectory |
| `{WATER, ASH} → PLANT` | none new; re-fit `garden` | plant regrowth trajectory after burnout; ash count decline |

Every one of these also needs its material name added to `nonneg.sh`'s two hardcoded lists in
the same commit, or the strong conservation test starts reporting `<name>=missing`.
