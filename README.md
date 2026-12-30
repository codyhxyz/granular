<p align="center">
  <img src="docs/images/icon.png" alt="" width="128">
</p>

# granular

A falling sand game for the Mac. Pour it, flood it, set it on fire. The whole world runs on the graphics chip.

**[Download for Mac](https://github.com/codyhxyz/granular/releases/latest/download/granular.dmg)** (free; needs Apple silicon and macOS 15 or later)

<p align="center">
  <img src="docs/images/hero-tank-collapse.gif" alt="Dam-break collapsing into a level pool" width="480">
</p>

More clips: [tpt-granular.codyh.xyz](https://tpt-granular.codyh.xyz). The page lives in `site/`, and `site/deploy.sh` puts pushed `main` online.

## What this is

- Falling sand in the Powder Toy tradition, built GPU-first rather than ported.
- Every well-known falling sand game runs its simulation on the CPU: Noita
  (64×64 chunks, checkerboard threading), The Powder Toy (a particle array
  over a 612×384 = 235k-cell world), Sandspiel (Rust/WASM, GPU only for
  display). The genre is sized to a CPU budget — roughly one screen.
- This one is GPU-native: propose/commit conflict resolution on the GPU, one
  property-table-driven rule evaluator with zero kernel branches on material
  id, gather-only semantics (no atomics, no scatter), unified memory on
  Apple Silicon.
- What that buys, measured: exact per-step mass conservation, bit-identical
  determinism across processes, threadgroup shapes, halo sizes and batch
  sizes, and a simulated world far larger than the screen it's viewed
  through (2048²–4096² sustained — see [Performance](#performance)).
- Determinism is load-bearing, not a nicety — it's the precondition for
  shared saves and replays.
- Clean-room implementation: genre conventions and mechanics aren't
  copyrightable and are rebuilt from first principles here. Not a port, a
  fork, or a clone of The Powder Toy (GPL-3.0) — see
  [Clean-room](#clean-room).

## Features

- One evaluator, zero kernel branches on material id — materials differ only
  by rows in a property table (density rank, ladder bitmask, dispersion
  reach, travel/viscosity, reaction tags).
- Propose/commit scheme: exact per-step mass conservation and bit-identical
  determinism across processes, threadgroup shapes, halo sizes and batch
  sizes.
- 13 materials — empty, stone, sand, water, oil, lava, fire, smoke, steam,
  plant, ash, ice, metal — on a closed reaction graph (combustion produces ash instead
  of deleting matter; lava has a melt-back edge; water/fire close a
  condensation loop).
- Liquids get interior mobility (a dam break slumps into a wedge and levels
  out) while powders keep a skin-only settling rule, matching the BCRE
  two-phase model of granular flow.
- Fire propagates as a connected front (clustering-biased ignition) instead
  of a probabilistic bloom of isolated cells, and emits an emissive halo in
  the render pass.
- Gases (smoke, steam) rise and plume with momentum and lateral wander
  instead of painting their container solid.
- A coarse 4:1 fixed-point pressure/velocity field (Jacobi-relaxed,
  gather-only, no atomics, no floats) couples out as a ladder bias — a
  pressure burst can throw matter into the air, capped by a per-cell kick
  budget so a thrown grain lands and comes to rest.
- Per-cell temperature (a 16-bit plane beside the cells): heat travels with
  matter, conducts between neighbours with exact conservation, and drives
  phase changes — water freezes and boils, ice melts, lava crusts to stone —
  while combustion products are born hot. See `docs/HEAT.md`.
- Four render view modes — material, pressure, velocity, heat — selectable
  at runtime.
- Headless `--bench` / `--verify` / `--paint-test` modes. Every performance
  and correctness claim in this document comes from one of these, never
  from watching the window.

## Build

Requires macOS 15+ on Apple Silicon and a Swift 6 toolchain (tested with
Swift 6.3.3 / Xcode 26.6). Plain SwiftPM.

```sh
swift build                 # debug
swift build -c release      # required for any number you intend to quote
```

Metal shaders under `Sources/granular/Kernels/` are compiled by a SwiftPM
build-tool plugin that shells out to `xcrun metal`, linked into one
`granular.metallib`, and embedded in the binary as base64. A shader syntax
error fails `swift build` with exit status 1, with normal file:line
diagnostics.

The Metal compiler is a separate Xcode download. If the build can't find it:
`xcodebuild -downloadComponent MetalToolchain`.

`Tools/app/install.sh` builds a release copy and installs it as
`/Applications/granular.app`. The released app is built by Xcode Cloud from
`granular.xcodeproj`, which `xcodegen` makes from `project.yml`; both builds
compile the kernels with `Tools/embed-shaders.sh`.

## Run

```sh
# window -- for a human to look at, never as an automated check
granular --scale 1 --size 1024

# headless timing -- the ONLY source of performance claims
granular --bench --scene soup --size 2048 --steps 200 --batch 8

# headless correctness -- per-material counts and checksums, built to diff
granular --verify --scene tank --size 256 --steps 2000
```

`granular --help` lists every flag and scene.

## Controls

Window mode only:

| Input | Action |
|---|---|
| Left-click / drag | Paint the selected material |
| Ctrl-click, right-click, or drag | Erase |
| Option/Cmd + drag, or middle-button drag | Pan |
| Scroll or pinch | Zoom, centered on the cursor |
| Shift + scroll | Adjust brush radius |
| `[` / `]` | Shrink / grow brush radius |
| Click a material, or `0`–`9` | Select material |
| `-` / `=` | Cycle to the previous / next material |
| `v` | Cycle view mode: material → pressure → velocity → heat |
| Space | Pause / resume |
| `.` | Single-step (pauses first) |
| ⌘Z / ⇧⌘Z | Undo / redo: rewinds the whole world to before the last stroke or world change |
| ⌘N / ⌘R | Empty world / restart this world (more in the New World menu) |

## Scenes

`--scene NAME`:

| Scene | What it is / tests |
|---|---|
| `empty` | Nothing but the border |
| `default` | Stone/sand/water, no reaction can fire — the scene the mass-conservation claim is made on |
| `mixed` | `default` plus lava/oil/fire/plant pockets |
| `soup` | 92% occupancy, nine materials, every reaction row under pressure — the benchmark worst case |
| `pile` | Hopper onto a floor — `--verify` prints `REPOSE` (angle of repose) |
| `tank` | 256-wide water basin, dam-break — `--verify` prints `LEVEL` and `SLOPE` (mid-collapse wedge shape) |
| `tankoil` | Same basin filled with oil — the live control for the interior-mobility rule (oil must not wedge) |
| `vessel` | Sealed 45° diamond — `--verify` prints `LEAK`, the diagonal-wall containment test |
| `layers` | Inverted oil/water/sand — `--verify` prints `ORDER` (buoyancy) |
| `lavawater`, `lavaash` | Lava-cooling reaction scenes |
| `oilfire` | Burning oil pool — fire front, gas plume, and pressure-burst scenes |
| `garden` | Burning plant bed — combustion and smoke plume |
| `burst` | Flat sand bed with a burning column beneath it — the pressure-burst throw scene |
| `thermal` | Lava and water compartments joined by a metal bar, ice in the water — every material change is a phase transition |

## Screenshots

<p align="center">
  <img src="docs/images/screenshot-tank-collapse.png" width="240" alt="tank scene mid-collapse, a wedge-shaped slope">
  <img src="docs/images/screenshot-oilfire.png" width="240" alt="oilfire scene, a connected fire front with an emissive halo">
  <img src="docs/images/screenshot-garden.png" width="240" alt="garden scene, a burning plant bed with a smoke plume">
</p>

## Verification / testing

- `./nonneg.sh` — the three non-negotiables, checked in under a minute:
  exact per-step mass conservation (strong form: on every scene, every
  material with no reaction row must satisfy `min == max` across *every*
  sampled step, not just `total_delta == 0`), bit-identical determinism
  across processes/threadgroup shapes/halo sizes, and the sealed `vessel`
  scene holding every material — with `GR_SEAL_SHRINK` as a positive
  control that must show a leak.
- `./scenes-regress.sh` — the permanent regression battery: cross-process
  determinism, threadgroup-shape and halo agreement, and PASS/FAIL bands
  per scene for repose angle, water levelling, viscosity, density ordering
  and reaction burnout. Includes a mid-transient `SLOPE` assertion so a body
  of water that stands as a vertical wall for hundreds of steps before
  leveling cannot pass by looking only at the endpoint.
- `--paint-test` — headless exercise of the brush path: paints every
  material, erases, strokes over the world edge, steps the kernel, and
  asserts the world is still legal. Exit 1 on any failure.
- `./first-look.sh` — opens the scenes a human should watch, at a readable
  zoom, with what to look for printed above each. Window mode; never run
  as an automated check.

## Performance

Apple M5, 10 GPU cores, macOS Darwin 27, headless `--bench`/`--verify`.

**Current** (2048² / 4.2M cells, `--batch 8`, all reaction/mobility/pressure
work landed):

| Scene | ms/step | steps/s | Source |
|---|---|---|---|
| `default` | 2.274 | 440 | commit `55246f8` |
| `tank` | 1.384 | 723 | commit `55246f8` |
| `oilfire` | 1.432 | 698 | commit `55246f8` |
| `soup` (worst case, 92% occupancy) | 4.172 | 239.7 | commit `2b8a4bf` |

**Baseline**, for comparison (same grid, before interior mobility / the
closed reaction graph / the pressure field landed, commit `ad1935f`):

| Measurement | Command | Value |
|---|---|---|
| `default` throughput | `--bench --size 2048 --steps 200 --batch 8` | 781 steps/s |
| `soup` throughput | same, `--scene soup` | 261 steps/s |
| `tank` throughput | same, `--scene tank` | 903 steps/s |
| Sand repose angle | `--verify --scene pile --size 512 --steps 12000` | 28.33° (unaffected by later liquid work) |
| `tank` time-to-level | `--verify --scene tank --size 256 --steps 2000` | 1299 steps → **211 steps** once liquids got interior mobility |
| Sealed vessel (2000 steps) | `--verify --scene vessel --size 256 --steps 2000` | `escaped=0 held=14156 sealed=1` |

**Earlier headless ceiling test** (three-material scaffold, before the
current material/reaction set — see `FINDINGS.md`):

| Grid | Scheme | ms/step | sim steps per 16.67ms frame |
|---|---|---|---|
| 4096² (16.7M cells) | propose/commit | 2.22 | 7.5 |
| 4096² (16.7M cells) | Margolus (rejected — leaks through corner-touching diagonal walls) | 0.139 | 120 |

## Architecture

- **Propose/commit**, two GPU dispatches per step. Propose writes an intent
  buffer as a pure function of the source cell; commit resolves every
  destination's winner by a strict total order over immutable inputs — a
  bijection, so mass conservation is free by construction and the result is
  reproducible.
- **Materials are rows, never code.** One rule evaluator reads a property
  table (density rank, ladder bitmask, dispersion reach, travel distance,
  reaction tags); adding a material never adds a kernel branch.
- **Reactions are keyed on the ordered pair `(mover, blocker)`** and
  evaluated exactly where a move is rejected — no separate adjacency-scan
  pass.
- **A coarse pressure field**: a 4:1 fixed-point (int16 Q8) pressure/velocity
  grid, double-buffered, advanced by semi-Lagrangian advection clamped to
  ±1 coarse cell plus one Jacobi relaxation pass — integer-only, hand-rolled
  bilinear sampling, no hardware sampler (its precision is
  implementation-defined and a cross-device determinism hazard). It runs in
  its own dispatch strictly between commit and the next propose, and
  couples out only as a sign-per-axis ladder bias — it reorders what a
  mover tries first, and above a threshold offers the against-gravity rung;
  it never adds displacement and never overrides containment.

## Clean-room

- The Powder Toy is GPL-3.0. Mechanics, physics and genre conventions are
  not copyrightable; expression is. This project's code, material tables,
  reaction rows and save format were derived from first principles, not
  copied or adapted from The Powder Toy or any other GPL falling-sand
  implementation.
- The Powder Toy's source was never read while writing this project — every
  agent that has touched this repository attests to that rule explicitly in
  its own commit message.

## Licence

- All rights reserved, with permission to download and play the app for free,
  read the code, and build it for yourself. See [LICENSE](LICENSE).
- Not open source, on purpose: it keeps a future Steam-vs-open-source decision
  open rather than foreclosing it.
