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
SCENES="default mixed soup pile tank tankoil vessel layers lavawater lavaash oilfire garden"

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
# THIS IS THE ONE THAT ROTTED. Bands are +-25% around the re-measured values
# (terminal lava 835, steam peak 182 -- re-fitted after interior mobility,
# PRD_PARITY item 2; they were 815 / 184 before it), plus the two structural
# facts that must hold whatever the tuning: the quench cycle CLOSES -- every
# steam cell comes home, so water returns to exactly its starting count -- and
# the reaction STOPS rather than fizzling on forever.
echo "[lavawater 256, 12000 steps] PRD 7 -- quench, at the fitting protocol"
o=$(run lavawater 256 12000 5)
lv=$(echo "$o" | grep '^TRAJ material=lava')
st=$(echo "$o" | grep '^TRAJ material=steam')
wa=$(echo "$o" | grep '^TRAJ material=water')
band "lavawater terminal lava"   "$(val "$lv" last)"  626 1044
band "lavawater steam peak"      "$(val "$st" max)"   136 228
band "lavawater steam burnout"   "$(val "$st" burnout)" 1 1
band "lavawater water delta"     "$(val "$wa" delta)"   0 0

# ---- PRD_PARITY item 3: the melt back-edge -------------------------------
# `lavaash` exists only to make this row fittable (see the melt pair in
# Materials.h and the scene's own note). No water, so the quench row cannot
# fire and the lava count is a pure read of the melt rate: 1653 lava dropped
# into an 18200-cell ash bed, saturating at 19853 when the bed is gone.
#
# THE TWO ENDS ARE BOTH FAILURES AND BOTH ARE ASSERTED. `ash burnout` = 1 says
# the bed IS eventually consumed, so a melt that fizzles (p=1 does not finish
# inside 100 s) fails. `lava @1s` bands the other end: at the ignition family's
# p=64 the whole bed is gone in 1.4 s, which reads as an instant swap and not a
# front, and it puts 16284 cells on this line against the fitted 4075.
echo "[lavaash 256, 2500 steps] PRD_PARITY 3 -- lava melts what is soft"
o=$(run lavaash 256 2500 5)
la=$(echo "$o" | grep '^TRAJ material=lava')
as=$(echo "$o" | grep '^TRAJ material=ash')
band "lavaash lava @1s"          "$(echo "$o" | grep '^VERIFY step=120 ' | grep -oE 'lava=[0-9]+' | cut -d= -f2)"  3050 5100
band "lavaash lava @5s"          "$(echo "$o" | grep '^VERIFY step=600 ' | grep -oE 'lava=[0-9]+' | cut -d= -f2)"  8450 14100
band "lavaash terminal lava"     "$(val "$la" last)"      19853 19853
band "lavaash ash burnout"       "$(val "$as" burnout)"   1 1

# ---- PRD_PARITY item 3: combustion is no longer a mass sink --------------
# The single number the item exists to move. Before SMOKE -> ASH, oilfire ran
# empty 30860 -> 55688 by step 400: a 32534-cell oil pool deleted into a black
# chamber. No row in Materials.h names GR_EMPTY any more, so this is now exact
# rather than merely bounded, and the band is a POINT -- a single cell of void
# created or destroyed anywhere in a burn fails it.
echo "[oilfire 256, 400 steps] PRD_PARITY 3 -- combustion conserves matter"
o=$(run oilfire 256 400 400)
em=$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE 'empty=[0-9]+' | cut -d= -f2)
band "oilfire empty @400"        "$em"                    30860 30860
# NOTE the ` ash=` with a leading space: `mathash=0x...` and `bytehash=0x...`
# both contain the substring `ash=0`, and without it this reads 0 and fails.
band "oilfire ash @400"          "$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE ' ash=[0-9]+' | head -1 | cut -d= -f2)"  18000 30000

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
# RE-FITTED BY PRD_PARITY 4. Was 900..1700 with a measured 1263. The connected
# front burns fewer cells at once and finishes sooner -- 871 at seed 1, 907 at
# seed 7, peaking at step 175 instead of 240 -- because every cell along a
# connected front lights on the same sub-step instead of queueing behind its own
# dice roll. The floor is 600 rather than 850 so the band still catches the
# mechanism dying rather than freezing this tuning.
band "oilfire fire peak"         "$(val "$fi" max)"     600 1700
# RE-FITTED BY PRD_PARITY 4, for the smoke lifetime that item re-fitted
# (160 -> 230, see the SMOKE decay row). At 230 essentially the whole pool is
# smoke at once before any of it settles into ash, so the peak is the pool.
band "oilfire smoke peak"        "$(val "$sm" max)"     18000 33000
band "oilfire smoke burnout"     "$(val "$sm" burnout)" 1 1
band "oilfire oil consumed"      "$(val "$oi" delta)"   -32534 -28000

# ---- PRD_PARITY item 4: the burning region is a FRONT, not a spray -------
# THE DISCRIMINATOR IS `largest`, NOT `adj_frac`, and that ordering is the whole
# point of these two lines. The item states its acceptance as the adjacent
# fraction, but that number read 0.63 on the build the item calls "near-zero"
# and is nearly flat across a whole burn (0.58 at step 150 to 0.65 at 320) --
# a spray dense enough to fill a chamber has plenty of accidental neighbours.
# The size of the largest 8-connected piece of fire is what actually separates
# the two, and it moved 15 -> 255 at seed 7 (11 -> 216 at seed 1).
#
# BOTH BANDS WERE RUN AGAINST THE PRE-ITEM VALUES AND BOTH FIRE: rebuilding this
# tree with `clustering` back to 0 gives largest=15 and adj_frac=0.6318, which
# are below both floors.
fr=$(echo "$o" | grep '^FRONT material=fire')
band "oilfire front largest"     "$(val "$fr" largest)"   80 2000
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
band "garden plant final"        "$(val "$pl" last)"    600 3000
band "garden fire burnout"       "$(val "$fi" burnout)" 1 1
# The SECOND scene the connected front has to hold on, and it holds a different
# fuel: garden burns PLANT, which is static, where oilfire burns OIL, which
# flows. Largest connected fire 12 -> 89 at the same seed.
fr=$(echo "$o" | grep '^FRONT material=fire')
band "garden front largest"      "$(val "$fr" largest)"   40 2000

# ---- PRD_PARITY item 5: the gas is a PLUME, not a coat of paint ----------
# THE ITEM'S OWN ACCEPTANCE NUMBER CANNOT FAIL ON THIS SCENE AND IT IS BANDED
# ANYWAY, AS A NON-REGRESSION, WITH THE REASON BESIDE IT -- the same treatment
# item 4's adj_frac got. The item states "smoke cells divided by the area of its
# bounding box drops from today's near-1.0 to at most 0.65". On `garden` the
# pre-item build already reads 0.1801: the bounding box is the entire chamber
# because a handful of smoke cells drift down among the water, while the dense
# mass is a triangle filling a fifth of it. `near-1.0` is a true description of
# `oilfire` (0.9932 there) and a false one of `garden`.
#
# THE TWO THAT DISCRIMINATE ARE BELOW THEM AND BOTH WERE RUN AGAINST THE
# PRE-ITEM VALUES AND BOTH FIRE. Rebuilding this tree with the two gas rows put
# back to disp 6 / travel 64 / wander 0 -- which is bit-identical to f05408c on
# all twelve scenes, checked -- gives:
#
#            seed 1                 seed 7
#   span_fill   0.5808  (>0.52)     0.6066  (>0.52)      both above the ceiling
#   widest_row     175  (>150)         175  (>150)       both above the ceiling
#
# against this tree's 0.4267 / 0.4476 and 126 / 116.
#
# `widest_row` IS THE LEGIBLE ONE: the garden chamber is 175 cells wide between
# its walls, so a widest row of 175 is one row of smoke stretching wall to wall
# with no gap in it. That is the "the chamber was painted grey" picture stated
# as an integer.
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
# THE PLUME MUST STILL CLEAR, which is the other half of item 5. These are the
# recorded step bounds: smoke's last non-zero step is 348/351 on garden (seeds
# 1/7) and 477/479 on oilfire, both IDENTICAL to the pre-item build, because the
# decay budget is a per-cell age and the wander does not touch regB. The two
# lifetimes therefore needed no re-fit and were not changed; these bands are
# what stops that staying true by accident.
o=$(run garden 256 400 400)
band "garden smoke @400 (cleared)" "$(echo "$o" | grep '^VERIFY step=400 ' | grep -oE ' smoke=[0-9]+' | head -1 | cut -d= -f2)" 0 0
o=$(run oilfire 256 500 500)
band "oilfire smoke @500 (cleared)" "$(echo "$o" | grep '^VERIFY step=500 ' | grep -oE ' smoke=[0-9]+' | head -1 | cut -d= -f2)" 0 0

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
