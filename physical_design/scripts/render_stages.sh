#!/usr/bin/env bash
# render_stages.sh - KLayout PNGs of every physical-design stage (batch mode, LibreLane image)
#   bash scripts/render_stages.sh [run_tag]          (default: pnr)
# DEF of each step -> <stage folder>/images/*.png ; final GDS -> 05_routing/images/gds/*.png
set -u
IMG=${LL_IMAGE:-ghcr.io/librelane/librelane:3.0.0.dev39}
PD=$(cd "$(dirname "$0")/.." && pwd)
TAG=${1:-pnr}
if [ -z "${INSIDE:-}" ]; then
  exec docker run --rm -u "$(id -u):$(id -g)" -e INSIDE=1 -e HOME="$HOME" -v "$HOME:$HOME" -w "$PD" "$IMG" \
       bash "$PD/scripts/render_stages.sh" "$TAG"
fi
RUN=$PD/runs/$TAG
PDK=$HOME/.ciel/sky130A
step() { ls -d "$RUN"/*-"$1" 2>/dev/null | grep -E "/[0-9]+-$1\$" | head -1; }

# step-name : output png (relative to physical_design/) : optional zoom window
VIEWS="
openroad-floorplan:03_floorplan/images/01_floorplan_rows.png:
openroad-tapendcapinsertion:03_floorplan/images/02_tap_endcap.png:
openroad-tapendcapinsertion:03_floorplan/images/02b_tap_endcap_zoom.png:0.00,0.00,0.08,0.08
openroad-generatepdn:03_floorplan/images/03_pdn.png:
openroad-generatepdn:03_floorplan/images/03b_pdn_zoom_corner.png:0.00,0.00,0.15,0.15
odb-customioplacement:03_floorplan/images/04_io_pins.png:
openroad-globalplacement:04_placement/images/01_global_placement.png:
openroad-repairdesignpostgpl:04_placement/images/02_after_repair_design.png:
openroad-detailedplacement:04_placement/images/03_detailed_placement.png:
openroad-detailedplacement:04_placement/images/03b_detailed_placement_zoom.png:0.45,0.45,0.55,0.55
openroad-cts:04_placement/images/04_after_cts.png:
openroad-cts:04_placement/images/04b_after_cts_zoom.png:0.45,0.45,0.55,0.55
openroad-detailedrouting:05_routing/images/01_detailed_routing.png:
openroad-detailedrouting:05_routing/images/01b_detailed_routing_zoom.png:0.45,0.45,0.55,0.55
openroad-fillinsertion:05_routing/images/02_after_fill.png:
openroad-fillinsertion:05_routing/images/02b_after_fill_zoom.png:0.48,0.48,0.52,0.52
"
for v in $VIEWS; do
  IFS=: read -r name png zoom <<< "$v"
  d=$(step "$name")
  [ -n "$d" ] && [ -f "$d/ringsec80_top.def" ] || { echo "skip $name (no DEF)"; continue; }
  mkdir -p "$PD/$(dirname "$png")"
  klayout -b -r "$PD/scripts/render_def.py" -rd def="$d/ringsec80_top.def" -rd pdk="$PDK" \
          -rd out="$PD/$png" ${zoom:+-rd zoom=$zoom} 2>&1 | grep -v "^$" | tail -1
done
klayout -b -r "$PD/scripts/render_gds.py" -rd gds="$RUN/final/gds/ringsec80_top.gds" \
        -rd lyp="$PDK/libs.tech/klayout/tech/sky130A.lyp" -rd out="$PD/05_routing/images/gds"
