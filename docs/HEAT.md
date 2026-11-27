# HEAT — per-cell temperature, and the format change it needed

Status: **steps 1–3 shipped on branch `heat`; steps 4–5 open.** Every number below was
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

The cell grid is **bit-identical to the pre-heat engine** on all 11 scenes at
`--verify-every 1`, and `nonneg.sh`, `scenes-regress.sh` and `--paint-test` pass. Nothing
reads temperature yet except diffusion itself, so this is guaranteed by construction and
checked anyway.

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

## What is left

**Step 4 — transitions, in commit.** `pc_emit` already has the diffused time-t temperature
of the arriving matter in a register, which is exactly the input a transition needs.
Columns `highT → highTo` and `lowT → lowTo` with a gap between them (hysteresis), evaluated
from time-t state so both threads of a move agree (L1). Optionally a `regA`-decorrelated
probability so a boundary advances as a front instead of flickering (TPT issue #998 is
exactly that flicker). A transition changes material and keeps T, so heat stays conserved
and the STRONG per-material min==max test is what catches the symmetric create/destroy
hazard of A.1.5.

**Product temperature for exothermic reactions.** Today a reaction product keeps its
reactant's T, so oil that ignites becomes fire at 295 K. The rule to add is "a reaction
product is authored at no less than its own `init`" — heat is *created* by combustion, and
that is the point; only diffusion has to conserve.

**Step 5 — content and instruments.** ICE and a metal from the freed slots; a heat view
mode; a `thermal` verify scene (a metal bar dipped in lava whose glow front travels; an ice
front that stalls at the radius where influx balances loss). No current scene has a
thermal phase boundary, so the STRONG test cannot see the A.1.5 hazard until that scene
exists. Fit the `conduct` column against it: today's values are diffusivity *ranks* times a
guessed scale, recorded as unfitted in `Materials.h`. Leave the existing lava/water contact
rows alone until then, so the regression bands do not all move at once.

**Before merge:** re-measure the soup floor on a quiet machine.
