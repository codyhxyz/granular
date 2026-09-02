# Kernel interface

Everything a kernel-implementation agent needs. If something here disagrees
with the code, the code wins — but say so, because it means this document has
rotted.

Authoritative sources:

| File | Holds |
|---|---|
| `Sources/GranularShaderTypes/include/GranularShaderTypes.h` | cell byte layout, intent codes, `GRUniforms` |
| `Sources/granular/Kernels/GranularCommon.h` | addressing helpers, accessors, the binding contract as the kernels see it |
| `Sources/granular/Scheme.swift` | pass list, dispatch shapes, ping-pong policy |
| `Sources/granular/Simulator.swift` | the actual binding calls |

## Which file do I own?

| Agent | File | Everything else |
|---|---|---|
| Margolus | `Sources/granular/Kernels/Margolus.metal` | do not touch |
| Propose/commit | `Sources/granular/Kernels/ProposeCommit.metal` | do not touch |

Both files currently compile and run as mass-conserving no-ops, so the tree is
green before either of you starts and stays buildable for the other agent while
you work. No Swift edit should be necessary. If you think you need one, that is
a scaffold bug — report it rather than editing around it.

## Build and run

```sh
swift build                  # debug
swift build -c release       # use this for any number you intend to quote
```

Metal shaders are compiled by `Plugins/GranularMetalPlugin`, which shells out to
`xcrun -sdk macosx metal` and links one `granular.metallib`. That metallib is
then emitted as a base64 string in a generated Swift file and loaded at runtime
with `MTLDevice.makeLibrary(data:)`. Consequences worth knowing:

* **A shader syntax error fails `swift build` with exit status 1**, with the
  usual file:line diagnostics. Shader errors are build errors, not runtime
  surprises.
* There is no bundle lookup and no working-directory dependence — the binary
  carries its own shaders.
* Editing a `.metal` file *or* either `.h` triggers recompilation.

Never run the default (window) mode as an automated check. Use `--bench` and
`--verify`, both of which are headless and open no window.

## Cell byte layout

One byte per cell. Not packed further, on purpose: packing to 2 bits would
force read-modify-write of neighbouring cells' bits, which destroys the
disjoint-ownership property the whole determinism argument rests on.

```
  bits [1:0]  material, DENSITY-ORDERED
                0 = EMPTY, 1 = WATER, 2 = SAND, 3 = WALL
  bit  [2]    FLOW   water lateral preference: 0 = left, 1 = right
  bits [7:3]  TINT   5-bit static colour jitter, assigned at spawn
```

The density ordering is load-bearing. `gr_mat(a) > gr_mat(b)` *is* "a sinks
through b" for every mobile pair, and WALL being the maximum means nothing
displaces it even before an explicit wall guard.

> **Note for the propose/commit agent:** your design sketch proposed a 4-bit
> material field with `SAND=1, WATER=2`. The scaffold uses the 2-bit
> density-ordered field above instead, because scene generation, the CPU
> verifier and the renderer are shared between both schemes and can only have
> one encoding. Three materials plus a FLOW bit fit comfortably. Your intent
> buffer is entirely separate and entirely yours.

Accessors in `GranularCommon.h`: `gr_mat`, `gr_flow`, `gr_tint`,
`gr_with_mat`, `gr_with_flow`, `gr_empty_cell`.

TINT is a free conservation tracer. It rides in the same byte and is carried by
whatever moves the cell, so `bytehash` in `--verify` catches duplication bugs
that a material count alone would miss.

## Binding contract

Identical for every pass of every scheme. The host binds **all** of these on
**every** dispatch whether or not your kernel uses them, so indices never shift.

| Index | Binding | Contents |
|---|---|---|
| `buffer(0)` | `device uchar4 *src` | grid to read this pass |
| `buffer(1)` | `device uchar4 *dst` | grid to write this pass |
| `buffer(2)` | `device uchar *intent` | one byte per cell of scratch |
| `buffer(3)` | `constant GRUniforms &u` | uniforms, via `setBytes` |
| `buffer(4)` | `device atomic_uint *dbg` | 16 counters, zeroed each step |
| `texture(0)` | `texture2d<uint, access::read_write>` | view over `buffer(0)` |
| `texture(1)` | `texture2d<uint, access::read_write>` | view over `buffer(1)` |
| `texture(2)` | `texture2d<uint, access::read_write>` | view over `buffer(2)` |

**THE CELL IS FOUR BYTES** (`material | regA | regB | flags`, see
`GranularShaderTypes.h`). The grid textures are `rgba8Uint` and the intent
texture is `r8Uint`; all three are **linear texture views over the exact same
bytes** as the buffers — created with
`MTLBuffer.makeTexture(descriptor:offset:bytesPerRow:)`, zero copy, same
physical pages, which is the unified-memory payoff. Use whichever view suits
your kernel. Do not mix views of the *same* grid within one dispatch.

Both are integer formats: `tex.read(uint2(x, y))`. `sample()` does not exist for
them and will not compile.

Texture width is `u.width` (the padded width), not `u.stride`.

## Geometry and addressing

```
padded width = padded height = size + 2 * halo
stride       = padded width IN CELLS, rounded up so that both
               stride * 4 (rgba8Uint grid rows) and stride (r8Uint intent rows)
               satisfy minimumLinearTextureAlignment
```

`u.stride` is **cells per row, not bytes**. `gr_index` returns a CELL index and
is correct for both `uchar4 *grid` and `uchar *intent`, which share a geometry.

At `--size 4096 --halo 16` on this machine: padded `4128 x 4128`, stride 4128
cells, 65.0 MiB per grid buffer, 146.3 MiB resident for two grids plus intent.
Re-derive rather than quoting: `--bench` prints the real numbers on its second
`INFO` line.

**Index with `gr_index(u, x, y)`, which is `y * u.stride + x`. Never
`y * u.width + x`.** Stride and width differ whenever the padded width is not
already aligned. This is the single easiest way to silently corrupt the grid.

### The border

A ring of `halo` cells (default 16, always even, always `>= chainDepth`) on all
four sides is `GR_STONE`, is never dispatched over, and must never be written.
This buys, in one move:

* every radius-`<= halo` read from an interior cell is in bounds;
* a full `chainDepth`-deep downward scan from any interior cell is in bounds;
* the "out-of-bounds reads as 0 == EMPTY" mass-sink footgun is structurally
  impossible;
* zero bounds branches in the hot path.

`--verify` reports `halo=ok` or `halo=BROKEN`, so a stray write into the border
is caught immediately rather than showing up as a slow checksum drift.

### Y grows downward

Row 0 is the top of the world. Gravity is `+y`.

## Dispatch

The host uses `dispatchThreads` (non-uniform threadgroups), so there is no
padding and no rounded-up grid to bounds-check against.

| Scheme | Passes | `threadsPerGrid` | `gid` means | Default `tg` |
|---|---|---|---|---|
| `null` | 1 | `(size, size, 1)` | interior cell | 32x8 |
| `passthrough` | 1 | `(size, size, 1)` | interior cell | 32x8 |
| `margolus` | 1 | `(size/2 + 1, size/2 + 1, 1)` | 2x2 block | 32x2 |
| `propose-commit` | 2 | `(size, size, 1)` | interior cell | 32x16, 32x8 |

* Per-cell: absolute cell is `gr_cell(u, gid)`, i.e. `gid + halo`.
* Margolus: block top-left is `gr_block_origin(u, gid, ox, oy)`, which is
  `halo - o + 2*gid`. Offsets are *subtracted* so the phase-shifted lattice
  stays inside the allocation for every phase; `halo >= 1` guarantees it. The
  `+1` on the grid extent is what makes the shifted lattice still cover the
  interior's far edge.

Retune threadgroups without touching Swift:

```sh
granular --bench --scheme margolus --size 4096 --tg 32x4
granular --bench --scheme margolus --size 4096 --sweep-tg
```

`--sweep-tg` runs a scheme-appropriate set and prints one `RESULT` per shape.

The host sets `threadGroupSizeIsMultipleOfThreadExecutionWidth = true` only when
it is genuinely true for the shape being dispatched, and asserts
`threadExecutionWidth == 32` at startup (it is, on this M5).

## How the phase / step number reaches you

`GRUniforms` is rebuilt per pass and uploaded with `setBytes` at `buffer(3)`.

```c
u.stepLo, u.stepHi   // monotonic sub-step counter, 64-bit, split
u.phase              // stepLo & 3, precomputed for Margolus
u.pass               // 0-based pass index within the step
u.seed               // world seed
u.chainDepth         // --chain-depth, default 16, always <= halo
u.flags              // GR_FLAG_DOUBLE_BUFFER
```

`gr_phase_ox(u)` / `gr_phase_oy(u)` decode `u.phase` into the standard four-cycle
`(0,0) (1,0) (0,1) (1,1)`. You are not obliged to use them — Margolus owns its
phase policy and may derive whatever it likes from `u.stepLo`.

The step counter is part of world state. If saves ever happen, restoring it is
required for determinism across save/load.

## In-place versus ping-pong

`GR_FLAG_DOUBLE_BUFFER` in `u.flags` tells you which you are in.

**Clear (in-place).** `buffer(0)` and `buffer(1)` alias the same allocation.
Legal only because a Margolus block is read and written by exactly one thread
and touched by no other — disjoint ownership, no barrier needed. Exploit it: if
your permutation is the identity and no FLOW bit changed, **return without
writing**. Most of a settled world is inert, so write traffic should collapse
from ~16.7 MB/step to a few MB. That skip is the entire argument for in-place;
it is not available to a ping-pong scheme, which must write every cell every
step whether or not anything happened.

**Set (ping-pong).** Distinct allocations, swapped by the host after the pass
marked `swapAfter`. **You must write every cell you are responsible for.** A
cell you skip keeps whatever was in `dst` two steps ago. This is the
mass-destruction failure mode for `propose-commit`, which is why the stub's
fall-through is an unconditional `dst[i] = src[i]`.

Per scheme:

| Scheme | Buffers |
|---|---|
| `margolus` | in-place, unless `--double-buffer` |
| `propose-commit` | always ping-pong |
| `passthrough` | always ping-pong |
| `null` | in-place (writes nothing) |

`--double-buffer` exists so Margolus can A/B its own ownership assumptions:

```sh
granular --verify --scheme margolus --steps 200 --seed 1 > a.txt
granular --verify --scheme margolus --steps 200 --seed 1 --double-buffer > b.txt
diff a.txt b.txt     # must be empty
```

Any divergence is an in-place ownership bug. This already passes with the stub.

## Encoder structure

One `MTLComputeCommandEncoder` per command buffer, `dispatchType: .serial`, all
passes and all batched steps inside it. Metal's implicit inter-dispatch barrier
on a serial encoder is exactly the guarantee propose/commit needs between its
two passes.

Do not hand-roll fences. Do not ask for separate command buffers per sub-step —
that would pay tens of microseconds of submission overhead each, which at K=8
sub-steps per frame is a large fraction of the budget.

`--per-pass` splits the encoder to sample timestamps at encoder boundaries. It
distorts absolute timing upward; read the `PASS` lines as a ratio between
passes, never as a step cost.

## Intent buffer (propose/commit only)

One byte per cell, same geometry and stride as the grid.

```c
GR_I_NONE 0
code      = 1 + dir * GR_I_KINDS + kind        // 1 .. 24
kind 0    GR_K_FREE    move into a void cell (or one provably vacating)
kind 1    GR_K_SWAP    transpose with a displaceable occupant
kind 2    GR_K_REACT   the move was BLOCKED and a reaction row fired

dir  0 ( 0, +1) down        dir  4 (+1,  0) right
dir  1 (-1, +1) down-left   dir  5 ( 0, -1) up
dir  2 (+1, +1) down-right  dir  6 (-1, -1) up-left
dir  3 (-1,  0) left        dir  7 (+1, -1) up-right
```

Build and decode them with `gr_intent(dir, kind)` / `gr_intent_dir(code)` /
`gr_intent_kind(code)`.

The three kinds are **distinct codes on purpose**. Chain-through legality is the
exact test `intent[down] == gr_intent(0, GR_K_FREE)`. If a swap or a reaction
shared that code, a cell whose vacating is conditional would read as an
unconditional vacate and mass would be destroyed. This is the most important
encoding decision in the layout; do not collapse them.

**Only direction 0's FREE code may be trusted as "provably vacating."** It is
the unique class-0 slot in `pc_winner`, scanned first, so it always wins. A
riser (`rises = 1`) moves along direction 5, which is scanned later and can
lose, so no rule may depend on a riser vacating — and `pc_can_fall_chain` is
restricted to `rises == 0` for exactly that reason.

The host does **not** clear the intent buffer between steps. Propose is expected
to rewrite it in full every step. If you early-out, write `GR_I_NONE` rather
than skipping, or commit will read last step's intent.

## Determinism rules

* No `simd_` reductions, no `simd_shuffle`, no cross-lane ops anywhere that
  affects simulation state. Tie-break and winner selection stay pure per-lane
  integer math. The whole determinism argument rests on "pure function of the
  previous grid, no inter-thread communication". Cross-lane ops are fine in
  bench-only reductions, where integer addition is order-independent anyway.
* No atomics on simulation state. `buffer(4)` is for your own instrumentation
  only; nothing in the scaffold interprets it.
* No reliance on dispatch order, threadgroup scheduling order, or thread
  arrival order.

## Verifying your work

```sh
# one VERIFY line per step, fixed field order, built to diff
granular --verify --scheme margolus --size 1024 --steps 200 --seed 7

# thin the stream on long runs
granular --verify --scheme margolus --size 4096 --steps 2000 --verify-every 100
```

```
VERIFY step=0 empty=13465163 water=1832864 sand=1143349 wall=335840 total=16777216 \
       mathash=0x96c04a2542a4b58d bytehash=0x01c673b10bbbb7fe halo=ok
CONSERVATION water_delta=0 sand_delta=0 wall_delta=0 halo=ok ok=1
```

* `water/sand/wall` must never change. `empty` absorbs nothing — it is just
  `total - the rest`.
* `mathash` is the mass-conservation fingerprint (material bits only).
* `bytehash` also covers TINT and FLOW, so it is strictly stronger; it changes
  every step in a working sim, which is the point — it is how you compare two
  runs for bit-exactness.
* `halo=BROKEN` means something wrote into the WALL border.
* Both hashes are order-independent (wrapping addition of a per-cell mix), so a
  GPU-side reduction can reproduce them later without caring about scheduling.

Counting runs on the CPU straight off the shared buffer — unified memory means
no readback, no `synchronize`, no staging allocation. At 4096² it is a 16.8 MB
scan, cheap enough to leave on.

The step-0 line is identical for every scheme at the same `--size` and `--seed`.
That is your cross-scheme starting-state check.

## Reference numbers to beat

Apple M5, 10 GPU cores, 32 GB unified, macOS 27, release build, 4096²,
`--batch 8`, 500 measured steps after 50 warmup. Reproduce with the commands in
the README.

| Scheme | `gpu_ms`/step | What it measures |
|---|---|---|
| `null` | 0.136 | thread-launch floor, 16.8 M threads, zero memory traffic |
| `margolus` (stub) | 0.041 | launch floor for 4.2 M block-threads, zero traffic |
| `passthrough` | 0.327 | full ping-pong round trip, ~103 GB/s effective |
| `propose-commit` (stub) | 0.552 | 2 dispatches, intent write + identity commit |

Read your kernel's cost as "how much on top of the stub in the same row".

`passthrough` is the floor no ping-pong scheme can beat. Margolus starts from a
much lower floor precisely because in-place lets it skip writes.
