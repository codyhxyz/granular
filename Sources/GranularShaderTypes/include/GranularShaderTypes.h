//
//  GranularShaderTypes.h
//
//  THE authoritative definition of everything shared between CPU (Swift) and
//  GPU (Metal). Included by every .metal file and imported by the Swift target.
//  If you change anything here, both sides change together by construction.
//
//  Clean-room: derived from first principles for this project. No code, tables,
//  or constants copied from any GPL falling-sand implementation.
//

#ifndef GRANULAR_SHADER_TYPES_H
#define GRANULAR_SHADER_TYPES_H

#ifdef __METAL_VERSION__
    #define GR_UINT uint
#else
    #include <stdint.h>
    #define GR_UINT uint32_t
#endif

// ---------------------------------------------------------------------------
// CELL BYTE LAYOUT  (one byte per cell -- deliberately NOT packed further)
// ---------------------------------------------------------------------------
//
//   bits [1:0]  material, ORDERED BY DENSITY
//   bit  [2]    FLOW    -- water lateral preference. 0 = left, 1 = right.
//                          Meaningless for other materials; carried unchanged.
//   bits [7:3]  TINT    -- 5-bit static per-grain colour jitter, assigned once
//                          at spawn from hash(x, y, seed) and then carried by
//                          whatever moves the cell. Free (rides in the same
//                          byte), makes motion legible in window mode, and acts
//                          as a conservation tracer: the multiset of full bytes
//                          is invariant except for FLOW flips.
//
// THE DENSITY ORDERING IS LOAD-BEARING. `mat(a) > mat(b)` directly means
// "a sinks through b" for every mobile pair, and WALL being the maximum means
// nothing displaces it even before an explicit wall guard.
//
// NOTE FOR THE PROPOSE/COMMIT AGENT: the design sketch proposed a 4-bit
// material field with SAND=1, WATER=2. This scaffold uses the 2-bit
// density-ordered field below instead, because scene generation, the CPU
// verifier, and the renderer are shared across both schemes and can only have
// one encoding. Three materials fit in 2 bits with room for the FLOW bit at
// bit 2, which is exactly what your design needs. The intent buffer is
// separate and entirely yours -- encode it however you like.

#define GR_EMPTY 0
#define GR_WATER 1
#define GR_SAND  2
#define GR_WALL  3

#define GR_MAT_COUNT  4
#define GR_MAT_MASK   3     // cell & GR_MAT_MASK          -> material
#define GR_FLOW_BIT   4     // cell & GR_FLOW_BIT          -> water direction
#define GR_TINT_SHIFT 3     // (cell >> GR_TINT_SHIFT) & GR_TINT_MASK -> tint
#define GR_TINT_MASK  31

// ---------------------------------------------------------------------------
// INTENT BYTE LAYOUT  (propose/commit scheme only; ignored by the others)
// ---------------------------------------------------------------------------
//
// Free and swap variants MUST stay distinct codes. Chain-through legality is
// the exact test `intent[down] == GR_I_D`; if a swap-down shared the code
// GR_I_D, a cell whose vacating is conditional would be read as an
// unconditional vacate and mass would be destroyed.

#define GR_I_NONE 0
#define GR_I_D    1     // ( 0, +1) free
#define GR_I_DL   2     // (-1, +1) free
#define GR_I_DR   3     // (+1, +1) free
#define GR_I_L    4     // (-1,  0) free
#define GR_I_R    5     // (+1,  0) free
#define GR_I_D_S  6     // ( 0, +1) swap
#define GR_I_DL_S 7     // (-1, +1) swap
#define GR_I_DR_S 8     // (+1, +1) swap

// ---------------------------------------------------------------------------
// UNIFORMS  -- bound at BUFFER INDEX 3 on every compute kernel, via setBytes.
// ---------------------------------------------------------------------------
//
// All fields are 32-bit unsigned, so the struct is 48 bytes with identical
// layout on both sides and no padding ambiguity.

typedef struct {
    // --- geometry ---------------------------------------------------------
    GR_UINT width;      // PADDED grid width  in cells (= size + 2*halo)
    GR_UINT height;     // PADDED grid height in cells (= size + 2*halo)
    GR_UINT stride;     // BYTES PER ROW. >= width, rounded up for texture
                        // alignment. ALWAYS index with y*stride + x, NEVER
                        // y*width + x. This is the #1 way to corrupt the grid.
    GR_UINT halo;       // WALL ring thickness. Interior (simulated) cells are
                        // x,y in [halo, halo+size). Always >= 1 and EVEN.
    GR_UINT size;       // interior edge length -- the number the bench reports

    // --- time -------------------------------------------------------------
    GR_UINT stepLo;     // low 32 bits of the monotonic sub-step counter
    GR_UINT stepHi;     // high 32 bits
    GR_UINT phase;      // stepLo & 3, precomputed for Margolus convenience
    GR_UINT pass;       // 0-based pass index within this step
                        //   propose/commit: 0 = propose, 1 = commit

    // --- world ------------------------------------------------------------
    GR_UINT seed;       // world seed, for any hash the kernel wants
    GR_UINT chainDepth; // propose/commit CHAIN_DEPTH (default 16). The halo is
                        // guaranteed >= chainDepth, so a K-deep downward scan
                        // from any interior cell stays in bounds.
    GR_UINT flags;      // see GR_FLAG_* below
} GRUniforms;

#define GR_FLAG_DOUBLE_BUFFER 1   // set when src and dst are DIFFERENT buffers

#endif // GRANULAR_SHADER_TYPES_H
