#!/bin/sh
#
#  first-look.sh -- THE ONE THING IN THIS PROJECT NO AGENT CAN DO.
#
#  docs/BUILD_ORDER.md makes "run the window, have a human watch it" Phase-1
#  item 2, calls it "the single largest unknown in the project", says "nothing
#  downstream is trustworthy without it", and defines done as: A PERSON HAS
#  WATCHED SAND POUR FOR SIXTY SECONDS AND WRITTEN DOWN, IN ORDER, THE THREE
#  THINGS THAT LOOK WORST.
#
#  The project has since executed steps 4 through 8. There is not one recorded
#  human observation in ~2500 lines of kernel and data commentary, and
#  FINDINGS.md's "Nobody has ever looked at this running" has never been struck
#  out. The owner's water bug was eventually found by an ASCII dump four hundred
#  steps in -- which is exactly the class of defect that sixty seconds of
#  watching surfaces immediately.
#
#  This script exists so that the remaining cost of doing it is FIVE MINUTES AND
#  NO DECISIONS. It opens the three scenes the gap list names, in order, at a
#  readable zoom. Watch each one. Close the window to advance.
#
#  WHY IT MATTERS MORE THAN IT SOUNDS. Several open questions are currently
#  ranked by argument rather than by evidence, and one of them is expensive:
#
#    * the transient aeration during a collapse (measured: 21.7% voids inside
#      the tank's body at step 120, 7.4% at step 800, EXACTLY 0% at the fixed
#      point on step 1305). Real water entrains air when it collapses, so this
#      may read as GOOD. No instrument can tell you. An afternoon either way.
#    * the bulk descent rate -- the interior of a body is pressure-locked and
#      only its two skins can move, so a deep wedge comes down over hundreds of
#      steps. Fixing that is a coarse pressure field, i.e. a subsystem.
#    * the chainDepth seam, and corner fraying.
#
#  If the descent rate is the worst thing on screen, the subsystem is worth it.
#  If the aeration is, it is an afternoon. Right now nobody knows which, and
#  that single answer is worth more than any further measurement.
#
#  WRITE THE THREE THINGS DOWN IN FINDINGS.md. Unranked impressions decay; a
#  written ordered list of three is the deliverable.
#
#  usage:  ./first-look.sh [binary] [size]
#
BIN=${1:-./.build-flow/arm64-apple-macosx/release/granular}
SIZE=${2:-512}

if [ ! -x "$BIN" ]; then
    echo "first-look: no binary at $BIN" >&2
    echo "  build with: swift build -c release --scratch-path .build-flow" >&2
    exit 2
fi

# --scale is screen pixels per cell. At 512 a scale of 2 puts the whole world
# on a laptop screen at a size where individual cells are still visible, which
# is the zoom at which surface artifacts are legible. Zoom and pan are live.
SCALE=2

look() {
    echo
    echo "=============================================================="
    echo "  $1"
    echo "--------------------------------------------------------------"
    echo "  $2"
    echo
    echo "  Watch for SIXTY SECONDS. Then close the window to continue."
    echo "=============================================================="
    "$BIN" --scene "$3" --size "$SIZE" --scale "$SCALE" --seed 7
}

look "1 of 3 -- BREAK A WATER COLUMN  (--scene tank)" \
     "All the water starts stacked in the left third and collapses.
  This is the owner's original bug: it used to stand as a vertical wall for
  400+ steps shedding detached droplets. Look at THE MOMENT OF COLLAPSE, not
  the settled pool. Does the bulk come down, or does the surface just drain?
  Does the leading edge read as a front, or as scattered cells? Is the froth
  inside the collapsing body attractive or is it holes?" \
     tank

look "2 of 3 -- POUR SAND  (--scene pile)" \
     "A hopper drains a stream of sand onto a floor far below. This is
  BUILD_ORDER's literal acceptance sentence. The measured repose is 25.9
  degrees at 256 and 28.3 at 512 and the fixed point is exact -- so the
  QUESTION IS NOT THE ANGLE, which is already right. It is whether the stream
  reads as grains, whether the heap avalanches or creeps, and whether the cone
  looks machined." \
     pile

look "3 of 3 -- LIGHT AN OIL POOL  (--scene oilfire)" \
     "A pool of oil in the bottom quarter of a sealed box, lit by 16 cells
  resting on its surface at the far left, with three times the pool's volume
  of headroom above it. Fire peaks at 241 cells half a second in and is out
  at 1.7; smoke peaks at 8065 and clears at 3.6. The front sweeps left to
  right and leaves a diagonal wave of smoke behind it. Flames FADE TOWARD
  SMOKE COLOUR as their budget runs out. Does the budget read as guttering,
  or just as flicker? Does the front read as a front? Does the smoke read as
  smoke, or still as the pool recoloured? (GR_OILFIRE_FULL=1 shows the box
  full to the lid, which is what it used to look like.)" \
     oilfire

echo
echo "=============================================================="
echo "  Now write down, IN ORDER, the three things that looked worst."
echo "  Put them in FINDINGS.md. Three ranked lines beat three pages."
echo "=============================================================="
