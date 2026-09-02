//
//  Render.metal -- window mode only. Nothing here runs in --bench or --verify.
//
//  Three entry points, all of them presentation:
//
//    render_vertex / render_fragment   the world, through a camera
//    palette_dump                      GR_MAT_MAX rows of (r,g,b,density) so
//                                      the host HUD can read swatch colours
//                                      OUT OF THE PROPERTY TABLE instead of
//                                      keeping a second palette that drifts
//    count_live                        non-void interior cells, for the readout
//
//  Zero copy: the fragment shader reads the rgba8Uint linear texture view over
//  the very buffer the compute kernel just wrote. No blit, no staging texture,
//  no readback. Hazard tracking between the last compute dispatch and this
//  render pass is automatic within one command buffer for tracked resources.
//
//  There is no palette in this file. Colour is a COLUMN of the property table
//  (PRINCIPLES 2), modulated per-cell by regA, which is the whole of what stops
//  the world looking like flat poster paint (PRD, Rendering).
//
//  ==========================================================================
//  THE CAMERA TRANSFORM. Get this wrong and painting feels broken.
//  ==========================================================================
//
//  ONE equation, and the host derives from the identical one (Camera.swift):
//
//      cellF = origin + pixel / zoom          ( == origin + pixel * cellsPerPixel )
//
//  where
//    * `pixel` is a DRAWABLE pixel coordinate, origin top-left, y down. That is
//      exactly what Metal hands the fragment shader in [[position]].xy, whose
//      value at pixel (i,j) is (i+0.5, j+0.5) -- the pixel CENTRE. The host
//      converts a mouse location into the same space, so a click at the centre
//      of pixel (i,j) produces the same cellF this shader computes for it.
//    * `cellF` is an INTERIOR cell coordinate: x,y in [0, u.size). The halo is
//      added only at the point of the texture read. Interior coordinates are
//      also what the propose/commit hash keys on, so the camera never has an
//      opinion about halo thickness.
//
//  This shader deliberately does NOT use `in.uv`; there is no uv. Deriving the
//  cell straight from [[position]] removes the flip and the half-texel question
//  entirely, which is the class of off-by-one that makes a brush miss.
//
//  Fragment buffer indices are a SEPARATE space from the compute binding
//  contract in GranularCommon.h. buffer(3) is GRUniforms there and here, on
//  purpose; buffer(4) is the camera and exists only in this render pass.
//

#include "GranularCommon.h"

// ---------------------------------------------------------------------------
//  Camera block. Mirrored by `Camera.gpuBlock()` in Camera.swift as eight
//  consecutive Float32s -- all scalars, so there is no vector alignment rule
//  for the two sides to disagree about. Keep the two in the same order.
// ---------------------------------------------------------------------------
struct GRCameraBlock {
    float originX;        // interior cell coord at drawable pixel (0,0)
    float originY;
    float cellsPerPixel;  // 1 / zoom
    float cursorX;        // brush centre, interior cell coords
    float cursorY;
    float brushRadius;    // cells
    float cursorValid;    // >0.5 -> draw the brush ring
    float _pad;
};

struct GRVaryings {
    float4 position [[position]];
};

vertex GRVaryings render_vertex(uint vid [[vertex_id]])
{
    // Oversized triangle covering the clip rect. No uv: the fragment shader
    // works from [[position]], which is already in drawable pixels.
    const float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    GRVaryings out;
    out.position = float4(pos[vid], 0.0, 1.0);
    return out;
}

// ---------------------------------------------------------------------------
//  THE BUDGET IS VISIBLE -- PRINCIPLES 1, and the obligation the regB commit
//  incurred and did not pay.
// ---------------------------------------------------------------------------
//  1 says: "every bit of per-cell state must map to something visible, or it
//  does not ship. 'Add a fuel channel' obliges 'show burning cells getting
//  darker' in the same commit." regB shipped as a live 0..255 age that decides
//  three material transitions, and gr_lifetime() was written for this exact
//  call site -- and had ZERO callers. A flame at age 1 and a flame at age 23
//  were the same pixel, so PRD criterion 8 ("fire has a budget and dies out")
//  read on screen as flames blinking off at random, and its only evidence was
//  a count in a log line. That is the failure mode 1 calls NEGATIVE value.
//
//  THE RULE: A CELL FADES TOWARD WHAT IT IS ABOUT TO BECOME. Not a brightness
//  ramp -- the destination colour, read from the decay row's own product:
//
//      FIRE  (255,214, 92) -> SMOKE (168,164,170)   a flame gutters to grey
//      STEAM (206,224,236) -> WATER ( 48,108,208)   a plume condenses to blue
//      SMOKE (168,164,170) -> EMPTY ( 14, 14, 18)   evidence fades out
//
//  So the transition stops being a pop and becomes a thing you watch happen,
//  which is the causal chain 1 is actually about. It is ONE expression with no
//  branch on material id (2): both the lifetime and the product are table
//  reads, and a material with no decay row reads lifetime 0 and is untouched.
//
//  WHY THE RAMP IS SQUARED AND CAPPED AT 0.7. Linear-to-full would make a
//  flame indistinguishable from smoke well before it becomes smoke, which
//  trades one illegibility for another. Squared keeps the first half of the
//  budget clearly the material it still is (at half life it is 17% shifted)
//  and spends the visible change on the end (69% at 5/6 life), which is what
//  "guttering" looks like; the 0.7 cap leaves the actual transition a visible
//  step rather than a dissolve to nothing.

/// The material a decaying cell is HEADED FOR. Table read, no branch on
/// material id. A GR_KEEP row is a pure timer with no product, so it has no
/// destination colour and returns itself -- the caller darkens instead, which
/// keeps the channel visible rather than silently invisible again.
static inline uint gr_decay_product(uint m)
{
    const int r = gr_decay_find(m);
    if (r < 0) return m;
    const uint nm = (uint)gReactions[r].newMover;
    return (nm == (uint)GR_KEEP) ? m : nm;
}

/// Colour of one interior cell: base colour from the property table, modulated
/// by regA, then faded toward its decay product by regB. THE one line that
/// separates a material from poster paint, and the one that makes its budget
/// something you can see.
///
/// MIRRORED ON THE HOST by Measure.raster(). The two must agree or `GR_PNG=`,
/// the documented pre-flight check on the render path, reports a false alarm
/// against a correct renderer -- which has already happened once here (see
/// Palette.swift). The host reads BOTH the colour column and the decay column
/// off the GPU through palette_dump, so there is still exactly one source.
static inline float3 gr_cell_colour(uchar4 b)
{
    const uint m = gr_mat(b);
    float3 c = float3(float(gMaterials[m].r),
                      float(gMaterials[m].g),
                      float(gMaterials[m].b)) * (1.0 / 255.0);
    // regA -> +/-12% brightness. Void stays flat so it reads as void, not noise.
    if (gr_is_void(m)) return c;
    const float jitter = (float(gr_regA(b)) / 255.0 - 0.5) * 0.24;
    c = saturate(c * (1.0 + jitter));

    // regB -> how far through its budget this cell is. 0 for everything without
    // a decay row, which is most of the world, and then this whole block folds
    // away for those materials.
    const uint lt = gr_lifetime(m);
    if (lt != 0u) {
        const float t = saturate(float(gr_regB(b)) / float(lt));
        const uint  p = gr_decay_product(m);
        const float3 dest = (p == m)
            ? c * 0.35                          // pure timer: no product to name
            : float3(float(gMaterials[p].r),
                     float(gMaterials[p].g),
                     float(gMaterials[p].b)) * (1.0 / 255.0);
        c = mix(c, dest, t * t * 0.7);
    }
    return c;
}

fragment float4 render_fragment(GRVaryings in [[stage_in]],
                                texture2d<uint, access::read> grid [[texture(0)]],
                                constant GRUniforms &u [[buffer(3)]],
                                constant GRCameraBlock &cam [[buffer(4)]])
{
    // Anything off the edge of the world. Deliberately darker than EMPTY so the
    // world boundary is legible when zoomed all the way out -- that boundary is
    // how "tens of times larger than the screen" becomes a thing you can see.
    const float3 kOutside = float3(0.012, 0.012, 0.016);

    const float  cpp  = cam.cellsPerPixel;
    const float2 base = float2(cam.originX, cam.originY) + in.position.xy * cpp;
    const float  wsz  = float(u.size);

    // BOX FILTER WHEN A PIXEL COVERS MORE THAN ONE CELL. Zoomed out at 2048 in
    // a 1000px window each pixel is ~2 cells; point sampling there crawls with
    // aliasing and the world reads as noise rather than as material. n*n taps
    // over the pixel footprint, capped at 16, is what makes the zoom-out half of
    // the transition look like the same world as the zoom-in half.
    const int n = clamp(int(ceil(cpp)), 1, 4);
    const float inv = 1.0 / float(n);

    float3 acc = float3(0.0);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            const float2 off = (float2(float(i), float(j)) + 0.5) * inv - 0.5;
            const float2 p   = base + off * cpp;

            if (p.x < 0.0 || p.y < 0.0 || p.x >= wsz || p.y >= wsz) {
                acc += kOutside;
                continue;
            }
            const uint2 c = uint2(uint(p.x), uint(p.y)) + uint2(u.halo, u.halo);
            const uint4 raw = grid.read(c);
            acc += gr_cell_colour(uchar4((uchar)raw.x, (uchar)raw.y,
                                         (uchar)raw.z, (uchar)raw.w));
        }
    }
    float3 col = acc * (inv * inv);

    // Brush ring, drawn in world space but kept a constant ~1.5 drawable pixels
    // wide by scaling the band with cellsPerPixel. This is the only feedback the
    // user has for brush radius, and it is why radius needs no numeric readout
    // to be usable (it has one anyway).
    if (cam.cursorValid > 0.5) {
        const float d    = distance(base, float2(cam.cursorX, cam.cursorY));
        const float edge = abs(d - (cam.brushRadius + 0.5));
        if (edge < 0.75 * cpp) {
            col = mix(col, float3(1.0), 0.55);
        }
    }

    return float4(col, 1.0);
}

// ---------------------------------------------------------------------------
//  palette_dump -- one thread per property-table row.
//
//  The HUD swatches MUST come from gMaterials or they are a second palette that
//  silently drifts the moment the data owner retunes a colour. Materials.h is
//  not visible to Swift (Kernels/ is excluded from the Swift target), so the
//  host asks the GPU for the column instead. Runs exactly once, at startup.
//
//  TWO BLOCKS OF GR_MAT_MAX, dispatched as one grid of 2*GR_MAT_MAX threads:
//
//      out[i]               = (r, g, b, density)
//      out[GR_MAT_MAX + i]  = (lifetime, decay product id, 0, has-decay-row)
//
//  The second block exists for the same reason as the first. gr_cell_colour()
//  now fades a cell toward its decay product, and Measure.raster() has to
//  reproduce that or `GR_PNG=` -- the documented pre-flight check on the render
//  path -- starts reporting a false alarm against a correct renderer. Retyping
//  the three lifetimes on the host is exactly the drift Palette.swift exists to
//  stop, so the decay column comes off the GPU too.
//
//  `lifetime` is 0 for every material without a decay row, so the fourth
//  component is what distinguishes "no row" from "a row with lifetime 0".
// ---------------------------------------------------------------------------
kernel void palette_dump(device uchar4 *out [[buffer(0)]],
                         uint i [[thread_position_in_grid]])
{
    if (i < (uint)GR_MAT_MAX) {
        out[i] = uchar4(gMaterials[i].r, gMaterials[i].g, gMaterials[i].b,
                        gMaterials[i].density);
        return;
    }
    const uint m = i - (uint)GR_MAT_MAX;
    if (m >= (uint)GR_MAT_MAX) return;
    const int  row = gr_decay_find(m);
    out[i] = uchar4((uchar)gr_lifetime(m),
                    (uchar)gr_decay_product(m),
                    0,
                    (uchar)(row < 0 ? 0 : 1));
}

// ---------------------------------------------------------------------------
//  count_live -- non-void interior cells, for the readout line.
//
//  One threadgroup-local counter, one global atomic per threadgroup, so a
//  4.2M-cell world costs ~16k device atomics rather than 4.2M. Dispatched over
//  the interior only (threadsPerGrid = size x size), so the halo is excluded by
//  construction and the number means "matter the user can see and paint into".
//
//  The host runs this a few times a second, NOT every frame: it is a full-grid
//  read pass and the readout does not need 60 Hz. It is never part of a --bench
//  measurement.
// ---------------------------------------------------------------------------
kernel void count_live(texture2d<uint, access::read> grid [[texture(0)]],
                       device atomic_uint *counter [[buffer(1)]],
                       constant GRUniforms &u [[buffer(3)]],
                       uint2 gid [[thread_position_in_grid]],
                       uint  li  [[thread_index_in_threadgroup]])
{
    threadgroup atomic_uint tgCount;
    if (li == 0u) atomic_store_explicit(&tgCount, 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    const uint2 c   = gr_cell(u, gid);
    const uint4 raw = grid.read(c);
    const uint  m   = gr_mat(uchar4((uchar)raw.x, (uchar)raw.y,
                                    (uchar)raw.z, (uchar)raw.w));
    if (!gr_is_void(m)) {
        atomic_fetch_add_explicit(&tgCount, 1u, memory_order_relaxed);
    }

    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (li == 0u) {
        atomic_fetch_add_explicit(counter,
            atomic_load_explicit(&tgCount, memory_order_relaxed),
            memory_order_relaxed);
    }
}
