#!/bin/sh
#
#  nonneg.sh -- THE THREE NON-NEGOTIABLES, in under a minute.
#
#  scenes-regress.sh is the full battery and takes minutes; this is the gate you
#  run after EVERY edit, so that "verify after every significant change" is cheap
#  enough to actually do. It asserts exactly the three things that are worth more
#  than any visual improvement, and nothing else:
#
#    1  EXACT PER-STEP MASS CONSERVATION, including soup at >=90% occupancy.
#       Checked at --verify-every 1 so a transient that reappears by the end
#       cannot hide, and on the reaction-free `default` scene where every
#       per-material count is exactly invariant.
#    2  BIT-IDENTICAL DETERMINISM across processes, threadgroup shapes and halo
#       sizes. Halo is in here because halo thickness has no physical meaning,
#       so it must not change a single tie-break (FINDINGS defect 2).
#    3  THE SEALED VESSEL holds every material, with the positive control -- if
#       shrinking the seal does NOT produce a leak, the detector is measuring
#       nothing and a green result means nothing.
#
#  usage:  ./nonneg.sh [binary]
#  exit:   0 = all three hold, 1 = at least one regressed
#
BIN=${1:-./.build-flow/arm64-apple-macosx/release/granular}
SEED=7

if [ ! -x "$BIN" ]; then
    echo "nonneg: no binary at $BIN" >&2
    exit 2
fi

fail=0
note() { printf '%-46s %s\n' "$1" "$2"; [ "$2" = FAIL ] && fail=1; return 0; }

# ---- 1  conservation ------------------------------------------------------
c=$("$BIN" --verify --scene soup --size 256 --steps 400 --seed $SEED \
      --verify-every 1 2>&1 | grep '^CONSERVATION')
echo "$c" | grep -q 'total_delta=0 ' && echo "$c" | grep -q 'stray=0' \
  && echo "$c" | grep -q 'halo=ok' && echo "$c" | grep -q 'ok=1' \
  && note "conservation  soup 92% occ, every step" ok \
  || note "conservation  soup 92% occ, every step" FAIL

d=$("$BIN" --verify --scene default --size 256 --steps 1000 --seed $SEED \
      --verify-every 1 2>&1 | grep '^CONSERVATION')
echo "$d" | grep -q 'delta\[empty=0 stone=0 sand=0 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0\]' \
  && note "conservation  default, per-material exact" ok \
  || note "conservation  default, per-material exact" FAIL

# ---- 2  determinism -------------------------------------------------------
# The fingerprint is the final VERIFY line: counts plus BOTH hashes. bytehash
# covers regA/regB/flags, so a momentum bit that desynchronised would show here
# even when every material count still agreed.
fp() {
    sc=$1; shift
    "$BIN" --verify --scene "$sc" --size 256 --steps 300 --seed $SEED \
           --verify-every 300 "$@" 2>&1 | grep '^VERIFY step=300 '
}
for sc in soup tank pile garden; do
    a=$(fp "$sc")
    ok=ok
    [ "$a" = "$(fp "$sc")" ]          || ok=FAIL     # process
    [ "$a" = "$(fp "$sc" --tg 8x32)" ] || ok=FAIL    # threadgroup shape
    [ "$a" = "$(fp "$sc" --tg 64x1)" ] || ok=FAIL
    [ "$a" = "$(fp "$sc" --halo 32)" ] || ok=FAIL    # halo thickness
    [ "$a" = "$(fp "$sc" --halo 64)" ] || ok=FAIL
    note "determinism   $sc: proc/tg8x32/tg64x1/halo32/64" "$ok"
done

# ---- 3  sealed vessel -----------------------------------------------------
v=$("$BIN" --verify --scene vessel --size 256 --steps 2000 --seed $SEED \
      --verify-every 2000 2>&1 | grep '^LEAK worst')
echo "$v" | grep -q 'escaped=0' && echo "$v" | grep -q 'sealed_throughout=1' \
  && note "sealed vessel 2000 steps, no escape" ok \
  || note "sealed vessel 2000 steps, no escape" FAIL

ctl=$(GR_SEAL_SHRINK=20 "$BIN" --verify --scene vessel --size 256 --steps 100 \
        --seed $SEED --verify-every 100 2>&1 | grep '^LEAK worst')
echo "$ctl" | grep -q 'sealed_throughout=0' \
  && note "  positive control: detector can fire" ok \
  || note "  positive control: detector can fire" FAIL

echo
[ "$fail" -eq 0 ] && echo "nonneg: PASS" || echo "nonneg: FAIL" >&2
exit "$fail"
