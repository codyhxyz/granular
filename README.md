# granular

GPU-native falling sand. Metal compute, Apple Silicon, unified memory.

*(Working name — trivially renameable while the folder is this young.)*

## The bet

Every well-known falling sand game runs its simulation on the CPU. Noita is CPU
(64×64 chunks, checkerboard threading, dirty rects). The Powder Toy is CPU
(a particle array with a grid index). Sandspiel is CPU (Rust/WASM, WebGL only for
display).

That means the entire genre is sized to a CPU budget: a world roughly one screen
large. The Powder Toy's world is 612 × 384 = 235k cells.

A modern GPU should do **16.7M cells (4096²) at 60fps** — about 70× the world.
The interesting thing that unlocks isn't a faster sand game, it's a falling sand
world *larger than the screen you view it through*. And in 3D the GPU stops being
optional at all: 512³ is 134M voxels, which no CPU will ever touch.

This repo exists to find out whether that holds.

## The hard part

Falling sand looks embarrassingly parallel and isn't. On a CPU, when a grain falls
into an empty cell, iteration order *is* the conflict resolution and it's free. On a
GPU every cell evaluates at once, so two grains targeting one cell either duplicate
matter or delete it.

Three candidate resolutions, and the tradeoff that matters is determinism:

| Scheme | Deterministic | Conserves mass | Cost |
|---|---|---|---|
| Margolus 2×2 blocks | yes, structurally | yes, by construction | ≤1 cell/step, blocky anisotropy |
| Propose / commit | yes, given a stable tie-break | must be earned | 2–3 passes per step |
| Atomics on destination | **no** | must be earned | cheapest; costs you saves/replays |

Determinism is not optional if shared saves are ever a goal — that's the thing that
makes a falling sand game a community rather than a toy.

## Design commitments

- **Materials are data, not code.** A property table (density, viscosity,
  flammability, phase-transition points, reaction pairs) driving one rule evaluator.
  Not 195 hand-written update functions — on a 32-wide SIMD group, a tile holding ten
  materials serializes through ten branch paths. Twenty materials that compose well
  beat 195 that don't interact.
- **Fields get their own passes.** Pressure, velocity, ambient heat are Jacobi/stencil
  solves — the single most GPU-shaped workload there is, and where the good explosions
  come from.
- **Headless benchmark mode is a first-class feature**, not an afterthought. Perf
  claims come from `--bench`, never from watching a window.

## Build and run

```sh
swift build                 # debug
swift build -c release      # required for any number you intend to quote
```

Plain SwiftPM, no `.xcodeproj`, no storyboards. Metal shaders under
`Sources/granular/Kernels/` are compiled by a SwiftPM build-tool plugin that
shells out to `xcrun metal`, linked into one `granular.metallib`, and embedded
in the binary as base64. **A shader syntax error fails `swift build` with exit
status 1**, with normal file:line diagnostics.

Three modes:

```sh
# headless timing -- the ONLY source of performance claims
granular --bench --scheme passthrough --size 4096 --steps 500 --warmup 50 --batch 8

# headless correctness -- per-material counts and checksums, built to diff
granular --verify --scheme margolus --size 1024 --steps 200 --seed 7

# window, for a human to look at. never run this as an automated check.
granular --scale 1 --size 1024
```

`granular --help` lists everything. Schemes are `null`, `passthrough`,
`margolus`, `propose-commit`.

## Where the scaffold stands

The harness is complete and measured; the two candidate schemes are compiling,
mass-conserving no-ops waiting for their kernels. The interface they target is
`docs/KERNEL_INTERFACE.md`.

Baseline, Apple M5 (10 GPU cores, 32 GB unified), macOS 27, release, 4096²
(16.78 M cells), `--batch 8`, 500 steps after 50 warmup:

| Scheme | ms/step | GPU ms/step | steps per 16.7 ms frame | what it measures |
|---|---|---|---|---|
| `null` | 0.137 | 0.136 | 122 | thread-launch floor, zero memory traffic |
| `margolus` stub | 0.042 | 0.041 | 399 | launch floor, 4.2 M block-threads |
| `passthrough` | 0.327 | 0.327 | 51 | full ping-pong round trip |
| `propose-commit` stub | 0.553 | 0.552 | 30 | 2 dispatches, intent + identity commit |

A trivial dispatch costs 3.2 µs; thread launch alone costs 0.136 ms for 16.8 M
threads. `passthrough` moves 33.6 MB/step in 0.327 ms — **103 GB/s effective**,
roughly 70% of this machine's LPDDR5X peak, which says the measurement is real
and the memory system, not the harness, is the wall.

The headline so far: **a full-grid double-buffered pass over 16.7 M cells costs
1/50th of a 60 Hz frame.** Raw memory traffic is not what will break this. Any
failure to hit 60 fps will come from the kernel logic, and the two schemes start
from very different floors — Margolus at 0.041 ms because in-place lets it skip
writes on inert blocks, propose/commit at 0.552 ms because ping-pong obliges it
to write all 16.7 M cells every step whether or not anything moved.

## Licensing — read before contributing

This is a **clean-room** implementation.

The Powder Toy is **GPL-3.0**. Copying its code, element data tables, or save format
would make this a derivative work and force GPL-3 on everything downstream — which
would mean shipping full source to any Steam buyer, who could then redistribute it
freely. That forecloses the commercial option permanently.

Mechanics, physics, and genre conventions are **not** copyrightable. Expression is.

So the rule is simple and absolute:

> **Do not read The Powder Toy's source while writing code for this repo.**
> No copied code. No copied element tables. No copied save format. No transcribed
> magic constants.

Prior art may be cited conceptually (papers, talks, public devblogs). Implementation
gets derived from first principles here. Keeping that line clean now is far cheaper
than auditing for it later, and it keeps both the Steam and the open-source doors open.

License: **TBD** — deliberately unset until the Steam-vs-OSS call is made. Clean-room
discipline is what keeps that a real choice.
