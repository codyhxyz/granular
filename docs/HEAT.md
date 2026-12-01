# HEAT — per-cell temperature, and the format change it needed

Status: **steps 1–5 shipped on branch `heat`.** Every number below was
measured by an interleaved A/B against the previous step's binary in the same session.
That was a requirement, not a choice: the machine was under GPU contention from other
apps throughout (`default` ran at 357 steps/s against a documented 721), so absolute
figures from this session are not comparable with any earlier document, and none are
quoted here.

Read with: `TPT_ARCHITECTURE.md` addendum A.1 (why per-cell heat, and the hazards),
`TPT_EFFICIENCY.md` §3.1 (what TPT's heat does, and what we take from it), and
`ELEMENTS.md` §0 (why the "format change" was mostly not needed).

## Why this was one project, not two

"Format change" and "heat" turned out to be the same piece of work:

- **More than 16 materials needed no cell-format change.** The material byte is a full
  byte. 16 was a table-size constant; the real ceiling is **32**, set by two
  one-bit-per-material `uint` masks (`gr_blocker_accept`, `gr_static_mask`). Going past 32
  is a structural change to those masks; nothing on the roadmap needs it.
- **"Spare per-cell bytes" means a second plane.** The cell has one free bit. Every prior
  analysis rejected widening it or stealing `regA`. Heat is the first user of a parallel
  plane, so the plane *is* the format change.

## What shipped

| step | what | gate | cost (A/B, 2048²) |
|---|---|---|---|
| 1 | `GR_MAT_MAX` 16 → 32, static_asserts on both masks | cells bit-identical, 8 scenes × 600 steps | soup 0.998×, default 0.998× |
| 2 | temperature plane (uint16, 1/8 K), transported by commit | per-cell transport proof, below | soup 0.998×, default 1.040×, tank 1.046× |
| 3 | diffusion, fused into commit | exact conservation, below | soup 1.090×, default 1.038×, tank 1.011× over step 2 |
| 4 | transitions + reaction-product floor, in `pc_emit` | exact sum *through* phase changes; mass families | commit pass 0.94–1.03× over step 3 on default/tank (4 interleaved medians): below the noise floor; soup not comparable (its lava now crusts) |
| 5 | ICE, METAL, `--scene thermal`, heat view (`v`) | scenes-regress `thermal` section | — (content) |

Through step 3 the cell grid was **bit-identical to the pre-heat engine** on all 11
scenes at `--verify-every 1`: nothing read temperature except diffusion. Step 4 is the
first step that lets temperature change matter, so from there the inert scenes (`default`,
`pile`, `tank`, `tankoil`, `vessel`, `layers`, everything at 295 K) are still
bit-identical and the hot ones are **not, on purpose** — see "What step 4 changed" below.

### Step 0, and why it was skipped

ROADMAP §0 named a `field_reduce` early-out as the way to recover `soup`'s headroom before
adding per-cell cost. **That early-out cannot help `soup`**: `soup` has live reactions every
step, so its field always has a source and the skip would never fire. It would also need a
source detector of its own, because the reduction *is* what detects sources. It remains a
valid optimisation for inert scenes. The soup floor (240 steps/s) could not be re-measured
on a loaded machine; **re-measure it quiet before merging**, against the cumulative heat
cost of ~+9% on soup.

## Design, and the reason for each choice

**A separate `gThermal` table, not new `GRMaterial` columns.** `gMaterials` rows are
positional initialisers; a new trailing column zero-fills silently, i.e. authors every
existing material at 0 K.

**16 bits, not 8.** Eight bits is enough for threshold tests and a colour ramp, but too
coarse for diffusion: small neighbour differences truncate to zero and gradients stall.

**Transport: one write site, `pc_emit(cell, from)`.** Every output of commit comes from
exactly one place: the winner `w`, the swap partner `di`, the cell itself, or a newly
created void. Temperature is taken from the same `from`. A void output is forced to
ambient (the void is vacuum: holds no heat, conducts none), keyed on the *output* material
so no branch has to remember it. No mixing on a move: TPT's PIPE averaged what it carried
and became the game's second-best conductor by accident (`TPT_EFFICIENCY.md` §3.1.5).

**Authoring: one host rule, `Thermal.author`, no fallback.** Scenes and the brush are the
only CPU writers. Both call it. The `init` column comes off the GPU (`palette_dump` block 3);
if that read fails the run fails, because a world authored from a stale table is wrong in a
way nothing later can localise.

**Diffusion: edge fluxes, canonical orientation, stochastic rounding on an edge key.** Each
edge's flux is evaluated from its low endpoint's side; the other endpoint computes the
identical expression and negates it, so matter-to-matter edges cancel exactly. A small
flux would truncate to zero and stall fronts, so the remainder rounds up with probability
rem/DEN, keyed on (low cell, axis, step); both endpoints roll the same bit, so it stays
exactly antisymmetric. That is TPT's "conduction happens with a chance set by
conductivity" moved into the least significant bit, where it costs nothing visible, rather
than into *whether* conduction happens (which is what makes TPT's transitions flicker,
issue #998). No float anywhere; the one division is an offset-and-shift so a negative
signed shift never appears.

**Full 4-neighbour flux, not sampling one neighbour.** Sampling saves ALU on a CPU loop.
Here it saves nothing measurable, must still be agreed by both endpoints to conserve, and
adds noise to exactly the fronts heat exists to show.

**Surface exchange is the void row.** A void neighbour sits at ambient and is never updated,
so an edge to it is Newton cooling at exposed surfaces, at the void row's `conduct`, with no
special case. The halo is insulating, so the world boundary leaks nothing and `--halo`
cannot change a bit.

**Fused into commit, because it is bandwidth.** As a separate pass, diffusion cost roughly
the bandwidth floor of re-reading the grid and plane commit had just read: +7.6% soup, +10%
default, +16% tank. Two cheaper fixes were tried and measured first, and **neither was the
bottleneck**: folding the conductance column into registers (0.95× on soup, 1.00× on tank)
and deleting the edge hash entirely (0.93× soup, 1.00× tank). Fusing removes the re-reads:
commit evaluates `th_diffused(from)` — the time-t temperature of the cell whose matter lands
here, after one diffusion step — so a step is "diffuse at time t, then transport", a
conserving map followed by a permutation. **The fusion only pays because commit has one
write site:** with `pc_emit` inlined at each of the eight former write sites, soup cost +13%
over the separate pass. Commit was restructured into `pc_commit_decide` returning
`(cell, from)`, with the write once at the end; the thermal output was bit-identical before
and after the restructure.

**Not modelled yet: heat capacity.** Every cell has the same one, so T itself is conserved.
Per-material capacity makes c·T the conserved quantity and needs the flux divided per
endpoint. Deliberately later.

## Instruments

- `THERMAL` line in `--verify`, every sample: `temphash` (position-keyed, so determinism
  checks cover the plane), `sum` (non-void cells), `range_k`, `void_bad` (must be 0 always),
  `mismatch`.
- **`GR_TEMP_PROBE=1` — the transport proof.** Authors every non-void cell at
  `f(regA)`. `regA` is never rewritten by a kernel and every reaction keeps it, so while
  the plane is transport-only, `temp == f(regA)` must hold for every non-void cell at every
  step, in every scene including `soup`. Step 2: 11 scenes × 601 samples, `mismatch=0`.
  **Positive control:** reading `tsrc[ci]` instead of `tsrc[from]` gives ~12,000 mismatches
  by step 10.
- **`GR_SURFACE=0` — the diffusion conservation proof.** Void edges become insulating.
  With probe temperatures (non-uniform, so diffusion has work to do), the non-void sum must
  be exactly constant wherever no matter becomes void. Step 3: `default`, `tank`, `pile`,
  `layers`, `vessel` × 1001 samples, sum unchanged, while the range narrows from 295–550 K
  to 405–439 K (so it is mixing, not idle). **Positive controls:** with surface exchange on,
  the sum falls and the minimum heads to 295 K; giving the high endpoint its own edge key
  instead of the shared one makes the sum drift within 50 steps.
- Determinism: `temphash` identical across processes, `--tg 8x32 / 64x1`,
  `--halo 32 / 64`.

## Step 4 — transitions and hot products

Both live in `pc_emit`, after diffusion, on the temperature the output cell will hold:

1. **Product floor.** If the output's material differs from its source's at time t, a
   reaction made it this step, and it is written at `max(T, born)`. That predicate is
   exactly "authored by a contact or decay row", so no branch of commit has to report
   it. `born` is non-zero only for FIRE 1300, SMOKE 600, STEAM 373, LAVA 1450: combustion
   and quenching *create* heat. This is the one place heat is not conserved, and it is
   meant not to be.
2. **Transition.** `T > high → highTo`, else `T < low → lowTo`, strict compares so
   0xFFFF / 0 mean "never" with no sentinel branch. It **keeps T**, so diffusion's
   conservation survives a phase change. Never the product floor: water that melted
   from 260 K ice must not jump to anything.

| | high → | low → |
|---|---|---|
| WATER | > 383 K → STEAM | < 271 K → ICE |
| ICE | > 275 K → WATER | — |
| LAVA | — | < 1000 K → STONE |

Hysteresis is in the numbers: 271/275 around 273; 383 against the 373 that contact
steam is born at, so it condenses on its timer. Steam still over 383 K when its timer
runs out re-boils at once — hot steam stays steam, cooled steam rains — with no new row.
STONE has no melt: a lava pool must not dissolve its own vessel.

**No probability on the threshold.** The plan allowed a regA-decorrelated chance so a
boundary advances as a front. It was not needed: T is continuous and conserved, so a
deterministic threshold with a gap already advances cell by cell, and the flicker TPT
issue #998 describes comes from *probabilistic conduction*, which this engine does not
have.

**The lava threshold is a measured choice.** Basalt's solidus is ~1270 K. Without latent
heat a cell crusts the moment its sensible heat is gone, so at 1100 K a lava blob dropped
on ash walled itself off in crust (`lavaash`: 16361 of 18200 ash never reached, 273 lava left).
Swept 1100 / 1000 / 900 / 700:

| lowT | `lavaash` ash left @2500 | lava crusted there | `thermal` crust @3000 |
|---|---|---|---|
| 1100 | 16361 of 18200 | 3219 (273 still lava) | 2486 |
| 1000 | 71 | 10861 | 1496 |
| 900 | 1 | 4527 | 596 |
| 700 | 0 | 470 | 42 |

1000 K keeps "lava melts what is soft" (99.6% of the bed) and keeps a crust you can see.
The gap below the solidus is the stand-in for the latent heat that is not modelled.

### What step 4 changed, and how the harness was re-stated

`scenes-regress.sh` moved on the three scenes with hot matter. Each band was re-stated in
the same commit, with the old and new numbers in the script:

- **`lavawater`** — the quench stone keeps the lava's 1450 K and boils water by
  conduction; all lava eventually crusts. Steam peaks at 1502 (was 136..228), and the
  cycle still **closes exactly** — water back to 18200, steam 0 — at ~28000 steps instead
  of ~12000, because the heat has to leave through the void first. The run is now 32000
  steps.
- **`lavaash`** — the lava count stopped being a pure read of the melt rate once lava
  could crust, so the bands read **ash consumed**, which only the melt row changes. The
  1 s band translates exactly and still passes unchanged.
- **`garden`** — fire born at 1300 K boils some of the water plants grow into; the
  final-plant floor went 600 → 440.

New on both: **mass families**, exact at every sample — lava+stone and water+steam on
`lavawater`, lava+stone+ash on `lavaash`. These are the STRONG test for materials that
react, but only into each other; `total_delta` cannot see one being created while another
is destroyed. The fingerprint (process / `--tg` / `--halo`) now includes the THERMAL line,
so determinism covers the temperature plane on every scene.

## Step 5 — content and the thermal instrument

- **ICE** (id 11, static, authored at 253 K, conduct 55) and **METAL** (id 12, static,
  conduct 200, no reactions, does not melt) took two of the freed slots. They reach the
  brush through `GR_MAT_COUNT` with no host change.
- **`--scene thermal`**: two sealed compartments, lava and water, joined by a metal bar
  through the divider, with an ice block in the water. No contact row can fire, so every
  material change is a transition: water at the bar tip boils, steam rains back, water
  beside the ice freezes and then the ice melts, and the lava crusts.
- **Heat view**, the fourth `v` mode: log blackbody ramp from ambient to 2000 K, cold blue
  below ambient, void drawn as void.

**Gates, `scenes-regress.sh` `thermal` section, with and without surface exchange:**
metal and empty exact; water+ice+steam exact; lava+stone exact; ice both above *and*
below its start (both directions of the boundary are live, so the invariants are not
vacuous); steam and crust both happen; `void_bad` 0. With `GR_SURFACE=0`, the
**temperature sum is exactly constant over 3001 samples through every one of those
transitions.** Positive controls (rebuilt kernels, run by hand): a transition that adds
one unit gives 255 distinct sums in 400 steps; the product floor applied to every cell
instead of only reaction products gives 401. The real kernel gives 1.

## What is left

- **Latent heat and heat capacity.** Both are deliberately absent, so T itself is the
  conserved quantity. With them the conserved quantity becomes c·T + phase enthalpy,
  and the flux has to be divided per endpoint. Ice would then melt slowly at 273 K
  instead of warming straight through, and the lava threshold could move up to the real
  solidus.
- **Fit `conduct`** against `thermal`. The values are still diffusivity ranks times a
  guessed scale, and the void's surface rate (2) sets how long every hot scene takes to
  settle. It is the single most consequential unfitted number added here.
- **Stochastic rounding is unbiased but not monotone.** A cell 1/8 K above four cooler
  neighbours can lose up to four units in one step, so `range_k` can read 294.875 in a
  world whose floor is 295. It is one LSB and harmless to every threshold here, but it is
  why no test asserts a maximum principle.
- **Before merge:** re-measure the soup floor on a quiet machine.
