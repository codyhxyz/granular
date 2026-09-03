# The Powder Toy's Architecture, and What We Are Missing By Not Having It

A knowledge-base entry. Written 2026-09-02. No code in this repo was changed while
writing it.

---

## 0. Clean-room statement

**What was read.** Published prose only:

- The DeepWiki entry for The Powder Toy — the top-level overview and the pages
  *Simulation Architecture*, *Particles and Spatial Indexing*, *Air and Gravity
  Systems*, and *Element System and Behaviors*. These are AI-generated **from** the
  GPL source and are therefore the closest derivative in this list; they were read
  for architecture and mechanism only, and every statement below is restated in our
  own words at the level of *what a subsystem does and why*.
- Human-written discussion on the official TPT forum: threads on air vs. pressure,
  the variables relating to air, suggestions on liquids, the water-equalisation bug,
  "what's wrong with water in Powder Toy", and water-and-pressure.
- The TPT wiki's *Element Properties* page, for the **semantics** of the movement and
  air-coupling properties (what each property controls behaviourally).
- Petri Purho's GDC 2019 talk *Exploring the Tech and Design of Noita* and public
  notes on it, as a comparison point for the hybrid CA/particle architecture.
- The TPT project's public README description line.

**What was deliberately NOT taken, and NOT opened.**

- No GPL source. `Simulation.cpp`, `Air.cpp` and the element sources appeared in
  search results and were **not fetched**. `~/code/claude/powder-toy-3d` was not
  listed, opened, or read.
- No code, no function signatures, no class structure, no file layout.
- **No per-material property values.** Search snippets volunteered a couple of
  per-element numbers; they are not reproduced here and were not recorded anywhere
  in this repo. There is no table in this document that could be transplanted.
- No tuning constants, no grid resolutions (only the *ratio* between the two grids,
  which is the architecturally load-bearing fact), no save format.

Everything below is mechanism. Mechanisms and methods are not copyrightable; the
expression is, and none of it was copied. If a future reader wants a number, they
must derive or fit it here (PRINCIPLES §12), not import it.

---

## 1. The headline, before the detail

The brief hypothesised that the air/pressure field is "likely the single biggest
reason TPT water feels alive and ours does not."

**That is not what the sources say, and the correction matters more than any of the
rest of this document.**

TPT's air field is an *air* field. It carries pressure, velocity and ambient heat for
the gaseous medium. Liquids in TPT **do not generate hydrostatic pressure at all** —
the forum is explicit and repeated on this point, from users and developers both:
water makes no pressure, water beneath a breakable material does not crush it, and
implementing hydrostatic pressure was rejected as too expensive because it would mean
asking every water particle every frame how much water is above it. TPT liquids do
not level via pressure. Levelling is either (a) not present, or (b) supplied by an
**opt-in, off-by-default, admitted-to-be-very-laggy "water equalisation" mode** that
the developers themselves describe as a sneaky way to fake fluid dynamics without a
pressure solve, and which shipped with a bug where it moved water *through* gas
because it "doesn't do any swap, it just moves."

So the three things that actually make TPT water read as water are, in order:

1. **Liquids are powders with a large horizontal dispersion.** This is stated
   plainly in TPT's own public description of its liquids: a liquid is a powder that,
   when blocked from falling, may move a *large* horizontal distance in one step.
   This is exactly the mined heuristic the owner quoted, and it is exactly what
   `ProposeCommit.metal` L8–L12 now implements. **We already have the main thing.**
2. **Continuous velocity carried per particle**, integrated and swept — which gives
   momentum, ballistic arcs, splash, and bounce.
3. **Advection by the air field** — which is what throws water around when something
   *else* (fire, an explosion, a gas) disturbs the medium. The air field is a
   *disturbance* channel, not a levelling channel.

Our tank reads as a standing wall for reasons (1) diagnosed and now fixed. What we
are still missing, and what this document is really about, is (2) and (3).

---

## 2. What TPT actually is

### 2.1 It is not a cellular automaton

The single biggest architectural fact: TPT does not iterate a grid. It iterates a
**particle array**. Every particle is a record with a continuous floating-point
position, continuous velocity components, a temperature, and a few element-specific
scratch fields. Free slots are tracked by a free list so allocation is O(1), and an
"active high-water mark" lets iteration skip the tail of the array.

The grid is still there, but it is demoted to an **acceleration structure**: an
occupancy map, one entry per pixel, holding a reference to whichever particle is
there. That map is what makes "what is at (x, y)?" O(1). There is a second, parallel
occupancy map for *energy* particles (light, photons and friends), so massless things
can occupy the same pixel as matter without either index having to reason about the
other.

This is the inversion of our architecture. We have a grid and no particles; TPT has
particles and a grid-shaped index over them. Consequences:

| | granular (grid CA) | TPT (particle + index) |
|---|---|---|
| Cost per step | proportional to **area**, always | proportional to **particle count** |
| Empty space | costs full price | costs nothing |
| Max speed | one cell/step, structurally | whatever the velocity says |
| Conservation | free (movement is a permutation) | must be maintained by hand via the free list |
| Determinism | free (pure function of immutable inputs) | depends on iteration order; TPT carries an explicit "ensure determinism" mode because it is *not* free |
| Stacking | impossible; one occupant per cell | also effectively one per index slot, but position is sub-pixel |

Note the last two rows. Our two hardest non-negotiables — exact conservation and
bit-identical determinism regardless of threadgroup shape — are *properties we get
for free from being a CA and that TPT has to work for*. That is the trade we made and
it is the right one. Everything below is evaluated against "what does it cost to buy
back some of TPT's feel without giving those up."

### 2.2 The movement rule

A particle's velocity defines a candidate path for the frame. It is not teleported to
the endpoint — it is **swept**, stepped through intermediate positions along the path,
querying the occupancy map at each step. That is what stops fast particles tunnelling
through thin walls, and it is the reason a fast particle can be stopped *partway* at
the surface it hit rather than either passing through or not moving at all.

When the swept path hits something, the outcome is a table lookup: a **can-move
matrix** indexed by the moving element's class and the resident element's class, which
says one of three things — pass through, displace/swap, or block. Density feeds this
so that heavier displaces lighter and stratification emerges without a settling pass.
This is functionally our `density` + `displaceable` columns and our `pc_can_enter`; we
already have the equivalent and it is fine.

What happens *after* a block is where the feel lives:

- Rigid structures **bounce** — the velocity component along the surface normal is
  reflected and scaled by a per-element restitution ("collision") factor.
- Particles that hit a surface obliquely **slide along it** rather than stopping dead.
- Powders and liquids, when frontally blocked, make **randomised sideways attempts**
  perpendicular to the intended path. For liquids that sideways search covers a large
  distance, which is the dispersion rule.

Then, every frame, each particle's velocity is multiplied by a per-element damping
("loss") factor — a terminal-velocity / viscosity knob that is one number per
material and covers everything from "falls like a stone" to "creeps".

### 2.3 The air field

A second, **coarser** grid — a 4:1 linear downsample of the pixel grid, so one air
cell per 16 pixels, one-sixteenth the cells. It carries three fields: **pressure**,
a two-component **velocity**, and **ambient heat**.

Each step it is advanced by a semi-Lagrangian advection scheme (trace backwards from
each output cell, sample the field where the parcel came from) with a diffusion
kernel, and it supports a Boussinesq-style convection mode so that hot air rises and
cold air sinks *as a property of the field*, not as a property of any particle.

Pressure and velocity are two views of one thing and they feed each other, in the
developers' own framing: velocity drags pressure along in the direction it is moving,
and velocity accelerates down pressure gradients. The air propagates roughly one air
cell per frame, which — because an air cell is four pixels wide — is a **fast**
channel relative to particle motion. That speed is the point: it is the medium
through which one part of the scene learns about another part instantly, without any
particle having to travel there.

Wall types and solid structures **obstruct** air, which is what makes a sealed vessel
hold pressure and what makes a nozzle a nozzle.

### 2.4 The two-way coupling, which is the whole trick

This is the part worth internalising, because it is four separate one-number-per-
material channels and each one buys a distinct visible behaviour:

**Air → particle:**
- *Advection*: how strongly a particle is accelerated by moving air. Zero for solids,
  up to full coupling for loose matter. This is what sprays water, scatters dust and
  blows smoke.
- Pressure gradients push particles away from high pressure toward low.

**Particle → air:**
- *Air drag*: how much air a particle **generates in its direction of travel**. A
  moving particle injects velocity into the air cell it is in. This is the mechanism
  that makes a falling stream of sand drag a draught behind it, and a thrown object
  produce a wake.
- *Air loss*: how much a particle **damps** air passing over it. Not as absolute as a
  wall, but a bed of powder is a partial baffle.
- *Hot air*: how much a particle heats the surrounding air, which — via Boussinesq —
  becomes buoyancy and, in a confined space, becomes pressure. Fire generating
  pressure is not a special case; it is this channel.

The loop closes: fire heats air → hot air expands and rises → rising air advects
smoke and light powders upward and pushes water sideways → moving water injects
velocity back into the air → that velocity redistributes pressure elsewhere. **Nothing
in that chain is a liquid-levelling mechanism.** All of it is a *disturbance*
mechanism. That is precisely why TPT water looks alive: it is constantly being
perturbed by a fast global medium, and the perturbations are legible because they
have a visible cause on screen.

### 2.5 Gravity

Several selectable modes: uniform vertical, radial toward a point, a user-painted
field, and full Newtonian mutual attraction computed by a dedicated subsystem. This
is a sandbox-toy feature rather than a feel feature and is the least interesting
system here for our purposes.

### 2.6 What Noita adds, for contrast

Noita is the other data point and it is a **grid** simulation, much closer to us. Its
falling-sand rule is described by its own author as very simple — liquids and gases
handled much the same way. What it adds is orthogonal to the rule:

- **Chunking with dirty rectangles**: a 64×64 chunk grid, each chunk tracking the
  bounding box of pixels that actually need simulating. Quiescent regions cost
  nothing. This is how a grid CA gets a world larger than its per-step budget.
- **Rigid bodies via marching squares**: solid chunks of pixels get extracted into a
  contour, handed to a rigid-body solver, and rasterised back.
- **Velocity-carrying particles** as a *separate layer* on top of the CA — which is
  exactly PRINCIPLES §11, independently arrived at.

The lesson: you do not have to become TPT to get feel. You can stay a CA and bolt on
(a) a sparsity structure, (b) a small particle layer for things that must exceed one
cell per step, and (c) a coarse field for global coupling.

---

## 3. Why TPT feels the way it does — the causal accounting

Sorting the observable behaviours by which subsystem is actually responsible, because
this is what tells us what to buy:

| Visible behaviour | Comes from |
|---|---|
| Water levels in a basin | **Dispersion** (large horizontal search when blocked). Not pressure. |
| Water in a U-tube equalises | An opt-in, expensive, buggy special mode. Off by default. Not a physics result. |
| A splash — droplets arcing off an impact | **Velocity**: sub-pixel position, swept motion, restitution on collision. |
| Sloshing — a body of liquid rocking | **Velocity retained across frames** plus damping. A CA cannot slosh; it has nothing to store the momentum in. |
| Ballistic arcs, spray, ejecta | **Velocity.** |
| An explosion throwing water across the room | **Air pressure → advection.** |
| Smoke plumes, fire drawing air in, hot gas rising | **Ambient heat → Boussinesq buoyancy in the air field.** |
| A falling stream dragging a draught | **Air drag** (particle injecting velocity into air). |
| Sealed vessels holding pressure; nozzles and jets | Air field + air-blocking walls. |
| Stratification (oil on water, sand through water) | Density + can-move matrix. **We have this.** |
| Gases wandering / filling a volume | A per-element "wiggle"/diffusion term. **We have the equivalent via dispersion.** |
| Terminal velocity, viscosity differences | Per-element velocity damping. |

Two conclusions fall out.

**First: velocity is worth more than pressure for the *specific* complaint we have.**
Splash, slosh and arc are pure velocity phenomena. Our water not reading as water was
a dispersion problem (fixed) and a *no-momentum* problem (not fixed). Pressure buys
spectacle — explosions and jets — which is a different and later want.

**Second: the air field's value is that it is a FAST GLOBAL CHANNEL.** A CA propagates
information at one cell per step. A coarse field propagates it at one coarse-cell per
step, i.e. four to eight times faster in pixels, and does it everywhere at once. That
speed differential is the actual product feature. Anything that needs "the far side of
the scene reacts now" wants a coarse field, and there is no local rule that
substitutes for it.

---

## 4. What is portable to us, and at what cost

Our constraints, restated so the costings are honest:

- 32-bit cell: material byte, `regA` (random-initialised, consumed by every
  probability roll and by colour), `regB` (zero-initialised, **currently unread**),
  `flags` (bit 0 = FLOW, **bits 1–7 free**).
- One cell per step, always. This is what makes the movement map a bijection and is
  the load-bearing fact under every conservation lemma L1–L12.
- No float in either kernel. Every hash keyed on interior coordinates.
- No heat field, deliberately (PRINCIPLES §9).
- Materials are rows, not code (§2). Zero branches on material id.

### 4.1 Sub-cell velocity as a rate limiter — PORTABLE, CHEAP, DO THIS FIRST

**Mechanism.** Keep one cell per step, but let a material move *less often than every
step* by accumulating a fixed-point speed in `regB`. Each step add the material's
speed increment; when the accumulator overflows a unit, spend the unit and take a
rung; otherwise stay put. Gravity is an increase to the increment while falling, a
reset (scaled by a restitution column) on a blocked move.

**What it buys.** Terminal velocity that differs per material. Honey creeping while
water runs. A falling body that *accelerates* visibly over the first dozen rows
instead of moving at a flat one cell per step from frame one. Splash-on-impact becomes
expressible because "how fast was it going when it landed" finally has an answer.

**Cost.** `regB` is consumed for every moving material — which is the byte earmarked
for fuel and burn timers, so fire/plant budgets and velocity now contend for it. That
is the real price and it should be decided deliberately, not discovered later. No
cost to conservation (the map is still a permutation; a cell that doesn't move is a
cell that proposes nothing). No cost to determinism (`regB` is per-cell immutable
input to the propose pass, transported by `pc_age`'s existing exactly-once path).
Roughly one add, one compare, one mask in the propose pass.

**Caveat.** This gives *slower* than one cell per step. It cannot give faster. That is
the correct half to take: the fast half is §4.2 and it is expensive.

### 4.2 Momentum as a direction memory — PORTABLE, VERY CHEAP, HIGH VALUE

**Mechanism.** The FLOW bit already stores "which lateral did I prefer last time."
Generalise it: spend 3 bits of `flags` on the last-taken rung, and bias the ladder
evaluation toward repeating it. A cell that moved down-left keeps preferring down-left
until something blocks it.

**What it buys.** Directional persistence, which is the cheapest available *illusion*
of momentum. Streams stay streams instead of dissolving into a symmetric fan. A jet
that hits a wall runs along the wall. Visually this is a large fraction of what
velocity buys, for two bits of state and no new field.

**Cost.** 3 bits of `flags`, one extra term in the rung ordering. Conservation and
determinism are untouched — the ladder ordering is a pure function of the cell's own
immutable state, which is exactly what L1's "strict total order, evaluated identically
by both threads" already requires. **The one hazard**: the destination thread must
evaluate the same ordering, so the direction bits must be read from the *source*
cell's immutable state at time t, never from anything mutated mid-pass.

### 4.3 The coarse pressure/velocity field — PORTABLE, MODERATE COST, BIG PAYOFF

This is the one that needs a design decision rather than a patch.

**Mechanism, adapted.** A second buffer at 1/4 linear resolution (1/16 the cells),
double-buffered, holding fixed-point pressure and a fixed-point 2-vector velocity.
Advanced by a **gather-only** semi-Lagrangian step: each output cell traces backwards
and samples, so it is a pure function of the immutable previous field. No atomics, no
scatter, no cross-lane reduction — which is exactly the property that makes our
movement kernels deterministic, and it carries over unchanged. Use fixed-point (a
16-bit Q-format per channel) rather than float, both to honour the no-float rule and
because fixed-point addition is associative, so even a future reduction stays
bit-exact.

**Coupling in, without a heat field.** TPT's main pressure source is hot air, and we
have deliberately declined to build heat. Two substitutes, both table-driven and both
consistent with §9:
- *Displacement divergence.* The commit pass already knows, per cell, whether an
  occupant arrived, left, or stayed. Accumulate a signed count per coarse cell. Matter
  piling in raises pressure; matter draining out lowers it. This is free — the
  information is already in registers — and it gives us the falling-stream draught and
  the plunger effect with no new material column.
- *Authored injection on reactions.* Give the reaction table a pressure-delta column.
  `water + lava -> steam` injects a burst. Fire injects continuously while its `regB`
  budget lasts. This makes "steam explosion" a row, not a subsystem, which is the
  §2/§8 shape.

**Coupling out, WITHOUT breaking one-cell-per-step.** This is the critical constraint
and it has a clean answer. **Pressure must bias the ladder, never add displacement.**
Concretely: the local pressure gradient reweights the rung ordering, and above a
threshold it may *enable* the against-gravity rung for a liquid, so water squirts
upward out of a pipe when something detonates below it. It never lets a cell move
further than one rung, and it never overrides `pc_can_enter`.

That last clause is the containment guarantee. **Containment lives in `can_enter`, not
in the ladder.** L9's "a hop never passes through foreign matter" and the sealed-vessel
criterion are statements about what a move may *land on*, and the pressure bias only
touches what a mover *tries first*. So the vessel scene is safe by construction, and
that is the sentence to put in the kernel header if this ships.

Conservation is untouched for the same reason: reordering the rungs changes which
permutation you get, not whether it is a permutation.

**Cost estimate (unmeasured — this is arithmetic, not a benchmark).** At 2048² the
cell grid is ~4.2M cells at 4 bytes = ~16.8 MB. A 1/4-linear air grid is ~262k cells;
at 8 bytes double-buffered that is ~4 MB, a ~25% increase in resident memory. The air
update dispatches ~6% as many threads as the movement pass. The movement pass gains
one field read per cell, but 16 cells share each air texel, so it is a cache hit
almost always. On the propose/commit scheme — which FINDINGS records as
*instruction*-bound at 29% of bandwidth, not bandwidth-bound — the extra traffic is
close to free and the extra ALU is the real cost. A single-digit percentage of frame
time is the plausible outcome. **Do not trust this paragraph; measure it.**

**The §1 obligation.** If a pressure field ships, a pressure **view mode** ships in
the same commit. TPT has pressure and velocity display modes and they are not a
debugging convenience, they are how a player learns the medium exists. Under
PRINCIPLES §1 a field whose effects are real but whose state is invisible is a
negative-value feature.

### 4.4 Restitution / bounce — PARTIALLY PORTABLE

With §4.1 in place, "bounce" is: on a blocked move, instead of zeroing the speed
accumulator, retain a fraction of it and flip the preferred direction bits from §4.2.
That is a per-material column and it produces grains skittering off a hard floor
rather than stopping dead. It does not produce a true reflected arc — that needs real
velocity — but it produces the *readable* part of one.

### 4.5 Dirty rectangles / sparsity — PORTABLE, ORTHOGONAL, WORTH DOING

Noita's chunk + dirty-rect scheme costs nothing conceptually and is the difference
between "cost proportional to area" and "cost proportional to activity". The one rule:
the active set must be a **conservative superset** of what could change, and it must
be derived from the previous step's immutable state — otherwise determinism now
depends on the dirty rect, which is a determinism bug waiting for a threadgroup-shape
change to expose it. Compute it per chunk in the commit pass from "did anything move
in this chunk", dilate by the maximum reach (which, with a 64-cell hop, is not small —
that dilation is the catch).

### 4.6 Ambient heat and Boussinesq convection — PORTABLE BUT REJECTED

If we had the air field we could carry an ambient-heat channel on it and get buoyancy
for free, and it would be *much* cheaper than the full-resolution heat field §9
rejects, because it is 1/16 the cells and never touches per-cell state. It is worth
knowing that this door exists and that the §9 rejection was aimed at a different
thing (a per-cell scalar plus a global solve). But it remains a rejection: it adds a
third field channel and a second global coupling for a behaviour the riser ladder
already approximates. Note it, do not build it.

---

## 5. What is not portable

**Real continuous-position particles.** A float position plus a float velocity is
64+ bits per particle before anything else. It does not fit in a 32-bit cell, it does
not fit in `regB` plus seven flag bits, and squeezing a quantised version in would
still not help — the thing that makes velocity worth having is *moving more than one
cell in a step*, and that is precisely the invariant every conservation lemma in
`ProposeCommit.metal` rests on. There is no cheap version. This is PRINCIPLES §11 and
§11 is right: when something must exceed one cell per step, **eject it into a small
ballistic particle layer, march it, reinsert on collision** — a few thousand particles
for splashes, sparks and ejecta, living beside the CA rather than inside it. The CA
stays conserving and deterministic; the particle layer conserves by construction
because eject and reinsert are matched.

Concretely, the version to build eventually: a fixed-capacity particle buffer, cells
eject into it when a reaction or an impact exceeds a threshold, particles march with
swept collision against the occupancy grid (the grid is already the perfect
acceleration structure — this is the one place TPT's design maps onto ours for free),
and reinsert into the first free cell at the collision point. Deterministic if the
buffer is compacted by a stable, index-ordered scan.

**Swept multi-cell collision for the general case.** Same reason. Fine for the
particle layer, impossible for the CA.

**Stacked particles / sub-cell occupancy.** One occupant per cell is the invariant.

**Newtonian gravity, energy particles, a second occupancy index.** No reaction edges
against our ten materials (PRINCIPLES §4). Skip.

**Hydrostatic pressure in liquids.** TPT does not have it either, and rejected it for
exactly our reason — it requires a non-local query per liquid cell per step. Our
support-following dispersion scan (L11) is the local, bounded, conserving answer to
the same want, and it is a better answer than TPT's water-equalisation mode. **Do not
import that mode.** It is off by default in TPT, it is the slowest thing in the
program, it shipped a mass-integrity bug by moving without swapping, and we would be
importing a known-bad mechanism to solve a problem we already solved.

---

## 6. Recommended order, if any of this is taken

1. **Momentum direction bits** (§4.2). Two or three bits of `flags`, no new field, no
   new pass. Largest feel-per-byte in the document.
2. **Sub-cell speed accumulator** (§4.1). Decide the `regB` contention question first.
   Unlocks acceleration, terminal velocity, viscosity, and makes §4.4 expressible.
3. **Restitution column** (§4.4). Trivial once 2 lands.
4. **Coarse pressure/velocity field** (§4.3), with the pressure view mode in the same
   commit, sourced from displacement divergence and reaction-authored injection, and
   coupled out **only** as a ladder bias. Prove the vessel scene and the soup
   conservation case before and after.
5. **Dirty rects** (§4.5) when the frame budget demands it, with the conservative-
   superset rule written into the kernel header.
6. **Ballistic particle layer** (§5) last, and only when there is a splash or an
   explosion that wants it.

Items 1–3 are the answer to "water does not read as water". Item 4 is the answer to
"the scene does not feel like it has a medium in it". They are different wants and
should not be traded against each other.

---

## 7. Sources

DeepWiki (AI-generated from GPL source; read for mechanism only):
- https://deepwiki.com/The-Powder-Toy/The-Powder-Toy
- https://deepwiki.com/The-Powder-Toy/The-Powder-Toy/3-1-simulation-architecture
- https://deepwiki.com/The-Powder-Toy/The-Powder-Toy/3-2-particles-and-spatial-indexing
- https://deepwiki.com/The-Powder-Toy/The-Powder-Toy/3-3-air-and-gravity-systems
- https://deepwiki.com/The-Powder-Toy/The-Powder-Toy/3-4-element-system-and-behaviors

Human-written, official TPT forum and wiki:
- Air != Pressure — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=9760
- Variables Relating to Air — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=22450
- Suggestions on liquids — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=22408&PageNum=0
- Water Equalization Bug — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=10630&PageNum=0
- What's wrong with water in Powder Toy? — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=17784
- about water and pressure — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=19810&PageNum=0
- Element Properties (semantics only) — https://powdertoy.co.uk/Wiki/W/Element_Properties.html

Comparison point:
- Petri Purho, *Exploring the Tech and Design of 'Noita'*, GDC 2019 —
  https://gdcvault.com/browse/gdc-19/play/1025695 and public notes at
  https://braindump.jethro.dev/posts/gdc_vault_exploring_the_tech_and_design_of_noita/

Deliberately not opened: the TPT GPL source on GitHub, and `~/code/claude/powder-toy-3d`.

---

# ADDENDUM — THE THREE FIELDS, FOR AN IMPLEMENTER

Written 2026-09-03, appended rather than merged so the original argument stays
readable. Sections 1–7 above establish *what TPT's subsystems are* and *what is
portable in principle*. This addendum answers the next three questions, which are the
ones you actually have to answer to write the code: **exactly what data layout, exactly
what pass structure, exactly where determinism can break, and exactly what it costs on
this machine.**

Clean-room status unchanged: published prose only (forum threads, the wiki's property
*semantics*, search-result prose). `Air.cpp` appeared in results again and was again not
fetched. No per-element numeric constants are recorded here; where a search result
volunteered one it was discarded.

## A.0 The measured baseline these costings are against

Measured today, this machine, `--bench --size 2048 --steps 200 --batch 8`, release,
scratch path `.build-fields`. Every cost estimate below is a ratio against these:

| scheme / scene | ms/step | steps/sec | steps per 60 Hz frame |
|---|---|---|---|
| propose-commit, `default` | **1.3875** | 720.7 | 12.0 |
| propose-commit, `default`, `--per-pass` | 1.2885 | 776.1 | propose **0.3880**, commit **0.9085** |
| propose-commit, `soup` (92% occupancy) | **3.8325** | 260.9 | **4.3** |
| passthrough (full-grid 4-byte copy) | 0.2800 | 3571 | 59.5 |
| margolus (bandwidth-bound reference) | 0.0136 | 73751 | 1229 |

Two facts fall out and they govern everything below.

**First: we are not bandwidth-bound and we have room for bytes.** Propose/commit moves
roughly 62 MB per step at 2048² (propose: read 16.5 MiB grid, write 4.2 MiB intent;
commit: read both, write 16.5 MiB). At 1.3875 ms that is ~45 GB/s, against a *measured*
119 GB/s for the passthrough copy on the same geometry. **We run at 2.6× our own memory
floor and use 38% of the achievable rate.** Adding a field read per cell is cheap.
Adding a second full-resolution 8-bit plane is affordable. Adding a *branch* is not.

**Second: the budget is `soup`, not `default`.** 4.3 steps per frame is the real
headroom number, and it is the one a new field eats into. Quote 3.83 ms in any cost
argument, never 1.39 ms.

## A.1 HEAT

### A.1.1 There are two separate systems and conflating them is the classic error

TPT has **two** thermal systems and they answer different questions.

**Per-particle temperature.** Every particle carries a temperature. It conducts to
neighbours at a rate given by a per-element conductivity column, and each element has
high- and low-temperature transition pointers that fire when its own temperature crosses
a threshold. This is the system that does the visible work.

**Ambient heat.** A *separate, opt-in, off-by-default* coarse field — published
descriptions put it on 4×4 blocks, one value per block, with particles nudging toward
their block's value by a small fixed increment each frame and **the transfer rate scaled
by local pressure**, so heat crawls through vacuum and races through compressed air.
Forum traffic about it is overwhelmingly feature requests and complaints (it breaks
saves; players want to clamp it), not descriptions of it working well. It is the same
shape of thing as the water-equalisation mode: bolted on, off by default, contentious.

**The lesson is the same one §1 taught about pressure.** The thing that makes TPT feel
thermal is the *per-particle* temperature, not the ambient field. If you build the coarse
field expecting a thermal picture, you will get a *regional* one — "this room is hot" —
and you will not get the effect you were imagining.

### A.1.2 What a viewer sees, concretely

A per-cell temperature buys exactly two things a pointer graph structurally cannot, and
both are worth naming precisely because everything else on the list we already have:

- **A GRADIENT.** A steel bar with one end in lava glows from the dipped end outward,
  and the glow *front travels along the bar* over seconds. With a pointer graph the bar
  either melts on contact or does not; there is no in-between state to render.
- **A DISTANCE.** "How far from the fire" becomes a visible variable. Ice grows outward
  from a cold source and the front *stalls* at the radius where influx balances loss —
  a stable, legible, non-trivial shape that no contact rule produces. Water near lava
  steams, water three cells further does not, and the boundary between them moves.

Also, but obtainable more cheaply elsewhere: water boils only where it touches lava (so
a lava/water contact makes a *sustained* plume rather than an instantaneous total
conversion — we already approximate this with a reaction probability); fire dying out at
distance (our `regB` decay row already does this by time rather than by distance); a
**heat display mode**, which is a second complete picture of the world — TPT ships
eleven display modes and two of them are thermal.

### A.1.3 Coupling, both directions

- particle → particle: conduction to the 4- or 8-neighbourhood, rate = per-element
  conductivity. This is the whole gradient mechanism.
- particle → air: the per-element **"hot air"** column, which is *how much this particle
  raises the pressure*. This is worth underlining — **in TPT, heat is the primary
  pressure source.** Fire making an explosion is not a special case; it is this column
  feeding the air field, which then buoyantly rises and advects.
- air → particle: ambient heat, opt-in, per A.1.1.
- temperature → material: the high/low transition pointers. This is the only output that
  changes matter, and therefore the only one that owes a conservation clause.

### A.1.4 Is it portable? Two answers, and only one of them is the one you want

**Coarse (4:1 or 8:1) ambient heat: portable, nearly free, and mostly useless to us.**
It rides as a third channel on the air field of A.2 for a few hundred KB and one extra
fixed-point add per coarse cell. But a 4:1 field cannot resolve a one-cell conduction
front, so it does not buy the gradient or the distance — the only two things on the list.
It buys "the room is hot", and we have no gameplay that reads regional temperature. §4.6
above rejected it; that rejection stands and this addendum sharpens the reason: **it is
not a cheap version of per-cell heat, it is a different feature.**

**Per-cell temperature: portable, but there is no free byte, and that is the decision.**
The original §4 costing assumed `regB` was spare. It is not, and has not been since the
decay rows shipped — `regB` is a live saturating age driving FIRE→SMOKE, STEAM→WATER and
SMOKE→EMPTY, and `GranularShaderTypes.h` now says so. The cell is fully spoken for:

```
byte 0 material | byte 1 regA (colour + probability decorrelator)
byte 2 regB (LIVE: decay age) | byte 3 flags (bit 0 FLOW, bits 1-3 MOMENTUM, bits 4-7 free)
```

Four free bits in `flags`, and A.3 wants them. So a temperature needs new storage, and
there are exactly three options:

1. **A second parallel 8-bit plane.** 4.2 MiB at 2048². Costs one extra gather in
   propose, one extra gather + one write in commit: ~+25% traffic on a kernel using 38%
   of achievable bandwidth. *This is the cheapest option and it is the one to take if
   heat is ever built.* It also keeps the 32-bit cell, the rgba8Uint view, and every
   existing conservation lemma textually unchanged.
2. **Widen the cell to 64 bits.** Doubles grid traffic; the measured passthrough floor
   goes 0.28 → ~0.56 ms, and propose/commit plausibly to ~1.7–2.0 ms default. Survivable
   but it touches every buffer, every view, and the whole determinism argument's
   phrasing. Not worth it for one byte.
3. **Steal `regA`.** Do not. It is the decorrelator for every probability roll in the
   engine; removing it correlates adjacent grains' rolls and the pile flanks crystallise.

**8 bits is enough resolution.** Temperature is read only through comparison against
transition thresholds and through a colour ramp. It is an ordinal (PRINCIPLES §12), and
256 levels over the range that matters is finer than the eye resolves on a ramp.

### A.1.5 Determinism and conservation risk

**The solve is the safe part.** A diffusion stencil is *natively* gather-only:
`T'[c] = f(T_t[c], T_t[neighbours])`, reading an immutable previous plane, writing a
different one. No atomics, no scatter, no cross-lane reduction. Use fixed-point integers,
not floats — integer addition is associative, so no reordering, threadgroup shape, or
driver-level instruction contraction can change a bit. (This is a real hazard, not a
style rule: FINDINGS lists cross-device determinism as unproven, and the most likely way
to break it is a compiler contracting `a*b+c` into an `fma` differently across driver
versions. There is no float in either kernel today. Keep it that way.)

**The coupling is the dangerous part, and it has one specific failure mode.**
A temperature-driven transition must be evaluated from the **immutable time-t
temperature**, exactly as the momentum bits are read from the source cell's time-t state,
or the mover's thread and the destination's thread disagree and L1 breaks.

**And the conservation hazard is a symmetric-transition one that `total_delta` will not
catch.** Consider water↔ice at a boundary where both the freeze and the melt thresholds
are satisfiable in the same step on opposite sides. One cell creates ice, another destroys
it, and the total delta is zero while the per-material min/max moved. **This is exactly
the case the brief's STRONG test exists for.** Any heat build must run
`min==max across every step` per material, not `total_delta`, and must run it on a scene
containing a phase boundary — none of the current scenes has a *thermal* boundary, so a
new verify scene is part of the cost.

**The honest argument against heat, which is strong.** PRINCIPLES §9 rejected the heat
field and its substitute *shipped and works*: the decay rows plus the tag reaction table
already deliver fire→smoke, steam→water, lava melting flammables, water dousing. Heat
adds a gradient and a distance. That is real, but it is one new field, one new plane, one
new verify scene, a new display mode, and a new class of conservation hazard, in exchange
for two visual properties. **It is the lowest value-per-risk of the three.**

## A.2 PRESSURE / AIR — the implementation §4.3 stops short of

§4.3 above establishes the shape. This is the part you cannot write code from §4.3 alone,
including the one cost item everybody forgets.

### A.2.1 Data layout, concretely

At 2048² interior, a 4:1 linear coarse grid is **512²  = 262 144 coarse cells**.

```
pressure   int16, Q8 fixed point   2 bytes
velocity   int16 x 2, Q8           4 bytes
(spare)                            2 bytes   -> 8 bytes/cell, power of two
```

512² × 8 B = **2.1 MB**, double-buffered **4.2 MB**, against a currently measured
`resident_mib=37.13`. **+11% resident memory.** Fixed-point, no floats, mirroring the
cell grid's rule and for the same reason.

### A.2.2 The advance, as three gather-only stages in one kernel

One dispatch, one thread per coarse cell, reads buffer A, writes buffer B. 262 144
threads is ~6% of the movement pass's thread count and lands near the dispatch floor.

1. **Semi-Lagrangian advect.** Backtrace from the cell centre by `-v·dt` and sample the
   previous field. **Clamp the backtrace to ±1 coarse cell.** That clamp is not a
   stability hack, it is three things at once: it bounds the read footprint to a 3×3
   neighbourhood (cache-friendly, statically known), it enforces CFL, and it *is* the
   "one coarse cell per step" propagation speed that §3 identifies as the entire product
   feature — 4× the pixel-space information speed of the CA.
2. **One Jacobi-style divergence relaxation.** `p' = p + k·(inflow from neighbours)`.
   **One sweep, not a solve to convergence.** Be honest in the header about what this is:
   it is not incompressible flow, it is a locally-relaxed scalar with a wave-ish
   character. That is sufficient, because the product is *disturbance*, not accuracy.
3. **`v' = v − k·grad(p)`, then damp.** Damping is what stops a sealed vessel ringing
   forever.

**Do the bilinear sample by hand in fixed point. Do not use a hardware sampler.** Sampler
interpolation precision is implementation-defined and is a cross-device determinism
hazard of exactly the kind FINDINGS flags as unproven.

### A.2.3 The cost item everybody forgets: the two reductions

Both the *obstruction map* (walls block air; that is what makes a vessel hold pressure
and a nozzle a nozzle) and the *displacement-divergence source* (§4.3's "matter piling in
raises pressure") are per-coarse-cell summaries of 16 fine cells. **That looks like a
scatter and it is not one.** Run each as a gather: **one thread per coarse cell, reading
its own 16 fine cells in a fixed index order, summing in integers.** Fixed order + integer
addition = bit-exact, no atomics, no cross-lane op. It is a gather with a 16-wide fan-in,
which is precisely the shape our determinism argument already permits.

Two consequences:

- **The divergence source can be recomputed from the intent buffer**, which is still live
  between propose and commit and is a pure function of `src`. So the field can be sourced
  without commit having to *write* anything new — no new output, no ownership question.
  This is the key structural insight and §4.3 does not have it.
- **This is the real cost.** Both reductions together read the full grid once more:
  ~16.5 MiB, which at the measured passthrough rate is **~0.14 ms**. That single item is
  larger than the entire field advance. Fold the two reductions into one pass.

### A.2.4 Ordering, which is a determinism constraint not a scheduling preference

The field advance is a **separate dispatch, strictly after commit and strictly before the
next step's propose**, in the same serial encoder. It must never be interleaved with
either movement pass. Propose and commit both read the field, and they must read the
*identical* immutable snapshot, because both evaluate the rung ordering and L1 requires
they agree. A field that changed between them is an L1 violation with no other symptom
than an eventual mass discrepancy.

### A.2.5 Coupling out: bias only, and it is the same shape as a thing that already ships

Quantise the local pressure gradient to a **sign per axis with a deadband** — a couple of
bits, not a magnitude. Then feed it into the rung ordering *exactly where `GR_F_MOM`
already feeds in*: it reorders what a mover tries first, and above a threshold it may
*enable* the against-gravity rung so a liquid squirts upward out of a pipe when something
detonates below it.

It never adds displacement. It never overrides `pc_can_enter`. **Containment lives in
`can_enter`, not in the ladder**, so the sealed vessel is safe by construction, and
reordering rungs changes *which* permutation you get, not *whether* it is one, so
conservation is untouched. The precedent matters: the momentum bits (`GR_F_MOM_SHIFT`,
bits 1–3) already ship on exactly this argument, and the header already states it.

### A.2.6 What a viewer sees — and what they do not

Sees:
- **An explosion throws sand across the room**, and the sand nearest the blast leaves
  first and fastest.
- **A falling stream of sand drags a visible draught**, so smoke beside a sand pour bends
  toward it. This comes from displacement divergence and costs no new material column.
- **Smoke curls around a corner** instead of diffusing symmetrically through it.
- **A sealed vessel holds pressure**; puncturing it produces a jet that persists.
- **A steam burst shoves the water that made it**, so lava-into-water is a shove, not a
  colour change.
- **Far-side reaction.** Something happens here and matter over there moves *now*. There
  is no local rule that substitutes for this. It is the whole point.

Does **not** see: **water levelling.** Restated because it is the single most common
false expectation about this subsystem and §1 above documents the evidence. TPT liquids
generate no hydrostatic pressure at all, and levelling comes from dispersion (which we
already have) or from an opt-in mode its own developers call "very very laggy" and which
shipped a mass-integrity bug by moving without swapping. **Do not import it.** The
brief's blocker — a body of liquid not slumping — is an *interior mobility* problem and
pressure does not touch it.

### A.2.7 Cost

Arithmetic against A.0's measured numbers, **not a benchmark**:

| item | estimate | basis |
|---|---|---|
| field advance dispatch | ~0.01 ms | 262k threads, near the dispatch floor |
| obstruction + divergence reduction | **~0.14 ms** | one full-grid read at the measured 119 GB/s |
| bias read in propose and commit | ~0.02 ms | 2.1 MB buffer, 16 cells share a texel, L2-resident |
| extra ALU in the ladder ordering | unknown, dominant risk | commit is already 0.909 ms of 1.29 ms |
| **total** | **~+0.2 ms** | +14% on `default`, **+5% on `soup`** |

Which leaves `soup` at roughly 4.0 ms and ~4.1 steps/frame. Affordable. **Do not trust
this table; measure it, and measure `soup`, not `default`.**

## A.3 PER-PARTICLE VELOCITY

### A.3.1 What TPT actually carries

Continuous `vx, vy` per particle, integrated each frame with a per-element **gravity**
column (negative floats), multiplied each frame by a per-element **loss** (a damping /
terminal-velocity knob: 1 = no loss), multiplied by a per-element **collision** on impact
(the restitution / bounce knob), and *swept* along the path so a fast particle cannot
tunnel. Plus the two air couplings — **advection** (how strongly moving air accelerates
this particle; 0 for solids) and **air drag** (how much air this particle generates in its
direction of travel) — and a per-element **diffusion** wiggle for gases. Those are the
published *semantics* of the property columns; no values are recorded here.

Note what that list implies: **velocity is the substrate the air field couples to.**
Advection accelerates a velocity. If you have no velocity, "air pushes the particle" has
nowhere to land except as a ladder bias — which is exactly what A.2.5 does, and it is why
that bias is a *substitute*, not a *port*.

### A.3.2 What a viewer sees

Splash (droplets arcing off an impact). Slosh (a body of liquid rocking, which needs
momentum *stored across frames* — a CA has nowhere to put it). Ballistic arcs. Ricochet
off a hard floor. Spray. A jet that stays a jet. Terminal velocity that differs per
material, so honey creeps while water runs. Visible *acceleration* over the first dozen
rows of a fall instead of flat one-cell-per-step from frame one.

### A.3.3 Portability: split it into three pieces, because they have three different answers

The unique value of velocity is **moving more than one cell per step**, and that is
precisely what PRINCIPLES §11's real invariant forbids: a move must land on a cell that
was void at the start of the step or transpose with a displaceable occupant, resolved by
a strict total order over immutable inputs, yielding a bijection. Ballistic motion is not
expressible as that permutation. So the field as such is **not portable** — and §5 above
is right. But it decomposes:

**(a) Direction memory. ALREADY SHIPPED.** `flags` bits 1–3, `GR_F_MOM_SHIFT`, values =
rung indices plus `GR_M_HOP`, with `GR_M_NONE == 0 == rung V` so a zero-initialised cell
is already correct. §6's recommendation #1 has landed. This is the largest fraction of
what velocity *looks like* — streams stay streams, a jet hitting a wall runs along it —
for two bits and no new field.

**(b) Magnitude BELOW one cell per step. Portable, cheap, and the `regB` blocker
dissolves.** §4.1 above deferred this on "decide the `regB` contention question first."
The answer is: **don't contend — use `flags` bits 4–7.** Four bits is a 16-level
fixed-point accumulator: add the material's speed increment each step, take a rung only
when it overflows a unit, and on a blocked move retain a fraction (that is the
restitution column, §4.4, for free). Sixteen levels is enough for honey-vs-water and for
acceleration legible over ~8 rows. It leaves `regB` entirely to the decay ages, which is
where the engine already put it.

This costs one add, one compare, one mask in propose. It cannot give *faster* than one
cell per step, which is the correct half to take.

**(c) Magnitude ABOVE one cell per step. Not portable; eject.** The ballistic particle
layer, §5 and GAPS D2. Fixed-capacity buffer beside the CA, cells eject on a threshold,
swept collision against the occupancy grid (our grid is already the ideal acceleration
structure), reinsert into the first free cell; conserving because eject and reinsert are
matched, deterministic if compacted by a stable index-ordered scan. **Build last.**

### A.3.4 Risks of (b), stated precisely

**Determinism: none new**, and for a reason already written down. The accumulator is
per-cell immutable state read from the source cell at time t — the same class as
`GR_F_MOM`, governed by the same paragraph in `GranularShaderTypes.h`. Two hazards to
respect: it must ride the `pc_age` exactly-once transport path (L7) like `regB` does, and
an **authored** cell must have a defined value — zero, which is correct by the same
argument `GR_M_NONE == 0` rests on.

**Conservation: none.** A cell that does not move proposes nothing, and proposing nothing
is already a legal state of every cell in the world.

**But there is one real interaction, and it is visual.** L3's chain-through argument —
"the cell directly above `d` holds `gr_intent(0, GR_K_FREE)`, therefore `d` provably
vacates" — assumes the cell above *proposes*. A speed-gated cell that has not yet
accumulated its unit does not propose, so the chain breaks at that cell and a falling
column shears one row. That is not a conservation bug (nothing is claimed to vacate that
does not), it is the `chainDepth` seam (FINDINGS defect 6, GAPS D3) generalised to every
column. **The mitigation is to gate the accumulator on the ladder rungs but let the
straight-down rung of a chained column stay ungated**, or to accept the shear and measure
whether it reads as texture. Either way, decide it deliberately: an agent who adds the
accumulator without reading L3 will produce a striping artifact and not know why.

## A.4 RANKING — visible quality per unit risk

| rank | field | visible quality | risk | note |
|---|---|---|---|---|
| 1 | **Velocity, piece (b)** | high | very low | Piece (a) already shipped. What remains is 4 flag bits and ~3 instructions. Buys acceleration, terminal velocity, per-material viscosity, and makes restitution expressible. One known artifact (A.3.4), understood in advance. |
| 2 | **Pressure / air** | highest ceiling | moderate | The only one of the three that provides a *fast global channel*; nothing local substitutes. Gather-only throughout, so no determinism disqualifier. Real costs: the 16:1 reduction (~0.14 ms) and a mandatory view mode. Does **not** fix bulk collapse and does **not** level water. |
| 3 | **Heat** | moderate | highest | Needs a byte we do not have (a second full-res plane, ~+25% traffic). Its two unique wins — gradient, distance — are real but narrow. §9's pointer graph already ships the rest. Introduces a symmetric create-and-destroy conservation hazard that `total_delta` cannot see. |

### Which single one would I build first

**The coarse air/pressure field — with one loud caveat about sequencing.**

Among things called *fields*, it is the only real candidate. Velocity's affordable half is
already shipped and its remaining affordable piece is a four-bit accumulator, not a field
— build it, but build it as an afternoon's patch, not as the answer to this question.
Velocity's unaffordable half is a particle layer, and a particle layer with no splash
requirement in front of it is speculative work. Heat's cheap version does not buy the
thing heat is for, and its real version wants a plane plus a new conservation instrument.

The air field is the one that buys something **no local rule can supply**: a channel that
propagates at 4× the CA's information speed, everywhere at once, so that one part of the
scene visibly reacts to another part *now*. Every "the world feels like it has a medium in
it" behaviour — explosions throwing matter, jets, wakes, smoke bending around a pour —
hangs off it, and none of them is approximable by extending the ladder. It is gather-only
end to end, so it clears the determinism bar by construction rather than by argument, and
it couples out through a mechanism (`GR_F_MOM`-style rung bias) that already ships and
whose safety argument is already written into the kernel header.

**The caveat: this is not the next thing to build.** The brief's blocker — a body of
liquid not slumping, with a vertical face at column ~31/~38 — is an **interior mobility**
problem. L12 unlocked the two O(perimeter) skins; the O(area) interior is still frozen,
and that is GAPS D1. Pressure does not fix it, and the strongest single correction in this
whole document is that reaching for a pressure field to fix bulk collapse is reaching for
the wrong subsystem. Fix interior mobility first. Then build the air field, and ship the
pressure view mode in the same commit, because PRINCIPLES §1 makes a field whose effects
are real and whose state is invisible a *negative*-value feature — and TPT, which ships
eleven display modes with two of them thermal and one of them pressure, evidently agrees.

## A.5 Additional sources for this addendum

Published prose only. Property *semantics* (advection, air drag, air loss, hot air,
collision, loss, gravity, diffusion) were taken from search-result prose quoting the
wiki's Element Properties page; the page itself is now behind a bot wall. Numeric
per-element values that appeared in that prose were deliberately not recorded.

- Ambient Heat control / "Realism" — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=18186
- Ambient heat simulation — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=8381&PageNum=0
- Air Heat — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=14337&PageNum=0
- Pressure and velocity algorithms? — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=18403
- Air & pressure — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=21388&PageNum=0
- New View Mode - Particle Velocity — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=24171
- Can someone explain the new display modes? — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=11648&PageNum=0
- Need to know alterable properties — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=11946&PageNum=0

Still deliberately not opened: the TPT GPL source (`Air.cpp` appeared in results twice and
was not fetched), and `~/code/claude/powder-toy-3d`.
