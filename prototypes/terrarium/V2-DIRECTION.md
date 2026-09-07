# V2 proposal: a cabinet of living matter

Status: discussion draft, not an implemented renderer or an approved simulation rewrite.

## Intent

V1 established the right display concept. Its procedural illustrations did not establish the material aesthetic.
V2 keeps the collector's cabinet and replaces the illustrations with tangible specimens.
The target is a macro view of matter inside glass, not a photograph or a miniature landscape behind glass.

The owner welcomes art direction that motivates a new renderer and, where necessary, explicit simulation improvements.
Authentic Powder Toy-style behavior is a strong preference, not a demand to preserve every limitation of the current engine.

## Preserve the successful form

- Rounded 4:3 chambers with thick glass shoulders.
- A curved, staggered arrangement with narrow gaps and cropped neighboring chambers.
- Deep background, strong edge highlights, restrained color dispersion, and responsive pointer tilt.
- One substantial material sample per display chamber.

The supplied reference defines the form. V1 is the comparison baseline, not a set of untouchable optical constants.
The material must meet the vessel at its edges and floor. Another rectangular illustration inside the glass does not meet this intent.

## Material direction

| Specimen | Visible target | Avoid |
| --- | --- | --- |
| Sand | Irregular mineral grains, warm raking light, small contact shadows, occasional bright facets, and a readable settled slope. | A beige shape with screen-space speckles or a continuous feed from nowhere. |
| Water | A continuous transparent volume, depth-dependent absorption, a clear interface, reflected light, and a visible back surface through the liquid. | Opaque blue paint, decorative circles, or waves unrelated to the state. |
| Lava | A dense molten body, restrained orange-red emission, bright exposed detail, and light on the surrounding glass. | Uniform neon orange, white clipping, or generic bloom as the only detail. |
| Stone | Dense mineral relief, varied roughness, and stable fracture detail. | Outlined cartoon polygons or compulsory motion. |
| Plant | A dense branching sample with fine structure and transmitted light at thin edges. | Floating leaf icons or an unrelated miniature garden. |
| Smoke and steam | Light scattered and attenuated through an occupancy-derived volume, with different optical density for each material. | Independent animated clouds that ignore cell transport. |

A coherent studio light setup connects the specimens: a broad key light, a narrower edge light, and dark areas that retain depth.
Not every material is shiny. Rough sand, clear water, dark oil, and emissive lava need different light responses.

## The shallow-chamber approach

The first renderer uses the real 2D simulation as the material source.
An authored shallow depth makes that cross-section read as a physical chamber.
This is a 2.5D rendering model, not a claim that the engine simulates three-dimensional grains.

```text
material cells and transported variation
    -> material coverage, surface normals, and authored optical depth
    -> material shading, light attenuation, and HDR emission
    -> chamber glass
    -> exposure and tone mapping
```

A high-resolution renderer can show fine detail without increasing the simulation resolution.
Liquid reconstruction must preserve small holes, separated regions, and material boundaries.
A smoothed surface must not visually join water across a wall or turn sparse droplets into a solid sheet.

The first lighting pass needs HDR targets, controlled exposure, and actual material responses.
Radiance cascades remain a candidate for later light transport, not a prerequisite for an attractive sand specimen.

## Keep behavior honest

Existing source supports material coverage, transported appearance variation, age-based transitions, and emitter classification.
The current medium is not a general particle-velocity field. The current age channel is not temperature.

| Desired effect | Renderer work | Additional simulation work |
| --- | --- | --- |
| Mineral relief and grain highlights | Material coverage and stable variation drive authored microgeometry. | None for the static proof. Exact motion interpolation needs accepted transport correspondence. |
| Transparent liquid and interface highlights | Reconstruct the occupied boundary and trace light through an authored shallow depth. | None for a stationary or levelling specimen. |
| Impact waves, sloshing, and surface tension | Show the evolving surface. | Add coupled surface dynamics or a suitable liquid model. A sine wave is not a replacement. |
| Fire and lava light | HDR emission and material-dependent attenuation. | Thermal evolution is separate. Emission alone does not establish temperature. |
| Cooling crust and heat-dependent phase changes | Map thermal state to appearance. | Add thermal state and its evolution. Do not reinterpret age as temperature. |
| Coherent smoke vortices | Show transported gas structure with volume shading. | Couple gas transport to the flow field. Independent swirling noise is not sufficient. |

These are proposed improvements, not existing capabilities or measured performance claims.
The reference glass also exaggerates optics deliberately. Art-directed optics are compatible with honest material behavior.

## First proof, before another full gallery

Build separate sand and water specimens in the approved chamber shape.
Use actual cell states from the engine, not the V1 Canvas drawings.
A recorded engine sequence is acceptable for a rendering experiment only with an explicit playback label.
A live-simulation claim requires the renderer to consume actual ongoing simulation output.

Judge the sand under ordinary light before adding an emissive sample.
Then add a separate lava specimen to establish the HDR and glass-light relationship.
A sand-through-water scene can serve as an integration test, not as the default specimen display.

A stable specimen is allowed to become still.
Short-lived materials need an explicit reset or display-time policy, not hidden machines that continually recreate them.

### Required checks

1. Preserve the seeded state and recorded inputs for comparisons.
2. Keep simulation hashes identical with the material renderer enabled or disabled.
3. Compare the material-coverage pass with source cells before refraction.
4. Assert individual material counts in scenes without reactions, not only their sum.
5. Freeze state, camera, and lighting together. The specimen must stop changing.
6. Measure simulation and rendering costs separately. Do not reuse the old throughput claims.

## A distinctive interaction

A microscope control reveals the actual cell grid beneath the material rendering at the same location and step.
The polished specimen and the exposed grid show the same event, not two separate demonstrations.
The user can inspect an avalanche as both individual cells and shaded grains.
This makes the rendering an explanation of the simulation rather than a cover for it.

A later physical tilt gesture can disturb a specimen only after a real gravity or force input reaches the simulation.
The current pointer tilt moves the display, not the material's gravity.

## Source evidence

- `Sources/granular/Grid.swift:180–185`: live four-byte grid texture views.
- `Sources/granular/Kernels/GranularCommon.h:241–299`: material, variation, age, and discrete motion flags.
- `Sources/granular/Kernels/ProposeCommit.metal:801–879`: quantized lateral movement.
- `Sources/granular/Kernels/ProposeCommit.metal:1786–1936`: accepted movement and reverse swap transport.
- `Sources/granular/Kernels/Field.metal:535–640`: coarse field evolution and quantized pressure-gradient bias.
- `Sources/granular/Kernels/Materials.h:1672–1733`: timed material transitions, not thermal evolution.
- `Sources/granular/Kernels/Render.metal`: current cell color, age fade, and clamped neighborhood halo.
- `v1-directional/source/src/media.js`: the procedural illustrations that V2 replaces.
- `v1-directional/source/src/glass.js`: the reference silhouette, shoulder, refraction, and reflection treatment.
