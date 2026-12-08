#!/usr/bin/env bash
# yosys_check.sh - can the RTL be read and synthesized by the Yosys inside the
# LibreLane image (the exact tool the RTL->GDS flow uses)?
#   reader "native": read_verilog -sv   (LibreLane default)
#   reader "slang" : read_slang         (LibreLane USE_SLANG=true)
# Per (folder, top, reader): elaborate + generic synth -flatten + stat.
# Run from anywhere:  bash scripts/yosys_check.sh
# Output: results/yosys_check.txt (summary), results/yosys_logs/*.log
set -u
IMG=${LL_IMAGE:-ghcr.io/librelane/librelane:3.0.0.dev39}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/results
if [ -z "${INSIDE:-}" ]; then
  mkdir -p "$OUT/yosys_logs"
  docker run --rm -u "$(id -u):$(id -g)" -e INSIDE=1 -v "$ROOT:$ROOT" -w "$ROOT" "$IMG" \
       bash "$ROOT/scripts/yosys_check.sh" || exit 1
  exec python3 "$ROOT/scripts/yosys_summary.py" "$OUT"
fi
# ---- inside the LibreLane container (no sed/awk there: only run yosys) ----
DEFS="-D__librelane__ -D__pnr__ -DPDK_sky130A -DSCL_sky130_fd_sc_hd"   # what LibreLane passes
for folder in original_rtl synthesizable_rtl; do
  RTL=$ROOT/$folder/rtl
  FILES=$(ls "$RTL"/*.sv | tr '\n' ' ')
  if [ "$folder" = original_rtl ]; then SYS=present80_stage2_nexys4_top; else SYS=ringsec80_top; fi
  for top in present80_ring_encdec present80_ring_secure $SYS; do
    for fe in native slang; do
      LOG=$OUT/yosys_logs/${folder}__${top}__${fe}.log
      if [ $fe = native ]; then RD="read_verilog -sv $DEFS $FILES"; else RD="plugin -i slang; read_slang $DEFS --top $top $FILES"; fi
      echo "running $folder $top $fe"
      ( cd "$RTL" && timeout 1800 yosys -p "$RD; hierarchy -check -top $top; synth -flatten -top $top; stat" ) > "$LOG" 2>&1
      echo "EXIT_CODE $?" >> "$LOG"
    done
  done
done
# fairness check: original cores with slang, WITHOUT the FPGA board-top file
RTL=$ROOT/original_rtl/rtl
CORES=$(ls "$RTL"/*.sv | grep -v nexys4_top | tr '\n' ' ')
for top in present80_ring_encdec present80_ring_secure; do
  LOG=$OUT/yosys_logs/original_rtl__${top}__slang-cores-only.log
  echo "running original cores-only $top"
  ( cd "$RTL" && timeout 1800 yosys -p "plugin -i slang; read_slang $DEFS --top $top $CORES; hierarchy -check -top $top; synth -flatten -top $top; stat" ) > "$LOG" 2>&1
  echo "EXIT_CODE $?" >> "$LOG"
done
