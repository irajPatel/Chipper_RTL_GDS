#!/usr/bin/env bash
# run_python.sh - every Python result of both stages, no FPGA tools needed.
# Needs python3 with numpy + matplotlib. Takes ~3.5 min.
set -euo pipefail
cd "$(dirname "$0")/.."
export MPLBACKEND=Agg

echo "== Stage 1: golden models"
python3 stage1_build/python/present80.py selftest
python3 stage1_build/python/present80_dec.py selftest
mkdir -p stage1_build/generated
python3 stage1_build/python/present80.py gen --n 1000 --out stage1_build/generated/vectors.txt
python3 stage1_build/python/present80.py check stage1_build/generated/vectors.txt

echo "== Stage 2: side-channel attack and countermeasures (leakage model)"
mkdir -p stage2_secure/generated
cd stage2_secure/generated
export PYTHONPATH=../attack
python3 ../attack/cpa_attack.py 4000 2.0          | tee cpa_attack.log
for m in none hiding masking; do
  python3 ../attack/tvla.py 4000 2.0 $m           | tee tvla_$m.log
done
python3 ../attack/compare_attack.py               | tee compare_attack.log
echo "ALL PYTHON RESULTS REGENERATED"
