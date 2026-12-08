#!/usr/bin/env bash
# run_stage_sta.sh - STA of one LibreLane run at every flow stage, ALL 16 sky130_fd_sc_hd corners
#   bash scripts/run_stage_sta.sh [run_tag] [stages]     default: pnr "pre place cts route"
#
#   pre   : synthesized netlist                         -> 02_synthesis_sta/sta/<corner>.rpt
#   place : after detailed placement (before CTS)       -> 04_placement/sta_post_place/<corner>.rpt
#   cts   : after CTS + post-CTS resizer                -> 04_placement/sta_post_cts/<corner>.rpt
#   route : final routed design + SPEF (min/nom/max RC) -> 05_routing/sta_signoff/<corner>__<rc>.rpt
# 16 + 16 + 16 + 48 = 96 OpenROAD runs, 4 in parallel (Docker, LibreLane image).
set -u
IMG=${LL_IMAGE:-ghcr.io/librelane/librelane:3.0.0.dev39}
PD=$(cd "$(dirname "$0")/.." && pwd)
TAG=${1:-pnr}
STAGES=${2:-pre place cts route}
JOBS=${JOBS:-4}
if [ -z "${INSIDE:-}" ]; then
  exec docker run --rm -u "$(id -u):$(id -g)" -e INSIDE=1 -e JOBS="$JOBS" -e HOME="$HOME" -v "$HOME:$HOME" -w "$PD" "$IMG" \
       bash "$PD/scripts/run_stage_sta.sh" "$TAG" "$STAGES"
fi
RUN=$PD/runs/$TAG
LIBDIR=$HOME/.ciel/sky130A/libs.ref/sky130_fd_sc_hd/lib
step() { ls -d "$RUN"/*-"$1" 2>/dev/null | grep -E "/[0-9]+-$1\$" | tail -1; }   # last step dir with that name
cfg()  { python3 -c "import json,sys;v=json.load(open('$RUN/resolved.json')).get('$1');print(' '.join(v) if isinstance(v,list) else (v or '$2'))"; }

PERIOD=$(cfg CLOCK_PERIOD 20)
export SIG_LAYERS=$(cfg SIGNAL_WIRE_RC_LAYERS "met2 met3")
export CLK_LAYERS=$(cfg CLOCK_WIRE_RC_LAYERS "met4 met5")
NL=$(step yosys-synthesis)/ringsec80_top.nl.v
ODB_PLACE=$(step openroad-detailedplacement)/ringsec80_top.odb
ODB_CTS=$(step openroad-resizertimingpostcts)/ringsec80_top.odb
ODB_ROUTE=$RUN/final/odb/ringsec80_top.odb

jobs_file=$(mktemp)
for stage in $STAGES; do
  case $stage in
    pre)   out=$PD/02_synthesis_sta/sta;       sdc=$PD/constraints/impl.sdc ;;
    place) out=$PD/04_placement/sta_post_place; sdc=$PD/constraints/impl.sdc ;;
    cts)   out=$PD/04_placement/sta_post_cts;   sdc=$PD/constraints/impl.sdc ;;
    route) out=$PD/05_routing/sta_signoff;      sdc=$PD/constraints/signoff.sdc ;;
  esac
  mkdir -p "$out"
  for lib in "$LIBDIR"/sky130_fd_sc_hd__*.lib; do
    corner=$(basename "$lib" .lib); corner=${corner#sky130_fd_sc_hd__}
    case $corner in *ccsnoise*) continue;; esac
    common="STAGE=$stage LIB=$lib CORNER=$corner SDC=$sdc PERIOD=$PERIOD"
    case $stage in
      pre)   echo "$common NETLIST=$NL|$out/$corner.rpt" ;;
      place) echo "$common ODB=$ODB_PLACE|$out/$corner.rpt" ;;
      cts)   echo "$common ODB=$ODB_CTS|$out/$corner.rpt" ;;
      route) for rc in min nom max; do
               echo "$common ODB=$ODB_ROUTE RC=$rc SPEF=$RUN/final/spef/$rc/ringsec80_top.$rc.spef|$out/${corner}__$rc.rpt"
             done ;;
    esac
  done
done > "$jobs_file"
echo "$(wc -l < "$jobs_file") STA jobs, $JOBS in parallel"
export PD
tr '\n' '\0' < "$jobs_file" | xargs -0 -P "$JOBS" -I{} bash -c '
  j="{}"; envs=${j%%|*}; rpt=${j#*|}
  env $envs openroad -no_splash -exit "$PD/scripts/sta_stage.tcl" > "$rpt" 2>&1
  echo "done $(basename "$(dirname "$rpt")")/$(basename "$rpt")"'
rm -f "$jobs_file"
