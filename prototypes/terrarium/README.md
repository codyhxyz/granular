# Terrarium prototypes

## V1: directionally correct — preserve this version

Owner feedback:

> "i REALLY like where the terrarium is going, directionally. the graphics are awful. but SAVE THIS VERSION. make sure we never lose it."

We keep V1 because it establishes the right concept, not because its material graphics are finished.
Each rounded glass chamber contains a substantial sample of one substance, like a collector's display.
It is not a miniature machine, a fountain, a reaction demo, or a landscape behind glass.

### What V1 gets right

- The rounded 4:3 chamber shape and thick glass shoulder from Infinite Liquid Glass.
- The curved, staggered cabinet layout, narrow gaps, and partially visible neighboring chambers.
- The refraction, colored edge dispersion, highlights, and pointer tilt.
- Large, recognizable samples of individual substances inside the chambers.

The owner approved the direction, not every detail or parameter.
The labels, material graphics, and later simulation behavior remain open to revision.

### What V1 does not prove

The contents are procedural Canvas illustrations, not output from the Granular simulation.
The waves, flame paths, bubbles, drifting particles, and plant motion do not establish simulation behavior.
The placeholder graphics need replacement. Extra blur or bloom alone will not supply material depth.

## Frozen snapshot

`v1-directional/` is the baseline. Do not edit its files for V2.
Create a separate version directory for the next experiment.

| Path | Contents |
| --- | --- |
| `v1-directional/source/` | Exact tracked source from prototype commit `52a422dc96fa2c4e58c01862873432511fe18c8d`, plus its local HDR environment. |
| `v1-directional/preview/` | The existing compiled build and its required local assets. No package installation is necessary to view it. |
| `v1-directional/cabinet-shot.png` | The saved V1 screenshot, not a new rendering. |
| `v1-directional/SHA256SUMS` | File checksums for the snapshot. |

The source includes its original README and scripts for historical accuracy.
Their portfolio instructions do not describe the specimen prototype. Use the commands here instead.
Unused portfolio videos and photos are not required by V1 and are absent from the preview.
No `node_modules` symlink is necessary to view the preview.

The original sibling project remains intact as an additional local copy:
`/Users/codyhergenroeder/code/claude/granular-terrarium-prototype`.

### Open V1

From this directory, run:

```sh
python3 -m http.server 4175 --bind 127.0.0.1 --directory v1-directional/preview
```

In a second terminal, run:

```sh
open http://127.0.0.1:4175/
```

The preview uses root-relative asset URLs. Serve the preview directory as the web root.
Double-clicking its HTML file is not sufficient. A WebGPU- or WebGL2-capable browser is required.

### Verify or rebuild

Verify the saved files:

```sh
(cd v1-directional && shasum -a 256 -c SHA256SUMS)
```

The frozen build is authoritative for V1. To rebuild, copy `source/` into a separate working directory first.
From that working directory, run:

```sh
npm ci
npm run build
```

The source requires Node 22 or later. The lockfile preserves the original package versions.
The Git tag `terrarium-v1-directional` in the Granular repository identifies this preservation snapshot.
A local Git commit is not an off-machine backup. This save does not publish or push the prototype.

## Asset provenance

The copied application source retains its MIT license in `source/LICENSE`.
The reflection environment is Poly Haven's CC0 `studio_small_03_1k.hdr`.
Its download URL is recorded in `source/scripts/fetch-media.mjs`:
<https://dl.polyhaven.org/file/ph-assets/HDRIs/hdr/1k/studio_small_03_1k.hdr>.

## V2 direction

The owner wants beautiful specimen chambers and welcomes a new shader aesthetic, not merely a more polished V1 illustration.
Authentic Powder Toy-style simulation is a strong preference. Art direction can also motivate explicit, separately verified simulation improvements.
The approved chamber concept remains the reference. V2 must not overwrite V1 or inherit the rejected miniature-machine interpretation.
