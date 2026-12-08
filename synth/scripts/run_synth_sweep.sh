#!/usr/bin/env bash
# run_synth_sweep.sh - sky130 synthesis exploration for ringsec80_top with LibreLane.
# Every run stops after pre-layout STA (-T OpenROAD.STAPrePNR): Verilator lint ->
# Yosys synthesis (sky130_fd_sc_hd) -> checks -> OpenSTA at 3 nominal corners.
#
#   1. all Yosys/ABC synthesis strategies at the 20 ns target clock
#   2. clock-target sweep (ABC maps for a delay target = CLOCK_PERIOD)
#
# Run from Chipper_RTL_GDS/synth:  bash scripts/run_synth_sweep.sh
# Runs land in synth/runs/<tag>/, logs in synth/logs/.
set -u
cd "$(dirname "$0")/.."
# --manual-pdk: use the PDK in ~/.ciel (the shell's PDK_ROOT points to an empty dir)
LL="librelane --docker-no-tty --dockerized --manual-pdk --pdk-root $HOME/.ciel"
log() { echo "[$(date +%T)] $*"; }
run() {  # tag, extra -c options...
  local tag=$1; shift
  log "$tag"
  $LL --run-tag "$tag" --overwrite -T OpenROAD.STAPrePNR "$@" config.json > "logs/$tag.log" 2>&1
  log "  exit $?"
}
for s in "AREA 0" "AREA 1" "AREA 2" "AREA 3" "DELAY 0" "DELAY 1" "DELAY 2" "DELAY 3" "DELAY 4"; do
  run "syn_$(echo "$s" | tr 'A-Z ' 'a-z_')_20ns" -c "SYNTH_STRATEGY=$s"
done
for s in "AREA 0" "DELAY 0"; do
  for p in 10 7 5; do
    run "syn_$(echo "$s" | tr 'A-Z ' 'a-z_')_${p}ns" -c "SYNTH_STRATEGY=$s" -c "CLOCK_PERIOD=$p"
  done
done
log "sweep done"
