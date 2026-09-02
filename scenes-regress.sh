#!/bin/sh
#
#  scenes-regress.sh -- the permanent regression battery over the test scenes.
#
#  FINDINGS recommendation 4: "promote the adversarial scenes to permanent
#  regression scenes -- these are what caught the real bug; they should not live
#  in a scratchpad."  This is that.
#
#  It asserts the four things that must never regress, on EVERY scene:
#
#    conserve      CONSERVATION ok=1  (total delta 0, halo intact, no strays)
#    process       two runs of the same binary agree bit for bit
#    threadgroup   --tg 32x4 agrees with the default shape
#    halo          --halo 32 and --halo 64 agree with --halo 16
#
#  plus the per-scene behavioural assertions (repose / level / leak / order),
#  which are reported as NUMBERS, not pass-fail, because their targets are the
#  tuner's to set.
#
#  usage:  ./scenes-regress.sh [binary] [size] [steps]
#  exit:   0 = every invariant held, 1 = something regressed
#
#  Runs headless. Never opens the window.
#

BIN=${1:-./.build-scenes/release/granular}
SIZE=${2:-256}
STEPS=${3:-300}
SEED=7
SCENES="default mixed soup pile tank vessel layers lavawater oilfire garden"

if [ ! -x "$BIN" ]; then
    echo "scenes-regress: no binary at $BIN" >&2
    echo "  build with: swift build -c release --scratch-path .build-scenes" >&2
    exit 2
fi

fail=0

# Fingerprint of a run: the final VERIFY line plus the CONSERVATION line.
# Deliberately NOT the whole stream, so --verify-every can differ.
fingerprint() {
    fp_scene=$1
    shift
    "$BIN" --verify --scheme propose-commit --scene "$fp_scene" \
           --size "$SIZE" --steps "$STEPS" --seed "$SEED" \
           --verify-every "$STEPS" "$@" 2>&1 \
      | grep -E "^VERIFY step=$STEPS |^CONSERVATION"
}

printf '%-10s %-9s %-8s %-8s %-8s %-8s\n' scene conserve process tg32x4 halo32 halo64
printf '%s\n' "----------------------------------------------------------------"

for sc in $SCENES; do
    a=$(fingerprint "$sc")
    b=$(fingerprint "$sc")
    c=$(fingerprint "$sc" --tg 32x4)
    d=$(fingerprint "$sc" --halo 32)
    e=$(fingerprint "$sc" --halo 64)

    conserve=FAIL; echo "$a" | grep -q "ok=1" && conserve=ok
    process=FAIL;  [ "$a" = "$b" ] && process=ok
    tg=FAIL;       [ "$a" = "$c" ] && tg=ok
    h32=FAIL;      [ "$a" = "$d" ] && h32=ok
    h64=FAIL;      [ "$a" = "$e" ] && h64=ok

    for v in "$conserve" "$process" "$tg" "$h32" "$h64"; do
        [ "$v" = FAIL ] && fail=1
    done
    printf '%-10s %-9s %-8s %-8s %-8s %-8s\n' "$sc" "$conserve" "$process" "$tg" "$h32" "$h64"
done

echo
echo "--- behaviour (numbers, not verdicts: the targets belong to the tuner) ---"

# Long enough for each scene to reach the state its measurement is about.
behave() {
    "$BIN" --verify --scheme propose-commit --scene "$1" \
           --size "$2" --steps "$3" --seed "$SEED" --verify-every "$4" 2>&1 \
      | grep -E "^REPOSE|^LEVEL|^ORDER|^LEAK worst|^QUIESCE|^TRAJ material=(fire|plant|steam|stone)"
}

echo "[pile   size 512  12000 steps]  angle of repose -- PRD criterion 4"
behave pile 512 12000 1000
echo
echo "[tank   size 512  60000 steps]  levelling + shimmer -- PRD criterion 5"
behave tank 512 60000 2000
echo
echo "[vessel size 256   2000 steps]  45-degree seal -- PRD criterion 10"
behave vessel 256 2000 100
echo
echo "[layers size 256   6000 steps]  density order -- PRD criterion 6"
behave layers 256 6000 500
echo
echo "[lavawater/oilfire/garden size 256 3000 steps] -- PRD criteria 7,8,9"
for sc in lavawater oilfire garden; do
    echo "  -- $sc"
    behave "$sc" 256 3000 250 | sed 's/^/    /'
done

echo
echo "--- positive control: the leak detector must be able to fire ---"
ctl=$(GR_SEAL_SHRINK=20 "$BIN" --verify --scheme propose-commit --scene vessel \
        --size 256 --steps 100 --seed "$SEED" --verify-every 100 2>&1 \
      | grep "^LEAK worst")
echo "  $ctl"
echo "$ctl" | grep -q "sealed_throughout=0" || {
    echo "  CONTROL FAILED: shrinking the seal did not produce a leak, so the"
    echo "  leak detector is not measuring anything." >&2
    fail=1
}

echo
if [ "$fail" -eq 0 ]; then
    echo "scenes-regress: PASS -- conservation and determinism held on all scenes"
else
    echo "scenes-regress: FAIL -- see the table above" >&2
fi
exit "$fail"
