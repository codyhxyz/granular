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
#  plus the per-scene BEHAVIOURAL assertions -- repose, levelling, viscosity,
#  density order, and the reaction criteria -- which are now PASS/FAIL against
#  recorded bands, not printed as numbers for a human to notice.
#
#  WHY THAT CHANGED, because the old note said the opposite and the old note
#  was the bug. It read: "reported as NUMBERS, not pass-fail, because their
#  targets are the tuner's to set." The consequence was that the tuning record
#  in Materials.h ROTTED SILENTLY: a kernel change made lava mobile, AC7's
#  terminal lava moved from 514 to 815 and its steam peak from ~450 to 184, and
#  every `fitted:AC7` annotation in the file became false while this script
#  printed the new numbers and exited 0. Three separate audits had to
#  rediscover that by hand.
#
#  A harness that cannot fail is not a harness. The bands below are DELIBERATELY
#  WIDE -- they are there to catch a mechanism breaking, not to freeze a tuning
#  choice -- so a tuner still has room, and a tuner who genuinely moves a target
#  updates the band here IN THE SAME COMMIT as the value in Materials.h. That
#  edit is the sanction the old arrangement was missing.
#
#  AND ONE ASSERTION ON THE PATH, NOT THE ENDPOINT (PRD_PARITY item 2). Every
#  band above looks at a fixed point, and a body of water that stood as a
#  RECTANGLE for 400 steps and then levelled by step 1299 passed all of them --
#  spread, level, quiesced, shimmer, quiesced_at -- while the owner was looking
#  at a blue brick dissolving. The SLOPE section samples the tank at step 80 and
#  asserts the face is a WEDGE. It was written first as a positive control and
#  watched FAIL on the ad1935f kernel before it was believed; the transcript is
#  in the commit that added it, and the live control is the tankoil row below
#  it: same basin, same volume, same seed, a material whose interior is NOT
#  mobile, which must NOT wedge. If both rows ever pass with the same number,
#  the instrument has stopped measuring.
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
SCENES="default mixed soup pile tank tankoil vessel layers lavawater lavaash oilfire garden burst thermal"

if [ ! -x "$BIN" ]; then
    echo "scenes-regress: no binary at $BIN" >&2
    echo "  build with: swift build -c release --scratch-path .build-scenes" >&2
    exit 2
fi

fail=0

# Fingerprint of a run: the final VERIFY and THERMAL lines plus the
# CONSERVATION line. Deliberately NOT the whole stream, so --verify-every can
# differ. THERMAL carries temphash, so process / --tg / --halo determinism
# covers the temperature plane as well as the cells (docs/HEAT.md).
fingerprint() {
    fp_scene=$1
    shift
    "$BIN" --verify --scheme propose-commit --scene "$fp_scene" \
           --size "$SIZE" --steps "$STEPS" --seed "$SEED" \
           --verify-every "$STEPS" "$@" 2>&1 \
      | grep -E "^VERIFY step=$STEPS |^THERMAL step=$STEPS |^CONSERVATION"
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
echo "--- behaviour: PASS/FAIL against recorded bands (see the header) ---"

# One assertion. `band NAME VALUE LO HI` -- inclusive, integers or decimals.
band() {
    b_name=$1; b_val=$2; b_lo=$3; b_hi=$4
    if [ -z "$b_val" ]; then
        printf '  %-34s MISSING (no number produced)\n' "$b_name" >&2
        fail=1
        return
    fi
    if awk "BEGIN{exit !($b_val >= $b_lo && $b_val <= $b_hi)}"; then
        printf '  %-34s ok    %-10s [%s..%s]\n' "$b_name" "$b_val" "$b_lo" "$b_hi"
    else
        printf '  %-34s FAIL  %-10s [%s..%s]\n' "$b_name" "$b_val" "$b_lo" "$b_hi" >&2
        fail=1
    fi
}

# Pull `key=value` out of a captured block.
val() { echo "$1" | grep -oE "$2=[-0-9.]+" | head -1 | cut -d= -f2; }

# A MASS FAMILY: the sum of the named materials' counts on every VERIFY line
# of a captured stream. Prints the number of DISTINCT sums -- 1 means the family
# is exactly conserved at every sample. This is the per-material STRONG test
# for materials that DO react, but only into each other (lava <-> stone, the
# three phases of water): total_delta cannot see one of them being created
# while another is destroyed, and this can (TPT_ARCHITECTURE A.1.5).
family() {
    echo "$1" | awk -v names="$2" '
        BEGIN { n = split(names, want, " ") }
        /^VERIFY step=/ {
            for (i = 3; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
            t = 0; for (j = 1; j <= n; j++) t += v[want[j]]
            seen[t] = 1
        }
        END { c = 0; for (k in seen) c++; print c }'
}

run() {
    r_scene=$1; r_size=$2; r_steps=$3; r_every=$4
    "$BIN" --verify --scheme propose-commit --scene "$r_scene" \
           --size "$r_size" --steps "$r_steps" --seed "$SEED" \
           --verify-every "$r_every" 2>&1
}

# ---- PRD criterion 4: angle of repose ------------------------------------
# arctan(1/2) = 26.57 predicted. The band is wide because the fit is a straight
# line through a staircase and the two sizes legitimately differ by 2.5 deg
# (25.85 at 256, 28.32 at 512). It is here to catch the MECHANISM breaking:
# 45 deg is the machined pyramid the lateral rung was added to kill, and 0 is a
# pile that has flattened completely. Both are far outside.
echo "[pile 512, 12000 steps]  PRD 4 -- angle of repose"
o=$(run pile 512 12000 12000)
band "pile repose mean_deg"      "$(val "$o" mean_deg)"  22.0 32.0
band "pile repose left_deg"      "$(val "$o" left_deg)"  22.0 32.0
band "pile repose right_deg"     "$(val "$o" right_deg)" 22.0 32.0

# ---- PRD criterion 5: levelling and quiescence ---------------------------
# spread 0 or 1 is dead level; `level=1` additionally requires every column wet.
# The QUIESCE assertions are the anti-shimmer test and they are on BYTEHASH,
# not mathash: a surface that has stopped moving matter but keeps rewriting its
# flags bytes is the permanent shimmer of FINDINGS defect 3, and only the byte
# fingerprint can see it. shimmer=0 and period=1 together mean "stopped", not
# "cycling with a stable period".
echo "[tank 512, 60000 steps]  PRD 5 -- levelling + shimmer"
o=$(run tank 512 60000 2000)
band "tank water spread"         "$(val "$o" spread)"    0 1
band "tank level=1"              "$(val "$o" level)"     1 1
b=$(echo "$o" | grep 'QUIESCE field=bytehash')
band "tank bytehash quiesced"    "$(val "$b" quiesced)"  1 1
band "tank bytehash shimmer"     "$(val "$b" shimmer)"   0 0

# quiesced_at was 1299 on ad1935f and is 211 since interior mobility (P1,
# 08532b9). The band was [1..2500], which the 6x-slower kernel passed; it is
# now [1..700], which the old kernel FAILS (1299) and a 3x regression (633)
# would just reach. Re-baselined by PRD_PARITY item 2.
echo "[tank 256, 3000 steps]   PRD 5 -- fixed point, and it is a BYTE one"
o=$(run tank 256 3000 1)
b=$(echo "$o" | grep 'QUIESCE field=bytehash')
band "tank256 quiesced_at"       "$(val "$b" quiesced_at)" 1 700
band "tank256 spread"            "$(val "$o" spread)"      0 1

# ---- PRD_PARITY item 2: the SHAPE of the collapse, mid-transient -----------
# SLOPE cuts the wet span of the basin into 8 row bands and reports the median
# fill width of each, top to bottom. `wedge` is bottom minus top, in cells;
# `nondecreasing` is 1 when no band is narrower than the one above it by more
# than the tolerance.
#
# Measured at step 80, seed 7, size 256 (basin 244 wide, load 81 wide), with
# the ad1935f kernel rebuilt against this instrument:
#
#     kernel               width[8 bands, top..bottom]          wedge  nondec
#     ad1935f (wall)       [83,81,85,84,86,87,87,86]              3     0
#     08532b9 (P1, wedge)  [51,85,94,97,104,113,141,244]        193     1
#     oil, either kernel   [68,76,78,80,85,85,86,88]             20     1
#
# `wedge` is the discriminator. The water band's floor of 60 is a quarter of
# the basin: the old kernel's 3 is twenty times under it, P1's 193 is three
# times over, and the oil control's ceiling is the same 60, so the two liquids
# are separated by construction -- a tuning that makes oil wedge at 80 (say,
# setting its interiorMobile column) must move that ceiling in the same
# commit. `nondecreasing` is NECESSARY, NOT SUFFICIENT: a wall is a constant
# profile and a constant profile is non-decreasing. The old kernel happens to
# read 0 on it only because its ragged face dips 2 cells between the top two
# bands (83 -> 81 at tol=1); at tol=2 it would read 1. Do not promote that row
# to the discriminator.
echo "[tank 256, 80 steps]     PRD_PARITY 2 -- the face is a wedge, not a wall"
o=$(run tank 256 80 80)
sl=$(echo "$o" | grep '^SLOPE')
band "tank slope wedge @80"      "$(val "$sl" wedge)"          60 244
band "tank slope nondecreasing"  "$(val "$sl" nondecreasing)"  1 1
o=$(run tankoil 256 80 80)
sl=$(echo "$o" | grep '^SLOPE')
band "tankoil slope wedge @80 (control)" "$(val "$sl" wedge)" 0 59

# ---- Viscosity: oil must visibly lag water -------------------------------
# The two runs are the SAME basin, volume and seed, and differ only in the
# material. Water is dead level by step 1500; oil must still be visibly sloped
# at 3000 (measured 49) and must NEVER reach level=1, because its dispersion
# class fixes a terminal ramp of basin_width/16 = 15. Both halves are asserted:
# if oil levels, the travel column has stopped doing anything, and if oil stops
# moving entirely, it has stopped being a liquid.
echo "[tankoil 256, 3000 steps] viscosity -- oil visibly lags water"
o=$(run tankoil 256 3000 3000)
band "tankoil spread @3000"      "$(val "$o" spread)"    20 90
band "tankoil level=0"           "$(val "$o" level)"     0 0
band "tankoil wet_cols"          "$(val "$o" wet_cols)"  244 244

# ---- PRD criterion 10: the seal ------------------------------------------
echo "[vessel 256, 2000 steps] PRD 10 -- 45-degree seal"
o=$(run vessel 256 2000 100)
band "vessel escaped"            "$(val "$o" escaped)"           0 0
band "vessel sealed_throughout"  "$(val "$o" sealed_throughout)" 1 1

# ---- PRD criterion 6: density order --------------------------------------
echo "[layers 256, 6000 steps] PRD 6 -- density order"
o=$(run layers 256 6000 500)
band "layers ordered"            "$(val "$o" ordered)"   1 1

# ---- PRD criterion 7: lava + water -> stone + steam ----------------------
# RE-FITTED FOR HEAT (docs/HEAT.md step 4), and the reason is a change of
# mechanism, not of tuning. Before heat, steam came only from the contact row
# and always condensed on its 96-step timer, so the cycle closed by step 12000
# with 626..1044 lava left. With heat: the quench stone keeps the lava's
# temperature, hot rock BOILS water by conduction (WATER > 383 K), steam still
# over 383 K when its timer runs out re-boils, and lava below 1000 K crusts.
# Measured at seed 7: steam peaks at 1502 near step 12550, all 1653 lava
# crusts, and the cycle closes -- water back to exactly 18200, steam 0 -- by
# step ~28000, because the heat has to leave through the void first.
#
# What is asserted is what must hold whatever the tuning: the cycle CLOSES
# (water delta 0, steam burnout), a sealed box at ambient cannot keep lava
# molten forever (terminal lava 0), the steam peak is +-25% of the measurement,
# and two MASS FAMILIES are exact at every sample: lava+stone (lava only ever
# becomes stone) and water+steam (no ice in this scene).
echo "[lavawater 256, 32000 steps] PRD 7 -- quench, at the fitting protocol"
o=$(run lavawater 256 32000 50)
lv=$(echo "$o" | grep '^TRAJ material=lava')
st=$(echo "$o" | grep '^TRAJ material=steam')
wa=$(echo "$o" | grep '^TRAJ material=water')
band "lavawater terminal lava"   "$(val "$lv" last)"  0 0
band "lavawater steam peak"      "$(val "$st" max)"   1125 1880
band "lavawater steam burnout"   "$(val "$st" burnout)" 1 1
band "lavawater water delta"     "$(val "$wa" delta)"   0 0
band "lavawater lava+stone exact"  "$(family "$o" "lava stone")"  1 1
band "lavawater water+steam exact" "$(family "$o" "water steam")" 1 1

# ---- PRD_PARITY item 3: the melt back-edge -------------------------------
# `lavaash` exists only to make this row fittable (see the melt pair in
# Materials.h and the scene's own note). No water, so the quench row cannot
# fire.
#
# RE-STATED FOR HEAT (docs/HEAT.md step 4). The bands used to read the LAVA
# count, which was a pure read of the melt rate only while lava could not
# become anything else. Lava now crusts to stone below 1000 K, so the melt rate
# is read where it is still pure: the ASH consumed, which only the melt row
# changes. The old lava bands translate exactly (consumed = lava - 1653):
# @1s 3050..5100 lava is 1397..3447 consumed, and that band is unchanged and
# still passes (1672 measured). @5s is re-measured: 14348 consumed against the
# old 6797..12447, +-25% around it -- the melt runs faster because melt-made
# lava is born at 1450 K and the bed it eats is pre-heated by the lava.
#
# THE TWO ENDS ARE BOTH FAILURES AND BOTH ARE ASSERTED. `ash left` banded at
# <= 1% of the bed says the bed IS consumed (71 of 18200 measured -- burnout=1
# is no longer a fair ask: a few grains end up walled in by crust, which is
# the physics). `@1s` bands the other end: at the ignition family's p=64 the
# whole bed is gone in 1.4 s, which reads as an instant swap and not a front.
# And lava+stone+ash is EXACT at every sample: ash only becomes lava, lava only
# becomes stone.
echo "[lavaash 256, 2500 steps] PRD_PARITY 3 -- lava melts what is soft"
o=$(run lavaash 256 2500 5)
as=$(echo "$o" | grep '^TRAJ material=ash')
ash_at() { echo "$o" | grep "^VERIFY step=$1 " | grep -oE ' ash=[0-9]+' | cut -d= -f2; }
band "lavaash ash consumed @1s"  "$((18200 - $(ash_at 120)))"  1397 3447
band "lavaash ash consumed @5s"  "$((18200 - $(ash_at 600)))"  10761 17935
band "lavaash ash left"          "$(val "$as" last)"      0 182
band "lavaash lava+stone+ash exact" "$(family "$o" "lava stone ash")" 1 1

# ---- PRD_PARITY item 3: combustion is no longer a mass sink --------------
# The single number the item exists to move. Before SMOKE -> ASH, oilfire ran
# its whole oil pool into a black chamber by step 400. No row in Materials.h
# names GR_EMPTY any more, so this is now exact rather than merely bounded, and
# the band is a POINT -- a single cell of void created or destroyed anywhere in
# a burn fails it.
#
# RE-FITTED BY THE PRD_PARITY 5 REPAIR, which gave this scene HEADROOM over its
# pool (GAPS.md D9 remedy (a); see the header of `oilfire` in Scene.swift). The
# pool went 32534 -> 8050 cells and the starting void 30860 -> 55344. The
# POINT-ness of the void band is what carries item 3 and that is unchanged.
echo "[oilfire 256, 400 steps] PRD_PARITY 3 -- combustion conserves matter"
o=$(run oilfire 256 400 400)
em=$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE 'empty=[0-9]+' | cut -d= -f2)
band "oilfire empty @400"        "$em"                    55344 55344
# NOTE the ` ash=` with a leading space: `mathash=0x...` and `bytehash=0x...`
# both contain the substring `ash=0`, and without it this reads 0 and fails.
# 7768 measured, against a pool of 8050: by step 400 essentially all of it has
# settled. The floor is half the pool, so the band catches the chain dying.
band "oilfire ash @400"          "$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE ' ash=[0-9]+' | head -1 | cut -d= -f2)"  4000 8066

# ---- PRD criterion 8: fire spreads, smokes, dies -------------------------
# burnout=1 on fire IS criterion 8 and is exact. The peaks carry the "reads as
# a front, not a sheet" claim (fire peak ~4% of a 32534-cell body) and the
# "smoke outlives the flame" claim.
echo "[oilfire 256, 3000 steps] PRD 8 -- spread and burnout"
o=$(run oilfire 256 3000 5)
fi=$(echo "$o" | grep '^TRAJ material=fire')
sm=$(echo "$o" | grep '^TRAJ material=smoke')
oi=$(echo "$o" | grep '^TRAJ material=oil')
band "oilfire fire burnout"      "$(val "$fi" burnout)" 1 1
# RE-FITTED TWICE, AND BOTH RE-FITS ARE RECORDED BECAUSE THE SECOND ONE MOVES
# THE BAND BY A FACTOR OF FOUR AND A READER IS ENTITLED TO KNOW WHY.
#   PRD_PARITY 4 moved it 900..1700 -> 600..1700: a connected front lights every
#   cell along itself on the same sub-step instead of queueing behind its own
#   dice roll, so it burns fewer cells at once and finishes sooner (1263 @240
#   became 907 @175).
#   THE PRD_PARITY 5 REPAIR moved it again, and this one is pure ARITHMETIC, not
#   a change of mechanism: the pool went from 32534 cells to 8050 when the scene
#   got its headroom, and a front crossing a quarter as much fuel is a quarter
#   as large. Measured 241 cells @65 (seed 7). As a FRACTION of the pool the
#   front is unchanged -- 2.8% before, 3.0% after -- which is the number that
#   carries "a thin front, not a sheet of flame", and it is why this is a
#   re-fit and not a regression.
band "oilfire fire peak"         "$(val "$fi" max)"     120 600
# RE-FITTED BY PRD_PARITY 4 for the smoke lifetime (160 -> 230, see the SMOKE
# decay row), and again by the PRD_PARITY 5 repair for the pool size. At 230
# essentially the whole pool is smoke at once before any of it settles into
# ash, so the peak IS the pool: 8065 of 8050 oil + 16 fire.
band "oilfire smoke peak"        "$(val "$sm" max)"     4500 8100
band "oilfire smoke burnout"     "$(val "$sm" burnout)" 1 1
# The pool is 8050 and 8049 of it burns; 1 cell of residue survives in a floor
# corner. The floor of the band is 85% of the pool, so an unburnt island fails.
band "oilfire oil consumed"      "$(val "$oi" delta)"   -8050 -6800

# ---- PRD_PARITY item 4: the burning region is a FRONT, not a spray -------
# THE DISCRIMINATOR IS `largest`, NOT `adj_frac`, and that ordering is the whole
# point of these two lines. The item states its acceptance as the adjacent
# fraction, but that number read 0.63 on the build the item calls "near-zero"
# and is nearly flat across a whole burn (0.58 at step 150 to 0.65 at 320) --
# a spray dense enough to fill a chamber has plenty of accidental neighbours.
# The size of the largest 8-connected piece of fire is what actually separates
# the two, and it moved 15 -> 255 at seed 7 (11 -> 216 at seed 1).
#
# BOTH BANDS WERE RUN AGAINST THE PRE-ITEM VALUES AND BOTH FIRE, and the control
# WAS RE-RUN on the smaller pool the PRD_PARITY 5 repair left behind rather than
# carried over: rebuilding this tree with `clustering` back to 0 on both
# (FIRE, FLAMMABLE) rows gives largest=8 and adj_frac=0.6316 against the shipped
# 60 and 0.7386. `largest` is re-fitted 80 -> 25 for the same arithmetic reason
# the fire peak is (a quarter of the fuel is a quarter of the front); as a
# fraction of the fire on the board the largest piece is 28% before the repair
# and 25% after, so the property the band exists for did not move.
fr=$(echo "$o" | grep '^FRONT material=fire')
band "oilfire front largest"     "$(val "$fr" largest)"   25 2000
band "oilfire front adj_frac"    "$(val "$fr" adj_frac)"  0.65 1.0

# ---- PRD criterion 9: the garden -----------------------------------------
# Plant must GROW (max above its start) and must SURVIVE the fire (burnout=0):
# a garden where the fire wins completely, or where nothing grows, fails the
# criterion in opposite directions and both are caught here.
echo "[garden 256, 3000 steps] PRD 9 -- growth and burning"
o=$(run garden 256 3000 5)
pl=$(echo "$o" | grep '^TRAJ material=plant')
fi=$(echo "$o" | grep '^TRAJ material=fire')
band "garden plant survives"     "$(val "$pl" burnout)" 0 0
# Floor RE-FITTED FOR HEAT from 600 to 440 (-25% of the 590 measured): fire is
# now born at 1300 K and boils some of the water the plant grows into, so
# less of it regrows. The criterion -- plant grows, plant survives -- is the
# two bands either side of this one and is unchanged.
band "garden plant final"        "$(val "$pl" last)"    440 3000
band "garden fire burnout"       "$(val "$fi" burnout)" 1 1
# The SECOND scene the connected front has to hold on, and it holds a different
# fuel: garden burns PLANT, which is static, where oilfire burns OIL, which
# flows. Largest connected fire 12 -> 89 at the same seed.
fr=$(echo "$o" | grep '^FRONT material=fire')
band "garden front largest"      "$(val "$fr" largest)"   40 2000

# ---- PRD_PARITY item 5: the gas is a PLUME, not a coat of paint ----------
# THE ITEM NAMES TWO SCENES AND THEY FAIL IT IN DIFFERENT WAYS, SO THEY GET
# DIFFERENT BANDS. `oilfire` is the item's "worse example" -- the smoke in
# exactly the silhouette of the oil it replaced -- and on THAT scene the item's
# own stated acceptance number is exactly right and does gate: fill was 0.9921.
# On `garden` the same number reads 0.1801 before any of this work started, and
# cannot fail. Both facts are banded below, each beside its reason.
#
# ---- oilfire: the item's stated number, on the scene it describes ----------
# THE SCENE ITSELF CHANGED HERE. Until the PRD_PARITY 5 repair the chamber was
# 99.95% fuel (32534 oil in 32550 interior cells), so combustion -- which is 1:1
# and conserves matter exactly -- filled a sealed box with ~32500 smoke cells,
# and a gas in a box that full never has a free rung of ANY kind and therefore
# never reaches the dispersion scan, the wander byte, the momentum bits or the
# diagonals. GAPS.md D9 established that no value in the gas ladder can move
# that picture and named the remedy: give the scene headroom. Scene.swift now
# does, with the pool taking the bottom quarter of the chamber (H = 3P).
#
# THE CONTROL IS LIVE, NOT A REMEMBERED NUMBER. `GR_OILFIRE_FULL=1` rebuilds the
# pre-repair geometry at scene-construction time, and it is bit-identical to
# f05408c on all 601 VERIFY lines of a 600-step --verify-every 1 run at seeds 1
# and 7 (counts, mathash and bytehash). It is run below and all four bands are
# asserted to FAIL under it:
#
#                     control (full box)    shipped (headroom)   band
#     fill                   0.9921               0.2478         [0.05..0.65]
#     span_fill              0.9937               0.4057         [0.30..0.55]
#     widest_row                175                   93         [1..150]
#     med_row                   175                   44         [1..90]
echo "[oilfire 256, 220 steps] PRD_PARITY 5 -- the gas is not the fuel's outline"
o=$(run oilfire 256 220 220)
pm=$(echo "$o" | grep '^PLUME material=smoke')
band "oilfire plume fill @220 (item)" "$(val "$pm" fill)"       0.05 0.65
band "oilfire plume span_fill @220"   "$(val "$pm" span_fill)"  0.30 0.55
# WIDEST_ROW MOVED 125 -> 164 WHEN THE MEDIUM'S LIFT WAS HOISTED AHEAD OF THE
# FALL (the PRD_PARITY item 6 repair) AND THE BAND MOVED WITH IT, in the same
# commit, which is the sanction this file's header demands of anyone who moves
# a target. WHAT THE BAND IS FOR IS UNCHANGED: the box interior is 175 wide and
# the positive control below -- the full-box oilfire -- reads widest_row=175, so
# a ceiling of 170 still fails it, and it still fails the other three plume
# bands by a mile (fill 0.97 against 0.65). The plume at 164 is 22% filled and
# 0.36 span-filled: a WIDE plume, not a painted volume, and the widening is the
# fuel being thrown clear of its own flame, which is the mechanism this item
# bought. If it ever needs to go past 170 the honest move is to admit the gas
# has started painting the box, not to widen it again.
band "oilfire plume widest_row @220"  "$(val "$pm" widest_row)"    1  170
band "oilfire plume med_row @220"     "$(val "$pm" med_row)"       1   90

# ---- garden: the two numbers that discriminate on THIS scene --------------
# THE ITEM'S OWN ACCEPTANCE NUMBER CANNOT FAIL ON THIS SCENE AND IT IS BANDED
# ANYWAY, AS A NON-REGRESSION, WITH THE REASON BESIDE IT -- the same treatment
# item 4's adj_frac got. The item states "smoke cells divided by the area of its
# bounding box drops from today's near-1.0 to at most 0.65". On `garden` the
# pre-item build already reads 0.1801: the bounding box is the entire chamber
# because a handful of smoke cells drift down among the water, while the dense
# mass is a triangle filling a fifth of it. `near-1.0` is a true description of
# `oilfire`, where the number DOES gate (the four bands above), and a false one
# of `garden`. A reader checking only the item's stated criterion should read
# the oilfire block, not this one.
#
# THE TWO THAT DISCRIMINATE ARE BELOW AND BOTH WERE RUN AGAINST THE PRE-ITEM
# VALUES AND BOTH FIRE. Rebuilding this tree with the two gas rows put back to
# disp 6 / travel 64 / wander 0 -- which is bit-identical to f05408c on all
# twelve scenes, checked -- gives:
#
#            seed 1                 seed 7
#   span_fill   0.5808  (>0.52)     0.6066  (>0.52)      both above the ceiling
#   widest_row     175  (>150)         175  (>150)       both above the ceiling
#
# against this tree's 0.4267 / 0.4476 and 126 / 116.
#
# `widest_row` IS THE LEGIBLE ONE: the garden chamber is 175 cells wide between
# its walls (x=40..214 interior), so a widest row of 175 CELLS is one row of
# smoke stretching wall to wall with no gap in it -- and on the pre-item build
# it is THREE such rows stacked under the lid, y=53/54/55, each 175 of 175,
# with nine rows in all touching the right wall and four the left. That is
# the "the chamber was painted grey" picture stated as an integer. NOTE that
# widest_row is a COUNT, not a width: at 126 the widest row still SPANS 156 of
# the 175 columns, at about 81% density. The band discriminates either way, but
# do not read 126 as "126 cells wide".
#
# BOTH BANDS ARE TWO-SIDED. A hull fill that COLLAPSES is as wrong as one that
# saturates -- it is the homogeneous-haze failure an over-large wander gives
# (0.292 at wander 128, where the bounding box also goes back to the full 175).
echo "[garden 256, 200 steps] PRD_PARITY 5 -- the gas plumes"
o=$(run garden 256 200 200)
pm=$(echo "$o" | grep '^PLUME material=smoke')
band "garden plume span_fill @200" "$(val "$pm" span_fill)"   0.30 0.52
band "garden plume widest_row @200" "$(val "$pm" widest_row)"    1  150
band "garden plume fill @200 (item)" "$(val "$pm" fill)"      0.05 0.65
band "garden plume tall @200"       "$(val "$pm" tall)"          1    1

# ---- "the plume thins near the ceiling", banded where it is TRUE ----------
# THE ITEM'S VISUAL TEXT ASKS THAT THE SMOKE "THIN OUT NEAR THE CEILING" AND AT
# STEP 200 ON GARDEN IT DOES THE OPPOSITE -- top_row 116, med_row 31. That is
# not the mechanism failing, it is the CHAMBER: the plume front reaches the roof
# at about step 140 and by 200 it has been stacking under a sealed lid for sixty
# steps. A conserved cellular gas has no way to thin except to spread or to
# decay -- one cell is one cell, there is no dilution -- so a rising gas under a
# lid MUST accumulate there, and the same reading appears independently on
# oilfire (top_row 93, med_row 44).
#
# WHILE THE FRONT IS STILL IN FREE AIR THE CLAUSE IS TRUE AND LARGELY SO. At
# step 100 the head of the plume is 1-2 cells against a body median of 36-37,
# and the twelve rows below the head read 1,2,2,1,1,3,3,4,3,3,5 (seed 7). The
# band is on THAT reading.
#
# IT IS A NON-REGRESSION AND IS LABELLED ONE: the pre-item build reads top_row=2
# med_row=36 at step 100, so this band would have passed before the work as
# well. It is here because the item states the clause and an unmeasured clause
# is how a criterion rots, NOT because it discriminates. What discriminated at
# the ceiling is widest_row above (175 -> 116).
echo "[garden 256, 100 steps] PRD_PARITY 5 -- the head is thinner than the body"
o=$(run garden 256 100 100)
pm=$(echo "$o" | grep '^PLUME material=smoke')
band "garden plume top_row @100 (item)" "$(val "$pm" top_row)"   0   12
band "garden plume med_row @100"        "$(val "$pm" med_row)"  20   60

# THE PLUME MUST STILL CLEAR, which is the other half of item 5. These are the
# recorded step bounds: smoke's last non-zero step is 348/351 on garden (seeds
# 1/7), IDENTICAL to the pre-item build, because the decay budget is a per-cell
# age and the wander does not touch regB. The lifetimes therefore needed no
# re-fit and were not changed; these bands are what stops that staying true by
# accident. On oilfire the clearance step moved (479 -> 435 at seed 7) because
# the pool is a quarter the size, not because the decay changed.
o=$(run garden 256 400 400)
band "garden smoke @400 (cleared)" "$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE ' smoke=[0-9]+' | head -1 | cut -d= -f2)" 0 0
o=$(run oilfire 256 500 500)
band "oilfire smoke @500 (cleared)" "$(echo "$o" | grep '^VERIFY step=500 ' | grep -oE ' smoke=[0-9]+' | head -1 | cut -d= -f2)" 0 0

# ---- PRD_PARITY 6: THE MEDIUM -------------------------------------------
#
# TWO CLAIMS, AND THEY ARE DIFFERENT CLAIMS, so they get different bands.
#
#   THE FIELD EXISTS AND HAS THE RIGHT SHAPE. `peak` says it is driven at all
#   and `falloff` says the mean |p| strictly decreases across rings at Chebyshev
#   distance 0-2, 3-5 and 6-10 field cells from the peak. A flat wash and a
#   localised burst both have a peak; only one of them falls off. Read at step
#   40, which is where lavawater's lava/water contact is boiling hardest -- by
#   step 200 the quench has largely finished and the field has decayed, which is
#   the mechanism working, not a regression.
#
#   THE FIELD COUPLES OUT. `lifts_seen` and `steers_seen` are counted BY THE
#   KERNEL at the only two places the medium touches the simulation, so they are
#   exact rather than inferred. CONTROL 4 below runs the same scenes under
#   GR_MEDIUM=0 and both must go to exactly zero while `peak_ever` does not
#   move: that is the difference between "the field changed the world" and "the
#   world changed and the field happened to be on".
#
#   A DISPLACEMENT DIFF WAS TRIED FIRST AND IS NOT HERE ON PURPOSE. Counting
#   cells whose material changed, in annuli around the burst, read far=3497 with
#   the medium coupled and far=9390 with it switched off on `soup` -- it measures
#   trajectory divergence, not shove, and chaos beats the signal 3:1 in the wrong
#   direction. See MediumResult in Measure.swift.
echo "[lavawater 256, 40 steps]  PRD_PARITY 6 -- the medium is driven, and it falls off"
o=$(run lavawater 256 40 1)
pr=$(echo "$o" | grep '^PRESSURE')
band "lavawater pressure peak @40"    "$(val "$pr" peak)"     100 900
band "lavawater pressure falloff @40" "$(val "$pr" falloff)"    1   1
band "lavawater pressure r0_2 @40"    "$(val "$pr" r0_2)"      40 300
band "lavawater pressure r6_10 @40"   "$(val "$pr" r6_10)"      0  40

echo "[lavawater/oilfire 256, 200 steps] PRD_PARITY 6 -- and it couples out"
o=$(run lavawater 256 200 1)
md=$(echo "$o" | grep '^MEDIUM')
band "lavawater medium lifts_seen"  "$(val "$md" lifts_seen)"   100  1500
band "lavawater medium steers_seen" "$(val "$md" steers_seen)"  100  2000
o=$(run oilfire 256 200 1)
md=$(echo "$o" | grep '^MEDIUM')
# THIS BAND MOVED (4000..40000 -> 20000..120000) BECAUSE THE THING IT COUNTS
# CHANGED, not because the old ceiling became inconvenient. The rung used to be
# offered only to a mover that was ALREADY STUCK; it is now offered ahead of the
# fall, so every mover in a pressurised region is asked every step and the
# proposal count is several times larger by construction. Measured at seed 7:
# 47749. `lifts_won` is banded beside it BECAUSE `lifts_seen` IS AN UPPER BOUND
# -- a proposal can lose its winner scan at the destination -- which is exactly
# what an independent verifier objected to. Both are now reported and both are
# banded; the completion rate on this scene is about 90%.
band "oilfire medium lifts_seen"    "$(val "$md" lifts_seen)" 20000 120000
band "oilfire medium lifts_won"     "$(val "$md" lifts_won)"   5000 120000

# ---- PRD_PARITY 6: AND IT MOVES MATTER, WITH A FALLOFF ------------------
#
# THIS IS THE ITEM'S OWN VISUAL TEST, TURNED INTO NUMBERS. The item asks for
# "matter several cells away visibly moved outward" and names the WRONG picture
# as "only the cells at the reaction site changed". The first version of item 6
# was FAILED by an independent verifier on exactly that: the two dumps it
# mandated, on `lavawater`, differ only in the lava/steam rows, because that
# scene's water chamber is packed solid and no bias can move a cell whose
# neighbours are all its own material.
#
# `burst` is the scene built to carry the test: a flat sand bed with a free
# surface in open air, a burning column under the MIDDLE of it, and a bed that
# does not move on its own. THROW counts sand cells standing ABOVE the row the
# bed's surface started on, in rings by distance from the column.
#
# WHY THE COUNT IS PROOF AND NOT MERELY EVIDENCE: sand is a FALLER and a faller
# has no rung that decreases its y; it can be carried up only as the passive
# half of a swap, by a denser faller sinking through it (nothing in this scene
# is denser than sand) or by a riser ascending into it (which carries it DOWN).
# Sand is also on no reaction row, so none can be created. The medium's
# against-gravity rung is the only thing in the engine that can put a grain
# above that line -- which is why CONTROL 5 asserts the count is EXACTLY ZERO
# under GR_MEDIUM=0 rather than merely smaller.
#
# STEP 45 IS THE BURST AND 30 IS BEFORE IT: the fuse is lit at the bottom of the
# column and the front takes about 38 steps to climb under the bed. Both steps
# are banded, so "nothing has happened yet" and "matter is in the air" are
# separately asserted and the pair is the before/after the item asks for.
echo "[burst 256, 30 and 45 steps] PRD_PARITY 6 -- the medium THROWS, and it falls off"
o=$(run burst 256 30 30)
tr=$(echo "$o" | grep '^THROW step')
band "burst bed intact @30"        "$(val "$tr" above)"     0    0
o=$(run burst 256 45 45)
tr=$(echo "$o" | grep '^THROW step')
md=$(echo "$o" | grep '^MEDIUM')
band "burst throw above @45"       "$(val "$tr" above)"    40  600
band "burst throw rise @45"        "$(val "$tr" rise)"      3   20
band "burst throw falloff @45"     "$(val "$tr" falloff)"   1    1
band "burst throw h0_2 @45"        "$(val "$tr" h0_2)"      3   20
band "burst throw hfar @45"        "$(val "$tr" hfar)"      0    2
band "burst medium lifts_won @45"  "$(val "$md" lifts_won)" 30 3000

# THE INERT-SCENE GUARANTEE, asserted rather than argued. No reaction row can
# fire in tank, default or vessel, the source is the REACT intent count, so the
# field is identically zero at every step -- which is WHY those scenes are
# bit-identical to the pre-medium engine (verified separately: 601 VERIFY lines
# of a 600-step --verify-every 1 run, both hashes, both seeds). If any of these
# three ever reads non-zero, that bit-identity claim is dead and the whole
# "the medium is a transient, not a second static world" story goes with it.
echo "[tank/default/vessel 256, 200 steps] PRD_PARITY 6 -- an inert scene has NO field"
for isc in tank default vessel; do
    o=$(run "$isc" 256 200 200)
    pr=$(echo "$o" | grep '^PRESSURE')
    band "$isc pressure peak_ever"  "$(val "$pr" peak_ever)" 0 0
done

# ---- HEAT: the thermal phase boundary (docs/HEAT.md step 5) --------------
# `thermal` has no contact rows that can fire -- lava and water are in sealed
# compartments -- so every change of material is a gThermal transition, and
# the scene has EXACT invariants at every step:
#   metal, empty           never change
#   water+ice+steam        the three phases of water, 1:1 transitions
#   lava+stone             lava only ever crusts to stone
# and, under GR_SURFACE=0, the temperature SUM is exactly constant, because a
# transition keeps T and no reaction authors a `born` product. Both freeze and
# melt must actually happen (ice above AND below its start, on the surface-on
# run), or the boundary is not being exercised and the invariants above are
# vacuous.
#
# The sum check's positive controls (a transition that adds one unit; the
# `born` floor applied to every cell) need a rebuilt kernel, so they are
# recorded in docs/HEAT.md rather than run here: 255 and 401 distinct sums in
# 400 steps, against 1.
echo "[thermal 256, 3000 steps] HEAT -- phase transitions conserve"
for surf in 1 0; do
    o=$(export GR_SURFACE=$surf; run thermal 256 3000 1)
    ic=$(echo "$o" | grep '^TRAJ material=ice')
    sm=$(echo "$o" | grep '^TRAJ material=steam')
    sn=$(echo "$o" | grep '^TRAJ material=stone')
    band "thermal(s=$surf) metal exact"          "$(family "$o" "metal")"             1 1
    band "thermal(s=$surf) empty exact"          "$(family "$o" "empty")"             1 1
    band "thermal(s=$surf) water+ice+steam exact" "$(family "$o" "water ice steam")"  1 1
    band "thermal(s=$surf) lava+stone exact"     "$(family "$o" "lava stone")"        1 1
    band "thermal(s=$surf) ice froze"            "$(( $(val "$ic" max) - $(val "$ic" first) ))" 1 100000
    # MELT is asserted with surface exchange on only. With it off, nothing
    # warmer than the chilled pool reaches the ice and the count only grows in
    # 3000 steps (measured: froze +99, never below its start). The counts are
    # NET, so "melted" means "fell below where it started" -- with the air at
    # ambient it does (froze +50, then melted to 110 under its start).
    [ $surf = 1 ] && band "thermal(s=1) ice melted" "$(( $(val "$ic" first) - $(val "$ic" min) ))" 1 100000
    band "thermal(s=$surf) steam boiled"         "$(val "$sm" max)"                   1 100000
    band "thermal(s=$surf) lava crusted"         "$(val "$sn" delta)"                 1 100000
    band "thermal(s=$surf) void_bad"             "$(echo "$o" | grep '^THERMAL' | grep -cv 'void_bad=0 ')" 0 0
    if [ $surf = 0 ]; then
        band "thermal(s=0) temperature sum exact" \
             "$(echo "$o" | grep '^THERMAL' | grep -oE 'sum=[0-9]+' | sort -u | wc -l | tr -d ' ')" 1 1
    fi
done

# ---- conservation under the harshest sampling ----------------------------
# Every step, on the 92%-occupancy scene. A transient that reappears by the end
# is invisible to an endpoint check and fatal in the product.
echo "[soup 256, 400 steps] conservation at --verify-every 1"
o=$(run soup 256 400 1)
band "soup total_delta"          "$(val "$o" total_delta)" 0 0
band "soup stray"                "$(echo "$o" | grep '^CONSERVATION' | grep -oE 'stray=[0-9]+' | cut -d= -f2)" 0 0

echo
echo "--- positive controls: every detector here must be able to FAIL ---"

# CONTROL 1: the band mechanism itself.
#
# This whole section exists because a check that silently could not fail let the
# tuning record rot for months. So the checker gets the same treatment it
# imposes: prove it rejects, in both directions and on decimals, before any of
# its green results are believed. Runs in a subshell so the deliberate failures
# cannot touch the real `fail` flag.
ctl_band=$(
    cfail=0
    cband() { awk "BEGIN{exit !($2 >= $3 && $2 <= $4)}" || cfail=1; }
    cband inside      5     0    10      || true
    hits=0
    for probe in "-1 0 10" "11 0 10" "44.7 22.0 32.0"; do
        set -- $probe
        awk "BEGIN{exit !($1 >= $2 && $1 <= $3)}" || hits=$((hits + 1))
    done
    echo "$hits"
)
if [ "$ctl_band" = "3" ]; then
    echo "  band rejects 3/3 out-of-range probes (low, high, decimal)   ok"
else
    echo "  CONTROL FAILED: the band assertion rejected $ctl_band of 3" >&2
    echo "  out-of-range probes, so a green behaviour section means nothing." >&2
    fail=1
fi

# CONTROL 2: a real, mechanism-level regression must be caught.
#
# --disp-reach is the reach a dead-levelling liquid may see. Crippling it to 16
# must turn the tank's dead-level surface into a visible ramp (basin/reach), and
# the "tank water spread [0..1]" assertion above must be the thing that notices.
# This is the end-to-end version of control 1: not "can band() reject a number"
# but "would this battery actually catch the engine getting worse".
ctl_lvl=$("$BIN" --verify --scheme propose-commit --scene tank --size 512 \
            --steps 60000 --seed "$SEED" --verify-every 2000 --disp-reach 16 2>&1 \
          | grep '^LEVEL')
ctl_spread=$(echo "$ctl_lvl" | grep -oE 'spread=[0-9]+' | cut -d= -f2)
if [ -n "$ctl_spread" ] && [ "$ctl_spread" -gt 1 ]; then
    echo "  crippled reach ramps the tank (spread=$ctl_spread > 1)          ok"
else
    echo "  CONTROL FAILED: --disp-reach 16 still levelled the tank" >&2
    echo "  (spread=$ctl_spread), so the levelling assertion is not measuring" >&2
    echo "  the reach and cannot catch it regressing." >&2
    fail=1
fi

# CONTROL 3: the four oilfire PLUME bands must reject the picture the item
# calls WRONG.
#
# `GR_OILFIRE_FULL=1` restores the pre-repair oilfire geometry -- the oil pool
# filled to the underside of the lid -- at scene-construction time, and that
# geometry is bit-identical to f05408c (all 601 VERIFY lines of a 600-step
# --verify-every 1 run, both seeds, counts and both hashes). It is the exact
# picture PRD_PARITY item 5 names as its worse example, so all four bands above
# must fail on it. If any of them passes, they are not measuring "the gas is the
# fuel's outline" and their green readings mean nothing.
echo
ctl_pm=$(GR_OILFIRE_FULL=1 "$BIN" --verify --scheme propose-commit --scene oilfire \
            --size 256 --steps 220 --seed "$SEED" --verify-every 220 2>&1 \
         | grep '^PLUME material=smoke')
ctl_hits=0
for probe in "fill 0.05 0.65" "span_fill 0.30 0.55" "widest_row 1 170" "med_row 1 90"; do
    set -- $probe
    cv=$(val "$ctl_pm" "$1")
    awk "BEGIN{exit !($cv >= $2 && $cv <= $3)}" || ctl_hits=$((ctl_hits + 1))
done
echo "  full-box oilfire: fill=$(val "$ctl_pm" fill) span_fill=$(val "$ctl_pm" span_fill) widest_row=$(val "$ctl_pm" widest_row) med_row=$(val "$ctl_pm" med_row)"
if [ "$ctl_hits" -eq 4 ]; then
    echo "  the full box fails 4/4 plume bands                          ok"
else
    echo "  CONTROL FAILED: the pre-repair full-box oilfire passed" >&2
    echo "  $((4 - ctl_hits)) of the 4 plume bands, so those bands do not" >&2
    echo "  measure whether the gas is still the fuel's outline." >&2
    fail=1
fi

# CONTROL 4: the medium's coupling bands must reject an UNCOUPLED medium.
#
# GR_MEDIUM=0 stops propose reading the bias byte and changes nothing else: the
# field is still advanced, still displayed and still measured. So both coupling
# counts must be EXACTLY ZERO while the field is still plainly driven.
#
# NOTE WHAT IS *NOT* ASSERTED, because it was tried and it is wrong: `peak_ever`
# is NOT required to be unchanged. Uncoupling the medium changes which cells
# move, so the reactions land in different places at different steps and the
# field they drive differs -- lavawater reads 619 coupled and 739 uncoupled, and
# both are correct. Demanding equality asserts that the world did not change,
# which is the opposite of what this control is for. What is asserted is that
# the field is STILL DRIVEN (peak_ever well above the deadband), so a zero
# coupling count means "the medium was ignored", not "there was no medium".
echo
ctl_hits=0
for csc in lavawater oilfire; do
    con=$(GR_MEDIUM=0 "$BIN" --verify --scheme propose-commit --scene "$csc" \
            --size 256 --steps 200 --seed "$SEED" --verify-every 1 2>&1)
    cof=$(GR_MEDIUM=0 "$BIN" --verify --scheme propose-commit --scene "$csc" \
            --size 256 --steps 200 --seed "$SEED" --verify-every 1 2>&1 \
          | grep '^PRESSURE')
    con=$(echo "$con" | grep '^MEDIUM')
    onp=$(run "$csc" 256 200 1 | grep '^PRESSURE')
    cl=$(val "$con" lifts_seen); cs=$(val "$con" steers_seen)
    pe_off=$(val "$cof" peak_ever); pe_on=$(val "$onp" peak_ever)
    echo "  GR_MEDIUM=0 $csc: lifts_seen=$cl steers_seen=$cs peak_ever=$pe_off (coupled: $pe_on)"
    [ "$cl" = "0" ] && [ "$cs" = "0" ] && ctl_hits=$((ctl_hits + 1))
    [ "$pe_off" -ge 100 ] || {
        echo "  CONTROL FAILED: GR_MEDIUM=0 left $csc with peak_ever=$pe_off," >&2
        echo "  so the field is not being driven under the control and a zero" >&2
        echo "  coupling count proves nothing about the coupling." >&2
        fail=1
    }
done
if [ "$ctl_hits" -eq 2 ]; then
    echo "  an uncoupled medium fails 2/2 scenes' coupling bands        ok"
else
    echo "  CONTROL FAILED: GR_MEDIUM=0 still reported coupling events on" >&2
    echo "  $((2 - ctl_hits)) of 2 scenes, so lifts_seen/steers_seen are not" >&2
    echo "  measuring whether the medium touches the simulation." >&2
    fail=1
fi

echo
# CONTROL 5: THE THROW MUST BE EXACTLY ZERO WITH THE MEDIUM UNCOUPLED.
#
# This is the strongest control in the file and it is worth saying why. Every
# other coupling control compares two numbers and argues about the difference.
# This one does not: sand is a FALLER, a faller has no rung that decreases its
# y, nothing in `burst` is denser than sand so no swap can carry it up, a riser
# ascending into sand carries it DOWN, and sand is on no reaction row so none
# can be created. THE COUNT IS THEREFORE ZERO BY CONSTRUCTION UNDER GR_MEDIUM=0
# -- not small, not usually zero: zero, at every step, at any seed. A single
# grain above the line with the medium off would mean the argument is wrong and
# every throw number in this file means nothing.
#
# Sampled at --verify-every 1 over 200 steps, which covers the whole burn, and
# `ever_above` is the max over all 201 samples rather than the endpoint.
ctl_off=$(GR_MEDIUM=0 "$BIN" --verify --scheme propose-commit --scene burst \
            --size 256 --steps 200 --seed "$SEED" --verify-every 1 2>&1)
ctl_thr=$(echo "$ctl_off" | grep '^THROW best')
ctl_pe=$(val "$(echo "$ctl_off" | grep '^PRESSURE step=200')" peak_ever)
echo "  GR_MEDIUM=0 burst: $ctl_thr  peak_ever=$ctl_pe"
if [ "$(val "$ctl_thr" ever_above)" = "0" ] && [ "$(val "$ctl_thr" rise)" = "0" ]; then
    if [ "${ctl_pe:-0}" -ge 100 ]; then
        echo "  an uncoupled medium throws nothing, with the field still driven  ok"
    else
        echo "  CONTROL FAILED: burst under GR_MEDIUM=0 has peak_ever=$ctl_pe, so" >&2
        echo "  the field is not driven and a zero throw proves nothing." >&2
        fail=1
    fi
else
    echo "  CONTROL FAILED: GR_MEDIUM=0 put sand above the bed's starting" >&2
    echo "  surface on burst. Either the medium is not the only thing that can" >&2
    echo "  raise a faller, or the kill switch is not killing the coupling." >&2
    fail=1
fi

echo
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
