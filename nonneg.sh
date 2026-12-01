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
#       cannot hide. THE STRONG FORM (PRD_PARITY item 2): on every scene,
#       every material that sits on NO reaction row must be min == max across
#       EVERY sampled step, and on every scene where no reactive pair is ever
#       present, EVERY material must be. `total_delta=0` alone is too weak --
#       it cannot see a simultaneous create and destroy, and a reaction row
#       that fires symmetrically at a boundary does exactly that.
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
echo "$d" | grep -q 'delta\[empty=0 stone=0 sand=0 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0 ash=0 ice=0 metal=0\]' \
  && note "conservation  default, per-material exact" ok \
  || note "conservation  default, per-material exact" FAIL

# ---- 1b THE STRONG TEST: per-material min == max across EVERY step ---------
#
# Materials on no reaction row in Kernels/Materials.h. Derived by reading the
# table: every row names LAVA, FIRE, STEAM, SMOKE, PLANT, WATER (GR_TAG_DOUSING),
# OIL (GR_TAG_FLAMMABLE) or ASH (GR_TAG_MELTABLE) as a reactant or a product.
# SAND and EMPTY are on none. WHEN A REACTION ROW IS ADDED THAT TOUCHES EITHER,
# THIS LIST CHANGES IN THE SAME COMMIT -- and a row that adds a new material
# adds it here unless it reacts.
#
# EMPTY JOINED THIS LIST IN THE SAME COMMIT AS ASH (PRD_PARITY item 3). It used
# to be the product of the SMOKE decay row -- the one row in the file that
# destroyed matter -- so the empty count moved on every reactive scene. Smoke
# now settles into ASH instead, no row names GR_EMPTY, and the void is a second
# witness for this test on the five scenes where sand used to be the only one.
# That is a strengthening, not a relaxation: if a future row makes empty again,
# this line has to lose it and the test gets weaker, which is the sanction.
NONREACTING="sand empty"
#
# Scenes where no reactive pair ever co-exists, so EVERY material is invariant.
# Measured: on these scenes every count is min == max at --verify-every 1.
INERT_SCENES="default pile tank tankoil vessel layers"
ALL_SCENES="default mixed soup pile tank tankoil vessel layers lavawater lavaash oilfire garden burst"
#
# For each scene, one run at --verify-every 1; `strong_fold` folds every VERIFY
# line into per-material min/max and checks total and stray on every line. The
# line printed carries the offending material and its range, so a failure names
# the thing that moved.
strong_fold() {
    awk -v must="$1" -v need="$2" -v want=$((256 * 256)) '
        /^VERIFY step=/ {
            lines++
            for (i = 3; i <= NF; i++) {
                split($i, kv, "=")
                k = kv[1]; v = kv[2]
                if (k == "mathash" || k == "bytehash") continue
                if (k == "halo") { if (v != "ok") bad = bad " halo=" v; continue }
                if (k == "total") { if (v + 0 != want) bad = bad " total=" v; continue }
                if (k == "stray") { if (v + 0 != 0) bad = bad " stray=" v; continue }
                if (!(k in mn) || v + 0 < mn[k]) mn[k] = v + 0
                if (!(k in mx) || v + 0 > mx[k]) mx[k] = v + 0
            }
        }
        END {
            if (lines != need) bad = bad " lines=" lines "(need " need ")"
            n = split(must == "ALL" ? "empty stone sand water oil lava fire smoke steam plant ash ice metal" : must, req, " ")
            for (j = 1; j <= n; j++) {
                k = req[j]
                if (!(k in mn)) { bad = bad " " k "=missing"; continue }
                if (mn[k] != mx[k]) bad = bad " " k "=" mn[k] ".." mx[k]
            }
            if (bad == "") print "ok"; else print "FAIL" bad
        }'
}
for sc in $ALL_SCENES; do
    must="$NONREACTING"
    for i in $INERT_SCENES; do [ "$i" = "$sc" ] && must=ALL; done
    stream=$("$BIN" --verify --scene "$sc" --size 256 --steps 400 --seed $SEED \
               --verify-every 1 2>&1)
    r=$(echo "$stream" | strong_fold "$must" 401)
    label="strong min==max  $sc ($( [ "$must" = ALL ] && echo "all materials" || echo "$must" )), 400 steps"
    case "$r" in
        ok) note "$label" ok ;;
        *)  note "$label" FAIL; echo "    $r" ;;
    esac
    # POSITIVE CONTROL on the real stream: garden's fire genuinely moves
    # (0 -> hundreds -> 0 inside 400 steps), so demanding ALL materials
    # invariant there MUST fail and MUST name fire. A fold that says ok here
    # is not reading the counts.
    if [ "$sc" = garden ]; then
        ctl=$(echo "$stream" | strong_fold ALL 401)
        case "$ctl" in
            FAIL*fire=*) note "  positive control: fold sees fire move on garden" ok ;;
            *)           note "  positive control: fold sees fire move on garden" FAIL
                         echo "    got: $ctl" ;;
        esac
    fi
done
# POSITIVE CONTROL on the fold itself, off a synthetic stream: one material
# that creates a cell and destroys it again between samples has
# total_delta=0 and first==last, which is exactly the case the weak test
# cannot see. The fold must report the range, and must also notice a short
# stream (a run that died early would otherwise fold to "ok" on zero lines).
ctl=$(printf '%s\n' \
    'VERIFY step=0 empty=65531 stone=0 sand=5 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0 stray=0 total=65536 mathash=0x0 bytehash=0x0 halo=ok' \
    'VERIFY step=1 empty=65530 stone=0 sand=6 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0 stray=0 total=65536 mathash=0x0 bytehash=0x0 halo=ok' \
    'VERIFY step=2 empty=65531 stone=0 sand=5 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0 stray=0 total=65536 mathash=0x0 bytehash=0x0 halo=ok' \
  | strong_fold sand 3)
[ "$ctl" = "FAIL sand=5..6" ] \
  && note "  positive control: fold catches create+destroy (sand 5..6)" ok \
  || { note "  positive control: fold catches create+destroy (sand 5..6)" FAIL; echo "    got: $ctl"; }
ctl=$(printf '%s\n' \
    'VERIFY step=0 empty=65531 stone=0 sand=5 water=0 oil=0 lava=0 fire=0 smoke=0 steam=0 plant=0 stray=0 total=65536 mathash=0x0 bytehash=0x0 halo=ok' \
  | strong_fold sand 3)
case "$ctl" in
    FAIL*lines=1*) note "  positive control: fold rejects a short stream" ok ;;
    *)             note "  positive control: fold rejects a short stream" FAIL; echo "    got: $ctl" ;;
esac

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
