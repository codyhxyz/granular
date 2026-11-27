//
//  Thermal.h -- heat DIFFUSION over the temperature plane (docs/HEAT.md).
//
//  FUSED INTO COMMIT, NOT A PASS OF ITS OWN. commit_step decides (cell, from)
//  for every output address and then writes ONCE, through pc_emit; for a
//  non-void output, pc_emit writes th_diffused(from): the time-t temperature of
//  the cell whose matter lands here, after one step of diffusion evaluated
//  entirely on the immutable time-t cells and plane. So each step is
//  "diffuse at time t, then transport" -- a conserving map followed by a
//  permutation, which conserves. Nothing here writes a cell: heat can change
//  WHAT IS HOT, never WHAT IS WHERE, and every mass lemma is untouched.
//
//  WHY FUSED, MEASURED (docs/HEAT.md step 3). As a separate gather pass this
//  ran at roughly the bandwidth floor of re-reading the grid and the plane that
//  commit had just read: +7.6% soup, +10% default, +16% tank over transport
//  only. Fused, those re-reads are gone: +9.0% soup, +3.8% default, +1.1% tank.
//  The fusion is only that cheap because commit has ONE write site -- with
//  pc_emit inlined at each of commit's eight former write sites, soup cost +13%
//  on top of the separate pass.
//
//  THE SCHEME: explicit 4-neighbour diffusion written as EDGE FLUXES.
//
//      T'[c] = T[c] + sum over the 4 edges e of c of  flux_e(into c)
//      flux_e = round( min(k_a, k_b) * (T_b - T_a) / GR_T_FLUX_DEN )
//
//  WHY EDGES, NOT A STENCIL AVERAGE. A serial engine can "set me and my
//  neighbours to our mean" and conserve heat trivially, because nothing else
//  touches those values in that instant (docs/TPT_EFFICIENCY.md 3.1). In
//  parallel that write is a scatter. The gather-only equivalent is to give
//  every edge ONE value and let each endpoint apply it with opposite sign.
//
//  EXACT CONSERVATION, and the two things it rests on:
//
//    CANONICAL ORIENTATION. Every edge is evaluated from its LOW endpoint's
//    side (the left cell of a horizontal edge, the upper cell of a vertical
//    one): th_flux(T_low, T_high, ...) is the flux INTO the low cell. The high
//    cell computes the identical expression from the identical immutable
//    inputs and negates it. Same operands, same integer ops, same result -- so
//    the two halves cancel exactly and the sum over matter-to-matter edges is
//    zero, step after step.
//
//    STOCHASTIC ROUNDING ON A SHARED KEY. A small flux truncates to zero, and a
//    front then stalls short of equilibrium forever -- the failure that made
//    the plane 16 bits instead of 8, and still real at 16 for small k. So the
//    remainder of the division is rounded up with probability rem/DEN, using a
//    hash keyed on the EDGE (low cell's interior coordinate, axis, step). Both
//    endpoints key the same edge, roll the same bit, and stay antisymmetric.
//    Unbiased on average, bit-deterministic, and conserving. This is the one
//    place a TPT-style "chance proportional to conductivity" belongs: in the
//    least significant bit, not in whether conduction happens at all.
//
//  WHAT DOES NOT CONSERVE, ON PURPOSE, AND IS THEREFORE SWITCHABLE:
//
//    SURFACE EXCHANGE. A void neighbour sits at GR_T_AMBIENT (pc_emit forces it)
//    and is never updated here, so an edge to the void is a one-sided exchange
//    with an ambient reservoir at the void row's `conduct`: Newton cooling at
//    exposed surfaces, with no special case anywhere. GR_SURFACE=0 clears the
//    bit and every void edge becomes insulating; the non-void sum must then be
//    EXACTLY constant in any scene where no matter becomes void. That is the
//    positive control for this file.
//
//    THE CLAMP to [0, 65535]. Unreachable from physical inputs (it needs a cell
//    within a few units of 0 K or of 8192 K), and the alternative is a wrap.
//
//  INSULATING EDGES: the world boundary (the halo is never written, so it must
//  not be read as a reservoir either -- --halo invariance), and any material
//  with conduct 0 (the unused rows, so a corrupt id is not a heat path).
//
//  STABILITY. Explicit diffusion is stable while the four coefficients sum to
//  less than one whole difference: 4 * 255 < GR_T_FLUX_DEN, asserted below.
//  Stochastic rounding can overshoot a neighbour by at most four units (half a
//  kelvin) in a single step; it cannot ring, because the expected update is the
//  stable deterministic one.
//
//  NO FLOAT, ANYWHERE. Integer addition is associative, so no threadgroup shape
//  or compiler contraction can move a bit (the same rule Field.metal obeys).
//
//  NOT MODELLED YET, stated so nobody infers otherwise: heat CAPACITY. Every
//  cell has the same one, so T itself is the conserved quantity. A per-material
//  capacity makes c*T the conserved quantity and needs the flux divided per
//  endpoint -- a deliberate later step, not an omission to patch around.
//

#ifndef GRANULAR_THERMAL_H
#define GRANULAR_THERMAL_H
#include "GranularCommon.h"


static_assert(4 * 255 < GR_T_FLUX_DEN,
              "explicit diffusion is unstable unless 4 * max(conduct) < GR_T_FLUX_DEN");

/// q / DEN, floored, plus one with probability (q mod DEN) / DEN. q may be
/// negative; floor is done by offsetting to a positive value first, because a
/// right shift of a negative signed int is implementation-defined in the C++14
/// Metal is built on, and "probably arithmetic" is not a determinism argument.
/// |q| <= 255 * 65535 < 2^24, so the 2^25 offset keeps everything positive.
inline int th_round(int q, uint h) {
    const uint off = 1u << 25;                          // a multiple of DEN
    const uint uq  = (uint)(q + (int)off);
    const int  fl  = (int)(uq >> GR_T_FLUX_SHIFT) - (int)(off >> GR_T_FLUX_SHIFT);
    const uint rem = uq & (uint)(GR_T_FLUX_DEN - 1);
    return fl + (((h & (uint)(GR_T_FLUX_DEN - 1)) < rem) ? 1 : 0);
}

/// THE EDGE. Flux into the LOW endpoint from the HIGH one. Pure function of
/// its arguments, which both endpoints supply identically.
inline int th_flux(int tLow, int tHigh, int k, uint h) {
    return th_round(k * (tHigh - tLow), h);
}

/// The rounding key for the edge whose low endpoint is interior cell `low`.
/// axis 0 = the edge to its right, 1 = the edge below it. Interior coordinates,
/// so --halo cannot see it.
inline uint th_edge_hash(constant GRUniforms &u, uint2 low, uint axis) {
    return gr_hash3(low.x ^ (axis * 0x68E31DA4u),
                    low.y ^ 0x1B56C4E9u,
                    u.stepLo ^ (u.seed * 0x2545F491u) ^ 0x3C6EF372u);
}

/// A neighbour's conductance, with the void's gated by GR_THERMAL_SURFACE. No
/// branch on a material id: the void is found by its table row, like everywhere.
inline int th_k(constant GRUniforms &u, uint m) {
    const int k = (int)gThermal[m].conduct;
    return (gr_is_void(m) && (u.thermal & (uint)GR_THERMAL_SURFACE) == 0u) ? 0 : k;
}


/// The DIFFUSED time-t temperature of the non-void interior cell at index ci,
/// interior coordinate gid: its own T plus the four canonical edge fluxes, every
/// operand read from the immutable time-t cells and plane. Pure function of
/// (time-t state, ci), so ANY thread may evaluate it for ANY cell and get the
/// same bits -- which is what lets commit evaluate it at `from`.
inline ushort th_diffused(device const uchar4 *src, device const ushort *tsrc,
                          constant GRUniforms &u, uint ci, uint2 gid)
{
    const uint m = gr_mat(src[ci]);
    const int t  = (int)tsrc[ci];
    const int km = (int)gThermal[m].conduct;
    const uint last = u.size - 1u;
    int dt = 0;
    if (gid.x > 0u) {
        const uint ni = ci - 1u;
        const int  k  = min(km, th_k(u, gr_mat(src[ni])));
        dt -= th_flux((int)tsrc[ni], t, k, th_edge_hash(u, uint2(gid.x - 1u, gid.y), 0u));
    }
    if (gid.x < last) {
        const uint ni = ci + 1u;
        const int  k  = min(km, th_k(u, gr_mat(src[ni])));
        dt += th_flux(t, (int)tsrc[ni], k, th_edge_hash(u, gid, 0u));
    }
    if (gid.y > 0u) {
        const uint ni = ci - u.stride;
        const int  k  = min(km, th_k(u, gr_mat(src[ni])));
        dt -= th_flux((int)tsrc[ni], t, k, th_edge_hash(u, uint2(gid.x, gid.y - 1u), 1u));
    }
    if (gid.y < last) {
        const uint ni = ci + u.stride;
        const int  k  = min(km, th_k(u, gr_mat(src[ni])));
        dt += th_flux(t, (int)tsrc[ni], k, th_edge_hash(u, gid, 1u));
    }
    return (ushort)clamp(t + dt, 0, 65535);
}
#endif
