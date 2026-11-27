# How The Powder Toy Gets Its Speed, and Which Tricks Apply to Us

A knowledge-base entry, written 2026-11-26. It extends `TPT_ARCHITECTURE.md` and covers
**efficiency only**: what TPT does to run its full world on one CPU core, and what each
trick means for a GPU, propose/commit, gather-only, deterministic, integer-only engine.
No code in this repo was changed while writing it. References of the form §4.5, A.0 or
A.2.3 point into `TPT_ARCHITECTURE.md`. L1 and L7 are the lemmas in
`ProposeCommit.metal`.

---

## 1. Clean-room statement

**Sources used. Published prose only:**

- **The developer-authored design FAQ.** LBPHacker, *TPT design decisions FAQ*. Its README
  is prose written by a TPT maintainer.
- **Official forum threads.** These are posts by developers (jacob1, jacksonmj, mniip,
  LBPHacker, Catelite) and by players. Each URL is listed in §6.
- **The official release notes.** These are the *Official Game Feedback* changelog posts
  and the GitHub release-page text.
- **GitHub issue and PR discussion text.** Used: #541, #826, #976, #998 and #1043. Diffs
  were not opened.
- **One commit *message*.** This is commit 1774110, the inlining regression. Prose only;
  the file list was ignored.
- **Third-party prose about subframe mechanics.** This covers krawthekrow's subframe page,
  the subframe-mod README feature list, and forum subframe threads.

**What was not used:**

- **TPT source.** No `.cpp` or `.h` files were fetched or opened.
- **DeepWiki.** The brief rules it out. DeepWiki is AI-generated *from* the source and
  cites line numbers, so it is a code paraphrase. See §5.1.
- **`~/code/claude/powder-toy-3d`.** Not opened.
- **Per-element numbers.** No per-element numeric constants are recorded.

**Disclosure.** The search engines volunteered source excerpts several times. They came
inline as search-result highlights from `Air.cpp`, from the heat section of
`Simulation.cpp`, from element files, and from one fork's diff. Those excerpts were
disregarded. Where a question could only be answered from them, it is marked **"not
established from prose"** below, even if the excerpt seemed to answer it. The main case
is the exact heat-conduction stencil, §2 row H2. Pick that open question up from a
prose-only source, never from memory of this session.

**Scale.** The brief's "~235k cells (612×384 at CELL=4 air resolution)" mixes up two
grids. 612×384 = 235,008 is the **pixel/particle** grid. jacob1 quotes "235008 particles"
as the maximum. The CELL=4 air grid is 153×96 = **14,688** cells, 1/16 of the pixel grid.

---

## 2. The tricks

Confidence levels:

- **H**: a developer said so in prose.
- **M**: several consistent player or contributor statements, or a strong inference from
  developer prose.
- **L**: a single user claim.

| # | Trick | What it buys | Trade-off it accepts | Source | Conf |
|---|---|---|---|---|---|
| **S1** | **A particle array plus a per-pixel index map (pmap)**, with the element type packed into the low bits of each map entry and the particle index in the high bits | A neighbour's *type* is one map read with no dereference into the particle array. Most interaction checks never touch the particle record. | Element count is capped by the type bits (historically 1 byte, about 256 elements; later widened, since saves carry `pmapbits`). One occupant per map slot. | jacob1, forum thread 14646 (2012) | H |
| **S2** | **A second index map for energy particles** (photons) | Light, neutrons and similar can sit on top of matter without the stacking logic or the main map having to handle it | A second full-resolution map, and a class of overlap bugs (jacob1 hoped one day to remove it) | jacob1, thread 14646 and thread "Layered Elements?" (2012) | H |
| **S3** | **A fixed-size particle array that is never reallocated.** The loop runs only up to a "last active index", and that index **goes down** when particles are deleted. | No allocation churn and constant memory. The tail of the array beyond the highest live index costs nothing. | Dead slots *below* the high-water mark are still visited. Memory is the same at 0 or 235,008 particles. | jacob1 and mniip, thread 17559 (2013) | H |
| **S4** | **Free-slot reuse** (a free list) | O(1) create and delete | Particle IDs (and so update order) drift away from screen order as things are created and destroyed. Saving or stamping **re-packs IDs in row-major order**, which changes behaviour: this is the whole "subframe order" phenomenon. Exact reuse order (LIFO or lowest-first): not established from prose. | Subframe forum threads 27817 and 27116; subframe-mod README ("particle order reloading") | H (reuse and reorder) / — (policy) |
| **U1** | **A single serial in-place pass in particle-ID order.** There is no double buffer. A move writes the map immediately and later particles see it. | No conflict resolution at all. Every interaction has a total order, so any rule is legal, including non-local ones. | Order bias (players see "subframe" artifacts; 100.0 fixed "gaseous elements trending down and right"). It cannot be parallelised: "Movement has to happen one particle at a time." | Design FAQ ("single total order … subframe mechanics"); jacob1, #541 and #826 | H |
| **U2** | **Per-frame countdowns run as a separate between-frames step**, not inside element logic. The SPRK life countdown and the life-decrement property are examples. | Timer semantics don't depend on particle-ID order. A spark lives N *frames* regardless of where it sits in the array. | One more full-array sweep per frame | LBPHacker, thread 27116 (2024) | H |
| **A1** | **Air on a 4×4 coarse grid** (pressure, velocity, optional ambient heat), updated once per frame before particles | 1/16 the cells. "Pressure updates are really laggy on a 1x1 grid. It was made this way to prevent lag." A 1×1 grid is "16x slower" and would also make everything propagate 4× slower in pixels. | One-pixel walls can't fully block air. Pressure is constant within each 4×4 block. | jacob1, threads 14646 and 21595 | H |
| **A2** | **The air step is double-buffered.** It reads `pv/vx/vy`, writes temporary output arrays, then copies back. | Order independence *within* the air step | A full copy per frame. Residual directional bias still came from asymmetric stencils ("fix some air simulation asymmetries", 98.0; "far-away air heat … only one direction", 99.1). | jacksonmj, thread 238 p.7 (2014); jacob1, #826; release notes | H |
| **A3** | **Particles write into air inside their own update** (drag and air-loss coupling), after the air step | No separate scatter pass. The coupling costs a read-modify-write of one coarse cell per particle. | Order-dependent accumulation (fine on a serial CPU) | jacksonmj, thread 238 ("particle interactions happen, which may modify air data") | H |
| **H1** | **Temperature lives on the particle** and moves with it for free | No separate heat-transport step | — | Wiki/forum semantics; PR #976 discussion | H |
| **H2** | **Heat conduction is stochastically gated per particle per frame by its conductivity.** Conductivity runs from 0 (none) to a maximum (fastest). The **temperature-transition check rides on that same gated step**: a low-conductivity element checks melt and boil only on some frames. | It amortises both conduction and transition checks over frames. Conductivity becomes a *rate*, at no extra cost. | Noise. A high-conductivity element checks transitions every frame and can **oscillate boil↔condense every frame** (#998, VIRS); the developers called it a "weird engine bug". **Stencil shape (all 8 neighbours averaged vs one sampled neighbour) is not established from prose.** Prose says conduction "averages" (#976) and is heat-capacity-weighted with "no phantom heat" (jacob1, #976). | jacksonmj, thread 5301; JasonS05 and jacob1, #998; jacob1, #976 | H (gating + coupling) / M (averaging) / — (stencil) |
| **H3** | **Fast conductors are special-cased with longer reach.** HEAC moves heat "over a greater distance than normal". GOLD, PTNM and SLCN pass a spark further the same way. | Speeds signal and heat beyond the basic one-step limit, but only where an element asks for it | Per-element code. Raising the conductivity column alone doesn't reproduce it (thread 27274). | EnganK and IEATDIRT, threads 27274 and 320610 | M |
| **H4** | **Ambient heat is a separate coarse field on the air grid**, opt-in. Insulator blocking is a per-block **count**: about 8 insulator pixels per 4×4 block blocks it. | Regional heat for 1/16 the cost | Blocky. Needs 2-px-thick insulation. Leaked into walls (bug). | jacob1, threads 290178 and 290734 (2015) | H |
| **H5** | **A cheap liquid heat-convection rule**, limited to the 1-px neighbourhood (99.1) | Hot liquid stratifies without the air solver | Mechanism details not established from prose | Release notes 99.1 | M |
| **H6** | **Heat simulation can be switched off** ("legacy mode") | Historically a speed option | Breaks most saves. "Clear sim" forces it back on. | plypencil and jacob1, threads 4377 and 249874 | H |
| **G1** | **Newtonian gravity on the 4×4 grid via FFT** (fftw3f, the "GRAVFFT" build), run on **its own thread**. Particles read the previous result, so gravity lags one frame. | An O(N log N) global solve, overlapped with the main loop. "With GRAVFFT, Newtonian gravity is pretty fast." | Without FFT it is "very slow" even at 4×4. The thread lag is visible: a photon stream takes a full frame to react. The FFT build was once left out of releases because of binary size. | Design FAQ; jacob1, threads 249874, 21595 and 22265; jacksonmj, thread 159724 | H |
| **T1** | **The simulation is single-threaded.** Gravity, rendering (since 99.0) and paste previews are the only threaded parts. | Determinism of order and simplicity | Bound by one core. "Many people … have tried and failed" to multithread it. A multithreaded design would break every save. | Design FAQ; LBPHacker on Steam (Dec 2025) | H |
| **T2** | **A separate render thread (SRT)** works on a snapshot: "only copy the live portion of parts". It is disabled when any Lua graphics hook exists. | Fancy-mode rendering overlaps simulation. Snapshot cost is proportional to the high-water mark, not to NPART. | Disabled by Lua. Particles flickered at first. | 99.0 release notes; design FAQ | H |
| **R1** | **A faster RNG** (94.0). Before that, results depended on glibc `rand`, so outcomes varied by platform. Since 98.0, an "ensure determinism" save flag stores the RNG state and frame count. | Cheaper random rolls everywhere. Reproducible replays when opted in. | Determinism is opt-in, and it is **stateful**: order and RNG sequence must match exactly. | 94.0 notes (thread 23230); mniip, thread 248079; design FAQ (determinism "not had") | H |
| **R2** | **Probabilistic per-frame actions as the general amortiser.** Reactions fire with 1/N chance (the release notes quote one at 1/20000), and transitions are gated by conductivity (H2). | A rate expressed without timers or counters. Cost scales with how often something happens, not how many things could. | Noise. Rate is coupled to frame rate. | 100.0 notes; #998 | H |
| **E1** | **Each element is a property-table row plus an optional per-element update function** (and graphics function). Elements without an update function are cheaper, and developers moved interactions to the *rarer* partner to drop update functions: "fewer functions being called". | Uniform properties (movement, air coupling, transitions) handled generically. Custom code only where needed. | Interaction placement changes semantics with stacked particles. Per-element code doesn't parallelise ("all if statements and loops"). | jacksonmj, thread "Layered Elements?"; jacob1 and moonheart08, #541 | H |
| **E2** | **One hot, fully inlined particle loop.** Factoring helpers out of it caused about a 10% slowdown, because the compiler could no longer inline them. Fixed by hiding them again. | About 10% | Readability | Commit message 1774110 (LBPHacker, 2026) | H |
| **E3** | **A stacking check.** More than a small number of matter particles in one pixel turns into BHOL, with exemptions for some elements. | Bounds the worst case (stacks were "used to cause ridiculous amounts of lag") | Lost an "alloy" exploit players liked | jacksonmj, jacob1 and boxmein, threads 221380 and 216803 | H |
| **V1** | **Rendering cost is real, so it is decoupled from the simulation.** Fire, glow and blur ("fancy") effects are CPU-rendered. In 2014 one user measured `render_fire` at 45 ms on CPU versus 11 ms for the particle update. 99.2 renders the sim at a lower rate than the UI. 99.0 "fix saves that abuse extreme spark effects to lag the game". | Display can be reduced to "nothing" mode for speed (jacob1's first tip) | Fire effects accumulate per render tick, so the tick rate changes how they look (99.2 fix) | Design FAQ; jacob1, thread 249874; tugrul_512bit, thread 238 p.7; 99.x notes | H (decoupling) / L (the 2014 timings) |
| **P1** | **Known bottlenecks** | — | Water equalisation is "so laggy and doesn't do much"; it is reset off on clear-sim and only got a bug-fix speedup in 100.1. The 1×1 air grid is 16× slower. A bigger world gives "double or triple the lag", so cost is **proportional to area in practice**. Ambient heat costs "maybe a little". Players report lag "even if [particles] are static" (L), which suggests no sleeping. | jacob1, threads 249874, 21595 and 295923; Steam thread | H / L |

**Not found in prose:**

- **Dirty rectangles or particle sleeping.** No evidence TPT has either. The static-lag
  report and "cost ∝ world size" suggest it does not.
- **How a moved particle is kept from updating twice in one frame.**
- **The pressure-transition schedule.**

Treat all three as unknown, not as absent.

---

## 3. Verdicts for granular

Our constraints:

- GPU-parallel propose/commit.
- Gather-only: no atomics, no scatter.
- Bit-identical determinism.
- Exact per-material conservation (strong min==max).
- No float in kernels.
- Materials are table rows.
- 2048²+ worlds.

| # | Verdict | Reasoning |
|---|---|---|
| S1 pmap type-in-entry | **ALREADY HAVE** | Our cell *is* the map entry. The material byte is inline, so a neighbour read gives the type with no indirection. That is TPT's trick taken to its limit. |
| S2 energy map | **REJECT (for now)** | It exists to allow overlap. We have no energy particles, and a second plane is ~+25% traffic (A.1.4). Revisit only with the ballistic layer, which would be a list, not a plane. |
| S3 high-water mark | **ADAPT → activity tiles** | It is the CPU form of "skip what's dead". Our form: a per-tile active bit written by commit from "anything moved or changed here", dilated by maximum reach, consumed via indirect dispatch. It must be a conservative superset derived from time-t state (TPT_ARCHITECTURE §4.5). TPT gets little from this in practice (P1: cost ∝ area), so treat it as *our* gain, not parity. |
| S4 free list | **REJECT** | It is the source of order drift and of TPT's breaking reorder-on-save. Our grid has no IDs, and that is why our saves can't reorder anything. |
| U1 serial in-place pass | **REJECT; ALREADY HAVE the alternative** | Propose/commit is the order-free replacement. TPT's own FAQ names interference and subframe bias as the price of U1, and says only a redesign "providing the old simulation as a fallback" could escape it. We are that redesign. Any rule that *needs* serial order (non-local INST/PSTN-style effects) needs a separate multi-pass design, not a port. |
| U2 between-frames countdown | **ALREADY HAVE** | Our `regB` decay ages are a per-cell, order-free countdown. Keep all timers on this path rather than inside reaction rows, so a timer never depends on which rule fired. |
| A1 4:1 air | **ALREADY HAVE** | Shipped. TPT's developer prose confirms 4:1 was chosen for cost, and that it also sets the propagation speed. Don't go finer. |
| A2 double-buffered air | **ALREADY HAVE (stronger)** | Ours is gather-only and integer, so it avoids TPT's residual asymmetry bugs by construction. Keep the hand-rolled bilinear sampling. |
| A3 particle→air writes | **ALREADY HAVE (as a gather)** | TPT scatters into air from each particle. We get the same coupling by a 16:1 reduction from the intent buffer (A.2.3). Never copy the scatter. |
| H1 temperature on the occupant | **ADOPT (that is the plan)** | The commit pass carries the 16-bit temperature with the cell, exactly as it carries `regB`. This is TPT's cheapest heat trick and it costs us one extra plane read and write in commit. Conservation hazard: a swap must move *both* temperatures. The temperature plane must ride the same exactly-once path as the cell (L7). |
| **H2 stochastic conduction gating** | **REJECT the gating; ADAPT the randomness into stochastic rounding** | See §3.1. |
| H2 transition on the gated step | **REJECT the coupling; ADAPT a hysteresis band** | See §3.1. |
| H3 fast conductors | **ADAPT as a column, not code** | If "fast" materials are wanted, run k diffusion substeps for the whole field, or give a per-material conductance column a wider range. Never add per-material reach code (it breaks zero-branch). Defer. |
| H4 ambient heat + insulator count | **REJECT the field (stands, A.1.4); note the count** | If ambient heat ever ships, TPT's "N insulator pixels per block" rule is exactly our existing 16:1 fixed-order integer reduction. It is free to adopt, because the reduction pass already exists for pressure. |
| H5 liquid convection | **ADAPT later** | It falls out of the existing density ladder if a density-rank modifier reads temperature (BUILD_ORDER step 12 "convection"). It is a guard, not a new pass. |
| H6 heat-off switch | **REJECT** | A world-semantics toggle is a save-compat trap (TPT forces it back on). Our verify harness can disable kernels instead. |
| G1 FFT gravity on its own thread | **REJECT (Newtonian gravity is out of scope); note the pattern** | TPT's lesson is "global solve on the coarse grid, consumed one frame late". On our side, *one frame late* is deterministic as long as it is defined as "propose reads field(t−1)". That is the same snapshot rule the air field already obeys (A.2.4). If any global solve is ever needed, use that, and use integer-safe FFT or multigrid in one serial encoder. |
| T1, T2 threading | **ALREADY HAVE (inverted)** | Our simulation is parallel and our render is a separate GPU pass. TPT's SRT copies a snapshot; we render straight from the committed buffer, which is already immutable until the next propose. Keep render reading only committed state. |
| R1 faster/stateful RNG | **ALREADY HAVE (strictly better)** | Our hash is keyed on coordinates and step: stateless, order-free, and nothing to save. TPT needed an opt-in mode that saves RNG state *and* frame count, because its RNG is a sequence. We should save the step counter (BUILD_ORDER step 13 already requires it). |
| R2 probabilistic amortisation | **ALREADY HAVE; extend carefully** | `regA`-decorrelated rolls are our version. Caution: TPT's rates are per frame, so they change with substeps. Ours are per step: keep every rate defined per step, and never scale it by batch. |
| E1 table + per-element fns | **ALREADY HAVE the table; REJECT the functions** | Function pointers on the GPU become divergence. TPT's own developers say its update code is "if statements and loops" that can't go to the GPU. The FAQ's extensibility via Lua is also what blocks TPT's threading. Custom behaviour stays a row. |
| E2 inline the hot loop | **ALREADY HAVE** | Our kernels are monolithic. The finding confirms it is worth a measurable ~10% on CPU. On Metal, check that helper functions stay `inline` and that no rule grows a non-inlined call. |
| E3 stacking check | **N/A** | One occupant per cell is a proven invariant (a bijection), so stacking can't happen. |
| V1 render decoupling | **ALREADY HAVE; ADAPT one rule** | Render runs per display frame and the simulation runs `--batch` steps. Take TPT's 99.2 lesson: any accumulating visual effect (fire halo persistence, glow decay) must be keyed on *render time*, not render-tick count, or a 120 Hz display doubles its decay. |
| P1 water equalisation | **REJECT (stands)** | Confirmed again as TPT's slowest feature. Our dispersion and interior-mobility rules already level water. |

### 3.1 What this means for our planned heat (16-bit plane, gather diffusion, transitions in commit)

1. **Does TPT sample one neighbour or all?** This is not established from prose. What *is*
   established: conduction is (a) **gated** by a per-particle chance that scales with
   conductivity, (b) **averaging** in character, and (c) heat-capacity-weighted so that no
   heat is created or lost. All three are serial-CPU conveniences.
   - **(b)** In a serial pass, "set me and my neighbours to the local weighted mean"
     conserves heat trivially, because nobody else touches those values in that instant.
   - **In parallel**, the same write is a **scatter** and races. A gather-only version
     must be written as **edge fluxes**. For each of the 4 edges, compute
     F(a,b) = −F(b,a) from immutable T_t, for example by always evaluating on the ordered
     pair (min index, max index) and negating for the other endpoint. Then each cell adds
     its own fluxes.
   - **Integer arithmetic plus exact antisymmetry gives exact heat conservation.** This
     is the gather-only equivalent of TPT's "no phantom heat".

2. **Would sampling one neighbour help us? No. It would hurt.**
   - It saves ALU on a CPU loop. On our GPU the 4-neighbour read of a 16-bit plane is
     coalesced and L1/L2-resident, and the kernel is instruction-bound, not
     bandwidth-bound (A.0: 38% of achievable bandwidth). Reading 1 neighbour instead of 4
     saves almost nothing.
   - A sampled neighbour must also be *agreed* by both endpoints, or conservation breaks.
     That means picking per **edge** from a shared hash, which is just a randomly gated
     4-stencil.
   - It adds noise and short-range anisotropy to exactly the two things heat is for:
     gradient fronts and their stall radius (A.1.2).
   - **Verdict: full 4-neighbour flux, deterministic.**

3. **Where TPT's randomness *is* useful to us: stochastic rounding.**
   - A fixed-point flux k·ΔT/…, with k a small conductance, truncates to 0 for small ΔT.
     Fronts then freeze short of equilibrium, and low-conductivity materials never quite
     equalise. That is the same symptom TPT avoids by gating.
   - **ADAPT:** compute the flux in higher precision. Round it up or down using a hash of
     (edge, step) compared against the remainder. The edge hash is shared by both
     endpoints, so the rounded flux stays exactly antisymmetric and exactly conserving.
   - Bias-free on average and deterministic. This is TPT's "chance scales with
     conductivity" moved into the least significant bit, where it costs nothing visible.

4. **Transitions.** Evidence from TPT (#998): when the transition check runs every frame
   and conduction is fast, a lone cell at the threshold **flips phase every frame**.
   Pressure feedback makes it worse.
   - Our plan evaluates transitions in commit from immutable T_t. That is correct for L1,
     but it has the same flip-every-step exposure.
   - **ADOPT a hysteresis band.** Give each transition separate melt and freeze thresholds
     in the row; TPT's two transition pointers already have this shape.
   - Optionally add a `regA`-decorrelated probability per step, so a boundary advances as
     a front rather than flickering.
   - Run the strong min==max test on a thermal-boundary scene. The symmetric
     create-and-destroy hazard (A.1.5) is precisely the #998 situation.

5. **Heat moves with matter.** This is ALREADY in the plan, and it is TPT's cheapest heat
   trick (H1). A pitfall from PR #976: when transport also *mixes* temperatures (TPT's PIPE
   "aggressively averages" what it absorbs), transport becomes the fastest conductor by
   accident.
   - Keep commit a pure transport of T: no averaging on a move or a swap.
   - Keep all mixing in the diffusion kernel.
   - A reaction that creates a product sets its T from a rule, never from an average of
     the movers.

6. **Rate is per step.** TPT's conductivity is per frame. Define ours per simulation step,
   so `--batch` and substeps don't change thermal behaviour (see R2).

7. **Don't build fast-conductor special cases (H3).** If one material must conduct far
   faster than others, the stable answer is multiple diffusion substeps for the whole
   field (gather-only, ~+0.01–0.03 ms each at 2048² for a 16-bit plane, unmeasured). The
   alternative is a conductance column with an explicit stability bound: k_max·4 < 1 in
   fixed point.

---

## 4. Ranked takeaways

- **No TPT trick beats our architecture on raw throughput.** Every efficiency trick TPT
  has is a way to make a *serial* loop cheap: the inline type, the high-water mark, the
  probabilistic gating, inlining, a coarse grid, and a background FFT. Its developers
  state the ceiling plainly: one core, and no path out without breaking saves.
- **The tricks that transfer are three.**
  1. Coarse fields for anything global. Already done for air.
  2. Moving temperature with matter. Already planned.
  3. Randomness to beat quantisation. New: use it as stochastic rounding of the heat flux.
- **Sparsity is ours to win, not a parity item.** TPT's cost is proportional to area in
  practice. Activity tiles (S3→ADAPT) are the one structural speedup that neither TPT nor
  our current build has.

---

## 5. Corrections to `TPT_ARCHITECTURE.md`

1. **§0 and §7 rely on DeepWiki, which this brief's rule rejects.** DeepWiki is generated
   from the GPL source and cites line ranges, so it is a code paraphrase. Facts that came
   *only* from DeepWiki should be marked "code-derived". The main ones are:
   - the semi-Lagrangian-advection-plus-diffusion description of the air step (§2.3);
   - the swept-path movement and can-move-matrix detail (§2.2);
   - the 4- or 8-neighbourhood heat conduction (A.1.3).

   This document found prose support for some of them: 4×4 air (jacob1), a
   double-buffered air step (jacksonmj), a free list and high-water mark (jacob1). It did
   **not** find prose support for the stencil shape.
2. **§2.1 table, "Empty space costs nothing" is overstated.**
   - Air, ambient heat and gravity cost full area every frame regardless of particles.
   - The particle loop visits dead slots below the high-water mark.
   - jacob1 says a larger world means "double or triple the lag".

   "Cost proportional to particle count" is true only of the particle loop, and only
   roughly.
3. **A.1.3: "conduction to the 4- or 8-neighbourhood, rate = per-element conductivity".**
   The *rate* claim is wrong in kind. Prose establishes conductivity as a per-frame
   **probability** of performing the conduction and transition step (§2 H2), not a
   coefficient on ΔT. The neighbourhood is **not established from prose**.
4. **A.1.1: ambient heat "nudging toward the block value by a small fixed increment …
   transfer rate scaled by local pressure".** No prose source for the pressure scaling
   was found in this pass. Mark it unverified. Prose *does* establish the per-block
   insulator-count blocking (H4), which A.1.1 omits.
5. **§2.1 "TPT carries an explicit 'ensure determinism' mode".** Correct, but add: it
   exists *because* the RNG is a sequence, and it works only by saving RNG state plus
   frame count (98.0+). The FAQ lists determinism as a property TPT does **not** have in
   general. This sharpens our advantage: a stateless hash has no state to save.
6. **§2.5 "Gravity … least interesting".** Fine for feel, but add the efficiency facts. It
   is a coarse-grid FFT on a background thread with a one-frame lag, and without FFT it
   is "very slow". This is the template for any future global solve (§3 G1).
7. **README line 18, "a particle array over a 612×384 = 235k-cell world".** Correct as
   pixels or particles. It should not be read as the air grid, which is 14,688 cells (§1).

---

## 6. Sources

**Developer FAQ and release notes:**
- LBPHacker, TPT design decisions FAQ — https://github.com/LBPHacker/tpt-design-faq
- Official Game Feedback (96.2–100.1 notes) — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=25431
- Official Game Feedback (94.0–96.1; "Use faster random number generator") — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=23230
- Changelog page — https://powdertoy.co.uk/Download/Changelog.html
- v99.0.376b release text (SRT, "only copy the live portion of parts") — https://github.com/The-Powder-Toy/The-Powder-Toy/releases/tag/v99.0.376b
- Commit message 1774110 (inlining) — https://github.com/The-Powder-Toy/The-Powder-Toy/commit/1774110c63807f865a4473f5a7d5b98a9825a972

**GitHub discussion text:**
- #541 GPU parallelisation — https://github.com/The-Powder-Toy/The-Powder-Toy/issues/541
- #826 simulation order — https://github.com/The-Powder-Toy/The-Powder-Toy/issues/826
- #976 pipe heat conduction (review text) — https://github.com/The-Powder-Toy/The-Powder-Toy/pull/976
- #998 VIRS/VRSG transition oscillation — https://github.com/The-Powder-Toy/The-Powder-Toy/issues/998
- #1043 energy conservation — https://github.com/The-Powder-Toy/The-Powder-Toy/issues/1043

**Forum (developer posts cited):**
- Element limit, pmap, 1×1 air (14646) — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=14646
- Gravity & pressure revamp (21595) — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=21595
- Faster (249874) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=249874
- FPS drop over time (17559) — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=2&Thread=17559
- OpenCL (238, p.7; jacksonmj on the air step) — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=7&Thread=238
- Conductivity (5301) — https://powdertoy.co.uk/Discussions/Thread/View.html?PageNum=0&Thread=5301
- Heat conduct problem (27274) — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=27274
- Most efficient way to cool/heat (320610) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=320610
- Insulator blocks ambient heat (290178, 290734) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=290178 , https://powdertoy.co.uk/Discussions/Thread/View.html?Post=290734
- Legacy heat removal (4377) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=65925&Thread=4377
- Graviton equations (22265) — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=22265
- FFTW (159724) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=159724
- Layered elements / stacking (221380, 216803) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=221380 , https://powdertoy.co.uk/Discussions/Thread/View.html?Post=216803
- Bigger sandbox (295923) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=295923
- Determinism question (248079) — https://powdertoy.co.uk/Discussions/Thread/View.html?Post=248079
- Subframe threads (27817, 27116) — https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=27817 , https://powdertoy.co.uk/Discussions/Thread/View.html?Thread=27116

**Third-party prose:**
- krawthekrow, Subframe — https://krawthekrow.github.io/subframe.html
- TPT Subframe Mod README (feature list only) — https://github.com/krawthekrow/TPT-Subframe-Mod
- Steam: "game lags but not using full potential" (LBPHacker and jacob614 replies) — https://steamcommunity.com/app/1148350/discussions/3/6471190689353329563/
- Steam: static-particle lag claim (user, L) — https://steamcommunity.com/app/1148350/discussions/0/4413046572164491104

**Deliberately not opened:** TPT source (`Simulation.cpp`, `Air.cpp`, element files), DeepWiki, and `~/code/claude/powder-toy-3d`. Source excerpts that search tools showed inline were disregarded (§1).
