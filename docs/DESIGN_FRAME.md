# The design frame

## THE FRAME IN ONE SENTENCE

**The whole game is one table of local rewrites — match a bounded neighbourhood by
*property*, fire with a *weight*, and give every output cell a *source* that is either
transported from what was matched or explicitly authored — so every decision that
currently feels arbitrary is an unfilled slot in a fixed, finite schema; the choice of
which overlapping matches actually fire belongs to the engine and never to a material;
and the only numbers you are allowed to invent are the ones that are neither a rank nor
a ratio, which you fit against a measured target instead of guessing.**

Read that twice. The first two thirds are the structure. The last clause is the part
that answers "how do I know what value to set it to", and it is a different kind of
claim from the rest — see §6.

---

## 1. THE PRIMITIVES

Three, plus a method. If you find yourself needing a fourth primitive, you have found a
missing pattern-language feature — go add it for everyone rather than adding a principle.

### Primitive 1 — The pattern is over PROPERTIES, modulo SYMMETRY, with a WEIGHT

A rule's left-hand side names a small set of relative offsets and a predicate on each.
Not `MATERIAL_SAND` — `mobile`, `denser than the cell below`, `in set [burnable]`,
`fuel > 0`, `fewer than 3 supporting neighbours`.

A rule may never name a material identity and may never name an absolute coordinate.

You author one representative of each symmetry orbit and declare the group (mirror /
8 rotations / unordered pair); the engine expands it. Every rule carries a firing
weight, evaluated as a hash of `(interior gid, sub-step, seed)` — never a stream.

Three consequences worth stating separately because they are load-bearing:

- **Table size is O(behaviours), never O(materials²).** Adding a material is adding a
  row to the vocabulary plus setting some set-membership bits. Adding a *behaviour* is
  adding a rule. Different acts, different costs, kept separate.
- **A guard may read anything in the matched neighbourhood, including two different
  channels of the same cell.** This is where the rewrite spine beats a
  materials-×-mechanics *matrix*. Wet sand needs moisture to modulate friction; sealed
  water needs pressure to modulate the boiling threshold; fire needs heat to modulate
  density. Every one of those is a two-channel guard, which is one predicate, not a
  new dimension in a table. Cross-coupling is cheap here and it is expensive in every
  frame that models a material as a *row of coefficients*.
- **The count of materials requiring a hand-written kernel branch is simultaneously the
  expressiveness bug-count and the SIMD divergence cost.** One number, target: no new
  literals per material added. This is the one place where "is this design good?" and
  "is this fast?" are the same measurement.

### Primitive 2 — Every output cell has a SOURCE, and there are only three kinds

When a rule fires, each cell it writes must answer one question: *where does this byte
come from?*

| Source | Meaning | Conservation |
|---|---|---|
| **TRANSPORTED** | a byte already in the matched neighbourhood, permuted | free — a permutation cannot create or destroy matter, so the existing per-(material,tint) byte-multiset check passes *by construction* |
| **AUTHORED** | a new value written | this is the *only* place matter can be created or destroyed, so it is the only place owing an explicit conservation clause |
| **TRANSPORTED-WITH-DECREMENT** | the byte carries through, one channel steps | the default you should reach for; it is how a rewrite gets a *budget* |

This single question is the antidote to the stated pain. The hundred downstream
decisions do not disappear — they become the *same* three-way question with a stated
default, asked once per output cell. "Element creation feels arbitrary" is the symptom
of having no schema. This is the schema.

The classic three verbs (swap / copy / change) are not primitives; they are the
observable shadow of this question. Swap = both outputs transported. Copy = one
transported, one authored as a duplicate. Change = authored in place.

**Two riders, grafted in because Primitive 2 is stronger than it looks:**

**2a. The conservation clause is a GENERATOR, not a checkbox.** When an authored write
does not balance, the residue is not optional — you must ship it. Dry wood leaves only
about 0.4–2.3 % of its mass as ash; the other ~98 % leaves as CO₂ and water vapour
(EPA AP-42 and the wood-fuels literature). So `wood → ash` is ~98 % unbalanced and the
frame *forces* `wood → ash + smoke`. Smoke is derived, not decorated. The same machinery
independently forces steam from a lava quench, hydrogen from acid-on-metal, and slag
from melting. You ship them because the mass had to go somewhere; they look good as a
bonus.

**2b. A destructive channel with no in-world source is structurally bounded.** If nothing
in the world *mints* acid strength, a puddle dissolves a bounded number of cells and
stops — regardless of tuning. The genre's classic failure mode ("everything ends up as
rubble at the bottom of the screen", Purho, GDC 2019) is prevented by a schema slot
rather than by nerfing numbers until it stops hurting. This is the world-scale version
of TRANSPORTED-WITH-DECREMENT, and it is why §5's checklist asks about sources and sinks
before it asks about rates.

### Primitive 3 — Arbitration is ONE GLOBAL ENGINE POLICY, never a material's business

Two rules can match overlapping cells. Something must decide which fires. That decision
is *parallel redex selection*, it is the hardest engineering problem in the project, and
it is exactly one policy for the whole game. A rule states a *relation*; the engine
resolves it. A rule never states who moves, who wins, or in what order.

Three strategies, all of which this project has already met:

| Strategy | Arbitration | Price | granular |
|---|---|---|---|
| **Partitioned** — tile so redexes cannot overlap | free | max pattern radius = the tile | Margolus 2×2 |
| **Speculative + arbitrated** — everyone matches, an arbiter picks winners by stable tie-break | a pass (66 % of measured cost) | pattern radius unbounded | propose/commit |
| **Sequential** — fire one redex at a time | free | update order leaks into player-visible content, forever | every CPU falling-sand game |

Because rules may not name coordinates, the tie-break must be a pure function of
`(interior gid, sub-step, seed)`. `pc_hash` currently keys on the *absolute* coordinate
(`gid + u.halo`), so `--halo` — an implementation detail with no physical meaning —
silently changes every tie-break. Under this frame that is not a physics bug and not a
tuning bug; it is a **category error the frame forbids structurally.**

The symmetry rule has two halves and they are the same rule seen from opposite sides:

- **Preserve** everything with no physical meaning: halo thickness, threadgroup shape,
  batch size, dispatch order, process identity, GPU contention. Five of six already
  proven; the sixth is the `--halo` bug.
- **Break** everything with no physical *preference*: left/right, which-diagonal-first,
  which-of-two-tied-grains-wins. A rule that preserves those produces artefacts —
  leaning piles, machined 45° pyramids, water that always takes the left channel.

`FINDINGS` records "exactly 0.000 centroid drift over 24 seeds" as a quality result. It
is a *measurement of an unbroken reflection symmetry*. Margolus's `kRoughness` is a
hardcoded `constexpr 0`, so its seed is dead code and the pile has nothing to break its
own symmetry with. **The `--halo` bug and the machined pyramids are one defect seen from
two sides: one symmetry wrongly broken, one wrongly preserved.** One hash keyed on
`(interior gid, sub-step, seed)` fixes both halves.

### The method (not a primitive): the MEASURABLE CORPUS

Before freezing the pattern language, write 20–30 named behaviours in plain English that
the table MUST express. Then — and this is the graft that the frame did not originally
have — **give every entry a numeric acceptance criterion in physical units**:

> a dry sand pile rests at 34° ± 3°
> a 1 m basin of water levels to within one cell in under 1 s of world time
> a flame front advances 3–5 cells/second along oil and stops at stone
> one brush of acid opens a hole a player can walk through and then stops
> a 32-cell slab of sand falls as a coherent solid, losing no more than 2 cells of edge

Then every candidate primitive is judged by which corpus entries it unlocks, not by
taste; the language has a definition of done with no partial credit; and — the important
part — **every weight in the table has a unit, a target, and a falsifiable fit.**
`--verify` and `--bench` stop being a regression suite and become the tuning instrument.

The Margolus result was the cheap version of this lesson, learned the expensive way: the
behaviour "a falling column decides together" is a pattern quantified along a ray,
`[mobile]^k [passable] → shift the run down one`, whose left-hand side is unbounded in
one direction. A partitioned strategy caps pattern radius at the tile, so that rule is
not slow in Margolus — it is *inexpressible*, and so is every ballistic displacement,
for the same reason. One question against a corpus ("does any behaviour need a pattern
unbounded along a ray?" — yes: falling columns, liquid levelling, explosion digging)
would have disqualified partitioned scheduling before either kernel was written.
Ray patterns, channels and cell width are the expensive versions of that lesson still
waiting.

---

## 2. WHAT THIS UNIFIES

Things that stop being separate features:

1. **Movement and chemistry.** A swap is a rewrite whose outputs are all transported; a
   reaction is a rewrite with at least one authored output. The propose pass *already
   computes every blocked move* — a blocked match **is** the contact event — so
   reactions are a lookup on data the kernel is already holding, not a second grid
   traversal. Contact is a failed move.
2. **Phase change, corrosion, combustion, growth, staining, rusting, wetting, structural
   collapse.** All rules with authored outputs, differing only in guard and weight.
   There is no melting subsystem, no fire subsystem, no growth subsystem.
3. **Buoyancy in all its forms.** Sand sinking, oil floating, gas rising, lava under
   water, mixed-column self-sorting: ONE rule whose guard is a property comparison and
   whose outputs are both transported. N density numbers, not N² pair rules.
4. **Friction, viscosity, cohesion, dispersion, "stickiness".** Not five properties —
   see §4 Q4 for the correction that keeps this honest: they are three distinct
   mechanisms wearing one name, and knowing which is which is most of the tuning skill.
5. **Repose angle, water's period-2/period-4 shimmer, fizzy lateral fronts, machined
   pile flanks.** Not four cosmetic bugs. A rewrite system in which every rule fires
   with probability 1 under a deterministic strategy must reach a fixed point or a short
   cycle — which is *precisely what was measured*. Three missing mechanisms, one
   diagnosis.
6. **"Materials are data, not code" and "divergence scales with material count."**
   Literally the same statement. One rule form is one code path; the material count is a
   table size.
7. **Margolus vs propose/commit.** Not "two GPU tricks" but the textbook choice between
   partitioned and speculative-arbitrated parallel rewriting. That reading retro-predicts
   all three headline spike results: the venetian-blind striping, the structural
   inexpressibility of `canFallChain` in 2×2, and commit costing 66 %.
8. **The `--halo` bug, "no action at a distance", and "the engine eats the complexity."**
   One invariant: rules quantify over properties and relative offsets only. A rule that
   cannot name a coordinate cannot break halo-invariance.
9. **Inheritance, tags, variants, "wet wood", "molten steel", "one metal not fifteen."**
   All the same act: property-set membership. A variant is a neighbouring region of
   property space, not a new entity.
10. **Fields, ballistic particles, rigid bodies.** Not three unrelated phase-2 ambitions
    but one category — outside machines attached by guards and boundary rewrites — with
    one uniform price and one admission test (§7).
11. **Smoke, ash, slag, steam.** Mandatory bookkeeping, not decoration (Primitive 2a).
12. **Real physical constants and "what number do I type?"** Split into three classes
    with three different answers (§6). Two of the three classes stop being decisions at
    all.

---

## 3. THE SHAPE OF A RULE

```
rule NAME
  pattern   { offset: predicate, ... }        # properties only, no material literals
  symmetry  mirror | rot8 | unordered | none  # engine expands
  guard     <boolean over matched properties and channels, incl. cross-channel>
  weight    <constant, or actor.rate × victim.susceptibility>   # see Q3
  outputs   { offset: TRANSPORTED(from) | AUTHORED(value) | DECREMENT(channel) }
  clause    "<what the mass ledger does>"     # required iff any output is AUTHORED
```

Two closures that the original formulation left open and that this document fixes:

- **The weight combinator.** A weight is at most a product of two factors, one drawn from
  each side of the match: the actor's *rate* and the victim's *susceptibility*. Anything
  needing three factors is a missing set membership. This is the same shape as the
  well-worn "one mechanism, one column" discipline visible in The Powder Toy's published
  property schema (`Hardness` for acid, `HeatConduct` for heat, `Flammable` for fire —
  <https://powdertoy.co.uk/Wiki/W/Flammability.html>), now with a stated arity bound.
- **Material-vs-channel.** When a rewrite changes something's *state* rather than its
  *identity*, prefer a channel. Burning wood is wood with a fuel channel, not a
  `burning_wood` material. Wet sand is sand with a moisture channel, not `wet_sand`.
  The competing encoding is combinatorially fatal — wet sand, wet gravel, wet flour, wet
  ash, wet salt — and the tell is whether the property is orthogonal to identity. If two
  materials could both have it, it is a channel.

---

## 4. WORKED DERIVATIONS — the full battery

This is the proof of value. Where the frame genuinely does not answer, it says so and
marks the question OPEN rather than papering over it.

---

### Q1. How should fire work?

Four rules, one vocabulary row, one channel. Zero new principles.

**(1) Motion.** Fire is a gas-class row: probe ladder up + up-diagonals, guard is the
standard buoyancy comparison, both outputs TRANSPORTED. Zero fire-specific movement code.

**(2) Ignition.** `pattern [self ∈ {fire}, neighbour ∈ [burnable]]`, symmetry `rot8`.
Weight = `fire.spreadRate × neighbour.flammability` (the two-factor combinator).
Outputs: self TRANSPORTED; neighbour AUTHORED as fire, with `fuel` seeded from the
neighbour's burn-duration property and its burn-into product stamped into a second
channel so burnout knows what it was.
Clause: *one burnable byte destroyed, one fire byte created; cell count conserved,
material identity deliberately not.*

**(3) Burn.** `pattern [self ∈ {fire}, fuel > 0]` → self TRANSPORTED-WITH-DECREMENT.
No neighbour, no guard.

**(4) Burnout.** `pattern [self ∈ {fire}, fuel == 0]` → AUTHORED from the stamped
burn-into channel. Wood gives ash, oil gives smoke, no per-material burnout rule.
**And here Primitive 2a does real work:** `wood → ash` is ~98 % mass-unbalanced, so the
correct output is `ash + smoke`, with smoke carrying the missing mass upward. The
residue is derived, not chosen.

**(5) Extinguish.** `pattern [fire, water]`, symmetry `unordered` → AUTHORED steam,
AUTHORED empty. **Weight 1** — this is a load-bearing interaction the player must be
able to plan on, so it does not get a probability. (Purho's oil-lamp fix: things a
player plans around get made deterministic on purpose.)

**Fire does NOT get a temperature field.** Every rule above is a bounded rewrite; a
field is an outside machine you have not earned (§7). Combustion needs a *budget*
(fuel), which is a channel; melting/condensation need a *gradient*, which is what buys
the field.

**Convection — the honest part.** Fire spreads upward faster than sideways because hot
gas is buoyant, i.e. density must be a function of the heat channel. In a
materials-×-mechanics matrix that is a forbidden cross-term. Here it is a guard reading
two channels — legal, cheap, one predicate. But it *does* require a heat channel, so
"fire ships with zero extra bytes of grid" is true only for the non-convecting version.
State the choice; don't discover it.

Anchors, all facts: paper autoignition ≈ 220–250 °C, wood ≈ 300 °C; dry-wood heat of
combustion ≈ 16 MJ/kg vs gasoline ≈ 44–47 MJ/kg
(<https://www.engineeringtoolbox.com/wood-combustion-heat-d_372.html>,
<https://www.engineeringtoolbox.com/fuels-higher-calorific-values-d_169.html>), so oil
holds roughly 3× wood's budget per unit mass. That ratio is derivable; see §6, class B.

---

### Q2. What happens when lava meets water? Justify every product.

**Motion is free.** Both are liquid rows with densities; the one buoyancy rule puts lava
under water and above mercury with zero authored code.

**Contact is one rule.** `pattern [lava, water]`, symmetry declared `unordered` — and
the frame makes you *declare* it rather than discover it. (Directional would mean lava
falling into water differs from water falling into lava. Default unordered; state the
choice.) Weight `p` is the entire design of the interaction: `p → 1` gives an instant
machined crust, small `p` gives a ragged spitting front, which is what it should look
like.

**Products, each justified:**
- *Count* is forced by the conservation clause: two cells in, two cells out.
- *Sourcing* is forced by Primitive 2: neither byte survives, so both are AUTHORED, so
  both owe a clause.
- *Identity* comes from real constants, and this one is genuinely derivable because it
  is a **ratio** (§6 class B). Water absorbs 4.18 kJ/kg·K × 80 K sensible + 2257 kJ/kg
  latent ≈ 2.6 MJ/kg. Basalt sheds ≈ 1000 J/kg·K × 500 K + ≈ 400 kJ/kg latent heat of
  crystallisation ≈ 0.9 MJ/kg. So 1 kg water quenches ≈ 2.9 kg lava; at basalt
  2900 kg/m³ vs water 1000 kg/m³, **one water cell quenches almost exactly one lava
  cell.** The most playable possible ratio fell out of reference constants with no
  tuning pass. Honest bound: basalt specific heat is cited anywhere from 840 to
  1450 J/kg·K depending on temperature and composition, so this is "about 1:1" — a
  defensible default with a paper trail, not a derivation.
- *Better sourcing for stone:* STAMP from lava's `freezes-to` channel, so "this lava came
  from iron so it freezes to iron" is free and there is no per-lava-variant rule.

**The expansion problem, surfaced not fudged.** Water is ~1000 kg/m³, steam at 100 °C is
~0.6 — a ~1600× volume expansion. On a fixed grid you cannot conserve mass *and* volume
through that. The frame will not let you write `1 water → 3 steam` without saying where
the extra cells came from, which is a bug class that otherwise ships as mysteriously
appearing mass. Three legal declarations: (a) 1→1 and accept compressed steam;
(b) 1→1 plus an impulse into the pressure/momentum machine, converting unrepresentable
volume into a quantity you have; (c) 1→N, declared mint, budgeted. (b) is what physics
does and is *why* lava hitting water should explode rather than fizzle. Which one is
right is not derivable — the frame narrows infinity to three and you pick.

**Crust self-limits with no extra authoring.** Once a stone cell exists between them, the
`[lava, water]` pattern no longer matches. That is locality doing design work, not a
rule anyone wrote.

---

### Q3. I want to add ACID. What exactly do I need to decide, and what falls out free?

Seven decisions, five with defaults, and the checklist provably terminates.

1. **Motion class:** liquid. The ladder already exists. Free.
2. **Density:** look it up (sulfuric acid 1840 kg/m³). A fact, not a decision — and per
   §6 class A, only its *rank* matters, so this is not even tunable.
3. **Which existing property sets does it join?** `[any_liquid]`. Not `[burnable]`.
4. **Which set does it need to exist?** `[corrodible]`. Note what just happened: you did
   not decide acid-vs-stone, acid-vs-wood, acid-vs-metal. You set **one bit per existing
   material with an obvious default**, and the rule count went up by one instead of by N.
5. **The rule:** `[acid, neighbour ∈ [corrodible]]`, `rot8`, neighbour output AUTHORED
   empty — or better, AUTHORED *dissolved-metal liquid*, which conserves and is free new
   content with its own edges. Clause required either way.
6. **THE decision, which the frame names as load-bearing:** what is the source of acid's
   *own* output?
   - TRANSPORTED → acid is a catalyst, never depletes, universal solvent, eats the
     world. This is the game-breaking colour of emergence, **caught here by inspection of
     one table column** rather than by playtest.
   - AUTHORED empty → consumed 1:1, safe but reads weak.
   - TRANSPORTED-WITH-DECREMENT on a `strength` channel → budgeted; the degenerate case
     is structurally impossible; "stronger acid eats more" is a channel value rather than
     a new material. **This is the answer**, and Primitive 2b explains why it is safe at
     the world scale too: nothing mints acid strength, so total destructive capacity is
     bounded by what the player placed.
7. **Weight:** `acid.corrosionRate × victim.susceptibility`. Glass and plastic get
   susceptibility 0 and are immune for free, no special case. Per-victim variation comes
   from reading hardness in the guard, not from more rules.

**Free:** acid sinks in water, floats on mercury, pools in basins, drips through a sieve,
and is itself dissolved by nothing — all implied by its position. Zero kernel lines.

**One honest correction to a tempting claim.** "A puddle of budget B dissolves exactly
B/resistance cells, a number a player can plan around" is *false*, because acid is a
liquid and it flows away from the contact site. The budget bounds the total; it does not
make the outcome plannable. If you want a plannable acid, that is a different material
(a gel — dispersion 0), and the frame tells you exactly which knob distinguishes them.

---

### Q4. Why does sand pile at an angle but water does not? Same mechanism or two?

**One table, two rules, and the difference is SET MEMBERSHIP, not the weight column.**
Sand participates in the diagonal-settle rule; water additionally participates in the
lateral-spread rule. Repose exists because sand has no way to move sideways on the flat;
levelling exists because water does. Both are transported-output rewrites; they differ
by which sets the material joins, which is Primitive 1.

That much is clean. **The value of the angle is where every candidate frame got it
wrong, and this is the correction that matters most, because it is the visible symptom
that started this whole exercise.**

`FINDINGS` reports repose at *exactly* 45°. Here is why, from the shipped code
(`ProposeCommit.metal` ~line 230):

```
const bool okDL = pc_passable(mDL, id) && pc_passable(mL, id);
const bool okDR = pc_passable(mDR, id) && pc_passable(mR, id);
if (okDL || okDR) { ... if (okDL && okDR) goLeft = hash(...) & 1; ... }
```

Diagonal legality is a **pure boolean function of five neighbour material IDs**. The
hash is consulted *only* to break a tie when both diagonals are legal. A configuration
is stable iff no cell has a legal move. 45° is the unique configuration in which no
grain has an empty diagonal. Therefore:

**Three knobs, three different effects. Confusing them is the single most expensive
mistake available here.**

| Knob | Mechanism | What it changes | What it does NOT change |
|---|---|---|---|
| **(a) Weight** — fire the diagonal with probability `p` | resampled every step | relaxation *rate*; piles look taller and thinner *while flowing*; fronts go ragged | the equilibrium. A metastable grain with `p < 1` crosses eventually, so a static pile still creeps to 45° |
| **(b) Conserved per-grain variation** — each grain carries a fixed mobility value in its tint bits, gating the diagonal | never resampled; transported with the grain | the fixed-point *set*. Creates pinning sites, lumpy irregular flanks, slopes ≥ 45° | it cannot produce slopes *below* 45° |
| **(c) Configuration-dependent legality** — slide only when support count < N, or when the adjacent column-height difference exceeds a threshold | changes the predicate | the equilibrium angle, in **either** direction. The threshold *is* the repose angle | nothing — this is the only knob that actually sets the number |

Plus a hard constraint: **with a radius-1 stencil, 45° is the shallowest achievable
slope**, because a grain can only ever move 1 across per 1 down. Getting to real dry
sand's ~34° (28–34° is the standard range for loose dry granular material; see USBR
HYD-299, <https://www.usbr.gov/tsc/techreferences/hydraulics_lab/pubs/HYD/HYD-299.pdf>)
requires a `(2 across, 1 down)` move — a stencil-radius change, structurally impossible
in Margolus and needing its own conservation argument in propose/commit.

This is not speculation. Devlin & Schuster built exactly knob (a) on a modified Margolus
neighbourhood and published what it does: two transitions — the vertically-stacked ones
— topple only with probability `p`, all others always fire. Their result, verbatim:
*"As the value of p decreases, the sandpile becomes thinner and taller as a result of
particles resisting topple... Over time, the grains will settle as they will eventually
come to a stable configuration."* And in the conclusions: *"This causes elongated piles
and longer settling times as the probability to topple decreases."*
(<https://arxiv.org/abs/2008.06341>, *The Computer Games Journal*.) Elongated piles and
longer settling times — a **transient** effect. Not a different equilibrium.

**So the prescription is:** knob (b) to kill the crystalline look (cheap, uses the tint
field that is already conserved and already regression-tested), knob (a) for ragged
fronts and fire spread (cheap, and it is what unsticks water — see below), knob (c) when
you actually want to *set* a number, and a wider stencil if you want to go below 45°.
Reach for them in that order; they cost in that order.

**Water's non-quiescence is the same family.** `FINDINGS` files period-2/period-4
surfaces as cosmetic. They are a Primitive-1 defect: the lateral test is "is the target
cell EMPTY", which admits potential-neutral swaps forever. A dead-flat surface has no
downhill, so it should be a fixed point *by construction*. Change the lateral guard from
"target cell is empty" to "target **column** is strictly shorter" — knob (c) again —
and the fixed point appears. Price it honestly: column height is not available in a
1-cell neighbourhood, so this costs a bounded lateral scan, the same class of cost as
`canFallChain`. And it is not cosmetic: a surface that never settles keeps its tile
permanently awake, so **water quiescence is a prerequisite for dirty-rect tile skipping**
and the main remaining optimisation buys nothing on water-heavy worlds without it.

---

### Q5. Should smoke rise? How does the simulation KNOW it should, without a "rises" flag?

Yes, and no flag — but the naive answer is wrong here and it is worth being precise,
because this is where a frame quietly assumes an atmosphere it never listed.

The buoyancy rule compares the mover against **the occupant of the target cell**. That
works perfectly between two occupied cells: ice 917 under water 1000 rises; sand sinks;
oil floats. But smoke's whole job is to ascend through *open air*, and in granular
`GR_EMPTY` is material 0 and the **density minimum** (the header states the ordering is
load-bearing). Smoke at 0.3 kg/m³ is denser than nothing, so a naive pairwise comparison
sends smoke **down**.

Buoyancy is a property of a body *in a medium*, and this world has no medium. Three
escapes exist; the frame picks the third and the other two are worth naming so nobody
re-litigates:

- **(i) Fill the world with an air material.** Correct, and expensive: it destroys the
  in-place write-skip and dirty-rect skipping, which `FINDINGS §4` names as Margolus's
  only remaining lever. Rejected on cost.
- **(ii) Special-case EMPTY as infinitely dense for upward movers.** A bare new
  principle, rejected on frame grounds.
- **(iii) Declare ONE world constant: ρ_ambient.** The sign of `(ρ_material − ρ_ambient)`
  selects which row of the motion ladder the material uses — the gravity-aligned probe
  set or the gravity-inverted one. Empty stays empty, the write-skip survives, and the
  rule still contains no material literal and no "rises" flag. **The simulation knows
  smoke rises because 0.3 < 1.204 and that comparison picks a probe direction.** One
  constant, one comparison, and it is the same comparison that makes sand fall.

Dispersal — smoke thinning and fading rather than pooling under a ceiling forever — is
also free: a lifetime channel with TRANSPORTED-WITH-DECREMENT plus a weighted lateral
rewrite, both existing mechanisms.

**Honest rider:** static-density smoke rises forever. Real smoke stops when it cools to
ambient, which means smoke's effective density must read the heat channel — the same
two-channel guard as Q1's convection. Free structurally; costs a channel.

---

### Q6. A sealed container of water is heated past boiling. What happens?

**Partial. The frame gets the shape right, gets one third of the content, and names the
missing prerequisite precisely.**

*What it yields:* with no temperature field (which §7 forbids you from building yet),
"heated" means contact with a `[hot]`-classed cell, so the rule is
`[water, neighbour ∈ [hot]]` with weight `p` → water AUTHORED steam. That is arguably
*more* correct than a field, since real boiling nucleates at the hot surface. Steam is
less dense, the buoyancy rule lifts it, it packs against the lid.

*What it does not yield, and why:*

- **Expansion.** The clause defaults to 1-in-1-out, so the steam occupies exactly the
  volume the water did. But expansion *is* boiling. The frame forces you to notice the
  extra cell is not free (Q2) and offers three declarations — it does not supply the
  ratio. **The ratio is a dimensional quantity; §6 class C; fit it.**
- **Superheating.** Sealed water past 100 °C does not boil, it superheats, because the
  boiling point rises with pressure (at 10 bar, saturation is 179.9 °C — standard steam
  tables). Structurally this is *inside* the frame: it is a guard reading a pressure
  field, and Primitive 1 explicitly permits a guard to read a field. It is blocked on a
  prerequisite, not forbidden. **This is the difference between this frame and one built
  on a materials-×-mechanics matrix, where a threshold indexed by a second mechanic is
  not a cell in the table at all.**
- **Rupture.** Needs pressure, which is an outside machine. Correctly classified by the
  rate test (§7): back-pressure must equalise across a vessel within one visible step,
  so it needs many iterations per step, so it is a field and not a rule.

**Verdict: answered in shape, blocked on machine #1 (pressure), with one number (the
expansion ratio) named and not valued. The word "sealed" carries no meaning until
pressure exists — say so rather than shipping a container that flash-boils and sits
there.**

---

### Q7. How should an explosion work — what does it actually do to the world?

**The destruction half derives cleanly and is genuinely elegant. The throw half is an
outside machine whose parameters the frame names and does not value.**

*Derived for free:* an explosion **cannot** be an instantaneous disc, because rules read
bounded neighbourhoods and a radius-20 blast is a ~1200-cell pattern the arbiter would
choke on. So blast **must** propagate one cell per step — which means blast is just fire
with a different burn-into. A `blast` row with a `strength` channel that spreads to
`[destructible]` neighbours (self TRANSPORTED-WITH-DECREMENT, neighbour AUTHORED blast
with strength − 1) and authors empty or smoke behind it. Then:

- radius = initial strength ÷ decrement rate
- falloff = the decrement
- ragged vs machined edge = the weight
- shaped/directional charges = an anisotropic pattern
- digs further through coal than rock = `victim.susceptibility` in the two-factor weight

That is a complete, zero-invention answer for the digging half, and it independently
predicts the frame's own reading that explosion digging is the ray pattern turned
radial.

*Not derived:* the throw. Ejecta must move more than one cell per step, so by the rate
test they are outside machine #2. The frame supplies the **interface** — eject is
`[cell] → [empty]` plus a spawn; re-enter is `[empty] → [cell]`; the grid stays strictly
one-cell-per-step so the conservation and determinism arguments survive untouched — and
supplies **nothing about the contents**: how many particles, at what speeds, in what
angular distribution, with what drag. Those are exactly the arbitrary numbers the owner
is in pain about, and the boundary rewrite is a hole shaped like them. **OPEN.** The
mitigation is the corpus: give ejecta a measurable acceptance criterion ("a grenade
throws debris 2–3 m and it lands within 1 s") and fit.

*Also note what this costs you architecturally:* multi-cell motion is **not expressible
in the three sources**. A grain crossing 8 cells is a path traversal with collision, not
a transposition of adjacent cells. `pc_winner` enumerates exactly five adjacent source
slots and the entire conservation proof is written for a 1-cell stencil. This is why
ejecta are a separate machine and not "one more channel" — do not let anyone tell you
momentum is one column.

---

### Q8. Wet sand should hold a steeper slope than dry sand. Does the frame express that, or does "wetness" need a bespoke special case?

**Expressed, no special case, and the frame picks the right one of two encodings.**

Wetness is a **channel**, not a material row (§3's material-vs-channel test: moisture is
orthogonal to identity — sand, gravel, flour and ash could all have it — therefore
channel). Becoming wet is one contact rule: `[sand, water]` → sand TRANSPORTED with
moisture incremented, water TRANSPORTED-WITH-DECREMENT to empty at zero. Conserved,
budgeted, and structurally incapable of producing infinite wetness from one water cell.
Drying is a free TRANSPORTED-WITH-DECREMENT with a low weight.

**And now Q4's correction earns its keep.** The tempting answer — "wetness lowers the
diagonal's firing weight" — is knob (a), which changes the transient and not the
equilibrium, so wet sand would settle to the same 45° as dry sand, just slower. That is
the wrong answer and it would have shipped.

The right answer is knob (c): **wetness raises the support requirement.** Cohesion is
literally "this grain needs fewer supporting neighbours to stay put", so the diagonal
guard reads `supportCount ≥ f(moisture)`. Dry sand needs 2 supports; wet sand needs 1;
saturated sand needs 0 and holds a vertical wall. That is a guard reading two channels —
free under Primitive 1, forbidden in a coefficient matrix — and it moves the equilibrium
angle, which is what the question asks for.

**Honest bounds:** (i) real sand's repose rises continuously with moisture and then
*collapses* at saturation; a small integer support threshold gives you three or four
discrete states, not a curve. (ii) Dry sand at radius-1 is already at 45°, the shallowest
the stencil admits — so "wet holds steeper than dry" is only visible once dry sand is
brought *below* 45° by the wider stencil. Sequence those together or the feature is
invisible.

---

### Q9. Plants grow. Is that inside the frame or an exception to it?

**Unambiguously inside, and it is the case the budget mechanism was built for.**

One rule: `[self ∈ {plant}, budget > 0, neighbour ∈ [growable-into]]` with a weight;
self TRANSPORTED-WITH-DECREMENT on budget; neighbour AUTHORED plant with a derived
budget. There is no growth subsystem — it is a rule with an authored output, differing
from combustion and corrosion only in guard and weight.

Clause: matter created from nothing, which the frame forces you to declare — *or*,
better, consume an adjacent water or soil cell so it conserves. The conserving version is
both more defensible and more interesting, because it makes plants compete for a
resource, which is a whole mechanic obtained by choosing the honest option.

The budget does the same work it does for acid: without it, one seed tiles the world.
Caught by inspection of one column rather than by playtest.

Growing *toward light* is a guard on "empty above" (bounded, legal) rather than on a
light field (outside machine, not earned). Root-vs-stem is set membership. Fruit is a
burnout-shaped rule at budget zero. Death is the budget hitting zero with a
`[dead_plant]` output.

**What is partially derivable, and this is more than the source frames claimed:**
morphology comes from two things the schema already has. *Anisotropic patterns* give
directional preference (grow up 4× more often than sideways is a weight per orbit member,
not a new rule). And *budget division* — a growth rule whose output authors **two**
neighbours, each with `budget/2` rather than `budget − 1`, produces a branching structure
with a terminating envelope for free, which is the L-system skeleton falling out of
Primitive 2's sourcing rule.

**What is genuinely OPEN:** the specific silhouette. Why *this* branch angle, *this*
taper, *this* leaf density — nothing in the frame reaches it. A plant that reads as a
tree rather than as green mould is a shape problem, and the schema supplies the
substrate without any guidance on composing it. The same hole swallows crystal growth,
frost patterns, fungus, and lightning branching: the class of behaviours where the design
content is *geometry* rather than bookkeeping. Mark it open; do not pretend.

---

### Q10. What is the rule for deciding a new material needs custom code rather than a row of data?

**Never — for a material. Custom code is per-MACHINE, and there are exactly three
(§7), each admission-tested.**

Stated with a metric rather than as a slogan: a material with no new probe pattern and
no new rule is one table row and zero kernel changes; if it costs more than that, **the
schema is wrong, not the material**. When a material seems to need a branch, you have
found a missing rule or a missing pattern-language feature; add it for everyone.

The metric: **material-ID literals in the movement kernel.** I counted them — 16 in
`ProposeCommit.metal`, 5 in `Margolus.metal` — so it is live and diffable today.

**Honest floor, which the frame must acknowledge or the metric is a lie.** Ten of the
sixteen are `GR_EMPTY`, and `pc_passable`'s structure —
`(mt == GR_EMPTY) || (pc_movable(mt) && mt < den)` — special-cases vacuum not because
empty is a material but because *entering vacuum is an unconditional free move while
displacing a mobile cell is a conditional swap with a distinct intent code*, and the
header warns that collapsing that distinction destroys mass. "Is there a partner to swap
with" is a conservation test that no density comparison absorbs. So the target is not
zero. **The target is: no NEW literals per material added.** That is diffable, it is
honest, and it is the number to put in the PR template.

**Second honest limit:** in this repo, custom code has come overwhelmingly from
*evaluator* limits, not material limits — `canFallChain` needs information from outside
a 2×2 neighbourhood and is not expressible in Margolus at all. The evaluator's
expressiveness is a prior design axis this frame sits on top of and does not decide. It
must be frozen against the corpus (the method, §1) *before* the property table is
designed.

---

### Q11. Ice floats, mercury sinks through everything. One mechanism or two?

**One, and this is the frame's cleanest win.** The single buoyancy row: guard is a
density comparison between two mobile cells, both outputs TRANSPORTED. Ice 917 under
water 1000 rises. Mercury 13534 exceeds everything else, so it sinks under all of it and
nothing displaces it. Two reference lookups, zero rules, zero code. Sand-in-water,
oil-on-water, gas-rising and lava-under-water are the same row.

This is already the shipped mechanism: the header states *"THE DENSITY ORDERING IS
LOAD-BEARING. mat(a) > mat(b) directly means a sinks through b for every mobile pair"*,
and `pc_passable` is literally that comparison. The frame's prescription is a strict and
cheap generalisation of what the code already does.

Three probes it survives: *"sinks through everything"* is bounded because the guard
requires both cells mobile, and immobility is set membership. Only the **ordering** is
load-bearing (§6 class A), so no tuning is possible or needed. And the whole N² pair
table collapses to N numbers.

**Two costs the frame must flag.** (i) Today density is not a value at all — it **is**
the 2-bit material ID. That makes it an ordinal with four slots: you cannot give two
materials equal density, cannot insert between two existing ones without renumbering,
and critically **cannot express a low-density immobile material**, because immobility is
currently achieved by WALL being the density maximum. Ice is exactly that case. Fixing
it means splitting density from mobility into independent properties and abandoning the
repo's cheapest operation. (ii) A floating ice *sheet* that stays rigid is a rigid body
— outside machine #3. Ice floats as a slurry of independent grains forming a surface
layer, which is what the genre actually does and is fairly derived.

---

### Q12. How does the frame decide the RIGHT VALUE for a material property, rather than just which properties exist?

**This is the question the frame was weakest on and the one the owner actually asked.
The answer is a taxonomy, and its value is that two of the three classes stop being
decisions.** Full treatment in §6; the short form:

- **Class A — ORDINAL.** The property is only ever read through a comparison, so only
  its *rank* is load-bearing and the magnitudes are over-determined. Density is the whole
  class and it is the most important property in the game. Real densities supply a free,
  globally consistent, mutually non-contradictory total order over fifty materials with
  **zero decisions and zero tuning**. "Is oil lighter than water?" → 900 < 1000, done.
  Look it up; there is nothing to tune.
- **Class B — DIMENSIONLESS.** Ratios and balances, where units cancel and no time base
  is needed. The lava:water quench ratio (~1:1). Oil holds ~3× wood's fuel per unit mass.
  Ash is ~1 % of wood's mass, which forces smoke. Repose *angle* is dimensionless too,
  though its input is not (see below). **Derivable from real constants.** Set one member
  of the family to 1 and derive the rest.
- **Class C — DIMENSIONAL.** Rates, distances, durations: dispersion distance, corrosion
  rate, flame front speed, burn duration, growth rate, blast radius, expansion ratio,
  and the friction/support thresholds behind repose. **Not derivable, at all**, and this
  is structural rather than a gap in effort: converting an SI constant into a simulation
  parameter needs a metres-per-cell and a seconds-per-sub-step, and no analytic route
  exists from Pa·s to a per-step crossing probability. The published work confirms it —
  Devlin & Schuster tune transition probabilities "to simulate friction" by appearance
  and never calibrate against a measured repose angle. **These are the numbers the owner
  tweaks at 2am, and they must be FITTED against a measured macroscopic target, not
  looked up.**

**So the compressed answer: look up class A and B; measure class C.** And the reason
this is a real improvement rather than a restatement of the problem is that class C is
now *small, named, monotone, local, and instrumented* — one number per material per
behaviour, known direction of effect, no N² pair table to re-tune when you change one
material, and a harness that reports whether you hit the target.

---

## 5. HOW TO ADD A NEW MATERIAL — the checklist

Short enough to hold in the head. If it takes more than this, the schema is wrong.

```
 1. What can a player do after this exists that they demonstrably cannot do now?
    No answer → it is a colour, not a material. Stop.
 2. Name three existing materials whose behaviour it visibly changes.
    Fewer than two → stop. (Materials earn their slot by their edges.)
 3. Motion class: which existing probe ladder? (powder / liquid / gas / static)
 4. Density: look it up. Insert into the rank order. Not tunable. Done.
 5. Which existing property sets does it JOIN? (one bit each, obvious defaults)
 6. Which set, if any, must EXIST for it? (one bit per existing material, default off)
 7. For each new rule:
       pattern, symmetry group, guard, weight, and a SOURCE for every output cell
 8. For every AUTHORED output: write the conservation clause. If it does not balance,
    the residue material is forced — ship it in the same commit.
 9. For every reagent: is its OWN output transported (catalyst → world-eater),
    authored-empty (consumed 1:1 → weak), or decremented (budgeted → correct)?
10. New channel? Then run the channel checklist (§5b) instead of just adding a byte.
11. Every weight gets a corpus entry with a numeric target before it gets a value.
12. New kernel branch? → you found a missing primitive. Name it. Do not write the branch.
```

### 5b. Adding a CHANNEL (a new per-cell quantity) — the expensive act

Materials are cheap. **Channels are the scarce resource**, because bytes are traffic and
traffic is the wall on one kernel and the save format on the other. Six questions, always
the same six, before a channel is real:

1. **STORE** — where does it live? A cell channel, or a field? (If it needs neither, it
   is a tag on the property table, not a channel.)
2. **MINT** — what creates it? If nothing in-world does, it is player-supplied and
   therefore *finite*, and therefore bounded in its destruction. That answer alone
   prevents the level-dissolves-into-soup failure.
3. **BURN** — what destroys it? Mint with no burn runs away; burn with no mint runs the
   world down to an inert pile — which is precisely the "technically sound and
   creatively empty" state. **Both, or you have a known end state.**
4. **TRANSPORT** — how does it move between cells? Contact? A carrier material? A field
   solve? (A field solve means it fails the rate test and is a machine, not a channel.)
5. **COUPLING** — one new column on the property table, one value per existing material,
   with an obvious default. Never N² rows.
6. **READOUT** — how does a human SEE it? **A channel the player cannot read does not
   exist**, and one they *can* read gets credited with more than you implemented. Every
   channel ships its overlay in the same commit. This is not polish; a state that drifts
   invisibly makes the transition it eventually causes read as a glitch.

Six answers and one column. That is the complete cost of heat, wetness, charge, fuel,
acid strength, or growth budget.

---

## 6. HOW TO CHOOSE VALUES — the normalisation layer

The owner's real pain. Three classes, and the honest news is that only one of them is
actually a decision.

### 6.1 The two world constants

Every dimensional conversion needs these, and granular currently has neither. Declare
them once, in one file, documented:

- **L — metres per cell.** Pick it from the *brush*, not from physics: a cell should be
  the smallest thing a player wants to place individually. At 4096² with L = 5 mm, the
  world is 20.5 m across — a cave system you can walk through. At L = 5 cm it is 205 m —
  a landscape you fly over. This is a design decision with a real answer once you know
  what the game is.
- **T — seconds per sub-step.** This one is **forced, not chosen**, and working it out is
  informative. Everything moves exactly one cell per sub-step, so terminal velocity is
  `L/T` for every material. Sand-sized grains terminate in air around 5–10 m/s. At
  L = 5 mm and v = 5 m/s, **T = 1 ms/sub-step**. At propose/commit's measured 7.5
  sub-steps per 16.7 ms frame, the world runs at about 45 % of real time.

That is an uncomfortable, derived, load-bearing number and it tells you something true:
the uniform-1-cell-per-sub-step rule *is* the time base, and it pins the exchange rate
whether you like it or not. Three honest responses: accept slow motion (the genre does,
and it reads fine), raise L, or add velocity so fast things move more than one cell per
step — which is outside machine #2. Pick deliberately. Do not let it be an accident.

### 6.2 The three classes, with the actual procedure

| Class | Test | Procedure | Examples |
|---|---|---|---|
| **A — Ordinal** | the property is only ever read through a comparison | look up real values, sort, keep the rank, discard the magnitudes. **Not tunable. No decisions.** | density (and therefore all buoyancy, layering, sinking, self-sorting); hardness rank for acid immunity; melting-point rank |
| **B — Dimensionless** | the quantity is a ratio or a balance; units cancel; no time base needed | derive from real constants. Set one family member to 1. | quench ratio (≈1 water : 1 lava cell); fuel budgets (oil ≈ 3× wood/kg); ash fraction (≈1 %, forcing smoke); latent-vs-sensible heat splits; repose *angle* as a target |
| **C — Dimensional** | it has a rate, a length, or a duration in it | **fit against a measured macroscopic target from the corpus.** Convert the target to sim units with L and T, run `--verify`, adjust, repeat. | dispersion distance; corrosion rate; flame-front speed; burn duration; growth rate; blast radius and falloff; steam expansion ratio; support thresholds; every firing weight |

### 6.3 Worked conversions

- **Density → rank.** Water 1000, quartz sand 2650 (bulk ~1600), basalt/lava ~2900,
  ice 917, mercury 13534, oil ~900, air 1.204. Sort. Done. This settles Q5 and Q11
  entirely and it is *free*.
- **Burn duration.** A 2 cm wood stick burns for roughly 2 minutes. `120 s ÷ T` =
  120 000 sub-steps at T = 1 ms — which immediately tells you the fuel channel needs
  more range than 8 bits at that time base, *or* that you should decrement
  probabilistically. That is a real design consequence surfaced by a conversion, and it
  is exactly the sort of thing that is invisible without L and T.
- **Fuel budgets.** Class B: set wood = 1.0, oil ≈ 2.9 (44/16 MJ/kg, rounded), paper
  ≈ 1.0, coal ≈ 1.9. No decisions after the first.
- **Repose.** The *target* is class B (34°, a fact). The *input* is class C (a support
  threshold, plus a stencil radius). No analytic map exists between them — Devlin &
  Schuster confirm nobody has one. So: pour a pile in `--verify`, measure the slope,
  adjust the threshold, repeat. Three iterations, and it stays fitted forever because
  the harness re-measures it.
- **Dispersion.** Water levelling is class C. No route from 1 mPa·s to cells-per-step
  exists. Target: "a 1 m basin levels to within one cell in under 1 s" → at L = 5 mm
  that is 200 cells in 1000 sub-steps → dispersion ≈ 4–6 cells/step under the observed
  front behaviour. Fit and lock.
- **Acid strength.** No physical referent at all. Target is pure gameplay: "one brush
  opens a hole a player can walk through, then stops." Convert: a walkable hole at
  L = 5 mm is ~360 cells; a brush is ~200 cells of acid; so strength ≈ 2. Fitted from a
  gameplay sentence, which is the only source of truth there is for this one — and the
  frame's contribution is telling you that honestly instead of dressing it as physics.

### 6.4 The two rules that make this stick

1. **Real constants are the DEFAULT, never the target.** Look them up because they are
   free, mutually consistent, uncopyrightable, and give a starting point that is already
   internally lawful. Tune away the moment the eye disagrees — but note that when you
   do, you forfeit the consistency guarantee and owe yourself a sanity check across the
   family.
2. **Any number that is not backed by a rank, a ratio, or a fitted corpus target is a
   guess, and should be deleted rather than tuned.** If a knob has no rule slot behind
   it and no acceptance criterion in front of it, it is not a parameter. That single
   test is what converts "an endless list of arbitrary decisions" into a bounded one.

---

## 7. WHEN SOMETHING NEEDS CUSTOM CODE INSTEAD OF DATA

**Never per material. Only per machine. There are three, and the admission test is a
RATE test.**

The three outside machines, attached to the table by exactly two seams — a rule may
READ a machine's value in its guard, and a rule may WRITE a delta into it from its RHS.
No rule may propagate a machine.

1. **FIELDS** — pressure, ambient heat, Newtonian gravity, light. Relaxation solves where
   the non-locality *is* the behaviour.
2. **FREE PARTICLES** — splashes, ejecta, sparks, thrown matter: anything that must move
   faster than one cell per step. Attached by two boundary rewrites (eject
   `[cell] → [empty]` + spawn; re-enter `[empty] → [cell]`), so the grid stays strictly
   one-cell-per-step and the conservation and determinism arguments survive untouched.
3. **RIGID BODIES** — same shape: promote cells out; a body cell displacing grid matter
   ejects it as a particle.

**The admission test — and this closes a genuine hole.** The obvious test ("demonstrate
the behaviour is not writable as a bounded rewrite") **does not discriminate**, because a
relaxation solve *is* a repeated bounded local rewrite. Pressure, heat diffusion and
light all pass the test for being rewrites. So the test is wrong.

The real discriminator is **rate: iterations per visible step.**

> A behaviour is a RULE if its information travels at most a few cells per visible step.
> It is a MACHINE if its information must travel across a structure within one visible
> step — i.e. it needs many iterations per step, or unbounded travel per step.

That test is decidable and it gives the right answers on every case tried: fire spreads a
cell at a time (rule); back-pressure must equalise across a vessel before the player sees
the next frame (machine); a thrown rock crosses 8 cells this frame (machine); acid eats
one cell at a time (rule); heat *conduction* is a rule if you only need contact
ignition and a machine the moment you need gradients; **electricity is a machine**, which
resolves the case the original formulation left open — signal propagation is local, which
suggested a rule, but its speed requirement settles it.

Corollary: **a new machine may be admitted, but each costs a full pass and its own
conservation and determinism argument, and the frame prices it as such.** Expect four,
not three; do not expect eight.

---

## 8. KNOWN LIMITS AND OPEN QUESTIONS

Stated honestly. A frame that knows its edges is a better foundation than one that
scores higher and does not.

1. **It is a grammar, not a taste.** It makes every decision enumerable, finite and
   defaulted — which is the stated pain — but it cannot tell you which rules deserve to
   exist. "Is this fun?" is outside it. The orthogonal criterion must come from
   elsewhere and it is well-attested: a material answers a problem a player currently
   cannot solve, and earns its place by the number of *existing* materials whose
   behaviour it visibly changes. That is items 1–2 of the §5 checklist, and it is
   grafted on, not derived. Call this frame 75–80 % of the problem, and the right
   75–80 % for where the project stands today.
2. **Morphology is genuinely outside.** Why a tree branches at *that* angle, why frost
   makes *those* patterns, what a fire front's silhouette should be. The class where
   design content is geometry rather than bookkeeping. The schema supplies the substrate
   (anisotropic patterns, budget division) and no guidance on composing them. **OPEN.**
3. **Free-particle contents are unspecified.** Count, speed, angular distribution, drag.
   The interface is clean; the parameters are exactly the arbitrary numbers being
   complained about. Mitigated by the corpus, not solved by the frame.
4. **The pattern language is not fully specified.** Fixed stencils are obvious;
   ray-quantified patterns are necessary (falling columns, liquid levelling, blast
   digging) and their exact form is unsettled — run-length parameter? bounded? how does
   the arbiter handle two overlapping runs? Chain-depth 16 already costs 14 % of
   propose/commit's step time and produces a visible seam.
5. **It predicts a performance regression it cannot size.** A uniform table evaluator
   with property indirection, in an already instruction-bound kernel where commit is
   66 % of cost and its loads are serial, data-dependent and uncoalescable, will
   plausibly be *slower* at three materials than today's hand-written branches. The
   payoff is that cost goes **flat** in material count, not down. **A/B it; do not
   assume it.** If the constant is bad, the frame is in trouble.
6. **The cell format decision is forced and unpriced.** Channels are how rewrites acquire
   memory and they are what make every "structurally unfixable" defect fixable. That is
   bytes, bytes are traffic, and traffic is a save format the day it ships. The frame
   says "few, meaningful, fixed-width; if it does not fit it must occupy more cells,
   never a side table" — and offers no principle for choosing the *number*. Falls on the
   side of propose/commit, which is instruction-bound and pays almost nothing for extra
   bytes; Margolus at 92 % of its bandwidth ceiling could never have afforded it.
7. **Property-set design is real work the frame is silent about.** Get the sets wrong
   (`[burnable]` should have been `[burnable] × [requires-oxygen]`) and you are back to
   per-pair rules with extra steps. There is a bootstrapping trap here: naming properties
   top-down *before* writing the rules that read them produces exactly the unfalsifiable
   numbers being complained about. **Build the assembly first; let named properties
   emerge as the patterns you keep repeating.**
8. **Weights preserve bit-determinism only under strict discipline.** Every weight is a
   hash of `(interior gid, sub-step, seed)`, never a stream, and the sub-step counter
   must persist across save/load — never exercised, because no save format exists.
   Related and unstated in the original formulation: the sub-step counter must be
   **monotone and unbounded** for a weight to break the measured period-2/period-4 water
   cycles. If "sub-step" means phase-within-step, the hash is itself periodic and you get
   a different short cycle rather than a fixed point.
9. **Once saves ship, the rule table is frozen.** Rule semantics become a public API;
   every weight, threshold, set membership and tie-break becomes a compatibility
   surface. The frame says nothing about migration. It just makes the deadline visible,
   which is its most actionable and least welcome consequence: **this is the cheapest
   moment this project will ever have to make these calls.**
10. **"Exactly three machines" is an assertion softened, not removed.** The rate test
    (§7) makes the boundary decidable, which the original did not, but it does not bound
    the *count*. Expect a fourth.
11. **Legibility is grafted, not derived.** Slot 6 of the channel checklist (READOUT) is
    there because the evidence for it is overwhelming — a mechanic that was real, then
    broke, and went unnoticed by all three developers for two months (Purho, GDC 2019) —
    and nothing in the rewrite grammar implies a player must be able to see the table
    fire. A rival frame organised around legibility would derive much of this as a
    special case and might be stronger. Noted, not resolved.

---

## 9. PROVENANCE

**Clean-room.** Everything below is published *writing about* systems — talks, devblogs,
modding documentation, forum design policy, peer-reviewed papers — plus real-world
physical constants, which are facts. No GPL source was read. No per-material property
tables or tuning constants were transcribed from any implementation.

**Synthesised from published work:**
- The rewrite-table spine, the source-priority mechanism, the "a movement rule transports
  the value and never names the material" conservation rule, and the corpus-first method
  are Lu Wilson's, from CellPond / SpaceTode — LIVE 2023 / SPLASH 2023,
  <https://2023.splashcon.org/details/live-2023/6/CellPond-Spatial-programming-without-escape>,
  <https://www.todepond.com/wikiblogarden/cellpond/the-weirdest-thing/>.
- Three verbs (swap / copy / change) and symmetry operators: Sandspiel Studio's published
  block reference (MIT), <https://github.com/MaxBittker/sandspiel-studio/blob/main/docs/blocks.md>.
- "Contact is a failed move" and the reaction record shape: Sandboxels' published modding
  documentation, <https://sandboxels.wiki.gg/wiki/Modding/Reactions>.
- "One mechanism, one column, never N²" and the four-door transition table: The Powder
  Toy's published element-property schema,
  <https://powdertoy.co.uk/Wiki/W/Flammability.html>.
- "Elements are nouns; the interactions are the game", the relative-offsets-only engine
  API, and per-cell registers: Max Bittker, *Making Sandspiel*,
  <https://maxbittker.com/making-sandspiel/>.
- Two colours of emergence, plannable interactions get probability 1, and the
  two-months-broken legibility anecdote: Petri Purho, GDC 2019,
  <https://www.youtube.com/watch?v=prXuyMCgbTc>.
- Probabilistic toppling on a modified Margolus neighbourhood, and — decisively — what it
  actually does: Devlin & Schuster, *Probabilistic Cellular Automata for Granular Media
  in Video Games*, <https://arxiv.org/abs/2008.06341>.

**Physical constants** (facts, uncopyrightable): densities, specific heats, latent heats,
heats of combustion, autoignition temperatures, angle of repose. Repose range from USBR
HYD-299; combustion values from Engineering ToolBox; ash fraction from EPA AP-42 and the
wood-fuels literature; saturation temperatures from standard steam tables. All cited
inline above.

**What is synthesis rather than citation — flagged so it can be attacked:**
1. **The three-knob repose analysis (Q4)** — that firing weight changes the transient,
   conserved per-grain variation changes the fixed-point set, and only
   configuration-dependent legality moves the equilibrium angle. The Devlin & Schuster
   result is the published half; the *taxonomy* and the conclusion that a probability
   knob cannot set a repose angle are mine, derived from that paper plus the shipped
   code. **This is the correction that matters most and it should be prototyped before
   it is believed. The experiment costs an afternoon: gate the diagonal on a probability,
   pour a pile, measure the settled slope.**
2. **The rate test for outside machines (§7).** The original admission test does not
   close because a relaxation solve is a repeated bounded local rewrite. Iterations-per-
   visible-step is the discriminator. Mine.
3. **The three value classes and the L/T normalisation layer (§6).** No source in the
   corpus supplies a units bridge; several are silent exactly here. The ordinal insight
   (only density's rank is load-bearing) is the strongest piece and it is under-claimed
   everywhere it appears.
4. **The ambient-density constant (Q5).** Buoyancy against vacuum is where two of the
   three candidate frames silently assumed an atmosphere. One world constant selecting a
   probe direction is the cheap fix.
5. **Cohesion as a support-count threshold rather than a friction weight (Q8)**, which
   falls directly out of (1).
6. **The weight combinator arity bound and the material-vs-channel test (§3).** Both were
   open holes in the source formulation.
7. **Mass balance as a generator of residue materials (2a).** Every source treats smoke
   as a nice visual that fire emits; nobody argues it exists because the combustion
   ledger has to close.
8. **The correction to the sand-vs-water example (Q4)** — water fails to repose because
   of a *rule it belongs to*, not a *weight it lacks*. The spine frame's own worked
   example got this backwards, which is a standing caution against reading examples as
   the frame.
