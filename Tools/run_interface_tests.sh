#!/bin/bash
#
# Self-tests for the INTERFACE piece (camera, brush, render/HUD path).
#
# WHY THIS EXISTS. The instruction for this piece was "reason carefully about
# the input math rather than testing by eye" -- the window must not be opened by
# an agent. So the two things a human would normally check by looking (does the
# brush paint the cell under the cursor, does the zoom stay anchored) are
# checked by arithmetic and by rendered pixels instead. Neither test opens a
# window; the render test draws into an offscreen texture and reads it back.
#
#   ./Tools/run_interface_tests.sh [scratch-path]
#
# Default scratch path is .build-interface. Pass your own if you are running
# concurrently with someone else's build.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="${1:-$ROOT/.build-interface}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

LIB="$SCRATCH/arm64-apple-macosx/release/granular_granular.bundle/granular.metallib"
if [ ! -f "$LIB" ]; then
    echo "no metallib at $LIB -- run: swift build -c release --scratch-path $SCRATCH" >&2
    exit 1
fi

# swiftc wants top-level code in a file called main.swift.
echo "== camera + brush (pure arithmetic) =="
cp "$ROOT/Tools/camera_selftest.swift" "$TMP/main.swift"
swiftc -O -o "$TMP/camera_selftest" \
    "$ROOT/Sources/granular/Camera.swift" \
    "$ROOT/Sources/granular/Brush.swift" \
    "$TMP/main.swift"
"$TMP/camera_selftest"

echo "== render pipeline (offscreen, no window) =="
cp "$ROOT/Tools/render_selftest.swift" "$TMP/main.swift"
swiftc -O -o "$TMP/render_selftest" \
    "$ROOT/Sources/granular/Camera.swift" \
    "$TMP/main.swift"
"$TMP/render_selftest" "$LIB"
