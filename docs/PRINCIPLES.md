# Principles

The operative distillation of `DESIGN_FRAME.md` and the 98 mined heuristics. Thirteen
rules. If a decision isn't settled by one of these, that's a gap in the principles, not
a licence to improvise — come back and fix the list.

---

### 1. The screen is the explanation

The product is not accurate physics. It is a continuously running causal chain a person
can read off the screen without being told anything. A rule whose effect is real but
unwatchable has **negative** value — it makes the rest of the screen less trustworthy.

**Operative:** every bit of per-cell state must map to something visible, or it does not
ship. "Add a fuel channel" obliges "show burning cells getting darker" in the same commit.

### 2. Materials are rows, never code

One evaluator. Materials differ only in table data. A tile holding ten materials runs one
code path, not ten — which is simultaneously the design win and the SIMD win.

**Operative:** the count of materials requiring a kernel branch is a tracked number, and
its target is zero. If adding a material adds a branch, the table is missing a column.

### 3. One movement ladder

There is exactly one movement rule. A material contributes only DATA to it: which rungs
it may use, how far it may see sideways, how far it may travel in a step, and which way
its gravity points. Gas = liquid with the vertical sign flipped. Static = no rungs.

**Operative:** never write a second movement rule. Extend the ladder — and when the
ladder needs a new capability, add it as a COLUMN every material has, not as a case.

**Two corrections, because the shipped evaluator outgrew the original wording.**

*The rungs are a permission set, not an order of attempt.* This used to say "an ordered
list of relative offsets, tried in order, first legal one wins". Below the vertical rungs
that is no longer how the decision is made: the evaluator runs a two-sided scan along the
material's own row, classifies what it finds, and picks a side by an explicit priority
(productive, then momentum, then distance, then flow). "First legal wins" would take the
nearest legal move, which is precisely the one-cell-at-a-time behaviour that made water
read as wet sand. The ladder bits say what a material *may* do; the scan decides what it
*does*.

*The worked example was wrong about the shipped table.* "Powder = `[down, down-left,
down-right]`, liquid = powder plus lateral" describes a table we do not ship: SAND owns
the lateral rungs. A powder without them settles at 45°, which the PRD rejects. Powder
and liquid differ by the dispersion distance — 2 against 256 — not by which rungs they
hold.

### 4. A material earns its place by its edges

A material's value is the number of *existing* materials whose behaviour it changes. A
material with zero reaction edges is a colour, not a material.

**Operative:** before adding anything, write down every pair it participates in. Empty
list, or all entries "nothing happens" → reject. Stereotype aggressively: one metal, not
fifteen. Twenty well-connected materials beat 195 disconnected ones.

### 5. Contact is a failed move

A reaction is what happens when A tries to move into B and is blocked. Key the reaction
table on the ordered pair `(mover, blocker)` and evaluate it exactly where the move is
rejected.

**Operative:** no separate adjacency-scan pass. The propose pass already computes every
blocked proposal — reactions are a table lookup on data already in registers. Direction is
free and meaningful: acid falling into metal ≠ metal falling into acid.

### 6. A probability sets a rate; only a structural constant moves a resting state

Friction, flammability, corrosion rate, growth rate, how fast a heap relaxes — all the
same thing underneath: the chance `p` that a transition fires this step. One mechanism,
not five subsystems. But a probability can only change **how often** a legal transition
fires. It can never change **the set of states in which no transition is legal**, and a
settled shape *is* that set. So the resting angle of a heap, the flatness of a pool and
the slope of a spill are not probabilities and cannot be made into them.

**Operative:** ask which kind of thing a knob is before adding it. If the target is a
**rate** ("how long until the fire is out"), it is a probability and it is fitted. If the
target is a **shape** ("what slope does this come to rest at"), it is a structural
constant in the movement rule — an integer, a distance, a rung — and no amount of tuning
`p` will reach it.

**This one was measured false and rewritten.** It used to read: *"a real angle of repose
comes from making only the toppling transitions probabilistic while free-fall stays
deterministic. That single `p` per material spans the whole range from 45° machined
pyramid to a natural slope."* It does not. `toppleP` swept 8/16/32/64/128/255 on
`--scene pile` gives 26.25 / 26.44 / 26.35 / 26.54 / 26.44 / 26.40 degrees — flat to
within the noise of the fit. The angle is `arctan(1/D)` where `D` is the material's
dispersion distance, an integer rank in the ladder byte, and the shipped engine moved
from a 45° machined pyramid to a 26° sand pile by changing `D` from 1 to 2 while every
probability stayed where it was. Confirmed independently and from the other end by oil,
whose `D` of 16 predicts a terminal spread of `width/16` and delivers 15 cells in a
244-wide basin.

The mined corpus was *more careful than this distillation was*: the source heuristic is
"Angle of Repose Is a Slide Probability **(OR A CRITICAL SLOPE)**", and §6 dropped the
parenthetical — which was the branch the engine actually needed. Two agents rediscovered
it independently and wrote it up in the LAVA and OIL rows before anyone corrected the
principle. **When a principle and the corpus it was distilled from disagree, the corpus is
evidence and the distillation is a summary.**

### 7. Every write has a source

When a rule fires, each cell it writes answers one question: *where does this byte come
from?* **Transported** (a permutation — conservation is free by construction),
**authored** (the only place matter can be created, so the only place owing an explicit
conservation clause), or **transported-with-decrement** (the default; how a rule gets a
budget).

**Operative:** this is the schema that replaces guesswork. The hundred arbitrary decisions
become the same three-way question, asked once per output cell, with a stated default.

### 8. Author reactions over tags, never over pairs

N materials give N² potential pairs. N tags over a handful of tag-classes gives a table you
can hold in your head. One row — `[meltable] + [lava] → <same>_molten` — melts every
meltable material in the game.

**Operative:** before adding a material, ask which existing tag-classes it joins. Budget
design attention on the ~10 tags, not the ~20 materials.

### 9. Phase change is a pointer, not a field

Do **not** build heat diffusion. Model state change as a directed graph over material IDs
whose edges are triggered by contact with a tag-class and fired by a probability.

**Operative:** removes a full-grid scalar (halving traffic on a bandwidth-bound kernel),
removes a global solve, and keeps everything inside the local reaction pass. Fire is a
material with a fuel budget that probes neighbours, not a temperature.

### 10. Two spare registers per cell

A cell is not a material ID. It is `{material, register A, register B, bookkeeping}`,
packed to a power of two. A is random-initialised (it pays for itself immediately as
per-grain colour variation). B is zero-initialised. Most materials ignore them.

**Operative:** decide this *before* the material catalogue. Almost every interesting
behaviour in the genre is a register in disguise — fuel, burn timer, settled flag,
last-spread direction, stain, variant colour.

### 11. Above one cell per step, leave the automaton

When something must move faster than one cell per step — explosion, splash, ejecta — do
not make the automaton go faster. Eject the cell into a small ballistic particle sim with
real velocity, march it, and reinsert on collision.

**Operative:** post-MVP, but the cell format must not foreclose it.

**"Strictly one cell per step" was the original wording and it is false by a factor of
64.** A liquid travels up to `travel` cells laterally in one step. What actually buys
conservation and determinism is narrower and worth stating exactly, because the next
person to extend the ladder needs the real invariant rather than a proxy for it:

- a move lands on a cell that was **VOID at the start of the step**, or transposes with a
  strictly displaceable occupant — never on a cell merely *claimed* to be vacating,
  except in the one direction where vacating is provable;
- every destination resolves its winner by a **strict total order over immutable inputs**,
  so the mover's thread and the destination's thread reach the same answer with no
  communication;
- the result is a **bijection**, which is what makes conservation free.

Distance was never the load-bearing property; it was a sufficient condition that happened
to imply the real ones. The threshold in this principle is therefore not "one cell" but
"can this still be expressed as a permutation decided by a pure function of the previous
state". Ballistic motion cannot, which is why it leaves the automaton.

### 12. Every value is a rank, a ratio, or a fitted target

Three classes, and only one is a decision. **Ordinal** (read only through comparison —
density, hardness): look up real values, sort, keep the rank, discard the magnitudes; not
tunable. **Dimensionless** (ratios; units cancel): derive, set one family member to 1.
**Dimensional** (has a rate or duration): fit against a measured target with the harness.

**Operative:** any number not backed by a rank, a ratio, or a fitted target is a guess, and
should be **deleted rather than tuned**. If a knob has no rule behind it and no acceptance
criterion in front of it, it is not a parameter.

### 13. The engine eats the complexity

A material definition gets exactly three things: its own state, relative-offset reads, and
relative-offset writes. No absolute coordinates, no boundary handling, no knowledge of the
grid, no awareness of update order or conflict resolution.

**Operative:** if a proposed material can't be expressed in that box, the *engine* is
missing a capability — add it for everyone. Never special-case the material.

---

## The rejection tests

Four questions that kill work before it starts:

1. **Can you see it?** (§1) — if the evidence is a number, it doesn't ship.
2. **What does it change?** (§4) — zero reaction edges means it's a colour.
3. **Can it kill you, block you, or open a path?** — if not, it's decoration; give it the
   cheapest possible implementation and never tune it again.
4. **Is the number a rank, a ratio, or fitted?** (§12) — if not, delete the knob.
