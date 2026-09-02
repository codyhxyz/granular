//
//  Margolus.metal -- DISABLED. This is a compiling no-op, deliberately.
//
//  ##########################################################################
//  ##  --scheme margolus IS UNSUPPORTED. It does not simulate anything.    ##
//  ##  The host prints                                                      ##
//  ##      WARN scheme=margolus status=unsupported reason=not_ported        ##
//  ##  on every --bench and --verify run that selects it.                   ##
//  ##########################################################################
//
//  WHY IT WAS NOT PORTED TO THE 32-BIT CELL
//  ----------------------------------------
//  PRD non-goals: "No Margolus work. One correct kernel beats two half-trusted
//  ones." BUILD_ORDER, "Not yet": Margolus is a PARTITIONED scheduling
//  strategy, and the behaviours the corpus needs -- a falling column deciding
//  together, liquid levelling -- are patterns unbounded along a ray, which a
//  2x2 block structurally cannot express. Its free-fall striping is a property
//  of the partition, not a bug, and it is not fixable inside a block. It also
//  never had the lateral-passability guard, so any 45-degree vessel drained.
//
//  The entry point survives so that Scheme.margolus stays a legal --scheme
//  value, the dispatch/threadgroup plumbing stays exercised, and a future agent
//  who wants a fast cross-check oracle has a file to open rather than a file to
//  create. Reviving it means writing a NEW rule set over uchar4 and the
//  property table, and re-measuring every Margolus number in FINDINGS.md --
//  none of them survive a rule change.
//
//  WHAT IT ACTUALLY DOES: the identity permutation on its 2x2 block. In-place
//  (the default) that is a pure no-op and it returns immediately. Under
//  --double-buffer it must still copy its four cells, or the destination keeps
//  data from two steps ago. So mass is conserved and the result is
//  deterministic -- it is simply the state you started with.
//

#include "GranularCommon.h"

kernel void margolus_step(device const uchar4        *src     [[buffer(0)]],
                          device uchar4              *dst     [[buffer(1)]],
                          device uchar               *intent  [[buffer(2)]],
                          constant GRUniforms        &u       [[buffer(3)]],
                          device atomic_uint         *dbg     [[buffer(4)]],
                          uint2 gid [[thread_position_in_grid]])
{
    (void)intent;
    (void)dbg;

    // In-place: src and dst alias, so the identity permutation is genuinely
    // nothing. Skip the traffic entirely.
    if ((u.flags & (uint)GR_FLAG_DOUBLE_BUFFER) == 0u) return;

    const uint ox = gr_phase_ox(u);
    const uint oy = gr_phase_oy(u);
    const uint2 o = gr_block_origin(u, gid, ox, oy);

    const uint i00 = gr_index(u, o);
    const uint i10 = i00 + 1u;
    const uint i01 = i00 + u.stride;
    const uint i11 = i01 + 1u;

    dst[i00] = src[i00];
    dst[i10] = src[i10];
    dst[i01] = src[i01];
    dst[i11] = src[i11];
}
