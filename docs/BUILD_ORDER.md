# Build order

The implementation sequence the frame implies. Companion to `DESIGN_FRAME.md`; read
that first.

**Sequencing rule, stated so it can be argued with:** order by (1) dependency, (2) *cheap
experiments that could invalidate the plan*, then (3) generative payoff — the mechanisms
that unlock the most other behaviour. Performance work is deliberately late, because
`FINDINGS` establishes that performance is not the constraint: propose/commit clears
60 Hz by 7.5× at 4096², and the only measured thing that will erode that is material
count, which step 7 exists to fix.

**Where this actually starts.** A working Metal scaffold with a headless bench and verify
harness. Two conflict-resolution kernels: Margolus (0.139 ms/step, ~16× faster, memory-
bandwidth bound at 92 % of ceiling) and propose/commit (2.22 ms/step at 4096², instruction
bound at 29 % of bandwidth, 66 % of it in `commit_step`). Three materials, hand-branched,
2 bits of material ID with all four values spent. Mass conservation and same-machine
determinism are the strongest results in the spike. Nobody has ever looked at it running.

Four known defects are folded into the ordering below rather than listed separately:
Margolus's missing lateral-passability guard; propose/commit's tie-break hash keyed on
absolute coordinates so results change with `--halo`; settled water never quiescing; and
Margolus's `kRoughness` hardcoded to 0, so it ignores its seed entirely and produces
perfectly crystalline piles — which is the visible symptom that started this.

---

## Phase 0 — Unblock the record (hours)

### 0. Initial commit; `.gitignore` the build directories

**What.** `git init` is done but there are zero commits. `.build-margolus/` and
`.build-propose-commit/` are 170 MB+ and untracked.

**Why first.** Two reasons and only one is hygiene. The other is that the clean-room
claim currently has **no version-control provenance trail at all**, and the commercial
licensing option depends on that claim. Every hour this stays uncommitted, the
attestation gets more reconstructed and less contemporaneous. Also add a `CLEAN_ROOM.md`
naming the rule and the date.

**Unlocks.** Everything after this is diffable, which is the precondition for the A/B
tests that steps 3 and 7 depend on.

**Done when.** `git log` is non-empty; `git status` is clean; `CLEAN_ROOM.md` exists.

---

### 1. Fix `pc_hash` to key on interior `gid`, not the absolute coordinate

**What.** One line. `pc_hash(u, c.x, c.y)` → `pc_hash(u, gid.x, gid.y)`.

**Why here.** Under the frame this is not a bug fix, it is enforcing Primitive 3: rules
may not name coordinates, and halo thickness has no physical meaning, so it must not
change the result. Currently the same scene and seed at 300 steps and 512² gives three
different hashes at halo 16 / 32 / 64. Every weight introduced from step 7 onward is a
hash of the same key, so **every one of them inherits this bug** if it is not fixed
first. It is also a hard replay hazard: a saved world would not reproduce if the border
were ever retuned.

**Unlocks.** Halo-invariance, which is the last of the six determinism axes. Makes every
subsequent weight trustworthy.

**Done when.** `--verify --scheme propose-commit --size 512 --steps 300 --seed 7` gives
a bit-identical fingerprint at `--halo 16`, `32` and `64`. Add that to the permanent
regression set.

---

## Phase 1 — Look at it, then try to break the plan (days)

### 2. Run the window. Have a human watch it.

**What.** Execute `granular --scale 1 --size 1024`. That is it.

**Why here.** This is the single largest unknown in the project and nothing downstream is
trustworthy without it. The entire render path — `render_vertex`/`render_fragment`, the
zero-copy r8Uint texture view, and a known-fragile weak-delegate fix — is **untested at
runtime**. Every visual claim in `FINDINGS` comes from ASCII dumps and offline PNGs.
More importantly, the frame's own first principle is that the screen is the explanation:
the visual verdict on 45° repose, water shimmer, sub-step strobing and free-fall fraying
cannot be settled from a checksum, and steps 3 and 8 are both aimed at defects whose
severity only a human eye can rank.

**Unlocks.** The right to have an opinion about anything aesthetic. Also: it may reveal
that one of the four known defects is invisible at 1 px/cell and another one is
intolerable, which reorders everything after it.

**Done when.** A person has watched sand pour for sixty seconds and written down, in
order, the three things that look worst. Budget for the render path not working first
try.

---

### 3. THE AFTERNOON EXPERIMENT: measure all three repose knobs

**What.** Three small, independent, throwaway patches to `propose_step`, each measured by
pouring a pile in `--verify` and computing the settled slope:

| | Patch | Frame's prediction |
|---|---|---|
| **(a) weight** | gate the diagonal on `hash(gid, substep, seed) < p` | pile settles **taller and thinner while flowing**, then relaxes to 45° anyway. Slope unchanged at rest; settling time up |
| **(b) conserved variation** | gate the diagonal on the grain's own 5-bit tint vs a threshold | **fixed-point set changes.** Pinning sites, lumpy flanks, mean slope ≥ 45°. Crystalline look gone |
| **(c) configuration** | slide only if `supportCount < N` (count occupied cells among the 3 below + 2 lateral) | **equilibrium slope moves**, and `N` is the knob that sets it |

**Why here — this is the most important item in the list and it comes third for a
reason.** It is cheap (an afternoon), and it is a **falsification test of the frame's
central novel claim**. `DESIGN_FRAME.md` §4 Q4 asserts that a firing probability changes
the transient and not the equilibrium, that only configuration-dependent legality moves
the resting angle, and that radius-1 caps the shallowest slope at 45°. That claim is
derived from Devlin & Schuster (<https://arxiv.org/abs/2008.06341>, who measured
*"elongated piles and longer settling times as the probability to topple decreases"* —
a transient effect) plus the shipped code, where `okDL`/`okDR` is a pure boolean over
five neighbour materials and the hash only breaks ties. **It has not been prototyped.**
If it is wrong, steps 8 and 8b change completely and the corpus in step 4 gets written
against different targets. Find out before committing weeks.

**Unlocks.** A defensible answer to "why are the piles machined pyramids", which is the
question the whole design exercise exists to answer.

**Done when.** Three measured slope numbers and a note on which one moved the resting
angle. Delete the patches; the findings go in the corpus, not the kernel.

---

### 4. Write the measurable corpus

**What.** 20–30 named behaviours in plain English, each with a **numeric acceptance
criterion in physical units**. Not a wishlist — a definition of done for the rule
language and, simultaneously, the tuning instrument. Examples:

```
dry sand rests at 34° ± 3°
a 32-cell slab of sand falls coherent, losing ≤2 cells of edge
a 1 m basin of water levels to within 1 cell in <1 s of world time, and then STOPS
oil floats on water, burns, and the flame front advances 3–5 cells/s along it
fire stops at stone and is extinguished by water with probability 1
one brush of acid opens a walkable hole and then stops
wet sand holds a slope ≥10° steeper than dry sand
a plant grows to a bounded size and stops without an explicit stop condition
an explosion throws debris 2–3 m and it lands within 1 s
lava quenched by water makes stone and steam and the reaction self-limits
```

**Why here.** Two jobs. (i) It freezes the pattern language: every candidate primitive is
judged by which entries it unlocks rather than by taste, with no partial credit. The
Margolus result was the cheap version of this lesson learned the expensive way — "a
falling column decides together" is a pattern unbounded along a ray, which a partitioned
strategy structurally cannot express, and one question against a corpus would have
disqualified Margolus before either kernel was written. Ray patterns, channels and cell
width are the expensive versions still waiting. (ii) **It is the only source of truth for
every dimensional value** (`DESIGN_FRAME.md` §6 class C). Without it, weights have no
units, no calibration procedure, and no way to distinguish a good value from a bad one —
which is precisely the guesswork being complained about.

**Unlocks.** Every value decision from step 7 onward. Also turns `--verify` from a
regression suite into a tuning instrument.

**Done when.** The document exists, every entry has a number, and at least three entries
already fail — otherwise it is describing what you have rather than what you want.

---

### 5. Fix L (metres per cell) and T (seconds per sub-step)

**What.** Two constants, one file, documented, with the derivation written down.

**Why here.** Every class-C conversion in step 4's corpus needs them, and they are
currently absent, which is why "look up the real constant" is inoperable today. T is
**forced, not chosen**: everything moves exactly one cell per sub-step, so terminal
velocity is `L/T` for every material. At L = 5 mm (a 20.5 m world at 4096²) and a
sand-grain terminal velocity of 5 m/s, T = 1 ms/sub-step — and at propose/commit's
measured 7.5 sub-steps per frame, **the world runs at ~45 % of real time.** That is an
uncomfortable derived number and it is better to meet it now than to discover it after
tuning twenty materials. Three honest responses: accept slow motion (the genre does, and
it reads fine), raise L, or add velocity (step 11).

**Unlocks.** Burn durations, flame speeds, dispersion distances, blast radii — every
number with a time or a length in it.

**Done when.** `constants.md` states L, T, the world's physical size, the effective
time dilation, and which of the three responses was chosen.

---

## Phase 2 — The substrate (expensive, and it must be early)

### 6. Decide the cell format and the channel budget

**What.** Widen the cell from 1 byte. Decide *how much*, once, against the corpus.
Currently: 2 bits material (all four values spent — EMPTY/WATER/SAND/WALL), 1 bit FLOW,
5 bits tint. Material #5 costs bit 3, which is the bottom of the tint field, so the
"materials are free" claim is false until this lands.

**Why here.** Channels are how rewrites acquire memory, and they are what make every one
of the project's "structurally unfixable" defects fixable: fuel, acid strength, moisture,
growth budget, settled/free-falling, per-grain mobility. Deferring this means retrofitting
it under twenty materials, and it becomes a **save format** the day saves ship. The cost
falls entirely on the right side of the scheme choice: propose/commit is instruction-bound
at 29 % of bandwidth and pays almost nothing for extra bytes, whereas Margolus at 92 % of
its bandwidth ceiling would take close to a linear slowdown. That asymmetry is a real
argument for the scheme that already won.

**The discipline** (`DESIGN_FRAME.md` §5b): few, meaningful, fixed-width channels; six
questions before each one is real (Store / Mint / Burn / Transport / Coupling / Readout);
and **if a behaviour will not fit in the cell it must occupy more cells, never a side
table** — a side table breaks the byte-multiset conservation check and the
disjoint-ownership argument the determinism proof rests on.

**Unlocks.** Steps 8, 10, and every channel-based mechanic. Also the intra-region
variation from step 3(b).

**Done when.** The format is written down; `--bench` at 4096² is re-measured and the
slowdown is quantified rather than assumed; the per-(material,tint) byte-multiset check
is extended to cover every new channel; `--verify` passes on the full adversarial scene
set.

---

### 7. Build the rule evaluator and the weight column — and A/B it honestly

**What.** Replace hand-written per-material branches with one loop over an ordered rule
table: pattern (relative offsets + property predicates), declared symmetry group, guard,
weight, and a source for every output cell. Add the weight column, evaluated as a hash of
`(interior gid, sub-step, seed)`.

**Why here.** `FINDINGS` recommendation 9 is explicit: divergence in the propose pass
scales with material count, the 2.22 ms figure will not survive twenty hand-branched
materials, and the evaluator **should be designed before the fourth material is added,
not after the twentieth.** This is that step. It also cashes in every structural claim in
the frame at once: one code path regardless of material count, symmetry authored once,
and the sourcing question asked mechanically per output cell.

**The uncomfortable prediction, stated up front so nobody is surprised.** A table
evaluator with property indirection, inside a kernel that is already instruction-bound
with 66 % of its time in `commit_step` doing serial data-dependent uncoalescable gathers,
will **plausibly be slower at three materials than today's branches.** The payoff is that
cost goes *flat* in material count, not down. **A/B it: measure the evaluator and the
hand-branched kernel at 3 materials AND at 12 synthetic materials.** If the evaluator is
not flat, or if its constant is bad enough to break the frame budget, the frame is in
trouble and you need to know that here rather than at material 15.

**Unlocks.** Materials become data. Steps 8–10 all become table edits rather than kernel
edits. And the health metric goes live: **material-ID literals in the movement kernel**
(currently 16 in `ProposeCommit.metal`, 5 in `Margolus.metal`). The target is not zero —
ten of the sixteen are `GR_EMPTY`, and entering vacuum is genuinely a different act from
displacing a mobile cell — **the target is no NEW literals per material added.**

**Done when.** Three materials reproduce the current fingerprint bit-for-bit; the 12-way
A/B is measured and written down; and adding a fourth material is a diff that touches no
`.metal` file.

---

## Phase 3 — Make it look right (the visible payoff)

### 8. Configuration-dependent legality: support count, and column-height lateral

**What.** Two guard changes, both knob (c) from step 3.
- Diagonal slide requires `supportCount < N`, where `N` is a per-material property and
  reads a moisture channel if present.
- Lateral levelling requires the target **column** to be strictly shorter, not the target
  **cell** to be empty.

**Why here — this is the highest generative payoff in the whole list.** It is one
mechanism and it closes four separate items:
1. **Repose angle becomes a settable number.** Per step 3, it is the only knob that moves
   the equilibrium.
2. **Cohesion falls out for free.** Wet sand holding a steeper slope is `N` reading the
   moisture channel; saturated sand at `N = 0` holds a vertical wall. No bespoke case.
3. **Water quiesces.** A dead-flat surface has no shorter column, so no lateral move is
   legal, so it is a fixed point *by construction* — which kills the period-2 (Margolus)
   and period-4 (propose/commit) shimmer that currently runs forever.
4. **Dirty-rect tile skipping becomes worth building.** A surface that never settles keeps
   its tile permanently awake, so the main remaining optimisation buys nothing on
   water-heavy worlds until water quiesces. This reclassifies item 3 from cosmetic to
   *prerequisite*.

**The price, stated honestly.** Column height is not available in a 1-cell neighbourhood.
This costs a bounded lateral scan — the same class of cost as `canFallChain`, which is
already 14 % of propose/commit's step time at depth 16. Budget for it and measure it.

**Also fold in here:** per-grain conserved variation (step 3b) — gate the diagonal on the
grain's own tint bits, transported with the grain by the existing `gr_with_mat`
preserve-TINT behaviour. It is nearly free, it kills the crystalline flanks, and because
the variation is *conserved state rather than resampled noise* it consumes no hash entropy
and is deterministic by construction.

**Done when.** Corpus entries for repose angle, wet-vs-dry slope, and "a basin levels and
then STOPS" all pass; `--verify` shows a settled water surface reaching a genuine fixed
point (mathash and bytehash both stable) rather than cycling.

---

### 8b. Widen the movement stencil to (2 across, 1 down) — ONLY if you need <45°

**What.** Add a shallower move to the probe ladder.

**Why here and why conditional.** With a radius-1 stencil, 45° is the **shallowest
achievable slope**, because a grain can only ever go 1 across per 1 down. Real dry sand
is 28–34° (USBR HYD-299). Step 8 lets you set any angle ≥45°; only this lets you go
below. But it is not free: it needs its own conservation argument (a second source slot
per destination, which `pc_winner`'s five-slot enumeration does not currently model), it
is structurally impossible in Margolus, and it may not be worth it — **decide after step
2, with a human looking at a 45° pile, and after step 8 has made the flanks irregular.**
A lumpy 45° may read fine. A machined 34° would not.

**Done when.** Either the corpus's 34° entry passes, or the entry is amended to 45° with
a written reason.

---

## Phase 4 — Chemistry (where the content is)

### 9. Reactions hosted on blocked moves

**What.** When a proposed move is rejected because the target is occupied, look up
`(mover, blocker)` in the reaction table and fire it. Rows are
`(pattern, symmetry, guard, weight, sourced outputs, conservation clause)` — the same
shape as a movement rule, differing only in that at least one output is AUTHORED.

**Why here.** This is the largest content unlock per unit of work in the project, and it
is nearly free architecturally: **the propose pass already computes every blocked move.**
A blocked match *is* the contact event, so reactions are a table lookup on data the
kernel is already holding — no extra bandwidth on a bandwidth-sensitive kernel, no extra
dispatch, no second grid traversal. It also requires step 7's evaluator to already exist,
which is why it is here and not earlier.

**Unlocks.** Lava + water. Acid. Melting, freezing, condensation, corrosion, staining,
rusting. Every phase transition. Most of the reason to have more than three materials.

**The discipline that must ship with it:** every AUTHORED output gets a conservation
clause, and when the clause does not balance, **the residue material is forced.** Wood is
~98 % mass-unbalanced against ash, so `wood → ash + smoke` is derived rather than chosen.
Same machinery gives you steam from the lava quench and hydrogen from acid-on-metal.

**Done when.** Corpus entries for lava/water (stone + steam, self-limiting crust) and
acid (bounded hole, then stops) pass; the byte-multiset check is extended with a
per-clause assertion so an unbalanced authored write fails the build rather than shipping.

---

### 10. Channels: fuel, strength, moisture, growth budget

**What.** Four channels, each run through the six-question checklist
(`DESIGN_FRAME.md` §5b), each shipping its overlay in the same commit.

**Why here.** Channels are how a rewrite gets a *budget*, and budgets are what stop
rules from being world-eaters. The frame's sharpest safety property lives here: a
destructive channel with **no in-world mint** is finite by construction, so a puddle of
acid dissolves a bounded number of cells and stops regardless of tuning — the genre's
classic "everything ends up as rubble at the bottom of the screen" failure mode prevented
by a schema slot rather than by nerfing numbers.

**Unlocks.** Fire (fuel + burn-into stamp, four rules, no temperature field needed).
Acid (strength, TRANSPORTED-WITH-DECREMENT). Wet sand (moisture, already used by step 8).
Plants (budget, and budget *division* rather than decrement gives branching morphology
for free).

**Done when.** Fire spreads along oil at the corpus's stated cells/second, stops at stone,
is extinguished by water with probability 1, and burns out into ash + smoke. Every channel
has a debug overlay a human can toggle.

---

## Phase 5 — The outside machines (each earns admission separately)

Admission test (`DESIGN_FRAME.md` §7): a behaviour is a **rule** if its information
travels at most a few cells per visible step; a **machine** if it must travel across a
structure within one visible step. Each machine costs a full pass plus its own
conservation and determinism argument.

### 11. Free particles (machine #2)

**What.** A small sparse buffer of cells lifted out of the grid, carrying real velocity
in continuous coordinates, marched along a line, and re-inserted at the last free cell on
impact. Attached to the table by exactly two boundary rewrites: eject `[cell] → [empty]`
plus a spawn, and re-enter `[empty] → [cell]`.

**Why before fields.** It is the single largest missing feature category — `FINDINGS`
item 9 lists "no ballistic motion, no acceleration, no splashes, no ejecta, no explosions,
no thrown material" as one line, and this is one subsystem that buys all of it. Critically
it buys them **without touching the grid's conflict-resolution scheme**: the grid stays
strictly one cell per sub-step, so the mass conservation and determinism arguments — the
strongest results in the whole spike — survive untouched.

**Do not be talked into the alternative.** Multi-cell motion is not expressible in the
three sources. A grain crossing 8 cells is a path traversal with collision, not a
transposition of adjacent cells, and `pc_winner` enumerates exactly five adjacent source
slots with the entire conservation proof written for a 1-cell stencil. Momentum is not
"one more column"; it is a machine.

**Unlocks.** Explosions' throw half (the digging half already came free in step 10 as
blast-with-a-strength-channel: radius = strength ÷ decrement, falloff = the decrement,
shaped charges = an anisotropic pattern). Splashes, sparks, thrown material, and the
rigid-body displacement handoff.

**Open, and the frame does not close it:** particle count, speed, angular distribution and
drag. The interface is clean; the contents are exactly the arbitrary numbers being
complained about. Mitigate with a corpus entry ("a grenade throws debris 2–3 m, landing
within 1 s") and fit.

**Done when.** Re-insertion has a stable deterministic tie-break; total mass across grid +
particle buffer is conserved per step; `--verify` is bit-identical across processes with
particles active.

---

### 12. The heat field (machine #1) — and not before

**What.** A second grid with a diffusion pass. Rules read it in guards and write deltas
into it from their RHS; no rule propagates it.

**Why last of the mechanics.** Fire, ignition, extinguishing and burnout are all bounded
rewrites with a fuel channel and need **zero extra bytes of grid** (step 10). Combustion
needs a *budget*; only melting, freezing, condensation-on-cold and true convection need a
*gradient*. So the field is bought by the behaviours that genuinely require gradients,
not by fire — and that is a scheduling decision derived from the rate test, not a taste
call. It also doubles memory traffic, which matters enormously if Margolus is ever
revived and matters much less for the instruction-bound scheme that won.

**What it retroactively unlocks.** Convection (fire spreading upward faster than
sideways = density reading the heat channel). Smoke that stops rising as it cools.
Pressure-coupled boiling points, once machine #3 exists. All three are two-channel guards
— legal and cheap under Primitive 1, and impossible in any frame that models a material
as a row of coefficients.

**Done when.** The corpus's condensation and melting entries pass, and the field ships
with a thermal overlay in the same commit (channel checklist slot 6 — a state that drifts
invisibly makes the transition it causes read as a glitch).

---

## Phase 6 — Freeze

### 13. Save format, versioned against the shader hash

**What.** Serialise the world. Version it against the exact simulation build.

**Why last, and why this is the deadline that matters.** The moment saves exist, material
IDs, rule semantics, every weight, every threshold, every set membership and the tie-break
behaviour all become a **public API you can never break**. This is the cheapest moment the
project will ever have to make those calls, and every day of saved worlds afterward makes
them more expensive. Prerequisites that must land first, all of them already in this list:
step 1 (halo-invariant hash), step 6 (cell format), step 7 (rule table), and the sub-step
counter persisting across reload — which has **never been exercised**, because no save
format exists.

**Also gate on:** cross-device determinism tested on a second Apple GPU. Same-binary
reproducibility is strongly confirmed and an independently-written single-threaded C
reference reproduces the GPU's mathash *and* bytehash bit-for-bit — good evidence that no
implementation-defined GPU construct is in play, but it is not a cross-GPU test. Version
the world format with the shader hash regardless.

**Done when.** A world round-trips bit-identically through save/load/resume, including
the sub-step counter, at three different halo values.

---

## Not yet — and the reasons

**Margolus's lateral-passability guard.** Two register compares, and it fixes a real
gameplay-visible defect (any 45° container drains completely in under 500 steps). But
under the frame Margolus is a *partitioned* scheduling strategy, and the corpus contains
behaviours whose patterns are unbounded along a ray — falling columns, liquid levelling,
blast digging — which a partitioned strategy structurally cannot express. Its free-fall
striping is therefore not a bug but a property, and it is not fixable inside a 2×2 block.
**Fix the guard only if you want Margolus as a cross-check oracle** (its halo-invariance
and in-place/ping-pong equivalence are the strongest ownership evidence in the harness).
Do not invest in it as a shipping kernel. Note the rule change invalidates every Margolus
performance number.

**Fusing propose and commit (the 66 %).** `commit_step` is the single biggest performance
lever, intent is a pure function of `M_t` so the fusion is bit-exact by construction, and
the existing checksum stream is a free correctness oracle. Do it — but **after step 7**,
when the evaluator has told you what the real per-material cost curve looks like.
Optimising the wrong kernel shape is the expensive mistake here, and there are 7.5×
headroom to spend in the meantime.

**Dirty-rect / tile skipping.** Gated on step 8. It is the *only* remaining lever for
Margolus (92 % of bandwidth ceiling) and cuts instructions as well as bytes for
propose/commit, but water that never settles keeps its tiles permanently awake, so on a
water-heavy world it buys nothing until water quiesces.

**Spending the performance headroom on a bigger world.** Do not. 7.5 steps per frame is a
*simulation-only, default-scene, three-material* number with no render pass, no input, no
game logic and no p99. Every item in this list consumes some of it. Write the headroom
budget against the feature list before locking a shipping grid size; "we can do 4096²" is
a capability, not a commitment.

**Adaptive sub-stepping.** Never. Choosing K from measured frame time makes the trajectory
wall-clock-dependent and destroys determinism completely. K is a fixed config value. If
the machine cannot keep up, the world runs slow; it never runs different.

**A scene selector and p99 for `--bench`.** Worth doing opportunistically alongside step
3, since the corpus needs reproducible named scenes anyway. Two scenes were never measured
at 4096² and should be: a full screen of free-falling same-material sand, and a 100 %-packed
world. Until they exist, "7.5 steps per frame" is a default-scene number, not a worst case.
