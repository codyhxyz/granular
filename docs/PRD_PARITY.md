# PRD — TPT-quality parity

**Goal, from the owner:** *"fix our tpt completely so that its a full-blown falling sand
simulation, on par or superior to the quality of TPT."*

**Scope, decided:** this targets **simulation quality** — the physics feeling right. It
does **not** target TPT's product surface (195 elements, Lua, an online save browser,
twenty years of accreted content). A smaller material set that behaves beautifully beats
a large one that does not. Section *"What parity will still be missing"* at the end says
plainly what six items cannot buy, because quietly implying full parity would itself be a
mistake.

**Six work items. Hard cap.** The failure mode this document is correcting is not bad
analysis — the analysis in `GAPS.md`, `TPT_ARCHITECTURE.md` and `heuristics.html` is
strong. The failure mode is *analysis that never lands*. Six things that ship beat twenty
that are listed.

Repo state when this was written: `ad1935f`, clean except for the
`TPT_ARCHITECTURE.md` §A addendum. Every number below was measured on this machine
(Apple M5) on the build at that commit, in `.build-prd`, on the day of writing.

---

## The three non-negotiables

These are gates, not tradeoffs. **A prettier liquid that loses a grain is a FAILED
build.** Every item below states its exposure to each.

1. **Exact per-step mass conservation**, including soup at ≥90% occupancy. The **STRONG**
   test: a material on no reaction row must be `min == max` across *every* step.
   `total_delta` alone is too weak — it masks a simultaneous create and destroy.
2. **Bit-identical determinism** across processes, threadgroup shapes, halo sizes and
   batch sizes. Both `mathash` and `bytehash`.
3. **The sealed `vessel` scene holds every material.** Its walls are single-cell
   45° lines whose cells touch only at corners, so the vessel is geometrically *porous to
   a diagonal path* — only the kernel's lateral-passability guard stops escape. Positive
   control: `GR_SEAL_SHRINK=3` must still fire.

All three hold on `ad1935f` and were re-verified while writing this.

---

## Measured baseline (today, this machine, `.build-prd`)

| measurement | command | value |
|---|---|---|
| default throughput | `--bench --size 2048 --steps 200 --batch 8` | 1.281 ms/step, **781 steps/s** |
| soup throughput (92% occupancy) | same, `--scene soup` | 3.836 ms/step, **261 steps/s** |
| tank throughput | same, `--scene tank` | 1.106 ms/step, **903 steps/s** |
| sand repose | `--verify --scene pile --size 512 --steps 12000` | `mean_deg=28.33 left=28.25 right=28.40` |
| tank fixed point | `--verify --scene tank --size 256 --steps 2000` | `quiesced_at=1299 period=1 shimmer=0` |
| vessel seal | `--verify --scene vessel --size 256 --steps 2000` | `escaped=0 held=14156 sealed=1` |

**The budget is soup, not default.** 261 steps/s against PRD criterion 11's requirement of
60 is 4.3× headroom — that is the real number. Any cost argument quoting default's 781
overstates the headroom by 3×.

---

## What is already good — do not re-audit this

Stated so the next agent spends their pass building rather than re-measuring:

- One evaluator, **zero kernel branches on material ID** (verified by grep; the single hit
  is the comment asserting there are none).
- Transported / authored discipline proved exactly-once over a bijection.
- `scenes-regress.sh` already has PASS/FAIL behavioural bands — repose, levelling,
  viscosity, density order, burnout. This is better than `GAPS.md` implies; G1's harness
  sub-item landed.
- G3 (momentum bits), G4 (per-material `travel` column + `dispReach` uniform) and G5
  (`regB` lifetime shading in `Render.metal`) have all shipped. `GAPS.md` describes them
  as pending; it is stale.
- Buoyancy ordering is correct (`layers` reaches `ordered=1`).
- Ten colours are well separated in hue.

---

## THE SIX

Ordered by dependency, then by visible impact.

---

### 1 — Interior mobility: make a body of liquid slump

**This is the owner's live complaint and it is item 1 for that reason.**
`GAPS.md` D1 deferred it "only because a viewer must first confirm they notice it." The
owner has noticed. That reasoning is spent. Promoted.

**The defect, reproduced.**

```
GR_ASCII=88 GR_ASCII_ROWS=16 GR_REGION=0,150,256,100 \
  <bin> --verify --scene tank --size 256 --steps 400
```

Fifteen ASCII rows, every one of them a water run ending at column 34–40 of 86. The face
is **dead vertical over ~100 grid rows**, widening and lowering while a two-row film
drains along the floor. `LEVEL ... top_min=7 top_max=113 spread=106 level=0`. A dam break
should show a slope; this shows a rectangle dissolving.

**Root cause, read from the code rather than the comment.**
`ProposeCommit.metal:892`:

```c
const bool slider = !loaded || onGround;
```

`slider` decides whether a cell may cross a run of its **own** material on the way to a
void landing spot. In a tank of water `loaded` is true for every row but the top, and
`onGround` is false for every row but the bottom — so **exactly two rows out of ~100 are
sliders** and everything between is excluded from `pc_disperse` entirely. The body is ~98%
frozen. Bulk collapse therefore runs at perimeter speed, and nothing makes the bottom of
the face move faster than the top.

**Why the gate is not load-bearing.** The kernel header defends it on **cost**, and
explicitly concedes it is not needed for **soundness**: *"nothing in L8–L11 or L1–L7
mentions what a path is made of except L9, and L9 only needs the path to exclude matter
the mover could not legally be inside."* That is correct. Every clause survives verbatim
when the gate is widened: a hop still **lands only on VOID** (L10), so it claims only that
nobody arrives, never that somebody leaves; `pc_fit`'s `lo` clamp still guarantees the
landing cell was personally read as void by the walk; `pc_disperse`'s `mt != myId → break`
still stops the walk dead at foreign material, so L9 containment is untouched;
`pc_hop_slot` still scans rungs nearest-first, so L8 uniqueness is unaffected by how many
cells are eligible to propose. **The gate is a performance heuristic wearing a physics
costume.**

**Do NOT reach for a pressure field for this.** TPT liquids generate no hydrostatic
pressure and do not level via pressure; its opt-in water-equalisation mode is
developer-described as "very very laggy", off by default, and shipped a mass-integrity
bug. Pressure answers a different want (item 6). Interior mobility is the fix for
collapse. Equally: a Margolus scheme does not help — every transition in the published
granular rule set requires an empty cell in the 2×2 block, so a packed body is exactly as
rigid there as here.

**What to build.** Widen `slider` so that **liquids** may slide through their own
interior, while **powders** keep the existing skin gate. Powders must keep it for a
physical reason, not a taste one: the BCRE two-phase model of granular media says a
powder really does flow only in a thin rolling layer over a static bulk, so perimeter-speed
collapse is *correct* for sand and *wrong* for water.

Gate it on an **authored one-bit `interiorMobile` column** in `GRMaterial` — not on a
threshold over `gr_disp`. The threshold works today by coincidence and would silently
capture any future material that happens to have a long reach. `GRMaterial` has room; this
honours §2 (a column, not a branch) and §12 (a rank, not a guess).

**Set the column to 1 for WATER only** among current materials (and for any future
material whose intent is "a liquid that levels"). **Leave OIL at 0** — see the risk field;
this is the non-obvious part and it is measured, not assumed.

**I verified this end to end before writing it.** Isolated copy at `/tmp/prdgi` (the real
tree is untouched), one line changed, built to `/tmp/prdgi/.build-z`. Using
`gr_disp(id,u.dispReach) > 16u` as a stand-in for the column, which selects exactly WATER,
SMOKE and STEAM:

| measurement | baseline | with interior mobility |
|---|---|---|
| tank `spread` @400 | **106** | **1** |
| tank `level` @400 | 0 | **1** |
| tank `quiesced_at` | 1299 | **211** (6.2× faster, still `period=1 shimmer=0`) |
| tankoil `spread` @3000 | 50 | **50** — bit-identical |
| pile `mean_deg` | 28.33 | **28.33** — bit-identical |
| vessel | `escaped=0 sealed=1` | `escaped=0 sealed=1` |
| conservation (tank, every step) | `total_delta=0` | `total_delta=0` |
| default | 1.281 ms / 781 s⁻¹ | 2.078 ms / **481 s⁻¹** (+62%) |
| soup | 3.836 ms / 261 s⁻¹ | 3.930 ms / **254 s⁻¹** (+2.4%) |
| tank | 1.106 ms / 903 s⁻¹ | 1.208 ms / **828 s⁻¹** (+9%) |

Determinism: `mathash` **and** `bytehash` bit-identical across `--tg 32x8/8x32`,
`--halo 32/64`, `--batch 1/4/8`.

**Correct two statements in the kernel header in the same commit.** Both are currently
false and both will cost the next agent a pass:

- *"which was measured to be the wrong trade"* — not reproducible. The measured trade is
  254 steps/s on the worst scene in the repository against a requirement of 60. Note also
  the cost is **not** where the header predicts: `soup` at 92% occupancy is nearly free,
  because interior walks there break immediately on foreign material; `default` pays the
  most because its water bodies are large and homogeneous. Excluding sand recovered *no*
  time, so the entire +62% is water.
- *"THE LATERAL CHAIN IS STILL FORBIDDEN AND ALWAYS WILL BE under this scheme"* — the
  "always" is over-strong. Uniqueness holds for every direction; only the *first-scan
  privilege* is special to direction 0, and that could be scheduled per sub-step as a pure
  function of `stepLo`. **Do not build it** — worked out concretely it translates the block
  sideways at a uniform rate per row and leaves the face vertical, so it costs a contract
  change to the intent kinds and most of the vertical chain's throughput to fix nothing the
  owner complained about. Record it as a closed question, not a TODO.

**Also close the docs:** `GAPS.md` D1 is resolved and is **not** a pressure problem;
downgrade D3 (the L12 aeration measures 8–19% voids in the collapsing region at step 400 on
the baseline, and goes to fill 1.00 everywhere once this lands).

---

### 2 — Assert the *shape* of the collapse, not just its endpoint

**This is a hard dependency for items 3–6, and it is the reason item 1's defect survived
this long.** It is not bureaucracy; it is the instrument that makes every later item
trustworthy.

**The finding, which is sharp and specific.** `scenes-regress.sh` already asserts tank
levelling — but read where:

```
band "tank water spread"   ...  0 1     # measured at step 60000
band "tank256 quiesced_at" ...  1 2500  # measured at step 3000
```

**The vertical face passes every one of these**, because the harness only ever looks at
the *fixed point*. A body that stands as a rectangle for 400 steps and then levels by step
1299 satisfies `spread ∈ [0,1]`, `level=1`, `quiesced=1`, `shimmer=0` and
`quiesced_at ≤ 2500`. The defect the owner is complaining about is a **path** defect, and
there is not one assertion in the repository on the path. That is exactly the documented
failure mode *"metrics passed while the thing looked wrong: 'spread=1, level=1, quiesced'
was true of a build whose water read as a blue brick."*

**What to build.**

1. A **mid-transient shape assertion**. Add a `SLOPE` line to `Measure.swift` for the
   `tank` scene emitting, per sampled row band, the rightmost column of the profiled
   material — and a monotonicity score. Assert at step 80 that the profile is
   **monotonically non-decreasing with depth** within a tolerance, i.e. that the face is a
   wedge. Baseline `ad1935f` must FAIL this band; item 1's build must PASS it. **Write the
   positive control first and watch it fail on the old binary** — an assertion that has
   never been seen to fail is not evidence of anything (the repo already applies this
   discipline via `GR_SEAL_SHRINK`; extend it here).
2. **Re-baseline every band item 1 moves**, and tighten the ones that are now slack:
   `tank256 quiesced_at` goes 1299 → 211, so the band `[1,2500]` should tighten to
   something that would notice a 6× regression.
3. **Add the STRONG conservation test to `nonneg.sh`**: per-material `min == max` across
   every step for materials on no reaction row, on all ten scenes. Today `nonneg.sh`
   asserts `total_delta=0`, which cannot see a simultaneous create and destroy — and item 3
   is about to add reaction rows that make exactly that failure possible.
4. Re-run and re-record the AC7 fitted numbers in `Materials.h`. `GAPS.md` G1 records that
   these rotted by 60% once already when the dispersion rewrite landed, with nothing in the
   harness able to notice. Item 1 will rot them again.

**Do this immediately after item 1, in the same session.** If it slips, items 3–6 get
tuned against a moving picture and the project repeats its own history.

---

### 3 — Close the reaction graph: stop the world dying

**The largest quality gap nobody has written down**, and it is what "on par with TPT"
actually means to a player. TPT's whole reputation is machines that *sustain*; ours can
only be watched running down.

**Measured.** The twelve reaction rows form a **DAG with exactly one cycle**
(WATER→STEAM→WATER) and one growth edge (WATER+PLANT→PLANT). Everything else is terminal.
LAVA→STONE is one-way and STONE appears on no reaction row by explicit design.
FLAMMABLE→FIRE→SMOKE→EMPTY converts matter to **void**. So combustion is a mass sink and
lava is a one-shot consumable:

| scene | step 0 | step 200 | step 400/500 |
|---|---|---|---|
| `oilfire` | oil **32534**, fire 16, empty 30860 | oil 15739, fire 1036, smoke 15358 | oil **557**, fire **0**, smoke 8653, empty **54200** |
| `garden` | plant **6214**, water 3010 | plant **56**, smoke 5323 | plant 134, smoke **0**, empty **60276** (92% void) |

At the window's 120 steps/s that is a 32 000-cell oil pool reduced to litter in **3.3
seconds**, ending as a black chamber. Garden is ash in **1.7 seconds**. You can watch this
world die; you cannot build anything in it.

*(The `oilfire` row above is a reading of the pre-item-3 build on the pre-item-5 SCENE.
Both have since changed: item 3 closed the mass sink, and the item 5 repair gave the
chamber headroom, so the pool is 8050 cells rather than 32534 and the starting void 55344
rather than 30860. `GR_OILFIRE_FULL=1` restores the geometry this row was taken on.)*

**What to build — three back-edges, all table rows, zero engine work.**

1. **A solid combustion product.** `SMOKE → ASH` (a falling powder) instead of
   `SMOKE → EMPTY`. Stops combustion being a mass sink, and ASH earns its slot by §4: it
   is what fire leaves, it buries things, and it gives SAND and STONE their first
   neighbours.
2. **A melt back-edge.** `LAVA + [meltable] → LAVA`, gated by a hardness column, closing
   the rock cycle so lava is a hazard rather than a consumable.
3. **A water/heat loop.** `FIRE + WATER → STEAM`, which with the existing STEAM→WATER decay
   closes a loop that can rain.

Every new row must be probability-gated, and every one is a **rate**, not a shape — §6
applies, so fit them, do not guess them.

**Budget the re-fit, not the edit.** The rows are an afternoon; re-fitting every burnout
and terminal count is the real cost, and item 2 is what makes it possible.

---

### 4 — Fire reads as a flame, not as scattered pixels

**Measured.** FIRE is anchored and ignition is an **independent per-cell probability**
against a FLAMMABLE neighbour, so combustion propagates as a probabilistic bloom rather
than a connected front. At 1:1 on `oilfire` step 220 the burning zone is a field of grey
smoke with single `*` characters scattered ten to thirty cells apart, **never adjacent to
one another**, plus stray unburned `x` oil singletons stranded in the same field — those
are the 557 cells that survive as litter forever. A viewer sees yellow noise, not a fire.

Separately, the render has **no emissive term**. `Render.metal` reads the table rgb,
jitters by `regA`, and fades toward the decay product (G5, which is the best-executed thing
in the repo). But a fire pixel and a sand pixel are lit identically.

**Two independent halves — ship both, they are cheap and disjoint.**

1. **Connected front.** Bias ignition toward cells adjacent to existing fire, so the
   burning region stays connected. This reads the mover's own neighbourhood, which the
   propose pass already has in registers.
2. **Emissive glow.** Let a fire cell tint its **void** neighbours in the fragment path, so
   a flame has a halo. **Render-only: zero simulation risk, zero conservation exposure.**
   This is the cheapest visible win in the repository and it is the same shape as the
   `gr_lifetime` wiring G5 already did well.

Do the glow first. It cannot break anything and it changes the screen immediately.

---

### 5 — Gases plume instead of painting the volume

**Measured.** SMOKE and STEAM have `rises=1` and `travel=64`, which gets them to the
ceiling and levels them out under it, and nothing after that. No convection, no wander, no
lateral coherence. `garden` at step 200 is a vessel filled floor-to-ceiling with a
**uniform grey block of 5323 smoke cells** — the chamber reads as having been *painted*,
not as anything burning. `oilfire` at 220 is worse: the smoke region is 100% smoke in
**exactly the silhouette of the oil it replaced**, so combustion looks like a recolour
operation.

**What to build.** The momentum bits (`GR_F_MOM`, flags bits 1–3) already ship and already
work for liquids — apply the same column to the gas rows, and add a small per-step lateral
wander so a rising column widens into a plume rather than a rectangle.

**Safety, which is why this is small.** Reordering rungs changes *which* permutation you
get, not *whether* it is one, so conservation is untouched. Determinism holds provided the
bits are read from the **source cell's own state at time t** — precisely what L1 already
demands. Containment lives in `pc_can_enter`, not in the ladder, so the seal is safe by
construction.

Re-fit the smoke and steam lifetimes afterward so a plume still clears in a legible time.

**ACCEPTANCE, AS AMENDED AFTER THE WORK AND THE VERIFICATION.** The item was written with
one number — "smoke cells divided by the area of its bounding box drops from today's
near-1.0 solid block to at most 0.65" — and a visual sentence: one or more rising columns,
visible empty space, the smoke not reaching the side walls, thinning near the ceiling.
Three corrections, all measured, all recorded here so the criterion does not read as
satisfied by work that did not do it:

1. **`fill <= 0.65` gates on `oilfire` and cannot fail on `garden`.** "near-1.0" is a
   literal description of `oilfire` (0.9921) and a false one of `garden`, where the
   pre-item build already read 0.18 because the bounding box is the whole chamber while
   the dense mass is a triangle in a fifth of it. THE STATED CRITERION IS THEREFORE THE
   `oilfire` ONE, and it is banded there with a live positive control
   (`GR_OILFIRE_FULL=1`) that fails it. On `garden` the numbers that discriminate are
   `span_fill` (0.61 → 0.45, banded [0.30..0.52]) and `widest_row` (175 → 116, banded
   [1..150]); both were watched to FAIL on the pre-item build.

2. **"Thins out near the ceiling" is true of a plume in free air and false under a sealed
   lid, and the second is not a defect.** A conserved cellular gas has no dilution: one
   cell is one cell, and its only outs are to spread or to decay, so a riser under a lid
   must accumulate there. Measured on `garden`: at step 100, with the head still climbing,
   the topmost occupied row holds 2 cells against a body median of 36; at step 200, sixty
   steps after the head reached the roof, the top row holds 116 against a median of 31.
   The clause is banded at step 100, where it is a statement about the plume. What DID
   have to move at the ceiling was the wall-to-wall sheet — THREE rows of exactly 175 of
   175 (y=53/54/55) on the pre-item build, with nine rows touching the right wall and four
   the left — and `widest_row` is the number for that.

3. **"The smoke does not reach the side walls" is very nearly true and was overstated
   once.** On `garden` at step 200 the chamber interior is x=40..214 and exactly ONE row
   out of 193 — y=53, the ceiling row — runs to x=214. The pre-item build touched the
   right wall on 9 rows and the left on 4. The claim "it does not reach either side wall"
   appeared in the P5 report and is not true at cell resolution; the honest form is "it
   touches the right wall on one ceiling row and the left wall on none".

**AND THE SECOND SCENE NEEDED A SCENE EDIT, NOT A TABLE EDIT.** `oilfire` did not respond
to any gas value because its chamber was 99.95 % fuel and a gas in a box that full never
reaches the ladder at all. GAPS.md D9 has the arithmetic; the pool now occupies the bottom
quarter of the chamber and the item's own number moved 0.9921 → 0.2478.

---

### 6 — A medium: coarse air/pressure field, shipped with its view mode

**The largest item, deliberately last, and explicitly the one that may slip.** If it does,
five things landed and the build is materially better. Do not start it before 1–5 are
committed and green.

**Why it earns a slot.** It buys the one thing **no local rule can supply**: a channel
propagating at ~4× the CA's information speed, so one part of the scene visibly reacts to
another part *now*. Explosions that throw matter, jets, wakes, gas that shoves, smoke
bending toward a sand pour. This is what reviewers name first about TPT, and it is not
approximable by extending the ladder.

**Restating the correction, because it is the most common false expectation:** this does
**not** level water and must not be reached for to do so. Item 1 is what levels water.

**Shape — from `TPT_ARCHITECTURE.md` §A.2, which costed it properly.**

- **Coarse 4:1** field (512² at 2048² interior). Per coarse cell: `int16` Q8 pressure +
  `int16` Q8 velocity ×2. Double-buffered ≈ 4.2 MB, +11% resident.
- **One dispatch**, one thread per coarse cell, reads buffer A writes buffer B:
  semi-Lagrangian advect with the backtrace **clamped to ±1 coarse cell** (which
  simultaneously bounds the read footprint to a static 3×3, enforces CFL, and *is* the
  one-coarse-cell-per-step propagation speed that is the product feature); then **one**
  Jacobi-style divergence relaxation — be honest in the header that this is not
  incompressible flow, it is a locally-relaxed scalar, and that is sufficient because the
  product is *disturbance*, not accuracy; then `v' = v − k·grad(p)` and damp.
- **Fixed-point integers, never floats.** Integer addition is associative, so no
  reordering, threadgroup shape, or driver-level instruction contraction can change a bit.
  Do the bilinear sample **by hand**; never use a hardware sampler — its interpolation
  precision is implementation-defined and is a cross-device determinism hazard.
- **The 16:1 reduction is a gather, not a scatter.** Both the obstruction map and the
  divergence source are per-coarse-cell summaries of 16 fine cells; run each as one thread
  per coarse cell reading its own 16 fine cells in **fixed index order**, summing in
  integers. No atomics, no cross-lane ops. **Budget this at ~0.14 ms — it is the single
  largest cost item, larger than the field advance itself**, and it is the one everybody
  forgets. Fold both reductions into one pass. The divergence source can be recomputed from
  the **intent buffer**, which is live between propose and commit and is a pure function of
  `src`, so commit needs no new output.
- **Couple out as a ladder bias ONLY.** Quantise the local gradient to a **sign per axis
  with a deadband** and feed it in exactly where `GR_F_MOM` already feeds in. It reorders
  what a mover *tries first*, and above a threshold may enable the against-gravity rung.
  It **never adds displacement** and **never overrides `pc_can_enter`**.
- **THE PASS-ORDERING CONSTRAINT — the one silent bug this can introduce.** Propose and
  commit *both* evaluate the ordering, and L1 requires a strict total order evaluated
  identically by both threads. The field advance must therefore be a separate dispatch
  **strictly after commit and strictly before the next propose**, in the same serial
  encoder, never interleaved. A field that changes between propose and commit produces **no
  visual artifact and no immediate error** — its only symptom is an eventual mass
  discrepancy or a hash divergence under a different threadgroup shape. Put this sentence
  in the kernel header alongside L1 **before writing the first line**.
- **Ships with a pressure view mode in the same commit.** PRINCIPLES §1: a field whose
  effects are real and whose state is invisible has *negative* value. TPT ships eleven
  display modes and one is pressure; it evidently agrees.

**Budget:** ~+0.2 ms, leaving soup at ~4.0 ms / ~4.1 steps per 60 Hz frame. That is
arithmetic, not a measurement — **measure it, and measure soup, not default.**

### AS SHIPPED, AND FIVE CORRECTIONS TO THE TEXT ABOVE

Landed in `Kernels/Field.metal` plus a bias read in `ProposeCommit.metal`'s dispersion
branch. The budget held: `soup` 3.8439 → 4.0860 ms, **260 → 245 steps/s**, alternated
min-of-six at 2048² `--batch 8`. Five things in the item text turned out to be wrong or
unachievable as written, and each is recorded here rather than quietly satisfied.

1. **The visual test's CORRECT picture does not occur on `lavawater`, and the reason is
   the scene, not the field.** The item asks for "water and sand cells several cells away
   … visibly moved outward" in `GR_ASCII=88 GR_ASCII_ROWS=16` at steps 60 and 90.
   `lavawater` **contains no sand at all**, and its water is a chamber packed solid to the
   brim: a cell whose four neighbours are its own material has no legal move for any
   ladder ordering, so no bias of any strength can move it — the medium reorders rungs, it
   does not create them. What the two dumps actually differ by is recorded verbatim in the
   implementer's report. The claim the item was reaching for is real and is measured two
   different ways instead: `PRESSURE`'s three falloff rings, and `MEDIUM`'s exact
   kernel-side count of the two coupling events.
2. **A displacement diff is not an instrument for this and must not be added back.** The
   obvious version — snapshot at the burst, count changed cells per annulus later — was
   built, measured, and deleted: on `soup` it read `far=3497` coupled and `far=9390`
   uncoupled. It measures how far two trajectories have diverged, and in a reaction-rich
   scene chaos beats the signal threefold **in the wrong direction**. See `MediumResult`
   in `Measure.swift`, which carries the numbers so nobody rebuilds it.
3. **Obstruction is 4 of 16 world cells, not a majority.** Every wall in the repository is
   one cell thick, so a wall crossing a 4×4 block fills exactly one of its rows — 4 cells.
   At the majority rule (8) **no wall in the repository is opaque**, and the pressure view
   of `oilfire` showed the burning chamber's field diffusing straight through the box and
   out into the world beyond it. The item's "visible obstruction shadows behind stone
   walls" is a real acceptance criterion and this is what it cost.
4. **Two dispatches, not one.** The item says "ONE dispatch" for the advance and, three
   bullets later, "fold both reductions into one pass" — which is two. Shipped as two:
   `field_reduce` then `field_advance`. They cannot be one, because the Jacobi stencil and
   the wall test need the *neighbours'* reductions, and recomputing a neighbour's gather
   inline is five times the work of the pass it saves.
5. **The reduction is ~0.19 ms, not ~0.14 ms, and the item was right that it dominates.**
   It is 5× the advance. It also **costs the same on every scene**, because it sweeps the
   world whether or not anything is happening — which is why the *percentage* cost is
   worst on the cheapest scenes (`tank` +14.9%) and why `soup`, the scene the budget is
   stated on, absorbs it best (+6.3%).

**The pressure view mode shipped in the same commit**, as `GR_VIEW=pressure` for the PNG
dump and `v` in the window, drawing the same picture from the same numbers on both paths.

### THE REPAIR — AN INDEPENDENT VERIFIER FAILED CORRECTION 1, AND WAS RIGHT TO

Correction 1 above says the item's visual test "does not occur on `lavawater`, and the
reason is the scene". A verifier re-rendered the two mandated dumps and confirmed every
detail of that account — and then failed the item anyway, on the grounds that *"the item's
visual test is not satisfied, and that alone is the fail"*, with the fix named: build the
scene the picture requires and show it. That was the correct call. **A correction that
explains why a criterion cannot be met is not the same as meeting it.** What follows is
what it took, and two of the three things that were wrong were in the kernel, not the scene.

**1. THE SCENE. `burst`** (`Scene.swift`): a flat sand bed with a **free surface in open
air**, a burning plant column under the **middle** of it, lit at the bottom so the front
takes ~38 steps to climb. Only a free surface can be thrown at all — the rung is offered
only into a cell `pc_can_enter` already admits, and equal density refuses a grain buried in
its own kind. The bed spans wall to wall at one level, so the same material at the same
height exists over the column and sixty cells away from it and the only difference is
distance.

**2. THE RUNG COULD NOT REACH FURTHER THAN ONE CELL, AT ANY FIELD STRENGTH.** This is the
part the first pass missed. The bias was read inside the dispersion branch — i.e. offered
only to a mover that was *already stuck*. Such a mover hops one cell into the air and is
then a mover *with void below it*, which is the free-fall branch, so it comes straight
back down. Measured on `burst` before the change: **best rise ONE ROW in 400 steps, with
5031 lifts proposed.** The read is now hoisted **ahead of the ladder**, where the same
one-cell rung can repeat while the gradient holds. The L3 conservation argument moved with
it and got *stronger*: it used to rest on reachability ("a claimed cell takes the chain
branch, not this one"); it now rests on the lift's own precondition — a cell is claimed
only by a same-material cell directly above it, and `pc_can_enter` refuses equal density,
so **a claimed cell can never satisfy the lift, in any branch**. That proof does not
mention the ladder order, which is why the hoist is the same proof and not a weaker one.

**3. AND HOISTED WITH NOTHING TO STOP IT, IT IS NOT A THROW, IT IS ANTIGRAVITY.**
`oilfire` ended step 220 with its **entire oil pool hanging in the top half of a sealed
chamber over a bare floor** — a continuous fire holds the gradient over the threshold
forever, so every droplet took the up-rung every step. Its own acceptance band caught it:
oil consumed fell from −7905 to −5153 against a band of [−8050..−6800]. Fixed with a
**kick budget** in three previously-free flag bits: at most `GR_KICK_MAX` against-gravity
moves before the cell must come to **rest**, and only staying put clears the count. A grain
goes up, comes down ballistically, and is thrown again only once it has landed. The cap is
**fitted against two opposing acceptance bands** and the sweep is at the constant.

**4. THE PRE-EMPT IS FOR FALLERS ONLY, AND THAT IS A MEASUREMENT, NOT A PRINCIPLE.** With
risers pre-empting too, pressure drives flame down into `garden`'s bed hard enough that its
plant count ends at **88 against a band of [600..3000]**. Risers keep the conservative
placement — they get the rung only when stuck. Every material the item's own sentence names
is a faller.

**WHAT IS NOW MEASURED, AND ON MATTER RATHER THAN ON THE FIELD.** The verifier's second
must-fix was that `PRESSURE`'s rings prove the *field* falls off with distance and nothing
proved the *coupling* does. `THROW` (`Measure.swift`) counts tracer cells standing **above
the row the bed's surface started on**, in rings by distance from the burst, with the
greatest height reached in each:

| `burst`, seed 7 | above | rise | h0_2 | h3_5 | h6_10 | hfar |
|---|---|---|---|---|---|---|
| step 30, coupled | 0 | 0 | 0 | 0 | 0 | 0 |
| step 45, coupled | 132 | 6 | **6** | **6** | **3** | **0** |
| 200 steps, `GR_MEDIUM=0`, every step | **0** | **0** | 0 | 0 | 0 | 0 |

**The zero is structural, not statistical**, and that is what makes this proof rather than
evidence: sand is a faller, a faller has no rung that decreases its `y`, nothing in the
scene is denser than sand, a riser ascending into sand carries it *down*, and sand is on no
reaction row so none can be created. The medium's rung is the only thing in the engine that
can put a grain above that line. `scenes-regress.sh` CONTROL 5 asserts it at
`--verify-every 1` over the whole burn.

**AND THE COUNTS NOW SEPARATE PROPOSALS FROM WINS.** `lifts` counts rungs *proposed*; a
proposal can lose its winner scan, so it is an upper bound and was being read as
displacement. `lifts_won` is tallied in **commit**, at the one place a moved byte is written
into its new home. On `burst` at step 45 they read 160 and 148.

**THE VELOCITY HALF IS VISIBLE.** `vx`/`vy` were computed, clamped, stored, readable and
drawn by nothing — the same PRINCIPLES §1 debt this item exists to pay, at a third the
scale. `GR_VIEW=velocity` (and `v` in the window, which now cycles three modes) draws
direction as hue and speed as brightness; on `burst` at step 45 it renders a radial dome
over the column, mint upward at its crown with amber to the right and indigo to the left.

**THE PERF CLAIM WAS OVERSTATED AND IS CORRECTED.** The verifier re-measured the shipped
tree at **241.6 steps/s best-of-six, a 0.67% margin over the 240 requirement, not 1.9%**.
Quote 241.6. The repair costs a further ~+0.06 ms in `propose` and ~+0.05 ms in `commit`
by `--per-pass`, and nothing in either field pass.

---

## Sequence

1 → 2 are a single session and 2 must not slip. 3, 4, 5 touch disjoint code and can go in
any order (4's glow half is the cheapest thing here and can ride along with anything). 6
last, and only if 1–5 are green.

## How every item gets reported

**This project has shipped false self-reports.** An agent once reported *"the wall is
gone, sloping smoothly"* when the face was vertical over 100 rows. Therefore:

- **Report what the dump SHOWS, not what you intended.** Every visual claim in this project
  gets re-rendered by a different agent.
- **A metric is necessary, never sufficient.** `spread=1 level=1 quiesced` was true of a
  build whose water read as a blue brick. Paste the ASCII.
- **When a principle and the corpus disagree, the corpus is evidence and the distillation
  is a summary.** PRINCIPLES §6 claimed a probability spans 45° to a natural slope;
  sweeping `toppleP` 8..255 gives 26.25/26.44/26.35/26.54/26.44/26.40 — flat. The angle is
  `arctan(1/D)`, a **structural constant**. The source heuristic said "a slide probability
  **(or a critical slope)**" and the summary dropped the parenthetical.
- **Clean-room is absolute.** TPT is GPL-3 and a fork sits at `~/code/claude/powder-toy-3d`.
  **Do not open it.** Published prose, talks, wikis and descriptions of architecture and
  mechanism are fine — methods are not copyrightable. Code, per-material constants,
  property tables and save formats are not, from any source including AI summaries of GPL
  code.
- **Do not open the GUI window.** Use `--bench`, `--verify`, ASCII and PNG dumps.

---

## What parity will still be missing after all six

Stated plainly, because implying full parity would be a mistake of exactly the kind this
document exists to prevent.

**Six items do not deliver TPT parity. They deliver a simulation whose liquids, fire,
gases and medium behave correctly and legibly, on a ten-material set.** Specifically, still
absent afterward:

- **Per-cell heat.** No temperature gradient (a steel bar glowing from the dipped end
  outward, the front travelling over seconds) and no distance-from-source (ice growing to a
  radius where influx balances loss). PRINCIPLES §9's pointer-graph substitute ships and
  works, but it buys neither of those two. Costed at ~+0.3 ms plus a second
  full-resolution 8-bit plane (**there is no free byte** — `regB` is live as the decay age
  and `regA` must not be stolen), plus a new thermal verify scene, plus a display mode.
  Note the specific hazard it introduces: a symmetric transition (water↔ice) at a boundary
  where both thresholds are satisfiable in one step creates ice in one cell and destroys it
  in another — **`total_delta` cannot see this**, which is precisely why item 2's STRONG
  test is a prerequisite for ever attempting heat.
- **Splash, spray, ejecta, ballistic arcs.** Sand falls two hundred rows into a pool and
  the pool does not notice. Splash is the most-recognised "this feels like liquid" cue in
  the genre and there is none. Requires the separate particle layer (`GAPS.md` D2, §11);
  no requirement stands in front of it yet.
- **Per-particle velocity above one cell per step.** The affordable halves are done or
  cheap (direction memory shipped as `GR_F_MOM`; a sub-cell speed accumulator fits in free
  flags bits 4–7). The unaffordable half is exactly what §11 forbids inside the automaton.
  Note the interaction anyone adding the accumulator will hit: L3's chain-through argument
  assumes the cell above **proposes**, so a speed-gated cell that has not accumulated its
  unit breaks the chain and shears a falling column by one row.
- **True communicating vessels.** Water will not rise in a sealed U-tube. That needs the
  cell-mass/height-field family, which breaks the engine's founding representation (one
  material per cell, movement as a bijection) and is precisely where TPT's equalisation
  mass-integrity bug comes from. Not recommended, ever, without a specific requirement.
- **Blobs and droplets.** Buoyancy is *correct* and *illegible*: in `layers` a 71-cell-wide
  row of oil under a row of water satisfies the swap condition everywhere at once and the
  two rows **transpose wholesale**. No bubble, blob or droplet forms in any scene. Cheap to
  improve (a probability column plus the momentum bits) but it did not make the six.
- **Permanent surface shimmer.** No scene except `layers` ever comes to rest.
  `default` reports `quiesced=0` at 4000 steps, and diffing full-resolution ASCII between
  consecutive steps shows ~12–18 cells in pure period-2 swaps forever — four black pixels
  shuttling back and forth under a stone shelf. Small (one flag bit) but genuinely minor
  visually, so it lost its slot.
- **Cooled lava as floating architecture.** LAVA+DOUSING→STONE and STONE is static, so lava
  quenching mid-air becomes an immovable wall forever. `lavawater` shows a rock raft held
  above the waterline. Item 3's ASH gives this a cheap fix later (a rubble product on the
  granular ladder) but it is not scoped here.
- **Slow ambient processes.** Every process is instantaneous or over in seconds. Nothing
  grows moss, freezes, or changes while you are not looking. Item 3 makes this *possible*
  by closing the cycles; it does not deliver it.
- **The product surface**, by explicit scope decision: 195 elements, Lua scripting, the
  online save browser, and TPT's twenty years of accreted content. Not attempted, and not a
  gap — a deliberate exclusion.

**And one honest framing of why this is hard at all.** No shipped engine solves interior
mobility, because none of them has the problem: Noita, Sandspiel, Sandboxels and the whole
tutorial lineage update a single mutable grid **sequentially in place**, which makes a
chain of arbitrary length in any direction free — cell *x* moves into the hole cell *x−1*
made one instruction earlier, in the same tick. Our lateral-chain prohibition and our
pressure-locked interior are the **price of synchronous parallelism**, not a design
mistake. Item 1 buys the result back for one predicate. Adopting the sequential scheme
instead would mean a chunk-serial schedule with chunks ≥128 wide (our maximum rule reach is
64), collapsing available parallelism, deleting the "exactly one writer per output address"
property the entire determinism argument rests on, and making chunk-boundary artifacts
permanent. **That is a rewrite of the engine's core contract, not a change to it. Do not
do it.**
