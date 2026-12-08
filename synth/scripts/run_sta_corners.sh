#!/usr/bin/env bash
# run_sta_corners.sh - STA of every swept netlist at ALL sky130_fd_sc_hd corners
# (16 liberty files: tt/ss/ff x temperatures x voltages).
#   bash scripts/run_sta_corners.sh [run_tag_glob]     (default: syn_*)
# Reports: ../results/synth_results/sta_reports/<run_tag>/<corner>.rpt
set -u
IMG=${LL_IMAGE:-ghcr.io/librelane/librelane:3.0.0.dev39}
SYN=$(cd "$(dirname "$0")/.." && pwd)
OUT=$SYN/../results/synth_results/sta_reports
GLOB=${1:-syn_*}
LIBDIR=$HOME/.ciel/sky130A/libs.ref/sky130_fd_sc_hd/lib
if [ -z "${INSIDE:-}" ]; then
  mkdir -p "$OUT"
  exec docker run --rm -u "$(id -u):$(id -g)" -e INSIDE=1 -e HOME="$HOME" -v "$HOME:$HOME" -w "$SYN" "$IMG" \
       bash "$SYN/scripts/run_sta_corners.sh" "$GLOB"
fi
for run in "$SYN"/runs/$GLOB; do
  tag=$(basename "$run")
  nl=$(ls "$run"/*-yosys-synthesis/ringsec80_top.nl.v 2>/dev/null | head -1)
  [ -f "$nl" ] || { echo "skip $tag (no netlist)"; continue; }
  period=$(python3 -c "import json;print(json.load(open('$run/resolved.json'))['CLOCK_PERIOD'])")
  mkdir -p "$OUT/$tag"
  for lib in "$LIBDIR"/sky130_fd_sc_hd__*.lib; do
    corner=$(basename "$lib" .lib); corner=${corner#sky130_fd_sc_hd__}
    case $corner in *ccsnoise*) continue;; esac          # same corner, noise models only
    NETLIST=$nl LIB=$lib PERIOD=$period CORNER=$corner SDC=$SYN/constraints/impl.sdc \
      sta -no_splash -exit "$SYN/scripts/sta_corner.tcl" > "$OUT/$tag/$corner.rpt" 2>&1
    echo "$tag $corner done"
  done
done
