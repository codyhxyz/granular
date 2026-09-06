# ROADMAP -- what comes after PRD_PARITY

Written 2026-09-05, after the six PRD_PARITY items landed. Status of that work is in
`FINDINGS.md` and the `P1..P6` commits. This document is the NEXT set, in the owner's
priority order, plus the constraints each one runs into. It is a plan, not a record:
everything here marked HYPOTHESIS has not been measured yet, and the test that would
settle it is written next to it.

This document is public on purpose. It names the places this project is currently behind,
including one where it misses its own performance floor, because a roadmap that only lists
wins is not a roadmap.

---

## 0 -- STANDING DEBT: soup is 0.1% under its own floor

**This gates everything below, because every item here adds work to the mover path and
the mover path is where the headroom went.**

    240.0 steps/s   PRD criterion 11's floor, and P6's acceptance condition
    239.7 steps/s   what commit 2b8a4bf actually measures on soup

`2b8a4bf`'s own message reports this rather than quoting a friendlier sample, and
localises it: essentially all of the 0.7% is the field bias byte now being read by
EVERY mover instead of only by a stuck one. Neither field pass is implicated
(`field_reduce` 0.184-0.204 ms, `field_advance` 0.033-0.035 ms, unchanged between
builds). Machine load was 3.8-5.5 during that measurement, which is not a quiet machine.

**Do first, before adding any per-mover cost:**
- Re-measure on a quiet machine. No window, no other agents. The number may not be real.
- If it is real, the named candidate is an early-out: the 16:1 reduction sweeps the world
  unconditionally, so a world with no live reaction source pays full price for a field
  that is exactly zero. `Field.metal` already documents that a settled pond produces zero
  source. Skipping the sweep when the previous step's `peak_ever` was zero would buy the
  inert scenes back entirely and widen soup's margin.
- Decide whether 240 is still the right floor. It was set as PRD criterion 11 against a
  machine that was not also running a game window and a publish job.

---

## 1 -- SAND PHYSICS: a pour must fan, not extrude

**The owner's observation, from playing The Powder Toy: when you place sand it does not
fall straight down, it fans out. Ours does not.**

### What ours does

A grain with void below takes the straight-down rung, deterministically, every step.
All of our randomness lives in `toppleP` / `lateralP`, decorrelated per cell by `regA` --
and those only engage when a grain is SUPPORTED or BLOCKED. A grain in open air is never
in that regime. So our randomness is entirely in the settling regime and none of it is in
the flight regime. A painted blob falls as a coherent rigid block, lands as a blob, and
only then relaxes into a cone.

### Why the reference game fans, as best we understand it from published description

Four things stack, and only the first is cheap for us:
1. Direction in flight is randomized, so adjacent grains diverge. Over a long drop that is
   a random walk with downward drift and lateral spread grows with the square root of the
   distance fallen.
2. Velocity persists, so small deflections compound over the whole fall instead of being
   forgotten each step. That is what makes the cone widen smoothly.
3. Air couples both ways. Moving matter pushes air, air pushes matter, and a dense falling
   clump shoves air outward which carries the outer grains with it.
4. Newly placed powder is created with a small random velocity, so the stream leaves the
   cursor already dispersed.

Their world is a particle array with float positions and velocities. Ours is cells. Most
of the difference follows from that one representational fact.

### HYPOTHESIS: there is a model error in the table, not just a missing feature

`Materials.h` keeps SAND at `interiorMobile = 0` and justifies it with the BCRE two-phase
model -- a granular medium flows in a thin ROLLING LAYER over a static bulk. **That is a
correct model of a heap at rest and it is not a model of grains in free fall surrounded by
void**, which are a dilute suspension and behave nothing like a heap. The code applies the
resting rule to the flying case.

If that reading is right, the fix is not to add scatter on top of a correct model. It is
to make the model condition on the regime it is in.

### Three ways to close it, cheapest first

**A. Scatter in flight.** When a grain has void below AND void diagonally, let it sometimes
take the diagonal. This is a REORDERING of moves that are already legal -- the same class
as the momentum bits, which is the known-safe class, because it changes what a mover TRIES
FIRST and never what it may LAND ON.

  SPECIFIC HAZARD, and it is named in the code already: `ProposeCommit.metal`'s check-order
  comment says straight-free must be tested before the chain or `pc_can_fall_chain`'s
  downward closure breaks, which breaks L3, which breaks conservation for chains. And
  PRD_PARITY's out-of-scope section records that a cell which fails to propose straight-down
  shears a falling column by one row. A scatter does exactly that. Shearing a falling column
  is arguably WHAT FANNING IS -- but whether the result is still a bijection has to be
  PROVED, not assumed. Prove it before writing it.

**B. Conditional dilation. The honest fix.** Make interior mobility depend on being
UNSUPPORTED rather than on a fixed per-material bit. A supported heap stays locked and
stays BCRE-correct; a clump in free fall gets a mobile interior because it is not a heap.
This repairs the model rather than decorating around it, and it would make a falling blob
visibly aerate as it descends.

**C. Let matter drive the air.** Today the ONLY pressure source in the simulation is a
reaction -- `Field.metal`'s source term is a count of `GR_K_REACT` intent bytes. Falling
mass generates nothing. If moving matter wrote a source into the coarse field, a falling
clump would fan itself, which is mechanism 3 above. Most faithful, most expensive, and it
makes the sand pour the best available test of whether the air field is real.

### The guardrail on all three

The settled repose angle is a STRUCTURAL constant, `arctan(1/D)`, currently exact and
stable:

    pile repose   28.32 deg   band [22..32] in scenes-regress.sh

**Flight scatter must change what happens on the way down without moving where it comes to
rest.** That is a testable claim and the harness can already fail it. Add a band on stream
WIDTH versus fall distance at the same time, or this item has the same defect PRD_PARITY
item 2 existed to fix: a path property with no assertion on the path.

---

## 2 -- ELEMENT PICKER: the live terrarium

**The owner's framing: the picker is where most of the joy was, and it is cluttered and
ugly. Proposal: a full-page picker that is a LIVE TERRARIUM of every element, each one
actually simulating, and you select by clicking one.**

### Why this is the right idea for THIS engine specifically

A live picker is only affordable if you have GPU headroom to spare, and headroom is this
project's entire thesis. On a CPU engine you could never run dozens of live simulations as
UI chrome. **So the picker becomes an argument for the architecture.** That is a rare
thing: interface that demonstrates the engine rather than merely sitting on top of it.

It also solves a real problem. A grid of coloured swatches tells you an element's COLOUR.
A live tile tells you its BEHAVIOUR -- that it is a powder which piles at 28 degrees, that
it creeps, that it burns. Behaviour is what you are actually selecting on. This gets more
true as the element count grows (item 3), not less: at ten elements a swatch grid is fine,
at sixty a live picker is genuinely the better interface.

### THE IMPLEMENTATION NOTE THAT DECIDES WHETHER THIS IS CHEAP OR EXPENSIVE

**Do not run N simulations. Run ONE world, partitioned, and give each tile a viewport.**

N tiles as N worlds means N sets of buffers and N dispatch chains per frame, and README.md
already measures a trivial dispatch at 3.2 us. One world with the elements laid out in
isolated cells, plus a per-tile camera crop, keeps the whole picker at the cost of a single
existing world. Isolation between tiles is a stone partition, which the `vessel` scene
already proves holds.

### Two designs, and they are NOT competitors

The owner suggested a full-page terrarium OR a liquid-glass carousel, and proposed
designing both and picking the best. **I think the honest answer is that they serve
different moments and you want both, sequenced.**

- **The compact picker is the one you use constantly.** Mid-build, needing lava, you want
  it in under 200 ms without losing sight of your machine. A full-page modal costs flow
  every single time. The current TPT picker is ugly but it is FAST, and that speed is a
  real feature that a beautiful modal would regress.
- **The full-page terrarium is a browse-and-discover surface.** You open it occasionally,
  it should be gorgeous, and it is where a new player learns what forty elements do.

**Recommended sequence: compact first.** It is the one in the hot path, and it settles the
"one world, many viewports" question at small scale. The terrarium then becomes a rendering
exercise on machinery already trusted, instead of two unknowns at once.

### On borrowing the liquid glass effect

Source: [infinite-liquid-glass](https://github.com/codyhxyz/infinite-liquid-glass), demo at
[infiniteglass.codyh.xyz](https://infiniteglass.codyh.xyz) -- an infinite draggable
brick-staggered grid of rounded-rect glass tiles, each a thick refractive lens over its own
video or photo, wrapped onto a large sphere.

**The technique maps almost perfectly** -- swap "its own video" for "its own live
simulation region" and that is the terrarium.

**The code does not port.** That project is WebGPU via three.js TSL. granular is Swift and
Metal. What transfers is the approach: rounded-rectangle SDF, thick-lens refraction with
per-tile normals, chromatic dispersion at the edges, the staggered layout. It has to be
rewritten in MSL. Budget it as "read that shader and reimplement", not as "import it".

**One legibility warning.** Refractive glass over MOVING CONTENT can make the content
unreadable, which would defeat the entire purpose -- if the glass obscures the sand, you
have lost the thing you were showing. Glass belongs on the FRAME and the chrome, with the
simulation viewed through a clear aperture or only lightly distorted at the tile edges.
Prototype this early with the ugliest possible layout, because it is the one part of the
idea that can actually fail.

---

## 3 -- ELEMENT GROUPING AND EXPANSION

**CORRECTION, 2026-09-05. The first version of this section said the material id is four
bits and that a sixth element would force a cell format change. THAT WAS WRONG, it was
published wrong, and it is corrected here rather than quietly edited.** It was written by
reading `GR_MAT_MAX` and inferring the cell layout instead of reading the cell layout. The
full investigation is in `docs/ELEMENTS.md`; the corrected constraints are below and every
one of them was re-verified against the source.

**The material id is a FULL BYTE.** `GranularShaderTypes.h:30` -- byte 0 of the cell is the
material. There is no format change waiting, no bit to find, no save break.

    #define GR_MAT_MAX 16        the only thing capping the catalogue
    gr_mat(c) = c.x & (GR_MAT_MAX - 1)     GranularCommon.h:246, the corruption mask
    ids 0..10 used, 11..15 free            5 slots

Raising the ceiling to 32 is **one `#define`**. The mask follows it automatically.

**The real wall is 32, and it is in a different function than anyone expected.**
`gr_blocker_accept()` (`GranularCommon.h:640`) packs one bit per material into a `uint`:

    for (uint b = 0; b < GR_MAT_MAX; ++b) if (...) acc |= (1u << b);

At `GR_MAT_MAX` above 32 that shift runs off the end of the word. So the catalogue is
cheap up to 32 and expensive after it.

**The flags byte has ONE free bit, not two.** Bit 0 is `GR_F_FLOW` and it is live -- written
by every hop and diagonal, read as the side preference in RULE 3, re-seeded at rest.

    bit 0        GR_F_FLOW      LIVE
    bits 1-3     GR_F_MOM       momentum rung
    bits 4-6     GR_F_KICK      the P6 kick budget
    bit 7        free           the only one

**Two more limits worth knowing before authoring content:**
- The tag byte has **7** usable bits, not 8: the top bit aliases `GR_DECAY`.
- `lifetime` is a `GR_U8`, so **no decay row can exceed 255 steps, about 2.1 seconds**.
  That means "slow ambient processes" -- the gap PRD_PARITY records as still missing -- is
  UNREACHABLE through decay rows by construction. It is reachable only as a low-probability
  contact row. Anyone who plans to grow moss should know that before they start.

### Do NOT fill all five slots, and the reason is an instrument, not a budget

`VerifyStats.strayCount` (`Verify.swift:28`) is defined as the count over
`GR_MAT_COUNT ..< GR_MAT_MAX` -- cells whose material id is outside the declared catalogue.
**Fill all five slots and that range is empty, so `stray` becomes structurally zero, while
`nonneg.sh` goes on asserting `stray=0` across thirteen scenes and measuring nothing.**
A live corruption detector silently becomes a tautology, and nothing in the harness would
report the change.

Leave at least one slot spare, or raise `GR_MAT_MAX` to 32 -- which restores sixteen spares
and costs one define plus an A/B proving the table growth is free.

### The ceiling is not what binds. THE PERF BUDGET IS.

`Materials.h` measures the last table growth at **+4.0% on soup**, paid per contact row that
busy movers match. Soup is currently at 239.7 steps/s against a 240.0 floor (item 0). So the
question is not "can we afford more ids" -- we can, trivially -- it is "can we afford more
CONTACT ROWS", and today the answer is no until item 0 is closed. Prefer elements whose
`tags` are 0, because a zero mask costs the contact scan nothing.

**Grouping needs no format change -- confirmed.** Six classes (void, structure, powder,
liquid, gas, energy) derive exactly from columns that already exist, with one precedence
rule: test `emissive` first, or lava classifies as a powder. Cost is two extra bytes in
`palette_dump`. Do not spend tag bits on it.

---

## 4 -- SHADERS

**CORRECTION, 2026-09-05, second one in this document.** The first version of this section
said the 80/20 was "bloom plus a coarse light field, emitters as sources and opacity as
obstruction", and listed velocity smear as a cheap extra. An investigation that rendered
real frames of our own scenes and built the treatments over them found that **the light
field has an undeclared data dependency** and that **velocity smear cannot do the one thing
this genre needs it for**. Both corrections are measurements, not opinions. The comparison
is an interactive artifact; the numbers below are from our own frames.

### Ship BLOOM FIRST, and alone

The roadmap had bloom and the light field as a pair. They are not a pair, and the reason is
a count nobody had taken. Emitters are SPECKLE, not regions:

    oilfire @100    139 fire cells in 65,536
    garden  @40     205 fire cells in 65,536

**Bloom at full resolution is the operator that turns speckle into a front. A 4:1 field
reduces 139 cells to a few dozen coarse cells and loses the shape before it ever sees it.**
So bloom is not merely first by cost, it is first by dependency: it is the thing that makes
emitters read as fire at all.

TWO FACTS FROM `Render.metal` THAT BELONG IN THE TICKET, both verified in the source:
- `cc = saturate(cc + g * gain)` at the composite. **Fire is ALREADY CLIPPED AT 1.0**, so
  bloom's real prerequisite is an RGBA16F intermediate to hold values above white. It is
  not a blur kernel. Anyone who starts by writing a blur will produce nothing.
- The emissive halo is gated on `n == 1` -- one cell per pixel. **Zoom out and the glow
  vanishes entirely**, which is a visible discontinuity in the shipped build today.
  Screen-space bloom removes it for free, because it operates after the box filter.

### The light field is right, and it has a dependency the first draft hid

"Opacity as obstruction" was written as though the data exists. **It does not.** Confirmed
against `GranularShaderTypes.h`: there is no opacity, absorption, alpha or translucency
column anywhere in `GRMaterial`, and none of the existing columns is a stand-in --
`density` is a RANK for buoyancy, and ladder, dispersion and travel are all about motion.
Optical behaviour does not follow from any of them:

    water   high density rank, and must PASS light
    smoke   a gas, and must PARTLY BLOCK it
    fire    an emitter, and must block NOTHING

So the light field needs **a new authored per-material column plus its tuning pass**, and
under PRINCIPLES 2 that has to be justified as data every material carries. It fits without
growing the row -- `GRMaterial` currently carries `GR_U8 _pad[1]` -- so the cost is the
authoring and the fitting, not the format. Say that in the ticket.

### STRIKE velocity smear, or re-scope it. This one is measured.

The field carries **the MEDIUM's velocity, not matter's**, and the medium is driven only by
reactions (`Field.metal`'s source is a count of `GR_K_REACT` intent bytes). Cells with any
medium velocity at all:

    pile        0 / 65,536      0.0%     <- the falling sand stream
    mixed          96           0.1%
    lavawater     350           0.5%
    garden      7,248          11.1%
    oilfire    28,016          42.8%

**A falling-sand game's signature motion is a grain stream, and this is the one effect that
provably cannot touch it.** On `pile` the input is identically zero. Either strike it, or
re-scope it to smear matter using the momentum bits, which do track what a cell actually
did -- that is a different feature with a different name.

### Heat shimmer: keep, but it is lower yield than it sounds

Refraction needs something BEHIND the hot region to distort. On `oilfire` the hot region
sits against void, so there is nothing to bend and the effect is invisible. It reads on
`lavawater` and `mixed`. Cheap, real, situational.

### The 100%: radiance cascades, and there is a better argument for them than the first draft made

2D global illumination via radiance cascades remains the endpoint and subsumes the light
field. The argument the first draft missed: **this world is 76-94% VOID.** That is exactly
the regime where isotropic diffusion is weakest, because there is nothing to shadow against,
and exactly where a cascade's fixed ray count makes emptiness free. The world's sparsity is
an argument FOR the expensive technique rather than against it.

### Sequencing note

**The light field and the terrarium still want each other**, and so does bloom: a picker of
live tiles lit by their own emissive elements is a far better demo than one of flat cells,
and the picker is a contained, low-risk place to prove lighting before it goes world-wide.

---

## Suggested order

1. Re-measure soup on a quiet machine, and settle whether the 240 floor is breached or the
   measurement was noisy. Everything else adds mover cost.
2. Sand physics, option B first with option A as the fallback. Add the stream-width band in
   the same commit as the fix, per the item-2 discipline.
3. Element grouping via the existing tags column. Then decide the 16-element ceiling with a
   real cost argument.
4. Compact picker on one-world-many-viewports.
5. Bloom, then the coarse light field on the P6 field machinery.
6. Full-page terrarium, lit.

Items 1 through 3 are simulation and gate on the non-negotiables. Items 4 through 6 are
presentation and cannot break conservation, determinism or the seal -- which makes them
the safe work to do while a simulation question is still open.
