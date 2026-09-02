//
//  GranularCommon.h  -- Metal-side kernel contract.
//
//  #include this at the top of every kernel file. It pulls in the shared
//  CPU/GPU header and adds addressing helpers. Everything here is inline and
//  free; none of it constrains your algorithm.
//
//  ==========================================================================
//  BINDING CONTRACT -- IDENTICAL FOR EVERY COMPUTE KERNEL IN THIS PROJECT.
//  The host binds ALL of these on EVERY dispatch, for every scheme, whether or
//  not your kernel uses them. Never renumber. Never add a binding.
//  ==========================================================================
//
//    buffer(0)   device uchar*         src      grid to READ this pass
//    buffer(1)   device uchar*         dst      grid to WRITE this pass
//    buffer(2)   device uchar*         intent   scratch, one byte per cell
//    buffer(3)   constant GRUniforms&  u
//    buffer(4)   device atomic_uint*   dbg      16 counters, zeroed each step
//
//    texture(0)  texture2d<uint, access::read_write>   srcTex
//    texture(1)  texture2d<uint, access::read_write>   dstTex
//    texture(2)  texture2d<uint, access::read_write>   intentTex
//
//  srcTex/dstTex/intentTex are r8Uint LINEAR TEXTURE VIEWS OVER THE EXACT SAME
//  BYTES as buffer(0)/(1)/(2). Zero copy, same physical pages, unified memory.
//  Use whichever view suits you; do not mix views of the same grid inside one
//  dispatch. Texture width is `u.width` (padded), NOT `u.stride`.
//  r8Uint is an integer format: use tex.read(uint2(x,y)).r -- sample() is
//  not available and will not compile.
//
//  IN-PLACE VS PING-PONG. If GR_FLAG_DOUBLE_BUFFER is clear in u.flags then
//  buffer(0) and buffer(1) ALIAS THE SAME ALLOCATION and you are updating in
//  place -- legal only if each cell is read and written by exactly one thread
//  (Margolus). If the flag is set they are distinct and you MUST write every
//  cell you are responsible for, or matter silently vanishes.
//
//  ==========================================================================
//  DISPATCH CONTRACT
//  ==========================================================================
//
//  The host uses dispatchThreads (non-uniform threadgroups), so there is no
//  padding and no need to bounds-check against a rounded-up grid.
//
//    per-cell kernels (passthrough, propose, commit)
//        threadsPerGrid = (size, size, 1)
//        gid is an INTERIOR coordinate. Absolute cell = gid + halo.
//        Use gr_cell(u, gid).
//
//    Margolus
//        threadsPerGrid = (size/2 + 1, size/2 + 1, 1)
//        gid indexes a 2x2 BLOCK. Use gr_block_origin(u, gid).
//        The +1 and the halo together guarantee the phase-shifted block grid
//        still covers every interior cell and never leaves the allocation.
//
//  threadsPerThreadgroup comes from --tg (default 32x8, Margolus 32x2).
//  Sweep it with --sweep-tg; you do not need to touch Swift to retune it.
//
//  ==========================================================================
//  THE BORDER
//  ==========================================================================
//  A ring of `halo` cells (default 16, always even, always >= chainDepth) on
//  all four sides is GR_WALL and is never dispatched over. So:
//    * every radius-<=halo read from an interior cell is in bounds
//    * "out of bounds reads as 0 == EMPTY" mass-sink bugs are structurally
//      impossible
//    * you need zero bounds branches in the hot path
//  Do not write into the halo. Nothing checks, but a checksum will drift.
//
//  Y GROWS DOWNWARD. Gravity is +y. Row 0 is the top of the world.
//

#ifndef GRANULAR_COMMON_H
#define GRANULAR_COMMON_H

#include <metal_stdlib>
#include "GranularShaderTypes.h"

using namespace metal;

// --- addressing -----------------------------------------------------------

/// Byte offset of an ABSOLUTE (padded-grid) cell coordinate.
/// Uses stride, not width. Always use this.
inline uint gr_index(constant GRUniforms &u, uint x, uint y) {
    return y * u.stride + x;
}

inline uint gr_index(constant GRUniforms &u, uint2 p) {
    return p.y * u.stride + p.x;
}

/// Interior thread id -> absolute cell coordinate.
inline uint2 gr_cell(constant GRUniforms &u, uint2 gid) {
    return gid + uint2(u.halo, u.halo);
}

/// Margolus block id -> absolute coordinate of the block's top-left cell.
///
/// ox/oy are the phase offsets. Subtracting them (rather than adding) keeps the
/// block lattice inside the allocation for every phase, because halo >= 1.
/// Cell layout within the block:
///     (ox0,oy0)=top-left  (ox0+1,oy0)=top-right
///     (ox0,oy0+1)=bot-left (ox0+1,oy0+1)=bot-right
inline uint2 gr_block_origin(constant GRUniforms &u, uint2 gid, uint ox, uint oy) {
    return uint2(u.halo - ox + 2u * gid.x,
                 u.halo - oy + 2u * gid.y);
}

/// Convenience phase decode: (0,0) (1,0) (0,1) (1,1) cycling with the step.
/// You are NOT obliged to use this -- Margolus owns its own phase policy and
/// may derive whatever it wants from u.stepLo.
inline uint gr_phase_ox(constant GRUniforms &u) { return u.phase & 1u; }
inline uint gr_phase_oy(constant GRUniforms &u) { return (u.phase >> 1) & 1u; }

// --- cell field accessors -------------------------------------------------

inline uint  gr_mat(uchar c)   { return (uint)c & (uint)GR_MAT_MASK; }
inline bool  gr_flow(uchar c)  { return (c & (uchar)GR_FLOW_BIT) != 0; }
inline uint  gr_tint(uchar c)  { return ((uint)c >> GR_TINT_SHIFT) & (uint)GR_TINT_MASK; }

/// Replace the material of a cell, preserving FLOW and TINT.
inline uchar gr_with_mat(uchar c, uint m) {
    return (uchar)((c & (uchar)~GR_MAT_MASK) | (uchar)(m & (uint)GR_MAT_MASK));
}

inline uchar gr_with_flow(uchar c, bool right) {
    return right ? (uchar)(c | (uchar)GR_FLOW_BIT)
                 : (uchar)(c & (uchar)~GR_FLOW_BIT);
}

/// A fully-empty cell: material EMPTY, no flow, no tint. Use this when you must
/// manufacture an empty cell rather than move an existing one, so that the
/// byte-level checksum stays meaningful.
inline uchar gr_empty_cell() { return (uchar)GR_EMPTY; }

// --- misc -----------------------------------------------------------------

/// Deterministic 32-bit hash. Same mixing function the CPU scene generator
/// uses, so GPU-side and CPU-side jitter agree if you ever need them to.
inline uint gr_hash3(uint x, uint y, uint s) {
    uint h = x * 0x9E3779B9u ^ y * 0x85EBCA6Bu ^ s * 0xC2B2AE35u;
    h ^= h >> 16; h *= 0x7FEB352Du;
    h ^= h >> 15; h *= 0x846CA68Bu;
    h ^= h >> 16;
    return h;
}

/// Debug counter slots in buffer(4). 16 uints, zeroed by the host every step.
/// Bump them with atomic_fetch_add_explicit(&dbg[slot], 1, memory_order_relaxed).
/// --bench --dbg prints them. Purely for your own instrumentation; nothing in
/// the scaffold interprets them.
#define GR_DBG_SLOTS 16

#endif // GRANULAR_COMMON_H
