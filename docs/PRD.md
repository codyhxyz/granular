# MVP PRD — granular

## The value proposition, in one sentence

**A falling sand world tens of times larger than the screen, running entirely on the GPU,
that you can paint into and watch behave.**

Everything in this document exists to demonstrate that sentence. Anything that doesn't is
out of scope, however good an idea it is.

## What "MVP without losing the essence" means here

The genre's essence, per `PRINCIPLES.md`, is **legible causality**: you place something,
you watch it interact, and you can infer the rule without being told. That requires three
things and no more:

1. Materials that visibly **move** differently from each other.
2. Materials that visibly **transform** each other on contact.
3. A **brush** so the causality is something you caused.

Scale is our differentiator, but scale alone is a screensaver. The interaction web is what
makes it a toy. Both, minimally, or the demo says nothing.

---

## Scope

### The material set — 10, chosen for edges, not variety

Per §4, each earns its slot by what it changes about the others.

| # | material | class | key properties | edges it creates |
|---|---|---|---|---|
| 0 | empty | — | — | — |
| 1 | stone | static | hard | boundary for everything; lava's product |
| 2 | sand | powder | dense, piles | sinks in water; displaces liquids |
| 3 | water | liquid | mid density | extinguishes fire; condenses steam; feeds plant; quenches lava |
| 4 | oil | liquid | low density, flammable | **floats on water**; ignites from fire/lava |
| 5 | lava | liquid | very dense, ignites | + water → stone + steam; ignites oil and plant |
| 6 | fire | gas | fuel budget, dies out | consumes flammables; makes smoke; killed by water |
| 7 | smoke | gas | rises, fades | fire's product; visible proof fire ran |
| 8 | steam | gas | rises, condenses | lava+water product; returns to water |
| 9 | plant | static | grows into water | exercises COPY; burns |

Ten materials, ~14 meaningful edges. Every one of the three verbs (§7) is exercised: swap
(movement), change (reactions), copy (plant growth). Drop any material and a verb or a
whole interaction class disappears.

### The engine

- **Cell format: 32 bits**, one RGBA8 texel. `material:8 | regA:8 | regB:8 | flags:8`.
  regA random-initialised (colour grain, probabilistic rolls), regB zero (fuel, timers),
  flags for settled / last-spread-direction. Per §10 this is decided *before* the catalogue.
- **One stencil evaluator.** Movement is an ordered offset list per material, first legal
  wins. No per-material branches. Tracked metric: kernel branches on material ID, target 0.
- **Reactions on blocked proposals** (§5). Table keyed on `(mover, blocker)`, evaluated
  where the move is already rejected. No second grid pass.
- **Propose/commit** as the conflict scheme — Margolus leaks through diagonal walls and is
  disqualified until it grows a lateral-passability guard. Fix `pc_hash` to key on interior
  `gid` first (it currently changes results with `--halo`).
- **Probabilistic toppling, deterministic free-fall** (§6) — this is what replaces the 45°
  machined pyramids with a real angle of repose.

### The interface

- **Paint**: left mouse draws the selected material, right mouse erases. Adjustable brush
  radius (`[` / `]` or scroll).
- **Pick**: number keys `0`–`9` select material. On-screen list showing key, name, swatch,
  and which is active. This is the entire UI.
- **Camera**: drag to pan, scroll to zoom. Zoomed out you see the whole world; zoomed in
  you see individual grains. **The zoom is the demo** — it's how the scale becomes visible.
- **Readout**: one line — grid size, live cell count, ms/step, steps/sec.

### Rendering

Per-cell colour = material base colour modulated by regA. That one line is what stops the
world looking like flat poster paint, and it's free once regA exists (§10).

---

## Explicit non-goals

Each of these is a good idea and each one is cut:

- **No heat/temperature field.** Phase change is a pointer, not a diffusion solve (§9).
- **No ballistic particles / explosions.** The cell format must not foreclose it (§11), but
  it is a second subsystem and it is not needed to show the value prop.
- **No save/load.** No rigid bodies. No sound. No scripting. No settings screen. No menus.
- **No Margolus work.** One correct kernel beats two half-trusted ones.
- **No new conflict-resolution research.** The question is answered.
- **No material beyond the ten.** Adding an eleventh is a post-MVP decision governed by §4.

---

## Acceptance criteria

The build is done when every one of these is demonstrated by `--verify`, `--bench`, or a
named test scene. Not by assertion.

**Correctness (must not regress — these are the spike's strongest results)**
1. Mass conserved exactly, per-step, across 500+ steps in a soup scene at ≥90% occupancy.
2. Bit-identical across separate processes at the same seed, and across threadgroup shapes.
3. Result is invariant to `--halo` (the current `pc_hash` bug is fixed).

**Behaviour — each is a test scene with a measured target**
4. Sand pours into a cone with a slope measurably **not 45°**, and settles to a fixed point.
5. Water levels across a 256-wide tank and **quiesces** (no permanent surface shimmer).
6. Oil poured onto water ends up **entirely above** it; sand poured on water ends below.
7. Lava meeting water produces stone and steam; steam rises and returns to water.
8. Fire lit in oil spreads through the connected body, produces smoke, and **dies out**.
9. Plant adjacent to water grows, and burns when lit.
10. A sealed stone vessel holds every material indefinitely — nothing tunnels a diagonal.

**Feel and scale**
11. Default grid ≥ 2048² (4.2M cells) sustaining ≥60 sim steps/sec with rendering on.
12. Paint, erase, material select, brush resize, pan and zoom all work with a mouse and
    keyboard, discoverable without documentation.
13. Zooming from whole-world to individual grains is smooth and makes the scale legible.

**Discipline**
14. Zero kernel branches on material ID. Adding an eleventh material touches data only.
15. Every property value in the table is annotated `rank`, `ratio`, or `fitted:<target>`
    (§12). Any value that can't be is deleted, not guessed.

---

## Sequence

1. Cell format + property table + stencil evaluator (replaces the hardcoded 3 materials).
2. Reaction table on blocked proposals.
3. Input, camera, brush, picker, readout.
4. Materials data + tuning against the targets in criteria 4–9.
5. Verify pass: criteria 1–3 and 10 must hold at the end, not just at the start.

Steps 1 and 2 are the kernel and are one coherent change. Step 3 is host-side and
independent. Step 4 can only be tuned once 1–3 run.
