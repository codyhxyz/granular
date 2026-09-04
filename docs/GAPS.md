# GAPS — one prioritised list, synthesised from three independent audits

Sources: a PRINCIPLES audit (13 principles + 4 rejection tests), a HEURISTICS audit
(32 power-5 entries individually, 42 power-4 titles), a clean-room TPT/Noita
architecture study (`docs/TPT_ARCHITECTURE.md`), and the dispersion implementation
pass (L11/L12, uncommitted in the tree).

Ranked by **visible impact per unit effort**, with the owner's stated priority applied
as a weight: *"water physics ends up really not working right and that's the most
important one."* A gap that makes water read correctly outranks a more elegant gap
that does not.

Deduplicated. Where two or three auditors found the same thing by different routes,
that is recorded as **corroboration**, not as separate gaps — a gap found three ways is
stronger evidence, not three gaps.

---

## Ground truth before anything else

**All three non-negotiables hold on the current working tree.** Two auditors verified
them independently, without coordination, and got bit-identical numbers:

| Non-negotiable | Result | Verified by |
|---|---|---|
| Exact per-step mass conservation | `total_delta=0 stray=0 ok=1` on soup (92% occupancy) at `--verify-every 1`, 400 and 600 steps; zero per-material delta on the reaction-free default scene over 1000 steps | Principles audit, heuristics audit, dispersion pass |
| Bit-identical determinism | `mathash=0x343cbb82af6da3e3 bytehash=0x6af78048ef68195b` across two processes, `--tg 32x8/16x16/8x32/64x4/64x1`, `--halo 16/24/32/64` | Principles audit, heuristics audit (same hashes, separate builds) |
| Sealed vessel | `escaped=0 held=14156 sealed=1 sealed_throughout=1` over 2000 steps | Principles audit, heuristics audit |

Performance: 1.28–1.29 ms/step default, 3.84–4.39 ms/step soup at 2048². **4× to 13×
over PRD criterion 11's 60 steps/s.** That headroom is the most important budgeting
fact in this document: *the remaining budget should go to legibility and feel, not to
more simulation.*

**Nothing below is a correctness gap.** No item on this list threatens conservation,
determinism, or the seal, and each entry states why.

**Repo state.** `GranularCommon.h`, `Materials.h` and `ProposeCommit.metal` are modified
against `49e8f44` (+680/−395) and **uncommitted**. That is the dispersion/L11/L12 work.
The owner's stated bug is *already largely fixed by it* — see G1.

---

## The water story, stated plainly

The complaint was: a water body stands as a vertical wall for 400+ steps, shedding
detached droplets, and the bulk never moves.

The diagnosis in the brief was right about the symptom and incomplete about the cause.
The wall is **not** a distance problem, it is a **rigidity** problem. The face of the
block was already moving at maximum flux — instrumentation at steps 200/201 shows the
entire face pattern translating down by exactly one row, every face cell taking its
diagonal every step. The bottleneck is the **flat top surface**: a plateau of width `W`
can shed at most one cell per step, because the only void on that row reachable by any
of its `W` cells is the one at the end, and equal density forbids every swap. Pure-void
dispersion at any reach cannot touch this — the path is blocked at distance 1.

The mined heuristic ("scan that many cells for the nearest legal landing spot") is
necessary but not sufficient. It was implemented once already in this tree by an earlier
agent and **was a regression against HEAD** (top_max 148 at step 400 vs HEAD's 139;
never reached `level=1` in 1600 steps), because a scan that recognises only *drops*
finds nothing on a floor.

What actually works is two additional lemmas:

- **L11 — support-following scan.** Classify each void cell by what is under it: FLAT
  REST (mover stands on ground), ONE-CELL LIP, DEEP LIP. Walk over rests and one-cell
  lips, **stop dead at the first deep lip**. The target is therefore always either
  ground the mover rests on, or the single cell where that ground ends. Detached
  droplets become structurally impossible. The FLAT REST case *is* the corpus fix.
- **L12 — the sliding layer.** A hop path may cross the mover's **own material id**, but
  only for movers in the free surface (void along −gravity) or the contact layer
  (resting on foreign ground). Both skins are O(perimeter), never O(area), so the
  pressure-locked interior is excluded by two register compares. This is what unlocks
  the plateau. It widens what a hop may **cross** and changes nothing about what it may
  **land on** — the landing cell is still void and still FREE-only, so it is emphatically
  not the lateral chain L3 forbids.

Measured on `--scene tank --size 256`, wall height at steps 40/120/400/800/1600:

| build | 40 | 120 | 400 | 800 | 1600 | true fixed point |
|---|---|---|---|---|---|---|
| `49e8f44` (HEAD) | 153 | 151 | 139 | 119 | 79 | step 2481 |
| earlier uncommitted attempt | 153 | 151 | 148 | 142 | 127 | never (≤1600) |
| **current tree (L11+L12)** | **148** | **136** | **99** | **70** | **51** | **step 1232** |

At step 400 the wall is gone: a broad pool ~100 deep sloping to a 2-row apron. No comb,
no detached sheets, no droplets at any step. `spread=1 level=1`, `period=1 shimmer=0`.

**So the headline bug is fixed and unshipped.** What remains for water is (a) protecting
that fix, (b) three residual defects, and (c) making moving water read as *flowing*
rather than as *reshuffling*. That is what G1–G4 are.

---

## THE LIST

### G1 — Land and defend the dispersion work
**Effort: small (hours). Corroborated by all three audits.**

**Missing.** The fix for the owner's stated bug is sitting in a dirty working tree. Three
kernel files, +680/−395, uncommitted. Alongside it, three statements in the *authoritative*
documents are now false, and the regression harness cannot detect that the tuning record
has already rotted.

Four sub-items, all mechanical:

1. **Commit it.** `Sources/granular/Kernels/{ProposeCommit.metal, GranularCommon.h,
   Materials.h}`. An agent has already once found uncommitted work in this tree, correctly
   distrusted it, verified it, and found it *was* a regression. The next agent will do the
   same to work that is actually good. Minutes.
2. **Correct three falsified statements.** These are not style nits; each has already cost
   an agent a wasted measurement pass, and two auditors flagged the same three independently:
   - `docs/PRINCIPLES.md:59-61` — "*a real angle of repose comes from making only the
     toppling transitions probabilistic … that single p spans 45° to a natural slope.*"
     **Measured false in this repo.** toppleP swept 8/16/32/64/128/255 on `--scene pile`
     gives 26.25/26.44/26.35/26.54/26.44/26.40 degrees — flat to within noise
     (`Materials.h:410-416`). The angle is `arctan(1/D)` where D is the dispersion class,
     an integer rank (`ProposeCommit.metal:294-308`). The mined corpus was *more careful
     than the distillation*: the source heuristic is "Angle of Repose Is a Slide
     Probability **(OR A CRITICAL SLOPE)**" and §6 dropped the parenthetical — which is
     exactly the branch the engine needed. Two agents have independently rediscovered this
     and written it up separately in the LAVA and OIL rows.
   - `Sources/GranularShaderTypes/include/GranularShaderTypes.h:33-36` — "*regB … Nothing
     in the engine reads it yet.*" False since the decay rows shipped; `pc_age`
     (`ProposeCommit.metal:518-537`) reads and writes it every step. This is in the frozen
     contract header that every other file includes.
   - Same file, ~L158-165 — lateralP documented as expressing dispersion "*as a
     probability, not as a multi-cell hop*". The shipped kernel is a multi-cell hop.
   - Lower priority, same commit if cheap: §3 no longer describes the evaluator (the rung
     bits are permission flags; a two-sided scan plus RULE 3 decides moves, and §3's
     worked example is wrong about the shipped table — SAND owns the lateral rungs).
     §11's "strictly one-cell-per-step" is false by a factor of 64.
3. **Add behavioural tolerances to `scenes-regress.sh`.** It currently asserts only
   conservation, determinism and the seal, and explicitly reports behavioural targets "as
   NUMBERS, not pass-fail". Assert at minimum: `total_delta=0` on soup at
   `--verify-every 1`; tank `level=1` and a fixed point by a step bound; pile repose within
   a band; and the AC7 counts below.
4. **Re-fit the stale AC7 numbers.** Measured on the current tree with the file's own
   protocol (`--verify --scene lavawater --size 256 --seed 7 --steps 12000 --verify-every 5`):
   terminal lava **818**, steam peak **178**. `Materials.h:616-624` records, for that exact
   command, terminal lava 449–514 and steam peak 429–470. **+60% surviving lava, −60% peak
   steam.** Cause is the documented coupling at `Materials.h:157-176` — mobility suppresses
   reactions, and the dispersion rewrite made lava mobile. Every `fitted:AC7` annotation in
   the file is currently false, and the headline claim ("*657 at 25s, 657 at 50s, 657 at
   100s … 40% of the lava surviving as a crusted persistent hazard*") does not describe the
   shipped build.

**Status after PRD_PARITY item 2.** Sub-item 3 is now stronger than asked: `nonneg.sh`
runs the STRONG conservation test (per-material `min == max` across every step, all
eleven scenes, with three positive controls) and `scenes-regress.sh` asserts the
*path* of the tank collapse (`SLOPE` at step 80: `wedge` ≥ 60, which reads 3 on the
ad1935f kernel and 193 on P1). Sub-item 4 was re-fitted a second time after interior
mobility: terminal lava 835, steam peak 182, stopped by step 1165 — recorded in
`Materials.h` next to the protocol, and the lavawater bands re-centred in the same
commit.

**Violates.** PRINCIPLES §12 (every value is a rank/ratio/fitted — half the annotations
now describe a value rather than select it); heuristic #1 "Dragon principle: freeze the
instruction set" (power 5) — the frozen contract now contains two statements false about
the shipped engine; and the brief's own named failure mode, *good research mined and then
not applied*.

**Visibly costs.** The lavawater scene behaves 60% differently from what the tuning record
says, and nobody sanctioned that. Every future kernel change silently rots the tuning
record the same way, because the harness is structurally incapable of noticing.

**Unlocks.** A trustworthy baseline. Everything below is measured against it.

---

### G2 — Nobody has ever watched this run
**Effort: small (one hour of a human's attention). Corroborated: heuristics audit; implied by both others.**

**Missing.** `docs/BUILD_ORDER.md:71-88` makes "*Run the window. Have a human watch it*"
Phase-1 item 2, calls it "*the single largest unknown in the project*", says "*nothing
downstream is trustworthy without it*", and defines done as "*a person has watched sand
pour for sixty seconds and written down, in order, the three things that look worst.*"
The project has since executed steps 4 through 8. There is **not one recorded human
observation** in 2454 lines of kernel and data commentary. `FINDINGS.md:146` — "*Nobody has
ever looked at this running*" — has never been struck out.

**Violates.** Heuristics #27 "Legibility beats fidelity", #28 "The screen is the
explanation", #30 "Fidelity is not the target; 'reads as' is the target" — all power 5,
all saying the same thing, all unapplied.

**Visibly costs.** The owner's water bug was found by an ASCII dump 400+ steps in. That is
exactly the class of defect sixty seconds of watching surfaces. Every remaining aesthetic
defect — the L12 aeration, the chainDepth seam, the bulk descent rate, corner fraying — is
currently ranked by *argument*, so the ordering of G3–G8 is guesswork.

**Unlocks.** The right to have an opinion about anything aesthetic. Concretely: it decides
whether the transient aeration (G6) or the interior lock (D1) is what a viewer actually
notices, which is the single most expensive open question on this list — D1 is a subsystem
and G6 is an afternoon.

**Do this before G3.** Specifically: paint a tall water column and break it; pour sand;
light an oil pool. Sixty seconds each. Write the three worst things per scene, in order,
into `FINDINGS.md`.

---

### G3 — Water has no momentum: it reshuffles, it does not flow
**Effort: small (3 flag bits + one term in rung ordering). Corroborated: TPT study, heuristics audit, principles audit.**

**Missing.** Continuity of motion. A cell's chosen direction this step is nearly
independent of its direction last step. There is exactly one bit of memory — `GR_F_FLOW`,
the last lateral spread direction (`GranularCommon.h:194`, set at `ProposeCommit.metal:1230-1236,
1368-1370`) — used only as RULE 3's tiebreak. Seven of the eight flag bits are unused.

**The fix, from the TPT study (§ system 2), which calls it the largest feel-per-byte item
in the document.** Generalise FLOW to **3 bits holding the last-taken rung**, and bias the
ladder toward repeating it. Cost: 3 flag bits, one term in the rung ordering, no new
field, no new pass, no new kernel branch (it is a ladder-ordering term, so PRD criterion
14 is untouched).

**Safety, which is why this is small and not large.** Conservation is untouched:
reordering rungs changes *which* permutation you get, not *whether* it is one. Determinism
is untouched *provided* the bits are read from the **source cell's own state at time t**
and never from anything mutated mid-pass — which is precisely what L1 already demands
("a strict total order evaluated identically by both threads"). The sealed vessel is safe
by construction: containment lives in `pc_can_enter`, not in the ladder, and a bias only
touches what a mover **tries first**, never what it may **land on**.

**Violates.** Heuristics #12 "Cells with velocity" and #23 "Above one cell per step, leave
the automaton" (both power 5) — we paid §11's structural price for the multi-cell hop and
collected none of the momentum return. The corpus's engine half has been mined out; this
is the cheapest unmined item in it.

**Visibly costs.** Water spreading from a break currently dithers left/right cell by cell
instead of running as a front. A surge has no direction. This is the difference between
"the cells are individually taking correct moves" (true today) and "that is water moving"
(not yet). After dispersion, this is the largest remaining *feel* defect in water and it
costs three bits.

**Unlocks.** Directional surge fronts; a coherent leading edge; a place to hang the
sub-cell speed accumulator later (G8/D2). Also makes the left/right asymmetry probe
meaningful — REPOSE currently reports left 26.17° vs right 26.03° and nothing asserts on it.

**Start at.** `ProposeCommit.metal` RULE 3 (the productivity → distance → FLOW tiebreak,
~L916-923), and the FLOW write sites at 1230-1236 / 1358-1370.

---

### G4 — Every liquid travels at the same speed; and the reach is a scene constant
**Effort: small (one column in a free `_pad` byte, plus one uniform). Corroborated: heuristics audit, principles audit, dispersion pass.**

**Missing.** Two things that are really one thing:

1. **A per-material travel distance.** `GR_HOP_JUMP` is a global compile-time `64`
   (`GranularCommon.h:148`). Water, oil and lava all move at the same maximum lateral
   speed per step. The only thing distinguishing them on screen is settled angle
   (0.22° / 3.58° / 26.57°) — a shape you must wait seconds for, not a motion you can see
   in a glance. `Materials.h:556-560` names the miss itself: "*THE REMAINING LEVER IS A
   LADDER COLUMN, NOT A PROBABILITY: a per-material JUMP (oil hops 4 cells where water
   hops 64) would separate them by the factor the viscosity rank actually claims.*"
   `GRMaterial` has a free `_pad` byte.
2. **The reach as a uniform.** The dispersion ladder tops out at 256, "*the only number in
   this kernel sized against a SCENE rather than derived*" (`ProposeCommit.metal:413-416`).
   A basin wider than 256 columns settles into a ramp of one cell per 256 — which at the
   shipped 2048² default is every large body.

**Violates.** Heuristic #19 "A new verb is one new column, never N² new cases" (power 5) —
applied twice already and well (the dispersion class, the tag classes) and skipped here.
PRINCIPLES rejection test 1 "*if the evidence is a number, it doesn't ship*": OIL's
lateralP=128 is a knob the repo has **already proved nobody can see** —
`Materials.h:507-508` "*THE TARGET IS 'OIL VISIBLY LAGS WATER', AND IT IS NOT MET*";
`Materials.h:536-538` "*Monotone, and USELESS … Nobody will see 7 seconds of difference in
a fluid that takes 20 to arrive*"; `Materials.h:566-567` "*The byte is visible in the
window and nowhere else.*" §12 says delete such a knob rather than tune it; it was tuned
and kept. PRINCIPLES §12 also: `GR_HOP_JUMP`, the disp ladder `{0,1,2,4,8,16,64,256}` and
`chainDepth=16` are unannotated behaviour-deciding integers living in kernel headers,
where the value discipline never followed them.

**Visibly costs.** A viscosity rank that exists in the data (water 1 mPa·s < oil ~50 <
lava ~10⁵) is invisible in the product. Oil pours like water. Lava pours like water. On
scenes wider than 256 cells, water never levels — it ramps.

**Unlocks.** Oil visibly lagging water — a stated, currently unmet acceptance target — and
the honest deletion of oil's lateralP. Makes water read as water *by contrast*, which is
half of what "reads as water" means. Also removes the last scene-sized constant in the
kernel.

**Start at.** `GranularCommon.h:148` (`GR_HOP_JUMP`), `GranularCommon.h:326-331`
(`gr_disp`), `Sources/GranularShaderTypes/include/GranularShaderTypes.h` (`GRMaterial._pad`),
`Options.swift` for the host-side uniform.

---

### G5 — regB is a live channel that nothing renders
**Effort: small (one line in the fragment path; the helper is already written). Corroborated: principles audit and heuristics audit, independently, both as their sharpest finding.**

**Missing.** `Render.metal:84-96` `gr_cell_colour()` reads exactly two inputs:
`gMaterials[m].rgb` and `gr_regA(b)`. It never reads `gr_regB` or `gr_flags`. regB is a
live 0..255 per-cell age written every step by `pc_age` (`ProposeCommit.metal:518-537`)
and it decides three material transitions: FIRE→SMOKE at 24, STEAM→WATER at 96,
SMOKE→EMPTY at 160 (`Materials.h:1025-1079`).

`gr_lifetime()` was written **specifically for this** —
`GranularCommon.h:441-445`, docstring: "*Exposed so the RENDER pass can shade a cell by
regB/lifetime — PRINCIPLES 1 requires the fuel channel to be visible, and this is the one
number it needs.*" Verified this session: `grep -rn gr_lifetime Sources/` returns **one
hit, its own definition. Zero callers.** The fix is already written and unwired.

**Violates.** PRINCIPLES §1 "The screen is the explanation" — whose operative clause
literally says adding a fuel channel obliges showing burning cells getting darker *in the
same commit*, and the commit that added regB shipped without it. Heuristics #31 "Invisible
state does not exist", #27, #28, #30 — four power-5 entries, one gap.

**Visibly costs.** A flame at age 1 and a flame at age 23 are the same pixel. PRD criterion
8 — "fire has a budget and dies out", the entire point of the decay-row mechanism — reads
on screen as flames blinking off at random. The evidence for criterion 8 is a count in a
log line, which is exactly the failure mode §1's operative names ("*a rule whose effect is
real but unwatchable has NEGATIVE value*").

**Unlocks.** The cheapest legibility win in the repo, and the precedent that a state
channel ships with its visual. Note the tension worth writing down: the engine satisfies
the CellPond reading of "all state visible **in the cell**" perfectly and fails the Noita
reading of "visible **on the screen**" completely.

**Start at.** `Render.metal:84-96`; call `gr_lifetime(m)` and modulate value/alpha by
`gr_regB(b) / lifetime` when lifetime > 0.

---

## THE LINE

**Above the line: G1, G2, G3, G4, G5.** Four are small; G1 is small-to-medium and mostly
mechanical. Together they are one implementation pass. Three of the five (G1, G3, G4) are
water; G2 is the instrument that ranks the water work; G5 is the one non-water item that
earns its place purely on cost — it is a one-line call to a function already written for it.

**Order:** G1 first (minutes, and it protects the fix). G2 second (it re-ranks everything
after it, and it must happen before anyone spends a day on D1). Then G3, G4, G5 in any
order — they touch disjoint code.

**Why everything below waits.** The engine half of the mined corpus has been mined out and
applied to an unusually high standard: one evaluator, zero material-id branches (verified
by grep — the single hit is the comment asserting there are none), transported/authored
discipline proved exactly-once over a bijection, update order deliberately destroyed and
deliberately re-supplied in five named places, symmetry as an operator in exactly one
function. The remaining engine items are all **large subsystems** (a coarse field, a
particle layer, dirty rects) whose payoff cannot be ranked against each other until G2
supplies an eye. Shipping five small things that are each individually verifiable beats
starting one large thing whose priority is currently a guess — and starting a large thing
is how the last round of good research ended up mined and unapplied.

---

## DEFERRED, with reasoning

**D1 — RESOLVED (PRD_PARITY P1): the locked interior was NOT a pressure problem.**
Closed. The diagnosis above was right about the symptom — a cell buried inside a body had
no legal move, so bulk collapse ran at perimeter speed and a dam break's face stayed dead
vertical (column 31–34 of 86 across all 15 dumped rows at step 400, `spread=106 level=0`)
— and wrong about the cure. It was never a pressure problem. The gate that excluded the
interior was L12's `slider = !loaded || onGround`, which admits exactly two one-cell-thick
skins; `loaded` is true for every row but the top and `onGround` false for every row but
the bottom, so ~98% of a ~100-row body never entered `pc_disperse` at all. The kernel
header had already conceded the gate was not needed for soundness. The fix is an authored
one-bit `interiorMobile` column on `GRMaterial`, set for WATER alone, OR'd into that gate:
what a hop may CROSS changes, what it may LAND ON (void only, L10) does not, so L8–L11 and
the seal are untouched. Measured, `--scene tank --size 256`: spread@400 106 → 1,
level@400 0 → 1, quiesced_at 1299 → 211 with period=1 shimmer=0 kept; step 80 shows a
monotonic wedge (right edge per row 20, 32, 34, 35, 36, 37, 39, 40, 42, 43, 51, then the
wall). `pile` repose and `tankoil` spread are bit-identical to before. Powders and gases
keep the skin gate on purpose: the BCRE two-phase model has a granular medium flowing in a
thin rolling layer over a static bulk, so perimeter-speed collapse is what sand *should*
do, and a plume is not a packed body. **The pressure-field design that used to live here
is still the right shape for a different want** — "the scene feels like it has a medium
in it": wind, explosions, displacement — and the TPT study's caution stands: TPT liquids
generate **no** hydrostatic pressure, do not level via pressure, and its opt-in
equalisation mode is developer-described as "very very laggy" and shipped a mass bug.
If that want ever arrives, file it as its own item; do not resurrect it under this one.

**That want arrived and SHIPPED as its own item (PRD_PARITY P6): `Kernels/Field.metal`.**
A 4:1 fixed-point coarse pressure/velocity field, advected once and relaxed once per step,
sourced from the `GR_K_REACT` intent bytes, coupled out as a quantised **sign per axis with
a deadband** into the dispersion branch plus one against-gravity rung above a threshold.
+0.242 ms on `soup` (260 → 245 steps/s at 2048²). Read that file's header before assuming
anything about it, and in particular: **it does not level water, it contains no hydrostatic
term, and a settled pond has a field of exactly zero.** `tank`, `default`, `pile`,
`tankoil`, `layers` and `vessel` are bit-identical to the pre-medium engine over 601 VERIFY
lines at two seeds, because no reaction row can fire in them, so their field never leaves
zero — which is asserted as three bands in `scenes-regress.sh`, not merely argued here.

**D2 — Ballistic particle layer (splash, ejecta, arcs). Effort: large.** PRINCIPLES §11
and heuristics #12/#23 (power 5). No splash requirement exists yet and the cell format does
not foreclose it. Correct shape when wanted: a separate fixed-capacity buffer beside the
CA, cells eject on threshold, swept collision against the occupancy grid (our grid is
already the perfect acceleration structure), reinsert into the first free cell; conserving
because eject/reinsert are matched, deterministic if compacted by a stable index-ordered
scan. Build last.

**D3 — Transient aeration from L12 sliders, and the chainDepth seam. Effort: small.
DOWNGRADED after P1.** A slider leaves a one-step hole inside its own body that the
straight rung fills next step. This was measured at ~20% voids inside the tank around
step 100 when only the two skins could slide; with WATER interior-mobile the body fills
solid and reaches its level fixed point at step 211 instead of 1299, so the window in
which the aeration is visible is about six times shorter. At step 80 in the 256 tank the
dump shows a single row with three one-to-two-cell gaps in the collapsing toe and none
elsewhere. Separately, columns taller than `chainDepth=16` do not move their top portion on
the first step, opening a one-row gap that closes the following step (FINDINGS defect 6) —
present in every ordinary scene at 2048². Both remain one-frame artifacts whose visible
severity is unknown; both are still exactly what G2 exists to rank, and the shortened window
means this is unlikely to be the worst thing on screen. Cheap first experiment, unchanged:
raise `--chain-depth` and measure whether anything changes.

**D4 — HUD shows no world state; no reaction-graph picture. Effort: small.**
`WindowMode.swift:389-397` shows seven fields, all engine telemetry, zero world state. No
material-under-cursor readout. No per-material counts on screen even though `Verify.swift`
already computes them headlessly. And there is no generated view of the 12 reaction rows
anywhere — the graph exists only as 230 lines of prose, which is why the unexercised
(LAVA, FLAMMABLE) row pair was only discovered by sweeping and getting bit-identical runs.
Cheap and worth doing right after the water pass; deferred now only because it is not water.

**D5 — Publish the 42 power-4 heuristic statements. Effort: small.**
`docs/heuristics.html` ships full text for the 32 power-5 entries; the 42 rated 4 appear as
**titles only**, inside collapsed `<details class="more">` blocks. The heuristic that
predicted this exact water bug, verbatim, was one of those 42 — a reader of the page could
not act on it. The page's "98 mined" headline conceals that only 32 are legible. This is
the cheapest possible insurance against the next miss of exactly this kind.

**D6 — Catalogue and table-shape gaps. Effort: medium each, none visible.**
Grouped because none changes a pixel: SAND and STONE have zero reaction edges (§4 would
reject the flagship powder; its real edges are density edges, which the principle doesn't
count — the principle needs fixing more than the material does). `GR_TAG_DOUSING` has
exactly one member, so four rows are raw WATER pairs in a tag costume (§8 budgets attention
on ~10 tags; we have one working tag). No `ctype`-shaped pointer slot, so no reaction output
can be computed from an input. No hardness column, so nothing can "open a path". No material
inheritance. Walls are a STONE row rather than a permeability bit-vector — note the sealed-
vessel non-negotiable currently rests on a table-authoring convention ("no row may name
STONE") rather than on a structural property, which is a weaker guarantee than it looks.
`pc_age` authors as well as transports, so §7's three-way distinction is comment-only and one
comment is already false (`ProposeCommit.metal:1371` is labelled TRANSPORTED and destroys
matter). SMOKE fails all three limbs of rejection test 3 and was swept three times anyway.
The 20–30 named behaviours corpus (`BUILD_ORDER` step 4) was never written, which is why six
knobs and one reaction-row pair have no instrument. `L` (metres/cell) and `T` (seconds/
sub-step) were never declared, so no value in the table is fitted against a physical target.

**D7 — Dirty rectangles / chunking. Effort: medium–large.** Cost proportional to activity
rather than area. Deferred on measurement: we have 4–13× headroom against the requirement,
and the required dilation by the maximum rule reach (64 cells) makes the win weak on exactly
the dense liquid scenes where we'd want it. When built, the non-negotiable rule belongs in
the kernel header: the active set must be a **conservative superset** derived from
**immutable prior state**, or determinism starts depending on the dirty rect — the same class
of bug this repo already had once with the absolute-coordinate hash.

**D8 — Two mobile materials of different density, packed with no void, never reach a
fixed point. Effort: unknown; it is an ENGINE question. Filed by PRD_PARITY P3.**
Measured, `--verify --scene oilfire --size 256 --seed 7 --steps 12000 --verify-every 1`:
before P3 that scene reached a byte-exact fixed point at **step 629** (a residue of oil on a
stone floor in an otherwise empty box). After P3 the box ends **packed** — 31894 ash and 656
oil, no void anywhere — and it **never quiesces in 12000 steps** on either hash, while every
material COUNT is frozen from step ~800. A 1:1 region dump at steps 5000/5001/5002 shows what
moves: a single row at the ash/oil interface in which scattered ash grains swap one or two
columns sideways, forever. Ash is denser than oil so the swap is legal every step, and the
pair never finishes sorting.

**This is a pre-existing class, not a P3 defect, and that was checked rather than assumed:**
`soup` and `mixed` never quiesce on the PRE-P3 binary either, over the same 12000 steps. P3
did not create the shimmer; it moved `oilfire` from the quiescing set into the non-quiescing
one, because a burnt-out chamber now contains two mobile materials instead of one.

Why RULE 1 does not already cover it: RULE 1 refuses a lateral move that is not *worth
something*, and it is stated over **void** — the case it was written for is the tank's partial
monolayer, where a cell exchanges with a void at the same height. Here the exchange is a
**density SWAP with another material**, which RULE 1 never looks at. The fix, if one is
wanted, is the same shape one rung up: a same-height swap that does not reduce the number of
density inversions is a no-op for the profile and should be refused. That is a kernel rule
change with a conservation argument attached, which is why it is filed here and not done in a
data-only pass.

Cost of leaving it: no conservation, determinism or seal exposure — counts are frozen and
every determinism check passes. It costs the *fixed point*, so any future band of the form
"scene X quiesces" cannot be written for a packed multi-material scene.

---

**D9 — CLOSED. `oilfire`'s "the smoke is exactly the oil's silhouette" was a SCENE
problem, and the scene was fixed. Filed by PRD_PARITY P5, closed by the P5 repair.**

**THE FINDING, unchanged.** PRD_PARITY item 5 gives `oilfire` at step 220 as its worse
example: "the smoke region is 100% smoke in EXACTLY THE SILHOUETTE of the oil it
replaced, so combustion looks like a recolour operation rather than a fire". P5 landed
the `wander` column and re-fitted the gas dispersion class, and `oilfire` was
BIT-IDENTICAL under it — counts, mathash and bytehash on every step of 3000.

That was never a failure of the mechanism; it was arithmetic. The chamber interior was
**175 x 186 = 32550 cells** and the oil pool **32534 of them**: 99.95 % fuel. Combustion
is 1:1 and conserves matter exactly (PRD_PARITY item 3's whole point), the box is sealed,
so at the moment the last oil burned there were ~32500 smoke cells in a 32550-cell box. A
gas in a box that full never has a free straight rung, never has a free lateral, and
therefore never reaches ANY of the ladder machinery — `wander`, the dispersion class, the
momentum bits or the diagonals. PLUME read `fill=0.9921 span_fill=0.9937 widest_row=175`
at step 220 both before and after.

**THE REMEDY WAS (a), HEADROOM, AND IT IS DONE.** `Scene.swift`'s `oilfire` now puts the
pool in the bottom **quarter** of the chamber — 8050 cells with three times that in free
space above it — and the ratio is stated before the picture is looked at: combustion is
1:1, the smoke lifetime outlasts the burn, so the densest the chamber can get is
P / (P + H), and H = 3P bounds that at 0.25. Swept over H = 5P / 3P / 2P the reading moves
monotonically (span_fill 0.3443 / 0.4057 / 0.4635), and 3P is the value that also keeps
the fire front large enough for this scene to remain the fitting instrument for items 3
and 4.

    PLUME material=smoke step=220        full box        headroom
      fill                                0.9921          0.2478
      span_fill                           0.9937          0.4057
      widest_row                             175              93
      med_row                                175              44

**THE IGNITION STORY HAD TO CHANGE WITH IT AND DID NOT COST A NUMBER.** The full box lit
because FIRE was the stuck partner, packed against the lid with every rung refused. An
ignition block resting on an open pool rises away and never probes. What lights the pool
now is the OTHER half of the same contact pair — a surface oil cell IS stuck (own material
below and to both sides; `up` is not a rung for a faller), so it probes every step and the
clustering column turns two or three FIRE neighbours into certainty. The pool burns 8050 →
1 either way. Materials.h's pairing rule is what made this a scene edit rather than a
table edit.

**THE OLD GEOMETRY IS NOT LOST, IT IS A CONTROL.** `GR_OILFIRE_FULL=1` reconstructs it at
scene-construction time and is bit-identical to f05408c on all 601 VERIFY lines of a
600-step `--verify-every 1` run at seeds 1 and 7. `scenes-regress.sh` runs it every time
and asserts all four PLUME bands FAIL on it. Every `oilfire` sweep recorded in Materials.h
is therefore still reproducible verbatim, which is why those notes were tagged rather than
deleted.

**WHAT IT COST.** Ten `oilfire` bands re-fitted in `scenes-regress.sh`, all of them by the
same arithmetic (a quarter of the fuel): empty@400 30860 → 55344 (still a POINT band),
ash@400, fire peak 600..1700 → 120..600 (measured 241), smoke peak, oil consumed, front
largest 80..2000 → 25..2000 (measured 60). As FRACTIONS of the pool the front is unchanged
— 2.8 % before, 3.0 % after — and the clustering positive control was re-run on the new
pool rather than carried over: largest 8 and adj_frac 0.6316 with clustering back to 0,
against the shipped 60 and 0.7386.

---

## What this list is not

It is not comprehensive. The three audits between them raised roughly forty findings; this
document promotes five and files the rest. That is deliberate. The failure mode being
corrected is *good research mined and then not applied*, and the cure for that is a short
list somebody finishes — not a long one somebody admires.
