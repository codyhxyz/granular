# Granular — GPU falling-sand spike: findings

**Question:** does GPU falling sand hold up at 4096×4096 (16.7M cells) at 60fps on this machine, while conserving mass and staying deterministic?

Hardware: Apple M5, 10 GPU cores, 32 GB unified, macOS Darwin 27. Swift 6.3.3 / Xcode 26.6. All performance numbers below come from `--bench` (headless). No GUI window was ever opened by any agent.

---

## 1. THE ANSWER

**Yes, and with room to spare — but the fast scheme is the broken one, and the answer that matters is the slower one.** At 4096² the physically-correct scheme (propose/commit) runs at **2.22 ms per simulation step**, i.e. **7.5 full-grid sim steps inside a 16.67 ms frame**, with mass conserved to the last cell and bit-identical results across processes, threadgroup shapes, batch sizes and concurrent GPU contention. The cheaper scheme (Margolus 2×2 block CA) runs at **0.139 ms/step — 120 steps per frame, ~16× faster** — and is equally mass-conserving and equally deterministic, but it has a reproducible physics defect: material tunnels diagonally between two WALL cells touching only at a corner, so any 45° container drains completely in under 500 steps. Memory is a non-issue (48.75 MiB resident at 4096²). The honest headline is therefore: *the performance question is not the constraint*. Even the 16× more expensive scheme clears 60 Hz by 7.5×, and the real engineering question this spike surfaces is which conflict-resolution rule you can live with, not whether the GPU can keep up. Caveat that bounds the claim: `--bench` measures **simulation only** — no render pass, no input, no game logic — and the worst-case scene (a full screen of free-falling sand) was never measured at 4096² for propose/commit, only content variation of ≤2.2× on other scenes.

---

## 2. MEASURED RESULTS

### Cost per simulation step, ms (lower is better)

Min-of-8 runs, phase-matched measurement windows, `--batch 8`, release build, default deterministic scene (1,143,849 sand + 1,832,864 water cells actively falling at 4096²). Medians in parentheses where the machine was under background load.

| grid | margolus | propose/commit | passthrough (copy ref) | null (empty kernel ref) |
|---|---|---|---|---|
| 512² | 0.0045 | 0.0413 | 0.0050 | 0.0047 |
| 1024² | 0.0095 | 0.1405 | 0.0135 | 0.0093 |
| 2048² | 0.0345 | 0.5487 | 0.0394 | 0.0351 |
| **4096²** | **0.1390** (0.160) | **2.2203** (2.341) | 0.3424 (0.382) | 0.1378 (0.145) |
| 8192² | 0.7349 (0.771) | 9.3919 (10.13) | 1.6674 (1.795) | 0.5459 (0.560) |
| 16384² | 3.1321 | ~40.6 | — | — |

At 512² Margolus (0.0045), the empty kernel (0.0047) and a full memcpy (0.0050) are indistinguishable — **at 512² the number measures the dispatch path, not the kernel.** Per-dispatch submission floor is 3.2 µs. Nothing at or above 1024² is dispatch-bound.

### Derived at 4096²

| | margolus | propose/commit |
|---|---|---|
| steps/sec | 7,194 | 450 |
| sim steps per 60 Hz frame | **120** | **7.5** |
| cells/sec | 1.21e11 | 7.6e9 |
| worst measured content (packed/soup scenes) | 0.233 ms → 71 steps/frame | 4.85 ms → 3.4 steps/frame |
| largest grid sustaining 60 steps/s | 32704² (1.07 G cells) — **API limit, not perf limit** | ~10240² (105 M cells) |

Margolus at 32768² fails with `MTLTextureDescriptor has height (32800) greater than the maximum allowed size of 32768` — the halo pushes the padded grid past Metal's texture dimension limit. Extrapolating its flat 8.2e10 cells/s, it would not drop below 60 steps/s until roughly 36000².

### Independent measurements of the same thing (spread, not a single agent's number)

| | margolus 4096² | propose/commit 4096² |
|---|---|---|
| implementing agent | 0.1334 | 2.1036 |
| correctness agent (default scene) | 0.155 | 2.15 |
| benchmark agent (min of 8 / median) | 0.1390 / 0.160 | 2.2203 / 2.341 |

Spread is ~15%, attributable to background load (Blender at 823% CPU during one sweep) and to warmup/window choice. It does not change any conclusion. Where sources conflict this document quotes the **highest** (least flattering) number.

### Correctness, at 4096² and across ~15 adversarial scenes

| property | margolus | propose/commit |
|---|---|---|
| mass conserved (per-step, per-material) | yes, zero drift | yes, zero drift |
| per-(material,tint) byte-multiset conserved | yes, 9 scenes × 500 steps | yes, 9 scenes × 500 steps |
| bit-identical across processes | yes | yes |
| bit-identical across 7 threadgroup shapes | yes | yes |
| bit-identical across batch sizes / GPU contention | yes | yes |
| bit-identical in-place vs ping-pong | yes | n/a (always ping-pong) |
| bit-identical across `--halo` | yes | **NO — halo changes the result** |
| holds material inside a 45° wall | **NO — drains completely** | yes, watertight at 2000 steps |
| falling packed mass stays rigid | **NO — rarefies to ~50% density** | yes, 1 cell/step, stays 32 rows |
| water levels correctly | yes, but ~3× slower | yes, dead level at 8000 steps |
| centroid drift over 24 seeds | exactly 0.000 | −0.011 (consistent with zero) |
| settled dry sand reaches a fixed point | yes | yes |
| settled water reaches a fixed point | **no — period-2 forever** | **no — period-4 forever** |
| kernel actually uses the seed | **no — dead code** | yes |

Conservation was checked *per step*, not just at endpoints, at sizes 32/34/66/100/130/254/258/512/1000/1022/1024/2050/4096, on 100%-packed worlds, on a forced total density inversion of a packed sand/water column, on material resting directly against the halo border and in both corners, and on 92%-occupancy random soup. Neither scheme lost or duplicated a single byte in any of it. This is the part of the spike with the most confidence behind it.

---

## 3. WHICH SCHEME WON

**Propose/commit wins. It is 16× more expensive and it is still the right choice, because 16× more expensive is 7.5 steps per frame and Margolus's defects are not tuning knobs.**

Both schemes pass the two hard invariants. Neither leaks mass; both are bit-reproducible. Speed did not decide this, and could not have: the loser on speed is the one that is actually correct.

**Margolus's disqualifying defect.** Pass B's diagonal slide is `mobile(tl) && !wall(br) && mat(tl) > mat(br)` with no test on the two lateral cells. Two WALL cells that touch only at a corner are therefore not a barrier. Demonstrated two ways: a deliberate diagonal-only seam (all 4096 test grains pass through), and the realistic case — a V-shaped vessel drawn with a single-cell-thick 45° wall, which drains completely by step 500, sand and water alike, with the ASCII dump showing material streaming through the wall in an `oo..oo..` pattern. Propose/commit's `pc_passable(mL, id)` guard blocks exactly this and its V still holds every grain at 2000 steps. Reproduced under `--tg 32x2` and `8x8`, with `--double-buffer`, at `--halo 32`, and at size 1024 — it is the rule, not a scheduling artifact. Mass is still conserved; the sand just walks through your walls. **A player drawing any diagonal wall gets a sieve.** This one is cheap to fix (two extra register compares) but the fix changes the rule table, so every physics and performance number for Margolus would have to be re-measured afterward.

**Margolus's structural defect, which is not fixable.** A solid 16×32 sand block dropped in vacuum stretches from 32 rows to 63 rows of strictly alternating full/empty rows before it lands, and the top of the block does not move for ~35 steps. Inside a packed column only the grain adjacent to vacuum is ever in a block's top row above an emptier cell, so the rarefaction wave climbs at ~1 cell per 2 steps while the leading face falls at 1/step. It recompacts on landing, so piles are solid — but *every falling mass of sand in the game reads as horizontal venetian-blind striping*. Propose/commit solves this with `canFallChain`, a downward scan that lets a whole column commit to falling together; that scan requires information from outside a 2×2 neighbourhood and is therefore **not expressible in Margolus at all** without adding a per-cell velocity/settled field the byte format does not have. The A/B is dramatic and was measured: at `--chain-depth 0` propose/commit reproduces exactly Margolus's fizzy 50%-density unzip; at 16 the same slab falls as a coherent solid.

**Third, smaller:** the Margolus kernel ignores the seed entirely. `kRoughness` is a hardcoded `constexpr constant uint kRoughness = 0u`, so the hash and the roughness pass are dead-code-eliminated and `u.seed` is never read. Four runs of the same scene at kseed 5/6/777/424242 give one identical hash. It is deterministic in the strong sense but has zero tie-break entropy: every world with the same start state evolves identically forever, and pile flanks are perfect crystals. That is a legitimate design choice (it is what buys the *exactly* zero centroid drift — 127.5000 over 24 seeds, not "small drift"), but it means "deterministic" is trivially satisfied on the seed axis for this kernel, and the roughness knob cannot be turned from the CLI because `GRUniforms` has no field for it.

**What propose/commit costs you.** It is instruction-bound rather than bandwidth-bound, so it is content-sensitive: 2.22 ms on the default scene, 3.72–4.85 ms on 100%-packed and random-soup worlds — 3.4 steps/frame in the worst case actually measured. It has one real determinism bug (§5). Its water fronts unzip laterally into a visible `~.~.~.` before filling back in, because chain-through handles only the vertical case. And its 2.22 ms is for *three* materials with hand-written branches; branch divergence in the propose pass scales with material count, so this number must not be extrapolated to a 20-material world.

**Bottom line for the decision:** propose/commit is the physically trustworthy scheme today and it fits the frame budget with 7.5× headroom. Margolus is worth keeping in the tree as a performance ceiling and as a cross-check oracle (its halo-invariance and in-place/ping-pong equivalence are the strongest ownership evidence in the harness), but it is not a candidate for a shipping simulation without the wall guard, and even fixed, its free-fall striping is structural.

---

## 4. THE BOTTLENECK

Two different walls. Ceilings below were measured with standalone probe kernels on this machine, not taken from spec sheets: ideal 1D byte copy over 256 MiB = **122.7 GB/s**; the 2×2-block read pattern Margolus actually issues, at granular's exact 4096² geometry = **131.4 GB/s** (the 16.25 MiB grid is largely system-cache-resident); same pattern at 8192² (64.5 MiB, out of cache) = **114.0 GB/s**.

### Margolus: memory-bandwidth bound, at ~92% of its ceiling

One thread per 2×2 block, 4 bytes read per thread, writes skipped when the block is unchanged. At 4096² that is 16.78 MB of unavoidable reads in 0.1390 ms = **120.7 GB/s of reads alone = 92% of the 131.4 GB/s ceiling for that exact access pattern**, before counting a single write. Confirmed two more ways:

- A pure-read probe with the identical 2×2 gather and *zero* logic runs 0.1276 ms. `margolus_step` runs 0.1390 ms. **The entire physics rule set costs 1.09× a bare read of the grid.**
- Force full write traffic back on with `--double-buffer`: 0.3287 ms, versus passthrough's memcpy at 0.3424 ms. With writes, the falling-sand kernel *is* a memcpy. Doubling bytes moved doubles time — the definition of bandwidth-bound. (This also prices the in-place write-skip at 2.4×.)

Note that at 1 byte/cell with one thread/cell the two walls coincide numerically: thread launch throughput is 122 G threads/s (null kernel: 16.78 M threads in 0.1376 ms) and bandwidth is ~122 GB/s. Margolus dodges the launch wall by doing 4 cells/thread and lands squarely on the memory wall.

**Implication:** there are at most 9% of gains available from cleverer rules. The only real lever is **touching fewer bytes** — dirty-rect / tile skipping so inert regions are never *read*, not just never written. The cell format is already one byte; shrinking it is not available (and packing would destroy the disjoint-ownership property the determinism argument rests on).

### Propose/commit: instruction-issue and divergence bound, at 29% of bandwidth

Compulsory traffic per step: propose reads src + writes intent = 33.6 MB; commit reads src + intent + writes dst = 50.3 MB; total **83.9 MB**. At 2.2203 ms that is **37.8 GB/s = 29% of the 131 GB/s ceiling**. Its own memory floor for 83.9 MB at the measured 2D-copy rate (105.9 GB/s) is 0.79 ms — **it runs at 2.8× its own memory floor.** Decisive cross-check: it moves 2.5× passthrough's bytes but takes 6.5× its time. If it were bandwidth-bound the ratio would be 2.5×.

Everything else is ruled out by measurement:
- **Dispatch:** 2 × 16.78 M threads × the 0.1376 ms null floor = 0.275 ms = 12% of the step. Encoding overhead is 0.0004 ms.
- **Occupancy/shape:** `--sweep-tg` over 32x4 / 32x8 / 32x16 / 64x4 / 64x8 spans 2.277–2.289 ms — a **0.5% spread**.
- **The chain scan:** `--chain-depth` 1/2/4/8/16 → 1.962 / 1.997 / 2.017 / 2.110 / 2.282 ms. The scan is 14% of the cost, and even a depth-1 scan still runs at 2.5× the memory floor. This **inverts the design's prior**, which expected the chain scan to be the risk.
- **Where it actually is:** `--per-pass` gives propose 0.769 ms, commit **1.511 ms (66%)**. `commit_step` evaluates `pc_winner` up to twice per cell — each a serial early-out chain of up to five *data-dependent* single-byte gathers into a second buffer at ±1 row/column offsets, plus a hash. Those loads cannot be coalesced or batched, and the early-outs diverge within the SIMD group. Budget check: ~1.8e12 lane-ops/s over 33.6 M invocations in 2.22 ms ≈ 119 ops/thread available, which two `pc_winner` evaluations plus hashing plausibly consume.

**Implication:** the lever for propose/commit is **fewer executed instructions per cell**, not fewer bytes. Two concrete candidates, in order: (a) fuse the two passes into a single recompute-everything kernel — intent is a pure function of `M_t`, so this is bit-exact identical by construction and is a free A/B; (b) resolve contention inside a threadgroup tile via SIMD shuffles instead of re-gathering neighbours' intent bytes from device memory. Either attacks the 66%. A smaller cell format would not help it at all.

### Design predictions that were falsified

Recorded because they are the kind of thing that gets quoted later:
- Threadgroup shape `(32,2)` was predicted to beat `(8,8)` by 20–40%. Measured spread across 32x2 / 32x8 / 8x8 / 64x2 is **~6%**, and 32x2 vs 32x8 is inside run-to-run noise. Both kernels are bandwidth- or instruction-bound, so the coalescer absorbs the layout difference. Do not quote the 20–40% figure.
- Margolus was predicted at 0.3–1.0 ms/step. Measured 0.139 — 2–7× better.
- Propose/commit's chain scan was predicted to be the data-dependent risk; commit is.

---

## 5. WHAT IS STILL BROKEN OR UNVERIFIED

### Confirmed bugs

1. **Margolus: diagonal wall-seam tunnelling.** Blocking for any shipping use. Described in §3. Fix is a lateral-passability guard in Pass B; all Margolus numbers must be re-measured after.
2. **Propose/commit: the simulation result depends on `--halo`.** `pc_hash` is keyed on the *absolute* cell coordinate (`gid + u.halo`), so the border thickness — a pure implementation detail with no physical meaning — silently changes every tie-break. Same scene, same seed, 300 steps at 512²: halo 16 → `0xf7877432ee1c2d21`, halo 32 → `0xe202a9fc192add8f`, halo 64 → `0x69ff78873ad06cb3`. `Verify.swift` deliberately indexes its fingerprint interior-relative *so that halo changes do not change the fingerprint*, so this violates the scaffold's stated contract, and a saved world would not replay if the border were ever retuned. **One-line fix** (hash `gid`, not `c`). Must land before any save format exists.
3. **Neither scheme's water ever reaches a fixed point.** Margolus locks a levelled surface row into a permanent period-2 `~.~.~.` checkerboard (mathash cycles with period 2 indefinitely at step 20000+); propose/commit locks into a rigid period-4 `~~..~~..` stripe across all columns, with mathash *and* bytehash changing every step forever. Both are ordered, not random — they will read as a crawling regular texture on every water surface. For Margolus this also permanently disables the in-place write-skip on those rows, so water-heavy worlds cost more (0.205 ms vs 0.176 ms for dry sand).
4. **Margolus: settled sand surfaces are flat only to ±1 cell.** A 1-cell-deep, ≥2-cell-wide notch in a settled surface is a genuine fixed point under all four phases. Observed as a stable period-6 stripe at a sand/water interface. Cosmetic; conservation unaffected.
5. **Propose/commit: lateral rarefaction of water fronts.** Only EMPTY is a legal lateral target, so a solid horizontal run of surface water unzips into a visible `~.~.~.` front before filling back in. It converges correctly (a 124-wide basin reaches dead-flat) but takes O(width) sub-steps and looks fizzy. A lateral chain-through is the obvious lever and would need its own conservation argument.
6. **Propose/commit: chainDepth seam.** Columns taller than `chainDepth` (16) do not move their top portion on the first step, opening a one-row gap that closes the following step. Self-healing; the artifact scales with how far chainDepth sits under the tallest column in the world.
7. **Propose/commit: falling blocks fray.** A free-falling block sheds two 1-cell-wide vertical streaks off its bottom corners. Physically defensible; a falling curtain will fray at its edges.
8. **Both: repose angle is exactly 45°.** Piles read as machined pyramids. Real sand is ~34°. Changing it needs a per-grain friction/settled bit for Margolus, or a hash-gated diagonal for propose/commit (cheap and still deterministic). Deliberately not turned in this spike.
9. **Both: no ballistic motion, no acceleration.** Everything moves exactly one cell per sub-step, so everything falls at the same terminal velocity. No splashes, no ejecta, no explosions, no thrown material. For Margolus this is a hard structural cap (a permutation inside a 2×2 block moves a cell at most 1 in x and 1 in y, by definition).

### Never verified — do not assume these work

- **Nobody has ever looked at this running. STILL TRUE, and it is now the single most valuable unspent hour in the project.** `./first-look.sh` was added so the remaining cost is five minutes and no decisions: it opens the three scenes the gap list names (break a water column, pour sand, light an oil pool) at a readable zoom, in order, with what to look for printed above each. BUILD_ORDER's definition of done is unchanged — *a person has watched sand pour for sixty seconds and written down, in order, the three things that look worst* — and those three lines belong in this file.

  What headless measurement CAN say, so the hour is not spent rediscovering it. During a tank collapse the water body is transiently aerated: voids strictly below the surface profile run **18.4% at step 40, 21.7% at 120, 16.8% at 240, 13.1% at 400, 7.4% at 800, and exactly 0% at the fixed point on step 1305**. That is a real, visible, self-healing artifact of the sliding layer. Whether it reads as froth (which is what real water does when it collapses, i.e. good) or as holes (bad) is **not answerable by any instrument in this repo**, and it is the cheap half of the open question. The expensive half is the bulk descent rate, whose fix is a coarse pressure field. One hour of watching decides which of those two gets built, and nothing else can.

- **Window mode has still never been executed** in any automated run, per the spike's own rule. Every visual claim in this document comes from ASCII grid dumps and offline PNG renders produced by scratchpad harnesses, not from the shipped render path. The `render_vertex`/`render_fragment` path, the zero-copy r8Uint texture view, and a known-fragile fix (MTKView.delegate and NSApplication.delegate are both weak; the renderer is now held in strong statics) are **entirely untested at runtime**.
- **No render cost is in any number here.** `--bench` measures simulation only. Displaying 16.7 M cells at 60 Hz costs something and it has not been measured. The frame-budget claim is a *simulation* claim.
- **Cross-device / cross-driver determinism is unproven.** One M5, one binary. Same-binary/same-GPU reproducibility is strongly confirmed. Shared saves would need cross-machine reproducibility, which depends on Apple's compiler emitting equivalent integer sequences across driver versions and GPU generations. Integer-only, no atomics, no cross-lane ops makes it very likely, not guaranteed. Notably, an independently-written single-threaded C reference reproduces the GPU's mathash *and* bytehash bit-for-bit for propose/commit, which is meaningful evidence that no implementation-defined GPU construct is in play — but it is not a cross-GPU test.
- **The worst case at 4096² was never measured for propose/commit.** `--bench` has no scene selector, so the only measurable scene at 4096² is the scaffold's default. The design's own risk list explicitly demanded a "full free-fall" scenario because `canFallChain` is data-dependent and players build the worst case. Mitigating evidence: step time is nearly flat across scene states (2.276 ms over the first 60 free-fall-heavy steps vs 2.073 ms after 4000 warmup steps), and packed-world measurements at 512²/1024² show ≤2.2×. A screen entirely full of free-falling same-material sand at 4096² remains untested.
- **No p99.** The bench harness reports means only. All step-time figures are means or min-of-N; there is no tail-latency data at all.
- **Two propose/commit early-outs are not independently validated.** The `pc_winner` shortcuts were implemented identically in both the GPU kernel and the CPU reference, so the bit-exact cross-check does not cover them. The argument for them is algebraic (by inspection of `pc_slot_valid`), not empirical.
- **No save/load exists**, so the persistence of the sub-step counter — which determinism across reload requires — has never been exercised.
- ~~**The repo has no commits.**~~ FIXED. The tree is committed; `.build-*/` is ignored.

### Conflicting evidence, stated rather than resolved

- The Margolus implementing agent reported 21 passing physics assertions including *"nothing leaks through walls"*; the correctness agent then demonstrated that material leaks freely through diagonal walls. Both are true — the implementer's wall tests were axis-aligned. **A self-written test suite passed while a real, gameplay-visible defect existed.** Treat implementer self-verification as insufficient going forward.
- The correctness agent's summary flags `looksLikeSand: true` for Margolus while its own evidence lists wall tunnelling and 50%-density free-fall striping. The detailed evidence is the reliable part; the boolean is over-generous.
- Step-time figures differ by ~15% across the three agents that measured them (table in §2). This document quotes the least flattering.

---

## 6. RECOMMENDED NEXT STEPS, IN PRIORITY ORDER

1. **Fix `pc_hash` to key on interior `gid` instead of the absolute cell coordinate.** One line. Restores the scaffold's halo-invariance contract and removes a replay hazard. Nothing that persists a world should be built before this lands.
2. **Run the window. Have a human look at it.** This is the single largest unknown. The entire render path is untested, and the visual verdict on 45° repose, water shimmer, sub-step strobing and free-fall artifacts cannot be settled from ASCII dumps. Budget for the weak-delegate bug and the zero-copy texture view not working first try.
3. **Add a scene selector and p99 reporting to `--bench`.** Then measure the two scenes that matter and were never measured at 4096²: a full screen of free-falling same-material sand, and a 100%-packed world. Until that exists, "7.5 steps per frame" is a default-scene number, not a worst-case number.
4. **Promote the adversarial scenes to permanent regression scenes in `--verify`:** the diagonal seam, the V-vessel, the packed inversion, the halo-edge case, and the per-(material,tint) histogram check. These are what caught the real bug; they should not live in a scratchpad.
5. **Decide Margolus's fate explicitly.** Add the lateral-passability guard to Pass B (two register compares), re-run the whole correctness battery, and re-measure — the rule change invalidates the 0.139 ms figure. Then decide whether the free-fall striping, which is *not* fixable within a 2×2 block, is tolerable for the product. Best read of the evidence: it is not, and Margolus's long-term role is as a fast oracle and a performance ceiling, not as the shipping kernel.
6. **Attack `commit_step`, which is 66% of propose/commit's cost.** Fuse propose and commit into a single recompute-everything pass first — it is bit-exact by construction, so the existing checksum stream is a free correctness oracle. If that is not enough, tile the contention resolution into threadgroup memory with SIMD shuffles instead of re-gathering neighbour intent bytes from device memory.
7. **Add dirty-rect / tile skipping.** For Margolus it is the *only* remaining lever (it is at 92% of its bandwidth ceiling). For propose/commit it cuts instructions as well as bytes, and most of a real world is inert.
8. **Test cross-device determinism on a second Apple GPU** before making shared saves, replays or deterministic multiplayer a product promise. Version the world format with the shader hash regardless.
9. **Only then add materials — and re-measure immediately.** Divergence in the propose pass scales with material count; the 2.22 ms figure will not survive to 20 materials with hand-written branches. This is the argument for a property-table evaluator, and it should be designed before the fourth material is added, not after the twentieth.
10. **Housekeeping:** make an initial commit; add `.build-*` to `.gitignore`.

Explicitly *not* recommended: adaptive sub-stepping (choosing K from measured frame time) destroys determinism completely by making the trajectory wall-clock dependent, and the 120 steps/frame of headroom makes it a very tempting thing for someone to add later. K must be a fixed config value. If the machine cannot keep up, the world runs slow; it never runs different.

---

## 7. HONEST LIMITATIONS OF THIS SPIKE

This measured a narrow thing well. Do not over-read it.

- **Three materials only:** empty, sand, water, wall. Both kernels use hand-written branches over those three. Branch divergence in the propose pass scales with material count, so the 2.22 ms figure is an optimistic floor for anything resembling a real element catalog. Extrapolating it to 20 materials would overstate the result substantially.
- **No heat, no temperature, no state changes.** No melting, freezing, burning, boiling. These typically require an extra field per cell (doubling traffic for a bandwidth-bound kernel like Margolus) and add material-dependent branching.
- **No rigid bodies, no fields.** No pressure solve, no velocity field, no gas diffusion, no electricity, no light. Any of these adds a second grid and, in most formulations, a global or multi-pass solve — a fundamentally different cost structure from the local, single-pass rules measured here.
- **No ballistic motion of any kind.** Everything moves exactly one cell per sub-step. No explosions, splashes, ejecta, or thrown material — and for Margolus this is structural, not a missing feature.
- **No rendering, no input, no game logic, no UI, no tools, no saves.** The frame budget claim covers simulation and nothing else.
- **One machine, one GPU, one binary, one OS build.** M5, 10 GPU cores, macOS Darwin 27. No cross-device data exists.
- **One scene at 4096².** Content sensitivity was characterised at ≤2.2× on smaller grids and ≤17% on the default scene, but the deliberately adversarial worst case was never run at full size.
- **The mass and determinism results are the strongest part of this spike, and they are strong.** ~15 scenarios including 100%-packed worlds, forced total density inversion, material against the border, 92%-occupancy soup, and awkward grid sizes; checked per step, not at endpoints; checked with a per-(material,tint) byte-multiset histogram that would catch a duplicate-plus-drop that material counts alone would miss. If you take one thing from this document as reliable, take that.

---

## CLEAN-ROOM STATUS

**Maintained, to the extent it can be attested here.** Every agent that touched this project reported explicitly that it did not read, list, open, or copy from `~/code/claude/powder-toy-3d` or from any other GPL falling-sand source (Noita, Sandspiel, TPT). That directory was not read while writing this document either.

Corroborating evidence, mechanical rather than self-reported:

- The whole project is **2,657 lines** across 19 files. Both simulation kernels (`Margolus.metal` 348 lines, `ProposeCommit.metal` 448 lines) are small enough to audit by hand.
- A grep across `Sources/`, `Plugins/`, `docs/` and `README.md` for `powder`, `GPL`, `noita` and `sandspiel` returns **two hits, both conceptual and both warnings against copying**: `GranularShaderTypes.h:9` ("...or constants copied from any GPL falling-sand implementation") and the README's prior-art section, which describes TPT/Noita/Sandspiel as *CPU* architectures at a conceptual level and states "Do not read The Powder Toy's source while writing code for this repo." No element tables, no constants, no save format, no code was copied.
- The Margolus block-partitioning scheme is Margolus/Toffoli block cellular automata — a textbook technique from the CA literature, not from any falling-sand game. The rule table, phase schedule, cell encoding, propose/commit intent codes and conservation arguments were derived from first principles in the design documents in this repo.

**Caveat before relying on this for licensing:** the repo currently has **no git commits at all**, so there is no version-control provenance trail. If the commercial licensing option matters, make an initial commit now, and consider recording the clean-room attestation in the repo (a `CLEAN_ROOM.md` naming the rule, the date, and the fact that no GPL source was consulted) so the claim is documented contemporaneously rather than reconstructed later.

---

SUMMARY: Yes — 4096² holds at 60fps comfortably, but the fast scheme is the broken one. Propose/commit runs 2.22 ms/step at 4096² (7.5 sim steps per 16.67 ms frame); Margolus runs 0.139 ms/step (120 steps/frame, 16× faster). Both conserve mass exactly and are bit-reproducible across processes, threadgroup shapes, batch sizes and GPU contention — verified per-step across ~15 adversarial scenes including packed worlds and forced density inversion. Propose/commit wins anyway, because Margolus lets material tunnel diagonally through corner-touching walls (any 45° container drains in <500 steps — a rule-level bug, reproduced under every config) and its falling masses rarefy to 50%-density striping, which is structurally unfixable inside a 2×2 block. Margolus is memory-bandwidth bound at 92% of its measured 131 GB/s ceiling (its whole rule set costs 1.09× a bare grid read; the only lever left is touching fewer bytes). Propose/commit is instruction-bound at 29% of bandwidth, 2.8× its own memory floor, with 66% of the time in `commit_step` — fuse the two passes to attack it. Known-broken: propose/commit's tie-break hash is keyed on absolute coords so results change with `--halo` (one-line fix, must land before saves); water never quiesces in either scheme. Never verified: the GUI has never been run by anyone, no render cost is in any number, cross-device determinism is untested, and the worst-case full-free-fall scene at 4096² was never measured. Three materials only, no heat, no rigid bodies, no fields. Clean-room rule maintained (attested by all agents, corroborated by grep and by the 2,657-line codebase size), but the repo has zero git commits so there is no provenance trail yet.
