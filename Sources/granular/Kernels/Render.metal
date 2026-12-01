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
    /// VIEW MODE. 0 = material, 1 = the medium's PRESSURE, 2 = the medium's
    /// VELOCITY (see gr_pressure_colour and gr_velocity_colour below).
    /// A float because the block is eight consecutive Float32s and staying
    /// homogeneous is the whole reason the two sides cannot disagree about
    /// alignment; it is compared, never arithmetic.
    float view;
};

/// WHICH VIEW MODES EXIST. Mirrored by `ViewMode` in Measure.swift, which has
/// to draw the same picture for GR_PNG= or the documented pre-flight check on
/// the render path reports a false alarm against a correct renderer.
#define GR_VIEW_MATERIAL 0
#define GR_VIEW_PRESSURE 1
#define GR_VIEW_VELOCITY 2
#define GR_VIEW_COUNT    3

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

// ---------------------------------------------------------------------------
//  EMISSIVE HALO -- PRD_PARITY item 4, the render-only half.
// ---------------------------------------------------------------------------
//
//  gr_cell_colour() above answers "what colour is this cell". It cannot answer
//  "what light falls ON this cell", because that is a question about the
//  NEIGHBOURHOOD, and a fire pixel that is lit exactly like a sand pixel is the
//  defect: a flame reads as a yellow dot rather than as a source.
//
//  ADDITIVE, AND THE LIGHT IS THE EMITTER'S OWN ROW. Every cell within two
//  cells that sets `emissive` adds its base rgb, attenuated by 1/d^2, and the
//  sum is added to whatever gr_cell_colour() returned. Nothing here branches on
//  a material id (PRINCIPLES 2): the bit and the colour are both table reads,
//  and a world with no emitters costs one `if` per neighbour and adds nothing.
//
//  IT LIGHTS MATTER TOO, AND THAT IS A MEASURED CORRECTION TO THE PRD.
//  PRD_PARITY item 4 says "tint its VOID neighbours". Measured on this tree,
//  on the scene the item names, that would have been INVISIBLE: at
//  `--scene oilfire --size 256 --steps 220`, of the 1167 fire cells, the number
//  with any EMPTY cell within two cells of them is ZERO -- a burning oil pool
//  is fire in a field of its own smoke and its own unburnt fuel, and the only
//  void in the scene is outside the box. Void-only glow is a halo nobody can
//  see. So matter is lit as well, at a lower gain: the void has no albedo of
//  its own and takes the light straight, while smoke and oil already carry
//  their own colour and only need to be tinted by the fire beside them.
//
//  TWO PRESENTATION CONSTANTS, and they sit beside the two that gr_cell_colour
//  already owns (the +/-12% regA jitter and the 0.7 decay-fade cap). They are
//  gains from "is an emitter" to pixels, which is the one dimensional number
//  this feature needs; the per-material half of it is deliberately not a
//  number at all -- see `emissive` in GranularShaderTypes.h.
#define GR_GLOW_VOID   0.38f   // gain into a cell with no albedo of its own
#define GR_GLOW_MATTER 0.16f   // gain into a cell that already has a colour

/// Light falling on interior cell `p` from emitters within a 2-cell radius.
/// `p` is an INTERIOR coordinate; the halo is added at the texture read, the
/// same way the box filter above does it. Out-of-world neighbours contribute
/// nothing, so the halo does not leak across the world boundary.
static inline float3 gr_glow_at(texture2d<uint, access::read> grid,
                                constant GRUniforms &u, int2 p)
{
    float3 g = float3(0.0);
    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            if (dx == 0 && dy == 0) continue;
            const int2 q = p + int2(dx, dy);
            if (q.x < 0 || q.y < 0 || q.x >= (int)u.size || q.y >= (int)u.size) continue;
            const uint4 raw = grid.read(uint2(q) + uint2(u.halo, u.halo));
            const uint  m   = gr_mat(uchar4((uchar)raw.x, (uchar)raw.y,
                                            (uchar)raw.z, (uchar)raw.w));
            if (gMaterials[m].emissive == 0) continue;
            // 1/d^2 falloff: 1.0 orthogonal, 0.5 diagonal, 0.25 two cells out
            // along an axis, 0.125 at the corner of the 5x5. That is what makes
            // the bleed one to two cells rather than a hard one-cell ring.
            const float w = 1.0 / float(dx * dx + dy * dy);
            g += float3(float(gMaterials[m].r),
                        float(gMaterials[m].g),
                        float(gMaterials[m].b)) * (w * (1.0 / 255.0));
        }
    }
    return g;
}

// ---------------------------------------------------------------------------
//  THE PRESSURE VIEW MODE -- PRINCIPLES 1, paid in the same commit.
// ---------------------------------------------------------------------------
//  1 says a field whose effects are real and whose state is invisible has
//  NEGATIVE value: you cannot tell a driven field from a dead one, you cannot
//  tell a shadow from a gap, and every argument about it becomes an argument
//  about a number in a log line. The medium moves matter; therefore the medium
//  is displayable, in the commit that adds it, or it does not ship.
//
//  DIVERGING RED / BLUE ABOUT ZERO, on a dark ground, with a SQUARE-ROOT ramp.
//  Diverging because the quantity is signed and the sign is the whole physics:
//  red is compression (matter is pushed away), blue is rarefaction (matter is
//  drawn in). Square-root because the thing being looked at is the FALLOFF, and
//  a linear ramp spends almost all of its contrast on the peak and renders the
//  tail -- which is the entire product feature -- as black.
//
//  THE NORMALISER IS 512 (2.0 in Q8), which is a PRESENTATION constant and
//  sits with the other three in this file. It is not the field's range -- the
//  range is +/-GR_F_CLAMP, sixteen times larger -- it is the value at which the
//  ramp saturates, chosen so that the quietest driven scene in the repository
//  (`lavawater`, which peaks in the low hundreds) is legible rather than black.
//  The loudest (`oilfire`, which reaches the clamp) therefore saturates over its
//  core, and that is the right trade: a burning chamber IS uniformly pressurised
//  and the interesting edge is its boundary.
//
//  STATIC MATTER IS DRAWN AS ITSELF, dimmed. Without it the obstruction
//  shadows have nothing to be behind: a dark region next to a bright one is not
//  evidence of a wall unless you can see the wall.
static inline float3 gr_pressure_colour(int p, bool solid)
{
    if (solid) return float3(0.30, 0.29, 0.28);
    const float t = clamp(sqrt(abs(float(p)) / 512.0), 0.0, 1.0);
    const float3 ground = float3(0.055, 0.055, 0.075);
    const float3 hot    = float3(1.00, 0.35, 0.12);   // compression
    const float3 cold   = float3(0.22, 0.55, 1.00);   // rarefaction
    return mix(ground, (p >= 0) ? hot : cold, t);
}

// ---------------------------------------------------------------------------
//  THE VELOCITY VIEW MODE -- the other half of the field, and the same debt.
// ---------------------------------------------------------------------------
//  The medium stores THREE numbers per field cell and the pressure view draws
//  ONE. vx and vy were computed, clamped, stored, read back through FieldView
//  and displayed by nothing, which is the same PRINCIPLES 1 debt this file
//  already paid once, at a third the scale -- and it is what an independent
//  verifier of PRD_PARITY item 6 asked for by name.
//
//  DIRECTION IS HUE, SPEED IS BRIGHTNESS, and both come out of ONE blend of
//  four axis colours weighted by the positive parts of the two components. No
//  atan2, no HSV conversion, no branch on a quadrant: the weights are
//  max(+/-v, 0), which is exactly a bilinear read of the colour wheel at the
//  four cardinal points, and a cell moving up-and-right lands between the two
//  colours the way a reader expects.
//
//      right  amber      left   indigo
//      up     mint       down   rose
//
//  The two AXES are far apart in hue and the two ENDS of each axis are
//  complementary, so "which way is the medium blowing" is answerable from the
//  colour alone, and a shear -- amber against indigo across two cells -- is the
//  most visible thing in the picture, which is what a wake and a jet are.
//
//  SAME SQRT RAMP AND SAME 512 NORMALISER AS THE PRESSURE VIEW, for the same
//  reason (the falloff is the subject, and a linear ramp renders the tail
//  black) and so that the two modes can be compared by eye without rescaling.
//  Speed is the L1 norm |vx| + |vy|: it is the cheapest norm that is zero only
//  at rest, and the choice cannot mislead because the hue already carries the
//  direction the magnitude belongs to.
//
//  STATIC MATTER IS DRAWN AS ITSELF, dimmed, exactly as in the pressure view:
//  a still region beside a moving one is not evidence of a wall unless the wall
//  is visible.
static inline float3 gr_velocity_colour(int vx, int vy, bool solid)
{
    if (solid) return float3(0.30, 0.29, 0.28);
    const float3 ground = float3(0.055, 0.055, 0.075);

    const float wr = max(float(vx), 0.0), wl = max(float(-vx), 0.0);
    const float wd = max(float(vy), 0.0), wu = max(float(-vy), 0.0);
    const float sum = wr + wl + wd + wu;
    if (sum <= 0.0) return ground;

    const float3 dir = (wr * float3(1.00, 0.72, 0.20)     // right: amber
                      + wl * float3(0.42, 0.36, 1.00)     // left:  indigo
                      + wu * float3(0.20, 0.95, 0.62)     // up:    mint
                      + wd * float3(1.00, 0.28, 0.48))    // down:  rose
                     / sum;
    const float t = clamp(sqrt(sum / 512.0), 0.0, 1.0);
    return mix(ground, dir, t);
}

// ---------------------------------------------------------------------------
//  THE HEAT VIEW MODE (docs/HEAT.md). Reads the temperature plane directly.
//
//  Above ambient the ramp is a BLACKBODY ORDER -- dark, red, orange, yellow,
//  white -- on a LOG scale from ambient to 2000 K, because the interesting
//  structure is a ratio: a 400 K bar tip boiling water and a 1450 K lava pool
//  have to be distinguishable on the same screen, and on a linear ramp the
//  first is indistinguishable from the room. Below ambient it is a cold blue,
//  linear over 60 K, so an ice front and the chilled water beside it read.
//  The void is drawn as void: it holds no heat (pc_emit pins it to ambient),
//  and painting it the ambient colour would hide every surface.
// ---------------------------------------------------------------------------
static inline float3 gr_heat_colour(uint t8, bool isVoid)
{
    if (isVoid) return float3(0.025, 0.025, 0.035);
    const float k   = float(t8) / float(GR_T_ONE);
    const float amb = float(GR_T_AMBIENT_K);
    const float3 room = float3(0.16, 0.16, 0.18);
    if (k <= amb) {
        return mix(room, float3(0.30, 0.70, 1.00), saturate((amb - k) / 60.0));
    }
    const float h = saturate(log2(k / amb) / log2(2000.0 / amb));
    if (h < 0.25) return mix(room,                   float3(0.55, 0.05, 0.03), h / 0.25);
    if (h < 0.50) return mix(float3(0.55, 0.05, 0.03), float3(0.95, 0.35, 0.05), (h - 0.25) / 0.25);
    if (h < 0.75) return mix(float3(0.95, 0.35, 0.05), float3(1.00, 0.85, 0.25), (h - 0.50) / 0.25);
    return               mix(float3(1.00, 0.85, 0.25), float3(1.00, 1.00, 0.95), (h - 0.75) / 0.25);
}

fragment float4 render_fragment(GRVaryings in [[stage_in]],
                                texture2d<uint, access::read> grid [[texture(0)]],
                                constant GRUniforms &u [[buffer(3)]],
                                constant GRCameraBlock &cam [[buffer(4)]],
                                device const GRField *field [[buffer(5)]],
                                device const ushort *temp [[buffer(6)]])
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
            const uint2 ip = uint2(uint(p.x), uint(p.y));
            const uint2 c  = ip + uint2(u.halo, u.halo);
            const uint4 raw = grid.read(c);
            const uchar4 b  = uchar4((uchar)raw.x, (uchar)raw.y,
                                     (uchar)raw.z, (uchar)raw.w);
            if (cam.view > 2.5) {
                acc += gr_heat_colour((uint)temp[gr_index(u, c)], gr_is_void(gr_mat(b)));
                continue;
            }
            if (cam.view > 0.5) {
                const uint fi = gr_field_of_cell(u, ip);
                const uint mm = gr_mat(b);
                const bool rock = !gr_is_void(mm) && gr_ladder(mm) == 0u;
                acc += (cam.view > 1.5)
                     ? gr_velocity_colour((int)field[fi].vx,
                                          (int)field[fi].vy, rock)
                     : gr_pressure_colour((int)field[fi].p, rock);
                continue;
            }
            float3 cc = gr_cell_colour(b);
            // THE HALO IS COMPUTED ONLY AT 1:1. It is a one-to-two-CELL effect,
            // so at any zoom where a pixel covers more than one cell it is
            // below the resolution of the screen -- and skipping it there is
            // also what keeps a 24-neighbour gather off the zoomed-out box
            // filter, where it would be multiplied by up to 16 taps.
            //
            // AN EMITTER IS NOT LIT BY OTHER EMITTERS. Measured, not assumed:
            // an interior cell of a lava blob has up to 24 emissive neighbours,
            // whose weights sum to 9.1, so at the matter gain it saturated to
            // white and the blob lost BOTH its own colour and the regA grain
            // that PRINCIPLES 1 spent a channel on. A body of lava is supposed
            // to read as a glowing rim around its own material, not as a white
            // hole. The emitter's own row already IS its light.
            const uint mb = gr_mat(b);
            if (n == 1 && gMaterials[mb].emissive == 0) {
                const float3 g = gr_glow_at(grid, u, int2(int(ip.x), int(ip.y)));
                cc = saturate(cc + g * (gr_is_void(mb) ? GR_GLOW_VOID
                                                       : GR_GLOW_MATTER));
            }
            acc += cc;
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
//  THREE BLOCKS OF GR_MAT_MAX, dispatched as one grid of 3*GR_MAT_MAX threads:
//
//      out[i]               = (r, g, b, density)
//      out[GR_MAT_MAX + i]  = (lifetime, decay product id, emissive,
//                              has-decay-row)
//      out[2*GR_MAT_MAX + i] = (init temperature lo byte, hi byte, 0, 0)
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
//
//  The third component was spare and now carries the `emissive` bit, for the
//  same reason the decay column is here at all: Measure.raster() has to
//  reproduce the halo or `GR_PNG=` reports a false alarm against a correct
//  renderer, and retyping which materials glow on the host is exactly the
//  drift Palette.swift exists to stop.
// ---------------------------------------------------------------------------
kernel void palette_dump(device uchar4 *out [[buffer(0)]],
                         uint i [[thread_position_in_grid]])
{
    if (i < (uint)GR_MAT_MAX) {
        out[i] = uchar4(gMaterials[i].r, gMaterials[i].g, gMaterials[i].b,
                        gMaterials[i].density);
        return;
    }
    if (i >= 2u * (uint)GR_MAT_MAX) {
        // THIRD BLOCK: gThermal.init as (lo, hi, 0, 0). The host authors
        // temperatures (scene generation, the brush) and must not keep a second
        // copy of the column -- same argument as the two blocks above.
        const uint t = i - 2u * (uint)GR_MAT_MAX;
        if (t >= (uint)GR_MAT_MAX) return;
        const uint v = (uint)gThermal[t].init;
        out[i] = uchar4((uchar)(v & 0xFFu), (uchar)(v >> 8), 0, 0);
        return;
    }
    const uint m = i - (uint)GR_MAT_MAX;
    const int  row = gr_decay_find(m);
    out[i] = uchar4((uchar)gr_lifetime(m),
                    (uchar)gr_decay_product(m),
                    gMaterials[m].emissive,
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
